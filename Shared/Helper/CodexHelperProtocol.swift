import Foundation

enum CodexHelperProtocol {
    static let schemaVersion = 1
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

struct CodexHelperExecutionRequest: Codable, Hashable {
    var schemaVersion: Int
    var taskID: String
    var prompt: String
    var codexPath: String
    var workspaceRoot: String
    var sandboxMode: String
    var allowedWorkspaceRoots: [String]
    var timeoutSeconds: TimeInterval
}

enum CodexHelperEventKind: String, Codable {
    case started
    case output
    case error
    case finished
}

struct CodexHelperEvent: Codable, Hashable {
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
