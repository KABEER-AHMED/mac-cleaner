import Foundation

public enum SafetyTier: String, Sendable, Codable, CaseIterable {
    /// Rebuilds itself; nothing of the user's is lost.
    case safe
    /// The user has to decide.
    case review
    /// Shown for explanation only; the app offers no removal.
    case info
}

public enum ItemCategory: String, Sendable, Codable, CaseIterable {
    case appCaches, developerCaches, editors, simulators, docker, aiModels, projects, logs, installers, browserData, systemData, orphans, apps, files, duplicates
    public var title: String {
        switch self {
        case .appCaches: "App caches"
        case .developerCaches: "Developer caches"
        case .editors: "Code editors"
        case .simulators: "iOS simulators"
        case .docker: "Docker"
        case .aiModels: "AI models"
        case .projects: "Project build folders"
        case .logs: "Logs"
        case .installers: "Installers"
        case .browserData: "Browser data"
        case .systemData: "macOS"
        case .orphans: "Left behind by removed apps"
        case .apps: "Apps"
        case .files: "Files"
        case .duplicates: "Duplicates"
        }
    }
    /// Shown on the Developer screen.
    public var isDeveloper: Bool { [.developerCaches, .editors, .simulators, .docker, .projects].contains(self) }
}

/// The complete list of outside commands the app can run. There is deliberately no free-form case.
public enum ToolCommand: Sendable, Codable, Hashable {
    case deleteSimulatorRuntime(uuid: String)
    case deleteUnavailableSimulators
    case dockerPruneBuildCache
    /// Images no container uses. Never touches volumes.
    case dockerPruneUnusedImages
    case ollamaRemove(model: String)
    case condaClean
    case brewCleanup
}

public enum RemovalMethod: Sendable, Codable, Hashable {
    /// Move to the Trash. Space returns when the Trash is emptied.
    case trash
    /// Permanent. Only accepted for locations on SafetyPolicy's rebuildable list.
    case deleteRebuildable
    /// Permanent, done by the owning tool.
    case tool(ToolCommand)
    /// The app will not do it; the text says how the user can.
    case manual(String)

    public var isPermanent: Bool { switch self { case .deleteRebuildable, .tool: true; case .trash, .manual: false } }
}

public struct AppRef: Sendable, Codable, Hashable {
    public let bundleID: String, name: String
    public init(bundleID: String, name: String) { self.bundleID = bundleID; self.name = name }
}

public struct CleanupItem: Identifiable, Sendable, Hashable {
    /// Stable across scans (use the path or a tool id, not a random value).
    public let id: String
    public var category: ItemCategory
    public var title: String
    /// Plain-language: what this is and what happens if it goes.
    public var explanation: String
    /// Everyday absolute paths. Empty only for tool/manual items without a path.
    public var paths: [String]
    public var sizeOnDisk: Int64
    /// What really comes back. nil = cannot be known in advance (say so in the UI).
    public var reclaimable: Int64?
    public var tier: SafetyTier
    public var method: RemovalMethod
    public var lastUsed: Date?
    /// Removal is refused while any of these is running.
    public var blockingApps: [AppRef]
    /// For duplicates: a file that must still exist with identical bytes when this one is removed.
    public var survivor: String?

    public init(id: String, category: ItemCategory, title: String, explanation: String, paths: [String], sizeOnDisk: Int64, reclaimable: Int64?, tier: SafetyTier, method: RemovalMethod, lastUsed: Date? = nil, blockingApps: [AppRef] = [], survivor: String? = nil) {
        self.id = id; self.category = category; self.title = title; self.explanation = explanation; self.paths = paths
        self.sizeOnDisk = sizeOnDisk; self.reclaimable = reclaimable; self.tier = tier; self.method = method
        self.lastUsed = lastUsed; self.blockingApps = blockingApps; self.survivor = survivor
    }
    public var isRemovable: Bool { if tier == .info { return false }; if case .manual = method { return false }; return true }
}

public extension Sequence where Element == CleanupItem {
    /// Space taken together. Docker's images and build cache live inside its disk file, so they aren't added on top of it.
    var diskTotal: Int64 {
        let hasDockerDisk = contains { $0.category == .docker && !$0.paths.isEmpty }
        return reduce(0) { $0 + (hasDockerDisk && $1.category == .docker && $1.paths.isEmpty ? 0 : $1.sizeOnDisk) }
    }
}

public struct InstalledApp: Identifiable, Sendable, Hashable {
    public var id: String { path }
    public var name: String, bundleID: String, version: String, path: String
    public var bundleSize: Int64
    /// Support files, caches, containers. Each is its own item so the user can untick it.
    public var data: [CleanupItem]
    /// The bundle itself.
    public var bundleItem: CleanupItem
    public var lastUsed: Date?
    public var fromAppStore: Bool
    public var isRunning: Bool
    public var totalSize: Int64 { bundleSize + data.reduce(0) { $0 + $1.sizeOnDisk } }
    public init(name: String, bundleID: String, version: String, path: String, bundleSize: Int64, data: [CleanupItem], bundleItem: CleanupItem, lastUsed: Date?, fromAppStore: Bool, isRunning: Bool) {
        self.name = name; self.bundleID = bundleID; self.version = version; self.path = path; self.bundleSize = bundleSize
        self.data = data; self.bundleItem = bundleItem; self.lastUsed = lastUsed; self.fromAppStore = fromAppStore; self.isRunning = isRunning
    }
}

public struct AppInventory: Sendable {
    public var apps: [InstalledApp]
    /// Data whose app is gone.
    public var orphans: [CleanupItem]
    public init(apps: [InstalledApp], orphans: [CleanupItem]) { self.apps = apps; self.orphans = orphans }
}

public struct DuplicateGroup: Identifiable, Sendable, Hashable {
    /// Content hash.
    public let id: String
    public var fileSize: Int64
    /// Suggested copy to keep.
    public var keep: String
    /// One removable item per other copy; each has `survivor == keep`.
    public var extras: [CleanupItem]
    public var wasted: Int64 { extras.reduce(0) { $0 + ($1.reclaimable ?? 0) } }
    public init(id: String, fileSize: Int64, keep: String, extras: [CleanupItem]) { self.id = id; self.fileSize = fileSize; self.keep = keep; self.extras = extras }
}

public enum Bytes {
    /// Decimal units, the way Finder shows them.
    public static func string(_ n: Int64) -> String {
        n.formatted(.byteCount(style: .file, allowedUnits: [.bytes, .kb, .mb, .gb, .tb], spellsOutZero: false))
    }
}
