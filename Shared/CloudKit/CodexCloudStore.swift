import CloudKit
import Foundation
import Observation

enum CodexCloudBackendMode: String {
    case cloudKit
    case simulatorDemo

    var title: String {
        switch self {
        case .cloudKit: "CloudKit"
        case .simulatorDemo: "Simulator Demo"
        }
    }
}

private extension CodexTaskStatus {
    var isCancellableFromMobile: Bool {
        self == .queued || self == .needsApproval || self == .running
    }
}

fileprivate func cloudKitBackoffWaitDescription(until retryAt: Date, now: Date = Date()) -> String {
    let remainingSeconds = max(0, Int(ceil(retryAt.timeIntervalSince(now))))
    if remainingSeconds >= 3600 {
        let hours = remainingSeconds / 3600
        let minutes = (remainingSeconds % 3600) / 60
        return minutes > 0 ? "\(hours) hr \(minutes) min" : "\(hours) hr"
    }
    if remainingSeconds >= 60 {
        let minutes = remainingSeconds / 60
        let seconds = remainingSeconds % 60
        return seconds > 0 ? "\(minutes) min \(seconds) sec" : "\(minutes) min"
    }
    return "\(remainingSeconds) sec"
}

struct CodexCloudSyncReport: Equatable {
    enum Outcome: Equatable {
        case success
        case failure(String)

        var title: String {
            switch self {
            case .success:
                "Success"
            case .failure:
                "Failed"
            }
        }
    }

    var operation: String
    var completedAt: Date
    var backendMode: CodexCloudBackendMode
    var includeHistory: Bool
    var deviceCount: Int
    var taskCount: Int
    var eventCount: Int
    var approvalCount: Int
    var historyCount: Int
    var transcriptChunkCount: Int
    var outcome: Outcome
}

enum CloudAccountAvailabilityError: Error, LocalizedError {
    case unavailable(CKAccountStatus)

    var errorDescription: String? {
        switch self {
        case .unavailable(let status):
            "CloudKit account is not available: \(status.displayName)"
        }
    }
}

enum CloudKitOperationTimeoutError: Error, LocalizedError, Sendable {
    case timedOut(operation: String, seconds: Int)

    var errorDescription: String? {
        switch self {
        case .timedOut(let operation, let seconds):
            "\(operation) timed out after \(seconds) seconds."
        }
    }
}

enum CloudKitRecordFetchError: Error, LocalizedError, Sendable {
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .failed(let message):
            message
        }
    }
}

enum CloudKitBackoffError: Error, LocalizedError, Sendable {
    case throttled(until: Date)

    var errorDescription: String? {
        switch self {
        case .throttled(let date):
            "CloudKit is throttling requests. Waiting \(cloudKitBackoffWaitDescription(until: date)) before retrying at \(date.formatted(date: .omitted, time: .shortened))."
        }
    }
}

private struct CloudRecordZoneChangesPage: @unchecked Sendable {
    var modificationResultsByID: [CKRecord.ID: Result<CKDatabase.RecordZoneChange.Modification, any Error>]
    var deletions: [CKDatabase.RecordZoneChange.Deletion]
    var changeToken: CKServerChangeToken
    var moreComing: Bool
}

private final class CloudKitTimeoutRace<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var didResume = false

    var operationTask: Task<Void, Never>?
    var timeoutTask: Task<Void, Never>?

    func resumeSuccess(
        _ value: T,
        continuation: CheckedContinuation<T, any Error>
    ) {
        lock.lock()
        guard !didResume else {
            lock.unlock()
            return
        }
        didResume = true
        let operationTask = operationTask
        let timeoutTask = timeoutTask
        lock.unlock()

        operationTask?.cancel()
        timeoutTask?.cancel()
        continuation.resume(returning: value)
    }

    func resumeFailure(
        _ error: any Error,
        continuation: CheckedContinuation<T, any Error>
    ) {
        lock.lock()
        guard !didResume else {
            lock.unlock()
            return
        }
        didResume = true
        let operationTask = operationTask
        let timeoutTask = timeoutTask
        lock.unlock()

        operationTask?.cancel()
        timeoutTask?.cancel()
        continuation.resume(throwing: error)
    }

    func resumeFailure(
        message: String,
        continuation: CheckedContinuation<T, any Error>
    ) {
        lock.lock()
        guard !didResume else {
            lock.unlock()
            return
        }
        didResume = true
        let operationTask = operationTask
        let timeoutTask = timeoutTask
        lock.unlock()

        operationTask?.cancel()
        timeoutTask?.cancel()
        continuation.resume(throwing: CloudKitRecordFetchError.failed(message))
    }
}

enum TaskCancellationError: Error, LocalizedError {
    case taskNotFound(String)
    case notCancellable(CodexTaskStatus)

    var errorDescription: String? {
        switch self {
        case .taskNotFound(let taskID):
            "Task could not be cancelled because it was not found: \(taskID)"
        case .notCancellable(let status):
            "Task cannot be cancelled after it reaches \(status.title)."
        }
    }
}

extension CKAccountStatus {
    var displayName: String {
        switch self {
        case .available: "available"
        case .couldNotDetermine: "could not determine"
        case .noAccount: "no iCloud account"
        case .restricted: "restricted"
        case .temporarilyUnavailable: "temporarily unavailable"
        @unknown default: "unknown"
        }
    }
}

@MainActor
@Observable
final class CodexCloudStore {
    private static let recordFetchTimeoutSeconds = 15
    private static let relayRefreshPageLimit = 25
    private static let relayIndexLimit = 2_000
    private static let historyIndexLimit = 5_000
    private static let historyIndexRepairThreshold = 100
    private static let historySessionsCacheKey = "CodexCloudStore.historySessions.v1"

    private struct RelayIndexSnapshot {
        var deviceIDs: [String] = []
        var taskIDs: [String] = []
        var eventIDs: [String] = []
        var approvalIDs: [String] = []

        static let empty = RelayIndexSnapshot()
    }

    private struct IndexedRelayRecords {
        var devices: [CodexDevice] = []
        var tasks: [CodexTask] = []
        var events: [CodexTaskEvent] = []
        var approvals: [CodexApproval] = []
    }

    private(set) var devices: [CodexDevice] = []
    private(set) var tasks: [CodexTask] = []
    private(set) var events: [CodexTaskEvent] = []
    private(set) var approvals: [CodexApproval] = []
    private(set) var historySessions: [CodexHistorySession] = []
    private(set) var historyTranscriptChunks: [CodexHistoryTranscriptChunk] = []
    private(set) var isSyncing = false
    private(set) var isHistorySyncing = false
    private(set) var lastErrorMessage: String?
    private(set) var backendMode: CodexCloudBackendMode = .cloudKit
    private(set) var statusMessage: String?
    private(set) var lastSyncReport: CodexCloudSyncReport?

    let role: DeviceRole
    let currentDeviceID = DeviceIdentity.id

    @ObservationIgnored private let container: CKContainer
    @ObservationIgnored private let database: CKDatabase
    @ObservationIgnored private var syncDisplayTask: Task<Void, Never>?
    @ObservationIgnored private var syncDisplayGeneration = UUID()
    @ObservationIgnored private var isRefreshInFlight = false
    @ObservationIgnored private var nextSyncAllowedAt: Date?
    @ObservationIgnored private var decodedTranscriptItemsBySessionID: [CodexHistorySession.ID: [CodexHistoryTranscriptItem]] = [:]
    @ObservationIgnored private var shouldBackfillHistoryIndexAfterFetch = false

    init(role: DeviceRole) {
        self.role = role
        self.container = CKContainer(identifier: CloudSchema.containerIdentifier)
        self.database = container.privateCloudDatabase
        self.historySessions = Self.loadCachedHistorySessions()
    }

    var currentDevice: CodexDevice {
        CodexDevice(
            id: currentDeviceID,
            name: DeviceIdentity.displayName,
            role: role,
            lastSeenAt: Date(),
            capabilities: DeviceIdentity.capabilities(for: role)
        )
    }

    func bootstrap() async {
        do {
            statusMessage = "Checking iCloud account..."
            let accountStatus = try await cloudKitAccountStatus(timeoutSeconds: 10)
            guard accountStatus == .available else {
                if activateSimulatorDemoIfNeeded(reason: "CloudKit is unavailable in this simulator because the simulator is not signed into iCloud (\(accountStatus.displayName)).") {
                    return
                }
                throw CloudAccountAvailabilityError.unavailable(accountStatus)
            }

            statusMessage = "Preparing CloudKit..."
            try await prepareCloudKit()
            statusMessage = "Registering this device..."
            try await upsertCurrentDevice()
            statusMessage = "Refreshing relay records..."
            try await refreshAll(includeHistory: false)
        } catch {
            if activateSimulatorDemoIfNeeded(reason: "CloudKit failed during simulator bootstrap: \(error.localizedDescription)") {
                return
            }
            lastErrorMessage = error.localizedDescription
            recordSyncFailure(operation: "Bootstrap", includeHistory: false, error: error)
        }
    }

    func refreshAll(includeHistory: Bool = true) async throws {
        guard backendMode == .cloudKit else {
            refreshSimulatorDemoDevices()
            return
        }
        try enforceCloudKitBackoff()
        guard !isRefreshInFlight else { return }
        isRefreshInFlight = true
        defer { isRefreshInFlight = false }

        if includeHistory {
            isHistorySyncing = true
        }
        defer {
            if includeHistory {
                isHistorySyncing = false
            }
        }
        beginSyncDisplay(timeout: includeHistory ? .seconds(15) : .seconds(8))
        defer { endSyncDisplay() }

        let records = try await fetchRelayRecords()

        devices = records.devices.sorted { $0.lastSeenAt > $1.lastSeenAt }
        tasks = records.tasks.sorted { $0.updatedAt > $1.updatedAt }
        events = records.events.sorted { ($0.taskID, $0.sequence) < ($1.taskID, $1.sequence) }
        approvals = records.approvals.sorted { $0.updatedAt > $1.updatedAt }
        if includeHistory {
            historySessions = try await fetchHistorySessions().sorted { $0.updatedAt > $1.updatedAt }
            cacheHistorySessions()
            if shouldBackfillHistoryIndexAfterFetch {
                shouldBackfillHistoryIndexAfterFetch = false
                try? await updateHistoryIndex()
            }
        }
        lastErrorMessage = nil
        nextSyncAllowedAt = nil
        statusMessage = nil
        recordSyncSuccess(operation: "Refresh", includeHistory: includeHistory)
    }

