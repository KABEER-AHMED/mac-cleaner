import CleanerCore
import Foundation
import Synchronization
import Testing
@testable import ScanKit

private let facts = VolumeFacts(totalBytes: 0, freeBytes: 0, dataUsed: 0, systemUsed: 0, prebootUsed: 0, recoveryUsed: 0, swapUsed: 0, localSnapshots: 0)

/// A throwaway folder that removes itself.
private final class Box {
    let path: String
    init() {
        path = FileManager.default.temporaryDirectory.appending(path: "mc-scan-\(UUID().uuidString)").path
        try! FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(atPath: path) }
    func dir(_ p: String) { try! FileManager.default.createDirectory(atPath: path + "/" + p, withIntermediateDirectories: true) }
    @discardableResult func file(_ p: String, _ size: Int) -> Int64 {
        let fd = open(path + "/" + p, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        precondition(fd >= 0)
        var bytes = [UInt8](repeating: 0, count: size)
        arc4random_buf(&bytes, size)
        precondition(write(fd, bytes, size) == size)
        fsync(fd); close(fd)
        return blocks(p)
    }
    func blocks(_ p: String) -> Int64 { var s = stat(); precondition(lstat(path + "/" + p, &s) == 0); return Int64(s.st_blocks) * 512 }
    func scan(threads: Int = 4, threshold: Int64 = 1_000_000) async throws -> ScanResult {
        let r = try await DiskScanner(rootPath: path, largeFileThreshold: threshold, threads: threads).scan(volume: facts) { _ in }
        checkSums(r.root)
        return r
    }
}

/// Every folder must equal its own files plus its children, exactly.
private func checkSums(_ root: DirNode) {
    var stack = [root]
    while let n = stack.popLast() {
        #expect(n.totalAllocated == n.smallFilesAllocated + n.files.reduce(0) { $0 + $1.allocated } + n.children.reduce(0) { $0 + $1.totalAllocated })
        #expect(n.totalReclaimable == n.smallFilesReclaimable + n.files.reduce(0) { $0 + $1.reclaimable } + n.children.reduce(0) { $0 + $1.totalReclaimable })
        #expect(n.totalFiles == n.smallFilesCount + n.files.count + n.children.reduce(0) { $0 + $1.totalFiles })
        #expect(n.deniedCount == (n.access == .denied ? 1 : 0) + n.children.reduce(0) { $0 + $1.deniedCount })
        #expect(n.newestModified >= (n.children.map(\.newestModified).max() ?? 0))
        #expect(n.children.allSatisfy { $0.parent === n })
        stack += n.children
    }
}

private func outline(_ n: DirNode) -> [String] {
    ["\(n.name) \(n.totalAllocated) \(n.totalReclaimable) \(n.files.map { "\($0.name)=\($0.allocated)/\($0.reclaimable)" })"] + n.children.flatMap(outline)
}

@Suite struct ScannerTests {
    @Test func sumsMatchTheDisk() async throws {
        let b = Box()
        b.dir("a/b/c"); b.dir("z")
        var want: Int64 = 0
        for (p, s) in [("one", 10), ("a/two", 5000), ("a/b/big", 3_000_000), ("a/b/bigger", 5_000_000), ("a/b/c/x", 100_000), ("a/b/c/.hidden", 1), ("z/zero", 0)] { want += b.file(p, s) }
        let r = try await b.scan()
        #expect(r.root.totalAllocated == want)
        #expect(r.root.totalReclaimable == want)
        #expect(r.root.totalFiles == 7)
        #expect(r.node(atPath: b.path + "/a/b")?.files.map(\.name) == ["bigger", "big"])
        #expect(r.deniedPaths.isEmpty)
        #expect(r.path(of: r.node(atPath: b.path + "/a/b/c")!) == b.path + "/a/b/c")
    }

