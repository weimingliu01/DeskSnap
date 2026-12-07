import AppKit
import DeskSnapCore
import SwiftUI

struct MainWindowView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var store: WorkspaceStore
    @Environment(\.openWindow) private var openWindow

    @State private var searchText = ""
    @State private var workspacePendingDelete: Workspace?
    @State private var workspacePendingEdit: Workspace?
    @State private var renamingWorkspaceID: UUID?
    @State private var showReportDetails = false
    @State private var isCaptureHovered = false

    private var filteredWorkspaces: [Workspace] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return store.workspaces }
        return store.workspaces.filter { ws in
            ws.name.localizedCaseInsensitiveContains(q)
                || ws.notes.localizedCaseInsensitiveContains(q)
                || ws.items.contains { $0.title.localizedCaseInsensitiveContains(q) || $0.appName.localizedCaseInsensitiveContains(q) }
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 268)

            // Hairline native vibrancy divider
            Rectangle()
                .fill(Color.primary.opacity(0.09))
                .frame(width: 1)
                .ignoresSafeArea()

            // Frosted glass detail area
            ZStack(alignment: .bottom) {
                ZStack {
                    VisualEffectBackground(material: .underWindowBackground, blendingMode: .behindWindow)
                        .ignoresSafeArea()
                    Color(nsColor: .windowBackgroundColor).opacity(0.42)
                        .ignoresSafeArea()
                }

                if let workspace = appState.selectedWorkspace {
                    WorkspaceDetailView(workspace: workspace)
                } else {
                    WelcomeEmptyView()
                }

                if appState.isBusy {
                    busyBanner
                        .padding(18)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                } else if let report = appState.lastReport {
                    reportBanner(report)
                        .padding(18)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.32, dampingFraction: 0.86), value: appState.isBusy)
            .animation(.spring(response: 0.32, dampingFraction: 0.86), value: appState.lastReport?.summaryBanner)
        }
        .background(
            WindowStyler(
                onRegister: { window in
                    appState.mainWindow = window
                    appState.openMainWindowAction = { openWindow(id: "main") }
                },
                onWillClose: {
                    appState.handleMainWindowClosed()
                }
            )
        )
        .onAppear {
            appState.openMainWindowAction = { openWindow(id: "main") }
            appState.markLaunchedIfNeeded()
        }
        .sheet(isPresented: $appState.isCaptureSheetPresented) {
            CaptureSheetView(initialTargetWorkspaceID: appState.captureTargetWorkspaceID)
                .environmentObject(appState)
                .environmentObject(store)
        }
        .sheet(isPresented: $appState.isSettingsPresented) {
            SettingsView()
                .environmentObject(appState)
                .environmentObject(store)
                .frame(width: 640, height: 540)
        }
        .sheet(item: $appState.pendingQuitConfirmation) { confirmation in
            QuitConflictSheetView(confirmation: confirmation)
                .environmentObject(appState)
                .environmentObject(store)
        }
        .sheet(item: $workspacePendingEdit) { ws in
            EditWorkspaceSheetView(workspace: ws)
                .environmentObject(store)
        }
        .alert(
            "删除工作区？",
            isPresented: Binding(
                get: { workspacePendingDelete != nil },
                set: { if !$0 { workspacePendingDelete = nil } }
            ),
            presenting: workspacePendingDelete
        ) { ws in
            Button("删除", role: .destructive) {
                let deletingSelected = (appState.selectedWorkspaceID == ws.id)
                store.deleteWorkspace(ws.id)
                if deletingSelected {
                    appState.selectedWorkspaceID = store.workspaces.first?.id
                }
                workspacePendingDelete = nil
            }
            Button("取消", role: .cancel) {
                workspacePendingDelete = nil
            }
        } message: { ws in
            Text("仅会删除 DeskSnap 中的工作区快照「\(ws.name)」，不会删除任何本地文件或关闭当前窗口。")
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            appState.refreshPermissions()
        }
    }

    private var sidebar: some View {
        ZStack {
            VisualEffectBackground(material: .sidebar, blendingMode: .behindWindow)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                // Top brand header cleared below macOS traffic-light buttons
                HStack(spacing: 7) {
                    Image(systemName: "square.stack.3d.up.fill")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                    Text("DeskSnap")
                        .font(.system(size: 13.5, weight: .semibold))
                    Spacer()
                    if store.settings.enableGlobalHotkey {
                        Text(store.settings.globalHotkey.displayString)
                            .font(.system(size: 10, weight: .medium, design: .rounded))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.primary.opacity(0.06))
                            .clipShape(Capsule())
                            .help("全局快捷键 \(store.settings.globalHotkey.displayString) 可随时唤出主窗口（可在设置中修改）")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 38)
                .padding(.bottom, 12)

                // Primary Capture CTA
                VStack(spacing: 9) {
                    Button {
                        appState.presentCapture(targetWorkspaceID: nil)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "camera.viewfinder")
                                .font(.system(size: 13.5, weight: .semibold))
                            Text("捕获当前桌面")
                                .font(.system(size: 13, weight: .semibold))
                            Spacer()
                            Text("⌘⇧S")
                                .font(.system(size: 10.5, weight: .medium, design: .rounded))
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 2)
                                .background(.white.opacity(0.22))
                                .clipShape(RoundedRectangle(cornerRadius: 4.5, style: .continuous))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9.5)
                        .background(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.14, green: 0.52, blue: 0.98),
                                    Color(red: 0.30, green: 0.37, blue: 0.94)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 9.5, style: .continuous)
                                .stroke(.white.opacity(0.25), lineWidth: 0.8)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 9.5, style: .continuous))
                        .shadow(color: Color.accentColor.opacity(isCaptureHovered ? 0.36 : 0.22), radius: isCaptureHovered ? 8 : 5, y: 2)
                        .scaleEffect(isCaptureHovered ? 1.01 : 1.0)
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering in
                        withAnimation(.easeOut(duration: 0.14)) {
                            isCaptureHovered = hovering
                        }
                    }

                    // Translucent search bar
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        TextField("搜索工作区或条目…", text: $searchText)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5))
                        if !searchText.isEmpty {
                            Button {
                                searchText = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.tertiary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6.5)
                    .background(Color.primary.opacity(0.055))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(Color.primary.opacity(0.07), lineWidth: 0.8)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 10)

                // Section Header
                HStack {
                    Text("工作区快照")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(store.workspaces.count)")
                        .font(.system(size: 10.5, weight: .medium, design: .rounded))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color.primary.opacity(0.05))
                        .clipShape(Capsule())
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 6)

                // Custom frosted workspace list
                ScrollView {
                    LazyVStack(spacing: 3) {
                        if filteredWorkspaces.isEmpty {
                            Text(store.workspaces.isEmpty ? "暂无快照，点击上方捕获" : "没有匹配的工作区")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 14)
                        } else {
                            ForEach(filteredWorkspaces) { ws in
                                SidebarWorkspaceRow(
                                    workspace: ws,
                                    isSelected: appState.selectedWorkspaceID == ws.id,
                                    isActive: store.activeWorkspaceID == ws.id,
                                    isRenaming: renamingWorkspaceID == ws.id,
                                    onSelect: {
                                        if renamingWorkspaceID != nil && renamingWorkspaceID != ws.id {
                                            renamingWorkspaceID = nil
                                        }
                                        appState.selectedWorkspaceID = ws.id
                                    },
                                    onStartRename: {
                                        appState.selectedWorkspaceID = ws.id
                                        renamingWorkspaceID = ws.id
                                    },
                                    onCommitRename: { newName in
                                        store.renameWorkspace(ws.id, to: newName)
                                        if renamingWorkspaceID == ws.id {
                                            renamingWorkspaceID = nil
                                        }
                                    },
                                    onCancelRename: {
                                        if renamingWorkspaceID == ws.id {
                                            renamingWorkspaceID = nil
                                        }
                                    },
                                    onQuickOpen: { appState.openWorkspace(ws) },
                                    onQuickClose: { appState.closeWorkspace(ws) }
                                )
                                .contextMenu {
                                    Button {
                                        appState.openWorkspace(ws)
                                    } label: {
                                        Label("一键打开", systemImage: "play.fill")
                                    }
                                    Menu {
                                        Button {
                                            appState.closeWorkspace(ws, mode: .hideWindows)
                                        } label: {
                                            Label("单纯隐藏窗口", systemImage: WorkspaceCloseMode.hideWindows.symbolName)
                                        }
                                        Button {
                                            appState.closeWorkspace(ws, mode: .closeWindows)
                                        } label: {
                                            Label("关闭窗口但不退出软件", systemImage: WorkspaceCloseMode.closeWindows.symbolName)
                                        }
                                        Button(role: .destructive) {
                                            appState.closeWorkspace(ws, mode: .quitApps)
                                        } label: {
                                            Label("直接退出相关软件", systemImage: WorkspaceCloseMode.quitApps.symbolName)
                                        }
                                    } label: {
                                        Label("关闭工作区", systemImage: store.settings.defaultCloseMode.symbolName)
                                    }
                                    if store.activeWorkspaceID != nil && store.activeWorkspaceID != ws.id {
                                        Button {
                                            appState.switchToWorkspace(ws)
                                        } label: {
                                            Label("关闭当前并切换至此", systemImage: "arrow.left.arrow.right")
                                        }
                                    }
                                    Divider()
                                    Button {
                                        appState.selectedWorkspaceID = ws.id
                                        renamingWorkspaceID = ws.id
                                    } label: {
                                        Label("重命名", systemImage: "pencil")
                                    }
                                    Button {
                                        workspacePendingEdit = ws
                                    } label: {
                                        Label("编辑图标与备注…", systemImage: "slider.horizontal.3")
                                    }
                                    Button {
                                        appState.presentCapture(targetWorkspaceID: ws.id)
                                    } label: {
                                        Label("捕获当前桌面更新此工作区…", systemImage: "camera.viewfinder")
                                    }
                                    Divider()
                                    Button(role: .destructive) {
                                        workspacePendingDelete = ws
                                    } label: {
                                        Label("删除工作区", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 12)
                }

                Divider().opacity(0.6)

                // Sidebar footer
                HStack(spacing: 8) {
                    Button {
                        appState.createEmptyWorkspace()
                    } label: {
                        Label("新建", systemImage: "plus")
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.primary.opacity(0.05))
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help("新建空白工作区 (⌘N)")

                    Spacer()

                    if !appState.accessibilityGranted {
                        Button {
                            appState.isSettingsPresented = true
                        } label: {
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(.orange)
                                    .frame(width: 6.5, height: 6.5)
                                Text("权限")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.orange)
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3.5)
                            .background(Color.orange.opacity(0.13))
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("点击配置辅助功能与自动化权限")
                    }

                    Button {
                        appState.isSettingsPresented = true
                    } label: {
                        Image(systemName: "gearshape.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .padding(5)
                            .background(Color.primary.opacity(0.05))
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help("外观隐藏方式、权限与偏好设置")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
        }
    }

    private var busyBanner: some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
            Text(appState.busyMessage)
                .font(.system(size: 12.5, weight: .medium))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(
            VisualEffectBackground(material: .hudWindow, blendingMode: .withinWindow)
                .clipShape(Capsule())
        )
        .overlay(
            Capsule()
                .stroke(Color.primary.opacity(0.12), lineWidth: 0.8)
        )
        .shadow(color: .black.opacity(0.18), radius: 14, y: 5)
    }

    private func reportBanner(_ report: ActionReport) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: report.failedCount > 0 || !report.warnings.isEmpty ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(report.failedCount > 0 || !report.warnings.isEmpty ? .orange : .green)
                Text(report.summaryBanner)
                    .font(.system(size: 12.5, weight: .medium))

                if !report.details.isEmpty || !report.warnings.isEmpty {
                    Button(showReportDetails ? "收起" : "详情") {
                        withAnimation(.easeOut(duration: 0.16)) {
                            showReportDetails.toggle()
                        }
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .buttonStyle(.borderless)
                }

                Spacer(minLength: 8)

                Button {
                    appState.lastReport = nil
                    showReportDetails = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                        .padding(4)
                }
                .buttonStyle(.plain)
            }

            if showReportDetails {
                Divider().opacity(0.6)
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(report.details, id: \.self) { line in
                        Text("• \(line)")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    ForEach(report.warnings, id: \.self) { warn in
                        Text("⚠ \(warn)")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.orange)
                    }
                }
            }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 10.5)
        .frame(maxWidth: 590)
        .background(
            VisualEffectBackground(material: .hudWindow, blendingMode: .withinWindow)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.primary.opacity(0.12), lineWidth: 0.8)
        )
        .shadow(color: .black.opacity(0.18), radius: 16, y: 6)
    }
}

