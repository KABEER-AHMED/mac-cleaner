import CleanerCore
import SwiftUI
import UICore

// MARK: States before there is a list

/// Shows the right thing until `value` exists: scan first, scanning, failed, or still working it out.
struct Gate<Value, Content: View>: View {
    let model: AppModel, value: Value?, waiting: String
    @ViewBuilder let content: (Value) -> Content
    var body: some View {
        Group {
            if let value { content(value) } else {
                switch model.phase {
                case .idle:
                    ContentUnavailableView { Label("Scan your Mac first", systemImage: "internaldrive") } description: { Text("Mac Cleaner looks through your disk, then lists what it finds here. Nothing is removed.") } actions: {
                        scanButton("Scan Now")
                    }
                case .failed(let why):
                    ContentUnavailableView { Label("The scan didn't finish", systemImage: "exclamationmark.triangle") } description: { Text(why) } actions: { scanButton("Try Again") }
                case .scanning:
                    waitingView("Looking through your Mac…", "\(model.progress.files.formatted()) files so far, \(Bytes.string(model.progress.bytes))")
                case .ready: waitingView(waiting, "This takes a few seconds.")
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).neutralTint()
    }
    private func scanButton(_ t: String) -> some View {
        Button(t) { Task { await model.startScan() } }.buttonStyle(.borderedProminent).controlSize(.large).tint(Theme.accent)
    }
    private func waitingView(_ t: String, _ d: String) -> some View {
        VStack(spacing: 10) {
            ProgressView().controlSize(.regular).accessibilityLabel(t)
            Text(t).font(.title3.weight(.semibold)).padding(.top, 4)
            Text(d).foregroundStyle(.secondary).monospacedDigit()
        }.padding(Theme.pad)
    }
}

// MARK: Top bar

struct ScreenHeader<Controls: View>: View {
    let title: String, subtitle: String
    @ViewBuilder let controls: Controls
    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.title2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8).accessibilityAddTraits(.isHeader)
                Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            controls
        }.padding(.horizontal, Theme.pad).padding(.top, 14).padding(.bottom, 12)
    }
}

struct SearchField: View {
    @Binding var text: String
    var width: CGFloat? = 150
    @FocusState private var focused: Bool
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("Search", text: $text).textFieldStyle(.plain).accessibilityLabel("Search").focused($focused).onExitCommand { text = "" }
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 9).frame(height: 26).frame(width: width)
        .background(.quaternary.opacity(0.55), in: .capsule)
        .overlay(Capsule().strokeBorder(focused ? Theme.accent : .clear, lineWidth: 2))
        .background { Button("Find") { focused = true }.keyboardShortcut("f").opacity(0).accessibilityHidden(true) }
    }
}

struct SortMenu<S: Hashable & Identifiable & RawRepresentable & CaseIterable>: View where S.RawValue == String, S.AllCases: RandomAccessCollection {
    @Binding var sort: S
    var body: some View {
        Picker("Sort", selection: $sort) { ForEach(S.allCases) { Text($0.rawValue).tag($0) } }
            .pickerStyle(.menu).labelsHidden().fixedSize()
    }
}

// MARK: Bottom bar

/// Counts what is ticked and opens the confirmation sheet. It cannot remove anything.
struct SelectionFooter: View {
    let model: AppModel, items: [CleanupItem]
    var body: some View {
        let chosen = model.selected(in: items), back = Back(chosen), forGood = chosen.count { $0.method.isPermanent }
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                if chosen.isEmpty {
                    Text("Nothing selected").foregroundStyle(.secondary)
                    Text("Tick what you want to remove. You'll see the full list before anything happens.").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("\(chosen.count.formatted()) selected, \(back.phrase)").fontWeight(.semibold).monospacedDigit()
                    Text(split(trash: chosen.count - forGood, forGood: forGood)).font(.caption).foregroundStyle(.secondary)
                }
            }.accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            if !chosen.isEmpty { Button("Clear") { model.setSelected(items, false) }.accessibilityLabel("Clear selection") }
            Button { Task { await model.review(chosen) } } label: {
                HStack(spacing: 6) {
                    if model.preparing { ProgressView().controlSize(.small) }
                    Text(model.preparing ? "Checking…" : "Review…").frame(minWidth: 64)
                }
            }
            .buttonStyle(.borderedProminent).tint(Theme.accent).keyboardShortcut(.return, modifiers: .command)
            .disabled(chosen.isEmpty || model.preparing || model.removing != nil)
            .help("See exactly what will be removed (Command-Return)")
        }
        .controlSize(.large).padding(.horizontal, Theme.pad).frame(height: 58)
        .background(.bar).overlay(alignment: .top) { Divider() }
    }
    private func split(trash: Int, forGood: Int) -> String {
        if forGood == 0 { return "Goes to the Trash. Space comes back after you empty it." }
        if trash == 0 { return "Deleted for good once you confirm." }
        return "\(trash.formatted()) to the Trash, \(forGood.formatted()) deleted for good once you confirm."
    }
}

