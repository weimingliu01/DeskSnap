import AppKit
import Foundation
import SQLite3

public enum VSCodeStorageParser {
    public struct ParsedWindow: Equatable, Sendable {
        public let path: String
        public let isWorkspaceFile: Bool

        public init(path: String, isWorkspaceFile: Bool) {
            self.path = path
            self.isWorkspaceFile = isWorkspaceFile
        }

        public var displayName: String {
            let url = URL(fileURLWithPath: path)
            if isWorkspaceFile {
                return url.deletingPathExtension().lastPathComponent
            }
            return url.lastPathComponent
        }
    }

    /// Parses VS Code / Insiders / Cursor `storage.json` for opened and known workspace folders.
    public static func parseOpenedWindows(from data: Data) -> (opened: [ParsedWindow], knownByName: [String: ParsedWindow]) {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ([], [:])
        }

        var opened: [ParsedWindow] = []
        var seen = Set<String>()

        func appendWindow(_ entry: [String: Any]) {
            if let wsInfo = entry["workspaceIdentifier"] as? [String: Any],
               let configPath = wsInfo["configPath"] as? String,
               let resolved = resolveFileURI(configPath) {
                if seen.insert(resolved).inserted {
                    opened.append(ParsedWindow(path: resolved, isWorkspaceFile: true))
                }
                return
            }
            if let folder = entry["folder"] as? String,
               let resolved = resolveFileURI(folder) {
                if seen.insert(resolved).inserted {
                    opened.append(ParsedWindow(path: resolved, isWorkspaceFile: false))
                }
            }
        }

        if let windowsState = json["windowsState"] as? [String: Any] {
            if let lastActive = windowsState["lastActiveWindow"] as? [String: Any] {
                appendWindow(lastActive)
            }
            if let openedList = windowsState["openedWindows"] as? [[String: Any]] {
                for entry in openedList {
                    appendWindow(entry)
                }
            }
        }

        // Also build a lookup dictionary of all known workspaces/folders for matching live AX titles
        var knownByName: [String: ParsedWindow] = [:]
        for w in opened {
            knownByName[w.displayName.lowercased()] = w
        }

        if let backup = json["backupWorkspaces"] as? [String: Any] {
            if let folders = backup["folders"] as? [[String: Any]] {
                for f in folders {
                    if let uri = f["folderUri"] as? String, let path = resolveFileURI(uri) {
                        let pw = ParsedWindow(path: path, isWorkspaceFile: false)
                        if knownByName[pw.displayName.lowercased()] == nil {
                            knownByName[pw.displayName.lowercased()] = pw
                        }
                    }
                }
            }
            if let workspaces = backup["workspaces"] as? [[String: Any]] {
                for w in workspaces {
                    if let uri = w["configURIPath"] as? String, let path = resolveFileURI(uri) {
                        let pw = ParsedWindow(path: path, isWorkspaceFile: true)
                        if knownByName[pw.displayName.lowercased()] == nil {
                            knownByName[pw.displayName.lowercased()] = pw
                        }
                    }
                }
            }
        }

        if let profileAssoc = json["profileAssociations"] as? [String: Any],
           let workspacesMap = profileAssoc["workspaces"] as? [String: Any] {
            for uri in workspacesMap.keys {
                if let path = resolveFileURI(uri) {
                    let isWS = path.hasSuffix(".code-workspace")
                    let pw = ParsedWindow(path: path, isWorkspaceFile: isWS)
                    if knownByName[pw.displayName.lowercased()] == nil {
                        knownByName[pw.displayName.lowercased()] = pw
                    }
                }
            }
        }

