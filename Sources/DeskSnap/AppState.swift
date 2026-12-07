import AppKit
import Combine
import DeskSnapCore
import Foundation
import SwiftUI

extension Notification.Name {
    static let deskSnapReopenMainWindow = Notification.Name("com.desksnap.reopenMainWindow")
}

struct PendingQuitConfirmation: Identifiable {
    let id = UUID()
    let workspaceName: String
    let conflicts: [QuitAppConflict]
    let preResolvedDecisions: [String: QuitConflictAction]
    let onConfirm: ([String: QuitConflictAction]) -> Void
}

@MainActor
final class AppState: ObservableObject {
    @Published var store: WorkspaceStore
    let engine: WorkspaceEngine

    @Published var selectedWorkspaceID: UUID?
    @Published var isCaptureSheetPresented = false
    @Published var captureTargetWorkspaceID: UUID?
    @Published var isSettingsPresented = false
    @Published var pendingQuitConfirmation: PendingQuitConfirmation?

    @Published var isBusy = false
    @Published var busyMessage = ""
    @Published var lastReport: ActionReport?
    @Published var accessibilityGranted: Bool = AccessibilityHelper.isGranted(prompt: false)
    @Published var launchAtLoginStatus: LaunchAtLoginStatus = LaunchAtLoginManager.currentStatus()
    @Published var launchAtLoginError: String?

    weak var mainWindow: NSWindow?
    var openMainWindowAction: (() -> Void)?

    private let menuBarController = MenuBarController()
    private var cancellables: Set<AnyCancellable> = []
    private var hasLaunched = false
    private var lastAppliedShowInMenuBar: Bool?
    private var lastAppliedShowInDock: Bool?
    private var lastAppliedHotkeyEnabled: Bool?
    private var lastAppliedHotkeyShortcut: GlobalHotkeyShortcut?
    @Published var hotkeyRegistrationFailed = false

