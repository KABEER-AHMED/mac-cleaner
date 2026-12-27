import Foundation

/// Reading owners out of folder names such as "S8EX82NJP6.com.macpaw.CleanMyMac-mas" or "com.x.App.savedState".
struct FolderOwner: Hashable, Sendable {
    /// Bundle-id part, original spelling, without team or "group." prefix.
    let id: String
    let team: String?

    init(folder: String) {
        var s = folder[...]
        for suffix in [".binarycookies", ".savedState", ".plist"] where s.hasSuffix(suffix) { s = s.dropLast(suffix.count); break }
        var team: String?
        if let dot = s.firstIndex(of: "."), s.distance(from: s.startIndex, to: dot) == 10,
           s[..<dot].allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) }) {
            team = String(s[..<dot]); s = s[s.index(after: dot)...]
        }
        for prefix in ["group.", "groups."] where s.hasPrefix(prefix) { s = s.dropFirst(prefix.count); break }
        id = String(s); self.team = team
    }
}

enum BundleID {
    static func parts(_ id: String) -> [Substring] { id.split(separator: ".", omittingEmptySubsequences: false) }

    /// "com.maker.App": letters first, no spaces, at least `min` parts.
    static func looksReal(_ id: String, min: Int = 3) -> Bool {
        let p = parts(id)
        guard p.count >= min, let f = p.first?.first, f.isLetter, id.count < 200 else { return false }
        return p.allSatisfy { !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") } }
    }

    /// Includes Apple groups that don't carry Apple's name: Shortcuts used to be "is.workflow.my.app".
    static func isApple(_ folder: String) -> Bool {
        let s = folder.lowercased()
        return s.contains("com.apple") || s.contains("is.workflow.") || s.contains("tvappservices") || s.hasPrefix("systemgroup.") || s.contains("developer.apple")
    }

    /// Building blocks that many apps share. A folder with such a name says nothing about which app made it.
    private static let shared = [
        "com.crashlytics", "com.onevcat", "com.firebase", "io.sentry", "com.hackemist", "com.alamofire", "com.plausiblelabs", "com.segment",
        "com.mixpanel", "com.amplitude", "com.bugsnag", "com.rollbar", "com.launchdarkly", "com.telemetrydeck", "com.qtproject", "org.qt-project",
        "org.sparkle-project", "com.github.electron", "org.chromium", "org.swift", "org.llvm", "com.google.gmp", "com.google.firebase", "com.google.common",
        "com.facebook.sdk", "com.microsoft.appcenter", "com.microsoft.shared", "com.microsoft.office", "com.yourcompany", "com.example", "org.python", "org.cocoapods", "com.sdwebimage", "com.pinterest", "com.kingfisher",
    ]
    static func isShared(_ id: String) -> Bool { let s = id.lowercased(); return shared.contains { s == $0 || s.hasPrefix($0 + ".") } }

    /// Same id, or one sits below the other ("com.x.App" and "com.x.App.Helper").
    static func related(_ a: String, _ b: String) -> Bool {
        let a = a.lowercased(), b = b.lowercased()
        return a == b || a.hasPrefix(b + ".") || b.hasPrefix(a + ".")
    }

    static func friendlyName(_ id: String) -> String {
        if let n = KnownApps.name(for: id) { return n }
        let generic: Set<String> = ["app", "mac", "macos", "osx", "desktop", "client", "application", "main", "helper"]
        let p = parts(id).map(String.init)
        let last = p.count > 2 && generic.contains(p.last!.lowercased()) ? p[p.count - 2] : p.last ?? id
        // "SoundControl" -> "Sound Control", "notch-box" -> "Notch box"
        var out = ""; var prev: Character = " "
        for c in last.replacing("-", with: " ").replacing("_", with: " ") {
            if c.isUppercase, prev.isLowercase { out.append(" ") }
            out.append(c); prev = c
        }
        return out.prefix(1).uppercased() + out.dropFirst()
    }
}

/// What an app bundle says about itself.
struct BundleInfo: Sendable {
    let path: String, id: String, version: String
    let names: [String]
    let fromAppStore: Bool

    init?(path: String) {
        var infoPath: String?, store = access(path + "/Contents/_MASReceipt/receipt", F_OK) == 0
        for p in ["/Contents/Info.plist", "/Info.plist"] where infoPath == nil && access(path + p, R_OK) == 0 { infoPath = path + p }
        // iPhone and iPad apps sit in a wrapper.
        if infoPath == nil, let inner = Disk.list(path + "/Wrapper").first(where: { $0.hasSuffix(".app") }) {
            infoPath = path + "/Wrapper/" + inner + "/Info.plist"
            store = store || access(path + "/Wrapper/iTunesMetadata.plist", F_OK) == 0
        }
        guard let infoPath, let d = Disk.plist(infoPath), let id = d["CFBundleIdentifier"] as? String, !id.isEmpty else { return nil }
        self.path = path; self.id = id
        version = d["CFBundleShortVersionString"] as? String ?? d["CFBundleVersion"] as? String ?? ""
        var n = [Disk.stem(path)]
        for k in ["CFBundleDisplayName", "CFBundleName"] { if let s = d[k] as? String, !s.isEmpty, !n.contains(s) { n.append(s) } }
        names = n; fromAppStore = store
    }
}

/// Small read-only helpers. None of them follow a link in the last path part.
enum Disk {
    static func list(_ dir: String) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted() }
    static func info(_ path: String) -> stat? { var s = stat(); return lstat(path, &s) == 0 ? s : nil }
    static func isDirectory(_ path: String) -> Bool { info(path).map { $0.st_mode & S_IFMT == S_IFDIR } ?? false }
    static func isLink(_ path: String) -> Bool { info(path).map { $0.st_mode & S_IFMT == S_IFLNK } ?? false }
    static func stem(_ path: String) -> String { ((path as NSString).lastPathComponent as NSString).deletingPathExtension }
    static func plist(_ path: String) -> [String: Any]? {
        guard let d = FileManager.default.contents(atPath: path) else { return nil }
        return try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any]
    }
    static func json(_ path: String) -> [String: Any]? {
        FileManager.default.contents(atPath: path).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }
}
