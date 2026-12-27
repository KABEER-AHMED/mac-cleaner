import CleanerCore
import Foundation

/// Turns known places on this Mac into cleanup suggestions. Read-only: sizes come from the finished scan.
/// These are only suggestions. SafetyPolicy still decides whether anything may be removed.
public struct CleanupRules: Sendable {
    /// Anything smaller isn't worth a decision.
    static let minimum: Int64 = 20_000_000

    let home: String
    let query: any ToolQuerying
    /// Put in front of system paths such as /opt. Only tests set it.
    let systemRoot: String

    public init(home: String = SafetyPolicy().home, query: any ToolQuerying = LiveToolQuery()) {
        self.init(home: home, query: query, systemRoot: "")
    }
    init(home: String, query: any ToolQuerying, systemRoot: String) {
        self.home = home; self.query = query; self.systemRoot = systemRoot
    }

    /// Biggest first. No two items share a path.
    public func items(in scan: ScanResult) async -> [CleanupItem] {
        async let runtimes = query.simulatorRuntimes(), dead = query.unavailableSimulators(), docker = query.dockerUsage()
        async let brew = query.brewCleanup(), conda = query.condaCleanable(), images = query.mountedImages()

        let c = RuleContext(home: home, scan: scan, systemRoot: systemRoot)
        // Specific rules come before general ones: when two claim the same path, the first keeps it.
        var found = appCaches(c) + supportCaches(c) + containerCaches(c) + editors(c) + packageCaches(c) + xcode(c)
        found += lmStudio(c) + ollama(c) + huggingFace(c) + otherModels(c) + projectFolders(c) + browserData(c) + logs(c)
        found += homebrew(c, await brew) + anaconda(c, await conda)
        found += simulators(c, runtimes: await runtimes, unavailable: await dead)
        found += self.docker(c, await docker) + installers(c, mounted: await images) + macOS(c)
        return Self.withoutOverlaps(found).compactMap(Self.honest).sorted { $0.sizeOnDisk != $1.sizeOnDisk ? $0.sizeOnDisk > $1.sizeOnDisk : $0.id < $1.id }
    }

    /// Files can share their data with copies elsewhere; then removing them frees less than their size, or nothing.
    static func honest(_ item: CleanupItem) -> CleanupItem? {
        guard item.isRemovable, item.category != .aiModels, let back = item.reclaimable, back < item.sizeOnDisk / 2 else { return item }
        if item.tier == .safe, back < 1_000_000 { return nil }
        var i = item
        i.explanation += " Much of this may be shared with other files or held by a macOS snapshot, so only about \(Bytes.string(back)) is sure to come back."
        return i
    }

    static func withoutOverlaps(_ items: [CleanupItem]) -> [CleanupItem] {
        var ids = Set<String>(), taken = Set<String>(), above = Set<String>()
        // The disk ignores letter case and accent encoding, so compare the same way.
        func fold(_ p: String) -> String { p.precomposedStringWithCanonicalMapping.lowercased() }
        func parents(_ p: String) -> [String] {
            var out: [String] = [], q = (p as NSString).deletingLastPathComponent
            while q.count > 1 { out.append(q); q = (q as NSString).deletingLastPathComponent }
            return out
        }
        return items.filter { item in
            let paths = item.paths.map(fold)
            guard !ids.contains(item.id), Set(paths).count == paths.count,
                  !paths.contains(where: { taken.contains($0) || above.contains($0) || parents($0).contains(where: taken.contains) }) else { return false }
            ids.insert(item.id); taken.formUnion(paths); paths.forEach { above.formUnion(parents($0)) }
            return true
        }
    }
}

/// The scan plus small helpers shared by all rules.
struct RuleContext {
    let home: String, scan: ScanResult, systemRoot: String
    let apps: InstalledAppNames

    init(home: String, scan: ScanResult, systemRoot: String) {
        self.home = home; self.scan = scan; self.systemRoot = systemRoot
        apps = InstalledAppNames(folders: [systemRoot + "/Applications", home + "/Applications"].compactMap { scan.node(atPath: $0) }, scan: scan)
    }

    func node(_ relative: String) -> DirNode? { scan.node(atPath: home + "/" + relative) }
    func system(_ path: String) -> DirNode? { scan.node(atPath: systemRoot + path) }
    func path(_ n: DirNode) -> String { scan.path(of: n) }
    func exists(_ path: String) -> Bool { var s = stat(); return lstat(path, &s) == 0 }

