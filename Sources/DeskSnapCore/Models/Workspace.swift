import AppKit
import Foundation

public struct WindowFrame: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var isMinimized: Bool

    public init(x: Double, y: Double, width: Double, height: Double, isMinimized: Bool = false) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.isMinimized = isMinimized
    }

    public var isValid: Bool {
        width >= 120 && height >= 80 && x.isFinite && y.isFinite && width.isFinite && height.isFinite
    }

    /// AppleScript `{left, top, right, bottom}` integer tuple.
    public var appleScriptBounds: (left: Int, top: Int, right: Int, bottom: Int) {
        let l = Int(x.rounded())
        let t = Int(y.rounded())
        let r = Int((x + width).rounded())
        let b = Int((y + height).rounded())
        return (l, t, r, b)
    }

    public var displayText: String {
        "\(Int(width.rounded()))×\(Int(height.rounded())) @ (\(Int(x.rounded())), \(Int(y.rounded())))"
    }

    /// Creates a WindowFrame from AppleScript `{left, top, right, bottom}` coordinates.
    public static func fromAppleScriptBounds(left: Double, top: Double, right: Double, bottom: Double) -> WindowFrame? {
        let w = right - left
        let h = bottom - top
        let frame = WindowFrame(x: left, y: top, width: w, height: h)
        return frame.isValid ? frame : nil
    }

    /// Parses comma-separated AppleScript bounds `"left,top,right,bottom"`.
    public static func fromAppleScriptBoundsCSV(_ raw: String) -> WindowFrame? {
        let nums = raw
            .split(separator: ",")
            .compactMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        guard nums.count == 4 else { return nil }
        return fromAppleScriptBounds(left: nums[0], top: nums[1], right: nums[2], bottom: nums[3])
    }

    /// Ensures the restored window stays reachable on currently connected displays
    /// (e.g., if an external monitor was disconnected since the snapshot was taken).
    public func clampedToVisibleScreens(visibleTopLeftRects: [CGRect]) -> WindowFrame {
        guard !visibleTopLeftRects.isEmpty else { return self }
        let savedRect = CGRect(x: x, y: y, width: width, height: height)

        // Check if at least a reasonable portion of the title bar is visible on any connected screen
        let titleBarProbe = CGRect(x: x + 20, y: y + 4, width: max(40, width - 40), height: 24)
        for screenRect in visibleTopLeftRects {
            if screenRect.intersects(titleBarProbe) {
                return self
            }
        }

        // Otherwise clamp cleanly into the primary screen (first rect)
        let primary = visibleTopLeftRects[0]
        let clampedW = min(width, primary.width)
        let clampedH = min(height, primary.height)
        let clampedX = min(max(savedRect.minX, primary.minX), primary.maxX - clampedW)
        let clampedY = min(max(savedRect.minY, primary.minY), primary.maxY - clampedH)
        return WindowFrame(
            x: clampedX,
            y: clampedY,
            width: clampedW,
            height: clampedH,
            isMinimized: isMinimized
        )
    }

    /// Returns visible screen frames converted into macOS global top-left coordinates (matching AX & AppleScript).
    public static func currentVisibleScreenTopLeftRects() -> [CGRect] {
        let screens = NSScreen.screens
        guard let primaryHeight = screens.first?.frame.height else { return [] }
        return screens.map { screen in
            let vf = screen.visibleFrame
            let topLeftY = primaryHeight - vf.maxY
            return CGRect(x: vf.minX, y: topLeftY, width: vf.width, height: vf.height)
        }
    }

    public func clampedToCurrentScreens() -> WindowFrame {
        clampedToVisibleScreens(visibleTopLeftRects: Self.currentVisibleScreenTopLeftRects())
    }
}

public enum ItemKind: String, Codable, CaseIterable, Sendable {
    case webURL
    case folder
    case codeWorkspace
    case document
    case terminal
    case deepLink
    case app

    public var displayName: String {
        switch self {
        case .webURL: return "网页"
        case .folder: return "文件夹"
        case .codeWorkspace: return "代码项目"
        case .document: return "文档"
        case .terminal: return "终端"
        case .deepLink: return "应用页面"
        case .app: return "应用程序"
        }
    }

