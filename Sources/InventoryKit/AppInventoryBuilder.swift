import CleanerCore
import Foundation

/// Lists installed apps with the data that certainly belongs to them, and data whose app is gone.
public struct AppInventoryBuilder: Sendable {
    let home: String, applications: String, probe: SystemProbe

    public init(home: String = SafetyPolicy().home, applications: String = "/Applications") { self.init(home: home, applications: applications, probe: .live) }
    init(home: String, applications: String, probe: SystemProbe) { self.home = home; self.applications = applications; self.probe = probe }

    public func build(from scan: ScanResult) async -> AppInventory {
        // Lots of small file reads: keep them off the caller's thread.
        await Task.detached(priority: .userInitiated) { buildNow(scan) }.value
    }

    private func buildNow(_ scan: ScanResult) -> AppInventory {
        let gate = Gate(home: home, applications: applications), sizes = Sizes(scan: scan), running = probe.running()
        let bundles = Self.discover([applications, home + "/Applications"])
        let known = bundles.compactMap(\.info)
        let claims = Claims(apps: known, home: home)
        var seen = Set<String>()
        var apps: [InstalledApp] = []
        for b in bundles {
            let name = Disk.stem(b.path), id = b.info?.id ?? ""
            let ref = AppRef(bundleID: id, name: name), isRunning = running.ids.contains(id.lowercased()) || running.paths.contains(b.path)
            // Two copies of one app share their data; it is listed once, under the first.
            let owns = !id.isEmpty && !BundleID.isApple(id) && !BundleID.isShared(id) && seen.insert(id.lowercased()).inserted
            let data = owns ? claims.pieces(of: b.info!).map { item(for: $0, app: ref, gate: gate, sizes: sizes) }.filter { $0.sizeOnDisk > 0 || $0.reclaimable == nil } : []
            let size = sizes.of(b.path), used = probe.lastUsed(b.path)
            var bundle = CleanupItem(id: "app:" + b.path, category: .apps, title: name, explanation: "The app itself. You can download or install it again later.", paths: [b.path],
                                     sizeOnDisk: size.disk, reclaimable: size.back, tier: .review, method: .trash, lastUsed: used, blockingApps: id.isEmpty ? [] : [ref])
            // Some apps are only a shell around a link to the real thing, such as Multipass.
            let isShell = b.isLink || Disk.isLink(b.path + "/Contents")
            let why: String? = isShell ? (id.lowercased().hasPrefix("com.apple.") ? "This is part of macOS, so it stays." : "This is only a shortcut to an app kept somewhere else.") : gate.refusal(b.path)
            if let why { bundle.tier = .info; bundle.method = .manual(why); bundle.explanation = why; bundle.reclaimable = 0 }
            apps.append(InstalledApp(name: name, bundleID: id, version: b.info?.version ?? "", path: b.path, bundleSize: size.disk, data: data.sorted { $0.sizeOnDisk > $1.sizeOnDisk },
                                     bundleItem: bundle, lastUsed: used, fromAppStore: b.info?.fromAppStore ?? false, isRunning: isRunning))
        }
        let index = InstalledIndex(apps: known, scan: scan, home: home, applications: applications, probe: probe)
        let orphans = OrphanFinder(home: home, index: index, gate: gate, sizes: sizes, claimed: claims.taken).find()
        return AppInventory(apps: apps.sorted { $0.totalSize > $1.totalSize }, orphans: orphans)
    }

    // MARK: Apps

    struct Found { let path: String, isLink: Bool, info: BundleInfo? }
    /// Apps in the folder itself and one folder down.
    static func discover(_ roots: [String]) -> [Found] {
        func isApp(_ n: String) -> Bool { n.lowercased().hasSuffix(".app") }
        var out: [Found] = []
        for root in roots {
            for n in Disk.list(root) where !n.hasPrefix(".") {
                let p = root + "/" + n
                if isApp(n) { out.append(Found(path: p, isLink: Disk.isLink(p), info: BundleInfo(path: p))) }
                else if Disk.isDirectory(p) { for m in Disk.list(p) where isApp(m) && !m.hasPrefix(".") { out.append(Found(path: p + "/" + m, isLink: Disk.isLink(p + "/" + m), info: BundleInfo(path: p + "/" + m))) } }
            }
        }
        return out
    }