    /// One folder, one decision. nil when it is too small to matter.
    func item(_ n: DirNode?, _ category: ItemCategory, _ title: String, _ explanation: String, tier: SafetyTier, method: RemovalMethod, apps: [AppRef] = [], lastUsed: Date? = nil) -> CleanupItem? {
        guard let n else { return nil }
        return item([n], category, title, explanation, tier: tier, method: method, apps: apps, lastUsed: lastUsed)
    }
    /// Several folders that belong to the same decision.
    func item(_ nodes: [DirNode], id: String? = nil, _ category: ItemCategory, _ title: String, _ explanation: String, tier: SafetyTier, method: RemovalMethod, apps: [AppRef] = [], lastUsed: Date? = nil) -> CleanupItem? {
        let size = nodes.reduce(0) { $0 + $1.totalAllocated }
        guard size >= CleanupRules.minimum, let first = nodes.first else { return nil }
        let paths = nodes.map(path)
        return CleanupItem(id: id ?? path(first), category: category, title: title, explanation: explanation, paths: paths, sizeOnDisk: size,
                           reclaimable: tier == .info ? nil : nodes.reduce(0) { $0 + $1.totalReclaimable }, tier: tier, method: method,
                           lastUsed: lastUsed ?? (Self.changeMeansUse(category, tier) ? nodes.compactMap(\.changed).max() : nil), blockingApps: apps)
    }
    /// Caches are written to whenever they are used. For installers, models or logs the file date says nothing about use.
    static func changeMeansUse(_ c: ItemCategory, _ t: SafetyTier) -> Bool { t != .info && [.appCaches, .developerCaches].contains(c) }

    func info(_ n: DirNode?, _ category: ItemCategory, _ title: String, _ explanation: String, how: String) -> CleanupItem? {
        item(n, category, title, explanation, tier: .info, method: .manual(how))
    }
}

extension DirNode {
    var changed: Date? { newestModified > 0 ? Date(timeIntervalSince1970: TimeInterval(newestModified)) : nil }
    func at(_ relative: String) -> DirNode? { relative.split(separator: "/").reduce(self as DirNode?) { $0?.child(named: String($1)) } }
}
extension FileEntry { var changed: Date? { modified > 0 ? Date(timeIntervalSince1970: TimeInterval(modified)) : nil } }

/// Which installed app a folder name such as "notion.id" or "Notion" belongs to.
struct InstalledAppNames {
    private var byID: [String: AppRef] = [:], byName: [String: AppRef] = [:]

    init(folders: [DirNode], scan: ScanResult) {
        for folder in folders {
            for n in folder.children + folder.children.filter({ !$0.name.hasSuffix(".app") }).flatMap(\.children) where n.name.hasSuffix(".app") {
                guard let d = FileManager.default.contents(atPath: scan.path(of: n) + "/Contents/Info.plist"),
                      let p = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any], let id = p["CFBundleIdentifier"] as? String else { continue }
                let file = String(n.name.dropLast(4)), ref = AppRef(bundleID: id, name: file)
                byID[id.lowercased()] = ref
                for name in [file, p["CFBundleName"] as? String, p["CFBundleDisplayName"] as? String].compactMap({ $0?.lowercased() }) where byName[name] == nil { byName[name] = ref }
            }
        }
    }
    subscript(folder: String) -> AppRef? { byID[folder.lowercased()] ?? byName[folder.lowercased()] }
}

/// Apps the rules refer to.
enum Known {
    static let code = AppRef(bundleID: "com.microsoft.VSCode", name: "Visual Studio Code")
    static let cursor = AppRef(bundleID: "com.todesktop.230313mzl4w4u92", name: "Cursor")
    static let antigravity = AppRef(bundleID: "com.google.antigravity-ide", name: "Antigravity IDE")
    static let claude = AppRef(bundleID: "com.anthropic.claudefordesktop", name: "Claude")
    static let codex = AppRef(bundleID: "com.openai.codex", name: "ChatGPT")
    static let notion = AppRef(bundleID: "notion.id", name: "Notion")
    static let chrome = AppRef(bundleID: "com.google.Chrome", name: "Google Chrome")
    static let zen = AppRef(bundleID: "app.zen-browser.zen", name: "Zen")
    static let firefox = AppRef(bundleID: "org.mozilla.firefox", name: "Firefox")
    static let stremio = AppRef(bundleID: "com.westbridge.stremio5-mac", name: "Stremio")
    static let crossOver = AppRef(bundleID: "com.codeweavers.CrossOver", name: "CrossOver")
    static let ollama = AppRef(bundleID: "com.electron.ollama", name: "Ollama")
    static let lmStudio = AppRef(bundleID: "ai.elementlabs.lmstudio", name: "LM Studio")
    static let telegram = AppRef(bundleID: "com.tdesktop.Telegram", name: "Telegram")
    static let xcode = AppRef(bundleID: "com.apple.dt.Xcode", name: "Xcode")
    static let simulator = AppRef(bundleID: "com.apple.iphonesimulator", name: "Simulator")
}
