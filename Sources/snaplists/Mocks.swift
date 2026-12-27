import CleanerCore
import Foundation
import UICore

func gb(_ d: Double) -> Int64 { Int64(d * 1e9) }
func day(_ ago: Double) -> Date { Date().addingTimeInterval(-ago * 86400) }

/// Finder is always running, which makes it a dependable stand-in for "an app that is open".
let openApp = AppRef(bundleID: "com.apple.finder", name: "LM Studio")

func item(_ id: String, _ c: ItemCategory, _ t: String, _ e: String, _ size: Double, _ tier: SafetyTier, _ m: RemovalMethod, back: Double?? = .none, paths: [String]? = nil, used: Double? = 30, blocking: [AppRef] = [], survivor: String? = nil) -> CleanupItem {
    let gain: Int64? = switch back { case .none: gb(size); case .some(let v): v.map(gb) }
    return CleanupItem(id: id, category: c, title: t, explanation: e, paths: paths ?? ["/Users/me/Library/" + id], sizeOnDisk: gb(size), reclaimable: gain,
                tier: tier, method: m, lastUsed: used.map(day), blockingApps: blocking, survivor: survivor)
}

/// Awkward but realistic data on top of MockEngine: long names, zero sizes, clones, unknown sizes, many paths.
struct EdgeEngine: CleanerEngine {
    enum Mode { case normal, empty, hangAfterScan, hangScan, failScan, hangRemoval, many }
    var mode = Mode.normal
    let base = MockEngine()
    func hang() async { try? await Task.sleep(for: .seconds(3600)) }

