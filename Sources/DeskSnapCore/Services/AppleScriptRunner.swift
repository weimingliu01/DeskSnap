import Foundation

public struct AppleScriptError: Error, LocalizedError, Sendable {
    public let code: Int
    public let message: String

    public init(code: Int, message: String) {
        self.code = code
        self.message = message
    }

    public var isPermissionDenied: Bool {
        // -1743: errAEEventNotPermitted (Automation permission denied)
        code == -1743
    }

    public var errorDescription: String? {
        message
    }
}

public enum AppleScriptRunner {
    // `.workItem` guarantees GCD drains autorelease pools immediately after each AppleScript invocation
    private static let queue = DispatchQueue(
        label: "com.desksnap.applescript",
        qos: .userInitiated,
        autoreleaseFrequency: .workItem
    )

    /// Executes an AppleScript string off the main thread with a built-in AppleEvent timeout.
    public static func run(_ source: String, timeoutSeconds: Int = 8) async -> Result<String, AppleScriptError> {
        let wrapped = """
        with timeout of \(max(2, timeoutSeconds)) seconds
        \(source)
        end timeout
        """

        return await withCheckedContinuation { continuation in
            queue.async {
                autoreleasepool {
                    var errorDict: NSDictionary?
                    guard let script = NSAppleScript(source: wrapped) else {
                        continuation.resume(returning: .failure(AppleScriptError(code: -1, message: "无法编译 AppleScript")))
                        return
                    }
                    let descriptor = script.executeAndReturnError(&errorDict)
                    if let errorDict {
                        let code = (errorDict[NSAppleScript.errorNumber] as? Int) ?? -1
                        let message = (errorDict[NSAppleScript.errorMessage] as? String)
                            ?? (errorDict[NSAppleScript.errorBriefMessage] as? String)
                            ?? "AppleScript 执行失败 (\(code))"
                        continuation.resume(returning: .failure(AppleScriptError(code: code, message: message)))
                        return
                    }
                    continuation.resume(returning: .success(descriptor.stringValue ?? ""))
                }
            }
        }
    }

    /// Escapes a string for safe embedding inside AppleScript double quotes.
    public static func escape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
    }

    /// Escapes a path for safe single-quoted POSIX shell usage.
    public static func shellSingleQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

public enum ProcessRunner {
    public struct Output: Sendable {
        public let exitCode: Int32
        public let stdout: String
        public let stderr: String
    }

    public static func run(
        executablePath: String,
        arguments: [String],
        timeoutSeconds: Double = 5.0
    ) async -> Output? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executablePath)
                process.arguments = arguments

                let outPipe = Pipe()
                let errPipe = Pipe()
                process.standardOutput = outPipe
                process.standardError = errPipe

                let finishLock = NSLock()
                var finished = false
                let finish: (Output?) -> Void = { value in
                    finishLock.lock()
                    defer { finishLock.unlock() }
                    guard !finished else { return }
                    finished = true
                    continuation.resume(returning: value)
                }

                let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global())
                timer.schedule(deadline: .now() + timeoutSeconds)
                timer.setEventHandler {
                    if process.isRunning {
                        process.terminate()
                    }
                    finish(nil)
                }
                timer.resume()

                do {
                    try process.run()
                    let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    timer.cancel()
                    let stdout = String(data: outData, encoding: .utf8) ?? ""
                    let stderr = String(data: errData, encoding: .utf8) ?? ""
                    finish(Output(exitCode: process.terminationStatus, stdout: stdout, stderr: stderr))
                } catch {
                    timer.cancel()
                    finish(nil)
                }
            }
        }
    }
}
