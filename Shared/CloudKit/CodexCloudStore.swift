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

enum CloudAccountAvailabilityError: Error, LocalizedError {
    case unavailable(CKAccountStatus)

    var errorDescription: String? {
        switch self {
        case .unavailable(let status):
            "CloudKit account is not available: \(status.displayName)"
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
    private(set) var devices: [CodexDevice] = []
    private(set) var tasks: [CodexTask] = []
    private(set) var events: [CodexTaskEvent] = []
    private(set) var approvals: [CodexApproval] = []
    private(set) var isSyncing = false
    private(set) var lastErrorMessage: String?
    private(set) var backendMode: CodexCloudBackendMode = .cloudKit
    private(set) var statusMessage: String?

    let role: DeviceRole
    let currentDeviceID = DeviceIdentity.id

    @ObservationIgnored private let container: CKContainer
    @ObservationIgnored private let database: CKDatabase

    init(role: DeviceRole) {
        self.role = role
        self.container = CKContainer(identifier: CloudSchema.containerIdentifier)
        self.database = container.privateCloudDatabase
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
            let accountStatus = try await container.accountStatus()
            guard accountStatus == .available else {
                if activateSimulatorDemoIfNeeded(reason: "CloudKit is unavailable in this simulator because the simulator is not signed into iCloud (\(accountStatus.displayName)).") {
                    return
                }
                throw CloudAccountAvailabilityError.unavailable(accountStatus)
            }

            try await prepareCloudKit()
            try await upsertCurrentDevice()
            try await refreshAll()
        } catch {
            if activateSimulatorDemoIfNeeded(reason: "CloudKit failed during simulator bootstrap: \(error.localizedDescription)") {
                return
            }
            lastErrorMessage = error.localizedDescription
        }
    }

    func refreshAll() async throws {
        guard backendMode == .cloudKit else {
            refreshSimulatorDemoDevices()
            return
        }

        isSyncing = true
        defer { isSyncing = false }

        async let fetchedDevices = fetchDevices()
        async let fetchedTasks = fetchTasks()
        async let fetchedEvents = fetchEvents()
        async let fetchedApprovals = fetchApprovals()

        devices = try await fetchedDevices.sorted { $0.lastSeenAt > $1.lastSeenAt }
        tasks = try await fetchedTasks.sorted { $0.updatedAt > $1.updatedAt }
        events = try await fetchedEvents.sorted { ($0.taskID, $0.sequence) < ($1.taskID, $1.sequence) }
        approvals = try await fetchedApprovals.sorted { $0.updatedAt > $1.updatedAt }
        lastErrorMessage = nil
        statusMessage = nil
    }

    func syncNow() async {
        do {
            try await refreshAll()
        } catch {
            if activateSimulatorDemoIfNeeded(reason: "CloudKit sync failed in the simulator: \(error.localizedDescription)") {
                return
            }
            lastErrorMessage = error.localizedDescription
        }
    }

    func retryCloudKit() async {
        isSyncing = true
        defer { isSyncing = false }

        backendMode = .cloudKit
        lastErrorMessage = nil
        statusMessage = "Retrying CloudKit..."
        devices = []
        tasks = []
        events = []
        approvals = []

        await bootstrap()
    }

    func heartbeat() async {
        guard backendMode == .cloudKit else {
            refreshSimulatorDemoDevices()
            return
        }

        do {
            try await upsertCurrentDevice()
        } catch {
            if activateSimulatorDemoIfNeeded(reason: "CloudKit heartbeat failed in the simulator: \(error.localizedDescription)") {
                return
            }
            lastErrorMessage = error.localizedDescription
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
            try await appendEvent(taskID: task.id, kind: .status, message: "Task queued for Mac companion.")
            try await refreshAll()
        } catch {
            if activateSimulatorDemoIfNeeded(reason: "CloudKit task creation failed in the simulator: \(error.localizedDescription)") {
                return createSimulatorDemoTask(prompt: prompt, targetDeviceID: targetDeviceID, workspaceAlias: workspaceAlias)
            }
            throw error
        }
        return task
    }

    func updateTaskStatus(taskID: String, status: CodexTaskStatus) async throws {
        if backendMode == .simulatorDemo {
            updateSimulatorDemoTaskStatus(taskID: taskID, status: status)
            return
        }

        let recordID = CKRecord.ID(recordName: taskID, zoneID: CloudSchema.zoneID)
        let record = try await database.record(for: recordID)
        record[CloudSchema.Field.status] = status.rawValue as CKRecordValue
        record[CloudSchema.Field.updatedAt] = Date() as CKRecordValue
        _ = try await database.save(record)
        try await appendEvent(taskID: taskID, kind: .status, message: "Status changed to \(status.title).")
        try await refreshAll()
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
        return event
    }

    func events(for taskID: String) -> [CodexTaskEvent] {
        events.filter { $0.taskID == taskID }.sorted { $0.sequence < $1.sequence }
    }

    func queuedTasksForCurrentDevice() -> [CodexTask] {
        tasks
            .filter { $0.targetDeviceID == currentDeviceID && $0.status == .queued }
            .sorted { $0.createdAt < $1.createdAt }
    }

    private func prepareCloudKit() async throws {
        _ = try? await database.save(CKRecordZone(zoneID: CloudSchema.zoneID))

        let subscription = CKRecordZoneSubscription(zoneID: CloudSchema.zoneID, subscriptionID: CloudSchema.subscriptionID)
        let notificationInfo = CKSubscription.NotificationInfo()
        notificationInfo.shouldSendContentAvailable = true
        subscription.notificationInfo = notificationInfo
        _ = try? await database.save(subscription)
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

        record[CloudSchema.Field.name] = device.name as CKRecordValue
        record[CloudSchema.Field.role] = device.role.rawValue as CKRecordValue
        record[CloudSchema.Field.lastSeenAt] = device.lastSeenAt as CKRecordValue
        record[CloudSchema.Field.capabilities] = device.capabilities as CKRecordValue
        _ = try await database.save(record)
    }

    private func activateSimulatorDemoIfNeeded(reason: String) -> Bool {
        #if targetEnvironment(simulator)
        guard role == .controller else { return false }
        backendMode = .simulatorDemo
        lastErrorMessage = nil
        statusMessage = "\(reason) Using local demo mode."
        refreshSimulatorDemoDevices()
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
            self?.updateSimulatorDemoTaskStatus(taskID: taskID, status: .running)
            _ = self?.appendSimulatorDemoEvent(taskID: taskID, kind: .log, message: "Received prompt for workspace '\(workspaceAlias)'.")
            try? await Task.sleep(for: .seconds(1))
            _ = self?.appendSimulatorDemoEvent(taskID: taskID, kind: .log, message: "Simulator demo mode is active. No Mac shell commands or file writes were performed.")
            try? await Task.sleep(for: .seconds(1))
            _ = self?.appendSimulatorDemoEvent(taskID: taskID, kind: .log, message: "To use the real Mac companion relay, sign the simulator into iCloud or run the iOS app on a real device.")
            self?.updateSimulatorDemoTaskStatus(taskID: taskID, status: .done)
        }
    }

