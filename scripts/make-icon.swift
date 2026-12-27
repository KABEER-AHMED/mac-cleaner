// Draws the Mac Cleaner icon: a cube of storage blocks with one bright block lifted free.
// Usage: swift scripts/make-icon.swift [output folder]   (default: Resources)
// Writes AppIcon.icns, and AppIcon.png (1024 px) for checking the look.
import AppKit
import SwiftUI

typealias RGB = (r: CGFloat, g: CGFloat, b: CGFloat)
let space = CGColorSpace(name: CGColorSpace.sRGB)!
func color(_ c: RGB, _ a: CGFloat = 1) -> CGColor { CGColor(colorSpace: space, components: [c.r, c.g, c.b, a])! }
func mix(_ a: RGB, _ b: RGB, _ t: CGFloat) -> RGB { (a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t) }
let white: RGB = (1, 1, 1), ink: RGB = (0.01, 0.10, 0.12)

struct Faces { var top: RGB, left: RGB, right: RGB }
let stored = Faces(top: (0.27, 0.74, 0.66), left: (0.13, 0.53, 0.49), right: (0.07, 0.38, 0.38))
let freed = Faces(top: (1, 1, 0.98), left: (0.80, 0.98, 0.90), right: (0.55, 0.90, 0.78))

/// How much detail a given pixel size gets.
struct Detail {
    var plate: CGFloat      // plate width / canvas width
    var unit: CGFloat       // block edge / plate width
    var gap: CGFloat        // space between blocks, in block edges
    var lift: CGFloat       // how far the free block rises, in block edges
    var fine: Bool          // shadows, glow, highlights
    static func at(_ px: Int) -> Detail {
        switch px {
        // Tiny sizes: blocks are exactly 3 and 6 px, and at 16 px the seams go, as they would only blur.
        case ...16: Detail(plate: 14 / 16, unit: 3 / 14, gap: 0, lift: 0.34, fine: false)
        case ...32: Detail(plate: 28 / 32, unit: 6 / 28, gap: 0.09, lift: 0.46, fine: false)
        case ...64: Detail(plate: 0.83, unit: 0.205, gap: 0.07, lift: 0.50, fine: true)
        default: Detail(plate: 824 / 1024, unit: 0.190, gap: 0.055, lift: 0.55, fine: true)
        }
    }
}

func rounded(_ p: [CGPoint], _ r: CGFloat) -> CGPath {
    let path = CGMutablePath(), n = p.count
    path.move(to: CGPoint(x: (p[n - 1].x + p[0].x) / 2, y: (p[n - 1].y + p[0].y) / 2))
    for i in 0..<n { path.addArc(tangent1End: p[i], tangent2End: p[(i + 1) % n], radius: r) }
    path.closeSubpath()
    return path
}

