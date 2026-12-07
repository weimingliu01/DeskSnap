import AppKit
import Foundation

public struct FinderAdapter: AppAdapter {
    public let name = "文件管理器适配器"

    public static let finderBundleID = "com.apple.finder"
    public static let qspaceBundleID = "com.jinghaoshe.qspace.pro"

    private static let colSep = "<<<DS_COL>>>"
    private static let rowSep = "<<<DS_ROW>>>"

    public init() {}

    public func canHandle(item: WorkspaceItem) -> Bool {
        item.kind == .folder
    }

    public func capture(
        runningApps: [RunningAppInfo],
        alreadyHandledBundleIDs: Set<String>,
        settings: AppSettings
    ) async -> AdapterCaptureOutput {
        var output = AdapterCaptureOutput()

        // 1. Capture Finder windows (including window bounds, with Accessibility fallback)
        if let finderApp = runningApps.first(where: { $0.bundleID == Self.finderBundleID }),
           !alreadyHandledBundleIDs.contains(Self.finderBundleID),
           !settings.isIgnored(bundleID: Self.finderBundleID) {
            let res = await fetchFinderWindows()
            var capturedPaths = Set<String>()
            switch res {
            case .success(let windows):
                output.handledBundleIDs.insert(Self.finderBundleID)
                for win in windows {
                    let normalized = URLNormalizer.normalizeFilePath(win.path)
                    capturedPaths.insert(normalized)
                    let folderName = URL(fileURLWithPath: normalized).lastPathComponent
                    let item = WorkspaceItem(
                        kind: .folder,
                        title: folderName.isEmpty ? normalized : folderName,
                        subtitle: URLNormalizer.abbreviateHome(normalized),
                        target: normalized,
                        appBundleID: Self.finderBundleID,
                        appName: finderApp.name,
                        windowFrame: win.windowFrame,
                        metadata: [
                            "windowGroup": "\(win.windowIndex)",
                            "windowTitle": win.windowName
                        ]
                    )
                    output.items.append(item)
                }
            case .failure(let err):
                if err.isPermissionDenied {
                    output.warnings.append("未能通过自动化读取访达 (Finder) 窗口：请在系统设置「自动化」中允许 DeskSnap 控制 Finder。")
                }
            }

            // Accessibility fallback/supplement: catches Finder windows when Automation is denied or when target isn't a plain alias
            if AccessibilityHelper.isGranted(prompt: false) {
                let axWindows = AccessibilityHelper.listWindows(for: finderApp.pid)
                var addedViaAX = false
                for (idx, win) in axWindows.enumerated() {
                    if let docPath = win.documentPath {
                        let normalized = URLNormalizer.normalizeFilePath(docPath)
                        guard !capturedPaths.contains(normalized),
                              FileManager.default.fileExists(atPath: normalized) else { continue }
                        capturedPaths.insert(normalized)
                        let folderName = URL(fileURLWithPath: normalized).lastPathComponent
                        output.items.append(WorkspaceItem(
                            kind: .folder,
                            title: folderName.isEmpty ? win.title : folderName,
                            subtitle: URLNormalizer.abbreviateHome(normalized),
                            target: normalized,
                            appBundleID: Self.finderBundleID,
                            appName: finderApp.name,
                            windowFrame: win.frame,
                            metadata: [
                                "windowGroup": "\(idx + 1)",
                                "windowTitle": win.title
                            ]
                        ))
                        addedViaAX = true
                    } else if capturedPaths.isEmpty && !win.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        output.items.append(WorkspaceItem(
                            kind: .app,
                            title: win.title,
                            subtitle: "访达窗口 #\(idx + 1)（授予自动化权限后可记忆目录路径）",
                            target: "",
                            appBundleID: Self.finderBundleID,
                            appName: finderApp.name,
                            windowFrame: win.frame,
                            metadata: [
                                "windowTitle": win.title,
                                "windowIndex": "\(win.index)"
                            ]
                        ))
                        addedViaAX = true
                    }
                }
                if addedViaAX {
                    output.handledBundleIDs.insert(Self.finderBundleID)
                }
            }
        }

