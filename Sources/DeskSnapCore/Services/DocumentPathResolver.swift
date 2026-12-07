import Foundation
import SQLite3

/// Resolves exact local file paths for multi-tab document apps (such as WPS Office & PDF Expert)
/// by combining process open file descriptors (`lsof`), app recent-file metadata, and macOS Spotlight (`mdfind`).
public enum DocumentPathResolver {
    public static let documentExtensions: Set<String> = [
        "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pdf",
        "wps", "et", "dps", "csv", "rtf", "odt", "ods", "odp",
        "txt", "md", "pages", "numbers", "key", "tex"
    ]

    /// Inspects open file descriptors of `rootPID` (and optionally child processes)
    /// to find currently opened local user documents (including sibling files derived from `~$` lock files).
    public static func openDocumentsFromProcesses(
        rootPID: pid_t,
        processNameHint: String? = nil,
        includeChildProcesses: Bool = false
    ) async -> [String] {
        var pids = Set<Int>([Int(rootPID)])

        if includeChildProcesses,
           let psOut = await ProcessRunner.run(executablePath: "/bin/ps", arguments: ["-eo", "pid=,ppid=,comm="], timeoutSeconds: 2) {
            let hintLower = processNameHint?.lowercased()
            var childrenByParent: [Int: [Int]] = [:]
            for line in psOut.stdout.split(separator: "\n") {
                let parts = line.split(maxSplits: 2, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
                guard parts.count >= 3,
                      let pid = Int(parts[0]),
                      let ppid = Int(parts[1]) else { continue }
                childrenByParent[ppid, default: []].append(pid)
                let comm = String(parts[2]).lowercased()
                if let hintLower, !hintLower.isEmpty, comm.contains(hintLower) {
                    pids.insert(pid)
                }
            }
            var queue = [Int(rootPID)]
            while !queue.isEmpty {
                let cur = queue.removeFirst()
                for child in childrenByParent[cur] ?? [] {
                    if pids.insert(child).inserted {
                        queue.append(child)
                    }
                }
            }
        }

        let pidList = pids.sorted().map(String.init).joined(separator: ",")
        guard let lsofOut = await ProcessRunner.run(
            executablePath: "/usr/sbin/lsof",
            arguments: ["-Fn", "-p", pidList],
            timeoutSeconds: 2.0
        ) else {
            return []
        }

        return extractUserDocumentPaths(fromLsofOutput: lsofOut.stdout, requireFileExists: false)
    }

    /// Pure parser for `lsof -Fn` output, unit-testable without spawning processes.
    public static func extractUserDocumentPaths(
        fromLsofOutput output: String,
        requireFileExists: Bool = false
    ) -> [String] {
        var results: [String] = []
        var seen = Set<String>()

        for line in output.split(separator: "\n") {
            guard line.hasPrefix("n/") else { continue }
            let rawPath = unescapeLsofPath(String(line.dropFirst()))
            let resolvedPath = resolveLockFileIfNeeded(rawPath)
            let wasLockFile = (resolvedPath != rawPath)
            let normalized = URLNormalizer.normalizeFilePath(resolvedPath)

            guard isLikelyUserDocumentPath(normalized) else { continue }
            // Skip container-protected `fileExists` check for direct lsof FDs (kernel already guarantees it's open);
            // only verify existence when caller demands it or when deriving a sibling path from a `~$` lock file.
            if (requireFileExists || wasLockFile)
                && !isProtectedAppContainerPath(normalized)
                && !FileManager.default.fileExists(atPath: normalized) {
                continue
            }
            if seen.insert(normalized).inserted {
                results.append(normalized)
            }
        }
        return results
    }

    /// Decodes macOS `lsof -Fn` `\xHH` UTF-8 byte escape sequences (e.g. `\xe5\x85\x88` -> `"先"`)
    /// back into valid UTF-8 strings.
    public static func unescapeLsofPath(_ raw: String) -> String {
        guard raw.contains("\\x") else { return raw }
        let bytes = Array(raw.utf8)
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)

        func hexVal(_ b: UInt8) -> UInt8? {
            switch b {
            case 48...57: return b - 48        // '0'-'9'
            case 65...70: return b - 55        // 'A'-'F'
            case 97...102: return b - 87       // 'a'-'f'
            default: return nil
            }
        }

        var i = 0
        while i < bytes.count {
            if bytes[i] == 92, // '\\'
               i + 3 < bytes.count,
               bytes[i + 1] == 120, // 'x'
               let hi = hexVal(bytes[i + 2]),
               let lo = hexVal(bytes[i + 3]) {
                out.append((hi << 4) | lo)
                i += 4
            } else {
                out.append(bytes[i])
                i += 1
            }
        }
        return String(bytes: out, encoding: .utf8) ?? raw
    }

