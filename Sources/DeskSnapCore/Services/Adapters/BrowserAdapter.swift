import AppKit
import Foundation

public struct BrowserAdapter: AppAdapter {
    public let name = "浏览器适配器"

    public enum Dialect: Sendable {
        case chromium
        case safari
        case arcLike
    }

    public struct BrowserSpec: Sendable {
        public let bundleID: String
        public let defaultName: String
        public let dialect: Dialect
        public let supportsNewWindowTabCreation: Bool
    }

    public static let supportedBrowsers: [BrowserSpec] = [
        BrowserSpec(bundleID: "com.google.Chrome", defaultName: "Google Chrome", dialect: .chromium, supportsNewWindowTabCreation: true),
        BrowserSpec(bundleID: "com.google.Chrome.canary", defaultName: "Google Chrome Canary", dialect: .chromium, supportsNewWindowTabCreation: true),
        BrowserSpec(bundleID: "io.ungoogled-software.ungoogled-chromium", defaultName: "Chromium", dialect: .chromium, supportsNewWindowTabCreation: true),
        BrowserSpec(bundleID: "org.chromium.Chromium", defaultName: "Chromium", dialect: .chromium, supportsNewWindowTabCreation: true),
        BrowserSpec(bundleID: "com.microsoft.edgemac", defaultName: "Microsoft Edge", dialect: .chromium, supportsNewWindowTabCreation: true),
        BrowserSpec(bundleID: "com.brave.Browser", defaultName: "Brave Browser", dialect: .chromium, supportsNewWindowTabCreation: true),
        BrowserSpec(bundleID: "company.thebrowser.Browser", defaultName: "Arc", dialect: .arcLike, supportsNewWindowTabCreation: false),
        BrowserSpec(bundleID: "dk.kildahl.cra", defaultName: "Cra", dialect: .arcLike, supportsNewWindowTabCreation: false),
        BrowserSpec(bundleID: "com.bot.pc.doubao", defaultName: "豆包", dialect: .chromium, supportsNewWindowTabCreation: true),
        BrowserSpec(bundleID: "company.thebrowser.dia", defaultName: "Dia", dialect: .arcLike, supportsNewWindowTabCreation: false),
        BrowserSpec(bundleID: "ai.perplexity.comet", defaultName: "Comet", dialect: .chromium, supportsNewWindowTabCreation: true),
        BrowserSpec(bundleID: "com.vivaldi.Vivaldi", defaultName: "Vivaldi", dialect: .chromium, supportsNewWindowTabCreation: true),
        BrowserSpec(bundleID: "com.operasoftware.Opera", defaultName: "Opera", dialect: .chromium, supportsNewWindowTabCreation: true),
        BrowserSpec(bundleID: "com.apple.Safari", defaultName: "Safari", dialect: .safari, supportsNewWindowTabCreation: true),
        BrowserSpec(bundleID: "com.apple.SafariTechnologyPreview", defaultName: "Safari Technology Preview", dialect: .safari, supportsNewWindowTabCreation: true)
    ]

    private static let colSep = "<<<DS_COL>>>"
    private static let rowSep = "<<<DS_ROW>>>"

    private final class SpecCache: @unchecked Sendable {
        private let lock = NSLock()
        private var cache: [String: BrowserSpec?] = [:]

        func lookup(_ key: String) -> (found: Bool, spec: BrowserSpec?) {
            lock.lock()
            defer { lock.unlock() }
            if let existing = cache[key] {
                return (true, existing)
            }
            return (false, nil)
        }

        func store(_ key: String, spec: BrowserSpec?) {
            lock.lock()
            defer { lock.unlock() }
            cache[key] = spec
        }
    }

    private static let dynamicSpecCache = SpecCache()

    public init() {}

