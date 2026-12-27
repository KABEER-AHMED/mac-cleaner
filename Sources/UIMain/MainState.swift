import AppKit
import CleanerCore
import Observation
import SwiftUI
import UICore

enum EntrySort: String, CaseIterable, Identifiable {
    case size = "Size", name = "Name", modified = "Date Modified"
    var id: Self { self }
}

/// Where the Explorer is, plus results worked out once per scan.
@MainActor @Observable final class MainState {
    // MARK: Explorer

    /// Kept together with `trail`: folders point back at parents that only the scan keeps alive.
    private(set) var scan: ScanResult?
    /// From the top folder down to the one on screen.
    private(set) var trail: [DirNode] = []
    private(set) var listing = FolderListing(entries: [], foldedCount: 0, foldedBytes: 0, denied: [], total: 0)
    /// Colours the map uses for this folder.
    private(set) var kinds: [DiskKind] = []
    /// Changes whenever another folder is shown.
    private(set) var stamp = 0
    /// Folder names on screen before a rescan, to come back to.
    @ObservationIgnored private var place: [String] = []
    private var backStack: [[DirNode]] = []
    private var forwardStack: [[DirNode]] = []
    var hover: Tile?
    /// What a right-click acts on. Unlike `hover` it survives the pointer moving into the menu.
    var target: Tile?
    var selectedID: String?
    var sort: EntrySort = .size

    var here: DirNode? { trail.last }
    var canGoBack: Bool { !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }
    var canGoUp: Bool { trail.count > 1 }

    @ObservationIgnored private var rules: KindRules?
    @ObservationIgnored private(set) var kind: DiskKind = .other
    @ObservationIgnored private var nested = Treemap.Cache()
    @ObservationIgnored private var tileCache: (stamp: Int, size: CGSize, tiles: [Tile])?

    /// Adopts a new scan, staying in the same folder when it still exists.
    func adopt(_ new: ScanResult?) {
        guard new?.startedAt != scan?.startedAt || new?.root !== scan?.root else { return }
        if !trail.isEmpty { place = trail.dropFirst().map(\.name) }
        backStack = []; forwardStack = []; hover = nil; target = nil; trail = []; tileCache = nil; nested = .init()
        scan = new
        guard let root = new?.root else {
            // Folders kept here would keep most of the old tree in memory during the next scan.
            listing = FolderListing(entries: [], foldedCount: 0, foldedBytes: 0, denied: [], total: 0); kinds = []; digest = nil; digestKey = nil
            return
        }
        var t = [root]
        for n in place { guard let c = t[t.count - 1].child(named: n), c.access == .ok else { break }; t.append(c) }
        show(t)
    }

    private func show(_ t: [DirNode], select: String? = nil) {
        guard let node = t.last else { return }
        trail = t; hover = nil; target = nil; selectedID = select; stamp += 1
        listing = .make(node, hidden: t.count == 1 ? scan?.unaccounted ?? 0 : 0)
        (rules, kind) = (.disk, .other)
        for n in t.dropFirst() { rules = rules?.next(n.name); kind = rules?.kind ?? kind }
        let sample = Set(Treemap.tiles(listing: listing, node: node, rules: rules, kind: kind, size: CGSize(width: 700, height: 500), cache: nested).filter { !$0.isFrame }.map(\.kind))
        kinds = DiskKind.allCases.filter(sample.contains)
    }

    func open(_ node: DirNode, select: String? = nil) {
        guard let root = scan?.root, node.access == .ok else { return }
        var t: [DirNode] = [], n: DirNode? = node
        while let c = n { t.append(c); if c === root { break }; n = c.parent }
        guard t.last === root else { return }
        if node === here { selectedID = select; return }
        backStack.append(trail); forwardStack = []; show(t.reversed(), select: select)
    }
    func open(_ e: FolderEntry) { if e.canOpen, let n = e.node { open(n) } }
    func up() { guard canGoUp, let from = here else { return }; open(trail[trail.count - 2], select: "d:" + from.name) }
    func back() { guard let t = backStack.popLast() else { return }; forwardStack.append(trail); show(t, select: step(into: t)) }
    /// The folder in `t` that leads to where we are now, so going back keeps your place.
    private func step(into t: [DirNode]) -> String? { trail.count > t.count && trail[t.count - 1] === t.last ? "d:" + trail[t.count].name : nil }
    func forward() { guard let t = forwardStack.popLast() else { return }; backStack.append(trail); show(t) }

