import AppKit
import Foundation

public struct RunningAppInfo: Sendable {
    public let bundleID: String
    public let name: String
    public let pid: pid_t
    public let bundleURL: URL?
    public let isHidden: Bool

    public init(bundleID: String, name: String, pid: pid_t, bundleURL: URL?, isHidden: Bool) {
        self.bundleID = bundleID
        self.name = name
        self.pid = pid
        self.bundleURL = bundleURL
        self.isHidden = isHidden
    }

    public static func currentRegularApps() -> [RunningAppInfo] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && !$0.isTerminated }
            .compactMap { app in
                guard let bid = app.bundleIdentifier, !bid.isEmpty else { return nil }
                return RunningAppInfo(
                    bundleID: bid,
                    name: app.localizedName ?? bid,
                    pid: app.processIdentifier,
                    bundleURL: app.bundleURL,
                    isHidden: app.isHidden
                )
            }
    }
}

public struct AdapterCaptureOutput: Sendable {
    public var items: [WorkspaceItem]
    public var handledBundleIDs: Set<String>
    public var warnings: [String]

    public init(
        items: [WorkspaceItem] = [],
        handledBundleIDs: Set<String> = [],
        warnings: [String] = []
    ) {
        self.items = items
        self.handledBundleIDs = handledBundleIDs
        self.warnings = warnings
    }
}

public struct AdapterActionOutcome: Sendable {
    public var succeeded: Int
    public var skipped: Int
    public var failed: Int
    public var details: [String]
    public var warnings: [String]

    public init(
        succeeded: Int = 0,
        skipped: Int = 0,
        failed: Int = 0,
        details: [String] = [],
        warnings: [String] = []
    ) {
        self.succeeded = succeeded
        self.skipped = skipped
        self.failed = failed
        self.details = details
        self.warnings = warnings
    }

    public mutating func merge(_ other: AdapterActionOutcome) {
        succeeded += other.succeeded
        skipped += other.skipped
        failed += other.failed
        details.append(contentsOf: other.details)
        warnings.append(contentsOf: other.warnings)
    }
}

public protocol AppAdapter: Sendable {
    var name: String { get }
    func capture(
        runningApps: [RunningAppInfo],
        alreadyHandledBundleIDs: Set<String>,
        settings: AppSettings
    ) async -> AdapterCaptureOutput

    func canHandle(item: WorkspaceItem) -> Bool

    func open(items: [WorkspaceItem], settings: AppSettings) async -> AdapterActionOutcome

    func close(
        items: [WorkspaceItem],
        runningApps: [RunningAppInfo],
        mode: WorkspaceCloseMode,
        settings: AppSettings
    ) async -> AdapterActionOutcome

    /// Detects apps in `items` that currently have open windows/tabs NOT belonging to this workspace.
    func detectQuitConflicts(
        items: [WorkspaceItem],
        runningApps: [RunningAppInfo],
        settings: AppSettings
    ) async -> [QuitAppConflict]
}

public extension AppAdapter {
    func detectQuitConflicts(
        items: [WorkspaceItem],
        runningApps: [RunningAppInfo],
        settings: AppSettings
    ) async -> [QuitAppConflict] {
        []
    }
}

public enum AppLauncherHelper {
    public static func appURL(forBundleID bundleID: String) -> URL? {
        let trimmed = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: trimmed) {
            return url
        }
        if let runningURL = runningApplication(forBundleID: trimmed)?.bundleURL {
            return runningURL
        }
        let targetLower = trimmed.lowercased()
        let searchDirs = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent("Applications", isDirectory: true)
        ]
        for dir in searchDirs {
            guard let items = try? FileManager.default.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else { continue }
            for item in items where item.pathExtension.lowercased() == "app" {
                if Bundle(url: item)?.bundleIdentifier?.lowercased() == targetLower {
                    return item
                }
            }
        }
        return nil
    }

    public static func openURLs(
        _ urls: [URL],
        withAppBundleID bundleID: String,
        activates: Bool = true
    ) async -> Bool {
        guard !urls.isEmpty else { return false }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = activates
        if let appURL = appURL(forBundleID: bundleID) {
            do {
                _ = try await NSWorkspace.shared.open(urls, withApplicationAt: appURL, configuration: config)
                return true
            } catch {
                // If opening a multi-URL batch failed, retry individually against the same app before falling back
                if urls.count > 1 {
                    var anySucceeded = false
                    for url in urls {
                        if (try? await NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: config)) != nil {
                            anySucceeded = true
                        }
                    }
                    if anySucceeded { return true }
                }
            }
        }
        var anyOK = false
        for url in urls {
            if NSWorkspace.shared.open(url) {
                anyOK = true
            }
        }
        return anyOK
    }

    public static func openApplication(bundleID: String) async -> Bool {
        guard let appURL = appURL(forBundleID: bundleID) else { return false }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        do {
            _ = try await NSWorkspace.shared.openApplication(at: appURL, configuration: config)
            return true
        } catch {
            return false
        }
    }

    public static func runningApplication(forBundleID bundleID: String) -> NSRunningApplication? {
        let lower = bundleID.lowercased()
        return NSWorkspace.shared.runningApplications.first {
            $0.bundleIdentifier?.lowercased() == lower && !$0.isTerminated
        }
    }
}
