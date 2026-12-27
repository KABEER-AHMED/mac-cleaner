import CleanerCore
import SwiftUI
import UICore

struct OverviewView: View {
    let model: AppModel
    @Bindable var state: MainState
    let scan: ScanResult
    /// Access was granted after this scan ran.
    let accessIsNew: Bool
    @State private var explained: DiskKind?
    @State private var width: CGFloat = 900

    private var fullAccess: Bool { model.hasFullDiskAccess == true }

    var body: some View {
        let o = state.overview(of: scan), disk = o.breakdown
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header(disk)
                if model.scanIsStale { Notice(symbol: "clock.arrow.circlepath", text: "These sizes are from before your last clean-up.", action: "Scan Again") { await model.startScan() } }
                else if accessIsNew { Notice(symbol: "lock.open", text: "Full Disk Access is on. Scan again to see what was hidden.", action: "Scan Again") { await model.startScan() } }
                if let t = trashBytes, t > 500_000_000 { Notice(symbol: "trash", text: "Your Trash holds \(Bytes.string(t)). The space comes back when you empty it.", action: "Open Trash") { model.openTrash() } }
                VStack(alignment: .leading, spacing: 16) {
                    DiskBar(disk: disk, fullAccess: fullAccess, hovered: $state.hoveredKind, pick: pick).zIndex(1)
                    legend(disk)
                }.zIndex(1)
                if width > 720 {
                    HStack(alignment: .top, spacing: 16) { getBack; folders(o.folders) }.fixedSize(horizontal: false, vertical: true)
                } else { getBack; folders(o.folders) }
                findings
            }
            .padding(24).frame(maxWidth: 1180).frame(maxWidth: .infinity)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    // MARK: Disk

    private func header(_ d: DiskBreakdown) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(Bytes.string(d.used)) used").font(.system(size: 30, weight: .semibold)).monospacedDigit()
                Text("\(Bytes.string(d[.free])) free of \(Bytes.string(d.total))").font(.title3).foregroundStyle(.secondary).monospacedDigit()
            }.accessibilityElement(children: .combine)
            Spacer()
            TimelineView(.everyMinute) { _ in
                Text(-scan.startedAt.timeIntervalSinceNow < 60 ? "Scanned just now" : "Scanned \(scan.startedAt.formatted(.relative(presentation: .named)))").font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func legend(_ d: DiskBreakdown) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 205), spacing: 0)], alignment: .leading, spacing: 2) {
            ForEach(d.parts.filter { $0.bytes > 0 }) { p in
                LegendRow(part: p, dimmed: state.hoveredKind != nil && state.hoveredKind != p.kind, goes: destination(p.kind) != nil) { pick(p.kind) }
                    .onHover { if $0 { state.hoveredKind = p.kind } else if state.hoveredKind == p.kind { state.hoveredKind = nil } }
                    .help(p.kind.explanation(fullAccess: fullAccess))
                    .popover(isPresented: Binding { explained == p.kind } set: { if !$0 { explained = nil } }, arrowEdge: .bottom) { explainer(p) }
            }
        }.padding(.horizontal, -8)
    }

    private func explainer(_ p: DiskBreakdown.Part) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(p.kind.title) · \(Bytes.string(p.bytes))").font(.headline)
            Text(p.kind.explanation(fullAccess: fullAccess)).fixedSize(horizontal: false, vertical: true)
            if p.kind == .hidden, !fullAccess {
                if !scan.deniedPaths.isEmpty { Text("\(Plural.of(scan.deniedPaths.count, "folder", "folders")) couldn't be opened.").foregroundStyle(.secondary) }
                Button("Open Settings") { model.openFullDiskAccessSettings() }.buttonStyle(.borderedProminent)
            }
        }.padding(16).frame(width: 300, alignment: .leading)
    }

    private func destination(_ k: DiskKind) -> (() -> Void)? {
        func explore(_ path: String?) -> () -> Void { {
            state.adopt(scan)
            if let n = path.flatMap({ scan.node(atPath: $0) }) ?? (path == nil ? scan.root : nil) { state.open(n) }
            model.screen = .explorer
        } }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        switch k {
        case .apps: return { model.screen = .apps }
        case .developer: return { model.screen = .developer }
        case .aiModels: return { model.screen = .aiModels }
        case .userFiles: return explore(home)
        case .appData: return explore(home + "/Library")
        case .other: return explore(nil)
        case .macOS, .swap, .hidden, .free: return nil
        }
    }
    private func pick(_ k: DiskKind) { if let go = destination(k) { go() } else { explained = k } }

    // MARK: Cards

    private var getBack: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                if model.cleanup == nil || model.apps == nil {
                    Text("You can get back").font(.headline)
                    HStack(spacing: 10) { ProgressView().controlSize(.small); Text("Working out what can go…").foregroundStyle(.secondary) }
                } else {
                    let s = state.summary(model.findings)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Safe to clear now").font(.headline)
                        Text(Bytes.short(s.safe)).font(.system(size: 34, weight: .semibold)).monospacedDigit()
                    }.accessibilityElement(children: .combine)
                    Text("These things rebuild themselves. Nothing of yours is lost.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    tierRow(.review, s.review, "Up to this much more: AI models, old data and other things only you can judge.")
                    if s.unknownCount > 0 {
                        Text("Plus \(Plural.of(s.unknownCount, "item", "items")) whose size is only known after cleaning.").font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    HStack(spacing: 12) {
                        Button("Go to Clean Up") { model.screen = .cleanup }.buttonStyle(.borderedProminent).controlSize(.large)
                        Text("Nothing goes until you confirm.").font(.callout).foregroundStyle(.secondary)
                    }
                }
            }.frame(maxHeight: .infinity, alignment: .top)
        }
    }
    private func tierRow(_ t: SafetyTier, _ bytes: Int64, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            TierBadge(t).fixedSize().frame(width: 92, alignment: .leading)
            Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            SizeText(bytes).fontWeight(.semibold).fixedSize()
        }.accessibilityElement(children: .combine)
    }

    private func folders(_ list: [DirNode]) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                Text("Biggest folders").font(.headline)
                let top = max(1, list.first?.totalAllocated ?? 1)
                VStack(spacing: 0) {
                    ForEach(list, id: \.self.id) { n in
                        RowButton { state.adopt(scan); state.open(n); model.screen = .explorer } label: {
                            VStack(spacing: 5) {
                                HStack(spacing: 6) {
                                    Text(plainName(n) ?? n.name).lineLimit(1).truncationMode(.middle)
                                    Text(plainName(n) == nil ? near(n) : "").font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).layoutPriority(-1)
                                    Spacer(minLength: 8)
                                    SizeText(n.totalAllocated).foregroundStyle(.secondary).fixedSize()
                                }
                                GeometryReader { g in
                                    Capsule().fill(Theme.accent.opacity(0.75)).frame(width: max(3, g.size.width * CGFloat(Double(n.totalAllocated) / Double(top))))
                                }.frame(height: 4)
                            }
                        }.help(scan.path(of: n)).accessibilityLabel("\(plainName(n) ?? n.name), \(Bytes.string(n.totalAllocated)). Show in Explorer")
                    }
                }.padding(.horizontal, -8)
            }.frame(maxHeight: .infinity, alignment: .top)
        }
    }
    private var trashBytes: Int64? { scan.node(atPath: FileManager.default.homeDirectoryForCurrentUser.path + "/.Trash")?.totalAllocated }
    /// Some of the biggest folders have names that say nothing.
    private func plainName(_ n: DirNode) -> String? {
        let p = scan.path(of: n)
        let known = [("/com.docker.docker/Data/vms/0/data", "Docker's disk"), ("/.cache/huggingface/hub/blobs", "Hugging Face models"), ("/.cache/huggingface/hub", "Hugging Face models"),
                     ("/com_apple_MobileAsset_iOSSimulatorRuntime", "iOS simulators"), ("/.lmstudio/models", "LM Studio models"), ("/.ollama/models/blobs", "Ollama models"), ("/.vscode/extensions", "VS Code extensions")]
        return known.first { p.hasSuffix($0.0) }?.1
    }
    private func near(_ n: DirNode) -> String { n.parent.flatMap { $0 === scan.root ? nil : "in \($0.name)" } ?? "" }

    @ViewBuilder private var findings: some View {
        let ranked = model.findings.filter(\.isRemovable).sorted { ($0.reclaimable ?? $0.sizeOnDisk) > ($1.reclaimable ?? $1.sizeOnDisk) }
        if !ranked.isEmpty {
            Card {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Worth a look first").font(.headline)
                    VStack(spacing: 0) {
                        ForEach(Array(ranked.prefix(6))) { i in
                            RowButton { model.screen = i.home } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: i.category.symbol).font(.title3).foregroundStyle(.secondary).frame(width: 26)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(i.title).lineLimit(1).truncationMode(.middle)
                                        Text(i.explanation).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer(minLength: 12)
                                    TierBadge(i.tier).fixedSize()
                                    Group {
                                        if let r = i.reclaimable { SizeText(r).fontWeight(.semibold) }
                                        else { Text("Up to \(Bytes.string(i.sizeOnDisk))").foregroundStyle(.secondary) }
                                    }.frame(width: 108, alignment: .trailing)
                                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                                }
                            }.accessibilityElement(children: .combine).accessibilityHint("Shows it in \(i.home.title)")
                        }
                    }.padding(.horizontal, -8)
                }
            }
        }
    }
}

