import CleanerCore
import Foundation

/// Package managers, Xcode, simulators, Docker.
extension CleanupRules {
    func packageCaches(_ c: RuleContext) -> [CleanupItem] {
        func dl(_ tool: String) -> String { "Packages \(tool) keeps so it doesn't have to download them twice. The next install fetches what it needs and takes a little longer." }
        // Path, title, explanation, whether SafetyPolicy accepts deleting it directly.
        let table: [(String, String, String, Bool)] = [
            (".npm/_cacache", "npm downloads", dl("npm"), true),
            (".npm/_npx", "npx tools", "Tools you ran once with npx. They download again next time you run them. If one is running now, stop it first.", true),
            (".npm/_logs", "npm logs", "Notes npm wrote about past installs.", true),
            (".cache/uv", "uv downloads", "Python packages and tools uv keeps. Your environments keep working. If a tool started with uvx is running, stop it first.", true),
            (".cache/pip", "pip downloads", dl("pip"), true),
            (".cache/node-gyp", "Node build files", "Node.js files used to build native add-ons. They download again when needed.", true),
            (".cache/yarn", "Yarn downloads", dl("Yarn"), true),
            (".cache/pnpm", "pnpm downloads", dl("pnpm"), true),
            (".cargo/registry/cache", "Cargo downloads", dl("Cargo"), true),
            (".gradle/caches", "Gradle cache", "Packages and build results Gradle keeps. The next build downloads and rebuilds them, so it is slow once.", true),
            (".cocoapods/repos", "CocoaPods index", "CocoaPods' list of available packages. It downloads again the next time you install pods.", true),
            (".cargo/registry/src", "Cargo sources", "Unpacked packages. Cargo unpacks or downloads them again on the next build.", false),
            (".cargo/git", "Cargo git downloads", dl("Cargo"), false),
            ("go/pkg/mod", "Go modules", dl("Go"), false),
            (".bun/install/cache", "Bun downloads", dl("Bun"), false),
            (".yarn/berry/cache", "Yarn downloads", dl("Yarn"), false),
            (".nvm/.cache", "nvm downloads", "Installers for Node.js versions you already have. Your Node versions stay.", false),
            (".cache/fontconfig", "Font list cache", "Lists of your fonts kept by command line tools. They are rebuilt when needed. Your fonts stay.", false),
        ]
        // AI and editor apps start their add-ons (MCP servers) from these two folders, so the files are in use while such an app is open.
        let runsFrom: Set<String> = [".npm/_npx", ".cache/uv"], hosts = [Known.claude, Known.codex, Known.cursor, Known.code, Known.antigravity]
        var out = table.map { c.item(c.node($0.0), .developerCaches, $0.1, $0.2, tier: .safe, method: $0.3 ? .deleteRebuildable : .trash, apps: runsFrom.contains($0.0) ? hosts : []) }
        out.append(c.item(c.node(".cache/puppeteer"), .developerCaches, "Puppeteer browsers", "Browsers Puppeteer uses for automated tasks. They don't come back by themselves. Scripts that need one will ask you to run “npx puppeteer browsers install”.", tier: .review, method: .trash))
        // Worth a look first: these can hold things that don't come back by themselves.
        out.append(c.item(c.node(".m2/repository"), .developerCaches, "Maven packages", "Packages Maven downloaded. Any you built and installed yourself are in here too, and would need building again.", tier: .review, method: .trash))
        out.append(c.item(c.node("Library/pnpm/store"), .developerCaches, "pnpm store", "Packages shared by all your pnpm projects. Projects keep working, and space already shared with them doesn't come back.", tier: .review, method: .trash))
        out.append(c.item(c.node(".cache/codex-runtimes"), .developerCaches, "ChatGPT coding tools", "Python, Node and other tools the ChatGPT app downloaded for coding tasks. It should download them again the next time it needs them.", tier: .review, method: .trash, apps: [Known.codex]))

        let covered: Set<String> = ["huggingface", "uv", "pip", "puppeteer", "node-gyp", "yarn", "pnpm", "fontconfig", "codex-runtimes", "whisper", "torch", "lm-studio"]
        for n in c.node(".cache")?.children ?? [] where !covered.contains(n.name.lowercased()) {
            let warning = Self.holdsPreciousData(n) || n.children.contains { $0.name.lowercased().contains("profile") } ? " It may hold sign-ins or saved work, so look inside first." : ""
            out.append(c.item(n, .developerCaches, "\(Self.guessName(n.name)) cache", "Files the command line tool “\(n.name)” keeps. This one hasn't been checked, so it goes to the Trash and you can put it back." + warning, tier: .review, method: .trash))
        }
        return out.compactMap { $0 }
    }

    // MARK: Homebrew and Anaconda

