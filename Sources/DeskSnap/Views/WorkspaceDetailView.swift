import AppKit
import DeskSnapCore
import SwiftUI
import UniformTypeIdentifiers

struct WorkspaceDetailView: View {
    let workspace: Workspace

    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var store: WorkspaceStore

    @State private var isAddItemPresented = false
    @State private var isEditWorkspacePresented = false
    @State private var isRenamingTitle = false
    @State private var draftTitle = ""
    @State private var hasTitleFocusedOnce = false
    @FocusState private var isTitleFieldFocused: Bool
    @State private var isDropTargeted = false
    @State private var filterKind: ItemKind? = nil

    private var isActive: Bool {
        store.activeWorkspaceID == workspace.id
    }

    private var hasOtherActive: Bool {
        store.activeWorkspaceID != nil && store.activeWorkspaceID != workspace.id
    }

    private var groupedSections: [(kind: ItemKind, items: [WorkspaceItem])] {
        let base = filterKind == nil ? workspace.items : workspace.items.filter { $0.kind == filterKind }
        let grouped = Dictionary(grouping: base, by: \.kind)
        return grouped.keys
            .sorted { $0.sortOrder < $1.sortOrder }
            .map { (kind: $0, items: grouped[$0] ?? []) }
    }

    private var presentKinds: [ItemKind] {
        Array(Set(workspace.items.map(\.kind))).sorted { $0.sortOrder < $1.sortOrder }
    }

