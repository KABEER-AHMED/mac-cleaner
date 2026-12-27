import CleanerCore
import Foundation
import InventoryKit
import RulesKit
import ScanKit

/// Connects the read-only parts and the one Remover to the UI.
struct LiveEngine: CleanerEngine {
    private let log = HistoryStore()
    private let remover: Remover
    init() { remover = Remover(log: log) }

    func hasFullDiskAccess() async -> Bool { AccessProbe.hasFullDiskAccess() }
    func volumeFacts() async throws -> VolumeFacts { try await VolumeReader.read() }
    func scan(progress: @escaping @Sendable (ScanProgress) -> Void) async throws -> ScanResult {
        try await DiskScanner().scan(volume: try await VolumeReader.read(), progress: progress)
    }
    func cleanupItems(_ scan: ScanResult) async -> [CleanupItem] { await CleanupRules().items(in: scan) }
    func appInventory(_ scan: ScanResult) async -> AppInventory { await AppInventoryBuilder().build(from: scan) }
    func largeFiles(_ scan: ScanResult) async -> [CleanupItem] {
        async let open = LiveToolQuery().mountedImages()
        let items = await LargeFileFinder().find(in: scan), mounted = Set((await open ?? []).map { $0.lowercased() })
        return items.map { i in
            guard i.paths.contains(where: { mounted.contains($0.lowercased()) }) else { return i }
            var i = i
            i.explanation += " It is open right now. If its app only runs from the open image, drag the app to Applications first."
            i.tier = .info; i.reclaimable = nil; i.method = .manual("Eject it in Finder, then scan again to remove it here.")
            return i
        }
    }
    func duplicates(_ scan: ScanResult, progress: @escaping @Sendable (Double, String) -> Void) async throws -> [DuplicateGroup] {
        try await DuplicateFinder().find(in: scan, progress: progress)
    }
    func prepare(_ items: [CleanupItem]) async -> RemovalPlan { await remover.prepare(items) }
    func execute(_ plan: RemovalPlan, progress: @escaping @Sendable (Int, Int, String) -> Void) async -> RemovalReport { await remover.execute(plan, progress: progress) }
    func history() async -> [HistoryEntry] { log.all() }
}
