import CleanerCore
import Foundation
import UIMain

/// Exactness and speed checks on made-up trees. Touches no files.
enum Checks {
    static func add(_ p: DirNode, _ n: String, _ bytes: Int64, denied: Bool = false) -> DirNode {
        let d = DirNode(name: n, parent: p); p.children.append(d)
        d.smallFilesAllocated = bytes; d.smallFilesCount = denied ? 0 : 3; if denied { d.access = .denied }
        var x: DirNode? = d
        while let c = x { c.totalAllocated += bytes; c.totalFiles += d.smallFilesCount; if denied { c.deniedCount += 1 }; x = c.parent }
        return d
    }

    /// Home folder with 50,000 folders in one place, big files, and 326 folders that can't be read.
    static func crowded(_ v: VolumeFacts) -> ScanResult {
        let root = DirNode(name: "Data", parent: nil), me = add(add(root, "Users", 0), "me", 0)
        let many = add(me, "Many", 0)
        for i in 0..<50_000 { many.children.append(DirNode(name: "item \(i)", parent: many)); let b = Int64(4_000_000_000 / (i + 10)); let c = many.children[i]; c.smallFilesAllocated = b; c.totalAllocated = b; c.totalFiles = 1; c.smallFilesCount = 1; many.totalAllocated += b; many.totalFiles += 1 }
        me.totalAllocated += many.totalAllocated; me.totalFiles += many.totalFiles
        for i in 0..<40 { _ = add(me, "Project \(i)", Int64(9_000_000_000 / (i + 1))) }
        for i in 0..<326 { _ = add(me, "com.example.app\(i)", 0, denied: true) }
        for i in 0..<6 { let b = Int64(3_100_000_000 / (i + 1)); me.files.append(.init(name: "A film with quite a long name, part \(i + 1).mkv", allocated: b, reclaimable: b, modified: 1_780_000_000)); me.totalAllocated += b; me.totalFiles += 1 }
        root.totalAllocated = me.totalAllocated
        return ScanResult(root: root, rootPath: ScanResult.dataPrefix, volume: v, startedAt: Date(), duration: 1, deniedPaths: [])
    }