    private func beginSyncDisplay(timeout: Duration) {
        syncDisplayTask?.cancel()
        let generation = UUID()
        syncDisplayGeneration = generation
        isSyncing = true
        syncDisplayTask = Task { @MainActor [generation] in
            try? await Task.sleep(for: timeout)
            guard syncDisplayGeneration == generation else { return }
            isSyncing = false
        }
    }

    private func endSyncDisplay() {
        syncDisplayTask?.cancel()
        syncDisplayTask = nil
        isSyncing = false
    }

    func syncNow(includeHistory: Bool = true) async {
        do {
            try await refreshAll(includeHistory: includeHistory)
        } catch {
            if activateSimulatorDemoIfNeeded(reason: "CloudKit sync failed in the simulator: \(error.localizedDescription)") {
                return
            }
            handleCloudKitSyncError(error, operation: "Refresh", includeHistory: includeHistory)
        }
    }

    func retryCloudKit() async {
        isSyncing = true
        defer { isSyncing = false }

        backendMode = .cloudKit
        nextSyncAllowedAt = nil
        lastErrorMessage = nil
        statusMessage = "Retrying CloudKit..."
        devices = []
        tasks = []
        events = []
        approvals = []
        historySessions = Self.loadCachedHistorySessions()
        historyTranscriptChunks = []
        lastSyncReport = nil

        await bootstrap()
    }

    private func enforceCloudKitBackoff() throws {
        guard let nextSyncAllowedAt, Date() < nextSyncAllowedAt else { return }
        let message = cloudKitBackoffMessage(until: nextSyncAllowedAt)
        statusMessage = message
        lastErrorMessage = message
        throw CloudKitBackoffError.throttled(until: nextSyncAllowedAt)
    }

    private func handleCloudKitSyncError(
        _ error: any Error,
        operation: String,
        includeHistory: Bool
    ) {
        if let retryAt = recordCloudKitBackoffIfNeeded(for: error) {
            lastErrorMessage = cloudKitBackoffMessage(until: retryAt)
        } else {
            lastErrorMessage = error.localizedDescription
        }
        recordSyncFailure(operation: operation, includeHistory: includeHistory, error: error)
    }

    @discardableResult
    private func recordCloudKitBackoffIfNeeded(for error: any Error) -> Date? {
        if case CloudKitBackoffError.throttled(let retryAt) = error {
            statusMessage = cloudKitBackoffMessage(until: retryAt)
            return retryAt
        }
        guard let retryAfterSeconds = cloudKitRetryAfterSeconds(for: error) else { return nil }
        let retryAt = Date().addingTimeInterval(retryAfterSeconds)
        nextSyncAllowedAt = retryAt
        statusMessage = cloudKitBackoffMessage(until: retryAt)
        return retryAt
    }

    private func cloudKitBackoffMessage(until retryAt: Date) -> String {
        "CloudKit is throttling requests. Waiting \(cloudKitBackoffWaitDescription(until: retryAt)) before retrying at \(retryAt.formatted(date: .omitted, time: .shortened))."
    }

    private func cloudKitRetryAfterSeconds(for error: any Error) -> TimeInterval? {
        guard let cloudError = error as? CKError else { return nil }

        switch cloudError.code {
        case .requestRateLimited, .serviceUnavailable, .zoneBusy:
            let retryAfter = cloudError.retryAfterSeconds
                ?? (cloudError.userInfo[CKErrorRetryAfterKey] as? NSNumber)?.doubleValue
            return max(30, retryAfter ?? 30)
        default:
            return nil
        }
    }

    func heartbeat() async {
        guard backendMode == .cloudKit else {
            refreshSimulatorDemoDevices()
            return
        }

        do {
            try enforceCloudKitBackoff()
            try await upsertCurrentDevice()
        } catch {
            if activateSimulatorDemoIfNeeded(reason: "CloudKit heartbeat failed in the simulator: \(error.localizedDescription)") {
                return
            }
            handleCloudKitSyncError(error, operation: "Heartbeat", includeHistory: false)
        }
    }

    @discardableResult
    func createTask(prompt: String, targetDeviceID: String, workspaceAlias: String) async throws -> CodexTask {
        if backendMode == .simulatorDemo {
            return createSimulatorDemoTask(prompt: prompt, targetDeviceID: targetDeviceID, workspaceAlias: workspaceAlias)
        }

        let now = Date()
        let task = CodexTask(
            id: UUID().uuidString,
            targetDeviceID: targetDeviceID,
            workspaceAlias: workspaceAlias.isEmpty ? "default" : workspaceAlias,
            prompt: prompt,
            status: .queued,
            createdAt: now,
            updatedAt: now
        )

        do {
            _ = try await database.save(task.makeRecord())
            upsertLocalTask(task)
            try await updateRelayIndex(taskIDs: [task.id])
            try await appendEvent(taskID: task.id, kind: .status, message: "Task queued for Mac companion.")
            try await refreshAll(includeHistory: false)
        } catch {
            if activateSimulatorDemoIfNeeded(reason: "CloudKit task creation failed in the simulator: \(error.localizedDescription)") {
                return createSimulatorDemoTask(prompt: prompt, targetDeviceID: targetDeviceID, workspaceAlias: workspaceAlias)
            }
            _ = recordCloudKitBackoffIfNeeded(for: error)
            throw error
        }
        return task
    }

    func upsertHistorySessions(
        _ sessions: [CodexHistorySession],
        batchSize: Int = 100,
        progress: ((Int, Int) -> Void)? = nil
    ) async throws {
        guard !sessions.isEmpty else {
            progress?(0, 0)
            return
        }

        if backendMode == .simulatorDemo {
            let sessionsWithSummaries = preservingHistoryTranscriptSummaries(in: sessions, existingSessions: historySessions)
            mergeHistorySessions(sessionsWithSummaries)
            progress?(sessionsWithSummaries.count, sessionsWithSummaries.count)
            return
        }

        let existingHistorySessionsForSummaries: [CodexHistorySession]
        if historySessions.isEmpty {
            existingHistorySessionsForSummaries = (try? await fetchHistorySessions()) ?? []
        } else {
            existingHistorySessionsForSummaries = historySessions
        }
        let sessionsWithSummaries = preservingHistoryTranscriptSummaries(
            in: sessions,
            existingSessions: existingHistorySessionsForSummaries
        )

        let safeBatchSize = max(1, batchSize)
        var savedCount = 0
        for startIndex in stride(from: sessionsWithSummaries.startIndex, to: sessionsWithSummaries.endIndex, by: safeBatchSize) {
            let endIndex = min(startIndex + safeBatchSize, sessionsWithSummaries.endIndex)
            let batch = Array(sessionsWithSummaries[startIndex..<endIndex])
            let records = batch.map { $0.makeRecord() }
            let result = try await database.modifyRecords(
                saving: records,
                deleting: [],
                savePolicy: .changedKeys,
                atomically: false
            )

            for saveResult in result.saveResults.values {
                _ = try saveResult.get()
            }

            savedCount += batch.count
            progress?(savedCount, sessionsWithSummaries.count)
        }

        mergeHistorySessions(sessionsWithSummaries)
        try await updateHistoryIndex()
        lastErrorMessage = nil
        recordSyncSuccess(operation: "History upload", includeHistory: true)
    }


    func transcriptItems(for sessionID: String) -> [CodexHistoryTranscriptItem] {
        if let decodedItems = decodedTranscriptItemsBySessionID[sessionID] {
            return decodedItems
        }

        let chunks = historyTranscriptChunks
            .filter { $0.sessionID == sessionID }
            .sorted { $0.chunkIndex < $1.chunkIndex }
        let decodedItems = Self.decodeTranscriptItems(from: chunks)
        decodedTranscriptItemsBySessionID[sessionID] = decodedItems
        return decodedItems
    }

    @discardableResult
    func syncHistoryTranscript(for sessionID: String) async -> Bool {
        await syncHistoryTranscript(sessionID: sessionID, expectedChunkCount: nil)
    }

    @discardableResult
    func syncHistoryTranscript(for session: CodexHistorySession) async -> Bool {
        await syncHistoryTranscript(sessionID: session.id, expectedChunkCount: session.fullTranscriptChunkCount)
    }

    @discardableResult
    private func syncHistoryTranscript(sessionID: String, expectedChunkCount: Int?) async -> Bool {
        guard backendMode == .cloudKit else { return true }

        do {
            let chunks: [CodexHistoryTranscriptChunk]
            if let expectedChunkCount, expectedChunkCount > 0 {
                chunks = try await fetchHistoryTranscriptChunks(
                    sessionID: sessionID,
                    expectedChunkCount: expectedChunkCount
                )
            } else if expectedChunkCount == 0 {
                chunks = []
            } else {
                chunks = try await fetchHistoryTranscriptChunks(for: sessionID)
            }

            let decodedItems = await Task.detached(priority: .userInitiated) {
                Self.decodeTranscriptItems(from: chunks)
            }.value
            mergeHistoryTranscriptChunks(chunks, replacing: sessionID, decodedItems: decodedItems)
            lastErrorMessage = nil
            recordSyncSuccess(operation: "Transcript download", includeHistory: true)
            return true
        } catch {
            lastErrorMessage = error.localizedDescription
            recordSyncFailure(operation: "Transcript download", includeHistory: true, error: error)
            return false
        }
    }

