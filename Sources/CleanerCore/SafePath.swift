import Foundation

public struct FileIdentity: Hashable, Codable, Sendable {
    public let device: Int32, inode: UInt64, type: UInt16
    public init(device: Int32, inode: UInt64, type: UInt16) { self.device = device; self.inode = inode; self.type = type }
    init(_ st: stat) { self.init(device: st.st_dev, inode: UInt64(st.st_ino), type: UInt16(st.st_mode & S_IFMT)) }
    public var isDirectory: Bool { type == UInt16(S_IFDIR) }
    public var isRegularFile: Bool { type == UInt16(S_IFREG) }
}

public enum SafePathError: Error, Equatable, CustomStringConvertible {
    case malformed(String), linkInPath(String), notFound(String), unreadable(String, Int32)
    public var description: String {
        switch self {
        case .malformed(let p): "Not a plain absolute path: \(p)"
        case .linkInPath(let p): "A link is part of this path: \(p)"
        case .notFound(let p): "No longer there: \(p)"
        case .unreadable(let p, let e): "Can't be opened (\(String(cString: strerror(e)))): \(p)"
        }
    }
}

/// A path whose every parent has been opened without following any link, with its true on-disk spelling.
/// Holds the parent directory open, so later work happens in *that* folder even if the path is swapped.
public final class SafePath {
    /// True spelling, everyday form ("/Users/...").
    public let path: String
    public let name: String
    public let parentFD: Int32
    public let identity: FileIdentity
    public let stat: Darwin.stat

    public init(_ input: String) throws {
        guard input.hasPrefix("/"), input.count > 1, !input.hasSuffix("/"), !input.utf8.contains(0) else { throw SafePathError.malformed(input) }
        let parts = input.utf8.dropFirst().split(separator: 0x2F, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { throw SafePathError.malformed(input) }
        let last = parts.last!
        let parent = parts.count == 1 ? "/" : "/" + parts.dropLast().joined(separator: "/")

        // O_NOFOLLOW_ANY: the open fails if ANY component is a symbolic link.
        let fd = open(parent, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else {
            let e = errno
            throw e == ELOOP ? SafePathError.linkInPath(input) : e == ENOENT || e == ENOTDIR ? .notFound(input) : .unreadable(input, e)
        }
        var st = Darwin.stat()
        guard fstatat(fd, last, &st, AT_SYMLINK_NOFOLLOW) == 0 else {
            let e = errno; close(fd)
            throw e == ENOENT ? SafePathError.notFound(input) : .unreadable(input, e)
        }
        guard let trueParent = Self.pathOf(fd: fd), let trueName = Self.trueName(fd: fd, name: last) else {
            close(fd); throw SafePathError.unreadable(input, EIO)
        }
        parentFD = fd
        name = trueName
        path = trueParent == "/" ? "/" + trueName : trueParent + "/" + trueName
        identity = FileIdentity(st)
        stat = st
    }
    deinit { close(parentFD) }

    static func pathOf(fd: Int32) -> String? {
        var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &buf) == 0 else { return nil }
        return String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// The volume ignores letter case, so ask it how the name is really spelled.
    private static func trueName(fd: Int32, name: String) -> String? {
        var a = attrlist()
        a.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        a.commonattr = attrgroup_t(ATTR_CMN_NAME)
        var buf = [UInt8](repeating: 0, count: 4 + 8 + Int(NAME_MAX) * 3 + 8)
        guard getattrlistat(fd, name, &a, &buf, buf.count, UInt(FSOPT_NOFOLLOW)) == 0 else { return nil }
        return buf.withUnsafeBytes { raw -> String? in
            let off = Int(raw.loadUnaligned(fromByteOffset: 4, as: Int32.self)), len = Int(raw.loadUnaligned(fromByteOffset: 8, as: UInt32.self))
            guard len > 1, 4 + off + len <= raw.count else { return nil }
            return String(decoding: raw[(4 + off)..<(4 + off + len - 1)], as: UTF8.self)
        }
    }
}
