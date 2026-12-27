import CleanerCore
import SwiftUI
import UICore

struct ExplorerView: View {
    let model: AppModel
    let state: MainState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            PathBar(state: state).padding(.horizontal, 16).padding(.vertical, 10)
            Divider()
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    map.padding(10)
                    Divider()
                    DetailBar(state: state).padding(.horizontal, 16).frame(height: 58)
                }
                Divider()
                FolderList(model: model, state: state).frame(width: 276)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: state.stamp)
    }

    private var map: some View {
        GeometryReader { geo in
            if state.listing.total == 0, state.listing.denied.isEmpty {
                ContentUnavailableView("Nothing here takes up space", systemImage: "folder", description: Text("This folder is empty."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                TreemapView(model: model, state: state, tiles: state.tiles(geo.size), size: geo.size)
                    .id(state.stamp)
                    .transition(reduceMotion ? .identity : .opacity.combined(with: .scale(scale: 0.985)))
            }
        }
    }
}

private struct TreemapView: View {
    let model: AppModel, state: MainState, tiles: [Tile], size: CGSize

    var body: some View {
        TreemapCanvas(tiles: tiles, stamp: stamp)
            .equatable()
            .overlay(alignment: .topLeading) { Highlight(state: state, tiles: tiles) }
            .contentShape(.rect)
            .onContinuousHover { phase in
                if case .active(let p) = phase {
                    let t = Treemap.hit(p, tiles)
                    if t?.id != state.hover?.id { state.hover = t }
                    if t?.id != state.target?.id { state.target = t }
                } else { state.hover = nil }
            }
            .onTapGesture(coordinateSpace: .local) { p in if let t = Treemap.hit(p, tiles) { state.click(t) } }
            .contextMenu { if let t = state.target, let e = t.entry { EntryMenu(model: model, state: state, entry: e, holder: t.trail.last) } }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Map of \(state.here.map(title) ?? "folder"), \(Bytes.string(state.listing.total))")
            .accessibilityChildren {
                ForEach(tiles.filter { $0.level == 0 }.prefix(40)) { t in
                    Button("\(t.title), \(t.sizeLabel)") { state.click(t) }
                }
            }
    }
    private var stamp: Int { var h = Hasher(); h.combine(state.stamp); h.combine(size.width); h.combine(size.height); return h.finalize() }
}

@MainActor private func title(_ n: DirNode) -> String { n.parent == nil ? "This Mac" : n.name }

/// The outline follows the pointer and the list selection, without touching the map underneath.
private struct Highlight: View {
    let state: MainState, tiles: [Tile]
    var body: some View {
        ZStack(alignment: .topLeading) {
            if let id = state.selectedID, let t = tiles.first(where: { $0.level == 0 && $0.id == id }) { outline(t, .primary, 2.5) }
            if let t = state.hover { outline(t, .primary.opacity(0.75), 1.5) }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
    private func outline(_ t: Tile, _ c: Color, _ w: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: min(t.level == 0 ? 7 : 4, t.rect.width / 4, t.rect.height / 4)).strokeBorder(c, lineWidth: w)
            .frame(width: t.rect.width, height: t.rect.height).offset(x: t.rect.minX, y: t.rect.minY)
    }
}

private struct PathBar: View {
    let state: MainState
    var body: some View {
        HStack(spacing: 12) {
            ControlGroup {
                Button("Back", systemImage: "chevron.left") { state.back() }.disabled(!state.canGoBack).keyboardShortcut("[")
                Button("Forward", systemImage: "chevron.right") { state.forward() }.disabled(!state.canGoForward).keyboardShortcut("]")
                Button("Enclosing Folder", systemImage: "arrow.up") { state.up() }.disabled(!state.canGoUp).keyboardShortcut(.upArrow)
            }
            .labelStyle(.iconOnly).fixedSize().help("Back ⌘[   Forward ⌘]   Up ⌘↑")
            ViewThatFits(in: .horizontal) { crumbs(last: 99); crumbs(last: 4); crumbs(last: 3); crumbs(last: 2); crumbs(last: 1) }
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(Bytes.string(state.listing.total)).font(.title3.weight(.semibold)).monospacedDigit().fixedSize()
                .accessibilityLabel("This folder: \(Bytes.string(state.listing.total))")
        }
    }

    private func crumbs(last n: Int) -> some View {
        let trail = Array(state.trail.enumerated())
        let tail = trail.dropFirst().suffix(n), hidden = trail.dropFirst().dropLast(tail.count)
        return HStack(spacing: 5) {
            if let root = state.trail.first { crumb(root, isLast: state.trail.count == 1, symbol: "internaldrive") }
            if !hidden.isEmpty {
                separator
                Menu { ForEach(hidden, id: \.offset) { _, d in Button(d.name) { state.open(d) } } } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel("Folders in between")
            }
            ForEach(tail, id: \.offset) { i, d in separator; crumb(d, isLast: i == state.trail.count - 1, symbol: nil) }
        }
    }
    private var separator: some View { Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true) }
    private func crumb(_ d: DirNode, isLast: Bool, symbol: String?) -> some View {
        Button { state.open(d) } label: {
            HStack(spacing: 5) { if let symbol { Image(systemName: symbol) }; Text(title(d)).lineLimit(1) }
                .fontWeight(isLast ? .semibold : .regular).foregroundStyle(isLast ? .primary : .secondary).contentShape(.rect)
        }.buttonStyle(.plain).allowsHitTesting(!isLast)
    }
}

/// Facts about whatever is under the pointer; otherwise the picked item, otherwise the folder on screen.
private struct DetailBar: View {
    let state: MainState
    var body: some View {
        let picked = state.hover == nil ? state.selectedID.flatMap { id in (state.listing.entries + state.listing.denied).first { $0.id == id } } : nil
        HStack(spacing: 18) {
            if let t = state.hover {
                if let e = t.entry { facts(e, holder: t.trail.last, share: parentTotal(t)) }
                else {
                    name(t.title, t.isDenied ? "Without Full Disk Access, their size isn't known." : "Too small to draw. All of them are counted.", t.isDenied ? "lock" : "square.stack.3d.up")
                    if !t.isDenied { fact("Size", t.sizeLabel) }
                }
            } else if let e = picked { facts(e, holder: state.here, share: state.listing.total) }
            else { KindLegend(state: state) }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func parentTotal(_ t: Tile) -> Int64 { t.level == 0 ? state.listing.total : t.trail.last?.totalAllocated ?? 0 }

    @ViewBuilder private func facts(_ e: FolderEntry, holder: DirNode?, share: Int64) -> some View {
        name(e.name, subtitle(e, holder), e.symbol)
        if e.isDenied, e.bytes == 0 { fact("Size", "Can't be read") } else {
            fact("Size", Bytes.string(e.bytes))
            if share > 0 { fact("Of its folder", (Double(e.bytes) / Double(share)).formatted(.percent.precision(.fractionLength(0...1)))) }
            if case .folder = e.content { fact("Files", e.files.formatted()) }
            if e.modified > 0 { fact("Modified", Date(timeIntervalSince1970: TimeInterval(e.modified)).formatted(date: .abbreviated, time: .omitted)) }
        }
    }
    private func subtitle(_ e: FolderEntry, _ holder: DirNode?) -> String {
        if case .hidden = e.content { return "In use, but macOS won't show what is inside." }
        return state.path(e, in: holder) ?? "Counted together because each one is small."
    }
    private func name(_ title: String, _ sub: String, _ symbol: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.title3).foregroundStyle(.secondary).frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                Text(sub).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }
    private func fact(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).monospacedDigit()
        }.fixedSize().accessibilityElement(children: .combine)
    }
}

