import CleanerCore
import SwiftUI
import UICore

/// Where a byte on the disk belongs. Every byte has exactly one kind.
package enum DiskKind: String, CaseIterable, Identifiable, Sendable {
    case apps, developer, aiModels, userFiles, appData, macOS, swap, hidden, other, free
    package var id: String { rawValue }

    var title: String {
        switch self {
        case .apps: "Apps"
        case .developer: "Developer"
        case .aiModels: "AI models"
        case .userFiles: "Files & media"
        case .appData: "App data"
        case .macOS: "macOS"
        case .swap: "Swap memory"
        case .hidden: "Hidden from view"
        case .other: "Other"
        case .free: "Free"
        }
    }

    func explanation(fullAccess: Bool) -> String {
        switch self {
        case .apps: "The apps themselves. The data they save is counted under App data."
        case .developer: "Xcode simulators, Docker, code editors, Homebrew, conda and other tool downloads."
        case .aiModels: "Language models from LM Studio, Ollama and Hugging Face."
        case .userFiles: "Documents, downloads, photos, films and projects in your home folder."
        case .appData: "Settings, caches and files that apps keep in your Library."
        case .macOS: "The system itself, its recovery copy and its updates. macOS looks after this."
        case .swap: "Overflow memory macOS keeps on the disk. It shrinks by itself, often after a restart."
        case .hidden: fullAccess
            ? "In use, but not by any file Mac Cleaner can see. This can be deleted files that Time Machine snapshots still hold, the disk's own records and the search index. macOS doesn't say how much each takes. Snapshots go away by themselves, usually within a day."
            : "In use, but macOS won't show what is inside. Full Disk Access reveals most of it: app data, the Trash and more. Time Machine snapshots can also be part of it."
        case .other: "Shared folders, the Trash and small leftovers that fit nowhere else."
        case .free: "Ready to use."
        }
    }

    // Checked for colour-blind separation in this order, in light and dark. Greys are always labelled or patterned.
    var color: Color {
        switch self {
        case .apps: .duo(0x257DE0, 0x338CED)
        case .developer: .duo(0xF47230, 0xE76624)
        case .aiModels: .duo(0x6A4CE2, 0x9887EF)
        case .userFiles: .duo(0xF2A600, 0xD28E05)
        case .appData: .duo(0x00B894, 0x00A888)
        case .macOS: .duo(0x6B7480, 0x8A939F)
        case .swap: .duo(0x9AA3AE, 0x626B76)
        case .hidden: .duo(0x7D8590, 0x9AA3AE)
        case .other: .duo(0xBCC3CB, 0x4C545E)
        case .free: .duo(0xE6E9ED, 0x33383E)
        }
    }
    var isHatched: Bool { self == .hidden }
}

extension Color {
    static func duo(_ light: UInt32, _ dark: UInt32) -> Color {
        func c(_ v: UInt32) -> NSColor { NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1) }
        let l = c(light), d = c(dark)
        return Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? d : l })
    }
}