    private func fetchDevices() async throws -> [CodexDevice] {
        try await fetchRecords(recordType: CloudSchema.RecordType.device).compactMap { try? CodexDevice(record: $0) }
    }

    private func fetchTasks() async throws -> [CodexTask] {
        try await fetchRecords(recordType: CloudSchema.RecordType.task).compactMap { try? CodexTask(record: $0) }
    }

    private func fetchEvents() async throws -> [CodexTaskEvent] {
        try await fetchRecords(recordType: CloudSchema.RecordType.taskEvent).compactMap { try? CodexTaskEvent(record: $0) }
    }

    private func fetchApprovals() async throws -> [CodexApproval] {
        try await fetchRecords(recordType: CloudSchema.RecordType.approval).compactMap { try? CodexApproval(record: $0) }
    }

    private func fetchRecords(recordType: String) async throws -> [CKRecord] {
        var output: [CKRecord] = []
        var changeToken: CKServerChangeToken?
        var moreComing = true

        while moreComing {
            let page = try await database.recordZoneChanges(
                inZoneWith: CloudSchema.zoneID,
                since: changeToken,
                desiredKeys: nil,
                resultsLimit: 200
            )

            output.append(contentsOf: page.modificationResultsByID.compactMap { result in
                guard let modification = try? result.value.get(),
                      modification.record.recordType == recordType else {
                    return nil
                }
                return modification.record
            })

            changeToken = page.changeToken
            moreComing = page.moreComing
        }

        return output
    }
}