private struct SidebarWorkspaceRow: View {
    let workspace: Workspace
    let isSelected: Bool
    let isActive: Bool
    let isRenaming: Bool
    let onSelect: () -> Void
    let onStartRename: () -> Void
    let onCommitRename: (String) -> Void
    let onCancelRename: () -> Void
    let onQuickOpen: () -> Void
    let onQuickClose: () -> Void

    @State private var isHovered = false
    @State private var draftName = ""
    @State private var hasFocusedOnce = false
    @FocusState private var isNameFieldFocused: Bool

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        workspace.accentColor.swiftUIColor.opacity(isSelected ? 0.24 : 0.14)
                    )
                    .frame(width: 30, height: 30)
                Image(systemName: workspace.icon)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(workspace.accentColor.swiftUIColor)
            }

            VStack(alignment: .leading, spacing: 2) {
                if isRenaming {
                    TextField("工作区名称", text: $draftName)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(Color(nsColor: .textBackgroundColor).opacity(0.9))
                        .overlay(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .stroke(workspace.accentColor.swiftUIColor.opacity(0.75), lineWidth: 1.2)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .focused($isNameFieldFocused)
                        .onSubmit {
                            onCommitRename(draftName)
                        }
                        .onExitCommand {
                            onCancelRename()
                        }
                        .onChange(of: isNameFieldFocused) { _, focused in
                            if focused {
                                hasFocusedOnce = true
                            } else if hasFocusedOnce && isRenaming {
                                onCommitRename(draftName)
                            }
                        }
                } else {
                    HStack(spacing: 5) {
                        Text(workspace.name)
                            .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if isActive {
                            Circle()
                                .fill(.green)
                                .frame(width: 6.5, height: 6.5)
                                .help("当前进行中的工作区")
                        }
                    }
                }
                Text(workspace.summaryText)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            if !isRenaming {
                Spacer(minLength: 4)
            }

            if isHovered && !isRenaming {
                HStack(spacing: 3) {
                    Button(action: onStartRename) {
                        Image(systemName: "pencil")
                            .font(.system(size: 9.5, weight: .semibold))
                            .frame(width: 21, height: 21)
                            .background(Color.primary.opacity(0.08))
                            .foregroundStyle(.secondary)
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("重命名工作区（也可双击名称）")

                    Button(action: onQuickOpen) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 9.5))
                            .frame(width: 21, height: 21)
                            .background(workspace.accentColor.swiftUIColor.opacity(0.18))
                            .foregroundStyle(workspace.accentColor.swiftUIColor)
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("一键打开")

                    Button(action: onQuickClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .frame(width: 21, height: 21)
                            .background(Color.primary.opacity(0.08))
                            .foregroundStyle(.secondary)
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("一键关闭")
                }
                .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(
                    isSelected
                        ? workspace.accentColor.swiftUIColor.opacity(0.14)
                        : (isHovered ? Color.primary.opacity(0.055) : Color.clear)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(
                    isSelected ? workspace.accentColor.swiftUIColor.opacity(0.28) : Color.clear,
                    lineWidth: 0.8
                )
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            if !isRenaming {
                onStartRename()
            }
        }
        .onTapGesture(count: 1) {
            if !isRenaming {
                onSelect()
            }
        }
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) {
                isHovered = hovering
            }
        }
        .onChange(of: isRenaming) { _, renaming in
            if renaming {
                draftName = workspace.name
                hasFocusedOnce = false
                DispatchQueue.main.async {
                    isNameFieldFocused = true
                }
            } else {
                isNameFieldFocused = false
                hasFocusedOnce = false
            }
        }
    }
}

