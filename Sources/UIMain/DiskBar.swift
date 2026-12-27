import CleanerCore
import SwiftUI
import UICore

/// Every byte of the disk in one bar.
struct DiskBar: View {
    let disk: DiskBreakdown
    let fullAccess: Bool
    @Binding var hovered: DiskKind?
    let pick: (DiskKind) -> Void
    private let height: CGFloat = 46

    var body: some View {
        GeometryReader { geo in
            let spans = Self.spans(disk, width: geo.size.width)
            ZStack(alignment: .topLeading) {
                ForEach(spans, id: \.kind) { s in
                    KindFill(kind: s.kind).frame(width: s.width, height: height)
                        .opacity(hovered == nil || hovered == s.kind ? 1 : 0.35)
                        .contentShape(.rect)
                        .onTapGesture { pick(s.kind) }
                        .offset(x: s.x)
                }
            }
            .frame(width: geo.size.width, height: height, alignment: .topLeading)
            .clipShape(.rect(cornerRadius: 10))
            .contentShape(.rect)
            .onContinuousHover { phase in
                // Nearest segment, so slivers are easy to hit.
                if case .active(let p) = phase { hovered = (spans.last { p.x >= $0.x - 1 } ?? spans.first)?.kind } else { hovered = nil }
            }
            .overlay(alignment: .topLeading) {
                if let k = hovered, let s = spans.first(where: { $0.kind == k }) {
                    BarTip(kind: k, bytes: disk[k], total: disk.total, fullAccess: fullAccess)
                        .frame(width: 270).fixedSize(horizontal: false, vertical: true)
                        .frame(height: 0, alignment: .bottom)  // grows upwards from the bar
                        .offset(x: min(max(0, s.x + s.width / 2 - 135), max(0, geo.size.width - 270)), y: -8)
                        .allowsHitTesting(false)
                }
            }
        }
        .frame(height: height)
        .animation(.easeOut(duration: 0.12), value: hovered)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Disk use")
        .accessibilityValue(disk.parts.filter { $0.bytes > 0 }.map { "\($0.kind.title) \(Bytes.string($0.bytes))" }.joined(separator: ", "))
    }

    /// Widths follow the sizes; slivers get a few points so they can still be seen.
    static func spans(_ d: DiskBreakdown, width: CGFloat) -> [(kind: DiskKind, x: CGFloat, width: CGFloat)] {
        let parts = d.parts.filter { $0.bytes > 0 }
        guard !parts.isEmpty else { return [] }
        let gap: CGFloat = 2, least: CGFloat = 4, room = max(0, width - gap * CGFloat(parts.count - 1))
        let sizes = parts.map { room * CGFloat(Double($0.bytes) / Double(max(1, d.total))) }
        let extra = sizes.reduce(0) { $0 + max(0, least - $1) }, big = sizes.reduce(0) { $0 + ($1 > least ? $1 : 0) }
        var x: CGFloat = 0
        return zip(parts, sizes).map { p, s in
            let w = s > least ? s - extra * s / max(1, big) : least
            defer { x += w + gap }
            return (p.kind, x, w)
        }
    }
}

/// A segment's fill. Space nobody can see is hatched, so it reads as different even without colour.
struct KindFill: View {
    let kind: DiskKind
    var spacing: CGFloat = 7
    var body: some View {
        if kind.isHatched {
            Canvas { ctx, size in
                let r = CGRect(origin: .zero, size: size)
                ctx.fill(Path(r), with: .color(kind.color.opacity(0.22)))
                ctx.hatch(r, radius: 0, color: kind.color, spacing: spacing, width: spacing / 4)
            }
        } else { Rectangle().fill(kind.color) }
    }
}

private struct BarTip: View {
    let kind: DiskKind, bytes: Int64, total: Int64, fullAccess: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack { Text(kind.title).fontWeight(.semibold); Spacer(); SizeText(bytes).fontWeight(.semibold) }
            Text("\((Double(bytes) / Double(max(1, total))).formatted(.percent.precision(.fractionLength(0...1)))) of the disk").font(.caption).foregroundStyle(.secondary)
            Text(kind.explanation(fullAccess: fullAccess)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(12).background(.background, in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator)).shadow(color: .black.opacity(0.14), radius: 10, y: 3)
        .accessibilityHidden(true)
    }
}

/// Used and free, for places with little room.
struct Gauge2: View {
    let used: Double
    var height: CGFloat = 6
    var body: some View {
        GeometryReader { g in
            Capsule().fill(DiskKind.free.color)
            Capsule().fill(Theme.accent).frame(width: max(height, g.size.width * min(1, max(0, used))))
        }.frame(height: height).accessibilityHidden(true)
    }
}
