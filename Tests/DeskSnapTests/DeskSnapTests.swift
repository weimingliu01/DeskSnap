import Foundation
import DeskSnapCore

private struct TestFailure: Error {
    let message: String
}

private func assertEqual<T: Equatable>(_ actual: T, _ expected: T, _ label: String = "", file: String = #file, line: Int = #line) throws {
    if actual != expected {
        throw TestFailure(message: "[\(file):\(line)] \(label) expected \(expected), got \(actual)")
    }
}

private func assertTrue(_ cond: Bool, _ label: String = "", file: String = #file, line: Int = #line) throws {
    if !cond {
        throw TestFailure(message: "[\(file):\(line)] \(label) expected true")
    }
}

private final class MockAdapter: AppAdapter, @unchecked Sendable {
    let name = "MockAdapter"
    var openedTargets: [String] = []
    var closedTargets: [String] = []
    var lastCloseMode: WorkspaceCloseMode?

    func capture(runningApps: [RunningAppInfo], alreadyHandledBundleIDs: Set<String>, settings: AppSettings) async -> AdapterCaptureOutput {
        AdapterCaptureOutput()
    }

    func canHandle(item: WorkspaceItem) -> Bool { true }

    func open(items: [WorkspaceItem], settings: AppSettings) async -> AdapterActionOutcome {
        openedTargets.append(contentsOf: items.map(\.target))
        return AdapterActionOutcome(succeeded: items.count, details: ["Mock opened \(items.count)"])
    }

    func close(items: [WorkspaceItem], runningApps: [RunningAppInfo], mode: WorkspaceCloseMode, settings: AppSettings) async -> AdapterActionOutcome {
        lastCloseMode = mode
        closedTargets.append(contentsOf: items.map(\.target))
        return AdapterActionOutcome(succeeded: items.count, details: ["Mock \(mode.rawValue) \(items.count)"])
    }
}

