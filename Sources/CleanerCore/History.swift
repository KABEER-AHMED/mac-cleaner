import Foundation

public struct HistoryEntry: Codable, Sendable, Identifiable, Hashable {
    public enum Status: String, Codable, Sendable { case started, done, failed, refused }
    public var id: UUID
    public var date: Date
    public var title: String
    public var path: String?
    public var method: RemovalMethod
    public var bytes: Int64?
    public var status: Status
    public var message: String?
    /// Where it sits in the Trash, so it can be put back by hand.
    public var trashedTo: String?
    public init(id: UUID = UUID(), date: Date = Date(), title: String, path: String?, method: RemovalMethod, bytes: Int64?, status: Status, message: String? = nil, trashedTo: String? = nil) {
        self.id = id; self.date = date; self.title = title; self.path = path; self.method = method; self.bytes = bytes
        self.status = status; self.message = message; self.trashedTo = trashedTo
    }
}

/// Append-only log. An entry is written before each removal and again after, so a crash still leaves a trace.
public final class HistoryStore: Sendable {
    private let file: URL
    private let lock = NSLock()
    public init(file: URL? = nil) {
        self.file = file ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/Mac Cleaner/history.jsonl")
    }
    public func appendSync(_ e: HistoryEntry) throws {
        lock.lock(); defer { lock.unlock() }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        var line = try enc.encode(e); line.append(0x0A)
        let fd = open(file.path, O_RDWR | O_APPEND | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        let end = lseek(fd, 0, SEEK_END); var last: UInt8 = 0x0A
        if end > 0, pread(fd, &last, 1, end - 1) == 1, last != 0x0A { line.insert(0x0A, at: 0) }
        let n = line.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        guard n == line.count else { throw POSIXError(.EIO) }
    }
    /// Newest first; the latest line for each id wins.
    public func all() -> [HistoryEntry] {
        guard let d = try? Data(contentsOf: file) else { return [] }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        var byID: [UUID: HistoryEntry] = [:]
        for l in d.split(separator: 0x0A) { if let e = try? dec.decode(HistoryEntry.self, from: Data(l)) { byID[e.id] = e } }
        return byID.values.sorted { $0.date > $1.date }
    }
}
