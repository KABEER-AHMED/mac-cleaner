import CleanerCore
import CryptoKit
import Foundation

/// Files with exactly the same content, in the user's own folders.
public struct DuplicateFinder: Sendable {
    let home: String, minimumSize: Int64, probe: SystemProbe
    public init(home: String = SafetyPolicy().home, minimumSize: Int64 = 1_000_000) { self.init(home: home, minimumSize: minimumSize, probe: .live) }
    init(home: String, minimumSize: Int64, probe: SystemProbe) { self.home = home; self.minimumSize = max(1, minimumSize); self.probe = probe }

    struct File: Sendable {
        let path: String, device: Int32, inode: UInt64, size: Int64, modified: timespec, created: Int
        let allocated: Int64
        /// What comes back if only this copy goes: 0 for extra hard links and untouched clones.
        let gain: Int64
    }

    public func find(in scan: ScanResult, progress: @escaping @Sendable (Double, String) -> Void) async throws -> [DuplicateGroup] {
        progress(0, "Looking through your folders…")
        let files = try collect(scan)
        // Same exact size, and at least one copy that would really free something.
        func worthIt(_ g: [File]) -> Bool { g.count > 1 && g.contains { $0.gain > 0 } }
        let sameSize = Dictionary(grouping: files, by: \.size).values.filter(worthIt)
        progress(0.05, "Comparing \(sameSize.reduce(0) { $0 + $1.count }) files…")

        struct Key: Hashable { let size: Int64, hash: String }
        let quick = try await hash(sameSize.flatMap { $0 }, quick: true) { progress(0.05 + 0.1 * $0, "Comparing files…") }
        let likely = Dictionary(grouping: quick) { Key(size: $0.0.size, hash: $0.1) }.values.map { $0.map(\.0) }.filter(worthIt)
        // Biggest first, so stopping early still means the important ones were read.
        let full = try await hash(likely.sorted { $0[0].size > $1[0].size }.flatMap { $0 }, quick: false) { progress(0.15 + 0.84 * $0, "Making sure they are really identical…") }

        let gate = Gate(home: home, applications: "/Applications")
        var out: [DuplicateGroup] = []
        for (key, l) in Dictionary(grouping: full, by: { Key(size: $0.0.size, hash: $0.1) }) where l.count > 1 {
            try Task.checkCancellation()
            if let g = group(key.hash, l.map(\.0), gate) { out.append(g) }
        }
        progress(1, "Done")
        return out.sorted { ($0.wasted, $1.id) > ($1.wasted, $0.id) }
    }

    // MARK: Collecting