    func hasFullDiskAccess() async -> Bool { mode == .many }
    func volumeFacts() async throws -> VolumeFacts { try await base.volumeFacts() }
    func scan(progress: @escaping @Sendable (ScanProgress) -> Void) async throws -> ScanResult {
        if mode == .hangScan { progress(.init(files: 812_345, directories: 90_000, bytes: gb(143.2), currentPath: "/Users/me/Library")); await hang() }
        if mode == .failScan { throw NSError(domain: "x", code: 1, userInfo: [NSLocalizedDescriptionKey: "The disk could not be read."]) }
        return try await base.scan(progress: progress)
    }
    static let longPath = "/Users/me/Library/Application Support/Code/CachedExtensionVSIXs/a-very-long-folder-name-that-goes-on-and-on/and-another-one-inside-it/2026-11-30T10-22-31.417Z/node_modules/.pnpm/something@1.2.3_react@19.0.0/build"
    static let sample: [CleanupItem] = [
        item("ext", .editors, "Old Python extension copies (13)", "VS Code keeps earlier versions after updating. The current one stays.", 4, .safe, .deleteRebuildable, paths: (1...13).map { "/Users/me/.vscode/extensions/ms-python.python-26.\($0).1-darwin-arm64" }),
        item("vsix", .editors, "VS Code extension downloads", "Installer files left from past updates.", 3, .safe, .deleteRebuildable, paths: [longPath]),
        item("chrome", .appCaches, "Google Chrome temporary copies", "Chrome keeps extra copies of itself. They share their data with the real app, so little comes back.", 20, .safe, .deleteRebuildable, back: .some(0.05)),
        item("jb", .appCaches, "Editor cache", "Rebuilt the next time it opens.", 0.87, .safe, .deleteRebuildable),
        item("npm", .developerCaches, "npm download cache", "Packages are downloaded again when needed.", 5, .safe, .deleteRebuildable, used: nil),
        item("conda", .developerCaches, "Anaconda package cache", "conda downloads packages again when it needs them.", 6, .review, .tool(.condaClean), back: .some(nil)),
        item("logs", .logs, "App logs", "Old notes apps write for troubleshooting.", 0, .safe, .deleteRebuildable, used: nil),
        item("sim", .simulators, "Older iOS simulator", "Xcode can download it again.", 7, .review, .tool(.deleteSimulatorRuntime(uuid: "00000000-0000-0000-0000-000000000000")), paths: []),
        item("docker", .docker, "Unused Docker images", "Images no container uses. Volumes are not touched.", 12, .review, .tool(.dockerPruneUnusedImages), back: .some(nil), paths: ["/Users/me/Library/Containers/com.docker.docker/Data"]),
        item("qwen", .aiModels, "Example-30B (4-bit)", "LM Studio model. Download it again to use it.", 20, .review, .trash, paths: ["/Users/me/.lmstudio/models/mlx-community/Example-30B-4bit"], used: 12, blocking: [openApp]),
        item("orn", .aiModels, "Example-12B-Instruct-MLX-bf16-long-context-extra-long-name-edition", "LM Studio model. Download it again to use it.", 12, .review, .trash, paths: ["/Users/me/.lmstudio/models/x/Example-12B"], used: 95),
        item("orn8", .aiModels, "Example-7B (MLX 8-bit)", "LM Studio model. Download it again to use it.", 4, .review, .trash, paths: ["/Users/me/.lmstudio/models/x/Example-7B"], used: 210),
        item("oll", .aiModels, "example-13b", "Ollama model.", 8, .review, .tool(.ollamaRemove(model: "example:13b")), paths: [], used: nil),
        item("hf", .aiModels, "whisper-large-v3", "Speech model from Hugging Face.", 3.1, .review, .trash, paths: ["/Users/me/.cache/huggingface/hub/models--openai--whisper-large-v3"], used: 400),
        item("nm", .projects, "my-website · node_modules", "Run npm install to bring it back.", 0.58, .review, .trash, paths: ["/Users/me/Projects/my-website/node_modules"]),
        item("zen", .browserData, "example.com in Firefox", "Pages Firefox keeps for offline use.", 2, .info, .manual("Firefox → Settings → Privacy & Security → Manage Data"), paths: ["/Users/me/Library/Application Support/zen/Profiles/x/storage/default/https+++www.youtube.com"]),
        item("upd", .systemData, "macOS update leftovers", "Owned by macOS.", 4, .info, .manual("macOS clears this by itself."), used: nil),
    ]
    func cleanupItems(_ scan: ScanResult) async -> [CleanupItem] {
        if mode == .hangAfterScan { await hang() }
        return switch mode {
        case .empty: []
        case .many: Self.sample + (0..<2000).map { i in
            let c: ItemCategory = [.projects, .developerCaches, .appCaches, .editors][i % 4], safe = i % 3 == 0
            return item("m\(i)", c, "Project number \(i) · node_modules", "Run npm install to bring it back.", Double(i % 97) / 40, safe ? .safe : .review, safe ? .deleteRebuildable : .trash, used: Double(i % 500))
        }
        default: Self.sample
        }
    }
    func appInventory(_ scan: ScanResult) async -> AppInventory {
        if mode == .hangAfterScan { await hang() }
        if mode == .empty { return AppInventory(apps: [], orphans: []) }
        func app(_ n: String, _ id: String, _ path: String, _ s: Double, _ used: Double?, store: Bool = false, _ data: [CleanupItem]) -> InstalledApp {
            InstalledApp(name: n, bundleID: id, version: "4.2.1", path: path, bundleSize: gb(s), data: data, bundleItem: item(path, .apps, n, "The app itself.", s, .review, .trash, paths: [path], used: used), lastUsed: used.map(day), fromAppStore: store, isRunning: false)
        }
        func piece(_ id: String, _ t: String, _ e: String, _ s: Double) -> CleanupItem { item(id, .apps, t, e, s, .review, .trash, used: nil) }
        return AppInventory(apps: [
            app("Docker", "com.docker.docker.mock", "/Applications/Docker.app", 3, 1, [piece("Containers/com.docker.docker", "App container", "Images, containers and volumes. Everything you made in Docker is in here.", 22.7), piece("Application Support/Docker", "Support files", "Settings and files this app keeps.", 0.2), piece("Caches/com.docker.docker", "Cache", "Rebuilt when the app opens.", 0.03), piece("Preferences/com.docker.docker.plist", "Preferences", "Your settings for this app.", 0.000004)]),
            app("Xcode", "com.apple.finder", "/Applications/Xcode.app", 10, 0, store: true, [piece("Developer/Xcode", "Developer files", "Build results and device files.", 6)]),
            app("Cursor", "x.cursor", "/Applications/Cursor.app", 1, 40, [piece("Application Support/Cursor", "Support files", "Settings, chats and extensions.", 2)]),
            app("An App With a Really Long Name 8.2.2 Student Edition", "x.longname", "/Applications/Long Name.app", 0.9, 300, []),
            app("Safari", "x.safari", "/Applications/Safari.app", 0.02, 3, [piece("Containers/safari", "App container", "History and website data.", 1.2)]),
            app("OBS", "x.obs", "/Applications/OBS.app", 0.6, nil, []), app("VLC", "x.vlc", "/Applications/VLC.app", 0.15, 90, []), app("Notes Plus", "x.notes", "/Applications/Notes Plus.app", 0.4, 9, []),
        ], orphans: [
            item("Containers/com.example.spacegame", .orphans, "Space Game", "Data from an app that is no longer installed. May include saved games.", 18, .review, .trash, used: 200),
            item("Containers/locked", .orphans, "com.example.hidden-by-macos", "macOS doesn't let Mac Cleaner measure this one yet.", 0, .review, .trash, back: .some(nil), used: nil),
            item("Application Support/JetBrains", .orphans, "JetBrains", "Settings and indexes from an app that is no longer installed.", 1.1, .review, .trash, used: 420),
        ])
    }
    func largeFiles(_ scan: ScanResult) async -> [CleanupItem] {
        if mode == .hangAfterScan { await hang() }
        if mode == .empty { return [] }
        return [("Birthday.Party.1080p.BluRay.x264.DTS-HD.MA.5.1-EXTENDED.EDITION-some-release-group.mp4", "Downloads", 3, 80.0), ("ubuntu-26.04-desktop-arm64.iso", "Downloads", 5.2, 220), ("Lecture recordings.zip", "Documents/University", 3.8, 400), ("Summer.Trip.2024.mkv", "Downloads", 0.79, 33), ("thesis-data.csv", "Documents", 0.61, 2), ("Interview.mov", "Desktop", 0.55, 11)].map { n, d, s, u in
            item("f." + n, .files, n, d, s, .review, .trash, paths: ["/Users/me/\(d)/\(n)"], used: u)
        }
    }
    func duplicates(_ scan: ScanResult, progress: @escaping @Sendable (Double, String) -> Void) async throws -> [DuplicateGroup] {
        if mode == .hangAfterScan { progress(0.42, "Checking 1,204 of 2,870 files"); await hang() }
        if mode == .empty { return [] }
        func g(_ id: String, _ s: Double, _ keep: String, _ others: [String]) -> DuplicateGroup {
            DuplicateGroup(id: id, fileSize: gb(s), keep: keep, extras: others.map { item($0, .duplicates, ($0 as NSString).lastPathComponent, "In " + ((($0 as NSString).deletingLastPathComponent) as NSString).lastPathComponent, s, .review, .trash, paths: [$0], used: 50, survivor: keep) })
        }
        return [g("a", 0.4, "/Users/me/Movies/Holiday by the sea.mp4", ["/Users/me/Downloads/Holiday by the sea (1).mp4", "/Users/me/Desktop/Holiday by the sea copy.mp4"]),
                g("b", 0.21, "/Users/me/Documents/Slides.pdf", ["/Users/me/Downloads/Slides.pdf"]), g("c", 0.09, "/Users/me/Pictures/scan.tiff", ["/Users/me/Downloads/scan.tiff"])]
    }
    func prepare(_ items: [CleanupItem]) async -> RemovalPlan { .mock(items) }
    func execute(_ plan: RemovalPlan, progress: @escaping @Sendable (Int, Int, String) -> Void) async -> RemovalReport {
        if mode == .hangRemoval { progress(2, plan.removals.count, plan.removals.dropFirst(2).first?.item.title ?? ""); await hang() }
        return RemovalReport(outcomes: [])
    }
    func history() async -> [HistoryEntry] {
        if mode == .empty { return [] }
        return [HistoryEntry(date: day(0.01), title: "npm download cache", path: "/Users/me/.npm/_cacache", method: .deleteRebuildable, bytes: gb(5), status: .done),
                HistoryEntry(date: day(0.011), title: "Example-7B (MLX 8-bit)", path: "/Users/me/.lmstudio/models/x/Example-7B", method: .trash, bytes: gb(4), status: .done, trashedTo: "/private/tmp"),
                HistoryEntry(date: day(0.012), title: "Docker data", path: "/Users/me/Library/Containers/com.docker.docker", method: .trash, bytes: gb(30), status: .refused, message: "Quit Docker first."),
                HistoryEntry(date: day(1), title: "Older iOS simulator", path: nil, method: .tool(.deleteUnavailableSimulators), bytes: gb(7), status: .done),
                HistoryEntry(date: day(1.001), title: "Unused Docker images", path: nil, method: .tool(.dockerPruneUnusedImages), bytes: nil, status: .failed, message: "Cannot connect to the Docker daemon. Is the docker daemon running?"),
                HistoryEntry(date: day(9), title: "Editor cache", path: "/Users/me/Library/Caches/Example Editor", method: .deleteRebuildable, bytes: gb(2), status: .started)]
    }
}

