import CleanerCore
import Foundation

public enum VolumeError: Error, LocalizedError {
    case unreadable
    public var errorDescription: String? { "Couldn't read the disk's details from macOS." }
}

/// Asks macOS how the disk is divided up. Read-only.
public enum VolumeReader {
    public static func read() async throws -> VolumeFacts {
        async let list = ProcessRunner.run("/usr/sbin/diskutil", ["apfs", "list", "-plist"])
        async let snaps = ProcessRunner.run("/usr/bin/tmutil", ["listlocalsnapshots", ScanResult.dataPrefix], timeout: 10)
        let (l, s) = await (list, snaps)
        guard l.status == 0, let facts = parse(l.output, dataDevice: dataDevice(), snapshots: s.status == 0 ? countSnapshots(s.output) : 0) else { throw VolumeError.unreadable }
        return facts
    }

    /// "disk3s1": says which of several APFS disks (simulators, installers...) is the real one.
    static func dataDevice() -> String? {
        var s = statfs()
        guard statfs(ScanResult.dataPrefix, &s) == 0 else { return nil }
        let from = withUnsafeBytes(of: &s.f_mntfromname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return from.hasPrefix("/dev/") ? String(from.dropFirst(5)) : nil
    }

    static func countSnapshots(_ text: String) -> Int { text.split(separator: "\n").count { $0.hasPrefix("com.apple.") } }

    static func parse(_ output: String, dataDevice: String?, snapshots: Int) -> VolumeFacts? {
        struct List: Decodable { let Containers: [Container] }
        struct Container: Decodable { let CapacityCeiling: Int64, CapacityFree: Int64, Volumes: [Volume] }
        struct Volume: Decodable { let DeviceIdentifier: String, CapacityInUse: Int64, Roles: [String]? }
        // Warnings may surround the plist, because errors share the same pipe.
        guard let from = output.range(of: "<?xml"), let to = output.range(of: "</plist>", options: .backwards), from.lowerBound < to.lowerBound,
              let all = try? PropertyListDecoder().decode(List.self, from: Data(output[from.lowerBound..<to.upperBound].utf8)).Containers else { return nil }
        func holdsData(_ c: Container) -> Bool { c.Volumes.contains { $0.Roles?.contains("Data") == true } }
        guard let c = all.first(where: { $0.Volumes.contains { $0.DeviceIdentifier == dataDevice } }) ?? all.first(where: holdsData) else { return nil }
        func used(_ role: String) -> Int64 { c.Volumes.filter { $0.Roles?.contains(role) == true }.reduce(0) { $0 + $1.CapacityInUse } }
        return VolumeFacts(totalBytes: c.CapacityCeiling, freeBytes: c.CapacityFree, dataUsed: used("Data"), systemUsed: used("System"),
                           prebootUsed: used("Preboot"), recoveryUsed: used("Recovery"), swapUsed: used("VM"), localSnapshots: snapshots)
    }
}

/// Finds out whether Full Disk Access is on, by opening something only that permission allows. Never shows a prompt.
public enum AccessProbe {
    public static func hasFullDiskAccess() -> Bool {
        let home = String(cString: getpwuid(getuid()).pointee.pw_dir)
        return check(["\(home)/Library/Application Support/com.apple.TCC/TCC.db", "/Library/Application Support/com.apple.TCC/TCC.db", "\(home)/Library/Safari/Bookmarks.plist"])
    }

    /// The first file that gives a clear answer decides.
    static func check(_ files: [String]) -> Bool {
        for f in files {
            let fd = open(f, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            if fd >= 0 { close(fd); return true }
            // EPERM is macOS privacy protection. A missing file or ordinary permissions (EACCES) prove nothing.
            if errno == EPERM { return false }
        }
        return false
    }
}