    func click(_ tile: Tile) {
        guard let e = tile.entry else { return }
        if e.canOpen { open(e) }
        else if tile.level == 0 { selectedID = e.id }
        else if let holder = tile.trail.last { open(holder, select: e.id) }
    }

    func tiles(_ size: CGSize) -> [Tile] {
        if let c = tileCache, c.stamp == stamp, c.size == size { return c.tiles }
        guard let here else { return [] }
        let t = Treemap.tiles(listing: listing, node: here, rules: rules, kind: kind, size: size, cache: nested)
        tileCache = (stamp, size, t)
        return t
    }

    var sortedEntries: [FolderEntry] {
        switch sort {
        case .size: listing.entries
        case .name: listing.entries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .modified: listing.entries.sorted { $0.modified > $1.modified }
        }
    }

    func path(_ e: FolderEntry, in holder: DirNode?) -> String? {
        guard let scan else { return nil }
        switch e.content {
        case .folder(let n): return scan.path(of: n)
        case .file(let f): return holder.map { ScanResult.display(($0 === scan.root ? scan.rootPath : scan.path(of: $0)) + "/" + f.name) }
        case .smallFiles, .hidden: return nil
        }
    }

    // MARK: Overview

    /// Part of the disk bar under the pointer.
    var hoveredKind: DiskKind?

    // MARK: Per-scan results

    @ObservationIgnored private var digestKey: (ObjectIdentifier, Date)?
    @ObservationIgnored private var digest: (DiskBreakdown, [DirNode])?
    func overview(of s: ScanResult) -> (breakdown: DiskBreakdown, folders: [DirNode]) {
        let key = (ObjectIdentifier(s.root), s.startedAt)
        if let k = digestKey, k == key, let d = digest { return d }
        let d = (DiskBreakdown.make(s), Folders.biggest(in: s.root, count: 6))
        digestKey = key; digest = d
        return d
    }

    @ObservationIgnored private var summaryCache: ([CleanupItem], ReclaimSummary)?
    func summary(_ items: [CleanupItem]) -> ReclaimSummary {
        if let c = summaryCache, c.0 == items { return c.1 }
        let s = ReclaimSummary.make(items); summaryCache = (items, s)
        return s
    }

    @ObservationIgnored private var sidebarCache: ([CleanupItem], Int64)?
    func sidebarSummary(_ items: [CleanupItem]) -> Int64 {
        if let c = sidebarCache, c.0 == items { return c.1 }
        let r = ReclaimSummary.make(items); sidebarCache = (items, r.safe + r.review)
        return r.safe + r.review
    }

    @ObservationIgnored private var coverCache: ([CleanupItem], [String: CleanupItem])?
    /// The finding that includes this path, if there is one.
    func finding(covering path: String, in items: [CleanupItem]) -> CleanupItem? {
        if coverCache?.0 != items {
            var d: [String: CleanupItem] = [:]
            for i in items { for p in i.paths where d[p] == nil { d[p] = i } }
            coverCache = (items, d)
        }
        var up = path[...]
        while !up.isEmpty {
            if let i = coverCache?.1[String(up)] { return i }
            up = up[..<(up.lastIndex(of: "/") ?? up.startIndex)]
        }
        return nil
    }
}

extension AppModel {
    /// Findings the Overview adds up. Installed apps and personal files are left out: having them isn't waste.
    var findings: [CleanupItem] { (cleanup ?? []) + (apps?.orphans ?? []) }
}

extension CleanupItem {
    /// The screen that lists this item.
    var home: Screen {
        switch category {
        case .aiModels: .aiModels
        case .apps, .orphans: .apps
        case .files, .duplicates: .files
        case .developerCaches, .editors, .simulators, .docker, .projects: .developer
        default: .cleanup
        }
    }
}

extension ItemCategory {
    var symbol: String {
        switch self {
        case .appCaches: "archivebox"
        case .developerCaches: "shippingbox"
        case .editors: "chevron.left.forwardslash.chevron.right"
        case .simulators: "iphone"
        case .docker: "cube.box"
        case .aiModels: "brain"
        case .projects: "hammer"
        case .logs: "doc.plaintext"
        case .installers: "square.and.arrow.down"
        case .browserData: "globe"
        case .systemData: "gearshape"
        case .orphans: "app.dashed"
        case .apps: "app"
        case .files: "doc"
        case .duplicates: "doc.on.doc"
        }
    }
}

enum Plural {
    static func of(_ n: Int, _ one: String, _ many: String) -> String { n == 1 ? "1 \(one)" : "\(n.formatted()) \(many)" }
}

func copyToClipboard(_ s: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s, forType: .string) }
