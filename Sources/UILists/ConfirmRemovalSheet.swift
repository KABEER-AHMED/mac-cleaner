import CleanerCore
import SwiftUI
import UICore

/// The last stop before anything is removed. Lists every single path, says what can be undone and what can't.
/// Return and Escape both cancel; removing takes a deliberate click (or Tab and Space).
public struct ConfirmRemovalSheet: View {
    let model: AppModel, plan: RemovalPlan
    private let rows: [Row]
    private let forGood: Back, toTrash: Back, partly: Int
    @State private var expired = false
    @FocusState private var focus: Bool

    private enum Kind { case delete, tool, trash }
    private enum Row: Identifiable {
        case heading(Kind, count: Int), refusedHeading(Int)
        case item(CleanupItem, places: Int), path(String, id: String, last: Bool), command(ToolCommand, id: String), refused(RefusedItem, last: Bool)
        var id: String {
            switch self {
            case .heading(let k, _): "h.\(k)"
            case .refusedHeading: "h.refused"
            case .item(let i, _): "i." + i.id
            case .path(_, let id, _): "p." + id
            case .command(_, let id): "c." + id
            case .refused(let r, _): "r." + r.id
            }
        }
    }

    public init(model: AppModel, plan: RemovalPlan) {
        self.model = model; self.plan = plan
        let items = plan.items, paths = Dictionary(grouping: plan.removals, by: \.item.id), refusedIDs = Set(plan.refused.map(\.item.id))
        let partial = items.filter { refusedIDs.contains($0.id) }
        partly = partial.count
        forGood = Back(plan.permanentItems, isCeiling: partial.contains { $0.method.isPermanent })
        toTrash = Back(plan.trashItems, isCeiling: partial.contains { !$0.method.isPermanent })
        var out: [Row] = []
        func section(_ kind: Kind, _ list: [CleanupItem]) {
            guard !list.isEmpty else { return }
            out.append(.heading(kind, count: list.count))
            for i in list.sorted(by: { ($0.weight, $1.title) > ($1.weight, $0.title) }) {
                let places = (paths[i.id] ?? []).filter { $0.path != nil }
                out.append(.item(i, places: places.count))
                if case .tool(let c) = i.method { out.append(.command(c, id: i.id)) }
                for (n, p) in places.enumerated() { out.append(.path(p.path!, id: p.id, last: n == places.count - 1)) }
            }
        }
        section(.delete, items.filter { $0.method.isPermanent && !$0.isTool })
        section(.tool, items.filter(\.isTool))
        section(.trash, plan.trashItems)
        if !plan.refused.isEmpty {
            out.append(.refusedHeading(plan.refused.count))
            for (n, r) in plan.refused.enumerated() { out.append(.refused(r, last: n == plan.refused.count - 1)) }
        }
        rows = out
    }

    private var isEmpty: Bool { plan.removals.isEmpty }

