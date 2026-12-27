import CleanerCore
import Foundation

public struct SimulatorRuntime: Sendable, Hashable {
    public var id: String, platform: String, version: String, build: String
    public var bytes: Int64
    public var deletable: Bool
    public var lastUsed: Date?
    /// The disk image or its folder.
    public var path: String?
    public init(id: String, platform: String, version: String, build: String = "", bytes: Int64, deletable: Bool = true, lastUsed: Date? = nil, path: String? = nil) {
        self.id = id; self.platform = platform; self.version = version; self.build = build; self.bytes = bytes
        self.deletable = deletable; self.lastUsed = lastUsed; self.path = path
    }
}

public struct DockerUsage: Sendable, Hashable {
    public struct Part: Sendable, Hashable {
        public var size: Int64?, reclaimable: Int64?
        public init(size: Int64?, reclaimable: Int64?) { self.size = size; self.reclaimable = reclaimable }
    }
    public var images: Part?, buildCache: Part?, volumes: Part?
    public init(images: Part? = nil, buildCache: Part? = nil, volumes: Part? = nil) { self.images = images; self.buildCache = buildCache; self.volumes = volumes }
}

public struct BrewCleanup: Sendable, Hashable {
    public var bytes: Int64
    /// Not just downloads: older installed versions would go too.
    public var removesOldVersions: Bool
    public init(bytes: Int64, removesOldVersions: Bool) { self.bytes = bytes; self.removesOldVersions = removesOldVersions }
}

/// Questions only the owning tool can answer. Every one only lists; none changes anything.
/// nil means "couldn't find out": tool missing, not running, too slow, or an answer we don't understand.
public protocol ToolQuerying: Sendable {
    func simulatorRuntimes() async -> [SimulatorRuntime]?
    /// Device ids.
    func unavailableSimulators() async -> [String]?
    func dockerUsage() async -> DockerUsage?
    func brewCleanup() async -> BrewCleanup?
    /// Bytes `conda clean --all` says it would remove.
    func condaCleanable() async -> Int64?
    /// Paths of disk images that are open right now.
    func mountedImages() async -> Set<String>?
}

public struct LiveToolQuery: ToolQuerying {
    public init() {}

    public func simulatorRuntimes() async -> [SimulatorRuntime]? {
        // Without developer tools, xcrun would pop up an offer to install them.
        guard Self.hasDeveloperTools else { return nil }
        return await Self.ask("/usr/bin/xcrun", ["simctl", "runtime", "list", "-j"], timeout: 15).flatMap(Parse.runtimes)
    }
    public func unavailableSimulators() async -> [String]? {
        guard Self.hasDeveloperTools else { return nil }
        return await Self.ask("/usr/bin/xcrun", ["simctl", "list", "devices", "unavailable", "-j"], timeout: 15).flatMap(Parse.devices)
    }
    public func dockerUsage() async -> DockerUsage? {
        // The docker command talks to a running Docker; it never starts one.
        guard let p = ToolCommand.dockerPruneBuildCache.resolved()?.program else { return nil }
        return await Self.ask(p, ["system", "df", "--format", "{{json .}}"], timeout: 8).flatMap(Parse.docker)
    }
    public func brewCleanup() async -> BrewCleanup? {
        guard let p = ToolCommand.brewCleanup.resolved()?.program else { return nil }
        return await Self.ask(p, ["cleanup", "--dry-run", "--prune=all"], timeout: 25).flatMap(Parse.brew)
    }
    public func condaCleanable() async -> Int64? {
        guard let p = ToolCommand.condaClean.resolved()?.program else { return nil }
        return await Self.ask(p, ["clean", "--all", "--dry-run", "--json"], timeout: 30).flatMap(Parse.conda)
    }
    public func mountedImages() async -> Set<String>? {
        await Self.ask("/usr/bin/hdiutil", ["info", "-plist"], timeout: 10).flatMap(Parse.images)
    }

    private static var hasDeveloperTools: Bool {
        ["/var/db/xcode_select_link", "/Applications/Xcode.app/Contents/Developer", "/Library/Developer/CommandLineTools"].contains { FileManager.default.fileExists(atPath: $0) }
    }

