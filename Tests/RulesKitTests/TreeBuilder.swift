import CleanerCore
import Foundation
import Testing
@testable import RulesKit

/// Makes a ScanResult from a real folder. Far simpler than the real scanner: no clone detection.
enum TreeBuilder {
    /// `logical` counts file length, so tests can use empty files of any size.
    static func scan(_ root: String, logical: Bool = true, swap: Int64 = 0, only: ((String) -> Bool)? = nil) -> ScanResult {
        let b = Builder(logical: logical, only: only)
        let node = DirNode(name: "", parent: nil)
        var top = stat(); lstat(root, &top)
        b.fill(node, path: root, device: top.st_dev, depth: 0)
        b.total(node)
        let v = VolumeFacts(totalBytes: 0, freeBytes: 0, dataUsed: 0, systemUsed: 0, prebootUsed: 0, recoveryUsed: 0, swapUsed: swap, localSnapshots: 0)
        return ScanResult(root: node, rootPath: root, volume: v, startedAt: Date(), duration: 0, deniedPaths: [])
    }

    private final class Builder: @unchecked Sendable {
        let logical: Bool, only: ((String) -> Bool)?
        private var linked = Set<UInt64>(); private let lock = NSLock()
        init(logical: Bool, only: ((String) -> Bool)?) { self.logical = logical; self.only = only }

        func fill(_ n: DirNode, path: String, device: dev_t, depth: Int) {
            guard let d = opendir(path) else { n.access = .denied; return }
            var dirs: [String] = []
            while let e = readdir(d) {
                let name = withUnsafePointer(to: &e.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(e.pointee.d_namlen) + 1) { String(cString: $0) } }
                if name == "." || name == ".." { continue }
                var s = stat()
                guard fstatat(dirfd(d), name, &s, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
                n.newestModified = max(n.newestModified, Int64(s.st_mtimespec.tv_sec))
                if s.st_mode & S_IFMT == S_IFDIR {
                    if s.st_dev == device, only?(path + "/" + name) ?? true { dirs.append(name) }
                    continue
                }
                guard s.st_mode & S_IFMT == S_IFREG else { continue }
                if s.st_nlink > 1, !lock.withLock({ linked.insert(s.st_ino).inserted }) { continue }
                let size = logical ? Int64(s.st_size) : Int64(s.st_blocks) * 512
                if size >= 1_000_000 { n.files.append(FileEntry(name: name, allocated: size, reclaimable: size, modified: Int64(s.st_mtimespec.tv_sec))) }
                else { n.smallFilesAllocated += size; n.smallFilesReclaimable += size; n.smallFilesCount += 1 }
            }
            closedir(d)
            let kids = dirs.map { DirNode(name: $0, parent: n) }
            n.children = kids
            let work: @Sendable (Int) -> Void = { self.fill(kids[$0], path: path + "/" + kids[$0].name, device: device, depth: depth + 1) }
            if depth < 3, kids.count > 1 { DispatchQueue.concurrentPerform(iterations: kids.count, execute: work) } else { kids.indices.forEach(work) }
        }
        func total(_ n: DirNode) {
            n.children.forEach(total)
            n.totalAllocated = n.smallFilesAllocated + n.files.reduce(0) { $0 + $1.allocated } + n.children.reduce(0) { $0 + $1.totalAllocated }
            n.totalReclaimable = n.smallFilesReclaimable + n.files.reduce(0) { $0 + $1.reclaimable } + n.children.reduce(0) { $0 + $1.totalReclaimable }
            n.newestModified = max(n.newestModified, n.children.map(\.newestModified).max() ?? 0)
        }
    }
}

/// A throwaway home folder.
final class Fixture {
    let root: String, home: String
    init() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "rules-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: base.appending(path: "home"), withIntermediateDirectories: true)
        root = String(cString: realpath(base.path, nil)); home = root + "/home"
    }
    deinit { try? FileManager.default.removeItem(atPath: root) }

    /// An empty file that claims to be `mb` megabytes. Relative to home, or to the root with a leading slash.
    func big(_ path: String, mb: Int = 30, daysOld: Int = 30) throws {
        let p = try make(path)
        #expect(FileManager.default.createFile(atPath: p, contents: nil))
        #expect(truncate(p, off_t(mb) * 1_000_000) == 0)
        try age(p, daysOld)
    }
    func text(_ path: String, _ s: String = "x") throws { try s.write(toFile: make(path), atomically: false, encoding: .utf8) }
    func json(_ path: String, _ o: Any) throws { try JSONSerialization.data(withJSONObject: o).write(to: URL(fileURLWithPath: make(path))) }
    func link(_ path: String, to: String) throws { try FileManager.default.createSymbolicLink(atPath: make(path), withDestinationPath: to) }
    func full(_ path: String) -> String { path.hasPrefix("/") ? root + path : home + "/" + path }
    func age(_ full: String, _ days: Int) throws { try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -86_400 * Double(days))], ofItemAtPath: full) }
    private func make(_ path: String) throws -> String {
        let p = full(path)
        try FileManager.default.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        return p
    }

    func items(_ q: FakeQuery = FakeQuery(), swap: Int64 = 0) async -> [CleanupItem] {
        await CleanupRules(home: home, query: q, systemRoot: root).items(in: TreeBuilder.scan(root, swap: swap))
    }
    /// What the real Remover would say. It has no Trash here and is never told to execute.
    func plan(_ items: [CleanupItem]) async -> RemovalPlan {
        await Remover(policy: SafetyPolicy(testHome: home, testApplications: root + "/Applications"), apps: NoApps(), trash: NoTrash(), log: HistoryStore(file: URL(fileURLWithPath: root + "/history"))).prepare(items)
    }
}
struct NoApps: RunningAppChecking { func isRunning(bundleID: String) -> Bool { false } }
struct NoTrash: Trashing { func trash(_ path: String) throws -> String? { throw CocoaError(.featureUnsupported) } }

struct FakeQuery: ToolQuerying {
    var runtimes: [SimulatorRuntime]?, dead: [String]?, docker: DockerUsage?, brew: BrewCleanup?, conda: Int64?, images: Set<String>?
    func simulatorRuntimes() async -> [SimulatorRuntime]? { runtimes }
    func unavailableSimulators() async -> [String]? { dead }
    func dockerUsage() async -> DockerUsage? { docker }
    func brewCleanup() async -> BrewCleanup? { brew }
    func condaCleanable() async -> Int64? { conda }
    func mountedImages() async -> Set<String>? { images }
}
