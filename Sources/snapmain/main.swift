import AppKit
import CleanerCore
import SwiftUI
import UICore
import UIMain

/// MockEngine with a few extra states. Made-up data only.
struct SnapEngine: CleanerEngine {
    enum Mode { case plain, stuck, crowded, broken }
    /// Turned on after a scan, to show the "access is on" notice.
    @MainActor static var granted = false
    let mode: Mode
    var access = false
    let base = MockEngine()
    func hasFullDiskAccess() async -> Bool { let g = await Self.granted; return access || g }
    func volumeFacts() async throws -> VolumeFacts { try await base.volumeFacts() }
    func scan(progress: @escaping @Sendable (ScanProgress) -> Void) async throws -> ScanResult {
        if mode == .stuck {
            progress(.init(files: 1_204_311, directories: 210_482, bytes: 180_400_000_000, currentPath: "/System/Volumes/Data/Users/me/Library/Application Support/Code/CachedExtensionVSIXs"))
            try await Task.sleep(for: .seconds(3600))
        }
        if mode == .broken { throw NSError(domain: "snap", code: 1, userInfo: [NSLocalizedDescriptionKey: "The disk was busy for too long. Your files were not touched."]) }
        if mode == .crowded { return Checks.crowded(try await volumeFacts()) }
        return try await base.scan(progress: progress)
    }
    func cleanupItems(_ s: ScanResult) async -> [CleanupItem] { await base.cleanupItems(s) }
    func appInventory(_ s: ScanResult) async -> AppInventory { await base.appInventory(s) }
    func largeFiles(_ s: ScanResult) async -> [CleanupItem] { await base.largeFiles(s) }
    func duplicates(_ s: ScanResult, progress: @escaping @Sendable (Double, String) -> Void) async throws -> [DuplicateGroup] { try await base.duplicates(s, progress: progress) }
    func prepare(_ items: [CleanupItem]) async -> RemovalPlan { await base.prepare(items) }
    func execute(_ plan: RemovalPlan, progress: @escaping @Sendable (Int, Int, String) -> Void) async -> RemovalReport { await base.execute(plan, progress: progress) }
    func history() async -> [HistoryEntry] { await base.history() }
}

@MainActor func pump(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }

/// Says it is the key window without taking focus from anything; tap gestures skip windows that are not key.
final class QuietWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
    override func constrainFrameRect(_ r: NSRect, to screen: NSScreen?) -> NSRect { r }
}

@MainActor func window(_ view: some View, _ size: CGSize, dark: Bool) -> NSWindow {
    let w = QuietWindow(contentRect: CGRect(origin: CGPoint(x: -20000, y: -20000), size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    w.isReleasedWhenClosed = false
    w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    w.contentView = NSHostingView(rootView: view.environment(\.controlActiveState, .key))
    w.setContentSize(size)
    return w
}

@MainActor func save(_ w: NSWindow, _ file: String, to dir: URL) {
    w.layoutIfNeeded()
    guard let v = w.contentView?.superview ?? w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { print("no image: \(file)"); return }
    v.cacheDisplay(in: v.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: dir.appending(path: file))
    print(file)
}

@MainActor func tables(_ v: NSView) -> [NSTableView] { v.subviews.flatMap { ($0 as? NSTableView).map { [$0] } ?? tables($0) } }

/// Sends real mouse and key events to the off-screen window, to check that clicking and shortcuts work.
@MainActor func interact(to dir: URL) {
    let model = AppModel(engine: SnapEngine(mode: .plain)); model.screen = .explorer
    Task { await model.startScan() }
    let w = window(RootView(model: model) { Text($0.title) } confirm: { p in Text("Confirm \(p.items.count)").padding(80) } status: { Text("Status bar").padding().frame(maxWidth: .infinity).background(.thinMaterial) }.flat(), CGSize(width: 1100, height: 720), dark: false)
    w.styleMask = [.borderless]; w.setFrame(CGRect(x: -20000, y: -20000, width: 1100, height: 720), display: true)
    w.alphaValue = 0; w.ignoresMouseEvents = true; w.orderBack(nil)  // far off screen and see-through; SwiftUI ignores clicks in windows that were never ordered in
    pump(0.9); save(w, "act-0-start.png", to: dir)
    print("window:", w.frame, "content:", w.contentView!.frame)
    func click(_ x: CGFloat, _ fromTop: CGFloat, _ count: Int = 1) {
        for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            w.sendEvent(NSEvent.mouseEvent(with: t, location: CGPoint(x: x, y: w.contentView!.bounds.height - fromTop), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: t == .leftMouseDown ? 1 : 0)!)
            pump(0.05)
        }
        pump(0.5)
    }
    func key(_ c: String, _ code: UInt16) {
        let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: code)!
        print("⌘\(c.unicodeScalars.first!.value) handled:", w.performKeyEquivalent(with: e)); pump(0.5)
    }
    click(320, 99); click(400, 250); save(w, "act-1-opened.png", to: dir)
    func plain(_ c: String, _ code: UInt16) {
        w.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: code)!); pump(0.5)
    }
    click(930, 134); print("focus:", w.firstResponder.map { String(describing: type(of: $0)) } ?? "none"); save(w, "act-1b-list-pick.png", to: dir)
    if let lists = w.contentView.map(tables), let t = lists.max(by: { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }) { print("focus list:", w.makeFirstResponder(t)); pump(0.2) }
    plain("\u{F703}", 124); save(w, "act-1c-list-open.png", to: dir)
    key("[", 33); save(w, "act-2-back.png", to: dir)
    key("]", 30); key("\u{F700}", 126); save(w, "act-3-up.png", to: dir)
    key("1", 18); print("screen after ⌘1:", model.screen); save(w, "act-4-overview.png", to: dir)
    click(500, 115); print("screen after clicking the Developer part of the bar:", model.screen)
    Task { await model.review(model.cleanup ?? []) }; pump(1)
    print("sheet shown:", w.attachedSheet != nil)
}

