import AppKit
import Foundation

public struct TerminalAdapter: AppAdapter {
    public let name = "终端适配器"

    public static let itermBundleID = "com.googlecode.iterm2"
    public static let terminalBundleID = "com.apple.Terminal"

    private static let colSep = "<<<DS_COL>>>"
    private static let rowSep = "<<<DS_ROW>>>"

    public init() {}

    public func canHandle(item: WorkspaceItem) -> Bool {
        item.kind == .terminal
    }

    public func capture(
        runningApps: [RunningAppInfo],
        alreadyHandledBundleIDs: Set<String>,
        settings: AppSettings
    ) async -> AdapterCaptureOutput {
        var output = AdapterCaptureOutput()

        // 1. iTerm2
        if let iterm = runningApps.first(where: { $0.bundleID == Self.itermBundleID }),
           !alreadyHandledBundleIDs.contains(Self.itermBundleID),
           !settings.isIgnored(bundleID: Self.itermBundleID) {
            output.handledBundleIDs.insert(Self.itermBundleID)
            switch await fetchITermSessions() {
            case .success(let sessions):
                let cwdByTTY = await resolveWorkingDirectories(forTTYs: sessions.map(\.tty))
                for s in sessions {
                    guard let cwd = cwdByTTY[s.tty], !cwd.isEmpty else { continue }
                    let normalized = URLNormalizer.normalizeFilePath(cwd)
                    let dirName = URL(fileURLWithPath: normalized).lastPathComponent
                    let item = WorkspaceItem(
                        kind: .terminal,
                        title: dirName.isEmpty ? normalized : dirName,
                        subtitle: URLNormalizer.abbreviateHome(normalized),
                        target: normalized,
                        appBundleID: Self.itermBundleID,
                        appName: iterm.name,
                        windowFrame: s.windowFrame
                    )
                    output.items.append(item)
                }
            case .failure(let err):
                if err.isPermissionDenied {
                    output.warnings.append("未能读取 iTerm2 会话目录：请在系统设置「自动化」中允许 DeskSnap 控制 iTerm2。")
                }
            }
        }

        // 2. macOS Terminal.app
        if let term = runningApps.first(where: { $0.bundleID == Self.terminalBundleID }),
           !alreadyHandledBundleIDs.contains(Self.terminalBundleID),
           !settings.isIgnored(bundleID: Self.terminalBundleID) {
            output.handledBundleIDs.insert(Self.terminalBundleID)
            switch await fetchAppleTerminalTabs() {
            case .success(let tabs):
                let cwdByTTY = await resolveWorkingDirectories(forTTYs: tabs.map(\.tty))
                for t in tabs {
                    guard let cwd = cwdByTTY[t.tty], !cwd.isEmpty else { continue }
                    let normalized = URLNormalizer.normalizeFilePath(cwd)
                    let dirName = URL(fileURLWithPath: normalized).lastPathComponent
                    let item = WorkspaceItem(
                        kind: .terminal,
                        title: dirName.isEmpty ? normalized : dirName,
                        subtitle: URLNormalizer.abbreviateHome(normalized),
                        target: normalized,
                        appBundleID: Self.terminalBundleID,
                        appName: term.name,
                        windowFrame: t.windowFrame
                    )
                    output.items.append(item)
                }
            case .failure(let err):
                if err.isPermissionDenied {
                    output.warnings.append("未能读取终端 (Terminal) 会话目录：请在系统设置「自动化」中允许 DeskSnap 控制终端。")
                }
            }
        }

        return output
    }

