import CleanerCore
import SwiftUI
import UICore

/// One thing inside a folder.
package struct FolderEntry: Identifiable {
    package enum Content {
        case folder(DirNode), file(FileEntry)
        /// All files too small to be listed by name.
        case smallFiles
        /// Used space the scan could not see (shown at the top level only).
        case hidden
    }
    package let id: String
    let name: String
    package let bytes: Int64
    package let files: Int
    let modified: Int64
    let content: Content

    var node: DirNode? { if case .folder(let n) = content { n } else { nil } }
    var isDenied: Bool { if case .hidden = content { return true }; return node?.access == .denied }
    var canOpen: Bool { node.map { $0.access == .ok && ($0.totalFiles > 0 || !$0.children.isEmpty) } ?? false }
    /// Has a place on disk that Finder can show.
    var isReal: Bool { switch content { case .folder, .file: true; case .smallFiles, .hidden: false } }
}

/// A folder's contents, biggest first. Only the largest `limit` are kept by name; the rest are still counted.
package struct FolderListing {
    package let entries: [FolderEntry]
    package let foldedCount: Int, foldedBytes: Int64
    /// Folders macOS would not open. Their size is unknown, so they are kept apart.
    package let denied: [FolderEntry]
    package let total: Int64

    package static func make(_ node: DirNode, hidden: Int64 = 0, limit: Int = 600) -> FolderListing {
        // Rank plain numbers first: folders here can hold tens of thousands of children.
        var rank: [(bytes: Int64, index: Int)] = [], denied: [FolderEntry] = []
        rank.reserveCapacity(node.children.count + node.files.count)
        let kids = node.children.count
        for (i, c) in node.children.enumerated() {
            if c.access == .denied, c.totalAllocated == 0 { denied.append(entry(c)) } else { rank.append((c.totalAllocated, i)) }
        }
        for (i, f) in node.files.enumerated() { rank.append((f.allocated, kids + i)) }
        rank.sort { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.index < $1.index }
        var out = rank.prefix(limit).map { r in r.index < kids ? entry(node.children[r.index]) : entry(node.files[r.index - kids]) }
        let rest = rank.dropFirst(limit).reduce(Int64(0)) { $0 + $1.bytes }
        if node.smallFilesCount > 0 {
            out.append(.init(id: "s:", name: node.smallFilesCount == 1 ? "1 small file" : "\(node.smallFilesCount.formatted()) small files", bytes: node.smallFilesAllocated, files: node.smallFilesCount, modified: 0, content: .smallFiles))
        }
        if hidden > 0 { out.append(.init(id: "h:", name: "Hidden from view", bytes: hidden, files: 0, modified: 0, content: .hidden)) }
        out.sort { $0.bytes > $1.bytes }
        return .init(entries: out, foldedCount: max(0, rank.count - limit), foldedBytes: rest, denied: denied, total: node.totalAllocated + hidden)
    }
    static func entry(_ c: DirNode) -> FolderEntry { .init(id: "d:" + c.name, name: c.name, bytes: c.totalAllocated, files: c.totalFiles, modified: c.newestModified, content: .folder(c)) }
    static func entry(_ f: FileEntry) -> FolderEntry { .init(id: "f:" + f.name, name: f.name, bytes: f.allocated, files: 1, modified: f.modified, content: .file(f)) }
}

package struct Tile: Identifiable {
    package enum What {
        case entry(FolderEntry)
        /// Several items drawn as one.
        case folded(count: Int, bytes: Int64, denied: Bool)
    }
    package let id: String
    package let rect: CGRect
    package let what: What
    let kind: DiskKind
    /// Entry of the folder on screen that this tile is, or sits in.
    let topID: String
    /// Folders from the one on screen down to the one holding this tile.
    let trail: [DirNode]
    package let level: Int
    /// Has smaller tiles drawn inside it.
    package let isFrame: Bool

    var entry: FolderEntry? { if case .entry(let e) = what { e } else { nil } }
    var isDenied: Bool { switch what { case .entry(let e): e.isDenied; case .folded(_, _, let d): d } }
    var title: String {
        switch what {
        case .entry(let e): e.name
        case .folded(let n, _, true): "\(n.formatted()) more can't be read"
        case .folded(let n, _, false): n == 1 ? "1 smaller item" : "\(n.formatted()) smaller items"
        }
    }
    var sizeLabel: String {
        switch what {
        case .entry(let e): e.isDenied && e.bytes == 0 ? "Can't be read" : Bytes.string(e.bytes)
        case .folded(_, let b, let d): d ? "Can't be read" : Bytes.string(b)
        }
    }
}

