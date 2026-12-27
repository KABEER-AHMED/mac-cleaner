import CleanerCore
import Foundation
import Testing
@testable import RulesKit

@Suite struct RulesTests {
    private func find(_ items: [CleanupItem], _ path: String, _ f: Fixture) -> CleanupItem? { items.first { $0.paths.contains(f.full(path)) } }

    // MARK: Caches

    @Test func appCachesKnownAndUnknown() async throws {
        let f = try Fixture()
        try f.big("Library/Caches/Google/Chrome/Default/Cache/data")
        // Android Studio keeps the undo history for code here; it must never go along with Chrome's cache.
        try f.big("Library/Caches/Google/AndroidStudio2025.2/LocalHistory/x")
        try f.big("Library/Caches/pip/http/x")
        try f.big("Library/Caches/com.example.some-app/x")
        try f.big("Library/Caches/com.example.keeper/Saves/x")
        try f.big("Library/Caches/com.example.tiny/x", mb: 5)
        try f.big("Library/Caches/com.vendor.tool.ShipIt/x")
        for skipped in ["com.apple.Music", "GeoServices"] { try f.big("Library/Caches/\(skipped)/x") }
        let items = await f.items()

        let chrome = try #require(find(items, "Library/Caches/Google/Chrome", f))
        #expect(!items.contains { $0.paths.contains { $0.contains("AndroidStudio") || $0.hasSuffix("/Google") } })
        #expect(chrome.tier == .safe && chrome.method == .deleteRebuildable && chrome.blockingApps == [Known.chrome])
        #expect(chrome.sizeOnDisk == 30_000_000 && chrome.reclaimable == 30_000_000)
        #expect(find(items, "Library/Caches/pip", f)?.category == .developerCaches)
        let unknown = try #require(find(items, "Library/Caches/com.example.some-app", f))
        #expect(unknown.tier == .review && unknown.method == .trash && unknown.title == "Some app cache" && unknown.blockingApps.first?.bundleID == "com.example.some-app")
        #expect(find(items, "Library/Caches/com.example.keeper", f)?.explanation.contains("look inside") == true)
        #expect(find(items, "Library/Caches/com.vendor.tool.ShipIt", f)?.blockingApps.first?.bundleID == "com.vendor.tool")
        #expect(items.count == 5)
        #expect(await f.plan(items).refused.isEmpty)
    }

