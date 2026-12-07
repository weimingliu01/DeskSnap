import AppKit
import DeskSnapCore
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static var hasFinishedLaunching = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.hasFinishedLaunching = true
        let store = WorkspaceStore()
        let policy: NSApplication.ActivationPolicy = store.settings.showInDock ? .regular : .accessory
        NSApp.setActivationPolicy(policy)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        NotificationCenter.default.post(name: .deskSnapReopenMainWindow, object: nil)
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

@main
struct DeskSnapApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var appState = AppState()

    var body: some Scene {
        Window("DeskSnap", id: "main") {
            MainWindowView()
                .environmentObject(appState)
                .environmentObject(appState.store)
                .frame(minWidth: 880, minHeight: 580)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1040, height: 690)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("捕获当前桌面快照…") {
                    appState.presentCapture(targetWorkspaceID: nil)
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])

                Button("新建空白工作区") {
                    appState.createEmptyWorkspace()
                }
                .keyboardShortcut("n", modifiers: [.command])

                Divider()

                Button("一键打开当前工作区") {
                    if let selected = appState.selectedWorkspace {
                        appState.openWorkspace(selected)
                    }
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])

                Button("一键关闭当前工作区") {
                    if let selected = appState.selectedWorkspace {
                        appState.closeWorkspace(selected)
                    }
                }
                .keyboardShortcut("w", modifiers: [.command, .shift])
            }
        }

        Settings {
            SettingsView()
                .environmentObject(appState)
                .environmentObject(appState.store)
                .frame(width: 640, height: 520)
        }
    }
}