    public var body: some View {
        VStack(spacing: 0) {
            header.padding(.horizontal, 22).padding(.top, 20).padding(.bottom, 14)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) { ForEach(rows) { view($0) } }.padding(.horizontal, 22).padding(.bottom, 16)
            }.frame(maxHeight: .infinity)
            Divider()
            footer.padding(.horizontal, 22).padding(.vertical, 14)
        }
        .frame(width: 640).frame(minHeight: 340, idealHeight: min(560, max(340, 230 + CGFloat(rows.count) * 36)), maxHeight: 640)
        .task(id: plan.id) {
            expired = false
            // Previews carry an ancient date; real plans run out after a while and must be checked again.
            guard plan.createdAt > .distantPast else { return }
            try? await Task.sleep(for: .seconds(max(0, Remover.planLifetime - Date().timeIntervalSince(plan.createdAt))))
            if !Task.isCancelled { expired = true }
        }
        // Escape works wherever the focus is.
        .background { Button("Cancel", action: cancel).keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true) }
        .interactiveDismissDisabled().neutralTint()
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: isEmpty ? "hand.raised.fill" : forGood.count > 0 ? "exclamationmark.triangle.fill" : "trash.fill")
                .font(.system(size: 26)).foregroundStyle(isEmpty ? .orange : forGood.count > 0 ? .red : Theme.accent).frame(width: 34).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(isEmpty ? "Nothing here can be removed right now" : "Remove \(countText(plan.items.count, "item"))?").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                if isEmpty { Text("The reasons are below.").foregroundStyle(.secondary) }
                if forGood.count > 0 { line(forGood.amount.map { "You get \($0) back. \(undo)" } ?? "How much comes back is known after cleaning. \(undo)") }
                if toTrash.count > 0 { line(toTrash.amount.map { "\(cap($0)) comes back after you empty the Trash." } ?? "Space comes back after you empty the Trash. How much isn't known yet.") }
                if partly > 0 { line("Part of \(countText(partly, "item")) will stay, so you may get less.") }
                if !isEmpty, (model.volume?.localSnapshots ?? 0) > 0 { line("A Time Machine snapshot on this Mac may hold the space for up to a day.") }
                if !isEmpty, !plan.refused.isEmpty { line("\(countText(plan.refused.count, "place")) can't be removed now. See the end of the list.") }
            }
            Spacer(minLength: 8)
            if !isEmpty, let total = Back(plan.items, isCeiling: partly > 0).amount {
                VStack(alignment: .trailing, spacing: 0) {
                    Text(Bytes.string(plan.expectedBytes)).font(.title.weight(.semibold)).monospacedDigit()
                    Text(total.hasSuffix("more") ? "or more, in total" : total.hasPrefix("up") ? "at most, in total" : "expected in total").font(.caption).foregroundStyle(.secondary)
                }.fixedSize().accessibilityElement(children: .combine)
            }
        }
    }
    private var undo: String { toTrash.count > 0 ? "This part can't be undone." : "This can't be undone." }
    private func line(_ t: String) -> some View { Text(t).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
    private func cap(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }

    // MARK: The list

    @ViewBuilder private func view(_ row: Row) -> some View {
        switch row {
        case .heading(let k, let n):
            switch k {
            case .delete: heading("Deleted for good", n, "You can't put these back. Apps make them again when needed.", "xmark.bin.fill", .red)
            case .tool: heading("Deleted for good by their own tool", n, "You can't put these back. Mac Cleaner runs exactly these commands.", "terminal.fill", .red)
            case .trash: heading("Moves to the Trash", n, "You can put these back until you empty the Trash.", "trash.fill", Theme.accent)
            }
        case .refusedHeading(let n):
            HStack(alignment: .center) {
                heading("Will be left alone", n, "Mac Cleaner won't touch these, and here is why.", "hand.raised.fill", .orange)
                Button("Check Again") { recheck() }.disabled(model.preparing).help("Do this after you quit an app").padding(.top, 14)
            }
        case .item(let i, let places):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(i.title).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
                if places > 1 { Text(countText(places, "place")).font(.caption).foregroundStyle(.secondary) }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 0) {
                    if i.sizeIsUnknown { Text("Size unknown").foregroundStyle(.secondary) } else { SizeText(i.sizeOnDisk) }
                    if let n = i.backNote { Text(n).font(.caption).foregroundStyle(.secondary) }
                }.fixedSize()
            }.padding(.leading, 32).padding(.top, 9).padding(.bottom, 2).accessibilityElement(children: .combine)
        case .path(let p, _, _): PathLine(model: model, path: p).padding(.leading, 32).padding(.vertical, 1)
        case .command(let c, _): CommandText(c).padding(.leading, 32).padding(.vertical, 3)
        case .refused(let r, _):
            VStack(alignment: .leading, spacing: 2) {
                Text(r.item.title).fontWeight(.medium)
                Text(r.reason).textSelection(.enabled)
                if let p = r.path { PathLine(model: model, path: p) }
            }.fixedSize(horizontal: false, vertical: true).padding(.leading, 32).padding(.top, 9)
        }
    }
    private func heading(_ title: String, _ n: Int, _ note: String, _ symbol: String, _ color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(color).frame(width: 22).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("\(title) (\(n.formatted()))").font(.headline)
                Text(note).font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }.padding(.top, 16).accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }

    // MARK: Buttons

    private var footer: some View {
        HStack(spacing: 10) {
            if expired { Text("This list is too old to use.").font(.callout).foregroundStyle(.secondary) }
            Spacer(minLength: 0)
            // The default button, so Return can never remove anything.
            Button(isEmpty ? "Close" : "Cancel", action: cancel).keyboardShortcut(.defaultAction).focused($focus)
            if expired { Button("Check Again") { recheck() }.disabled(model.preparing) }
            else if !isEmpty {
                Button(role: forGood.count > 0 ? .destructive : nil) { Task { await model.confirm(plan) } } label: { Text(actionTitle).foregroundStyle(forGood.count > 0 ? AnyShapeStyle(.red) : AnyShapeStyle(.primary)) }
                    .disabled(model.removing != nil)
            }
        }.controlSize(.large).defaultFocus($focus, true)
    }

    /// Says exactly what the click does: "Delete 3 for good (24.6 GB) and move 5 to the Trash (31 GB)".
    private var actionTitle: String {
        func part(_ b: Back, _ s: String) -> String { b.amount.map { "\(s) (\($0))" } ?? s }
        let d = part(forGood, "\(forGood.count.formatted()) for good"), t = part(toTrash, "\(toTrash.count.formatted()) to the Trash")
        if toTrash.count == 0 { return "Delete \(d)" }
        if forGood.count == 0 { return "Move \(t)" }
        return "Delete \(d) and move \(t)"
    }

    private func cancel() { model.pendingPlan = nil }
    private func recheck() {
        var seen = Set<String>()
        let all = (plan.items + plan.refused.map(\.item)).filter { seen.insert($0.id).inserted }
        Task { await model.review(all) }
    }
}
