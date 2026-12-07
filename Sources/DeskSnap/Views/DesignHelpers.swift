import AppKit
import Darwin
import DeskSnapCore
import SwiftUI

extension WorkspaceAccentColor {
    var swiftUIColor: Color {
        switch self {
        case .blue: return Color(red: 0.14, green: 0.50, blue: 0.98)
        case .indigo: return Color(red: 0.36, green: 0.36, blue: 0.90)
        case .purple: return Color(red: 0.65, green: 0.34, blue: 0.92)
        case .pink: return Color(red: 0.94, green: 0.29, blue: 0.52)
        case .orange: return Color(red: 0.96, green: 0.54, blue: 0.16)
        case .green: return Color(red: 0.16, green: 0.74, blue: 0.45)
        case .teal: return Color(red: 0.12, green: 0.70, blue: 0.76)
        case .slate: return Color(red: 0.45, green: 0.50, blue: 0.58)
        }
    }
}

/// Bounded icon cache that automatically evicts entries and can be purged when windows close
/// so idle memory stays minimal.
@MainActor
final class AppIconCache {
    static let shared = AppIconCache()
    private let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 40
        return c
    }()

    func icon(forBundleID bundleID: String) -> NSImage? {
        guard !bundleID.isEmpty else { return nil }
        let key = bundleID as NSString
        if let existing = cache.object(forKey: key) {
            return existing
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return nil
        }
        let img = NSWorkspace.shared.icon(forFile: url.path)
        img.size = NSSize(width: 28, height: 28)
        cache.setObject(img, forKey: key)
        return img
    }

    func purge() {
        cache.removeAllObjects()
    }
}

struct AppIconView: View {
    let bundleID: String
    let fallbackSymbol: String
    var size: CGFloat = 22

    var body: some View {
        if let nsImage = AppIconCache.shared.icon(forBundleID: bundleID) {
            Image(nsImage: nsImage)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
        } else {
            Image(systemName: fallbackSymbol)
                .font(.system(size: size * 0.72, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
        }
    }
}

enum DateFormatting {
    // Reused static formatters avoid per-render allocations and CPU spikes
    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.unitsStyle = .short
        return f
    }()

    private static let snapshotNameFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "MM-dd HH:mm"
        return df
    }()

    static func relativeString(from date: Date) -> String {
        relativeFormatter.localizedString(for: date, relativeTo: Date())
    }

    static func defaultSnapshotName() -> String {
        "工作快照 \(snapshotNameFormatter.string(from: Date()))"
    }
}

enum ProcessMetrics {
    /// Reads current process physical memory footprint in megabytes (on-demand only, zero idle overhead).
    static func physicalMemoryMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size) / 4
        let kerr: kern_return_t = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        guard kerr == KERN_SUCCESS else { return 0 }
        return Double(info.phys_footprint) / (1024.0 * 1024.0)
    }
}