        return (opened, knownByName)
    }

    public static func resolveFileURI(_ uri: String) -> String? {
        guard uri.hasPrefix("file://") else { return nil }
        if let url = URL(string: uri) {
            return URLNormalizer.normalizeFilePath(url.path)
        }
        let stripped = String(uri.dropFirst("file://".count))
        let decoded = stripped.removingPercentEncoding ?? stripped
        return URLNormalizer.normalizeFilePath(decoded)
    }

    /// Reads currently open editor tab file names from VS Code's workspace `state.vscdb` (read-only).
    public static func peekOpenEditorFiles(supportDirName: String, forFolderPath folderPath: String) -> [String] {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let wsStorageDir = appSupport
            .appendingPathComponent(supportDirName)
            .appendingPathComponent("User/workspaceStorage")

        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: wsStorageDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let targetNormalized = URLNormalizer.normalizeFilePath(folderPath)
        for dir in entries {
            let wsJSON = dir.appendingPathComponent("workspace.json")
            guard let data = try? Data(contentsOf: wsJSON),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }
            let rawURI = (obj["folder"] as? String) ?? (obj["workspace"] as? String)
            guard let rawURI, let resolved = resolveFileURI(rawURI), resolved == targetNormalized else {
                continue
            }
            let dbURL = dir.appendingPathComponent("state.vscdb")
            return readEditorFilesFromSQLite(dbPath: dbURL.path)
        }
        return []
    }

    private static func readEditorFilesFromSQLite(dbPath: String) -> [String] {
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(dbPath, &db, flags, nil) == SQLITE_OK, let db else {
            return []
        }
        defer { sqlite3_close(db) }

        var stmt: OpaquePointer?
        let sql = "SELECT value FROM ItemTable WHERE key = 'memento/workbench.parts.editor' LIMIT 1;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return []
        }
        defer { sqlite3_finalize(stmt) }

        guard sqlite3_step(stmt) == SQLITE_ROW,
              let cStr = sqlite3_column_text(stmt, 0) else {
            return []
        }
        let rawJSON = String(cString: cStr)
        // Extract file paths from `"resource":"file:///..."` or `"path":"/..."` inside editor memento
        guard let regex = try? NSRegularExpression(pattern: #""path"\s*:\s*"(/[^"]+)""#) else {
            return []
        }
        let nsRange = NSRange(rawJSON.startIndex..<rawJSON.endIndex, in: rawJSON)
        let matches = regex.matches(in: rawJSON, range: nsRange)
        var seen = Set<String>()
        var files: [String] = []
        for match in matches {
            guard match.numberOfRanges >= 2,
                  let range = Range(match.range(at: 1), in: rawJSON) else { continue }
            let path = String(rawJSON[range])
            let name = URL(fileURLWithPath: path).lastPathComponent
            if !name.isEmpty && seen.insert(name).inserted {
                files.append(name)
            }
            if files.count >= 8 { break }
        }
        return files
    }
}

public struct VSCodeAdapter: AppAdapter {
    public let name = "VS Code 家族适配器"

    public struct EditorSpec: Sendable {
        public let bundleID: String
        public let defaultName: String
        public let supportDirName: String
        public let cliNames: [String]
    }

    public static let supportedEditors: [EditorSpec] = [
        EditorSpec(
            bundleID: "com.microsoft.VSCode",
            defaultName: "Visual Studio Code",
            supportDirName: "Code",
            cliNames: ["code"]
        ),
        EditorSpec(
            bundleID: "com.microsoft.VSCodeInsiders",
            defaultName: "Visual Studio Code - Insiders",
            supportDirName: "Code - Insiders",
            cliNames: ["code-insiders", "code"]
        ),
        EditorSpec(
            bundleID: "com.todesktop.230313mzl4w4u92",
            defaultName: "Cursor",
            supportDirName: "Cursor",
            cliNames: ["cursor", "code"]
        ),
        EditorSpec(
            bundleID: "com.exafunction.windsurf",
            defaultName: "Windsurf",
            supportDirName: "Windsurf",
            cliNames: ["windsurf", "code"]
        ),
        EditorSpec(
            bundleID: "com.vscodium",
            defaultName: "VSCodium",
            supportDirName: "VSCodium",
            cliNames: ["codium", "code"]
        ),
        EditorSpec(
            bundleID: "com.google.antigravity",
            defaultName: "Antigravity",
            supportDirName: "Antigravity",
            cliNames: ["antigravity", "code"]
        )
    ]

    public init() {}

    private func spec(for bundleID: String) -> EditorSpec? {
        let lower = bundleID.lowercased()
        return Self.supportedEditors.first { $0.bundleID.lowercased() == lower }
    }

