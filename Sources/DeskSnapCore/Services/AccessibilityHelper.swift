import AppKit
import ApplicationServices
import Foundation

public struct AXTabInfo: Sendable, Hashable {
    public let windowIndex: Int
    public let windowTitle: String
    public let windowFrame: WindowFrame?
    public let title: String
    public let helpText: String?
    public let isSelected: Bool

    public init(
        windowIndex: Int,
        windowTitle: String,
        windowFrame: WindowFrame?,
        title: String,
        helpText: String?,
        isSelected: Bool
    ) {
        self.windowIndex = windowIndex
        self.windowTitle = windowTitle
        self.windowFrame = windowFrame
        self.title = title
        self.helpText = helpText
        self.isSelected = isSelected
    }
}

public struct AXWindowSnapshot: Sendable {
    public let index: Int
    public let title: String
    public let documentPath: String?
    public let subrole: String
    public let isMinimized: Bool
    public let frame: WindowFrame?

    public init(
        index: Int,
        title: String,
        documentPath: String?,
        subrole: String,
        isMinimized: Bool,
        frame: WindowFrame? = nil
    ) {
        self.index = index
        self.title = title
        self.documentPath = documentPath
        self.subrole = subrole
        self.isMinimized = isMinimized
        self.frame = frame
    }
}

