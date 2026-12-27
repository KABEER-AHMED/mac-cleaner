import Foundation
import Testing
@testable import CleanerCore
@testable import UICore
@testable import UIMain

let sandRoot = String(cString: realpath(NSTemporaryDirectory(), nil)) + "/mc-model-tests"
/// A door that holds callers until opened.
final class Door: @unchecked Sendable {
    private let l = NSLock(); private var open = false, n = 0
    var held: Int { l.withLock { n } }
    func release() { l.withLock { open = true } }
    func pass() async { l.withLock { n += 1 }; while !l.withLock({ open }) { try? await Task.sleep(for: .milliseconds(4)) } }
}
struct BoxTrash: Trashing { let dir: String
    func trash(_ p: String) throws -> String? { guard p.hasPrefix(sandRoot + "/") else { fatalError() }; let d = dir + "/" + UUID().uuidString; try FileManager.default.moveItem(atPath: p, toPath: d); return d } }
struct OffTools: ToolRunning { func run(_ c: ToolCommand) async -> ToolResult { fatalError("no tools") } }
struct Quiet: RunningAppChecking { func isRunning(bundleID: String) -> Bool { false } }

final class E: CleanerEngine, @unchecked Sendable {
    let mock = MockEngine(), base: String, home: String, log: HistoryStore, remover: Remover
    var clean: [CleanupItem] = [], large: [CleanupItem] = [], appsInv = AppInventory(apps: [], orphans: [])
    var cln: Door?, prep: Door?, vol: Door?, scn: Door?, dup: [Door] = [], report: [@Sendable (Double, String) -> Void] = [], cancelled: [Bool] = []
    var volCalls = 0, scans = 0, runs = 0
    init() throws {
        base = sandRoot + "/" + UUID().uuidString; home = base + "/home"
        for d in ["home/Library/Caches", "home/Downloads", "home/Library/Application Support", "Applications", "trash"] { try FileManager.default.createDirectory(atPath: base + "/" + d, withIntermediateDirectories: true) }
        log = HistoryStore(file: URL(fileURLWithPath: base + "/h.jsonl"))
        remover = Remover(policy: SafetyPolicy(testHome: home, testApplications: base + "/Applications"), apps: Quiet(), trash: BoxTrash(dir: base + "/trash"), tools: OffTools(), log: log)
    }
    deinit { try? FileManager.default.removeItem(atPath: base) }
    func dir(_ rel: String) throws -> String { let p = home + "/" + rel; try FileManager.default.createDirectory(atPath: p, withIntermediateDirectories: true); try "x".write(toFile: p + "/f", atomically: false, encoding: .utf8); return p }
    func hasFullDiskAccess() async -> Bool { true }
    func volumeFacts() async throws -> VolumeFacts { volCalls += 1; await vol?.pass(); return try await mock.volumeFacts() }
    func scan(progress: @escaping @Sendable (ScanProgress) -> Void) async throws -> ScanResult { scans += 1; await scn?.pass(); return try await mock.scan(progress: progress) }
    func cleanupItems(_ s: ScanResult) async -> [CleanupItem] { await cln?.pass(); return clean }
    func appInventory(_ s: ScanResult) async -> AppInventory { appsInv }
    func largeFiles(_ s: ScanResult) async -> [CleanupItem] { large }
    func duplicates(_ s: ScanResult, progress: @escaping @Sendable (Double, String) -> Void) async throws -> [DuplicateGroup] { let i = report.count; report.append(progress); cancelled.append(false); await withTaskCancellationHandler { await dup[i].pass() } onCancel: { self.cancelled[i] = true }; return [] }
    func prepare(_ i: [CleanupItem]) async -> RemovalPlan { await prep?.pass(); return await remover.prepare(i) }
    func execute(_ p: RemovalPlan, progress: @escaping @Sendable (Int, Int, String) -> Void) async -> RemovalReport { runs += 1; return await remover.execute(p, progress: progress) }
    func history() async -> [HistoryEntry] { log.all() }
}
func mk(_ id: String, _ p: [String], _ gb: Double, _ m: RemovalMethod = .deleteRebuildable) -> CleanupItem { .init(id: id, category: .appCaches, title: id, explanation: "", paths: p, sizeOnDisk: Int64(gb * 1e9), reclaimable: Int64(gb * 1e9), tier: .safe, method: m) }
func there(_ p: String) -> Bool { var s = stat(); return lstat(p, &s) == 0 }
@MainActor func wait(_ s: Double = 2, _ f: () -> Bool) async { let e = Date() + s; while !f(), Date() < e { try? await Task.sleep(for: .milliseconds(4)) } }

