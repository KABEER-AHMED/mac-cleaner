import Foundation

/// Everything the UI can ask for. The live version is assembled in the app target; UI modules use a mock.
public protocol CleanerEngine: Sendable {
    func hasFullDiskAccess() async -> Bool
    func volumeFacts() async throws -> VolumeFacts
    func scan(progress: @escaping @Sendable (ScanProgress) -> Void) async throws -> ScanResult
    /// Caches, developer leftovers, AI models, installers... (all RulesKit categories).
    func cleanupItems(_ scan: ScanResult) async -> [CleanupItem]
    func appInventory(_ scan: ScanResult) async -> AppInventory
    func largeFiles(_ scan: ScanResult) async -> [CleanupItem]
    func duplicates(_ scan: ScanResult, progress: @escaping @Sendable (Double, String) -> Void) async throws -> [DuplicateGroup]
    /// Checks every item and fixes the exact list the user will confirm. Removes nothing.
    func prepare(_ items: [CleanupItem]) async -> RemovalPlan
    func execute(_ plan: RemovalPlan, progress: @escaping @Sendable (Int, Int, String) -> Void) async -> RemovalReport
    func history() async -> [HistoryEntry]
}
