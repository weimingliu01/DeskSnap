import DeskSnapCore
import SwiftUI

struct CaptureSheetView: View {
    let initialTargetWorkspaceID: UUID?

    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var store: WorkspaceStore
    @Environment(\.dismiss) private var dismiss

    @State private var isScanning = true
    @State private var candidates: [CaptureCandidate] = []
    @State private var warnings: [String] = []
    @State private var collapsedAppKeys: Set<String> = []
    @State private var collapsedWindowKeys: Set<String> = []

    @State private var saveMode: SaveMode = .createNew
    @State private var selectedTargetID: UUID?
    @State private var replaceExisting = true

    @State private var workspaceName = DateFormatting.defaultSnapshotName()
    @State private var selectedIcon = "square.stack.3d.up.fill"
    @State private var selectedColor: WorkspaceAccentColor = .blue
    @State private var notes = ""
    @State private var chosenCloseMode: WorkspaceCloseMode = .closeWindows

    enum SaveMode: String, CaseIterable {
        case createNew = "新建工作区快照"
        case updateExisting = "更新已有工作区"
    }

    private struct WindowSubGroup: Identifiable {
        let id: String
        let windowLabel: String
        let frame: WindowFrame?
        let indices: [Int]
    }

    private struct AppGroup: Identifiable {
        let id: String
        let appName: String
        let bundleID: String
        let indices: [Int]
        let hasMultiTabWindows: Bool
        let windowSubGroups: [WindowSubGroup]
    }

    private var selectedItems: [WorkspaceItem] {
        candidates.filter(\.isSelected).map(\.item)
    }

    private var appGroups: [AppGroup] {
        var order: [String] = []
        var map: [String: (appName: String, bundleID: String, indices: [Int])] = [:]
        for (idx, cand) in candidates.enumerated() {
            let key = cand.item.appBundleID + "|" + cand.item.appName
            if map[key] == nil {
                order.append(key)
                map[key] = (cand.item.appName, cand.item.appBundleID, [])
            }
            map[key]?.indices.append(idx)
        }

        return order.compactMap { key -> AppGroup? in
            guard let entry = map[key] else { return nil }
            let indices = entry.indices
            let hasWindowGroups = indices.allSatisfy { !(candidates[$0].item.metadata["windowGroup"] ?? "").isEmpty }
            let isTabbedApp = hasWindowGroups && indices.contains { i in
                let item = candidates[i].item
                return item.kind == .webURL
                    || item.appBundleID == FinderAdapter.qspaceBundleID
                    || !(item.metadata["tabTitle"] ?? "").isEmpty
            }

            if isTabbedApp {
                var winOrder: [String] = []
                var winMap: [String: [Int]] = [:]
                for idx in indices {
                    let wg = candidates[idx].item.metadata["windowGroup"] ?? "1"
                    if winMap[wg] == nil { winOrder.append(wg) }
                    winMap[wg, default: []].append(idx)
                }
                winOrder.sort { lhs, rhs in
                    if let l = Int(lhs), let r = Int(rhs) { return l < r }
                    return lhs < rhs
                }
                // Show 2-level Window -> Tabs sub-groups whenever there are multiple windows OR multiple tabs in a window
                let showSubGroups = winOrder.count > 1 || (winOrder.count == 1 && (winMap[winOrder[0]]?.count ?? 0) > 1)
                let subGroups: [WindowSubGroup] = winOrder.enumerated().map { pos, wg in
                    let subIndices = winMap[wg] ?? []
                    let frame = subIndices.compactMap { candidates[$0].item.windowFrame }.first
                    return WindowSubGroup(
                        id: "\(key)#w\(wg)",
                        windowLabel: "窗口 \(pos + 1)",
                        frame: frame,
                        indices: subIndices
                    )
                }
                return AppGroup(
                    id: key,
                    appName: entry.appName,
                    bundleID: entry.bundleID,
                    indices: indices,
                    hasMultiTabWindows: showSubGroups,
                    windowSubGroups: subGroups
                )
            } else {
                return AppGroup(
                    id: key,
                    appName: entry.appName,
                    bundleID: entry.bundleID,
                    indices: indices,
                    hasMultiTabWindows: false,
                    windowSubGroups: []
                )
            }
        }
    }

