import CloudKit
import Foundation

enum CloudRecordDecodeError: Error, LocalizedError {
    case missingField(String)
    case invalidField(String)

    var errorDescription: String? {
        switch self {
        case .missingField(let field): "Missing CloudKit field: \(field)"
        case .invalidField(let field): "Invalid CloudKit field: \(field)"
        }
    }
}

extension CKRecord {
    func stringValue(_ key: String) throws -> String {
        guard let value = self[key] as? String else {
            throw CloudRecordDecodeError.missingField(key)
        }
        return value
    }

    func optionalStringValue(_ key: String) -> String? {
        self[key] as? String
    }

    func dateValue(_ key: String) throws -> Date {
        guard let value = self[key] as? Date else {
            throw CloudRecordDecodeError.missingField(key)
        }
        return value
    }

    func intValue(_ key: String) throws -> Int {
        if let value = self[key] as? Int {
            return value
        }
        if let value = self[key] as? Int64 {
            return Int(value)
        }
        throw CloudRecordDecodeError.missingField(key)
    }

    func optionalIntValue(_ key: String) -> Int? {
        if let value = self[key] as? Int {
            return value
        }
        if let value = self[key] as? Int64 {
            return Int(value)
        }
        return nil
    }

    func optionalDateValue(_ key: String) -> Date? {
        self[key] as? Date
    }

    func stringListValue(_ key: String) -> [String] {
        self[key] as? [String] ?? []
    }
}

extension CodexDevice {
    init(record: CKRecord) throws {
        let roleRaw = try record.stringValue(CloudSchema.Field.role)
        guard let role = DeviceRole(rawValue: roleRaw) else {
            throw CloudRecordDecodeError.invalidField(CloudSchema.Field.role)
        }

        self.init(
            id: record.recordID.recordName,
            name: try record.stringValue(CloudSchema.Field.name),
            role: role,
            lastSeenAt: try record.dateValue(CloudSchema.Field.lastSeenAt),
            capabilities: record.stringListValue(CloudSchema.Field.capabilities)
        )
    }

    func makeRecord() -> CKRecord {
        let recordID = CKRecord.ID(recordName: id, zoneID: CloudSchema.zoneID)
        let record = CKRecord(recordType: CloudSchema.RecordType.device, recordID: recordID)
        record[CloudSchema.Field.name] = name as CKRecordValue
        record[CloudSchema.Field.role] = role.rawValue as CKRecordValue
        record[CloudSchema.Field.lastSeenAt] = lastSeenAt as CKRecordValue
        record[CloudSchema.Field.capabilities] = capabilities as CKRecordValue
        return record
    }
}

extension CodexTask {
    init(record: CKRecord) throws {
        let statusRaw = try record.stringValue(CloudSchema.Field.status)
        guard let status = CodexTaskStatus(rawValue: statusRaw) else {
            throw CloudRecordDecodeError.invalidField(CloudSchema.Field.status)
        }

        self.init(
            id: record.recordID.recordName,
            targetDeviceID: try record.stringValue(CloudSchema.Field.targetDeviceID),
            workspaceAlias: try record.stringValue(CloudSchema.Field.workspaceAlias),
            prompt: try record.stringValue(CloudSchema.Field.prompt),
            status: status,
            createdAt: try record.dateValue(CloudSchema.Field.createdAt),
            updatedAt: try record.dateValue(CloudSchema.Field.updatedAt)
        )
    }

    func makeRecord() -> CKRecord {
        let recordID = CKRecord.ID(recordName: id, zoneID: CloudSchema.zoneID)
        let record = CKRecord(recordType: CloudSchema.RecordType.task, recordID: recordID)
        record[CloudSchema.Field.targetDeviceID] = targetDeviceID as CKRecordValue
        record[CloudSchema.Field.workspaceAlias] = workspaceAlias as CKRecordValue
        record[CloudSchema.Field.prompt] = prompt as CKRecordValue
        record[CloudSchema.Field.status] = status.rawValue as CKRecordValue
        record[CloudSchema.Field.createdAt] = createdAt as CKRecordValue
        record[CloudSchema.Field.updatedAt] = updatedAt as CKRecordValue
        return record
    }
}

