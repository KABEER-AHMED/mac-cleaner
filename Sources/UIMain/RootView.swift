import AppKit
import CleanerCore
import SwiftUI
import UICore

/// The window: sidebar, Overview and Explorer. Other screens, the confirmation sheet and the status bar are passed in.
public struct RootView<Detail: View, Sheet: View, Status: View>: View {
    @Bindable private var model: AppModel
    @State private var state = MainState()
    /// Whether the scan on screen ran with Full Disk Access. nil when unknown.
    @State private var scanHadAccess: Bool?
    private let detail: (Screen) -> Detail, confirm: (RemovalPlan) -> Sheet, status: () -> Status

    public init(model: AppModel, @ViewBuilder detail: @escaping (Screen) -> Detail, @ViewBuilder confirm: @escaping (RemovalPlan) -> Sheet, @ViewBuilder status: @escaping () -> Status) {
        self.model = model; self.detail = detail; self.confirm = confirm; self.status = status
    }

    /// For snapshots: start the Explorer in this folder.
    package func exploring(_ path: String?, select: String? = nil, pointingAt kind: DiskKind? = nil) -> Self { var c = self; c.start = (path, select, kind); return c }
    /// For snapshots: plain side by side columns, as the system's glass sidebar can't be drawn off screen.
    package func flat() -> Self { var c = self; c.isFlat = true; return c }
    private var start: (path: String?, select: String?, kind: DiskKind?)
    /// How much of the page the status bar covers.
    @State private var statusHeight: CGFloat = 0
    private var isFlat = false

    public var body: some View {
        columns
        .frame(minWidth: 900, minHeight: 600)
        .tint(Theme.accent)
        .sheet(item: $model.pendingPlan) { confirm($0) }
        .background { ScreenShortcuts(model: model) }
        .task { await model.refreshAccess() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { await model.refreshAccess() } }
        .onChange(of: model.scan?.startedAt, initial: true) { state.adopt(model.scan); scanHadAccess = model.scan == nil ? nil : model.hasFullDiskAccess
            if let n = start.path.flatMap({ model.scan?.node(atPath: $0) }) { state.open(n, select: start.select) }
            if let k = start.kind { state.hoveredKind = k }
        }
    }

    @ViewBuilder private var columns: some View {
        if isFlat {
            HStack(spacing: 0) { Sidebar(model: model, state: state).frame(width: 226).background(.background.secondary); Divider(); page }
        } else {
            NavigationSplitView { Sidebar(model: model, state: state).navigationSplitViewColumnWidth(min: 200, ideal: 226, max: 280) } detail: { page }
        }
    }
    private var page: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaPadding(.bottom, statusHeight)
            .overlay(alignment: .bottom) { status().onGeometryChange(for: CGFloat.self) { $0.size.height } action: { statusHeight = $0 <= 160 ? $0 : 0 } }
            .navigationTitle(model.screen.title)
    }

    @ViewBuilder private var content: some View {
        switch model.screen {
        case .overview, .explorer: main
        case let s: detail(s)
        }
    }

    @ViewBuilder private var main: some View {
        switch model.phase {
        case .scanning: ScanningView(model: model)
        case .failed(let why): WelcomeView(model: model, problem: why)
        case .idle, .ready:
            if let scan = model.scan {
                if model.screen == .overview { OverviewView(model: model, state: state, scan: scan, accessIsNew: scanHadAccess == false && model.hasFullDiskAccess == true) }
                else { ExplorerView(model: model, state: state) }
            } else { WelcomeView(model: model) }
        }
    }
}

private struct Sidebar: View {
    @Bindable var model: AppModel
    let state: MainState

    var body: some View {
        List(selection: Binding<Screen?> { model.screen } set: { if let s = $0 { model.screen = s } }) {
            ForEach(Screen.allCases) { s in
                Label(s == .files ? "Large Files" : s.title, systemImage: s.symbol).lineLimit(1).badge(count(s).map { Text($0).monospacedDigit() }).tag(s).listItemTint(Theme.accent).listRowSeparator(.hidden).help(s.title)
            }
        }
        .safeAreaInset(edge: .bottom) { footer }
    }

    private func count(_ s: Screen) -> String? {
        func size(_ items: [CleanupItem]?) -> String? { items.flatMap { let n = $0.diskTotal; return n > 0 ? Bytes.short(n) : nil } }
        switch s {
        case .overview, .explorer: return nil
        case .cleanup: return model.cleanup.flatMap { let t = state.sidebarSummary($0); return t > 0 ? Bytes.short(t) : nil }
        case .aiModels: return size(model.cleanup?.filter { $0.category == .aiModels })
        case .developer: return size(model.cleanup?.filter { $0.category.isDeveloper })
        case .apps: return model.apps.flatMap { let n = $0.apps.reduce(Int64(0)) { $0 + $1.totalSize }; return n > 0 ? Bytes.short(n) : nil }
        case .files: return size(model.largeFiles)
        case .history: return model.history.isEmpty ? nil : model.history.count.formatted()
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let v = model.volume {
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(Bytes.string(v.freeBytes)) free").fontWeight(.medium).monospacedDigit()
                    Gauge2(used: Double(v.usedBytes) / Double(max(1, v.totalBytes)))
                    Text("of \(Bytes.string(v.totalBytes))").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }.accessibilityElement(children: .combine)
            }
            let busy = model.phase == .scanning
            Button { Task { await model.startScan() } } label: {
                Label(busy ? "Scanning…" : model.scan == nil ? "Scan" : "Rescan", systemImage: "arrow.clockwise").frame(maxWidth: .infinity)
            }
            .controlSize(.large).tint(nil).disabled(busy || model.removing != nil).keyboardShortcut("r").help("Scan the whole disk again (⌘R)")
        }.padding(14)
    }
}

extension Bytes {
    /// One decimal, for columns of numbers.
    static func brief(_ n: Int64) -> String { n >= 1_000_000_000 ? string(Int64((Double(n) / 1e8).rounded()) * 100_000_000) : string(n) }
    /// Whole units, for tight spots: "45 GB".
    static func short(_ n: Int64) -> String { n >= 10_000_000_000 ? string(Int64((Double(n) / 1e9).rounded()) * 1_000_000_000) : brief(n) }
}

/// ⌘1 to ⌘8 switch screens.
private struct ScreenShortcuts: View {
    let model: AppModel
    var body: some View {
        ZStack {
            ForEach(Array(Screen.allCases.enumerated()), id: \.element) { i, s in
                Button(s.title) { model.screen = s }.keyboardShortcut(KeyEquivalent(Character("\(i + 1)")))
            }
        }.opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
    }
}
