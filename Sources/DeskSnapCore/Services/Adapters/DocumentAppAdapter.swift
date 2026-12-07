import AppKit
import Foundation

public struct DocumentAppAdapter: AppAdapter {
    public let name = "通用文档与应用适配器"

    private static let rowSep = "<<<DS_ROW>>>"

    private static let wordBundleID = "com.microsoft.Word"
    private static let excelBundleID = "com.microsoft.Excel"
    private static let pptBundleID = "com.microsoft.Powerpoint"
    private static let previewBundleID = "com.apple.Preview"
    private static let obsidianBundleID = "md.obsidian"
    private static let wpsBundleID = "com.kingsoft.wpsoffice.mac"
    private static let pdfExpertBundleIDs: Set<String> = [
        "com.readdle.pdfexpert-mac",
        "com.readdle.pdfexpert-mac.setapp"
    ]
    private static let multiTabDocBundleIDs: Set<String> = [
        "com.readdle.PDFExpert-Mac",
        "com.readdle.PDFExpert-Mac.Setapp",
        "com.apple.Preview",
        "abnerworks.Typora",
        "com.apple.iWork.Pages",
        "com.apple.iWork.Numbers",
        "com.apple.iWork.Keynote",
        "com.apple.TextEdit",
        "TeXShop"
    ]

    private static func isPDFExpert(_ bundleID: String) -> Bool {
        pdfExpertBundleIDs.contains(bundleID.lowercased())
    }

    public init() {}

    public func canHandle(item: WorkspaceItem) -> Bool {
        switch item.kind {
        case .document, .deepLink, .app, .codeWorkspace:
            return true
        default:
            return false
        }
    }

    public func capture(
        runningApps: [RunningAppInfo],
        alreadyHandledBundleIDs: Set<String>,
        settings: AppSettings
    ) async -> AdapterCaptureOutput {
        var output = AdapterCaptureOutput()
        let axGranted = AccessibilityHelper.isGranted(prompt: false)
        let onScreenCounts = axGranted ? [:] : AccessibilityHelper.onScreenWindowCountsByPID()

        let candidates = runningApps.filter { app in
            !alreadyHandledBundleIDs.contains(app.bundleID) && !settings.isIgnored(bundleID: app.bundleID)
        }
        for app in candidates {
            output.handledBundleIDs.insert(app.bundleID)
        }

        // Capture all remaining apps concurrently so slow apps never block each other
        let perAppItems: [[WorkspaceItem]] = await withTaskGroup(of: (Int, [WorkspaceItem]).self) { group in
            for (idx, app) in candidates.enumerated() {
                group.addTask {
                    let items = await self.captureSingleApp(
                        app: app,
                        axGranted: axGranted,
                        onScreenCounts: onScreenCounts
                    )
                    return (idx, items)
                }
            }
            var collected: [(Int, [WorkspaceItem])] = []
            for await entry in group {
                collected.append(entry)
            }
            return collected.sorted { $0.0 < $1.0 }.map(\.1)
        }

        for list in perAppItems {
            output.items.append(contentsOf: list)
        }

        if !axGranted {
            output.warnings.append("未授予「辅助功能」权限：目前无法读取 PDF Expert、Typora、PyCharm 等应用的当前打开文档，也无法精准关闭其单个窗口。")
        }

        return output
    }