    /// Gives up at the deadline even if a grandchild of the tool keeps the output open.
    private static func ask(_ program: String, _ arguments: [String], timeout: TimeInterval) async -> String? {
        let once = Once()
        return await withCheckedContinuation { cont in
            Task { let r = await ProcessRunner.run(program, arguments, timeout: timeout); if once.first() { cont.resume(returning: r.status == 0 ? r.output : nil) } }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout + 2) { if once.first() { cont.resume(returning: nil) } }
        }
    }
    private final class Once: @unchecked Sendable {
        private let lock = NSLock(); private var done = false
        func first() -> Bool { lock.withLock { defer { done = true }; return !done } }
    }
}

/// Text in, facts out. Kept apart so it can be tested without the tools.
enum Parse {
    /// Tools may print warnings around the JSON.
    static func object(_ s: String) -> [String: Any]? {
        guard let a = s.firstIndex(of: "{"), let b = s.lastIndex(of: "}"), a < b else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(s[a...b].utf8)) as? [String: Any]
    }

    static func runtimes(_ s: String) -> [SimulatorRuntime]? {
        guard let o = object(s) else { return nil }
        return o.compactMap { key, value in
            guard let v = value as? [String: Any], let id = (v["identifier"] as? String) ?? Optional(key), UUID(uuidString: id) != nil, let version = v["version"] as? String else { return nil }
            // "com.apple.CoreSimulator.SimRuntime.iOS-27-0" -> "iOS"
            let platform = (v["runtimeIdentifier"] as? String)?.split(separator: ".").last?.split(separator: "-").first.map(String.init) ?? "Simulator"
            return SimulatorRuntime(id: id, platform: platform == "xrOS" ? "visionOS" : platform, version: version, build: v["build"] as? String ?? "", bytes: (v["sizeBytes"] as? NSNumber)?.int64Value ?? 0,
                                    deletable: v["deletable"] as? Bool ?? false, lastUsed: (v["lastUsedAt"] as? String).flatMap { try? Date($0, strategy: .iso8601) }, path: v["path"] as? String)
        }
    }
    static func devices(_ s: String) -> [String]? {
        guard let d = object(s)?["devices"] as? [String: Any] else { return nil }
        return d.values.flatMap { ($0 as? [[String: Any]] ?? []).compactMap { $0["udid"] as? String } }.filter { UUID(uuidString: $0) != nil }
    }
    static func docker(_ s: String) -> DockerUsage? {
        var u = DockerUsage(), any = false
        for line in s.split(separator: "\n") {
            guard let o = object(String(line)), let type = o["Type"] as? String else { continue }
            let part = DockerUsage.Part(size: (o["Size"] as? String).flatMap(bytes), reclaimable: (o["Reclaimable"] as? String).flatMap(bytes))
            switch type { case "Images": u.images = part; case "Build Cache": u.buildCache = part; case "Local Volumes": u.volumes = part; default: continue }
            any = true
        }
        return any ? u : nil
    }
    static func brew(_ s: String) -> BrewCleanup? {
        guard let r = s.range(of: #"free approximately [0-9.,]+ ?[KMGT]?B"#, options: .regularExpression), let n = bytes(String(s[r].dropFirst("free approximately ".count))) else {
            return s.contains("Would remove") ? nil : BrewCleanup(bytes: 0, removesOldVersions: false)
        }
        return BrewCleanup(bytes: n, removesOldVersions: s.contains("/Cellar/") || s.contains("/Caskroom/"))
    }
    static func conda(_ s: String) -> Int64? {
        guard let o = object(s), o["success"] as? Bool == true else { return nil }
        return ["tarballs", "packages"].reduce(0) { $0 + (((o[$1] as? [String: Any])?["total_size"] as? NSNumber)?.int64Value ?? 0) }
    }
    static func images(_ s: String) -> Set<String>? {
        guard let a = s.range(of: "<?xml"), let p = try? PropertyListSerialization.propertyList(from: Data(s[a.lowerBound...].utf8), format: nil) as? [String: Any],
              let list = p["images"] as? [[String: Any]] else { return nil }
        return Set(list.compactMap { $0["image-path"] as? String })
    }
    /// "10.1GB (82%)", "895.7MB", "0B"
    static func bytes(_ s: String) -> Int64? {
        guard let m = s.firstMatch(of: /^\s*([0-9][0-9.,]*)\s?([kKMGT]?)i?B/), let n = Double(m.1.replacing(",", with: "")) else { return nil }
        let scale: Double = switch m.2.uppercased() { case "K": 1e3; case "M": 1e6; case "G": 1e9; case "T": 1e12; default: 1 }
        return Int64(n * scale)
    }
}
