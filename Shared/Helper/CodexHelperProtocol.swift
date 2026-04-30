import Foundation

enum CodexHelperProtocol {
    static let schemaVersion = 1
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