    func replaceHistoryTranscriptChunks(
        sessionID: String,
        chunks: [CodexHistoryTranscriptChunk],
        batchSize: Int = 50
    ) async throws {
        if backendMode == .simulatorDemo {
            let decodedItems = Self.decodeTranscriptItems(from: chunks)
            mergeHistoryTranscriptChunks(chunks, replacing: sessionID, decodedItems: decodedItems)
            try await updateHistoryTranscriptSummary(
                sessionID: sessionID,
                itemCount: chunks.reduce(0) { $0 + $1.itemCount },
                chunkCount: chunks.count,
                syncedAt: chunks.map(\.syncedAt).max() ?? Date()
            )
            lastErrorMessage = nil
            recordSyncSuccess(operation: "Transcript upload", includeHistory: true)
            return
        }

        let existingChunks = try await fetchHistoryTranscriptChunks(for: sessionID)
        let freshIDs = Set(chunks.map { $0.id })
        let staleIDs = existingChunks
            .filter { !freshIDs.contains($0.id) }
            .map { CKRecord.ID(recordName: $0.id, zoneID: CloudSchema.zoneID) }
        let safeBatchSize = max(1, batchSize)

        for startIndex in stride(from: chunks.startIndex, to: chunks.endIndex, by: safeBatchSize) {
            let endIndex = min(startIndex + safeBatchSize, chunks.endIndex)
            let batch = Array(chunks[startIndex..<endIndex])
            let result = try await database.modifyRecords(
                saving: batch.map { $0.makeRecord() },
                deleting: [],
                savePolicy: .changedKeys,
                atomically: false
            )

            for saveResult in result.saveResults.values {
                _ = try saveResult.get()
            }
        }

        for startIndex in stride(from: staleIDs.startIndex, to: staleIDs.endIndex, by: safeBatchSize) {
            let endIndex = min(startIndex + safeBatchSize, staleIDs.endIndex)
            let result = try await database.modifyRecords(
                saving: [],
                deleting: Array(staleIDs[startIndex..<endIndex]),
                savePolicy: .changedKeys,
                atomically: false
            )

            for deleteResult in result.deleteResults.values {
                try deleteResult.get()
            }
        }

        let decodedItems = await Task.detached(priority: .userInitiated) {
            Self.decodeTranscriptItems(from: chunks)
        }.value
        mergeHistoryTranscriptChunks(chunks, replacing: sessionID, decodedItems: decodedItems)
        try await updateHistoryTranscriptSummary(
            sessionID: sessionID,
            itemCount: chunks.reduce(0) { $0 + $1.itemCount },
            chunkCount: chunks.count,
            syncedAt: chunks.map(\.syncedAt).max() ?? Date()
        )
        lastErrorMessage = nil
        recordSyncSuccess(operation: "Transcript upload", includeHistory: true)
    }

    func updateTaskStatus(taskID: String, status: CodexTaskStatus) async throws {
        _ = try await updateTaskStatusInternal(taskID: taskID, status: status, onlyIfCurrent: nil)
    }

    @discardableResult
    func updateTaskStatus(
        taskID: String,
        status: CodexTaskStatus,
        onlyIfCurrent currentStatuses: Set<CodexTaskStatus>
    ) async throws -> Bool {
        try await updateTaskStatusInternal(taskID: taskID, status: status, onlyIfCurrent: currentStatuses)
    }

    @discardableResult
    private func updateTaskStatusInternal(
        taskID: String,
        status: CodexTaskStatus,
        onlyIfCurrent currentStatuses: Set<CodexTaskStatus>?
    ) async throws -> Bool {
        if backendMode == .simulatorDemo {
            if let currentStatuses {
                guard let currentStatus = taskStatus(taskID: taskID),
                      currentStatuses.contains(currentStatus) else {
                    return false
                }
            }

            updateSimulatorDemoTaskStatus(taskID: taskID, status: status)
            return true
        }

        let recordID = CKRecord.ID(recordName: taskID, zoneID: CloudSchema.zoneID)
        let record = try await database.record(for: recordID)
        let updatedAt = Date()
        guard let savedRecord = try await saveTaskStatus(
            record,
            status: status,
            updatedAt: updatedAt,
            onlyIfCurrent: currentStatuses
        ) else {
            try await refreshAll(includeHistory: false)
            return false
        }

        if let updatedTask = try? CodexTask(record: savedRecord) {
            upsertLocalTask(updatedTask)
        }
        try await updateRelayIndex(taskIDs: [taskID])
        do {
            try await appendEvent(taskID: taskID, kind: .status, message: "Status changed to \(status.title).")
        } catch {
            lastErrorMessage = "Task status changed to \(status.title), but the status event could not be synced: \(error.localizedDescription)"
        }
        try await refreshAll(includeHistory: false)
        return true
    }

    @discardableResult
    func appendEvent(taskID: String, kind: TaskEventKind, message: String) async throws -> CodexTaskEvent {
        if backendMode == .simulatorDemo {
            return appendSimulatorDemoEvent(taskID: taskID, kind: kind, message: message)
        }

        let nextSequence = ((events.filter { $0.taskID == taskID }.map(\.sequence).max()) ?? 0) + 1
        let event = CodexTaskEvent(
            id: UUID().uuidString,
            taskID: taskID,
            sequence: nextSequence,
            kind: kind,
            message: message,
            createdAt: Date()
        )

        _ = try await database.save(event.makeRecord())
        events.append(event)
        events.sort { ($0.taskID, $0.sequence) < ($1.taskID, $1.sequence) }
        try await updateRelayIndex(eventIDs: [event.id])
        return event
    }

    func events(for taskID: String) -> [CodexTaskEvent] {
        events.filter { $0.taskID == taskID }.sorted { $0.sequence < $1.sequence }
    }

    func approval(for taskID: String) -> CodexApproval? {
        approvals
            .filter { $0.taskID == taskID }
            .sorted { $0.updatedAt > $1.updatedAt }
            .first
    }

    func applyLocalNetworkCompanions(_ companions: [CodexLocalCompanion]) {
        for companion in companions {
            upsertLocalDevice(companion.device)
        }
    }

    func applyLocalNetworkSnapshot(_ snapshot: CodexLocalTaskSnapshot) {
        upsertLocalDevice(snapshot.companionDevice)
        upsertLocalTask(snapshot.task)
        if let approval = snapshot.approval {
            upsertLocalApproval(approval)
        }
        mergeLocalEvents(snapshot.events)
        lastErrorMessage = nil
        recordSyncSuccess(operation: "Local relay", includeHistory: false)
    }

    func applyLocalHistoryResponse(_ response: CodexLocalHistoryResponse) {
        upsertLocalDevice(response.companionDevice)
        mergeHistorySessions(response.sessions)
        lastErrorMessage = nil
        recordSyncSuccess(operation: "Local history", includeHistory: true)
    }

    func applyLocalTranscriptResponse(_ response: CodexLocalTranscriptResponse) {
        upsertLocalDevice(response.companionDevice)
        mergeHistorySessions([response.session])
        let decodedItems = Self.decodeTranscriptItems(from: response.chunks)
        mergeHistoryTranscriptChunks(response.chunks, replacing: response.session.id, decodedItems: decodedItems)
        lastErrorMessage = nil
        recordSyncSuccess(operation: "Local transcript", includeHistory: true)
    }

    func recordLocalNetworkError(_ message: String) {
        lastErrorMessage = message
    }

    func mirrorLocalNetworkSnapshotToCloud(_ snapshot: CodexLocalTaskSnapshot) async {
        guard backendMode == .cloudKit else { return }

        do {
            try await saveMirroredDevice(snapshot.companionDevice)
            try await saveMirroredTask(snapshot.task)
            if let approval = snapshot.approval {
                try await saveMirroredApproval(approval)
            }
            for event in snapshot.events {
                try await saveMirroredEvent(event)
            }
            try await updateRelayIndex(
                deviceIDs: [snapshot.companionDevice.id],
                taskIDs: [snapshot.task.id],
                eventIDs: snapshot.events.map(\.id),
                approvalIDs: snapshot.approval.map { [$0.id] } ?? []
            )
            lastErrorMessage = nil
            recordSyncSuccess(operation: "Local relay mirror", includeHistory: false)
        } catch {
            handleCloudKitSyncError(error, operation: "Local relay mirror", includeHistory: false)
        }
    }

    func actionableTasksForCurrentDevice() -> [CodexTask] {
        tasks
            .filter { task in
                task.targetDeviceID == currentDeviceID && (task.status == .queued || task.status == .needsApproval)
            }
            .sorted { $0.createdAt < $1.createdAt }
    }

    func staleRunningTasksForCurrentDevice(olderThan cutoff: Date) -> [CodexTask] {
        tasks
            .filter { task in
                task.targetDeviceID == currentDeviceID && task.status == .running && task.updatedAt < cutoff
            }
            .sorted { $0.updatedAt < $1.updatedAt }
    }

    func recoverableStaleRunningTasks(olderThan cutoff: Date) -> [CodexTask] {
        let devicesByID = Dictionary(uniqueKeysWithValues: devices.map { ($0.id, $0) })
        return tasks
            .filter { task in
                guard task.status == .running && task.updatedAt < cutoff else { return false }
                if task.targetDeviceID == currentDeviceID { return true }

                guard let targetDevice = devicesByID[task.targetDeviceID] else {
                    return true
                }

                return targetDevice.role == .macCompanion && targetDevice.lastSeenAt < cutoff
            }
            .sorted { $0.updatedAt < $1.updatedAt }
    }

    func queuedTasksForCurrentDevice() -> [CodexTask] {
        tasks
            .filter { $0.targetDeviceID == currentDeviceID && $0.status == .queued }
            .sorted { $0.createdAt < $1.createdAt }
    }

    func latestTaskStatus(taskID: String) async throws -> CodexTaskStatus? {
        if backendMode == .simulatorDemo {
            return taskStatus(taskID: taskID)
        }

        let recordID = CKRecord.ID(recordName: taskID, zoneID: CloudSchema.zoneID)
        do {
            let record = try await database.record(for: recordID)
            let task = try CodexTask(record: record)
            upsertLocalTask(task)
            return task.status
        } catch {
            if let cloudError = error as? CKError, cloudError.code == .unknownItem {
                return nil
            }
            throw error
        }
    }