    func homebrew(_ c: RuleContext, _ brew: BrewCleanup?) -> [CleanupItem] {
        let cache = c.node("Library/Caches/Homebrew")
        guard let brew else {
            return [c.item(cache, .developerCaches, "Homebrew downloads", "Installers Homebrew keeps after installing. Your apps and tools stay.", tier: .safe, method: .deleteRebuildable)].compactMap { $0 }
        }
        guard brew.bytes >= Self.minimum else { return [] }
        let text = brew.removesOldVersions ? "Downloaded installers, old logs, and earlier versions of tools you have since updated. The versions you use stay, but the earlier ones can't easily be brought back."
                                           : "Downloaded installers and old logs. Everything you installed stays."
        return [CleanupItem(id: "tool:brew-cleanup", category: .developerCaches, title: "Homebrew leftovers", explanation: text, paths: cache.map { [c.path($0)] } ?? [], sizeOnDisk: brew.bytes, reclaimable: brew.bytes,
                            tier: brew.removesOldVersions ? .review : .safe, method: .tool(.brewCleanup))]
    }

    func anaconda(_ c: RuleContext, _ cleanable: Int64?) -> [CleanupItem] {
        let pkgs = c.system("/opt/anaconda3/pkgs"), size = pkgs?.totalAllocated ?? 0
        let paths = pkgs.map { [c.path($0)] } ?? []
        if let cleanable {
            guard cleanable >= Self.minimum else { return [] }
            let shared = size > cleanable + 500_000_000 ? " The package folder looks far bigger (\(Bytes.string(size))), but your environments use the rest, so it stays." : ""
            return [CleanupItem(id: "tool:conda-clean", category: .developerCaches, title: "Anaconda downloads", explanation: "Package files already installed, plus packages no environment uses. Your environments stay." + shared,
                                paths: paths, sizeOnDisk: cleanable, reclaimable: cleanable, tier: .review, method: .tool(.condaClean))]
        }
        guard size >= Self.minimum else { return [] }
        return [CleanupItem(id: "tool:conda-clean", category: .developerCaches, title: "Anaconda downloads", explanation: "Package files kept after installing. Your environments stay. Many of these files are shared with your environments, so far less space may come back than the size shown.",
                            paths: paths, sizeOnDisk: size, reclaimable: nil, tier: .review, method: .tool(.condaClean))]
    }

    // MARK: Xcode and simulators

    func xcode(_ c: RuleContext) -> [CleanupItem] {
        var out: [CleanupItem?] = (c.node("Library/Developer/Xcode/DerivedData")?.children ?? []).map { n in
            // "MyApp-abcdefghijklmnopqrstuvwxyzab" -> "MyApp"
            let name = n.name.replacing(/-[a-z]{28}$/, with: ""), shared = n.name.hasSuffix(".noindex")
            return c.item(n, .developerCaches, shared ? "Xcode shared build cache" : "Xcode build · \(name)", "Build results and search index. Xcode makes them again, so the next build is slower. Your code stays.", tier: .safe, method: .deleteRebuildable, apps: [Known.xcode])
        }
        out += (c.node("Library/Developer/Xcode/iOS DeviceSupport")?.children ?? []).map { n in
            c.item(n, .developerCaches, "Device files · \(n.name)", "Copied from an iPhone or iPad so Xcode can debug on it. Xcode copies them again when you connect a device with this version.", tier: .safe, method: .deleteRebuildable, apps: [Known.xcode])
        }
        out.append(c.item(c.node("Library/Developer/Xcode/Archives"), .developerCaches, "Xcode archives", "Finished builds you archived, for example for the App Store. They don't come back, and you need them to read crash reports from released versions.", tier: .review, method: .trash, apps: [Known.xcode]))
        out.append(c.item(c.node("Library/Developer/CoreSimulator/Caches"), .simulators, "Simulator caches", "Temporary files simulators rebuild when they start.", tier: .safe, method: .deleteRebuildable, apps: [Known.simulator, Known.xcode]))
        return out.compactMap { $0 }
    }

