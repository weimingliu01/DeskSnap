import Foundation

public struct CaptureCandidate: Identifiable, Hashable, Sendable {
    public var id: UUID { item.id }
    public var item: WorkspaceItem
    public var isSelected: Bool
    public var sourceAdapter: String

    public init(item: WorkspaceItem, isSelected: Bool = true, sourceAdapter: String) {
        self.item = item
        self.isSelected = isSelected
        self.sourceAdapter = sourceAdapter
    }
}

public struct CaptureResult: Sendable {
    public var candidates: [CaptureCandidate]
    public var warnings: [String]
    public var capturedAt: Date

    public init(candidates: [CaptureCandidate], warnings: [String] = [], capturedAt: Date = Date()) {
        self.candidates = candidates
        self.warnings = warnings
        self.capturedAt = capturedAt
    }
}

public struct ActionReport: Sendable {
    public enum Operation: String, Sendable {
        case open = "打开"
        case hide = "隐藏"
        case close = "关闭"
        case quit = "退出"
        case switchWorkspace = "切换"

        public static func from(closeMode: WorkspaceCloseMode) -> Operation {
            switch closeMode {
            case .hideWindows: return .hide
            case .closeWindows: return .close
            case .quitApps: return .quit
            }
        }
    }

    public var operation: Operation
    public var workspaceName: String
    public var succeededCount: Int
    public var skippedCount: Int
    public var failedCount: Int
    public var details: [String]
    public var warnings: [String]

    public init(
        operation: Operation,
        workspaceName: String,
        succeededCount: Int = 0,
        skippedCount: Int = 0,
        failedCount: Int = 0,
        details: [String] = [],
        warnings: [String] = []
    ) {
        self.operation = operation
        self.workspaceName = workspaceName
        self.succeededCount = succeededCount
        self.skippedCount = skippedCount
        self.failedCount = failedCount
        self.details = details
        self.warnings = warnings
    }

    public var summaryBanner: String {
        var parts: [String] = ["\(operation.rawValue)「\(workspaceName)」：成功 \(succeededCount) 项"]
        if skippedCount > 0 {
            parts.append("跳过 \(skippedCount) 项")
        }
        if failedCount > 0 {
            parts.append("失败 \(failedCount) 项")
        }
        return parts.joined(separator: "，")
    }
}

public struct QuitAppConflict: Identifiable, Hashable, Sendable {
    public var id: String { bundleID.lowercased() }
    public let bundleID: String
    public let appName: String
    public let workspaceItemCount: Int
    public let unrelatedCount: Int
    public let unitName: String
    public let unrelatedSampleTitles: [String]

    public init(
        bundleID: String,
        appName: String,
        workspaceItemCount: Int,
        unrelatedCount: Int,
        unitName: String = "个窗口",
        unrelatedSampleTitles: [String] = []
    ) {
        self.bundleID = bundleID
        self.appName = appName
        self.workspaceItemCount = workspaceItemCount
        self.unrelatedCount = unrelatedCount
        self.unitName = unitName
        self.unrelatedSampleTitles = unrelatedSampleTitles
    }

    public var summaryDescription: String {
        var text = "本工作区包含 \(workspaceItemCount) 项，但该软件另有 \(unrelatedCount) \(unitName)不在本工作区内"
        if !unrelatedSampleTitles.isEmpty {
            let preview = unrelatedSampleTitles.prefix(3).joined(separator: "、")
            text += "（如：\(preview)）"
        }
        return text
    }
}

public struct PermissionStatus: Sendable {
    public var accessibilityGranted: Bool

    public init(accessibilityGranted: Bool) {
        self.accessibilityGranted = accessibilityGranted
    }
}