        // 2. Capture QSpace Pro tabs & panes (including window bounds)
        if let qspaceApp = runningApps.first(where: { $0.bundleID == Self.qspaceBundleID }),
           !alreadyHandledBundleIDs.contains(Self.qspaceBundleID),
           !settings.isIgnored(bundleID: Self.qspaceBundleID) {
            let res = await fetchQSpaceTabs()
            switch res {
            case .success(let tabs):
                output.handledBundleIDs.insert(Self.qspaceBundleID)
                for tab in tabs {
                    let (target, title, subtitle) = Self.parseQSpaceURL(tab.urlstr)
                    let item = WorkspaceItem(
                        kind: .folder,
                        title: title,
                        subtitle: subtitle,
                        target: target,
                        appBundleID: Self.qspaceBundleID,
                        appName: qspaceApp.name,
                        windowFrame: tab.windowFrame,
                        metadata: [
                            "qspaceURL": tab.urlstr,
                            "windowGroup": "\(tab.windowIndex)"
                        ]
                    )
                    output.items.append(item)
                }
            case .failure(let err):
                if err.isPermissionDenied {
                    output.warnings.append("未能读取 QSpace Pro 标签页：请在系统设置「自动化」中允许 DeskSnap 控制 QSpace Pro。")
                }
            }
        }

