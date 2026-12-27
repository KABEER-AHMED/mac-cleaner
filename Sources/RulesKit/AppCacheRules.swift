import CleanerCore
import Foundation

/// ~/Library/Caches, web caches in Application Support, and sandboxed apps' caches.
extension CleanupRules {
    struct KnownCache {
        let folder: String, title: String, text: String
        var apps: [AppRef] = [], developer = false, tier = SafetyTier.safe
    }

    private static func web(_ app: String) -> String { "Pages, pictures and scripts \(app) saved to load faster. It fetches them again as you use it. You stay signed in." }
    private static func update(_ app: String) -> String { "An update \(app) already downloaded, or what is left of one. If it is still needed, \(app) downloads it again. After quitting \(app), give it a minute in case it is installing." }
    private static func packages(_ tool: String) -> String { "Packages \(tool) keeps so it doesn't have to download them twice. The next install fetches what it needs and takes a little longer." }

    static let knownCaches: [KnownCache] = [
        .init(folder: "Codex", title: "ChatGPT cache", text: web("ChatGPT"), apps: [Known.codex]),
        .init(folder: "com.westbridge.stremio5-mac", title: "Stremio cache", text: web("Stremio"), apps: [Known.stremio]),
        .init(folder: "Mozilla", title: "Firefox or Zen update download", text: update("the browser"), apps: [Known.zen, Known.firefox]),
        .init(folder: "com.google.antigravity-ide.ShipIt", title: "Antigravity update download", text: update("Antigravity"), apps: [Known.antigravity]),
        .init(folder: "notion.id.ShipIt", title: "Notion update download", text: update("Notion"), apps: [Known.notion]),
        .init(folder: "notion-updater", title: "Notion update installer", text: update("Notion"), apps: [Known.notion]),
        .init(folder: "ollama", title: "Ollama update download", text: update("Ollama") + " Your models are not here.", apps: [Known.ollama]),
        .init(folder: "com.codeweavers.CrossOver", title: "CrossOver downloads", text: "Fonts and Windows parts CrossOver downloaded while setting up apps. Your Windows apps keep working. They download again if you install another app that needs them.", apps: [Known.crossOver]),
        .init(folder: "com.spotify.client", title: "Spotify cache", text: "Songs Spotify saved while playing. Songs you downloaded for offline listening may be in here too, and would need downloading again.", apps: [.init(bundleID: "com.spotify.client", name: "Spotify")], tier: .review),

        .init(folder: "CocoaPods", title: "CocoaPods downloads", text: packages("CocoaPods"), developer: true),
        .init(folder: "pip", title: "pip downloads", text: packages("pip"), developer: true),
        .init(folder: "go-build", title: "Go build cache", text: "Half-finished build results Go reuses. The next build recreates them.", developer: true),
        .init(folder: "Yarn", title: "Yarn downloads", text: packages("Yarn"), developer: true),
        .init(folder: "pnpm", title: "pnpm downloads", text: packages("pnpm"), developer: true),
        .init(folder: "bun", title: "Bun cache", text: packages("Bun"), developer: true),
        .init(folder: "ms-playwright", title: "Playwright test browsers", text: "Browsers Playwright uses for automated tests. To test again, run “npx playwright install” to download them.", developer: true, tier: .review),
        .init(folder: "electron", title: "Electron downloads", text: "Copies of Electron kept for building desktop apps. They download again when a project needs them.", developer: true),
        .init(folder: "electron-builder", title: "Electron Builder downloads", text: "Tools kept for packaging desktop apps. They download again when needed.", developer: true),
        .init(folder: "node-gyp", title: "Node build files", text: "Node.js files used to build native add-ons. They download again when needed.", developer: true),
        .init(folder: "ReactNative", title: "React Native downloads", text: "Ready-made parts for React Native builds. They download again on the next iOS build.", developer: true),
        .init(folder: "dotslash", title: "DotSlash tools", text: "Developer tools, such as React Native DevTools, that were downloaded on first use. They download again when you next open them.", developer: true),
        .init(folder: "typescript", title: "TypeScript cache", text: "Type definitions editors downloaded. They download again when needed.", developer: true),
    ]