    public func canHandle(item: WorkspaceItem) -> Bool {
        item.kind == .codeWorkspace && spec(for: item.appBundleID) != nil
    }

    public func capture(
        runningApps: [RunningAppInfo],
        alreadyHandledBundleIDs: Set<String>,
        settings: AppSettings
    ) async -> AdapterCaptureOutput {
        var output = AdapterCaptureOutput()
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")

        for app in runningApps {
            guard !alreadyHandledBundleIDs.contains(app.bundleID),
                  !settings.isIgnored(bundleID: app.bundleID),
                  let editor = spec(for: app.bundleID) else {
                continue
            }

            output.handledBundleIDs.insert(app.bundleID)

            let storageURL = appSupport
                .appendingPathComponent(editor.supportDirName)
                .appendingPathComponent("User/globalStorage/storage.json")
            let storageData = try? Data(contentsOf: storageURL)
            let parsed: (opened: [VSCodeStorageParser.ParsedWindow], knownByName: [String: VSCodeStorageParser.ParsedWindow]) =
                storageData.map { VSCodeStorageParser.parseOpenedWindows(from: $0) } ?? (opened: [], knownByName: [:])

            // Cross-check with live Accessibility window titles (and capture exact window frames)
            let liveAXWindows = AccessibilityHelper.listWindows(for: app.pid)
            var matchedWindows: [(window: VSCodeStorageParser.ParsedWindow, frame: WindowFrame?)] = []
            var seenPaths = Set<String>()

            if !liveAXWindows.isEmpty {
                for axWin in liveAXWindows {
                    // VS Code window title format: "<filename> — <folderName>" or "<folderName>" or "<file> — <workspace> (Workspace)"
                    let titleComponents = axWin.title
                        .components(separatedBy: " — ")
                        .map { $0.replacingOccurrences(of: " (Workspace)", with: "").trimmingCharacters(in: .whitespacesAndNewlines) }
                    let candidateNames = Array(titleComponents.reversed())

                    var matched: VSCodeStorageParser.ParsedWindow?
                    for name in candidateNames where !name.isEmpty {
                        if let found = parsed.knownByName[name.lowercased()] {
                            matched = found
                            break
                        }
                    }

                    if let matched, seenPaths.insert(matched.path).inserted {
                        matchedWindows.append((matched, axWin.frame))
                    } else if let docPath = axWin.documentPath, seenPaths.insert(docPath).inserted {
                        let pw = VSCodeStorageParser.ParsedWindow(path: docPath, isWorkspaceFile: docPath.hasSuffix(".code-workspace"))
                        matchedWindows.append((pw, axWin.frame))
                    }
                }
            }

            // If AX isn't granted (or couldn't match), fall back to storage.json openedWindows
            if matchedWindows.isEmpty {
                for win in parsed.opened where FileManager.default.fileExists(atPath: win.path) {
                    if seenPaths.insert(win.path).inserted {
                        matchedWindows.append((win, nil))
                    }
                }
            }

            for entry in matchedWindows {
                let win = entry.window
                let openFiles = VSCodeStorageParser.peekOpenEditorFiles(
                    supportDirName: editor.supportDirName,
                    forFolderPath: win.path
                )
                var meta: [String: String] = [
                    "workspaceName": win.displayName,
                    "isWorkspaceFile": win.isWorkspaceFile ? "true" : "false"
                ]
                var subtitle = URLNormalizer.abbreviateHome(win.path)
                if !openFiles.isEmpty {
                    let preview = openFiles.prefix(4).joined(separator: ", ")
                    meta["openFiles"] = openFiles.joined(separator: ", ")
                    subtitle = "\(subtitle) · 文件: \(preview)"
                }

                let item = WorkspaceItem(
                    kind: .codeWorkspace,
                    title: win.displayName,
                    subtitle: subtitle,
                    target: win.path,
                    appBundleID: app.bundleID,
                    appName: app.name,
                    windowFrame: entry.frame,
                    metadata: meta
                )
                output.items.append(item)
            }
        }

        return output
    }

