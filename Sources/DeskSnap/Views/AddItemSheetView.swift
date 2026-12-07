import AppKit
import DeskSnapCore
import SwiftUI

struct AddItemSheetView: View {
    let workspaceID: UUID

    @EnvironmentObject private var store: WorkspaceStore
    @Environment(\.dismiss) private var dismiss

    enum ManualType: String, CaseIterable {
        case webURL = "网页链接"
        case folder = "文件夹"
        case document = "本地文件"
        case app = "应用程序"
    }

    @State private var manualType: ManualType = .webURL
    @State private var title = ""
    @State private var urlString = ""
    @State private var selectedBrowserBundleID = "com.google.Chrome"
    @State private var selectedFolderAppBundleID = FinderAdapter.finderBundleID
    @State private var pickedPath = ""
    @State private var pickedAppBundleID = ""
    @State private var pickedAppName = ""

    private var installedBrowsers: [(bundleID: String, name: String)] {
        let list = BrowserAdapter.supportedBrowsers.compactMap { spec -> (String, String)? in
            guard AppLauncherHelper.appURL(forBundleID: spec.bundleID) != nil else { return nil }
            return (spec.bundleID, spec.defaultName)
        }
        return list.isEmpty ? [("com.apple.Safari", "Safari")] : list
    }

    private var canSave: Bool {
        switch manualType {
        case .webURL:
            return !urlString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .folder, .document:
            return !pickedPath.isEmpty
        case .app:
            return !pickedAppBundleID.isEmpty
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("手动添加工作项")
                .font(.system(size: 16, weight: .bold))

            Picker("", selection: $manualType) {
                ForEach(ManualType.allCases, id: \.self) { t in
                    Text(t.rawValue).tag(t)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            switch manualType {
            case .webURL:
                VStack(alignment: .leading, spacing: 10) {
                    TextField("网址，例如 https://github.com/...", text: $urlString)
                        .textFieldStyle(.roundedBorder)
                    TextField("标题（可选，留空自动使用域名）", text: $title)
                        .textFieldStyle(.roundedBorder)
                    Picker("使用浏览器打开", selection: $selectedBrowserBundleID) {
                        ForEach(installedBrowsers, id: \.bundleID) { b in
                            Text(b.name).tag(b.bundleID)
                        }
                    }
                }

            case .folder:
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        TextField("选择文件夹路径", text: $pickedPath)
                            .textFieldStyle(.roundedBorder)
                        Button("选择…") { pickFileOrFolder(canChooseDirectories: true, canChooseFiles: false) }
                    }
                    Picker("打开方式", selection: $selectedFolderAppBundleID) {
                        Text("访达 (Finder)").tag(FinderAdapter.finderBundleID)
                        if AppLauncherHelper.appURL(forBundleID: FinderAdapter.qspaceBundleID) != nil {
                            Text("QSpace Pro").tag(FinderAdapter.qspaceBundleID)
                        }
                    }
                }

            case .document:
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        TextField("选择本地文件（PDF、Word、Markdown 等）", text: $pickedPath)
                            .textFieldStyle(.roundedBorder)
                        Button("选择…") { pickFileOrFolder(canChooseDirectories: false, canChooseFiles: true) }
                    }
                    if !pickedAppName.isEmpty {
                        Text("将使用「\(pickedAppName)」打开")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                }

            case .app:
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(pickedAppName.isEmpty ? "尚未选择应用" : "\(pickedAppName) (\(pickedAppBundleID))")
                            .font(.system(size: 13))
                            .foregroundStyle(pickedAppName.isEmpty ? .secondary : .primary)
                        Spacer()
                        Button("从应用程序选择…") { pickApplication() }
                    }
                }
            }

            Spacer()

            HStack {
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("添加") {
                    addItem()
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canSave)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460, height: 270)
        .onAppear {
            if let first = installedBrowsers.first {
                selectedBrowserBundleID = first.bundleID
            }
        }
    }

    private func pickFileOrFolder(canChooseDirectories: Bool, canChooseFiles: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = canChooseDirectories
        panel.canChooseFiles = canChooseFiles
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            pickedPath = url.path
            if title.isEmpty {
                title = url.lastPathComponent
            }
            if canChooseFiles {
                if let appURL = NSWorkspace.shared.urlForApplication(toOpen: url) {
                    pickedAppBundleID = Bundle(url: appURL)?.bundleIdentifier ?? ""
                    pickedAppName = appURL.deletingPathExtension().lastPathComponent
                }
            }
        }
    }

    private func pickApplication() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.applicationBundle]
        if panel.runModal() == .OK, let url = panel.url, let bundle = Bundle(url: url) {
            pickedAppBundleID = bundle.bundleIdentifier ?? ""
            pickedAppName = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? url.deletingPathExtension().lastPathComponent
        }
    }

    private func addItem() {
        let item: WorkspaceItem
        switch manualType {
        case .webURL:
            var raw = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
            if !raw.contains("://") {
                raw = "https://" + raw
            }
            let browserName = installedBrowsers.first { $0.bundleID == selectedBrowserBundleID }?.name ?? "浏览器"
            let host = URL(string: raw)?.host ?? raw
            let displayTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? host : title
            item = WorkspaceItem(
                kind: .webURL,
                title: displayTitle,
                subtitle: host,
                target: raw,
                appBundleID: selectedBrowserBundleID,
                appName: browserName
            )

        case .folder:
            let norm = URLNormalizer.normalizeFilePath(pickedPath)
            let name = URL(fileURLWithPath: norm).lastPathComponent
            let appName = (selectedFolderAppBundleID == FinderAdapter.qspaceBundleID) ? "QSpace Pro" : "访达"
            item = WorkspaceItem(
                kind: .folder,
                title: name.isEmpty ? norm : name,
                subtitle: URLNormalizer.abbreviateHome(norm),
                target: norm,
                appBundleID: selectedFolderAppBundleID,
                appName: appName
            )

        case .document:
            let norm = URLNormalizer.normalizeFilePath(pickedPath)
            let name = URL(fileURLWithPath: norm).lastPathComponent
            item = WorkspaceItem(
                kind: .document,
                title: name,
                subtitle: URLNormalizer.abbreviateHome(norm),
                target: norm,
                appBundleID: pickedAppBundleID.isEmpty ? "com.apple.Preview" : pickedAppBundleID,
                appName: pickedAppName.isEmpty ? "默认应用" : pickedAppName
            )

        case .app:
            item = WorkspaceItem(
                kind: .app,
                title: pickedAppName,
                subtitle: "应用程序",
                target: "",
                appBundleID: pickedAppBundleID,
                appName: pickedAppName
            )
        }

        store.appendItems([item], to: workspaceID)
    }
}