    public var symbolName: String {
        switch self {
        case .webURL: return "globe"
        case .folder: return "folder.fill"
        case .codeWorkspace: return "chevron.left.forwardslash.chevron.right"
        case .document: return "doc.text.fill"
        case .terminal: return "terminal.fill"
        case .deepLink: return "link"
        case .app: return "app.fill"
        }
    }

    public var sortOrder: Int {
        switch self {
        case .webURL: return 0
        case .codeWorkspace: return 1
        case .folder: return 2
        case .document: return 3
        case .terminal: return 4
        case .deepLink: return 5
        case .app: return 6
        }
    }
}

public enum WorkspaceAccentColor: String, Codable, CaseIterable, Sendable, Identifiable {
    case blue
    case indigo
    case purple
    case pink
    case orange
    case green
    case teal
    case slate

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .blue: return "海蓝"
        case .indigo: return "靛蓝"
        case .purple: return "紫罗兰"
        case .pink: return "绯红"
        case .orange: return "暖橙"
        case .green: return "翠绿"
        case .teal: return "青碧"
        case .slate: return "石墨"
        }
    }
}

public struct WorkspaceItem: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var kind: ItemKind
    public var title: String
    public var subtitle: String?
    public var target: String
    public var appBundleID: String
    public var appName: String
    public var isEnabled: Bool
    public var windowFrame: WindowFrame?
    public var metadata: [String: String]
    public var addedAt: Date

    public init(
        id: UUID = UUID(),
        kind: ItemKind,
        title: String,
        subtitle: String? = nil,
        target: String,
        appBundleID: String,
        appName: String,
        isEnabled: Bool = true,
        windowFrame: WindowFrame? = nil,
        metadata: [String: String] = [:],
        addedAt: Date = Date()
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.target = target
        self.appBundleID = appBundleID
        self.appName = appName
        self.isEnabled = isEnabled
        self.windowFrame = windowFrame
        self.metadata = metadata
        self.addedAt = addedAt
    }

    /// Canonical key used for deduplication when capturing or merging items.
    public var dedupKey: String {
        let normalizedTarget: String
        switch kind {
        case .webURL:
            normalizedTarget = URLNormalizer.normalizeWebURL(target)
        case .folder, .codeWorkspace, .document, .terminal:
            let trimmedTarget = target.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedTarget.isEmpty {
                let fallbackTitle = metadata["tabTitle"] ?? title
                normalizedTarget = "virtual:\(AccessibilityHelper.normalizeDocumentMatchKey(fallbackTitle))"
            } else {
                normalizedTarget = URLNormalizer.normalizeFilePath(trimmedTarget)
            }
        case .deepLink:
            normalizedTarget = target.trimmingCharacters(in: .whitespacesAndNewlines)
        case .app:
            let winTitle = (metadata["windowTitle"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let winIdx = metadata["windowIndex"] ?? ""
            if !winTitle.isEmpty {
                normalizedTarget = "\(appBundleID.lowercased())|\(winTitle)"
            } else if !winIdx.isEmpty {
                normalizedTarget = "\(appBundleID.lowercased())|#\(winIdx)"
            } else {
                normalizedTarget = appBundleID.lowercased()
            }
        }
        return "\(kind.rawValue)|\(appBundleID.lowercased())|\(normalizedTarget)"
    }

    public var displaySubtitle: String {
        if let subtitle, !subtitle.isEmpty {
            return subtitle
        }
        switch kind {
        case .webURL:
            if let url = URL(string: target), let host = url.host {
                return host
            }
            return target
        case .folder, .codeWorkspace, .document, .terminal:
            if target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return appName
            }
            return URLNormalizer.abbreviateHome(target)
        case .deepLink:
            return target
        case .app:
            return appName
        }
    }
}