    public static func isProtectedAppContainerPath(_ path: String) -> Bool {
        path.lowercased().contains("/library/containers/")
    }

    /// Converts Office/WPS temporary lock paths (`/~$foo.docx` or `/.~lock.foo.docx#`) back to their sibling document path.
    public static func resolveLockFileIfNeeded(_ path: String) -> String {
        let url = URL(fileURLWithPath: path)
        let name = url.lastPathComponent
        let dir = url.deletingLastPathComponent()

        if name.hasPrefix("~$") {
            let realName = String(name.dropFirst(2))
            return dir.appendingPathComponent(realName).path
        }
        if name.hasPrefix(".~lock.") && name.hasSuffix("#") {
            let trimmed = String(name.dropFirst(".~lock.".count).dropLast())
            return dir.appendingPathComponent(trimmed).path
        }
        return path
    }

    public static func isLikelyUserDocumentPath(_ path: String) -> Bool {
        let lower = path.lowercased()
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        guard documentExtensions.contains(ext) else { return false }

        let excludedFragments = [
            "/applications/",
            "/system/",
            "/private/var/",
            "/usr/",
            "/library/fonts/",
            "/library/caches/",
            "/library/logs/",
            "/library/preferences/",
            "/library/httpstorages/",
            "/library/saved application state/",
            "/support.logs/",
            "/crashlytics",
            "/.tipkit/",
            "/amplitude/",
            "/library/application support/kingsoft/office6/res",
            "/library/application support/kingsoft/office6/mui",
            "/library/application support/kingsoft/office6/dicts",
            "/library/application support/kingsoft/office6/templates",
            "/office6/res/",
            "/office6/mui/",
            "/office6/templates/",
            "/.kingsoft/",
            "/.trash/"
        ]
        if excludedFragments.contains(where: { lower.contains($0) }) {
            return false
        }
        // Exclude internal app data files under ~/Library/Application Support/ except whitelisted cloud doc caches
        if lower.contains("/library/application support/") && !lower.contains("/wps cloud files/") {
            return false
        }
        let baseName = URL(fileURLWithPath: path).lastPathComponent
        if baseName.hasPrefix(".") || baseName.hasPrefix("~$") {
            return false
        }
        return true
    }

