import CleanerCore
import SwiftUI
import UICore

enum AppSort: String, CaseIterable, Identifiable {
    case size = "Biggest first", unused = "Unused longest", name = "Name"
    var id: String { rawValue }
    func apply(_ a: [InstalledApp]) -> [InstalledApp] {
        switch self {
        case .size: a.sorted { ($0.totalSize, $1.name) > ($1.totalSize, $0.name) }
        case .unused: a.sorted { ($0.lastUsed ?? .distantFuture, $1.totalSize) < ($1.lastUsed ?? .distantFuture, $0.totalSize) }
        case .name: a.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }
}

public struct AppsScreen: View {
    enum Pick: Hashable { case orphans, app(String) }
    let model: AppModel
    @State private var pick: Pick?
    @State private var search = ""
    @State private var sort = AppSort.size
    @FocusState private var listFocused: Bool
    public init(model: AppModel) { self.model = model }

    public var body: some View {
        Gate(model: model, value: model.apps, waiting: "Adding up what each app uses…") { inv in
            if inv.apps.isEmpty && inv.orphans.isEmpty {
                ContentUnavailableView("No apps found", systemImage: "app.dashed", description: Text("Apps in your Applications folder would show up here."))
            } else { content(inv) }
        }
    }

    private func content(_ inv: AppInventory) -> some View {
        let shown = sort.apply(inv.apps.filter { search.isEmpty || $0.name.localizedStandardContains(search) || $0.bundleID.localizedStandardContains(search) })
        let showOrphans = !inv.orphans.isEmpty && (search.isEmpty || inv.orphans.contains { $0.matches(search) })
        let stops: [Pick] = (showOrphans ? [.orphans] : []) + shown.map { .app($0.id) }
        // The chosen app may have just been removed or filtered out.
        let current = pick.flatMap { stops.contains($0) ? $0 : nil } ?? stops.first
        return VStack(spacing: 0) {
            ScreenHeader(title: "\(Bytes.string(inv.apps.reduce(0) { $0 + $1.totalSize })) in \(countText(inv.apps.count, "app"))", subtitle: "Each app with the data it keeps out of sight.") {
                SearchField(text: $search); SortMenu(sort: $sort)
            }
            Divider()
            GeometryReader { g in
                HStack(spacing: 0) {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 2) {
                                if showOrphans {
                                    OrphansRow(items: inv.orphans, isPicked: current == .orphans, ticked: model.selected(in: inv.orphans).count) { pick = .orphans }.id(Pick.orphans).padding(.bottom, 6)
                                }
                                ForEach(shown) { a in AppRow(model: model, app: a, isPicked: current == .app(a.id)) { pick = .app(a.id) }.id(Pick.app(a.id)) }
                            }.padding(10)
                        }
                        .overlay { if stops.isEmpty { ContentUnavailableView.search(text: search) } }
                        .focusable(interactions: .edit).focusEffectDisabled().focused($listFocused)
                        .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
                            guard let current, let i = stops.firstIndex(of: current) else { return .ignored }
                            let next = stops[min(stops.count - 1, max(0, i + (press.key == .downArrow ? 1 : -1)))]
                            pick = next; proxy.scrollTo(next); return .handled
                        }
                    }.frame(width: min(340, max(256, g.size.width * 0.38)))
                    Divider()
                    Group {
                        switch current {
                        case .orphans: OrphansDetail(model: model, items: inv.orphans.filter { $0.matches(search) })
                        case .app(let id): if let a = inv.apps.first(where: { $0.id == id }) { AppDetail(model: model, app: a).id(a.id) }
                        case nil: Color.clear
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            SelectionFooter(model: model, items: inv.orphans + inv.apps.flatMap { [$0.bundleItem] + $0.data })
        }
    }
}

// MARK: Left side

private struct PickStyle: ViewModifier {
    let isPicked: Bool
    func body(content: Content) -> some View {
        content.padding(.horizontal, 10).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
            .background(isPicked ? AnyShapeStyle(Theme.accent.opacity(0.16)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 9)).contentShape(.rect)
    }
}

private struct OrphansRow: View {
    let items: [CleanupItem], isPicked: Bool, ticked: Int
    let action: () -> Void
    var body: some View {
        let known = items.reduce(0) { $0 + $1.sizeOnDisk }
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "questionmark.folder.fill").font(.title2).foregroundStyle(.orange).frame(width: 34, height: 34).background(.orange.opacity(0.14), in: .rect(cornerRadius: 8)).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline) { Text("Left behind").fontWeight(.semibold); Spacer(minLength: 4); if known > 0 { SizeText(known).fontWeight(.semibold).fixedSize() } }
                    Text("Data of \(countText(items.count, "removed app"))").font(.caption).foregroundStyle(.secondary)
                    if ticked > 0 { TickedMark(ticked) }
                }
            }.modifier(PickStyle(isPicked: isPicked))
        }
        .buttonStyle(.plain).background(.quaternary.opacity(0.35), in: .rect(cornerRadius: 9))
        .accessibilityLabel("Left behind by removed apps, \(countText(items.count, "item")), \(Bytes.string(known))").accessibilityAddTraits(isPicked ? .isSelected : [])
    }
}