    @discardableResult
    func createApprovalRequest(
        taskID: String,
        command: String,
        riskLevel: String,
        executionMode: CodexExecutionMode,
        codexPath: String,
        workspaceRoot: String,
        sandboxMode: CodexCLISandboxMode
    ) async throws -> CodexApproval {
        if backendMode == .simulatorDemo {
            return createSimulatorDemoApprovalRequest(
                taskID: taskID,
                command: command,
                riskLevel: riskLevel,
                executionMode: executionMode,
                codexPath: codexPath,
                workspaceRoot: workspaceRoot,
                sandboxMode: sandboxMode
            )
        }

        let approvalID = approvalRecordID(for: taskID)
        let recordID = CKRecord.ID(recordName: approvalID, zoneID: CloudSchema.zoneID)
        let approval: CodexApproval

        do {
            let existingRecord = try await database.record(for: recordID)
            approval = try CodexApproval(record: existingRecord)
        } catch {
            if let cloudError = error as? CKError, cloudError.code == .unknownItem {
                let now = Date()
                let newApproval = CodexApproval(
                    id: approvalID,
                    taskID: taskID,
                    command: command,
                    riskLevel: riskLevel,
                    status: .pending,
                    executionMode: executionMode,
                    codexPath: codexPath,
                    workspaceRoot: workspaceRoot,
                    sandboxMode: sandboxMode,
                    createdAt: now,
                    updatedAt: now
                )
                _ = try await database.save(newApproval.makeRecord())
                approval = newApproval
            } else {
                throw error
            }
        }

        upsertLocalApproval(approval)
        try await updateRelayIndex(approvalIDs: [approval.id])

        if approval.status == .pending,
           let task = tasks.first(where: { $0.id == taskID }),
           task.status == .queued {
            _ = try await updateTaskStatus(taskID: taskID, status: .needsApproval, onlyIfCurrent: [.queued])
        }

        if approval.status == .pending,
           !events.contains(where: { $0.taskID == taskID && $0.kind == .approvalRequest }) {
            try await appendEvent(
                taskID: taskID,
                kind: .approvalRequest,
                message: "Mac companion requested approval before executor access: \(command)"
            )
        }

        return approval
    }

    @discardableResult
    func updateApprovalStatus(approvalID: String, status: CodexApprovalStatus) async throws -> Bool {
        if backendMode == .simulatorDemo {
            return updateSimulatorDemoApprovalStatus(approvalID: approvalID, status: status)
        }

        let recordID = CKRecord.ID(recordName: approvalID, zoneID: CloudSchema.zoneID)
        let record = try await database.record(for: recordID)
        let taskID = try record.stringValue(CloudSchema.Field.taskID)
        let updatedAt = Date()
        guard let savedRecord = try await saveApprovalStatus(
            record,
            status: status,
            updatedAt: updatedAt,
            onlyIfCurrent: [.pending]
        ) else {
            try await refreshAll(includeHistory: false)
            return false
        }

        if let approval = try? CodexApproval(record: savedRecord) {
            upsertLocalApproval(approval)
        }
        try await updateRelayIndex(approvalIDs: [approvalID])

        try await appendEvent(
            taskID: taskID,
            kind: .status,
            message: "Approval \(status.title.lowercased()) on mobile controller."
        )
        try await refreshAll(includeHistory: false)
        return true
    }

    func respondToApproval(approvalID: String, status: CodexApprovalStatus) async {
        do {
            try await updateApprovalStatus(approvalID: approvalID, status: status)
        } catch {
            _ = recordCloudKitBackoffIfNeeded(for: error)
            lastErrorMessage = error.localizedDescription
        }
    }

    func cancelTask(taskID: String) async {
        do {
            if backendMode == .simulatorDemo {
                try cancelSimulatorDemoTask(taskID: taskID)
                return
            }

            try await updateTaskStatusIfCancellable(taskID: taskID, status: .cancelled)

            if let pendingApproval = approval(for: taskID), pendingApproval.status == .pending {
                _ = try? await updateApprovalStatus(approvalID: pendingApproval.id, status: .rejected)
            }
        } catch {
            _ = recordCloudKitBackoffIfNeeded(for: error)
            lastErrorMessage = error.localizedDescription
        }
    }

    private func upsertLocalApproval(_ approval: CodexApproval) {
        if let index = approvals.firstIndex(where: { $0.id == approval.id }) {
            approvals[index] = approval
        } else {
            approvals.append(approval)
        }
        approvals.sort { $0.updatedAt > $1.updatedAt }
    }

    private func upsertLocalTask(_ task: CodexTask) {
        if let index = tasks.firstIndex(where: { $0.id == task.id }) {
            tasks[index] = task
        } else {
            tasks.append(task)
        }
        tasks.sort { $0.updatedAt > $1.updatedAt }
    }

    private func upsertLocalDevice(_ device: CodexDevice) {
        if let index = devices.firstIndex(where: { $0.id == device.id }) {
            if device.lastSeenAt >= devices[index].lastSeenAt {
                devices[index] = device
            }
        } else {
            devices.append(device)
        }
        devices.sort { $0.lastSeenAt > $1.lastSeenAt }
    }

    private func mergeLocalEvents(_ newEvents: [CodexTaskEvent]) {
        var eventsByID = Dictionary(uniqueKeysWithValues: events.map { ($0.id, $0) })
        for event in newEvents {
            eventsByID[event.id] = event
        }
        events = eventsByID.values.sorted { first, second in
            if first.taskID == second.taskID {
                if first.sequence == second.sequence {
                    return first.createdAt < second.createdAt
                }
                return first.sequence < second.sequence
            }
            return first.taskID < second.taskID
        }
    }

    private func mergeHistorySessions(_ sessions: [CodexHistorySession]) {
        var sessionsByID = Dictionary(uniqueKeysWithValues: historySessions.map { ($0.id, $0) })
        for session in sessions {
            sessionsByID[session.id] = session
        }
        historySessions = sessionsByID.values.sorted { $0.updatedAt > $1.updatedAt }
        cacheHistorySessions()
    }

    private func cacheHistorySessions() {
        guard let data = try? JSONEncoder().encode(historySessions) else { return }
        UserDefaults.standard.set(data, forKey: Self.historySessionsCacheKey)
    }

    private static func loadCachedHistorySessions() -> [CodexHistorySession] {
        guard let data = UserDefaults.standard.data(forKey: historySessionsCacheKey),
              let sessions = try? JSONDecoder().decode([CodexHistorySession].self, from: data) else {
            return []
        }
        return sessions.sorted { $0.updatedAt > $1.updatedAt }
    }


    nonisolated private static func decodeTranscriptItems(from chunks: [CodexHistoryTranscriptChunk]) -> [CodexHistoryTranscriptItem] {
        let decoder = JSONDecoder()
        return chunks
            .sorted { $0.chunkIndex < $1.chunkIndex }
            .flatMap { chunk -> [CodexHistoryTranscriptItem] in
                guard let data = chunk.text.data(using: .utf8),
                      let items = try? decoder.decode([CodexHistoryTranscriptItem].self, from: data) else {
                    return []
                }
                return items
            }
            .sorted { $0.sequence < $1.sequence }
    }

    private func mergeHistoryTranscriptChunks(
        _ chunks: [CodexHistoryTranscriptChunk],
        replacing sessionID: String? = nil,
        decodedItems: [CodexHistoryTranscriptItem]? = nil
    ) {
        let retainedChunks = historyTranscriptChunks.filter { chunk in
            guard let sessionID else { return true }
            return chunk.sessionID != sessionID
        }
        var chunksByID = Dictionary(uniqueKeysWithValues: retainedChunks.map { ($0.id, $0) })
        for chunk in chunks {
            chunksByID[chunk.id] = chunk
        }
        historyTranscriptChunks = chunksByID.values.sorted { first, second in
            if first.sessionID == second.sessionID {
                return first.chunkIndex < second.chunkIndex
            }
            return first.syncedAt > second.syncedAt
        }

        if let sessionID {
            decodedTranscriptItemsBySessionID[sessionID] = decodedItems ?? Self.decodeTranscriptItems(from: chunks)
        } else {
            decodedTranscriptItemsBySessionID.removeAll()
        }
    }


    private func preservingHistoryTranscriptSummaries(
        in sessions: [CodexHistorySession],
        existingSessions: [CodexHistorySession]
    ) -> [CodexHistorySession] {
        let existingByID = Dictionary(uniqueKeysWithValues: existingSessions.map { ($0.id, $0) })
        return sessions.map { session in
            guard session.fullTranscriptItemCount == 0,
                  session.fullTranscriptChunkCount == 0,
                  session.fullTranscriptSyncedAt == nil,
                  let existing = existingByID[session.id],
                  existing.hasImportedFullTranscript else {
                return session
            }

            var preservedSession = session
            preservedSession.fullTranscriptItemCount = existing.fullTranscriptItemCount
            preservedSession.fullTranscriptChunkCount = existing.fullTranscriptChunkCount
            preservedSession.fullTranscriptSyncedAt = existing.fullTranscriptSyncedAt
            return preservedSession
        }
    }

    private func updateHistoryTranscriptSummary(
        sessionID: String,
        itemCount: Int,
        chunkCount: Int,
        syncedAt: Date
    ) async throws {
        guard let index = historySessions.firstIndex(where: { $0.id == sessionID }) else { return }
        historySessions[index].fullTranscriptItemCount = itemCount
        historySessions[index].fullTranscriptChunkCount = chunkCount
        historySessions[index].fullTranscriptSyncedAt = syncedAt
        let updatedSession = historySessions[index]
        historySessions.sort { $0.updatedAt > $1.updatedAt }
        cacheHistorySessions()

        guard backendMode == .cloudKit else { return }

        let recordID = CKRecord.ID(recordName: sessionID, zoneID: CloudSchema.zoneID)
        let record = try await database.record(for: recordID)
        let applySummary: (CKRecord) -> Void = { record in
            updatedSession.write(to: record)
        }
        applySummary(record)
        _ = try await saveRecordHandlingServerChange(record, applying: applySummary)
    }

    private func approvalRecordID(for taskID: String) -> String {
        "approval-\(taskID)"
    }

