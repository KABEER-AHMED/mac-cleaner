import CleanerCore
import Foundation
import Testing
@testable import InventoryKit

private func noise(_ seed: UInt8, _ n: Int = 300_000) -> Data { var x = UInt32(seed) &+ 1; return Data((0..<n).map { _ in x = x &* 1664525 &+ 1013904223; return UInt8(truncatingIfNeeded: x >> 16) }) }

@Suite struct LargeFileTests {
    @Test func onlyTheUsersOwnFiles() async throws {
        let b = try Box(); let d = noise(1)
        let movie = try b.file("Movies/Films/a.mkv", d); let top = try b.file("big.iso", d); try b.file("Movies/small.txt", Data([1]))
        for f in [".lmstudio/models/m.gguf", "Library/Caches/x/y", "Documents/App.app/Contents/x", "Pictures/P.photoslibrary/o/x", "Home/p/.git/objects/x", "Home/p/node_modules/x/y", "Home/p/.venv/x", "Applications/z.app/x", "Movies/.hidden"] { try b.file(f, d) }
        b.used[movie] = Date().addingTimeInterval(-90 * 86400)
        let l = await LargeFileFinder(home: b.home, minimumSize: 200_000, probe: b.probe).find(in: b.scan())
        #expect(Set(l.flatMap(\.paths)) == [movie, top])
        let m = l.first { $0.paths == [movie] }!
        #expect(m.title == "a.mkv" && m.explanation.hasPrefix("In Movies › Films. Last opened") && m.lastUsed == b.used[movie] && m.category == .files && m.method == .trash && m.tier == .review)
        #expect(l.first { $0.paths == [top] }!.explanation.contains("your home folder. Last changed"))
    }
    @Test func clonesReportPrivateSize() async throws {
        let b = try Box(); let p = try b.file("Movies/a.mov", noise(2, 3_000_000)); #expect(clonefile(p, b.home + "/Movies/b.mov", 0) == 0)
        let l = await LargeFileFinder(home: b.home, minimumSize: 200_000, probe: b.probe).find(in: b.scan())
        #expect(l.count == 2 && l.allSatisfy { $0.reclaimable! < 100_000 && $0.sizeOnDisk > 2_000_000 && $0.explanation.contains("shares space") })
    }
}

@Suite struct DuplicateTests {
    func find(_ b: Box, _ min: Int64 = 100_000) async throws -> [DuplicateGroup] { try await DuplicateFinder(home: b.home, minimumSize: min, probe: b.probe).find(in: b.scan()) { _, _ in } }

    @Test func findsRealCopiesAndKeepsTheFiledOne() async throws {
        let b = try Box(); let d = noise(1)
        let loose = try b.file("Downloads/r.pdf", d), kept = try b.file("Documents/Work/r.pdf", d), copy = try b.file("Documents/Work/r copy.pdf", d), one = try b.file("Documents/Work/r (1).pdf", d)
        try b.file("Documents/other.pdf", noise(2)); var middle = d; middle[100_000] ^= 1; try b.file("Documents/almost.pdf", middle)
        let g = try await find(b); try #require(g.count == 1)
        #expect(g[0].keep == kept && Set(g[0].extras.flatMap(\.paths)) == [loose, copy, one] && g[0].fileSize == 300_000)
        #expect(g[0].extras.allSatisfy { $0.survivor == kept && $0.method == .trash && $0.category == .duplicates && ($0.reclaimable ?? 0) >= 300_000 })
        #expect(g[0].wasted >= 900_000)
        let plan = await Remover(policy: SafetyPolicy(testHome: b.home, testApplications: b.apps)).prepare(g[0].extras); #expect(plan.removals.count == 3 && plan.refused.isEmpty)
    }
    @Test func skipsWhatIsNotTheUsers() async throws {
        let b = try Box(); let d = noise(3); try b.file("Documents/a.bin", d); try b.file("Home/p/package.json", Data([1]))
        for f in ["Documents/X.app/a", "Pictures/L.photoslibrary/a", ".hidden/a", "Home/p/.git/a", "Home/p/node_modules/a", "Home/p/dist/a", "Home/p/venv/a", "Home/p/.next/a", "Library/Caches/a/a", "Applications/a", "Documents/.a"] { try b.file(f, d) }
        #expect(try await find(b).isEmpty)
    }
    @Test func linksAndClonesFreeNothing() async throws {
        let b = try Box(); let p = try b.file("Documents/a.bin", noise(4, 3_000_000))
        #expect(link(p, b.home + "/Documents/hard.bin") == 0); try FileManager.default.createSymbolicLink(atPath: b.home + "/Documents/soft.bin", withDestinationPath: p)
        #expect(try await find(b).isEmpty)
        let q = try b.file("Movies/c.bin", noise(5, 3_000_000)); #expect(clonefile(q, b.home + "/Movies/d.bin", 0) == 0)
        #expect(try await find(b).isEmpty)
        // A separate third copy is worth removing, even from a tidier place than the two clones.
        let r = try b.file("Documents/e.bin", noise(5, 3_000_000)); let g = try await find(b)
        #expect(g.count == 1 && g[0].extras.map(\.paths) == [[r]] && g[0].keep.hasPrefix(b.home + "/Movies/"))
    }
    @Test func projectCopyStays() async throws {
        let b = try Box(); let d = noise(6); let l = try b.file("Documents/logo.bin", d), p = try b.file("Home/site/assets/logo.bin", d); try b.file("Home/site/package.json", Data([1]))
        let g = try await find(b); #expect(g.count == 1 && g[0].keep == p && g[0].extras[0].paths == [l])
        try b.file("Home/two/package.json", Data([1])); try b.file("Home/two/logo.bin", d)
        #expect(try await find(b)[0].extras.contains { $0.explanation.contains("part of the project") })
    }
    @Test func progressAndCancelling() async throws {
        let b = try Box(); for i in 0..<6 { try b.file("Documents/\(i).bin", noise(7, 2_000_000)) }
        final class Log: @unchecked Sendable { let l = NSLock(); var v: [Double] = []; func add(_ d: Double) { l.withLock { v.append(d) } } }
        let log = Log(), scan = b.scan(), f = DuplicateFinder(home: b.home, minimumSize: 100_000, probe: b.probe)
        _ = try await f.find(in: scan) { d, _ in log.add(d) }
        #expect(log.v.first == 0 && log.v.last == 1 && log.v == log.v.sorted())
        let t = Task { try await f.find(in: scan) { _, _ in withUnsafeCurrentTask { $0?.cancel() } } }; t.cancel()
        await #expect(throws: CancellationError.self) { try await t.value }
    }
    @Test func copyNames() {
        for n in ["a copy.txt", "a copy 2.txt", "a (1).txt", "a(3).txt", "Copy of a.txt", "a_copy.txt"] { #expect(DuplicateFinder.looksCopied("/x/" + n), "\(n)") }
        for n in ["a.txt", "copyright.txt", "photocopy.txt", "a (final).txt", "Trip (2024) b.txt"] { #expect(!DuplicateFinder.looksCopied("/x/" + n), "\(n)") }
    }
}
