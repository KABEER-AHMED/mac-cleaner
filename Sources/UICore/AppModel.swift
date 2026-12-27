import AppKit
import CleanerCore
import Observation
import SwiftUI

public enum Screen: String, CaseIterable, Identifiable, Sendable {
    case overview, explorer, cleanup, aiModels, apps, developer, files, history
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .overview: "Overview"
        case .explorer: "Explorer"
        case .cleanup: "Clean Up"
        case .aiModels: "AI Models"
        case .apps: "Apps"
        case .developer: "Developer"
        case .files: "Large & Duplicate Files"
        case .history: "History"
        }
    }
    public var symbol: String {
        switch self {
        case .overview: "internaldrive"
        case .explorer: "square.grid.3x3.square"
        case .cleanup: "sparkles"
        case .aiModels: "brain"
        case .apps: "app.badge.checkmark"
        case .developer: "hammer"
        case .files: "doc.on.doc"
        case .history: "clock.arrow.circlepath"
        }
    }
}

/// Single source of truth for every screen. Views read it and call its methods; they never call the engine.
@MainActor @Observable public final class AppModel {
    public enum Phase: Equatable { case idle, scanning, ready, failed(String) }

    public let engine: any CleanerEngine
    public var screen: Screen = .overview
    public private(set) var phase: Phase = .idle
    public private(set) var progress = ScanProgress()
    public private(set) var volume: VolumeFacts?
    public private(set) var scan: ScanResult?
    /// nil until the first check finishes.
    public private(set) var hasFullDiskAccess: Bool?

    /// nil = still being worked out.
    public private(set) var cleanup: [CleanupItem]?
    public private(set) var apps: AppInventory?
    public private(set) var largeFiles: [CleanupItem]?
    public private(set) var duplicates: [DuplicateGroup]?
    public private(set) var duplicateError: String?
    public private(set) var duplicateProgress: (fraction: Double, text: String)?
    public private(set) var history: [HistoryEntry] = []

    /// Ticked items, by id, shared by all list screens.
    public var selection: Set<String> = []

    /// Set while the confirmation sheet is up.
    public var pendingPlan: RemovalPlan?
    public private(set) var preparing = false
    public private(set) var removing: (done: Int, total: Int, title: String)?
    public var lastReport: RemovalReport?
    /// Free space measured right before and after the last removal.
    public private(set) var freeBeforeAfter: (before: Int64, after: Int64)?
    /// Something was removed since the scan, so tree sizes are out of date.
    public private(set) var scanIsStale = false

    private var generation = 0
    private var scanTask: Task<ScanResult, Error>?
    /// Everything removed since the scan, for lists that are still being worked out.
    private var gone: (ids: Set<String>, paths: Set<String>) = ([], [])
    private var duplicateTask: Task<[DuplicateGroup], Error>?

    public func stopScan() { scanTask?.cancel() }

    public init(engine: any CleanerEngine) { self.engine = engine }

    public var allItems: [CleanupItem] {
        (cleanup ?? []) + (apps?.orphans ?? []) + (apps?.apps.flatMap { [$0.bundleItem] + $0.data } ?? []) + (largeFiles ?? []) + (duplicates?.flatMap(\.extras) ?? [])
    }
    public func selected(in items: [CleanupItem]) -> [CleanupItem] { items.filter { selection.contains($0.id) && $0.isRemovable } }
    public func toggle(_ item: CleanupItem) { guard item.isRemovable else { return }; if selection.remove(item.id) == nil { selection.insert(item.id) } }
    public func setSelected(_ items: [CleanupItem], _ on: Bool) { for i in items where i.isRemovable { if on { selection.insert(i.id) } else { selection.remove(i.id) } } }

    /// Call on launch and whenever the app becomes active (the user may just have granted access).
    public func refreshAccess() async {
        hasFullDiskAccess = await engine.hasFullDiskAccess()
        guard phase != .scanning || volume == nil, removing == nil else { return }
        let v = try? await engine.volumeFacts()
        // A scan or removal that began meanwhile reports its own, newer figure.
        if let v, volume == nil || (phase != .scanning && removing == nil) { volume = v }
    }