    /// Reads recent opened PDF paths from PDF Expert's unsandboxed support log (tail 128 KB only, <1ms)
    /// as a lightweight supplemental path index for matching window/tab titles.
    public static func discoverPDFExpertKnownDocumentPaths() -> [String] {
        let logPath = "\(NSHomeDirectory())/Library/Application Support/PDF Expert/support.logs/rd2supportlog.txt"
        guard let fh = FileHandle(forReadingAtPath: logPath) else { return [] }
        defer { try? fh.close() }
        let fileSize = (try? fh.seekToEnd()) ?? 0
        let tailBytes: UInt64 = 131_072
        let offset = fileSize > tailBytes ? (fileSize - tailBytes) : 0
        try? fh.seek(toOffset: offset)
        guard let data = try? fh.readToEnd(),
              let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            return []
        }
        return extractPDFExpertPaths(fromSupportLog: text)
    }

    /// Pure parser for PDF Expert `rd2supportlog.txt` open/close entries.
    /// Returns paths currently open (or recently opened, most recent first) that exist on disk.
    public static func extractPDFExpertPaths(fromSupportLog logText: String, requireFileExists: Bool = true) -> [String] {
        let openedMarker = "Document was opened at path: "
        let closedMarker = "Document closed at path: "
        var openOrder: [String] = []
        var recentOrder: [String] = []

        for rawLine in logText.split(separator: "\n") {
            let line = String(rawLine)
            if let range = line.range(of: openedMarker) {
                let raw = String(line[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                let norm = URLNormalizer.normalizeFilePath(raw)
                guard isLikelyUserDocumentPath(norm) else { continue }
                openOrder.removeAll { $0 == norm }
                openOrder.append(norm)
                recentOrder.removeAll { $0 == norm }
                recentOrder.append(norm)
            } else if let range = line.range(of: closedMarker) {
                let raw = String(line[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                let norm = URLNormalizer.normalizeFilePath(raw)
                openOrder.removeAll { $0 == norm }
            }
        }

        // Prioritize paths that weren't closed yet, then most recently opened fallbacks
        var combined: [String] = []
        var seen = Set<String>()
        for path in Array(openOrder.reversed()) + Array(recentOrder.reversed()) {
            guard seen.insert(path).inserted else { continue }
            if !requireFileExists || FileManager.default.fileExists(atPath: path) {
                combined.append(path)
            }
        }
        return combined
    }

    /// Reads WPS Office recent-document paths from its local config files so tab titles resolve immediately.
    public static func discoverWPSKnownDocumentPaths() -> [String] {
        let home = NSHomeDirectory()
        let candidateRoots = [
            "\(home)/Library/Containers/com.kingsoft.wpsoffice.mac/Data/Library/Application Support/Kingsoft/office6",
            "\(home)/Library/Containers/com.kingsoft.wpsoffice.mac/Data/Library/Preferences",
            "\(home)/Library/Application Support/Kingsoft/office6"
        ]

        var paths: [String] = []
        var seen = Set<String>()
        guard let regex = try? NSRegularExpression(
            pattern: #"(/Users/[^\s"<>|\r\n]+?\.(?:docx|doc|xlsx|xls|pptx|ppt|pdf|wps|et|dps|csv|rtf|txt|md))"#,
            options: [.caseInsensitive]
        ) else {
            return []
        }

        for root in candidateRoots {
            guard FileManager.default.fileExists(atPath: root),
                  let enumerator = FileManager.default.enumerator(
                    at: URL(fileURLWithPath: root),
                    includingPropertiesForKeys: [.fileSizeKey],
                    options: [.skipsHiddenFiles]
                  ) else { continue }

            var scannedFiles = 0
            for case let fileURL as URL in enumerator {
                scannedFiles += 1
                if scannedFiles > 80 { break }
                let ext = fileURL.pathExtension.lowercased()
                guard ["xml", "cfg", "ini", "json", "txt", "dat", "plist", "log"].contains(ext) else { continue }
                if let size = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize), size > 2_000_000 {
                    continue
                }
                guard let content = try? String(contentsOf: fileURL, encoding: .utf8) else { continue }
                let nsRange = NSRange(content.startIndex..<content.endIndex, in: content)
                for match in regex.matches(in: content, range: nsRange) {
                    guard match.numberOfRanges >= 2,
                          let r = Range(match.range(at: 1), in: content) else { continue }
                    let raw = String(content[r])
                    let decoded = raw.removingPercentEncoding ?? raw
                    let norm = URLNormalizer.normalizeFilePath(decoded)
                    if isLikelyUserDocumentPath(norm),
                       FileManager.default.fileExists(atPath: norm),
                       seen.insert(norm).inserted {
                        paths.append(norm)
                    }
                }
            }
        }
        return paths
    }

    /// Best-effort read-only lookup for WPS Office cloud/recent documents across:
    /// 1) Official WPS Widget XML caches in App Group (`startpagerecent.xml`, `recentlocalfile.xml`),
    /// 2) WPS local SQLite databases (`recentfile.db`, `cloudfile.db`, `cache.db`, `qing.db`, `spotlight.db`).
    /// Returns a native `ksoqing://type=open&fileid=...` URL, an `https://` cloud URL, or a local `/Users/...` path.
    /// Fails cleanly in <1ms if macOS App Data / Full Disk Access permission is not granted.
    public static func queryWPSCloudOrRecentTarget(forTabTitle rawTitle: String) -> String? {
        let targetNorm = AccessibilityHelper.normalizeDocumentMatchKey(rawTitle)
        let targetStem = AccessibilityHelper.normalizeDocumentMatchKey(
            URL(fileURLWithPath: AccessibilityHelper.cleanWindowMenuDocumentTitle(rawTitle))
                .deletingPathExtension()
                .lastPathComponent
        )
        guard !targetNorm.isEmpty else { return nil }

        let home = NSHomeDirectory()

        // 1. Official WPS App Group XML caches (used by WPS's own macOS "Recent Files" widget)
        let groupIDs = ["YK4WKE5WAM.wpsoffice", "2G98R5QYU5.wpsoffice"]
        let xmlRelativePaths = [
            "Library/Caches/startpagerecent.xml",
            "Library/Caches/recentlocalfile.xml"
        ]
        for gid in groupIDs {
            for rel in xmlRelativePaths {
                let xmlPath = "\(home)/Library/Group Containers/\(gid)/\(rel)"
                if let data = try? Data(contentsOf: URL(fileURLWithPath: xmlPath)),
                   let hit = parseWPSRecentXML(data: data, matchingTitle: rawTitle) {
                    return hit
                }
            }
        }

        // 2. WPS Office local SQLite databases
        let wpsData = "\(home)/Library/Containers/com.kingsoft.wpsoffice.mac/Data"
        let fcDir = "\(wpsData)/Library/Application Support/Kingsoft/WPS Cloud Files/userdata/qing/filecache"

        var dbPaths: [String] = []
        if let entries = try? FileManager.default.contentsOfDirectory(atPath: fcDir) {
            for entry in entries {
                let subDir = "\(fcDir)/\(entry)"
                for dbName in ["recentfile.db", "cloudfile.db", "cache.db"] {
                    let candidate = "\(subDir)/\(dbName)"
                    if FileManager.default.fileExists(atPath: candidate) {
                        dbPaths.append(candidate)
                    }
                }
            }
        }
        let extraDBs = [
            "\(wpsData)/Library/Application Support/Kingsoft/WPS Cloud Files/userdata/qing/qing.db",
            "\(wpsData)/.kingsoft/office6/kspotlight/spotlight.db"
        ]
        for candidate in extraDBs where FileManager.default.fileExists(atPath: candidate) {
            dbPaths.append(candidate)
        }

        for dbPath in dbPaths {
            if let hit = querySQLiteDatabase(at: dbPath, targetNorm: targetNorm, targetStem: targetStem) {
                return hit
            }
        }
        return nil
    }

    /// Returns whether this process can currently read WPS Office's App Group or Cloud cache directory
    /// (requires macOS "Allow access to other apps' data" or Full Disk Access).
    public static func hasWPSContainerReadAccess() -> Bool {
        let home = NSHomeDirectory()
        let probes = [
            "\(home)/Library/Group Containers/YK4WKE5WAM.wpsoffice/Library/Caches/startpagerecent.xml",
            "\(home)/Library/Group Containers/YK4WKE5WAM.wpsoffice/Library/Caches/recentlocalfile.xml",
            "\(home)/Library/Group Containers/2G98R5QYU5.wpsoffice/Library/Caches/startpagerecent.xml"
        ]
        for path in probes {
            if (try? Data(contentsOf: URL(fileURLWithPath: path), options: [.mappedIfSafe])) != nil {
                return true
            }
        }
        let fcDir = "\(home)/Library/Containers/com.kingsoft.wpsoffice.mac/Data/Library/Application Support/Kingsoft/WPS Cloud Files/userdata/qing/filecache"
        return (try? FileManager.default.contentsOfDirectory(atPath: fcDir)) != nil
    }

    /// Constructs the official WPS Office macOS URL scheme for opening a WPS Cloud document by its `fileid`.
    public static func makeWPSCloudOpenURL(fileID: String) -> String? {
        let trimmed = fileID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3,
              !trimmed.contains(" "),
              !trimmed.contains("/"),
              !trimmed.contains("\\") else {
            return nil
        }
        let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? trimmed
        return "ksoqing://type=open&fileid=\(encoded)&source=wpswidget_recentcloudfile"
    }

    /// Parses WPS Office's `startpagerecent.xml` or `recentlocalfile.xml` (supporting both XML attributes
    /// and nested child elements) to resolve a document title to a `ksoqing://` cloud URL or local path.
    public static func parseWPSRecentXML(data: Data, matchingTitle rawTitle: String) -> String? {
        let targetNorm = AccessibilityHelper.normalizeDocumentMatchKey(rawTitle)
        let targetStem = AccessibilityHelper.normalizeDocumentMatchKey(
            URL(fileURLWithPath: AccessibilityHelper.cleanWindowMenuDocumentTitle(rawTitle))
                .deletingPathExtension()
                .lastPathComponent
        )
        guard !targetNorm.isEmpty else { return nil }

        let delegate = WPSRecentXMLParserDelegate(targetNorm: targetNorm, targetStem: targetStem)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.bestMatch
    }

    private static let wpsFileIDKeys: Set<String> = [
        "fileid", "file_id", "fid", "roamingid", "roaming_id", "cloudid", "cloud_id", "qingid", "id"
    ]

    private static let excludedIDKeyFragments: [String] = [
        "user", "corp", "group", "parent", "terminal", "device", "db", "local", "cache", "creator", "modifier", "type", "src"
    ]

    private static func isLikelyWPSFileIDKey(_ lowerKey: String) -> Bool {
        if wpsFileIDKeys.contains(lowerKey) {
            return true
        }
        if lowerKey.contains("fileid") || lowerKey.contains("roamingid") {
            return !excludedIDKeyFragments.contains(where: { lowerKey.contains($0) })
        }
        return false
    }

    private final class WPSRecentXMLParserDelegate: NSObject, XMLParserDelegate {
        struct ElementFrame {
            let name: String
            var fields: [String: String]
            var textBuffer: String
        }

        let targetNorm: String
        let targetStem: String
        var stack: [ElementFrame] = []
        var bestMatch: String?
        var fallbackCloudURL: String?

        init(targetNorm: String, targetStem: String) {
            self.targetNorm = targetNorm
            self.targetStem = targetStem
        }

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String] = [:]
        ) {
            var fields: [String: String] = [:]
            for (k, v) in attributeDict {
                let trimmed = v.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    fields[k.lowercased()] = trimmed
                }
            }
            stack.append(ElementFrame(name: elementName.lowercased(), fields: fields, textBuffer: ""))
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard !stack.isEmpty else { return }
            stack[stack.count - 1].textBuffer.append(string)
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?
        ) {
            guard let frame = stack.popLast() else { return }
            let trimmedText = frame.textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedText.isEmpty, !stack.isEmpty {
                stack[stack.count - 1].fields[frame.name] = trimmedText
            }

            guard bestMatch == nil, !frame.fields.isEmpty else { return }

            // Check if any field value in this XML record matches our document title
            var recordMatches = false
            for (_, val) in frame.fields {
                let normVal = AccessibilityHelper.normalizeDocumentMatchKey(val)
                if normVal == targetNorm
                    || (targetNorm.count >= 4 && normVal.contains(targetNorm))
                    || (targetStem.count >= 4 && normVal.contains(targetStem)) {
                    recordMatches = true
                    break
                }
            }
            guard recordMatches else { return }

            // Extract local path, cloud fileid, or web URL from the matched record
            var localPath: String?
            var fileID: String?
            var webURL: String?

            for (key, val) in frame.fields {
                if val.hasPrefix("/Users/") || val.hasPrefix("file://") {
                    let norm = URLNormalizer.normalizeFilePath(val)
                    if DocumentPathResolver.isLikelyUserDocumentPath(norm) {
                        localPath = norm
                    }
                } else if DocumentPathResolver.isLikelyWPSFileIDKey(key) {
                    if fileID == nil || key == "fileid" || key == "file_id" {
                        fileID = val
                    }
                } else if (val.hasPrefix("https://") || val.hasPrefix("http://")),
                          (val.contains("kdocs.cn") || val.contains("wps.cn")) {
                    webURL = val
                } else if val.hasPrefix("ksoqing://") {
                    webURL = val
                }
            }

            // Prefer real non-container local file if it exists on disk;
            // for WPS Cloud docs, prefer native `ksoqing://type=open&fileid=...` URL!
            if let localPath,
               !DocumentPathResolver.isProtectedAppContainerPath(localPath),
               FileManager.default.fileExists(atPath: localPath) {
                bestMatch = localPath
            } else if let fileID, let ksoURL = DocumentPathResolver.makeWPSCloudOpenURL(fileID: fileID) {
                bestMatch = ksoURL
            } else if let localPath {
                bestMatch = localPath
            } else if let webURL {
                fallbackCloudURL = webURL
            }
        }

        func parserDidEndDocument(_ parser: XMLParser) {
            if bestMatch == nil {
                bestMatch = fallbackCloudURL
            }
        }
    }

    private static func querySQLiteDatabase(
        at dbPath: String,
        targetNorm: String,
        targetStem: String
    ) -> String? {
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              let db else {
            if let db { sqlite3_close(db) }
            return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 120)

        var tables: [String] = []
        var tableStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT name FROM sqlite_master WHERE type='table'", -1, &tableStmt, nil) == SQLITE_OK {
            defer { sqlite3_finalize(tableStmt) }
            while sqlite3_step(tableStmt) == SQLITE_ROW {
                if let cStr = sqlite3_column_text(tableStmt, 0) {
                    tables.append(String(cString: cStr))
                }
            }
        }

        var fallbackContainerPath: String?
        var fallbackCloudURL: String?
        for table in tables {
            let escapedTable = table.replacingOccurrences(of: "\"", with: "\"\"")
            let sql = "SELECT * FROM \"\(escapedTable)\" LIMIT 800"
            var rowStmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &rowStmt, nil) == SQLITE_OK else { continue }
            defer { sqlite3_finalize(rowStmt) }

            let colCount = sqlite3_column_count(rowStmt)
            var colNames: [String] = []
            colNames.reserveCapacity(Int(colCount))
            for col in 0..<colCount {
                let name = sqlite3_column_name(rowStmt, col).map { String(cString: $0).lowercased() } ?? ""
                colNames.append(name)
            }

            while sqlite3_step(rowStmt) == SQLITE_ROW {
                var pairs: [(key: String, val: String)] = []
                pairs.reserveCapacity(Int(colCount))
                var rowMatches = false

                for col in 0..<colCount {
                    let colType = sqlite3_column_type(rowStmt, col)
                    guard colType == SQLITE_TEXT || colType == SQLITE_INTEGER else { continue }
                    let val: String
                    if colType == SQLITE_TEXT, let cStr = sqlite3_column_text(rowStmt, col) {
                        val = String(cString: cStr).trimmingCharacters(in: .whitespacesAndNewlines)
                    } else if colType == SQLITE_INTEGER {
                        val = String(sqlite3_column_int64(rowStmt, col))
                    } else {
                        continue
                    }
                    guard !val.isEmpty, val.count <= 2048 else { continue }
                    pairs.append((colNames[Int(col)], val))
                    if !rowMatches && colType == SQLITE_TEXT {
                        let normVal = AccessibilityHelper.normalizeDocumentMatchKey(val)
                        if normVal.contains(targetNorm) || (targetStem.count >= 4 && normVal.contains(targetStem)) {
                            rowMatches = true
                        }
                    }
                }

                guard rowMatches else { continue }
                var matchedFileID: String?
                for (key, text) in pairs {
                    if text.hasPrefix("/Users/") {
                        let normalized = URLNormalizer.normalizeFilePath(text)
                        if isLikelyUserDocumentPath(normalized) {
                            if !isProtectedAppContainerPath(normalized) && FileManager.default.fileExists(atPath: normalized) {
                                return normalized
                            }
                            if fallbackContainerPath == nil {
                                fallbackContainerPath = normalized
                            }
                        }
                    } else if isLikelyWPSFileIDKey(key) {
                        if matchedFileID == nil || key == "fileid" || key == "file_id" {
                            matchedFileID = text
                        }
                    } else if fallbackCloudURL == nil,
                              (text.hasPrefix("https://") || text.hasPrefix("http://") || text.hasPrefix("ksoqing://")),
                              (text.contains("kdocs.cn") || text.contains("wps.cn") || text.hasPrefix("ksoqing://")) {
                        fallbackCloudURL = text
                    }
                }
                if let fid = matchedFileID, let ksoURL = makeWPSCloudOpenURL(fileID: fid) {
                    return ksoURL
                }
            }
        }
        return fallbackContainerPath ?? fallbackCloudURL
    }

    /// Resolves a tab's file title (possibly truncated with `…`) to its full local file path
    /// using `knownPaths` first, then macOS Spotlight (`mdfind`).
    public static func resolveLocalPath(
        forTabTitle rawTitle: String,
        helpText: String?,
        knownPaths: [String]
    ) async -> String? {
        // 1. Check if AXHelp tooltip already contains an absolute path
        if let helpText, let extracted = extractExistingPath(from: helpText) {
            return extracted
        }

        let trimmed = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lowerTitle = trimmed.lowercased()
        let normTitle = AccessibilityHelper.normalizeDocumentMatchKey(trimmed)
        let isTruncated = trimmed.hasSuffix("…") || trimmed.hasSuffix("...")
        let cleanPrefix = trimmed
            .replacingOccurrences(of: "…", with: "")
            .replacingOccurrences(of: "...", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let normPrefix = AccessibilityHelper.normalizeDocumentMatchKey(cleanPrefix)

        // 2. Match against known paths (`lsof` + WPS recent files), tolerant of spaces/parens differences
        for p in knownPaths {
            let base = URL(fileURLWithPath: p).lastPathComponent.lowercased()
            let stem = URL(fileURLWithPath: p).deletingPathExtension().lastPathComponent.lowercased()
            let normBase = AccessibilityHelper.normalizeDocumentMatchKey(base)
            let normStem = AccessibilityHelper.normalizeDocumentMatchKey(stem)
            if base == lowerTitle || stem == lowerTitle || (!normTitle.isEmpty && (normBase == normTitle || normStem == normTitle)) {
                return p
            }
            if isTruncated && cleanPrefix.count >= 4 {
                if base.hasPrefix(cleanPrefix) || stem.hasPrefix(cleanPrefix)
                    || (!normPrefix.isEmpty && (normBase.hasPrefix(normPrefix) || normStem.hasPrefix(normPrefix))) {
                    return p
                }
            }
        }

        // 3. Fast Spotlight lookup (`mdfind`) for documents with an extension or long prefix
        var queries: [String] = []
        let escaped = cleanPrefix.replacingOccurrences(of: "'", with: "\\'")
        let ext = URL(fileURLWithPath: trimmed).pathExtension.lowercased()
        if !isTruncated && documentExtensions.contains(ext) {
            let exactEscaped = trimmed.replacingOccurrences(of: "'", with: "\\'")
            queries.append("kMDItemFSName == '\(exactEscaped)'c")
            // Also try space-collapsed variant before "(" (WPS Window menu adds a space before "(1)")
            let compact = trimmed.replacingOccurrences(of: " (", with: "(").replacingOccurrences(of: " （", with: "（")
            if compact != trimmed {
                let compactEscaped = compact.replacingOccurrences(of: "'", with: "\\'")
                queries.append("kMDItemFSName == '\(compactEscaped)'c")
            }
        } else if isTruncated && cleanPrefix.count >= 5 {
            queries.append("kMDItemFSName == '\(escaped)*'c")
        }

        for query in queries {
            guard let out = await ProcessRunner.run(
                executablePath: "/usr/bin/mdfind",
                arguments: ["-onlyin", NSHomeDirectory(), query],
                timeoutSeconds: 0.55
            ) else {
                continue
            }

            let candidates = out.stdout
                .split(separator: "\n")
                .map { URLNormalizer.normalizeFilePath(String($0)) }
                .filter { isLikelyUserDocumentPath($0) && FileManager.default.fileExists(atPath: $0) }

            if candidates.count == 1 { return candidates[0] }
            if candidates.count > 1 {
                // Prefer the most recently modified candidate
                return candidates.max { lhs, rhs in
                    let d1 = (try? FileManager.default.attributesOfItem(atPath: lhs)[.modificationDate] as? Date) ?? .distantPast
                    let d2 = (try? FileManager.default.attributesOfItem(atPath: rhs)[.modificationDate] as? Date) ?? .distantPast
                    return d1 < d2
                }
            }
        }
        return nil
    }

    private static func extractExistingPath(from text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("/") {
            let norm = URLNormalizer.normalizeFilePath(trimmed)
            if FileManager.default.fileExists(atPath: norm) {
                return norm
            }
        }
        if let range = trimmed.range(of: #"/Users/[^\r\n]+"#, options: .regularExpression) {
            let norm = URLNormalizer.normalizeFilePath(String(trimmed[range]))
            if FileManager.default.fileExists(atPath: norm) {
                return norm
            }
        }
        return nil
    }
}
