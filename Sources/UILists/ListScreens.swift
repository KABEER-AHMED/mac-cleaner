import CleanerCore
import SwiftUI
import UICore

public struct CleanupScreen: View {
    let model: AppModel
    public init(model: AppModel) { self.model = model }
    public var body: some View {
        Gate(model: model, value: model.cleanup, waiting: "Working out what can go…") { items in
            if items.isEmpty {
                ContentUnavailableView("Nothing to clean up", systemImage: "sparkles", description: Text("Your Mac is tidy. Look here again after a while."))
            } else {
                let safe = Back(items.filter { $0.tier == .safe && $0.isRemovable }), mine = Back(items.filter { $0.tier == .review && $0.isRemovable })
                ItemList(model: model, items: items, grouping: .tierThenCategory, options: .init(showTier: false, showCategory: false),
                         title: safe.count > 0 && safe.bytes > 0 ? "\(Bytes.string(safe.bytes)) is safe to clear" : "A few things to look at",
                         subtitle: mine.count > 0 ? (mine.bytes > 0 ? "Another \(Bytes.string(mine.bytes))\(mine.unknown > 0 ? "+" : "") is your call." : "The rest is your call.") : "Everything here rebuilds itself.") {
                    AccessNote(model: model, text: "macOS is hiding some folders, so there may be more.")
                }
            }
        }
    }
}

public struct DeveloperScreen: View {
    let model: AppModel
    public init(model: AppModel) { self.model = model }
    public var body: some View {
        Gate(model: model, value: model.cleanup?.filter(\.category.isDeveloper), waiting: "Looking at your developer tools…") { items in
            if items.isEmpty {
                ContentUnavailableView("No developer leftovers", systemImage: "hammer", description: Text("Old simulators, build folders and package caches would show up here."))
            } else {
                ItemList(model: model, items: items, grouping: .category, options: .init(showCategory: false),
                         title: "\(Bytes.string(items.diskTotal)) in developer files",
                         subtitle: "Simulators, Docker, packages and build folders. Installed tools such as Homebrew and Anaconda are in Explorer.") { EmptyView() }
            }
        }
    }
}

// MARK: AI models

enum ModelRuntime {
    /// Told by where the model lives, since a finding has no field for it.
    static func name(_ i: CleanupItem) -> String {
        if case .tool(.ollamaRemove) = i.method { return "Ollama" }
        let p = (i.paths.first ?? "").lowercased()
        for (mark, name) in [("/.lmstudio", "LM Studio"), ("/lm-studio", "LM Studio"), ("/.ollama", "Ollama"), ("huggingface", "Hugging Face"), ("/whisper", "Whisper"), ("/torch", "PyTorch"), ("com.docker", "Docker")] where p.contains(mark) { return name }
        for name in ["LM Studio", "Ollama", "Hugging Face"] where i.explanation.localizedStandardContains(name) { return name }
        return i.blockingApps.first?.name ?? "Other"
    }
}

public struct AIModelsScreen: View {
    let model: AppModel
    public init(model: AppModel) { self.model = model }
    public var body: some View {
        Gate(model: model, value: model.cleanup?.filter { $0.category == .aiModels }, waiting: "Looking for AI models…") { items in
            if items.isEmpty {
                ContentUnavailableView("No AI models found", systemImage: "brain", description: Text("Models from LM Studio, Ollama and others would show up here."))
            } else {
                let total = items.reduce(0) { $0 + $1.sizeOnDisk }
                ItemList(model: model, items: items, grouping: .flat,
                         options: .init(showTier: true, tag: { ModelRuntime.name($0) }, barMax: items.map(\.sizeOnDisk).max(), missingLastUsed: "Last use not known"),
                         title: "\(Bytes.string(total)) in AI models",
                         subtitle: "\(countText(items.count, "model")). You can download them again later.") { RuntimeBar(items: items).padding(.bottom, 16) }
            }
        }
    }
}

/// One bar split by runtime, with every part named underneath.
struct RuntimeBar: View {
    let items: [CleanupItem]
    var body: some View {
        let parts = Dictionary(grouping: items, by: ModelRuntime.name).map { (name: $0.key, bytes: $0.value.reduce(0) { $0 + $1.sizeOnDisk }) }.sorted { ($0.bytes, $1.name) > ($1.bytes, $0.name) }
        let total = max(1, parts.reduce(0) { $0 + $1.bytes })
        func shade(_ i: Int) -> Color { Theme.color(.aiModels).opacity(max(0.25, 1 - Double(i) * 0.3)) }
        return VStack(alignment: .leading, spacing: 8) {
            GeometryReader { g in
                HStack(spacing: 2) {
                    ForEach(Array(parts.enumerated()), id: \.offset) { i, p in
                        Rectangle().fill(shade(i)).frame(width: max(3, (g.size.width - CGFloat(parts.count - 1) * 2) * CGFloat(p.bytes) / CGFloat(total)))
                    }
                }.clipShape(.capsule)
            }.frame(height: 12)
            HStack(spacing: 16) {
                ForEach(Array(parts.enumerated()), id: \.offset) { i, p in
                    HStack(spacing: 5) { Circle().fill(shade(i)).frame(width: 8, height: 8); Text(p.name).fontWeight(.medium); SizeText(p.bytes).foregroundStyle(.secondary) }.lineLimit(1)
                }
            }.font(.callout)
        }.accessibilityElement(children: .ignore).accessibilityLabel(parts.map { "\($0.name) \(Bytes.string($0.bytes))" }.joined(separator: ", "))
    }
}

/// Shown only when macOS is known to be hiding something.
struct AccessNote: View {
    let model: AppModel, text: String
    var body: some View {
        if model.hasFullDiskAccess == false {
            Note(text, symbol: "lock.fill", color: .orange) { Button("Allow Access…") { model.openFullDiskAccessSettings() }.controlSize(.small).fixedSize() }.padding(.bottom, 12)
        }
    }
}