    public func startScan() async {
        guard phase != .scanning, removing == nil else { return }
        generation += 1; let g = generation
        duplicateTask?.cancel(); duplicateTask = nil; gone = ([], [])
        phase = .scanning; progress = ScanProgress(); selection = []; lastReport = nil; freeBeforeAfter = nil; pendingPlan = nil
        // Drop the old tree first, so two never sit in memory together.
        scan = nil; cleanup = nil; apps = nil; largeFiles = nil; duplicates = nil; duplicateProgress = nil; duplicateError = nil
        do {
            let report: @Sendable (ScanProgress) -> Void = { [weak self] p in Task { @MainActor in if self?.generation == g, self?.phase == .scanning { self?.progress = p } } }
            let task = Task { [engine] in
                await refreshAccess()
                try Task.checkCancellation()
                return try await engine.scan(progress: report)
            }
            scanTask = task
            let r = try await task.value
            guard g == generation else { return }
            scan = r; volume = r.volume; scanIsStale = false; phase = .ready
            // Each list appears as soon as it is ready; the clean-up list waits for slow outside tools.
            func apply(_ set: () -> Void) { if g == generation { set(); drop(gone.ids, gone.paths) } }
            let lists = [Task { let v = await engine.cleanupItems(r); apply { cleanup = v } },
                         Task { let v = await engine.appInventory(r); apply { apps = v } },
                         Task { let v = await engine.largeFiles(r); apply { largeFiles = v } },
                         Task { let v = await engine.history(); if g == generation, history.count <= v.count { history = v } }]
            for t in lists { await t.value }
        } catch is CancellationError {
            phase = .idle
        } catch { phase = .failed(error.localizedDescription) }
    }

    public func findDuplicates() async {
        guard let scan, duplicateProgress == nil else { return }
        let g = generation
        duplicateProgress = (0, "Starting…")
        duplicateError = nil
        do {
            let report: @Sendable (Double, String) -> Void = { [weak self] f, t in Task { @MainActor in if self?.generation == g, self?.duplicateProgress != nil { self?.duplicateProgress = (f, t) } } }
            let task = Task { [engine] in try await engine.duplicates(scan, progress: report) }
            duplicateTask = task
            let found = try await task.value
            guard g == generation else { return }
            duplicates = found; drop(gone.ids, gone.paths)
        } catch { if g == generation { duplicateError = error.localizedDescription } }
        if g == generation { duplicateProgress = nil }
    }

    /// Opens the confirmation sheet. Removes nothing.
    public func review(_ items: [CleanupItem]) async {
        guard !items.isEmpty, !preparing, removing == nil, phase != .scanning else { return }
        let g = generation, open = pendingPlan?.id
        preparing = true; let plan = await engine.prepare(items); preparing = false
        // Dropped if meanwhile a scan began, or the sheet that asked was cancelled or confirmed.
        guard g == generation, phase != .scanning, removing == nil, pendingPlan?.id == open else { return }
        pendingPlan = plan
    }

    /// Only called by the confirmation sheet's button.
    public func confirm(_ plan: RemovalPlan) async {
        guard removing == nil, phase != .scanning, pendingPlan?.id == plan.id else { return }
        pendingPlan = nil; removing = (0, plan.removals.count, "")
        let before = try? await engine.volumeFacts()
        let report = await engine.execute(plan) { [weak self] d, t, s in Task { @MainActor in if self?.removing != nil { self?.removing = (d, t, s) } } }
        removing = nil
        let after = try? await engine.volumeFacts()
        if let b = before, let a = after { freeBeforeAfter = (b.freeBytes, a.freeBytes); volume = a }
        gone.ids.formUnion(report.removedItemIDs); gone.paths.formUnion(report.removedPaths)
        drop(gone.ids, gone.paths)
        lastReport = report; scanIsStale = scanIsStale || !report.outcomes.isEmpty
        history = await engine.history()
    }

    /// Removed places can be listed on other screens too, or hold things that are. Takes them out everywhere.
    private func drop(_ ids: Set<String>, _ paths: Set<String>) {
        guard !ids.isEmpty || !paths.isEmpty else { return }
        func went(_ p: String) -> Bool {
            var up = p[...]
            while !up.isEmpty { if paths.contains(String(up)) { return true }; up = up[..<(up.lastIndex(of: "/") ?? up.startIndex)] }
            return false
        }
        func left(_ i: CleanupItem) -> CleanupItem? {
            if ids.contains(i.id) { return nil }
            let rest = i.paths.filter { !went($0) }
            if rest.count == i.paths.count { return i }
            if rest.isEmpty { return nil }
            // What the rest weighs isn't known until the next scan.
            var i = i; i.paths = rest; i.sizeOnDisk = 0; i.reclaimable = nil; return i
        }
        cleanup = cleanup?.compactMap(left)
        largeFiles = largeFiles?.compactMap(left)
        if var a = apps {
            a.orphans = a.orphans.compactMap(left)
            a.apps = a.apps.compactMap { app in left(app.bundleItem).map { var x = app; x.bundleItem = $0; x.data = app.data.compactMap(left); return x } }
            apps = a
        }
        duplicates = duplicates?.compactMap { g in var g = g; g.extras = g.extras.compactMap(left); return g.extras.isEmpty || went(g.keep) ? nil : g }
        selection.formIntersection(allItems.map(\.id))
    }

    public func refreshHistory() async { history = await engine.history() }

    public func reveal(_ path: String) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
    public func openTrash() { NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser.appending(path: ".Trash")) }
    public func openFullDiskAccessSettings() { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles")!) }
}
