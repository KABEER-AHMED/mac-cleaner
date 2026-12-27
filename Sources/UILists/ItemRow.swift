import CleanerCore
import SwiftUI
import UICore

/// One finding, used by every list. Ticking is the only thing it can do.
struct ItemRow: View {
    struct Options {
        var showTier = true, showCategory = true, fileIcon = false
        /// Replaces the category, e.g. "LM Studio".
        var tag: (@Sendable (CleanupItem) -> String)?
        /// Draws a size bar relative to this many bytes.
        var barMax: Int64?
        var missingLastUsed: String?
    }
    let model: AppModel, item: CleanupItem
    var options = Options()
    let isExpanded: Bool
    let toggleExpanded: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if item.isRemovable {
                Toggle(isOn: Binding { model.selection.contains(item.id) } set: { model.setSelected([item], $0) }) { EmptyView() }
                    .toggleStyle(.checkbox).tint(Theme.accent).labelsHidden().padding(.top, 1)
                    .accessibilityLabel("Select \(item.title), \(item.sizeIsUnknown ? "size unknown" : Bytes.string(item.sizeOnDisk))")
            } else {
                Image(systemName: "info.circle").foregroundStyle(.secondary).frame(width: 16).padding(.top, 1).accessibilityHidden(true)
            }
            Button(action: toggleExpanded) {
                HStack(alignment: .top, spacing: 10) {
                    if options.fileIcon { Image(nsImage: Icons.file(named: item.title)).resizable().frame(width: 28, height: 28).accessibilityHidden(true) }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title).fontWeight(.medium).lineLimit(isExpanded ? nil : 1).truncationMode(.middle).help(item.title)
                        if !item.explanation.isEmpty { Text(item.explanation).font(.callout).foregroundStyle(.secondary).lineLimit(isExpanded ? nil : 2) }
                        if case .manual(let how) = item.method, !how.isEmpty {
                            Label(how, systemImage: "hand.point.right").font(.callout).padding(.top, 1)
                        }
                        meta
                        if let m = options.barMax, m > 0 { bar(Double(item.sizeOnDisk) / Double(m)) }
                    }
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 2) {
                        if item.sizeIsUnknown { Text("Size unknown").foregroundStyle(.secondary) }
                        else { SizeText(item.sizeOnDisk).fontWeight(.semibold) }
                        if let n = item.backNote { Text(n).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.trailing).frame(maxWidth: 124, alignment: .trailing) }
                    }.fixedSize(horizontal: false, vertical: true).layoutPriority(1)
                    // Same width in every row, so the bars can be compared.
                    .frame(minWidth: options.barMax == nil ? nil : 84, alignment: .trailing)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0)).frame(width: 20, height: 18).accessibilityHidden(true)
                }.contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityValue(isExpanded ? "Details shown" : "Details hidden").accessibilityHint("Shows where it is on your Mac")
        }
        .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, isExpanded ? 6 : 10)
        if isExpanded { ItemDetails(model: model, item: item).padding(.leading, 40).padding(.trailing, 14).padding(.bottom, 12) }
    }

    private var metaText: String {
        var parts: [String] = []
        if let t = options.tag { parts.append(t(item)) } else if options.showCategory { parts.append(item.category.title) }
        if let d = item.lastUsed { parts.append("Last used \(usedText(d))") } else if let m = options.missingLastUsed { parts.append(m) }
        if item.isRemovable, RunningApps.shared.blocking(item) == nil, let a = item.blockingApps.first { parts.append("Keep \(a.name) closed while cleaning") }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private var meta: some View {
        let text = metaText, running = item.isRemovable ? RunningApps.shared.blocking(item) : nil
        if options.showTier || !text.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if options.showTier { TierBadge(item.tier).fixedSize() }
                if !text.isEmpty { Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }.padding(.top, 2)
        }
        if let running {
            HStack(spacing: 5) {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange).accessibilityHidden(true)
                Text("Quit \(running.name) first").fontWeight(.medium)
            }.font(.caption).padding(.top, 1)
        }
    }

    private func bar(_ f: Double) -> some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(Theme.color(item.category)).frame(width: max(4, g.size.width * min(1, f)))
            }
        }.frame(height: 5).padding(.top, 5).accessibilityHidden(true)
    }
}

/// Every place an item lives, with a way to look at it in Finder.
struct ItemDetails: View {
    let model: AppModel, item: CleanupItem
    @State private var showAll = false
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if item.isRemovable { Text(item.method.plain).font(.caption).foregroundStyle(.secondary) }
            if case .tool(let c) = item.method { CommandText(c) }
            // One row can hold hundreds of paths; they are built only when asked for.
            ForEach(showAll ? item.paths : Array(item.paths.prefix(20)), id: \.self) { PathLine(model: model, path: $0) }
            if !showAll, item.paths.count > 20 { Button("Show all \(item.paths.count.formatted()) places") { showAll = true }.buttonStyle(.link).font(.caption) }
            if item.paths.isEmpty, !item.isTool { Text("No single folder to show.").font(.caption).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct PathLine: View {
    let model: AppModel, path: String
    var canReveal = true
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(path).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if canReveal {
                Button { model.reveal(path) } label: { Image(systemName: "folder").frame(width: 22, height: 16).contentShape(.rect) }
                    .buttonStyle(.borderless).help("Reveal in Finder").accessibilityLabel("Reveal \((path as NSString).lastPathComponent) in Finder")
            }
        }
    }
}

struct CommandText: View {
    let command: ToolCommand
    init(_ c: ToolCommand) { command = c }
    var body: some View {
        Text(command.displayText).font(.callout.monospaced()).textSelection(.enabled)
            .padding(.horizontal, 8).padding(.vertical, 4).background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 6))
            .accessibilityLabel("Command: \(command.displayText)")
    }
}