struct EditWorkspaceSheetView: View {
    let workspace: Workspace

    @EnvironmentObject private var store: WorkspaceStore
    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""
    @State private var icon: String = "square.stack.3d.up.fill"
    @State private var accentColor: WorkspaceAccentColor = .blue
    @State private var notes: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("编辑工作区信息")
                .font(.system(size: 16, weight: .bold))

            VStack(alignment: .leading, spacing: 6) {
                Text("名称").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                TextField("工作区名称", text: $name)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("备注").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                TextField("项目说明或进度备忘", text: $notes)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("主题色").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    ForEach(WorkspaceAccentColor.allCases) { color in
                        Circle()
                            .fill(color.swiftUIColor)
                            .frame(width: 22, height: 22)
                            .overlay {
                                if accentColor == color {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(.white)
                                }
                            }
                            .onTapGesture { accentColor = color }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("图标").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 8), spacing: 8) {
                    ForEach(WorkspaceIconCatalog.icons, id: \.self) { symbol in
                        ZStack {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(icon == symbol ? accentColor.swiftUIColor.opacity(0.2) : Color.primary.opacity(0.05))
                                .frame(height: 34)
                            Image(systemName: symbol)
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(icon == symbol ? accentColor.swiftUIColor : .secondary)
                        }
                        .onTapGesture { icon = symbol }
                    }
                }
            }

            Spacer()

            HStack {
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("保存") {
                    var updated = workspace
                    let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    updated.name = clean.isEmpty ? workspace.name : clean
                    updated.icon = icon
                    updated.accentColor = accentColor
                    updated.notes = notes
                    store.updateWorkspace(updated)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440, height: 390)
        .onAppear {
            name = workspace.name
            icon = workspace.icon
            accentColor = workspace.accentColor
            notes = workspace.notes
        }
    }
}
