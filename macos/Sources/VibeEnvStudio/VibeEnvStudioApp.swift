import AppKit
import SwiftUI

@main
struct VibeEnvStudioApp: App {
    @StateObject private var appState = AppState()

    init() {
        NSApplication.shared.setActivationPolicy(.regular)
        DispatchQueue.main.async {
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
    }

    var body: some Scene {
        WindowGroup {
            MainWindowView()
                .environmentObject(appState)
                .frame(minWidth: 980, minHeight: 680)
        }
        .windowStyle(.titleBar)
        .defaultSize(width: 1120, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("环境操作") {
                Button("重新体检全机环境") {
                    Task { await appState.refreshAll() }
                }
                .keyboardShortcut("r", modifiers: .command)

                Button("复制脱敏诊断报告") {
                    appState.copyDiagnosticReport()
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])
            }
        }
    }
}
