import Foundation

private let machServiceName = "com.phil.CodexMacHelper"
private let allowedCodexPaths = [
    "/opt/homebrew/bin/codex",
    "/usr/local/bin/codex"
]
private let codexExecutionPath = [
    "/opt/homebrew/bin",
    "/usr/local/bin",
    "/usr/bin",
    "/bin",
    "/usr/sbin",
    "/sbin"
].joined(separator: ":")

private enum CodexMacHelperError: Error, LocalizedError {
    case invalidSchemaVersion(Int)
    case unsupportedSandbox(String)
    case codexPathNotAllowed(String)
    case codexNotExecutable(String)
    case workspaceMissing(String)
    case workspaceNotAllowed(String)
    case launchFailed(String)
    case timedOut(TimeInterval)
    case codexFailed(Int32)

    var errorDescription: String? {
        switch self {
        case .invalidSchemaVersion(let version):
            "Unsupported helper request schema version \(version)."
        case .unsupportedSandbox(let sandbox):
            "Unsupported sandbox mode '\(sandbox)'."
        case .codexPathNotAllowed(let path):
            "Codex path is not in the helper allowlist: \(path)."
        case .codexNotExecutable(let path):
            "Codex CLI is not executable at \(path)."
        case .workspaceMissing(let path):
            "Workspace folder does not exist at \(path)."
        case .workspaceNotAllowed(let path):
            "Workspace is not in the helper allowlist: \(path)."
        case .launchFailed(let message):
            "Could not launch Codex CLI: \(message)"
        case .timedOut(let seconds):
            "Codex CLI timed out after \(Int(seconds)) seconds."
        case .codexFailed(let status):
            "Codex CLI exited with status \(status)."
        }
    }
}

private final class CodexHelperRunner {
    private let encoder: JSONEncoder

    init() {
        self.encoder = JSONEncoder()
        self.encoder.outputFormatting = [.sortedKeys]
    }

    func run(requestData: Data) -> Data {
        let request: CodexHelperExecutionRequest
        do {
            request = try JSONDecoder().decode(CodexHelperExecutionRequest.self, from: requestData)
        } catch {
            return encodeEvents([
                CodexHelperEvent(kind: .error, taskID: "unknown", message: error.localizedDescription, exitCode: nil)
            ])
        }

        return encodeEvents(run(request: request))
    }

    private func run(request: CodexHelperExecutionRequest) -> [CodexHelperEvent] {
        var events: [CodexHelperEvent] = []

        do {
            let workspace = try validate(request)
            events.append(CodexHelperEvent(
                kind: .started,
                taskID: request.taskID,
                message: "Starting codex exec in \(workspace) with \(request.sandboxMode) sandbox.",
                exitCode: nil
            ))

            let outputPipe = Pipe()
            let errorPipe = Pipe()
            let process = Process()
            process.executableURL = URL(fileURLWithPath: request.codexPath)
            process.currentDirectoryURL = URL(fileURLWithPath: workspace)
            process.environment = codexEnvironment()
            process.arguments = [
                "exec",
                "--sandbox", request.sandboxMode,
                "-C", workspace,
                request.prompt
            ]
            process.standardOutput = outputPipe
            process.standardError = errorPipe

            do {
                try process.run()
            } catch {
                throw CodexMacHelperError.launchFailed(error.localizedDescription)
            }

            let deadline = Date().addingTimeInterval(max(1, request.timeoutSeconds))
            while process.isRunning && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.2)
            }

            if process.isRunning {
                process.terminate()
                throw CodexMacHelperError.timedOut(request.timeoutSeconds)
            }

            let output = String(data: outputPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let errorOutput = String(data: errorPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""

            if !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                events.append(CodexHelperEvent(kind: .output, taskID: request.taskID, message: trimForEvent(output), exitCode: nil))
            }

            if !errorOutput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                events.append(CodexHelperEvent(kind: .output, taskID: request.taskID, message: trimForEvent(errorOutput), exitCode: nil))
            }