    private func collect(_ scan: ScanResult) throws -> [File] {
        try withoutDownloading {
            var out: [File] = [], seen = Set<[UInt64]>()
            func add(_ dir: String, _ fd: Int32) {
                for n in Self.names(fd) where !n.hasPrefix(".") {
                    var s = stat()
                    guard fstatat(fd, n, &s, AT_SYMLINK_NOFOLLOW) == 0, s.st_mode & S_IFMT == S_IFREG, Int64(s.st_size) >= minimumSize,
                          s.st_flags & UInt32(SF_DATALESS) == 0, seen.insert([UInt64(UInt32(bitPattern: s.st_dev)), UInt64(s.st_ino)]).inserted else { continue }
                    let own = s.st_nlink > 1 ? 0 : Self.sharedFilePrivateSize(fd, n) ?? Int64(s.st_blocks) * 512
                    out.append(File(path: dir + "/" + n, device: s.st_dev, inode: UInt64(s.st_ino), size: Int64(s.st_size), modified: s.st_mtimespec, created: s.st_birthtimespec.tv_sec,
                                    // A few private blocks of bookkeeping are not worth a mention.
                                    allocated: Int64(s.st_blocks) * 512, gain: own < min(minimumSize, Int64(s.st_size)) / 10 ? 0 : own))
                }
            }
            func open(_ p: String) -> Int32 { Darwin.open(p, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
            let top = open(home); if top >= 0 { add(home, top); close(top) }
            var stack = FileRules.roots(in: scan, home: home)
            while let (n, path) = stack.popLast() {
                try Task.checkCancellation()
                guard n.access == .ok, n.totalAllocated > 0 else { continue }
                var s = stat()
                guard lstat(path, &s) == 0, s.st_flags & UInt32(SF_DATALESS) == 0 else { continue }
                let fd = open(path); guard fd >= 0 else { continue }
                add(path, fd); close(fd)
                for c in n.children where c.totalAllocated * 10 >= minimumSize {
                    let p = path + "/" + c.name
                    if FileRules.isUserFolder(c.name, path: p), !FileRules.isBuildOutput(c.name, parent: path) { stack.append((c, p)) }
                }
            }
            return out
        }
    }

    private static func names(_ fd: Int32) -> [String] {
        let d = openat(fd, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard d >= 0, let dir = fdopendir(d) else { if d >= 0 { close(d) }; return [] }
        defer { closedir(dir) }
        var out: [String] = []
        while let e = readdir(dir) {
            guard e.pointee.d_type == UInt8(DT_REG) || e.pointee.d_type == UInt8(DT_UNKNOWN) else { continue }
            out.append(withUnsafePointer(to: &e.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(e.pointee.d_namlen) + 1) { String(cString: $0) } })
        }
        return out
    }

    /// Bytes only this file uses; clones share theirs with other files. nil if nothing is shared.
    /// While a local Time Machine snapshot exists the private size of every file reads 0, so it only counts for files marked as sharing.
    static func sharedFilePrivateSize(_ dir: Int32, _ name: String) -> Int64? {
        var a = attrlist()
        a.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT); a.forkattr = attrgroup_t(ATTR_CMNEXT_PRIVATESIZE | ATTR_CMNEXT_EXT_FLAGS)
        var buf = [UInt8](repeating: 0, count: 32)
        guard getattrlistat(dir, name, &a, &buf, buf.count, UInt(FSOPT_NOFOLLOW | FSOPT_ATTR_CMN_EXTENDED)) == 0 else { return nil }
        return buf.withUnsafeBytes { b in
            guard b.loadUnaligned(as: UInt32.self) >= 20, b.loadUnaligned(fromByteOffset: 12, as: UInt64.self) & UInt64(EF_MAY_SHARE_BLOCKS) != 0 else { return nil }
            return max(0, b.loadUnaligned(fromByteOffset: 4, as: Int64.self))
        }
    }

    // MARK: Hashing

    private func hash(_ files: [File], quick: Bool, progress: @escaping @Sendable (Double) -> Void) async throws -> [(File, String)] {
        let total = max(1, files.reduce(0) { $0 + (quick ? 1 : $1.size) }), meter = Meter(total: total, report: progress)
        return try await withThrowingTaskGroup(of: (File, String)?.self) { tasks in
            var next = files.makeIterator(), out: [(File, String)] = []
            func start() {
                guard let f = next.next() else { return }
                tasks.addTask(priority: .utility) {
                    let h = try Self.digest(f, quick: quick) { if !quick { meter.add($0) } }
                    if quick { meter.add(1) }
                    return h.map { (f, $0) }
                }
            }
            for _ in 0..<4 { start() }
            while let r = try await tasks.next() { if let r { out.append(r) }; start() }
            return out
        }
    }

    /// nil if the file can't be read or changed since it was listed.
    static func digest(_ f: File, quick: Bool, read done: (Int64) -> Void = { _ in }) throws -> String? {
        try withoutDownloading {
            try Task.checkCancellation()
            let fd = open(f.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            guard fd >= 0 else { return nil }
            defer { close(fd) }
            _ = fcntl(fd, F_NOCACHE, 1)
            func unchanged() -> Bool {
                var s = stat()
                return fstat(fd, &s) == 0 && s.st_dev == f.device && UInt64(s.st_ino) == f.inode && Int64(s.st_size) == f.size && s.st_flags & UInt32(SF_DATALESS) == 0
                    && s.st_mtimespec.tv_sec == f.modified.tv_sec && s.st_mtimespec.tv_nsec == f.modified.tv_nsec
            }
            guard unchanged() else { return nil }
            let n = quick ? 64 << 10 : 4 << 20
            let buf = UnsafeMutableRawPointer.allocate(byteCount: n, alignment: 16384)
            defer { buf.deallocate() }
            var sha = SHA256()
            if quick {
                // Head, middle and tail tell almost all different files apart.
                for at in Set([0, max(0, (f.size - Int64(n)) / 2) & ~16383, max(0, f.size - Int64(n))]).sorted() {
                    let r = pread(fd, buf, n, at); guard r > 0 else { return nil }
                    sha.update(bufferPointer: UnsafeRawBufferPointer(start: buf, count: r))
                }
            } else {
                var at: Int64 = 0
                while true {
                    try Task.checkCancellation()
                    let r = pread(fd, buf, n, at); guard r >= 0 else { return nil }
                    if r == 0 { break }
                    sha.update(bufferPointer: UnsafeRawBufferPointer(start: buf, count: r)); at += Int64(r); done(Int64(r))
                }
                guard at == f.size, unchanged() else { return nil }
            }
            return sha.finalize().map { String(format: "%02x", $0) }.joined()
        }
    }

    // MARK: Choosing the copy to keep

    private func group(_ hash: String, _ files: [File], _ gate: Gate) -> DuplicateGroup? {
        let ranked = files.map { ($0, rank($0)) }.sorted { $0.1 < $1.1 }.map(\.0)
        // Locked or protected copies can't go, and clones free nothing.
        let gains = ranked.map { $0.gain > 0 && gate.refusal($0.path) == nil ? $0.gain : 0 }, total = gains.reduce(0, +)
        guard let most = gains.map({ total - $0 }).max(), most > 0, let k = gains.firstIndex(where: { (total - $0) * 10 >= most * 9 }) else { return nil }
        let keep = ranked[k], place = FileRules.place(of: keep.path, home: home), name = (keep.path as NSString).lastPathComponent
        let extras = zip(ranked, gains).filter { $0.0.path != keep.path && $0.1 > 0 }.map { f, gain in
            var text = "In \(FileRules.place(of: f.path, home: home)). Exactly the same as “\(name)” in \(place), which stays."
            if let p = project(of: f.path) { text += " This copy is part of the project “\((p as NSString).lastPathComponent)”, which may need it." }
            return CleanupItem(id: "duplicate:" + f.path, category: .duplicates, title: (f.path as NSString).lastPathComponent, explanation: text, paths: [f.path], sizeOnDisk: f.allocated,
                               reclaimable: gain, tier: .review, method: .trash, lastUsed: probe.lastUsed(f.path), survivor: keep.path)
        }
        return extras.isEmpty ? nil : DuplicateGroup(id: hash, fileSize: keep.size, keep: keep.path, extras: extras)
    }

    private struct Rank: Comparable {
        let loose: Int, copyName: Int, unserved: Int, created: Int, length: Int, path: String
        static func < (a: Rank, b: Rank) -> Bool { (a.loose, a.copyName, a.unserved, a.created, a.length) != (b.loose, b.copyName, b.unserved, b.created, b.length) ? (a.loose, a.copyName, a.unserved, a.created, a.length) < (b.loose, b.copyName, b.unserved, b.created, b.length) : a.path < b.path }
    }
    /// Lower is better: needed by a project, then filed away, then lying around in Downloads or on the Desktop.
    private func rank(_ f: File) -> Rank {
        let parts = f.path.dropFirst(home.count + 1).lowercased().split(separator: "/").dropLast()
        let loose = project(of: f.path) != nil ? 0 : parts.isEmpty || parts.contains { ["downloads", "desktop", "public", "temp", "tmp", "backup", "backups", "old"].contains($0) } ? 2 : 1
        // Websites load files from "public" and "static" by name; a long hex name was made up by a program.
        let served = loose == 0 && parts.contains { ["public", "static"].contains($0) }
        return Rank(loose: loose, copyName: Self.looksCopied(f.path) || Self.looksGenerated(f.path) ? 1 : 0, unserved: served ? 0 : 1, created: f.created, length: f.path.count, path: f.path)
    }
    static func looksGenerated(_ path: String) -> Bool { Disk.stem(path).lowercased().wholeMatch(of: /[0-9a-f]{16,}|[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}/) != nil }
    static func looksCopied(_ path: String) -> Bool {
        Disk.stem(path).lowercased().firstMatch(of: #/( copy( \d+)?|\s?\(\d+\)|[-_]copy\d*)$|^copy of /#) != nil
    }
    private func project(of path: String) -> String? {
        var d = (path as NSString).deletingLastPathComponent
        while d.count > home.count, d.hasPrefix(home + "/") {
            if FileRules.isProject(d) { return d }
            d = (d as NSString).deletingLastPathComponent
        }
        return nil
    }
}

/// Runs `body` with iCloud downloads switched off for this thread, so looking at a file can never fetch it.
private func withoutDownloading<T>(_ body: () throws -> T) rethrows -> T {
    let type: Int32 = 3, thread: Int32 = 1, off: Int32 = 1 // IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF
    let before = getiopolicy_np(type, thread)
    setiopolicy_np(type, thread, off)
    defer { setiopolicy_np(type, thread, max(0, before)) }
    return try body()
}

private final class Meter: @unchecked Sendable {
    private let lock = NSLock(), total: Int64, report: @Sendable (Double) -> Void
    private var done: Int64 = 0, shown = 0.0
    init(total: Int64, report: @escaping @Sendable (Double) -> Void) { self.total = total; self.report = report }
    func add(_ n: Int64) {
        lock.lock(); defer { lock.unlock() }
        done += n
        let f = min(1, Double(done) / Double(total))
        // Reported under the lock so it never runs backwards.
        if f - shown >= 0.005 || f == 1 { shown = f; report(f) }
    }
}