public struct Workspace: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var icon: String
    public var accentColor: WorkspaceAccentColor
    public var notes: String
    public var items: [WorkspaceItem]
    public var createdAt: Date
    public var updatedAt: Date
    public var lastOpenedAt: Date?

    public init(
        id: UUID = UUID(),
        name: String,
        icon: String = "square.stack.3d.up.fill",
        accentColor: WorkspaceAccentColor = .blue,
        notes: String = "",
        items: [WorkspaceItem] = [],
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        lastOpenedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.icon = icon
        self.accentColor = accentColor
        self.notes = notes
        self.items = items
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastOpenedAt = lastOpenedAt
    }

    public var enabledItems: [WorkspaceItem] {
        items.filter(\.isEnabled)
    }

    public var summaryText: String {
        let counts = Dictionary(grouping: enabledItems, by: \.kind)
            .map { (kind: $0.key, count: $0.value.count) }
            .sorted { $0.kind.sortOrder < $1.kind.sortOrder }
        if counts.isEmpty {
            return "空工作区"
        }
        return counts.map { "\($0.count) \($0.kind.displayName)" }.joined(separator: " · ")
    }
}

public enum QuitConflictAction: String, Codable, CaseIterable, Sendable, Identifiable {
    case closeWorkspaceWindowsOnly
    case forceQuitApp

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .closeWorkspaceWindowsOnly: return "仅关闭本工作区窗口"
        case .forceQuitApp: return "无视其它直接退出"
        }
    }

    public var shortTitle: String {
        switch self {
        case .closeWorkspaceWindowsOnly: return "只关对应窗口"
        case .forceQuitApp: return "直接退出软件"
        }
    }

    public var symbolName: String {
        switch self {
        case .closeWorkspaceWindowsOnly: return "macwindow.badge.minus"
        case .forceQuitApp: return "power.circle.fill"
        }
    }
}

public enum WorkspaceCloseMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case hideWindows
    case closeWindows
    case quitApps

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .hideWindows: return "隐藏窗口"
        case .closeWindows: return "关闭窗口但不退出"
        case .quitApps: return "直接退出软件"
        }
    }

    public var shortActionTitle: String {
        switch self {
        case .hideWindows: return "一键隐藏"
        case .closeWindows: return "一键关闭"
        case .quitApps: return "一键退出"
        }
    }

    public var symbolName: String {
        switch self {
        case .hideWindows: return "eye.slash"
        case .closeWindows: return "xmark.circle.fill"
        case .quitApps: return "power.circle.fill"
        }
    }

    public var description: String {
        switch self {
        case .hideWindows:
            return "仅隐藏或最小化相关窗口，保留网页登录态与编辑进度；下次一键打开时直接唤回不重复创建。"
        case .closeWindows:
            return "精准关闭属于该工作区的网页标签、文件夹、代码和文档窗口，软件本身保留运行。"
        case .quitApps:
            return "向该工作区关联的所有软件发送优雅退出指令（相当于 ⌘Q，彻底释放内存；访达仅关闭窗口）。"
        }
    }
}

public struct GlobalHotkeyShortcut: Codable, Equatable, Hashable, Sendable {
    public var keyCode: UInt32
    /// Carbon modifier mask: cmdKey=256, shiftKey=512, optionKey=2048, controlKey=4096
    public var carbonModifiers: UInt32

    public static let cmdMask: UInt32 = 256       // cmdKey
    public static let shiftMask: UInt32 = 512     // shiftKey
    public static let optionMask: UInt32 = 2048   // optionKey
    public static let controlMask: UInt32 = 4096  // controlKey

    /// Default global shortcut: ⌥⌘D (kVK_ANSI_D = 2)
    public static let defaultShortcut = GlobalHotkeyShortcut(
        keyCode: 2,
        carbonModifiers: optionMask | cmdMask
    )