extension CodexHistorySession {
    init(record: CKRecord) throws {
        self.init(
            id: record.recordID.recordName,
            codexSessionID: try record.stringValue(CloudSchema.Field.codexSessionID),
            sourceDeviceID: try record.stringValue(CloudSchema.Field.sourceDeviceID),
            title: try record.stringValue(CloudSchema.Field.title),
            workspaceRoot: record.optionalStringValue(CloudSchema.Field.workspaceRoot) ?? "",
            model: record.optionalStringValue(CloudSchema.Field.model) ?? "unknown",
            createdAt: try record.dateValue(CloudSchema.Field.createdAt),
            updatedAt: try record.dateValue(CloudSchema.Field.updatedAt),
            syncedAt: try record.dateValue(CloudSchema.Field.syncedAt),
            fullTranscriptItemCount: record.optionalIntValue(CloudSchema.Field.fullTranscriptItemCount) ?? 0,
            fullTranscriptChunkCount: record.optionalIntValue(CloudSchema.Field.fullTranscriptChunkCount) ?? 0,
            fullTranscriptSyncedAt: record.optionalDateValue(CloudSchema.Field.fullTranscriptSyncedAt)
        )
    }

    func makeRecord() -> CKRecord {
        let recordID = CKRecord.ID(recordName: id, zoneID: CloudSchema.zoneID)
        let record = CKRecord(recordType: CloudSchema.RecordType.historySession, recordID: recordID)
        write(to: record)
        return record
    }

    func write(to record: CKRecord) {
        record[CloudSchema.Field.codexSessionID] = codexSessionID as CKRecordValue
        record[CloudSchema.Field.sourceDeviceID] = sourceDeviceID as CKRecordValue
        record[CloudSchema.Field.title] = title as CKRecordValue
        record[CloudSchema.Field.workspaceRoot] = workspaceRoot as CKRecordValue
        record[CloudSchema.Field.model] = model as CKRecordValue
        record[CloudSchema.Field.createdAt] = createdAt as CKRecordValue
        record[CloudSchema.Field.updatedAt] = updatedAt as CKRecordValue
        record[CloudSchema.Field.syncedAt] = syncedAt as CKRecordValue
        record[CloudSchema.Field.fullTranscriptItemCount] = fullTranscriptItemCount as CKRecordValue
        record[CloudSchema.Field.fullTranscriptChunkCount] = fullTranscriptChunkCount as CKRecordValue
        record[CloudSchema.Field.fullTranscriptSyncedAt] = fullTranscriptSyncedAt as CKRecordValue?
    }
}

extension CodexHistoryTranscriptChunk {
    init(record: CKRecord) throws {
        self.init(
            id: record.recordID.recordName,
            sessionID: try record.stringValue(CloudSchema.Field.sessionID),
            sourceDeviceID: try record.stringValue(CloudSchema.Field.sourceDeviceID),
            chunkIndex: try record.intValue(CloudSchema.Field.chunkIndex),
            itemCount: try record.intValue(CloudSchema.Field.itemCount),
            text: try record.stringValue(CloudSchema.Field.text),
            createdAt: try record.dateValue(CloudSchema.Field.createdAt),
            syncedAt: try record.dateValue(CloudSchema.Field.syncedAt)
        )
    }

    func makeRecord() -> CKRecord {
        let recordID = CKRecord.ID(recordName: id, zoneID: CloudSchema.zoneID)
        let record = CKRecord(recordType: CloudSchema.RecordType.historyTranscriptChunk, recordID: recordID)
        record[CloudSchema.Field.sessionID] = sessionID as CKRecordValue
        record[CloudSchema.Field.sourceDeviceID] = sourceDeviceID as CKRecordValue
        record[CloudSchema.Field.chunkIndex] = chunkIndex as CKRecordValue
        record[CloudSchema.Field.itemCount] = itemCount as CKRecordValue
        record[CloudSchema.Field.text] = text as CKRecordValue
        record[CloudSchema.Field.createdAt] = createdAt as CKRecordValue
        record[CloudSchema.Field.syncedAt] = syncedAt as CKRecordValue
        return record
    }
}

