import AppKit
import Foundation

public final class WorkspaceEngine: Sendable {
    public let adapters: [any AppAdapter]

    public init(adapters: [any AppAdapter]? = nil) {
        self.adapters = adapters ?? [
            BrowserAdapter(),
            FinderAdapter(),
            VSCodeAdapter(),
            TerminalAdapter(),
            DocumentAppAdapter()
        ]
    }

    /// Scans all currently running applications concurrently and returns selectable workspace item candidates.
    public func captureCurrentDesktop(settings: AppSettings) async -> CaptureResult {
        let runningApps = RunningAppInfo.currentRegularApps()
            .filter { !settings.isIgnored(bundleID: $0.bundleID) }

        var handledBundleIDs = Set<String>()
        var allCandidates: [CaptureCandidate] = []
        var warnings: [String] = []

        // Stage 1: Run all specialized adapters (Browser, Finder, VSCode, Terminal) concurrently
        let specializedAdapters = adapters.filter { !($0 is DocumentAppAdapter) }
        let fallbackAdapters = adapters.filter { $0 is DocumentAppAdapter }

        let stage1Outputs: [(String, AdapterCaptureOutput)] = await withTaskGroup(of: (Int, String, AdapterCaptureOutput).self) { group in
            for (idx, adapter) in specializedAdapters.enumerated() {
                group.addTask {
                    let out = await adapter.capture(
                        runningApps: runningApps,
                        alreadyHandledBundleIDs: [],
                        settings: settings
                    )
                    return (idx, adapter.name, out)
                }
            }
            var collected: [(Int, String, AdapterCaptureOutput)] = []
            for await entry in group {
                collected.append(entry)
            }
            return collected.sorted { $0.0 < $1.0 }.map { ($0.1, $0.2) }
        }

        for (adapterName, output) in stage1Outputs {
            handledBundleIDs.formUnion(output.handledBundleIDs)
            warnings.append(contentsOf: output.warnings)
            for item in output.items {
                allCandidates.append(CaptureCandidate(item: item, isSelected: true, sourceAdapter: adapterName))
            }
        }

        // Stage 2: Run DocumentAppAdapter on remaining unhandled apps
        for adapter in fallbackAdapters {
            let output = await adapter.capture(
                runningApps: runningApps,
                alreadyHandledBundleIDs: handledBundleIDs,
                settings: settings
            )
            handledBundleIDs.formUnion(output.handledBundleIDs)
            warnings.append(contentsOf: output.warnings)
            for item in output.items {
                allCandidates.append(CaptureCandidate(item: item, isSelected: true, sourceAdapter: adapter.name))
            }
        }

        // Deduplicate while preserving order
        var seen = Set<String>()
        var deduped: [CaptureCandidate] = []
        for candidate in allCandidates {
            let key = candidate.item.dedupKey
            if seen.insert(key).inserted {
                deduped.append(candidate)
            }
        }

        deduped.sort { lhs, rhs in
            if lhs.item.kind.sortOrder != rhs.item.kind.sortOrder {
                return lhs.item.kind.sortOrder < rhs.item.kind.sortOrder
            }
            if lhs.item.appName != rhs.item.appName {
                return lhs.item.appName.localizedStandardCompare(rhs.item.appName) == .orderedAscending
            }
            return lhs.item.title.localizedStandardCompare(rhs.item.title) == .orderedAscending
        }

        return CaptureResult(candidates: deduped, warnings: uniqueStrings(warnings))
    }

    /// Opens all enabled items in a workspace.
    public func openWorkspace(_ workspace: Workspace, settings: AppSettings) async -> ActionReport {
        await openItems(workspace.enabledItems, workspaceName: workspace.name, settings: settings)
    }