    public init(keyCode: UInt32, carbonModifiers: UInt32) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
    }

    public var displayString: String {
        var result = ""
        if (carbonModifiers & Self.controlMask) != 0 { result += "⌃" }
        if (carbonModifiers & Self.optionMask) != 0 { result += "⌥" }
        if (carbonModifiers & Self.shiftMask) != 0 { result += "⇧" }
        if (carbonModifiers & Self.cmdMask) != 0 { result += "⌘" }
        result += Self.keyName(for: keyCode)
        return result
    }

    public var isValid: Bool {
        let hasMainModifier = (carbonModifiers & (Self.cmdMask | Self.optionMask | Self.controlMask)) != 0
        let isFunctionKey = Self.functionKeyCodes.contains(keyCode)
        return hasMainModifier || isFunctionKey
    }

    private static let functionKeyCodes: Set<UInt32> = [
        122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111 // F1..F12
    ]

    public static func keyName(for keyCode: UInt32) -> String {
        switch keyCode {
        case 0: return "A"
        case 1: return "S"
        case 2: return "D"
        case 3: return "F"
        case 4: return "H"
        case 5: return "G"
        case 6: return "Z"
        case 7: return "X"
        case 8: return "C"
        case 9: return "V"
        case 11: return "B"
        case 12: return "Q"
        case 13: return "W"
        case 14: return "E"
        case 15: return "R"
        case 16: return "Y"
        case 17: return "T"
        case 18: return "1"
        case 19: return "2"
        case 20: return "3"
        case 21: return "4"
        case 22: return "6"
        case 23: return "5"
        case 24: return "="
        case 25: return "9"
        case 26: return "7"
        case 27: return "-"
        case 28: return "8"
        case 29: return "0"
        case 30: return "]"
        case 31: return "O"
        case 32: return "U"
        case 33: return "["
        case 34: return "I"
        case 35: return "P"
        case 36: return "↩"
        case 37: return "L"
        case 38: return "J"
        case 39: return "'"
        case 40: return "K"
        case 41: return ";"
        case 42: return "\\"
        case 43: return ","
        case 44: return "/"
        case 45: return "N"
        case 46: return "M"
        case 47: return "."
        case 48: return "⇥"
        case 49: return "Space"
        case 50: return "`"
        case 51: return "⌫"
        case 96: return "F5"
        case 97: return "F6"
        case 98: return "F7"
        case 99: return "F3"
        case 100: return "F8"
        case 101: return "F9"
        case 103: return "F11"
        case 109: return "F10"
        case 111: return "F12"
        case 118: return "F4"
        case 120: return "F2"
        case 122: return "F1"
        case 123: return "←"
        case 124: return "→"
        case 125: return "↓"
        case 126: return "↑"
        default: return "Key\(keyCode)"
        }
    }
}

public enum AppVisibilityMode: String, Sendable {
    case menuBarAndDock
    case menuBarOnly
    case dockOnly
    case hiddenHotkeyOnly

    public var title: String {
        switch self {
        case .menuBarAndDock: return "完整模式（菜单栏 + 程序坞）"
        case .menuBarOnly: return "轻量菜单栏模式（已隐藏程序坞）"
        case .dockOnly: return "标准应用模式（已隐藏菜单栏）"
        case .hiddenHotkeyOnly: return "静默隐身模式（双隐藏）"
        }
    }

    public var description: String {
        switch self {
        case .menuBarAndDock:
            return "顶部菜单栏和底部程序坞均可见，随时点击图标打开或切换工作区。"
        case .menuBarOnly:
            return "从底部程序坞与 ⌘Tab 切换器中完全隐藏，仅常驻顶部菜单栏，最适合轻量后台使用。"
        case .dockOnly:
            return "不占用顶部菜单栏空间（适合刘海屏 MacBook），像普通 App 一样仅在底部程序坞显示。"
        case .hiddenHotkeyOnly:
            return "菜单栏与程序坞均不显示图标，零视觉打扰。随时按全局快捷键 ⌥⌘D 或通过聚焦搜索 (Spotlight) 打开 DeskSnap 即可唤出主窗口。"
        }
    }
}

