import AppKit
import CleanerCore
import SwiftUI
import UICore
import UILists

@MainActor func scrollView(_ w: NSWindow) -> NSScrollView? {
    func find(_ v: NSView) -> [NSScrollView] { ((v as? NSScrollView).map { [$0] } ?? []) + v.subviews.flatMap(find) }
    return w.contentView.flatMap { find($0).max { $0.frame.height < $1.frame.height } }
}
/// Point measured from the top left, sent only to our own hidden window.
@MainActor func click(_ w: NSWindow, x: CGFloat, y: CGFloat) async {
    let p = NSPoint(x: x, y: w.contentView!.bounds.height - y)
    for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        if let e = NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { w.sendEvent(e) }
        await settle(0.05)
    }
}
@MainActor func type(_ w: NSWindow, _ chars: String, code: UInt16) {
    for t in [NSEvent.EventType.keyDown, .keyUp] {
        if let e = NSEvent.keyEvent(with: t, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) {
            if t == .keyDown, w.performKeyEquivalent(with: e) { return }
            w.sendEvent(e)
        }
    }
}
// SwiftUI's accessibility nodes don't declare the protocol, only answer to its methods.
@MainActor private func ask(_ o: NSObject, _ what: String) -> Any? {
    let s = NSSelectorFromString(what); return o.responds(to: s) ? o.perform(s)?.takeUnretainedValue() : nil
}
/// Everything VoiceOver can reach: element, role, spoken name.
@MainActor func spoken(_ w: NSWindow) -> [(node: NSObject, role: String, name: String)] {
    var out: [(NSObject, String, String)] = []
    func walk(_ o: NSObject, _ depth: Int) {
        guard depth < 60, ask(o, "accessibilityRole") as? String != "AXScrollBar" else { return }
        let name = [ask(o, "accessibilityLabel"), ask(o, "accessibilityTitle"), ask(o, "accessibilityValue")].compactMap { $0 as? String }.first { !$0.isEmpty } ?? ""
        out.append((o, ask(o, "accessibilityRole") as? String ?? "", name))
        for c in ask(o, "accessibilityChildren") as? [NSObject] ?? [] { walk(c, depth + 1) }
    }
    walk(w.contentView!, 0); return out
}
/// Presses a control the way VoiceOver would, by its spoken name. Also proves the name exists.
@MainActor @discardableResult func press(_ w: NSWindow, title: String) -> Bool {
    guard let n = spoken(w).first(where: { $0.name == title && $0.role != "AXStaticText" })?.node else { return false }
    let s = NSSelectorFromString("accessibilityPerformPress")
    guard n.responds(to: s) else { return false }
    _ = n.perform(s); return true
}

