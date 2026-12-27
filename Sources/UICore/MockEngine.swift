import CleanerCore
import Foundation

/// Made-up data for UI snapshots and previews. Removes nothing.
public struct MockEngine: CleanerEngine {
    public init() {}
    static let gb: Int64 = 1_000_000_000
    public func hasFullDiskAccess() async -> Bool { false }
    public func volumeFacts() async throws -> VolumeFacts {
        VolumeFacts(totalBytes: 500_000_000_000, freeBytes: 80_000_000_000, dataUsed: 385_000_000_000, systemUsed: 14_000_000_000, prebootUsed: 10_800_000_000, recoveryUsed: 1_500_000_000, swapUsed: 8_000_000_000, localSnapshots: 1)
    }
    public func scan(progress: @escaping @Sendable (ScanProgress) -> Void) async throws -> ScanResult {
        progress(.init(files: 1_200_000, directories: 210_000, bytes: 180 * Self.gb, currentPath: "/Users/me/Library"))
        let root = DirNode(name: "Data", parent: nil)
        func add(_ p: DirNode, _ n: String, _ s: Double, denied: Bool = false) -> DirNode {
            let d = DirNode(name: n, parent: p); p.children.append(d)
            let b = Int64(s * 1e9); d.smallFilesAllocated = b; d.smallFilesReclaimable = b; d.smallFilesCount = 100
            if denied { d.access = .denied; d.deniedCount = 1 }
            var x: DirNode? = d
            while let c = x { c.totalAllocated += b; c.totalReclaimable += b; c.totalFiles += 100; if denied, c !== d { c.deniedCount += 1 }; x = c.parent }
            return d
        }
        let users = add(root, "Users", 0), me = add(users, "me", 2), lib = add(me, "Library", 3)
        let lm = add(me, ".lmstudio", 0); let models = add(lm, "models", 0)
        _ = add(models, "Example-30B-4bit", 20); _ = add(models, "Example-12B-8bit", 12); _ = add(models, "Example-7B-4bit", 4)
        _ = add(me, ".vscode", 12); _ = add(me, ".ollama", 8); _ = add(me, "Pictures", 40); _ = add(me, "Downloads", 15); _ = add(me, "Projects", 25)
        let c = add(lib, "Containers", 0.4); _ = add(c, "com.docker.docker", 30); _ = add(c, "com.example.spacegame", 0, denied: true)
        _ = add(lib, "Caches", 14); let s = add(lib, "Application Support", 5); _ = add(s, "Firefox", 6); _ = add(s, "Slack", 3); _ = add(s, "Code", 5)
        let ap = add(root, "Applications", 0); for (n, v) in [("Xcode.app", 10), ("Docker.app", 3), ("Google Chrome.app", 2), ("Slack.app", 1), ("Spotify.app", 1), ("Others", 13)] as [(String, Double)] { _ = add(ap, n, v) }
        _ = add(root, "System", 20); _ = add(root, "Library", 9); _ = add(root, "opt", 6); _ = add(root, "private", 5)
        return ScanResult(root: root, rootPath: ScanResult.dataPrefix, volume: try await volumeFacts(), startedAt: Date(), duration: 21, deniedPaths: ["/Users/me/Library/Containers/com.example.spacegame", "/Users/me/.Trash"])
    }
    static func item(_ id: String, _ c: ItemCategory, _ t: String, _ e: String, _ s: Double, _ tier: SafetyTier, _ m: RemovalMethod, blocking: [AppRef] = [], unknown: Bool = false) -> CleanupItem {
        let b = Int64(s * 1e9)
        return CleanupItem(id: id, category: c, title: t, explanation: e, paths: ["/Users/me/" + id], sizeOnDisk: b, reclaimable: unknown ? nil : b, tier: tier, method: m, lastUsed: Date(timeIntervalSince1970: 1_790_000_000), blockingApps: blocking)
    }
    public func cleanupItems(_ scan: ScanResult) async -> [CleanupItem] {
        [Self.item("ext", .editors, "Old Python extension copies (5)", "VS Code keeps earlier versions after updating. The current one stays.", 4, .safe, .deleteRebuildable, blocking: [.init(bundleID: "com.microsoft.VSCode", name: "Visual Studio Code")]),
         Self.item("vsix", .editors, "VS Code extension downloads", "Installer files left from past updates.", 3, .safe, .deleteRebuildable),
         Self.item("caches", .appCaches, "Spotify cache", "Rebuilt the next time it opens.", 2, .safe, .deleteRebuildable),
         Self.item("npm", .developerCaches, "npm download cache", "Packages are downloaded again when needed.", 5, .safe, .deleteRebuildable),
         Self.item("sim", .simulators, "Older iOS simulator", "Xcode can download it again.", 7, .review, .tool(.deleteSimulatorRuntime(uuid: "00000000-0000-0000-0000-000000000000"))),
         Self.item("docker", .docker, "Unused Docker images", "Images no container uses. Volumes are not touched.", 12, .review, .tool(.dockerPruneUnusedImages), unknown: true),
         Self.item("qwen", .aiModels, "Example-30B (4-bit)", "LM Studio model. Download it again to use it.", 20, .review, .trash, blocking: [.init(bundleID: "ai.elementlabs.lmstudio", name: "LM Studio")]),
         Self.item("oll", .aiModels, "example-13b", "Ollama model.", 8, .review, .tool(.ollamaRemove(model: "x"))),
         Self.item("nm", .projects, "my-website · node_modules", "Run npm install to bring it back.", 1, .review, .trash),
         Self.item("zen", .browserData, "example.com in Firefox", "Clear it from Firefox's own settings.", 2, .info, .manual("Firefox → Settings → Privacy & Security → Manage Data")),
         Self.item("upd", .systemData, "macOS update leftovers", "Owned by macOS.", 3, .info, .manual("macOS clears this by itself."))]
    }
    public func appInventory(_ scan: ScanResult) async -> AppInventory {
        let apps = ([("Docker", "com.docker.docker", 3, 30), ("Xcode", "com.apple.dt.Xcode", 10, 6), ("Slack", "com.tinyspeck.slackmacgap", 1, 3), ("Spotify", "com.spotify.client", 1, 2)] as [(String, String, Double, Double)]).map { n, b, s, d in
            InstalledApp(name: n, bundleID: b, version: "1.0", path: "/Applications/\(n).app", bundleSize: Int64(s * 1e9), data: [Self.item(b + ".data", .apps, "\(n) data", "Settings and files this app keeps.", d, .review, .trash)], bundleItem: Self.item(b, .apps, n, "The app itself.", s, .review, .trash), lastUsed: Date(timeIntervalSince1970: 1_780_000_000), fromAppStore: n == "Xcode", isRunning: n == "Docker")
        }
        return AppInventory(apps: apps, orphans: [Self.item("re2", .orphans, "Space Game", "Data from an app that is no longer installed. May include saved games.", 18, .review, .trash)])
    }
    public func largeFiles(_ scan: ScanResult) async -> [CleanupItem] {
        [Self.item("m1", .files, "Birthday.Party.1080p.mp4", "Downloads", 3, .review, .trash), Self.item("m2", .files, "Summer.Trip.2024.mkv", "Downloads", 2, .review, .trash)]
    }
    public func duplicates(_ scan: ScanResult, progress: @escaping @Sendable (Double, String) -> Void) async throws -> [DuplicateGroup] {
        [DuplicateGroup(id: "h", fileSize: 400_000_000, keep: "/Users/me/Movies/a.mp4", extras: [Self.item("dup", .duplicates, "a copy.mp4", "Same bytes as Movies/a.mp4", 0.4, .review, .trash)])]
    }
    public func prepare(_ items: [CleanupItem]) async -> RemovalPlan { .mock(items) }
    public func execute(_ plan: RemovalPlan, progress: @escaping @Sendable (Int, Int, String) -> Void) async -> RemovalReport { RemovalReport(outcomes: []) }
    public func history() async -> [HistoryEntry] { [HistoryEntry(date: Date(timeIntervalSince1970: 1_798_000_000), title: "npm download cache", path: "/Users/me/.npm/_cacache", method: .deleteRebuildable, bytes: 5_000_000_000, status: .done)] }
}