    public func openItems(_ items: [WorkspaceItem], workspaceName: String, settings: AppSettings) async -> ActionReport {
        var total = AdapterActionOutcome()
        let buckets = partitionItemsByAdapter(items)

        let outcomes: [(Int, AdapterActionOutcome)] = await withTaskGroup(of: (Int, AdapterActionOutcome).self) { group in
            for (adapterIndex, adapterItems) in buckets {
                let adapter = adapters[adapterIndex]
                group.addTask {
                    let out = await adapter.open(items: adapterItems, settings: settings)
                    return (adapterIndex, out)
                }
            }
            var collected: [(Int, AdapterActionOutcome)] = []
            for await pair in group {
                collected.append(pair)
            }
            return collected.sorted { $0.0 < $1.0 }
        }

        for (_, outcome) in outcomes {
            total.merge(outcome)
        }

        return ActionReport(
            operation: .open,
            workspaceName: workspaceName,
            succeededCount: total.succeeded,
            skippedCount: total.skipped,
            failedCount: total.failed,
            details: total.details,
            warnings: uniqueStrings(total.warnings)
        )
    }

    /// Detects running apps in `items` that currently have open windows/tabs outside this workspace.
    public func detectQuitConflicts(
        for items: [WorkspaceItem],
        settings: AppSettings
    ) async -> [QuitAppConflict] {
        let runningApps = RunningAppInfo.currentRegularApps()
        let buckets = partitionItemsByAdapter(items)
        var byBundleID: [String: QuitAppConflict] = [:]

        for (adapterIndex, adapterItems) in buckets {
            let detected = await adapters[adapterIndex].detectQuitConflicts(
                items: adapterItems,
                runningApps: runningApps,
                settings: settings
            )
            for conflict in detected {
                let key = conflict.bundleID.lowercased()
                if byBundleID[key] == nil {
                    byBundleID[key] = conflict
                }
            }
        }

        return byBundleID.values.sorted {
            $0.appName.localizedStandardCompare($1.appName) == .orderedAscending
        }
    }

    /// Closes, hides, or quits all enabled items in a workspace according to `mode`.
    public func closeWorkspace(
        _ workspace: Workspace,
        mode: WorkspaceCloseMode? = nil,
        quitConflictDecisions: [String: QuitConflictAction] = [:],
        settings: AppSettings
    ) async -> ActionReport {
        await closeItems(
            workspace.enabledItems,
            workspaceName: workspace.name,
            mode: mode ?? settings.defaultCloseMode,
            quitConflictDecisions: quitConflictDecisions,
            settings: settings
        )
    }