package enum Treemap {
    /// Squarified layout: rectangles whose areas match `values` (largest first), kept as square as possible.
    package static func squarify(_ values: [Double], in bounds: CGRect) -> [CGRect] {
        let sum = values.reduce(0, +)
        guard sum > 0, bounds.width > 0, bounds.height > 0 else { return values.map { _ in .zero } }
        let scale = Double(bounds.width * bounds.height) / sum
        var out: [CGRect] = [], r = bounds, i = 0
        out.reserveCapacity(values.count)
        while i < values.count {
            let side = Double(min(r.width, r.height))
            guard side > 0.01, values[i] > 0 else { out.append(CGRect(origin: r.origin, size: .zero)); i += 1; continue }
            var area = 0.0, big = 0.0, small = Double.infinity, worst = Double.infinity, j = i
            while j < values.count {
                let a = values[j] * scale
                guard a > 0 else { break }
                let s = area + a, hi = max(big, a), lo = min(small, a)
                let w = max(side * side * hi / (s * s), s * s / (side * side * lo))
                if w > worst { break }
                worst = w; area = s; big = hi; small = lo; j += 1
            }
            let thick = min(area / side, Double(max(r.width, r.height)))
            var at = 0.0
            for k in i..<j {
                let len = values[k] * scale / area * side
                out.append(r.width >= r.height ? CGRect(x: r.minX, y: r.minY + at, width: thick, height: len) : CGRect(x: r.minX + at, y: r.minY, width: len, height: thick))
                at += len
            }
            if r.width >= r.height { r = CGRect(x: r.minX + thick, y: r.minY, width: max(0, r.width - thick), height: r.height) }
            else { r = CGRect(x: r.minX, y: r.minY + thick, width: r.width, height: max(0, r.height - thick)) }
            i = j
        }
        return out
    }

    /// Remembers the contents of folders drawn inside other folders, so resizing the window stays smooth.
    package final class Cache {
        private var seen: [ObjectIdentifier: FolderListing] = [:]
        package init() {}
        func listing(_ n: DirNode) -> FolderListing {
            if let l = seen[ObjectIdentifier(n)] { return l }
            let l = FolderListing.make(n, limit: maxInner); seen[ObjectIdentifier(n)] = l; return l
        }
    }

    static let titleHeight: CGFloat = 20, deniedHeight: CGFloat = 46, maxTop = 140, maxInner = 36

    /// Everything to draw for a folder, parents before the tiles inside them.
    package static func tiles(listing: FolderListing, node: DirNode, rules: KindRules?, kind: DiskKind, size: CGSize, cache: Cache) -> [Tile] {
        var out: [Tile] = [], area = CGRect(origin: .zero, size: size)
        if !listing.denied.isEmpty, size.height > 160 {
            let slots = max(1, min(listing.denied.count, Int(size.width / 170))), w = size.width / CGFloat(slots)
            area.size.height -= deniedHeight
            let more = listing.denied.count - slots
            for i in 0..<slots {
                let r = CGRect(x: w * CGFloat(i), y: area.maxY, width: w, height: deniedHeight).insetBy(dx: 1, dy: 1)
                if more > 0, i == slots - 1 { out.append(.init(id: "denied", rect: r, what: .folded(count: more + 1, bytes: 0, denied: true), kind: .hidden, topID: "", trail: [node], level: 0, isFrame: false)) }
                else { let e = listing.denied[i]; out.append(.init(id: e.id, rect: r, what: .entry(e), kind: .hidden, topID: e.id, trail: [node], level: 0, isFrame: false)) }
            }
        }
        place(listing, in: area, node: node, rules: rules, kind: kind, level: 0, topID: nil, trail: [node], prefix: "", max: maxTop, cache: cache, into: &out)
        return out
    }

    private static func place(_ l: FolderListing, in area: CGRect, node: DirNode, rules: KindRules?, kind: DiskKind, level: Int, topID: String?, trail: [DirNode], prefix: String, max cap: Int, cache: Cache, into out: inout [Tile]) {
        let full = Double(area.width * area.height), total = Double(l.entries.reduce(l.foldedBytes) { $0 + $1.bytes })
        guard total > 0, full > 0 else { return }
        // Anything too small to point at joins the "smaller items" tile.
        let minArea = level == 0 ? 260.0 : 160.0
        let shown = l.entries.prefix(cap).prefix { Double($0.bytes) / total * full >= minArea }
        let rest = l.entries.dropFirst(shown.count).filter { $0.bytes > 0 }
        let restCount = rest.count + l.foldedCount, restBytes = rest.reduce(l.foldedBytes) { $0 + $1.bytes }
        // Give the folded tile enough room to be seen, without changing any number.
        var values = shown.map { Double($0.bytes) }
        if restBytes > 0 { values.append(max(Double(restBytes), min(total * 0.02, total * minArea / full))) }
        let rects = squarify(values, in: area)
        for (e, raw) in zip(shown, rects) {
            let r = raw.insetBy(dx: 1, dy: 1), top = topID ?? e.id
            let nextRules = e.node.flatMap { rules?.next($0.name) }
            let k: DiskKind = e.isDenied ? .hidden : nextRules?.kind ?? kind
            let inner = CGRect(x: r.minX + 3, y: r.minY + titleHeight + 2, width: r.width - 6, height: r.height - titleHeight - 5)
            // Folders that fill much of the map show more of what is inside.
            let nest = e.canOpen && !(e.node?.children.isEmpty == true && e.node?.files.isEmpty == true) && !e.name.hasSuffix(".app") && (level == 0 ? inner.width > 70 && inner.height > 34 : level < 4 && inner.width > 150 && inner.height > 90)
            out.append(.init(id: prefix + e.id, rect: r, what: .entry(e), kind: k, topID: top, trail: trail, level: level, isFrame: nest))
            if nest, let n = e.node {
                place(cache.listing(n), in: inner, node: n, rules: nextRules, kind: k, level: level + 1, topID: top, trail: trail + [n], prefix: prefix + e.id + "/", max: maxInner, cache: cache, into: &out)
            }
        }
        if restBytes > 0, let r = rects.last?.insetBy(dx: 1, dy: 1) {
            out.append(.init(id: prefix + "folded", rect: r, what: .folded(count: restCount, bytes: restBytes, denied: false), kind: .other, topID: topID ?? "", trail: trail, level: level, isFrame: false))
        }
    }

    package static func hit(_ p: CGPoint, _ tiles: [Tile]) -> Tile? { tiles.last { $0.rect.contains(p) } }
}