// MARK: The list

enum Grouping { case tierThenCategory, category, flat }

struct ItemList<Lead: View>: View {
    let model: AppModel, items: [CleanupItem], grouping: Grouping
    var options = ItemRow.Options()
    let title: String, subtitle: String
    var minorItems = "items"
    @ViewBuilder let lead: Lead

    @State private var search = ""
    @State private var sort = ItemSort.size
    @State private var collapsed: Set<String> = []
    @State private var expanded: Set<String> = []
    @State private var cursor: String?
    @FocusState private var listFocused: Bool

    fileprivate struct Group { let id: String, category: ItemCategory?, items: [CleanupItem] }
    fileprivate enum Kind { case tier(SafetyTier, [CleanupItem]), header(Group, isOpen: Bool), item(CleanupItem), gap }
    fileprivate struct Row: Identifiable { let id: String, kind: Kind; var first = false, last = false }

    private var rows: [Row] {
        let shown = sort.apply(items.filter { $0.matches(search) })
        let normal = shown.filter(\.isRemovable), info = shown.filter { !$0.isRemovable }
        var out: [Row] = []
        func box(_ list: [CleanupItem], key: String) {
            for (i, item) in list.enumerated() { out.append(Row(id: item.id, kind: .item(item), first: i == 0, last: i == list.count - 1)) }
            out.append(Row(id: key + ".gap", kind: .gap))
        }
        func groups(_ list: [CleanupItem], prefix: String) {
            let byCategory = Dictionary(grouping: list, by: \.category)
                .map { Group(id: "group." + prefix + $0.key.rawValue, category: $0.key, items: $0.value) }
                .sorted { a, b in
                    let x = a.items.reduce(0) { $0 + $1.weight }, y = b.items.reduce(0) { $0 + $1.weight }
                    return x == y ? a.id < b.id : x > y
                }
            for g in byCategory {
                // While searching, everything found is visible.
                let open = !collapsed.contains(g.id) || !search.isEmpty
                out.append(Row(id: g.id, kind: .header(g, isOpen: open), first: true, last: !open))
                if open { box(g.items, key: g.id); out[out.count - g.items.count - 1].first = false } else { out.append(Row(id: g.id + ".gap", kind: .gap)) }
            }
        }
        switch grouping {
        case .tierThenCategory:
            for tier in [SafetyTier.safe, .review] {
                let list = normal.filter { $0.tier == tier }
                if !list.isEmpty { out.append(Row(id: "tier." + tier.rawValue, kind: .tier(tier, list))); groups(list, prefix: tier.rawValue + ".") }
            }
        case .category: groups(normal, prefix: "")
        case .flat: if !normal.isEmpty { box(normal, key: "all") }
        }
        if !info.isEmpty { out.append(Row(id: "tier.info", kind: .tier(.info, info))); box(info, key: "info") }
        return out
    }

    var body: some View {
        let rows = rows
        VStack(spacing: 0) {
            ScreenHeader(title: title, subtitle: subtitle) { SearchField(text: $search); SortMenu(sort: $sort) }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        if search.isEmpty { lead }
                        ForEach(rows) { row in view(row).id(row.id) }
                    }.padding(.horizontal, Theme.pad).padding(.bottom, 12)
                }
                .overlay { if rows.isEmpty { ContentUnavailableView.search(text: search) } }
                .focusable(interactions: .edit).focusEffectDisabled().focused($listFocused)
                .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow, .space], phases: [.down, .repeat]) { key($0.key, rows, proxy) }
            }
            SelectionFooter(model: model, items: items)
        }
    }

    // MARK: Rows

    @ViewBuilder private func view(_ row: Row) -> some View {
        switch row.kind {
        case .gap: Color.clear.frame(height: 14)
        case .tier(let t, let list): TierHeading(model: model, tier: t, items: list, highlighted: isCursor(row))
        case .header(let g, let open):
            GroupHeader(model: model, group: g.category!, items: g.items, isOpen: open, canSelect: true) { flip(&collapsed, g.id); cursor = row.id }
                .modifier(BoxRow(first: true, last: row.last, highlighted: isCursor(row)))
        case .item(let item):
            VStack(alignment: .leading, spacing: 0) {
                ItemRow(model: model, item: item, options: options(for: item), isExpanded: expanded.contains(item.id)) { flip(&expanded, item.id); cursor = item.id }
            }
            .modifier(BoxRow(first: row.first, last: row.last, highlighted: isCursor(row)))
        }
    }
    private func options(for item: CleanupItem) -> ItemRow.Options {
        var o = options
        // Info items sit under their own heading, which says what they are.
        if !item.isRemovable { o.showTier = false; o.showCategory = true }
        return o
    }
    private func isCursor(_ r: Row) -> Bool { listFocused && cursor == r.id }
    private func flip(_ s: inout Set<String>, _ id: String) { if s.remove(id) == nil { s.insert(id) } }

    // MARK: Keyboard: arrows move and open, Space ticks

    private func key(_ k: KeyEquivalent, _ rows: [Row], _ proxy: ScrollViewProxy) -> KeyPress.Result {
        let stops = rows.filter { switch $0.kind { case .gap, .tier: false; default: true } }
        guard !stops.isEmpty else { return .ignored }
        let at = stops.firstIndex { $0.id == cursor }
        switch k {
        case .upArrow, .downArrow:
            let next = at.map { min(stops.count - 1, max(0, $0 + (k == .downArrow ? 1 : -1))) } ?? 0
            cursor = stops[next].id; proxy.scrollTo(stops[next].id)
        default:
            guard let at else { return .ignored }
            switch stops[at].kind {
            case .item(let i):
                if k == .space { model.toggle(i) } else if k == .rightArrow { expanded.insert(i.id) } else { expanded.remove(i.id) }
            case .header(let g, _):
                if k == .space { flip(&collapsed, g.id) } else if k == .rightArrow { collapsed.remove(g.id) } else { collapsed.insert(g.id) }
            default: break
            }
        }
        return .handled
    }
}