    public func closeItems(
        _ items: [WorkspaceItem],
        workspaceName: String,
        mode: WorkspaceCloseMode? = nil,
        quitConflictDecisions: [String: QuitConflictAction] = [:],
        settings: AppSettings
    ) async -> ActionReport {
        let resolvedMode = mode ?? settings.defaultCloseMode
        let runningApps = RunningAppInfo.currentRegularApps()
        var total = AdapterActionOutcome()

        if resolvedMode == .quitApps {
            // Normalize decision keys to lowercase bundle IDs
            let normalizedDecisions = Dictionary(uniqueKeysWithValues: quitConflictDecisions.map { ($0.key.lowercased(), $0.value) })
            let runningMap = Dictionary(uniqueKeysWithValues: runningApps.map { ($0.bundleID.lowercased(), $0) })

            // Partition items into:
            // 1) items whose app should ONLY close workspace windows (Finder + apps resolved to `.closeWorkspaceWindowsOnly`)
            // 2) items whose app should be gracefully terminated (`⌘Q`)
            var windowCloseOnlyItems: [WorkspaceItem] = []
            var quitItemsByApp: [String: [WorkspaceItem]] = [:]

            for item in items {
                let lowerBID = item.appBundleID.lowercased()
                if lowerBID == FinderAdapter.finderBundleID.lowercased() {
                    windowCloseOnlyItems.append(item)
                } else if normalizedDecisions[lowerBID] == .closeWorkspaceWindowsOnly {
                    windowCloseOnlyItems.append(item)
                } else {
                    quitItemsByApp[lowerBID, default: []].append(item)
                }
            }

            if !windowCloseOnlyItems.isEmpty {
                let closeBuckets = partitionItemsByAdapter(windowCloseOnlyItems)
                for (adapterIndex, adapterItems) in closeBuckets {
                    let out = await adapters[adapterIndex].close(
                        items: adapterItems,
                        runningApps: runningApps,
                        mode: .closeWindows,
                        settings: settings
                    )
                    total.merge(out)
                }
            }

            for (lowerBID, groupItems) in quitItemsByApp {
                guard !lowerBID.isEmpty, lowerBID != "com.desksnap.app" else {
                    total.skipped += groupItems.count
                    continue
                }
                guard let running = runningMap[lowerBID],
                      let nsApp = NSRunningApplication(processIdentifier: running.pid) else {
                    total.skipped += groupItems.count
                    continue
                }
                if nsApp.terminate() {
                    total.succeeded += groupItems.count
                    total.details.append("退出 \(running.name)")
                } else {
                    total.failed += groupItems.count
                    total.warnings.append("未能退出 \(running.name)（可能有未保存提示等待确认）")
                }
            }
        } else {
            let buckets = partitionItemsByAdapter(items)
            for (adapterIndex, adapterItems) in buckets {
                let outcome = await adapters[adapterIndex].close(
                    items: adapterItems,
                    runningApps: runningApps,
                    mode: resolvedMode,
                    settings: settings
                )
                total.merge(outcome)
            }
        }

        return ActionReport(
            operation: ActionReport.Operation.from(closeMode: resolvedMode),
            workspaceName: workspaceName,
            succeededCount: total.succeeded,
            skippedCount: total.skipped,
            failedCount: total.failed,
            details: total.details,
            warnings: uniqueStrings(total.warnings)
        )
    }

    /// One-click switch: hides/closes/quits the current workspace's items and opens the target workspace's items.
    public func switchWorkspace(
        from previous: Workspace?,
        to target: Workspace,
        closeMode: WorkspaceCloseMode? = nil,
        quitConflictDecisions: [String: QuitConflictAction] = [:],
        settings: AppSettings
    ) async -> ActionReport {
        var details: [String] = []
        var warnings: [String] = []
        var succeeded = 0
        var skipped = 0
        var failed = 0

        if let previous, previous.id != target.id {
            let mode = closeMode ?? settings.defaultCloseMode
            let closeReport = await closeWorkspace(
                previous,
                mode: mode,
                quitConflictDecisions: quitConflictDecisions,
                settings: settings
            )
            succeeded += closeReport.succeededCount
            skipped += closeReport.skippedCount
            failed += closeReport.failedCount
            details.append("已\(ActionReport.Operation.from(closeMode: mode).rawValue)「\(previous.name)」(\(closeReport.succeededCount) 项)")
            warnings.append(contentsOf: closeReport.warnings)
            try? await Task.sleep(nanoseconds: 250_000_000)
        }

        let openReport = await openWorkspace(target, settings: settings)
        succeeded += openReport.succeededCount
        skipped += openReport.skippedCount
        failed += openReport.failedCount
        details.append(contentsOf: openReport.details)
        warnings.append(contentsOf: openReport.warnings)

        return ActionReport(
            operation: .switchWorkspace,
            workspaceName: target.name,
            succeededCount: succeeded,
            skippedCount: skipped,
            failedCount: failed,
            details: details,
            warnings: uniqueStrings(warnings)
        )
    }

    // MARK: - Helpers

    private func partitionItemsByAdapter(_ items: [WorkspaceItem]) -> [(Int, [WorkspaceItem])] {
        var buckets: [Int: [WorkspaceItem]] = [:]
        for item in items {
            if let idx = adapters.firstIndex(where: { $0.canHandle(item: item) }) {
                buckets[idx, default: []].append(item)
            }
        }
        return buckets.keys.sorted().map { ($0, buckets[$0] ?? []) }
    }

    private func uniqueStrings(_ list: [String]) -> [String] {
        var seen = Set<String>()
        return list.filter { seen.insert($0).inserted }
    }
}