    @Test func hardLinksCountOnce() async throws {
        let b = Box(); b.dir("a"); b.dir("b")
        let big = b.file("b/original", 4_000_000), small = b.file("b/small", 9000)
        for (from, to) in [("b/original", "a/link"), ("b/original", "b/again"), ("b/small", "a/small")] { #expect(link(b.path + "/" + from, b.path + "/" + to) == 0) }
        let r = try await b.scan()
        #expect(r.root.totalAllocated == big + small)
        #expect(r.root.totalReclaimable == 0)
        #expect(r.root.totalFiles == 5)
        #expect(r.root.child(named: "a")?.totalAllocated == big + small)   // first in path order
        #expect(r.root.child(named: "b")?.totalAllocated == 0)
    }

    @Test func clonesCountOnce() async throws {
        let b = Box(); b.dir("a"); b.dir("b")
        let big = b.file("b/original", 8_000_000), small = b.file("b/small", 40_000), plain = b.file("b/plain", 2_000_000)
        for (from, to) in [("b/original", "a/clone"), ("b/original", "b/clone"), ("b/small", "a/small")] { #expect(clonefile(b.path + "/" + from, b.path + "/" + to, 0) == 0) }
        sync()
        let r = try await b.scan()
        #expect(r.root.totalAllocated == big + small + plain)
        #expect(r.root.child(named: "a")?.totalAllocated == big + small)
        #expect(r.root.child(named: "b")?.totalAllocated == plain)
        // Removing any one copy frees nothing; only the ordinary file would.
        #expect(r.root.totalReclaimable == plain)
    }

    @Test func aHardLinkedFileCanAlsoBeCloned() async throws {
        let b = Box(); let size = b.file("m", 2_000_000)
        #expect(link(b.path + "/m", b.path + "/n") == 0)
        #expect(clonefile(b.path + "/m", b.path + "/a", 0) == 0)
        let r = try await b.scan()
        #expect(r.root.totalAllocated == size && r.root.totalReclaimable == 0)
    }

    @Test func sameResultWithAnyThreadCount() async throws {
        let b = Box()
        for i in 0..<40 { b.dir("d\(i)/sub") }
        for i in 0..<40 {
            b.file("d\(i)/f", 1_500_000 + i)
            #expect(clonefile(b.path + "/d\(i)/f", b.path + "/d\(i)/sub/clone", 0) == 0)
            #expect(clonefile(b.path + "/d\(i)/f", b.path + "/d\((i + 7) % 40)/other\(i)", 0) == 0)
            #expect(link(b.path + "/d\(i)/f", b.path + "/d\(i)/sub/link") == 0)
        }
        sync()
        let first = outline(try await b.scan(threads: 1).root)
        for t in [2, 4, 8, 8, 8] { #expect(outline(try await b.scan(threads: t).root) == first) }
    }

    @Test func sparseFilesCountWhatTheyUse() async throws {
        let b = Box()
        b.file("disk.raw", 100_000)
        #expect(truncate(b.path + "/disk.raw", 50_000_000_000) == 0)
        let r = try await b.scan()
        #expect(r.root.totalAllocated == b.blocks("disk.raw"))
        #expect(r.root.totalAllocated < 20_000_000)
    }

    @Test func resourceForksCount() async throws {
        let b = Box(); b.file("f", 10)
        let extra = [UInt8](repeating: 7, count: 1_500_000)
        #expect(setxattr(b.path + "/f", XATTR_RESOURCEFORK_NAME, extra, extra.count, 0, 0) == 0)
        let r = try await b.scan()
        #expect(r.root.totalAllocated >= 1_500_000)
        #expect(r.root.totalAllocated == b.blocks("f"))
    }

    @Test func linksAreNotFollowed() async throws {
        let b = Box(), outside = Box()
        outside.file("secret", 3_000_000); b.dir("d")
        let own = b.file("d/f", 5000)
        for (to, at) in [(outside.path, "out"), (outside.path + "/secret", "file"), (b.path, "loop"), ("/nowhere", "broken")] { #expect(symlink(to, b.path + "/d/" + at) == 0) }
        let r = try await b.scan()
        #expect(r.root.totalAllocated == own)
        #expect(r.root.child(named: "d")?.children.isEmpty == true)
    }

    @Test func rootGivenThroughALink() async throws {
        let b = Box(), other = Box(); let size = b.file("f", 5000)
        #expect(symlink(b.path, other.path + "/l") == 0)
        let r = try await DiskScanner(rootPath: other.path + "/l/").scan(volume: facts) { _ in }
        #expect(r.root.totalAllocated == size && r.rootPath == other.path + "/l")
    }

    @Test func deniedFoldersAreReported() async throws {
        let b = Box(); b.dir("a/locked/inner"); b.dir("a/open")
        b.file("a/locked/f", 5000); let seen = b.file("a/open/f", 5000)
        chmod(b.path + "/a/locked", 0); defer { chmod(b.path + "/a/locked", 0o755) }
        let r = try await b.scan()
        #expect(r.root.totalAllocated == seen)
        #expect(r.root.deniedCount == 1)
        #expect(r.node(atPath: b.path + "/a/locked")?.access == .denied)
        #expect(r.deniedPaths == [b.path + "/a/locked"])
    }

    @Test func deniedRootIsAResultNotAnError() async throws {
        let b = Box(); chmod(b.path, 0); defer { chmod(b.path, 0o755) }
        let r = try await b.scan()
        #expect(r.root.access == .denied && r.deniedPaths == [b.path])
    }

    @Test func unicodeNames() async throws {
        let b = Box(); var want: Int64 = 0
        let names = ["日本語", "e\u{301}te\u{301}", "🎬 film", "with\nnewline", "ünïcode", "a:b", String(repeating: "長", count: 80)]
        for n in names { b.dir(n); want += b.file(n + "/" + n, 1_200_000) }
        let r = try await b.scan()
        #expect(r.root.totalAllocated == want)
        #expect(r.root.deniedCount == 0)
        for n in names { #expect(r.node(atPath: b.path + "/" + n)?.files.first?.name == n) }
    }

    @Test func pathsLongerThanTheSystemLimit() async throws {
        let b = Box()
        // 300 levels, some with very long names: far beyond the 1024 bytes a path may have.
        let names = (0..<300).map { $0 % 25 == 0 ? String(repeating: "n", count: 250) : "d\($0)" }
        var fds = [open(b.path, O_RDONLY | O_DIRECTORY)]
        for n in names { #expect(mkdirat(fds.last!, n, 0o755) == 0); fds.append(openat(fds.last!, n, O_RDONLY | O_DIRECTORY)) }
        let f = openat(fds.last!, "deep", O_WRONLY | O_CREAT, 0o644); _ = write(f, [UInt8](repeating: 1, count: 9000), 9000); fsync(f)
        var st = stat(); fstat(f, &st); close(f)
        let r = try await b.scan()
        #expect(r.root.totalAllocated == Int64(st.st_blocks) * 512 && st.st_blocks > 0)
        #expect(r.root.totalFiles == 1 && r.root.deniedCount == 0)
        unlinkat(fds.last!, "deep", 0)
        for (i, n) in names.enumerated().reversed() { close(fds.removeLast()); unlinkat(fds[i], n, AT_REMOVEDIR) }
        close(fds[0])
    }

    @Test func emptyRoot() async throws {
        let r = try await Box().scan()
        #expect(r.root.totalAllocated == 0 && r.root.totalFiles == 0 && r.root.children.isEmpty)
    }

    @Test func missingRootThrows() async {
        await #expect(throws: ScanError.rootMissing("/no/such/place")) { try await DiskScanner(rootPath: "/no/such/place").scan(volume: facts) { _ in } }
    }

    @Test func aFolderThatVanishedIsNotAnError() {
        let r = DirectoryReader().read(Array("/private/tmp/gone-\(UUID().uuidString)".utf8), device: 0) { _ in }
        #expect(r == .vanished)
    }

    @Test func otherDisksAreMarkedNotEntered() async throws {
        // Data, Preboot, VM and others are mounted right here on every Mac.
        let r = try await DiskScanner(rootPath: "/System/Volumes").scan(volume: facts) { _ in }
        let data = try #require(r.root.child(named: "Data"))
        #expect(data.access == .otherVolume && data.totalAllocated == 0 && data.children.isEmpty)
        #expect(r.root.totalAllocated < 1_000_000)
    }

    @Test func cancelling() async {
        let task = Task { try await DiskScanner(rootPath: "/usr", threads: 1).scan(volume: facts) { _ in } }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }

        // Midway: stop at the first progress report.
        let clock = ContinuousClock.now
        let (reports, more) = AsyncStream.makeStream(of: Void.self)
        let running = Task { try await DiskScanner(rootPath: "/usr", threads: 1).scan(volume: facts) { _ in more.yield() } }
        for await _ in reports { running.cancel(); break }
        await #expect(throws: CancellationError.self) { try await running.value }
        #expect(ContinuousClock.now - clock < .seconds(2))
    }

    @Test func progressIsPacedAndEndsExact() async throws {
        let b = Box(); let size = b.file("f", 2_000_000)
        let seen = Mutex<[ScanProgress]>([])
        let r = try await DiskScanner(rootPath: b.path).scan(volume: facts) { p in seen.withLock { $0.append(p) } }
        let all = seen.withLock { $0 }
        #expect(all.last?.bytes == size && all.last?.files == 1 && all.last?.directories == 1)
        #expect(Double(all.count) <= r.duration * 10 + 3)
    }
}

@Suite struct VolumeTests {
    static let sample = """
    warning: something
    <?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>Containers</key><array>
    <dict><key>CapacityCeiling</key><integer>500</integer><key>CapacityFree</key><integer>1</integer><key>Volumes</key><array>
      <dict><key>DeviceIdentifier</key><string>disk1s4</string><key>CapacityInUse</key><integer>7</integer><key>Roles</key><array><string>Recovery</string></array></dict></array></dict>
    <dict><key>CapacityCeiling</key><integer>1000</integer><key>CapacityFree</key><integer>300</integer><key>Volumes</key><array>
      <dict><key>DeviceIdentifier</key><string>disk3s1</string><key>CapacityInUse</key><integer>500</integer><key>Roles</key><array><string>Data</string></array></dict>
      <dict><key>DeviceIdentifier</key><string>disk3s3</string><key>CapacityInUse</key><integer>80</integer><key>Roles</key><array><string>System</string></array></dict>
      <dict><key>DeviceIdentifier</key><string>disk3s4</string><key>CapacityInUse</key><integer>60</integer><key>Roles</key><array><string>Preboot</string></array></dict>
      <dict><key>DeviceIdentifier</key><string>disk3s5</string><key>CapacityInUse</key><integer>10</integer><key>Roles</key><array><string>Recovery</string></array></dict>
      <dict><key>DeviceIdentifier</key><string>disk3s6</string><key>CapacityInUse</key><integer>40</integer><key>Roles</key><array><string>VM</string></array></dict></array></dict>
    </array></dict></plist>
    trailing text
    """
    @Test func readsTheRightContainer() {
        let want = VolumeFacts(totalBytes: 1000, freeBytes: 300, dataUsed: 500, systemUsed: 80, prebootUsed: 60, recoveryUsed: 10, swapUsed: 40, localSnapshots: 2)
        #expect(VolumeReader.parse(Self.sample, dataDevice: "disk3s1", snapshots: 2) == want)
        #expect(VolumeReader.parse(Self.sample, dataDevice: nil, snapshots: 2) == want)
        #expect(VolumeReader.parse("no plist", dataDevice: nil, snapshots: 0) == nil)
    }
    @Test func countsSnapshots() {
        #expect(VolumeReader.countSnapshots("Snapshots for disk /System/Volumes/Data:\ncom.apple.TimeMachine.2026-12-26-012544.local (dataless)\ncom.apple.TimeMachine.2026-12-26-221559.local\n") == 2)
    }
    @Test func readsThisMac() async throws {
        let v = try await VolumeReader.read()
        #expect(v.totalBytes > 400_000_000_000 && v.dataUsed > 0 && v.systemUsed > 0 && v.freeBytes > 0)
        #expect(v.dataUsed + v.systemUsed + v.prebootUsed + v.recoveryUsed + v.swapUsed <= v.usedBytes)
    }
}

@Suite struct AccessProbeTests {
    @Test func missingOrOrdinarilyLockedProvesNothing() {
        let b = Box(); b.file("ok", 10); b.file("locked", 10); chmod(b.path + "/locked", 0)
        #expect(!AccessProbe.check([]))
        #expect(!AccessProbe.check([b.path + "/missing"]))
        #expect(!AccessProbe.check([b.path + "/locked"]))
        #expect(AccessProbe.check([b.path + "/missing", b.path + "/locked", b.path + "/ok"]))
    }
}
