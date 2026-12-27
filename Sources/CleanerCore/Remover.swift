import AppKit
import Foundation

/// One thing the user is about to confirm, pinned to the exact file or folder that was on screen.
public struct PlannedRemoval: Sendable, Identifiable, Hashable {
    public var id: String { item.id + "|" + (path ?? "") }
    public let item: CleanupItem
    public let path: String?
    let identity: FileIdentity?
    /// For single files: refuse if edited after the list was shown.
    let fileSize: Int64?
    let modified: Double?
}

public struct RefusedItem: Sendable, Hashable, Identifiable {
    public var id: String { item.id + "|" + (path ?? "") }
    public let item: CleanupItem, path: String?, reason: String
}

public struct RemovalPlan: Sendable, Identifiable {
    public let id: UUID
    public let createdAt: Date
    public let removals: [PlannedRemoval]
    public let refused: [RefusedItem]
    public var items: [CleanupItem] { var seen = Set<String>(); return removals.map(\.item).filter { seen.insert($0.id).inserted } }
    public var expectedBytes: Int64 { items.reduce(0) { $0 + ($1.reclaimable ?? 0) } }
    public var permanentItems: [CleanupItem] { items.filter { $0.method.isPermanent } }
    public var trashItems: [CleanupItem] { items.filter { !$0.method.isPermanent } }
}

public struct RemovalOutcome: Sendable, Identifiable, Hashable {
    public let id: String, item: CleanupItem, path: String?
    public let succeeded: Bool, message: String?
}

public struct RemovalReport: Sendable {
    public let outcomes: [RemovalOutcome]
    /// Items whose every path was removed.
    public var removedItemIDs: Set<String> {
        Set(Dictionary(grouping: outcomes, by: \.item.id).filter { $0.value.allSatisfy(\.succeeded) }.keys)
    }
    public var removedPaths: Set<String> { Set(outcomes.filter(\.succeeded).compactMap(\.path)) }
    public init(outcomes: [RemovalOutcome]) { self.outcomes = outcomes }
}

public protocol RunningAppChecking: Sendable { func isRunning(bundleID: String) -> Bool }
public struct LiveRunningApps: RunningAppChecking {
    public init() {}
    public func isRunning(bundleID: String) -> Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty }
}

public protocol Trashing: Sendable { func trash(_ path: String) throws -> String? }
public struct LiveTrash: Trashing {
    public init() {}
    public func trash(_ path: String) throws -> String? {
        var out: NSURL?
        try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &out)
        return out?.path
    }
}