/// Draws consecutive rows as one rounded box while each stays its own lazy row.
struct BoxRow: ViewModifier {
    let first: Bool, last: Bool, highlighted: Bool
    func body(content: Content) -> some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: first ? 12 : 0, bottomLeadingRadius: last ? 12 : 0, bottomTrailingRadius: last ? 12 : 0, topTrailingRadius: first ? 12 : 0)
        content.frame(maxWidth: .infinity, alignment: .leading)
            .background { shape.fill(.quaternary.opacity(0.35)) }
            .background { if highlighted { shape.fill(Theme.accent.opacity(0.14)) } }
            .overlay(alignment: .leading) { if highlighted { Capsule().fill(Theme.accent).frame(width: 3).padding(.vertical, 6).padding(.leading, 3) } }
            .overlay(alignment: .bottom) { if !last { Divider().padding(.leading, 40) } }
    }
}

struct TierHeading: View {
    let model: AppModel, tier: SafetyTier, items: [CleanupItem]
    var highlighted = false
    var body: some View {
        let (title, note, symbol, color): (String, String, String, Color) = switch tier {
        case .safe: ("Safe to clear", "These rebuild themselves. Nothing of yours is lost.", "checkmark.shield.fill", Theme.accent)
        case .review: ("Your call", "Things you may still want. Have a look before you tick.", "eye.fill", .orange)
        case .info: ("Good to know", "Mac Cleaner leaves these alone. Here is what you can do.", "info.circle.fill", .secondary)
        }
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: symbol).font(.title3).foregroundStyle(color).frame(width: 22).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.headline)
                Text(note).font(.callout).foregroundStyle(.secondary)
            }.accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if tier == .safe { SelectAll(model: model, items: items, what: "all \(items.count.formatted()) safe items") }
        }.padding(.top, 8).padding(.bottom, 10)
    }
}

/// Bulk ticking exists for safe items only.
struct SelectAll: View {
    let model: AppModel, items: [CleanupItem], what: String
    var body: some View {
        let all = items.allSatisfy { model.selection.contains($0.id) }
        Button(all ? "Select none" : "Select all") { model.setSelected(items, !all) }
            .buttonStyle(.link).font(.callout).accessibilityLabel(all ? "Unselect \(what)" : "Select \(what)")
    }
}

struct GroupHeader: View {
    let model: AppModel, group: ItemCategory, items: [CleanupItem], isOpen: Bool, canSelect: Bool
    let toggle: () -> Void
    var body: some View {
        let safe = items.filter { $0.tier == .safe && $0.isRemovable }, chosen = model.selected(in: items).count
        HStack(spacing: 10) {
            Button(action: toggle) {
                HStack(spacing: 10) {
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary).rotationEffect(.degrees(isOpen ? 90 : 0)).frame(width: 16)
                    Image(systemName: group.symbol).foregroundStyle(Theme.color(group)).frame(width: 20)
                    Text(group.title).fontWeight(.semibold)
                    Text(countText(items.count, "item") + (chosen > 0 ? ", \(chosen.formatted()) selected" : "")).font(.callout).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }.contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityLabel("\(group.title), \(countText(items.count, "item"))").accessibilityValue(isOpen ? "Open" : "Closed").accessibilityAddTraits(.isHeader)
            if canSelect, safe.count > 1 { SelectAll(model: model, items: safe, what: "all safe items in \(group.title)") }
            SizeText(items.reduce(0) { $0 + $1.weight }).fontWeight(.semibold).foregroundStyle(.secondary).help("Space you would get back, as far as known")
        }.padding(.horizontal, 14).frame(height: 38)
    }
}