    private func spec(for bundleID: String, bundleURL: URL? = nil) -> BrowserSpec? {
        let lower = bundleID.lowercased()
        if let known = Self.supportedBrowsers.first(where: { $0.bundleID.lowercased() == lower }) {
            return known
        }
        let cached = Self.dynamicSpecCache.lookup(lower)
        if cached.found {
            return cached.spec
        }
        // Dynamic discovery: inspect Info.plist/.sdef once per bundleID and cache the result
        let resolvedURL = bundleURL ?? AppLauncherHelper.appURL(forBundleID: bundleID)
        guard let appURL = resolvedURL,
              let bundle = Bundle(url: appURL),
              let sdefName = bundle.object(forInfoDictionaryKey: "OSAScriptingDefinition") as? String,
              !sdefName.isEmpty else {
            Self.dynamicSpecCache.store(lower, spec: nil)
            return nil
        }
        let sdefURL = appURL.appendingPathComponent("Contents/Resources").appendingPathComponent(sdefName)
        guard let xml = try? String(contentsOf: sdefURL, encoding: .utf8),
              xml.contains("<class name=\"tab\""),
              (xml.contains("name=\"URL\"") || xml.contains("code=\"URL \"")) else {
            Self.dynamicSpecCache.store(lower, spec: nil)
            return nil
        }
        let isArcLike = xml.contains("AppleScriptSpaceWrapper") || (xml.contains("name=\"location\"") && xml.contains("unpinned"))
        let isSafariLike = !isArcLike && xml.contains("name=\"document\"") && !xml.contains("name=\"title\"")
        let dialect: Dialect = isArcLike ? .arcLike : (isSafariLike ? .safari : .chromium)
        let supportsNewWin = !isArcLike && xml.contains("active tab")
        let appName = appURL.deletingPathExtension().lastPathComponent
        let discovered = BrowserSpec(
            bundleID: bundleID,
            defaultName: appName,
            dialect: dialect,
            supportsNewWindowTabCreation: supportsNewWin
        )
        Self.dynamicSpecCache.store(lower, spec: discovered)
        return discovered
    }

    public func canHandle(item: WorkspaceItem) -> Bool {
        item.kind == .webURL
    }

    public func capture(
        runningApps: [RunningAppInfo],
        alreadyHandledBundleIDs: Set<String>,
        settings: AppSettings
    ) async -> AdapterCaptureOutput {
        var output = AdapterCaptureOutput()

        for app in runningApps {
            guard !alreadyHandledBundleIDs.contains(app.bundleID),
                  !settings.isIgnored(bundleID: app.bundleID),
                  let browser = spec(for: app.bundleID, bundleURL: app.bundleURL) else {
                continue
            }

            let result = await fetchLiveTabs(bundleID: app.bundleID, dialect: browser.dialect)
            switch result {
            case .success(let tabs):
                output.handledBundleIDs.insert(app.bundleID)
                // Supplement window frame from Accessibility for browsers whose AppleScript lacks `bounds` (e.g. Cra, Arc)
                let axFrames: [Int: WindowFrame]
                if tabs.contains(where: { $0.windowFrame == nil }) && AccessibilityHelper.isGranted(prompt: false) {
                    let axWins = AccessibilityHelper.listWindows(for: app.pid)
                    var map: [Int: WindowFrame] = [:]
                    for (idx, w) in axWins.enumerated() {
                        if let f = w.frame { map[idx + 1] = f }
                    }
                    axFrames = map
                } else {
                    axFrames = [:]
                }

                for tab in tabs {
                    if settings.ignoreInternalBrowserPages && URLNormalizer.isInternalBrowserURL(tab.url) {
                        continue
                    }
                    let cleanTitle = tab.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    let displayTitle = cleanTitle.isEmpty ? tab.url : cleanTitle
                    let host = URL(string: tab.url)?.host ?? tab.url
                    let resolvedFrame = tab.windowFrame ?? axFrames[tab.windowIndex]
                    let item = WorkspaceItem(
                        kind: .webURL,
                        title: displayTitle,
                        subtitle: host,
                        target: tab.url,
                        appBundleID: app.bundleID,
                        appName: app.name,
                        windowFrame: resolvedFrame,
                        metadata: ["windowGroup": "\(tab.windowIndex)"]
                    )
                    output.items.append(item)
                }
            case .failure(let err):
                // Do not swallow bundleID on failure so DocumentAppAdapter can still list its open windows as fallback
                if err.isPermissionDenied {
                    output.warnings.append("未能读取 \(app.name) 标签页：请在「系统设置 → 隐私与安全性 → 自动化」中允许 DeskSnap 控制 \(app.name)。")
                } else {
                    output.warnings.append("读取 \(app.name) 失败：\(err.message)")
                }
            }
        }

        return output
    }