// MARK: Real reports from a throwaway folder

struct NoApps: RunningAppChecking { func isRunning(bundleID: String) -> Bool { bundleID == openApp.bundleID } }
struct FakeTrash: Trashing {
    let folder: String
    func trash(_ path: String) throws -> String? {
        guard path.hasPrefix(folder) else { fatalError("outside the sandbox") }
        let to = folder + "/trash/" + UUID().uuidString; try FileManager.default.moveItem(atPath: path, toPath: to); return to
    }
}
struct NoTools: ToolRunning { func run(_ command: ToolCommand) async -> ToolResult { fatalError("tools are never run here") } }

/// Uses the real Remover on a pretend home inside `folder`, with a fake Trash and no tools, so the sheet and status bar show genuine plans and reports.
struct SandboxEngine: CleanerEngine {
    let folder: String, items: [CleanupItem], remover: Remover, base = MockEngine()
    let gain: Int64
    init(folder: String, failing: Bool) throws {
        self.folder = folder; gain = failing ? 0 : gb(3.77)
        let fm = FileManager.default, home = folder + "/home"
        for d in ["trash", "Applications", "home/Library/Caches/Example Editor", "home/Library/Caches/Spotify", "home/Library/Caches/Spotify.helper", "home/Downloads/Old project", "home/Library/Keychains/x"] { try fm.createDirectory(atPath: folder + "/" + d, withIntermediateDirectories: true) }
        for f in ["Library/Caches/Example Editor/a", "Library/Caches/Spotify/a", "Downloads/Old project/a", "Downloads/film.mkv"] { try Data("x".utf8).write(to: URL(fileURLWithPath: home + "/" + f)) }
        var i = [item("jb", .appCaches, "Editor cache", "Rebuilt.", 0.87, .safe, .deleteRebuildable, paths: [home + "/Library/Caches/Example Editor"]),
                 item("sp", .appCaches, "Spotify cache", "Rebuilt.", 2.9, .safe, .deleteRebuildable, paths: [home + "/Library/Caches/Spotify", home + "/Library/Caches/Spotify.helper"]),
                 item("old", .files, "Old project", "Downloads", 1.2, .review, .trash, paths: [home + "/Downloads/Old project"])]
        if failing {
            i.append(item("film", .files, "film.mkv", "Downloads", 3, .review, .trash, paths: [home + "/Downloads/film.mkv"]))
            i.append(item("mix", .appCaches, "Mixed item", "Some of this is protected.", 0.5, .safe, .deleteRebuildable, paths: [home + "/Library/Keychains/x", home + "/Library/Caches/Missing"]))
        }
        items = i
        remover = Remover(policy: SafetyPolicy(testHome: home, testApplications: folder + "/Applications"), apps: NoApps(), trash: FakeTrash(folder: folder), tools: NoTools(), log: HistoryStore(file: URL(fileURLWithPath: folder + "/history.jsonl")))
    }
    func hasFullDiskAccess() async -> Bool { true }
    func volumeFacts() async throws -> VolumeFacts {
        var v = try await base.volumeFacts()
        if !FileManager.default.fileExists(atPath: folder + "/home/Library/Caches/Spotify") { v.freeBytes += gain }
        return v
    }
    func scan(progress: @escaping @Sendable (ScanProgress) -> Void) async throws -> ScanResult { try await base.scan(progress: progress) }
    func cleanupItems(_ scan: ScanResult) async -> [CleanupItem] { items }
    func appInventory(_ scan: ScanResult) async -> AppInventory { AppInventory(apps: [], orphans: []) }
    func largeFiles(_ scan: ScanResult) async -> [CleanupItem] { [] }
    func duplicates(_ scan: ScanResult, progress: @escaping @Sendable (Double, String) -> Void) async throws -> [DuplicateGroup] { [] }
    func prepare(_ items: [CleanupItem]) async -> RemovalPlan { await remover.prepare(items) }
    func execute(_ plan: RemovalPlan, progress: @escaping @Sendable (Int, Int, String) -> Void) async -> RemovalReport { await remover.execute(plan, progress: progress) }
    func history() async -> [HistoryEntry] { HistoryStore(file: URL(fileURLWithPath: folder + "/history.jsonl")).all() }
}