    public func open(items: [WorkspaceItem], settings: AppSettings) async -> AdapterActionOutcome {
        var outcome = AdapterActionOutcome()

        // Pre-query live terminal sessions to unhide/reveal instead of opening duplicates
        var liveITermCWDs = Set<String>()
        if let itermApp = AppLauncherHelper.runningApplication(forBundleID: Self.itermBundleID) {
            if itermApp.isHidden { itermApp.unhide() }
            if case .success(let sessions) = await fetchITermSessions() {
                let cwds = await resolveWorkingDirectories(forTTYs: sessions.map(\.tty))
                liveITermCWDs = Set(cwds.values.map { URLNormalizer.normalizeFilePath($0) })
            }
        }
        var liveTermCWDs: [String: Int] = [:]
        if let termApp = AppLauncherHelper.runningApplication(forBundleID: Self.terminalBundleID) {
            if termApp.isHidden { termApp.unhide() }
            if case .success(let tabs) = await fetchAppleTerminalTabs() {
                let cwds = await resolveWorkingDirectories(forTTYs: tabs.map(\.tty))
                for t in tabs {
                    if let cwd = cwds[t.tty] {
                        liveTermCWDs[URLNormalizer.normalizeFilePath(cwd)] = t.windowIndex
                    }
                }
            }
        }

        for item in items {
            let path = URLNormalizer.normalizeFilePath(item.target)
            guard FileManager.default.fileExists(atPath: path) else {
                outcome.failed += 1
                outcome.warnings.append("终端目录不存在：\(URLNormalizer.abbreviateHome(path))")
                continue
            }

            if item.appBundleID == Self.itermBundleID && liveITermCWDs.contains(path) {
                if let app = AppLauncherHelper.runningApplication(forBundleID: Self.itermBundleID) {
                    _ = AccessibilityHelper.revealExistingWindows(for: app.processIdentifier, matching: { _ in true })
                    app.activate()
                }
                outcome.succeeded += 1
                outcome.details.append("iTerm2：唤回 \(item.title)")
                continue
            }

            if item.appBundleID != Self.itermBundleID, let existingWin = liveTermCWDs[path] {
                let reveal = """
                tell application id "\(Self.terminalBundleID)"
                    activate
                    try
                        set miniaturized of window \(existingWin) to false
                    end try
                end tell
                """
                _ = await AppleScriptRunner.run(reveal, timeoutSeconds: 5)
                outcome.succeeded += 1
                outcome.details.append("终端：唤回 \(item.title)")
                continue
            }

            let cdCmd = "cd \(AppleScriptRunner.shellSingleQuote(path)) && clear"
            let escapedCmd = AppleScriptRunner.escape(cdCmd)

            let boundsLineITerm: String
            let boundsLineTerm: String
            if settings.restoreWindowLayout, let frame = item.windowFrame?.clampedToCurrentScreens() {
                let b = frame.appleScriptBounds
                boundsLineITerm = """
                    try
                        set bounds of newWin to {\(b.left), \(b.top), \(b.right), \(b.bottom)}
                    end try
                """
                boundsLineTerm = """
                    try
                        set bounds of front window to {\(b.left), \(b.top), \(b.right), \(b.bottom)}
                    end try
                """
            } else {
                boundsLineITerm = ""
                boundsLineTerm = ""
            }

            if item.appBundleID == Self.itermBundleID && AppLauncherHelper.appURL(forBundleID: Self.itermBundleID) != nil {
                let script = """
                tell application id "\(Self.itermBundleID)"
                    activate
                    set newWin to (create window with default profile)
                    tell current session of newWin
                        write text "\(escapedCmd)"
                    end tell
                \(boundsLineITerm)
                end tell
                """
                switch await AppleScriptRunner.run(script, timeoutSeconds: 8) {
                case .success:
                    outcome.succeeded += 1
                    outcome.details.append("iTerm2：打开 \(item.title)")
                case .failure(let err):
                    outcome.failed += 1
                    outcome.warnings.append("无法在 iTerm2 中打开目录 \(item.title)：\(err.message)")
                }
            } else {
                let script = """
                tell application id "\(Self.terminalBundleID)"
                    activate
                    do script "\(escapedCmd)"
                \(boundsLineTerm)
                end tell
                """
                switch await AppleScriptRunner.run(script, timeoutSeconds: 8) {
                case .success:
                    outcome.succeeded += 1
                    outcome.details.append("终端：打开 \(item.title)")
                case .failure(let err):
                    outcome.failed += 1
                    outcome.warnings.append("无法在终端中打开目录 \(item.title)：\(err.message)")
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

        // Close or hide iTerm2 matching sessions
        let itermItems = items.filter { $0.appBundleID == Self.itermBundleID }
        if !itermItems.isEmpty {
            if let runningITerm = runningMap[Self.itermBundleID] {
                if mode == .hideWindows {
                    if let nsApp = NSRunningApplication(processIdentifier: runningITerm.pid), nsApp.hide() {
                        outcome.succeeded += itermItems.count
                        outcome.details.append("隐藏 iTerm2")
                    } else {
                        outcome.skipped += itermItems.count
                    }
                } else {
                    let targetDirs = Set(itermItems.map { URLNormalizer.normalizeFilePath($0.target) })
                    switch await fetchITermSessions() {
                    case .failure(let err):
                        outcome.failed += itermItems.count
                        outcome.warnings.append("查询 iTerm2 失败：\(err.message)")
                    case .success(let sessions):
                        let cwdByTTY = await resolveWorkingDirectories(forTTYs: sessions.map(\.tty))
                        let matched = sessions.filter { s in
                            guard let cwd = cwdByTTY[s.tty] else { return false }
                            return targetDirs.contains(URLNormalizer.normalizeFilePath(cwd))
                        }.sorted { lhs, rhs in
                            if lhs.windowIndex != rhs.windowIndex { return lhs.windowIndex > rhs.windowIndex }
                            if lhs.tabIndex != rhs.tabIndex { return lhs.tabIndex > rhs.tabIndex }
                            return lhs.sessionIndex > rhs.sessionIndex
                        }

                        if matched.isEmpty {
                            outcome.skipped += itermItems.count
                        } else {
                            let lines = matched.map { s in
                                """
                                    try
                                        close session \(s.sessionIndex) of tab \(s.tabIndex) of window \(s.windowIndex)
                                    end try
                                """
                            }.joined(separator: "\n")
                            let script = """
                            tell application id "\(Self.itermBundleID)"
                            \(lines)
                            end tell
                            """
                            switch await AppleScriptRunner.run(script, timeoutSeconds: 8) {
                            case .success:
                                outcome.succeeded += matched.count
                                outcome.details.append("iTerm2：关闭 \(matched.count) 个会话")
                            case .failure(let err):
                                outcome.failed += matched.count
                                outcome.warnings.append("关闭 iTerm2 会话失败：\(err.message)")
                            }
                        }
                    }
                }
            } else {
                outcome.skipped += itermItems.count
            }
        }

        // Close or hide Terminal.app matching windows
        let termItems = items.filter { $0.appBundleID != Self.itermBundleID }
        if !termItems.isEmpty {
            guard let runningTerm = runningMap[Self.terminalBundleID] else {
                outcome.skipped += termItems.count
                return outcome
            }
            let targetDirs = Set(termItems.map { URLNormalizer.normalizeFilePath($0.target) })
            switch await fetchAppleTerminalTabs() {
            case .failure(let err):
                if mode == .hideWindows, let nsApp = NSRunningApplication(processIdentifier: runningTerm.pid), nsApp.hide() {
                    outcome.succeeded += termItems.count
                    outcome.details.append("隐藏终端")
                } else {
                    outcome.failed += termItems.count
                    outcome.warnings.append("查询终端失败：\(err.message)")
                }
            case .success(let tabs):
                let cwdByTTY = await resolveWorkingDirectories(forTTYs: tabs.map(\.tty))
                let allWindows = Set(tabs.map(\.windowIndex))
                let matchedWindows = Set(tabs.compactMap { t -> Int? in
                    guard let cwd = cwdByTTY[t.tty] else { return nil }
                    return targetDirs.contains(URLNormalizer.normalizeFilePath(cwd)) ? t.windowIndex : nil
                }).sorted(by: >)

                if matchedWindows.isEmpty {
                    outcome.skipped += termItems.count
                } else if mode == .hideWindows {
                    if Set(matchedWindows) == allWindows,
                       let nsApp = NSRunningApplication(processIdentifier: runningTerm.pid),
                       nsApp.hide() {
                        outcome.succeeded += matchedWindows.count
                        outcome.details.append("隐藏终端")
                    } else {
                        let lines = matchedWindows.map { wIdx in
                            """
                                try
                                    set miniaturized of window \(wIdx) to true
                                end try
                            """
                        }.joined(separator: "\n")
                        let script = """
                        tell application id "\(Self.terminalBundleID)"
                        \(lines)
                        end tell
                        """
                        _ = await AppleScriptRunner.run(script, timeoutSeconds: 6)
                        outcome.succeeded += matchedWindows.count
                        outcome.details.append("最小化终端 \(matchedWindows.count) 个窗口")
                    }
                } else {
                    let lines = matchedWindows.map { wIdx in
                        """
                            try
                                close window \(wIdx)
                            end try
                        """
                    }.joined(separator: "\n")
                    let script = """
                    tell application id "\(Self.terminalBundleID)"
                    \(lines)
                    end tell
                    """
                    switch await AppleScriptRunner.run(script, timeoutSeconds: 8) {
                    case .success:
                        outcome.succeeded += matchedWindows.count
                        outcome.details.append("终端：关闭 \(matchedWindows.count) 个窗口")
                    case .failure(let err):
                        outcome.failed += matchedWindows.count
                        outcome.warnings.append("关闭终端窗口失败：\(err.message)")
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
        let runningMap = Dictionary(uniqueKeysWithValues: runningApps.map { ($0.bundleID, $0) })
        var conflicts: [QuitAppConflict] = []

        let itermItems = items.filter { $0.appBundleID == Self.itermBundleID }
        if !itermItems.isEmpty,
           let running = runningMap[Self.itermBundleID],
           case .success(let sessions) = await fetchITermSessions() {
            let targetDirs = Set(itermItems.map { URLNormalizer.normalizeFilePath($0.target) })
            let cwdByTTY = await resolveWorkingDirectories(forTTYs: sessions.map(\.tty))
            let unrelatedDirs = sessions.compactMap { s -> String? in
                guard let cwd = cwdByTTY[s.tty] else { return nil }
                let norm = URLNormalizer.normalizeFilePath(cwd)
                return targetDirs.contains(norm) ? nil : URL(fileURLWithPath: norm).lastPathComponent
            }
            if !unrelatedDirs.isEmpty {
                conflicts.append(QuitAppConflict(
                    bundleID: running.bundleID,
                    appName: running.name,
                    workspaceItemCount: itermItems.count,
                    unrelatedCount: unrelatedDirs.count,
                    unitName: "个终端会话",
                    unrelatedSampleTitles: Array(unrelatedDirs.prefix(3))
                ))
            }
        }

        let termItems = items.filter { $0.appBundleID != Self.itermBundleID }
        if !termItems.isEmpty,
           let running = runningMap[Self.terminalBundleID],
           case .success(let tabs) = await fetchAppleTerminalTabs() {
            let targetDirs = Set(termItems.map { URLNormalizer.normalizeFilePath($0.target) })
            let cwdByTTY = await resolveWorkingDirectories(forTTYs: tabs.map(\.tty))
            let unrelatedDirs = tabs.compactMap { t -> String? in
                guard let cwd = cwdByTTY[t.tty] else { return nil }
                let norm = URLNormalizer.normalizeFilePath(cwd)
                return targetDirs.contains(norm) ? nil : URL(fileURLWithPath: norm).lastPathComponent
            }
            if !unrelatedDirs.isEmpty {
                conflicts.append(QuitAppConflict(
                    bundleID: running.bundleID,
                    appName: running.name,
                    workspaceItemCount: termItems.count,
                    unrelatedCount: unrelatedDirs.count,
                    unitName: "个终端窗口",
                    unrelatedSampleTitles: Array(unrelatedDirs.prefix(3))
                ))
            }
        }

        return conflicts
    }

    // MARK: - Helpers

    private struct ITermSessionInfo: Sendable {
        let windowIndex: Int
        let tabIndex: Int
        let sessionIndex: Int
        let tty: String
        let windowFrame: WindowFrame?
    }

    private struct AppleTerminalTabInfo: Sendable {
        let windowIndex: Int
        let tabIndex: Int
        let tty: String
        let windowFrame: WindowFrame?
    }

    private func fetchITermSessions() async -> Result<[ITermSessionInfo], AppleScriptError> {
        let script = """
        set colSep to "\(Self.colSep)"
        set rowSep to "\(Self.rowSep)"
        set outRows to {}
        tell application id "\(Self.itermBundleID)"
            repeat with wIdx from 1 to (count of windows)
                try
                    set w to window wIdx
                    set bStr to ""
                    try
                        set b to bounds of w
                        set bStr to ((item 1 of b) as text) & "," & ((item 2 of b) as text) & "," & ((item 3 of b) as text) & "," & ((item 4 of b) as text)
                    end try
                    repeat with tIdx from 1 to (count of tabs of w)
                        try
                            set t to tab tIdx of w
                            repeat with sIdx from 1 to (count of sessions of t)
                                try
                                    set s to session sIdx of t
                                    set ttyVal to tty of s
                                    if ttyVal is not missing value then
                                        set end of outRows to (wIdx as text) & colSep & (tIdx as text) & colSep & (sIdx as text) & colSep & (ttyVal as text) & colSep & bStr
                                    end if
                                end try
                            end repeat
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
            var result: [ITermSessionInfo] = []
            for row in text.components(separatedBy: Self.rowSep) where !row.isEmpty {
                let parts = row.components(separatedBy: Self.colSep)
                guard parts.count >= 4,
                      let wIdx = Int(parts[0]),
                      let tIdx = Int(parts[1]),
                      let sIdx = Int(parts[2]) else { continue }
                let tty = parts[3].trimmingCharacters(in: .whitespacesAndNewlines)
                let frame = parts.count >= 5 ? WindowFrame.fromAppleScriptBoundsCSV(parts[4]) : nil
                if !tty.isEmpty {
                    result.append(ITermSessionInfo(windowIndex: wIdx, tabIndex: tIdx, sessionIndex: sIdx, tty: tty, windowFrame: frame))
                }
            }
            return .success(result)
        }
    }

    private func fetchAppleTerminalTabs() async -> Result<[AppleTerminalTabInfo], AppleScriptError> {
        let script = """
        set colSep to "\(Self.colSep)"
        set rowSep to "\(Self.rowSep)"
        set outRows to {}
        tell application id "\(Self.terminalBundleID)"
            repeat with wIdx from 1 to (count of windows)
                try
                    set w to window wIdx
                    set bStr to ""
                    try
                        set b to bounds of w
                        set bStr to ((item 1 of b) as text) & "," & ((item 2 of b) as text) & "," & ((item 3 of b) as text) & "," & ((item 4 of b) as text)
                    end try
                    repeat with tIdx from 1 to (count of tabs of w)
                        try
                            set t to tab tIdx of w
                            set ttyVal to tty of t
                            if ttyVal is not missing value then
                                set end of outRows to (wIdx as text) & colSep & (tIdx as text) & colSep & (ttyVal as text) & colSep & bStr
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
            var result: [AppleTerminalTabInfo] = []
            for row in text.components(separatedBy: Self.rowSep) where !row.isEmpty {
                let parts = row.components(separatedBy: Self.colSep)
                guard parts.count >= 3,
                      let wIdx = Int(parts[0]),
                      let tIdx = Int(parts[1]) else { continue }
                let tty = parts[2].trimmingCharacters(in: .whitespacesAndNewlines)
                let frame = parts.count >= 4 ? WindowFrame.fromAppleScriptBoundsCSV(parts[3]) : nil
                if !tty.isEmpty {
                    result.append(AppleTerminalTabInfo(windowIndex: wIdx, tabIndex: tIdx, tty: tty, windowFrame: frame))
                }
            }
            return .success(result)
        }
    }

    /// Batch-resolves the active working directory of shell processes attached to the given TTY devices.
    private func resolveWorkingDirectories(forTTYs ttys: [String]) async -> [String: String] {
        let uniqueTTYs = Set(ttys)
        guard !uniqueTTYs.isEmpty else { return [:] }

        let shortToFull = Dictionary(uniqueKeysWithValues: uniqueTTYs.map { full in
            (full.replacingOccurrences(of: "/dev/", with: ""), full)
        })

        guard let psOut = await ProcessRunner.run(executablePath: "/bin/ps", arguments: ["-eo", "tty=,pid="], timeoutSeconds: 4) else {
            return [:]
        }

        // Map each tty to the highest PID (usually the foreground/child shell command)
        var pidByFullTTY: [String: Int] = [:]
        for line in psOut.stdout.split(separator: "\n") {
            let parts = line.split(whereSeparator: \.isWhitespace)
            guard parts.count >= 2,
                  let fullTTY = shortToFull[String(parts[0])],
                  let pid = Int(parts[1]) else { continue }
            if let existing = pidByFullTTY[fullTTY] {
                if pid > existing { pidByFullTTY[fullTTY] = pid }
            } else {
                pidByFullTTY[fullTTY] = pid
            }
        }

        guard !pidByFullTTY.isEmpty else { return [:] }
        let pidList = pidByFullTTY.values.map(String.init).joined(separator: ",")
        guard let lsofOut = await ProcessRunner.run(
            executablePath: "/usr/sbin/lsof",
            arguments: ["-a", "-d", "cwd", "-Fpn", "-p", pidList],
            timeoutSeconds: 4
        ) else {
            return [:]
        }

        var cwdByPID: [Int: String] = [:]
        var currentPID: Int?
        for line in lsofOut.stdout.split(separator: "\n") {
            if line.hasPrefix("p"), let pid = Int(line.dropFirst()) {
                currentPID = pid
            } else if line.hasPrefix("n"), let pid = currentPID {
                cwdByPID[pid] = String(line.dropFirst())
            }
        }

        var result: [String: String] = [:]
        for (fullTTY, pid) in pidByFullTTY {
            if let cwd = cwdByPID[pid] {
                result[fullTTY] = cwd
            }
        }
        return result
    }
}
