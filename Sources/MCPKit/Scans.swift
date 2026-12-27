import CleanerCore
import Foundation
import ScanKit

/// Runs scans. The whole disk takes about half a minute, so that result is kept for ten minutes.
actor Scans {
    static let lifetime: TimeInterval = 600
    private var disk: ScanResult?
    /// The scan under way, shared by everyone who asks meanwhile.
    private var running: (id: UUID, task: Task<ScanResult, Error>, waiting: Int)?

    func wholeDisk(refresh: Bool, progress: @escaping @Sendable (String) -> Void) async throws -> ScanResult {
        if !refresh, let d = disk, Date().timeIntervalSince(d.startedAt) < Self.lifetime { return d }
        if running == nil {
            forget()
            running = (UUID(), Task { try await DiskScanner().scan(volume: try await VolumeReader.read(), progress: Self.slow(progress)) }, 0)
        }
        running!.waiting += 1
        let id = running!.id, task = running!.task
        let r: ScanResult
        do { r = try await withTaskCancellationHandler { try await task.value } onCancel: { Task { await self.leave(id) } } }
        catch { if running?.id == id { running = nil }; throw error }
        if running?.id == id {
            running = nil; disk = r
            Task { try? await Task.sleep(for: .seconds(Self.lifetime)); if disk?.startedAt == r.startedAt { forget() } }
        }
        return r
    }
    /// Someone stopped waiting. When nobody is left, the scan stops too.
    private func leave(_ id: UUID) {
        guard var now = running, now.id == id else { return }
        now.waiting -= 1; running = now
        if now.waiting <= 0 { now.task.cancel(); running = nil }
    }
    private func forget() {
        guard disk != nil else { return }
        disk = nil
        // Freed memory otherwise stays with the process.
        Task { try? await Task.sleep(for: .seconds(1)); malloc_zone_pressure_relief(nil, 0) }
    }

    /// One folder, always measured fresh.
    nonisolated func folder(_ path: String, progress: @escaping @Sendable (String) -> Void) async throws -> ScanResult {
        try await DiskScanner(rootPath: path).scan(volume: try await VolumeReader.read(), progress: Self.slow(progress))
    }

    /// At most one message a second.
    private static func slow(_ progress: @escaping @Sendable (String) -> Void) -> @Sendable (ScanProgress) -> Void {
        let last = Last()
        return { p in if last.due() { progress("\(p.files.formatted()) files, \(Bytes.string(p.bytes)) so far") } }
    }
    private final class Last: @unchecked Sendable {
        private let l = NSLock(); private var t = Date.distantPast
        func due() -> Bool { l.withLock { if Date().timeIntervalSince(t) < 1 { return false }; t = Date(); return true } }
    }
}