private struct TickedMark: View {
    let n: Int
    init(_ n: Int) { self.n = n }
    var body: some View { Label("\(n) selected", systemImage: "checkmark.square.fill").font(.caption.weight(.medium)).foregroundStyle(.primary) }
}

private struct AppRow: View {
    let model: AppModel, app: InstalledApp, isPicked: Bool
    let action: () -> Void
    var body: some View {
        let data = app.totalSize - app.bundleSize, open = RunningApps.shared.ids.contains(app.bundleID)
        let ticked = model.selected(in: [app.bundleItem] + app.data).count
        Button(action: action) {
            HStack(alignment: .top, spacing: 10) {
                Image(nsImage: Icons.app(app.path)).resizable().frame(width: 34, height: 34).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(app.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                        if app.fromAppStore { Image(systemName: "bag").font(.caption).foregroundStyle(.secondary).help("From the App Store").accessibilityLabel("From the App Store") }
                        Spacer(minLength: 4)
                        SizeText(app.totalSize).fontWeight(.semibold).fixedSize()
                    }
                    Text(data > 0 ? "\(Bytes.string(app.bundleSize)) app, \(Bytes.string(data)) data" : "\(Bytes.string(app.bundleSize)) app").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    if open { HStack(spacing: 4) { Image(systemName: "circle.fill").font(.system(size: 6)).foregroundStyle(.green); Text("Open now") }.font(.caption).foregroundStyle(.secondary) }
                    else if let d = app.lastUsed { Text("Used \(usedText(d))").font(.caption).foregroundStyle(.secondary) }
                    if ticked > 0 { TickedMark(ticked) }
                }
            }.modifier(PickStyle(isPicked: isPicked))
        }
        .buttonStyle(.plain).accessibilityElement(children: .combine).accessibilityAddTraits(isPicked ? .isSelected : [])
    }
}

// MARK: Right side

private struct ItemBox: View {
    let model: AppModel, items: [CleanupItem]
    var showTier = false
    @State private var expanded: Set<String> = []
    var body: some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                VStack(alignment: .leading, spacing: 0) {
                    ItemRow(model: model, item: item, options: .init(showTier: showTier, showCategory: false), isExpanded: expanded.contains(item.id)) { if expanded.remove(item.id) == nil { expanded.insert(item.id) } }
                }.modifier(BoxRow(first: i == 0, last: i == items.count - 1, highlighted: false))
            }
        }
    }
}

private struct OrphansDetail: View {
    let model: AppModel, items: [CleanupItem]
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Left behind by removed apps").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    Text("These apps are gone, but their data is still here. Check for saved games or documents before you remove it.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                AccessNote(model: model, text: "macOS is hiding some app data, so sizes may be missing.").padding(.bottom, -12)
                // Hidden sizes first: a removed game can be the biggest of all.
                ItemBox(model: model, items: ItemSort.size.apply(items.filter { $0.reclaimable == nil }) + ItemSort.size.apply(items.filter { $0.reclaimable != nil }))
            }.padding(Theme.pad)
        }
    }
}

private struct AppDetail: View {
    let model: AppModel, app: InstalledApp
    var body: some View {
        let isOpen = RunningApps.shared.ids.contains(app.bundleID), pieces = [app.bundleItem] + ItemSort.size.apply(app.data)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 14) {
                    Image(nsImage: Icons.app(app.path)).resizable().frame(width: 60, height: 60).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(app.name).font(.title2.weight(.semibold)).lineLimit(2).accessibilityAddTraits(.isHeader)
                        Text("\(Bytes.string(app.totalSize)) in total").foregroundStyle(.secondary)
                        Text(facts(isOpen)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                HStack(spacing: 8) {
                    // Ticks everything, then opens the same confirmation sheet as every other screen.
                    Button { Task { await model.review(pieces.filter(\.isRemovable)) } } label: { Label("Uninstall…", systemImage: "trash") }
                        .disabled(isOpen || !app.bundleItem.isRemovable || model.preparing || model.removing != nil)
                    Button { model.reveal(app.path) } label: { Label("Reveal in Finder", systemImage: "folder") }
                }.labelStyle(.titleAndIcon)
                if isOpen { Note("\(app.name) is open. Quit it before you uninstall it.", symbol: "exclamationmark.circle.fill", color: .orange) }
                else if !app.bundleItem.isRemovable { Note("This app can't be uninstalled here.", symbol: "lock.fill", color: .secondary) }
                VStack(alignment: .leading, spacing: 8) {
                    Text("The app and what it keeps").font(.headline).accessibilityAddTraits(.isHeader)
                    ItemBox(model: model, items: pieces)
                }
                if app.data.isEmpty { Text("No extra data was found for this app.").font(.callout).foregroundStyle(.secondary) }
            }.padding(Theme.pad)
        }
    }
    private func facts(_ isOpen: Bool) -> String {
        var f: [String] = []
        if !app.version.isEmpty { f.append("Version \(app.version)") }
        if app.fromAppStore { f.append("App Store") }
        if isOpen { f.append("Open now") } else if let d = app.lastUsed { f.append("Last used \(usedText(d))") }
        return f.joined(separator: " · ")
    }
}
