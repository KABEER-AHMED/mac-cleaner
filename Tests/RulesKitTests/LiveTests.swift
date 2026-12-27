import CleanerCore
import Foundation
import Testing
@testable import RulesKit

/// Reads this Mac's real folders and prints what would be suggested. Changes nothing: it only calls Remover.prepare.
/// Run with: MC_LIVE=1 swift test --filter LiveTests
@Suite(.enabled(if: ProcessInfo.processInfo.environment["MC_LIVE"] == "1")) struct LiveTests {
    @Test func everyItemOnThisMac() async throws {
        let home = SafetyPolicy().home, data = ScanResult.dataPrefix, clock = ContinuousClock()
        // Only the places rules look at; the rest of the system part of the disk is skipped.
        let system = ["/Applications", "/Users", "/Library/Developer/CoreSimulator", "/opt/anaconda3/pkgs", "/private/var/vm", "/System/Library/AssetsV2", "/macOS Install Data"]
        var t = clock.now
        let scan = TreeBuilder.scan(data, logical: false) { full in
            let p = String(full.dropFirst(data.count))
            return system.contains { p == $0 || p.hasPrefix($0 + "/") || $0.hasPrefix(p + "/") } && !p.hasSuffix(".photoslibrary")
        }
        print("walk \(clock.now - t)"); t = clock.now
        let items = await CleanupRules().items(in: scan)
        print("rules \(clock.now - t), \(items.count) items"); t = clock.now
        let plan = await Remover().prepare(items)
        print("prepare \(clock.now - t)")

        for i in items {
            let method = switch i.method { case .trash: "trash"; case .deleteRebuildable: "delete"; case .tool(let c): c.displayText; case .manual: "manual" }
            let why = i.isRemovable ? Set(plan.refused.filter { $0.item.id == i.id }.map(\.reason)).sorted().joined(separator: "; ") : ""
            let used = i.lastUsed?.formatted(.iso8601.year().month().day()) ?? "-"
            print("ITEM", i.category.rawValue, Bytes.string(i.sizeOnDisk), "frees", i.reclaimable.map(Bytes.string) ?? "?", i.tier.rawValue, method, used, i.title, "[\(i.paths.count)]", i.blockingApps.map(\.name).joined(separator: ","), why.isEmpty ? "" : "REFUSED: " + why, separator: " | ")
            #expect(FileManager.default.fileExists(atPath: i.paths.first ?? "/"), "\(i.title)")
            if i.isRemovable, !i.method.isTool { for r in plan.refused where r.item.id == i.id { #expect(r.reason.hasPrefix("Quit "), "\(i.title): \(r.reason)") } }
        }
        #expect(home.hasPrefix("/Users/"))
        #expect(CleanupRules.withoutOverlaps(items).count == items.count)
    }
}
extension RemovalMethod { var isTool: Bool { if case .tool = self { true } else { false } } }