    func simulators(_ c: RuleContext, runtimes: [SimulatorRuntime]?, unavailable: [String]?) -> [CleanupItem] {
        var out: [CleanupItem] = []
        let all = runtimes ?? []
        for r in all where r.bytes >= Self.minimum {
            let family = all.filter { $0.platform == r.platform }
            let newest = !family.contains { Self.isNewer($0, r) }
            // The path can point deep inside the download; the whole download is what goes.
            let folder = r.path.flatMap { p in p.range(of: ".asset").map { String(p[..<$0.upperBound]) } ?? p }, node = folder.flatMap { c.scan.node(atPath: $0) }
            let size = node.map(\.totalAllocated).flatMap { $0 >= Self.minimum ? $0 : nil } ?? r.bytes
            let title = "\(r.platform) \(r.version) simulator" + (family.contains { $0.version == r.version && $0.id != r.id } ? " (\(r.build))" : "")
            var text = newest ? "You probably want to keep this. It is your newest \(r.platform) simulator, and you need one to run apps on this Mac without a device."
                              : "Lets you test apps on \(r.platform) \(r.version). You have a newer one, so you only need this to check older versions."
            text += " Simulated devices on this version stop working. You can download it again in Xcode › Settings › Components."
            var item = CleanupItem(id: "runtime:" + r.id, category: .simulators, title: title, explanation: text, paths: folder.map { [ScanResult.display($0)] } ?? [], sizeOnDisk: size, reclaimable: size,
                                   tier: .review, method: .tool(.deleteSimulatorRuntime(uuid: r.id)), lastUsed: r.lastUsed, blockingApps: [Known.simulator])
            if !r.deletable { item.tier = .info; item.reclaimable = nil; item.method = .manual("Remove it in Xcode › Settings › Components.") }
            out.append(item)
        }

        let devices = c.node("Library/Developer/CoreSimulator/Devices"), dead = Set(unavailable ?? [])
        let gone = (devices?.children ?? []).filter { dead.contains($0.name) }, bytes = gone.reduce(0) { $0 + $1.totalAllocated }
        if bytes >= Self.minimum {
            out.append(CleanupItem(id: "tool:unavailable-simulators", category: .simulators, title: "Simulated devices that no longer work (\(gone.count))", explanation: "Their iOS version is no longer on this Mac, so they can't start. Any apps and test data inside them go too.",
                                   paths: gone.map(c.path), sizeOnDisk: bytes, reclaimable: gone.reduce(0) { $0 + $1.totalReclaimable }, tier: .review, method: .tool(.deleteUnavailableSimulators), lastUsed: gone.compactMap(\.changed).max()))
        }
        let live = (devices?.children ?? []).filter { !dead.contains($0.name) }
        if let i = c.item(live, id: "simulator-devices", .simulators, "Simulated iPhones and iPads (\(live.count))", "Apps and test data inside your simulated devices.", tier: .info, method: .manual("In Xcode, open Window › Devices and Simulators, select a simulator you don't need, and delete it.")) { out.append(i) }
        if let i = c.info(c.system("/Library/Developer/CoreSimulator/Caches"), .simulators, "Simulator system files", "Prepared copies that let simulators start quickly. They belong to macOS and shrink when you remove a simulator version.", how: "Remove simulator versions you don't need. To clear only this, run “xcrun simctl runtime dyld_shared_cache remove --all” in Terminal; simulators are slow to start once afterwards.") { out.append(i) }
        return out
    }
    private static func isNewer(_ a: SimulatorRuntime, _ b: SimulatorRuntime) -> Bool {
        let v = a.version.compare(b.version, options: .numeric)
        return v == .orderedDescending || (v == .orderedSame && a.build.compare(b.build, options: .numeric) == .orderedDescending)
    }

    // MARK: Docker

    func docker(_ c: RuleContext, _ usage: DockerUsage?) -> [CleanupItem] {
        var out: [CleanupItem] = []
        func add(_ part: DockerUsage.Part?, _ id: String, _ title: String, _ text: String, _ cmd: ToolCommand) {
            guard let part, (part.reclaimable ?? part.size ?? Self.minimum) >= Self.minimum else { return }
            out.append(CleanupItem(id: id, category: .docker, title: title, explanation: text + " macOS gets the space back a little later, once Docker shrinks its disk.", paths: [], sizeOnDisk: part.reclaimable ?? part.size ?? 0, reclaimable: part.reclaimable, tier: .review, method: .tool(cmd)))
        }
        add(usage?.buildCache, "tool:docker-build-cache", "Docker build cache", "Steps Docker saved from past image builds. The next build redoes them, so it is slower once.", .dockerPruneBuildCache)
        add(usage?.images, "tool:docker-images", "Docker images nothing uses", "Images without a container. Public ones can be pulled again. Images you built yourself and didn't upload have to be built again.", .dockerPruneUnusedImages)

        if let disk = c.node("Library/Containers/com.docker.docker/Data/vms/0/data") {
            let volumes = usage?.volumes?.size.map { $0 >= Self.minimum ? " Volumes hold \(Bytes.string($0)) of it." : "" } ?? ""
            let closed = usage == nil ? " Docker isn't answering right now. Open it, or restart it if it is already open, then scan again to see what can be cleared." : ""
            if let i = c.item(disk, files: disk.files.filter { $0.name == "Docker.raw" }, .docker, "Docker's disk", "Everything inside Docker: images, containers and volumes.\(volumes) Volumes can hold databases and other data you can't get back, so Mac Cleaner never touches them." + closed,
                              tier: .info, method: .manual("Open Docker Desktop to see and remove containers and volumes one by one.")) { out.append(i) }
        }
        return out
    }
}
