import CleanerCore
import Foundation

/// Data whose app is gone. Silence is better than a wrong guess, so weak hints alone are never enough.
struct OrphanFinder {
    let home: String, index: InstalledIndex, gate: Gate, sizes: Sizes
    /// Lowercased paths already given to an installed app.
    let claimed: Set<String>

    private struct Owner { var id: String; var name: String; var paths: [String] }

    func find() -> [CleanupItem] {
        var found: [Owner] = []
        let lib = home + "/Library/"
        func isKnown(_ id: String) -> Bool { found.contains { BundleID.related($0.id, id) } }
        func add(_ id: String, _ path: String, name: String? = nil) {
            guard !claimed.contains(path.lowercased()), Disk.info(path) != nil, !Disk.isLink(path), gate.refusal(path) == nil else { return }
            // Also joins ids that differ but are known to be one product, such as CleanMyMac's store and command-line parts.
            if let i = found.firstIndex(where: { BundleID.related($0.id, id) || $0.name == KnownApps.name(for: id) }) {
                if BundleID.related(found[i].id, id), id.count < found[i].id.count { found[i].id = id }
                if !found[i].paths.contains(path) { found[i].paths.append(path) }
            } else { found.append(Owner(id: id, name: name ?? BundleID.friendlyName(id), paths: [path])) }
        }
        /// Folder names that name an app which is nowhere to be found. Shortest first, so helpers join their app.
        func missing(_ area: String, min: Int) -> [(FolderOwner, String)] {
            Disk.list(lib + area).filter { !BundleID.isApple($0) }.map { (FolderOwner(folder: $0), lib + area + "/" + $0) }
                .filter { o, _ in BundleID.looksReal(o.id, min: min) && !BundleID.isShared(o.id) && !index.isInstalled(o.id) }
                .sorted { ($0.0.id.count, $0.1) < ($1.0.id.count, $1.1) }
        }
        func hasSettings(_ id: String) -> Bool { Disk.info(lib + "Preferences/" + id + ".plist") != nil }

        // macOS itself makes these folders and names them after the app.
        for (o, p) in missing("Containers", min: 2) { add(o.id, p) }
        for area in ["HTTPStorages", "WebKit", "Saved Application State"] { for (o, p) in missing(area, min: 3) { add(o.id, p) } }

        // Known folder names without an id; the app's own settings file must show it was really used here.
        for k in KnownApps.all where !k.ids.contains(where: index.isInstalled) && k.ids.contains(where: { hasSettings($0) || isKnown($0) }) {
            for r in k.library { add(k.ids[0], home + "/" + r) }
        }
        for area in ["Application Support", "Caches", "Logs"] {
            for f in Disk.list(lib + area + "/JetBrains") {
                if let p = KnownApps.jetBrainsProduct(f), hasSettings(p.id), !index.isInstalled(p.id) { add(p.id, lib + area + "/JetBrains/" + f, name: p.name) }
            }
        }
        // Anyone can create these, so a second sign is needed.
        for area in ["Caches", "Application Support"] { for (o, p) in missing(area, min: 3) where isKnown(o.id) || hasSettings(o.id) { add(o.id, p) } }
        for (o, p) in missing("Group Containers", min: 2) where !index.groups.contains((p as NSString).lastPathComponent.lowercased()) {
            if let t = o.team, index.teams.contains(t) { continue }
            if isKnown(o.id) || (o.team != nil && BundleID.looksReal(o.id)) { add(o.id, p) }
        }
        // The settings file goes along; alone it isn't worth a mention.
        for f in Disk.list(lib + "Preferences") where f.hasSuffix(".plist") && !BundleID.isApple(f) {
            let o = FolderOwner(folder: f)
            if isKnown(o.id), !index.isInstalled(o.id) { add(o.id, lib + "Preferences/" + f) }
        }
        return found.map(item).sorted { a, b in
            // Unknown sizes first: that is where the surprises are.
            func key(_ i: CleanupItem) -> (Int, Int64, String) { (i.reclaimable != nil ? 1 : 0, -i.sizeOnDisk, i.title) }
            return key(a) < key(b)
        }
    }

    private func item(_ o: Owner) -> CleanupItem {
        let v = o.paths.map(sizes.of).reduce(into: Sizes.Value()) { $0.add($1) }
        var text = "\(o.name) is no longer on this Mac, but its data is. \(KnownApps.warning(for: o.id))"
        let newest = Date(timeIntervalSince1970: TimeInterval(v.newest))
        if v.unknown { text += " " + Sizes.unknownNote }
        else if Date().timeIntervalSince(newest) < 3 * 86400 { text += " Something here changed in the last few days, so make sure you don't still use it." }
        text += " (\(o.id))"
        return CleanupItem(id: "orphan:" + o.id.lowercased(), category: .orphans, title: o.name, explanation: text, paths: o.paths, sizeOnDisk: v.disk, reclaimable: v.back,
                           tier: .review, method: .trash, lastUsed: v.unknown || v.newest == 0 ? nil : newest, blockingApps: [AppRef(bundleID: o.id, name: o.name)])
    }
}