/// A small tree of path rules. Whatever a rule doesn't name keeps the kind of the folder around it.
package final class KindRules: Sendable {
    let kind: DiskKind?
    let named: [String: KindRules]
    /// Used for names that aren't listed.
    let anyName: KindRules?
    /// Used for names starting with a dot that aren't listed.
    let dotName: KindRules?

    init(_ kind: DiskKind? = nil, _ named: [String: KindRules] = [:], any: KindRules? = nil, dot: KindRules? = nil) {
        self.kind = kind; self.named = named; anyName = any; dotName = dot
    }
    func next(_ name: String) -> KindRules? { named[name] ?? (name.hasPrefix(".") ? dotName ?? anyName : anyName) }

    private static func all(_ kind: DiskKind, _ names: [String]) -> [String: KindRules] {
        Dictionary(uniqueKeysWithValues: names.map { ($0, KindRules(kind)) })
    }

    /// Matches the layout of the data volume.
    package static let disk: KindRules = {
        let dev = KindRules(.developer), ai = KindRules(.aiModels), mac = KindRules(.macOS), data = KindRules(.appData), files = KindRules(.userFiles)
        let library = KindRules(.appData, [
            "Developer": dev, "Android": dev, "Mobile Documents": files, "CloudStorage": files,
            "Containers": KindRules(.appData, ["com.docker.docker": dev]),
            "Application Support": KindRules(.appData, all(.developer, ["Code", "Cursor", "Antigravity IDE", "antigravity", "JetBrains", "Docker Desktop", "multipassd"])),
            "Caches": KindRules(.appData, all(.developer, ["Homebrew", "JetBrains", "CocoaPods", "pip", "bun", "Yarn", "go-build", "ms-playwright", "node-gyp", "typescript", "com.apple.dt.Xcode", "org.swift.swiftpm"]).merging(["huggingface": ai]) { a, _ in a }),
        ])
        var home = all(.developer, [".vscode", ".vscode-shared", ".cursor", ".antigravity", ".antigravity-ide", ".npm", ".nvm", ".bun", ".deno", ".yarn", ".pnpm-store", ".cargo", ".rustup", ".gradle", ".m2", ".android", ".expo", ".cocoapods", ".swiftpm", ".conda", ".anaconda", ".pyenv", ".ipython", ".docker", ".kube", ".local", ".homebrew", "anaconda3", "miniconda3", "go"])
        home[".lmstudio"] = ai; home[".ollama"] = ai
        home[".cache"] = KindRules(.appData, ["huggingface": ai, "lm-studio": ai, "torch": ai, "uv": dev, "pip": dev, "puppeteer": dev])
        home[".Trash"] = KindRules(.other); home["Library"] = library; home["Applications"] = KindRules(.apps)
        let shared = KindRules(.other)
        return KindRules(.other, [
            "Applications": KindRules(.apps),
            "Users": KindRules(.other, ["Shared": shared], any: KindRules(.userFiles, home, dot: data)),
            "System": KindRules(.macOS, ["Library": KindRules(.macOS, ["AssetsV2": KindRules(.macOS, ["com_apple_MobileAsset_iOSSimulatorRuntime": dev, "com_apple_MobileAsset_AppleDeveloperDocumentation": dev])])]),
            "Library": KindRules(.appData, ["Developer": dev, "Updates": mac, "Apple": mac, "Java": dev, "Application Support": KindRules(.appData, ["com.canonical.multipass": dev])]),
            "private": KindRules(.macOS, ["var": KindRules(.macOS, ["folders": data]), "tmp": data]),
            "opt": dev, "usr": dev, "cores": dev, "pkg": dev, "sw": dev,
            "MobileSoftwareUpdate": mac, "macOS Install Data": mac,
        ], dot: mac)
    }()
}

/// The whole disk, split so the parts always add up to its exact size.
package struct DiskBreakdown: Equatable, Sendable {
    package struct Part: Identifiable, Equatable, Sendable {
        package let kind: DiskKind, bytes: Int64
        package var id: DiskKind { kind }
    }
    package let total: Int64
    /// All kinds, in display order, including empty ones.
    package let parts: [Part]
    package subscript(_ k: DiskKind) -> Int64 { parts.first { $0.kind == k }?.bytes ?? 0 }
    var used: Int64 { total - self[.free] }

    /// Bytes per kind inside the tree. Each folder's total is split once, so nothing is counted twice.
    package static func treeTotals(_ root: DirNode, rules: KindRules = .disk) -> [DiskKind: Int64] {
        var out: [DiskKind: Int64] = [:]
        func walk(_ n: DirNode, _ r: KindRules, _ inherited: DiskKind) {
            let kind = r.kind ?? inherited
            var rest = n.totalAllocated
            if !r.named.isEmpty || r.anyName != nil || r.dotName != nil {
                for c in n.children { if let next = r.next(c.name) { rest -= c.totalAllocated; walk(c, next, kind) } }
            }
            out[kind, default: 0] += rest
        }
        walk(root, rules, .other)
        return out
    }

    package static func make(volume v: VolumeFacts, tree: [DiskKind: Int64], unaccounted: Int64) -> DiskBreakdown {
        let total = max(0, v.totalBytes)
        var sum: [DiskKind: Int64] = [:], left = total
        func take(_ k: DiskKind, _ n: Int64) { let b = min(max(0, n), left); sum[k, default: 0] += b; left -= b }
        take(.free, v.freeBytes)
        take(.swap, v.swapUsed)
        take(.macOS, v.systemUsed + v.prebootUsed + v.recoveryUsed)
        // What is left is the data volume. Files change while they are being counted, so the parts may
        // slightly exceed it; shrink them evenly then. Any shortfall goes to Other.
        var want = DiskKind.allCases.map { ($0, max(0, tree[$0] ?? 0)) }
        want.append((.hidden, max(0, unaccounted)))
        let asked = want.reduce(Int64(0)) { $0 + $1.1 }
        if asked > left {
            let room = left
            for (k, n) in want { take(k, Int64(Double(room) * (Double(n) / Double(asked)))) }
        } else { for (k, n) in want { take(k, n) } }
        take(.other, left)
        return DiskBreakdown(total: total, parts: DiskKind.allCases.map { .init(kind: $0, bytes: sum[$0] ?? 0) })
    }
    package static func make(_ s: ScanResult) -> DiskBreakdown { make(volume: s.volume, tree: treeTotals(s.root), unaccounted: s.unaccounted) }
}