    init(store: WorkspaceStore? = nil, engine: WorkspaceEngine = WorkspaceEngine()) {
        let resolvedStore = store ?? WorkspaceStore()
        self.store = resolvedStore
        self.engine = engine
        self.selectedWorkspaceID = resolvedStore.activeWorkspaceID ?? resolvedStore.workspaces.first?.id

        resolvedStore.$settings
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] newSettings in
                self?.applyVisibilityAndHotkey(for: newSettings)
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSApplication.didFinishLaunchingNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.hasLaunched = true
                LaunchAtLoginManager.syncLaunchAgentPathIfNeeded()
                self.launchAtLoginStatus = LaunchAtLoginManager.currentStatus()
                self.applyVisibilityAndHotkey(for: self.store.settings)
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .deskSnapReopenMainWindow)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.showMainWindow()
            }
            .store(in: &cancellables)

        if AppDelegate.hasFinishedLaunching {
            DispatchQueue.main.async { [weak self] in
                self?.markLaunchedIfNeeded()
            }
        }
    }

    func markLaunchedIfNeeded() {
        guard !hasLaunched else { return }
        hasLaunched = true
        applyVisibilityAndHotkey(for: store.settings)
    }

    var selectedWorkspace: Workspace? {
        store.workspace(for: selectedWorkspaceID)
    }

    var activeWorkspace: Workspace? {
        store.workspace(for: store.activeWorkspaceID)
    }

    // MARK: - Window, Dock, Menu Bar & Memory Lifecycle

    func showMainWindow() {
        if let win = mainWindow {
            if win.isMiniaturized {
                win.deminiaturize(nil)
            }
            win.makeKeyAndOrderFront(nil)
        } else {
            openMainWindowAction?()
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func handleMainWindowClosed() {
        // Release cached decoded icons and transient UI state when window closes to keep idle RAM minimal
        AppIconCache.shared.purge()
        lastReport = nil
    }

    func applyVisibilityAndHotkey(for settings: AppSettings) {
        guard hasLaunched, NSApp != nil else { return }

        // Apply native NSStatusItem Menu Bar visibility live
        if lastAppliedShowInMenuBar != settings.showInMenuBar {
            menuBarController.configure(visible: settings.showInMenuBar, appState: self)
            lastAppliedShowInMenuBar = settings.showInMenuBar
        }

        // Apply Dock visibility live
        if lastAppliedShowInDock != settings.showInDock {
            let previousKeyWindow = NSApp.keyWindow ?? mainWindow
            let policy: NSApplication.ActivationPolicy = settings.showInDock ? .regular : .accessory
            if NSApp.activationPolicy() != policy {
                NSApp.setActivationPolicy(policy)
                // Re-activate current window so toggling Dock off doesn't hide the Settings/main window
                DispatchQueue.main.async {
                    NSApp.activate(ignoringOtherApps: true)
                    previousKeyWindow?.makeKeyAndOrderFront(nil)
                }
            }
            lastAppliedShowInDock = settings.showInDock
        }

        // Apply customizable zero-CPU system global hotkey
        if lastAppliedHotkeyEnabled != settings.enableGlobalHotkey || lastAppliedHotkeyShortcut != settings.globalHotkey {
            let ok = GlobalHotkeyManager.shared.configure(
                enabled: settings.enableGlobalHotkey,
                shortcut: settings.globalHotkey
            ) { [weak self] in
                self?.showMainWindow()
            }
            if hotkeyRegistrationFailed != (settings.enableGlobalHotkey && !ok) {
                hotkeyRegistrationFailed = settings.enableGlobalHotkey && !ok
            }
            lastAppliedHotkeyEnabled = settings.enableGlobalHotkey
            lastAppliedHotkeyShortcut = settings.globalHotkey
        }
    }

    func setHotkeyRecordingPaused(_ paused: Bool) {
        GlobalHotkeyManager.shared.setPausedForRecording(
            paused,
            enabled: store.settings.enableGlobalHotkey,
            shortcut: store.settings.globalHotkey
        )
    }

    func updateGlobalHotkey(_ shortcut: GlobalHotkeyShortcut) {
        var next = store.settings
        next.globalHotkey = shortcut
        next.enableGlobalHotkey = true
        guard next != store.settings else { return }
        store.settings = next
    }

    func setShowInMenuBar(_ visible: Bool) {
        var next = store.settings
        next.showInMenuBar = visible
        // Safety guard: if hiding BOTH Menu Bar and Dock, auto-enable global hotkey so user can never be locked out
        if !next.showInMenuBar && !next.showInDock {
            next.enableGlobalHotkey = true
        }
        guard next != store.settings else { return }
        store.settings = next
    }

    func setShowInDock(_ visible: Bool) {
        var next = store.settings
        next.showInDock = visible
        if !next.showInMenuBar && !next.showInDock {
            next.enableGlobalHotkey = true
        }
        guard next != store.settings else { return }
        store.settings = next
    }

    func applyVisibilityPreset(_ mode: AppVisibilityMode) {
        var next = store.settings
        switch mode {
        case .menuBarAndDock:
            next.showInMenuBar = true
            next.showInDock = true
        case .menuBarOnly:
            next.showInMenuBar = true
            next.showInDock = false
        case .dockOnly:
            next.showInMenuBar = false
            next.showInDock = true
        case .hiddenHotkeyOnly:
            next.showInMenuBar = false
            next.showInDock = false
            next.enableGlobalHotkey = true
        }
        guard next != store.settings else { return }
        store.settings = next
    }

    // MARK: - Permissions & Actions

    func refreshPermissions() {
        accessibilityGranted = AccessibilityHelper.isGranted(prompt: false)
        launchAtLoginStatus = LaunchAtLoginManager.currentStatus()
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        let result = LaunchAtLoginManager.setEnabled(enabled)
        launchAtLoginStatus = result.status
        launchAtLoginError = result.errorMessage
    }

    func requestAccessibilityPermission() {
        accessibilityGranted = AccessibilityHelper.isGranted(prompt: true)
    }

    func presentCapture(targetWorkspaceID: UUID? = nil) {
        refreshPermissions()
        captureTargetWorkspaceID = targetWorkspaceID
        isCaptureSheetPresented = true
    }

    func createEmptyWorkspace() {
        let count = store.workspaces.count + 1
        let ws = store.createWorkspace(name: "工作区 \(count)")
        selectedWorkspaceID = ws.id
    }

    func openWorkspace(_ workspace: Workspace) {
        guard !isBusy else { return }
        isBusy = true
        busyMessage = "正在打开「\(workspace.name)」…"
        let settings = store.settings
        Task {
            let report = await engine.openWorkspace(workspace, settings: settings)
            self.store.markOpened(workspace.id)
            self.selectedWorkspaceID = workspace.id
            self.lastReport = report
            self.isBusy = false
            self.busyMessage = ""
        }
    }

    func cancelPendingQuitConfirmation() {
        pendingQuitConfirmation = nil
    }

    func resolvePendingQuitConfirmation(userChoices: [String: QuitConflictAction], remember: Bool) {
        guard let pending = pendingQuitConfirmation else { return }
        pendingQuitConfirmation = nil

        if remember {
            var next = store.settings
            for (lowerBID, action) in userChoices {
                next.setRememberedQuitConflictPolicy(action, for: lowerBID)
            }
            if next != store.settings {
                store.settings = next
            }
        }

        var merged = pending.preResolvedDecisions
        for (k, v) in userChoices {
            merged[k.lowercased()] = v
        }
        pending.onConfirm(merged)
    }

    /// Runs conflict detection before executing `.quitApps`; shows modal only for unresolved conflicts when prompting is enabled.
    private func runQuitWithConflictCheck(
        items: [WorkspaceItem],
        workspaceName: String,
        delayForSheetTransition: Bool = false,
        execute: @escaping ([String: QuitConflictAction]) -> Void
    ) {
        isBusy = true
        busyMessage = "正在检查各软件是否存在工作区之外的窗口…"
        let settings = store.settings

        Task {
            let detected = await engine.detectQuitConflicts(for: items, settings: settings)
            var preResolved: [String: QuitConflictAction] = [:]
            var unresolved: [QuitAppConflict] = []

            for conflict in detected {
                if let remembered = settings.rememberedQuitConflictPolicy(for: conflict.bundleID) {
                    preResolved[conflict.id] = remembered
                } else {
                    unresolved.append(conflict)
                }
            }

            if unresolved.isEmpty {
                execute(preResolved)
                return
            }

            if !settings.promptOnQuitConflict {
                var merged = preResolved
                for conflict in unresolved {
                    merged[conflict.id] = settings.defaultQuitConflictPolicy
                }
                execute(merged)
                return
            }

            // Show interactive multi-app conflict dialog
            self.isBusy = false
            self.busyMessage = ""
            if delayForSheetTransition {
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
            self.showMainWindow()
            self.pendingQuitConfirmation = PendingQuitConfirmation(
                workspaceName: workspaceName,
                conflicts: unresolved,
                preResolvedDecisions: preResolved,
                onConfirm: execute
            )
        }
    }

    func closeWorkspace(_ workspace: Workspace, mode: WorkspaceCloseMode? = nil) {
        guard !isBusy else { return }
        let resolvedMode = mode ?? store.settings.defaultCloseMode
        let executeClose: ([String: QuitConflictAction]) -> Void = { [weak self] decisions in
            guard let self else { return }
            self.isBusy = true
            self.busyMessage = "正在\(ActionReport.Operation.from(closeMode: resolvedMode).rawValue)「\(workspace.name)」…"
            let settings = self.store.settings
            Task {
                let report = await self.engine.closeWorkspace(
                    workspace,
                    mode: resolvedMode,
                    quitConflictDecisions: decisions,
                    settings: settings
                )
                if self.store.activeWorkspaceID == workspace.id {
                    self.store.activeWorkspaceID = nil
                }
                self.lastReport = report
                self.isBusy = false
                self.busyMessage = ""
            }
        }

        if resolvedMode == .quitApps {
            runQuitWithConflictCheck(
                items: workspace.enabledItems,
                workspaceName: workspace.name,
                execute: executeClose
            )
        } else {
            executeClose([:])
        }
    }

    func switchToWorkspace(_ target: Workspace, closeMode: WorkspaceCloseMode? = nil) {
        guard !isBusy else { return }
        let previous = activeWorkspace
        let resolvedMode = closeMode ?? store.settings.defaultCloseMode

        let executeSwitch: ([String: QuitConflictAction]) -> Void = { [weak self] decisions in
            guard let self else { return }
            self.isBusy = true
            if let previous, previous.id != target.id {
                self.busyMessage = "正在\(ActionReport.Operation.from(closeMode: resolvedMode).rawValue)「\(previous.name)」并切换到「\(target.name)」…"
            } else {
                self.busyMessage = "正在打开「\(target.name)」…"
            }
            let settings = self.store.settings
            Task {
                let report = await self.engine.switchWorkspace(
                    from: previous,
                    to: target,
                    closeMode: resolvedMode,
                    quitConflictDecisions: decisions,
                    settings: settings
                )
                self.store.markOpened(target.id)
                self.selectedWorkspaceID = target.id
                self.lastReport = report
                self.isBusy = false
                self.busyMessage = ""
            }
        }

        if let previous, previous.id != target.id, resolvedMode == .quitApps {
            runQuitWithConflictCheck(
                items: previous.enabledItems,
                workspaceName: previous.name,
                execute: executeSwitch
            )
        } else {
            executeSwitch([:])
        }
    }

    func openSingleItem(_ item: WorkspaceItem) {
        guard !isBusy else { return }
        isBusy = true
        busyMessage = "正在打开「\(item.title)」…"
        let settings = store.settings
        Task {
            let report = await engine.openItems([item], workspaceName: item.title, settings: settings)
            self.lastReport = report
            self.isBusy = false
            self.busyMessage = ""
        }
    }

    func closeSingleItem(_ item: WorkspaceItem, mode: WorkspaceCloseMode = .closeWindows) {
        guard !isBusy else { return }
        isBusy = true
        busyMessage = "正在\(ActionReport.Operation.from(closeMode: mode).rawValue)「\(item.title)」…"
        let settings = store.settings
        Task {
            let report = await engine.closeItems([item], workspaceName: item.title, mode: mode, settings: settings)
            self.lastReport = report
            self.isBusy = false
            self.busyMessage = ""
        }
    }

    func saveCapturedSnapshot(
        name: String,
        icon: String,
        accentColor: WorkspaceAccentColor,
        notes: String,
        items: [WorkspaceItem],
        targetWorkspaceID: UUID?,
        replaceExisting: Bool,
        andClose: Bool,
        closeMode: WorkspaceCloseMode? = nil
    ) {
        let savedWorkspace: Workspace
        if let targetID = targetWorkspaceID, var existing = store.workspace(for: targetID) {
            if replaceExisting {
                store.replaceItems(of: targetID, with: items)
            } else {
                store.appendItems(items, to: targetID)
            }
            existing = store.workspace(for: targetID) ?? existing
            savedWorkspace = existing
        } else {
            savedWorkspace = store.createWorkspace(
                name: name,
                icon: icon,
                accentColor: accentColor,
                notes: notes,
                items: items
            )
        }

        selectedWorkspaceID = savedWorkspace.id

        if andClose {
            let resolvedMode = closeMode ?? store.settings.defaultCloseMode
            let executeClose: ([String: QuitConflictAction]) -> Void = { [weak self] decisions in
                guard let self else { return }
                self.isBusy = true
                self.busyMessage = "已保存「\(savedWorkspace.name)」，正在\(ActionReport.Operation.from(closeMode: resolvedMode).rawValue)所选工作项…"
                let settings = self.store.settings
                Task {
                    let report = await self.engine.closeItems(
                        items,
                        workspaceName: savedWorkspace.name,
                        mode: resolvedMode,
                        quitConflictDecisions: decisions,
                        settings: settings
                    )
                    if self.store.activeWorkspaceID == savedWorkspace.id {
                        self.store.activeWorkspaceID = nil
                    }
                    self.lastReport = report
                    self.isBusy = false
                    self.busyMessage = ""
                }
            }

            if resolvedMode == .quitApps {
                runQuitWithConflictCheck(
                    items: items,
                    workspaceName: savedWorkspace.name,
                    delayForSheetTransition: true,
                    execute: executeClose
                )
            } else {
                executeClose([:])
            }
        } else {
            store.activeWorkspaceID = savedWorkspace.id
            lastReport = ActionReport(
                operation: .open,
                workspaceName: savedWorkspace.name,
                succeededCount: items.count,
                details: ["已保存 \(items.count) 项到工作区「\(savedWorkspace.name)」"]
            )
        }
    }

    func addDroppedURLs(_ urls: [URL], to workspaceID: UUID) {
        var newItems: [WorkspaceItem] = []
        for url in urls {
            if url.isFileURL {
                let path = URLNormalizer.normalizeFilePath(url.path)
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else { continue }
                let name = url.lastPathComponent
                if isDir.boolValue {
                    if path.hasSuffix(".app") {
                        let bundle = Bundle(path: path)
                        let bid = bundle?.bundleIdentifier ?? ""
                        let appName = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                            ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
                            ?? url.deletingPathExtension().lastPathComponent
                        if !bid.isEmpty {
                            newItems.append(WorkspaceItem(
                                kind: .app,
                                title: appName,
                                subtitle: "应用程序",
                                target: "",
                                appBundleID: bid,
                                appName: appName
                            ))
                        }
                    } else {
                        newItems.append(WorkspaceItem(
                            kind: .folder,
                            title: name,
                            subtitle: URLNormalizer.abbreviateHome(path),
                            target: path,
                            appBundleID: FinderAdapter.finderBundleID,
                            appName: "访达"
                        ))
                    }
                } else {
                    let defaultAppURL = NSWorkspace.shared.urlForApplication(toOpen: url)
                    let defaultBundle = defaultAppURL.flatMap { Bundle(url: $0) }
                    let bid = defaultBundle?.bundleIdentifier ?? "com.apple.Preview"
                    let appName = defaultAppURL?.deletingPathExtension().lastPathComponent ?? "默认应用"
                    newItems.append(WorkspaceItem(
                        kind: .document,
                        title: name,
                        subtitle: URLNormalizer.abbreviateHome(path),
                        target: path,
                        appBundleID: bid,
                        appName: appName
                    ))
                }
            } else if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                let defaultBrowserURL = NSWorkspace.shared.urlForApplication(toOpen: url)
                let bid = defaultBrowserURL.flatMap { Bundle(url: $0)?.bundleIdentifier } ?? "com.google.Chrome"
                let appName = defaultBrowserURL?.deletingPathExtension().lastPathComponent ?? "浏览器"
                newItems.append(WorkspaceItem(
                    kind: .webURL,
                    title: url.host ?? url.absoluteString,
                    subtitle: url.host,
                    target: url.absoluteString,
                    appBundleID: bid,
                    appName: appName
                ))
            }
        }
        if !newItems.isEmpty {
            store.appendItems(newItems, to: workspaceID)
        }
    }
}