    var body: some View {
        ZStack {
            VisualEffectBackground(material: .sheet, blendingMode: .behindWindow)

            VStack(spacing: 0) {
                // Top bar
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("捕获当前桌面工作现场")
                            .font(.system(size: 16, weight: .bold))
                        Text("支持按软件下的单个窗口或标签页自由勾选（例如 3 个访达窗口中只选 2 个）。")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        Task { await scanDesktop() }
                    } label: {
                        Label("重新扫描", systemImage: "arrow.clockwise")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.bordered)
                    .disabled(isScanning)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 14)

                Divider()

                // Target & metadata panel
                VStack(alignment: .leading, spacing: 10) {
                    if !store.workspaces.isEmpty {
                        Picker("", selection: $saveMode) {
                            ForEach(SaveMode.allCases, id: \.self) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }

                    if saveMode == .createNew {
                        HStack(spacing: 10) {
                            TextField("输入工作区名称（例如：论文写作、前端需求）", text: $workspaceName)
                                .textFieldStyle(.roundedBorder)

                            HStack(spacing: 5) {
                                ForEach(WorkspaceAccentColor.allCases) { color in
                                    Circle()
                                        .fill(color.swiftUIColor)
                                        .frame(width: 16, height: 16)
                                        .overlay {
                                            if selectedColor == color {
                                                Circle()
                                                    .stroke(.white, lineWidth: 2)
                                                    .padding(2)
                                            }
                                        }
                                        .onTapGesture { selectedColor = color }
                                }
                            }
                        }

                        TextField("备注（可选，例如：当前进度或待办）", text: $notes)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12.5))
                    } else {
                        HStack(spacing: 12) {
                            Picker("目标工作区", selection: $selectedTargetID) {
                                ForEach(store.workspaces) { ws in
                                    Text(ws.name).tag(Optional(ws.id))
                                }
                            }
                            .frame(maxWidth: 260)

                            Toggle("覆盖原条目（取消勾选则追加合并）", isOn: $replaceExisting)
                                .font(.system(size: 12.5))
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(Color.primary.opacity(0.025))

                Divider()

                // Warnings if any
                if !warnings.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(warnings, id: \.self) { warn in
                            HStack(alignment: .top, spacing: 6) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.orange)
                                Text(warn)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                Spacer()
                            }
                        }
                        HStack(spacing: 8) {
                            if !appState.accessibilityGranted {
                                Button("打开「辅助功能」设置") {
                                    appState.requestAccessibilityPermission()
                                    AccessibilityHelper.openAccessibilitySettings()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                            Button("打开「自动化」设置") {
                                AccessibilityHelper.openAutomationSettings()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)

                            Button("已授权，立即重新扫描") {
                                Task { await scanDesktop() }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.mini)
                        }
                        .padding(.top, 2)
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 9)
                    .background(Color.orange.opacity(0.08))
                    Divider()
                }

                // Scanned hierarchical tree list
                if isScanning {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("正在扫描当前打开的浏览器、文件夹、编辑器与全部独立窗口…")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if candidates.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "macwindow.badge.plus")
                            .font(.system(size: 32))
                            .foregroundStyle(.tertiary)
                        Text("未扫描到可捕获的打开页面")
                            .font(.system(size: 14, weight: .semibold))
                        Text("请先打开浏览器网页、访达文件夹、VS Code 项目或文档，或检查系统「自动化」与「辅助功能」权限。")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 380)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(spacing: 0) {
                        // Selection toolbar
                        HStack(spacing: 10) {
                            Text("共 \(appGroups.count) 个应用 · \(candidates.count) 个窗口/页面，已选 \(selectedItems.count) 项")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("全选") {
                                for i in candidates.indices { candidates[i].isSelected = true }
                            }
                            .buttonStyle(.borderless)
                            .font(.system(size: 12))

                            Button("全不选") {
                                for i in candidates.indices { candidates[i].isSelected = false }
                            }
                            .buttonStyle(.borderless)
                            .font(.system(size: 12))

                            Divider().frame(height: 12)

                            Button(collapsedAppKeys.isEmpty ? "全部折叠" : "全部展开") {
                                withAnimation(.easeOut(duration: 0.16)) {
                                    if collapsedAppKeys.isEmpty {
                                        collapsedAppKeys = Set(appGroups.map(\.id))
                                    } else {
                                        collapsedAppKeys.removeAll()
                                        collapsedWindowKeys.removeAll()
                                    }
                                }
                            }
                            .buttonStyle(.borderless)
                            .font(.system(size: 12))
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 8)

                        Divider()

                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 12) {
                                ForEach(appGroups) { group in
                                    appGroupCard(group)
                                }
                            }
                            .padding(.horizontal, 20)
                            .padding(.vertical, 12)
                        }
                    }
                }

                Divider()

                // Footer action buttons
                HStack(spacing: 8) {
                    Button("取消") {
                        dismiss()
                    }
                    .keyboardShortcut(.cancelAction)

                    Spacer()

                    Button {
                        performSave(andClose: false)
                    } label: {
                        Text("仅保存快照")
                    }
                    .buttonStyle(.bordered)
                    .disabled(selectedItems.isEmpty || isScanning)

                    Picker("", selection: $chosenCloseMode) {
                        ForEach(WorkspaceCloseMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 146)
                    .disabled(selectedItems.isEmpty || isScanning)

                    Button {
                        performSave(andClose: true)
                    } label: {
                        Label("保存并\(chosenCloseMode.shortActionTitle) (\(selectedItems.count))", systemImage: chosenCloseMode.symbolName)
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(selectedItems.isEmpty || isScanning)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 13)
            }
        }
        .frame(width: 710, height: 630)
        .task {
            chosenCloseMode = store.settings.defaultCloseMode
            if let targetID = initialTargetWorkspaceID, store.workspace(for: targetID) != nil {
                saveMode = .updateExisting
                selectedTargetID = targetID
            } else {
                saveMode = .createNew
                selectedTargetID = store.workspaces.first?.id
            }
            await scanDesktop()
        }
    }

    // MARK: - App -> Window -> Tab Tree Components

    @ViewBuilder
    private func appGroupCard(_ group: AppGroup) -> some View {
        let selectedCount = group.indices.filter { candidates[$0].isSelected }.count
        let totalCount = group.indices.count
        let isCollapsed = collapsedAppKeys.contains(group.id)
        let unitLabel = group.hasMultiTabWindows ? "项" : "个窗口"

        VStack(spacing: 0) {
            // Level 1: App Header Row with Tri-State Checkbox + Disclosure
            HStack(spacing: 9) {
                Button {
                    withAnimation(.easeOut(duration: 0.14)) {
                        if isCollapsed {
                            collapsedAppKeys.remove(group.id)
                        } else {
                            collapsedAppKeys.insert(group.id)
                        }
                    }
                } label: {
                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.plain)

                triStateCheckbox(selectedCount: selectedCount, totalCount: totalCount) {
                    let selectAll = (selectedCount < totalCount)
                    for i in group.indices {
                        candidates[i].isSelected = selectAll
                    }
                }

                AppIconView(bundleID: group.bundleID, fallbackSymbol: "app.fill", size: 20)

                Text(group.appName)
                    .font(.system(size: 13, weight: .semibold))

                Text("已选 \(selectedCount) / \(totalCount) \(unitLabel)")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(selectedCount > 0 ? Color.accentColor : .secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(selectedCount > 0 ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.05))
                    .clipShape(Capsule())

                if group.hasMultiTabWindows && group.windowSubGroups.count > 1 {
                    Text("\(group.windowSubGroups.count) 个窗口")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                }

                Spacer()

                Button(selectedCount == totalCount ? "全部取消" : "全选") {
                    let selectAll = (selectedCount < totalCount)
                    for i in group.indices {
                        candidates[i].isSelected = selectAll
                    }
                }
                .buttonStyle(.borderless)
                .font(.system(size: 11.5))
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .background(Color.primary.opacity(0.035))

            if !isCollapsed {
                Divider().opacity(0.6)

                if group.hasMultiTabWindows {
                    // Level 2: Browser / QSpace Window Sub-groups -> Tabs
                    VStack(spacing: 0) {
                        ForEach(Array(group.windowSubGroups.enumerated()), id: \.element.id) { wPos, winGroup in
                            windowSubGroupSection(winGroup)
                            if wPos < group.windowSubGroups.count - 1 {
                                Divider().opacity(0.55)
                            }
                        }
                    }
                } else {
                    // Level 2: Direct per-window rows (e.g., 3 Finder windows, 2 VS Code windows, 3 PDF/WPS windows)
                    VStack(spacing: 0) {
                        ForEach(Array(group.indices.enumerated()), id: \.element) { pos, idx in
                            candidateRow(
                                idx: idx,
                                windowNumberBadge: totalCount > 1 ? "窗口 #\(pos + 1)" : nil,
                                indent: 26
                            )
                            if pos < group.indices.count - 1 {
                                Divider().opacity(0.5).padding(.leading, 54)
                            }
                        }
                    }
                }
            }
        }
        .background(.ultraThinMaterial)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(selectedCount > 0 ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.09), lineWidth: 0.85)
        )
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    @ViewBuilder
    private func windowSubGroupSection(_ winGroup: WindowSubGroup) -> some View {
        let selCount = winGroup.indices.filter { candidates[$0].isSelected }.count
        let totCount = winGroup.indices.count
        let isCollapsed = collapsedWindowKeys.contains(winGroup.id)

        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(.easeOut(duration: 0.14)) {
                        if isCollapsed {
                            collapsedWindowKeys.remove(winGroup.id)
                        } else {
                            collapsedWindowKeys.insert(winGroup.id)
                        }
                    }
                } label: {
                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .frame(width: 14, height: 14)
                }
                .buttonStyle(.plain)

                triStateCheckbox(selectedCount: selCount, totalCount: totCount) {
                    let selectAll = (selCount < totCount)
                    for i in winGroup.indices {
                        candidates[i].isSelected = selectAll
                    }
                }

                Image(systemName: "macwindow")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)

                Text(winGroup.windowLabel)
                    .font(.system(size: 12, weight: .semibold))

                Text("已选 \(selCount) / \(totCount) 个页面")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)

                if let frame = winGroup.frame {
                    Text("\(Int(frame.width.rounded()))×\(Int(frame.height.rounded()))")
                        .font(.system(size: 10, design: .rounded))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.primary.opacity(0.045))
                        .clipShape(Capsule())
                        .help("窗口布局：\(frame.displayText)")
                }

                Spacer()
            }
            .padding(.leading, 24)
            .padding(.trailing, 12)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.02))

            if !isCollapsed {
                Divider().opacity(0.4).padding(.leading, 40)
                ForEach(Array(winGroup.indices.enumerated()), id: \.element) { pos, idx in
                    candidateRow(idx: idx, windowNumberBadge: nil, indent: 46)
                    if pos < winGroup.indices.count - 1 {
                        Divider().opacity(0.4).padding(.leading, 74)
                    }
                }
            }
        }
    }

    private func candidateRow(idx: Int, windowNumberBadge: String?, indent: CGFloat) -> some View {
        let item = candidates[idx].item
        return HStack(spacing: 9) {
            Toggle("", isOn: $candidates[idx].isSelected)
                .toggleStyle(.checkbox)
                .labelsHidden()

            Image(systemName: item.kind.symbolName)
                .font(.system(size: 12))
                .foregroundStyle(candidates[idx].isSelected ? Color.accentColor : .secondary)
                .frame(width: 16)

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 6) {
                    if let badge = windowNumberBadge {
                        Text(badge)
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1)
                            .background(Color.primary.opacity(0.06))
                            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }

                    Text(item.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(candidates[idx].isSelected ? .primary : .secondary)
                        .lineLimit(1)

                    if let frame = item.windowFrame, windowNumberBadge != nil || item.kind != .webURL {
                        Text("\(Int(frame.width.rounded()))×\(Int(frame.height.rounded()))")
                            .font(.system(size: 10, design: .rounded))
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.primary.opacity(0.045))
                            .clipShape(Capsule())
                            .help("已捕获窗口位置与大小：\(frame.displayText)")
                    }
                }
                Text(item.displaySubtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
        }
        .padding(.leading, indent)
        .padding(.trailing, 12)
        .padding(.vertical, 7)
        .contentShape(Rectangle())
        .onTapGesture {
            candidates[idx].isSelected.toggle()
        }
    }

    private func triStateCheckbox(selectedCount: Int, totalCount: Int, action: @escaping () -> Void) -> some View {
        let symbol: String
        let color: Color
        if selectedCount == 0 {
            symbol = "square"
            color = .secondary.opacity(0.6)
        } else if selectedCount == totalCount {
            symbol = "checkmark.square.fill"
            color = .accentColor
        } else {
            symbol = "minus.square.fill"
            color = .accentColor
        }
        return Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14.5))
                .foregroundStyle(color)
        }
        .buttonStyle(.plain)
    }

    private func scanDesktop() async {
        isScanning = true
        appState.refreshPermissions()
        let result = await appState.engine.captureCurrentDesktop(settings: store.settings)
        candidates = result.candidates
        warnings = result.warnings
        collapsedAppKeys.removeAll()
        collapsedWindowKeys.removeAll()
        isScanning = false
    }

    private func performSave(andClose: Bool) {
        let targetID: UUID? = (saveMode == .updateExisting) ? selectedTargetID : nil
        appState.saveCapturedSnapshot(
            name: workspaceName,
            icon: selectedIcon,
            accentColor: selectedColor,
            notes: notes,
            items: selectedItems,
            targetWorkspaceID: targetID,
            replaceExisting: replaceExisting,
            andClose: andClose,
            closeMode: chosenCloseMode
        )
        dismiss()
    }
}