    private func captureSingleApp(
        app: RunningAppInfo,
        axGranted: Bool,
        onScreenCounts: [pid_t: Int]
    ) async -> [WorkspaceItem] {
        // 1. WPS Office multi-tab fast path
        if app.bundleID == Self.wpsBundleID {
            let wpsItems = await captureWPSOffice(app: app, axGranted: axGranted)
            if !wpsItems.isEmpty {
                return wpsItems
            }
        }

        // 1b. PDF Expert multi-tab fast path (live `lsof` captures ALL open PDF tabs across windows)
        if Self.isPDFExpert(app.bundleID) {
            let pdfItems = await capturePDFExpert(app: app, axGranted: axGranted)
            if !pdfItems.isEmpty {
                return pdfItems
            }
        }

        // 2. Specialized AppleScript capture for Microsoft Office & Preview
        if let officeItems = await captureOfficeOrPreview(app: app, axGranted: axGranted), !officeItems.isEmpty {
            return officeItems
        }

        // 3. Obsidian vault capture
        if app.bundleID == Self.obsidianBundleID {
            let obsidianItems = captureObsidian(app: app, axGranted: axGranted)
            if !obsidianItems.isEmpty {
                return obsidianItems
            }
        }

        // 4. JetBrains IDEs (PyCharm, IntelliJ IDEA, WebStorm, CLion, GoLand, etc.)
        if app.bundleID.lowercased().hasPrefix("com.jetbrains.") {
            let jbItems = captureJetBrains(app: app, axGranted: axGranted)
            if !jbItems.isEmpty {
                return jbItems
            }
        }

        // 5. Universal Accessibility capture (AXDocument + shallow AXTabGroup ONLY for known multi-tab doc apps)
        if axGranted {
            let axWindows = AccessibilityHelper.listWindows(for: app.pid)
            var docItems: [WorkspaceItem] = []
            var seenPaths = Set<String>()

            if Self.multiTabDocBundleIDs.contains(app.bundleID) {
                let tabs = AccessibilityHelper.discoverWindowTabs(for: app.pid, includeTopBarScan: false)
                if tabs.count > 1 {
                    let lsofPaths = await DocumentPathResolver.openDocumentsFromProcesses(rootPID: app.pid)
                    var knownPaths = lsofPaths
                    for w in axWindows {
                        if let dp = w.documentPath, !knownPaths.contains(dp) {
                            knownPaths.append(dp)
                        }
                    }
                    for tab in tabs {
                        if let resolved = await DocumentPathResolver.resolveLocalPath(
                            forTabTitle: tab.title,
                            helpText: tab.helpText,
                            knownPaths: knownPaths
                        ), seenPaths.insert(resolved).inserted {
                            let fileName = URL(fileURLWithPath: resolved).lastPathComponent
                            docItems.append(WorkspaceItem(
                                kind: .document,
                                title: fileName.isEmpty ? tab.title : fileName,
                                subtitle: URLNormalizer.abbreviateHome(resolved),
                                target: resolved,
                                appBundleID: app.bundleID,
                                appName: app.name,
                                windowFrame: tab.windowFrame,
                                metadata: [
                                    "windowTitle": tab.windowTitle,
                                    "windowGroup": "\(tab.windowIndex)",
                                    "tabTitle": tab.title
                                ]
                            ))
                        }
                    }
                }
            }

            for win in axWindows {
                if let docPath = win.documentPath,
                   FileManager.default.fileExists(atPath: docPath),
                   seenPaths.insert(docPath).inserted {
                    let fileName = URL(fileURLWithPath: docPath).lastPathComponent
                    docItems.append(WorkspaceItem(
                        kind: .document,
                        title: fileName.isEmpty ? win.title : fileName,
                        subtitle: URLNormalizer.abbreviateHome(docPath),
                        target: docPath,
                        appBundleID: app.bundleID,
                        appName: app.name,
                        windowFrame: win.frame,
                        metadata: ["windowTitle": win.title]
                    ))
                }
            }

            if !docItems.isEmpty {
                return docItems
            }

            // Enumerate EVERY open window individually so users can select a subset of windows
            if !axWindows.isEmpty {
                let titledWindows = axWindows.filter { !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                let effectiveWindows = titledWindows.isEmpty ? axWindows : titledWindows
                return effectiveWindows.enumerated().map { idx, win in
                    let cleanTitle = win.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    let displayTitle = cleanTitle.isEmpty ? "\(app.name) 窗口 #\(idx + 1)" : cleanTitle
                    return WorkspaceItem(
                        kind: .app,
                        title: displayTitle,
                        subtitle: effectiveWindows.count > 1 ? "\(app.name) · 窗口 #\(idx + 1)" : "应用程序窗口",
                        target: "",
                        appBundleID: app.bundleID,
                        appName: app.name,
                        windowFrame: win.frame,
                        metadata: [
                            "windowTitle": cleanTitle,
                            "windowIndex": "\(win.index)"
                        ]
                    )
                }
            }
            return []
        } else {
            let visibleWinCount = onScreenCounts[app.pid] ?? 0
            if !app.isHidden || visibleWinCount > 0 {
                let subtitle = visibleWinCount > 1
                    ? "检测到 \(visibleWinCount) 个打开窗口（授权辅助功能后可逐个展开勾选）"
                    : "应用程序（授权辅助功能后可识别具体窗口与文档）"
                return [WorkspaceItem(
                    kind: .app,
                    title: app.name,
                    subtitle: subtitle,
                    target: "",
                    appBundleID: app.bundleID,
                    appName: app.name
                )]
            }
            return []
        }
    }

    public func open(items: [WorkspaceItem], settings: AppSettings) async -> AdapterActionOutcome {
        var outcome = AdapterActionOutcome()
        var pendingRestores: [(item: WorkspaceItem, frame: WindowFrame)] = []
        // Batch local-path documents by appBundleID so multi-tab apps (PDF Expert, Preview, WPS, etc.)
        // receive all URLs in a single atomic macOS LaunchServices open call.
        var docBatchOrder: [String] = []
        var docBatchesByApp: [String: (bundleID: String, appName: String, entries: [(item: WorkspaceItem, url: URL)])] = [:]

        for item in items {
            switch item.kind {
            case .document, .codeWorkspace:
                let rawTarget = item.target.trimmingCharacters(in: .whitespacesAndNewlines)
                if rawTarget.isEmpty {
                    await openVirtualOrCloudDocument(
                        item: item,
                        settings: settings,
                        pendingRestores: &pendingRestores,
                        outcome: &outcome
                    )
                    continue
                }
                let path = URLNormalizer.normalizeFilePath(rawTarget)
                let isProtectedContainer = DocumentPathResolver.isProtectedAppContainerPath(path)
                guard isProtectedContainer || FileManager.default.fileExists(atPath: path) else {
                    outcome.failed += 1
                    outcome.warnings.append("文件或项目不存在：\(URLNormalizer.abbreviateHome(path))")
                    continue
                }
                if let runningApp = AppLauncherHelper.runningApplication(forBundleID: item.appBundleID) {
                    let baseName = URL(fileURLWithPath: path).lastPathComponent.lowercased()
                    let stem = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent.lowercased()
                    let revealed = AccessibilityHelper.revealExistingWindows(
                        for: runningApp.processIdentifier,
                        restoreFrame: settings.restoreWindowLayout ? item.windowFrame : nil
                    ) { win in
                        if let doc = win.documentPath, URLNormalizer.normalizeFilePath(doc) == path {
                            return true
                        }
                        let lowerTitle = win.title.lowercased()
                        return (!baseName.isEmpty && lowerTitle.contains(baseName))
                            || (!stem.isEmpty && stem.count >= 2 && lowerTitle.contains(stem))
                    }
                    if revealed {
                        runningApp.activate()
                        outcome.succeeded += 1
                        outcome.details.append("\(item.appName)：唤回 \(item.title)")
                        continue
                    }
                }
                let key = item.appBundleID.lowercased()
                if docBatchesByApp[key] == nil {
                    docBatchOrder.append(key)
                    docBatchesByApp[key] = (item.appBundleID, item.appName, [])
                }
                docBatchesByApp[key]?.entries.append((item, URL(fileURLWithPath: path)))

            case .deepLink:
                guard let url = URL(string: item.target) else {
                    outcome.failed += 1
                    outcome.warnings.append("无效链接：\(item.target)")
                    continue
                }
                if let runningApp = AppLauncherHelper.runningApplication(forBundleID: item.appBundleID) {
                    let vaultName = (item.metadata["vaultName"] ?? item.title).lowercased()
                    let revealed = AccessibilityHelper.revealExistingWindows(
                        for: runningApp.processIdentifier,
                        restoreFrame: settings.restoreWindowLayout ? item.windowFrame : nil
                    ) { win in
                        win.title.lowercased().contains(vaultName)
                    }
                    if revealed {
                        runningApp.activate()
                        outcome.succeeded += 1
                        outcome.details.append("\(item.appName)：唤回 \(item.title)")
                        continue
                    }
                }
                if NSWorkspace.shared.open(url) {
                    outcome.succeeded += 1
                    outcome.details.append("\(item.appName)：打开 \(item.title)")
                    if settings.restoreWindowLayout, let frame = item.windowFrame {
                        pendingRestores.append((item, frame))
                    }
                } else {
                    outcome.failed += 1
                    outcome.warnings.append("无法打开链接：\(item.title)")
                }

            case .app:
                if !(item.metadata["tabTitle"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    await openVirtualOrCloudDocument(
                        item: item,
                        settings: settings,
                        pendingRestores: &pendingRestores,
                        outcome: &outcome
                    )
                    continue
                }
                if let runningApp = AppLauncherHelper.runningApplication(forBundleID: item.appBundleID) {
                    let revealed = AccessibilityHelper.revealExistingWindows(
                        for: runningApp.processIdentifier,
                        restoreFrame: settings.restoreWindowLayout ? item.windowFrame : nil,
                        matching: { $0.index == 0 }
                    )
                    if revealed {
                        runningApp.activate()
                        outcome.succeeded += 1
                        outcome.details.append("唤回 \(item.appName)")
                        continue
                    }
                    // App is running with 0 open windows (e.g. after `closeWindows`):
                    // fall through to `openApplication` so macOS delivers the Reopen event to open a window!
                }
                let ok = await AppLauncherHelper.openApplication(bundleID: item.appBundleID)
                if ok {
                    outcome.succeeded += 1
                    outcome.details.append("启动 \(item.appName)")
                    if settings.restoreWindowLayout, let frame = item.windowFrame {
                        pendingRestores.append((item, frame))
                    }
                } else {
                    outcome.failed += 1
                    outcome.warnings.append("找不到应用：\(item.appName)")
                }

            default:
                outcome.skipped += 1
            }
        }

        // Open batched local-path documents per app (launches/activates the target app with all its tabs at once)
        for key in docBatchOrder {
            guard let batch = docBatchesByApp[key], !batch.entries.isEmpty else { continue }
            let urls = batch.entries.map(\.url)
            let ok = await AppLauncherHelper.openURLs(urls, withAppBundleID: batch.bundleID, activates: true)
            if ok {
                outcome.succeeded += batch.entries.count
                if batch.entries.count == 1 {
                    outcome.details.append("\(batch.appName)：打开 \(batch.entries[0].item.title)")
                } else {
                    outcome.details.append("\(batch.appName)：打开 \(batch.entries.count) 个文档")
                }
                if settings.restoreWindowLayout {
                    for entry in batch.entries {
                        if let frame = entry.item.windowFrame {
                            pendingRestores.append((entry.item, frame))
                        }
                    }
                }
            } else {
                outcome.failed += batch.entries.count
                for entry in batch.entries {
                    outcome.warnings.append("无法在 \(batch.appName) 中打开 \(entry.item.title)")
                }
            }
        }

        // Concurrently reposition restored document/IDE/app windows
        if !pendingRestores.isEmpty {
            await withTaskGroup(of: Void.self) { group in
                for entry in pendingRestores {
                    let item = entry.item
                    let frame = entry.frame
                    group.addTask {
                        switch item.kind {
                        case .document, .codeWorkspace:
                            let rawTarget = item.target.trimmingCharacters(in: .whitespacesAndNewlines)
                            if rawTarget.isEmpty {
                                let normTab = AccessibilityHelper.normalizeDocumentMatchKey(item.metadata["tabTitle"] ?? item.title)
                                _ = await AccessibilityHelper.applyWindowFrameWithRetry(
                                    bundleID: item.appBundleID,
                                    frame: frame,
                                    matching: { win in
                                        let normWin = AccessibilityHelper.normalizeDocumentMatchKey(win.title)
                                        return (!normTab.isEmpty && normWin.contains(normTab)) || win.index == 0
                                    },
                                    initialDelaySeconds: 0.35,
                                    timeoutSeconds: 6.5
                                )
                            } else {
                                let targetPath = URLNormalizer.normalizeFilePath(rawTarget)
                                let baseName = URL(fileURLWithPath: targetPath).lastPathComponent.lowercased()
                                let stem = URL(fileURLWithPath: targetPath).deletingPathExtension().lastPathComponent.lowercased()
                                _ = await AccessibilityHelper.applyWindowFrameWithRetry(
                                    bundleID: item.appBundleID,
                                    frame: frame,
                                    matching: { win in
                                        if let doc = win.documentPath, URLNormalizer.normalizeFilePath(doc) == targetPath {
                                            return true
                                        }
                                        let lowerTitle = win.title.lowercased()
                                        return (!baseName.isEmpty && lowerTitle.contains(baseName))
                                            || (!stem.isEmpty && stem.count >= 2 && lowerTitle.contains(stem))
                                    },
                                    initialDelaySeconds: 0.35,
                                    timeoutSeconds: 6.5
                                )
                            }

                        case .deepLink:
                            let vaultName = (item.metadata["vaultName"] ?? item.title).lowercased()
                            _ = await AccessibilityHelper.applyWindowFrameWithRetry(
                                bundleID: item.appBundleID,
                                frame: frame,
                                matching: { win in
                                    win.title.lowercased().contains(vaultName) || win.index == 0
                                },
                                initialDelaySeconds: 0.35,
                                timeoutSeconds: 6.0
                            )

                        case .app:
                            _ = await AccessibilityHelper.applyWindowFrameWithRetry(
                                bundleID: item.appBundleID,
                                frame: frame,
                                matching: { $0.index == 0 },
                                initialDelaySeconds: 0.35,
                                timeoutSeconds: 5.5
                            )

                        default:
                            break
                        }
                    }
                }
            }
        }

        return outcome
    }

    /// Restores a cloud or container-sandboxed document (e.g. WPS Cloud `.xlsx`/`.docx` whose local path
    /// was not readable) using: (1) already-open Window menu check, (2) saved/queried cloud URL or local path,
    /// and (3) macOS Accessibility `文件 (File) -> 打开最近使用 / 最近打开` menu trigger with startup retry.
    private func openVirtualOrCloudDocument(
        item: WorkspaceItem,
        settings: AppSettings,
        pendingRestores: inout [(item: WorkspaceItem, frame: WindowFrame)],
        outcome: inout AdapterActionOutcome
    ) async {
        let lookupTitle = (item.metadata["tabTitle"] ?? item.title).trimmingCharacters(in: .whitespacesAndNewlines)
        let targetNorm = AccessibilityHelper.normalizeDocumentMatchKey(lookupTitle)
        let targetStem = AccessibilityHelper.normalizeDocumentMatchKey(
            URL(fileURLWithPath: AccessibilityHelper.cleanWindowMenuDocumentTitle(lookupTitle))
                .deletingPathExtension()
                .lastPathComponent
        )

        func isAlreadyOpenInWindowMenu(pid: pid_t) -> Bool {
            guard !targetNorm.isEmpty else { return false }
            let openDocs = AccessibilityHelper.discoverWindowMenuDocuments(for: pid)
            return openDocs.contains { doc in
                let norm = AccessibilityHelper.normalizeDocumentMatchKey(doc)
                if norm == targetNorm || norm.contains(targetNorm) || targetNorm.contains(norm) {
                    return true
                }
                return targetStem.count >= 4 && norm.contains(targetStem)
            }
        }

        // 1. If the app is already running and this document tab is already open, simply reveal/activate without duplicating
        if let runningApp = AppLauncherHelper.runningApplication(forBundleID: item.appBundleID),
           isAlreadyOpenInWindowMenu(pid: runningApp.processIdentifier) {
            _ = AccessibilityHelper.revealExistingWindows(
                for: runningApp.processIdentifier,
                restoreFrame: settings.restoreWindowLayout ? item.windowFrame : nil,
                matching: { _ in true }
            )
            runningApp.activate()
            outcome.succeeded += 1
            outcome.details.append("\(item.appName)：唤回 \(item.title)")
            return
        }

        // 2. If a direct WPS native cloud URL (`ksoqing://...`) or web URL (`https://...`) was recorded, open directly
        if let cloudURLStr = item.metadata["cloudURL"],
           let cloudURL = URL(string: cloudURLStr),
           NSWorkspace.shared.open(cloudURL) {
            try? await Task.sleep(nanoseconds: 250_000_000)
            outcome.succeeded += 1
            outcome.details.append("\(item.appName)：打开云文档 \(item.title)")
            if settings.restoreWindowLayout, let frame = item.windowFrame {
                pendingRestores.append((item, frame))
            }
            return
        }

        // 3. Query WPS official App Group XML caches (`startpagerecent.xml` / `recentlocalfile.xml`)
        //    and SQLite databases for `ksoqing://type=open&fileid=...` or local path (zero UI clicking!)
        if item.appBundleID == Self.wpsBundleID,
           let dbTarget = DocumentPathResolver.queryWPSCloudOrRecentTarget(forTabTitle: lookupTitle) {
            if (dbTarget.hasPrefix("ksoqing://") || dbTarget.hasPrefix("https://") || dbTarget.hasPrefix("http://")),
               let url = URL(string: dbTarget),
               NSWorkspace.shared.open(url) {
                try? await Task.sleep(nanoseconds: 250_000_000)
                outcome.succeeded += 1
                outcome.details.append("\(item.appName)：打开云文档 \(item.title)")
                if settings.restoreWindowLayout, let frame = item.windowFrame {
                    pendingRestores.append((item, frame))
                }
                return
            }
            if dbTarget.hasPrefix("/") {
                let ok = await AppLauncherHelper.openURLs([URL(fileURLWithPath: dbTarget)], withAppBundleID: item.appBundleID)
                if ok {
                    outcome.succeeded += 1
                    outcome.details.append("\(item.appName)：打开 \(item.title)")
                    if settings.restoreWindowLayout, let frame = item.windowFrame {
                        pendingRestores.append((item, frame))
                    }
                    return
                }
            }
        }

        // 4. Non-intrusive fallback: ensure app is running, check if session already restored the tab,
        //    and try ONE strictly-silent read of File -> Open Recent (NEVER clicks the top-left File menu bar!)
        let wasAlreadyRunning = (AppLauncherHelper.runningApplication(forBundleID: item.appBundleID) != nil)
        if !wasAlreadyRunning {
            _ = await AppLauncherHelper.openApplication(bundleID: item.appBundleID)
            for _ in 0..<8 {
                try? await Task.sleep(nanoseconds: 250_000_000)
                if let runningApp = AppLauncherHelper.runningApplication(forBundleID: item.appBundleID) {
                    let pid = runningApp.processIdentifier
                    if isAlreadyOpenInWindowMenu(pid: pid) {
                        _ = AccessibilityHelper.revealExistingWindows(
                            for: pid,
                            restoreFrame: settings.restoreWindowLayout ? item.windowFrame : nil,
                            matching: { _ in true }
                        )
                        outcome.succeeded += 1
                        outcome.details.append("\(item.appName)：唤回 \(item.title)")
                        return
                    }
                    if !AccessibilityHelper.listWindows(for: pid).isEmpty {
                        break
                    }
                }
            }
        }

        if let runningApp = AppLauncherHelper.runningApplication(forBundleID: item.appBundleID) {
            let pid = runningApp.processIdentifier
            if isAlreadyOpenInWindowMenu(pid: pid) {
                _ = AccessibilityHelper.revealExistingWindows(
                    for: pid,
                    restoreFrame: settings.restoreWindowLayout ? item.windowFrame : nil,
                    matching: { _ in true }
                )
                runningApp.activate()
                outcome.succeeded += 1
                outcome.details.append("\(item.appName)：唤回 \(item.title)")
                return
            }
            if AccessibilityHelper.openDocumentFromFileRecentMenu(for: pid, matchingTitle: lookupTitle) {
                try? await Task.sleep(nanoseconds: 300_000_000)
                outcome.succeeded += 1
                outcome.details.append("\(item.appName)：从最近文档恢复 \(item.title)")
                if settings.restoreWindowLayout, let frame = item.windowFrame {
                    pendingRestores.append((item, frame))
                }
                return
            }
        }

        outcome.failed += 1
        if item.appBundleID == Self.wpsBundleID {
            outcome.warnings.append("无法直接定位 WPS 云文档「\(item.title)」：请在「设置 → 系统权限」开启「完全磁盘访问权限」（或在系统弹窗中允许访问其他 App 数据），开启后将通过 WPS 原生协议一键直开云文档。")
        } else {
            outcome.warnings.append("未能自动恢复 \(item.appName) 文档「\(item.title)」。")
        }
    }

    public func close(
        items: [WorkspaceItem],
        runningApps: [RunningAppInfo],
        mode: WorkspaceCloseMode,
        settings: AppSettings
    ) async -> AdapterActionOutcome {
        var outcome = AdapterActionOutcome()
        let runningMap = Dictionary(uniqueKeysWithValues: runningApps.map { ($0.bundleID.lowercased(), $0) })

        if mode == .hideWindows {
            let grouped = Dictionary(grouping: items, by: { $0.appBundleID.lowercased() })
            for (lowerBID, groupItems) in grouped {
                guard let running = runningMap[lowerBID] else {
                    outcome.skipped += groupItems.count
                    continue
                }
                let hasWholeAppItem = groupItems.contains {
                    $0.kind == .app && ($0.metadata["windowTitle"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }
                if hasWholeAppItem || !AccessibilityHelper.isGranted(prompt: false) {
                    if let nsApp = NSRunningApplication(processIdentifier: running.pid), nsApp.hide() {
                        outcome.succeeded += groupItems.count
                        outcome.details.append("隐藏 \(running.name)")
                    } else {
                        outcome.skipped += groupItems.count
                    }
                    continue
                }

                let res = AccessibilityHelper.minimizeWindows(for: running.pid) { win in
                    groupItems.contains { item in
                        if item.kind == .app {
                            let savedTitle = (item.metadata["windowTitle"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                            return !savedTitle.isEmpty && win.title.lowercased().contains(savedTitle)
                        }
                        let rawTarget = item.target.trimmingCharacters(in: .whitespacesAndNewlines)
                        let targetPath = (item.kind == .deepLink || rawTarget.isEmpty) ? "" : URLNormalizer.normalizeFilePath(rawTarget)
                        let displayRef: String
                        if item.kind == .deepLink {
                            displayRef = item.metadata["vaultName"] ?? item.title
                        } else if targetPath.isEmpty {
                            displayRef = item.metadata["tabTitle"] ?? item.title
                        } else {
                            displayRef = URL(fileURLWithPath: targetPath).lastPathComponent
                        }
                        let baseName = displayRef.lowercased()
                        let stem = item.kind == .deepLink
                            ? baseName
                            : URL(fileURLWithPath: displayRef).deletingPathExtension().lastPathComponent.lowercased()
                        if !targetPath.isEmpty, let doc = win.documentPath, URLNormalizer.normalizeFilePath(doc) == targetPath {
                            return true
                        }
                        let lowerTitle = win.title.lowercased()
                        let normWin = AccessibilityHelper.normalizeDocumentMatchKey(win.title)
                        let normRef = AccessibilityHelper.normalizeDocumentMatchKey(displayRef)
                        return (!baseName.isEmpty && lowerTitle.contains(baseName))
                            || (!stem.isEmpty && stem.count >= 2 && lowerTitle.contains(stem))
                            || (!normRef.isEmpty && normWin.contains(normRef))
                    }
                }
                if res.minimized > 0 {
                    outcome.succeeded += res.minimized
                    outcome.details.append("隐藏 \(running.name)（\(res.minimized) 个窗口）")
                } else {
                    outcome.skipped += groupItems.count
                }
            }
            return outcome
        }

        var closedPDFExpertPIDs = Set<pid_t>()

        for item in items {
            guard let running = runningMap[item.appBundleID.lowercased()] else {
                outcome.skipped += 1
                continue
            }

            // 1. Office specialized AppleScript close (saving ask)
            if item.kind == .document && [Self.wordBundleID, Self.excelBundleID, Self.pptBundleID].contains(item.appBundleID) {
                let closed = await closeOfficeDocument(item: item)
                if closed {
                    outcome.succeeded += 1
                    outcome.details.append("\(item.appName)：关闭 \(item.title)")
                    continue
                }
            }

            // 2. Document / JetBrains / Obsidian window-level (or tab-level) close via Accessibility
            if item.kind == .document || item.kind == .codeWorkspace || item.kind == .deepLink {
                if AccessibilityHelper.isGranted(prompt: false) {
                    // For multi-tab apps (WPS Office, PDF Expert, Preview tabs), try closing the specific tab first
                    let isPDFExpert = Self.isPDFExpert(item.appBundleID)
                    let needsTopBarScan = (item.appBundleID == Self.wpsBundleID) || isPDFExpert
                    if let tabTitle = item.metadata["tabTitle"], !tabTitle.isEmpty {
                        if AccessibilityHelper.closeWindowTab(
                            for: running.pid,
                            matchingTitle: tabTitle,
                            includeTopBarScan: needsTopBarScan
                        ) {
                            if isPDFExpert { closedPDFExpertPIDs.insert(running.pid) }
                            outcome.succeeded += 1
                            outcome.details.append("\(item.appName)：关闭标签页「\(item.title)」")
                            continue
                        }
                    }

                    let rawTarget = item.target.trimmingCharacters(in: .whitespacesAndNewlines)
                    let targetPath = (item.kind == .deepLink || rawTarget.isEmpty) ? "" : URLNormalizer.normalizeFilePath(rawTarget)
                    let displayRef: String
                    if item.kind == .deepLink {
                        displayRef = item.metadata["vaultName"] ?? item.title
                    } else if targetPath.isEmpty {
                        displayRef = item.metadata["tabTitle"] ?? item.title
                    } else {
                        displayRef = URL(fileURLWithPath: targetPath).lastPathComponent
                    }
                    let baseName = displayRef.lowercased()
                    let stem = item.kind == .deepLink
                        ? baseName
                        : URL(fileURLWithPath: displayRef).deletingPathExtension().lastPathComponent.lowercased()
                    let normRef = AccessibilityHelper.normalizeDocumentMatchKey(displayRef)

                    let closedCount = AccessibilityHelper.closeWindows(for: running.pid) { win in
                        if !targetPath.isEmpty, let doc = win.documentPath, URLNormalizer.normalizeFilePath(doc) == targetPath {
                            return true
                        }
                        let lowerTitle = win.title.lowercased()
                        let normWin = AccessibilityHelper.normalizeDocumentMatchKey(win.title)
                        return (!baseName.isEmpty && lowerTitle.contains(baseName))
                            || (!stem.isEmpty && stem.count >= 2 && lowerTitle.contains(stem))
                            || (!normRef.isEmpty && normWin.contains(normRef))
                    }
                    if closedCount > 0 {
                        if isPDFExpert { closedPDFExpertPIDs.insert(running.pid) }
                        outcome.succeeded += closedCount
                        outcome.details.append("\(item.appName)：关闭 \(item.title)")
                    } else {
                        outcome.skipped += 1
                    }
                } else {
                    outcome.skipped += 1
                    outcome.warnings.append("关闭 \(item.appName) 文档窗口需要「辅助功能」权限。")
                }
                continue
            }

            // 3. Generic app / per-window / WPS cloud-tab item close
            if item.kind == .app {
                let isWPS = (item.appBundleID == Self.wpsBundleID)
                if let tabTitle = item.metadata["tabTitle"], !tabTitle.isEmpty, AccessibilityHelper.isGranted(prompt: false) {
                    if AccessibilityHelper.closeWindowTab(for: running.pid, matchingTitle: tabTitle, includeTopBarScan: isWPS) {
                        outcome.succeeded += 1
                        outcome.details.append("\(item.appName)：关闭标签页「\(item.title)」")
                        continue
                    }
                }
                let savedWinTitle = (item.metadata["windowTitle"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if !savedWinTitle.isEmpty && AccessibilityHelper.isGranted(prompt: false) {
                    let closedCount = AccessibilityHelper.closeWindows(for: running.pid) { win in
                        win.title.lowercased().contains(savedWinTitle)
                    }
                    if closedCount > 0 {
                        outcome.succeeded += closedCount
                        outcome.details.append("\(item.appName)：关闭窗口「\(item.title)」")
                    } else {
                        outcome.skipped += 1
                    }
                    continue
                }
                if settings.quitAppOnlyItemsOnClose {
                    if let nsApp = NSRunningApplication(processIdentifier: running.pid), nsApp.terminate() {
                        outcome.succeeded += 1
                        outcome.details.append("退出 \(item.appName)")
                    } else {
                        outcome.skipped += 1
                    }
                } else if AccessibilityHelper.isGranted(prompt: false) {
                    let closedCount = AccessibilityHelper.closeWindows(for: running.pid) { _ in true }
                    if closedCount > 0 {
                        outcome.succeeded += 1
                        outcome.details.append("\(item.appName)：关闭 \(closedCount) 个窗口")
                    } else if let nsApp = NSRunningApplication(processIdentifier: running.pid), nsApp.terminate() {
                        outcome.succeeded += 1
                        outcome.details.append("退出 \(item.appName)")
                    } else {
                        outcome.skipped += 1
                    }
                } else {
                    if let nsApp = NSRunningApplication(processIdentifier: running.pid), nsApp.terminate() {
                        outcome.succeeded += 1
                        outcome.details.append("退出 \(item.appName)")
                    } else {
                        outcome.skipped += 1
                    }
                }
            }
        }

        // PDF Expert keeps a blank Start/Welcome window on screen after its last PDF tab closes.
        // If NO other PDF documents remain open in that PDF Expert process, close the leftover empty window cleanly.
        if !closedPDFExpertPIDs.isEmpty && AccessibilityHelper.isGranted(prompt: false) {
            try? await Task.sleep(nanoseconds: 250_000_000)
            for pid in closedPDFExpertPIDs {
                let remainingPDFs = await DocumentPathResolver.openDocumentsFromProcesses(
                    rootPID: pid,
                    includeChildProcesses: false
                ).filter { URL(fileURLWithPath: $0).pathExtension.lowercased() == "pdf" }
                if remainingPDFs.isEmpty {
                    _ = AccessibilityHelper.closeWindows(for: pid) { _ in true }
                }
            }
        }

        return outcome
    }

    public func detectQuitConflicts(
        items: [WorkspaceItem],
        runningApps: [RunningAppInfo],
        settings: AppSettings
    ) async -> [QuitAppConflict] {
        let runningMap = Dictionary(uniqueKeysWithValues: runningApps.map { ($0.bundleID.lowercased(), $0) })
        let grouped = Dictionary(grouping: items, by: { $0.appBundleID.lowercased() })
        let axGranted = AccessibilityHelper.isGranted(prompt: false)
        let cgCounts = axGranted ? [:] : AccessibilityHelper.onScreenWindowCountsByPID()
        var conflicts: [QuitAppConflict] = []

        for (lowerBID, groupItems) in grouped {
            guard lowerBID != FinderAdapter.finderBundleID.lowercased(),
                  lowerBID != "com.desksnap.app",
                  let running = runningMap[lowerBID] else { continue }

            // Special multi-tab conflict check for WPS Office & PDF Expert
            if lowerBID == Self.wpsBundleID.lowercased() || Self.isPDFExpert(lowerBID) {
                let liveTabs = lowerBID == Self.wpsBundleID.lowercased()
                    ? await captureWPSOffice(app: running, axGranted: axGranted)
                    : await capturePDFExpert(app: running, axGranted: axGranted)
                let targetKeys = Set(groupItems.map(\.dedupKey))
                let targetNames = Set(groupItems.map { AccessibilityHelper.normalizeDocumentMatchKey($0.metadata["tabTitle"] ?? $0.title) })
                let unrelated = liveTabs.filter { live in
                    let liveNorm = AccessibilityHelper.normalizeDocumentMatchKey(live.metadata["tabTitle"] ?? live.title)
                    return !targetKeys.contains(live.dedupKey) && !targetNames.contains(liveNorm)
                }
                if !unrelated.isEmpty {
                    conflicts.append(QuitAppConflict(
                        bundleID: running.bundleID,
                        appName: running.name,
                        workspaceItemCount: groupItems.count,
                        unrelatedCount: unrelated.count,
                        unitName: "个文档标签",
                        unrelatedSampleTitles: unrelated.prefix(3).map(\.title)
                    ))
                }
                continue
            }

            // If user included a whole-app item (no specific windowTitle), the whole app belongs to this workspace
            let hasWholeAppItem = groupItems.contains {
                $0.kind == .app && ($0.metadata["windowTitle"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            if hasWholeAppItem { continue }

            if axGranted {
                let liveWins = AccessibilityHelper.listWindows(for: running.pid)
                let unrelated = liveWins.filter { win in
                    let matchesAny = groupItems.contains { item in
                        if item.kind == .app {
                            let savedTitle = (item.metadata["windowTitle"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                            return !savedTitle.isEmpty && win.title.lowercased().contains(savedTitle)
                        }
                        let rawTarget = item.target.trimmingCharacters(in: .whitespacesAndNewlines)
                        let targetPath = (item.kind == .deepLink || rawTarget.isEmpty) ? "" : URLNormalizer.normalizeFilePath(rawTarget)
                        let displayRef: String
                        if item.kind == .deepLink {
                            displayRef = item.metadata["vaultName"] ?? item.title
                        } else if targetPath.isEmpty {
                            displayRef = item.metadata["tabTitle"] ?? item.title
                        } else {
                            displayRef = URL(fileURLWithPath: targetPath).lastPathComponent
                        }
                        let baseName = displayRef.lowercased()
                        let stem = item.kind == .deepLink
                            ? baseName
                            : URL(fileURLWithPath: displayRef).deletingPathExtension().lastPathComponent.lowercased()
                        if !targetPath.isEmpty, let doc = win.documentPath, URLNormalizer.normalizeFilePath(doc) == targetPath {
                            return true
                        }
                        let lowerTitle = win.title.lowercased()
                        let normWin = AccessibilityHelper.normalizeDocumentMatchKey(win.title)
                        let normRef = AccessibilityHelper.normalizeDocumentMatchKey(displayRef)
                        return (!baseName.isEmpty && lowerTitle.contains(baseName))
                            || (!stem.isEmpty && stem.count >= 2 && lowerTitle.contains(stem))
                            || (!normRef.isEmpty && normWin.contains(normRef))
                    }
                    return !matchesAny
                }
                if !unrelated.isEmpty {
                    let samples = unrelated.prefix(3).compactMap {
                        let t = $0.title.trimmingCharacters(in: .whitespacesAndNewlines)
                        return t.isEmpty ? nil : t
                    }
                    conflicts.append(QuitAppConflict(
                        bundleID: running.bundleID,
                        appName: running.name,
                        workspaceItemCount: groupItems.count,
                        unrelatedCount: unrelated.count,
                        unitName: "个窗口",
                        unrelatedSampleTitles: samples
                    ))
                }
            } else if let visibleCount = cgCounts[running.pid], visibleCount > groupItems.count {
                conflicts.append(QuitAppConflict(
                    bundleID: running.bundleID,
                    appName: running.name,
                    workspaceItemCount: groupItems.count,
                    unrelatedCount: visibleCount - groupItems.count,
                    unitName: "个窗口"
                ))
            }
        }
        return conflicts
    }

    // MARK: - PDF Expert Multi-Tab Fast Capture

    private func capturePDFExpert(app: RunningAppInfo, axGranted: Bool) async -> [WorkspaceItem] {
        // PDF Expert holds live file descriptors for EVERY open PDF tab in its main process (~25ms via `lsof`),
        // even for background tabs that are not reflected in the active window title.
        async let lsofTask = DocumentPathResolver.openDocumentsFromProcesses(
            rootPID: app.pid,
            includeChildProcesses: false
        )

        let axWindows = axGranted ? AccessibilityHelper.listWindows(for: app.pid) : []
        let menuDocTitles = axGranted ? AccessibilityHelper.discoverWindowMenuDocuments(for: app.pid) : []
        let lsofPaths = await lsofTask
        let primaryFrame = axWindows.first?.frame

        func matchedWindowMeta(for path: String) -> (group: Int, title: String, frame: WindowFrame?) {
            let fileName = URL(fileURLWithPath: path).lastPathComponent
            let stem = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            let normName = AccessibilityHelper.normalizeDocumentMatchKey(fileName)
            let normStem = AccessibilityHelper.normalizeDocumentMatchKey(stem)

            for (idx, win) in axWindows.enumerated() {
                if let doc = win.documentPath, URLNormalizer.normalizeFilePath(doc) == path {
                    return (idx + 1, win.title, win.frame ?? primaryFrame)
                }
                let normWin = AccessibilityHelper.normalizeDocumentMatchKey(win.title)
                if !normWin.isEmpty && (normWin == normName || normWin == normStem || normWin.contains(normName) || (normStem.count >= 2 && normWin.contains(normStem))) {
                    return (idx + 1, win.title, win.frame ?? primaryFrame)
                }
            }
            return (1, axWindows.first?.title ?? fileName, primaryFrame)
        }

        var items: [WorkspaceItem] = []
        var seenPaths = Set<String>()
        var seenTitleKeys = Set<String>()

        // 1. Primary ground truth: every live open PDF document FD in PDF Expert
        for path in lsofPaths {
            guard URL(fileURLWithPath: path).pathExtension.lowercased() == "pdf",
                  FileManager.default.fileExists(atPath: path),
                  seenPaths.insert(path).inserted else { continue }
            let fileName = URL(fileURLWithPath: path).lastPathComponent
            let stem = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            seenTitleKeys.insert(AccessibilityHelper.normalizeDocumentMatchKey(fileName))
            seenTitleKeys.insert(AccessibilityHelper.normalizeDocumentMatchKey(stem))

            let meta = matchedWindowMeta(for: path)
            items.append(WorkspaceItem(
                kind: .document,
                title: fileName,
                subtitle: URLNormalizer.abbreviateHome(path),
                target: path,
                appBundleID: app.bundleID,
                appName: app.name,
                windowFrame: meta.frame,
                metadata: [
                    "windowGroup": "\(meta.group)",
                    "tabTitle": fileName,
                    "windowTitle": meta.title
                ]
            ))
        }

        // 2. Fallback for any AX window or Window-menu document not holding an open FD
        let fallbackTitles: [(title: String, docPath: String?, group: Int, frame: WindowFrame?)] =
            axWindows.enumerated().map { ($0.element.title, $0.element.documentPath, $0.offset + 1, $0.element.frame) }
            + menuDocTitles.map { ($0, nil, 1, primaryFrame) }

        let unresolvedTitles = fallbackTitles.filter { entry in
            let clean = AccessibilityHelper.cleanWindowMenuDocumentTitle(entry.title)
            let key = AccessibilityHelper.normalizeDocumentMatchKey(clean)
            guard !key.isEmpty, key != "pdfexpert", key != "home", key != "首页", key != "recents", key != "最近" else {
                return false
            }
            return !seenTitleKeys.contains(key)
        }

        if !unresolvedTitles.isEmpty {
            let logPaths = DocumentPathResolver.discoverPDFExpertKnownDocumentPaths()
            let knownPaths = lsofPaths + logPaths
            for entry in unresolvedTitles {
                let clean = AccessibilityHelper.cleanWindowMenuDocumentTitle(entry.title)
                let key = AccessibilityHelper.normalizeDocumentMatchKey(clean)
                guard seenTitleKeys.insert(key).inserted else { continue }

                var resolved: String? = entry.docPath.flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }
                if resolved == nil {
                    resolved = await DocumentPathResolver.resolveLocalPath(
                        forTabTitle: clean,
                        helpText: nil,
                        knownPaths: knownPaths
                    )
                }
                if resolved == nil && !clean.lowercased().hasSuffix(".pdf") {
                    resolved = await DocumentPathResolver.resolveLocalPath(
                        forTabTitle: "\(clean).pdf",
                        helpText: nil,
                        knownPaths: knownPaths
                    )
                }
                if let path = resolved, FileManager.default.fileExists(atPath: path), seenPaths.insert(path).inserted {
                    let fileName = URL(fileURLWithPath: path).lastPathComponent
                    items.append(WorkspaceItem(
                        kind: .document,
                        title: fileName,
                        subtitle: URLNormalizer.abbreviateHome(path),
                        target: path,
                        appBundleID: app.bundleID,
                        appName: app.name,
                        windowFrame: entry.frame ?? primaryFrame,
                        metadata: [
                            "windowGroup": "\(entry.group)",
                            "tabTitle": fileName,
                            "windowTitle": entry.title
                        ]
                    ))
                }
            }
        }

        return items
    }

    // MARK: - WPS Office Multi-Tab Fast Capture

    private func captureWPSOffice(app: RunningAppInfo, axGranted: Bool) async -> [WorkspaceItem] {
        // Run fast sources concurrently:
        // 1) Single-PID `lsof` (~35ms, skips 7 Chromium/CEF helper processes)
        // 2) macOS Menu Bar "窗口" menu (~3ms) + AX window frames (~3ms)
        async let lsofTask = DocumentPathResolver.openDocumentsFromProcesses(
            rootPID: app.pid,
            includeChildProcesses: false
        )

        let axWindows = axGranted ? AccessibilityHelper.listWindows(for: app.pid) : []
        let menuDocTitles = axGranted ? AccessibilityHelper.discoverWindowMenuDocuments(for: app.pid) : []
        // Only fall back to expensive Qt top-bar AX BFS if the fast Window menu returned nothing
        let axTabs = (axGranted && menuDocTitles.isEmpty)
            ? AccessibilityHelper.discoverWindowTabs(for: app.pid, includeTopBarScan: true)
            : []

        let lsofPaths = await lsofTask
        let knownPaths = lsofPaths
        let primaryFrame = axWindows.first?.frame

        var fullReferenceNames: [String] = axWindows
            .map { $0.title.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        fullReferenceNames.append(contentsOf: menuDocTitles)
        fullReferenceNames.append(contentsOf: knownPaths.map { URL(fileURLWithPath: $0).lastPathComponent })

        func promoteTitle(_ raw: String) -> String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasSuffix("…") || trimmed.hasSuffix("...") {
                let prefix = trimmed
                    .replacingOccurrences(of: "…", with: "")
                    .replacingOccurrences(of: "...", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if prefix.count >= 4,
                   let full = fullReferenceNames.first(where: { $0.hasPrefix(prefix) }) {
                    return full
                }
            }
            return trimmed
        }

        func formatWPSSubtitle(forPath path: String) -> String {
            if path.contains("WPS Cloud Files") {
                return "WPS 云文档（本地缓存）"
            }
            return URLNormalizer.abbreviateHome(path)
        }

        func canonicalNameKey(_ name: String) -> String {
            AccessibilityHelper.cleanWindowMenuDocumentTitle(name)
                .replacingOccurrences(of: " ", with: "")
                .lowercased()
        }

        // Collect raw entries in priority order and deduplicate BEFORE running parallel path resolution
        struct RawEntry: Sendable {
            let title: String
            let helpText: String?
            let windowIndex: Int
            let windowTitle: String
            let frame: WindowFrame?
            let directPath: String?
        }

        var entries: [RawEntry] = []
        var seenKeys = Set<String>()

        for menuTitle in menuDocTitles {
            let clean = promoteTitle(AccessibilityHelper.cleanWindowMenuDocumentTitle(menuTitle))
            let key = canonicalNameKey(clean)
            if !key.isEmpty && seenKeys.insert(key).inserted {
                entries.append(RawEntry(title: clean, helpText: nil, windowIndex: 1, windowTitle: clean, frame: primaryFrame, directPath: nil))
            }
        }
        for tab in axTabs {
            let clean = promoteTitle(AccessibilityHelper.cleanWindowMenuDocumentTitle(tab.title))
            let key = canonicalNameKey(clean)
            if !key.isEmpty && seenKeys.insert(key).inserted {
                entries.append(RawEntry(title: clean, helpText: tab.helpText, windowIndex: tab.windowIndex, windowTitle: tab.windowTitle, frame: tab.windowFrame ?? primaryFrame, directPath: nil))
            }
        }
        for path in lsofPaths {
            let fileName = URL(fileURLWithPath: path).lastPathComponent
            let key = canonicalNameKey(fileName)
            if !key.isEmpty && seenKeys.insert(key).inserted {
                entries.append(RawEntry(title: fileName, helpText: nil, windowIndex: 1, windowTitle: fileName, frame: primaryFrame, directPath: path))
            }
        }
        for (idx, win) in axWindows.enumerated() {
            let clean = AccessibilityHelper.cleanWindowMenuDocumentTitle(win.title)
            let key = canonicalNameKey(clean)
            if !key.isEmpty && seenKeys.insert(key).inserted {
                entries.append(RawEntry(title: clean, helpText: win.documentPath, windowIndex: idx + 1, windowTitle: win.title, frame: win.frame, directPath: nil))
            }
        }

        // Resolve local file paths or WPS SQLite cloud targets concurrently across all entries
        let resolvedResults: [(Int, String?)] = await withTaskGroup(of: (Int, String?).self) { group in
            for (idx, entry) in entries.enumerated() {
                group.addTask {
                    if let direct = entry.directPath {
                        return (idx, direct)
                    }
                    if let path = await DocumentPathResolver.resolveLocalPath(
                        forTabTitle: entry.title,
                        helpText: entry.helpText,
                        knownPaths: knownPaths
                    ) {
                        return (idx, path)
                    }
                    let dbHit = DocumentPathResolver.queryWPSCloudOrRecentTarget(forTabTitle: entry.title)
                    return (idx, dbHit)
                }
            }
            var out: [(Int, String?)] = []
            for await r in group { out.append(r) }
            return out.sorted { $0.0 < $1.0 }
        }

        var items: [WorkspaceItem] = []
        var seenPaths = Set<String>()
        for (idx, resolvedTarget) in resolvedResults {
            let entry = entries[idx]
            if let path = resolvedTarget, path.hasPrefix("/"), seenPaths.insert(path).inserted {
                let fileName = URL(fileURLWithPath: path).lastPathComponent
                items.append(WorkspaceItem(
                    kind: .document,
                    title: fileName,
                    subtitle: formatWPSSubtitle(forPath: path),
                    target: path,
                    appBundleID: app.bundleID,
                    appName: app.name,
                    windowFrame: entry.frame ?? primaryFrame,
                    metadata: [
                        "windowGroup": "\(entry.windowIndex)",
                        "tabTitle": fileName,
                        "windowTitle": entry.windowTitle
                    ]
                ))
            } else if let cloudURL = resolvedTarget,
                      (cloudURL.hasPrefix("ksoqing://") || cloudURL.hasPrefix("https://") || cloudURL.hasPrefix("http://")) {
                items.append(WorkspaceItem(
                    kind: .document,
                    title: entry.title,
                    subtitle: cloudURL.hasPrefix("ksoqing://") ? "WPS 云文档（原生直连）" : "WPS 云文档（在线链接）",
                    target: "",
                    appBundleID: app.bundleID,
                    appName: app.name,
                    windowFrame: entry.frame ?? primaryFrame,
                    metadata: [
                        "windowGroup": "\(entry.windowIndex)",
                        "tabTitle": entry.title,
                        "windowTitle": entry.title,
                        "cloudURL": cloudURL
                    ]
                ))
            } else {
                // Keep ALL WPS files categorized as `.document` (never `.app`)
                items.append(WorkspaceItem(
                    kind: .document,
                    title: entry.title,
                    subtitle: "WPS 云文档（授予应用数据 / 完全磁盘访问权限可一键恢复）",
                    target: "",
                    appBundleID: app.bundleID,
                    appName: app.name,
                    windowFrame: entry.frame ?? primaryFrame,
                    metadata: [
                        "windowGroup": "\(entry.windowIndex)",
                        "tabTitle": entry.title,
                        "windowTitle": entry.title
                    ]
                ))
            }
        }

        return items
    }

    // MARK: - Office & Preview AppleScript

    private func captureOfficeOrPreview(app: RunningAppInfo, axGranted: Bool) async -> [WorkspaceItem]? {
        let script: String
        switch app.bundleID {
        case Self.wordBundleID:
            script = """
            set rowSep to "\(Self.rowSep)"
            set outRows to {}
            tell application id "\(Self.wordBundleID)"
                repeat with d in documents
                    try
                        set p to full name of d
                        if p contains ":" then
                            set p to POSIX path of (p as alias)
                        end if
                        if p starts with "/" then
                            set end of outRows to p
                        end if
                    end try
                end repeat
            end tell
            set AppleScript's text item delimiters to rowSep
            set outText to outRows as text
            set AppleScript's text item delimiters to ""
            return outText
            """
        case Self.excelBundleID:
            script = """
            set rowSep to "\(Self.rowSep)"
            set outRows to {}
            tell application id "\(Self.excelBundleID)"
                repeat with w in workbooks
                    try
                        set p to full name of w
                        if p contains ":" then
                            set p to POSIX path of (p as alias)
                        end if
                        if p starts with "/" then
                            set end of outRows to p
                        end if
                    end try
                end repeat
            end tell
            set AppleScript's text item delimiters to rowSep
            set outText to outRows as text
            set AppleScript's text item delimiters to ""
            return outText
            """
        case Self.pptBundleID:
            script = """
            set rowSep to "\(Self.rowSep)"
            set outRows to {}
            tell application id "\(Self.pptBundleID)"
                repeat with pr in presentations
                    try
                        set p to full name of pr
                        if p contains ":" then
                            set p to POSIX path of (p as alias)
                        end if
                        if p starts with "/" then
                            set end of outRows to p
                        end if
                    end try
                end repeat
            end tell
            set AppleScript's text item delimiters to rowSep
            set outText to outRows as text
            set AppleScript's text item delimiters to ""
            return outText
            """
        case Self.previewBundleID:
            script = """
            set rowSep to "\(Self.rowSep)"
            set outRows to {}
            tell application id "\(Self.previewBundleID)"
                repeat with w in windows
                    try
                        set p to path of document of w
                        if p is not missing value and p starts with "/" then
                            set end of outRows to p
                        end if
                    end try
                end repeat
            end tell
            set AppleScript's text item delimiters to rowSep
            set outText to outRows as text
            set AppleScript's text item delimiters to ""
            return outText
            """
        default:
            return nil
        }

        guard case .success(let text) = await AppleScriptRunner.run(script, timeoutSeconds: 6),
              !text.isEmpty else {
            return nil
        }

        let axWindows = axGranted ? AccessibilityHelper.listWindows(for: app.pid) : []
        var items: [WorkspaceItem] = []
        for rawPath in text.components(separatedBy: Self.rowSep) where !rawPath.isEmpty {
            let normalized = URLNormalizer.normalizeFilePath(rawPath)
            guard FileManager.default.fileExists(atPath: normalized) else { continue }
            let name = URL(fileURLWithPath: normalized).lastPathComponent
            let stem = URL(fileURLWithPath: normalized).deletingPathExtension().lastPathComponent
            let matchedFrame = axWindows.first { win in
                if let doc = win.documentPath, URLNormalizer.normalizeFilePath(doc) == normalized {
                    return true
                }
                return win.title.localizedCaseInsensitiveContains(name)
                    || (stem.count >= 2 && win.title.localizedCaseInsensitiveContains(stem))
            }?.frame
            items.append(WorkspaceItem(
                kind: .document,
                title: name,
                subtitle: URLNormalizer.abbreviateHome(normalized),
                target: normalized,
                appBundleID: app.bundleID,
                appName: app.name,
                windowFrame: matchedFrame
            ))
        }
        return items
    }

    private func closeOfficeDocument(item: WorkspaceItem) async -> Bool {
        let fileName = URL(fileURLWithPath: item.target).lastPathComponent
        let escapedName = AppleScriptRunner.escape(fileName)
        let collection: String
        switch item.appBundleID {
        case Self.wordBundleID: collection = "documents"
        case Self.excelBundleID: collection = "workbooks"
        case Self.pptBundleID: collection = "presentations"
        default: return false
        }

        let script = """
        tell application id "\(AppleScriptRunner.escape(item.appBundleID))"
            repeat with d in \(collection)
                try
                    if (name of d as text) is "\(escapedName)" then
                        close d saving ask
                        return "closed"
                    end if
                end try
            end repeat
        end tell
        return ""
        """
        if case .success(let out) = await AppleScriptRunner.run(script, timeoutSeconds: 8) {
            return out.contains("closed")
        }
        return false
    }

    // MARK: - Obsidian Vaults

    private func captureObsidian(app: RunningAppInfo, axGranted: Bool) -> [WorkspaceItem] {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let configURL = appSupport.appendingPathComponent("obsidian/obsidian.json")
        guard let data = try? Data(contentsOf: configURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let vaults = json["vaults"] as? [String: [String: Any]] else {
            return []
        }

        let axWindows = axGranted ? AccessibilityHelper.listWindows(for: app.pid) : []
        var items: [WorkspaceItem] = []

        for (_, info) in vaults {
            guard let path = info["path"] as? String else { continue }
            let vaultName = URL(fileURLWithPath: path).lastPathComponent
            let isMarkedOpen = (info["open"] as? Bool) ?? false

            let matchedWin = axWindows.first { win in
                win.title.localizedCaseInsensitiveContains(vaultName)
            }
            if (!axWindows.isEmpty && matchedWin != nil) || (axWindows.isEmpty && isMarkedOpen) {
                let encoded = vaultName.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? vaultName
                let deepLink = "obsidian://open?vault=\(encoded)"
                items.append(WorkspaceItem(
                    kind: .deepLink,
                    title: "Obsidian: \(vaultName)",
                    subtitle: URLNormalizer.abbreviateHome(path),
                    target: deepLink,
                    appBundleID: app.bundleID,
                    appName: app.name,
                    windowFrame: matchedWin?.frame,
                    metadata: ["vaultName": vaultName, "vaultPath": path]
                ))
            }
        }
        return items
    }

    // MARK: - JetBrains IDEs (PyCharm, IntelliJ, etc.)

    private func captureJetBrains(app: RunningAppInfo, axGranted: Bool) -> [WorkspaceItem] {
        guard axGranted else { return [] }
        let axWindows = AccessibilityHelper.listWindows(for: app.pid)
        guard !axWindows.isEmpty else { return [] }

        let knownProjects = Self.discoverJetBrainsRecentProjects()
        var items: [WorkspaceItem] = []
        var seen = Set<String>()

        for win in axWindows {
            // JetBrains window title: "<projectName> – <currentFile>" or "<projectName>"
            let projectName = win.title
                .components(separatedBy: " – ").first?
                .components(separatedBy: " - ").first?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !projectName.isEmpty else { continue }

            if let path = knownProjects[projectName.lowercased()],
               FileManager.default.fileExists(atPath: path),
               seen.insert(path).inserted {
                items.append(WorkspaceItem(
                    kind: .codeWorkspace,
                    title: projectName,
                    subtitle: URLNormalizer.abbreviateHome(path),
                    target: path,
                    appBundleID: app.bundleID,
                    appName: app.name,
                    windowFrame: win.frame,
                    metadata: ["windowTitle": win.title]
                ))
            }
        }
        return items
    }

    private static func discoverJetBrainsRecentProjects() -> [String: String] {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let jbRoot = appSupport.appendingPathComponent("JetBrains")
        guard let productDirs = try? FileManager.default.contentsOfDirectory(
            at: jbRoot,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return [:]
        }

        var map: [String: String] = [:]
        let home = NSHomeDirectory()
        guard let regex = try? NSRegularExpression(pattern: #"key="([^"]+)""#) else { return [:] }

        for dir in productDirs {
            let xmlURL = dir.appendingPathComponent("options/recentProjects.xml")
            guard let text = try? String(contentsOf: xmlURL, encoding: .utf8) else { continue }
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            for match in regex.matches(in: text, range: range) {
                guard match.numberOfRanges >= 2,
                      let r = Range(match.range(at: 1), in: text) else { continue }
                let raw = String(text[r]).replacingOccurrences(of: "$USER_HOME$", with: home)
                guard raw.hasPrefix("/") else { continue }
                let normalized = URLNormalizer.normalizeFilePath(raw)
                let name = URL(fileURLWithPath: normalized).lastPathComponent.lowercased()
                if !name.isEmpty {
                    map[name] = normalized
                }
            }
        }
        return map
    }
}