private extension DirNode { var id: ObjectIdentifier { ObjectIdentifier(self) } }

/// A plain row that lights up under the pointer.
private struct RowButton<Label: View>: View {
    let action: () -> Void
    @ViewBuilder let label: Label
    @State private var over = false
    var body: some View {
        Button(action: action) {
            label.padding(.horizontal, 8).padding(.vertical, 7)
                .background(.primary.opacity(over ? 0.06 : 0), in: .rect(cornerRadius: 8)).contentShape(.rect)
        }.buttonStyle(.plain).onHover { over = $0 }
    }
}

private struct LegendRow: View {
    let part: DiskBreakdown.Part, dimmed: Bool, goes: Bool, action: () -> Void
    var body: some View {
        RowButton(action: action) {
            HStack(spacing: 7) {
                KindFill(kind: part.kind, spacing: 4).frame(width: 12, height: 12).clipShape(.rect(cornerRadius: 3))
                    .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(.primary.opacity(0.15)))
                Text(part.kind.title).lineLimit(1).minimumScaleFactor(0.85)
                Spacer(minLength: 0)
                Text(Bytes.brief(part.bytes)).monospacedDigit().foregroundStyle(.secondary).fixedSize()
            }
        }
        .opacity(dimmed ? 0.5 : 1)
        .accessibilityLabel("\(part.kind.title), \(Bytes.string(part.bytes))").accessibilityHint(goes ? "Opens the matching screen" : "Explains what this is")
    }
}

struct Notice: View {
    let symbol: String, text: String, action: String, run: () async -> Void
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).foregroundStyle(Theme.accent).font(.title3)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button(action) { Task { await run() } }.tint(nil)
        }
        .padding(.horizontal, 16).padding(.vertical, 11)
        .background(Theme.accent.opacity(0.11), in: .rect(cornerRadius: 12))
    }
}
