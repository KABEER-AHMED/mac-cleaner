import CleanerCore
import Foundation

/// One thing found in a folder. `name` points into the reader's buffer and is only valid inside the callback.
struct RawEntry {
    var name: UnsafeBufferPointer<UInt8>
    var isDirectory = false
    /// Another volume or an automount point sits here. It must never be opened.
    var isMountPoint = false
    var isDataless = false
    /// Several names may point at this file.
    var links: UInt32 = 1
    /// The file may share blocks with a clone.
    var mayShare = false
    var inode: UInt64 = 0
    var cloneID: UInt64 = 0
    var allocated: Int64 = 0
    /// What comes back if this file alone is removed, once macOS drops its own local snapshots.
    var own: Int64 = 0
    var modified: Int64 = 0
}

/// Lists folders with getattrlistbulk: names and sizes in one call, without touching any file. One per thread.
final class DirectoryReader {
    enum Outcome { case ok, denied, vanished, otherVolume }

    private static let bufferSize = 256 << 10
    private static let maxPath = Int(PATH_MAX) - 1
    private let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 16)
    private var attrs = attrlist()

    init() {
        attrs.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attrs.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_ERROR | ATTR_CMN_NAME | ATTR_CMN_OBJTYPE | ATTR_CMN_MODTIME | ATTR_CMN_FLAGS | ATTR_CMN_FILEID)
        attrs.dirattr = attrgroup_t(ATTR_DIR_MOUNTSTATUS)
        attrs.fileattr = attrgroup_t(ATTR_FILE_LINKCOUNT | ATTR_FILE_ALLOCSIZE)
        // With FSOPT_ATTR_CMN_EXTENDED this field asks for the APFS extras.
        attrs.forkattr = Self.privateSize | Self.cloneID | Self.extFlags
    }
    deinit { buffer.deallocate() }

    private static let privateSize = attrgroup_t(ATTR_CMNEXT_PRIVATESIZE), cloneID = attrgroup_t(ATTR_CMNEXT_CLONEID), extFlags = attrgroup_t(ATTR_CMNEXT_EXT_FLAGS)

    /// Per-thread, so the rest of the app is unaffected: never download iCloud files, never mark folders as read.
    static func makeThreadHandsOff() {
        setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        setiopolicy_np(IOPOL_TYPE_VFS_ATIME_UPDATES, IOPOL_SCOPE_THREAD, IOPOL_ATIME_UPDATES_OFF)
    }

    /// `path` is absolute UTF-8 without a trailing zero. No part of it may be a link.
    func read(_ path: [UInt8], device: dev_t, _ body: (borrowing RawEntry) -> Void) -> Outcome {
        let fd = Self.openDirectory(path)
        guard fd >= 0 else { return Self.outcome(errno) }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0 else { return Self.outcome(errno) }
        guard st.st_dev == device else { return .otherVolume }
        while true {
            let n = getattrlistbulk(fd, &attrs, buffer, Self.bufferSize, UInt64(FSOPT_ATTR_CMN_EXTENDED))
            if n == 0 { return .ok }
            if n < 0 { if errno == EINTR { continue }; return Self.outcome(errno) }
            var p = UnsafeRawPointer(buffer)
            for _ in 0..<n {
                if let e = Self.parse(p) { body(e) }
                p += Int(p.loadUnaligned(as: UInt32.self))
            }
        }
    }

    private static func outcome(_ e: Int32) -> Outcome {
        // EDEADLK: the folder's contents exist only in iCloud, so nothing is on this disk.
        [ENOENT, ENOTDIR, ELOOP, EDEADLK].contains(e) ? .vanished : .denied
    }

    static func openDirectory(_ path: [UInt8]) -> Int32 {
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC
        func open(at fd: Int32, _ part: ArraySlice<UInt8>) -> Int32 {
            withUnsafeTemporaryAllocation(of: CChar.self, capacity: part.count + 1) { b in
                for (i, c) in part.enumerated() { b[i] = CChar(bitPattern: c) }
                b[part.count] = 0
                while true {
                    let r = openat(fd, b.baseAddress!, flags)
                    if r >= 0 || errno != EINTR { return r }
                }
            }
        }
        // Paths longer than the system allows are opened in stages.
        var fd = AT_FDCWD, rest = path[...]
        while true {
            var part = rest
            if rest.count >= maxPath { part = rest.prefix(maxPath); part = part.prefix(upTo: part.lastIndex(of: 0x2F) ?? part.endIndex) }
            let next = open(at: fd, part), e = errno
            if fd != AT_FDCWD { close(fd) }
            guard next >= 0 else { errno = e; return -1 }
            if part.count == rest.count { return next }
            fd = next; rest = rest.dropFirst(part.count + 1)
        }
    }

    /// Fields arrive packed, in a fixed order, and only those named in the "returned" set.
    private static func parse(_ start: UnsafeRawPointer) -> RawEntry? {
        let got = start.loadUnaligned(fromByteOffset: 4, as: attribute_set_t.self)
        var p = start + 4 + MemoryLayout<attribute_set_t>.size
        func take<T: BitwiseCopyable>(_ t: T.Type) -> T { defer { p += MemoryLayout<T>.size }; return p.loadUnaligned(as: t) }
        func has(_ bit: Int32) -> Bool { got.commonattr & attrgroup_t(bit) != 0 }

        if has(ATTR_CMN_ERROR), take(UInt32.self) != 0 { return nil }
        guard has(ATTR_CMN_NAME) else { return nil }
        let nameAt = p, ref = take(attrreference_t.self)
        let name = UnsafeBufferPointer(start: (nameAt + Int(ref.attr_dataoffset)).assumingMemoryBound(to: UInt8.self), count: max(0, Int(ref.attr_length) - 1))
        var e = RawEntry(name: name)
        if has(ATTR_CMN_OBJTYPE) { e.isDirectory = take(fsobj_type_t.self) == VDIR.rawValue }
        if has(ATTR_CMN_MODTIME) { e.modified = Int64(take(timespec.self).tv_sec) }
        if has(ATTR_CMN_FLAGS) {
            let f = take(UInt32.self)
            e.isDataless = f & UInt32(SF_DATALESS) != 0
            // A firmlink leads to the data volume, which is scanned by its own path.
            e.isMountPoint = f & UInt32(SF_FIRMLINK) != 0
        }
        if has(ATTR_CMN_FILEID) { e.inode = take(UInt64.self) }
        if got.dirattr & attrgroup_t(ATTR_DIR_MOUNTSTATUS) != 0, take(UInt32.self) & UInt32(DIR_MNTSTATUS_MNTPOINT | DIR_MNTSTATUS_TRIGGER) != 0 { e.isMountPoint = true }
        if got.fileattr & attrgroup_t(ATTR_FILE_LINKCOUNT) != 0 { e.links = take(UInt32.self) }
        if got.fileattr & attrgroup_t(ATTR_FILE_ALLOCSIZE) != 0 { e.allocated = take(Int64.self) }
        // Volumes other than APFS leave these out: nothing is shared there.
        let exclusive = got.forkattr & privateSize != 0 ? take(Int64.self) : e.allocated
        if got.forkattr & cloneID != 0 { e.cloneID = take(UInt64.self) }
        if got.forkattr & extFlags != 0 { e.mayShare = take(UInt64.self) & UInt64(EF_MAY_SHARE_BLOCKS) != 0 }
        if e.isDataless { e.allocated = 0 }
        // Time Machine's hourly local snapshot makes the private size of nearly every file 0 until macOS thins it,
        // so that number is only used for files that share blocks with another file.
        e.own = e.mayShare ? min(max(0, exclusive), e.allocated) : e.allocated
        return e
    }
}
