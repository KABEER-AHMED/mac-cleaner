import CleanerCore
import SwiftUI
import UICore

public struct FilesScreen: View {
    public enum Tab: String, CaseIterable, Identifiable, Sendable { case large = "Large files", duplicates = "Duplicates"; public var id: String { rawValue } }
    let model: AppModel
    @State private var tab: Tab
    public init(model: AppModel, tab: Tab = .large) { self.model = model; _tab = State(initialValue: tab) }

    public var body: some View {
        VStack(spacing: 0) {
            Picker("Show", selection: $tab) { ForEach(Tab.allCases) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented).labelsHidden().frame(width: 260).padding(.top, 12).accessibilityLabel("Show")
            switch tab {
            case .large: large
            case .duplicates: DuplicatesView(model: model)
            }
        }
    }

    private var large: some View {
        Gate(model: model, value: model.largeFiles, waiting: "Looking for large files…") { items in
            if items.isEmpty {
                ContentUnavailableView("No large files", systemImage: "doc", description: Text("Big films, archives and installers would show up here."))
            } else {
                ItemList(model: model, items: items, grouping: .flat, options: .init(showTier: false, showCategory: false, fileIcon: true),
                         title: "\(Bytes.string(items.reduce(0) { $0 + $1.sizeOnDisk })) in \(countText(items.count, "large file"))",
                         subtitle: "Your own files. They go to the Trash, so you can put them back.") { EmptyView() }
            }
        }
    }
}

private struct DuplicatesView: View {
    let model: AppModel
    @State private var search = ""
    @State private var limit = 0

    var body: some View {
        // Duplicates are looked for on demand, so the usual states only matter until a scan exists.
        Gate(model: model, value: model.scan != nil && model.phase == .ready ? model.scan : nil, waiting: "Getting ready…") { _ in
            if let p = model.duplicateProgress { progress(p) }
            else if let g = model.duplicates { if g.isEmpty { none } else { list(g) } }
            else { start }
        }
    }

    private var start: some View {
        ContentUnavailableView {
            Label(model.duplicateError == nil ? "Find duplicate files" : "The search didn't finish", systemImage: model.duplicateError == nil ? "doc.on.doc" : "exclamationmark.triangle")
        } description: {
            Text(model.duplicateError ?? "Mac Cleaner compares your files byte by byte. One copy is always kept. This can take a few minutes.")
        } actions: {
            Button("Find Duplicates") { Task { await model.findDuplicates() } }.buttonStyle(.borderedProminent).controlSize(.large).tint(Theme.accent)
        }
    }
    private var none: some View {
        ContentUnavailableView("No duplicates found", systemImage: "checkmark.circle", description: Text("Every file that was compared is one of a kind."))
    }
    private func progress(_ p: (fraction: Double, text: String)) -> some View {
        VStack(spacing: 10) {
            Text("Comparing files…").font(.title3.weight(.semibold))
            ProgressView(value: min(1, max(0, p.fraction))).frame(width: 300).tint(Theme.accent).accessibilityLabel("Comparing files")
            Text(p.text).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).frame(maxWidth: 420)
            Text("\(Int(min(1, max(0, p.fraction)) * 100))%").monospacedDigit().foregroundStyle(.secondary)
        }.padding(Theme.pad)
    }

    private func list(_ groups: [DuplicateGroup]) -> some View {
        let shown = groups.filter { search.isEmpty || $0.keep.localizedStandardContains(search) || $0.extras.contains { $0.matches(search) } }.sorted { ($0.wasted, $1.id) > ($1.wasted, $0.id) }
        let extras = groups.flatMap(\.extras)
        return VStack(spacing: 0) {
            ScreenHeader(title: "\(Bytes.string(groups.reduce(0) { $0 + $1.wasted })) in extra copies", subtitle: "\(countText(groups.count, "file")) with exact copies. The copy marked Kept always stays.") { SearchField(text: $search) }
            ScrollView {
                LazyVStack(spacing: 14) {
                    ForEach(shown) { DuplicateCard(model: model, group: $0) }
                }.padding(.horizontal, Theme.pad).padding(.bottom, 14)
            }.overlay { if shown.isEmpty { ContentUnavailableView.search(text: search) } }
            SelectionFooter(model: model, items: extras)
        }
    }
}

private struct DuplicateCard: View {
    let model: AppModel, group: DuplicateGroup
    @State private var expanded: Set<String> = []
    var body: some View {
        let name = (group.keep as NSString).lastPathComponent, all = group.extras.allSatisfy { model.selection.contains($0.id) }
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(nsImage: Icons.file(named: name)).resizable().frame(width: 24, height: 24).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    Text(name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle).help(name)
                    Text("\(group.extras.count + 1) copies, \(Bytes.string(group.fileSize)) each").font(.caption).foregroundStyle(.secondary)
                }.accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                if group.extras.count > 1 { Button(all ? "Select none" : "Select extra copies") { model.setSelected(group.extras, !all) }.buttonStyle(.link).font(.callout) }
            }.padding(.horizontal, 14).padding(.vertical, 9).modifier(BoxRow(first: true, last: false, highlighted: false))

            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "lock.fill").foregroundStyle(Theme.accent).frame(width: 16).accessibilityHidden(true)
                Text("Kept").font(.caption.weight(.semibold)).padding(.horizontal, 7).padding(.vertical, 2).background(Theme.accent.opacity(0.18), in: .capsule)
                PathLine(model: model, path: group.keep)
            }.padding(.horizontal, 14).padding(.vertical, 9).modifier(BoxRow(first: false, last: false, highlighted: false))

            ForEach(Array(group.extras.enumerated()), id: \.element.id) { i, item in
                VStack(alignment: .leading, spacing: 0) {
                    ItemRow(model: model, item: item, options: .init(showTier: false, showCategory: false), isExpanded: expanded.contains(item.id)) { if expanded.remove(item.id) == nil { expanded.insert(item.id) } }
                }.modifier(BoxRow(first: false, last: i == group.extras.count - 1, highlighted: false))
            }
        }
    }
}