/// The only code in the app that removes anything.
public actor Remover {
    public static let planLifetime: TimeInterval = 15 * 60
    private let policy: SafetyPolicy, apps: any RunningAppChecking, trash: any Trashing, tools: any ToolRunning, log: HistoryStore
    private var usedPlans = Set<UUID>()

    public init(policy: SafetyPolicy = SafetyPolicy(), apps: any RunningAppChecking = LiveRunningApps(), trash: any Trashing = LiveTrash(), tools: any ToolRunning = LiveToolRunner(), log: HistoryStore = HistoryStore()) {
        self.policy = policy; self.apps = apps; self.trash = trash; self.tools = tools; self.log = log
    }

    // MARK: Prepare (removes nothing)

    public func prepare(_ items: [CleanupItem]) -> RemovalPlan {
        var ok: [PlannedRemoval] = [], refused: [RefusedItem] = [], seenIDs = Set<String>(), seenPaths: [String] = []
        // Overlapping paths are refused, so nothing is counted or removed twice.
        for item in items where seenIDs.insert(item.id).inserted {
            func refuse(_ path: String?, _ why: String) { refused.append(.init(item: item, path: path, reason: why)) }
            guard item.isRemovable else { refuse(nil, "This is shown for information only."); continue }
            if let a = item.blockingApps.first(where: { apps.isRunning(bundleID: $0.bundleID) }) { refuse(item.paths.first, "Quit \(a.name) first."); continue }
            if case .tool(let cmd) = item.method {
                if cmd.resolved() == nil { refuse(nil, "The tool for this isn't available.") }
                else { ok.append(.init(item: item, path: nil, identity: nil, fileSize: nil, modified: nil)) }
                continue
            }
            guard !item.paths.isEmpty else { refuse(nil, "Nothing to remove."); continue }
            for path in item.paths {
                do {
                    let t = try SafePath(path)
                    try policy.check(t, method: item.method)
                    try Self.checkContents(t)
                    if seenPaths.contains(where: { SafetyPolicy.same($0, t.path) || SafetyPolicy.isInside(t.path, $0) || SafetyPolicy.isInside($0, t.path) }) {
                        refuse(t.path, "Overlaps another item in this list."); continue
                    }
                    if let s = item.survivor { try Self.checkSurvivor(s, of: t) }
                    seenPaths.append(t.path)
                    let isFile = t.identity.isRegularFile
                    ok.append(.init(item: item, path: t.path, identity: t.identity, fileSize: isFile ? Int64(t.stat.st_size) : nil, modified: isFile ? Self.mtime(t.stat) : nil))
                } catch { refuse(path, Self.text(error)) }
            }
        }
        // One at a time, so of two copies that name each other one may still go.
        for r in ok {
            guard let s = r.item.survivor, ok.contains(where: { o in o.path.map { SafetyPolicy.same($0, s) || SafetyPolicy.isInside(s, $0) } ?? false }) else { continue }
            ok.removeAll { $0.id == r.id }
            refused.append(.init(item: r.item, path: r.path, reason: "The copy to keep is in this list too."))
        }
        return RemovalPlan(id: UUID(), createdAt: Date(), removals: ok, refused: refused)
    }

    // MARK: Execute

    public func execute(_ plan: RemovalPlan, progress: @escaping @Sendable (Int, Int, String) -> Void) async -> RemovalReport {
        var out: [RemovalOutcome] = []
        // Places of the same items that were refused up front and are still there: such an item isn't fully removed.
        let started = Set(plan.removals.map(\.item.id))
        let leftBehind = plan.refused.filter { r in started.contains(r.item.id) && r.path.map { var s = stat(); return lstat($0, &s) == 0 || errno != ENOENT } ?? true }
        let fresh = usedPlans.insert(plan.id).inserted && Date().timeIntervalSince(plan.createdAt) < Self.planLifetime
        for (i, r) in plan.removals.enumerated() {
            progress(i, plan.removals.count, r.item.title)
            func finish(_ ok: Bool, _ msg: String?) { out.append(.init(id: r.id, item: r.item, path: r.path, succeeded: ok, message: msg)) }
            guard fresh else { finish(false, "This list is out of date. Review it again."); continue }

            // The size belongs to the whole item, so it is written once: with its last place, if all the others went.
            let isLast = !plan.removals[(i + 1)...].contains { $0.item.id == r.item.id }
            let bytes = isLast && !leftBehind.contains(where: { $0.item.id == r.item.id }) && out.allSatisfy({ $0.item.id != r.item.id || $0.succeeded }) ? r.item.reclaimable : nil
            var entry = HistoryEntry(title: r.item.title, path: r.path, method: r.item.method, bytes: bytes, status: .started)
            // No log, no removal.
            do { try log.appendSync(entry) } catch { finish(false, "Couldn't write the history, so nothing was removed."); continue }
            do {
                if let a = r.item.blockingApps.first(where: { apps.isRunning(bundleID: $0.bundleID) }) { throw Refusal.notAllowed("Quit \(a.name) first.") }
                switch r.item.method {
                case .tool(let cmd):
                    let res = await tools.run(cmd)
                    guard res.status == 0 else { throw ToolFailure(text: res.output.trimmingCharacters(in: .whitespacesAndNewlines).suffix(400).description) }
                case .trash, .deleteRebuildable:
                    entry.trashedTo = try removePath(r)
                case .manual: throw Refusal.notAllowed("This has to be done by hand.")
                }
                entry.status = .done; try? log.appendSync(entry); finish(true, nil)
            } catch {
                entry.status = error is Refusal ? .refused : .failed
                entry.message = Self.text(error)
                try? log.appendSync(entry); finish(false, entry.message)
            }
        }
        progress(plan.removals.count, plan.removals.count, "")
        out += leftBehind.map { .init(id: $0.id, item: $0.item, path: $0.path, succeeded: false, message: $0.reason) }
        return RemovalReport(outcomes: out)
    }

    private func removePath(_ r: PlannedRemoval) throws -> String? {
        guard let path = r.path, let id = r.identity else { throw Refusal.notAllowed("Nothing to remove.") }
        // Everything is checked again from scratch: time has passed since the list was shown.
        let t = try SafePath(path)
        guard t.identity == id, t.path == path else { throw Refusal.notAllowed("This was replaced since the list was made.") }
        if let size = r.fileSize, let m = r.modified, Int64(t.stat.st_size) != size || Self.mtime(t.stat) != m { throw Refusal.notAllowed("This changed since the list was made.") }
        try policy.check(t, method: r.item.method)
        try Self.checkContents(t)
        if let s = r.item.survivor { try Self.checkSurvivor(s, of: t) }
        if case .deleteRebuildable = r.item.method {
            try Self.deleteTree(parent: t.parentFD, name: t.name, expected: id)
            return nil
        }
        var now = stat()
        guard fstatat(t.parentFD, t.name, &now, AT_SYMLINK_NOFOLLOW) == 0, FileIdentity(now) == id,
              SafePath.pathOf(fd: t.parentFD) == (t.path as NSString).deletingLastPathComponent else { throw Refusal.notAllowed("This was replaced since the list was made.") }
        let dest = try trash.trash(t.path)
        var got = stat()
        if let dest, lstat(dest, &got) == 0, FileIdentity(got) != id {
            let back = renameatx_np(AT_FDCWD, dest, t.parentFD, t.name, UInt32(RENAME_EXCL)) == 0
            throw Refusal.notAllowed(back ? "This was replaced at the last moment, so it was put back." : "Something else took this place at the last moment. It is in the Trash: \(dest)")
        }
        return dest
    }

    // MARK: Checks on what is inside

    /// Refuses folders that contain another disk, a photo library, or anything else that must not go along for the ride.
    static func checkContents(_ t: SafePath) throws {
        guard t.identity.isDirectory else { return }
        let n = getfsstat(nil, 0, MNT_NOWAIT)
        var mounts = [Darwin.statfs](repeating: Darwin.statfs(), count: Int(max(n, 0)) + 8)
        let got = getfsstat(&mounts, Int32(mounts.count * MemoryLayout<Darwin.statfs>.stride), MNT_NOWAIT)
        guard got >= 0 else { throw Refusal.notAllowed("Couldn't check for disks mounted inside.") }
        for var m in mounts.prefix(Int(got)) {
            let on = withUnsafeBytes(of: &m.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            if SafetyPolicy.isInside(on, t.path) || SafetyPolicy.isInside(on, "/System/Volumes/Data" + t.path) { throw Refusal.notAllowed("Another disk is mounted inside: \((on as NSString).lastPathComponent)") }
        }
        guard let e = FileManager.default.enumerator(at: URL(fileURLWithPath: t.path), includingPropertiesForKeys: [.isDirectoryKey, .isVolumeKey], options: []) else { return }
        var seen = 0
        for case let u as URL in e {
            seen += 1
            if e.level > 8 || u.pathExtension == "app" || u.lastPathComponent == "node_modules" { e.skipDescendants() }
            if seen > 300_000 { return }
            let ext = u.pathExtension.lowercased()
            if ["photoslibrary", "photolibrary", "aplibrary", "musiclibrary", "tvlibrary", "keychain-db"].contains(ext) { throw Refusal.notAllowed("Contains a photo, music or password library: \(u.lastPathComponent)") }
            if let v = try? u.resourceValues(forKeys: [.isDirectoryKey, .isVolumeKey]), v.isDirectory == true, v.isVolume == true { throw Refusal.notAllowed("Another disk is mounted inside: \(u.lastPathComponent)") }
        }
    }

    /// A duplicate may only go while a different file with exactly the same bytes still exists.
    static func checkSurvivor(_ survivor: String, of t: SafePath) throws {
        let gone = Refusal.notAllowed("The copy to keep is missing or no longer identical.")
        guard let s = try? SafePath(survivor), s.identity.isRegularFile, t.identity.isRegularFile, s.identity != t.identity,
              s.stat.st_size == t.stat.st_size, s.stat.st_flags & UInt32(SF_DATALESS) == 0 else { throw gone }
        let a = openat(t.parentFD, t.name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC), b = openat(s.parentFD, s.name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        defer { if a >= 0 { close(a) }; if b >= 0 { close(b) } }
        guard a >= 0, b >= 0 else { throw gone }
        let n = 4 << 20
        let x = UnsafeMutableRawPointer.allocate(byteCount: n, alignment: 16), y = UnsafeMutableRawPointer.allocate(byteCount: n, alignment: 16)
        defer { x.deallocate(); y.deallocate() }
        var off: off_t = 0
        while true {
            let i = pread(a, x, n, off), j = pread(b, y, n, off)
            guard i >= 0, i == j else { throw gone }
            if i == 0 { break }
            guard memcmp(x, y, i) == 0 else { throw gone }
            off += off_t(i)
        }
        guard off == off_t(t.stat.st_size) else { throw gone }
    }

    // MARK: Permanent deletion, by directory handle

    /// Works through open folder handles, so swapping a folder for a link midway can't redirect it.
    /// Never follows links, never crosses onto another disk, never clears locks.
    static func deleteTree(parent: Int32, name: String, expected: FileIdentity) throws {
        var st = stat()
        guard fstatat(parent, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { throw posix("read", name) }
        guard FileIdentity(st) == expected else { throw Refusal.notAllowed("This was replaced since the list was made.") }
        var began = false
        do { try remove(parent, name, st, device: expected.device, depth: 0, began: &began) }
        // Not a Refusal any more: that would read as "left alone".
        catch where began { throw ToolFailure(text: text(error) + " Part of it is already gone.") }
    }

    private static func remove(_ parent: Int32, _ name: String, _ st: stat, device: Int32, depth: Int, began: inout Bool) throws {
        guard st.st_dev == device else { throw Refusal.notAllowed("Another disk is mounted inside.") }
        guard st.st_mode & S_IFMT == S_IFDIR else {
            guard unlinkat(parent, name, 0) == 0 || errno == ENOENT else { throw posix("remove", name) }
            began = true; return
        }
        guard depth < 180 else { throw Refusal.notAllowed("Folders are nested too deeply.") }
        let fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw posix("open", name) }
        defer { close(fd) }
        var opened = stat()
        guard fstat(fd, &opened) == 0, FileIdentity(opened) == FileIdentity(st) else { throw Refusal.notAllowed("A folder was swapped while cleaning.") }
        // Some tools make their folders read-only; the owner may open them up. Locks (flags) stay untouched.
        if opened.st_uid == getuid(), opened.st_mode & S_IRWXU != S_IRWXU { _ = fchmod(fd, (opened.st_mode & 0o7777) | S_IRWXU) }
        // Repeat a few times: an app may still be writing here.
        for _ in 0..<4 {
            let names = try list(fd)
            if names.isEmpty { break }
            for n in names {
                var c = stat()
                guard fstatat(fd, n, &c, AT_SYMLINK_NOFOLLOW) == 0 else { if errno == ENOENT { continue }; throw posix("read", n) }
                try remove(fd, n, c, device: device, depth: depth + 1, began: &began)
            }
        }
        guard unlinkat(parent, name, AT_REMOVEDIR) == 0 || errno == ENOENT else { throw posix("remove", name) }
        began = true
    }

    private static func list(_ fd: Int32) throws -> [String] {
        let d = openat(fd, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard d >= 0 else { throw posix("open", ".") }
        guard let dir = fdopendir(d) else { close(d); throw posix("open", ".") }
        defer { closedir(dir) }
        var out: [String] = []
        while let e = readdir(dir) {
            let n = withUnsafePointer(to: &e.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(e.pointee.d_namlen) + 1) { String(cString: $0) } }
            if n != ".", n != ".." { out.append(n) }
        }
        return out
    }

    struct ToolFailure: Error { let text: String }
    private static func posix(_ what: String, _ name: String) -> Error { NSError(domain: "MacCleaner", code: Int(errno), userInfo: [NSLocalizedDescriptionKey: "Couldn't \(what) “\(name)”: \(String(cString: strerror(errno)))"]) }
    private static func mtime(_ s: stat) -> Double { Double(s.st_mtimespec.tv_sec) + Double(s.st_mtimespec.tv_nsec) / 1e9 }
    private static func text(_ e: Error) -> String {
        switch e { case let r as Refusal: r.description; case let p as SafePathError: p.description; case let t as ToolFailure: t.text.isEmpty ? "The tool reported a problem." : t.text; default: e.localizedDescription }
    }
}

public extension RemovalPlan {
    /// For UI previews only: pins no real file, so the real Remover refuses to carry it out.
    static func mock(_ items: [CleanupItem]) -> RemovalPlan {
        let blocked = items.filter { !$0.blockingApps.isEmpty }
        return RemovalPlan(id: UUID(), createdAt: .distantPast, removals: items.filter { $0.blockingApps.isEmpty }.flatMap { i in (i.paths.isEmpty ? [nil] : i.paths.map(Optional.some)).map { .init(item: i, path: $0, identity: nil, fileSize: nil, modified: nil) } },
                           refused: blocked.map { .init(item: $0, path: $0.paths.first, reason: "Quit \($0.blockingApps[0].name) first.") })
    }
}