            guard process.terminationStatus == 0 else {
                throw CodexMacHelperError.codexFailed(process.terminationStatus)
            }

            events.append(CodexHelperEvent(
                kind: .finished,
                taskID: request.taskID,
                message: "Codex CLI finished successfully.",
                exitCode: process.terminationStatus
            ))
        } catch {
            events.append(CodexHelperEvent(
                kind: .error,
                taskID: request.taskID,
                message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription,
                exitCode: nil
            ))
        }

        return events
    }

    private func encodeEvents(_ events: [CodexHelperEvent]) -> Data {
        let lines = events.compactMap { event -> String? in
            guard let data = try? encoder.encode(event) else { return nil }
            return String(data: data, encoding: .utf8)
        }
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    private func canonicalDirectoryPath(_ path: String) throws -> String {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw CodexMacHelperError.workspaceMissing(path)
        }
        return url.path
    }

    private func isWorkspace(_ workspace: String, allowedBy roots: [String]) -> Bool {
        roots.contains { root in
            guard let canonicalRoot = try? canonicalDirectoryPath(root) else { return false }
            return workspace == canonicalRoot || workspace.hasPrefix(canonicalRoot + "/")
        }
    }

    private func validate(_ request: CodexHelperExecutionRequest) throws -> String {
        guard request.schemaVersion == CodexHelperProtocol.schemaVersion else {
            throw CodexMacHelperError.invalidSchemaVersion(request.schemaVersion)
        }

        guard request.sandboxMode == "read-only" || request.sandboxMode == "workspace-write" else {
            throw CodexMacHelperError.unsupportedSandbox(request.sandboxMode)
        }

        let codexPath = URL(fileURLWithPath: request.codexPath).standardizedFileURL.path
        guard allowedCodexPaths.contains(codexPath) else {
            throw CodexMacHelperError.codexPathNotAllowed(codexPath)
        }

        guard FileManager.default.isExecutableFile(atPath: codexPath) else {
            throw CodexMacHelperError.codexNotExecutable(codexPath)
        }

        let workspace = try canonicalDirectoryPath(request.workspaceRoot)
        guard isWorkspace(workspace, allowedBy: request.allowedWorkspaceRoots) else {
            throw CodexMacHelperError.workspaceNotAllowed(workspace)
        }
        return workspace
    }

    private func codexEnvironment() -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = codexExecutionPath

        let userName = NSUserName()
        if environment["HOME"]?.isEmpty ?? true {
            environment["HOME"] = FileManager.default.homeDirectoryForCurrentUser.path
        }
        if environment["USER"]?.isEmpty ?? true {
            environment["USER"] = userName
        }
        if environment["LOGNAME"]?.isEmpty ?? true {
            environment["LOGNAME"] = userName
        }

        return environment
    }

    private func trimForEvent(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 4_000 else { return trimmed }
        return "\(trimmed.prefix(4_000))\n... output truncated ..."
    }
}

private final class CodexMacHelperXPCService: NSObject, CodexMacHelperXPCProtocol {
    private let runner = CodexHelperRunner()

    func execute(_ requestData: Data, withReply reply: @escaping (Data) -> Void) {
        reply(runner.run(requestData: requestData))
    }
}

private final class CodexMacHelperListenerDelegate: NSObject, NSXPCListenerDelegate {
    private let service = CodexMacHelperXPCService()

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        newConnection.exportedInterface = NSXPCInterface(with: CodexMacHelperXPCProtocol.self)
        newConnection.exportedObject = service
        newConnection.resume()
        return true
    }
}

private func runOnce() {
    let input = FileHandle.standardInput.readDataToEndOfFile()
    let output = CodexHelperRunner().run(requestData: input)
    FileHandle.standardOutput.write(output)
}

private func runService() {
    let listener = NSXPCListener(machServiceName: machServiceName)
    let delegate = CodexMacHelperListenerDelegate()
    listener.delegate = delegate
    listener.resume()
    RunLoop.main.run()
}

if CommandLine.arguments.contains("--run-once") {
    runOnce()
} else {
    runService()
}
