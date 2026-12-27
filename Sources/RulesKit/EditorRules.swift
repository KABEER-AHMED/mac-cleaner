import CleanerCore
import Foundation

/// VS Code and its relatives keep every version of every extension. Only versions the editor no longer lists are offered.
extension CleanupRules {
    struct Editor { let folder: String, support: String, app: AppRef }
    static let editors = [
        Editor(folder: ".vscode", support: "Code", app: Known.code),
        Editor(folder: ".cursor", support: "Cursor", app: Known.cursor),
        Editor(folder: ".antigravity-ide", support: "Antigravity IDE", app: Known.antigravity),
    ]

    func editors(_ c: RuleContext) -> [CleanupItem] {
        Self.editors.flatMap { e -> [CleanupItem] in
            let base = "Library/Application Support/" + e.support
            return oldExtensions(c, e) + [
                c.item(c.node(base + "/CachedExtensionVSIXs"), .editors, "\(e.app.name) extension installers", "Installer files for extensions that are already installed. Your extensions keep working. \(e.app.name) downloads an installer again only if it needs it.",
                       tier: .safe, method: .deleteRebuildable, apps: [e.app]),
                c.item(c.node(base + "/logs"), .logs, "\(e.app.name) logs", "Notes \(e.app.name) wrote about what it was doing, useful only when tracking down a problem. It starts new ones.", tier: .safe, method: .trash, apps: [e.app]),
            ].compactMap { $0 }
        }
    }

    private func oldExtensions(_ c: RuleContext, _ e: Editor) -> [CleanupItem] {
        guard let folder = c.node(e.folder + "/extensions"), let inUse = Self.registered(home: home, editor: e), !inUse.isEmpty else { return [] }
        let root = c.path(folder), obsolete = Self.obsolete(root)
        var groups: [String: [DirNode]] = [:]
        for n in folder.children where !inUse.contains(n.name.lowercased()) {
            guard let id = Self.extensionID(n.name) else { continue }
            // Neither listed nor marked as outdated, and new: possibly still being installed.
            if !obsolete.contains(n.name.lowercased()), let d = n.changed, c.scan.startedAt.timeIntervalSince(d) < 86_400 { continue }
            groups[id, default: []].append(n)
        }
        let installed = Set(inUse.compactMap { Self.extensionID($0) })
        var out: [CleanupItem] = [], rest: [DirNode] = []
        for (id, nodes) in groups.sorted(by: { $0.key < $1.key }) {
            let sorted = nodes.sorted { $0.name < $1.name }, name = Self.extensionName(id, folder: c.path(sorted.last!)), keeps = installed.contains(id)
            let text = keeps ? "\(nodes.count == 1 ? "An earlier version" : "Earlier versions") left behind after updates. The version \(e.app.name) uses stays."
                             : "Left over from an extension \(e.app.name) no longer has installed. You can install it again from the marketplace."
            let title = !keeps ? "Removed extension: \(name)" : nodes.count == 1 ? "Old \(name) extension copy" : "Old \(name) extension copies (\(nodes.count))"
            if let i = c.item(sorted, id: "extensions:\(e.folder):\(id)", .editors, title, text, tier: .safe, method: .deleteRebuildable, apps: [e.app]) { out.append(i) } else { rest += nodes }
        }
        if let i = c.item(rest, id: "extensions:\(e.folder):other", .editors, "Other old \(e.app.name) extension copies (\(rest.count))", "Small leftovers from extension updates and removed extensions. Everything \(e.app.name) uses stays.",
                          tier: .safe, method: .deleteRebuildable, apps: [e.app]) { out.append(i) }
        return out
    }

    /// Folder names in use, lowercased. nil if any list can't be fully understood: then nothing is offered.
    static func registered(home: String, editor e: Editor) -> Set<String>? {
        // Extra profiles have their own lists that point into the same folder.
        let profiles = "\(home)/Library/Application Support/\(e.support)/User/profiles"
        let extra = ((try? FileManager.default.contentsOfDirectory(atPath: profiles)) ?? []).map { "\(profiles)/\($0)/extensions.json" }.filter { FileManager.default.fileExists(atPath: $0) }
        var out = Set<String>()
        for (i, file) in (["\(home)/\(e.folder)/extensions/extensions.json"] + extra).enumerated() {
            guard let d = FileManager.default.contents(atPath: file), let list = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]], i > 0 || !list.isEmpty else { return nil }
            for x in list {
                let names = [x["relativeLocation"] as? String, ((x["location"] as? [String: Any])?["path"] as? String).map { ($0 as NSString).lastPathComponent }].compactMap { $0 }.filter { !$0.isEmpty }
                guard !names.isEmpty else { return nil }
                out.formUnion(names.map { $0.lowercased() })
            }
        }
        return out
    }
    private static func obsolete(_ extensions: String) -> Set<String> {
        guard let d = FileManager.default.contents(atPath: extensions + "/.obsolete"), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [] }
        return Set(o.keys.map { $0.lowercased() })
    }

    /// "openai.chatgpt-26.12.1-darwin-arm64" -> "openai.chatgpt". nil for anything that isn't an extension folder.
    static func extensionID(_ folder: String) -> String? {
        folder.wholeMatch(of: /([A-Za-z0-9][A-Za-z0-9-]*\.[A-Za-z0-9][A-Za-z0-9._-]*?)-\d+\.\d+\.\d+.*/).map { $0.1.lowercased() }
    }

    static func extensionName(_ id: String, folder: String) -> String {
        if id == "openai.chatgpt" { return "ChatGPT" }
        func json(_ f: String) -> [String: Any]? { FileManager.default.contents(atPath: folder + "/" + f).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } }
        var name = json("package.json")?["displayName"] as? String ?? ""
        if name.hasPrefix("%"), name.hasSuffix("%"), name.count > 2 {
            let v = json("package.nls.json")?[String(name.dropFirst().dropLast())]
            name = v as? String ?? (v as? [String: Any])?["message"] as? String ?? ""
        }
        for cut in [" – ", " — ", " - ", ": ", " | ", " (", "(TM)"] { if let r = name.range(of: cut), r.lowerBound > name.startIndex { name = String(name[..<r.lowerBound]) } }
        for cut in [" for Visual Studio Code", " for VS Code", " for VSCode"] where name.hasSuffix(cut) { name.removeLast(cut.count) }
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty || name.count > 45 ? Self.guessName(id) : name
    }
}
