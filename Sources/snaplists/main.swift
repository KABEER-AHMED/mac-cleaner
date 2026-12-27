// Usage: snaplists <folder> [name filter]   Renders every list screen to PNG without showing a window.
//        snaplists <folder> --check         Clicks and types into hidden windows and reports what happened.
import AppKit
import CleanerCore
import SwiftUI
import UICore
import UILists

/// Never on screen, but tells SwiftUI it is active so controls look and react normally.
final class HiddenWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
    override var canBecomeKey: Bool { true }
}

@MainActor func host(_ v: some View, _ size: CGSize, dark: Bool = false) -> HiddenWindow {
    let w = HiddenWindow(contentRect: .init(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    w.isReleasedWhenClosed = false
    w.contentView = NSHostingView(rootView: v.frame(width: size.width, height: size.height).background(Color(nsColor: .windowBackgroundColor)).tint(Theme.accent).environment(\.controlActiveState, .key))
    // Fully transparent, far off screen and never in front: SwiftUI only delivers clicks to a window that is ordered in.
    w.alphaValue = 0; w.setFrameOrigin(NSPoint(x: -20_000, y: -20_000)); w.orderBack(nil)
    w.layoutIfNeeded()
    return w
}
@MainActor func settle(_ s: Double = 0.25) async { try? await Task.sleep(for: .seconds(s)) }

@MainActor func save(_ w: NSWindow, _ file: String) {
    guard let v = w.contentView, let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(v.bounds.width * 2), pixelsHigh: Int(v.bounds.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
    r.size = v.bounds.size
    v.layoutSubtreeIfNeeded(); v.cacheDisplay(in: v.bounds, to: r)
    try! r.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: file))
}

@MainActor func ready(_ e: some CleanerEngine) async -> AppModel { let m = AppModel(engine: e); await m.startScan(); return m }
@MainActor func started(_ mode: EdgeEngine.Mode) async -> AppModel { let m = AppModel(engine: EdgeEngine(mode: mode)); Task { await m.startScan() }; await settle(0.15); return m }

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "snaps"
let option = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : ""
try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
let realOut = realpath(out, nil).map { p in defer { free(p) }; return String(cString: p) }!
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
// Makes SwiftUI build its VoiceOver tree in this process, so checks can press buttons by name.
_ = app.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true, with: "AXEnhancedUserInterface")

var sandboxes: [String] = []
@MainActor func sandbox(_ name: String, failing: Bool) async throws -> AppModel {
    let f = realOut + "/sandbox-" + name + "-" + UUID().uuidString
    sandboxes.append(f)
    let e = try SandboxEngine(folder: f, failing: failing), m = await ready(e)
    await m.review(e.items)
    // Edited after the list was made, so the real Remover refuses it.
    if failing { try Data("changed".utf8).write(to: URL(fileURLWithPath: f + "/home/Downloads/film.mkv")) }
    return m
}