    @Test func namesComeFromInstalledApps() async throws {
        let f = try Fixture()
        try f.text("/Applications/Games/Fancy.app/Contents/Info.plist", #"<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>org.fancy.x1</string></dict></plist>"#)
        try f.big("Library/Caches/org.fancy.x1/a")
        try f.big("Library/Caches/fancy-updater/a")
        let items = await f.items()
        #expect(Set(items.map(\.title)) == ["Fancy cache", "Fancy update download"])
        #expect(items.allSatisfy { $0.blockingApps == [AppRef(bundleID: "org.fancy.x1", name: "Fancy")] })
    }

    @Test func jetBrainsKeepsLocalHistory() async throws {
        let f = try Fixture()
        for d in ["index", "full-line", "caches", "LocalHistory"] { try f.big("Library/Caches/JetBrains/PyCharm2026.2/\(d)/x") }
        let items = await f.items()
        #expect(items.count == 1 && items[0].title == "PyCharm 2026.2 search index")
        #expect(Set(items[0].paths) == [f.full("Library/Caches/JetBrains/PyCharm2026.2/index"), f.full("Library/Caches/JetBrains/PyCharm2026.2/full-line")])
        #expect(!items[0].blockingApps.isEmpty)
        #expect(await f.plan(items).refused.isEmpty)
    }

    @Test func electronCaches() async throws {
        let f = try Fixture()
        let s = "Library/Application Support/"
        for p in ["Notion/Cache/a", "Notion/Code Cache/a", "Notion/Local Storage/a", "Notion/Partitions/notion/Cache/a", "Notion/Partitions/notion/Service Worker/CacheStorage/a", "Notion/Partitions/notion/IndexedDB/a",
                  "Mystery/Cache/a", "Mystery/Local Storage/a", "NotElectron/Cache/a", "zen/Cache/a", "zen/Local Storage/a"] { try f.big(s + p) }
        let items = await f.items()
        let top = try #require(find(items, s + "Notion/Cache", f)), page = try #require(find(items, s + "Notion/Partitions/notion/Cache", f)), offline = try #require(find(items, s + "Notion/Partitions/notion/Service Worker/CacheStorage", f))
        #expect(top.paths.count == 2 && top.method == .deleteRebuildable && top.tier == .safe)
        #expect(page.method == .trash && page.tier == .safe)
        #expect(offline.tier == .review)
        let mystery = try #require(find(items, s + "Mystery/Cache", f))
        #expect(mystery.tier == .review && mystery.method == .trash)
        #expect(items.count == 4)
        #expect(!items.flatMap(\.paths).contains { $0.contains("Local Storage") || $0.contains("IndexedDB") || $0.contains("NotElectron") || $0.contains("/zen/") })
        #expect(await f.plan(items).refused.isEmpty)
    }

    @Test func sandboxedCaches() async throws {
        let f = try Fixture()
        try f.big("Library/Containers/com.vendor.app/Data/Library/Caches/a")
        try f.big("Library/Containers/com.apple.Safari/Data/Library/Caches/a")
        try f.big("Library/Group Containers/ABCDE12345.com.vendor.other/Library/Caches/a")
        let items = await f.items()
        #expect(Set(items.flatMap(\.blockingApps).map(\.bundleID)) == ["com.vendor.app", "com.vendor.other"])
        #expect(items.allSatisfy { $0.tier == .review && $0.method == .trash })
        #expect(await f.plan(items).refused.isEmpty)
    }

    // MARK: Editors

    private func ext(_ f: Fixture, _ n: String, mb: Int = 30, days: Int = 30) throws {
        try f.big(".vscode/extensions/\(n)/x", mb: mb, daysOld: days); try f.age(f.full(".vscode/extensions/\(n)"), days)
    }

    @Test func oldExtensionsOnly() async throws {
        let f = try Fixture()
        for n in ["openai.chatgpt-1.0.0-darwin-arm64", "openai.chatgpt-1.1.0-darwin-arm64", "openai.chatgpt-1.2.0-darwin-arm64", "a.kept-1.0.0", "gone.ext-2.0.0", "p.profile-1.0.0", "weird-folder"] { try ext(f, n) }
        try ext(f, "s.small-1.0.0", mb: 12); try ext(f, "s.little-1.0.0", mb: 12)
        try ext(f, "new.arrival-1.0.0", days: 0); try ext(f, "new.marked-1.0.0", days: 0)
        try f.json(".vscode/extensions/.obsolete", ["new.marked-1.0.0": true])
        // The first entry differs in letter case, the second only has a full path.
        try f.json(".vscode/extensions/extensions.json", [["relativeLocation": "OpenAI.chatgpt-1.2.0-darwin-arm64"], ["location": ["path": "/x/.vscode/extensions/a.kept-1.0.0"]]])
        try f.json("Library/Application Support/Code/User/profiles/ab12/extensions.json", [["relativeLocation": "p.profile-1.0.0"]])
        try f.big("Library/Application Support/Code/CachedExtensionVSIXs/a")
        let items = await f.items()

        let chat = try #require(items.first { $0.title == "Old ChatGPT extension copies (2)" })
        #expect(chat.paths == [f.full(".vscode/extensions/openai.chatgpt-1.0.0-darwin-arm64"), f.full(".vscode/extensions/openai.chatgpt-1.1.0-darwin-arm64")])
        #expect(chat.method == .deleteRebuildable && chat.blockingApps == [Known.code])
        #expect(items.contains { $0.title.hasPrefix("Removed extension") && $0.paths == [f.full(".vscode/extensions/gone.ext-2.0.0")] })
        #expect(items.first { $0.id.hasSuffix(":other") }?.paths.count == 2)
        #expect(find(items, "Library/Application Support/Code/CachedExtensionVSIXs", f)?.tier == .safe)
        #expect(items.count == 5)
        let all = items.flatMap(\.paths).joined()
        for never in ["1.2.0-darwin", "a.kept", "p.profile", "weird-folder", "new.arrival"] { #expect(!all.contains(never)) }
        #expect(all.contains("new.marked"))
        #expect(await f.plan(items).refused.isEmpty)
    }

    @Test(arguments: ["not json", "{}", "[]", #"[{"identifier":{"id":"a.b"}}]"#, #"[{"relativeLocation":""}]"#, #"["a.b-1.0.0"]"#])
    func unclearExtensionListOffersNothing(_ registry: String) async throws {
        let f = try Fixture()
        try ext(f, "a.b-1.0.0"); try f.text(".vscode/extensions/extensions.json", registry)
        #expect(await f.items().isEmpty)
    }
    @Test func missingOrBrokenProfileList() async throws {
        let f = try Fixture()
        try ext(f, "a.b-1.0.0")
        #expect(await f.items().isEmpty)
        try f.json(".vscode/extensions/extensions.json", [["relativeLocation": "a.b-2.0.0"]])
        #expect(await f.items().count == 1)
        try f.text("Library/Application Support/Code/User/profiles/x/extensions.json", "broken")
        #expect(await f.items().isEmpty)
    }
    @Test func extensionNames() throws {
        #expect(CleanupRules.extensionID("ms-python.python-2026.8.0-darwin-arm64") == "ms-python.python")
        #expect(CleanupRules.extensionID("kilocode.Kilo-Code-7.8.8") == "kilocode.kilo-code")
        for bad in [".obsolete", "extensions.json", "noversion.ext", "plain-1.0.0"] { #expect(CleanupRules.extensionID(bad) == nil) }
        let f = try Fixture()
        try f.json("e/package.json", ["displayName": "%name%"]); try f.json("e/package.nls.json", ["name": "GitLens — Git supercharged"])
        #expect(CleanupRules.extensionName("eamodio.gitlens", folder: f.full("e")) == "GitLens")
        try f.json("g/package.json", ["displayName": "%missing%"])
        #expect(CleanupRules.extensionName("x.some-tool", folder: f.full("g")) == "Some tool")
    }

    // MARK: Developer tools

    @Test func packageCachesAndXcode() async throws {
        let f = try Fixture()
        for p in [".npm/_cacache/a", ".npm/_npx/a", ".cache/uv/a", ".cache/puppeteer/a", ".cache/fontconfig/a", ".cache/mystery/chrome-profile/a", "go/pkg/mod/a", ".gradle/caches/a", ".cargo/registry/cache/a", ".m2/repository/a",
                  "Library/Developer/Xcode/DerivedData/My-App-abcdefghijklmnopqrstuvwxyzab/a", "Library/Developer/Xcode/iOS DeviceSupport/iPhone 27.0/a", "Library/Developer/Xcode/Archives/2026/a", "Library/Developer/CoreSimulator/Caches/a"] { try f.big(p) }
        let items = await f.items()
        #expect(items.count == 14)
        #expect(find(items, ".npm/_cacache", f)?.method == .deleteRebuildable)
        #expect(find(items, "go/pkg/mod", f)?.method == .trash)
        #expect(find(items, ".m2/repository", f)?.tier == .review)
        #expect(find(items, ".cache/mystery", f)?.explanation.contains("sign-ins") == true)
        #expect(items.contains { $0.title == "Xcode build · My-App" })
        #expect(find(items, "Library/Developer/Xcode/Archives", f)?.tier == .review)
        #expect(await f.plan(items).refused.isEmpty)
    }

    @Test func homebrewAndAnaconda() async throws {
        let f = try Fixture()
        try f.big("Library/Caches/Homebrew/downloads/a"); try f.big("Library/Logs/Homebrew/a"); try f.big("/opt/anaconda3/pkgs/a", mb: 900)
        let without = await f.items()
        #expect(find(without, "Library/Caches/Homebrew", f)?.method == .deleteRebuildable)
        let guess = try #require(without.first { $0.method == .tool(.condaClean) })
        #expect(guess.reclaimable == nil && guess.sizeOnDisk == 900_000_000 && guess.explanation.contains("shared"))

        let with = await f.items(FakeQuery(brew: .init(bytes: 80_000_000, removesOldVersions: true), conda: 100_000_000))
        #expect(with.count == 2)
        let brew = try #require(with.first { $0.method == .tool(.brewCleanup) }), conda = try #require(with.first { $0.method == .tool(.condaClean) })
        #expect(brew.tier == .review && brew.reclaimable == 80_000_000)
        #expect(conda.reclaimable == 100_000_000 && conda.explanation.contains("your environments use the rest"))
        #expect(await f.items(FakeQuery(brew: .init(bytes: 0, removesOldVersions: false), conda: 0)).isEmpty)
    }

    @Test func simulators() async throws {
        let f = try Fixture()
        let dead = UUID().uuidString, live = UUID().uuidString, a = UUID().uuidString, b = UUID().uuidString, locked = UUID().uuidString
        try f.big("Library/Developer/CoreSimulator/Devices/\(dead)/a"); try f.big("Library/Developer/CoreSimulator/Devices/\(live)/a", mb: 40); try f.big("/Library/Developer/CoreSimulator/Caches/dyld/a")
        try f.big("/System/Library/AssetsV2/com_apple_MobileAsset_iOSSimulatorRuntime/1.asset/AssetData/a.dmg", mb: 700)
        let q = FakeQuery(runtimes: [.init(id: a, platform: "iOS", version: "26.10", bytes: 9_000_000_000), .init(id: b, platform: "iOS", version: "26.9", bytes: 8_000_000_000, path: f.full("/System/Library/AssetsV2/com_apple_MobileAsset_iOSSimulatorRuntime/1.asset/AssetData/a.dmg")),
                                     .init(id: locked, platform: "watchOS", version: "12.0", bytes: 3_000_000_000, deletable: false)], dead: [dead])
        let items = await f.items(q)
        let new = try #require(items.first { $0.id == "runtime:" + a }), old = try #require(items.first { $0.id == "runtime:" + b })
        #expect(new.title == "iOS 26.10 simulator" && new.explanation.hasPrefix("You probably want to keep this") && new.method == .tool(.deleteSimulatorRuntime(uuid: a)))
        #expect(old.explanation.contains("newer one") && old.sizeOnDisk == 700_000_000)
        #expect(items.first { $0.id == "runtime:" + locked }?.isRemovable == false)
        let gone = try #require(items.first { $0.method == .tool(.deleteUnavailableSimulators) })
        #expect(gone.sizeOnDisk == 30_000_000 && gone.tier == .review)
        #expect(items.first { $0.id == "simulator-devices" }?.sizeOnDisk == 40_000_000)
        #expect(items.count == 6)
    }

    @Test func docker() async throws {
        let f = try Fixture()
        try f.big("Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw", mb: 900)
        let off = await f.items()
        #expect(off.count == 1 && off[0].tier == .info && off[0].explanation.contains("isn't answering"))
        let on = await f.items(FakeQuery(docker: .init(images: .init(size: 500_000_000, reclaimable: 200_000_000), buildCache: .init(size: 100_000_000, reclaimable: nil), volumes: .init(size: 300_000_000, reclaimable: 0))))
        #expect(on.count == 3)
        #expect(on.first { $0.method == .tool(.dockerPruneUnusedImages) }?.reclaimable == 200_000_000)
        #expect(on.contains { $0.method == .tool(.dockerPruneBuildCache) && $0.reclaimable == nil })
        #expect(on.allSatisfy { $0.tier != .safe })
        let empty = await f.items(FakeQuery(docker: .init(images: .init(size: 500_000_000, reclaimable: 0), buildCache: .init(size: 0, reclaimable: 0))))
        #expect(empty.count == 1)
    }

    // MARK: AI models

    @Test func lmStudioModels() async throws {
        let f = try Fixture()
        try f.big(".lmstudio/models/pub/Big-Model/a.safetensors", mb: 500); try f.big(".lmstudio/models/pub/Other/a.gguf", mb: 400)
        try f.json(".lmstudio/.internal/model-data.json", ["json": [["cat/big", ["lastLoadedTimestamp": 1_700_000_000_000]], ["bad"], [1, 2]]])
        try f.json(".lmstudio/.internal/model-index-cache.json", ["models": [["indexedModelIdentifier": "cat/big@pub/Big-Model"], ["x": 1]]])
        let items = await f.items()
        let m = try #require(find(items, ".lmstudio/models/pub/Big-Model", f))
        #expect(m.lastUsed == Date(timeIntervalSince1970: 1_700_000_000) && m.tier == .review && m.method == .trash && m.blockingApps == [Known.lmStudio])
        #expect(find(items, ".lmstudio/models/pub/Other", f)?.lastUsed == nil)
        #expect(items.count == 2)
        #expect(await f.plan(items).refused.isEmpty)
    }

    @Test func ollamaSharedBlobs() async throws {
        let f = try Fixture()
        func blob(_ c: Character, mb: Int) throws -> [String: Any] {
            let hex = String(repeating: c, count: 64), p = f.full(".ollama/models/blobs/sha256-\(hex)")
            try FileManager.default.createDirectory(atPath: f.full(".ollama/models/blobs"), withIntermediateDirectories: true)
            try Data(repeating: 7, count: mb * 1_000_000).write(to: URL(fileURLWithPath: p)); return ["digest": "sha256:\(hex)"]
        }
        let base = try blob("a", mb: 30), one = try blob("b", mb: 10), two = try blob("c", mb: 20), config = try blob("d", mb: 0)
        let r = ".ollama/models/manifests/registry.ollama.ai/"
        try f.json(r + "library/llama/8b", ["config": config, "layers": [base, one, one]])
        try f.json(r + "me/custom/latest", ["layers": [base, two]])
        try f.json(".ollama/models/manifests/hf.co/x/y/q4", ["layers": [two, ["digest": "sha256:../../evil"]]])
        // The same model again in the newer list: must not make it look shared.
        try f.json(".ollama/models/manifests-v2/ollama.com/library/llama/8b", ["config": config, "layers": [base, one]])
        var items = await f.items()
        let llama = try #require(items.first { $0.title == "llama:8b" }), custom = try #require(items.first { $0.title == "me/custom:latest" })
        #expect(llama.method == .tool(.ollamaRemove(model: "llama:8b")) && llama.explanation.contains("shared"))
        #expect(abs(llama.sizeOnDisk - 40_000_000) < 100_000 && abs((llama.reclaimable ?? 0) - 10_000_000) < 100_000)
        #expect(abs(custom.sizeOnDisk - 50_000_000) < 100_000 && custom.reclaimable == 0)
        #expect(items.contains { $0.title == "hf.co/x/y:q4" } && items.count == 3)
        try f.text(r + "library/broken/latest", "{oops")
        items = await f.items()
        #expect(items.count == 3 && items.allSatisfy { $0.reclaimable == nil })
    }

    @Test func huggingFaceSharedStore() async throws {
        let f = try Fixture()
        let hub = ".cache/huggingface/hub/", x = "aa/" + String(repeating: "a", count: 64), y = "bb/" + String(repeating: "b", count: 64)
        try f.big(hub + "blobs/" + x, mb: 100); try f.big(hub + "blobs/" + y, mb: 200)
        try f.big(hub + "models--org--one/blobs/own", mb: 50)
        try f.link(hub + "models--org--one/blobs/l1", to: "../../blobs/" + x); try f.link(hub + "models--org--one/blobs/l2", to: "../../blobs/" + y)
        try f.link(hub + "datasets--org--two/blobs/l", to: "../../blobs/" + y); try f.link(hub + "models--org--one/blobs/escape", to: "../../../../../secret")
        let items = await f.items()
        let one = try #require(items.first { $0.title == "org/one" })
        #expect(one.paths == [f.full(hub + "models--org--one"), f.full(hub + "blobs/" + x)])
        #expect(one.sizeOnDisk == 350_000_000 && one.reclaimable == 150_000_000 && one.explanation.contains("shared"))
        #expect(items.first { $0.title == "org/two" }?.reclaimable == 0)
        #expect(await f.plan(items).refused.isEmpty)

        try f.big(hub + "models--org--one/blobs/z.incomplete", mb: 10, daysOld: 0)
        #expect(await f.items().first { $0.title == "org/one" }?.isRemovable == false)
    }

    @Test func looseModels() async throws {
        let f = try Fixture()
        try f.big("ComfyUI/models/checkpoints/a.safetensors", mb: 300); try f.big("ComfyUI/models/checkpoints/b.safetensors", mb: 300); try f.big("ComfyUI/models/checkpoints/notes.txt")
        try f.big("Library/Application Support/nomic.ai/GPT4All/m.gguf", mb: 300); try f.big("Library/Application Support/nomic.ai/GPT4All/chats.db")
        try f.big(".cache/whisper/large.pt", mb: 300)
        let items = await f.items()
        #expect(items.count == 3 && items.allSatisfy { $0.category == .aiModels && $0.tier == .review && $0.method == .trash && $0.lastUsed == nil })
        #expect(items.first { $0.title.hasPrefix("checkpoints") }?.paths.count == 2)
        #expect(await f.plan(items).refused.isEmpty)
    }

    // MARK: Projects

    @Test func projectFolders() async throws {
        let f = try Fixture()
        try f.text("Home/Shop/frontend/package.json", #"{"scripts":{"build":"x"}}"#); try f.text("Home/Shop/frontend/src/a.ts")
        try f.age(f.full("Home/Shop/frontend/src/a.ts"), 100); try f.age(f.full("Home/Shop/frontend/src"), 100)
        for d in ["node_modules", ".next", "dist"] { try f.big("Home/Shop/frontend/\(d)/x", daysOld: 1) }
        try f.text("Home/Py/requirements.txt"); try f.big("Home/Py/.venv/x"); try f.text("Home/Py/.venv/pyvenv.cfg")
        try f.text("Home/Fake/requirements.txt"); try f.big("Home/Fake/venv/x") // not a real environment
        try f.big("Home/NoManifest/node_modules/x"); try f.big("Home/NoManifest/target/x")
        try f.text("Home/Lib/package.json", "{}"); try f.big("Home/Lib/dist/x") // nothing here can rebuild it
        try f.text("Home/Rust/Cargo.toml"); try f.big("Home/Rust/target/x")
        try f.text(".hidden/package.json"); try f.big(".hidden/node_modules/x")
        try f.text("node_modules/a/package.json"); try f.text("package.json"); try f.big("node_modules/x")
        try f.text("Home/Rust/sub.app/package.json"); try f.big("Home/Rust/sub.app/node_modules/x")
        let items = await f.items()
        #expect(Set(items.map(\.title)) == ["Shop/frontend · node_modules", "Shop/frontend · .next", "Shop/frontend · dist", "Py · .venv", "Rust · target"])
        #expect(items.allSatisfy { $0.tier == .review && $0.method == .trash && $0.category == .projects })
        let used = try #require(items.first { $0.title.hasSuffix(".next") }?.lastUsed)
        #expect(abs(used.timeIntervalSinceNow + 100 * 86_400) < 7200)
        #expect(await f.plan(items).refused.isEmpty)
    }

    // MARK: Everything else

    @Test func installersLogsAndBrowsers() async throws {
        let f = try Fixture()
        try f.big("Downloads/Tool.dmg"); try f.big("Downloads/sub/Open.DMG"); try f.big("Downloads/linux.iso"); try f.big("Downloads/film.mkv", mb: 900); try f.big("Downloads/small.pkg", mb: 3)
        try f.big("Library/Logs/Claude/a.log"); try f.big("Library/Logs/com.apple.x/a.log")
        let zen = "Library/Application Support/zen/Profiles/p.Default/storage/default/"
        try f.big(zen + "https+++www.youtube.com/a", mb: 90); try f.big(zen + "https+++www.youtube.com^partitionKey=%28https%2Cx.com%29/a", mb: 20)
        try f.big(zen + "http+++localhost+3000/a"); try f.big(zen + "moz-extension+++abc/a", mb: 200)
        try f.big("Library/Caches/zen/Profiles/p/cache2/a")
        let items = await f.items(FakeQuery(images: [f.full("Downloads/sub/Open.DMG")]))

        #expect(find(items, "Downloads/Tool.dmg", f)?.isRemovable == true && find(items, "Downloads/Tool.dmg", f)?.tier == .review)
        let open = try #require(find(items, "Downloads/sub/Open.DMG", f))
        #expect(!open.isRemovable && open.explanation.contains("open right now"))
        #expect(find(items, "Library/Logs/Claude", f)?.blockingApps == [Known.claude])
        #expect(items.first { $0.title == "youtube.com in Zen" }?.sizeOnDisk == 110_000_000)
        #expect(items.contains { $0.title == "One smaller site in Zen" })
        #expect(items.filter { $0.category == .browserData }.count == 3 && items.filter { $0.category == .browserData }.allSatisfy { !$0.isRemovable })
        #expect(items.count == 7)
        #expect(await f.plan(items.filter(\.isRemovable)).refused.isEmpty)
        #expect(CleanupRules.chromeSite("https_www.example.com_0.indexeddb.leveldb") == "example.com" && CleanupRules.chromeSite("junk") == nil)
    }

    @Test func macOSIsLookOnly() async throws {
        let f = try Fixture()
        try f.big(".Trash/a"); try f.big("/macOS Install Data/a"); try f.big("/System/Library/AssetsV2/com_apple_MobileAsset_UAF_Siri/a"); try f.big("/System/Library/AssetsV2/com_apple_MobileAsset_iOSSimulatorRuntime/a")
        try f.big("/private/var/vm/sleepimage"); try f.big("Library/Application Support/Claude/vm_bundles/a")
        let items = await f.items(swap: 5_000_000_000)
        #expect(items.count == 6 && items.allSatisfy { $0.tier == .info && !$0.isRemovable && $0.reclaimable == nil && $0.lastUsed == nil })
        #expect(items.first?.id == "swap")
        #expect(!items.flatMap(\.paths).contains { $0.contains("SimulatorRuntime") })
    }

    @Test func overlapsAreDropped() {
        func i(_ id: String, _ p: [String]) -> CleanupItem { .init(id: id, category: .files, title: id, explanation: "", paths: p, sizeOnDisk: 1, reclaimable: 1, tier: .review, method: .trash) }
        let kept = CleanupRules.withoutOverlaps([i("a", ["/x/y"]), i("child", ["/x/y/z"]), i("parent", ["/x"]), i("case", ["/X/Y"]), i("sibling", ["/x/yy"]), i("a", ["/q"]), i("tool", []), i("double", ["/d", "/d"])])
        #expect(kept.map(\.id) == ["a", "sibling", "tool"])
    }
    @Test func sharedDataIsSaidPlainly() {
        func i(_ back: Int64, _ t: SafetyTier = .safe) -> CleanupItem { .init(id: "a", category: .developerCaches, title: "", explanation: "Text.", paths: ["/a"], sizeOnDisk: 1_000_000_000, reclaimable: back, tier: t, method: .trash) }
        #expect(CleanupRules.honest(i(900_000_000))?.explanation == "Text.")
        #expect(CleanupRules.honest(i(70_000_000))?.explanation.contains("sure to come back") == true)
        #expect(CleanupRules.honest(i(16_000)) == nil && CleanupRules.honest(i(16_000, .review)) != nil)
    }
    @Test func emptyHome() async throws { let f = try Fixture(); #expect(await f.items().isEmpty) }
}

@Suite struct ParseTests {
    @Test func sizes() {
        #expect(Parse.bytes("10.1GB (82%)") == 10_100_000_000 && Parse.bytes("895.7MB") == 895_700_000 && Parse.bytes("0B") == 0 && Parse.bytes("12kB") == 12_000)
        #expect(Parse.bytes("N/A") == nil && Parse.bytes("") == nil)
    }
    @Test func runtimes() throws {
        let id = UUID().uuidString
        let r = try #require(Parse.runtimes(#"warning: old tool {"\#(id)":{"identifier":"\#(id)","version":"27.0","build":"24A1","deletable":true,"sizeBytes":8067000161,"lastUsedAt":"2026-12-25T18:26:43Z","runtimeIdentifier":"com.apple.CoreSimulator.SimRuntime.iOS-27-0","path":"/p"},"bad":{"version":"1"},"b2":5}"#))
        #expect(r.count == 1 && r[0].platform == "iOS" && r[0].bytes == 8_067_000_161 && r[0].lastUsed != nil && r[0].deletable)
        #expect(Parse.runtimes("nope") == nil)
    }
    @Test func devices() {
        let id = UUID().uuidString
        #expect(Parse.devices(#"{"devices":{"r":[{"udid":"\#(id)"},{"udid":"../x"}],"s":[]}}"#) == [id])
        #expect(Parse.devices("{}") == nil)
    }
    @Test func dockerOutput() {
        let u = Parse.docker(#"""
        {"Active":"2","Reclaimable":"1.5GB (30%)","Size":"5GB","TotalCount":"9","Type":"Images"}
        {"Reclaimable":"800MB","Size":"800MB","Type":"Build Cache"}
        """#)
        #expect(u == DockerUsage(images: .init(size: 5_000_000_000, reclaimable: 1_500_000_000), buildCache: .init(size: 800_000_000, reclaimable: 800_000_000)))
        #expect(Parse.docker("Cannot connect to the Docker daemon") == nil)
    }
    @Test func brewAndConda() {
        #expect(Parse.brew("Would remove: /opt/homebrew/Cellar/xz/5 (1 files, 2MB)\n==> This operation would free approximately 895.7MB of disk space.") == BrewCleanup(bytes: 895_700_000, removesOldVersions: true))
        #expect(Parse.brew("") == BrewCleanup(bytes: 0, removesOldVersions: false))
        #expect(Parse.conda(#"{"success":true,"tarballs":{"total_size":100},"packages":{"total_size":20}}"#) == 120)
        #expect(Parse.conda(#"{"success":false}"#) == nil)
    }
    @Test func diskImages() {
        #expect(Parse.images(#"<?xml version="1.0"?><plist version="1.0"><dict><key>images</key><array><dict><key>image-path</key><string>/a.dmg</string></dict></array></dict></plist>"#) == ["/a.dmg"])
        #expect(Parse.images("") == nil)
    }
}
