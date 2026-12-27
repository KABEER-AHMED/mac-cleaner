import AppKit
import CleanerCore
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// How much space a set of items gives back, including what can't be known yet.
struct Back {
    var bytes: Int64 = 0, unknown = 0, count = 0
    /// Part of an item will stay behind, so the sum is a ceiling.
    var isCeiling = false
    init(_ items: [CleanupItem], isCeiling: Bool = false) {
        for i in items { count += 1; if let r = i.reclaimable { bytes += r } else { unknown += 1 } }
        self.isCeiling = isCeiling
    }
    /// "24.6 GB", "24.6 GB or more", or nil when nothing is known.
    var amount: String? {
        if bytes == 0, unknown > 0 { return nil }
        // Too low because of unknown sizes and too high because parts stay: only "about" is honest.
        if unknown > 0 { return isCeiling ? "about \(Bytes.string(bytes))" : "\(Bytes.string(bytes)) or more" }
        return isCeiling ? "up to \(Bytes.string(bytes))" : Bytes.string(bytes)
    }
    var phrase: String {
        guard let amount else { return "space back is known after cleaning" }
        return unknown > 0 || isCeiling ? "\(amount) back" : "about \(amount) back"
    }
}

extension CleanupItem {
    /// What the item is worth when sorting: real gain if known.
    var weight: Int64 { reclaimable ?? sizeOnDisk }
    var isTool: Bool { if case .tool = method { true } else { false } }
    /// Neither size nor gain could be measured (usually a folder macOS won't let us read).
    var sizeIsUnknown: Bool { sizeOnDisk == 0 && reclaimable == nil }
    /// Second line under the size; nil when there is nothing to add.
    var backNote: String? {
        if sizeIsUnknown { return nil }
        guard let r = reclaimable else { return "gives back: unknown until cleaned" }
        let a = Bytes.string(r)
        return a != Bytes.string(sizeOnDisk) && abs(r - sizeOnDisk) > sizeOnDisk / 50 ? (r < sizeOnDisk ? "gives back at least \(a)" : "gives back \(a)") : nil
    }
    func matches(_ q: String) -> Bool {
        q.isEmpty || title.localizedStandardContains(q) || explanation.localizedStandardContains(q) || category.title.localizedStandardContains(q) || paths.contains { $0.localizedStandardContains(q) }
    }
}

extension ItemCategory {
    var symbol: String {
        switch self {
        case .appCaches: "square.stack.3d.up"
        case .developerCaches: "shippingbox"
        case .editors: "curlybraces"
        case .simulators: "iphone"
        case .docker: "cube.box"
        case .aiModels: "brain"
        case .projects: "folder.badge.gearshape"
        case .logs: "doc.plaintext"
        case .installers: "arrow.down.circle"
        case .browserData: "globe"
        case .systemData: "apple.logo"
        case .orphans: "questionmark.folder"
        case .apps: "app"
        case .files: "doc"
        case .duplicates: "doc.on.doc"
        }
    }
}

extension RemovalMethod {
    var plain: String {
        switch self {
        case .trash: "Goes to the Trash. You can put it back."
        case .deleteRebuildable: "Deleted for good. Apps make it again when they need it."
        case .tool: "Deleted for good by its own tool."
        case .manual: "Mac Cleaner won't touch this."
        }
    }
}

enum ItemSort: String, CaseIterable, Identifiable {
    case size = "Biggest first", unused = "Unused longest", name = "Name"
    var id: String { rawValue }
    func apply(_ items: [CleanupItem]) -> [CleanupItem] {
        switch self {
        case .size: items.sorted { ($0.weight, $1.title) > ($1.weight, $0.title) }
        case .unused: items.sorted { ($0.lastUsed ?? .distantFuture, $1.weight) < ($1.lastUsed ?? .distantFuture, $0.weight) }
        case .name: items.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
    }
}

func countText(_ n: Int, _ one: String, _ many: String? = nil) -> String { "\(n.formatted()) \(n == 1 ? one : many ?? one + "s")" }

func usedText(_ d: Date) -> String {
    // Relative text for "a few seconds from now" would read oddly.
    d > Date() ? "today" : Calendar.current.isDateInToday(d) ? "today" : d.formatted(.relative(presentation: .numeric))
}

/// Which apps are open right now, kept current so "Quit X first" is only said when it is true.
@MainActor @Observable final class RunningApps {
    static let shared = RunningApps()
    private(set) var ids: Set<String> = []
    private init() {
        refresh()
        for n in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: n, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { RunningApps.shared.refresh() }
            }
        }
    }
    private func refresh() { ids = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)) }
    func blocking(_ item: CleanupItem) -> AppRef? { item.blockingApps.first { ids.contains($0.bundleID) } }
}

@MainActor enum Icons {
    private static let cache = NSCache<NSString, NSImage>()
    private static func cached(_ key: String, _ make: () -> NSImage) -> NSImage {
        if let i = cache.object(forKey: key as NSString) { return i }
        let i = make(); cache.setObject(i, forKey: key as NSString); return i
    }
    static func app(_ path: String) -> NSImage { cached(path) { NSWorkspace.shared.icon(forFile: path) } }
    /// By file type only, so nothing is read from disk.
    static func file(named name: String) -> NSImage {
        let ext = (name as NSString).pathExtension.lowercased()
        return cached("." + ext) { NSWorkspace.shared.icon(for: UTType(filenameExtension: ext) ?? .data) }
    }
}

/// A calm highlighted note with an icon. The icon carries the colour, the text stays readable.
struct Note<Trailing: View>: View {
    let symbol: String, color: Color, text: String
    let trailing: Trailing
    init(_ text: String, symbol: String, color: Color, @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.text = text; self.symbol = symbol; self.color = color; self.trailing = trailing()
    }
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(color).accessibilityHidden(true)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            trailing
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(color.opacity(0.11), in: .rect(cornerRadius: 10))
    }
}

extension View {
    /// Plain buttons keep normal text contrast whatever tint the app sets; accents are set where they matter.
    func neutralTint() -> some View { tint(nil) }
}
