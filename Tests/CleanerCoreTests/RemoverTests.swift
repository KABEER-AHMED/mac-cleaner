import Foundation
import Testing
@testable import CleanerCore

/// Every test works in its own throwaway folder. Nothing real is touched and the real Trash is never used.
final class Sandbox: @unchecked Sendable {
    let base: String, home: String, apps: String, trashDir: String
    let running = FakeApps(), tools = FakeTools()
    lazy var policy = SafetyPolicy(testHome: home, testApplications: apps)
    lazy var remover = Remover(policy: policy, apps: running, trash: FakeTrash(dir: trashDir), tools: tools, log: HistoryStore(file: URL(fileURLWithPath: base + "/history.jsonl")))
    init() throws {
        // realpath: the policy refuses paths that contain links, and /var is one.
        let tmp = String(cString: realpath(NSTemporaryDirectory(), nil))
        base = tmp + "/mc-test-" + UUID().uuidString; home = base + "/home"; apps = base + "/Applications"; trashDir = base + "/trash"
        for d in [home + "/Library/Caches", apps, trashDir] { try FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true) }
    }
    deinit { try? FileManager.default.removeItem(atPath: base) }
    @discardableResult func file(_ rel: String, _ text: String = "x") throws -> String {
        let p = home + "/" + rel
        try FileManager.default.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: p, atomically: false, encoding: .utf8); return p
    }
    func exists(_ p: String) -> Bool { var s = stat(); return lstat(p, &s) == 0 }
    func item(_ paths: [String], _ m: RemovalMethod, survivor: String? = nil, blocking: [AppRef] = []) -> CleanupItem {
        CleanupItem(id: paths.joined(), category: .files, title: "t", explanation: "", paths: paths, sizeOnDisk: 1, reclaimable: 1, tier: .safe, method: m, blockingApps: blocking, survivor: survivor)
    }
    func run(_ items: [CleanupItem], between: () throws -> Void = {}) async throws -> (RemovalPlan, RemovalReport) {
        let plan = await remover.prepare(items); try between()
        return (plan, await remover.execute(plan) { _, _, _ in })
    }
}
final class FakeApps: RunningAppChecking, @unchecked Sendable { var ids = Set<String>(); func isRunning(bundleID: String) -> Bool { ids.contains(bundleID) } }
final class FakeTools: ToolRunning, @unchecked Sendable { var ran: [ToolCommand] = []; func run(_ c: ToolCommand) async -> ToolResult { ran.append(c); return .init(status: 0, output: "") } }
struct FakeTrash: Trashing { let dir: String
    func trash(_ p: String) throws -> String? { let d = dir + "/" + UUID().uuidString; try FileManager.default.moveItem(atPath: p, toPath: d); return d } }