@main
struct DeskSnapTestRunner {
    static func main() async {
        var passed = 0
        var failed = 0

        func runTest(_ name: String, _ block: () async throws -> Void) async {
            do {
                try await block()
                print("  [PASS] \(name)")
                passed += 1
            } catch let err as TestFailure {
                print("  [FAIL] \(name): \(err.message)")
                failed += 1
            } catch {
                print("  [FAIL] \(name): \(error)")
                failed += 1
            }
        }

        print("Running DeskSnapCore automated tests...")

        await runTest("Web URL normalization & internal page filtering") {
            try assertEqual(URLNormalizer.normalizeWebURL("HTTPS://GitHub.com/openai/repo/"), "https://github.com/openai/repo")
            try assertEqual(URLNormalizer.normalizeWebURL("https://example.com/"), "https://example.com")
            try assertTrue(URLNormalizer.isInternalBrowserURL("chrome://newtab"))
            try assertTrue(URLNormalizer.isInternalBrowserURL("about:blank"))
            try assertTrue(URLNormalizer.isInternalBrowserURL("favorites://"))
            try assertTrue(!URLNormalizer.isInternalBrowserURL("https://arxiv.org/abs/2401.00001"))
        }

        await runTest("File path normalization & QSpace Pro URL parsing") {
            try assertEqual(
                URLNormalizer.normalizeFilePath("file:///Users/wayne/Documents/Project/"),
                "/Users/wayne/Documents/Project"
            )
            let parsedLocal = FinderAdapter.parseQSpaceURL("file:///Users/wayne/Desktop/Papers/")
            try assertEqual(parsedLocal.target, "/Users/wayne/Desktop/Papers")
            try assertEqual(parsedLocal.title, "Papers")

            let parsedRemote = FinderAdapter.parseQSpaceURL("sftp://server.local/data/exp")
            try assertEqual(parsedRemote.target, "sftp://server.local/data/exp")
            try assertEqual(parsedRemote.title, "exp")
        }

        await runTest("VS Code storage.json parser (folders, .code-workspace, profileAssociations)") {
            let json = """
            {
              "windowsState": {
                "lastActiveWindow": {
                  "folder": "file:///Users/wayne/Projects/KoopmanLab"
                },
                "openedWindows": [
                  { "folder": "file:///Users/wayne/Projects/KoopmanLab" },
                  { "workspaceIdentifier": { "configPath": "file:///Users/wayne/Projects/Paper.code-workspace" } }
                ]
              },
              "profileAssociations": {
                "workspaces": {
                  "file:///Users/wayne/Projects/SideTool": "__default__profile__"
                }
              }
            }
            """
            let data = json.data(using: .utf8)!
            let parsed = VSCodeStorageParser.parseOpenedWindows(from: data)
            try assertEqual(parsed.opened.count, 2)
            try assertEqual(parsed.opened[0].path, "/Users/wayne/Projects/KoopmanLab")
            try assertTrue(!parsed.opened[0].isWorkspaceFile)
            try assertEqual(parsed.opened[1].path, "/Users/wayne/Projects/Paper.code-workspace")
            try assertTrue(parsed.opened[1].isWorkspaceFile)
            try assertEqual(parsed.opened[1].displayName, "Paper")
            try assertEqual(parsed.knownByName["sidetool"]?.path, "/Users/wayne/Projects/SideTool")
        }

        await runTest("WorkspaceStore deduplication & JSON round-trip persistence") {
            let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let fileURL = tempDir.appendingPathComponent("workspaces.json")
            defer { try? FileManager.default.removeItem(at: tempDir) }

            let item1 = WorkspaceItem(
                kind: .webURL,
                title: "GitHub",
                target: "https://github.com/apple/swift/",
                appBundleID: "com.google.Chrome",
                appName: "Google Chrome"
            )
            let item1Dup = WorkspaceItem(
                kind: .webURL,
                title: "GitHub Dup",
                target: "HTTPS://GITHUB.COM/apple/swift",
                appBundleID: "com.google.Chrome",
                appName: "Google Chrome"
            )
            let item2 = WorkspaceItem(
                kind: .folder,
                title: "Docs",
                target: "/Users/wayne/Documents",
                appBundleID: "com.apple.finder",
                appName: "访达"
            )

            let createdID: UUID = try await MainActor.run {
                let store = WorkspaceStore(storageURL: fileURL)
                let ws = store.createWorkspace(name: "科研项目 A", items: [item1, item1Dup, item2])
                try assertEqual(ws.items.count, 2, "dedup count")
                store.markOpened(ws.id)
                return ws.id
            }

            try await MainActor.run {
                let reloaded = WorkspaceStore(storageURL: fileURL)
                try assertEqual(reloaded.workspaces.count, 1)
                try assertEqual(reloaded.workspaces.first?.id, createdID)
                try assertEqual(reloaded.workspaces.first?.name, "科研项目 A")
                try assertEqual(reloaded.workspaces.first?.items.count, 2)
                try assertEqual(reloaded.activeWorkspaceID, createdID)

                // Verify rename trims whitespace, ignores empty/unchanged names, and persists cleanly
                try assertTrue(!reloaded.renameWorkspace(createdID, to: "   "), "blank rename rejected")
                try assertTrue(!reloaded.renameWorkspace(createdID, to: "科研项目 A"), "unchanged rename ignored")
                try assertTrue(reloaded.renameWorkspace(createdID, to: "  学院工作台账  "), "valid rename succeeds")
            }

            try await MainActor.run {
                let reloadedAfterRename = WorkspaceStore(storageURL: fileURL)
                try assertEqual(reloadedAfterRename.workspaces.first?.name, "学院工作台账", "renamed workspace persisted")
            }
        }

        await runTest("AppleScript escaping & POSIX shell single quoting") {
            try assertEqual(
                AppleScriptRunner.escape("hello \"world\" \\ test\nline2"),
                "hello \\\"world\\\" \\\\ test line2"
            )
            try assertEqual(
                AppleScriptRunner.shellSingleQuote("/Users/wayne/O'Brien/file"),
                "'/Users/wayne/O'\\''Brien/file'"
            )
        }

        await runTest("WorkspaceEngine switch closes previous enabled items & opens target enabled items") {
            let mock = MockAdapter()
            let engine = WorkspaceEngine(adapters: [mock])

            let wsA = Workspace(
                name: "项目 A",
                items: [
                    WorkspaceItem(kind: .webURL, title: "A1", target: "https://a.example.com", appBundleID: "com.google.Chrome", appName: "Chrome"),
                    WorkspaceItem(kind: .webURL, title: "A2 Disabled", target: "https://disabled.example.com", appBundleID: "com.google.Chrome", appName: "Chrome", isEnabled: false)
                ]
            )
            let wsB = Workspace(
                name: "项目 B",
                items: [
                    WorkspaceItem(kind: .folder, title: "B1", target: "/tmp/b", appBundleID: "com.apple.finder", appName: "访达")
                ]
            )

            let report = await engine.switchWorkspace(from: wsA, to: wsB, closeMode: .hideWindows, settings: AppSettings())
            try assertEqual(mock.closedTargets, ["https://a.example.com"], "only enabled A items hidden/closed")
            try assertEqual(mock.lastCloseMode, .hideWindows, "close mode forwarded")
            try assertEqual(mock.openedTargets, ["/tmp/b"], "target B items opened")
            try assertEqual(report.succeededCount, 2)
            try assertEqual(report.failedCount, 0)
        }

        await runTest("WindowFrame AppleScript bounds parsing, multi-monitor clamping & backward-compatible settings") {
            let parsed = WindowFrame.fromAppleScriptBoundsCSV("100, 50, 1300, 850")
            try assertEqual(parsed?.x, 100)
            try assertEqual(parsed?.y, 50)
            try assertEqual(parsed?.width, 1200)
            try assertEqual(parsed?.height, 800)
            let b = parsed!.appleScriptBounds
            try assertEqual(b.left, 100)
            try assertEqual(b.top, 50)
            try assertEqual(b.right, 1300)
            try assertEqual(b.bottom, 850)

            // Window on a disconnected external monitor (x = 2600) should clamp neatly onto primary screen (1440x875)
            let primary = CGRect(x: 0, y: 25, width: 1440, height: 875)
            let offscreen = WindowFrame(x: 2600, y: 120, width: 1600, height: 950)
            let clamped = offscreen.clampedToVisibleScreens(visibleTopLeftRects: [primary])
            try assertTrue(clamped.width <= primary.width, "width clamped")
            try assertTrue(clamped.height <= primary.height, "height clamped")
            try assertTrue(clamped.x >= primary.minX && clamped.x + clamped.width <= primary.maxX, "x inside primary")
            try assertTrue(clamped.y >= primary.minY && clamped.y + clamped.height <= primary.maxY, "y inside primary")

            // On-screen window should stay untouched
            let onScreen = WindowFrame(x: 100, y: 60, width: 800, height: 600)
            let unchanged = onScreen.clampedToVisibleScreens(visibleTopLeftRects: [primary])
            try assertEqual(unchanged, onScreen, "on-screen window unchanged")

            // Legacy settings JSON without restoreWindowLayout / visibility keys must decode cleanly with safe defaults
            let legacyJSON = #"{"ignoredBundleIDs":["com.desksnap.app"],"ignoreInternalBrowserPages":true,"openBrowserTabsInNewWindow":true,"quitAppOnlyItemsOnClose":false}"#
            let decodedSettings = try JSONDecoder().decode(AppSettings.self, from: legacyJSON.data(using: .utf8)!)
            try assertEqual(decodedSettings.restoreWindowLayout, true, "default restoreWindowLayout")
            try assertEqual(decodedSettings.showInMenuBar, true, "default showInMenuBar")
            try assertEqual(decodedSettings.showInDock, true, "default showInDock")
            try assertEqual(decodedSettings.enableGlobalHotkey, true, "default enableGlobalHotkey")
            try assertEqual(decodedSettings.globalHotkey, .defaultShortcut, "default globalHotkey")
            try assertEqual(decodedSettings.defaultCloseMode, .closeWindows, "default closeMode")
            try assertEqual(decodedSettings.visibilityMode, .menuBarAndDock, "default visibilityMode")

            // Custom GlobalHotkeyShortcut formatting and validation
            try assertEqual(GlobalHotkeyShortcut.defaultShortcut.displayString, "⌥⌘D")
            let ctrlOptSpace = GlobalHotkeyShortcut(
                keyCode: 49,
                carbonModifiers: GlobalHotkeyShortcut.controlMask | GlobalHotkeyShortcut.optionMask
            )
            try assertEqual(ctrlOptSpace.displayString, "⌃⌥Space")
            try assertTrue(ctrlOptSpace.isValid)
            let plainA = GlobalHotkeyShortcut(keyCode: 0, carbonModifiers: 0)
            try assertTrue(!plainA.isValid, "plain letter without modifier rejected")
            let f8 = GlobalHotkeyShortcut(keyCode: 100, carbonModifiers: 0)
            try assertTrue(f8.isValid, "function key allowed")

            var s = decodedSettings
            s.showInDock = false
            try assertEqual(s.visibilityMode, .menuBarOnly)
            s.showInMenuBar = false
            try assertEqual(s.visibilityMode, .hiddenHotkeyOnly)
            s.showInDock = true
            try assertEqual(s.visibilityMode, .dockOnly)
        }

        await runTest("Multiple distinct windows of the same generic app stay individually selectable") {
            let w1 = WorkspaceItem(
                kind: .app,
                title: "论文初稿.docx",
                target: "",
                appBundleID: "com.kingsoft.wpsoffice.mac",
                appName: "WPS Office",
                metadata: ["windowTitle": "论文初稿.docx", "windowIndex": "0"]
            )
            let w2 = WorkspaceItem(
                kind: .app,
                title: "实验数据.xlsx",
                target: "",
                appBundleID: "com.kingsoft.wpsoffice.mac",
                appName: "WPS Office",
                metadata: ["windowTitle": "实验数据.xlsx", "windowIndex": "1"]
            )
            let w1Dup = WorkspaceItem(
                kind: .app,
                title: "论文初稿.docx",
                target: "",
                appBundleID: "com.kingsoft.wpsoffice.mac",
                appName: "WPS Office",
                metadata: ["windowTitle": "论文初稿.docx", "windowIndex": "0"]
            )
            let deduped = await MainActor.run {
                WorkspaceStore.deduplicate([w1, w2, w1Dup])
            }
            try assertEqual(deduped.count, 2, "2 distinct windows of same app must remain distinct")
        }

        await runTest("Quit conflict settings persistence & selective closeWorkspaceWindowsOnly routing") {
            let legacyJSON = #"{"ignoredBundleIDs":["com.desksnap.app"]}"#
            var settings = try JSONDecoder().decode(AppSettings.self, from: legacyJSON.data(using: .utf8)!)
            try assertEqual(settings.promptOnQuitConflict, true)
            try assertEqual(settings.defaultQuitConflictPolicy, .closeWorkspaceWindowsOnly)
            try assertTrue(settings.perAppQuitConflictPolicies.isEmpty)

            settings.setRememberedQuitConflictPolicy(.forceQuitApp, for: "com.google.Chrome")
            try assertEqual(settings.rememberedQuitConflictPolicy(for: "COM.GOOGLE.CHROME"), .forceQuitApp)
            settings.setRememberedQuitConflictPolicy(nil, for: "com.google.Chrome")
            try assertEqual(settings.rememberedQuitConflictPolicy(for: "com.google.Chrome"), nil)

            // Verify WorkspaceEngine routes `.closeWorkspaceWindowsOnly` apps to adapter `.closeWindows` during `.quitApps`
            let mock = MockAdapter()
            let engine = WorkspaceEngine(adapters: [mock])
            let chromeTab = WorkspaceItem(
                kind: .webURL,
                title: "Docs",
                target: "https://docs.example.com",
                appBundleID: "com.google.Chrome",
                appName: "Google Chrome"
            )
            let report = await engine.closeItems(
                [chromeTab],
                workspaceName: "测试退出冲突",
                mode: .quitApps,
                quitConflictDecisions: ["com.google.Chrome": .closeWorkspaceWindowsOnly],
                settings: settings
            )
            try assertEqual(mock.lastCloseMode, .closeWindows, "conflicting app chosen as close-only must route to .closeWindows")
            try assertEqual(mock.closedTargets, ["https://docs.example.com"])
            try assertEqual(report.succeededCount, 1)
        }

        await runTest("WPS/Office lsof parser, lock-file sibling resolution, and tab label filter") {
            let sampleLsof = """
            p1234
            n/Applications/wpsoffice.app/Contents/Resources/office6/templates/normal.docx
            n/Users/wayne/Library/Containers/com.kingsoft.wpsoffice.mac/Data/.kingsoft/office6/templates/et/zh_CN/Normal.dotm
            n/Users/wayne/Library/Containers/com.kingsoft.wpsoffice.mac/Data/Library/Application Support/Kingsoft/WPS Cloud Files/userdata/qing/filecache/1692672692/团队文档/自动备份/我的电脑(1)-bogon/先进制造与机器人学院学生奖学金评审条例（试行）.docx
            n/Users/wayne/Documents/~$23级理力班-12月摸排(1).xlsx
            n/Library/Fonts/SimHei.ttf
            n/Users/wayne/Library/Caches/temp.txt
            """
            let paths = DocumentPathResolver.extractUserDocumentPaths(fromLsofOutput: sampleLsof, requireFileExists: false)
            try assertEqual(paths.count, 1, "WPS Cloud filecache docx extracted while templates & nonexistent ~$ sibling filtered")
            try assertTrue(paths[0].hasSuffix("先进制造与机器人学院学生奖学金评审条例（试行）.docx"))
            try assertTrue(DocumentPathResolver.isProtectedAppContainerPath(paths[0]))

            // Verify lsof \xHH UTF-8 hex byte unescaping (macOS pipe output encodes Chinese bytes as \xHH)
            let hexEscapedLine = #"n/Users/wayne/Library/Containers/com.kingsoft.wpsoffice.mac/Data/Library/Application Support/Kingsoft/WPS Cloud Files/userdata/qing/filecache/1692672692/\xe5\x85\x88\xe8\xbf\x9b\xe5\x88\xb6\xe9\x80\xa0.docx"#
            let hexPaths = DocumentPathResolver.extractUserDocumentPaths(fromLsofOutput: hexEscapedLine, requireFileExists: false)
            try assertEqual(hexPaths.count, 1)
            try assertTrue(hexPaths[0].hasSuffix("/先进制造.docx"), "hex-escaped UTF-8 filename decoded")

            // Verify WPS Window menu numbering & [只读] status tag cleanup
            try assertEqual(
                AccessibilityHelper.cleanWindowMenuDocumentTitle("1 [只读]23级理力班-12月摸排 (1).xlsx"),
                "23级理力班-12月摸排 (1).xlsx"
            )
            try assertEqual(
                AccessibilityHelper.cleanWindowMenuDocumentTitle("2 先进制造与机器人学院学生奖学金评审条例（试行）.docx"),
                "先进制造与机器人学院学生奖学金评审条例（试行）.docx"
            )

            try assertTrue(AccessibilityHelper.looksLikeDocumentOrTabLabel(text: "23级理力班-12月摸排(1).xlsx", help: nil))
            try assertTrue(AccessibilityHelper.looksLikeDocumentOrTabLabel(text: "先进制造与机器人学院学生…", help: nil))
            try assertTrue(!AccessibilityHelper.looksLikeDocumentOrTabLabel(text: "开始", help: nil))
            try assertTrue(!AccessibilityHelper.looksLikeDocumentOrTabLabel(text: "W365", help: nil))
            try assertTrue(URLNormalizer.isInternalBrowserURL("cra://newtab"))
        }

        await runTest("WPS cloud document dedup, File->Recent safe matching, and legacy item migration") {
            // Space & fullwidth-paren normalization
            try assertEqual(
                AccessibilityHelper.normalizeDocumentMatchKey("1 [只读]23级理力班-12月摸排 (1).xlsx"),
                AccessibilityHelper.normalizeDocumentMatchKey("23级理力班-12月摸排(1).xlsx")
            )
            try assertEqual(
                AccessibilityHelper.normalizeDocumentMatchKey("评审条例（试行）.docx"),
                AccessibilityHelper.normalizeDocumentMatchKey("评审条例(试行).docx")
            )

            // Safe File -> Open Recent matcher must never false-match File commands or short strings
            let target = "23级理力班-12月摸排 (1).xlsx"
            try assertTrue(AccessibilityHelper.matchesRecentDocumentTitle("23级理力班-12月摸排(1).xlsx", targetTitle: target, isInsideRecentSubmenu: true))
            try assertTrue(AccessibilityHelper.matchesRecentDocumentTitle("1 23级理力班-12月摸排(1).xlsx", targetTitle: target, isInsideRecentSubmenu: false))
            try assertTrue(AccessibilityHelper.matchesRecentDocumentTitle("23级理力班-12月摸排(1)", targetTitle: target, isInsideRecentSubmenu: true))
            try assertTrue(AccessibilityHelper.matchesRecentDocumentTitle("23级理力班-12月…", targetTitle: target, isInsideRecentSubmenu: true))
            try assertTrue(!AccessibilityHelper.matchesRecentDocumentTitle("1", targetTitle: target, isInsideRecentSubmenu: true))
            try assertTrue(!AccessibilityHelper.matchesRecentDocumentTitle("清除菜单", targetTitle: target, isInsideRecentSubmenu: true))
            try assertTrue(!AccessibilityHelper.matchesRecentDocumentTitle("打印...", targetTitle: "打印申请表.docx", isInsideRecentSubmenu: false))
            try assertTrue(!AccessibilityHelper.matchesRecentDocumentTitle("新建", targetTitle: "新建文本文档.docx", isInsideRecentSubmenu: false))

            // Empty-target cloud `.document` items must stay distinct across different docs,
            // while space-variant duplicates of the same doc collapse cleanly.
            let cloudA1 = WorkspaceItem(
                kind: .document,
                title: "23级理力班-12月摸排 (1).xlsx",
                subtitle: "WPS 云文档（通过最近文档恢复）",
                target: "",
                appBundleID: "com.kingsoft.wpsoffice.mac",
                appName: "WPS Office",
                metadata: ["tabTitle": "23级理力班-12月摸排 (1).xlsx"]
            )
            let cloudA2Dup = WorkspaceItem(
                kind: .document,
                title: "23级理力班-12月摸排(1).xlsx",
                subtitle: "WPS 云文档（通过最近文档恢复）",
                target: "",
                appBundleID: "com.kingsoft.wpsoffice.mac",
                appName: "WPS Office",
                metadata: ["tabTitle": "23级理力班-12月摸排(1).xlsx"]
            )
            let cloudB = WorkspaceItem(
                kind: .document,
                title: "年度汇报.pptx",
                subtitle: "WPS 云文档（通过最近文档恢复）",
                target: "",
                appBundleID: "com.kingsoft.wpsoffice.mac",
                appName: "WPS Office",
                metadata: ["tabTitle": "年度汇报.pptx"]
            )
            let dedupedCloud = await MainActor.run {
                WorkspaceStore.deduplicate([cloudA1, cloudA2Dup, cloudB])
            }
            try assertEqual(dedupedCloud.count, 2, "two distinct cloud docs remain distinct while space-variant duplicate collapses")

            // Legacy `.app` WPS cloud-tab item migrates to `.document` automatically
            let legacyWPSItem = WorkspaceItem(
                kind: .app,
                title: "23级理力班-12月摸排 (1).xlsx",
                subtitle: "WPS 标签页 / 云文档",
                target: "",
                appBundleID: "com.kingsoft.wpsoffice.mac",
                appName: "WPS Office",
                metadata: ["tabTitle": "23级理力班-12月摸排 (1).xlsx"]
            )
            let normalAppItem = WorkspaceItem(
                kind: .app,
                title: "日历",
                target: "",
                appBundleID: "com.apple.iCal",
                appName: "日历"
            )
            let (migrated, changed) = await MainActor.run {
                WorkspaceStore.migrateLegacyWPSTabItems([Workspace(name: "测试", items: [legacyWPSItem, normalAppItem])])
            }
            try assertTrue(changed, "legacy WPS item migrated")
            try assertEqual(migrated[0].items[0].kind, .document, "WPS cloud tab upgraded to .document")
            try assertEqual(migrated[0].items[1].kind, .app, "non-WPS app untouched")

            // WPS startpagerecent.xml attribute-style & child-element-style parsing to ksoqing://
            let attrXML = """
            <?xml version="1.0" encoding="UTF-8"?>
            <files>
              <file name="23级理力班-12月摸排(1).xlsx" fileid="9876543210" userId="1692672692" />
            </files>
            """.data(using: .utf8)!
            try assertEqual(
                DocumentPathResolver.parseWPSRecentXML(data: attrXML, matchingTitle: "23级理力班-12月摸排 (1).xlsx"),
                "ksoqing://type=open&fileid=9876543210&source=wpswidget_recentcloudfile",
                "attribute-style startpagerecent.xml resolves space-variant title to ksoqing:// URL"
            )

            let childXML = """
            <?xml version="1.0" encoding="UTF-8"?>
            <allfiles>
              <item>
                <fileName>先进制造与机器人学院学生奖学金评审条例（试行）.docx</fileName>
                <file_id>1122334455</file_id>
              </item>
            </allfiles>
            """.data(using: .utf8)!
            try assertEqual(
                DocumentPathResolver.parseWPSRecentXML(data: childXML, matchingTitle: "先进制造与机器人学院学生奖学金评审条例(试行).docx"),
                "ksoqing://type=open&fileid=1122334455&source=wpswidget_recentcloudfile",
                "child-element-style XML resolves fullwidth/halfwidth-paren title to ksoqing:// URL"
            )
        }

        await runTest("LaunchAtLoginManager plist generation, non-.app guard & path sync") {
            let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let plistURL = tempDir.appendingPathComponent("com.desksnap.app.launcher.plist")
            defer { try? FileManager.default.removeItem(at: tempDir) }

            let data = try LaunchAtLoginManager.makeLaunchAgentPlistData(appBundlePath: "/Applications/DeskSnap.app")
            let obj = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
            try assertEqual(obj?["Label"] as? String, LaunchAtLoginManager.launchAgentLabel)
            try assertEqual(obj?["RunAtLoad"] as? Bool, true)
            try assertEqual(obj?["ProgramArguments"] as? [String], ["/usr/bin/open", "-a", "/Applications/DeskSnap.app"])

            // Non-.app binary URL must be rejected cleanly
            let nonAppResult = LaunchAtLoginManager.setEnabled(
                true,
                appBundleURL: URL(fileURLWithPath: "/tmp/DeskSnap"),
                plistURL: plistURL
            )
            try assertTrue(nonAppResult.errorMessage != nil, "non-.app bundle rejected")

            // Path sync updates LaunchAgent plist when app moves to /Applications
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            let oldData = try LaunchAtLoginManager.makeLaunchAgentPlistData(appBundlePath: "/Users/wayne/build/DeskSnap.app")
            try oldData.write(to: plistURL)
            LaunchAtLoginManager.syncLaunchAgentPathIfNeeded(
                appBundleURL: URL(fileURLWithPath: "/Applications/DeskSnap.app"),
                plistURL: plistURL
            )
            let syncedData = try Data(contentsOf: plistURL)
            let syncedObj = try PropertyListSerialization.propertyList(from: syncedData, format: nil) as? [String: Any]
            try assertEqual(syncedObj?["ProgramArguments"] as? [String], ["/usr/bin/open", "-a", "/Applications/DeskSnap.app"])
        }

        await runTest("PDF Expert lsof multi-tab extraction & support log open/close tracking") {
            let sampleLsof = """
            p97487
            n/Users/wayne/Documents/Papers/scis_letter.pdf
            n/Users/wayne/Documents/Papers/开题报告孙宗元.pdf
            n/Users/wayne/Documents/Papers/scis_letter.pdf
            n/Users/wayne/Library/Application Support/PDF Expert/support.logs/rd2supportlog.txt
            n/Users/wayne/Library/Caches/com.readdle.PDFExpert-Mac/Cache.db
            n/private/var/folders/s2/tmp/session.pdf
            """
            let lsofPaths = DocumentPathResolver.extractUserDocumentPaths(fromLsofOutput: sampleLsof, requireFileExists: false)
            try assertEqual(lsofPaths.count, 2, "both open PDF tabs extracted cleanly without duplicates, support logs, or tmp files")
            try assertTrue(lsofPaths[0].hasSuffix("/scis_letter.pdf"))
            try assertTrue(lsofPaths[1].hasSuffix("/开题报告孙宗元.pdf"))

            let sampleLog = """
            INFO [2026-12-07 09:40:00.000] [Main thread] [PDF_Expert_DMG.PDFDocumentViewController] - Document was opened at path: /Users/wayne/Documents/a.pdf
            INFO [2026-12-07 09:41:00.000] [Main thread] [PDF_Expert_DMG.PDFDocumentViewController] - Document was opened at path: /Users/wayne/Documents/b.pdf
            INFO [2026-12-07 09:42:00.000] [Main thread] [PDF_Expert_DMG.PDFDocumentViewController] - Document closed at path: /Users/wayne/Documents/a.pdf
            """
            let logPaths = DocumentPathResolver.extractPDFExpertPaths(fromSupportLog: sampleLog, requireFileExists: false)
            try assertEqual(logPaths.first, "/Users/wayne/Documents/b.pdf", "still-open PDF prioritized ahead of closed PDF")
            try assertEqual(logPaths.count, 2, "closed PDF kept as lower-priority recent fallback")
        }

        print("Results: \(passed) passed, \(failed) failed")
        if failed > 0 {
            exit(1)
        }
    }
}
