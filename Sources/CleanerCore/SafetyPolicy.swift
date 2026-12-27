import Foundation

public enum Refusal: Error, Sendable, Codable, Hashable, CustomStringConvertible {
    case notAllowed(String)
    public var description: String { switch self { case .notAllowed(let s): s } }
}

/// Decides whether a path may be removed, and how. Everything not explicitly allowed is refused.
/// Rules suggest; this decides. It is consulted when the list is prepared AND again just before each removal.
public struct SafetyPolicy: Sendable {
    public let home: String
    let applications: String
    let isTest: Bool

    public init() {
        // From the password database, not $HOME, so the environment can't redirect us.
        home = String(cString: getpwuid(getuid()).pointee.pw_dir)
        applications = "/Applications"; isTest = false
    }
    /// For tests: a pretend home and Applications folder inside a throwaway directory (true, link-free paths).
    public init(testHome: String, testApplications: String) { home = testHome; applications = testApplications; isTest = true }

    // MARK: Lists

    /// Relative to home. The folder, everything in it, and every folder above it are off limits.
    static let protectedInHome = [
        "Library/Keychains", "Library/Mail", "Library/Messages", "Library/Mobile Documents", "Library/CloudStorage",
        "Library/Accounts", "Library/Safari", "Library/Calendars", "Library/Reminders", "Library/Photos", "Library/Cookies",
        "Library/IdentityServices", "Library/Biome", "Library/Metadata", "Library/Suggestions", "Library/Sharing",
        "Library/Application Support/zen", "Library/Application Support/Firefox", "Library/Application Support/AddressBook",
        "Library/Application Support/MobileSync", "Library/Application Support/CallHistoryDB", "Library/Application Support/CloudDocs",
        "Library/Application Support/FileProvider", "Library/Application Support/Knowledge", "Library/Application Support/Dock",
        "Library/Application Support/iCloud", "Library/Application Support/SyncServices", "Library/Application Support/App Store",
        "Library/Application Support/Mac Cleaner", "Library/Application Support/Anki2",
        ".Trash", ".ssh", ".gnupg", ".aws", ".kube", ".docker", ".config", ".claude", ".claude.json", ".codex", ".hermes", "Library/Caches/zen", "Library/Caches/Firefox", ".local/bin", ".gitconfig",
        ".zshrc", ".zprofile", ".zshenv", ".zsh_history", ".bash_profile", ".bashrc", ".profile", ".netrc", ".npmrc",
    ]

    /// The folders themselves can't be removed; things inside them may be.
    static let fixedInHome = [
        "Library", "Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", "Public", "Sites", "Applications", ".cache", ".local",
        ".local/share", ".vscode", ".vscode/extensions", ".cursor", ".cursor/extensions", ".antigravity-ide", ".antigravity-ide/extensions", ".lmstudio", ".lmstudio/models", ".ollama", ".ollama/models",
    ]

    /// Inside ~/Library only these areas are open at all, and only below their first level.
    static let openLibraryAreas = [
        "Application Support", "Caches", "Containers", "Group Containers", "Application Scripts", "Logs", "Preferences",
        "Saved Application State", "HTTPStorages", "WebKit", "LaunchAgents", "Developer",
    ]

    /// Permanent deletion is accepted only for paths matching one of these exactly (`*` never crosses a `/`).
    static let rebuildable = [
        "Library/Caches/*", "Library/Caches/Google/Chrome",
        "Library/Logs/*",
        "Library/Application Support/*/Cache", "Library/Application Support/*/Code Cache", "Library/Application Support/*/GPUCache",
        "Library/Application Support/*/DawnGraphiteCache", "Library/Application Support/*/DawnWebGPUCache",
        "Library/Application Support/*/CachedData", "Library/Application Support/*/CachedExtensionVSIXs",
        "Library/Application Support/*/Cache.noindex",
        "Library/Developer/Xcode/DerivedData/*", "Library/Developer/Xcode/iOS DeviceSupport/*", "Library/Developer/CoreSimulator/Caches",
        ".npm/_cacache", ".npm/_npx", ".npm/_logs", ".cache/uv", ".cache/pip", ".cache/puppeteer", ".cache/node-gyp", ".cache/yarn", ".cache/pnpm",
        ".cargo/registry/cache", ".gradle/caches", ".cocoapods/repos",
        ".vscode/extensions/*", ".cursor/extensions/*", ".antigravity-ide/extensions/*",
    ]

    /// Cache folders where some editors also keep Local History, the undo for your code. Never deleted whole.
    static let mixedCaches = ["Library/Caches/JetBrains", "Library/Caches/Google"]

    // MARK: Decision

    public func check(_ target: SafePath, method: RemovalMethod) throws {
        let p = target.path
        func no(_ why: String) -> Refusal { .notAllowed(why) }

        guard target.identity.isDirectory || target.identity.isRegularFile else { throw no("Links and special files are left alone.") }
        guard target.stat.st_flags & UInt32(SF_DATALESS) == 0 else { throw no("This is stored only in iCloud.") }
        guard target.stat.st_flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE | SF_RESTRICTED) == 0 else { throw no("This is locked.") }
        guard isTest || target.stat.st_uid == getuid() || Self.isInside(p, applications) else { throw no("This belongs to macOS or another user.") }

