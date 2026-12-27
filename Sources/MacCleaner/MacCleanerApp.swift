import CleanerCore
import SwiftUI
import UICore
import UILists
import UIMain

@main struct MacCleanerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel(engine: LiveEngine())

    var body: some Scene {
        Window("Mac Cleaner", id: "main") {
            RootView(model: model) { screen in
                switch screen {
                case .cleanup: CleanupScreen(model: model)
                case .aiModels: AIModelsScreen(model: model)
                case .apps: AppsScreen(model: model)
                case .developer: DeveloperScreen(model: model)
                case .files: FilesScreen(model: model)
                case .history: HistoryScreen(model: model)
                case .overview, .explorer: EmptyView()
                }
            } confirm: { ConfirmRemovalSheet(model: model, plan: $0) } status: { RemovalStatusBar(model: model) }
                .frame(minWidth: 900, minHeight: 600)
                .onAppear { delegate.model = model }
        }
        .defaultSize(width: 1180, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Scan Again") { Task { await model.startScan() } }.keyboardShortcut("r").disabled(model.phase == .scanning || model.removing != nil)
            }
            CommandGroup(before: .toolbar) {
                ForEach(Array(Screen.allCases.enumerated()), id: \.element) { i, s in
                    Button(s.title) { model.screen = s }.keyboardShortcut(KeyEquivalent(Character("\(i + 1)")))
                }
                Divider()
            }
        }
    }
}

/// Closing the window quits: nothing keeps running. Quitting waits while something is being removed.
final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor weak var model: AppModel?
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        guard let model, model.removing != nil else { return .terminateNow }
        Task { @MainActor in
            while model.removing != nil { try? await Task.sleep(for: .milliseconds(200)) }
            app.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