    // MARK: Data

    private func item(for p: Piece, app: AppRef, gate: Gate, sizes: Sizes) -> CleanupItem {
        let total = p.paths.map(sizes.of).reduce(into: Sizes.Value()) { $0.add($1) }
        var i = CleanupItem(id: "appdata:" + p.paths[0], category: .apps, title: "\(app.name) \(p.kind.title)", explanation: p.kind.explanation(app.name), paths: p.paths,
                            sizeOnDisk: total.disk, reclaimable: total.back, tier: .review, method: .trash, blockingApps: [app])
        if app.bundleID == "com.docker.docker", p.kind == .container { i.explanation = "Docker's whole disk: every image, container and volume, including databases kept in volumes. This can't be rebuilt." }
        if total.unknown { i.explanation += " " + Sizes.unknownNote }
        if let why = p.paths.lazy.compactMap(gate.refusal).first {
            let hint = p.kind == .home ? "Shown so you can see the app's true size. Look for what can go under AI Models, Developer or Clean Up." : "Shown so you can see the app's true size. Mac Cleaner leaves this alone: \(why)"
            i.tier = .info; i.method = .manual(hint); i.explanation = hint
        }
        return i
    }
}

struct Piece: Hashable {
    enum Kind: Int, Hashable {
        case support, container, group, caches, settings, web, windows, logs, agents, home
        var title: String {
            switch self {
            case .support: "app data"; case .container: "private data"; case .group: "shared data"; case .caches: "caches"; case .settings: "settings"
            case .web: "website data"; case .windows: "window positions"; case .logs: "logs"; case .agents: "startup items"; case .home: "home folder data"
            }
        }
        func explanation(_ app: String) -> String {
            switch self {
            case .support: "Settings, accounts and files \(app) keeps. Without it, the app starts fresh."
            case .container: "Everything \(app) keeps in its own private folder. Documents and settings may be inside."
            case .group: "Data \(app) shares with its own widgets and helpers. Messages or documents may be inside."
            case .caches: "Temporary files. \(app) makes them again when it needs them."
            case .settings: "Your preferences for \(app). Without them, it goes back to its defaults."
            case .web: "Cookies and website data \(app) stored. You may have to sign in again."
            case .windows: "Remembers which windows were open. Nothing important is lost."
            case .logs: "Notes \(app) writes about what it did. Only useful for finding problems."
            case .agents: "Starts a part of \(app) when you log in. Only useful while the app is installed."
            case .home: "Settings and data \(app) keeps in a hidden folder in your home folder."
            }
        }
        /// Small, always-together files make one entry; big folders are listed one by one.
        var isGrouped: Bool { [.settings, .web, .windows, .caches, .logs, .agents].contains(self) }
    }
    let kind: Kind, paths: [String]
}

/// Decides which folder belongs to which app. One folder never goes to two apps; doubtful ones go to none.
struct Claims {
    private let home: String
    /// Lowercased path -> app id.
    private var owner: [String: (id: String, kind: Piece.Kind, path: String)] = [:]
    var taken: Set<String> { Set(owner.keys) }

    static let areas: [(String, Piece.Kind)] = [
        ("Application Support", .support), ("Containers", .container), ("Group Containers", .group), ("Caches", .caches), ("Preferences", .settings),
        ("HTTPStorages", .web), ("WebKit", .web), ("Saved Application State", .windows), ("Logs", .logs), ("LaunchAgents", .agents),
    ]