@Suite struct RemoverTests {
    @Test func deletesCacheAndLogsIt() async throws {
        let s = try Sandbox(); try s.file("Library/Caches/foo/a/b.txt"); let foo = s.home + "/Library/Caches/foo"
        let (_, r) = try await s.run([s.item([foo], .deleteRebuildable)])
        #expect(r.outcomes.allSatisfy { $0.succeeded }); #expect(!s.exists(foo)); #expect(s.exists(s.home + "/Library/Caches"))
        let h = HistoryStore(file: URL(fileURLWithPath: s.base + "/history.jsonl")).all()
        #expect(h.count == 1 && h[0].status == .done)
    }
    @Test func neverFollowsLinksInsideFolder() async throws {
        let s = try Sandbox(); let keep = try s.file("Documents/keep.txt"); try s.file("Library/Caches/foo/x")
        try FileManager.default.createSymbolicLink(atPath: s.home + "/Library/Caches/foo/link", withDestinationPath: s.home + "/Documents")
        let (_, r) = try await s.run([s.item([s.home + "/Library/Caches/foo"], .deleteRebuildable)])
        #expect(r.outcomes[0].succeeded); #expect(s.exists(keep))
    }
    @Test func refusesLinksAnywhereInPath() async throws {
        let s = try Sandbox(); let keep = try s.file("Documents/keep.txt")
        try FileManager.default.createSymbolicLink(atPath: s.home + "/Library/Caches/evil", withDestinationPath: s.home + "/Documents")
        for p in ["/Library/Caches/evil", "/Library/Caches/evil/keep.txt"] { for m in [RemovalMethod.trash, .deleteRebuildable] {
            let plan = await s.remover.prepare([s.item([s.home + p], m)]); #expect(plan.removals.isEmpty) } }
        #expect(s.exists(keep))
    }
    @Test func refusesSwapAfterConfirm() async throws {
        let s = try Sandbox(); try s.file("Library/Caches/foo/x"); let keep = try s.file("Documents/keep.txt"); let foo = s.home + "/Library/Caches/foo"
        let (_, r) = try await s.run([s.item([foo], .deleteRebuildable)]) {
            try FileManager.default.moveItem(atPath: foo, toPath: s.home + "/old")
            try FileManager.default.moveItem(atPath: s.home + "/Documents", toPath: foo)
        }
        #expect(!r.outcomes[0].succeeded); #expect(!s.exists(keep)); #expect(s.exists(foo + "/keep.txt"))
    }
    @Test func refusesFileEditedAfterConfirm() async throws {
        let s = try Sandbox(); let f = try s.file("Downloads/a.txt", "one")
        let (_, r) = try await s.run([s.item([f], .trash)]) { try "changed!".write(toFile: f, atomically: false, encoding: .utf8) }
        #expect(!r.outcomes[0].succeeded); #expect(s.exists(f))
    }
    @Test(arguments: ["", "/", "Library/Caches/foo", "~/Library/Caches/foo"]) func refusesMalformed(_ p: String) async throws {
        let s = try Sandbox(); let plan = await s.remover.prepare([s.item([p], .trash)]); #expect(plan.removals.isEmpty)
    }
    @Test func refusesDotDotAndTrailingSlash() async throws {
        let s = try Sandbox(); try s.file("Library/Caches/foo/x"); try s.file("Documents/d")
        for p in ["/Library/Caches/foo/../../../Documents", "/Library/Caches/foo/", "/Library/Caches/./foo", "/Library//Caches/foo"] {
            #expect(await s.remover.prepare([s.item([s.home + p], .trash)]).removals.isEmpty) }
    }
    @Test(arguments: ["Library", "library/keychains", "Library/Keychains/a", "Library/Application Support", "Library/Application Support/ZEN/Profiles", "Documents", "DOCUMENTS", ".ssh/id", "Pictures/My.photoslibrary", "Pictures/My.photoslibrary/db", "Library/Caches", "Library/Containers/com.apple.Notes", "Library/Group Containers/243LU875E5.groups.com.apple.podcasts", "Library/Preferences", "Library/Unknown/x", ".config/gh", ".lmstudio/models", ".claude/x"])
    func protectedPlaces(_ rel: String) async throws {
        let s = try Sandbox(); try s.file(rel + "/inner")
        for m in [RemovalMethod.trash, .deleteRebuildable] { #expect(await s.remover.prepare([s.item([s.home + "/" + rel], m)]).removals.isEmpty, "\(rel) \(m)") }
    }
    @Test func homeAndOutsideRefused() async throws {
        let s = try Sandbox(); try FileManager.default.createDirectory(atPath: s.base + "/other", withIntermediateDirectories: true)
        for p in [s.home, s.base, s.base + "/other", s.apps, "/usr/bin/true", "/System/Library", "/private/etc/hosts", "/Library/Keychains"] {
            #expect(await s.remover.prepare([s.item([p], .trash)]).removals.isEmpty, "\(p)") }
    }
    @Test func permanentOnlyOnRebuildableList() async throws {
        let s = try Sandbox(); let a = try s.file("Downloads/a"); try s.file("Library/Caches/foo/deep/x"); try s.file(".npm/_cacache/x")
        #expect(await s.remover.prepare([s.item([a], .deleteRebuildable)]).removals.isEmpty)
        #expect(await s.remover.prepare([s.item([s.home + "/Library/Caches/foo/deep"], .deleteRebuildable)]).removals.isEmpty)
        #expect(await s.remover.prepare([s.item([s.home + "/.npm/_cacache"], .deleteRebuildable)]).removals.count == 1)
    }
    @Test func editorExtensionInUseIsKept() async throws {
        let s = try Sandbox(); try s.file(".vscode/extensions/a.b-1.0/x"); try s.file(".vscode/extensions/a.b-2.0/x")
        let e = s.home + "/.vscode/extensions/"
        #expect(await s.remover.prepare([s.item([e + "a.b-1.0"], .deleteRebuildable)]).removals.isEmpty) // no registry: refuse
        try s.file(".vscode/extensions/extensions.json", #"[{"identifier":{"id":"a.b"},"relativeLocation":"a.b-2.0"}]"#)
        let plan = await s.remover.prepare([s.item([e + "a.b-1.0"], .deleteRebuildable), s.item([e + "A.B-2.0"], .deleteRebuildable)])
        #expect(plan.removals.map(\.path) == [e + "a.b-1.0"])
    }
    @Test func duplicateNeedsLivingTwin() async throws {
        let s = try Sandbox(); let a = try s.file("Downloads/a", "same"), b = try s.file("Downloads/b", "same"), c = try s.file("Downloads/c", "diff")
        #expect(await s.remover.prepare([s.item([a], .trash, survivor: c)]).removals.isEmpty)
        #expect(await s.remover.prepare([s.item([a], .trash, survivor: a)]).removals.isEmpty)
        let (_, r) = try await s.run([s.item([a], .trash, survivor: b)]) { try FileManager.default.removeItem(atPath: b) }
        #expect(!r.outcomes[0].succeeded); #expect(s.exists(a))
    }
    @Test func bothCopiesCannotGo() async throws {
        let s = try Sandbox(); let a = try s.file("Downloads/a", "same"), b = try s.file("Downloads/b", "same")
        let (_, r) = try await s.run([s.item([a], .trash, survivor: b), s.item([b], .trash, survivor: a)])
        #expect(r.outcomes.filter(\.succeeded).count == 1); #expect(s.exists(a) != s.exists(b))
    }
    @Test func hardLinkIsNotATwin() async throws {
        let s = try Sandbox(); let a = try s.file("Downloads/a", "same"); link(a, s.home + "/Downloads/b")
        #expect(await s.remover.prepare([s.item([a], .trash, survivor: s.home + "/Downloads/b")]).removals.isEmpty)
    }
    @Test func runningAppBlocks() async throws {
        let s = try Sandbox(); try s.file("Library/Caches/foo/x"); let foo = s.home + "/Library/Caches/foo", app = AppRef(bundleID: "x.y", name: "Y")
        let (_, r) = try await s.run([s.item([foo], .deleteRebuildable, blocking: [app])]) { s.running.ids = ["x.y"] }
        #expect(!r.outcomes[0].succeeded); #expect(s.exists(foo))
        #expect(await s.remover.prepare([s.item([foo], .deleteRebuildable, blocking: [app])]).removals.isEmpty)
    }
    @Test func planWorksOnce() async throws {
        let s = try Sandbox(); try s.file("Library/Caches/foo/x"); let foo = s.home + "/Library/Caches/foo"
        let plan = await s.remover.prepare([s.item([foo], .deleteRebuildable)])
        _ = await s.remover.execute(plan) { _, _, _ in }; try s.file("Library/Caches/foo/new")
        #expect(await s.remover.execute(plan) { _, _, _ in }.outcomes.allSatisfy { !$0.succeeded }); #expect(s.exists(foo + "/new"))
    }
    @Test func appsOnlyWholeAndOnlyTrash() async throws {
        let s = try Sandbox(); let app = s.apps + "/Foo.app"; try FileManager.default.createDirectory(atPath: app + "/Contents", withIntermediateDirectories: true)
        #expect(await s.remover.prepare([s.item([app + "/Contents"], .trash)]).removals.isEmpty)
        #expect(await s.remover.prepare([s.item([app], .deleteRebuildable)]).removals.isEmpty)
        let (_, r) = try await s.run([s.item([app], .trash)]); #expect(r.outcomes[0].succeeded)
    }
    @Test func folderHoldingPhotoLibraryIsRefused() async throws {
        let s = try Sandbox(); try s.file("Pictures/Old/My.photoslibrary/db")
        #expect(await s.remover.prepare([s.item([s.home + "/Pictures/Old"], .trash)]).removals.isEmpty)
    }
    @Test func infoAndManualNeverRun() async throws {
        let s = try Sandbox(); let f = try s.file("Downloads/a"); var i = s.item([f], .trash); i.tier = .info
        #expect(await s.remover.prepare([i, s.item([f, ""], .manual("x"))]).removals.isEmpty)
    }
    @Test func toolArgumentsAreChecked() {
        #expect(ToolCommand.deleteSimulatorRuntime(uuid: "all").resolved() == nil)
        #expect(ToolCommand.ollamaRemove(model: "--help").resolved() == nil)
        #expect(ToolCommand.ollamaRemove(model: "a b").resolved() == nil)
    }
}

@Suite struct EditorProfileTests {
    @Test func profileListsCount() async throws {
        let s = try Sandbox(); let e = s.home + "/.vscode/extensions/"
        for v in ["1.0", "2.0", "3.0"] { try s.file(".vscode/extensions/a.b-\(v)/x") }
        try s.file(".vscode/extensions/extensions.json", #"[{"relativeLocation":"a.b-3.0"}]"#)
        let list = try s.file("Library/Application Support/Code/User/profiles/p1/extensions.json", #"[{"relativeLocation":"a.b-2.0"}]"#)
        let items = ["1.0", "2.0", "3.0"].map { s.item([e + "a.b-" + $0], .deleteRebuildable) }
        #expect(await s.remover.prepare(items).removals.map(\.path) == [e + "a.b-1.0"])
        try "broken".write(toFile: list, atomically: false, encoding: .utf8)
        #expect(await s.remover.prepare(items).removals.isEmpty)
    }
}

/// Acts at the very last moment before something moves to the pretend Trash.
final class SneakyTrash: Trashing, @unchecked Sendable {
    let inner: FakeTrash; var before: () -> Void = {}
    init(_ dir: String) { inner = FakeTrash(dir: dir) }
    func trash(_ p: String) throws -> String? { before(); return try inner.trash(p) }
}

/// Bugs found by the attack review.
@Suite struct AttackRegressionTests {
    @Test func readOnlyFoldersInCacheGoCompletely() async throws {
        let s = try Sandbox(); let foo = s.home + "/Library/Caches/foo"
        for f in ["a/b/x", "a/y", "z"] { try s.file("Library/Caches/foo/" + f) }
        for d in ["/a/b", "/a"] { chmod(foo + d, 0o555) }
        let (_, r) = try await s.run([s.item([foo], .deleteRebuildable)])
        #expect(r.outcomes[0].succeeded, "\(r.outcomes[0].message ?? "")"); #expect(!s.exists(foo))
    }
    @Test func stoppingPartwaySaysSo() async throws {
        let s = try Sandbox(); let foo = s.home + "/Library/Caches/foo"
        for n in 0..<30 { try s.file("Library/Caches/foo/d\(n)/x") }
        let locked = foo + "/d17/x"; chflags(locked, UInt32(UF_IMMUTABLE)); defer { chflags(locked, 0) }
        let (_, r) = try await s.run([s.item([foo], .deleteRebuildable)])
        #expect(!r.outcomes[0].succeeded); #expect(s.exists(locked)); #expect(r.outcomes[0].message?.contains("already gone") == true)
    }
    @Test func lastMomentSwapIsPutBack() async throws {
        let s = try Sandbox(); let foo = s.home + "/Downloads/foo", home = s.home; try s.file("Downloads/foo/a"); try s.file("Documents/thesis/t")
        let trash = SneakyTrash(s.trashDir); trash.before = { rename(foo, home + "/moved"); rename(home + "/Documents/thesis", foo) }
        let r = Remover(policy: s.policy, apps: s.running, trash: trash, tools: s.tools, log: HistoryStore(file: URL(fileURLWithPath: s.base + "/h")))
        let o = await r.execute(await r.prepare([s.item([foo], .trash)])) { _, _, _ in }
        #expect(!o.outcomes[0].succeeded); #expect(s.exists(foo + "/t")); #expect(s.exists(home + "/moved/a"))
    }
    @Test func keptCopyCannotGoInTheSamePlan() async throws {
        let s = try Sandbox(); let a = try s.file("Downloads/a", "same"), b = try s.file("Movies/set/b", "same")
        for other in [b, s.home + "/Movies/set"] {
            let p = await s.remover.prepare([s.item([a], .trash, survivor: b), s.item([other], .trash)])
            #expect(p.removals.map(\.path) == [other]); #expect(p.refused.count == 1)
        }
    }
    @Test(arguments: [".hermes", ".hermes/auth.json", "Library/Caches/zen", "Library/Caches/Firefox", ".ssh/\u{301}key"]) func newlyProtected(_ rel: String) async throws {
        let s = try Sandbox(); try s.file(rel + "/x")
        for m in [RemovalMethod.trash, .deleteRebuildable] { #expect(await s.remover.prepare([s.item([s.home + "/" + rel], m)]).removals.isEmpty) }
    }
    @Test func jetBrainsHistoryNeverForGood() async throws {
        let s = try Sandbox(); try s.file("Library/Caches/JetBrains/PyCharm/LocalHistory/x")
        #expect(await s.remover.prepare([s.item([s.home + "/Library/Caches/JetBrains"], .deleteRebuildable)]).removals.isEmpty)
    }
    @Test func tornHistoryLineDoesNotHideTheNext() throws {
        let s = try Sandbox(); let f = URL(fileURLWithPath: s.base + "/torn"); try Data("{\"id\":\"12".utf8).write(to: f)
        let h = HistoryStore(file: f); try h.appendSync(.init(title: "t", path: nil, method: .trash, bytes: 1, status: .started)); #expect(h.all().count == 1)
    }
    @Test func dockerIsCountedOnce() {
        func d(_ id: String, _ p: [String], _ n: Int64) -> CleanupItem { .init(id: id, category: .docker, title: "", explanation: "", paths: p, sizeOnDisk: n, reclaimable: n, tier: .review, method: .manual("")) }
        #expect([d("disk", ["/x"], 100), d("images", [], 40)].diskTotal == 100); #expect([d("images", [], 40)].diskTotal == 40)
    }
    @Test func androidStudioHistoryIsNotPartOfChromesCache() async throws {
        let s = try Sandbox(); try s.file("Library/Caches/Google/AndroidStudio2025.2/LocalHistory/x"); try s.file("Library/Caches/Google/Chrome/x")
        let c = s.home + "/Library/Caches/Google"
        #expect(await s.remover.prepare([s.item([c], .deleteRebuildable), s.item([c + "/AndroidStudio2025.2"], .deleteRebuildable)]).removals.isEmpty)
        #expect(await s.remover.prepare([s.item([c + "/Chrome"], .deleteRebuildable)]).removals.count == 1)
    }
}
