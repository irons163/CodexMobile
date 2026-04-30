import Foundation

struct CompanionExecutorConfiguration: Equatable {
    static let defaultCodexPath = "/opt/homebrew/bin/codex"
    static let defaultWorkspaceRoot = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Documents/CodexMobile")
        .path

    var executionMode: CodexExecutionMode = .dryRun
    var codexPath: String = defaultCodexPath
    var workspaceRoot: String = defaultWorkspaceRoot
    var sandboxMode: CodexCLISandboxMode = .readOnly
}

@MainActor
struct DryRunCodexExecutor {
    func run(task: CodexTask, event: (String) async throws -> Void) async throws {
        try await event("Received prompt for workspace '\(task.workspaceAlias)'.")
        try await Task.sleep(for: .seconds(1))
        try await event("Dry-run executor is active. No shell commands or file writes were performed.")
        try await Task.sleep(for: .seconds(1))
        try await event("Next integration point: replace DryRunCodexExecutor with a Codex CLI/session runner that uses this approval gate.")
    }
}

@MainActor
struct CodexCLIExecutor {
    func run(
        task: CodexTask,
        configuration: CompanionExecutorConfiguration,
        event: (String) async throws -> Void
    ) async throws {
        let codexPath = configuration.codexPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let workspaceRoot = configuration.workspaceRoot.trimmingCharacters(in: .whitespacesAndNewlines)

        guard FileManager.default.isExecutableFile(atPath: codexPath) else {
            throw CodexCLIExecutorError.codexNotExecutable(codexPath)
        }

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: workspaceRoot, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw CodexCLIExecutorError.workspaceMissing(workspaceRoot)
        }

        try await event("Launching Codex CLI in '\(workspaceRoot)' with \(configuration.sandboxMode.title) sandbox.")

        let outputPipe = Pipe()
        let errorPipe = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: codexPath)
        process.currentDirectoryURL = URL(fileURLWithPath: workspaceRoot)
        process.arguments = [
            "exec",
            "--sandbox", configuration.sandboxMode.rawValue,
            "-C", workspaceRoot,
            task.prompt
        ]
        process.standardOutput = outputPipe
        process.standardError = errorPipe

        try process.run()
        process.waitUntilExit()

        let output = String(data: outputPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let errorOutput = String(data: errorPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""

        if !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            try await event("Codex output:\n\(trimForTimeline(output))")
        }

        if !errorOutput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            try await event("Codex stderr:\n\(trimForTimeline(errorOutput))")
        }

        guard process.terminationStatus == 0 else {
            throw CodexCLIExecutorError.failedExit(process.terminationStatus)
        }
    }

    private func trimForTimeline(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 3_000 else { return trimmed }
        return "\(trimmed.prefix(3_000))\n... output truncated ..."
    }
}

enum CodexCLIExecutorError: Error, LocalizedError {
    case codexNotExecutable(String)
    case workspaceMissing(String)
    case failedExit(Int32)

    var errorDescription: String? {
        switch self {
        case .codexNotExecutable(let path):
            "Codex CLI is not executable at \(path)."
        case .workspaceMissing(let path):
            "Workspace folder does not exist at \(path)."
        case .failedExit(let status):
            "Codex CLI exited with status \(status)."
        }
    }
}