    /// Apple's own caches without "com.apple." in the name. macOS looks after these.
    private static let appleCaches: Set<String> = ["geoservices", "gamestorekit", "animoji", "sharedimagecache", "cloudkit", "familycircle", "passkit", "askpermission", "temporaryitems", "networkserviceproxy", "familycircled", "metadata"]
    /// Handled by a rule of their own, or not ours to touch.
    private static let otherCaches: Set<String> = ["zen", "firefox", "homebrew", "jetbrains", "google", "mac cleaner"]
    /// Signs that a "cache" holds more than a cache.
    private static let precious = ["localhistory", "local storage", "indexeddb", "cookies", "login data", "databases", "downloads", "offline", "saves", "savegames", "savedata", "backups", "documents", "profiles", "projects", "drafts", "recordings"]

    static func holdsPreciousData(_ n: DirNode, depth: Int = 3) -> Bool {
        n.children.contains { c in precious.contains(c.name.lowercased()) || (depth > 1 && holdsPreciousData(c, depth: depth - 1)) }
    }

    func appCaches(_ c: RuleContext) -> [CleanupItem] {
        guard let caches = c.node("Library/Caches") else { return [] }
        let known = Dictionary(uniqueKeysWithValues: Self.knownCaches.map { ($0.folder.lowercased(), $0) })
        var out: [CleanupItem?] = []
        for n in caches.children {
            let key = n.name.lowercased()
            if key.contains("com.apple.") || Self.appleCaches.contains(key) || Self.otherCaches.contains(key) || key.hasPrefix(".") { continue }
            if let k = known[key] {
                out.append(c.item(n, k.developer ? .developerCaches : .appCaches, k.title, c.gone(k.apps).map { Self.leftBehind($0) } ?? k.text, tier: k.tier, method: k.tier == .safe ? .deleteRebuildable : .trash, apps: k.apps))
                continue
            }
            // Not one we have looked into, so it is the user's call and goes to the Trash.
            var base = n.name
            for s in [".ShipIt", "-updater"] where base.hasSuffix(s) { base.removeLast(s.count) }
            let isID = base.range(of: #"^[A-Za-z0-9-]+(\.[A-Za-z0-9_-]+){1,}$"#, options: .regularExpression) != nil
            let app = c.apps[base] ?? (isID ? AppRef(bundleID: base, name: Self.guessName(base)) : nil), name = app?.name ?? base
            let warning = Self.holdsPreciousData(n) ? " It holds more than temporary files, so look inside first." : ""
            let text = base != n.name ? Self.update(name) : "Temporary files kept by \(name). Most apps rebuild these, but this one hasn't been checked, so it goes to the Trash and you can put it back."
            out.append(c.item(n, .appCaches, base != n.name ? "\(name) update download" : "\(name) cache", text + warning, tier: .review, method: .trash, apps: app.map { [$0] } ?? []))
        }

        // Only Chrome's part of the Google folder: Android Studio keeps Local History (undo for your code) next to it.
        out.append(c.item(c.node("Library/Caches/Google/Chrome"), .appCaches, "Chrome cache", c.gone([Known.chrome]).map { Self.leftBehind($0) } ?? Self.web("Chrome"), tier: .safe, method: .deleteRebuildable, apps: [Known.chrome]))

        // JetBrains keeps Local History (undo for your code) in "LocalHistory" and "caches", so only these two are offered.
        for product in c.node("Library/Caches/JetBrains")?.children ?? [] {
            let parts = ["index", "full-line"].compactMap { product.child(named: $0) }
            out.append(c.item(parts, .developerCaches, "\(Self.spaced(product.name)) search index", c.gone(Self.jetBrainsApp(product.name)).map { Self.leftBehind($0) } ?? "Lets the editor search and complete code quickly. It is rebuilt the next time you open a project, which can take a few minutes. Local History is kept.",
                              tier: .review, method: .trash, apps: Self.jetBrainsApp(product.name)))
        }
        return out.compactMap { $0 }
    }

    static func leftBehind(_ app: String) -> String { "Temporary files left behind by \(app), which is no longer installed. The Apps screen lists everything it left." }
    /// "com.vendor.some-app" -> "Some app"
    static func guessName(_ id: String) -> String {
        let last = id.split(separator: ".").last.map(String.init) ?? id
        let s = last.replacing("-", with: " ").replacing("_", with: " ")
        return s.prefix(1).uppercased() + s.dropFirst()
    }
    /// "PyCharm2026.2" -> "PyCharm 2026.2"
    static func spaced(_ s: String) -> String { s.replacing(/([a-zA-Z])(\d)/) { "\($0.1) \($0.2)" } }
    private static func jetBrainsApp(_ folder: String) -> [AppRef] {
        let all = [("PyCharm", ["com.jetbrains.pycharm", "com.jetbrains.pycharm.ce"]), ("IntelliJIdea", ["com.jetbrains.intellij"]), ("IdeaIC", ["com.jetbrains.intellij.ce"]), ("WebStorm", ["com.jetbrains.WebStorm"]),
                   ("CLion", ["com.jetbrains.CLion"]), ("GoLand", ["com.jetbrains.goland"]), ("DataGrip", ["com.jetbrains.datagrip"]), ("Rider", ["com.jetbrains.rider"]), ("RustRover", ["com.jetbrains.rustrover"]), ("PhpStorm", ["com.jetbrains.PhpStorm"]), ("AndroidStudio", ["com.google.android.studio"])]
        return all.first { folder.hasPrefix($0.0) }.map { p in p.1.map { AppRef(bundleID: $0, name: p.0) } } ?? []
    }

    // MARK: Application Support

    private static let webCacheFolders = ["Cache", "Code Cache", "GPUCache", "DawnGraphiteCache", "DawnWebGPUCache", "CachedData", "Cache.noindex"]
    private static let supportApps: [String: AppRef] = ["code": Known.code, "cursor": Known.cursor, "antigravity ide": Known.antigravity, "claude": Known.claude, "codex": Known.codex, "notion": Known.notion, "lm studio": Known.lmStudio]

    func supportCaches(_ c: RuleContext) -> [CleanupItem] {
        guard let support = c.node("Library/Application Support") else { return [] }
        var out: [CleanupItem?] = []
        for n in support.children {
            let key = n.name.lowercased()
            if key.contains("com.apple.") || ["zen", "firefox", "mac cleaner", "anki2"].contains(key) { continue }
            // Only apps built on a browser engine have caches with these names that are known to be disposable.
            guard ["Local Storage", "Session Storage", "blob_storage", "Code Cache", "GPUCache"].contains(where: { n.child(named: $0) != nil }) else { continue }
            let app = Self.supportApps[key] ?? c.apps[n.name], name = app?.name ?? n.name
            func big(_ d: DirNode?) -> DirNode? { d.flatMap { $0.totalAllocated >= 1_000_000 ? $0 : nil } }

            out.append(c.item(Self.webCacheFolders.compactMap { big(n.child(named: $0)) }, id: "webcache:" + c.path(n), .appCaches, "\(name) web cache", Self.web(name),
                              tier: app == nil ? .review : .safe, method: app == nil ? .trash : .deleteRebuildable, apps: app.map { [$0] } ?? []))
            // The same caches one level deeper. Not on the permanent-delete list, so these go to the Trash.
            let partitions = n.child(named: "Partitions")?.children ?? []
            out.append(c.item(partitions.flatMap { p in Self.webCacheFolders.compactMap { big(p.child(named: $0)) } }, id: "partitions:" + c.path(n), .appCaches, "\(name) page cache", Self.web(name),
                              tier: app == nil ? .review : .safe, method: .trash, apps: app.map { [$0] } ?? []))
            out.append(c.item(([n] + partitions).compactMap { big($0.at("Service Worker/CacheStorage")) }, id: "offline:" + c.path(n), .appCaches, "\(name) offline copy",
                              "The parts of \(name) stored so it opens quickly or without internet. It downloads them again the next time you are online. Be online before you open it.", tier: .review, method: .trash, apps: app.map { [$0] } ?? []))
        }

        out.append(c.item(c.node("Library/Application Support/stremio-server/stremio-cache"), .appCaches, "Stremio video cache", "Parts of films and shows you streamed. If you go back to one, it loads from the internet again.", tier: .review, method: .trash, apps: [Known.stremio]))
        out.append(c.item(c.node("Library/Application Support/Google/GoogleUpdater/crx_cache"), .appCaches, "Chrome update leftovers", "Installers Google's updater kept from earlier Chrome updates. Chrome keeps working, and the next update may be a slightly bigger download.", tier: .safe, method: .trash, apps: [Known.chrome]))
        out.append(c.item(c.node("Library/Application Support/Telegram Desktop/tupdates"), .appCaches, "Telegram update download", Self.update("Telegram") + " Your chats are not here.", tier: .safe, method: .trash, apps: [Known.telegram]))
        if let warp = c.node("Library/Application Support/dev.warp.Warp-Stable") {
            out.append(c.item(warp, files: warp.files.filter { $0.name == "old" }, .appCaches, "Old copy of Warp", "The previous version of Warp, left behind after it updated itself. The Warp you use is in Applications.",
                              tier: .review, method: .trash, apps: [.init(bundleID: "dev.warp.Warp-Stable", name: "Warp")]))
        }
        out.append(c.info(c.node("Library/Application Support/Claude/vm_bundles"), .appCaches, "Claude's virtual machine", "A small Linux computer Claude uses to run code safely. It may hold work from your sessions, so Mac Cleaner leaves it alone.", how: "Only Claude should manage this. If you stop using Claude, you can remove it together with its data on the Apps screen."))
        out.append(c.info(c.node("Library/Application Support/Claude/scratch-workspaces"), .appCaches, "Claude's work folders", "Files from past Claude sessions. Some may be work you haven't copied elsewhere.", how: "Open the folder in Finder, copy out anything you want, then delete old sessions yourself."))
        return out.compactMap { $0 }
    }

    // MARK: Sandboxed apps

    func containerCaches(_ c: RuleContext) -> [CleanupItem] {
        func scan(_ parent: String, _ inner: String) -> [CleanupItem?] {
            (c.node(parent)?.children ?? []).map { n in
                guard !n.name.lowercased().contains("com.apple."), let cache = n.at(inner) else { return nil }
                var id = n.name // Group folders look like "TEAMID.com.vendor.app" or "group.com.vendor.app".
                if let r = id.range(of: #"^([A-Z0-9]{10}|group)\."#, options: .regularExpression) { id.removeSubrange(r) }
                let app = c.apps[id] ?? AppRef(bundleID: id, name: Self.guessName(id))
                let warning = Self.holdsPreciousData(cache) ? " It holds more than temporary files, so look inside first." : ""
                return c.item(cache, .appCaches, "\(app.name) cache", "Temporary files kept by \(app.name). The app should rebuild them. It hasn't been checked, so it goes to the Trash and you can put it back." + warning, tier: .review, method: .trash, apps: [app])
            }
        }
        return (scan("Library/Containers", "Data/Library/Caches") + scan("Library/Group Containers", "Library/Caches")).compactMap { $0 }
    }
}

extension RuleContext {
    /// The app's name when none of the apps this belongs to is installed.
    func gone(_ refs: [AppRef]) -> String? { refs.isEmpty || refs.contains { apps[$0.bundleID] != nil } ? nil : refs[0].name }
    /// Single files that belong to one decision.
    func item(_ folder: DirNode, files: [FileEntry], id: String? = nil, _ category: ItemCategory, _ title: String, _ explanation: String, tier: SafetyTier, method: RemovalMethod, apps: [AppRef] = [], lastUsed: Date? = nil) -> CleanupItem? {
        let size = files.reduce(0) { $0 + $1.allocated }
        guard size >= CleanupRules.minimum else { return nil }
        let paths = files.map { path(folder) + "/" + $0.name }
        return CleanupItem(id: id ?? paths[0], category: category, title: title, explanation: explanation, paths: paths, sizeOnDisk: size,
                           reclaimable: tier == .info ? nil : files.reduce(0) { $0 + $1.reclaimable }, tier: tier, method: method, lastUsed: lastUsed, blockingApps: apps)
    }
}
