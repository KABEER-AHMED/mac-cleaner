import CleanerCore
import SwiftUI

public enum Theme {
    public static let corner: CGFloat = 14
    public static let pad: CGFloat = 20
    public static let accent = Color(red: 0.16, green: 0.62, blue: 0.56)
    /// Categorical colours; pair them with a label, never colour alone.
    public static func color(_ c: ItemCategory) -> Color {
        switch c {
        case .aiModels: Color(red: 0.55, green: 0.40, blue: 0.86)
        case .apps, .orphans: Color(red: 0.24, green: 0.52, blue: 0.90)
        case .docker, .simulators, .developerCaches, .projects, .editors: Color(red: 0.93, green: 0.55, blue: 0.20)
        case .appCaches, .logs: Color(red: 0.16, green: 0.62, blue: 0.56)
        case .browserData: Color(red: 0.86, green: 0.36, blue: 0.52)
        case .files, .duplicates, .installers: Color(red: 0.80, green: 0.66, blue: 0.18)
        case .systemData: Color.gray
        }
    }
}

public struct Card<Content: View>: View {
    let content: Content
    public init(@ViewBuilder content: () -> Content) { self.content = content() }
    public var body: some View {
        content.padding(Theme.pad).frame(maxWidth: .infinity, alignment: .leading)
            .background(.background.secondary, in: .rect(cornerRadius: Theme.corner))
            .overlay(RoundedRectangle(cornerRadius: Theme.corner).strokeBorder(.separator.opacity(0.6)))
    }
}

public struct SizeText: View {
    let bytes: Int64
    public init(_ b: Int64) { bytes = b }
    public var body: some View { Text(Bytes.string(bytes)).monospacedDigit() }
}

public struct TierBadge: View {
    let tier: SafetyTier
    public init(_ t: SafetyTier) { tier = t }
    public var body: some View {
        let (t, s, c): (String, String, Color) = switch tier {
        case .safe: ("Safe", "checkmark.shield", Theme.accent)
        case .review: ("Your call", "eye", .orange)
        case .info: ("Info", "info.circle", .secondary)
        }
        Label { Text(t).foregroundStyle(.primary) } icon: { Image(systemName: s).foregroundStyle(c) }.font(.caption.weight(.medium))
            .padding(.horizontal, 8).padding(.vertical, 3).background(c.opacity(0.13), in: .capsule)
    }
}
