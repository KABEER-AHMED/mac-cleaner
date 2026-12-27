import CleanerCore
import Foundation
import Synchronization

public enum ScanError: Error, LocalizedError, Equatable {
    case rootMissing(String)
    public var errorDescription: String? { switch self { case .rootMissing(let p): "Couldn't find the folder to scan: \(p)" } }
}

/// Measures every folder on one volume. Only ever lists folders: it never opens files, follows links or changes anything.
///
/// How sizes are counted, so that they add up to what the disk really uses:
/// - Size on disk, not file length, so sparse files such as Docker's disk image are right.
/// - A file with several names (hard links) counts once, at the first name in path order. Its `reclaimable` is
///   always 0, because removing one name frees nothing.
/// - APFS clones: the first of a group in path order counts in full, the others only for blocks they don't share.
///   `reclaimable` is what comes back if that one file goes. So a folder holding every copy of a clone reports
///   less than it would really free. That is the cautious direction.
/// - Clones that were partly edited are no longer recognisable as a group, so what they still share counts twice.
/// - Files kept only in iCloud count as 0.
/// - Space also held by a local Time Machine snapshot counts as coming back. While `VolumeFacts.localSnapshots`
///   is above 0, free space may not grow right away; macOS drops these within about a day or when space runs low.
public struct DiskScanner: Sendable {
    let rootPath: String, largeFileThreshold: Int64, threads: Int

    /// `threads` 0 means 4: on this Mac more threads only wait for each other inside macOS (measured: same time, twice the CPU).
    public init(rootPath: String = ScanResult.dataPrefix, largeFileThreshold: Int64 = 1_000_000, threads: Int = 0) {
        self.rootPath = rootPath.count > 1 && rootPath.hasSuffix("/") ? String(rootPath.dropLast()) : rootPath
        self.largeFileThreshold = largeFileThreshold
        self.threads = threads > 0 ? threads : min(4, max(2, ProcessInfo.processInfo.activeProcessorCount))
    }

    public func scan(volume: VolumeFacts, progress: @escaping @Sendable (ScanProgress) -> Void) async throws -> ScanResult {
        try Task.checkCancellation()
        // The root itself may be given through a link (/tmp, /var); below it none are followed.
        var st = stat()
        guard let real = realpath(rootPath, nil) else { throw ScanError.rootMissing(rootPath) }
        defer { free(real) }
        guard lstat(real, &st) == 0, st.st_mode & S_IFMT == S_IFDIR else { throw ScanError.rootMissing(rootPath) }

        let run = ScanRun(realRoot: String(cString: real), device: st.st_dev, rootModified: Int64(st.st_mtimespec.tv_sec), threshold: largeFileThreshold, progress: progress)
        let started = Date(), clock = ContinuousClock.now
        await withTaskCancellationHandler {
            await run.walk(threads: threads)
        } onCancel: { run.cancel() }
        try Task.checkCancellation()

        let denied = await Task.detached(priority: .userInitiated) { run.finish() }.value
        try Task.checkCancellation()
        let prefix = rootPath == "/" ? "" : rootPath
        let paths = denied.map { ScanResult.display($0.isEmpty ? rootPath : prefix + $0) }
        let took = (ContinuousClock.now - clock) / .seconds(1)
        return ScanResult(root: run.root, rootPath: rootPath, volume: volume, startedAt: started, duration: took, deniedPaths: paths)
    }
}

/// A file whose bytes may be counted somewhere else too. Settled after the walk, so the outcome
/// doesn't depend on which thread got there first.
private struct SharedFile {
    unowned(unsafe) let node: DirNode
    /// Position in `node.files`, or -1 if folded into the small-file totals.
    let index: Int32
    /// The folder's place in path order, filled in afterwards.
    var order: Int32 = 0
    let inode: UInt64, cloneID: UInt64, allocated: Int64
    /// What comes back if it goes; -1 for a file with several names.
    let own: Int64

    var linked: Bool { own < 0 }
    func isBefore(_ o: SharedFile) -> Bool { (order, inode, index) < (o.order, o.inode, o.index) }
}

/// State of one scan. Each folder is handled by exactly one thread; the queue's lock hands it over.
private final class ScanRun: @unchecked Sendable {
    let root: DirNode
    private let rootBytes: [UInt8], device: dev_t, threshold: Int64
    private let progress: @Sendable (ScanProgress) -> Void

    private let queue = NSCondition()
    private var pending: [DirNode], active = 0
    private var shared: [[SharedFile]] = []

    private let cancelled = Atomic(false), wantPath = Atomic(true)
    private let files = Atomic(0), folders = Atomic(0), bytes = Atomic<Int64>(0)
    private let currentPath = Mutex("")

    init(realRoot: String, device: dev_t, rootModified: Int64, threshold: Int64, progress: @escaping @Sendable (ScanProgress) -> Void) {
        root = DirNode(name: realRoot == "/" ? "/" : (realRoot as NSString).lastPathComponent, parent: nil)
        root.newestModified = rootModified
        rootBytes = realRoot == "/" ? [] : Array(realRoot.utf8)
        self.device = device; self.threshold = threshold; self.progress = progress
        pending = [root]
    }

