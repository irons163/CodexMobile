import Foundation

enum DeviceRole: String, Codable, CaseIterable, Identifiable {
    case controller
    case macCompanion

    var id: String { rawValue }

    var title: String {
        switch self {
        case .controller: "Controller"
        case .macCompanion: "Mac Companion"
        }
    }
}

enum CodexTaskStatus: String, Codable, CaseIterable, Identifiable {
    case queued
    case running
    case needsApproval
    case done
    case failed
    case cancelled

    var id: String { rawValue }

    var title: String {
        switch self {
        case .queued: "Queued"
        case .running: "Running"
        case .needsApproval: "Needs Approval"
        case .done: "Done"
        case .failed: "Failed"
        case .cancelled: "Cancelled"
        }
    }
}

enum TaskEventKind: String, Codable, CaseIterable, Identifiable {
    case status
    case log
    case error
    case approvalRequest

    var id: String { rawValue }
}

enum CodexApprovalStatus: String, Codable, CaseIterable, Identifiable {
    case pending
    case approved
    case rejected

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pending: "Pending"
        case .approved: "Approved"
        case .rejected: "Rejected"
        }
    }
}

enum CodexExecutionMode: String, Codable, CaseIterable, Identifiable {
    case dryRun
    case codexCLI

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dryRun: "Dry Run"
        case .codexCLI: "Codex CLI"
        }
    }
}

enum CodexCLISandboxMode: String, Codable, CaseIterable, Identifiable {
    case readOnly = "read-only"
    case workspaceWrite = "workspace-write"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .readOnly: "Read Only"
        case .workspaceWrite: "Workspace Write"
        }
    }
}

struct CodexDevice: Identifiable, Hashable, Codable {
    var id: String
    var name: String
    var role: DeviceRole
    var lastSeenAt: Date
    var capabilities: [String]
}

struct CodexTask: Identifiable, Hashable, Codable {
    var id: String
    var targetDeviceID: String
    var workspaceAlias: String
    var prompt: String
    var status: CodexTaskStatus
    var createdAt: Date
    var updatedAt: Date
}

struct CodexHistorySession: Identifiable, Hashable, Codable, Sendable {
    var id: String
    var codexSessionID: String
    var sourceDeviceID: String
    var title: String
    var workspaceRoot: String
    var model: String
    var createdAt: Date
    var updatedAt: Date
    var syncedAt: Date
    var fullTranscriptItemCount: Int
    var fullTranscriptChunkCount: Int
    var fullTranscriptSyncedAt: Date?
}

enum CodexHistoryTranscriptRole: String, Codable, CaseIterable, Identifiable, Sendable {
    case user
    case assistant
    case tool

    var id: String { rawValue }

    var title: String {
        switch self {
        case .user: "User"
        case .assistant: "Codex"
        case .tool: "Tool"
        }
    }
}

struct CodexHistoryTranscriptItem: Identifiable, Hashable, Codable, Sendable {
    var id: String
    var sessionID: String
    var sequence: Int
    var role: CodexHistoryTranscriptRole
    var phase: String?
    var text: String
    var createdAt: Date
}

struct CodexHistoryTranscriptChunk: Identifiable, Hashable, Codable, Sendable {
    var id: String
    var sessionID: String
    var sourceDeviceID: String
    var chunkIndex: Int
    var itemCount: Int
    var text: String
    var createdAt: Date
    var syncedAt: Date

    static func recordID(sessionID: String, chunkIndex: Int) -> String {
        "transcript-\(sessionID)-\(String(format: "%04d", chunkIndex))"
    }
}


extension CodexHistorySession {
    var hasImportedFullTranscript: Bool {
        fullTranscriptItemCount > 0 || fullTranscriptChunkCount > 0 || fullTranscriptSyncedAt != nil
    }
}

struct CodexTaskEvent: Identifiable, Hashable, Codable {
    var id: String
    var taskID: String
    var sequence: Int
    var kind: TaskEventKind
    var message: String
    var createdAt: Date
}

struct CodexApproval: Identifiable, Hashable, Codable {
    var id: String
    var taskID: String
    var command: String
    var riskLevel: String
    var status: CodexApprovalStatus
    var executionMode: CodexExecutionMode
    var codexPath: String
    var workspaceRoot: String
    var sandboxMode: CodexCLISandboxMode
    var createdAt: Date
    var updatedAt: Date
}
