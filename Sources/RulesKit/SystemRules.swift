import CleanerCore
import Foundation

/// Browser data, logs, installers, and the parts macOS looks after itself.
extension CleanupRules {
    // MARK: Browsers (look only)

    func browserData(_ c: RuleContext) -> [CleanupItem] {
        var out: [CleanupItem?] = []
        let warning = "Files this site stored on your Mac. Clearing them signs you out, and anything the site hasn't uploaded yet, such as unsent messages or offline notes, is lost."
        func sites(_ groups: [String: [DirNode]], _ browser: String, _ how: (String) -> String) {
            var rest: [DirNode] = [], others = 0
            for (site, nodes) in groups {
                if nodes.reduce(0, { $0 + $1.totalAllocated }) < 100_000_000 { rest += nodes; others += 1; continue }
                out.append(c.item(nodes.sorted { $0.totalAllocated > $1.totalAllocated }, id: "site:\(browser):\(site)", .browserData, "\(site) in \(browser)", warning, tier: .info, method: .manual(how(site))))
            }
            if var small = c.item(rest.sorted { $0.totalAllocated > $1.totalAllocated }, id: "site:\(browser):other", .browserData, others == 1 ? "One smaller site in \(browser)" : "\(others) smaller sites in \(browser)", warning, tier: .info, method: .manual(how("the site"))) {
                small.paths = Array(small.paths.prefix(20)) // there can be thousands
                out.append(small)
            }
        }
        for (folder, browser) in [("zen", "Zen"), ("Firefox", "Firefox")] {
            var groups: [String: [DirNode]] = [:]
            for p in c.node("Library/Application Support/\(folder)/Profiles")?.children ?? [] {
                for s in p.at("storage/default")?.children ?? [] { if let host = Self.mozillaSite(s.name) { groups[host, default: []].append(s) } }
            }
            sites(groups, browser) { "In \(browser), open Settings › Privacy & Security › Cookies and Site Data › Manage Data, search for \($0), then choose Remove Selected and Save Changes." }
            out.append(c.info(c.node("Library/Caches/\(folder)"), .browserData, "\(browser) cache", "Pages and pictures \(browser) saved to load faster. It belongs to your \(browser) profile, which Mac Cleaner never changes.",
                              how: "In \(browser), open Settings › Privacy & Security › Cookies and Site Data › Clear Data. Tick only the cached files to stay signed in."))
        }
        var groups: [String: [DirNode]] = [:]
        for p in c.node("Library/Application Support/Google/Chrome")?.children ?? [] {
            for s in p.child(named: "IndexedDB")?.children ?? [] { if let host = Self.chromeSite(s.name) { groups[host, default: []].append(s) } }
        }
        sites(groups, "Chrome") { "In Chrome, open chrome://settings/content/all, search for \($0), then click the bin next to it." }
        return out.compactMap { $0 }
    }

    /// "https+++www.youtube.com^partitionKey=..." -> "youtube.com"
    static func mozillaSite(_ folder: String) -> String? {
        let origin = folder.split(separator: "^", maxSplits: 1).first.map(String.init) ?? folder
        guard let r = origin.range(of: "+++"), origin.hasPrefix("http") else { return nil }
        let host = origin[r.upperBound...].replacing("+", with: ":")
        return host.isEmpty ? nil : withoutWWW(String(host))
    }
    /// "https_www.youtube.com_0.indexeddb.leveldb" -> "youtube.com"
    static func chromeSite(_ folder: String) -> String? { folder.wholeMatch(of: /https?_(.+)_\d+\.indexeddb\.(leveldb|blob)/).map { withoutWWW(String($0.1)) } }
    private static func withoutWWW(_ host: String) -> String { host.hasPrefix("www.") ? String(host.dropFirst(4)) : host }

    // MARK: Logs

    func logs(_ c: RuleContext) -> [CleanupItem] {
        func text(_ who: String) -> String { "Notes \(who) wrote about what it was doing, useful only when tracking down a problem. New ones start by themselves." }
        var out = (c.node("Library/Logs")?.children ?? []).map { n -> CleanupItem? in
            // Homebrew's are part of its own cleanup.
            guard !n.name.lowercased().contains("com.apple."), n.name != "Homebrew" else { return nil }
            if n.name == "DiagnosticReports" { return c.item(n, .logs, "Crash reports", "Reports written when apps crashed. Only useful if you want to send one to a developer.", tier: .safe, method: .deleteRebuildable) }
            let app = n.name == "Claude" ? Known.claude : c.apps[n.name]
            return c.item(n, .logs, "\(app?.name ?? n.name) logs", text(app?.name ?? n.name), tier: .safe, method: .deleteRebuildable, apps: app.map { [$0] } ?? [])
        }
        out.append(c.item(c.node(".lmstudio/server-logs"), .logs, "LM Studio logs", text("LM Studio"), tier: .safe, method: .trash, apps: [Known.lmStudio]))
        out.append(c.item(c.node(".ollama/logs"), .logs, "Ollama logs", text("Ollama"), tier: .safe, method: .trash, apps: [Known.ollama]))
        return out.compactMap { $0 }
    }

