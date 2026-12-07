import Foundation

public struct DeskSnapDatabase: Codable, Sendable {
    public var schemaVersion: Int
    public var workspaces: [Workspace]
    public var activeWorkspaceID: UUID?
    public var settings: AppSettings

    public init(
        schemaVersion: Int = 1,
        workspaces: [Workspace] = [],
        activeWorkspaceID: UUID? = nil,
        settings: AppSettings = AppSettings()
    ) {
        self.schemaVersion = schemaVersion
        self.workspaces = workspaces
        self.activeWorkspaceID = activeWorkspaceID
        self.settings = settings
    }
}

@MainActor
public final class WorkspaceStore: ObservableObject {
    @Published public private(set) var workspaces: [Workspace] = []
    @Published public var activeWorkspaceID: UUID? {
        didSet {
            if oldValue != activeWorkspaceID { persist() }
        }
    }
    @Published public var settings: AppSettings {
        didSet {
            if oldValue != settings { persist() }
        }
    }

    public let storageURL: URL
    private var isBootstrapping = false

    public init(storageURL: URL? = nil) {
        let resolvedURL = storageURL ?? Self.defaultStorageURL()
        self.storageURL = resolvedURL
        self.settings = AppSettings()
        self.isBootstrapping = true
        let migrated = loadAndMigrate()
        self.isBootstrapping = false
        if migrated {
            persist()
        }
    }

    public static func defaultStorageURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let dir = appSupport.appendingPathComponent("DeskSnap", isDirectory: true)
        return dir.appendingPathComponent("workspaces.json")
    }

    public func load() {
        _ = loadAndMigrate()
    }

    @discardableResult
    private func loadAndMigrate() -> Bool {
        guard FileManager.default.fileExists(atPath: storageURL.path) else {
            return false
        }
        do {
            let data = try Data(contentsOf: storageURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let db = try decoder.decode(DeskSnapDatabase.self, from: data)
            let (upgradedWorkspaces, migrated) = Self.migrateLegacyWPSTabItems(db.workspaces)
            self.workspaces = upgradedWorkspaces
            self.activeWorkspaceID = db.activeWorkspaceID
            self.settings = db.settings
            return migrated
        } catch {
            // Keep defaults if file is unreadable; avoid crashing startup
            NSLog("DeskSnap failed to load database: \(error.localizedDescription)")
            return false
        }
    }

    /// Upgrades legacy WPS cloud-tab items that were previously saved with `kind == .app`
    /// into `.document` so existing workspaces automatically group and restore them cleanly.
    public static func migrateLegacyWPSTabItems(_ workspaces: [Workspace]) -> ([Workspace], Bool) {
        var changed = false
        let updated = workspaces.map { ws -> Workspace in
            var copy = ws
            for idx in copy.items.indices {
                let item = copy.items[idx]
                let hasTabTitle = !(item.metadata["tabTitle"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if item.kind == .app,
                   item.appBundleID.lowercased() == "com.kingsoft.wpsoffice.mac",
                   hasTabTitle {
                    copy.items[idx].kind = .document
                    if copy.items[idx].subtitle == nil || copy.items[idx].subtitle == "WPS 标签页 / 云文档" {
                        copy.items[idx].subtitle = "WPS 云文档（通过最近文档恢复）"
                    }
                    changed = true
                }
            }
            return copy
        }
        return (updated, changed)
    }

    public func persist() {
        guard !isBootstrapping else { return }
        do {
            let dir = storageURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let db = DeskSnapDatabase(
                schemaVersion: 1,
                workspaces: workspaces,
                activeWorkspaceID: activeWorkspaceID,
                settings: settings
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(db)
            try data.write(to: storageURL, options: .atomic)
        } catch {
            NSLog("DeskSnap failed to persist database: \(error.localizedDescription)")
        }
    }

    // MARK: - Workspace CRUD

    @discardableResult
    public func createWorkspace(
        name: String,
        icon: String = "square.stack.3d.up.fill",
        accentColor: WorkspaceAccentColor = .blue,
        notes: String = "",
        items: [WorkspaceItem] = []
    ) -> Workspace {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let workspace = Workspace(
            name: cleanName.isEmpty ? "未命名工作区" : cleanName,
            icon: icon,
            accentColor: accentColor,
            notes: notes,
            items: Self.deduplicate(items)
        )
        workspaces.insert(workspace, at: 0)
        persist()
        return workspace
    }

    public func updateWorkspace(_ workspace: Workspace) {
        guard let idx = workspaces.firstIndex(where: { $0.id == workspace.id }) else { return }
        var updated = workspace
        updated.updatedAt = Date()
        workspaces[idx] = updated
        persist()
    }

    @discardableResult
    public func renameWorkspace(_ workspaceID: UUID, to newName: String) -> Bool {
        let clean = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty,
              let idx = workspaces.firstIndex(where: { $0.id == workspaceID }) else {
            return false
        }
        guard workspaces[idx].name != clean else { return false }
        workspaces[idx].name = clean
        workspaces[idx].updatedAt = Date()
        persist()
        return true
    }

    public func replaceItems(of workspaceID: UUID, with items: [WorkspaceItem]) {
        guard let idx = workspaces.firstIndex(where: { $0.id == workspaceID }) else { return }
        workspaces[idx].items = Self.deduplicate(items)
        workspaces[idx].updatedAt = Date()
        persist()
    }

    public func appendItems(_ newItems: [WorkspaceItem], to workspaceID: UUID) {
        guard let idx = workspaces.firstIndex(where: { $0.id == workspaceID }) else { return }
        let merged = Self.deduplicate(workspaces[idx].items + newItems)
        workspaces[idx].items = merged
        workspaces[idx].updatedAt = Date()
        persist()
    }

    public func removeItem(_ itemID: UUID, from workspaceID: UUID) {
        guard let idx = workspaces.firstIndex(where: { $0.id == workspaceID }) else { return }
        workspaces[idx].items.removeAll { $0.id == itemID }
        workspaces[idx].updatedAt = Date()
        persist()
    }

    public func toggleItemEnabled(_ itemID: UUID, in workspaceID: UUID) {
        guard let wIdx = workspaces.firstIndex(where: { $0.id == workspaceID }),
              let iIdx = workspaces[wIdx].items.firstIndex(where: { $0.id == itemID }) else { return }
        workspaces[wIdx].items[iIdx].isEnabled.toggle()
        workspaces[wIdx].updatedAt = Date()
        persist()
    }

    public func deleteWorkspace(_ workspaceID: UUID) {
        workspaces.removeAll { $0.id == workspaceID }
        if activeWorkspaceID == workspaceID {
            activeWorkspaceID = nil
        }
        persist()
    }

    public func markOpened(_ workspaceID: UUID) {
        if let idx = workspaces.firstIndex(where: { $0.id == workspaceID }) {
            workspaces[idx].lastOpenedAt = Date()
        }
        activeWorkspaceID = workspaceID
        persist()
    }

    public func workspace(for id: UUID?) -> Workspace? {
        guard let id else { return nil }
        return workspaces.first { $0.id == id }
    }

    public static func deduplicate(_ items: [WorkspaceItem]) -> [WorkspaceItem] {
        var seen = Set<String>()
        var result: [WorkspaceItem] = []
        for item in items {
            let key = item.dedupKey
            if !seen.contains(key) {
                seen.insert(key)
                result.append(item)
            }
        }
        return result
    }
}