/// Names the colours that are on screen.
private struct KindLegend: View {
    let state: MainState
    var body: some View {
        ViewThatFits(in: .horizontal) {
            VStack(alignment: .leading, spacing: 5) { row(state.kinds, 14, .callout); hint }
            VStack(alignment: .leading, spacing: 5) { row(state.kinds, 10, .caption); hint }
            VStack(alignment: .leading, spacing: 5) { row(state.kinds.prefix(4), 10, .caption); row(state.kinds.dropFirst(4), 10, .caption) }
        }
    }
    private var hint: some View { Text("Click a folder to go in. Right-click for more.").font(.caption).foregroundStyle(.secondary).lineLimit(1) }
    private func row(_ kinds: some RandomAccessCollection<DiskKind>, _ gap: CGFloat, _ font: Font) -> some View {
        HStack(spacing: gap) {
            ForEach(Array(kinds)) { k in
                HStack(spacing: 5) {
                    KindFill(kind: k, spacing: 4).opacity(k.isHatched ? 1 : 0.75).frame(width: 10, height: 10).clipShape(.rect(cornerRadius: 3))
                    Text(k.title).fixedSize()
                }
            }
        }.font(font).foregroundStyle(.secondary)
    }
}

private struct FolderList: View {
    let model: AppModel
    @Bindable var state: MainState

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(Plural.of(count, "item", "items")).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Picker("Sort by", selection: $state.sort) { ForEach(EntrySort.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.menu).labelsHidden().buttonStyle(.borderless).fixedSize().accessibilityLabel("Sort by")
            }.font(.callout).padding(.horizontal, 16).padding(.vertical, 7)
            Divider()
            ScrollViewReader { scroll in
                List(selection: $state.selectedID) {
                    ForEach(state.sortedEntries) { EntryRow(entry: $0, total: state.listing.total).tag($0.id) }
                    if state.listing.foldedCount > 0 {
                        LabeledContent(Plural.of(state.listing.foldedCount, "smaller item", "smaller items"), value: Bytes.string(state.listing.foldedBytes))
                            .foregroundStyle(.secondary).selectionDisabled()
                    }
                    if !state.listing.denied.isEmpty {
                        Section("Can't be read") {
                            ForEach(state.listing.denied.prefix(200)) { EntryRow(entry: $0, total: 0).tag($0.id) }
                            if state.listing.denied.count > 200 { Text("and \((state.listing.denied.count - 200).formatted()) more").foregroundStyle(.secondary).selectionDisabled() }
                        }
                    }
                }
                .listStyle(.inset).scrollContentBackground(.hidden)
                .contextMenu(forSelectionType: String.self) { ids in
                    if let e = entry(ids.first) { EntryMenu(model: model, state: state, entry: e, holder: state.here) }
                } primaryAction: { ids in if let e = entry(ids.first) { state.open(e) } }
                .onKeyPress(.rightArrow) { act { if let e = entry(state.selectedID) { state.open(e) } } }
                .onKeyPress(.leftArrow) { act { state.up() } }
                .onKeyPress(.delete) { act { state.up() } }
                .onChange(of: state.selectedID) { _, id in if let id { scroll.scrollTo(id) } }
                .accessibilityLabel("Contents, \(state.sort.rawValue) order")
            }
        }
    }
    private var count: Int { state.listing.entries.reduce(0) { $0 + ($1.isReal ? 1 : 0) } + state.listing.foldedCount + state.listing.denied.count + (state.here?.smallFilesCount ?? 0) }
    private func act(_ f: () -> Void) -> KeyPress.Result { f(); return .handled }
    private func entry(_ id: String?) -> FolderEntry? { id.flatMap { id in (state.listing.entries + state.listing.denied).first { $0.id == id } } }
}