@MainActor func check() async throws {
    var bad = 0
    func expect(_ what: String, _ ok: Bool) { print(ok ? "ok    " : "FAIL  ", what); if !ok { bad += 1 } }
    let size = CGSize(width: 680, height: 560)

    let m = await ready(EdgeEngine())
    expect("nothing is ticked after a scan", m.selection.isEmpty)
    var w = host(CleanupScreen(model: m), size); await settle()
    expect("VoiceOver can press 'Select all safe'", press(w, title: "Select all 6 safe items")); await settle()
    let safe = Set(EdgeEngine.sample.filter { $0.tier == .safe }.map(\.id))
    expect("Select all ticks exactly the safe items", m.selection == safe)
    m.selection = []; await settle()
    await click(w, x: 300, y: 240); await settle()
    expect("clicking a row body ticks nothing", m.selection.isEmpty)
    expect("clicking a row body opens its details", spoken(w).contains { $0.name == "Reveal ms-python.python-26.1.1-darwin-arm64 in Finder" })
    await click(w, x: 300, y: 240); await settle()
    expect("clicking it again closes them", !spoken(w).contains { $0.name.hasPrefix("Reveal openai") })
    await click(w, x: 42, y: 220); await settle()
    expect("clicking a checkbox ticks one item", m.selection.count == 1)
    m.selection = []
    // Keyboard: focus list, move down twice, tick.
    let nameless = spoken(w).filter { ["AXButton", "AXCheckBox", "AXPopUpButton", "AXTextField"].contains($0.role) && $0.name.isEmpty }
    expect("every control has a spoken name", nameless.isEmpty)
    if ProcessInfo.processInfo.environment["AXDUMP"] != nil { for n in spoken(w) { print("     ", n.role, "|", n.name) } }
    await click(w, x: 660, y: 330); await settle(0.1)
    for c in ["\u{F701}", " "] { type(w, c, code: c == " " ? 49 : 125); await settle(0.1) }
    expect("arrow down and Space tick the next item", m.selection == ["vsix"])
    w.close()

    w = host(AppsScreen(model: m), size); await settle(); m.selection = []
    await click(w, x: 120, y: 150); await settle()
    let docker = m.apps!.apps[0]
    expect("Uninstall opens the confirmation sheet", press(w, title: "Uninstall…")); await settle()
    expect("with the app and all its data", Set(m.pendingPlan?.items.map(\.id) ?? []) == Set([docker.bundleItem.id] + docker.data.map(\.id)) && m.lastReport == nil)
    m.pendingPlan = nil; w.close()

    // Sheet: Return and Escape cancel, only the button removes.
    for (name, chars, code) in [("Return", "\r", UInt16(36)), ("Escape", "\u{1b}", 53)] {
        let s = try await sandbox("key" + name, failing: false), p = s.pendingPlan!
        w = host(ConfirmRemovalSheet(model: s, plan: p), CGSize(width: 640, height: 560)); await settle()
        type(w, chars, code: code); await settle(0.5)
        expect("\(name) closes the sheet", s.pendingPlan == nil)
        expect("\(name) removes nothing", s.lastReport == nil && s.removing == nil && p.removals.allSatisfy { FileManager.default.fileExists(atPath: $0.path!) })
        w.close()
    }
    let s = try await sandbox("press", failing: false), p = s.pendingPlan!
    w = host(ConfirmRemovalSheet(model: s, plan: p), CGSize(width: 640, height: 560)); await settle()
    let said = Set(spoken(w).map(\.name))
    expect("the sheet lists all \(p.removals.count) paths in full", p.removals.count == 4 && p.removals.allSatisfy { said.contains($0.path!) })
    expect("the action button is found by its full wording", press(w, title: "Delete 2 for good (\(Bytes.string(gb(3.77)))) and move 1 to the Trash (\(Bytes.string(gb(1.2))))")); await settle(0.6)
    expect("the button removes exactly the plan", s.lastReport?.removedItemIDs.count == 3 && p.removals.allSatisfy { !FileManager.default.fileExists(atPath: $0.path!) })
    w.close()

    // 2,000 rows.
    let big = await ready(EdgeEngine(mode: .many))
    var t = Date(); w = host(CleanupScreen(model: big), size); w.contentView!.layoutSubtreeIfNeeded(); let first = Date().timeIntervalSince(t)
    await settle()
    func ms(_ d: Double) -> String { String(format: "%.1f ms", d * 1000) }
    if let sv = scrollView(w), let rep = w.contentView!.bitmapImageRepForCachingDisplay(in: w.contentView!.bounds) {
        var times: [Double] = []
        for i in 0..<240 {
            t = Date(); sv.contentView.scroll(to: NSPoint(x: 0, y: Double(i) * 160)); sv.reflectScrolledClipView(sv.contentView)
            w.contentView!.layoutSubtreeIfNeeded(); times.append(Date().timeIntervalSince(t)); await Task.yield()
        }
        times.sort()
        print("      \(big.cleanup!.count) rows: first layout \(ms(first)), scroll step median \(ms(times[120])), 95% \(ms(times[228])), worst \(ms(times[239])), content height \(Int(sv.documentView!.frame.height))")
        t = Date(); big.toggle(big.cleanup![20]); await Task.yield(); w.contentView!.layoutSubtreeIfNeeded(); print("      tick one item:", ms(Date().timeIntervalSince(t)))
        t = Date(); w.contentView!.cacheDisplay(in: w.contentView!.bounds, to: rep); print("      draw whole window:", ms(Date().timeIntervalSince(t)))
    }
    print(bad == 0 ? "all checks passed" : "\(bad) checks failed")
}
