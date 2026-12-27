import CleanerCore
import Foundation
@testable import InventoryKit

/// A pretend home and Applications folder in a throwaway directory.
final class Box: @unchecked Sendable {
    let base: String, home: String, apps: String
    var registered: [String: [String]] = [:], running = Set<String>(), signatures: [String: (String?, [String])] = [:], used: [String: Date] = [:]

    init() throws {
        base = String(cString: realpath(NSTemporaryDirectory(), nil)) + "/inv-test-" + UUID().uuidString
        home = base + "/Users/me"; apps = base + "/Applications"
        for d in [home + "/Library/Containers", home + "/Library/Application Support", apps, base + "/brew", base + "/Library", base + "/bin"] { try mkdir(d) }
    }
    deinit { try? FileManager.default.removeItem(atPath: base) }

    var probe: SystemProbe {
        let (r, run, s, u) = (registered, running, signatures, used)
        return SystemProbe(registered: { r[$0] ?? [] }, running: { (run, []) }, lastUsed: { u[$0] }, signature: { let v = s[$0]; return (v?.0, v?.1 ?? []) },
                           systemLibrary: base + "/Library", brew: base + "/brew", toolFolders: [base + "/bin"])
    }
    func mkdir(_ p: String) throws { try FileManager.default.createDirectory(atPath: p, withIntermediateDirectories: true) }
    @discardableResult func file(_ rel: String, _ data: Data = Data(repeating: 7, count: 5000)) throws -> String {
        let p = home + "/" + rel; try write(p, data); return p
    }
    func write(_ p: String, _ data: Data) throws { try mkdir((p as NSString).deletingLastPathComponent); try data.write(to: URL(fileURLWithPath: p)) }
    func plist(_ p: String, _ d: [String: Any]) throws { try write(p, PropertyListSerialization.data(fromPropertyList: d, format: .xml, options: 0)) }
    @discardableResult func app(_ rel: String, _ id: String, name: String? = nil, in root: String? = nil) throws -> String {
        let p = (root ?? apps) + "/" + rel
        try plist(p + "/Contents/Info.plist", ["CFBundleIdentifier": id, "CFBundleShortVersionString": "1.2", "CFBundleName": name ?? Disk.stem(p)])
        try write(p + "/Contents/MacOS/x", Data(repeating: 1, count: 9000)); return p
    }
    func container(_ id: String) throws { try file("Library/Containers/\(id)/Data/f") }
    func inventory(denied: Set<String> = []) async -> AppInventory {
        await AppInventoryBuilder(home: home, applications: apps, probe: probe).build(from: scan(denied: denied))
    }
    func scan(denied: Set<String> = [], threshold: Int64 = 1000) -> ScanResult { Walk(base, threshold: threshold, denied: denied).result() }
}

/// Small stand-in for the real scanner.
struct Walk {
    let base: String, threshold: Int64, denied: Set<String>, only: (String) -> Bool
    init(_ base: String, threshold: Int64, denied: Set<String> = [], only: @escaping (String) -> Bool = { _ in true }) { self.base = base; self.threshold = threshold; self.denied = denied; self.only = only }

    func result() -> ScanResult {
        let root = DirNode(name: "", parent: nil)
        fill(root, base == "/" ? "" : base)
        return ScanResult(root: root, rootPath: base == "/" ? ScanResult.dataPrefix : base, volume: VolumeFacts(totalBytes: 0, freeBytes: 0, dataUsed: 0, systemUsed: 0, prebootUsed: 0, recoveryUsed: 0, swapUsed: 0, localSnapshots: 0), startedAt: Date(), duration: 0, deniedPaths: [])
    }
    private func fill(_ n: DirNode, _ path: String) {
        guard !denied.contains(path), let d = opendir(path.isEmpty ? "/" : path) else { n.access = .denied; n.deniedCount = 1; return }
        var names: [String] = []
        while let e = readdir(d) { names.append(withUnsafePointer(to: &e.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: 1024) { String(cString: $0) } }) }
        for name in names where name != "." && name != ".." {
            let p = path + "/" + name; var s = stat()
            guard only(p), fstatat(dirfd(d), name, &s, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
            if s.st_mode & S_IFMT == S_IFDIR {
                let c = DirNode(name: name, parent: n); fill(c, p); n.children.append(c)
                n.totalAllocated += c.totalAllocated; n.totalReclaimable += c.totalReclaimable; n.totalFiles += c.totalFiles; n.deniedCount += c.deniedCount; n.newestModified = max(n.newestModified, c.newestModified)
            } else {
                let a = Int64(s.st_blocks) * 512, own = a >= 1_000_000 ? DuplicateFinder.sharedFilePrivateSize(dirfd(d), name) ?? a : a, m = Int64(s.st_mtimespec.tv_sec)
                n.totalAllocated += a; n.totalReclaimable += own; n.totalFiles += 1; n.newestModified = max(n.newestModified, m)
                if a >= threshold { n.files.append(FileEntry(name: name, allocated: a, reclaimable: own, modified: m)) } else { n.smallFilesAllocated += a; n.smallFilesReclaimable += own; n.smallFilesCount += 1 }
            }
        }
        closedir(d)
    }
}
extension AppInventory {
    func app(_ name: String) -> InstalledApp? { apps.first { $0.name == name } }
    var orphanPaths: Set<String> { Set(orphans.flatMap(\.paths)) }
}