@MainActor func snapshots() async throws {
    let small = CGSize(width: 680, height: 560), big = CGSize(width: 1060, height: 820)
    func shot(_ name: String, _ sizes: [CGSize], _ v: some View, wait: Double = 0.25, act: ((HiddenWindow) async -> Void)? = nil) async {
        guard option.isEmpty || name.contains(option) else { return }
        for dark in [false, true] { for s in sizes {
            let w = host(v, s, dark: dark); await settle(wait); if let act { await act(w); await settle() }
            save(w, "\(realOut)/\(name)-\(Int(s.width))x\(Int(s.height))-\(dark ? "dark" : "light").png"); w.close()
        } }
    }
    let m = await ready(EdgeEngine())
    m.selection = ["ext", "npm", "orn", "docker", "Containers/com.docker.docker", "/Users/me/Downloads/Slides.pdf", "f.Summer.Trip.2024.mkv"]
    await shot("cleanup", [small, big], CleanupScreen(model: m))
    await shot("cleanup-end", [small], CleanupScreen(model: m)) { w in scrollView(w)?.documentView?.scroll(NSPoint(x: 0, y: 1e6)) }
    await shot("cleanup-open", [small], CleanupScreen(model: m)) { w in await click(w, x: 300, y: 240) }
    await shot("ai", [small, big], AIModelsScreen(model: m))
    await shot("developer", [small, big], DeveloperScreen(model: m))
    await shot("apps", [small, big], AppsScreen(model: m))
    await shot("apps-docker", [small, big], AppsScreen(model: m)) { w in await click(w, x: 120, y: 175) }
    await shot("apps-open", [small], AppsScreen(model: m)) { w in await click(w, x: 120, y: 260) }
    await shot("files", [small, big], FilesScreen(model: m))
    await shot("dupes-start", [small], FilesScreen(model: m, tab: .duplicates))
    await m.findDuplicates()
    await shot("dupes", [small, big], FilesScreen(model: m, tab: .duplicates))
    await shot("history", [small, big], HistoryScreen(model: m))

    let idle = AppModel(engine: EdgeEngine()), scanning = await started(.hangScan), failed = await ready(EdgeEngine(mode: .failScan)), working = await started(.hangAfterScan), empty = await ready(EdgeEngine(mode: .empty))
    await shot("state-idle", [small], CleanupScreen(model: idle))
    await shot("state-scanning", [small], AppsScreen(model: scanning))
    await shot("state-failed", [small], CleanupScreen(model: failed))
    await shot("state-working", [small], AIModelsScreen(model: working))
    Task { await working.findDuplicates() }; await settle(0.1)
    await shot("state-comparing", [small], FilesScreen(model: working, tab: .duplicates))
    await shot("state-empty", [small], CleanupScreen(model: empty))
    await shot("state-empty-history", [small], HistoryScreen(model: empty))

    // The confirmation sheet, at the size it chooses for itself.
    func sheet(_ name: String, _ ids: [String]) async {
        await m.review(EdgeEngine.sample.filter { ids.contains($0.id) })
        guard let p = m.pendingPlan else { return }
        let v = ConfirmRemovalSheet(model: m, plan: p), s = NSHostingController(rootView: v).view.fittingSize
        await shot("sheet-" + name, [CGSize(width: 640, height: max(s.height, 340)), CGSize(width: 640, height: 560)], v)
        m.pendingPlan = nil
    }
    await sheet("mixed", ["ext", "npm", "docker", "sim", "orn", "orn8", "qwen"])
    await sheet("trash", ["orn", "nm"])
    await sheet("one", ["jb"])
    await sheet("refused", ["qwen"])
    let bad = try await sandbox("snap", failing: true)
    if let p = bad.pendingPlan { await shot("sheet-real", [CGSize(width: 640, height: 560)], ConfirmRemovalSheet(model: bad, plan: p)); await bad.confirm(p) }
    let good = try await sandbox("good", failing: false)
    if let p = good.pendingPlan { await good.confirm(p) }
    let busy = await ready(EdgeEngine(mode: .hangRemoval)); await busy.review(EdgeEngine.sample.filter { $0.blockingApps.isEmpty })
    if let p = busy.pendingPlan { Task { await busy.confirm(p) } }; await settle(0.1)
    let bar = CGSize(width: 680, height: 110), wide = CGSize(width: 1060, height: 110)
    await shot("bar-busy", [bar, wide], RemovalStatusBar(model: busy))
    await shot("bar-good", [bar, wide], RemovalStatusBar(model: good))
    await shot("bar-bad", [bar], RemovalStatusBar(model: bad))
    await shot("bar-bad-open", [CGSize(width: 680, height: 260)], RemovalStatusBar(model: bad)) { w in press(w, title: "Show Reasons") }
}

if option == "--check" { try await check() } else { try await snapshots() }
for f in sandboxes { try? FileManager.default.removeItem(atPath: f) } // made by this run, inside the output folder
exit(0)
