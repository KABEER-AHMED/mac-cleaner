import CleanerCore
import SwiftUI
import UICore

public struct HistoryScreen: View {
    let model: AppModel
    @State private var search = ""
    /// The model loads history with a scan; this fills in when the screen is opened before one.
    @State private var early: [HistoryEntry]?
    public init(model: AppModel) { self.model = model }

    private enum Row: Identifiable {
        case day(Date, Int64), entry(HistoryEntry, first: Bool, last: Bool)
        var id: String { switch self { case .day(let d, _): "day\(d.timeIntervalSince1970)"; case .entry(let e, _, _): e.id.uuidString } }
    }

    public var body: some View {
        let all = model.history.isEmpty ? early ?? [] : model.history
        Group {
            if all.isEmpty {
                if early == nil { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
                else { ContentUnavailableView("Nothing removed yet", systemImage: "clock.arrow.circlepath", description: Text("Everything Mac Cleaner removes is written down here.")) }
            } else { list(all) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).neutralTint()
        .task { if model.history.isEmpty { await model.refreshHistory() }; early = [] }
    }

    private func list(_ all: [HistoryEntry]) -> some View {
        let shown = all.filter { search.isEmpty || $0.title.localizedStandardContains(search) || ($0.path ?? "").localizedStandardContains(search) }
        let done = all.filter { $0.status == .done }, bytes = done.reduce(0) { $0 + ($1.bytes ?? 0) }
        let rows = rows(shown)
        return VStack(spacing: 0) {
            ScreenHeader(title: done.isEmpty ? "Nothing removed yet" : "\(countText(done.count, "thing")) removed", subtitle: done.isEmpty ? "Only attempts so far." : bytes > 0 ? "About \(Bytes.string(bytes)) in total. This list stays on your Mac." : "This list stays on your Mac.") {
                SearchField(text: $search)
                Button("Open Trash") { model.openTrash() }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { row in
                        switch row {
                        case .day(let d, let sum):
                            HStack { Text(dayTitle(d)).font(.headline); Spacer(); if sum > 0 { SizeText(sum).font(.callout).foregroundStyle(.secondary) } }
                                .padding(.top, 12).padding(.bottom, 7).accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
                        case .entry(let e, let f, let l): HistoryRow(model: model, entry: e).modifier(BoxRow(first: f, last: l, highlighted: false))
                        }
                    }
                }.padding(.horizontal, Theme.pad).padding(.bottom, Theme.pad)
            }.overlay { if rows.isEmpty { ContentUnavailableView.search(text: search) } }
        }
    }

    private func rows(_ entries: [HistoryEntry]) -> [Row] {
        Dictionary(grouping: entries) { Calendar.current.startOfDay(for: $0.date) }.sorted { $0.key > $1.key }.flatMap { day, list -> [Row] in
            let list = list.sorted { $0.date > $1.date }
            return [.day(day, list.filter { $0.status == .done }.reduce(0) { $0 + ($1.bytes ?? 0) })] + list.enumerated().map { .entry($1, first: $0 == 0, last: $0 == list.count - 1) }
        }
    }
    private func dayTitle(_ d: Date) -> String {
        Calendar.current.isDateInToday(d) ? "Today" : Calendar.current.isDateInYesterday(d) ? "Yesterday" : "\(d.formatted(.dateTime.weekday(.wide))), \(d.formatted(.dateTime.day().month(.wide).year()))"
    }
}

private struct HistoryRow: View {
    let model: AppModel, entry: HistoryEntry
    @State private var inTrash = false
    var body: some View {
        let (status, symbol, color): (String, String, Color) = switch entry.status {
        case .done: ("Removed", "checkmark.circle.fill", Theme.accent)
        case .failed: ("Didn't work", "xmark.circle.fill", .red)
        case .refused: ("Left alone", "hand.raised.fill", .orange)
        case .started: ("Not finished", "questionmark.circle.fill", .orange)
        }
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(color).frame(width: 18).padding(.top, 1).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.title).fontWeight(.medium).lineLimit(2)
                Text([status, how, entry.date.formatted(date: .omitted, time: .shortened)].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                if entry.status == .started { Text("Mac Cleaner stopped before this was finished. Part of it may be gone.").font(.callout) }
                if let m = entry.message, !m.isEmpty { Text(m).font(.callout).textSelection(.enabled).lineLimit(6) }
                if let p = entry.path { Text(p).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled) }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 6) {
                if let b = entry.bytes { SizeText(b).fontWeight(.semibold).foregroundStyle(entry.status == .done ? .primary : .secondary) }
                if inTrash, let t = entry.trashedTo { Button("Show in Trash") { model.reveal(t) }.controlSize(.small).help("Reveal in Finder, so you can put it back") }
            }.fixedSize()
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .task { inTrash = entry.trashedTo.map { FileManager.default.fileExists(atPath: $0) } ?? false }
    }
    private var how: String? {
        switch (entry.status, entry.method) {
        case (.done, .trash): "Moved to the Trash"
        case (.done, .deleteRebuildable): "Deleted for good"
        case (.done, .tool(let c)): "Deleted for good with \(c.program)"
        default: nil
        }
    }
}

private extension ToolCommand {
    var program: String {
        switch self {
        case .deleteSimulatorRuntime, .deleteUnavailableSimulators: "Xcode's tools"
        case .dockerPruneBuildCache, .dockerPruneUnusedImages: "Docker"
        case .ollamaRemove: "Ollama"
        case .condaClean: "conda"
        case .brewCleanup: "Homebrew"
        }
    }
}
