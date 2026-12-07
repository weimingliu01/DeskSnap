import AppKit
import Foundation
import ServiceManagement

public enum LaunchAtLoginStatus: Equatable, Sendable {
    case enabledSMAppService
    case requiresApproval
    case enabledLaunchAgent
    case disabled

    public var isEnabled: Bool {
        switch self {
        case .enabledSMAppService, .requiresApproval, .enabledLaunchAgent:
            return true
        case .disabled:
            return false
        }
    }

    public var statusDescription: String {
        switch self {
        case .enabledSMAppService:
            return "已启用（系统登录项），登录 Mac 时将自动启动 DeskSnap。"
        case .requiresApproval:
            return "已注册，但需要在「系统设置 → 通用 → 登录项与扩展」中手动允许 DeskSnap。"
        case .enabledLaunchAgent:
            return "已启用（用户启动代理），登录 Mac 时将自动启动当前位置的 DeskSnap。"
        case .disabled:
            return "未启用。"
        }
    }
}

public struct LaunchAtLoginUpdateResult: Equatable, Sendable {
    public let status: LaunchAtLoginStatus
    public let errorMessage: String?

    public init(status: LaunchAtLoginStatus, errorMessage: String? = nil) {
        self.status = status
        self.errorMessage = errorMessage
    }
}

/// Manages macOS "Launch at Login" cleanly using `SMAppService.mainApp` (macOS 13+),
/// with an automatic user LaunchAgent fallback (`~/Library/LaunchAgents/com.desksnap.app.plist`)
/// when running an ad-hoc signed local `.app` bundle outside `/Applications`.
public enum LaunchAtLoginManager {
    public static let launchAgentLabel = "com.desksnap.app.launcher"

    public static var launchAgentPlistURL: URL {
        URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(launchAgentLabel).plist")
    }

    public static func currentStatus(plistURL: URL = launchAgentPlistURL) -> LaunchAtLoginStatus {
        switch SMAppService.mainApp.status {
        case .enabled:
            return .enabledSMAppService
        case .requiresApproval:
            return .requiresApproval
        case .notRegistered, .notFound:
            break
        @unknown default:
            break
        }
        if FileManager.default.fileExists(atPath: plistURL.path) {
            return .enabledLaunchAgent
        }
        return .disabled
    }

    @discardableResult
    public static func setEnabled(
        _ enable: Bool,
        appBundleURL: URL = Bundle.main.bundleURL,
        plistURL: URL = launchAgentPlistURL
    ) -> LaunchAtLoginUpdateResult {
        if enable {
            guard appBundleURL.pathExtension.lowercased() == "app" else {
                return LaunchAtLoginUpdateResult(
                    status: currentStatus(plistURL: plistURL),
                    errorMessage: "请先运行打包后的 DeskSnap.app 再开启开机自启动。"
                )
            }

            // 1. Prefer official macOS SMAppService.mainApp
            do {
                try SMAppService.mainApp.register()
                let status = SMAppService.mainApp.status
                if status == .enabled || status == .requiresApproval {
                    // Clean up any legacy LaunchAgent so DeskSnap never launches twice
                    try? FileManager.default.removeItem(at: plistURL)
                    return LaunchAtLoginUpdateResult(
                        status: status == .enabled ? .enabledSMAppService : .requiresApproval,
                        errorMessage: nil
                    )
                }
            } catch {
                // Fall through to LaunchAgent fallback for ad-hoc signed / non-/Applications bundles
            }

            // 2. Fallback: write standard user LaunchAgent plist
            do {
                try writeLaunchAgentPlist(appBundlePath: appBundleURL.path, to: plistURL)
                return LaunchAtLoginUpdateResult(status: .enabledLaunchAgent, errorMessage: nil)
            } catch {
                return LaunchAtLoginUpdateResult(
                    status: currentStatus(plistURL: plistURL),
                    errorMessage: "启用开机自启动失败：\(error.localizedDescription)"
                )
            }
        } else {
            var lastError: String?
            let smStatus = SMAppService.mainApp.status
            if smStatus == .enabled || smStatus == .requiresApproval {
                do {
                    try SMAppService.mainApp.unregister()
                } catch {
                    lastError = error.localizedDescription
                }
            }
            if FileManager.default.fileExists(atPath: plistURL.path) {
                do {
                    try FileManager.default.removeItem(at: plistURL)
                } catch {
                    lastError = lastError ?? error.localizedDescription
                }
            }
            let finalStatus = currentStatus(plistURL: plistURL)
            return LaunchAtLoginUpdateResult(
                status: finalStatus,
                errorMessage: finalStatus.isEnabled ? lastError : nil
            )
        }
    }

    /// Keeps the LaunchAgent path synced if the user moved `DeskSnap.app` (e.g. into `/Applications`).
    public static func syncLaunchAgentPathIfNeeded(
        appBundleURL: URL = Bundle.main.bundleURL,
        plistURL: URL = launchAgentPlistURL
    ) {
        guard appBundleURL.pathExtension.lowercased() == "app",
              FileManager.default.fileExists(atPath: plistURL.path),
              let data = try? Data(contentsOf: plistURL),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let args = dict["ProgramArguments"] as? [String] else {
            return
        }
        if args.last != appBundleURL.path {
            try? writeLaunchAgentPlist(appBundlePath: appBundleURL.path, to: plistURL)
        }
    }

    public static func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    public static func makeLaunchAgentPlistData(appBundlePath: String) throws -> Data {
        let dict: [String: Any] = [
            "Label": launchAgentLabel,
            "ProgramArguments": ["/usr/bin/open", "-a", appBundlePath],
            "RunAtLoad": true,
            "ProcessType": "Interactive",
            "LimitLoadToSessionType": "Aqua"
        ]
        return try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
    }

    private static func writeLaunchAgentPlist(appBundlePath: String, to plistURL: URL) throws {
        let dir = plistURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try makeLaunchAgentPlistData(appBundlePath: appBundlePath)
        try data.write(to: plistURL, options: .atomic)
    }
}
