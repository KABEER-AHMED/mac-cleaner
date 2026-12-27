import CleanerCore
import Foundation

/// Downloaded AI models. Always the user's call: they are big, slow to download, and some are hard to find again.
extension CleanupRules {
    private static let again = " To use it again you have to download it again."

    // MARK: LM Studio

    func lmStudio(_ c: RuleContext) -> [CleanupItem] {
        let loaded = lmStudioLastLoaded()
        var out: [CleanupItem] = []
        for root in [".lmstudio/models", ".cache/lm-studio/models"] {
            for publisher in c.node(root)?.children ?? [] {
                for model in publisher.children {
                    guard var i = c.item(model, .aiModels, model.name, "A model for LM Studio, from \(publisher.name)." + Self.again, tier: .review, method: .trash, apps: [Known.lmStudio]) else { continue }
                    i.lastUsed = loaded["\(publisher.name)/\(model.name)".lowercased()]
                    out.append(i)
                }
            }
        }
        return out
    }

    /// "publisher/model" (lowercased) -> last time LM Studio loaded it.
    func lmStudioLastLoaded() -> [String: Date] {
        func json(_ f: String) -> [String: Any]? { FileManager.default.contents(atPath: "\(home)/.lmstudio/.internal/\(f)").flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } }
        // Entries are pairs: [model id, {lastLoadedTimestamp: milliseconds}].
        var times: [String: Date] = [:]
        for pair in json("model-data.json")?["json"] as? [[Any]] ?? [] where pair.count == 2 {
            if let id = pair[0] as? String, let ms = ((pair[1] as? [String: Any])?["lastLoadedTimestamp"] as? NSNumber)?.doubleValue, ms > 0 { times[id.lowercased()] = Date(timeIntervalSince1970: ms / 1000) }
        }
        guard !times.isEmpty else { return [:] }
        // A catalog name such as "qwen/qwen3" stands for one or more real folders: "qwen/qwen3@publisher/model".
        let ids = (json("model-index-cache.json")?["models"] as? [[String: Any]] ?? []).compactMap { ($0["indexedModelIdentifier"] as? String)?.lowercased() }
        var out: [String: Date] = [:]
        func note(_ id: String, _ d: Date) {
            let folder = id.split(separator: "/").prefix(2).joined(separator: "/")
            out[folder] = max(out[folder] ?? .distantPast, d)
        }
        for (id, d) in times {
            let parts = id.split(separator: "@", maxSplits: 1).map(String.init)
            note(parts.last!, d)
            for full in ids where parts.count == 1 && full.hasPrefix(id + "@") { note(String(full.dropFirst(id.count + 1)), d) }
        }
        return out
    }

    // MARK: Ollama

    func ollama(_ c: RuleContext) -> [CleanupItem] {
        struct Model { var blobs = Set<String>(), manifest: String }
        let root = home + "/.ollama/models", fm = FileManager.default
        func list(_ p: String) -> [String] { ((try? fm.contentsOfDirectory(atPath: p)) ?? []).filter { !$0.hasPrefix(".") }.sorted() }
        func readable(_ digest: String) -> String? { digest.wholeMatch(of: /sha256[:-]([0-9a-f]{64})/).map { "sha256-" + $0.1 } }

        var models: [String: Model] = [:], complete = true
        // Newer versions keep a second set of manifests next to the first; both can name the same model.
        for set in ["manifests", "manifests-v2"] {
            for host in list("\(root)/\(set)") { for space in list("\(root)/\(set)/\(host)") { for name in list("\(root)/\(set)/\(host)/\(space)") {
                for tag in list("\(root)/\(set)/\(host)/\(space)/\(name)") {
                    let file = "\(root)/\(set)/\(host)/\(space)/\(name)/\(tag)"
                    guard let d = fm.contents(atPath: file), let m = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let layers = m["layers"] as? [[String: Any]] else { complete = false; continue }
                    let own = ["registry.ollama.ai", "ollama.com"].contains(host)
                    let id = (own ? (space == "library" ? "" : space + "/") : "\(host)/\(space)/") + "\(name):\(tag)"
                    var blobs = Set((layers + [m["config"] as? [String: Any] ?? [:]]).compactMap { ($0["digest"] as? String).flatMap(readable) })
                    if let link = try? fm.destinationOfSymbolicLink(atPath: file), let b = readable((link as NSString).lastPathComponent) { blobs.insert(b) }
                    models[id, default: Model(manifest: file)].blobs.formUnion(blobs)
                }
            } } }
        }
        var users: [String: Int] = [:]
        for m in models.values { for b in m.blobs { users[b, default: 0] += 1 } }
        func bytes(_ blob: String) -> Int64 { var s = stat(); return lstat("\(root)/blobs/\(blob)", &s) == 0 ? Int64(s.st_blocks) * 512 : 0 }

        return models.compactMap { id, m in
            var size: Int64 = 0, own: Int64 = 0
            for b in m.blobs { let n = bytes(b); size += n; if users[b] == 1 { own += n } }
            guard size >= Self.minimum else { return nil }
            let shared = own < size ? " \(Bytes.string(size - own)) of it is shared with another model and stays until that one goes too." : ""
            return CleanupItem(id: "ollama:" + id, category: .aiModels, title: id, explanation: "A model for Ollama." + shared + Self.again + " Ollama has to be open to remove it.", paths: [m.manifest], sizeOnDisk: size,
                               // An unreadable manifest might use the same data, so don't promise a number.
                               reclaimable: complete ? own : nil, tier: .review, method: .tool(.ollamaRemove(model: id)))
        }
    }

    // MARK: Hugging Face

    func huggingFace(_ c: RuleContext) -> [CleanupItem] {
        guard let hub = c.node(".cache/huggingface/hub") else { return [] }
        let root = c.path(hub), fm = FileManager.default, kinds = ["models--": "model", "datasets--": "dataset", "spaces--": "demo"]
        let repos = hub.children.compactMap { n in kinds.first { n.name.hasPrefix($0.key) }.map { (node: n, prefix: $0.key, kind: $0.value) } }

        // Newer versions keep some data in a store shared between models; each model then only holds links.
        var links: [String: Set<String>] = [:], users: [String: Int] = [:], certain = true
        for r in repos {
            let dir = "\(root)/\(r.node.name)/blobs"
            guard let names = try? fm.contentsOfDirectory(atPath: dir) else { if r.node.child(named: "blobs") != nil { certain = false }; continue }
            for n in names {
                guard let to = try? fm.destinationOfSymbolicLink(atPath: "\(dir)/\(n)"), let m = to.wholeMatch(of: /\.\.\/\.\.\/blobs\/([0-9a-f]{2}\/[0-9a-f]{64})/) else { continue }
                if links[r.node.name, default: []].insert(String(m.1)).inserted { users[String(m.1), default: 0] += 1 }
            }
        }
        var store: [String: FileEntry] = [:]
        for d in hub.child(named: "blobs")?.children ?? [] { for f in d.files { store["\(d.name)/\(f.name)"] = f } }
        func recent(_ d: Date?) -> Bool { d.map { c.scan.startedAt.timeIntervalSince($0) < 3600 } ?? false }
        let storeBusy = store.contains { $0.key.hasSuffix(".incomplete") && recent($0.value.changed) }

        var out = repos.compactMap { r -> CleanupItem? in
            let name = r.node.name.dropFirst(r.prefix.count).replacing("--", with: "/")
            let mine = certain ? (links[r.node.name] ?? []).sorted().filter { users[$0] == 1 && store[$0] != nil } : []
            let size = r.node.totalAllocated + (links[r.node.name] ?? []).reduce(0) { $0 + (store[$1]?.allocated ?? 0) }
            guard size >= Self.minimum else { return nil }
            let own = r.node.totalReclaimable + mine.reduce(0) { $0 + (store[$1]?.reclaimable ?? 0) }
            let shared = mine.count < (links[r.node.name] ?? []).filter { store[$0] != nil }.count ? " Part of it is shared with other models and stays." : ""
            var i = CleanupItem(id: c.path(r.node), category: .aiModels, title: String(name), explanation: "A \(r.kind) from Hugging Face, downloaded by a script or tool." + shared + " Anything that uses it downloads it again.",
                                paths: [c.path(r.node)] + mine.map { "\(root)/blobs/\($0)" }, sizeOnDisk: size, reclaimable: own, tier: .review, method: .trash)
            let busy = r.node.at("blobs")?.files.contains { $0.name.hasSuffix(".incomplete") && recent($0.changed) } ?? false
            if busy || (storeBusy && recent(r.node.changed)) {
                i.tier = .info; i.reclaimable = nil; i.method = .manual("Let the download finish or stop it, then scan again.")
                i.explanation = "A \(r.kind) from Hugging Face. It was still downloading during the scan."
            }
            return i
        }
        if let x = c.item(c.node(".cache/huggingface/xet"), .developerCaches, "Hugging Face download cache", "Pieces kept to speed up downloads. Your models stay.", tier: .safe, method: .trash) { out.append(x) }
        return out
    }

    // MARK: Others

    static let modelFiles: Set<String> = ["gguf", "ggml", "safetensors", "ckpt", "pt", "pth", "onnx"]

    func otherModels(_ c: RuleContext) -> [CleanupItem] {
        var out: [CleanupItem?] = []
        func files(_ rel: String, _ app: String) {
            guard let n = c.node(rel) else { return }
            for f in n.files where Self.modelFiles.contains((f.name as NSString).pathExtension.lowercased()) {
                let i = c.item(n, files: [f], .aiModels, (f.name as NSString).deletingPathExtension, "A model for \(app)." + Self.again, tier: .review, method: .trash); out.append(i)
            }
        }
        files(".cache/whisper", "Whisper, which turns speech into text"); files(".cache/torch/hub/checkpoints", "PyTorch")
        files("Library/Application Support/nomic.ai/GPT4All", "GPT4All")
        for (rel, app) in [("Library/Application Support/Jan/data/llamacpp/models", "Jan"), ("Library/Application Support/Jan/data/models", "Jan"), ("jan/models", "Jan"), (".aitk/models", "the AI Toolkit in Visual Studio Code")] {
            for n in c.node(rel)?.children ?? [] { let i = c.item(n, .aiModels, n.name, "A model for \(app)." + Self.again, tier: .review, method: .trash); out.append(i) }
        }
        return out.compactMap { $0 }
    }
}
