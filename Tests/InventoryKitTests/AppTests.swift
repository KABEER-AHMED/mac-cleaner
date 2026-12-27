import CleanerCore
import Foundation
import Testing
@testable import InventoryKit

@Suite struct AppTests {
    @Test func listsAppsAndTheirData() async throws {
        let b = try Box(); let lib = b.home + "/Library/"
        let p = try b.app("Paint.app", "com.maker.Paint"); try b.app("Tool 9.0/Tool.app", "com.tool.Tool"); try b.app("Mine.app", "com.me.Mine", in: b.home + "/Applications")
        try b.write(p + "/Contents/_MASReceipt/receipt", Data([1]))
        b.used[p] = Date(timeIntervalSince1970: 1000); b.running = ["com.maker.paint"]
        for f in ["Containers/com.maker.Paint/Data/x", "Containers/com.maker.Paint.Widget/Data/x", "Group Containers/ABCDE12345.com.maker.Paint/x", "Caches/com.maker.Paint/x", "Caches/com.maker.Paint.ShipIt/x",
                  "Application Support/Paint/x", "HTTPStorages/com.maker.Paint/x", "HTTPStorages/com.maker.Paint.binarycookies", "WebKit/com.maker.Paint/x", "Logs/Paint/x",
                  "Preferences/com.maker.Paint.plist", "Saved Application State/com.maker.Paint.savedState/x", "LaunchAgents/com.maker.Paint.agent.plist"] { try b.file("Library/" + f) }
        let inv = await b.inventory(), a = try #require(inv.app("Paint"))
        #expect(Set(inv.apps.map(\.name)) == ["Paint", "Tool", "Mine"])
        #expect(a.bundleID == "com.maker.Paint" && a.version == "1.2" && a.fromAppStore && a.isRunning && a.lastUsed == b.used[p] && a.bundleSize > 9000)
        #expect(!inv.app("Tool")!.fromAppStore && !inv.app("Tool")!.isRunning && inv.app("Tool")!.data.isEmpty)
        #expect(a.bundleItem.method == .trash && a.bundleItem.paths == [p] && a.bundleItem.tier == .review)
        let paths = a.data.flatMap(\.paths)
        #expect(paths.count == 13 && Set(paths).count == 13)
        #expect(a.data.allSatisfy { $0.tier == .review && $0.method == .trash && $0.blockingApps == [AppRef(bundleID: "com.maker.Paint", name: "Paint")] && $0.sizeOnDisk > 0 })
        #expect(paths.contains(lib + "Caches/com.maker.Paint.ShipIt")); #expect(inv.orphans.isEmpty)
        #expect(Set(a.data.map(\.id)).count == a.data.count)
    }
    @Test func neverSharesOrGuesses() async throws {
        let b = try Box()
        try b.app("Google Chrome.app", "com.google.Chrome"); try b.app("Visual Studio Code.app", "com.microsoft.VSCode"); try b.app("Cursor.app", "com.x.cursor"); try b.app("Microsoft Teams.app", "com.microsoft.teams2")
        try b.app("One.app", "com.a.One", name: "Twin"); try b.app("Two.app", "com.b.Two", name: "Twin"); try b.app("Big.app", "com.c.Big"); try b.app("BigPro.app", "com.c.Big.Pro")
        for (a, short, folder) in [("Visual Studio Code", "Code", ".vscode"), ("Cursor", "Cursor", ".cursor")] {
            try b.write(b.apps + "/\(a).app/Contents/Resources/app/product.json", Data("{\"nameShort\":\"\(short)\",\"dataFolderName\":\"\(folder)\"}".utf8)); try b.file(folder + "/extensions/x")
        }
        for f in ["Google/Chrome/x", "Google/Other/x", "Microsoft/x", "Code/x", "Code - Insiders/x", "Cursor/x", "Twin/x", "com.c.Big.Pro/x", "com.c.Big/x", "com.c.Bigger/x", "JetBrains/x"] { try b.file("Library/Application Support/" + f) }
        try b.file("Library/Group Containers/UBF8T346G9.com.microsoft.oneauth/x"); try b.file("Library/Preferences/com.google.chrome.for.testing.plist")
        let inv = await b.inventory(), s = b.home + "/Library/Application Support/"
        func paths(_ n: String) -> [String] { inv.app(n)!.data.flatMap(\.paths).sorted() }
        #expect(paths("Google Chrome") == [s + "Google/Chrome"])
        #expect(paths("Visual Studio Code") == [b.home + "/.vscode", s + "Code"].sorted()); #expect(paths("Cursor") == [b.home + "/.cursor", s + "Cursor"].sorted())
        #expect(paths("Microsoft Teams").isEmpty && paths("One").isEmpty && paths("Two").isEmpty)
        #expect(paths("Big") == [s + "com.c.Big"] && paths("BigPro") == [s + "com.c.Big.Pro"])
        let all = inv.apps.flatMap { $0.data.flatMap(\.paths) }; #expect(all.count == Set(all).count)
        // The editor's home folder can't be removed whole, so it isn't offered.
        let home = inv.app("Cursor")!.data.first { $0.paths == [b.home + "/.cursor"] }!
        #expect(home.tier == .info && !home.isRemovable && home.sizeOnDisk > 0)
    }
    @Test func systemAppsAndShortcutsStay() async throws {
        let b = try Box(); let real = try b.app("Real.app", "com.apple.Safari", in: b.base + "/elsewhere")
        try FileManager.default.createSymbolicLink(atPath: b.apps + "/Safari.app", withDestinationPath: real); try b.app("Broken.app", "x.y.z"); try b.write(b.apps + "/Broken.app/Contents/Info.plist", Data("junk".utf8))
        try b.mkdir(b.apps + "/Shell.app"); try FileManager.default.createSymbolicLink(atPath: b.apps + "/Shell.app/Contents", withDestinationPath: try b.app("S.app", "com.s.S", in: b.base + "/elsewhere") + "/Contents")
        let inv = await b.inventory(); #expect(inv.app("Shell")!.bundleID == "com.s.S" && !inv.app("Shell")!.bundleItem.isRemovable)
        #expect(inv.app("Safari")!.bundleItem.tier == .info && !inv.app("Safari")!.bundleItem.isRemovable)
        #expect(inv.app("Broken")!.bundleID == "" && inv.app("Broken")!.data.isEmpty)
    }
    @Test func twoCopiesShareDataOnce() async throws {
        let b = try Box(); try b.app("A.app", "com.m.A"); try b.app("Old/A.app", "com.m.A"); try b.file("Library/Caches/com.m.A/x")
        let inv = await b.inventory(); #expect(inv.apps.count == 2 && inv.apps.flatMap(\.data).count == 1)
    }
    @Test func iPhoneAppsInWrappers() async throws {
        let b = try Box(); try b.plist(b.apps + "/Game.app/Wrapper/G.app/Info.plist", ["CFBundleIdentifier": "com.i.Game"]); try b.write(b.apps + "/Game.app/Wrapper/iTunesMetadata.plist", Data([1])); try b.container("com.i.Game")
        let inv = await b.inventory(); #expect(inv.app("Game")!.fromAppStore && inv.app("Game")!.data.count == 1 && inv.orphans.isEmpty)
    }
    @Test func deniedDataSaysSo() async throws {
        let b = try Box(); try b.app("A.app", "com.m.A"); try b.container("com.m.A")
        let inv = await b.inventory(denied: [b.home + "/Library/Containers/com.m.A/Data"]), d = inv.app("A")!.data[0]
        #expect(d.reclaimable == nil && d.explanation.contains("Full Disk Access"))
    }
}