        // Must sit on the same volume as home: no external disks, mounted images or network shares.
        var homeStat = stat()
        guard lstat(home, &homeStat) == 0, homeStat.st_dev == target.stat.st_dev else { throw no("This is on another disk.") }

        let parts = p.split(separator: "/").map { $0.lowercased() }
        for part in parts where part.hasSuffix(".photoslibrary") || part.hasSuffix(".musiclibrary") || part.hasSuffix(".tvlibrary") || part.hasSuffix(".keychain-db") {
            throw no("Photo, music and password libraries are never touched.")
        }

        if Self.isInside(p, applications) {
            let rel = p.dropFirst(applications.count + 1).split(separator: "/")
            guard case .trash = method else { throw no("Apps only go to the Trash.") }
            guard rel.count <= 2, rel.last!.lowercased().hasSuffix(".app"), !rel.dropLast().contains(where: { $0.lowercased().hasSuffix(".app") }) else { throw no("Only whole apps can be removed from Applications.") }
            guard !["safari.app", "mac cleaner.app"].contains(rel.last!.lowercased()) else { throw no("This app is needed.") }
            return
        }

        guard Self.isInside(p, home) else { throw no("Outside your home folder and Applications.") }
        let rel = String(p.dropFirst(home.count + 1))

        for q in Self.protectedInHome where Self.same(rel, q) || Self.isInside(rel, q) || Self.isInside(q, rel) {
            throw no("Protected location.")
        }
        for q in Self.fixedInHome where Self.same(rel, q) || Self.isInside(q, rel) { throw no("Standard folder; only things inside it can be removed.") }

        let relParts = rel.split(separator: "/").map(String.init)
        if Self.same(relParts[0], "Library") {
            guard relParts.count >= 3, Self.openLibraryAreas.contains(where: { Self.same($0, relParts[1]) }) else { throw no("Protected part of your Library.") }
            // Apple's own data, including team-prefixed group containers.
            guard !relParts[2].lowercased().contains("com.apple.") else { throw no("Belongs to macOS.") }
        }

        switch method {
        case .trash: break
        case .deleteRebuildable:
            guard Self.rebuildable.contains(where: { fnmatch($0, rel, FNM_PATHNAME | FNM_CASEFOLD) == 0 }), !Self.mixedCaches.contains(where: { Self.same(rel, $0) }) else { throw no("Not on the list of things that rebuild themselves.") }
            if relParts.count == 3, Self.same(relParts[1], "extensions") { try checkExtensionUnused(relParts) }
        case .tool, .manual: throw no("Handled elsewhere.")
        }
    }

    /// An editor extension folder may go only if the editor's own lists are readable and none of them names it.
    /// Besides the main list, every editor profile keeps one that points into the same folder.
    private func checkExtensionUnused(_ rel: [String]) throws {
        guard !rel[2].hasPrefix("."), !rel[2].lowercased().hasSuffix(".json") else { throw Refusal.notAllowed("Editor bookkeeping file.") }
        let fm = FileManager.default
        func there(_ p: String) throws -> Bool {
            var st = stat()
            if stat(p, &st) == 0 { return true }
            if errno == ENOENT || errno == ENOTDIR { return false }
            throw Refusal.notAllowed("The editor's profiles can't be read, so it's unclear what is in use.")
        }
        var lists = [home + "/" + rel[0] + "/extensions/extensions.json"]
        for editor in ["Code", "Cursor", "Antigravity IDE", "Antigravity"] {
            let dir = home + "/Library/Application Support/" + editor + "/User/profiles"
            guard try there(dir) else { continue }
            guard let profiles = try? fm.contentsOfDirectory(atPath: dir) else { throw Refusal.notAllowed("The editor's profiles can't be read, so it's unclear what is in use.") }
            lists += try profiles.map { dir + "/" + $0 + "/extensions.json" }.filter { try there($0) }
        }
        for (i, path) in lists.enumerated() {
            guard let data = fm.contents(atPath: path), let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]], i > 0 || !list.isEmpty
            else { throw Refusal.notAllowed("The editor's extension list can't be read, so it's unclear what is in use.") }
            for e in list {
                let names = [e["relativeLocation"] as? String, ((e["location"] as? [String: Any])?["path"] as? String).map { ($0 as NSString).lastPathComponent }].compactMap { $0 }
                guard !names.isEmpty else { throw Refusal.notAllowed("The editor's extension list has an entry this app doesn't understand.") }
                if names.contains(where: { Self.same($0, rel[2]) }) { throw Refusal.notAllowed("The editor is using this version.") }
            }
        }
    }

    // Letter case and accent encoding don't distinguish files on this volume, so ignore them here too.
    static func fold(_ s: String) -> String { s.precomposedStringWithCanonicalMapping.lowercased() }
    static func same(_ a: String, _ b: String) -> Bool { fold(a) == fold(b) }
    static func isInside(_ path: String, _ folder: String) -> Bool { fold(path).utf8.starts(with: (fold(folder) + "/").utf8) }
}
