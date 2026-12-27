import CleanerCore
import SwiftUI
import UICore

/// Hidden unless something is being removed or was just removed.
public struct RemovalStatusBar: View {
    let model: AppModel
    @State private var showFailures = false
    public init(model: AppModel) { self.model = model }

    public var body: some View {
        if let r = model.removing { bar { progress(r) } }
        else if let report = model.lastReport { bar { result(report) } }
    }

    private func bar(@ViewBuilder _ content: () -> some View) -> some View {
        content().padding(.horizontal, Theme.pad).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
            .background(.bar).overlay(alignment: .top) { Divider() }.neutralTint()
    }

    private func progress(_ r: (done: Int, total: Int, title: String)) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                Text(r.title.isEmpty ? "Starting…" : "Removing \(min(r.done + 1, r.total).formatted()) of \(r.total.formatted()): \(r.title)").fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                ProgressView(value: Double(r.done), total: Double(max(1, r.total))).tint(Theme.accent).accessibilityLabel("Removing")
                Text("Keep Mac Cleaner open until this is done.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func result(_ report: RemovalReport) -> some View {
        let failed = report.outcomes.filter { !$0.succeeded }, removed = report.removedItemIDs.count
        let trashed = report.outcomes.contains { $0.succeeded && $0.item.method == .trash }
        let deleted = report.outcomes.contains { $0.succeeded && $0.item.method.isPermanent }
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: failed.isEmpty && removed > 0 ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .font(.title2).foregroundStyle(failed.isEmpty && removed > 0 ? Theme.accent : .orange).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(headline(report, removed: removed, failed: failed)).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                    if let f = model.freeBeforeAfter { Text(space(f, trashed: trashed, deleted: deleted)).font(.callout).foregroundStyle(.secondary).monospacedDigit().fixedSize(horizontal: false, vertical: true) }
                }.accessibilityElement(children: .combine)
                Spacer(minLength: 8)
                if !failed.isEmpty { Button(showFailures ? "Hide Reasons" : "Show Reasons") { showFailures.toggle() } }
                if trashed { Button("Open Trash") { model.openTrash() } }
                Button { model.lastReport = nil } label: { Image(systemName: "xmark").frame(width: 20, height: 20).contentShape(.rect) }
                    .buttonStyle(.borderless).help("Dismiss").accessibilityLabel("Dismiss")
            }
            if showFailures, !failed.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(failed) { o in
                            VStack(alignment: .leading, spacing: 1) {
                                Text(o.item.title).fontWeight(.medium)
                                Text(o.message ?? "It couldn't be removed.").textSelection(.enabled)
                                if let p = o.path { Text(p).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled) }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }.padding(12)
                }.frame(height: min(170, CGFloat(failed.count) * 58 + 24)).background(.quaternary.opacity(0.35), in: .rect(cornerRadius: 10))
            }
        }
    }

    private func headline(_ report: RemovalReport, removed: Int, failed: [RemovalOutcome]) -> String {
        let failedItems = Set(failed.map(\.item.id)).count
        let only = report.outcomes.first { $0.succeeded }?.item.title ?? ""
        let good = removed == 1 ? "Removed \(only)" : "Removed \(countText(removed, "item"))"
        if failedItems == 0 { return removed == 0 ? "Nothing was removed" : good }
        // "Not fully" because some places of an item may already be gone.
        let partly = failed.contains { f in report.outcomes.contains { $0.succeeded && $0.item.id == f.item.id } }
        let bad = "\(countText(failedItems, "item")) \(partly ? "not fully removed" : "couldn't be removed")"
        return removed == 0 ? bad : "Removed \(countText(removed, "item")), \(bad)"
    }

    private func space(_ f: (before: Int64, after: Int64), trashed: Bool, deleted: Bool) -> String {
        let gain = f.after - f.before
        var s = gain >= 1_000_000 ? "Free space went from \(Bytes.string(f.before)) to \(Bytes.string(f.after)), \(Bytes.string(gain)) more." : "Free space was \(Bytes.string(f.before)) and is now \(Bytes.string(f.after))."
        if deleted, gain < 1_000_000 { s += (model.volume?.localSnapshots ?? 0) > 0 ? " A Time Machine snapshot on this Mac may hold the space for up to a day." : " macOS can take a moment to show the change." }
        if trashed { s += " More comes back when you empty the Trash." }
        return s
    }
}