    init(apps all: [BundleInfo], home: String) {
        self.home = home
        let apps = all.filter { !BundleID.isApple($0.id) && !BundleID.isShared($0.id) }
        // 1. Certain, listed by hand or stated by the app itself.
        for a in apps {
            if let k = KnownApps.entry(for: a.id) {
                for r in k.library { claim(r, a.id, Self.kind(ofRelative: r)) }
                for r in k.home { claim(r, a.id, .home) }
            }
            // VS Code and its relatives name their folders in their own product file.
            if let d = Disk.json(a.path + "/Contents/Resources/app/product.json") {
                for key in ["dataFolderName", "sharedDataFolderName"] { if let n = d[key] as? String, n.hasPrefix("."), n.count > 2, !n.contains("/") { claim(n, a.id, .home) } }
                if let n = d["nameShort"] as? String, !n.isEmpty, !n.contains("/") { claim("Library/Application Support/" + n, a.id, .support) }
            }
        }
        // 2. The bundle id, or something below it, goes to the closest app.
        var names: [String: Set<String>] = [:]
        for a in apps { for n in a.names { names[n, default: []].insert(a.id.lowercased()) } }
        for (area, kind) in Self.areas {
            for entry in Disk.list(home + "/Library/" + area) where !BundleID.isApple(entry) {
                let rel = "Library/" + area + "/" + entry, o = FolderOwner(folder: entry)
                let best = apps.filter { o.id.lowercased() == $0.id.lowercased() || o.id.hasPrefix($0.id + ".") }.max { $0.id.count < $1.id.count }
                if let best { claim(rel, best.id, kind); continue }
                // 3. Exactly the app's name, if only one app has that name.
                if [.support, .caches, .logs].contains(kind), let s = names[entry], s.count == 1, !KnownApps.neverByName.contains(entry.lowercased()) { claim(rel, s.first!, kind) }
            }
        }
    }

    private mutating func claim(_ rel: String, _ id: String, _ kind: Piece.Kind) {
        let p = home + "/" + rel
        guard owner[p.lowercased()] == nil, Disk.info(p) != nil, !Disk.isLink(p) else { return }
        owner[p.lowercased()] = (id.lowercased(), kind, p)
    }
    private static func kind(ofRelative r: String) -> Piece.Kind { areas.first { r.hasPrefix("Library/" + $0.0 + "/") }?.1 ?? .support }

    func pieces(of app: BundleInfo) -> [Piece] {
        let mine = owner.values.filter { $0.id == app.id.lowercased() }
        return Dictionary(grouping: mine, by: \.kind).sorted { $0.key.rawValue < $1.key.rawValue }.flatMap { kind, l in
            let paths = l.map(\.path).sorted()
            return kind.isGrouped ? [Piece(kind: kind, paths: paths)] : paths.map { Piece(kind: kind, paths: [$0]) }
        }
    }
}

/// Asks the safety policy up front, so the app never offers what would be refused later.
struct Gate {
    private let policy: SafetyPolicy
    init(home: String, applications: String) {
        let real = SafetyPolicy()
        policy = home == real.home && applications == "/Applications" ? real : SafetyPolicy(testHome: home, testApplications: applications)
    }
    func refusal(_ path: String) -> String? {
        do { try policy.check(SafePath(path), method: .trash); return nil }
        catch { return (error as? Refusal)?.description ?? (error as? SafePathError)?.description ?? "It can't be checked." }
    }
}

/// Folder sizes from the finished scan; only single small files are looked up on disk.
struct Sizes {
    static let unknownNote = "Size unknown until Full Disk Access is on."
    struct Value {
        var disk: Int64 = 0, back: Int64? = 0, newest: Int64 = 0
        var unknown: Bool { back == nil }
        mutating func add(_ o: Value) { disk += o.disk; back = back.flatMap { b in o.back.map { b + $0 } }; newest = max(newest, o.newest) }
    }
    let scan: ScanResult
    func of(_ path: String) -> Value {
        if let n = scan.node(atPath: path) {
            return Value(disk: n.totalAllocated, back: n.access != .ok || n.deniedCount > 0 ? nil : n.totalReclaimable, newest: n.newestModified)
        }
        guard let s = Disk.info(path) else { return Value() }
        // A folder the scan never saw: say so instead of showing zero.
        if s.st_mode & S_IFMT == S_IFDIR { return Value(disk: 0, back: nil, newest: Int64(s.st_mtimespec.tv_sec)) }
        if s.st_mode & S_IFMT == S_IFLNK { return Value() }
        let b = Int64(s.st_blocks) * 512
        return Value(disk: b, back: s.st_nlink > 1 ? 0 : b, newest: Int64(s.st_mtimespec.tv_sec))
    }
}