    public func open(items: [WorkspaceItem], settings: AppSettings) async -> AdapterActionOutcome {
        var outcome = AdapterActionOutcome()
        var pendingRestores: [(item: WorkspaceItem, frame: WindowFrame)] = []

        for item in items {
            let path = URLNormalizer.normalizeFilePath(item.target)
            guard FileManager.default.fileExists(atPath: path) else {
                outcome.failed += 1
                outcome.warnings.append("代码项目路径不存在：\(URLNormalizer.abbreviateHome(path))")
                continue
            }

            // Duplicate-free reveal: if this project window is already open (e.g. hidden/minimized), reveal it directly
            let expectedName = (item.metadata["workspaceName"] ?? URL(fileURLWithPath: path).lastPathComponent).lowercased()
            if let runningApp = AppLauncherHelper.runningApplication(forBundleID: item.appBundleID) {
                let revealed = AccessibilityHelper.revealExistingWindows(
                    for: runningApp.processIdentifier,
                    restoreFrame: settings.restoreWindowLayout ? item.windowFrame : nil
                ) { win in
                    if let doc = win.documentPath, URLNormalizer.normalizeFilePath(doc) == path {
                        return true
                    }
                    let lowerTitle = win.title.lowercased()
                    return lowerTitle == expectedName
                        || lowerTitle.hasSuffix("— \(expectedName)")
                        || lowerTitle.hasSuffix("— \(expectedName) (workspace)")
                        || lowerTitle.contains(expectedName)
                }
                if revealed {
                    runningApp.activate()
                    outcome.succeeded += 1
                    outcome.details.append("\(item.appName)：唤回「\(item.title)」")
                    continue
                }
            }

            var opened = false
            // Try the editor's bundled CLI (`-n` opens a clean window and auto-restores VS Code's own open tabs)
            if let appURL = AppLauncherHelper.appURL(forBundleID: item.appBundleID),
               let editor = spec(for: item.appBundleID),
               let cliURL = findCLI(in: appURL, names: editor.cliNames) {
                let res = await ProcessRunner.run(executablePath: cliURL.path, arguments: ["-n", path], timeoutSeconds: 8)
                if let res, res.exitCode == 0 {
                    opened = true
                }
            }

            if !opened {
                opened = await AppLauncherHelper.openURLs([URL(fileURLWithPath: path)], withAppBundleID: item.appBundleID)
            }

            if opened {
                outcome.succeeded += 1
                outcome.details.append("\(item.appName)：打开 \(item.title)")
                if settings.restoreWindowLayout, let frame = item.windowFrame {
                    pendingRestores.append((item, frame))
                }
            } else {
                outcome.failed += 1
                outcome.warnings.append("无法在 \(item.appName) 中打开 \(item.title)")
            }
        }

        // Concurrently reposition newly opened VS Code windows once Electron finishes spawning them
        if !pendingRestores.isEmpty {
            await withTaskGroup(of: Void.self) { group in
                for entry in pendingRestores {
                    let targetPath = URLNormalizer.normalizeFilePath(entry.item.target)
                    let expectedName = (entry.item.metadata["workspaceName"]
                        ?? URL(fileURLWithPath: targetPath).lastPathComponent).lowercased()
                    let bundleID = entry.item.appBundleID
                    let frame = entry.frame
                    group.addTask {
                        _ = await AccessibilityHelper.applyWindowFrameWithRetry(
                            bundleID: bundleID,
                            frame: frame,
                            matching: { win in
                                if let doc = win.documentPath, URLNormalizer.normalizeFilePath(doc) == targetPath {
                                    return true
                                }
                                let lowerTitle = win.title.lowercased()
                                return lowerTitle == expectedName
                                    || lowerTitle.hasSuffix("— \(expectedName)")
                                    || lowerTitle.hasSuffix("— \(expectedName) (workspace)")
                                    || lowerTitle.contains(expectedName)
                            },
                            initialDelaySeconds: 0.4,
                            timeoutSeconds: 7.0
                        )
                    }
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
        let runningMap = Dictionary(uniqueKeysWithValues: runningApps.map { ($0.bundleID.lowercased(), $0) })

        if mode == .hideWindows {
            let grouped = Dictionary(grouping: items, by: { $0.appBundleID.lowercased() })
            for (lowerBID, groupItems) in grouped {
                guard let running = runningMap[lowerBID] else {
                    outcome.skipped += groupItems.count
                    continue
                }
                let targetPaths = Set(groupItems.map { URLNormalizer.normalizeFilePath($0.target) })
                let expectedNames = groupItems.map {
                    ($0.metadata["workspaceName"] ?? URL(fileURLWithPath: $0.target).lastPathComponent).lowercased()
                }
                if AccessibilityHelper.isGranted(prompt: false) {
                    let res = AccessibilityHelper.minimizeWindows(for: running.pid) { win in
                        if let doc = win.documentPath, targetPaths.contains(URLNormalizer.normalizeFilePath(doc)) {
                            return true
                        }
                        let lowerTitle = win.title.lowercased()
                        return expectedNames.contains { name in
                            lowerTitle == name
                                || lowerTitle.hasSuffix("— \(name)")
                                || lowerTitle.hasSuffix("— \(name) (workspace)")
                                || lowerTitle.contains(name)
                        }
                    }
                    if res.minimized > 0 {
                        outcome.succeeded += res.minimized
                        outcome.details.append("隐藏 \(running.name)（\(res.minimized) 个窗口）")
                    } else {
                        outcome.skipped += groupItems.count
                    }
                } else if let nsApp = NSRunningApplication(processIdentifier: running.pid), nsApp.hide() {
                    outcome.succeeded += groupItems.count
                    outcome.details.append("隐藏 \(running.name)")
                } else {
                    outcome.skipped += groupItems.count
                }
            }
            return outcome
        }

        for item in items {
            guard let running = runningMap[item.appBundleID.lowercased()] else {
                outcome.skipped += 1
                continue
            }

            guard AccessibilityHelper.isGranted(prompt: false) else {
                outcome.skipped += 1
                outcome.warnings.append("关闭 \(item.appName) 窗口需要授予「辅助功能」权限。")
                continue
            }

            let targetPath = URLNormalizer.normalizeFilePath(item.target)
            let expectedName = (item.metadata["workspaceName"] ?? URL(fileURLWithPath: targetPath).lastPathComponent).lowercased()

            let closed = AccessibilityHelper.closeWindows(for: running.pid) { win in
                if let doc = win.documentPath, URLNormalizer.normalizeFilePath(doc) == targetPath {
                    return true
                }
                let lowerTitle = win.title.lowercased()
                return lowerTitle == expectedName
                    || lowerTitle.hasSuffix("— \(expectedName)")
                    || lowerTitle.hasSuffix("— \(expectedName) (workspace)")
                    || lowerTitle.contains(expectedName)
            }

            if closed > 0 {
                outcome.succeeded += closed
                outcome.details.append("\(item.appName)：关闭「\(item.title)」窗口")
            } else {
                outcome.skipped += 1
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
            guard let running = runningMap[lowerBID] else { continue }
            if axGranted {
                let liveWins = AccessibilityHelper.listWindows(for: running.pid)
                let targetPaths = Set(groupItems.map { URLNormalizer.normalizeFilePath($0.target) })
                let expectedNames = groupItems.map {
                    ($0.metadata["workspaceName"] ?? URL(fileURLWithPath: $0.target).lastPathComponent).lowercased()
                }
                let unrelated = liveWins.filter { win in
                    if let doc = win.documentPath, targetPaths.contains(URLNormalizer.normalizeFilePath(doc)) {
                        return false
                    }
                    let lowerTitle = win.title.lowercased()
                    let matchesAny = expectedNames.contains { name in
                        lowerTitle == name
                            || lowerTitle.hasSuffix("— \(name)")
                            || lowerTitle.hasSuffix("— \(name) (workspace)")
                            || lowerTitle.contains(name)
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
                        unitName: "个项目窗口",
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

    private func findCLI(in appURL: URL, names: [String]) -> URL? {
        let binDir = appURL.appendingPathComponent("Contents/Resources/app/bin")
        for cli in names {
            let candidate = binDir.appendingPathComponent(cli)
            if FileManager.default.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }
}