private struct WelcomeEmptyView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        VStack(spacing: 24) {
            ZStack {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.14, green: 0.52, blue: 0.98).opacity(0.22),
                                Color(red: 0.36, green: 0.34, blue: 0.88).opacity(0.14)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .stroke(Color.white.opacity(0.22), lineWidth: 1)
                    )
                    .frame(width: 78, height: 78)
                    .shadow(color: Color.accentColor.opacity(0.16), radius: 16, y: 6)

                Image(systemName: "square.stack.3d.up.fill")
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(
                        LinearGradient(
                            colors: [Color(red: 0.14, green: 0.52, blue: 0.98), Color(red: 0.38, green: 0.34, blue: 0.92)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            }

            VStack(spacing: 7) {
                Text("欢迎使用 DeskSnap")
                    .font(.system(size: 23, weight: .bold))
                Text("像虚拟机快照一样管理你的桌面工作现场：一键捕获网页、文件夹、代码和文档（含窗口排版），一键收起关闭，下次一键恢复继续工作。")
                    .font(.system(size: 13.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 470)
            }

            HStack(spacing: 12) {
                Button {
                    appState.presentCapture(targetWorkspaceID: nil)
                } label: {
                    Label("捕获当前桌面创建快照", systemImage: "camera.viewfinder")
                        .font(.system(size: 13.5, weight: .semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Button {
                    appState.createEmptyWorkspace()
                } label: {
                    Label("新建空白工作区", systemImage: "plus")
                        .font(.system(size: 13.5, weight: .medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }

            VStack(spacing: 8) {
                Text("开箱即用的跨应用适配")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.tertiary)

                HStack(spacing: 8) {
                    capabilityChip("Chrome / Safari / Edge / Arc", icon: "globe")
                    capabilityChip("访达 / QSpace Pro", icon: "folder.fill")
                    capabilityChip("VS Code / Insiders / Cursor / PyCharm", icon: "chevron.left.forwardslash.chevron.right")
                }
                HStack(spacing: 8) {
                    capabilityChip("PDF Expert / 预览 / Word / Typora", icon: "doc.text.fill")
                    capabilityChip("iTerm2 / 终端", icon: "terminal.fill")
                    capabilityChip("窗口位置大小自动还原", icon: "macwindow.on.rectangle")
                }
            }
            .padding(.top, 6)

            if !appState.accessibilityGranted {
                HStack(spacing: 10) {
                    Image(systemName: "hand.raised.fill")
                        .foregroundStyle(.orange)
                    Text("授予「辅助功能」权限后，可识别 PDF Expert / Typora / PyCharm 的具体文档并精准还原和关闭单个窗口。")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Button("前往授权") {
                        appState.requestAccessibilityPermission()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .stroke(Color.orange.opacity(0.28), lineWidth: 0.8)
                )
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                .frame(maxWidth: 560)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func capabilityChip(_ label: String, icon: String) -> some View {
        Label(label, systemImage: icon)
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5.5)
            .background(.ultraThinMaterial)
            .overlay(
                Capsule()
                    .stroke(Color.primary.opacity(0.08), lineWidth: 0.7)
            )
            .clipShape(Capsule())
    }
}
