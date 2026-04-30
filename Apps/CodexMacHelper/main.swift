import Foundation

enum CodexMacHelperError: Error, LocalizedError {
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

let encoder = JSONEncoder()
encoder.outputFormatting = [.sortedKeys]

let allowedCodexPaths = [
    "/opt/homebrew/bin/codex",
    "/usr/local/bin/codex"
]

func emit(_ event: CodexHelperEvent) {
    guard let data = try? encoder.encode(event),
          let text = String(data: data, encoding: .utf8) else {
        return
    }
    FileHandle.standardOutput.write(Data((text + "\n").utf8))
}

func fail(taskID: String, _ error: Error) -> Never {
    emit(CodexHelperEvent(
        kind: .error,
        taskID: taskID,
        message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription,
        exitCode: nil
    ))
    exit(1)
}

func canonicalDirectoryPath(_ path: String) throws -> String {
    let url = URL(fileURLWithPath: path).standardizedFileURL
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
        throw CodexMacHelperError.workspaceMissing(path)
    }
    return url.path
}

func isWorkspace(_ workspace: String, allowedBy roots: [String]) -> Bool {
    roots.contains { root in
        guard let canonicalRoot = try? canonicalDirectoryPath(root) else { return false }
        return workspace == canonicalRoot || workspace.hasPrefix(canonicalRoot + "/")
    }
}

func validate(_ request: CodexHelperExecutionRequest) throws -> String {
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

    guard FileManager.default.isExecutableFile(atPath: request.codexPath) else {
        throw CodexMacHelperError.codexNotExecutable(request.codexPath)
    }

    let workspace = try canonicalDirectoryPath(request.workspaceRoot)
    guard isWorkspace(workspace, allowedBy: request.allowedWorkspaceRoots) else {
        throw CodexMacHelperError.workspaceNotAllowed(workspace)
    }
    return workspace
}

func trimForEvent(_ text: String) -> String {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.count > 4_000 else { return trimmed }
    return "\(trimmed.prefix(4_000))\n... output truncated ..."
}

let input = FileHandle.standardInput.readDataToEndOfFile()
let request: CodexHelperExecutionRequest

do {
    request = try JSONDecoder().decode(CodexHelperExecutionRequest.self, from: input)
} catch {
    fail(taskID: "unknown", error)
}

do {
    let workspace = try validate(request)
    emit(CodexHelperEvent(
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
        emit(CodexHelperEvent(kind: .output, taskID: request.taskID, message: trimForEvent(output), exitCode: nil))
    }

    if !errorOutput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        emit(CodexHelperEvent(kind: .output, taskID: request.taskID, message: trimForEvent(errorOutput), exitCode: nil))
    }

    guard process.terminationStatus == 0 else {
        throw CodexMacHelperError.codexFailed(process.terminationStatus)
    }

    emit(CodexHelperEvent(
        kind: .finished,
        taskID: request.taskID,
        message: "Codex CLI finished successfully.",
        exitCode: process.terminationStatus
    ))
} catch {
    fail(taskID: request.taskID, error)
}
