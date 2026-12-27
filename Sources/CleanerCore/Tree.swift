import Foundation

/// A file big enough to be listed by itself in the tree.
public struct FileEntry: Sendable {
    public let name: String
    /// Bytes this file adds to the disk after hard links and clones are counted once.
    public let allocated: Int64
    /// Bytes that come back if only this file is removed: full size normally, the private part for APFS clones,
    /// 0 for files with several hard links. Local snapshots may hold the space a little longer.
    public let reclaimable: Int64
    /// Seconds since 1970.
    public let modified: Int64
    public init(name: String, allocated: Int64, reclaimable: Int64, modified: Int64) {
        self.name = name; self.allocated = allocated; self.reclaimable = reclaimable; self.modified = modified
    }
}

public enum DirAccess: UInt8, Sendable { case ok, denied, otherVolume }

/// One directory. Built by the scanner, then never mutated again (that is what makes it Sendable).
public final class DirNode: @unchecked Sendable {
    public let name: String
    public private(set) unowned(unsafe) var parent: DirNode?
    public var children: [DirNode] = []
    /// Files at or above the scanner's large-file threshold; the rest is folded into `small*`.
    public var files: [FileEntry] = []
    public var smallFilesAllocated: Int64 = 0
    public var smallFilesReclaimable: Int64 = 0
    public var smallFilesCount: Int = 0
    /// Totals including all descendants.
    public var totalAllocated: Int64 = 0
    public var totalReclaimable: Int64 = 0
    public var totalFiles: Int = 0
    /// Directories below (or at) this one that could not be read.
    public var deniedCount: Int = 0
    public var access: DirAccess = .ok
    /// Newest modification of the directory itself or any descendant file, seconds since 1970.
    public var newestModified: Int64 = 0

    public init(name: String, parent: DirNode?) { self.name = name; self.parent = parent }
    public func setParent(_ p: DirNode?) { parent = p }
    public func child(named n: String) -> DirNode? { children.first { $0.name == n } }
}

public struct VolumeFacts: Sendable, Codable, Equatable {
    public var totalBytes: Int64
    public var freeBytes: Int64
    public var dataUsed: Int64
    public var systemUsed: Int64
    public var prebootUsed: Int64
    public var recoveryUsed: Int64
    public var swapUsed: Int64
    public var localSnapshots: Int
    public init(totalBytes: Int64, freeBytes: Int64, dataUsed: Int64, systemUsed: Int64, prebootUsed: Int64, recoveryUsed: Int64, swapUsed: Int64, localSnapshots: Int) {
        self.totalBytes = totalBytes; self.freeBytes = freeBytes; self.dataUsed = dataUsed; self.systemUsed = systemUsed
        self.prebootUsed = prebootUsed; self.recoveryUsed = recoveryUsed; self.swapUsed = swapUsed; self.localSnapshots = localSnapshots
    }
    public var usedBytes: Int64 { totalBytes - freeBytes }
}

public struct ScanProgress: Sendable {
    public var files: Int, directories: Int, bytes: Int64, currentPath: String
    public init(files: Int = 0, directories: Int = 0, bytes: Int64 = 0, currentPath: String = "") {
        self.files = files; self.directories = directories; self.bytes = bytes; self.currentPath = currentPath
    }
}

public struct ScanResult: Sendable {
    public static let dataPrefix = "/System/Volumes/Data"
    public let root: DirNode
    /// Real path of `root`, normally `/System/Volumes/Data`.
    public let rootPath: String
    public let volume: VolumeFacts
    public let startedAt: Date
    public let duration: TimeInterval
    /// Paths (display form) macOS refused to let us read.
    public let deniedPaths: [String]
    public init(root: DirNode, rootPath: String, volume: VolumeFacts, startedAt: Date, duration: TimeInterval, deniedPaths: [String]) {
        self.root = root; self.rootPath = rootPath; self.volume = volume; self.startedAt = startedAt
        self.duration = duration; self.deniedPaths = deniedPaths
    }

    /// Used on the data volume but not found by the scan. Never hide this in the UI.
    public var unaccounted: Int64 { max(0, volume.dataUsed - root.totalAllocated) }

    /// Everyday path ("/Users/x"), not the data-volume path ("/System/Volumes/Data/Users/x").
    public func path(of node: DirNode) -> String {
        var parts: [String] = []
        var n: DirNode? = node
        while let c = n, c !== root { parts.append(c.name); n = c.parent }
        return Self.display(([rootPath == "/" ? "" : rootPath] + parts.reversed()).joined(separator: "/"))
    }

    public static func display(_ path: String) -> String {
        guard path.hasPrefix(dataPrefix + "/") else { return path }
        let short = String(path.dropFirst(dataPrefix.count))
        // Only firmlinked places exist under "/"; keep the long form for the others.
        var a = stat(), b = stat()
        if lstat(short, &a) == 0, lstat(path, &b) == 0, a.st_ino == b.st_ino, a.st_dev == b.st_dev { return short }
        return path
    }

    /// Finds a directory by everyday or data-volume path. nil if absent or not scanned.
    public func node(atPath path: String) -> DirNode? {
        var rel: Substring
        if path == rootPath { return root }
        if path.hasPrefix(rootPath + "/") { rel = path.dropFirst(rootPath.count) }
        else if rootPath == Self.dataPrefix { rel = path[...] }
        else { return nil }
        if rel.hasPrefix("/") { rel = rel.dropFirst() }
        var n = root
        for c in rel.split(separator: "/") {
            guard let next = n.child(named: String(c)) else { return nil }
            n = next
        }
        return n
    }
}