    func cancel() {
        cancelled.store(true, ordering: .relaxed)
        queue.lock(); queue.broadcast(); queue.unlock()
    }

    // MARK: Walk

    func walk(threads: Int) async {
        let ticker = Task.detached { [self] in
            while !Task.isCancelled { report(); try? await Task.sleep(for: .milliseconds(120)) }
        }
        // Real threads: this work blocks on the disk and would starve Swift's own small pool.
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let left = Atomic(threads), box = Box(left)
            for _ in 0..<threads {
                let t = Thread { [self] in
                    work()
                    if box.value.subtract(1, ordering: .acquiringAndReleasing).newValue == 0 { done.resume() }
                }
                t.name = "Mac Cleaner scan"; t.qualityOfService = .userInitiated
                t.start()
            }
        }
        ticker.cancel(); await ticker.value
    }

    private func report() {
        progress(ScanProgress(files: files.load(ordering: .relaxed), directories: folders.load(ordering: .relaxed), bytes: bytes.load(ordering: .relaxed), currentPath: currentPath.withLock { $0 }))
        wantPath.store(true, ordering: .relaxed)
    }

    private func work() {
        DirectoryReader.makeThreadHandsOff()
        let reader = DirectoryReader()
        var mine: [SharedFile] = [], path: [UInt8] = []
        while let node = next() {
            autoreleasepool { visit(node, reader, &mine, &path) }
            // Handed over in modest pieces: one array growing by doubling would waste tens of megabytes.
            if mine.count > 8000 { hand(over: &mine) }
            queue.lock()
            // Newest first keeps the queue short.
            for c in node.children where c.access == .ok { pending.append(c) }
            active -= 1
            if active == 0 || pending.count > 1 { queue.broadcast() } else if !pending.isEmpty { queue.signal() }
            queue.unlock()
        }
        hand(over: &mine)
    }

    private func hand(over mine: inout [SharedFile]) {
        queue.lock(); shared.append(mine); queue.unlock()
        mine = []; mine.reserveCapacity(8200)
    }

    private func next() -> DirNode? {
        queue.lock(); defer { queue.unlock() }
        while true {
            if cancelled.load(ordering: .relaxed) { return nil }
            if let n = pending.popLast() { active += 1; return n }
            if active == 0 { return nil }
            queue.wait()
        }
    }

    private func visit(_ node: DirNode, _ reader: DirectoryReader, _ shared: inout [SharedFile], _ path: inout [UInt8]) {
        buildPath(node, into: &path)
        if wantPath.exchange(false, ordering: .relaxed) {
            let p = String(decoding: path, as: UTF8.self)
            currentPath.withLock { $0 = p.hasPrefix(ScanResult.dataPrefix + "/") ? String(p.dropFirst(ScanResult.dataPrefix.count)) : p }
        }
        var found: Int64 = 0, children: [DirNode] = [], large: [FileEntry] = []
        let outcome = reader.read(path, device: device) { e in
            let name = { String(decoding: e.name, as: UTF8.self) }
            if e.isDirectory {
                let c = DirNode(name: name(), parent: node)
                c.newestModified = e.modified
                if e.isMountPoint { c.access = .otherVolume }
                children.append(c)
                return
            }
            node.newestModified = max(node.newestModified, e.modified)
            node.totalFiles += 1
            let linked = e.links > 1, isLarge = e.allocated >= threshold
            if (linked || e.mayShare) && e.allocated > 0 {
                shared.append(SharedFile(node: node, index: isLarge ? Int32(large.count) : -1, inode: e.inode, cloneID: e.cloneID, allocated: e.allocated, own: linked ? -1 : e.own))
                found += linked ? 0 : e.own
                // Placeholder; the real numbers are filled in by `settleShared`.
                if isLarge { large.append(FileEntry(name: name(), allocated: 0, reclaimable: 0, modified: e.modified)) } else { node.smallFilesCount += 1 }
                return
            }
            found += e.allocated
            if isLarge {
                large.append(FileEntry(name: name(), allocated: e.allocated, reclaimable: e.own, modified: e.modified))
            } else {
                node.smallFilesCount += 1
                node.smallFilesAllocated += e.allocated
                node.smallFilesReclaimable += e.own
            }
        }
        // Copied once at their exact size: spare room in half a million arrays adds up.
        if !children.isEmpty { node.children = Self.exact(children) }
        if !large.isEmpty { node.files = Self.exact(large) }
        switch outcome {
        case .ok, .vanished: break
        case .denied: node.access = .denied; node.deniedCount = 1
        case .otherVolume: node.access = .otherVolume
        }
        files.add(node.totalFiles, ordering: .relaxed)
        folders.add(1, ordering: .relaxed)
        bytes.add(found, ordering: .relaxed)
    }

    private static func exact<T>(_ a: [T]) -> [T] {
        a.capacity == a.count ? a : Array(unsafeUninitializedCapacity: a.count) { b, n in n = b.initialize(fromContentsOf: a) }
    }

    private func buildPath(_ node: DirNode, into path: inout [UInt8]) {
        path.removeAll(keepingCapacity: true)
        path.append(contentsOf: rootBytes)
        var chain: [DirNode] = [], n = node
        while let p = n.parent { chain.append(n); n = p }
        for c in chain.reversed() { path.append(0x2F); path.append(contentsOf: c.name.utf8) }
        if path.isEmpty { path = [0x2F] }
    }

    // MARK: After the walk (one thread)

    /// Settles shared files, adds everything up, and returns the unreadable folders relative to the root.
    func finish() -> [String] {
        // Parents always come before their children in this list, and siblings are in name order.
        var all: [Unmanaged<DirNode>] = [], stack = [Unmanaged.passUnretained(root)]
        all.reserveCapacity(folders.load(ordering: .relaxed) + 1000)
        while let u = stack.popLast() {
            all.append(u)
            let n = u.takeUnretainedValue()
            if n.children.count > 1 { n.children.sort { Self.bytewise($0.name, $1.name) } }
            for c in n.children.reversed() { stack.append(.passUnretained(c)) }
        }
        settleShared(all)

        var denied: [String] = []
        for u in all {
            let n = u.takeUnretainedValue()
            if n.files.count > 1 { n.files.sort { $0.allocated != $1.allocated ? $0.allocated > $1.allocated : Self.bytewise($0.name, $1.name) } }
            n.totalAllocated = n.files.reduce(n.smallFilesAllocated) { $0 + $1.allocated }
            n.totalReclaimable = n.files.reduce(n.smallFilesReclaimable) { $0 + $1.reclaimable }
            if n.access == .denied {
                var parts: [String] = [], x = n
                while let p = x.parent { parts.append(x.name); x = p }
                denied.append(parts.isEmpty ? "" : "/" + parts.reversed().joined(separator: "/"))
            }
        }
        for u in all.reversed() {
            let n = u.takeUnretainedValue()
            guard let p = n.parent else { continue }
            p.totalAllocated += n.totalAllocated; p.totalReclaimable += n.totalReclaimable
            p.totalFiles += n.totalFiles; p.deniedCount += n.deniedCount
            p.newestModified = max(p.newestModified, n.newestModified)
        }
        all = []; malloc_zone_pressure_relief(nil, 0)   // give the working space back to macOS
        progress(ScanProgress(files: root.totalFiles, directories: folders.load(ordering: .relaxed), bytes: root.totalAllocated, currentPath: ""))
        return denied
    }

    private func settleShared(_ all: [Unmanaged<DirNode>]) {
        // Hundreds of thousands of records: merged and thinned in place, never copied.
        var list: [SharedFile] = []
        list.reserveCapacity(shared.reduce(0) { $0 + $1.count })
        while let part = shared.popLast() { list += part }
        guard !list.isEmpty else { return }
        var order: [ObjectIdentifier: Int32] = [:]
        for f in list { order[ObjectIdentifier(f.node)] = 0 }
        for (i, u) in all.enumerated() {
            let id = ObjectIdentifier(u.takeUnretainedValue())
            if order[id] != nil { order[id] = Int32(i) }
        }
        for i in list.indices { list[i].order = order[ObjectIdentifier(list[i].node)]! }
        order = [:]

        // 1. Hard links: only the first name of each file stays in the running.
        list.sort { $0.inode != $1.inode ? $0.inode < $1.inode : $0.isBefore($1) }
        var kept = 0
        for i in list.indices where kept == 0 || !list[i].linked || list[kept - 1].inode != list[i].inode { list[kept] = list[i]; kept += 1 }
        list.removeSubrange(kept...)
        // 2. Clones: the first of each group counts in full, the rest only for what is theirs alone.
        list.sort { $0.cloneID != $1.cloneID ? $0.cloneID < $1.cloneID : $0.isBefore($1) }
        for (i, f) in list.enumerated() {
            let first = i == 0 || f.cloneID == 0 || list[i - 1].cloneID != f.cloneID
            let back = max(0, f.own), counted = first ? f.allocated : back
            if f.index >= 0 {
                let e = f.node.files[Int(f.index)]
                f.node.files[Int(f.index)] = FileEntry(name: e.name, allocated: counted, reclaimable: back, modified: e.modified)
            } else {
                f.node.smallFilesAllocated += counted; f.node.smallFilesReclaimable += back
            }
        }
    }

    /// Plain byte order: quick, and the same on every run.
    private static func bytewise(_ a: String, _ b: String) -> Bool { a.utf8.lexicographicallyPrecedes(b.utf8) }
}

private final class Box: Sendable {
    let value: Atomic<Int>
    init(_ v: consuming Atomic<Int>) { value = v }
}
