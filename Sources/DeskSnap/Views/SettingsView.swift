import AppKit
import DeskSnapCore
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var store: WorkspaceStore
    @Environment(\.dismiss) private var dismiss

    private enum SettingsTab: Int, CaseIterable, Identifiable {
        case general = 0
        case preferences = 1
        case permissions = 2
        case ignoredApps = 3

        var id: Int { rawValue }

        var title: String {
            switch self {
            case .general: return "常规与显示"
            case .preferences: return "操作偏好"
            case .permissions: return "系统权限"
            case .ignoredApps: return "忽略应用"
            }
        }

        var symbolName: String {
            switch self {
            case .general: return "macwindow"
            case .preferences: return "slider.horizontal.3"
            case .permissions: return "lock.shield"
            case .ignoredApps: return "eye.slash"
            }
        }
    }

    @State private var selectedTab: SettingsTab = .general
    @State private var runningApps: [RunningAppInfo] = []
    @State private var memoryMB: Double = ProcessMetrics.physicalMemoryMB()
    @State private var wpsCloudDataGranted: Bool = false

    private var showInMenuBarBinding: Binding<Bool> {
        Binding(
            get: { store.settings.showInMenuBar },
            set: { appState.setShowInMenuBar($0) }
        )
    }

    private var showInDockBinding: Binding<Bool> {
        Binding(
            get: { store.settings.showInDock },
            set: { appState.setShowInDock($0) }
        )
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { appState.launchAtLoginStatus.isEnabled },
            set: { appState.setLaunchAtLogin($0) }
        )
    }

    var body: some View {
        ZStack {
            VisualEffectBackground(material: .windowBackground, blendingMode: .behindWindow)

            VStack(spacing: 0) {
                // Custom native-styled segmented tab bar (avoids macOS SwiftUI TabView "..." label truncation in sheets)
                HStack(spacing: 4) {
                    ForEach(SettingsTab.allCases) { tab in
                        let isSelected = (selectedTab == tab)
                        Button {
                            withAnimation(.easeOut(duration: 0.14)) {
                                selectedTab = tab
                            }
                        } label: {
                            HStack(spacing: 5.5) {
                                Image(systemName: tab.symbolName)
                                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                                Text(tab.title)
                                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .foregroundStyle(isSelected ? .primary : .secondary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(isSelected ? Color(nsColor: .controlBackgroundColor).opacity(0.95) : Color.clear)
                                    .shadow(color: isSelected ? .black.opacity(0.10) : .clear, radius: 2, y: 1)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .stroke(isSelected ? Color.primary.opacity(0.10) : Color.clear, lineWidth: 0.7)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3.5)
                .background(Color.primary.opacity(0.06))
                .overlay(
                    RoundedRectangle(cornerRadius: 9.5, style: .continuous)
                        .stroke(Color.primary.opacity(0.08), lineWidth: 0.7)
                )
                .clipShape(RoundedRectangle(cornerRadius: 9.5, style: .continuous))
                .padding(.top, 14)
                .padding(.bottom, 10)

                Group {
                    switch selectedTab {
                    case .general:
                        appearanceAndVisibilityTab
                    case .preferences:
                        preferencesTab
                    case .permissions:
                        permissionsTab
                    case .ignoredApps:
                        ignoredAppsTab
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)

                Divider().opacity(0.6)

                HStack {
                    Text("数据文件：\(URLNormalizer.abbreviateHome(store.storageURL.path))")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                    Spacer()
                    Button("在访达中定位") {
                        NSWorkspace.shared.activateFileViewerSelecting([store.storageURL])
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11.5))

                    Button("完成") { dismiss() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
        }
        .onAppear {
            appState.refreshPermissions()
            runningApps = RunningAppInfo.currentRegularApps()
            memoryMB = ProcessMetrics.physicalMemoryMB()
        }
        .onDisappear {
            // Release temporary running-app list immediately when Settings closes
            runningApps = []
        }
    }

    // MARK: - Tab 0: Menu Bar & Dock Visibility + Low-Memory Status

    private var appearanceAndVisibilityTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Quick visibility mode selector (4 presets)
                VStack(alignment: .leading, spacing: 8) {
                    Text("快速预设模式")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)

                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                        visibilityPresetCard(
                            mode: .menuBarAndDock,
                            icon: "rectangle.topthird.inset.filled",
                            title: "完整模式",
                            subtitle: "菜单栏 + 程序坞均显示"
                        )
                        visibilityPresetCard(
                            mode: .menuBarOnly,
                            icon: "menubar.rectangle",
                            title: "轻量菜单栏模式",
                            subtitle: "隐藏程序坞与 ⌘Tab（推荐）"
                        )
                        visibilityPresetCard(
                            mode: .dockOnly,
                            icon: "dock.rectangle",
                            title: "标准应用模式",
                            subtitle: "隐藏顶部菜单栏（适合刘海屏）"
                        )
                        visibilityPresetCard(
                            mode: .hiddenHotkeyOnly,
                            icon: "eye.slash.fill",
                            title: "双隐藏静默模式",
                            subtitle: "两处均隐藏 · 按 \(store.settings.globalHotkey.displayString) 唤出"
                        )
                    }
                }

                // Independent toggles
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("在顶部菜单栏显示图标", isOn: showInMenuBarBinding)
                    Divider().opacity(0.5)
                    Toggle("在底部程序坞 (Dock) 显示图标", isOn: showInDockBinding)
                    Divider().opacity(0.5)
                    HStack(spacing: 10) {
                        Toggle("启用全局唤起快捷键", isOn: $store.settings.enableGlobalHotkey)
                            .disabled(store.settings.visibilityMode == .hiddenHotkeyOnly)
                        Spacer()
                        HotkeyRecorderView(
                            shortcut: $store.settings.globalHotkey,
                            isEnabled: store.settings.enableGlobalHotkey,
                            onRecordingStateChanged: { paused in
                                appState.setHotkeyRecordingPaused(paused)
                            },
                            onShortcutChanged: { newShortcut in
                                appState.updateGlobalHotkey(newShortcut)
                            }
                        )
                    }
                    if appState.hotkeyRegistrationFailed {
                        Text("⚠ 快捷键「\(store.settings.globalHotkey.displayString)」可能已被系统或其它软件占用，请点击录制栏更换其它组合键。")
                            .font(.system(size: 11))
                            .foregroundStyle(.orange)
                    }
                    Divider().opacity(0.5)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 10) {
                            Toggle("登录 Mac 时自动启动 DeskSnap（开机自启动）", isOn: launchAtLoginBinding)
                            Spacer()
                            if appState.launchAtLoginStatus == .requiresApproval {
                                Button("前往登录项允许") {
                                    LaunchAtLoginManager.openLoginItemsSettings()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            } else if appState.launchAtLoginStatus.isEnabled {
                                Button("登录项设置") {
                                    LaunchAtLoginManager.openLoginItemsSettings()
                                }
                                .buttonStyle(.borderless)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                            }
                        }
                        if let err = appState.launchAtLoginError, !err.isEmpty {
                            Text("⚠ \(err)")
                                .font(.system(size: 11))
                                .foregroundStyle(.orange)
                        } else if appState.launchAtLoginStatus == .requiresApproval {
                            Text("⚠ \(appState.launchAtLoginStatus.statusDescription)")
                                .font(.system(size: 11))
                                .foregroundStyle(.orange)
                        } else if appState.launchAtLoginStatus.isEnabled {
                            Text(appState.launchAtLoginStatus.statusDescription)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(14)
                .background(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .stroke(Color.primary.opacity(0.08), lineWidth: 0.8)
                )
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))

                // Current mode explanation & anti-lockout notice
                let mode = store.settings.visibilityMode
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: mode == .hiddenHotkeyOnly ? "key.fill" : "info.circle.fill")
                        .foregroundStyle(mode == .hiddenHotkeyOnly ? .orange : .accentColor)
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("当前状态：\(mode.title)")
                            .font(.system(size: 12.5, weight: .semibold))
                        Text(mode == .hiddenHotkeyOnly
                             ? "菜单栏与程序坞均不显示图标，零视觉打扰。随时按自定义快捷键 \(store.settings.globalHotkey.displayString) 或通过聚焦搜索 (Spotlight) 打开 DeskSnap 即可唤出主窗口。"
                             : mode.description)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(12)
                .background((mode == .hiddenHotkeyOnly ? Color.orange : Color.accentColor).opacity(0.09))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke((mode == .hiddenHotkeyOnly ? Color.orange : Color.accentColor).opacity(0.22), lineWidth: 0.8)
                )
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                // Memory efficiency readout
                HStack(spacing: 10) {
                    Image(systemName: "leaf.fill")
                        .foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(format: "当前物理内存占用：%.1f MB（空载 CPU ≈ 0%%）", memoryMB))
                            .font(.system(size: 12, weight: .medium))
                        Text("关闭主窗口时会自动清空图标缓存，无后台定时轮询；如需彻底归零内存，按 ⌘Q 退出即可。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("释放缓存") {
                        AppIconCache.shared.purge()
                        memoryMB = ProcessMetrics.physicalMemoryMB()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(12)
                .background(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.primary.opacity(0.08), lineWidth: 0.8)
                )
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .padding(4)
        }
    }

    private func visibilityPresetCard(mode: AppVisibilityMode, icon: String, title: String, subtitle: String) -> some View {
        let isSelected = (store.settings.visibilityMode == mode)
        return Button {
            withAnimation(.easeOut(duration: 0.16)) {
                appState.applyVisibilityPreset(mode)
            }
        } label: {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isSelected ? Color.accentColor.opacity(0.20) : Color.primary.opacity(0.06))
                        .frame(width: 32, height: 32)
                    Image(systemName: icon)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(isSelected ? Color.accentColor.opacity(0.11) : Color(nsColor: .controlBackgroundColor).opacity(0.55))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(isSelected ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.08), lineWidth: isSelected ? 1.2 : 0.8)
            )
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Tab 1: Preferences

    private var preferencesTab: some View {
        Form {
            Section("关闭工作区的默认方式") {
                Picker("默认动作", selection: $store.settings.defaultCloseMode) {
                    ForEach(WorkspaceCloseMode.allCases) { mode in
                        Label(mode.title, systemImage: mode.symbolName).tag(mode)
                    }
                }
                .pickerStyle(.radioGroup)

                Text(store.settings.defaultCloseMode.description)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            Section("「直接退出软件」时的多窗口冲突策略") {
                Toggle("存在不在本工作区内的窗口时弹窗提醒", isOn: $store.settings.promptOnQuitConflict)

                Picker("未单独配置软件时的默认做法", selection: $store.settings.defaultQuitConflictPolicy) {
                    Text("只关闭本工作区对应窗口（不退出软件）").tag(QuitConflictAction.closeWorkspaceWindowsOnly)
                    Text("无视其它窗口，直接退出整个软件").tag(QuitConflictAction.forceQuitApp)
                }

                Text(store.settings.promptOnQuitConflict
                     ? "开启提醒时，遇到工作区外仍有窗口的软件会弹窗让你逐个决定（已记住专属策略的软件不再重复弹窗）。"
                     : "已关闭弹窗提醒，遇到工作区外仍有窗口的软件将直接按下方专属策略或上方全局默认做法静默执行。")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)

                // Per-app remembered policies manager
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("按软件记住的默认做法 (\(store.settings.perAppQuitConflictPolicies.count))")
                            .font(.system(size: 12, weight: .semibold))
                        Spacer()
                        Menu {
                            let candidates = candidateAppsForPolicyMenu()
                            if !candidates.isEmpty {
                                ForEach(candidates, id: \.bundleID) { app in
                                    Menu(app.name) {
                                        Button("多窗口时：只关对应窗口") {
                                            store.settings.setRememberedQuitConflictPolicy(.closeWorkspaceWindowsOnly, for: app.bundleID)
                                        }
                                        Button("多窗口时：无视其它直接退出") {
                                            store.settings.setRememberedQuitConflictPolicy(.forceQuitApp, for: app.bundleID)
                                        }
                                    }
                                }
                                Divider()
                            }
                            Button("从应用程序文件夹选择其它软件…") {
                                pickAppForQuitPolicy()
                            }
                        } label: {
                            Label("添加软件规则", systemImage: "plus")
                                .font(.system(size: 11.5))
                        }
                        .menuStyle(.borderedButton)
                        .controlSize(.small)

                        if !store.settings.perAppQuitConflictPolicies.isEmpty {
                            Button("清空") {
                                store.settings.perAppQuitConflictPolicies.removeAll()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }

                    if store.settings.perAppQuitConflictPolicies.isEmpty {
                        Text("暂无单独配置的软件。你可以在冲突弹窗中勾选「记住我当前针对以上软件的选择」，或点右上角手动添加。")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .padding(.vertical, 4)
                    } else {
                        let sortedKeys = store.settings.perAppQuitConflictPolicies.keys.sorted {
                            displayName(for: $0).localizedStandardCompare(displayName(for: $1)) == .orderedAscending
                        }
                        VStack(spacing: 0) {
                            ForEach(Array(sortedKeys.enumerated()), id: \.element) { idx, bid in
                                HStack(spacing: 8) {
                                    AppIconView(bundleID: bid, fallbackSymbol: "app.fill", size: 18)
                                    Text(displayName(for: bid))
                                        .font(.system(size: 12, weight: .medium))
                                        .lineLimit(1)
                                    Spacer()
                                    Picker("", selection: Binding(
                                        get: { store.settings.perAppQuitConflictPolicies[bid] ?? .closeWorkspaceWindowsOnly },
                                        set: { store.settings.setRememberedQuitConflictPolicy($0, for: bid) }
                                    )) {
                                        Text("只关对应窗口").tag(QuitConflictAction.closeWorkspaceWindowsOnly)
                                        Text("直接退出软件").tag(QuitConflictAction.forceQuitApp)
                                    }
                                    .pickerStyle(.segmented)
                                    .labelsHidden()
                                    .frame(width: 190)

                                    Button {
                                        store.settings.setRememberedQuitConflictPolicy(nil, for: bid)
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                    .help("移除此软件的记住策略")
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)

                                if idx < sortedKeys.count - 1 {
                                    Divider().opacity(0.5)
                                }
                            }
                        }
                        .background(Color.primary.opacity(0.03))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(Color.primary.opacity(0.08), lineWidth: 0.7)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
                .padding(.top, 4)
            }

            Section("窗口布局") {
                Toggle("恢复时还原窗口的位置与大小（支持多窗口排版与拔插外接屏防越界）", isOn: $store.settings.restoreWindowLayout)
                Text("浏览器（含多窗口分组）、访达与终端通过原生脚本立即归位；VS Code、QSpace Pro 及文档类应用在授予「辅助功能」权限后自动异步归位。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            Section("浏览器与通用应用") {
                Toggle("捕获浏览器时自动忽略空白页与内置页面（chrome://、about:blank 等）", isOn: $store.settings.ignoreInternalBrowserPages)
                Toggle("一键打开工作区网页时，在独立新窗口中成组打开", isOn: $store.settings.openBrowserTabsInNewWindow)
                Toggle("「关闭窗口」模式下，对无单独文档的通用应用直接退出", isOn: $store.settings.quitAppOnlyItemsOnClose)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    private func candidateAppsForPolicyMenu() -> [(bundleID: String, name: String)] {
        var map: [String: (bundleID: String, name: String)] = [:]
        for app in runningApps where app.bundleID != FinderAdapter.finderBundleID && app.bundleID != "com.desksnap.app" {
            let key = app.bundleID.lowercased()
            if store.settings.perAppQuitConflictPolicies[key] == nil {
                map[key] = (app.bundleID, app.name)
            }
        }
        for ws in store.workspaces {
            for item in ws.items where !item.appBundleID.isEmpty && item.appBundleID != FinderAdapter.finderBundleID {
                let key = item.appBundleID.lowercased()
                if store.settings.perAppQuitConflictPolicies[key] == nil && map[key] == nil {
                    map[key] = (item.appBundleID, item.appName)
                }
            }
        }
        return map.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func pickAppForQuitPolicy() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.applicationBundle]
        if panel.runModal() == .OK,
           let url = panel.url,
           let bid = Bundle(url: url)?.bundleIdentifier,
           bid != FinderAdapter.finderBundleID {
            store.settings.setRememberedQuitConflictPolicy(store.settings.defaultQuitConflictPolicy, for: bid)
        }
    }

    // MARK: - Tab 2: Permissions

    private var permissionsTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            permissionCard(
                title: "辅助功能 (Accessibility)",
                description: "用于读取 PDF Expert、Typora、PyCharm、WPS 等应用当前打开的具体文件路径、还原 VS Code / QSpace Pro / 文档窗口的位置与大小，以及按窗口精准关闭它们。",
                granted: appState.accessibilityGranted,
                primaryTitle: appState.accessibilityGranted ? "已授权" : "请求权限 / 前往设置",
                action: {
                    appState.requestAccessibilityPermission()
                    AccessibilityHelper.openAccessibilitySettings()
                }
            )

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: "gearshape.2.fill")
                        .foregroundStyle(.blue)
                    Text("自动化 (Automation / AppleEvents)")
                        .font(.system(size: 13.5, weight: .semibold))
                    Spacer()
                    Button("打开系统设置") {
                        AccessibilityHelper.openAutomationSettings()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                Text("首次捕获或关闭 Chrome、Safari、访达、QSpace Pro、iTerm2、Microsoft Office 时，macOS 会弹出确认框请求授权，点击「允许」即可。如曾误点拒绝，可在上方设置中重新勾选。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .padding(14)
            .background(.ultraThinMaterial)
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 0.8)
            )
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: wpsCloudDataGranted ? "checkmark.shield.fill" : "externaldrive.badge.icloud")
                        .foregroundStyle(wpsCloudDataGranted ? .green : .blue)
                    Text("应用数据 / 完全磁盘访问（可选，用于 WPS 云文档恢复）")
                        .font(.system(size: 13.5, weight: .semibold))
                    Spacer()
                    if wpsCloudDataGranted {
                        Text("已就绪")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.green)
                    } else {
                        Button("请求授权") {
                            wpsCloudDataGranted = DocumentPathResolver.hasWPSContainerReadAccess()
                            if !wpsCloudDataGranted {
                                AccessibilityHelper.openFullDiskAccessSettings()
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button("打开系统设置") {
                            AccessibilityHelper.openFullDiskAccessSettings()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                Text("用于读取 WPS 云文档清单与原生文件 ID（ksoqing://），一键恢复只读或未缓存到本地的 WPS 云文档。点击「请求授权」会在系统弹窗中申请读取 WPS 数据，或在「完全磁盘访问权限」中勾选 DeskSnap。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .padding(14)
            .background(.ultraThinMaterial)
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 0.8)
            )
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))

            HStack {
                Spacer()
                Button {
                    appState.refreshPermissions()
                    wpsCloudDataGranted = DocumentPathResolver.hasWPSContainerReadAccess()
                } label: {
                    Label("刷新权限状态", systemImage: "arrow.clockwise")
                        .font(.system(size: 12))
                }
                .buttonStyle(.bordered)
            }

            Spacer()
        }
        .padding(4)
    }

    private func permissionCard(
        title: String,
        description: String,
        granted: Bool,
        primaryTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: granted ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                    .foregroundStyle(granted ? .green : .orange)
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                Spacer()
                Button(primaryTitle, action: action)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(granted)
            }
            Text(description)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .background(.ultraThinMaterial)
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 0.8)
        )
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    // MARK: - Tab 3: Ignored Apps

    private var ignoredAppsTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("以下常驻应用（如微信、QQ、代理工具等）在捕获桌面时会自动跳过，避免切换工作区时被误关。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("恢复默认") {
                    store.settings.ignoredBundleIDs = AppSettings.defaultIgnoredBundleIDs
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("已忽略 (\(store.settings.ignoredBundleIDs.count))")
                        .font(.system(size: 12, weight: .semibold))
                    List {
                        ForEach(store.settings.ignoredBundleIDs, id: \.self) { bid in
                            HStack(spacing: 8) {
                                AppIconView(bundleID: bid, fallbackSymbol: "app.fill", size: 18)
                                Text(displayName(for: bid))
                                    .font(.system(size: 12))
                                    .lineLimit(1)
                                Spacer()
                                Button {
                                    store.settings.ignoredBundleIDs.removeAll { $0 == bid }
                                } label: {
                                    Image(systemName: "minus.circle.fill")
                                        .foregroundStyle(.red.opacity(0.8))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .listStyle(.bordered)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("当前运行中的应用（点击加入忽略）")
                        .font(.system(size: 12, weight: .semibold))
                    List {
                        let available = runningApps.filter { !store.settings.isIgnored(bundleID: $0.bundleID) }
                        ForEach(available, id: \.bundleID) { app in
                            HStack(spacing: 8) {
                                AppIconView(bundleID: app.bundleID, fallbackSymbol: "app.fill", size: 18)
                                Text(app.name)
                                    .font(.system(size: 12))
                                    .lineLimit(1)
                                Spacer()
                                Button {
                                    store.settings.ignoredBundleIDs.append(app.bundleID)
                                } label: {
                                    Image(systemName: "plus.circle.fill")
                                        .foregroundStyle(Color.accentColor)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .listStyle(.bordered)
                }
            }
        }
        .padding(4)
    }

    private func displayName(for bundleID: String) -> String {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return url.deletingPathExtension().lastPathComponent
        }
        return bundleID
    }
}
