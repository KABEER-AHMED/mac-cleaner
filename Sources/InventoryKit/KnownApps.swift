/// Folders whose names don't reveal the owner. Only entries that are certain belong here.
struct KnownApp: Sendable {
    /// First is the main app id; any of these counts as "installed".
    let ids: [String]
    /// Relative to home.
    var library: [String] = []
    /// Folders right in the home folder. Command-line tools may use them too, so they are never treated as left behind.
    var home: [String] = []
}

enum KnownApps {
    private static let support = "Library/Application Support/", caches = "Library/Caches/", logs = "Library/Logs/", groups = "Library/Group Containers/"

    static let all: [KnownApp] = [
        .init(ids: ["com.google.Chrome"], library: [support + "Google/Chrome", caches + "Google/Chrome"]),
        .init(ids: ["com.docker.docker", "com.electron.dockerdesktop"], library: [support + "Docker Desktop", caches + "Docker Desktop", logs + "Docker Desktop", groups + "group.com.docker", "Library/Preferences/com.electron.dockerdesktop.plist"], home: [".docker"]),
        .init(ids: ["ai.elementlabs.lmstudio"], library: [support + "LM Studio", logs + "LM Studio"], home: [".lmstudio"]),
        .init(ids: ["com.electron.ollama"], library: [support + "Ollama", caches + "ollama"], home: [".ollama"]),
        .init(ids: ["com.anthropic.claudefordesktop"], library: [support + "Claude", logs + "Claude"]),
        .init(ids: ["com.openai.codex"], library: [support + "Codex", caches + "Codex"]),
        .init(ids: ["com.tdesktop.Telegram"], library: [support + "Telegram Desktop"]),
        .init(ids: ["com.obsproject.obs-studio"], library: [support + "obs-studio"]),
        .init(ids: ["net.ankiweb.anki"], library: [support + "Anki2", caches + "Anki"]),
        .init(ids: ["com.westbridge.stremio5-mac"], library: [support + "stremio-server"]),
        .init(ids: ["app.zen-browser.zen"], library: [support + "zen", caches + "zen"]),
        .init(ids: ["net.kovidgoyal.calibre"], library: [caches + "calibre", "Library/Preferences/calibre"]),
        .init(ids: ["com.canonical.multipassGui"], library: [support + "multipass-client-certificate"]),
        .init(ids: ["com.sikarugir.Sikarugir-Creator"], library: [support + "Sikarugir"]),
        .init(ids: ["com.nousresearch.hermes.setup", "com.nousresearch.hermes"], library: [support + "Hermes", "Library/Preferences/com.nousresearch.hermes.plist"], home: [".hermes"]),
        .init(ids: ["dev.warp.Warp-Stable"], library: [groups + "2BBY89MBSN.dev.warp"], home: [".warp"]),
        .init(ids: ["com.netacad.PacketTracer9.0.1"], home: [".packettracer"]),
        .init(ids: ["com.codeweavers.CrossOver"], library: [support + "CrossOver", logs + "CrossOver"]),
        .init(ids: ["eu.exelban.Stats"], library: [support + "Stats"]),
        .init(ids: ["pro.betterdisplay.BetterDisplay"], library: [support + "BetterDisplay"]),
        .init(ids: ["com.spotify.client"], library: [support + "Spotify"]),
        .init(ids: ["com.hnc.Discord"], library: [support + "discord"]),
        .init(ids: ["com.tinyspeck.slackmacgap"], library: [support + "Slack"]),
        .init(ids: ["us.zoom.xos"], library: [support + "zoom.us", logs + "zoom.us"]),
        .init(ids: ["com.valvesoftware.steam"], library: [support + "Steam"]),
        .init(ids: ["com.brave.Browser"], library: [support + "BraveSoftware/Brave-Browser", caches + "BraveSoftware/Brave-Browser"]),
        .init(ids: ["com.microsoft.edgemac"], library: [support + "Microsoft Edge", caches + "Microsoft Edge"]),
    ]