        return output
    }

    public func open(items: [WorkspaceItem], settings: AppSettings) async -> AdapterActionOutcome {
        var outcome = AdapterActionOutcome()
        let finderItems = items.filter { $0.appBundleID != Self.qspaceBundleID }
        let qspaceItems = items.filter { $0.appBundleID == Self.qspaceBundleID }

        if !finderItems.isEmpty {
            var opened = 0
            let liveFinderWindows: [FinderWindowInfo]
            if case .success(let wins) = await fetchFinderWindows() {
                liveFinderWindows = wins
            } else {
                liveFinderWindows = []
            }
            if let finderApp = AppLauncherHelper.runningApplication(forBundleID: Self.finderBundleID), finderApp.isHidden {
                finderApp.unhide()
            }

            for item in finderItems {
                let path = URLNormalizer.normalizeFilePath(item.target)
                guard FileManager.default.fileExists(atPath: path) else {
                    outcome.failed += 1
                    outcome.warnings.append("文件夹不存在：\(URLNormalizer.abbreviateHome(path))")
                    continue
                }

                // Duplicate-free reveal: if Finder already has a window open at this path (even collapsed), uncollapse it
                if let existing = liveFinderWindows.first(where: { URLNormalizer.normalizeFilePath($0.path) == path }) {
                    let boundsLine: String
                    if settings.restoreWindowLayout, let frame = item.windowFrame?.clampedToCurrentScreens() {
                        let b = frame.appleScriptBounds
                        boundsLine = """
                            try
                                set bounds of Finder window \(existing.windowIndex) to {\(b.left), \(b.top), \(b.right), \(b.bottom)}
                            end try
                        """
                    } else {
                        boundsLine = ""
                    }
                    let revealScript = """
                    tell application id "\(Self.finderBundleID)"
                        activate
                        try
                            set collapsed of Finder window \(existing.windowIndex) to false
                        end try
                    \(boundsLine)
                    end tell
                    """
                    if case .success = await AppleScriptRunner.run(revealScript, timeoutSeconds: 5) {
                        opened += 1
                        continue
                    }
                }

                let escaped = AppleScriptRunner.escape(path)
                let boundsLine: String
                if settings.restoreWindowLayout, let frame = item.windowFrame?.clampedToCurrentScreens() {
                    let b = frame.appleScriptBounds
                    boundsLine = """
                        try
                            set bounds of newWin to {\(b.left), \(b.top), \(b.right), \(b.bottom)}
                        end try
                    """
                } else {
                    boundsLine = ""
                }
                let script = """
                tell application id "\(Self.finderBundleID)"
                    activate
                    set newWin to make new Finder window to (POSIX file "\(escaped)" as alias)
                \(boundsLine)
                end tell
                """
                let res = await AppleScriptRunner.run(script, timeoutSeconds: 6)
                switch res {
                case .success:
                    opened += 1
                case .failure:
                    if NSWorkspace.shared.open(URL(fileURLWithPath: path)) {
                        opened += 1
                    } else {
                        outcome.failed += 1
                        outcome.warnings.append("无法在访达中打开：\(item.title)")
                    }
                }
            }
            if opened > 0 {
                outcome.succeeded += opened
                outcome.details.append("访达：打开 \(opened) 个文件夹")
            }
        }

        if !qspaceItems.isEmpty {
            var opened = 0
            var qspaceFrameToRestore: WindowFrame?
            var existingQSpacePaths = Set<String>()
            var existingQSpaceURLs = Set<String>()
            if let qApp = AppLauncherHelper.runningApplication(forBundleID: Self.qspaceBundleID) {
                if qApp.isHidden { qApp.unhide() }
                if case .success(let liveTabs) = await fetchQSpaceTabs() {
                    for tab in liveTabs {
                        existingQSpaceURLs.insert(tab.urlstr)
                        let (parsedTarget, _, _) = Self.parseQSpaceURL(tab.urlstr)
                        existingQSpacePaths.insert(URLNormalizer.normalizeFilePath(parsedTarget))
                    }
                }
            }

            for item in qspaceItems {
                let urlstr: String
                if let saved = item.metadata["qspaceURL"], !saved.isEmpty {
                    urlstr = saved
                } else {
                    let path = URLNormalizer.normalizeFilePath(item.target)
                    urlstr = URL(fileURLWithPath: path).absoluteString
                }
                let normalizedLocal = URLNormalizer.normalizeFilePath(item.target)
                if existingQSpaceURLs.contains(urlstr) || existingQSpacePaths.contains(normalizedLocal) {
                    if let qApp = AppLauncherHelper.runningApplication(forBundleID: Self.qspaceBundleID) {
                        _ = AccessibilityHelper.revealExistingWindows(
                            for: qApp.processIdentifier,
                            restoreFrame: settings.restoreWindowLayout ? item.windowFrame : nil,
                            matching: { $0.index == 0 }
                        )
                        qApp.activate()
                    }
                    opened += 1
                    continue
                }
                if urlstr.hasPrefix("file://") {
                    if !FileManager.default.fileExists(atPath: normalizedLocal) {
                        outcome.failed += 1
                        outcome.warnings.append("文件夹不存在：\(URLNormalizer.abbreviateHome(normalizedLocal))")
                        continue
                    }
                }
                let script = """
                tell application id "\(Self.qspaceBundleID)"
                    activate
                    open urlstr "\(AppleScriptRunner.escape(urlstr))"
                end tell
                """
                let res = await AppleScriptRunner.run(script, timeoutSeconds: 6)
                switch res {
                case .success:
                    opened += 1
                    if qspaceFrameToRestore == nil, let wf = item.windowFrame {
                        qspaceFrameToRestore = wf
                    }
                case .failure:
                    let ok = await AppLauncherHelper.openURLs([URL(fileURLWithPath: normalizedLocal)], withAppBundleID: Self.qspaceBundleID)
                    if ok {
                        opened += 1
                        if qspaceFrameToRestore == nil, let wf = item.windowFrame {
                            qspaceFrameToRestore = wf
                        }
                    } else {
                        outcome.failed += 1
                        outcome.warnings.append("无法在 QSpace Pro 中打开：\(item.title)")
                    }
                }
            }
            if opened > 0 {
                outcome.succeeded += opened
                outcome.details.append("QSpace Pro：打开 \(opened) 个文件夹")
                if settings.restoreWindowLayout, let frame = qspaceFrameToRestore {
                    _ = await AccessibilityHelper.applyWindowFrameWithRetry(
                        bundleID: Self.qspaceBundleID,
                        frame: frame,
                        matching: { $0.index == 0 },
                        timeoutSeconds: 4.0
                    )
                }
            }
        }

        return outcome
    }

    public func close(
        items: [WorkspaceItem],
        runningApps: [RunningAppInfo],
        mode: WorkspaceCloseMode,
        settings: AppSettings
    ) async -> AdapterActionOutcome {
        var outcome = AdapterActionOutcome()
        let runningMap = Dictionary(uniqueKeysWithValues: runningApps.map { ($0.bundleID, $0) })

        // Close or hide Finder windows
        let finderItems = items.filter { $0.appBundleID != Self.qspaceBundleID }
        if !finderItems.isEmpty {
            if runningMap[Self.finderBundleID] == nil {
                outcome.skipped += finderItems.count
            } else {
                let targetPaths = Set(finderItems.map { URLNormalizer.normalizeFilePath($0.target) })
                switch await fetchFinderWindows() {
                case .failure(let err):
                    outcome.failed += finderItems.count
                    outcome.warnings.append("无法操作访达窗口：\(err.message)")
                case .success(let liveWindows):
                    let matched = liveWindows
                        .filter { targetPaths.contains(URLNormalizer.normalizeFilePath($0.path)) }
                        .sorted { $0.windowIndex > $1.windowIndex }
                    if matched.isEmpty {
                        outcome.skipped += finderItems.count
                    } else if mode == .hideWindows {
                        let lines = matched.map { w in
                            """
                                try
                                    set collapsed of Finder window \(w.windowIndex) to true
                                end try
                            """
                        }.joined(separator: "\n")
                        let script = """
                        tell application id "\(Self.finderBundleID)"
                        \(lines)
                        end tell
                        """
                        switch await AppleScriptRunner.run(script, timeoutSeconds: 6) {
                        case .success:
                            outcome.succeeded += matched.count
                            outcome.details.append("访达：隐藏 \(matched.count) 个文件夹窗口")
                        case .failure(let err):
                            outcome.failed += matched.count
                            outcome.warnings.append("隐藏访达窗口失败：\(err.message)")
                        }
                    } else {
                        let lines = matched.map { w in
                            """
                                try
                                    close Finder window \(w.windowIndex)
                                end try
                            """
                        }.joined(separator: "\n")
                        let script = """
                        tell application id "\(Self.finderBundleID)"
                        \(lines)
                        end tell
                        """
                        switch await AppleScriptRunner.run(script, timeoutSeconds: 6) {
                        case .success:
                            outcome.succeeded += matched.count
                            outcome.details.append("访达：关闭 \(matched.count) 个文件夹窗口")
                        case .failure(let err):
                            outcome.failed += matched.count
                            outcome.warnings.append("关闭访达窗口失败：\(err.message)")
                        }
                    }
                }
            }
        }

        // Close or hide QSpace Pro tabs
        let qspaceItems = items.filter { $0.appBundleID == Self.qspaceBundleID }
        if !qspaceItems.isEmpty {
            guard let runningQSpace = runningMap[Self.qspaceBundleID] else {
                outcome.skipped += qspaceItems.count
                return outcome
            }
            if mode == .hideWindows {
                if let nsApp = NSRunningApplication(processIdentifier: runningQSpace.pid), nsApp.hide() {
                    outcome.succeeded += qspaceItems.count
                    outcome.details.append("隐藏 QSpace Pro")
                } else {
                    outcome.skipped += qspaceItems.count
                }
                return outcome
            }

            let targetNormalizedPaths = Set(qspaceItems.map { URLNormalizer.normalizeFilePath($0.target) })
            let targetRawURLs = Set(qspaceItems.compactMap { $0.metadata["qspaceURL"] })
            switch await fetchQSpaceTabs() {
            case .failure(let err):
                outcome.failed += qspaceItems.count
                outcome.warnings.append("无法关闭 QSpace Pro 标签：\(err.message)")
            case .success(let liveTabs):
                let matched = liveTabs.filter { tab in
                    if targetRawURLs.contains(tab.urlstr) { return true }
                    let (parsedTarget, _, _) = Self.parseQSpaceURL(tab.urlstr)
                    return targetNormalizedPaths.contains(URLNormalizer.normalizeFilePath(parsedTarget))
                }.sorted { lhs, rhs in
                    if lhs.windowIndex != rhs.windowIndex { return lhs.windowIndex > rhs.windowIndex }
                    if lhs.paneIndex != rhs.paneIndex { return lhs.paneIndex > rhs.paneIndex }
                    return lhs.tabIndex > rhs.tabIndex
                }

                if matched.isEmpty {
                    outcome.skipped += qspaceItems.count
                } else {
                    let lines = matched.map { tab -> String in
                        if tab.tabIndex > 0 {
                            return """
                                try
                                    close tab \(tab.tabIndex) of pane \(tab.paneIndex) of window \(tab.windowIndex)
                                end try
                            """
                        } else {
                            return """
                                try
                                    close window \(tab.windowIndex)
                                end try
                            """
                        }
                    }.joined(separator: "\n")
                    let script = """
                    tell application id "\(Self.qspaceBundleID)"
                    \(lines)
                    end tell
                    """
                    switch await AppleScriptRunner.run(script, timeoutSeconds: 8) {
                    case .success:
                        outcome.succeeded += matched.count
                        outcome.details.append("QSpace Pro：关闭 \(matched.count) 个文件夹标签")
                    case .failure(let err):
                        outcome.failed += matched.count
                        outcome.warnings.append("关闭 QSpace Pro 标签失败：\(err.message)")
                    }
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
        // Finder is never quit; only check QSpace Pro for unrelated open folder tabs
        let qspaceItems = items.filter { $0.appBundleID == Self.qspaceBundleID }
        guard !qspaceItems.isEmpty,
              let runningQSpace = runningApps.first(where: { $0.bundleID == Self.qspaceBundleID }),
              case .success(let liveTabs) = await fetchQSpaceTabs() else {
            return []
        }

        let targetNormalizedPaths = Set(qspaceItems.map { URLNormalizer.normalizeFilePath($0.target) })
        let targetRawURLs = Set(qspaceItems.compactMap { $0.metadata["qspaceURL"] })
        let unrelated = liveTabs.filter { tab in
            if targetRawURLs.contains(tab.urlstr) { return false }
            let (parsedTarget, _, _) = Self.parseQSpaceURL(tab.urlstr)
            return !targetNormalizedPaths.contains(URLNormalizer.normalizeFilePath(parsedTarget))
        }
        guard !unrelated.isEmpty else { return [] }
        let samples = unrelated.prefix(3).map { Self.parseQSpaceURL($0.urlstr).title }
        return [
            QuitAppConflict(
                bundleID: runningQSpace.bundleID,
                appName: runningQSpace.name,
                workspaceItemCount: qspaceItems.count,
                unrelatedCount: unrelated.count,
                unitName: "个文件夹标签",
                unrelatedSampleTitles: samples
            )
        ]
    }

    // MARK: - Helpers

    private struct FinderWindowInfo: Sendable {
        let windowIndex: Int
        let path: String
        let windowName: String
        let windowFrame: WindowFrame?
    }

    private struct QSpaceTabInfo: Sendable {
        let windowIndex: Int
        let paneIndex: Int
        let tabIndex: Int
        let urlstr: String
        let windowFrame: WindowFrame?
    }

    private func fetchFinderWindows() async -> Result<[FinderWindowInfo], AppleScriptError> {
        let script = """
        set colSep to "\(Self.colSep)"
        set rowSep to "\(Self.rowSep)"
        set outRows to {}
        tell application id "\(Self.finderBundleID)"
            set winCount to count of Finder windows
            repeat with wIdx from 1 to winCount
                try
                    set w to Finder window wIdx
                    set wName to ""
                    try
                        set wName to name of w as text
                    end try
                    set p to ""
                    try
                        set p to POSIX path of (target of w as alias)
                    on error
                        try
                            set u to URL of target of w
                            if u is not missing value then set p to u as text
                        end try
                    end try
                    set bStr to ""
                    try
                        set b to bounds of w
                        set bStr to ((item 1 of b) as text) & "," & ((item 2 of b) as text) & "," & ((item 3 of b) as text) & "," & ((item 4 of b) as text)
                    end try
                    if p is not "" then
                        set end of outRows to (wIdx as text) & colSep & p & colSep & bStr & colSep & wName
                    end if
                end try
            end repeat
        end tell
        set AppleScript's text item delimiters to rowSep
        set outText to outRows as text
        set AppleScript's text item delimiters to ""
        return outText
        """
        switch await AppleScriptRunner.run(script, timeoutSeconds: 6) {
        case .failure(let err):
            return .failure(err)
        case .success(let text):
            guard !text.isEmpty else { return .success([]) }
            let rows = text.components(separatedBy: Self.rowSep)
            var result: [FinderWindowInfo] = []
            for row in rows where !row.isEmpty {
                let parts = row.components(separatedBy: Self.colSep)
                guard parts.count >= 2, let wIdx = Int(parts[0]) else { continue }
                let path = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
                let frame = parts.count >= 3 ? WindowFrame.fromAppleScriptBoundsCSV(parts[2]) : nil
                let wName = parts.count >= 4 ? parts[3].trimmingCharacters(in: .whitespacesAndNewlines) : ""
                if !path.isEmpty {
                    result.append(FinderWindowInfo(windowIndex: wIdx, path: path, windowName: wName, windowFrame: frame))
                }
            }
            return .success(result)
        }
    }

    private func fetchQSpaceTabs() async -> Result<[QSpaceTabInfo], AppleScriptError> {
        let script = """
        set colSep to "\(Self.colSep)"
        set rowSep to "\(Self.rowSep)"
        set outRows to {}
        tell application id "\(Self.qspaceBundleID)"
            set winCount to count of windows
            repeat with wIdx from 1 to winCount
                try
                    set w to window wIdx
                    set bStr to ""
                    try
                        set b to bounds of w
                        set bStr to ((item 1 of b) as text) & "," & ((item 2 of b) as text) & "," & ((item 3 of b) as text) & "," & ((item 4 of b) as text)
                    end try
                    set paneCount to count of panes of w
                    repeat with pIdx from 1 to paneCount
                        try
                            set p to pane pIdx of w
                            set tabCount to count of tabs of p
                            if tabCount > 0 then
                                repeat with tIdx from 1 to tabCount
                                    try
                                        set t to tab tIdx of p
                                        set u to urlstr of root item of t
                                        if u is not missing value then
                                            set end of outRows to (wIdx as text) & colSep & (pIdx as text) & colSep & (tIdx as text) & colSep & (u as text) & colSep & bStr
                                        end if
                                    end try
                                end repeat
                            else
                                set u to urlstr of root item of p
                                if u is not missing value then
                                    set end of outRows to (wIdx as text) & colSep & (pIdx as text) & colSep & "0" & colSep & (u as text) & colSep & bStr
                                end if
                            end if
                        end try
                    end repeat
                end try
            end repeat
        end tell
        set AppleScript's text item delimiters to rowSep
        set outText to outRows as text
        set AppleScript's text item delimiters to ""
        return outText
        """
        switch await AppleScriptRunner.run(script, timeoutSeconds: 8) {
        case .failure(let err):
            return .failure(err)
        case .success(let text):
            guard !text.isEmpty else { return .success([]) }
            let rows = text.components(separatedBy: Self.rowSep)
            var result: [QSpaceTabInfo] = []
            for row in rows where !row.isEmpty {
                let parts = row.components(separatedBy: Self.colSep)
                guard parts.count >= 4,
                      let wIdx = Int(parts[0]),
                      let pIdx = Int(parts[1]),
                      let tIdx = Int(parts[2]) else { continue }
                let u = parts[3].trimmingCharacters(in: .whitespacesAndNewlines)
                let frame = parts.count >= 5 ? WindowFrame.fromAppleScriptBoundsCSV(parts[4]) : nil
                if !u.isEmpty {
                    result.append(QSpaceTabInfo(windowIndex: wIdx, paneIndex: pIdx, tabIndex: tIdx, urlstr: u, windowFrame: frame))
                }
            }
            return .success(result)
        }
    }

    public static func parseQSpaceURL(_ raw: String) -> (target: String, title: String, subtitle: String) {
        if raw.hasPrefix("file://"), let url = URL(string: raw) {
            let normalized = URLNormalizer.normalizeFilePath(url.path)
            let name = URL(fileURLWithPath: normalized).lastPathComponent
            return (normalized, name.isEmpty ? normalized : name, URLNormalizer.abbreviateHome(normalized))
        }
        if let url = URL(string: raw) {
            let name = url.lastPathComponent.isEmpty ? (url.host ?? raw) : url.lastPathComponent
            return (raw, name, raw)
        }
        return (raw, raw, raw)
    }
}