extension GraphicsContext {
    func hatch(_ rect: CGRect, radius: CGFloat, color: Color, spacing: CGFloat = 7, width: CGFloat = 1.5) {
        drawLayer { c in
            c.clip(to: Path(roundedRect: rect, cornerRadius: radius))
            var p = Path(), x = rect.minX - rect.height
            while x < rect.maxX { p.move(to: CGPoint(x: x, y: rect.maxY)); p.addLine(to: CGPoint(x: x + rect.height, y: rect.minY)); x += spacing }
            c.stroke(p, with: .color(color), lineWidth: width)
        }
    }
}

/// Draws the tiles. Equatable, so moving the pointer never redraws it.
struct TreemapCanvas: View, Equatable {
    let tiles: [Tile], stamp: Int
    @Environment(\.colorScheme) private var scheme
    nonisolated static func == (a: Self, b: Self) -> Bool { a.stamp == b.stamp }

    var body: some View {
        Canvas(rendersAsynchronously: false) { ctx, _ in
            let dark = scheme == .dark, paper = Color(nsColor: .windowBackgroundColor)
            for t in tiles where t.rect.width > 1 && t.rect.height > 1 {
                let radius: CGFloat = min(t.level == 0 ? 7 : 4, t.rect.width / 4, t.rect.height / 4)
                let shape = Path(roundedRect: t.rect, cornerRadius: radius)
                if t.level > 0 { ctx.fill(shape, with: .color(paper)) }
                if t.isDenied {
                    ctx.fill(shape, with: .color(t.kind.color.opacity(0.10)))
                    ctx.hatch(t.rect, radius: radius, color: t.kind.color.opacity(0.28))
                } else {
                    ctx.fill(shape, with: .color(t.kind.color.opacity(t.isFrame ? (dark ? 0.16 : 0.13) : (dark ? 0.42 : 0.34))))
                }
                label(t, ctx)
            }
        }
    }

    private func label(_ t: Tile, _ ctx: GraphicsContext) {
        let r = t.rect.insetBy(dx: 6, dy: 0)
        guard r.width > 30, r.height > 15 else { return }
        let size: CGFloat = t.level == 0 ? 12 : 11
        let oneLine = t.isFrame || r.height < 34
        let name = ctx.resolve(Text(t.title).font(.system(size: size, weight: t.level == 0 ? .semibold : .medium)).foregroundStyle(.primary))
        let value = ctx.resolve(Text(t.sizeLabel).font(.system(size: 11)).monospacedDigit().foregroundStyle(.primary.opacity(0.72)))
        let nameSize = name.measure(in: CGSize(width: 2000, height: 40)), valueSize = value.measure(in: CGSize(width: 2000, height: 40))
        let y = t.isFrame ? t.rect.minY + 4 : oneLine ? t.rect.midY - nameSize.height / 2 : t.rect.minY + 6
        let roomForValue = oneLine && r.width > nameSize.width + valueSize.width + 8
        clipped(name, nameSize, CGRect(x: r.minX, y: y, width: roomForValue ? r.width - valueSize.width - 8 : r.width, height: nameSize.height), ctx, t)
        if oneLine { if roomForValue { ctx.draw(value, at: CGPoint(x: r.maxX, y: y + nameSize.height / 2), anchor: .trailing) } }
        else if r.width > valueSize.width { ctx.draw(value, at: CGPoint(x: r.minX, y: y + nameSize.height + 1), anchor: .topLeading) }
    }

    /// Long names fade out instead of running over the next tile.
    private func clipped(_ text: GraphicsContext.ResolvedText, _ size: CGSize, _ box: CGRect, _ ctx: GraphicsContext, _ t: Tile) {
        guard size.width > box.width else { ctx.draw(text, at: box.origin, anchor: .topLeading); return }
        ctx.drawLayer { c in
            c.clipToLayer { m in
                m.fill(Path(box), with: .linearGradient(Gradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: max(0, 1 - 18 / box.width)), .init(color: .clear, location: 1)]), startPoint: box.origin, endPoint: CGPoint(x: box.maxX, y: box.minY)))
            }
            c.draw(text, at: box.origin, anchor: .topLeading)
        }
    }
}
