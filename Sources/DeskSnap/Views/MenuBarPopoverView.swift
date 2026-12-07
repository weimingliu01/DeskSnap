import AppKit
import DeskSnapCore
import SwiftUI

struct MenuBarPopoverView: View {
    var onClosePopover: (() -> Void)? = nil

    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var store: WorkspaceStore

    var body: some View {
        ZStack {
            VisualEffectBackground(material: .popover, blendingMode: .behindWindow)

            VStack(alignment: .leading, spacing: 0) {
                // Header
                HStack(spacing: 8) {
                    Label("DeskSnap", systemImage: "square.stack.3d.up.fill")
                        .font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Button {
                        showMainWindow()
                    } label: {
                        Text("主窗口")
                            .font(.system(size: 11.5, weight: .medium))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(Color.primary.opacity(0.07))
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    Button {
                        showMainWindow()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                            appState.isSettingsPresented = true
                        }
                    } label: {
                        Image(systemName: "gearshape")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .padding(4.5)
                            .background(Color.primary.opacity(0.06))
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help("设置菜单栏/程序坞显隐与偏好")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

                Divider().opacity(0.55)

                // Quick Capture CTA
                Button {
                    showMainWindow()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                        appState.presentCapture(targetWorkspaceID: nil)
                    }
                } label: {
                    HStack(spacing: 9) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                .fill(Color.accentColor.opacity(0.18))
                                .frame(width: 28, height: 28)
                            Image(systemName: "camera.viewfinder")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(Color.accentColor)
                        }
                        VStack(alignment: .leading, spacing: 1.5) {
                            Text("捕获当前桌面快照…")
                                .font(.system(size: 12.5, weight: .semibold))
                            Text("保存打开的网页、文件夹、代码与文档并一键关闭")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial)
                    .overlay(
                        RoundedRectangle(cornerRadius: 9.5, style: .continuous)
                            .stroke(Color.accentColor.opacity(0.24), lineWidth: 0.8)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 9.5, style: .continuous))
                }
                .buttonStyle(.plain)
                .padding(10)

                Divider().opacity(0.55)

                // Workspaces list
                if store.workspaces.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "tray")
                            .font(.title2)
                            .foregroundStyle(.tertiary)
                        Text("还没有工作区快照")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(store.workspaces) { ws in
                                MenuBarWorkspaceRow(
                                    workspace: ws,
                                    isActive: store.activeWorkspaceID == ws.id,
                                    hasOtherActive: store.activeWorkspaceID != nil && store.activeWorkspaceID != ws.id,
                                    defaultCloseMode: store.settings.defaultCloseMode,
                                    onOpen: { appState.openWorkspace(ws) },
                                    onClose: { mode in appState.closeWorkspace(ws, mode: mode) },
                                    onSwitch: { appState.switchToWorkspace(ws) },
                                    onSelect: {
                                        appState.selectedWorkspaceID = ws.id
                                        showMainWindow()
                                    }
                                )
                            }
                        }
                        .padding(8)
                    }
                    .frame(maxHeight: 300)
                }

                if appState.isBusy {
                    Divider().opacity(0.55)
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text(appState.busyMessage)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                } else if let report = appState.lastReport {
                    Divider().opacity(0.55)
                    HStack(spacing: 6) {
                        Image(systemName: report.failedCount > 0 ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(report.failedCount > 0 ? .orange : .green)
                            .font(.system(size: 11))
                        Text(report.summaryBanner)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                }

                Divider().opacity(0.55)

                HStack {
                    if !appState.accessibilityGranted {
                        Button {
                            appState.requestAccessibilityPermission()
                        } label: {
                            Label("需辅助功能权限", systemImage: "exclamationmark.shield.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.orange)
                        }
                        .buttonStyle(.plain)
                    } else {
                        Text("\(store.workspaces.count) 个工作区")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("退出") {
                        NSApp.terminate(nil)
                    }
                    .font(.system(size: 11))
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8.5)
            }
        }
        .frame(width: 348)
        .onDisappear {
            // If main window isn't visible, purge icon cache right after closing popover to keep idle RAM tiny
            if appState.mainWindow?.isVisible != true {
                AppIconCache.shared.purge()
            }
        }
    }

    private func showMainWindow() {
        onClosePopover?()
        appState.showMainWindow()
    }
}

private struct MenuBarWorkspaceRow: View {
    let workspace: Workspace
    let isActive: Bool
    let hasOtherActive: Bool
    let defaultCloseMode: WorkspaceCloseMode
    let onOpen: () -> Void
    let onClose: (WorkspaceCloseMode) -> Void
    let onSwitch: () -> Void
    let onSelect: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 9) {
            ZStack {
                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                    .fill(workspace.accentColor.swiftUIColor.opacity(0.17))
                    .frame(width: 28, height: 28)
                Image(systemName: workspace.icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(workspace.accentColor.swiftUIColor)
            }

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 5) {
                    Text(workspace.name)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                    if isActive {
                        Circle()
                            .fill(.green)
                            .frame(width: 6, height: 6)
                    }
                }
                Text(workspace.summaryText)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
            .onTapGesture { onSelect() }

            Spacer(minLength: 4)

            HStack(spacing: 4) {
                if hasOtherActive {
                    Button(action: onSwitch) {
                        Image(systemName: "arrow.left.arrow.right")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .help("关闭当前工作区并切换到「\(workspace.name)」")
                }

                Button(action: onOpen) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 10))
                }
                .buttonStyle(.borderedProminent)
                .tint(workspace.accentColor.swiftUIColor)
                .controlSize(.mini)
                .help("一键打开")

                Menu {
                    Button {
                        onClose(.hideWindows)
                    } label: {
                        Label("隐藏窗口", systemImage: WorkspaceCloseMode.hideWindows.symbolName)
                    }
                    Button {
                        onClose(.closeWindows)
                    } label: {
                        Label("关闭窗口但不退出", systemImage: WorkspaceCloseMode.closeWindows.symbolName)
                    }
                    Button(role: .destructive) {
                        onClose(.quitApps)
                    } label: {
                        Label("直接退出软件", systemImage: WorkspaceCloseMode.quitApps.symbolName)
                    }
                } label: {
                    Image(systemName: defaultCloseMode == .hideWindows ? "eye.slash" : (defaultCloseMode == .quitApps ? "power" : "xmark"))
                        .font(.system(size: 9.5, weight: .bold))
                } primaryAction: {
                    onClose(defaultCloseMode)
                }
                .menuStyle(.borderedButton)
                .controlSize(.mini)
                .help("点击执行「\(defaultCloseMode.title)」，下拉可选其它关闭方式")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6.5)
        .background(
            RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                .fill(isHovered ? Color.primary.opacity(0.065) : Color.clear)
        )
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
    }
}
