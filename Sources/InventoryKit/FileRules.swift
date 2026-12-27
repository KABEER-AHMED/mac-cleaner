import CleanerCore
import Foundation

/// Which folders hold the user's own files.
enum FileRules {
    /// Folders Finder shows as one file, plus photo, music and video libraries.
    static let packages: Set<String> = [
        "app", "bundle", "framework", "plugin", "kext", "xpc", "appex", "pkg", "mpkg", "prefpane", "component", "vst", "vst3", "saver",
        "photoslibrary", "photolibrary", "aplibrary", "migratedphotolibrary", "musiclibrary", "tvlibrary", "imovielibrary", "fcpbundle", "theater", "lrlibrary", "lrdata", "cocatalog",
        "logicx", "band", "rtfd", "pages", "numbers", "key", "playground", "xcodeproj", "xcworkspace", "xcarchive", "dsym", "xcframework",
        "utm", "pvm", "vmwarevm", "vbox", "sparsebundle", "backupbundle", "dvdmedia", "download", "scptd", "workflow", "docset",
    ]
    private static let dependencies: Set<String> = ["node_modules", "bower_components", "site-packages", "__pycache__", "venv", "virtualenv", "deriveddata", "pods", "carthage"]
    private static let output: Set<String> = ["build", "dist", "out", "target", "bin", "obj", "vendor", "cmake-build-debug", "cmake-build-release"]
    private static let projectMarks = ["package.json", ".git", "Cargo.toml", "pyproject.toml", "setup.py", "requirements.txt", "pom.xml", "build.gradle", "build.gradle.kts", "CMakeLists.txt", "Makefile", "Package.swift", "go.mod", "composer.json", "pubspec.yaml"]

    static func isPackage(_ name: String) -> Bool { name.lastIndex(of: ".").map { packages.contains(name[name.index(after: $0)...].lowercased()) } ?? false }
    static func isProject(_ dir: String) -> Bool { projectMarks.contains { access(dir + "/" + $0, F_OK) == 0 } }

    /// False for packages, hidden folders and downloaded dependencies.
    static func isUserFolder(_ name: String, path: @autoclosure () -> String) -> Bool {
        let n = name.lowercased()
        if name.hasPrefix(".") || isPackage(name) || dependencies.contains(n) || n.hasSuffix(".git") { return false }
        return n != "env" || access(path() + "/pyvenv.cfg", F_OK) != 0
    }
    static func isBuildOutput(_ name: String, parent: String) -> Bool { output.contains(name.lowercased()) && isProject(parent) }

    /// Visible folders directly in the home folder, except the Library and Applications.
    static func roots(in scan: ScanResult, home: String) -> [(DirNode, String)] {
        (scan.node(atPath: home)?.children ?? []).filter { !["library", "applications"].contains($0.name.lowercased()) && isUserFolder($0.name, path: home + "/" + $0.name) }.map { ($0, home + "/" + $0.name) }
    }

    /// "Downloads › Films", or "your home folder".
    static func place(of file: String, home: String) -> String {
        let dir = (file as NSString).deletingLastPathComponent
        if dir == home { return "your home folder" }
        return dir.hasPrefix(home + "/") ? String(dir.dropFirst(home.count + 1)).replacing("/", with: " › ") : dir
    }
    static func ago(_ d: Date) -> String { d.formatted(.relative(presentation: .named)) }
}