@MainActor func snap(_ name: String, _ size: CGSize, dark: Bool, mode: SnapEngine.Mode = .plain, access: Bool = false, screen: Screen = .overview, path: String? = nil, select: String? = nil, kind: DiskKind? = nil, start: Bool = true, split: Bool = false, to dir: URL) {
    let model = AppModel(engine: SnapEngine(mode: mode, access: access))
    model.screen = screen
    if start { Task { await model.startScan() } }
    let root = RootView(model: model) { Text($0.title) } confirm: { _ in Text("Confirm") } status: { EmptyView() }.exploring(path, select: select, pointingAt: kind)
    let shown = split ? AnyView(root) : AnyView(root.flat())
    let w = window(shown, size, dark: dark)
    pump(0.9)
    if name == "access-new" { SnapEngine.granted = true; Task { await model.refreshAccess() }; pump(0.4); SnapEngine.granted = false }
    save(w, "\(name)-\(Int(size.width))-\(dark ? "dark" : "light").png", to: dir)
    w.close()
}

if CommandLine.arguments.dropFirst().first == "--check" { exit(Checks.run() ? 0 : 1) }
guard let out = CommandLine.arguments.dropFirst().first else { print("usage: snapmain <folder> [name filter, or: act] | --check"); exit(2) }
let dir = URL(fileURLWithPath: out), only = CommandLine.arguments.dropFirst(2).first ?? ""
try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
NSApplication.shared.setActivationPolicy(.prohibited)
if only == "act" { interact(to: dir); exit(0) }
for size in [CGSize(width: 1100, height: 720), CGSize(width: 900, height: 600)] {
    for dark in [false, true] {
        func go(_ n: String, _ s: CGSize? = nil, mode: SnapEngine.Mode = .plain, access: Bool = false, screen: Screen = .overview, path: String? = nil, select: String? = nil, kind: DiskKind? = nil, start: Bool = true, split: Bool = false) {
            if only.isEmpty || n.contains(only) { snap(n, s ?? size, dark: dark, mode: mode, access: access, screen: screen, path: path, select: select, kind: kind, start: start, split: split, to: dir) }
        }
        go("first-run", start: false)
        go("real-split", screen: .explorer, split: true)
        go("overview-hover", kind: .hidden)
        go("explorer-pick", screen: .explorer, path: "/Users/me", select: "d:.vscode")
        go("scanning", mode: .stuck)
        go("failed", mode: .broken)
        go("access-new")
        go("overview")
        go("overview-tall", CGSize(width: size.width, height: 1280))
        go("explorer", screen: .explorer)
        go("explorer-home", screen: .explorer, path: "/Users/me/Library")
        go("explorer-crowded", mode: .crowded, screen: .explorer, path: "/Users/me")
    }
}