func draw(_ px: Int) -> CGImage {
    let c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let size = CGFloat(px), d = Detail.at(px), k = size / 1024
    func fill(_ path: CGPath, _ a: CGColor, _ b: CGColor, from: CGPoint, to: CGPoint) {
        c.saveGState(); c.addPath(path); c.clip()
        c.drawLinearGradient(CGGradient(colorsSpace: space, colors: [a, b] as CFArray, locations: [0, 1])!, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        c.restoreGState()
    }
    func glow(_ center: CGPoint, _ radius: CGFloat, _ tint: RGB, _ alpha: CGFloat) {
        c.drawRadialGradient(CGGradient(colorsSpace: space, colors: [color(tint, alpha), color(tint, 0)] as CFArray, locations: [0, 1])!, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
    }

    // Plate
    let w = d.plate * size, plate = CGRect(x: (size - w) / 2, y: (size - w) / 2, width: w, height: w)
    let shape = RoundedRectangle(cornerRadius: w * 0.225, style: .continuous).path(in: plate).cgPath
    c.saveGState()
    if d.fine { c.setShadow(offset: CGSize(width: 0, height: -10 * k), blur: 24 * k, color: color((0, 0, 0), 0.32)) }
    c.addPath(shape); c.setFillColor(color((0.02, 0.17, 0.19))); c.fillPath()
    c.restoreGState()
    fill(shape, color((0.05, 0.39, 0.39)), color((0.01, 0.13, 0.17)), from: CGPoint(x: plate.midX, y: plate.maxY), to: CGPoint(x: plate.midX, y: plate.minY))

    c.saveGState(); c.addPath(shape); c.clip()
    let u = d.unit * w, mid = CGPoint(x: size / 2, y: size / 2)
    if d.fine {
        glow(CGPoint(x: mid.x, y: mid.y + 0.10 * w), 0.52 * w, (0.20, 0.80, 0.70), 0.34)
        // Ground shadow
        c.saveGState(); c.translateBy(x: mid.x, y: mid.y - 1.72 * u); c.scaleBy(x: 1, y: 0.42)
        glow(.zero, 2.3 * u, (0, 0.03, 0.05), 0.75); c.restoreGState()
    }

    // Isometric view: i runs to the lower right, j to the lower left, h up. The cube is centred.
    func at(_ i: CGFloat, _ j: CGFloat, _ h: CGFloat) -> CGPoint {
        CGPoint(x: mid.x + (i - j) * u * 0.8660254, y: mid.y + (h - (i + j) / 2) * u)
    }
    func block(_ i: CGFloat, _ j: CGFloat, _ h: CGFloat, _ f: Faces, bright: Bool) {
        let g = d.gap / 2, a = (i + g, j + g, h + g), b = (i + 1 - g, j + 1 - g, h + 1 - g)
        let r = u * 0.07, near = at(b.0, b.1, b.2)
        let outline = rounded([at(a.0, a.1, b.2), at(b.0, a.1, b.2), at(b.0, a.1, a.2), at(b.0, b.1, a.2), at(a.0, b.1, a.2), at(a.0, b.1, b.2)], r)
        let top = [at(a.0, a.1, b.2), at(b.0, a.1, b.2), near, at(a.0, b.1, b.2)]
        let left = [at(a.0, b.1, b.2), near, at(b.0, b.1, a.2), at(a.0, b.1, a.2)]
        let right = [near, at(b.0, a.1, b.2), at(b.0, a.1, a.2), at(b.0, b.1, a.2)]
        c.saveGState()
        if bright, d.fine { c.setShadow(offset: CGSize(width: 0, height: -16 * k), blur: 46 * k, color: color((0, 0.06, 0.08), 0.65)) }
        // The outline colour shows through as softly lit edges between the faces.
        c.addPath(outline); c.setFillColor(color(bright ? white : mix(f.top, white, d.fine ? 0.10 : 0))); c.fillPath()
        c.restoreGState()
        c.saveGState(); c.addPath(outline); c.clip()
        let e = d.fine ? u * 0.012 : 0
        func face(_ p: [CGPoint], _ from: RGB, _ to: RGB, _ s: CGPoint, _ t: CGPoint) {
            let m = CGPoint(x: (p[0].x + p[2].x) / 2, y: (p[0].y + p[2].y) / 2)
            let q = p.map { v -> CGPoint in let l = hypot(v.x - m.x, v.y - m.y); return CGPoint(x: v.x + (m.x - v.x) * e / l, y: v.y + (m.y - v.y) * e / l) }
            fill(rounded(q, e * 1.5), color(from), color(to), from: s, to: t)
        }
        let deep: CGFloat = d.fine ? (bright ? 0.05 : 0.22) : 0
        face(top, mix(f.top, white, d.fine ? 0.10 : 0), f.top, top[0], top[2])
        face(left, f.left, mix(f.left, ink, deep), left[0], left[2])
        face(right, f.right, mix(f.right, ink, deep), right[1], right[3])
        c.restoreGState()
    }
    for h in 0...1 { for i in 0...1 { for j in 0...1 where (i, j, h) != (1, 1, 1) {
        block(CGFloat(i) - 1, CGFloat(j) - 1, CGFloat(h) - 1, stored, bright: false)
    } } }
    if d.fine { glow(at(0.5, 0.5, 0.5 + d.lift), 1.75 * u, (0.62, 1, 0.86), 0.42) }
    block(0, 0, d.lift, freed, bright: true)

    // Thin light rim along the top edge of the plate
    if d.fine {
        c.addPath(shape); c.setLineWidth(5 * k); c.replacePathWithStrokedPath(); c.clip()
        c.drawLinearGradient(CGGradient(colorsSpace: space, colors: [color(white, 0.42), color(white, 0.04)] as CFArray, locations: [0, 1])!, start: CGPoint(x: 0, y: plate.maxY), end: CGPoint(x: 0, y: plate.midY), options: [.drawsAfterEndLocation])
    }
    c.restoreGState()
    return c.makeImage()!
}

func save(_ image: CGImage, _ url: URL) throws { try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(to: url) }

let out = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "Resources")
let fm = FileManager.default
let temp = fm.temporaryDirectory.appending(path: "mc-icon-\(UUID().uuidString)"), set = temp.appending(path: "AppIcon.iconset")
defer { try? fm.removeItem(at: temp) }
try fm.createDirectory(at: set, withIntermediateDirectories: true)
try fm.createDirectory(at: out, withIntermediateDirectories: true)
for pt in [16, 32, 128, 256, 512] {
    try save(draw(pt), set.appending(path: "icon_\(pt)x\(pt).png"))
    try save(draw(pt * 2), set.appending(path: "icon_\(pt)x\(pt)@2x.png"))
}
try save(draw(1024), out.appending(path: "AppIcon.png"))
let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
tool.arguments = ["-c", "icns", set.path, "-o", out.appending(path: "AppIcon.icns").path]
try tool.run(); tool.waitUntilExit()
guard tool.terminationStatus == 0 else { fatalError("iconutil failed") }
print("Wrote \(out.appending(path: "AppIcon.icns").path)")