private extension FolderEntry {
    var symbol: String {
        switch content {
        case .folder(let n): n.access == .denied ? "lock" : n.access == .otherVolume ? "externaldrive" : name.hasSuffix(".app") ? "app" : "folder"
        case .file: "doc"
        case .smallFiles: "doc.on.doc"
        case .hidden: "eye.slash"
        }
    }
    var note: String? {
        guard let n = node else { return nil }
        if n.access == .otherVolume { return "Another disk, not counted here" }
        if n.access == .ok, n.deniedCount > 0 { return "\(Plural.of(n.deniedCount, "folder", "folders")) inside can't be read, so this may be bigger" }
        return nil
    }
}

private struct EntryRow: View {
    let entry: FolderEntry, total: Int64
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: entry.symbol).foregroundStyle(.secondary).frame(width: 18)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(entry.name).lineLimit(1).truncationMode(.middle)
                    if entry.note != nil { Image(systemName: "lock").font(.caption2).foregroundStyle(.secondary) }
                    Spacer(minLength: 4)
                    if !entry.isDenied || entry.bytes > 0 { SizeText(entry.bytes).foregroundStyle(.secondary).fixedSize() }
                }
                if total > 0 {
                    GeometryReader { g in
                        Capsule().fill(.quaternary)
                        Capsule().fill(.secondary).frame(width: max(2, g.size.width * CGFloat(Double(entry.bytes) / Double(total))))
                    }.frame(height: 3)
                }
            }
        }
        .padding(.vertical, 3).help(entry.note ?? entry.name)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(entry.name), \(entry.isDenied && entry.bytes == 0 ? "can't be read" : Bytes.string(entry.bytes))")
        .accessibilityHint(entry.note ?? "")
    }
}

/// Right-click menu. There is no way to remove anything from here.
private struct EntryMenu: View {
    let model: AppModel, state: MainState, entry: FolderEntry, holder: DirNode?
    var body: some View {
        if entry.canOpen { Button("Open", systemImage: "arrow.down.right.square") { state.open(entry) } }
        if let path = state.path(entry, in: holder) {
            Button("Reveal in Finder", systemImage: "finder") { model.reveal(path) }
            Button("Copy Path", systemImage: "document.on.document") { copyToClipboard(path) }
            if let f = state.finding(covering: path, in: model.allItems) {
                Divider()
                Button("Show in \(f.home.title)", systemImage: f.home.symbol) { model.screen = f.home }
            }
        }
        if case .hidden = entry.content { Button("Open Full Disk Access Settings") { model.openFullDiskAccessSettings() } }
    }
}