    // MARK: Installers

    func installers(_ c: RuleContext, mounted: Set<String>?) -> [CleanupItem] {
        var out: [CleanupItem] = []
        let open = Set((mounted ?? []).map { $0.lowercased() })
        func walk(_ n: DirNode) {
            for f in n.files {
                let ext = (f.name as NSString).pathExtension.lowercased(), path = c.path(n) + "/" + f.name
                guard ["dmg", "pkg", "xip", "iso"].contains(ext) else { continue }
                let text = ext == "iso" ? "A disc image, often used to install a system in a virtual machine. Check that you don't need it before removing it." : "An installer you downloaded\(f.changed.map { " (\($0.formatted(date: .abbreviated, time: .omitted)))" } ?? ""). Once the app is installed you don't need it any more."
                guard var i = c.item(n, files: [f], .installers, f.name, text, tier: .review, method: .trash) else { continue }
                if open.contains(path.lowercased()) {
                    i.explanation = "An installer you downloaded. It is open right now. If its app only runs from the open image, drag the app to Applications first."
                    i.tier = .info; i.reclaimable = nil; i.method = .manual("Eject it in Finder, then scan again to remove it here.")
                }
                out.append(i)
            }
            for d in n.children where d.totalAllocated >= Self.minimum && !d.name.hasPrefix(".") && !d.name.hasSuffix(".app") && d.name != "node_modules" { walk(d) }
        }
        for f in ["Downloads", "Desktop"] { if let n = c.node(f) { walk(n) } }
        return out
    }

    // MARK: macOS (look only)

    func macOS(_ c: RuleContext) -> [CleanupItem] {
        var out = [
            c.info(c.node(".Trash"), .systemData, "Trash", "Things you already threw away. They keep using space until the Trash is emptied.", how: "Open the Trash, check what is in it, then choose Empty."),
            c.info(c.system("/macOS Install Data"), .systemData, "macOS update files", "Left from preparing or installing a macOS update. They belong to macOS.", how: "Open System Settings › General › Software Update and finish any waiting update, then restart. macOS normally removes these afterwards."),
            c.info(c.system("/private/var/folders"), .systemData, "Temporary files", "Working files of apps that are open or were open recently.", how: "Restart your Mac. macOS clears old temporary files by itself."),
            c.info(c.system("/private/tmp"), .systemData, "Shared temporary files", "Working files of apps and command line tools. Claude keeps files of its sessions here.", how: "Finish or save open Claude work, then restart your Mac. macOS also clears files here that nothing used for a few days."),
            c.info(c.node("Library/Application Support/MobileSync/Backup"), .systemData, "iPhone and iPad backups", "Backups of your devices stored on this Mac. A deleted backup can't be brought back.", how: "Connect the device, select it in Finder, and choose Manage Backups."),
        ].compactMap { $0 }

        let snapshots = c.scan.volume.localSnapshots
        if snapshots > 0 {
            out.append(CleanupItem(id: "macos:snapshots", category: .systemData, title: snapshots == 1 ? "Time Machine snapshot" : "Time Machine snapshots (\(snapshots))",
                                   explanation: "Hourly safety copies Time Machine keeps on this disk. They hold on to files you delete for up to a day, so free space can lag behind. macOS doesn't say how much they take.",
                                   paths: [], sizeOnDisk: 0, reclaimable: nil, tier: .info, method: .manual("Wait: macOS removes them after about a day, or sooner when space runs low. To stop new ones, turn off automatic backups in System Settings › General › Time Machine.")))
        }
        // Simulator versions are in the same place but have rules of their own.
        let assets = (c.system("/System/Library/AssetsV2")?.children ?? []).filter { !$0.name.contains("SimulatorRuntime") && $0.totalAllocated >= 1_000_000 }.sorted { $0.totalAllocated > $1.totalAllocated }
        if let i = c.item(assets, id: "macos-assets", .systemData, "Siri, Apple Intelligence and other extras", "Voices, dictation, language and photo features, and Xcode's documentation, which macOS downloads as needed.", tier: .info,
                          method: .manual("macOS manages these. Turning off features you don't use, such as Apple Intelligence or extra Siri voices, in System Settings may free some of it.")) { out.append(i) }
        if let vm = c.system("/private/var/vm"), let i = c.item(vm, files: vm.files, id: "sleep-image", .systemData, "Sleep file", "Where macOS keeps what is in memory when your Mac sleeps on low battery.", tier: .info, method: .manual("Leave it. macOS makes it again if it goes missing.")) { out.append(i) }
        if c.scan.volume.swapUsed >= Self.minimum {
            out.append(CleanupItem(id: "swap", category: .systemData, title: "Memory overflow (swap)", explanation: "When memory is full, macOS parks some of it on the disk. Big AI models are a common reason.", paths: [], sizeOnDisk: c.scan.volume.swapUsed, reclaimable: nil,
                                   tier: .info, method: .manual("Quit apps that use a lot of memory, or restart. macOS then gives the space back.")))
        }
        return out
    }
}