extension CodexTaskEvent {
    init(record: CKRecord) throws {
        let kindRaw = try record.stringValue(CloudSchema.Field.kind)
        guard let kind = TaskEventKind(rawValue: kindRaw) else {
            throw CloudRecordDecodeError.invalidField(CloudSchema.Field.kind)
        }

        self.init(
            id: record.recordID.recordName,
            taskID: try record.stringValue(CloudSchema.Field.taskID),
            sequence: try record.intValue(CloudSchema.Field.sequence),
            kind: kind,
            message: try record.stringValue(CloudSchema.Field.message),
            createdAt: try record.dateValue(CloudSchema.Field.createdAt)
        )
    }

    func makeRecord() -> CKRecord {
        let recordID = CKRecord.ID(recordName: id, zoneID: CloudSchema.zoneID)
        let record = CKRecord(recordType: CloudSchema.RecordType.taskEvent, recordID: recordID)
        record[CloudSchema.Field.taskID] = taskID as CKRecordValue
        record[CloudSchema.Field.sequence] = sequence as CKRecordValue
        record[CloudSchema.Field.kind] = kind.rawValue as CKRecordValue
        record[CloudSchema.Field.message] = message as CKRecordValue
        record[CloudSchema.Field.createdAt] = createdAt as CKRecordValue
        return record
    }
}

extension CodexApproval {
    init(record: CKRecord) throws {
        let statusRaw = try record.stringValue(CloudSchema.Field.status)
        guard let status = CodexApprovalStatus(rawValue: statusRaw) else {
            throw CloudRecordDecodeError.invalidField(CloudSchema.Field.status)
        }

        let executionModeRaw = record.optionalStringValue(CloudSchema.Field.executionMode) ?? CodexExecutionMode.dryRun.rawValue
        guard let executionMode = CodexExecutionMode(rawValue: executionModeRaw) else {
            throw CloudRecordDecodeError.invalidField(CloudSchema.Field.executionMode)
        }

        let sandboxModeRaw = record.optionalStringValue(CloudSchema.Field.sandboxMode) ?? CodexCLISandboxMode.readOnly.rawValue
        guard let sandboxMode = CodexCLISandboxMode(rawValue: sandboxModeRaw) else {
            throw CloudRecordDecodeError.invalidField(CloudSchema.Field.sandboxMode)
        }

        self.init(
            id: record.recordID.recordName,
            taskID: try record.stringValue(CloudSchema.Field.taskID),
            command: try record.stringValue(CloudSchema.Field.command),
            riskLevel: try record.stringValue(CloudSchema.Field.riskLevel),
            status: status,
            executionMode: executionMode,
            codexPath: record.optionalStringValue(CloudSchema.Field.codexPath) ?? "",
            workspaceRoot: record.optionalStringValue(CloudSchema.Field.workspaceRoot) ?? "",
            sandboxMode: sandboxMode,
            createdAt: try record.dateValue(CloudSchema.Field.createdAt),
            updatedAt: try record.dateValue(CloudSchema.Field.updatedAt)
        )
    }

    func makeRecord() -> CKRecord {
        let recordID = CKRecord.ID(recordName: id, zoneID: CloudSchema.zoneID)
        let record = CKRecord(recordType: CloudSchema.RecordType.approval, recordID: recordID)
        record[CloudSchema.Field.taskID] = taskID as CKRecordValue
        record[CloudSchema.Field.command] = command as CKRecordValue
        record[CloudSchema.Field.riskLevel] = riskLevel as CKRecordValue
        record[CloudSchema.Field.status] = status.rawValue as CKRecordValue
        record[CloudSchema.Field.executionMode] = executionMode.rawValue as CKRecordValue
        record[CloudSchema.Field.codexPath] = codexPath as CKRecordValue
        record[CloudSchema.Field.workspaceRoot] = workspaceRoot as CKRecordValue
        record[CloudSchema.Field.sandboxMode] = sandboxMode.rawValue as CKRecordValue
        record[CloudSchema.Field.createdAt] = createdAt as CKRecordValue
        record[CloudSchema.Field.updatedAt] = updatedAt as CKRecordValue
        return record
    }
}