    private func updateHistoryIndex() async throws {
        guard backendMode == .cloudKit else { return }

        let currentSessionIDs = historySessions
            .sorted { $0.updatedAt > $1.updatedAt }
            .prefix(Self.historyIndexLimit)
            .map(\.id)

        let recordID = CKRecord.ID(recordName: CloudSchema.RecordName.historyIndex, zoneID: CloudSchema.zoneID)
        let record: CKRecord
        do {
            record = try await database.record(for: recordID)
        } catch {
            if let cloudError = error as? CKError, cloudError.code == .unknownItem {
                record = CKRecord(recordType: CloudSchema.RecordType.historyIndex, recordID: recordID)
            } else {
                throw error
            }
        }

        let now = Date()
        let applyIndex: (CKRecord) -> Void = { record in
            let existingSessionIDs = record[CloudSchema.Field.sessionIDs] as? [String] ?? []
            let sessionIDs = Self.mergingHistoryIndexIDs(currentSessionIDs, existingSessionIDs)
            record[CloudSchema.Field.sessionIDs] = sessionIDs as CKRecordValue
            record[CloudSchema.Field.updatedAt] = now as CKRecordValue
        }
        applyIndex(record)
        _ = try await saveRecordHandlingServerChange(record, applying: applyIndex)
    }

    private static func mergingHistoryIndexIDs(_ currentSessionIDs: [String], _ existingSessionIDs: [String]) -> [String] {
        var mergedIDs: [String] = []
        var seenIDs = Set<String>()
        for id in currentSessionIDs + existingSessionIDs where !id.isEmpty && seenIDs.insert(id).inserted {
            mergedIDs.append(id)
        }
        guard mergedIDs.count > historyIndexLimit else { return mergedIDs }
        return Array(mergedIDs.prefix(historyIndexLimit))
    }

    private func prepareCloudKit() async throws {
        _ = try? await database.save(CKRecordZone(zoneID: CloudSchema.zoneID))

        let subscription = CKRecordZoneSubscription(zoneID: CloudSchema.zoneID, subscriptionID: CloudSchema.subscriptionID)
        let notificationInfo = CKSubscription.NotificationInfo()
        notificationInfo.shouldSendContentAvailable = true
        subscription.notificationInfo = notificationInfo
        _ = try? await database.save(subscription)
    }

    private func cloudKitAccountStatus(timeoutSeconds: Int) async throws -> CKAccountStatus {
        try await withThrowingTaskGroup(of: CKAccountStatus.self) { group in
            group.addTask {
                try await CKContainer(identifier: CloudSchema.containerIdentifier).accountStatus()
            }

            group.addTask {
                try await Task.sleep(for: .seconds(timeoutSeconds))
                throw CloudKitOperationTimeoutError.timedOut(
                    operation: "CloudKit account check",
                    seconds: timeoutSeconds
                )
            }

            guard let status = try await group.next() else {
                throw CloudKitOperationTimeoutError.timedOut(
                    operation: "CloudKit account check",
                    seconds: timeoutSeconds
                )
            }

            group.cancelAll()
            return status
        }
    }

    private func upsertCurrentDevice() async throws {
        let device = currentDevice
        let recordID = CKRecord.ID(recordName: device.id, zoneID: CloudSchema.zoneID)
        let record: CKRecord

        do {
            record = try await database.record(for: recordID)
        } catch {
            if let cloudError = error as? CKError, cloudError.code == .unknownItem {
                record = CKRecord(recordType: CloudSchema.RecordType.device, recordID: recordID)
            } else {
                throw error
            }
        }

        let applyDevice: (CKRecord) -> Void = { record in
            record[CloudSchema.Field.name] = device.name as CKRecordValue
            record[CloudSchema.Field.role] = device.role.rawValue as CKRecordValue
            record[CloudSchema.Field.lastSeenAt] = device.lastSeenAt as CKRecordValue
            record[CloudSchema.Field.capabilities] = device.capabilities as CKRecordValue
        }
        applyDevice(record)
        _ = try await saveRecordHandlingServerChange(record, applying: applyDevice)
        try await updateRelayIndex(deviceIDs: [device.id])
    }

    private func updateRelayIndex(
        deviceIDs newDeviceIDs: [String] = [],
        taskIDs newTaskIDs: [String] = [],
        eventIDs newEventIDs: [String] = [],
        approvalIDs newApprovalIDs: [String] = []
    ) async throws {
        let recordID = CKRecord.ID(recordName: CloudSchema.RecordName.deviceIndex, zoneID: CloudSchema.zoneID)
        let record: CKRecord
        do {
            record = try await database.record(for: recordID)
        } catch {
            if let cloudError = error as? CKError, cloudError.code == .unknownItem {
                record = CKRecord(recordType: CloudSchema.RecordType.deviceIndex, recordID: recordID)
            } else {
                throw error
            }
        }

        let applyIndex: (CKRecord) -> Void = { record in
            if !newDeviceIDs.isEmpty {
                let existingIDs = record[CloudSchema.Field.deviceIDs] as? [String] ?? []
                record[CloudSchema.Field.deviceIDs] = Self.appendingUniqueIDs(newDeviceIDs, to: existingIDs) as CKRecordValue
            }
            if !newTaskIDs.isEmpty {
                let existingIDs = record[CloudSchema.Field.taskIDs] as? [String] ?? []
                record[CloudSchema.Field.taskIDs] = Self.appendingUniqueIDs(newTaskIDs, to: existingIDs) as CKRecordValue
            }
            if !newEventIDs.isEmpty {
                let existingIDs = record[CloudSchema.Field.eventIDs] as? [String] ?? []
                record[CloudSchema.Field.eventIDs] = Self.appendingUniqueIDs(newEventIDs, to: existingIDs) as CKRecordValue
            }
            if !newApprovalIDs.isEmpty {
                let existingIDs = record[CloudSchema.Field.approvalIDs] as? [String] ?? []
                record[CloudSchema.Field.approvalIDs] = Self.appendingUniqueIDs(newApprovalIDs, to: existingIDs) as CKRecordValue
            }
            record[CloudSchema.Field.updatedAt] = Date() as CKRecordValue
        }
        applyIndex(record)
        _ = try await saveRecordHandlingServerChange(record, applying: applyIndex)
    }

    private static func appendingUniqueIDs(_ newIDs: [String], to existingIDs: [String]) -> [String] {
        var mergedIDs: [String] = []
        var seenIDs = Set<String>()
        for id in existingIDs + newIDs where !id.isEmpty && seenIDs.insert(id).inserted {
            mergedIDs.append(id)
        }
        guard mergedIDs.count > relayIndexLimit else { return mergedIDs }
        return Array(mergedIDs.suffix(relayIndexLimit))
    }

    private func saveRecordHandlingServerChange(_ record: CKRecord, applying changes: (CKRecord) -> Void) async throws -> CKRecord {
        do {
            return try await database.save(record)
        } catch {
            guard let cloudError = error as? CKError,
                  cloudError.code == .serverRecordChanged,
                  let serverRecord = cloudError.userInfo[CKRecordChangedErrorServerRecordKey] as? CKRecord else {
                throw error
            }

            changes(serverRecord)
            return try await database.save(serverRecord)
        }
    }

    private func saveMirroredDevice(_ device: CodexDevice) async throws {
        let recordID = CKRecord.ID(recordName: device.id, zoneID: CloudSchema.zoneID)
        let record = try await recordForMirror(recordType: CloudSchema.RecordType.device, recordID: recordID)
        let applyDevice: (CKRecord) -> Void = { record in
            record[CloudSchema.Field.name] = device.name as CKRecordValue
            record[CloudSchema.Field.role] = device.role.rawValue as CKRecordValue
            record[CloudSchema.Field.lastSeenAt] = device.lastSeenAt as CKRecordValue
            record[CloudSchema.Field.capabilities] = device.capabilities as CKRecordValue
        }
        applyDevice(record)
        _ = try await saveRecordHandlingServerChange(record, applying: applyDevice)
    }

    private func saveMirroredTask(_ task: CodexTask) async throws {
        let recordID = CKRecord.ID(recordName: task.id, zoneID: CloudSchema.zoneID)
        let record = try await recordForMirror(recordType: CloudSchema.RecordType.task, recordID: recordID)
        let applyTask: (CKRecord) -> Void = { record in
            record[CloudSchema.Field.targetDeviceID] = task.targetDeviceID as CKRecordValue
            record[CloudSchema.Field.workspaceAlias] = task.workspaceAlias as CKRecordValue
            record[CloudSchema.Field.prompt] = task.prompt as CKRecordValue
            record[CloudSchema.Field.status] = task.status.rawValue as CKRecordValue
            record[CloudSchema.Field.createdAt] = task.createdAt as CKRecordValue
            record[CloudSchema.Field.updatedAt] = task.updatedAt as CKRecordValue
        }
        applyTask(record)
        _ = try await saveRecordHandlingServerChange(record, applying: applyTask)
    }

    private func saveMirroredEvent(_ event: CodexTaskEvent) async throws {
        let recordID = CKRecord.ID(recordName: event.id, zoneID: CloudSchema.zoneID)
        let record = try await recordForMirror(recordType: CloudSchema.RecordType.taskEvent, recordID: recordID)
        let applyEvent: (CKRecord) -> Void = { record in
            record[CloudSchema.Field.taskID] = event.taskID as CKRecordValue
            record[CloudSchema.Field.sequence] = event.sequence as CKRecordValue
            record[CloudSchema.Field.kind] = event.kind.rawValue as CKRecordValue
            record[CloudSchema.Field.message] = event.message as CKRecordValue
            record[CloudSchema.Field.createdAt] = event.createdAt as CKRecordValue
        }
        applyEvent(record)
        _ = try await saveRecordHandlingServerChange(record, applying: applyEvent)
    }

    private func saveMirroredApproval(_ approval: CodexApproval) async throws {
        let recordID = CKRecord.ID(recordName: approval.id, zoneID: CloudSchema.zoneID)
        let record = try await recordForMirror(recordType: CloudSchema.RecordType.approval, recordID: recordID)
        let applyApproval: (CKRecord) -> Void = { record in
            record[CloudSchema.Field.taskID] = approval.taskID as CKRecordValue
            record[CloudSchema.Field.command] = approval.command as CKRecordValue
            record[CloudSchema.Field.riskLevel] = approval.riskLevel as CKRecordValue
            record[CloudSchema.Field.status] = approval.status.rawValue as CKRecordValue
            record[CloudSchema.Field.executionMode] = approval.executionMode.rawValue as CKRecordValue
            record[CloudSchema.Field.codexPath] = approval.codexPath as CKRecordValue
            record[CloudSchema.Field.workspaceRoot] = approval.workspaceRoot as CKRecordValue
            record[CloudSchema.Field.sandboxMode] = approval.sandboxMode.rawValue as CKRecordValue
            record[CloudSchema.Field.createdAt] = approval.createdAt as CKRecordValue
            record[CloudSchema.Field.updatedAt] = approval.updatedAt as CKRecordValue
        }
        applyApproval(record)
        _ = try await saveRecordHandlingServerChange(record, applying: applyApproval)
    }

