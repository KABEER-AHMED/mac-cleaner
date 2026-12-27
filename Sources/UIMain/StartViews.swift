import CleanerCore
import SwiftUI
import UICore

/// Before the first scan, and when a scan could not finish.
struct WelcomeView: View {
    let model: AppModel
    var problem: String?
    @AppStorage("hideAccessCard") private var hideAccessCard = false

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                Image(systemName: problem == nil ? "internaldrive" : "exclamationmark.triangle")
                    .font(.system(size: 52, weight: .light)).foregroundStyle(Theme.accent).accessibilityHidden(true)
                VStack(spacing: 8) {
                    Text(problem == nil ? "See where your storage went" : "The scan didn't finish").font(.system(size: 28, weight: .semibold))
                    Text(problem ?? "Mac Cleaner looks through the whole disk and shows what takes up space. Nothing is removed until you say so.")
                        .font(.title3).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 480).fixedSize(horizontal: false, vertical: true)
                }
                if let v = model.volume {
                    VStack(spacing: 8) {
                        Gauge2(used: Double(v.usedBytes) / Double(max(1, v.totalBytes)), height: 12)
                        HStack { Text("\(Bytes.string(v.usedBytes)) used"); Spacer(); Text("\(Bytes.string(v.freeBytes)) free").foregroundStyle(.secondary) }.monospacedDigit()
                    }.frame(maxWidth: 480).accessibilityElement(children: .combine)
                }
                Button { Task { await model.startScan() } } label: { Text(problem == nil ? "Scan my Mac" : "Try Again").fontWeight(.semibold).padding(.horizontal, 18) }
                    .buttonStyle(.borderedProminent).controlSize(.extraLarge).keyboardShortcut(.defaultAction)
                if model.hasFullDiskAccess == false, !hideAccessCard { AccessCard(model: model) { hideAccessCard = true }.frame(maxWidth: 560).padding(.top, 8) }
            }
            .padding(32).frame(maxWidth: .infinity).containerRelativeFrame(.vertical, alignment: .center) { h, _ in h }
        }.scrollBounceBehavior(.basedOnSize)
    }
}

struct AccessCard: View {
    let model: AppModel, dismiss: () -> Void
    var body: some View {
        Card {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "lock.shield").font(.title).foregroundStyle(Theme.accent).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Want the full picture?").font(.headline)
                    Text("macOS hides some folders, such as app data and the Trash. Full Disk Access lets Mac Cleaner measure them too. Everything it reads stays on this Mac.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 12) {
                        Button("Open Settings") { model.openFullDiskAccessSettings() }.tint(nil)
                        Text("Optional. You can scan without it.").font(.callout).foregroundStyle(.secondary)
                    }.padding(.top, 4)
                }
                Spacer(minLength: 0)
                Button("Hide this", systemImage: "xmark", action: dismiss).labelStyle(.iconOnly).buttonStyle(.borderless).help("Hide this")
            }
        }
    }
}

struct ScanningView: View {
    let model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let p = model.progress, goal = max(1, model.volume?.dataUsed ?? 1), part = min(0.98, Double(p.bytes) / Double(goal))
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Looking through your disk").font(.system(size: 28, weight: .semibold))
                Text("This only reads sizes. Nothing is changed.").font(.title3).foregroundStyle(.secondary)
            }
            GeometryReader { g in
                RoundedRectangle(cornerRadius: 10).fill(DiskKind.free.color)
                RoundedRectangle(cornerRadius: 10).fill(Theme.accent)
                    .overlay { if !reduceMotion { Sheen() } }
                    .clipShape(.rect(cornerRadius: 10))
                    .frame(width: max(20, g.size.width * part))
            }
            .frame(height: 46).animation(reduceMotion ? nil : .smooth(duration: 0.6), value: part)
            .accessibilityElement().accessibilityLabel("Scan progress").accessibilityValue(part.formatted(.percent.precision(.fractionLength(0))))
            HStack(alignment: .top, spacing: 36) {
                counter(Bytes.string(p.bytes), "measured so far")
                counter(p.files.formatted(), "files")
                counter(p.directories.formatted(), "folders")
            }.animation(reduceMotion ? nil : .default, value: p.files)
            HStack(spacing: 8) {
                Image(systemName: "folder").foregroundStyle(.secondary).accessibilityHidden(true)
                Text(p.currentPath.isEmpty ? "Getting ready…" : ScanResult.shorten(p.currentPath)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }.accessibilityElement(children: .combine)
            Button("Stop") { model.stopScan() }.controlSize(.large).keyboardShortcut(.cancelAction)
        }
        .frame(maxWidth: 680).padding(32).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    private func counter(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.title.weight(.semibold)).monospacedDigit().contentTransition(reduceMotion ? .identity : .numericText())
            Text(label).foregroundStyle(.secondary)
        }.accessibilityElement(children: .combine)
    }
}

extension ScanResult {
    /// Progress paths arrive many times a second, so this only trims text and never touches the disk.
    static func shorten(_ p: String) -> String { p.hasPrefix(dataPrefix + "/") ? String(p.dropFirst(dataPrefix.count)) : p }
}

/// A slow, soft band of light. It shows that work is going on, no more.
private struct Sheen: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { t in
            GeometryReader { g in
                let at = t.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.8) / 2.8
                LinearGradient(colors: [.white.opacity(0), .white.opacity(0.22), .white.opacity(0)], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 140).offset(x: -140 + (g.size.width + 140) * at)
            }
        }.allowsHitTesting(false)
    }
}
