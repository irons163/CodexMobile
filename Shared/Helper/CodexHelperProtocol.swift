import Foundation

enum CodexHelperProtocol {
    static let schemaVersion = 1
    static let defaultExecutionTimeoutSeconds: TimeInterval = 30 * 60
    static let staleRunningTaskRecoverySeconds: TimeInterval = 45 * 60
    static let allowedCodexPaths = [
        "/opt/homebrew/bin/codex",
        "/usr/local/bin/codex"
    ]
}

final class CodexTaskCancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var isCancelledStorage = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isCancelledStorage
    }

    func cancel() {
        lock.lock()
        isCancelledStorage = true
        lock.unlock()
    }
}

struct CodexBackgroundAgentConfiguration: Codable, Hashable {
    var schemaVersion: Int
    var deviceID: String
    var deviceName: String
    var executionMode: String
    var codexPath: String
    var workspaceRoot: String
    var sandboxMode: String

    static var fileURL: URL {
        URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Library/Application Support/CodexMobile", isDirectory: true)
            .appendingPathComponent("companion-agent.json")
    }

    static func load() throws -> CodexBackgroundAgentConfiguration {
        let data = try Data(contentsOf: fileURL)
        return try JSONDecoder().decode(CodexBackgroundAgentConfiguration.self, from: data)
    }

    func save() throws {
        let directory = Self.fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(self)
        try data.write(to: Self.fileURL, options: .atomic)
    }
}

struct CodexBackgroundAgentStatus: Codable, Hashable {
    var schemaVersion: Int
    var updatedAt: Date
    var state: String
    var message: String
    var deviceID: String?
    var deviceName: String?
    var nextCloudKitPollAllowedAt: Date?
    var activeTaskID: String?
    var activeTaskPrompt: String?

    static var fileURL: URL {
        URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Library/Application Support/CodexMobile", isDirectory: true)
            .appendingPathComponent("companion-agent-status.json")
    }

    static func load() throws -> CodexBackgroundAgentStatus {
        let data = try Data(contentsOf: fileURL)
        return try JSONDecoder().decode(CodexBackgroundAgentStatus.self, from: data)
    }

    func save() throws {
        let directory = Self.fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(self)
        try data.write(to: Self.fileURL, options: .atomic)
    }
}

struct CodexHelperExecutionRequest: Codable, Hashable, Sendable {
    var schemaVersion: Int
    var taskID: String
    var prompt: String
    var codexPath: String
    var workspaceRoot: String
    var sandboxMode: String
    var allowedWorkspaceRoots: [String]
    var timeoutSeconds: TimeInterval
}

enum CodexHelperValidationError: Error, LocalizedError {
    case invalidSchemaVersion(Int)
    case unsupportedSandbox(String)
    case codexPathNotAllowed(String)
    case codexNotExecutable(String)
    case workspaceMissing(String)
    case workspaceNotAllowed(String)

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
        }
    }
}

extension CodexHelperExecutionRequest {
    func validatedWorkspacePath(fileManager: FileManager = .default) throws -> String {
        guard schemaVersion == CodexHelperProtocol.schemaVersion else {
            throw CodexHelperValidationError.invalidSchemaVersion(schemaVersion)
        }

        guard sandboxMode == "read-only" || sandboxMode == "workspace-write" else {
            throw CodexHelperValidationError.unsupportedSandbox(sandboxMode)
        }

        let requestedCodexPath = codexPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !requestedCodexPath.isEmpty else {
            throw CodexHelperValidationError.codexPathNotAllowed("")
        }

        let canonicalCodexPath = URL(fileURLWithPath: requestedCodexPath)
            .standardizedFileURL
            .path
        guard CodexHelperProtocol.allowedCodexPaths.contains(canonicalCodexPath) else {
            throw CodexHelperValidationError.codexPathNotAllowed(canonicalCodexPath)
        }

        guard fileManager.isExecutableFile(atPath: canonicalCodexPath) else {
            throw CodexHelperValidationError.codexNotExecutable(canonicalCodexPath)
        }

        let workspace = try canonicalDirectoryPath(
            workspaceRoot.trimmingCharacters(in: .whitespacesAndNewlines),
            fileManager: fileManager
        )
        guard isWorkspace(workspace, allowedBy: allowedWorkspaceRoots, fileManager: fileManager) else {
            throw CodexHelperValidationError.workspaceNotAllowed(workspace)
        }
        return workspace
    }

    private func canonicalDirectoryPath(_ path: String, fileManager: FileManager) throws -> String {
        guard !path.isEmpty else {
            throw CodexHelperValidationError.workspaceMissing(path)
        }

        let url = URL(fileURLWithPath: path)
            .standardizedFileURL
            .resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw CodexHelperValidationError.workspaceMissing(path)
        }
        return url.path
    }

    private func isWorkspace(_ workspace: String, allowedBy roots: [String], fileManager: FileManager) -> Bool {
        roots.contains { root in
            guard let canonicalRoot = try? canonicalDirectoryPath(root, fileManager: fileManager) else { return false }
            return workspace == canonicalRoot || workspace.hasPrefix(canonicalRoot + "/")
        }
    }
}

enum CodexHelperEventKind: String, Codable, Sendable {
    case started
    case output
    case error
    case finished
}

struct CodexHelperEvent: Codable, Hashable, Sendable {
    var kind: CodexHelperEventKind
    var taskID: String
    var message: String
    var exitCode: Int32?
}

@objc(CodexMacHelperXPCProtocol)
protocol CodexMacHelperXPCProtocol: NSObjectProtocol {
    func execute(_ requestData: Data, withReply reply: @escaping (Data) -> Void)
    func cancelTask(_ taskID: String, withReply reply: @escaping (Bool) -> Void)
}