@Suite struct OrphanTests {
    @Test func residentEvil() async throws {
        let b = try Box(); try b.container("jp.co.capcom.RE2US")
        let c = b.home + "/Library/Containers/jp.co.capcom.RE2US"
        for denied in [[c], [c + "/Data"]] {
            let inv = await b.inventory(denied: Set(denied)), o = try #require(inv.orphans.first)
            #expect(inv.orphans.count == 1 && o.title == "Resident Evil 2" && o.paths == [c] && o.tier == .review && o.method == .trash && o.reclaimable == nil)
            #expect(o.explanation.contains("saved games") && o.explanation.contains("Size unknown until Full Disk Access is on"))
        }
        let o = await b.inventory().orphans[0]
        #expect((o.reclaimable ?? 0) > 0 && !o.explanation.contains("unknown"))
        // The safety layer accepts it; preparing removes nothing.
        let plan = await Remover(policy: SafetyPolicy(testHome: b.home, testApplications: b.apps)).prepare([o]); #expect(plan.removals.count == 1)
    }
    @Test func oneEntryPerRemovedApp() async throws {
        let b = try Box(); try b.app("Other.app", "com.o.Other"); b.signatures[b.apps + "/Other.app"] = ("ZZZZZ11111", [])
        try b.container("com.gone.App"); try b.container("com.gone.App.Widget"); try b.container("ABCDE12345.com.gone.App.Health")
        for f in ["Caches/com.gone.App/x", "HTTPStorages/com.gone.App.binarycookies", "WebKit/com.gone.App/x", "Saved Application State/com.gone.App.savedState/x", "Group Containers/group.com.gone.App/x",
                  "Group Containers/ABCDE12345.com.gone.App/x", "Application Support/com.gone.App/x", "Preferences/com.gone.App.plist"] { try b.file("Library/" + f) }
        let o = await b.inventory().orphans; #expect(o.count == 1 && o[0].id == "orphan:com.gone.app" && o[0].blockingApps.map(\.bundleID) == ["com.gone.App"] && o[0].paths.count == 11 && o[0].category == .orphans)
    }
    /// Each of these belongs to something that is still here.
    @Test func installedInAnyFormIsNotAnOrphan() async throws {
        let b = try Box()
        let main = try b.app("Main.app", "com.m.Main"); try b.plist(main + "/Contents/PlugIns/W.appex/Contents/Info.plist", ["CFBundleIdentifier": "com.different.widget"])
        try b.plist(main + "/Contents/XPCServices/S.xpc/Contents/Info.plist", ["CFBundleIdentifier": "net.service.xpc.one"]); try b.app("Deep/Er/Est.app", "com.deep.Est")
        b.signatures[main] = ("TEAMTEAM11", ["group.com.family.shared", "group.com.odd"])
        b.registered["com.ls.Registered"] = [main]; b.running = ["com.running.now"]
        try b.plist(b.base + "/Library/LaunchDaemons/com.daemon.svc.helper.plist", ["Label": "com.daemon.svc.helper"]); try b.plist(b.home + "/Library/LaunchAgents/x.plist", ["Label": "com.agent.job"])
        try b.mkdir(b.base + "/brew/Cellar/ffthing"); try b.write(b.base + "/brew/Caskroom/karabiner-elements/.metadata/1/2/Casks/k.json", Data("{\"zap\":[\"org.pqrs.karabiner\"]}".utf8)); try b.write(b.base + "/bin/mytool", Data())
        let fine = ["com.m.Main", "com.m.Main.agent", "com.m", "TEAMTEAM11.com.m.Main", "com.different.widget", "net.service.xpc.one", "com.deep.Est", "com.ls.Registered", "com.ls.Registered.Helper", "com.running.now",
                    "com.daemon.svc", "com.agent.job", "io.x.ffthing", "org.pqrs.Karabiner-Manager", "dev.y.MyTool", "COM.M.MAIN2", "com.apple.Something", "243LU875E5.groups.com.apple.podcasts"]
        for f in fine { try b.container(f) }
        for g in ["group.is.workflow.my.app", "group.tvappservices.container", "group.com.family.shared", "group.com.odd", "TEAMTEAM11.Office", "TEAMTEAM11.com.vendor.shared", "group.com.unknown.thing", "UBF8T346G9.Office"] { try b.file("Library/Group Containers/\(g)/x") }
        let o = await b.inventory().orphans; #expect(o.isEmpty, "\(o.flatMap(\.paths))")
    }
    @Test func weakHintsAreNotEnough() async throws {
        let b = try Box()
        for f in ["Caches/com.crashlytics.data/x", "Caches/com.onevcat.Kingfisher.ImageCache.default/x", "Caches/io.sentry/x", "Caches/com.unknown.lib/x", "Application Support/com.unknown.lib/x", "Application Support/My Novel/x",
                  "Application Support/default.store", "Application Support/CrossOver/x", "Application Support/JetBrains/PyCharm2026.2/x", "HTTPStorages/softwareupdate/x", "Caches/features_config/x", "WebKit/Databases/x",
                  "Preferences/com.lonely.pref.plist", "Application Support/com.apple.sharedfilelist/x"] { try b.file("Library/" + f) }
        try FileManager.default.createSymbolicLink(atPath: b.home + "/Library/Containers/com.link.App", withDestinationPath: b.home)
        #expect(await b.inventory().orphans.isEmpty)
    }
    @Test func knownFoldersNeedTheSettingsFile() async throws {
        let b = try Box()
        for f in ["Application Support/CrossOver/x", "Application Support/JetBrains/PyCharm2026.2/x", "Application Support/JetBrains/Daemon/x", "Caches/JetBrains/PyCharm2026.2/x", "Preferences/com.codeweavers.CrossOver.plist", "Preferences/com.jetbrains.pycharm.plist"] { try b.file("Library/" + f) }
        var o = await b.inventory().orphans
        #expect(Set(o.map(\.title)) == ["CrossOver", "PyCharm"] && o.flatMap(\.paths).count == 5 && !o.flatMap(\.paths).contains { $0.hasSuffix("Daemon") })
        try b.app("PyCharm.app", "com.jetbrains.pycharm"); o = await b.inventory().orphans; #expect(o.map(\.title) == ["CrossOver"])
    }
    @Test func partsOfOneProductJoinUnderTheMainID() async throws {
        let b = try Box(); try b.container("eu.exelban.Stats.Widgets"); try b.file("Library/HTTPStorages/eu.exelban.Stats/x"); try b.container("com.macpaw.CleanMyMac-mas"); try b.file("Library/Group Containers/S8EX82NJP6.com.macpaw.CleanMyMac5.CLI/x")
        #expect(Set(await b.inventory().orphans.map(\.id)) == ["orphan:eu.exelban.stats", "orphan:com.macpaw.cleanmymac-mas"])
    }
    @Test func protectedDataIsNeverOffered() async throws {
        let b = try Box(); try b.file("Library/Application Support/Anki2/x"); try b.file("Library/Preferences/net.ankiweb.anki.plist"); #expect(await b.inventory().orphans.isEmpty)
    }
    @Test func names() {
        #expect(BundleID.friendlyName("com.staticz.SoundControl") == "Sound Control" && BundleID.friendlyName("com.acme.widget.app") == "Widget" && BundleID.friendlyName("com.macpaw.CleanMyMac-mas") == "CleanMyMac")
        #expect(FolderOwner(folder: "S8EX82NJP6.com.macpaw.X").team == "S8EX82NJP6" && FolderOwner(folder: "3TH5R7YS88.group.com.a.b").id == "com.a.b")
    }
}