public struct AppSettings: Codable, Equatable, Sendable {
    public var ignoredBundleIDs: [String]
    public var ignoreInternalBrowserPages: Bool
    public var openBrowserTabsInNewWindow: Bool
    public var quitAppOnlyItemsOnClose: Bool
    public var restoreWindowLayout: Bool
    public var showInMenuBar: Bool
    public var showInDock: Bool
    public var enableGlobalHotkey: Bool
    public var globalHotkey: GlobalHotkeyShortcut
    public var defaultCloseMode: WorkspaceCloseMode
    public var promptOnQuitConflict: Bool
    public var defaultQuitConflictPolicy: QuitConflictAction
    /// Maps lowercased app bundle ID -> remembered quit conflict action.
    public var perAppQuitConflictPolicies: [String: QuitConflictAction]

    public init(
        ignoredBundleIDs: [String] = AppSettings.defaultIgnoredBundleIDs,
        ignoreInternalBrowserPages: Bool = true,
        openBrowserTabsInNewWindow: Bool = true,
        quitAppOnlyItemsOnClose: Bool = false,
        restoreWindowLayout: Bool = true,
        showInMenuBar: Bool = true,
        showInDock: Bool = true,
        enableGlobalHotkey: Bool = true,
        globalHotkey: GlobalHotkeyShortcut = .defaultShortcut,
        defaultCloseMode: WorkspaceCloseMode = .closeWindows,
        promptOnQuitConflict: Bool = true,
        defaultQuitConflictPolicy: QuitConflictAction = .closeWorkspaceWindowsOnly,
        perAppQuitConflictPolicies: [String: QuitConflictAction] = [:]
    ) {
        self.ignoredBundleIDs = ignoredBundleIDs
        self.ignoreInternalBrowserPages = ignoreInternalBrowserPages
        self.openBrowserTabsInNewWindow = openBrowserTabsInNewWindow
        self.quitAppOnlyItemsOnClose = quitAppOnlyItemsOnClose
        self.restoreWindowLayout = restoreWindowLayout
        self.showInMenuBar = showInMenuBar
        self.showInDock = showInDock
        self.enableGlobalHotkey = enableGlobalHotkey
        self.globalHotkey = globalHotkey
        self.defaultCloseMode = defaultCloseMode
        self.promptOnQuitConflict = promptOnQuitConflict
        self.defaultQuitConflictPolicy = defaultQuitConflictPolicy
        self.perAppQuitConflictPolicies = perAppQuitConflictPolicies
    }

    public func rememberedQuitConflictPolicy(for bundleID: String) -> QuitConflictAction? {
        perAppQuitConflictPolicies[bundleID.lowercased()]
    }

    public mutating func setRememberedQuitConflictPolicy(_ action: QuitConflictAction?, for bundleID: String) {
        let key = bundleID.lowercased()
        if let action {
            perAppQuitConflictPolicies[key] = action
        } else {
            perAppQuitConflictPolicies.removeValue(forKey: key)
        }
    }

    public var visibilityMode: AppVisibilityMode {
        switch (showInMenuBar, showInDock) {
        case (true, true): return .menuBarAndDock
        case (true, false): return .menuBarOnly
        case (false, true): return .dockOnly
        case (false, false): return .hiddenHotkeyOnly
        }
    }

    private enum CodingKeys: String, CodingKey {
        case ignoredBundleIDs
        case ignoreInternalBrowserPages
        case openBrowserTabsInNewWindow
        case quitAppOnlyItemsOnClose
        case restoreWindowLayout
        case showInMenuBar
        case showInDock
        case enableGlobalHotkey
        case globalHotkey
        case defaultCloseMode
        case promptOnQuitConflict
        case defaultQuitConflictPolicy
        case perAppQuitConflictPolicies
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ignoredBundleIDs = try c.decodeIfPresent([String].self, forKey: .ignoredBundleIDs) ?? Self.defaultIgnoredBundleIDs
        ignoreInternalBrowserPages = try c.decodeIfPresent(Bool.self, forKey: .ignoreInternalBrowserPages) ?? true
        openBrowserTabsInNewWindow = try c.decodeIfPresent(Bool.self, forKey: .openBrowserTabsInNewWindow) ?? true
        quitAppOnlyItemsOnClose = try c.decodeIfPresent(Bool.self, forKey: .quitAppOnlyItemsOnClose) ?? false
        restoreWindowLayout = try c.decodeIfPresent(Bool.self, forKey: .restoreWindowLayout) ?? true
        showInMenuBar = try c.decodeIfPresent(Bool.self, forKey: .showInMenuBar) ?? true
        showInDock = try c.decodeIfPresent(Bool.self, forKey: .showInDock) ?? true
        enableGlobalHotkey = try c.decodeIfPresent(Bool.self, forKey: .enableGlobalHotkey) ?? true
        globalHotkey = try c.decodeIfPresent(GlobalHotkeyShortcut.self, forKey: .globalHotkey) ?? .defaultShortcut
        defaultCloseMode = try c.decodeIfPresent(WorkspaceCloseMode.self, forKey: .defaultCloseMode) ?? .closeWindows
        promptOnQuitConflict = try c.decodeIfPresent(Bool.self, forKey: .promptOnQuitConflict) ?? true
        defaultQuitConflictPolicy = try c.decodeIfPresent(QuitConflictAction.self, forKey: .defaultQuitConflictPolicy) ?? .closeWorkspaceWindowsOnly
        perAppQuitConflictPolicies = try c.decodeIfPresent([String: QuitConflictAction].self, forKey: .perAppQuitConflictPolicies) ?? [:]
    }