    static func run() -> Bool {
        var failed = 0, count = 0
        func check(_ ok: Bool, _ what: String) { count += 1; if !ok { failed += 1; print("FAIL", what) } }
        var rng = SystemRandomNumberGenerator()
        func r(_ n: Int64) -> Int64 { Int64.random(in: 0...n, using: &rng) }

        // Random disks: parts must add up to the byte, even when the scan found more than macOS reports.
        let names = ["Users", "me", "Library", "Caches", "huggingface", "Applications", "System", "private", "var", "folders", ".lmstudio", ".ollama", ".Trash", "opt", "Containers", "Developer", "x", ".y"]
        for _ in 0..<3000 {
            let root = DirNode(name: "Data", parent: nil)
            var all = [root]
            for _ in 0..<40 { let p = all.randomElement()!, n = names.randomElement()!; if p.child(named: n) == nil { all.append(add(p, n, r(9_000_000_007))) } }
            let split = DiskBreakdown.treeTotals(root)
            check(split.values.reduce(0, +) == root.totalAllocated, "tree split adds up"); check(split.values.allSatisfy { $0 >= 0 }, "no negative kind")
            let total = r(500_000_000_000), data = max(0, root.totalAllocated + r(60_000_000_000) - 30_000_000_000)
            let v = VolumeFacts(totalBytes: total, freeBytes: r(total), dataUsed: data, systemUsed: r(14_000_000_000), prebootUsed: r(9_000_000_000), recoveryUsed: r(2_000_000_000), swapUsed: r(9_000_000_000), localSnapshots: 0)
            let d = DiskBreakdown.make(volume: v, tree: split, unaccounted: max(0, data - root.totalAllocated))
            check(d.parts.reduce(0) { $0 + $1.bytes } == total, "disk adds up"); check(d.parts.allSatisfy { $0.bytes >= 0 }, "no negative part"); check(d[.free] == v.freeBytes, "free is exact")
            check(d.parts.count == DiskKind.allCases.count, "every kind once")
        }
        // Treemap areas match sizes and stay inside.
        for _ in 0..<300 {
            let vals = (0..<Int(r(80) + 1)).map { _ in Double(r(1_000_000) + 1) }.sorted(by: >), box = CGRect(x: 5, y: 9, width: Double(r(900) + 50), height: Double(r(700) + 50))
            let rects = Treemap.squarify(vals, in: box), sum = vals.reduce(0, +)
            check(rects.count == vals.count, "one rectangle each")
            for (v, q) in zip(vals, rects) { check(abs(Double(q.width * q.height) - v / sum * Double(box.width * box.height)) < 0.5, "area"); check(box.insetBy(dx: -0.01, dy: -0.01).contains(q), "inside") }
        }
        // Known places.
        func kind(_ path: String) -> [DiskKind: Int64] { let root = DirNode(name: "Data", parent: nil); var n = root; let parts = path.split(separator: "/").map(String.init); for (i, p) in parts.enumerated() { n = add(n, p, i == parts.count - 1 ? 7 : 0) }; return DiskBreakdown.treeTotals(root).filter { $0.value > 0 } }
        for (p, k) in [("Applications/Xcode.app", DiskKind.apps), ("Users/me/.lmstudio/models", .aiModels), ("Users/me/.cache/huggingface/hub", .aiModels), ("Users/me/Movies", .userFiles), ("Users/me/Library/Caches/x", .appData), ("Users/me/Library/Containers/com.docker.docker/Data", .developer), ("System/Library/AssetsV2/com_apple_MobileAsset_iOSSimulatorRuntime/a", .developer), ("private/var/folders/x", .appData), ("private/var/db", .macOS), ("opt/anaconda3", .developer), ("Users/me/.claude", .appData), (".Spotlight-V100", .macOS), ("Users/me/.Trash/x", .other), ("Users/me/Library/Mobile Documents/x", .userFiles)] { check(kind(p) == [k: 7], "\(p) is \(k), got \(kind(p))") }
        // Overlaps are counted once; unknown sizes are never added.
        func item(_ p: String, _ b: Int64?, _ t: SafetyTier = .safe) -> CleanupItem { CleanupItem(id: p, category: .appCaches, title: p, explanation: "", paths: [p], sizeOnDisk: 99, reclaimable: b, tier: t, method: .trash) }
        let s = ReclaimSummary.make([item("/a/b", 10), item("/a/b/c", 4), item("/a", 30, .review), item("/a/z", 5, .review), item("/q", nil, .review), item("/i", 50, .info)])
        check(s.safe == 10 && s.review == 20 && s.unknownCount == 1, "overlaps: \(s)")
        // 50,000 children: everything is still counted, little is drawn, and it is quick.
        let big = crowded(VolumeFacts(totalBytes: 1, freeBytes: 0, dataUsed: 1, systemUsed: 0, prebootUsed: 0, recoveryUsed: 0, swapUsed: 0, localSnapshots: 0))
        let many = big.node(atPath: "/Users/me/Many")!, clock = ContinuousClock()
        var l = FolderListing.make(many), tiles: [Tile] = []
        let t1 = clock.measure { for _ in 0..<10 { l = .make(many) } } / 10
        check(l.entries.reduce(l.foldedBytes) { $0 + $1.bytes } == many.totalAllocated, "50k bytes counted"); check(l.entries.count + l.foldedCount == 50_001, "50k items counted")
        let cache = Treemap.Cache(), me = big.node(atPath: "/Users/me")!, ml = FolderListing.make(me)
        let t2 = clock.measure { for i in 0..<60 { tiles = Treemap.tiles(listing: ml, node: me, rules: nil, kind: .other, size: CGSize(width: 700 + i, height: 560), cache: cache) } } / 60
        check(tiles.count < 1500, "tiles capped"); check(ml.denied.count == 326, "unreadable folders kept")
        for t in tiles where t.level == 0 { for u in tiles where u.level == 0 && u.id < t.id { let x = t.rect.intersection(u.rect); check(x.isNull || x.width < 0.01 || x.height < 0.01, "tiles don't overlap") } }
        print("list 50,000 children: \(t1); lay out \(tiles.count) tiles: \(t2)")
        print("\(count) checks, \(failed) failed")
        return failed == 0
    }
}