    private func recordForMirror(recordType: String, recordID: CKRecord.ID) async throws -> CKRecord {
        do {
            return try await database.record(for: recordID)
        } catch {
            if let cloudError = error as? CKError, cloudError.code == .unknownItem {
                return CKRecord(recordType: recordType, recordID: recordID)
            }
            throw error
        }
    }

    private func saveTaskStatus(
        _ record: CKRecord,
        status: CodexTaskStatus,
        updatedAt: Date,
        onlyIfCurrent currentStatuses: Set<CodexTaskStatus>?
    ) async throws -> CKRecord? {
        do {
            guard try applyTaskStatus(status, updatedAt: updatedAt, to: record, onlyIfCurrent: currentStatuses) else {
                return nil
            }
            return try await database.save(record)
        } catch {
            guard let cloudError = error as? CKError,
                  cloudError.code == .serverRecordChanged,
                  let serverRecord = cloudError.userInfo[CKRecordChangedErrorServerRecordKey] as? CKRecord else {
                throw error
            }

            guard try applyTaskStatus(status, updatedAt: updatedAt, to: serverRecord, onlyIfCurrent: currentStatuses) else {
                return nil
            }
            return try await database.save(serverRecord)
        }
    }

    private func applyTaskStatus(
        _ status: CodexTaskStatus,
        updatedAt: Date,
        to record: CKRecord,
        onlyIfCurrent currentStatuses: Set<CodexTaskStatus>?
    ) throws -> Bool {
        if let currentStatuses {
            let currentStatusRaw = try record.stringValue(CloudSchema.Field.status)
            guard let currentStatus = CodexTaskStatus(rawValue: currentStatusRaw) else {
                throw CloudRecordDecodeError.invalidField(CloudSchema.Field.status)
            }
            guard currentStatuses.contains(currentStatus) else {
                return false
            }
        }

        record[CloudSchema.Field.status] = status.rawValue as CKRecordValue
        record[CloudSchema.Field.updatedAt] = updatedAt as CKRecordValue
        return true
    }

    private func saveApprovalStatus(
        _ record: CKRecord,
        status: CodexApprovalStatus,
        updatedAt: Date,
        onlyIfCurrent currentStatuses: Set<CodexApprovalStatus>?
    ) async throws -> CKRecord? {
        do {
            guard try applyApprovalStatus(status, updatedAt: updatedAt, to: record, onlyIfCurrent: currentStatuses) else {
                return nil
            }
            return try await database.save(record)
        } catch {
            guard let cloudError = error as? CKError,
                  cloudError.code == .serverRecordChanged,
                  let serverRecord = cloudError.userInfo[CKRecordChangedErrorServerRecordKey] as? CKRecord else {
                throw error
            }

            guard try applyApprovalStatus(status, updatedAt: updatedAt, to: serverRecord, onlyIfCurrent: currentStatuses) else {
                return nil
            }
            return try await database.save(serverRecord)
        }
    }

    private func applyApprovalStatus(
        _ status: CodexApprovalStatus,
        updatedAt: Date,
        to record: CKRecord,
        onlyIfCurrent currentStatuses: Set<CodexApprovalStatus>?
    ) throws -> Bool {
        if let currentStatuses {
            let currentStatusRaw = try record.stringValue(CloudSchema.Field.status)
            guard let currentStatus = CodexApprovalStatus(rawValue: currentStatusRaw) else {
                throw CloudRecordDecodeError.invalidField(CloudSchema.Field.status)
            }
            guard currentStatuses.contains(currentStatus) else {
                return false
            }
        }

        record[CloudSchema.Field.status] = status.rawValue as CKRecordValue
        record[CloudSchema.Field.updatedAt] = updatedAt as CKRecordValue
        return true
    }

    private func updateTaskStatusIfCancellable(taskID: String, status: CodexTaskStatus) async throws {
        let recordID = CKRecord.ID(recordName: taskID, zoneID: CloudSchema.zoneID)
        let record = try await database.record(for: recordID)
        let savedRecord = try await saveTaskStatusIfCancellable(record, status: status)

        if let updatedTask = try? CodexTask(record: savedRecord) {
            upsertLocalTask(updatedTask)
        }

        try await updateRelayIndex(taskIDs: [taskID])
        do {
            try await appendEvent(taskID: taskID, kind: .status, message: "Status changed to \(status.title).")
        } catch {
            lastErrorMessage = "Task status changed to \(status.title), but the status event could not be synced: \(error.localizedDescription)"
        }
        try await refreshAll(includeHistory: false)
    }

    private func saveTaskStatusIfCancellable(_ record: CKRecord, status: CodexTaskStatus) async throws -> CKRecord {
        do {
            try applyCancellableTaskStatus(status, to: record)
            return try await database.save(record)
        } catch {
            guard let cloudError = error as? CKError,
                  cloudError.code == .serverRecordChanged,
                  let serverRecord = cloudError.userInfo[CKRecordChangedErrorServerRecordKey] as? CKRecord else {
                throw error
            }

            try applyCancellableTaskStatus(status, to: serverRecord)
            return try await database.save(serverRecord)
        }
    }

    private func applyCancellableTaskStatus(_ status: CodexTaskStatus, to record: CKRecord) throws {
        let currentStatusRaw = try record.stringValue(CloudSchema.Field.status)
        guard let currentStatus = CodexTaskStatus(rawValue: currentStatusRaw) else {
            throw CloudRecordDecodeError.invalidField(CloudSchema.Field.status)
        }
        guard currentStatus.isCancellableFromMobile else {
            throw TaskCancellationError.notCancellable(currentStatus)
        }

        record[CloudSchema.Field.status] = status.rawValue as CKRecordValue
        record[CloudSchema.Field.updatedAt] = Date() as CKRecordValue
    }

    private func activateSimulatorDemoIfNeeded(reason: String) -> Bool {
        #if targetEnvironment(simulator)
        guard role == .controller else { return false }
        backendMode = .simulatorDemo
        lastErrorMessage = nil
        statusMessage = "\(reason) Using local demo mode."
        refreshSimulatorDemoDevices()
        recordSyncSuccess(operation: "Simulator demo", includeHistory: false)
        return true
        #else
        return false
        #endif
    }

    private func refreshSimulatorDemoDevices() {
        let now = Date()
        let demoMac = CodexDevice(
            id: "simulator-demo-mac",
            name: "Simulator Demo Mac",
            role: .macCompanion,
            lastSeenAt: now,
            capabilities: DeviceIdentity.capabilities(for: .macCompanion)
        )
        devices = [demoMac]
    }

    private func createSimulatorDemoTask(prompt: String, targetDeviceID: String, workspaceAlias: String) -> CodexTask {
        let now = Date()
        let task = CodexTask(
            id: UUID().uuidString,
            targetDeviceID: targetDeviceID,
            workspaceAlias: workspaceAlias.isEmpty ? "default" : workspaceAlias,
            prompt: prompt,
            status: .queued,
            createdAt: now,
            updatedAt: now
        )

        tasks.insert(task, at: 0)
        _ = appendSimulatorDemoEvent(taskID: task.id, kind: .status, message: "Task queued in simulator demo mode.")
        simulateDemoExecution(taskID: task.id, workspaceAlias: task.workspaceAlias)
        return task
    }

    private func updateSimulatorDemoTaskStatus(taskID: String, status: CodexTaskStatus) {
        guard let index = tasks.firstIndex(where: { $0.id == taskID }) else { return }
        tasks[index].status = status
        tasks[index].updatedAt = Date()
        _ = appendSimulatorDemoEvent(taskID: taskID, kind: .status, message: "Status changed to \(status.title).")
    }

    private func cancelSimulatorDemoTask(taskID: String) throws {
        guard let task = tasks.first(where: { $0.id == taskID }) else {
            throw TaskCancellationError.taskNotFound(taskID)
        }
        guard task.status.isCancellableFromMobile else {
            throw TaskCancellationError.notCancellable(task.status)
        }

        updateSimulatorDemoTaskStatus(taskID: taskID, status: .cancelled)

        if let pendingApproval = approval(for: taskID), pendingApproval.status == .pending {
            updateSimulatorDemoApprovalStatus(approvalID: pendingApproval.id, status: .rejected)
        }
    }

    private func createSimulatorDemoApprovalRequest(
        taskID: String,
        command: String,
        riskLevel: String,
        executionMode: CodexExecutionMode,
        codexPath: String,
        workspaceRoot: String,
        sandboxMode: CodexCLISandboxMode
    ) -> CodexApproval {
        if let existingApproval = approval(for: taskID) {
            return existingApproval
        }

        let now = Date()
        let approval = CodexApproval(
            id: approvalRecordID(for: taskID),
            taskID: taskID,
            command: command,
            riskLevel: riskLevel,
            status: .pending,
            executionMode: executionMode,
            codexPath: codexPath,
            workspaceRoot: workspaceRoot,
            sandboxMode: sandboxMode,
            createdAt: now,
            updatedAt: now
        )
        approvals.insert(approval, at: 0)
        if taskStatus(taskID: taskID) == .queued {
            updateSimulatorDemoTaskStatus(taskID: taskID, status: .needsApproval)
        }
        _ = appendSimulatorDemoEvent(taskID: taskID, kind: .approvalRequest, message: "Simulator approval requested: \(command)")
        return approval
    }

