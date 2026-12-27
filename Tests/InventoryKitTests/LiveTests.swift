import CleanerCore
import Foundation
import Testing
@testable import InventoryKit

/// Reads the real Mac, changes nothing. Run with: MC_LIVE=1 swift test --filter LiveInventory
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["MC_LIVE"] == "1")) struct LiveInventory {
    @Test func report() async throws {
        let home = SafetyPolicy().home, clock = ContinuousClock(); var t = clock.now
        func lap(_ s: String) { print("⏱ \(s): \(clock.now - t)"); t = clock.now }
        // Leaves out the slowest corners so this takes about a minute.
        let skip: Set<String> = ["node_modules", ".git", "Xcode.app", "CoreSimulator", ".Trash"]
        let scan = Walk("/", threshold: 1_000_000, only: { p in
            let n = (p as NSString).lastPathComponent
            if skip.contains(n) { return false }
            if p == "/Users" || p == "/Applications" || p == "/Library" || p == home { return true }
            return p.hasPrefix("/Applications/") || p.hasPrefix(home + "/") || p.hasPrefix("/Library/Application Support") || p.hasPrefix("/Library/SystemExtensions")
        }).result()
        lap("walk, \(scan.root.totalFiles) files")
        let inv = await AppInventoryBuilder().build(from: scan); lap("apps and leftovers")
        for a in inv.apps { print("APP \(a.name) [\(a.bundleID)] \(a.version) \(Bytes.string(a.bundleSize)) + \(Bytes.string(a.totalSize - a.bundleSize))\(a.fromAppStore ? " store" : "")\(a.isRunning ? " running" : "") used \(a.lastUsed.map(FileRules.ago) ?? "?") \(a.bundleItem.tier)")
            for d in a.data { print("    \(d.title): \(Bytes.string(d.sizeOnDisk))\(d.reclaimable == nil ? " (unknown)" : "") \(d.tier) \(d.paths.map { $0.replacing(home, with: "~") })") } }
        for o in inv.orphans { print("ORPHAN \(o.title) \(Bytes.string(o.sizeOnDisk))\(o.reclaimable == nil ? " (unknown)" : "") — \(o.explanation)\n    \(o.paths.map { $0.replacing(home + "/Library", with: "") })") }
        let large = await LargeFileFinder().find(in: scan); lap("large files")
        // Counts only: file names are the user's business.
        print("LARGE \(large.count) files, \(Bytes.string(large.reduce(0) { $0 + $1.sizeOnDisk })), opened date known for \(large.count { $0.lastUsed != nil }), not removable \(large.count { !$0.isRemovable })")
        let min = Int64(ProcessInfo.processInfo.environment["MC_DUP_MIN"] ?? "") ?? 1_000_000
        let dups = try await DuplicateFinder(minimumSize: min).find(in: scan) { _, _ in }; lap("duplicates")
        print("DUPLICATES \(dups.count) groups, \(dups.reduce(0) { $0 + $1.extras.count }) extra copies, \(Bytes.string(dups.reduce(0) { $0 + $1.wasted }))")
        for g in dups { #expect(!g.extras.isEmpty && g.extras.allSatisfy { $0.survivor == g.keep && $0.paths != [g.keep] }) }
        let all = inv.apps.flatMap { $0.data.flatMap(\.paths) } + inv.orphans.flatMap(\.paths)
        #expect(all.count == Set(all).count); #expect(!inv.orphans.contains { $0.paths.contains { $0.contains("com.apple") } })
    }
}