/// Bugs found in review; each test states what a user should get. Works only in a throwaway folder with a pretend Trash.
@MainActor @Suite(.serialized) struct AppModelTests {
    @Test func app1a_noStalePlanDuringScan() async throws {
        let e = try E(), p = try e.dir("Library/Caches/A"); e.clean = [mk("A", [p], 1)]
        let m = AppModel(engine: e); await m.startScan(); let d = Door(), s = Door(); e.prep = d
        let r = Task { await m.review(m.cleanup!) }; await wait { d.held == 1 }
        e.scn = s; let t = Task { await m.startScan() }; await wait { s.held == 1 }
        d.release(); await r.value
        #expect(m.phase == .scanning); #expect(m.pendingPlan == nil, "sheet opened during scan")
        if let x = m.pendingPlan { await m.confirm(x) }
        #expect(e.runs == 0, "removed during scan"); s.release(); await t.value
        #expect(there(p) || m.scanIsStale || m.cleanup!.isEmpty, "gone item listed again, no notice")
    }
    @Test func app1b_noScanBesideRemoval() async throws {
        let e = try E(), p = try e.dir("Library/Caches/A"); e.clean = [mk("A", [p], 1)]
        let m = AppModel(engine: e); await m.startScan(); await m.review(m.cleanup!); let v = Door(); e.vol = v; let plan = m.pendingPlan!
        let c = Task { await m.confirm(plan) }; await wait { v.held == 1 }
        #expect(m.removing != nil, "gap: the app doesn't know a removal is on its way")
        let s = Door(); e.scn = s; let t = Task { await m.startScan() }; await wait(0.4) { m.phase == .scanning }
        #expect(m.phase != .scanning, "scan started beside the removal")
        v.release(); await c.value; s.release(); await t.value
    }
    @Test func app3_partRefused() async throws {
        let e = try E(), a = try e.dir("Library/Caches/A"), b = try e.dir("Library/Caches/B"); chflags(b, UInt32(UF_IMMUTABLE)); defer { chflags(b, 0) }
        e.clean = [mk("M", [a, b], 10)]; let m = AppModel(engine: e); await m.startScan(); await m.review(m.cleanup!); await m.confirm(m.pendingPlan!)
        #expect(!there(a)); #expect(there(b))
        #expect(m.lastReport!.removedItemIDs.isEmpty, "counted as removed"); #expect(m.cleanup!.first?.paths == [b], "should stay with what is left: \(m.cleanup!.map(\.paths))")
        #expect(m.lastReport!.outcomes.contains { !$0.succeeded }, "status bar has nothing to report")
        #expect(m.history.compactMap(\.bytes).reduce(0, +) < 10_000_000_000, "history claims the full size")
    }
    @Test func app3_restAlreadyGone() async throws {
        let e = try E(), a = try e.dir("Library/Caches/A"), b = try e.dir("Library/Caches/B"); e.clean = [mk("M", [a, b], 10)]
        let m = AppModel(engine: e); await m.startScan(); try FileManager.default.removeItem(atPath: b); await m.review(m.cleanup!); await m.confirm(m.pendingPlan!)
        #expect(m.lastReport!.removedItemIDs == ["M"]); #expect(m.cleanup!.isEmpty)
    }
    @Test func app4_partFailed() async throws {
        let e = try E(), a = try e.dir("Library/Caches/A"), b = try e.dir("Library/Caches/B"); e.clean = [mk("M", [a, b], 10)]
        let m = AppModel(engine: e); await m.startScan(); m.selection = ["M"]; await m.review(m.cleanup!)
        chflags(b, UInt32(UF_IMMUTABLE)); defer { chflags(b, 0) }; await m.confirm(m.pendingPlan!)
        #expect(!there(a)); #expect(m.scanIsStale, "no out-of-date notice"); #expect(m.cleanup!.first?.paths == [b]); #expect(m.cleanup!.first?.sizeOnDisk != 10_000_000_000)
    }
    @Test func app4_oneFolderHalfDeleted() async throws {
        let e = try E(), a = try e.dir("Library/Caches/A"); for n in 0..<20 { _ = try e.dir("Library/Caches/A/s\(n)") }; let l = a + "/s9/f"; chflags(l, UInt32(UF_IMMUTABLE)); defer { chflags(l, 0) }
        e.clean = [mk("M", [a], 10)]; let m = AppModel(engine: e); await m.startScan(); await m.review(m.cleanup!); await m.confirm(m.pendingPlan!)
        #expect(m.scanIsStale, "part is gone, no notice")
    }
    @Test func app5_historyTotal() async throws {
        let e = try E(), a = try e.dir("Library/Caches/A"), b = try e.dir("Library/Caches/B"), c = try e.dir("Library/Caches/C"); e.clean = [mk("Two", [a, b], 13), mk("One", [c], 0.5)]
        let m = AppModel(engine: e); await m.startScan(); await m.review(m.cleanup!); let promised = m.pendingPlan!.expectedBytes; await m.confirm(m.pendingPlan!)
        #expect(m.history.filter { $0.status == .done }.reduce(0) { $0 + ($1.bytes ?? 0) } == promised)
    }
    @Test func app6_insideRemoved() async throws {
        let e = try E(), a = try e.dir("Library/Application Support/App"), c = try e.dir("Library/Application Support/App/Cache"); let keep = try e.dir("Library/Application Support/App2")
        e.clean = [mk("cache", [c], 3), mk("mixed", [a + "/f", keep], 2, .trash), mk("other", [keep], 1, .trash)]; e.appsInv = .init(apps: [], orphans: [mk("app", [a], 5, .trash)])
        let m = AppModel(engine: e); await m.startScan(); m.selection = ["cache", "app"]; await m.review(m.apps!.orphans); await m.confirm(m.pendingPlan!)
        #expect(!there(a)); #expect(m.cleanup!.map(\.id) == ["mixed", "other"]); #expect(m.selection.isEmpty); #expect(m.cleanup!.first { $0.id == "mixed" }?.paths == [keep])
    }
    @Test func app7_cancelStaysCancelled() async throws {
        let e = try E(), a = try e.dir("Library/Caches/A"); e.clean = [mk("A", [a], 1)]; let m = AppModel(engine: e); await m.startScan(); await m.review(m.cleanup!)
        let d = Door(); e.prep = d; let r = Task { await m.review(m.cleanup!) }; await wait { d.held == 1 }; m.pendingPlan = nil; d.release(); await r.value
        #expect(m.pendingPlan == nil, "sheet came back after Cancel")
        await m.review(m.cleanup!); let old = m.pendingPlan?.id; #expect(old != nil); await m.review(m.cleanup!); #expect(m.pendingPlan != nil && m.pendingPlan?.id != old, "Check Again must still work")
    }
    @Test func app7b_confirmDuringRecheck() async throws {
        let e = try E(), a = try e.dir("Library/Caches/A"); e.clean = [mk("A", [a], 1)]; let m = AppModel(engine: e); await m.startScan(); await m.review(m.cleanup!)
        let d = Door(), p = m.pendingPlan!; e.prep = d; let r = Task { await m.review(m.cleanup!) }; await wait { d.held == 1 }; await m.confirm(p); d.release(); await r.value
        #expect(!there(a)); #expect(m.pendingPlan == nil, "sheet reopened after the removal it asked about")
    }
    @Test func app8_oldSearch() async throws {
        let e = try E(), m = AppModel(engine: e); await m.startScan(); let x = Door(), y = Door(); e.dup = [x, y]
        let a = Task { await m.findDuplicates() }; await wait { e.report.count == 1 }; await m.startScan(); let b = Task { await m.findDuplicates() }; await wait { e.report.count == 2 }
        #expect(e.cancelled == [true, false], "old search still reading files"); e.report[1](0.05, "new"); await wait { m.duplicateProgress?.text == "new" }; e.report[0](0.9, "old"); await wait(0.3) { m.duplicateProgress?.text == "old" }
        #expect(m.duplicateProgress?.text == "new"); x.release(); y.release(); await a.value; await b.value; #expect(m.duplicates != nil && m.duplicateProgress == nil)
    }
    @Test func app9_12_state() async throws {
        let e = try E(), m = AppModel(engine: e); await m.startScan(); let st = MainState(); st.adopt(m.scan); _ = st.overview(of: m.scan!); st.open(m.scan!.node(atPath: "/Users/me/Library")!)
        let was = st.trail.map(\.name); weak var lib = m.scan!.node(atPath: "/Users/me/Library/Caches"); #expect(lib != nil)
        let s = Door(); e.scn = s; let t = Task { await m.startScan() }; await wait { s.held == 1 }; st.adopt(m.scan)
        let freed = lib == nil; #expect(freed, "old tree still in memory"); s.release(); await t.value; st.adopt(m.scan); let now = st.trail.map(\.name); #expect(now == was)
    }
    @Test func app11_freeSpaceOnActivation() async throws { let e = try E(), m = AppModel(engine: e); await m.startScan(); let n = e.volCalls; await m.refreshAccess(); #expect(e.volCalls > n) }
    @Test func app14_earlyStop() async throws {
        let e = try E(), m = AppModel(engine: e), v = Door(); e.vol = v; let t = Task { await m.startScan() }; await wait { v.held == 1 }; m.stopScan(); v.release(); await t.value
        #expect(e.scans == 0 && m.phase == .idle)
    }
    @Test func quickListsDontWaitForSlowOnes() async throws {
        let e = try E(), m = AppModel(engine: e), slow = Door(); e.cln = slow; e.large = [mk("L", [e.home + "/Downloads/x"], 1, .trash)]
        let t = Task { await m.startScan() }; await wait { m.largeFiles != nil && m.apps != nil }
        #expect(m.largeFiles?.count == 1); #expect(m.apps != nil); #expect(m.cleanup == nil); slow.release(); await t.value; #expect(m.cleanup != nil)
    }
    @Test func removedWhileCleanupListIsPending() async throws {
        let e = try E(), p = try e.dir("Library/Caches/A"), slow = Door(); e.cln = slow; e.clean = [mk("clean:A", [p], 1)]; e.appsInv = .init(apps: [], orphans: [mk("orphan:A", [p], 1)])
        let m = AppModel(engine: e); let t = Task { await m.startScan() }; await wait { m.apps != nil }
        await m.review(m.apps!.orphans); await m.confirm(m.pendingPlan!); #expect(!there(p)); slow.release(); await t.value
        #expect(m.cleanup?.isEmpty == true, "gone item listed again")
    }
}
