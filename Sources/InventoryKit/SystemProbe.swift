import AppKit
import CleanerCore
import Security

/// Everything the inventory asks macOS about. Replaced in tests.
struct SystemProbe: Sendable {
    /// Places where apps with this id are registered with macOS.
    var registered: @Sendable (String) -> [String]
    var running: @Sendable () -> (ids: Set<String>, paths: Set<String>)
    var lastUsed: @Sendable (String) -> Date?
    /// Developer team and shared-folder names from an app's signature.
    var signature: @Sendable (String) -> (team: String?, groups: [String])
    var systemLibrary: String
    var brew: String
    var toolFolders: [String]

    static let live = SystemProbe(
        registered: { NSWorkspace.shared.urlsForApplications(withBundleIdentifier: $0).map { $0.path(percentEncoded: false) } },
        running: {
            let r = NSWorkspace.shared.runningApplications
            return (Set(r.compactMap { $0.bundleIdentifier?.lowercased() }), Set(r.compactMap { $0.bundleURL?.path }))
        },
        lastUsed: { MDItemCreate(nil, $0 as CFString).flatMap { MDItemCopyAttribute($0, kMDItemLastUsedDate) as? Date } },
        signature: { path in
            var code: SecStaticCode?, info: CFDictionary?
            guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess, let code,
                  SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess, let d = info as? [String: Any] else { return (nil, []) }
            let ent = d[kSecCodeInfoEntitlementsDict as String] as? [String: Any]
            return (d[kSecCodeInfoTeamIdentifier as String] as? String, ent?["com.apple.security.application-groups"] as? [String] ?? [])
        },
        systemLibrary: "/Library", brew: "/opt/homebrew", toolFolders: ["/usr/local/bin", "/opt/homebrew/bin"])
}

/// Every sign that something is still installed. When in doubt it says yes: a missed leftover is harmless, a wrong one is not.
struct InstalledIndex {
    private var ids = Set<String>(), parents = Set<String>(), versionless = Set<String>(), tools = Set<String>(), casks = ""
    private(set) var groups = Set<String>(), teams = Set<String>()
    private let probe: SystemProbe

    init(apps: [BundleInfo], scan: ScanResult, home: String, applications: String, probe: SystemProbe) {
        self.probe = probe
        for a in apps { add(a.id) }
        for path in Self.bundles(in: scan, roots: [applications, home + "/Applications"]) { if let b = BundleInfo(path: path) { add(b.id) } }
        for a in apps where !a.id.lowercased().hasPrefix("com.apple.") {
            let s = probe.signature(a.path)
            if let t = s.team { teams.insert(t) }
            groups.formUnion(s.groups.map { $0.lowercased() })
        }
        for d in [home + "/Library/LaunchAgents", probe.systemLibrary + "/LaunchAgents", probe.systemLibrary + "/LaunchDaemons"] {
            for f in Disk.list(d) where f.hasSuffix(".plist") {
                add(Disk.stem(f)); if let l = Disk.plist(d + "/" + f)?["Label"] as? String { add(l) }
            }
        }
        for f in Disk.list(probe.systemLibrary + "/PrivilegedHelperTools") { add(f) }
        for d in Disk.list(probe.systemLibrary + "/SystemExtensions") {
            for e in Disk.list(probe.systemLibrary + "/SystemExtensions/" + d) where e.hasSuffix(".systemextension") { add(Disk.stem(e)) }
        }
        for id in probe.running().ids { add(id) }
        let caskroom = probe.brew + "/Caskroom"
        for n in Disk.list(probe.brew + "/Cellar") + Disk.list(caskroom) + (probe.toolFolders + [home + "/.local/bin", home + "/.cargo/bin"]).flatMap(Disk.list) { tools.insert(Self.plain(n)) }
        for c in Disk.list(caskroom) {
            // The cask's own description names the ids it installs.
            guard let e = FileManager.default.enumerator(atPath: caskroom + "/" + c + "/.metadata") else { continue }
            for case let f as String in e where f.hasSuffix(".json") || f.hasSuffix(".rb") {
                if let d = FileManager.default.contents(atPath: caskroom + "/" + c + "/.metadata/" + f) { casks += String(decoding: d, as: UTF8.self).lowercased() + "\n" }
            }
        }
    }

    private mutating func add(_ id: String) {
        let s = id.lowercased(), p = BundleID.parts(s)
        guard p.count >= 2 else { return }
        ids.insert(s); versionless.insert(Self.withoutVersion(s))
        for n in 2..<max(p.count, 3) where n < p.count { parents.insert(p[..<n].joined(separator: ".")) }
    }
    private static func plain(_ s: String) -> String { String(s.lowercased().filter { $0.isLetter || $0.isNumber }) }
    private static func withoutVersion(_ s: String) -> String { String(s.reversed().drop { $0.isNumber || $0 == "." }.reversed()) }

    func isInstalled(_ id: String) -> Bool {
        let s = id.lowercased(), p = BundleID.parts(s).map(String.init)
        if ids.contains(s) || parents.contains(s) || versionless.contains(Self.withoutVersion(s)) { return true }
        if p.count > 2 { for n in 2..<p.count where ids.contains(p[..<n].joined(separator: ".")) { return true } }
        // Formula, cask or command with the same name as the maker or the product.
        if p.dropFirst().contains(where: { let n = Self.plain($0); return n.count >= 3 && tools.contains(n) }) { return true }
        if p.count >= 2 {
            let maker = p[..<2].joined(separator: "."), product = p.prefix(3).joined(separator: ".")
            if casks.contains(product) || (!["com.google", "com.microsoft", "com.github", "com.electron"].contains(maker) && casks.contains("\"" + maker + ".")) { return true }
        }
        // Registered with macOS under the exact spelling, or as part of a larger app.
        let exact = BundleID.parts(id)
        for n in stride(from: exact.count, through: min(3, exact.count), by: -1) {
            if probe.registered(exact[..<n].joined(separator: ".")).contains(where: { !$0.contains("/.Trash/") && access($0, F_OK) == 0 }) { return true }
        }
        return false
    }

    /// Apps, extensions and helpers anywhere on the disk, from the scan. Copies in caches, temp folders, simulators and the Trash don't count.
    private static func bundles(in scan: ScanResult, roots: [String]) -> [String] {
        let kinds: Set<String> = ["app", "appex", "xpc", "systemextension", "prefPane", "saver", "plugin"]
        let skip: Set<String> = ["CoreSimulator", "Xcode.app", ".Trash", "Caches", "Containers", "Group Containers", "node_modules", ".git", ".cache"]
        var out = Set<String>()
        func ext(_ n: String) -> String { n.lastIndex(of: ".").map { String(n[n.index(after: $0)...]) } ?? "" }
        var stack: [(DirNode, String)] = scan.root.children.map { ($0, "/" + $0.name) }
        while let (n, rel) = stack.popLast() {
            if skip.contains(n.name) || rel == "/private/var/folders" || rel == "/private/tmp" { continue }
            if kinds.contains(ext(n.name)) { out.insert(scan.path(of: n)) }
            for c in n.children { stack.append((c, rel + "/" + c.name)) }
        }
        // If the scan didn't cover the app folders, look for ourselves.
        for r in roots where scan.node(atPath: r) == nil {
            guard let e = FileManager.default.enumerator(atPath: r) else { continue }
            for case let f as String in e {
                if e.level > 7 || f.hasSuffix("Xcode.app") { e.skipDescendants() }
                if kinds.contains(ext(f)) { out.insert(r + "/" + f) }
            }
        }
        return out.sorted()
    }
}