    var body: some View {
        VStack(spacing: 0) {
            headerSection
            Rectangle()
                .fill(Color.primary.opacity(0.07))
                .frame(height: 1)
            contentSection
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(style: StrokeStyle(lineWidth: 2.2, dash: [8, 5]))
                    .foregroundStyle(workspace.accentColor.swiftUIColor)
                    .background(workspace.accentColor.swiftUIColor.opacity(0.07))
                    .overlay {
                        VStack(spacing: 8) {
                            Image(systemName: "plus.circle.fill")
                                .font(.system(size: 32))
                                .foregroundStyle(workspace.accentColor.swiftUIColor)
                            Text("松开以将文件、文件夹或链接添加到「\(workspace.name)」")
                                .font(.system(size: 14, weight: .semibold))
                        }
                        .padding(22)
                        .background(.regularMaterial)
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(Color.primary.opacity(0.1), lineWidth: 0.8)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .padding(14)
            }
        }
        .onDrop(of: [.fileURL, .url], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers: providers)
        }
        .sheet(isPresented: $isAddItemPresented) {
            AddItemSheetView(workspaceID: workspace.id)
                .environmentObject(store)
        }
        .sheet(isPresented: $isEditWorkspacePresented) {
            EditWorkspaceSheetView(workspace: workspace)
                .environmentObject(store)
        }
        .onChange(of: workspace.id) { _, _ in
            isRenamingTitle = false
            hasTitleFocusedOnce = false
            isTitleFieldFocused = false
        }
    }

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    workspace.accentColor.swiftUIColor.opacity(0.24),
                                    workspace.accentColor.swiftUIColor.opacity(0.11)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(workspace.accentColor.swiftUIColor.opacity(0.28), lineWidth: 0.8)
                        )
                        .frame(width: 50, height: 50)
                    Image(systemName: workspace.icon)
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(workspace.accentColor.swiftUIColor)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        if isRenamingTitle {
                            TextField("工作区名称", text: $draftTitle)
                                .textFieldStyle(.plain)
                                .font(.system(size: 20, weight: .bold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .frame(minWidth: 180, maxWidth: 360)
                                .background(Color(nsColor: .textBackgroundColor).opacity(0.9))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .stroke(workspace.accentColor.swiftUIColor.opacity(0.75), lineWidth: 1.3)
                                )
                                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .focused($isTitleFieldFocused)
                                .onSubmit {
                                    commitInlineTitleRename()
                                }
                                .onExitCommand {
                                    cancelInlineTitleRename()
                                }
                                .onChange(of: isTitleFieldFocused) { _, focused in
                                    if focused {
                                        hasTitleFocusedOnce = true
                                    } else if hasTitleFocusedOnce && isRenamingTitle {
                                        commitInlineTitleRename()
                                    }
                                }
                        } else {
                            Text(workspace.name)
                                .font(.system(size: 21, weight: .bold))
                                .onTapGesture(count: 2) {
                                    startInlineTitleRename()
                                }
                                .help("双击标题可直接重命名")
                        }
                        if isActive {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(.green)
                                    .frame(width: 6.5, height: 6.5)
                                Text("当前进行中")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.green)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.green.opacity(0.14))
                            .clipShape(Capsule())
                        }
                        Button {
                            isEditWorkspacePresented = true
                        } label: {
                            Image(systemName: "pencil")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(5)
                                .background(Color.primary.opacity(0.05))
                                .clipShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help("重命名及编辑图标、主题色与备注")
                    }

                    HStack(spacing: 8) {
                        Text(workspace.summaryText)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                        Text("·")
                            .foregroundStyle(.quaternary)
                        Text("更新于 \(DateFormatting.relativeString(from: workspace.updatedAt))")
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                    }

                    if !workspace.notes.isEmpty {
                        Text(workspace.notes)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                            .padding(.top, 2)
                    }
                }

                Spacer()
            }

            // Frosted Action Toolbar
            HStack(spacing: 8) {
                Button {
                    appState.openWorkspace(workspace)
                } label: {
                    Label("一键打开 (\(workspace.enabledItems.count))", systemImage: "play.fill")
                        .font(.system(size: 12.5, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(workspace.accentColor.swiftUIColor)
                .disabled(workspace.enabledItems.isEmpty || appState.isBusy)

                let defaultClose = store.settings.defaultCloseMode
                Menu {
                    Button {
                        appState.closeWorkspace(workspace, mode: .hideWindows)
                    } label: {
                        Label("1. 单纯隐藏窗口（保留现场，瞬间唤回）", systemImage: WorkspaceCloseMode.hideWindows.symbolName)
                    }
                    Button {
                        appState.closeWorkspace(workspace, mode: .closeWindows)
                    } label: {
                        Label("2. 关闭窗口但不退出软件", systemImage: WorkspaceCloseMode.closeWindows.symbolName)
                    }
                    Button(role: .destructive) {
                        appState.closeWorkspace(workspace, mode: .quitApps)
                    } label: {
                        Label("3. 直接退出相关软件（⌘Q）", systemImage: WorkspaceCloseMode.quitApps.symbolName)
                    }
                } label: {
                    Label(defaultClose.shortActionTitle, systemImage: defaultClose.symbolName)
                        .font(.system(size: 12.5, weight: .medium))
                } primaryAction: {
                    appState.closeWorkspace(workspace, mode: defaultClose)
                }
                .menuStyle(.borderedButton)
                .tint(defaultClose == .hideWindows ? .orange : .red)
                .disabled(workspace.enabledItems.isEmpty || appState.isBusy)
                .help("直接点击执行默认方式（\(defaultClose.title)），点击右侧箭头可临时选择其它关闭方式")

                if hasOtherActive, let currentActive = appState.activeWorkspace {
                    Button {
                        appState.switchToWorkspace(workspace)
                    } label: {
                        Label("关闭「\(currentActive.name)」并切换", systemImage: "arrow.left.arrow.right")
                            .font(.system(size: 12.5, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .disabled(workspace.enabledItems.isEmpty || appState.isBusy)
                }

                Spacer()

                Toggle(isOn: $store.settings.restoreWindowLayout) {
                    Label("还原窗口布局", systemImage: "macwindow.on.rectangle")
                        .font(.system(size: 11.5))
                }
                .toggleStyle(.checkbox)
                .help("开启后，一键打开时会同步还原各窗口捕获时的位置与大小")

                Button {
                    appState.presentCapture(targetWorkspaceID: workspace.id)
                } label: {
                    Label("捕获更新", systemImage: "camera.viewfinder")
                        .font(.system(size: 12))
                }
                .buttonStyle(.bordered)
                .help("抓取当前桌面打开的窗口，覆盖或追加到此工作区")

                Button {
                    isAddItemPresented = true
                } label: {
                    Label("添加", systemImage: "plus")
                        .font(.system(size: 12))
                }
                .buttonStyle(.bordered)
                .help("手动添加网址、文件夹、文件或应用")
            }

            // Category filter pills
            if presentKinds.count > 1 {
                HStack(spacing: 6) {
                    filterPill(title: "全部 (\(workspace.items.count))", isSelected: filterKind == nil) {
                        withAnimation(.easeOut(duration: 0.14)) { filterKind = nil }
                    }
                    ForEach(presentKinds, id: \.self) { kind in
                        let count = workspace.items.filter { $0.kind == kind }.count
                        filterPill(title: "\(kind.displayName) (\(count))", isSelected: filterKind == kind) {
                            withAnimation(.easeOut(duration: 0.14)) {
                                filterKind = (filterKind == kind) ? nil : kind
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 26)
        .padding(.bottom, 16)
        .background(
            VisualEffectBackground(material: .headerView, blendingMode: .withinWindow)
                .opacity(0.65)
        )
    }

    private func filterPill(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                .padding(.horizontal, 10)
                .padding(.vertical, 4.5)
                .background(
                    isSelected
                        ? workspace.accentColor.swiftUIColor.opacity(0.18)
                        : Color.primary.opacity(0.05)
                )
                .overlay(
                    Capsule()
                        .stroke(
                            isSelected ? workspace.accentColor.swiftUIColor.opacity(0.32) : Color.primary.opacity(0.06),
                            lineWidth: 0.7
                        )
                )
                .foregroundStyle(isSelected ? workspace.accentColor.swiftUIColor : .secondary)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var contentSection: some View {
        Group {
            if workspace.items.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: "tray.and.arrow.down")
                        .font(.system(size: 34))
                        .foregroundStyle(.tertiary)
                    Text("此工作区还没有内容")
                        .font(.system(size: 15, weight: .semibold))
                    Text("点击「捕获更新」一键抓取当前桌面的网页、文件夹与代码窗口，也可以直接把任意文件/文件夹拖拽到这里。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 400)
                    HStack(spacing: 10) {
                        Button {
                            appState.presentCapture(targetWorkspaceID: workspace.id)
                        } label: {
                            Label("捕获当前桌面", systemImage: "camera.viewfinder")
                        }
                        .buttonStyle(.borderedProminent)

                        Button {
                            isAddItemPresented = true
                        } label: {
                            Label("手动添加条目", systemImage: "plus")
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(32)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(groupedSections, id: \.kind) { section in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 6) {
                                    Image(systemName: section.kind.symbolName)
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                    Text(section.kind.displayName)
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                    Text("\(section.items.count)")
                                        .font(.system(size: 10.5, weight: .medium, design: .rounded))
                                        .foregroundStyle(.tertiary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(Color.primary.opacity(0.055))
                                        .clipShape(Capsule())
                                }
                                .padding(.horizontal, 4)

                                // Frosted glass card group
                                VStack(spacing: 0) {
                                    ForEach(Array(section.items.enumerated()), id: \.element.id) { idx, item in
                                        WorkspaceItemRow(
                                            item: item,
                                            accentColor: workspace.accentColor.swiftUIColor,
                                            onToggle: { store.toggleItemEnabled(item.id, in: workspace.id) },
                                            onOpen: { appState.openSingleItem(item) },
                                            onClose: { appState.closeSingleItem(item) },
                                            onDelete: { store.removeItem(item.id, from: workspace.id) }
                                        )
                                        if idx < section.items.count - 1 {
                                            Divider()
                                                .opacity(0.55)
                                                .padding(.leading, 56)
                                        }
                                    }
                                }
                                .background(.ultraThinMaterial)
                                .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .stroke(Color.primary.opacity(0.09), lineWidth: 0.8)
                                )
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .shadow(color: .black.opacity(0.045), radius: 6, y: 2)
                            }
                        }

                        HStack(spacing: 6) {
                            Image(systemName: "arrow.down.doc")
                                .font(.system(size: 11))
                            Text("提示：可直接从访达或 QSpace Pro 拖拽任意文件/文件夹至此，作为该项目的虚拟资料区。")
                                .font(.system(size: 11.5))
                        }
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 4)
                        .padding(.bottom, 56)
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 16)
                }
            }
        }
    }

    private func startInlineTitleRename() {
        draftTitle = workspace.name
        hasTitleFocusedOnce = false
        isRenamingTitle = true
        DispatchQueue.main.async {
            isTitleFieldFocused = true
        }
    }

    private func commitInlineTitleRename() {
        store.renameWorkspace(workspace.id, to: draftTitle)
        isRenamingTitle = false
        hasTitleFocusedOnce = false
        isTitleFieldFocused = false
    }

    private func cancelInlineTitleRename() {
        isRenamingTitle = false
        hasTitleFocusedOnce = false
        isTitleFieldFocused = false
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers {
            if provider.canLoadObject(ofClass: URL.self) {
                accepted = true
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in
                        appState.addDroppedURLs([url], to: workspace.id)
                    }
                }
            }
        }
        return accepted
    }
}

private struct WorkspaceItemRow: View {
    let item: WorkspaceItem
    let accentColor: Color
    let onToggle: () -> Void
    let onOpen: () -> Void
    let onClose: () -> Void
    let onDelete: () -> Void

    @State private var isHovered = false

    private var isLocalPath: Bool {
        switch item.kind {
        case .folder, .codeWorkspace, .document, .terminal:
            return !item.target.isEmpty && FileManager.default.fileExists(atPath: URLNormalizer.normalizeFilePath(item.target))
        default:
            return false
        }
    }

    var body: some View {
        HStack(spacing: 11) {
            Button(action: onToggle) {
                Image(systemName: item.isEnabled ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15.5))
                    .foregroundStyle(item.isEnabled ? accentColor : Color.secondary.opacity(0.45))
            }
            .buttonStyle(.plain)
            .help(item.isEnabled ? "已启用：参与一键打开与一键关闭" : "已停用：批量操作时将跳过")

            AppIconView(bundleID: item.appBundleID, fallbackSymbol: item.kind.symbolName, size: 24)
                .opacity(item.isEnabled ? 1.0 : 0.45)

            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 6) {
                    Text(item.title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(item.isEnabled ? .primary : .secondary)
                        .lineLimit(1)

                    Text(item.appName)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Color.primary.opacity(0.055))
                        .clipShape(Capsule())

                    if let frame = item.windowFrame {
                        Label("\(Int(frame.width.rounded()))×\(Int(frame.height.rounded()))", systemImage: "macwindow")
                            .font(.system(size: 10, design: .rounded))
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(Color.primary.opacity(0.045))
                            .clipShape(Capsule())
                            .help("已记录窗口布局：\(frame.displayText)")
                    }
                }

                Text(item.displaySubtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .opacity(item.isEnabled ? 1.0 : 0.55)

            Spacer(minLength: 8)

            HStack(spacing: 5) {
                rowActionButton(symbol: "arrow.up.forward.app", help: "单独打开此项", action: onOpen)
                rowActionButton(symbol: "xmark.circle", help: "单独关闭此项", action: onClose)

                if isLocalPath {
                    rowActionButton(symbol: "magnifyingglass.circle", help: "在访达中定位") {
                        let url = URL(fileURLWithPath: URLNormalizer.normalizeFilePath(item.target))
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                }

                rowActionButton(symbol: "trash", help: "从工作区移除", tint: .red.opacity(0.85), action: onDelete)
            }
            .opacity(isHovered ? 1.0 : 0.25)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 9.5)
        .background(isHovered ? Color.primary.opacity(0.04) : Color.clear)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) {
                isHovered = hovering
            }
        }
    }

    private func rowActionButton(symbol: String, help: String, tint: Color = .secondary, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12.5))
                .foregroundStyle(tint)
                .frame(width: 24, height: 24)
                .background(isHovered ? Color.primary.opacity(0.06) : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
