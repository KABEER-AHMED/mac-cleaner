import CleanerCore
import Foundation

/// Big single files in the user's own folders.
public struct LargeFileFinder: Sendable {
    let home: String, minimumSize: Int64, probe: SystemProbe
    public init(home: String = SafetyPolicy().home, minimumSize: Int64 = 100_000_000) { self.init(home: home, minimumSize: minimumSize, probe: .live) }
    init(home: String, minimumSize: Int64, probe: SystemProbe) { self.home = home; self.minimumSize = minimumSize; self.probe = probe }

    public func find(in scan: ScanResult) async -> [CleanupItem] {
        await Task.detached(priority: .userInitiated) { findNow(scan) }.value
    }

    private func findNow(_ scan: ScanResult) -> [CleanupItem] {
        var out: [(FileEntry, String)] = []
        for f in scan.node(atPath: home)?.files ?? [] where f.allocated >= minimumSize && !f.name.hasPrefix(".") { out.append((f, home + "/" + f.name)) }
        var stack = FileRules.roots(in: scan, home: home)
        while let (n, path) = stack.popLast() {
            for f in n.files where f.allocated >= minimumSize && !f.name.hasPrefix(".") { out.append((f, path + "/" + f.name)) }
            for c in n.children where c.totalAllocated >= minimumSize && FileRules.isUserFolder(c.name, path: path + "/" + c.name) { stack.append((c, path + "/" + c.name)) }
        }
        let gate = Gate(home: home, applications: "/Applications")
        return out.sorted { $0.0.allocated > $1.0.allocated }.map { f, path in
            let used = probe.lastUsed(path), changed = Date(timeIntervalSince1970: TimeInterval(f.modified))
            var text = "In \(FileRules.place(of: path, home: home)). " + (used.map { "Last opened \(FileRules.ago($0))." } ?? "Last changed \(FileRules.ago(changed)).")
            if f.reclaimable < f.allocated * 9 / 10 { text += " It shares space with another copy, so removing it frees \(Bytes.string(f.reclaimable))." }
            var i = CleanupItem(id: "large:" + path, category: .files, title: (path as NSString).lastPathComponent, explanation: text, paths: [path], sizeOnDisk: f.allocated,
                                reclaimable: f.reclaimable, tier: .review, method: .trash, lastUsed: used)
            if let why = gate.refusal(path) { i.tier = .info; i.method = .manual(why); i.explanation += " " + why }
            return i
        }
    }
}