    static func entry(for id: String) -> KnownApp? { all.first { $0.ids[0].lowercased() == id.lowercased() } }

    /// Folder names that are shared, or belong to macOS, whatever apps are installed.
    static let neverByName: Set<String> = [
        "google", "microsoft", "jetbrains", "openai", "adobe", "apple", "mozilla", "code", "electron", "steam support center",
        "music", "photos", "dock", "xcode", "logs", "knowledge", "facetime", "crashreporter", "homebrew", "games", "data", "idle", "python", "linguist", "maintenancetool", "safari",
    ]

    /// JetBrains keeps every product under one folder, as "PyCharm2026.2".
    static let jetBrains: [(folder: String, id: String, name: String)] = [
        ("PyCharmCE", "com.jetbrains.pycharm", "PyCharm"), ("PyCharm", "com.jetbrains.pycharm", "PyCharm"), ("IntelliJIdea", "com.jetbrains.intellij", "IntelliJ IDEA"),
        ("IdeaIC", "com.jetbrains.intellij", "IntelliJ IDEA"), ("WebStorm", "com.jetbrains.webstorm", "WebStorm"), ("PhpStorm", "com.jetbrains.phpstorm", "PhpStorm"),
        ("GoLand", "com.jetbrains.goland", "GoLand"), ("CLion", "com.jetbrains.clion", "CLion"), ("Rider", "com.jetbrains.rider", "Rider"),
        ("RubyMine", "com.jetbrains.rubymine", "RubyMine"), ("DataGrip", "com.jetbrains.datagrip", "DataGrip"), ("RustRover", "com.jetbrains.rustrover", "RustRover"),
    ]
    static func jetBrainsProduct(_ folder: String) -> (id: String, name: String)? {
        jetBrains.first { p in folder.hasPrefix(p.folder) && folder.dropFirst(p.folder.count).wholeMatch(of: /20\d\d\.\d+/) != nil }.map { ($0.id, $0.name) }
    }

    /// Lowercased id prefix -> name people know.
    static let names: [String: String] = [
        "jp.co.capcom.re2": "Resident Evil 2", "com.macpaw.cleanmymac": "CleanMyMac", "com.microsoft.word": "Microsoft Word", "com.microsoft.excel": "Microsoft Excel",
        "com.microsoft.powerpoint": "Microsoft PowerPoint", "com.microsoft.outlook": "Microsoft Outlook", "com.microsoft.onenote.mac": "Microsoft OneNote",
        "de.brightintosh.app": "BrightIntosh", "com.codeweavers.crossover": "CrossOver", "pro.betterdisplay.betterdisplay": "BetterDisplay",
        "eu.exelban.stats": "Stats", "com.spotify.client": "Spotify", "com.hnc.discord": "Discord", "com.tinyspeck.slackmacgap": "Slack", "us.zoom.xos": "Zoom",
        "com.valvesoftware.steam": "Steam", "com.brave.browser": "Brave", "com.microsoft.edgemac": "Microsoft Edge", "com.google.chrome": "Google Chrome",
    ]

    static func name(for id: String) -> String? { let s = id.lowercased(); return names.first { s.hasPrefix($0.key) }?.value }

    /// Extra warning for what may be lost, by lowercased id prefix.
    static func warning(for id: String) -> String {
        let s = id.lowercased()
        if s.hasPrefix("jp.co.capcom.") { return "It's a game, so your saved games may be inside." }
        if s.hasPrefix("com.codeweavers.crossover") { return "Windows apps and games you installed with it, and their saved games, may be inside." }
        if s.hasPrefix("com.microsoft.word") || s.hasPrefix("com.microsoft.excel") || s.hasPrefix("com.microsoft.powerpoint") { return "Unsaved or recovered documents may be inside." }
        return "Settings, or files you made with it, may be inside."
    }
}
