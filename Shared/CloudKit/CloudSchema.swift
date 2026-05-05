import CloudKit
import Foundation

enum CloudSchema {
    static let containerIdentifier = "iCloud.com.phil.CodexMobile"
    static let zoneName = "CodexRelayZone"
    static let zoneID = CKRecordZone.ID(zoneName: zoneName, ownerName: CKCurrentUserDefaultName)
    static let subscriptionID = "codex-relay-zone-subscription"

    enum RecordType {
        static let device = "Device"
        static let task = "Task"
        static let taskEvent = "TaskEvent"
        static let approval = "Approval"
        static let deviceIndex = "DeviceIndex"
        static let historyIndex = "HistoryIndex"
        static let historySession = "HistorySession"
        static let historyTranscriptChunk = "HistoryTranscriptChunk"
    }

    enum Field {
        static let name = "name"
        static let role = "role"
        static let lastSeenAt = "lastSeenAt"
        static let capabilities = "capabilities"
        static let targetDeviceID = "targetDeviceID"
        static let workspaceAlias = "workspaceAlias"
        static let prompt = "prompt"
        static let title = "title"
        static let sourceDeviceID = "sourceDeviceID"
        static let codexSessionID = "codexSessionID"
        static let model = "model"
        static let status = "status"
        static let createdAt = "createdAt"
        static let updatedAt = "updatedAt"
        static let taskID = "taskID"
        static let sequence = "sequence"
        static let kind = "kind"
        static let message = "message"
        static let command = "command"
        static let riskLevel = "riskLevel"
        static let executionMode = "executionMode"
        static let codexPath = "codexPath"
        static let workspaceRoot = "workspaceRoot"
        static let sandboxMode = "sandboxMode"
        static let syncedAt = "syncedAt"
        static let sessionID = "sessionID"
        static let chunkIndex = "chunkIndex"
        static let itemCount = "itemCount"
        static let text = "text"
        static let fullTranscriptItemCount = "fullTranscriptItemCount"
        static let fullTranscriptChunkCount = "fullTranscriptChunkCount"
        static let fullTranscriptSyncedAt = "fullTranscriptSyncedAt"
        static let deviceIDs = "deviceIDs"
        static let taskIDs = "taskIDs"
        static let eventIDs = "eventIDs"
        static let approvalIDs = "approvalIDs"
        static let sessionIDs = "sessionIDs"
    }

    enum RecordName {
        static let deviceIndex = "device-index"
        static let historyIndex = "history-index"
    }
}