    public static let defaultIgnoredBundleIDs: [String] = [
        "com.desksnap.app",
        "com.tencent.xinWeChat",
        "com.tencent.qq",
        "com.electron.lark",
        "ru.keepcoder.Telegram",
        "com.apple.systempreferences",
        "com.apple.ActivityMonitor",
        "com.apple.Spotlight",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui",
        "com.lwouis.alt-tab-macos",
        "com.hegenberg.BetterTouchTool",
        "org.pqrs.Karabiner-Elements.Settings",
        "com.raycast.macos",
        "com.runningwithcrayons.Alfred",
        "com.nssurge.surge-mac",
        "io.github.clash-verge-rev.clash-verge-rev",
        "com.bitwarden.desktop",
        "com.1password.1password",
        "com.apple.Music",
        "com.spotify.client"
    ]

    public func isIgnored(bundleID: String) -> Bool {
        let lower = bundleID.lowercased()
        return ignoredBundleIDs.contains { $0.lowercased() == lower }
    }
}

public enum URLNormalizer {
    public static func normalizeWebURL(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmed) else {
            return trimmed.lowercased()
        }
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        if components.path == "/" {
            components.path = ""
        } else if components.path.hasSuffix("/") {
            components.path = String(components.path.dropLast())
        }
        return components.string ?? trimmed
    }

    public static func normalizeFilePath(_ raw: String) -> String {
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.hasPrefix("file://"), let url = URL(string: path) {
            path = url.path
        }
        path = (path as NSString).expandingTildeInPath
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        if standardized.count > 1 && standardized.hasSuffix("/") {
            return String(standardized.dropLast())
        }
        return standardized
    }

    public static func abbreviateHome(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path == home {
            return "~"
        }
        if path.hasPrefix(home + "/") {
            return "~" + String(path.dropFirst(home.count))
        }
        return path
    }

    public static func isInternalBrowserURL(_ raw: String) -> Bool {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.isEmpty { return true }
        let prefixes = [
            "chrome://",
            "chrome-extension://",
            "edge://",
            "brave://",
            "arc://",
            "cra://",
            "doubao://",
            "vivaldi://",
            "opera://",
            "about:",
            "favorites://",
            "safari-resource://",
            "devtools://"
        ]
        return prefixes.contains { lower.hasPrefix($0) }
    }
}

public enum WorkspaceIconCatalog {
    public static let icons: [String] = [
        "square.stack.3d.up.fill",
        "briefcase.fill",
        "doc.text.magnifyingglass",
        "chevron.left.forwardslash.chevron.right",
        "graduationcap.fill",
        "book.closed.fill",
        "cpu.fill",
        "paintbrush.fill",
        "chart.bar.xaxis",
        "globe.asia.australia.fill",
        "flask.fill",
        "terminal.fill",
        "folder.badge.gearshape",
        "lightbulb.fill",
        "hammer.fill",
        "sparkles"
    ]
}