public enum AccessibilityHelper {
    public static func isGranted(prompt: Bool = false) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    public static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    public static func openAutomationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
        }
    }

    public static func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Counts visible standard (layer 0) on-screen windows for each PID using CoreGraphics.
    /// Works even before Accessibility permission is granted, so the UI can tell the user how many windows exist.
    public static func onScreenWindowCountsByPID() -> [pid_t: Int] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return [:]
        }
        var counts: [pid_t: Int] = [:]
        for info in list {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t else {
                continue
            }
            if let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
               let w = boundsDict["Width"] as? Double,
               let h = boundsDict["Height"] as? Double,
               (w < 100 || h < 60) {
                continue
            }
            counts[pid, default: 0] += 1
        }
        return counts
    }

    /// Lists visible standard windows (including position & size) for a given process ID via Accessibility API.
    public static func listWindows(for pid: pid_t) -> [AXWindowSnapshot] {
        guard isGranted(prompt: false) else { return [] }
        return autoreleasepool {
            let appElement = AXUIElementCreateApplication(pid)
            var windowsRef: CFTypeRef?
            let result = AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsRef)
            guard result == .success, let axWindows = windowsRef as? [AXUIElement] else {
                return []
            }

            var snapshots: [AXWindowSnapshot] = []
            for (idx, win) in axWindows.enumerated() {
                if let snap = snapshot(of: win, index: idx) {
                    snapshots.append(snap)
                }
            }
            return snapshots
        }
    }

    /// Gracefully closes windows of a process matching `predicate` by pressing their close button.
    @discardableResult
    public static func closeWindows(
        for pid: pid_t,
        matching predicate: (AXWindowSnapshot) -> Bool
    ) -> Int {
        guard isGranted(prompt: false) else { return 0 }
        let appElement = AXUIElementCreateApplication(pid)
        var windowsRef: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsRef)
        guard result == .success, let axWindows = windowsRef as? [AXUIElement] else {
            return 0
        }

        var targets: [AXUIElement] = []
        for (idx, win) in axWindows.enumerated() {
            guard let snap = snapshot(of: win, index: idx) else { continue }
            if predicate(snap) {
                targets.append(win)
            }
        }

        var closed = 0
        for win in targets {
            var closeButtonRef: CFTypeRef?
            let btnErr = AXUIElementCopyAttributeValue(win, kAXCloseButtonAttribute as CFString, &closeButtonRef)
            if btnErr == .success, let closeBtn = closeButtonRef {
                let pressErr = AXUIElementPerformAction(closeBtn as! AXUIElement, kAXPressAction as CFString)
                if pressErr == .success {
                    closed += 1
                    usleep(60_000)
                }
            }
        }
        return closed
    }

    /// Minimizes windows of `pid` matching `predicate`. If every standard window matches,
    /// callers may prefer hiding the entire app via `NSRunningApplication.hide()` instead.
    @discardableResult
    public static func minimizeWindows(
        for pid: pid_t,
        matching predicate: (AXWindowSnapshot) -> Bool
    ) -> (minimized: Int, totalWindows: Int) {
        guard isGranted(prompt: false) else { return (0, 0) }
        return autoreleasepool {
            let appElement = AXUIElementCreateApplication(pid)
            var windowsRef: CFTypeRef?
            let result = AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsRef)
            guard result == .success, let axWindows = windowsRef as? [AXUIElement] else {
                return (0, 0)
            }

            var standardPairs: [(AXUIElement, AXWindowSnapshot)] = []
            for (idx, win) in axWindows.enumerated() {
                if let snap = snapshot(of: win, index: idx) {
                    standardPairs.append((win, snap))
                }
            }

            let matching = standardPairs.filter { predicate($0.1) }
            guard !matching.isEmpty else { return (0, standardPairs.count) }

            // If every open window of this app belongs to the workspace, hide the whole app cleanly (no Dock clutter)
            if matching.count == standardPairs.count,
               let running = NSRunningApplication(processIdentifier: pid),
               running.hide() {
                return (matching.count, standardPairs.count)
            }

            var count = 0
            for (win, snap) in matching {
                if !snap.isMinimized {
                    if AXUIElementSetAttributeValue(win, kAXMinimizedAttribute as CFString, kCFBooleanTrue) == .success {
                        count += 1
                    }
                } else {
                    count += 1
                }
            }
            return (count, standardPairs.count)
        }
    }

    /// Unhides the app and unminimizes + raises any existing window matching `predicate`.
    /// Returns true if at least one matching window was already open and revealed.
    @discardableResult
    public static func revealExistingWindows(
        for pid: pid_t,
        restoreFrame: WindowFrame? = nil,
        matching predicate: (AXWindowSnapshot) -> Bool
    ) -> Bool {
        if let running = NSRunningApplication(processIdentifier: pid), running.isHidden {
            running.unhide()
        }
        guard isGranted(prompt: false) else { return false }
        return autoreleasepool {
            let appElement = AXUIElementCreateApplication(pid)
            var windowsRef: CFTypeRef?
            let result = AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsRef)
            guard result == .success, let axWindows = windowsRef as? [AXUIElement] else {
                return false
            }

            var revealed = false
            for (idx, win) in axWindows.enumerated() {
                guard let snap = snapshot(of: win, index: idx), predicate(snap) else { continue }
                if snap.isMinimized {
                    AXUIElementSetAttributeValue(win, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                }
                if let frame = restoreFrame?.clampedToCurrentScreens() {
                    _ = apply(frame: frame, to: win, currentlyMinimized: false)
                }
                AXUIElementPerformAction(win, kAXRaiseAction as CFString)
                revealed = true
            }
            return revealed
        }
    }

    /// Immediately positions and resizes the first matching window of `pid` to `frame`.
    @discardableResult
    public static func setWindowFrame(
        _ frame: WindowFrame,
        for pid: pid_t,
        matching predicate: (AXWindowSnapshot) -> Bool
    ) -> Bool {
        guard frame.isValid, isGranted(prompt: false) else { return false }
        let appElement = AXUIElementCreateApplication(pid)
        var windowsRef: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsRef)
        guard result == .success, let axWindows = windowsRef as? [AXUIElement] else {
            return false
        }

        let safeFrame = frame.clampedToCurrentScreens()
        for (idx, win) in axWindows.enumerated() {
            guard let snap = snapshot(of: win, index: idx), predicate(snap) else { continue }
            return apply(frame: safeFrame, to: win, currentlyMinimized: snap.isMinimized)
        }
        return false
    }

    /// Waits asynchronously for an app's newly opened window to appear, then applies its saved frame.
    @discardableResult
    public static func applyWindowFrameWithRetry(
        bundleID: String,
        frame: WindowFrame,
        matching predicate: @escaping @Sendable (AXWindowSnapshot) -> Bool,
        initialDelaySeconds: Double = 0.25,
        timeoutSeconds: Double = 6.0
    ) async -> Bool {
        guard frame.isValid, isGranted(prompt: false), !bundleID.isEmpty else { return false }
        if initialDelaySeconds > 0 {
            try? await Task.sleep(nanoseconds: UInt64(initialDelaySeconds * 1_000_000_000))
        }

        let deadline = Date().addingTimeInterval(timeoutSeconds)
        let lowerBID = bundleID.lowercased()

        while Date() < deadline {
            if let running = NSWorkspace.shared.runningApplications.first(where: {
                $0.bundleIdentifier?.lowercased() == lowerBID && !$0.isTerminated
            }) {
                let applied = setWindowFrame(frame, for: running.processIdentifier, matching: predicate)
                if applied {
                    // Brief verification re-apply for Electron/heavy apps that adjust size after initial layout
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    _ = setWindowFrame(frame, for: running.processIdentifier, matching: predicate)
                    return true
                }
            }
            try? await Task.sleep(nanoseconds: 220_000_000)
        }
        return false
    }

    /// Reads open document/tab titles listed inside the application's macOS Menu Bar "Window" / "窗口" menu.
    /// Fast (< 3ms) and works reliably even for Qt/custom-rendered apps whose tab bar hides child widgets.
    public static func discoverWindowMenuDocuments(for pid: pid_t) -> [String] {
        guard isGranted(prompt: false) else { return [] }
        return autoreleasepool {
            let appElement = AXUIElementCreateApplication(pid)
            var menuBarRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(appElement, kAXMenuBarAttribute as CFString, &menuBarRef) == .success,
                  let menuBar = menuBarRef else {
                return []
            }
            var barChildrenRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(menuBar as! AXUIElement, kAXChildrenAttribute as CFString, &barChildrenRef) == .success,
                  let barItems = barChildrenRef as? [AXUIElement] else {
                return []
            }

            let windowMenuNames: Set<String> = ["窗口", "window", "windows"]
            guard let windowBarItem = barItems.first(where: { item in
                let title = (copyStringAttribute(item, kAXTitleAttribute as CFString) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                return windowMenuNames.contains(title)
            }) else {
                return []
            }

            var subMenusRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(windowBarItem, kAXChildrenAttribute as CFString, &subMenusRef) == .success,
                  let subMenus = subMenusRef as? [AXUIElement],
                  let menu = subMenus.first else {
                return []
            }

            var itemsRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(menu, kAXChildrenAttribute as CFString, &itemsRef) == .success,
                  let menuItems = itemsRef as? [AXUIElement] else {
                return []
            }

            let systemMenuKeywords: [String] = [
                "最小化", "缩放", "填满", "居中", "移动", "调整大小", "将窗口", "平铺",
                "替换", "恢复", "标签页", "合并所有窗口", "前置全部窗口", "全部前置",
                "全屏幕", "进入全屏", "退出全屏", "隐藏", "显示", "关闭", "新建", "切换",
                "并排查看", "重排窗口", "全部重排", "拆分", "冻结", "同步滚动", "重设窗口",
                "minimize", "zoom", "fill", "center", "move", "resize", "tile",
                "show previous tab", "show next tab", "merge all windows", "bring all to front",
                "enter full screen", "exit full screen", "remove window from set", "cycle through",
                "view side by side", "arrange all", "synchronous scrolling", "reset window", "split", "freeze"
            ]

            var docs: [String] = []
            var seen = Set<String>()
            for mi in menuItems {
                let rawTitle = (copyStringAttribute(mi, kAXTitleAttribute as CFString) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !rawTitle.isEmpty else { continue }
                let lowerRaw = rawTitle.lowercased()
                if systemMenuKeywords.contains(where: { lowerRaw.contains($0) }) {
                    continue
                }
                if ignoredTabChromeTitles.contains(lowerRaw) {
                    continue
                }
                // macOS dialog menu commands end with "..." or "…" without a file extension — skip them
                let cleaned = cleanWindowMenuDocumentTitle(rawTitle)
                guard !cleaned.isEmpty else { continue }
                let lowerClean = cleaned.lowercased()
                if systemMenuKeywords.contains(where: { lowerClean.contains($0) }) {
                    continue
                }
                let hasDocExt = hasDocumentExtension(lowerClean)
                let markChar = copyStringAttribute(mi, kAXMenuItemMarkCharAttribute as CFString) ?? ""
                let looksLikeEllipsisCommand = (cleaned.hasSuffix("...") || cleaned.hasSuffix("…")) && !hasDocExt
                if looksLikeEllipsisCommand {
                    continue
                }

                // Keep numbered/marked window-menu document entries or filenames with a document extension
                let hadLeadingIndex = (cleaned != rawTitle)
                if hasDocExt || hadLeadingIndex || !markChar.isEmpty {
                    if seen.insert(lowerClean).inserted {
                        docs.append(cleaned)
                    }
                }
            }
            return docs
        }
    }

    /// Reopens a recently opened / cloud document inside an app (such as WPS Office) by locating
    /// the matching entry under its macOS Menu Bar `文件 (File)` -> `最近打开 / 打开最近使用 (Open Recent)` menu.
    @discardableResult
    public static func openDocumentFromFileRecentMenu(
        for pid: pid_t,
        matchingTitle rawTitle: String
    ) -> Bool {
        guard isGranted(prompt: false) else { return false }
        let targetNorm = normalizeDocumentMatchKey(rawTitle)
        guard !targetNorm.isEmpty else { return false }

        return autoreleasepool {
            let appElement = AXUIElementCreateApplication(pid)
            var menuBarRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(appElement, kAXMenuBarAttribute as CFString, &menuBarRef) == .success,
                  let menuBar = menuBarRef else {
                return false
            }
            var barChildrenRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(menuBar as! AXUIElement, kAXChildrenAttribute as CFString, &barChildrenRef) == .success,
                  let barItems = barChildrenRef as? [AXUIElement] else {
                return false
            }

            let fileMenuNames: Set<String> = ["文件", "file"]
            guard let fileBarItem = barItems.first(where: { item in
                let title = (copyStringAttribute(item, kAXTitleAttribute as CFString) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                return fileMenuNames.contains(title)
            }) else {
                return false
            }

            func findMatchInFileMenu(_ fileMenu: AXUIElement) -> (match: AXUIElement?, foundRecentSubmenuWithItems: Bool) {
                var itemsRef: CFTypeRef?
                guard AXUIElementCopyAttributeValue(fileMenu, kAXChildrenAttribute as CFString, &itemsRef) == .success,
                      let items = itemsRef as? [AXUIElement] else {
                    return (nil, false)
                }

                var foundRecentWithItems = false

                // 1. Prioritize any "最近" / "Recent" submenu first so we never collide with File commands
                for item in items {
                    let lower = (copyStringAttribute(item, kAXTitleAttribute as CFString) ?? "").lowercased()
                    guard lower.contains("最近") || lower.contains("recent") else { continue }
                    var subRef: CFTypeRef?
                    if AXUIElementCopyAttributeValue(item, kAXChildrenAttribute as CFString, &subRef) == .success,
                       let subs = subRef as? [AXUIElement],
                       let subMenu = subs.first {
                        var subItemsRef: CFTypeRef?
                        if AXUIElementCopyAttributeValue(subMenu, kAXChildrenAttribute as CFString, &subItemsRef) == .success,
                           let subItems = subItemsRef as? [AXUIElement] {
                            let nonEmptySubTitles = subItems.compactMap { copyStringAttribute($0, kAXTitleAttribute as CFString) }.filter { !$0.isEmpty }
                            if nonEmptySubTitles.count > 1 {
                                foundRecentWithItems = true
                            }
                            for subItem in subItems {
                                let subTitle = copyStringAttribute(subItem, kAXTitleAttribute as CFString) ?? ""
                                if matchesRecentDocumentTitle(subTitle, targetTitle: rawTitle, isInsideRecentSubmenu: true) {
                                    return (subItem, true)
                                }
                            }
                        }
                    }
                }

                // 2. Fallback: direct document-like items listed inside the File menu itself (e.g. "1 foo.xlsx")
                for item in items {
                    let title = copyStringAttribute(item, kAXTitleAttribute as CFString) ?? ""
                    if matchesRecentDocumentTitle(title, targetTitle: rawTitle, isInsideRecentSubmenu: false) {
                        return (item, foundRecentWithItems)
                    }
                }

                return (nil, foundRecentWithItems)
            }

            func readFileMenu() -> AXUIElement? {
                var fileMenusRef: CFTypeRef?
                guard AXUIElementCopyAttributeValue(fileBarItem, kAXChildrenAttribute as CFString, &fileMenusRef) == .success,
                      let fileMenus = fileMenusRef as? [AXUIElement] else {
                    return nil
                }
                return fileMenus.first
            }

            guard let fileMenu = readFileMenu() else {
                return false
            }

            // Strictly silent read-only check: NEVER press `fileBarItem` itself so we never visually
            // open/flicker or loop-click the app's top-left File menu when the item isn't listed there.
            let silentResult = findMatchInFileMenu(fileMenu)
            if let hit = silentResult.match {
                return AXUIElementPerformAction(hit, kAXPressAction as CFString) == .success
            }

            return false
        }
    }

    private static let nonDocumentFileMenuCommands: Set<String> = [
        "新建", "打开", "打开...", "打开…", "保存", "另存为", "另存为...", "另存为…",
        "导出", "打印", "打印...", "打印…", "关闭", "关闭窗口", "关闭标签页", "退出",
        "清除菜单", "清空", "清空列表", "更多", "全部", "云文档", "模板", "共享", "分享",
        "页面设置", "属性", "历史版本", "备份", "备份与恢复",
        "new", "open", "open...", "open…", "save", "save as", "save as...", "export",
        "print", "print...", "close", "close window", "close tab", "quit",
        "clear menu", "clear", "open recent", "recent files", "more", "share", "page setup"
    ]

    /// Safe matcher for macOS File / Open Recent menu items against a saved document title.
    public static func matchesRecentDocumentTitle(
        _ menuTitle: String,
        targetTitle: String,
        isInsideRecentSubmenu: Bool
    ) -> Bool {
        let rawTrimmed = menuTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawTrimmed.isEmpty else { return false }
        let rawLower = rawTrimmed.lowercased()
        if nonDocumentFileMenuCommands.contains(rawLower) {
            return false
        }
        if rawLower.contains("清除菜单") || rawLower.contains("clear menu") || rawLower.contains("清空最近") {
            return false
        }

        let cleanedMenu = cleanWindowMenuDocumentTitle(rawTrimmed)
        let normMenu = normalizeDocumentMatchKey(cleanedMenu)
        let cleanedTarget = cleanWindowMenuDocumentTitle(targetTitle)
        let normTarget = normalizeDocumentMatchKey(cleanedTarget)
        guard !normMenu.isEmpty, !normTarget.isEmpty else { return false }

        if !isInsideRecentSubmenu {
            let hadLeadingIndexOrBadge = (cleanedMenu != rawTrimmed)
            let looksLikeFile = hasDocumentExtension(normMenu) || hadLeadingIndexOrBadge || rawTrimmed.contains("/")
            guard looksLikeFile else { return false }
        }

        if normMenu == normTarget {
            return true
        }
        if normTarget.count >= 4 && normMenu.contains(normTarget) {
            return true
        }
        if (cleanedMenu.hasSuffix("…") || cleanedMenu.hasSuffix("...")) {
            let prefix = normMenu
                .replacingOccurrences(of: "…", with: "")
                .replacingOccurrences(of: "...", with: "")
            if prefix.count >= 5 && normTarget.hasPrefix(prefix) {
                return true
            }
        }
        let targetStem = normalizeDocumentMatchKey(URL(fileURLWithPath: cleanedTarget).deletingPathExtension().lastPathComponent)
        let menuStem = normalizeDocumentMatchKey(URL(fileURLWithPath: cleanedMenu).deletingPathExtension().lastPathComponent)
        if targetStem.count >= 4 {
            if menuStem == targetStem {
                return true
            }
            if isInsideRecentSubmenu && (normMenu == targetStem || menuStem == normTarget) {
                return true
            }
        }
        return false
    }

    public static func normalizeDocumentMatchKey(_ raw: String) -> String {
        cleanWindowMenuDocumentTitle(raw)
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
            .lowercased()
    }

    /// Strips menu numbering (e.g. `"1 "`, `"2 "`) and status badges (e.g. `"[只读]"`, `"[Read-Only]"`)
    /// from macOS Window menu document entries.
    public static func cleanWindowMenuDocumentTitle(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip leading numeric index like "1 " or "12 "
        if let range = s.range(of: #"^\d+\s+"#, options: .regularExpression) {
            s.removeSubrange(range)
        }
        // Strip leading status brackets like "[只读]", "[Read-Only]", "[兼容模式]", "[保护视图]"
        while let range = s.range(
            of: #"^\[(只读|Read-Only|兼容模式|已修改|保护视图|加密|云文档)\]\s*"#,
            options: [.regularExpression, .caseInsensitive]
        ) {
            s.removeSubrange(range)
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func hasDocumentExtension(_ lowerText: String) -> Bool {
        let docExts = [
            ".docx", ".doc", ".xlsx", ".xls", ".pptx", ".ppt", ".pdf",
            ".wps", ".et", ".dps", ".csv", ".txt", ".md", ".rtf",
            ".odt", ".ods", ".odp", ".pages", ".numbers", ".key"
        ]
        return docExts.contains(where: { lowerText.hasSuffix($0) })
    }

    /// Discovers tabs inside multi-tab windows (both native macOS `AXTabGroup` and custom/separate top tab-bar
    /// windows such as WPS Office's 33px borderless tab-bar overlay window).
    /// Uses breadth-first search (BFS) so shallow tab bars are always found before deep document trees.
    public static func discoverWindowTabs(
        for pid: pid_t,
        includeTopBarScan: Bool = false
    ) -> [AXTabInfo] {
        guard isGranted(prompt: false) else { return [] }
        return autoreleasepool {
            let appElement = AXUIElementCreateApplication(pid)
            if includeTopBarScan {
                // Ask Qt / CEF / Electron apps (like WPS Office) to expose their internal widget AX tree
                AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
                AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            }

            var windowsRef: CFTypeRef?
            let result = AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsRef)
            guard result == .success, let axWindows = windowsRef as? [AXUIElement] else {
                return []
            }

            // Pick a primary standard window frame as fallback frame for thin tab-bar overlay windows (e.g. WPS 33px bar)
            var primaryStandardFrame: WindowFrame?
            var primaryStandardTitle: String = ""
            for (idx, w) in axWindows.enumerated() {
                if let snap = snapshot(of: w, index: idx) {
                    if primaryStandardFrame == nil { primaryStandardFrame = snap.frame }
                    if primaryStandardTitle.isEmpty { primaryStandardTitle = snap.title }
                }
            }

            var results: [AXTabInfo] = []
            var globalSeen = Set<String>()

            for (winIdx, win) in axWindows.enumerated() {
                let rawPos = copyPointAttribute(win, kAXPositionAttribute as CFString)
                let rawSize = copySizeAttribute(win, kAXSizeAttribute as CFString)
                let rawTitle = copyStringAttribute(win, kAXTitleAttribute as CFString) ?? ""

                // Determine whether this is a normal window OR a thin borderless tab-bar overlay window (like WPS's 33px bar!)
                let isThinTabBarWindow: Bool
                if includeTopBarScan, let sz = rawSize, sz.width >= 300, sz.height >= 20, sz.height <= 68 {
                    isThinTabBarWindow = true
                } else {
                    isThinTabBarWindow = false
                }

                let winSnap: AXWindowSnapshot
                if let normalSnap = snapshot(of: win, index: winIdx) {
                    winSnap = normalSnap
                } else if isThinTabBarWindow {
                    let rawFrame = rawPos.flatMap { p in
                        rawSize.map { s in WindowFrame(x: Double(p.x), y: Double(p.y), width: Double(s.width), height: Double(s.height)) }
                    }
                    winSnap = AXWindowSnapshot(
                        index: 0,
                        title: rawTitle.isEmpty ? primaryStandardTitle : rawTitle,
                        documentPath: nil,
                        subrole: "AXTabBarWindow",
                        isMinimized: false,
                        frame: rawFrame ?? primaryStandardFrame
                    )
                } else {
                    continue
                }

                let winTabs = crawlTabsBFS(
                    in: win,
                    winSnap: winSnap,
                    reportFrame: isThinTabBarWindow ? (primaryStandardFrame ?? winSnap.frame) : winSnap.frame,
                    includeTopBarScan: includeTopBarScan,
                    isWholeWindowTabBar: isThinTabBarWindow
                )
                for tab in winTabs {
                    let key = tab.title.lowercased()
                    if globalSeen.insert(key).inserted {
                        results.append(tab)
                    }
                }
            }
            return results
        }
    }

    /// Attempts to close a single tab matching `targetTitle` inside an app's tabbed window via Accessibility.
    @discardableResult
    public static func closeWindowTab(
        for pid: pid_t,
        matchingTitle targetTitle: String,
        includeTopBarScan: Bool = false
    ) -> Bool {
        guard isGranted(prompt: false) else { return false }
        let cleanTarget = targetTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let targetStem = URL(fileURLWithPath: cleanTarget).deletingPathExtension().lastPathComponent
        guard !cleanTarget.isEmpty else { return false }

        return autoreleasepool {
            let appElement = AXUIElementCreateApplication(pid)
            var windowsRef: CFTypeRef?
            let result = AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsRef)
            guard result == .success, let axWindows = windowsRef as? [AXUIElement] else {
                return false
            }

            for (winIdx, win) in axWindows.enumerated() {
                let rawSize = copySizeAttribute(win, kAXSizeAttribute as CFString)
                let isThinBar = includeTopBarScan && (rawSize.map { $0.width >= 300 && $0.height >= 20 && $0.height <= 68 } ?? false)
                let winSnap = snapshot(of: win, index: winIdx) ?? (isThinBar
                    ? AXWindowSnapshot(index: winIdx, title: "", documentPath: nil, subrole: "", isMinimized: false, frame: nil)
                    : nil)
                guard let winSnap else { continue }

                if let tabElement = findTabElementBFS(
                    in: win,
                    winSnap: winSnap,
                    targetLower: cleanTarget,
                    targetStem: targetStem,
                    includeTopBarScan: includeTopBarScan,
                    isWholeWindowTabBar: isThinBar
                ) {
                    if let closeBtn = findCloseButton(in: tabElement) {
                        if AXUIElementPerformAction(closeBtn, kAXPressAction as CFString) == .success {
                            usleep(80_000)
                            return true
                        }
                    }
                    var closeBtnRef: CFTypeRef?
                    if AXUIElementCopyAttributeValue(tabElement, kAXCloseButtonAttribute as CFString, &closeBtnRef) == .success,
                       let closeBtn = closeBtnRef {
                        if AXUIElementPerformAction(closeBtn as! AXUIElement, kAXPressAction as CFString) == .success {
                            usleep(80_000)
                            return true
                        }
                    }
                }
            }
            return false
        }
    }

    // MARK: - Private AX Tab Crawling (BFS)

    private static let ignoredTabChromeTitles: Set<String> = [
        "", "+", "-", "×", "x", "关闭", "最小化", "最大化", "缩放", "全屏",
        "新建", "新建标签页", "文件", "开始", "插入", "页面", "引用", "审阅",
        "视图", "工具", "会员专享", "分享", "搜索", "首页", "云文档", "W365",
        "WPS AI", "wps office", "close", "minimize", "zoom", "new tab", "add tab"
    ]

    private static func crawlTabsBFS(
        in window: AXUIElement,
        winSnap: AXWindowSnapshot,
        reportFrame: WindowFrame?,
        includeTopBarScan: Bool,
        isWholeWindowTabBar: Bool
    ) -> [AXTabInfo] {
        var found: [AXTabInfo] = []
        var seenTitles = Set<String>()
        var queue: [(element: AXUIElement, depth: Int, insideTabGroup: Bool)] = [(window, 0, isWholeWindowTabBar)]
        var head = 0
        // Native macOS AXTabGroup always sits within depth 3 (~45 nodes, <2ms);
        // custom thin tab-bar scan stays bounded to <= 220 nodes (<25ms).
        let maxVisited = includeTopBarScan ? 220 : 48
        let maxDepth = includeTopBarScan ? 6 : 3

        func appendTab(title rawTitle: String, help: String?, isSelected: Bool) {
            let trimmed = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let lower = trimmed.lowercased()
            guard !ignoredTabChromeTitles.contains(lower) else { return }
            guard seenTitles.insert(lower).inserted else { return }
            found.append(AXTabInfo(
                windowIndex: winSnap.index + 1,
                windowTitle: winSnap.title,
                windowFrame: reportFrame,
                title: trimmed,
                helpText: help?.trimmingCharacters(in: .whitespacesAndNewlines),
                isSelected: isSelected
            ))
        }

        while head < queue.count && head < maxVisited {
            let current = queue[head]
            head += 1
            guard current.depth <= maxDepth else { continue }

            let element = current.element
            let role = copyStringAttribute(element, kAXRoleAttribute as CFString) ?? ""
            let isTabGroup = (role == (kAXTabGroupRole as String))
            let inTabContext = current.insideTabGroup || isTabGroup

            if inTabContext && (role == (kAXRadioButtonRole as String) || role == (kAXButtonRole as String) || role == "AXTab" || (isWholeWindowTabBar && role == (kAXStaticTextRole as String))) {
                let text = bestElementText(element)
                let help = copyStringAttribute(element, kAXHelpAttribute as CFString)
                let selected = (copyBoolAttribute(element, kAXValueAttribute as CFString) ?? false)
                    || (copyBoolAttribute(element, kAXSelectedAttribute as CFString) ?? false)
                if isWholeWindowTabBar {
                    if looksLikeDocumentOrTabLabel(text: text, help: help) {
                        appendTab(title: text, help: help, isSelected: selected)
                    }
                } else if !text.isEmpty {
                    appendTab(title: text, help: help, isSelected: selected)
                }
            } else if includeTopBarScan {
                let inTopBand: Bool
                if isWholeWindowTabBar {
                    inTopBand = true
                } else if let winFrame = winSnap.frame,
                          let pos = copyPointAttribute(element, kAXPositionAttribute as CFString),
                          let sz = copySizeAttribute(element, kAXSizeAttribute as CFString) {
                    let relY = Double(pos.y) - winFrame.y
                    inTopBand = relY >= -4 && relY <= 68 && sz.height >= 12 && sz.height <= 50 && sz.width >= 30
                } else {
                    inTopBand = false
                }

                if inTopBand {
                    let text = bestElementText(element)
                    let help = copyStringAttribute(element, kAXHelpAttribute as CFString)
                    if looksLikeDocumentOrTabLabel(text: text, help: help) {
                        let selected = (copyBoolAttribute(element, kAXValueAttribute as CFString) ?? false)
                            || (copyBoolAttribute(element, kAXSelectedAttribute as CFString) ?? false)
                        appendTab(title: text, help: help, isSelected: selected)
                    }
                }
            }

            if current.depth < maxDepth {
                if isTabGroup {
                    var tabsRef: CFTypeRef?
                    if AXUIElementCopyAttributeValue(element, kAXTabsAttribute as CFString, &tabsRef) == .success,
                       let tabElems = tabsRef as? [AXUIElement] {
                        for tabElem in tabElems {
                            queue.append((tabElem, current.depth + 1, true))
                        }
                    }
                }
                var childrenRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
                   let children = childrenRef as? [AXUIElement] {
                    for child in children {
                        queue.append((child, current.depth + 1, inTabContext))
                    }
                }
            }
        }

        return found
    }

    private static func findTabElementBFS(
        in window: AXUIElement,
        winSnap: AXWindowSnapshot,
        targetLower: String,
        targetStem: String,
        includeTopBarScan: Bool,
        isWholeWindowTabBar: Bool
    ) -> AXUIElement? {
        var queue: [(element: AXUIElement, depth: Int, insideTabGroup: Bool)] = [(window, 0, isWholeWindowTabBar)]
        var head = 0
        let maxVisited = 1400
        let maxDepth = 12

        let targetNorm = normalizeDocumentMatchKey(targetLower)
        let targetNormStem = normalizeDocumentMatchKey(targetStem)

        func matches(_ element: AXUIElement) -> Bool {
            let rawText = bestElementText(element)
            let text = rawText.lowercased()
            let help = (copyStringAttribute(element, kAXHelpAttribute as CFString) ?? "").lowercased()
            let cleanedText = text.replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "")
            if !cleanedText.isEmpty && (text.contains(targetLower) || (cleanedText.count >= 4 && targetLower.contains(cleanedText))) {
                return true
            }
            let normText = normalizeDocumentMatchKey(rawText)
            let normCleaned = normText.replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "")
            if !normCleaned.isEmpty && !targetNorm.isEmpty {
                if normText.contains(targetNorm) || (normCleaned.count >= 4 && targetNorm.contains(normCleaned)) {
                    return true
                }
            }
            if !targetStem.isEmpty && targetStem.count >= 2 && (text.contains(targetStem) || help.contains(targetStem)) {
                return true
            }
            if !targetNormStem.isEmpty && targetNormStem.count >= 2 && (normText.contains(targetNormStem) || normalizeDocumentMatchKey(help).contains(targetNormStem)) {
                return true
            }
            return false
        }

        while head < queue.count && head < maxVisited {
            let current = queue[head]
            head += 1
            guard current.depth <= maxDepth else { continue }

            let element = current.element
            let role = copyStringAttribute(element, kAXRoleAttribute as CFString) ?? ""
            let isTabGroup = (role == (kAXTabGroupRole as String))
            let inTabContext = current.insideTabGroup || isTabGroup

            if inTabContext && (role == (kAXRadioButtonRole as String) || role == (kAXButtonRole as String) || role == "AXTab") {
                if matches(element) { return element }
            } else if includeTopBarScan {
                let inTopBand: Bool
                if isWholeWindowTabBar {
                    inTopBand = true
                } else if let winFrame = winSnap.frame,
                          let pos = copyPointAttribute(element, kAXPositionAttribute as CFString),
                          let sz = copySizeAttribute(element, kAXSizeAttribute as CFString) {
                    let relY = Double(pos.y) - winFrame.y
                    inTopBand = relY >= -4 && relY <= 68 && sz.height >= 12 && sz.height <= 50
                } else {
                    inTopBand = false
                }
                if inTopBand && matches(element) {
                    return element
                }
            }

            if current.depth < maxDepth {
                var childrenRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
                   let children = childrenRef as? [AXUIElement] {
                    for child in children {
                        queue.append((child, current.depth + 1, inTabContext))
                    }
                }
            }
        }

        return nil
    }

    private static func findCloseButton(in tabElement: AXUIElement) -> AXUIElement? {
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(tabElement, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement] else {
            return nil
        }
        for child in children {
            let role = copyStringAttribute(child, kAXRoleAttribute as CFString) ?? ""
            if role == (kAXButtonRole as String) {
                let desc = (copyStringAttribute(child, kAXDescriptionAttribute as CFString) ?? "").lowercased()
                let title = (copyStringAttribute(child, kAXTitleAttribute as CFString) ?? "").lowercased()
                if desc.contains("close") || desc.contains("关闭") || title == "×" || title == "x" || children.count <= 2 {
                    return child
                }
            }
        }
        return nil
    }

    private static func bestElementText(_ element: AXUIElement) -> String {
        for attr in [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute] {
            if let str = copyStringAttribute(element, attr as CFString) {
                let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return ""
    }

    public static func looksLikeDocumentOrTabLabel(text: String, help: String?) -> Bool {
        let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard lower.count >= 2, !ignoredTabChromeTitles.contains(lower) else { return false }
        let docExts = [
            ".docx", ".doc", ".xlsx", ".xls", ".pptx", ".ppt", ".pdf",
            ".wps", ".et", ".dps", ".csv", ".txt", ".md", ".rtf",
            ".odt", ".ods", ".odp", ".pages", ".numbers", ".key"
        ]
        if docExts.contains(where: { lower.hasSuffix($0) }) {
            return true
        }
        if let help {
            let lowerHelp = help.lowercased()
            if docExts.contains(where: { lowerHelp.contains($0) }) || lowerHelp.hasPrefix("/") {
                return true
            }
        }
        // Truncated long filename in a narrow tab bar (e.g. "先进制造与机器人学院学生…")
        if (lower.hasSuffix("…") || lower.hasSuffix("...")) && lower.count >= 5 {
            return true
        }
        return false
    }

    // MARK: - Private AX Helpers

    private static func snapshot(of win: AXUIElement, index: Int) -> AXWindowSnapshot? {
        let subrole = copyStringAttribute(win, kAXSubroleAttribute as CFString) ?? ""
        if !subrole.isEmpty && subrole != (kAXStandardWindowSubrole as String) && subrole != (kAXDialogSubrole as String) {
            return nil
        }
        let title = copyStringAttribute(win, kAXTitleAttribute as CFString) ?? ""
        let rawDoc = copyStringAttribute(win, kAXDocumentAttribute as CFString)
        let docPath = rawDoc.flatMap { parseDocumentPath($0) }
        let minimized = copyBoolAttribute(win, kAXMinimizedAttribute as CFString) ?? false
        let frame = readWindowFrame(win, isMinimized: minimized)
        return AXWindowSnapshot(
            index: index,
            title: title,
            documentPath: docPath,
            subrole: subrole,
            isMinimized: minimized,
            frame: frame
        )
    }

    private static func readWindowFrame(_ win: AXUIElement, isMinimized: Bool) -> WindowFrame? {
        guard let pos = copyPointAttribute(win, kAXPositionAttribute as CFString),
              let size = copySizeAttribute(win, kAXSizeAttribute as CFString) else {
            return nil
        }
        let wf = WindowFrame(
            x: Double(pos.x),
            y: Double(pos.y),
            width: Double(size.width),
            height: Double(size.height),
            isMinimized: isMinimized
        )
        return wf.isValid ? wf : nil
    }

    private static func apply(frame: WindowFrame, to win: AXUIElement, currentlyMinimized: Bool) -> Bool {
        if currentlyMinimized && !frame.isMinimized {
            AXUIElementSetAttributeValue(win, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }

        // Standard macOS AX sequence: position -> size -> position (handles cross-monitor clamping cleanly)
        let posOK1 = setPointAttribute(win, kAXPositionAttribute as CFString, CGPoint(x: frame.x, y: frame.y))
        let sizeOK = setSizeAttribute(win, kAXSizeAttribute as CFString, CGSize(width: frame.width, height: frame.height))
        let posOK2 = setPointAttribute(win, kAXPositionAttribute as CFString, CGPoint(x: frame.x, y: frame.y))

        if frame.isMinimized {
            AXUIElementSetAttributeValue(win, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
        }
        return posOK1 || sizeOK || posOK2
    }

    private static func copyStringAttribute(_ element: AXUIElement, _ attribute: CFString) -> String? {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard err == .success, let str = value as? String else { return nil }
        return str
    }

    private static func copyBoolAttribute(_ element: AXUIElement, _ attribute: CFString) -> Bool? {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard err == .success, let num = value as? NSNumber else { return nil }
        return num.boolValue
    }

    private static func copyPointAttribute(_ element: AXUIElement, _ attribute: CFString) -> CGPoint? {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard err == .success, let axVal = value, CFGetTypeID(axVal) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        if AXValueGetValue(axVal as! AXValue, .cgPoint, &point) {
            return point
        }
        return nil
    }

    private static func copySizeAttribute(_ element: AXUIElement, _ attribute: CFString) -> CGSize? {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard err == .success, let axVal = value, CFGetTypeID(axVal) == AXValueGetTypeID() else { return nil }
        var size = CGSize.zero
        if AXValueGetValue(axVal as! AXValue, .cgSize, &size) {
            return size
        }
        return nil
    }

    private static func setPointAttribute(_ element: AXUIElement, _ attribute: CFString, _ point: CGPoint) -> Bool {
        var pt = point
        guard let axVal = AXValueCreate(.cgPoint, &pt) else { return false }
        return AXUIElementSetAttributeValue(element, attribute, axVal) == .success
    }

    private static func setSizeAttribute(_ element: AXUIElement, _ attribute: CFString, _ size: CGSize) -> Bool {
        var sz = size
        guard let axVal = AXValueCreate(.cgSize, &sz) else { return false }
        return AXUIElementSetAttributeValue(element, attribute, axVal) == .success
    }

    public static func parseDocumentPath(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("file://") {
            if let url = URL(string: trimmed) {
                return URLNormalizer.normalizeFilePath(url.path)
            }
            let stripped = String(trimmed.dropFirst("file://".count))
            let decoded = stripped.removingPercentEncoding ?? stripped
            return URLNormalizer.normalizeFilePath(decoded)
        }
        if trimmed.hasPrefix("/") || trimmed.hasPrefix("~") {
            return URLNormalizer.normalizeFilePath(trimmed)
        }
        return nil
    }
}