    @discardableResult
    private func updateSimulatorDemoApprovalStatus(approvalID: String, status: CodexApprovalStatus) -> Bool {
        guard let index = approvals.firstIndex(where: { $0.id == approvalID }) else { return false }
        guard approvals[index].status == .pending else { return false }
        approvals[index].status = status
        approvals[index].updatedAt = Date()
        _ = appendSimulatorDemoEvent(
            taskID: approvals[index].taskID,
            kind: .status,
            message: "Approval \(status.title.lowercased()) in simulator demo mode."
        )
        return true
    }

    @discardableResult
    private func appendSimulatorDemoEvent(taskID: String, kind: TaskEventKind, message: String) -> CodexTaskEvent {
        let nextSequence = ((events.filter { $0.taskID == taskID }.map(\.sequence).max()) ?? 0) + 1
        let event = CodexTaskEvent(
            id: UUID().uuidString,
            taskID: taskID,
            sequence: nextSequence,
            kind: kind,
            message: message,
            createdAt: Date()
        )
        events.append(event)
        events.sort { ($0.taskID, $0.sequence) < ($1.taskID, $1.sequence) }
        return event
    }

    private func simulateDemoExecution(taskID: String, workspaceAlias: String) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard self?.taskStatus(taskID: taskID) == .queued else { return }
            self?.updateSimulatorDemoTaskStatus(taskID: taskID, status: .running)
            _ = self?.appendSimulatorDemoEvent(taskID: taskID, kind: .log, message: "Received prompt for workspace '\(workspaceAlias)'.")
            try? await Task.sleep(for: .seconds(1))
            guard self?.taskStatus(taskID: taskID) == .running else { return }
            _ = self?.appendSimulatorDemoEvent(taskID: taskID, kind: .log, message: "Simulator demo mode is active. No Mac shell commands or file writes were performed.")
            try? await Task.sleep(for: .seconds(1))
            guard self?.taskStatus(taskID: taskID) == .running else { return }
            _ = self?.appendSimulatorDemoEvent(taskID: taskID, kind: .log, message: "To use the real Mac companion relay, sign the simulator into iCloud or run the iOS app on a real device.")
            if self?.taskStatus(taskID: taskID) == .running {
                self?.updateSimulatorDemoTaskStatus(taskID: taskID, status: .done)
            }
        }
    }

    private func taskStatus(taskID: String) -> CodexTaskStatus? {
        tasks.first { $0.id == taskID }?.status
    }

    private func fetchRelayRecords() async throws -> (
        devices: [CodexDevice],
        tasks: [CodexTask],
        events: [CodexTaskEvent],
        approvals: [CodexApproval]
    ) {
        let recordTypes: Set<String> = [
            CloudSchema.RecordType.device,
            CloudSchema.RecordType.task,
            CloudSchema.RecordType.taskEvent,
            CloudSchema.RecordType.approval
        ]

        let records = try await fetchRecords(
            recordTypes: recordTypes,
            desiredKeys: Self.relayRefreshDesiredKeys,
            resultsLimit: 1_000,
            maxPages: Self.relayRefreshPageLimit
        )
        let scannedDevices = records.compactMap { try? CodexDevice(record: $0) }
        let scannedTasks = records.compactMap { try? CodexTask(record: $0) }
        let scannedEvents = records.compactMap { try? CodexTaskEvent(record: $0) }
        let scannedApprovals = records.compactMap { try? CodexApproval(record: $0) }
        let relayIndex = try await fetchRelayIndexSnapshot()
        let indexedRecords = try await fetchIndexedRelayRecords(from: relayIndex)
        try? await backfillRelayIndexIfNeeded(
            scannedDevices: scannedDevices,
            scannedTasks: scannedTasks,
            scannedEvents: scannedEvents,
            scannedApprovals: scannedApprovals,
            index: relayIndex
        )

        return (
            devices: mergeDevices(scannedDevices + indexedRecords.devices + [currentDevice]),
            tasks: mergeTasks(scannedTasks + indexedRecords.tasks),
            events: mergeEvents(scannedEvents + indexedRecords.events),
            approvals: mergeApprovals(scannedApprovals + indexedRecords.approvals)
        )
    }

    private static var relayRefreshDesiredKeys: [CKRecord.FieldKey] {
        [
            CloudSchema.Field.name,
            CloudSchema.Field.role,
            CloudSchema.Field.lastSeenAt,
            CloudSchema.Field.capabilities,
            CloudSchema.Field.targetDeviceID,
            CloudSchema.Field.workspaceAlias,
            CloudSchema.Field.prompt,
            CloudSchema.Field.status,
            CloudSchema.Field.createdAt,
            CloudSchema.Field.updatedAt,
            CloudSchema.Field.taskID,
            CloudSchema.Field.sequence,
            CloudSchema.Field.kind,
            CloudSchema.Field.message,
            CloudSchema.Field.command,
            CloudSchema.Field.riskLevel,
            CloudSchema.Field.executionMode,
            CloudSchema.Field.codexPath,
            CloudSchema.Field.workspaceRoot,
            CloudSchema.Field.sandboxMode,
            CloudSchema.Field.codexSessionID,
            CloudSchema.Field.sourceDeviceID,
            CloudSchema.Field.title,
            CloudSchema.Field.model,
            CloudSchema.Field.syncedAt,
            CloudSchema.Field.fullTranscriptItemCount,
            CloudSchema.Field.fullTranscriptChunkCount,
            CloudSchema.Field.fullTranscriptSyncedAt
        ]
    }

    private func fetchRelayIndexSnapshot() async throws -> RelayIndexSnapshot {
        let recordID = CKRecord.ID(recordName: CloudSchema.RecordName.deviceIndex, zoneID: CloudSchema.zoneID)
        let record: CKRecord
        do {
            record = try await database.record(for: recordID)
        } catch {
            if let cloudError = error as? CKError, cloudError.code == .unknownItem {
                return .empty
            }
            throw error
        }

        return RelayIndexSnapshot(
            deviceIDs: record[CloudSchema.Field.deviceIDs] as? [String] ?? [],
            taskIDs: record[CloudSchema.Field.taskIDs] as? [String] ?? [],
            eventIDs: record[CloudSchema.Field.eventIDs] as? [String] ?? [],
            approvalIDs: record[CloudSchema.Field.approvalIDs] as? [String] ?? []
        )
    }

    private func fetchIndexedRelayRecords(from index: RelayIndexSnapshot) async throws -> IndexedRelayRecords {
        IndexedRelayRecords(
            devices: try await fetchIndexedRecords(recordNames: index.deviceIDs) { try CodexDevice(record: $0) },
            tasks: try await fetchIndexedRecords(recordNames: index.taskIDs) { try CodexTask(record: $0) },
            events: try await fetchIndexedRecords(recordNames: index.eventIDs) { try CodexTaskEvent(record: $0) },
            approvals: try await fetchIndexedRecords(recordNames: index.approvalIDs) { try CodexApproval(record: $0) }
        )
    }

    private func fetchIndexedRecords<T>(
        recordNames: [String],
        decode: (CKRecord) throws -> T
    ) async throws -> [T] {
        let uniqueRecordNames = Self.appendingUniqueIDs(recordNames, to: [])
        guard !uniqueRecordNames.isEmpty else { return [] }

        let batchSize = 200
        var decodedRecords: [T] = []
        for startIndex in stride(from: uniqueRecordNames.startIndex, to: uniqueRecordNames.endIndex, by: batchSize) {
            let endIndex = min(startIndex + batchSize, uniqueRecordNames.endIndex)
            let recordIDs = uniqueRecordNames[startIndex..<endIndex].map {
                CKRecord.ID(recordName: $0, zoneID: CloudSchema.zoneID)
            }
            let results = try await database.records(for: recordIDs)
            for recordID in recordIDs {
                guard let result = results[recordID],
                      case .success(let record) = result,
                      let decodedRecord = try? decode(record) else {
                    continue
                }
                decodedRecords.append(decodedRecord)
            }
        }
        return decodedRecords
    }

    private func backfillRelayIndexIfNeeded(
        scannedDevices: [CodexDevice],
        scannedTasks: [CodexTask],
        scannedEvents: [CodexTaskEvent],
        scannedApprovals: [CodexApproval],
        index: RelayIndexSnapshot
    ) async throws {
        let indexedDeviceIDs = Set(index.deviceIDs)
        let indexedTaskIDs = Set(index.taskIDs)
        let indexedEventIDs = Set(index.eventIDs)
        let indexedApprovalIDs = Set(index.approvalIDs)

        let missingDeviceIDs = scannedDevices.map(\.id).filter { !indexedDeviceIDs.contains($0) }
        let missingTaskIDs = scannedTasks.map(\.id).filter { !indexedTaskIDs.contains($0) }
        let missingEventIDs = scannedEvents.map(\.id).filter { !indexedEventIDs.contains($0) }
        let missingApprovalIDs = scannedApprovals.map(\.id).filter { !indexedApprovalIDs.contains($0) }
        guard !missingDeviceIDs.isEmpty || !missingTaskIDs.isEmpty || !missingEventIDs.isEmpty || !missingApprovalIDs.isEmpty else {
            return
        }

        try await updateRelayIndex(
            deviceIDs: missingDeviceIDs,
            taskIDs: missingTaskIDs,
            eventIDs: missingEventIDs,
            approvalIDs: missingApprovalIDs
        )
    }

    private func mergeDevices(_ devices: [CodexDevice]) -> [CodexDevice] {
        var devicesByID: [CodexDevice.ID: CodexDevice] = [:]
        for device in devices {
            guard let existingDevice = devicesByID[device.id] else {
                devicesByID[device.id] = device
                continue
            }
            if device.lastSeenAt > existingDevice.lastSeenAt {
                devicesByID[device.id] = device
            }
        }
        return devicesByID.values.sorted { $0.lastSeenAt > $1.lastSeenAt }
    }

    private func mergeTasks(_ tasks: [CodexTask]) -> [CodexTask] {
        var tasksByID: [CodexTask.ID: CodexTask] = [:]
        for task in tasks {
            guard let existingTask = tasksByID[task.id] else {
                tasksByID[task.id] = task
                continue
            }
            if task.updatedAt > existingTask.updatedAt {
                tasksByID[task.id] = task
            }
        }
        return tasksByID.values.sorted { $0.updatedAt > $1.updatedAt }
    }

    private func mergeEvents(_ events: [CodexTaskEvent]) -> [CodexTaskEvent] {
        var eventsByID: [CodexTaskEvent.ID: CodexTaskEvent] = [:]
        for event in events {
            eventsByID[event.id] = event
        }
        return eventsByID.values.sorted { first, second in
            if first.taskID == second.taskID {
                if first.sequence == second.sequence {
                    return first.createdAt < second.createdAt
                }
                return first.sequence < second.sequence
            }
            return first.taskID < second.taskID
        }
    }

    private func mergeApprovals(_ approvals: [CodexApproval]) -> [CodexApproval] {
        var approvalsByID: [CodexApproval.ID: CodexApproval] = [:]
        for approval in approvals {
            guard let existingApproval = approvalsByID[approval.id] else {
                approvalsByID[approval.id] = approval
                continue
            }
            if approval.updatedAt > existingApproval.updatedAt {
                approvalsByID[approval.id] = approval
            }
        }
        return approvalsByID.values.sorted { $0.updatedAt > $1.updatedAt }
    }

    private func fetchHistorySessions() async throws -> [CodexHistorySession] {
        if let indexedSessions = try await fetchHistorySessionsFromIndex() {
            guard indexedSessions.count < Self.historyIndexRepairThreshold else {
                return indexedSessions
            }

            let scannedSessions = try await fetchHistorySessionsFromZone()
            guard scannedSessions.count > indexedSessions.count else {
                return indexedSessions
            }

            shouldBackfillHistoryIndexAfterFetch = true
            return mergeHistorySessionValues(indexedSessions + scannedSessions)
        }
        return try await fetchHistorySessionsFromZone()
    }

    private func fetchHistorySessionsFromZone() async throws -> [CodexHistorySession] {
        try await fetchRecords(recordType: CloudSchema.RecordType.historySession).compactMap { try? CodexHistorySession(record: $0) }
    }

    private func mergeHistorySessionValues(_ sessions: [CodexHistorySession]) -> [CodexHistorySession] {
        var sessionsByID: [CodexHistorySession.ID: CodexHistorySession] = [:]
        for session in sessions {
            guard let existingSession = sessionsByID[session.id] else {
                sessionsByID[session.id] = session
                continue
            }

            sessionsByID[session.id] = session.updatedAt > existingSession.updatedAt ? session : existingSession
        }
        return sessionsByID.values.sorted { $0.updatedAt > $1.updatedAt }
    }

    private func fetchHistorySessionsFromIndex() async throws -> [CodexHistorySession]? {
        let recordID = CKRecord.ID(recordName: CloudSchema.RecordName.historyIndex, zoneID: CloudSchema.zoneID)
        let record: CKRecord
        do {
            record = try await database.record(for: recordID)
        } catch {
            if let cloudError = error as? CKError, cloudError.code == .unknownItem {
                return nil
            }
            throw error
        }

        guard let sessionIDs = record[CloudSchema.Field.sessionIDs] as? [String] else {
            return nil
        }
        guard !sessionIDs.isEmpty else { return [] }

        var sessions: [CodexHistorySession] = []
        let batchSize = 200
        for startIndex in stride(from: sessionIDs.startIndex, to: sessionIDs.endIndex, by: batchSize) {
            let endIndex = min(startIndex + batchSize, sessionIDs.endIndex)
            let recordIDs = sessionIDs[startIndex..<endIndex].map {
                CKRecord.ID(recordName: $0, zoneID: CloudSchema.zoneID)
            }
            let results = try await database.records(for: recordIDs)
            for recordID in recordIDs {
                guard let result = results[recordID],
                      case .success(let record) = result,
                      let session = try? CodexHistorySession(record: record) else {
                    continue
                }
                sessions.append(session)
            }
        }
        return sessions
    }

    private func fetchHistoryTranscriptChunks(for sessionID: String) async throws -> [CodexHistoryTranscriptChunk] {
        try await fetchHistoryTranscriptChunks()
            .filter { $0.sessionID == sessionID }
            .sorted { $0.chunkIndex < $1.chunkIndex }
    }

    private func fetchHistoryTranscriptChunks(
        sessionID: String,
        expectedChunkCount: Int
    ) async throws -> [CodexHistoryTranscriptChunk] {
        let safeChunkCount = max(0, expectedChunkCount)
        guard safeChunkCount > 0 else { return [] }

        var output: [CodexHistoryTranscriptChunk] = []
        var firstError: Error?
        let batchSize = 200

        for startIndex in stride(from: 0, to: safeChunkCount, by: batchSize) {
            let endIndex = min(startIndex + batchSize, safeChunkCount)
            let recordIDs = (startIndex..<endIndex).map { chunkIndex in
                CKRecord.ID(
                    recordName: CodexHistoryTranscriptChunk.recordID(sessionID: sessionID, chunkIndex: chunkIndex),
                    zoneID: CloudSchema.zoneID
                )
            }
            let results = try await database.records(for: recordIDs)

            for recordID in recordIDs {
                guard let result = results[recordID] else { continue }
                switch result {
                case .success(let record):
                    if let chunk = try? CodexHistoryTranscriptChunk(record: record) {
                        output.append(chunk)
                    }
                case .failure(let error):
                    firstError = firstError ?? error
                }
            }
        }

        if output.isEmpty, let firstError {
            throw firstError
        }

        return output.sorted { $0.chunkIndex < $1.chunkIndex }
    }

    private func fetchHistoryTranscriptChunks() async throws -> [CodexHistoryTranscriptChunk] {
        try await fetchRecords(recordType: CloudSchema.RecordType.historyTranscriptChunk)
            .compactMap { try? CodexHistoryTranscriptChunk(record: $0) }
    }

    private func fetchRecords(recordType: String) async throws -> [CKRecord] {
        try await fetchRecords(recordTypes: [recordType], desiredKeys: nil, resultsLimit: 1_000, maxPages: nil)
    }

    private func fetchRecords(
        recordTypes: Set<String>,
        desiredKeys: [CKRecord.FieldKey]?,
        resultsLimit: Int?,
        maxPages: Int?
    ) async throws -> [CKRecord] {
        var output: [CKRecord] = []
        var changeToken: CKServerChangeToken?
        var moreComing = true
        var fetchedPages = 0

        while moreComing {
            let page = try await Self.recordZoneChangesPage(
                database: database,
                zoneID: CloudSchema.zoneID,
                since: changeToken,
                desiredKeys: desiredKeys,
                resultsLimit: resultsLimit,
                timeoutSeconds: Self.recordFetchTimeoutSeconds
            )

            output.append(contentsOf: page.modificationResultsByID.compactMap { result in
                guard let modification = try? result.value.get(),
                      recordTypes.contains(modification.record.recordType) else {
                    return nil
                }
                return modification.record
            })

            changeToken = page.changeToken
            moreComing = page.moreComing
            fetchedPages += 1

            if let maxPages, fetchedPages >= maxPages, moreComing {
                break
            }
        }

        return output
    }

    private static func recordZoneChangesPage(
        database: CKDatabase,
        zoneID: CKRecordZone.ID,
        since changeToken: CKServerChangeToken?,
        desiredKeys: [CKRecord.FieldKey]?,
        resultsLimit: Int?,
        timeoutSeconds: Int
    ) async throws -> CloudRecordZoneChangesPage {
        try await withCheckedThrowingContinuation { continuation in
            let race = CloudKitTimeoutRace<CloudRecordZoneChangesPage>()
            race.operationTask = Task {
                do {
                    let page = try await database.recordZoneChanges(
                        inZoneWith: zoneID,
                        since: changeToken,
                        desiredKeys: desiredKeys,
                        resultsLimit: resultsLimit
                    )
                    race.resumeSuccess(
                        CloudRecordZoneChangesPage(
                            modificationResultsByID: page.modificationResultsByID,
                            deletions: page.deletions,
                            changeToken: page.changeToken,
                            moreComing: page.moreComing
                        ),
                        continuation: continuation
                    )
                } catch {
                    race.resumeFailure(error, continuation: continuation)
                }
            }

            race.timeoutTask = Task {
                try? await Task.sleep(for: .seconds(timeoutSeconds))
                let timeoutError = CloudKitOperationTimeoutError.timedOut(
                    operation: "CloudKit record fetch",
                    seconds: timeoutSeconds
                )
                race.resumeFailure(
                    message: timeoutError.localizedDescription,
                    continuation: continuation
                )
            }
        }
    }

    private func recordSyncSuccess(operation: String, includeHistory: Bool) {
        let report = makeSyncReport(
            operation: operation,
            includeHistory: includeHistory,
            outcome: .success
        )
        lastSyncReport = report
        logSyncReport(report)
    }

    private func recordSyncFailure(operation: String, includeHistory: Bool, error: Error) {
        let report = makeSyncReport(
            operation: operation,
            includeHistory: includeHistory,
            outcome: .failure(error.localizedDescription)
        )
        lastSyncReport = report
        logSyncReport(report)
    }

    private func makeSyncReport(
        operation: String,
        includeHistory: Bool,
        outcome: CodexCloudSyncReport.Outcome
    ) -> CodexCloudSyncReport {
        CodexCloudSyncReport(
            operation: operation,
            completedAt: Date(),
            backendMode: backendMode,
            includeHistory: includeHistory,
            deviceCount: devices.count,
            taskCount: tasks.count,
            eventCount: events.count,
            approvalCount: approvals.count,
            historyCount: historySessions.count,
            transcriptChunkCount: historyTranscriptChunks.count,
            outcome: outcome
        )
    }

    private func logSyncReport(_ report: CodexCloudSyncReport) {
        #if DEBUG
        let outcomeText: String
        switch report.outcome {
        case .success:
            outcomeText = "success"
        case .failure(let message):
            outcomeText = "failure: \(message)"
        }

        print(
            """
            CodexCloudSyncReport operation=\(report.operation) outcome=\(outcomeText) backend=\(report.backendMode.title) includeHistory=\(report.includeHistory) devices=\(report.deviceCount) tasks=\(report.taskCount) events=\(report.eventCount) approvals=\(report.approvalCount) history=\(report.historyCount) transcriptChunks=\(report.transcriptChunkCount)
            """
        )
        #endif
    }

}
