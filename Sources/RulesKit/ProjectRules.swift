import CleanerCore
import Foundation

/// Folders inside projects that can be made again from a file next to them. Always Review and always to the Trash.
extension CleanupRules {
    struct BuildFolder { let names: Set<String>, manifests: [String], text: String }
    static let buildFolders = [
        BuildFolder(names: ["node_modules"], manifests: ["package.json"], text: "Packages this project downloaded. Run its install command, such as “npm install”, to get them back."),
        BuildFolder(names: [".next", ".nuxt", ".svelte-kit", ".turbo", ".parcel-cache", ".angular", ".expo"], manifests: ["package.json"], text: "Build results. They are made again the next time you run or build the project. Stop it first if it is running."),
        BuildFolder(names: ["dist"], manifests: ["package.json"], text: "The finished build. Run the project's build command to make it again. Keep it if you still need to hand it out or upload it."),
        BuildFolder(names: [".venv", "venv"], manifests: ["requirements.txt", "pyproject.toml", "Pipfile", "setup.py", "uv.lock", "poetry.lock", "environment.yml"], text: "Python packages for this project. Create the environment again from the project's package list. Anything you installed by hand and didn't add to that list has to be installed by hand again."),
        BuildFolder(names: ["target"], manifests: ["Cargo.toml", "pom.xml"], text: "Build results. The next build makes them again and is slow once."),
        BuildFolder(names: [".build"], manifests: ["Package.swift"], text: "Swift build results. The next build makes them again and is slow once."),
        BuildFolder(names: ["build", ".gradle"], manifests: ["build.gradle", "build.gradle.kts"], text: "Build results. The next build makes them again and is slow once."),
        BuildFolder(names: ["Pods"], manifests: ["Podfile"], text: "Libraries for an iOS project. Run “pod install” to get them back."),
        BuildFolder(names: [".dart_tool"], manifests: ["pubspec.yaml"], text: "Flutter build files. The next build makes them again."),
    ]
    private static let generic: Set<String> = ["frontend", "backend", "app", "web", "client", "server", "api", "src", "site", "ui", "desktop", "mobile", "ios", "android", "packages", "apps", "tts", "img", "align"]

    func projectFolders(_ c: RuleContext) -> [CleanupItem] {
        guard let root = c.scan.node(atPath: home) else { return [] }
        let byName = Dictionary(uniqueKeysWithValues: Self.buildFolders.flatMap { b in b.names.map { ($0, b) } })
        var out: [CleanupItem?] = []

        func title(_ project: DirNode) -> String {
            guard Self.generic.contains(project.name.lowercased()), let up = project.parent, up !== root else { return project.name }
            return "\(up.name)/\(project.name)"
        }
        func walk(_ n: DirNode, depth: Int) {
            // Loose model files, for example in a ComfyUI folder. One item per folder, since big models come in pieces.
            let models = n.files.filter { $0.allocated >= 200_000_000 && Self.modelFiles.contains(($0.name as NSString).pathExtension.lowercased()) }
            if !models.isEmpty {
                let name = models.count == 1 ? (models[0].name as NSString).deletingPathExtension : "\(n.name) (\(models.count) model files)"
                let i = c.item(n, files: models, id: "models:" + c.path(n), .aiModels, name, "AI model files in “\(n.name)”. Whatever uses them stops working until you download them again.", tier: .review, method: .trash)
                out.append(i)
            }
            guard depth < 14 else { return }
            // Coding assistants keep extra checkouts of the project in hidden folders.
            for tool in [".claude", ".kilo"] { for w in n.at(tool + "/worktrees")?.children ?? [] { walk(w, depth: depth + 1) } }
            for child in n.children where child.totalAllocated >= Self.minimum {
                if let b = byName[child.name], n !== root, rebuildable(child, b, in: c.path(n), c) {
                    // How recently the project itself was worked on, leaving out what tools write.
                    let work = (n.children.filter { byName[$0.name] == nil && $0.name != ".git" }.compactMap(\.changed) + n.files.compactMap(\.changed)).max()
                    out.append(c.item(child, .projects, "\(title(n)) · \(child.name)", b.text, tier: .review, method: .trash, lastUsed: work))
                } else if !child.name.hasPrefix("."), !byName.keys.contains(child.name) || child.name == "dist" || child.name == "build", !Self.isPackage(child.name) {
                    walk(child, depth: depth + 1)
                }
            }
        }
        for top in root.children where !top.name.hasPrefix(".") && !["Library", "Applications", "go", "anaconda3", "miniconda3", "miniforge3", "jan"].contains(top.name) && !Self.isPackage(top.name) { walk(top, depth: 0) }
        return out.compactMap { $0 }
    }

    private static func isPackage(_ name: String) -> Bool { ["app", "photoslibrary", "musiclibrary", "tvlibrary", "fcpbundle", "imovielibrary", "bundle", "framework"].contains((name as NSString).pathExtension.lowercased()) }

    private func rebuildable(_ n: DirNode, _ b: BuildFolder, in project: String, _ c: RuleContext) -> Bool {
        guard b.manifests.contains(where: { c.exists("\(project)/\($0)") }) else { return false }
        switch n.name {
        case ".venv", "venv": return c.exists(c.path(n) + "/pyvenv.cfg")
        case "dist":
            guard let d = FileManager.default.contents(atPath: project + "/package.json"), let p = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return false }
            return (p["scripts"] as? [String: Any])?["build"] is String
        default: return true
        }
    }
}