/// What could come back, counting overlapping findings once.
package struct ReclaimSummary: Equatable, Sendable {
    package var safe: Int64 = 0, review: Int64 = 0
    package var safeCount = 0, reviewCount = 0
    /// Can be removed, but the space it returns isn't known beforehand.
    package var unknownCount = 0

    package static func make(_ items: [CleanupItem]) -> ReclaimSummary {
        var s = ReclaimSummary(), claimed: [String: Int64] = [:], sole: [String: Int64] = [:]
        func add(_ item: CleanupItem) -> Int64? {
            guard item.isRemovable else { return nil }
            guard let bytes = item.reclaimable else { s.unknownCount += 1; return nil }
            var worth = max(0, bytes)
            var fresh: [String] = []
            for p in item.paths {
                if let b = sole[p] { worth -= b; continue }
                fresh.append(p)
                var up = p[...]
                while !up.isEmpty {
                    if claimed[String(up)] != nil { return nil }
                    up = up[..<(up.lastIndex(of: "/") ?? up.startIndex)]
                }
                for (q, b) in claimed where q.hasPrefix(p + "/") { worth -= b }
            }
            if fresh.isEmpty, !item.paths.isEmpty { return nil }
            worth = max(0, worth)
            if item.paths.count == 1 { sole[item.paths[0]] = max(0, bytes) }
            for (i, p) in fresh.enumerated() { claimed[p] = i == 0 ? worth : 0 }
            return worth
        }
        let ordered = items.sorted { ($0.paths.first?.count ?? 0) < ($1.paths.first?.count ?? 0) }
        for i in ordered where i.tier == .safe { if let b = add(i) { s.safe += b; s.safeCount += 1 } }
        for i in ordered where i.tier == .review { if let b = add(i) { s.review += b; s.reviewCount += 1 } }
        return s
    }
}

package enum Folders {
    /// Folders that say little by themselves; look inside them instead.
    private static let shelves: Set<String> = ["Users", "Library", "Application Support", "Containers", "Group Containers", "Caches", "private", "var", "opt", "System", "AssetsV2", "usr", "local", "Developer", "folders", ".cache"]

    /// The biggest folders worth naming. None of them contains another.
    package static func biggest(in root: DirNode, count: Int) -> [DirNode] {
        var pool = [root], done: [DirNode] = []
        while done.count < count, let i = pool.indices.max(by: { pool[$0].totalAllocated < pool[$1].totalAllocated }) {
            let n = pool.remove(at: i)
            guard n.totalAllocated > 0 else { break }
            let isShelf = n === root || shelves.contains(n.name) || n.parent?.name == "Users"
            let top = n.children.max { $0.totalAllocated < $1.totalAllocated }
            let isWrapper = top.map { Double($0.totalAllocated) > Double(n.totalAllocated) * 0.9 } ?? false
            if (isShelf || isWrapper), !n.children.isEmpty, !n.name.hasSuffix(".app") {
                pool += n.children.sorted { $0.totalAllocated > $1.totalAllocated }.prefix(count)
            } else { done.append(n) }
        }
        return done
    }
}