    public func open(items: [WorkspaceItem], settings: AppSettings) async -> AdapterActionOutcome {
        var outcome = AdapterActionOutcome()
        let groupedByBrowser = Dictionary(grouping: items, by: { $0.appBundleID })

        for (bundleID, browserItems) in groupedByBrowser {
            let validPairs: [(item: WorkspaceItem, url: URL)] = browserItems.compactMap { item in
                guard let url = URL(string: item.target.trimmingCharacters(in: .whitespacesAndNewlines)),
                      url.scheme != nil else {
                    outcome.failed += 1
                    outcome.warnings.append("无效网址：\(item.target)")
                    return nil
                }
                return (item, url)
            }
            guard !validPairs.isEmpty else { continue }

            let appName = browserItems.first?.appName ?? bundleID
            let browser = spec(for: bundleID)

            // Duplicate-free reveal: if browser is already running, unhide/unminimize already-open tabs instead of duplicating them
            var pairsToOpen = validPairs
            if let runningApp = AppLauncherHelper.runningApplication(forBundleID: bundleID) {
                if runningApp.isHidden {
                    runningApp.unhide()
                }
                if let browser,
                   case .success(let liveTabs) = await fetchLiveTabs(bundleID: bundleID, dialect: browser.dialect),
                   !liveTabs.isEmpty {
                    let liveByNormalizedURL = Dictionary(grouping: liveTabs, by: { URLNormalizer.normalizeWebURL($0.url) })
                    var alreadyOpenCount = 0
                    var windowsToReveal = Set<Int>()
                    var missingPairs: [(item: WorkspaceItem, url: URL)] = []

                    for pair in validPairs {
                        let norm = URLNormalizer.normalizeWebURL(pair.item.target)
                        if let existingTabs = liveByNormalizedURL[norm], !existingTabs.isEmpty {
                            alreadyOpenCount += 1
                            for t in existingTabs { windowsToReveal.insert(t.windowIndex) }
                        } else {
                            missingPairs.append(pair)
                        }
                    }

                    if alreadyOpenCount > 0 {
                        await setBrowserWindowsMinimized(
                            bundleID: bundleID,
                            dialect: browser.dialect,
                            windowIndices: Array(windowsToReveal),
                            minimized: false
                        )
                        outcome.succeeded += alreadyOpenCount
                        outcome.details.append("\(appName)：唤回 \(alreadyOpenCount) 个已打开网页")
                    }
                    pairsToOpen = missingPairs
                }
            }

            guard !pairsToOpen.isEmpty else { continue }

            // When restoring window layout, preserve original multi-window grouping (each windowGroup -> its own window + bounds)
            let windowBatches: [[(item: WorkspaceItem, url: URL)]]
            if settings.restoreWindowLayout && settings.openBrowserTabsInNewWindow {
                let byGroup = Dictionary(grouping: pairsToOpen) { pair in
                    pair.item.metadata["windowGroup"] ?? "default"
                }
                let sortedKeys = byGroup.keys.sorted { lhs, rhs in
                    if let li = Int(lhs), let ri = Int(rhs) { return li < ri }
                    return lhs < rhs
                }
                windowBatches = sortedKeys.compactMap { byGroup[$0] }
            } else {
                windowBatches = [pairsToOpen]
            }

            if settings.openBrowserTabsInNewWindow,
               let browser,
               browser.supportsNewWindowTabCreation,
               AppLauncherHelper.appURL(forBundleID: bundleID) != nil {
                var openedCount = 0
                var fellBack = false
                for batch in windowBatches {
                    let urls = batch.map { $0.url.absoluteString }
                    let targetFrame: WindowFrame? = settings.restoreWindowLayout
                        ? batch.compactMap(\.item.windowFrame).first?.clampedToCurrentScreens()
                        : nil
                    let script = buildOpenScript(
                        bundleID: bundleID,
                        dialect: browser.dialect,
                        urls: urls,
                        frame: targetFrame
                    )
                    let res = await AppleScriptRunner.run(script, timeoutSeconds: 12)
                    switch res {
                    case .success:
                        openedCount += batch.count
                    case .failure(let err):
                        if err.isPermissionDenied && !fellBack {
                            outcome.warnings.append("\(appName) 缺少自动化权限，已改为系统方式打开网页。")
                        }
                        fellBack = true
                        let ok = await AppLauncherHelper.openURLs(batch.map(\.url), withAppBundleID: bundleID)
                        if ok {
                            openedCount += batch.count
                        } else {
                            outcome.failed += batch.count
                            outcome.warnings.append("无法打开 \(appName) 的 \(batch.count) 个网页")
                        }
                    }
                }
                if openedCount > 0 {
                    outcome.succeeded += openedCount
                    outcome.details.append("\(appName)：打开 \(openedCount) 个网页")
                }
                continue
            }

            // Fallback (e.g. Arc, Firefox, or open-in-new-window disabled)
            let ok = await AppLauncherHelper.openURLs(pairsToOpen.map(\.url), withAppBundleID: bundleID)
            if ok {
                outcome.succeeded += pairsToOpen.count
                outcome.details.append("\(appName)：打开 \(pairsToOpen.count) 个网页")
                if settings.restoreWindowLayout,
                   let frame = pairsToOpen.compactMap(\.item.windowFrame).first {
                    _ = await AccessibilityHelper.applyWindowFrameWithRetry(
                        bundleID: bundleID,
                        frame: frame,
                        matching: { $0.index == 0 },
                        timeoutSeconds: 4.0
                    )
                }
            } else {
                outcome.failed += pairsToOpen.count
                outcome.warnings.append("无法打开 \(appName) 的 \(pairsToOpen.count) 个网页")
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
        let grouped = Dictionary(grouping: items, by: { $0.appBundleID })

        for (bundleID, groupItems) in grouped {
            let appName = groupItems.first?.appName ?? bundleID
            guard let runningInfo = runningMap[bundleID.lowercased()] else {
                outcome.skipped += groupItems.count
                continue
            }
            guard let browser = spec(for: bundleID) else {
                if mode == .hideWindows, let nsApp = NSRunningApplication(processIdentifier: runningInfo.pid), nsApp.hide() {
                    outcome.succeeded += groupItems.count
                    outcome.details.append("隐藏 \(appName)")
                } else {
                    outcome.skipped += groupItems.count
                    outcome.warnings.append("\(appName) 暂不支持按标签页精准关闭，已跳过。")
                }
                continue
            }

            let targetNormalized = Set(groupItems.map { URLNormalizer.normalizeWebURL($0.target) })
            let liveResult = await fetchLiveTabs(bundleID: bundleID, dialect: browser.dialect)
            switch liveResult {
            case .failure(let err):
                if mode == .hideWindows, let nsApp = NSRunningApplication(processIdentifier: runningInfo.pid), nsApp.hide() {
                    outcome.succeeded += groupItems.count
                    outcome.details.append("隐藏 \(appName)")
                } else {
                    outcome.failed += groupItems.count
                    if err.isPermissionDenied {
                        outcome.warnings.append("无法操作 \(appName) 标签页：缺少自动化权限。")
                    } else {
                        outcome.warnings.append("查询 \(appName) 标签页失败：\(err.message)")
                    }
                }
            case .success(let liveTabs):
                let matched = liveTabs.filter { tab in
                    targetNormalized.contains(URLNormalizer.normalizeWebURL(tab.url))
                }
                if matched.isEmpty {
                    outcome.skipped += groupItems.count
                    continue
                }

                if mode == .hideWindows {
                    let allWindows = Set(liveTabs.map(\.windowIndex))
                    let matchedWindows = Set(matched.map(\.windowIndex))
                    if matchedWindows == allWindows,
                       let nsApp = NSRunningApplication(processIdentifier: runningInfo.pid),
                       nsApp.hide() {
                        outcome.succeeded += matched.count
                        outcome.details.append("隐藏 \(appName)（\(matched.count) 个网页）")
                    } else {
                        await setBrowserWindowsMinimized(
                            bundleID: bundleID,
                            dialect: browser.dialect,
                            windowIndices: Array(matchedWindows),
                            minimized: true
                        )
                        outcome.succeeded += matched.count
                        outcome.details.append("最小化 \(appName) \(matchedWindows.count) 个窗口")
                    }
                    continue
                }

                let closeLines: String
                if browser.dialect == .arcLike {
                    // Close by unique tab ID in Arc/Cra so pinned/favorite sidebar items are never touched
                    closeLines = matched.compactMap { tab -> String? in
                        guard !tab.tabID.isEmpty else { return nil }
                        let escapedID = AppleScriptRunner.escape(tab.tabID)
                        return """
                            try
                                close (first tab of window \(tab.windowIndex) whose id is "\(escapedID)")
                            end try
                        """
                    }.joined(separator: "\n")
                } else {
                    let sorted = matched.sorted { lhs, rhs in
                        if lhs.windowIndex != rhs.windowIndex {
                            return lhs.windowIndex > rhs.windowIndex
                        }
                        return lhs.tabIndex > rhs.tabIndex
                    }

                    closeLines = sorted.map { tab in
                        """
                            try
                                close tab \(tab.tabIndex) of window \(tab.windowIndex)
                            end try
                        """
                    }.joined(separator: "\n")
                }

                let script = """
                tell application id "\(AppleScriptRunner.escape(bundleID))"
                \(closeLines)
                end tell
                """
                let closeRes = await AppleScriptRunner.run(script, timeoutSeconds: 10)
                switch closeRes {
                case .success:
                    outcome.succeeded += matched.count
                    outcome.details.append("\(appName)：关闭 \(matched.count) 个标签页")
                case .failure(let err):
                    outcome.failed += matched.count
                    outcome.warnings.append("关闭 \(appName) 标签页失败：\(err.message)")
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
        let grouped = Dictionary(grouping: items, by: { $0.appBundleID })
        var conflicts: [QuitAppConflict] = []

        for (bundleID, groupItems) in grouped {
            guard let running = runningMap[bundleID.lowercased()],
                  let browser = spec(for: bundleID) else { continue }
            guard case .success(let liveTabs) = await fetchLiveTabs(bundleID: bundleID, dialect: browser.dialect) else {
                continue
            }
            let targetNormalized = Set(groupItems.map { URLNormalizer.normalizeWebURL($0.target) })
            let unrelatedTabs = liveTabs.filter { tab in
                if settings.ignoreInternalBrowserPages && URLNormalizer.isInternalBrowserURL(tab.url) {
                    return false
                }
                return !targetNormalized.contains(URLNormalizer.normalizeWebURL(tab.url))
            }
            if !unrelatedTabs.isEmpty {
                let sampleTitles = unrelatedTabs.prefix(3).map { tab -> String in
                    let t = tab.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !t.isEmpty { return t }
                    return URL(string: tab.url)?.host ?? tab.url
                }
                conflicts.append(QuitAppConflict(
                    bundleID: running.bundleID,
                    appName: running.name,
                    workspaceItemCount: groupItems.count,
                    unrelatedCount: unrelatedTabs.count,
                    unitName: "个标签页",
                    unrelatedSampleTitles: sampleTitles
                ))
            }
        }
        return conflicts
    }

    private func setBrowserWindowsMinimized(
        bundleID: String,
        dialect: Dialect,
        windowIndices: [Int],
        minimized: Bool
    ) async {
        guard !windowIndices.isEmpty else { return }
        let prop = (dialect == .safari) ? "miniaturized" : "minimized"
        let boolStr = minimized ? "true" : "false"
        let lines = windowIndices.sorted().map { wIdx in
            """
                try
                    set \(prop) of window \(wIdx) to \(boolStr)
                end try
            """
        }.joined(separator: "\n")
        let activateLine = minimized ? "" : "    activate\n"
        let script = """
        tell application id "\(AppleScriptRunner.escape(bundleID))"
        \(activateLine)\(lines)
        end tell
        """
        _ = await AppleScriptRunner.run(script, timeoutSeconds: 6)
    }

    // MARK: - Helpers

    private struct LiveTab: Sendable {
        let windowIndex: Int
        let tabIndex: Int
        let tabID: String
        let url: String
        let title: String
        let windowFrame: WindowFrame?
    }

    private func fetchLiveTabs(bundleID: String, dialect: Dialect) async -> Result<[LiveTab], AppleScriptError> {
        let escapedBID = AppleScriptRunner.escape(bundleID)
        let script: String

        if dialect == .arcLike {
            // Arc / Cra / Dia: bulk-fetch tab properties in 4 AppleEvents per window (up to 30x faster with 100+ pinned bookmarks),
            // strictly keeping only active `unpinned` tabs in the active space.
            script = """
            set colSep to "\(Self.colSep)"
            set rowSep to "\(Self.rowSep)"
            set outRows to {}
            tell application id "\(escapedBID)"
                set winCount to count of windows
                repeat with wIdx from 1 to winCount
                    try
                        set w to window wIdx
                        set useBulk to false
                        try
                            set sp to active space of w
                            set locs to location of every tab of sp
                            set urls to URL of every tab of sp
                            set ttls to title of every tab of sp
                            set tids to id of every tab of sp
                            set useBulk to true
                            repeat with tIdx from 1 to (count of locs)
                                set loc to (item tIdx of locs) as text
                                if loc is "unpinned" or loc is "" then
                                    set u to item tIdx of urls
                                    if u is not missing value then
                                        set ttl to ""
                                        try
                                            set ttl to (item tIdx of ttls) as text
                                        end try
                                        set tid to ""
                                        try
                                            set tid to (item tIdx of tids) as text
                                        end try
                                        set end of outRows to (wIdx as text) & colSep & (tIdx as text) & colSep & (u as text) & colSep & ttl & colSep & "" & colSep & tid
                                    end if
                                end if
                            end repeat
                        end try
                        if not useBulk then
                            set tabList to {}
                            try
                                set tabList to tabs of (active space of w)
                            on error
                                set tabList to tabs of w
                            end try
                            set tIdx to 0
                            repeat with t in tabList
                                set tIdx to tIdx + 1
                                try
                                    set loc to ""
                                    try
                                        set loc to location of t as text
                                    end try
                                    if loc is "unpinned" or loc is "" then
                                        set u to URL of t
                                        set ttl to ""
                                        try
                                            set ttl to title of t as text
                                        end try
                                        set tid to ""
                                        try
                                            set tid to id of t as text
                                        end try
                                        if u is not missing value then
                                            set end of outRows to (wIdx as text) & colSep & (tIdx as text) & colSep & (u as text) & colSep & ttl & colSep & "" & colSep & tid
                                        end if
                                    end if
                                end try
                            end repeat
                        end if
                    end try
                end repeat
            end tell
            set AppleScript's text item delimiters to rowSep
            set outText to outRows as text
            set AppleScript's text item delimiters to ""
            return outText
            """
        } else {
            let titleProp = (dialect == .safari) ? "name" : "title"
            // Bulk-fetch URL & title lists per window (2 AppleEvents per window instead of 2*N)
            script = """
            set colSep to "\(Self.colSep)"
            set rowSep to "\(Self.rowSep)"
            set outRows to {}
            tell application id "\(escapedBID)"
                set winCount to count of windows
                repeat with wIdx from 1 to winCount
                    try
                        set w to window wIdx
                        set bStr to ""
                        try
                            set b to bounds of w
                            set bStr to ((item 1 of b) as text) & "," & ((item 2 of b) as text) & "," & ((item 3 of b) as text) & "," & ((item 4 of b) as text)
                        end try
                        set useBulk to false
                        try
                            set urls to URL of every tab of w
                            set ttls to \(titleProp) of every tab of w
                            set useBulk to true
                            repeat with tIdx from 1 to (count of urls)
                                set u to item tIdx of urls
                                if u is not missing value then
                                    set ttl to ""
                                    try
                                        set ttl to (item tIdx of ttls) as text
                                    end try
                                    set end of outRows to (wIdx as text) & colSep & (tIdx as text) & colSep & (u as text) & colSep & ttl & colSep & bStr & colSep & ""
                                end if
                            end repeat
                        end try
                        if not useBulk then
                            set tabCount to count of tabs of w
                            repeat with tIdx from 1 to tabCount
                                try
                                    set t to tab tIdx of w
                                    set u to URL of t
                                    set ttl to ""
                                    try
                                        set ttl to \(titleProp) of t
                                    end try
                                    if u is not missing value then
                                        set end of outRows to (wIdx as text) & colSep & (tIdx as text) & colSep & (u as text) & colSep & (ttl as text) & colSep & bStr & colSep & ""
                                    end if
                                end try
                            end repeat
                        end if
                    end try
                end repeat
            end tell
            set AppleScript's text item delimiters to rowSep
            set outText to outRows as text
            set AppleScript's text item delimiters to ""
            return outText
            """
        }

        let res = await AppleScriptRunner.run(script, timeoutSeconds: 8)
        switch res {
        case .failure(let err):
            return .failure(err)
        case .success(let text):
            guard !text.isEmpty else { return .success([]) }
            let rows = text.components(separatedBy: Self.rowSep)
            var tabs: [LiveTab] = []
            for row in rows where !row.isEmpty {
                let parts = row.components(separatedBy: Self.colSep)
                guard parts.count >= 3,
                      let wIdx = Int(parts[0]),
                      let tIdx = Int(parts[1]) else {
                    continue
                }
                let url = parts[2].trimmingCharacters(in: .whitespacesAndNewlines)
                let title = parts.count >= 4 ? parts[3] : ""
                let frame = parts.count >= 5 ? WindowFrame.fromAppleScriptBoundsCSV(parts[4]) : nil
                let tabID = parts.count >= 6 ? parts[5].trimmingCharacters(in: .whitespacesAndNewlines) : ""
                guard !url.isEmpty else { continue }
                tabs.append(LiveTab(windowIndex: wIdx, tabIndex: tIdx, tabID: tabID, url: url, title: title, windowFrame: frame))
            }
            return .success(tabs)
        }
    }

    private func buildOpenScript(bundleID: String, dialect: Dialect, urls: [String], frame: WindowFrame?) -> String {
        let escapedBID = AppleScriptRunner.escape(bundleID)
        guard let first = urls.first else { return "" }
        let rest = Array(urls.dropFirst())

        let boundsLineChromium: String
        let boundsLineSafari: String
        if let frame {
            let b = frame.appleScriptBounds
            boundsLineChromium = """
                try
                    set bounds of newWin to {\(b.left), \(b.top), \(b.right), \(b.bottom)}
                end try
            """
            boundsLineSafari = """
                try
                    set bounds of front window to {\(b.left), \(b.top), \(b.right), \(b.bottom)}
                end try
            """
        } else {
            boundsLineChromium = ""
            boundsLineSafari = ""
        }

        switch dialect {
        case .chromium, .arcLike:
            let extraTabs = rest.map { u in
                "    make new tab at end of tabs of newWin with properties {URL:\"\(AppleScriptRunner.escape(u))\"}"
            }.joined(separator: "\n")
            return """
            tell application id "\(escapedBID)"
                activate
                set newWin to make new window
                set URL of active tab of newWin to "\(AppleScriptRunner.escape(first))"
            \(extraTabs)
            \(boundsLineChromium)
            end tell
            """

        case .safari:
            let extraTabs = rest.map { u in
                "        make new tab at end of tabs with properties {URL:\"\(AppleScriptRunner.escape(u))\"}"
            }.joined(separator: "\n")
            return """
            tell application id "\(escapedBID)"
                activate
                make new document with properties {URL:"\(AppleScriptRunner.escape(first))"}
                tell front window
            \(extraTabs)
                end tell
            \(boundsLineSafari)
            end tell
            """
        }
    }
}
