import CloudKit
import Darwin
import Foundation

private let machServiceName = "com.phil.CodexMacHelper"
private let allowedXPCClientBundleIdentifier = "com.phil.CodexMacCompanion"
private let allowedXPCClientTeamIdentifier = "T6VV6T753H"
private let allowedXPCClientRequirement = "identifier \"\(allowedXPCClientBundleIdentifier)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(allowedXPCClientTeamIdentifier)\""
private let codexExecutionPath = [
    "/opt/homebrew/bin",
    "/usr/local/bin",
    "/usr/bin",
    "/bin",
    "/usr/sbin",
    "/sbin"
].joined(separator: ":")

private func cloudKitBackoffWaitDescription(until retryAt: Date, now: Date = Date()) -> String {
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

private enum BackgroundCloudSchema {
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
    }

    enum Field {
        static let name = "name"
        static let role = "role"
        static let lastSeenAt = "lastSeenAt"
        static let capabilities = "capabilities"
        static let targetDeviceID = "targetDeviceID"
        static let workspaceAlias = "workspaceAlias"
        static let prompt = "prompt"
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
        static let deviceIDs = "deviceIDs"
        static let taskIDs = "taskIDs"
        static let eventIDs = "eventIDs"
        static let approvalIDs = "approvalIDs"
    }

    enum RecordName {
        static let deviceIndex = "device-index"
    }
}

private enum CodexMacHelperError: Error, LocalizedError {
    case launchFailed(String)
    case timedOut(TimeInterval)
    case codexFailed(Int32)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .launchFailed(let message):
            "Could not launch Codex CLI: \(message)"
        case .timedOut(let seconds):
            "Codex CLI timed out after \(Int(seconds)) seconds."
        case .codexFailed(let status):
            "Codex CLI exited with status \(status)."
        case .cancelled:
            "Codex CLI was cancelled."
        }
    }
}

private enum BackgroundAgentError: Error, LocalizedError {
    case invalidConfiguration
    case cloudRecordMissing(String)

    var errorDescription: String? {
        switch self {
        case .invalidConfiguration:
            "Background agent configuration is invalid. Open the Mac companion once to refresh settings."
        case .cloudRecordMissing(let id):
            "CloudKit record is missing: \(id)."
        }
    }
}

private struct BackgroundTask {
    var id: String
    var targetDeviceID: String
    var workspaceAlias: String
    var prompt: String
    var status: String
    var createdAt: Date
    var updatedAt: Date
}

private struct BackgroundApproval {
    var id: String
    var taskID: String
    var command: String
    var riskLevel: String
    var status: String
    var executionMode: String
    var codexPath: String
    var workspaceRoot: String
    var sandboxMode: String
    var createdAt: Date
    var updatedAt: Date
}

private final class BackgroundTaskCancellationWatcher: @unchecked Sendable {
    private let taskID: String
    private let database: CKDatabase

    init(taskID: String) {
        self.taskID = taskID
        self.database = CKContainer(identifier: BackgroundCloudSchema.containerIdentifier).privateCloudDatabase
    }

    func currentStatus() async throws -> String? {
        let recordID = CKRecord.ID(recordName: taskID, zoneID: BackgroundCloudSchema.zoneID)
        do {
            let record = try await database.record(for: recordID)
            return try record.stringValue(BackgroundCloudSchema.Field.status)
        } catch {
            if let cloudError = error as? CKError, cloudError.code == .unknownItem {
                return nil
            }
            throw error
        }
    }
}

private final class CodexHelperEventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [CodexHelperEvent] = []

    func append(_ event: CodexHelperEvent) {
        lock.lock()
        events.append(event)
        lock.unlock()
    }

    func snapshot() -> [CodexHelperEvent] {
        lock.lock()
        defer { lock.unlock() }
        return events
    }
}

private final class CodexProcessOutputStreamer: @unchecked Sendable {
    private let taskID: String
    private let prefix: String?
    private let emit: @Sendable (CodexHelperEvent) -> Void
    private let group = DispatchGroup()
    private let lock = NSLock()
    private var buffer = ""
    private var lastFlushAt = Date()

    init(
        taskID: String,
        prefix: String? = nil,
        emit: @escaping @Sendable (CodexHelperEvent) -> Void
    ) {
        self.taskID = taskID
        self.prefix = prefix
        self.emit = emit
    }

    func start(reading fileHandle: FileHandle) {
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            while true {
                let data = fileHandle.readData(ofLength: 4096)
                if data.isEmpty { break }
                self.append(data)
            }
            self.flush()
            self.group.leave()
        }
    }

    func waitUntilFinished() {
        group.wait()
    }

    private func append(_ data: Data) {
        let text = String(decoding: data, as: UTF8.self)
        let event = lock.withLock { () -> CodexHelperEvent? in
            buffer += text
            guard shouldFlush else { return nil }
            return makeEventFromBuffer()
        }
        if let event {
            emit(event)
        }
    }

    private func flush() {
        let event = lock.withLock { () -> CodexHelperEvent? in
            makeEventFromBuffer()
        }
        if let event {
            emit(event)
        }
    }

    private var shouldFlush: Bool {
        buffer.count >= 2_000 ||
        buffer.contains("\n") ||
        Date().timeIntervalSince(lastFlushAt) >= 1.5
    }

    private func makeEventFromBuffer() -> CodexHelperEvent? {
        let trimmed = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        buffer.removeAll(keepingCapacity: true)
        lastFlushAt = Date()
        guard !trimmed.isEmpty else { return nil }

        let message: String
        if let prefix {
            message = "\(prefix):\n\(trimForEvent(trimmed))"
        } else {
            message = trimForEvent(trimmed)
        }
        return CodexHelperEvent(kind: .output, taskID: taskID, message: message, exitCode: nil)
    }

    private func trimForEvent(_ text: String) -> String {
        guard text.count > 4_000 else { return text }
        return "\(text.prefix(4_000))\n... output truncated ..."
    }
}

private extension NSLock {
    func withLock<T>(_ operation: () -> T) -> T {
        lock()
        defer { unlock() }
        return operation()
    }
}

private final class CodexHelperRunner: @unchecked Sendable {
    private let encoder: JSONEncoder
    private let processLock = NSLock()
    private var runningProcesses: [String: Process] = [:]
    private var cancelledTaskIDs: Set<String> = []

    init() {
        self.encoder = JSONEncoder()
        self.encoder.outputFormatting = [.sortedKeys]
    }

    func run(requestData: Data) -> Data {
        let request: CodexHelperExecutionRequest
        do {
            request = try JSONDecoder().decode(CodexHelperExecutionRequest.self, from: requestData)
        } catch {
            return encodeEvents([
                CodexHelperEvent(kind: .error, taskID: "unknown", message: error.localizedDescription, exitCode: nil)
            ])
        }

        return encodeEvents(run(request: request))
    }

    func run(
        request: CodexHelperExecutionRequest,
        shouldCancel: @escaping @Sendable () -> Bool = { false },
        streamEvent: (@Sendable (CodexHelperEvent) -> Void)? = nil
    ) -> [CodexHelperEvent] {
        let events = CodexHelperEventLog()
        let emit: @Sendable (CodexHelperEvent) -> Void = { event in
            events.append(event)
            streamEvent?(event)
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
            process.environment = codexEnvironment()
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

            let outputStreamer = CodexProcessOutputStreamer(taskID: request.taskID, emit: emit)
            let errorStreamer = CodexProcessOutputStreamer(taskID: request.taskID, prefix: "stderr", emit: emit)
            outputStreamer.start(reading: outputPipe.fileHandleForReading)
            errorStreamer.start(reading: errorPipe.fileHandleForReading)

            register(process, taskID: request.taskID)
            defer { unregisterProcess(taskID: request.taskID) }

            let deadline = Date().addingTimeInterval(max(1, request.timeoutSeconds))
            var heartbeat = 1
            var nextHeartbeatAt = Date().addingTimeInterval(15)
            while process.isRunning && Date() < deadline {
                if shouldCancel() || isCancellationRequested(taskID: request.taskID) {
                    markCancellationRequested(taskID: request.taskID)
                    terminateProcess(process)
                    break
                }
                if Date() >= nextHeartbeatAt {
                    emit(CodexHelperEvent(
                        kind: .output,
                        taskID: request.taskID,
                        message: "Codex CLI still running in \(workspace) (\(heartbeat * 15)s elapsed).",
                        exitCode: nil
                    ))
                    heartbeat += 1
                    nextHeartbeatAt = Date().addingTimeInterval(15)
                }
                Thread.sleep(forTimeInterval: 0.2)
            }

            if isCancellationRequested(taskID: request.taskID) {
                outputStreamer.waitUntilFinished()
                errorStreamer.waitUntilFinished()
                throw CodexMacHelperError.cancelled
            }

            if process.isRunning {
                terminateProcess(process)
                outputStreamer.waitUntilFinished()
                errorStreamer.waitUntilFinished()
                throw CodexMacHelperError.timedOut(request.timeoutSeconds)
            }

            outputStreamer.waitUntilFinished()
            errorStreamer.waitUntilFinished()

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
            emit(CodexHelperEvent(
                kind: .error,
                taskID: request.taskID,
                message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription,
                exitCode: nil
            ))
        }

        return events.snapshot()
    }

    func cancel(taskID: String) -> Bool {
        processLock.lock()
        let process = runningProcesses[taskID]
        if process?.isRunning == true {
            cancelledTaskIDs.insert(taskID)
        }
        processLock.unlock()

        guard process?.isRunning == true else { return false }
        process?.terminate()
        return true
    }

    private func terminateProcess(_ process: Process, gracePeriod: TimeInterval = 2) {
        guard process.isRunning else { return }
        process.terminate()

        let deadline = Date().addingTimeInterval(gracePeriod)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }

        guard process.isRunning else { return }
        kill(process.processIdentifier, SIGKILL)

        let killDeadline = Date().addingTimeInterval(1)
        while process.isRunning && Date() < killDeadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
    }

    private func register(_ process: Process, taskID: String) {
        processLock.lock()
        cancelledTaskIDs.remove(taskID)
        runningProcesses[taskID] = process
        processLock.unlock()
    }

    private func unregisterProcess(taskID: String) {
        processLock.lock()
        runningProcesses[taskID] = nil
        cancelledTaskIDs.remove(taskID)
        processLock.unlock()
    }

    private func markCancellationRequested(taskID: String) {
        processLock.lock()
        cancelledTaskIDs.insert(taskID)
        processLock.unlock()
    }

    private func isCancellationRequested(taskID: String) -> Bool {
        processLock.lock()
        defer { processLock.unlock() }
        return cancelledTaskIDs.contains(taskID)
    }

    private func encodeEvents(_ events: [CodexHelperEvent]) -> Data {
        let lines = events.compactMap { event -> String? in
            guard let data = try? encoder.encode(event) else { return nil }
            return String(data: data, encoding: .utf8)
        }
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    private func validate(_ request: CodexHelperExecutionRequest) throws -> String {
        try request.validatedWorkspacePath()
    }

    private func codexEnvironment() -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = codexExecutionPath

        let userName = NSUserName()
        if environment["HOME"]?.isEmpty ?? true {
            environment["HOME"] = FileManager.default.homeDirectoryForCurrentUser.path
        }
        if environment["USER"]?.isEmpty ?? true {
            environment["USER"] = userName
        }
        if environment["LOGNAME"]?.isEmpty ?? true {
            environment["LOGNAME"] = userName
        }

        return environment
    }

    private func trimForEvent(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 4_000 else { return trimmed }
        return "\(trimmed.prefix(4_000))\n... output truncated ..."
    }
}

private final class BackgroundCloudAgent {
    private static let pollInterval: Duration = .seconds(30)
    private static let heartbeatInterval: TimeInterval = 60
    private static let staleRunningTaskAge = CodexHelperProtocol.staleRunningTaskRecoverySeconds

    private let runner: CodexHelperRunner
    private let container = CKContainer(identifier: BackgroundCloudSchema.containerIdentifier)
    private lazy var database = container.privateCloudDatabase
    private var isHandlingTaskIDs: Set<String> = []
    private var didPrepareCloudKit = false
    private var didBackfillRelayIndex = false
    private var lastHeartbeatAt: Date?
    private var nextCloudKitPollAllowedAt: Date?
    private var cachedRecordsByType: [String: [CKRecord.ID: CKRecord]] = [:]
    private var zoneChangeToken: CKServerChangeToken?

    init(runner: CodexHelperRunner) {
        self.runner = runner
    }

    func run() async {
        writeRuntimeStatus(state: "starting", message: "Background helper started.")
        while !Task.isCancelled {
            await tick()
            try? await Task.sleep(for: Self.pollInterval)
        }
    }

    private func tick() async {
        do {
            if let nextCloudKitPollAllowedAt, Date() < nextCloudKitPollAllowedAt {
                let waitDescription = cloudKitBackoffWaitDescription(until: nextCloudKitPollAllowedAt)
                writeRuntimeStatus(
                    state: "backoff",
                    message: "CloudKit polling paused for \(waitDescription).",
                    nextCloudKitPollAllowedAt: nextCloudKitPollAllowedAt
                )
                NSLog(
                    "CodexMacHelper CloudKit polling paused for %@ until %@",
                    waitDescription,
                    nextCloudKitPollAllowedAt.formatted(date: .omitted, time: .shortened)
                )
                return
            }
            nextCloudKitPollAllowedAt = nil

            let configuration = try CodexBackgroundAgentConfiguration.load()
            guard configuration.schemaVersion == CodexHelperProtocol.schemaVersion else {
                throw BackgroundAgentError.invalidConfiguration
            }

            writeRuntimeStatus(state: "polling", message: "Refreshing CloudKit relay records.", configuration: configuration)
            try await prepareCloudKitIfNeeded()
            try await heartbeatIfNeeded(configuration)
            let fetchedTasks = try await fetchTasks()
                .filter { task in
                    task.targetDeviceID == configuration.deviceID
                }
            try await backfillRelayIndexFromCacheIfNeeded()

            try await recoverStaleRunningTasks(fetchedTasks)

            let tasks = fetchedTasks
                .filter { task in
                    task.status == "queued" || task.status == "needsApproval"
                }
                .sorted { $0.createdAt < $1.createdAt }

            if tasks.isEmpty {
                writeRuntimeStatus(state: "idle", message: "No queued tasks for this Mac.", configuration: configuration)
            } else {
                writeRuntimeStatus(
                    state: "handling",
                    message: "Handling \(tasks.count) queued task\(tasks.count == 1 ? "" : "s").",
                    configuration: configuration
                )
            }

            for task in tasks where !isHandlingTaskIDs.contains(task.id) {
                isHandlingTaskIDs.insert(task.id)
                await handle(task, configuration: configuration)
                isHandlingTaskIDs.remove(task.id)
            }
            if !tasks.isEmpty {
                writeRuntimeStatus(state: "idle", message: "Finished queued task sweep.", configuration: configuration)
            }
        } catch CocoaError.fileReadNoSuchFile {
            writeRuntimeStatus(state: "waiting", message: "Waiting for Companion settings.")
            return
        } catch {
            let retryAt = recordCloudKitBackoffIfNeeded(for: error)
            writeRuntimeStatus(
                state: retryAt == nil ? "error" : "backoff",
                message: retryAt.map { "CloudKit polling paused for \(cloudKitBackoffWaitDescription(until: $0))." } ?? "Background polling failed: \(error.localizedDescription)",
                nextCloudKitPollAllowedAt: retryAt
            )
            NSLog("CodexMacHelper background polling failed: %@", error.localizedDescription)
        }
    }

    private func writeRuntimeStatus(
        state: String,
        message: String,
        configuration: CodexBackgroundAgentConfiguration? = nil,
        nextCloudKitPollAllowedAt: Date? = nil,
        activeTask: BackgroundTask? = nil
    ) {
        let status = CodexBackgroundAgentStatus(
            schemaVersion: CodexHelperProtocol.schemaVersion,
            updatedAt: Date(),
            state: state,
            message: message,
            deviceID: configuration?.deviceID,
            deviceName: configuration?.deviceName,
            nextCloudKitPollAllowedAt: nextCloudKitPollAllowedAt ?? self.nextCloudKitPollAllowedAt,
            activeTaskID: activeTask?.id,
            activeTaskPrompt: activeTask.map { taskSummary($0) }
        )
        do {
            try status.save()
        } catch {
            NSLog("CodexMacHelper could not write runtime status: %@", error.localizedDescription)
        }
    }

    private func taskSummary(_ task: BackgroundTask) -> String {
        let trimmed = task.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 120 else { return trimmed }
        return "\(trimmed.prefix(120))..."
    }

    private func recoverStaleRunningTasks(_ tasks: [BackgroundTask]) async throws {
        let cutoff = Date().addingTimeInterval(-Self.staleRunningTaskAge)
        let staleTasks = tasks
            .filter { task in
                task.status == "running" && task.updatedAt < cutoff && !isHandlingTaskIDs.contains(task.id)
            }
            .sorted { $0.updatedAt < $1.updatedAt }

        for task in staleTasks {
            do {
                try await appendEvent(
                    taskID: task.id,
                    kind: "error",
                    message: "Background helper marked this task failed after it was left running for more than \(Int(Self.staleRunningTaskAge / 60)) minutes."
                )
            } catch {
                NSLog("CodexMacHelper could not append stale-task event for %@: %@", task.id, error.localizedDescription)
            }
            _ = try await updateTaskStatus(taskID: task.id, status: "failed", onlyIfCurrent: ["running"])
        }
    }

    private func handle(_ task: BackgroundTask, configuration: CodexBackgroundAgentConfiguration) async {
        writeRuntimeStatus(state: "handling", message: "Checking task approval.", configuration: configuration, activeTask: task)
        do {
            if let approval = try await approval(for: task.id) {
                try await handle(task, approval: approval, configuration: configuration)
            } else {
                try validateConfigurationForApproval(task: task, configuration: configuration)
                let approval = try await createApprovalRequest(for: task, configuration: configuration)
                try await handle(task, approval: approval, configuration: configuration)
            }
        } catch {
            do {
                do {
                    _ = try await appendEvent(taskID: task.id, kind: "error", message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
                } catch {
                    NSLog("CodexMacHelper could not append error event for %@: %@", task.id, error.localizedDescription)
                }
                _ = try await updateTaskStatus(
                    taskID: task.id,
                    status: "failed",
                    onlyIfCurrent: ["queued", "needsApproval", "running"]
                )
                writeRuntimeStatus(state: "error", message: "Task failed: \(error.localizedDescription)", configuration: configuration, activeTask: task)
            } catch {
                return
            }
        }
    }

    private func handle(
        _ task: BackgroundTask,
        approval: BackgroundApproval,
        configuration: CodexBackgroundAgentConfiguration
    ) async throws {
        switch approval.status {
        case "pending":
            writeRuntimeStatus(state: "waiting", message: "Waiting for mobile approval.", configuration: configuration, activeTask: task)
            if task.status == "queued" {
                _ = try await updateTaskStatus(taskID: task.id, status: "needsApproval", onlyIfCurrent: ["queued"])
            }
        case "approved":
            writeRuntimeStatus(state: "running", message: "Running approved task.", configuration: configuration, activeTask: task)
            try await run(task, approval: approval, configuration: configuration)
        case "rejected":
            writeRuntimeStatus(state: "cancelled", message: "Mobile approval was rejected.", configuration: configuration, activeTask: task)
            _ = try? await appendEvent(taskID: task.id, kind: "status", message: "Approval was rejected on the mobile controller.")
            _ = try await updateTaskStatus(taskID: task.id, status: "cancelled", onlyIfCurrent: ["queued", "needsApproval"])
        default:
            break
        }
    }

    private func run(
        _ task: BackgroundTask,
        approval: BackgroundApproval,
        configuration: CodexBackgroundAgentConfiguration
    ) async throws {
        let didStart = try await updateTaskStatus(
            taskID: task.id,
            status: "running",
            onlyIfCurrent: ["queued", "needsApproval"]
        )
        guard didStart else { return }

        if approval.executionMode == "dryRun" {
            writeRuntimeStatus(state: "running", message: "Dry-run task is executing.", configuration: configuration, activeTask: task)
            try await appendEvent(taskID: task.id, kind: "log", message: "Background helper received prompt for workspace '\(task.workspaceAlias)'.")
            try await Task.sleep(for: .seconds(1))
            guard try await liveTaskStatus(taskID: task.id) == "running" else { return }
            try await appendEvent(taskID: task.id, kind: "log", message: "Dry-run executor is active in the LaunchAgent. No shell commands or file writes were performed.")
            _ = try await updateTaskStatus(taskID: task.id, status: "done", onlyIfCurrent: ["running"])
            return
        }

        let request = helperRequest(
            for: task,
            approval: approval,
            configuration: configuration,
            timeoutSeconds: CodexHelperProtocol.defaultExecutionTimeoutSeconds
        )
        _ = try request.validatedWorkspacePath()

        writeRuntimeStatus(state: "running", message: "Codex CLI is executing.", configuration: configuration, activeTask: task)
        try await appendEvent(
            taskID: task.id,
            kind: "log",
            message: "Background helper started Codex CLI in \(request.workspaceRoot) with \(sandboxTitle(request.sandboxMode)) sandbox."
        )
        try await appendEvent(
            taskID: task.id,
            kind: "log",
            message: "Waiting for codex exec to finish. This run will time out after \(Int(request.timeoutSeconds / 60)) minutes if the helper does not return."
        )

        let cancellationFlag = CodexTaskCancellationFlag()
        let cancellationWatcher = BackgroundTaskCancellationWatcher(taskID: task.id)
        let taskID = task.id
        let cancellationMonitor = Task {
            while !Task.isCancelled && !cancellationFlag.isCancelled {
                do {
                    if try await cancellationWatcher.currentStatus() == "cancelled" {
                        cancellationFlag.cancel()
                        return
                    }
                } catch {
                    NSLog("CodexMacHelper cancellation poll failed for %@: %@", taskID, error.localizedDescription)
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
        defer {
            cancellationMonitor.cancel()
        }

        let didFinish = try await streamHelperEvents(
            task: task,
            request: request,
            cancellationFlag: cancellationFlag
        )
        guard didFinish else { return }

        _ = try await updateTaskStatus(taskID: task.id, status: "done", onlyIfCurrent: ["running"])
    }

    private func streamHelperEvents(
        task: BackgroundTask,
        request: CodexHelperExecutionRequest,
        cancellationFlag: CodexTaskCancellationFlag
    ) async throws -> Bool {
        let runner = runner
        let stream = AsyncStream<CodexHelperEvent> { continuation in
            Task.detached {
                _ = runner.run(
                    request: request,
                    shouldCancel: { cancellationFlag.isCancelled },
                    streamEvent: { helperEvent in
                        continuation.yield(helperEvent)
                    }
                )
                continuation.finish()
            }
        }

        var didFinish = false
        for await helperEvent in stream {
            switch helperEvent.kind {
            case .started, .output, .finished:
                try await appendEvent(taskID: task.id, kind: "log", message: helperEvent.message)
                if helperEvent.kind == .finished {
                    didFinish = true
                }
            case .error:
                if try await liveTaskStatus(taskID: task.id) == "cancelled" {
                    _ = try? await appendEvent(taskID: task.id, kind: "status", message: "Background helper stopped Codex after mobile cancellation.")
                } else {
                    do {
                        try await appendEvent(taskID: task.id, kind: "error", message: helperEvent.message)
                    } catch {
                        NSLog("CodexMacHelper could not append helper error event for %@: %@", task.id, error.localizedDescription)
                    }
                    _ = try await updateTaskStatus(taskID: task.id, status: "failed", onlyIfCurrent: ["running"])
                }
                return false
            }
        }

        if !didFinish {
            do {
                try await appendEvent(taskID: task.id, kind: "error", message: "Background helper stopped before reporting a final Codex result.")
            } catch {
                NSLog("CodexMacHelper could not append missing-result event for %@: %@", task.id, error.localizedDescription)
            }
            _ = try await updateTaskStatus(taskID: task.id, status: "failed", onlyIfCurrent: ["running"])
        }

        return didFinish
    }

    private func validateConfigurationForApproval(
        task: BackgroundTask,
        configuration: CodexBackgroundAgentConfiguration
    ) throws {
        guard configuration.executionMode == "codexCLI" else { return }
        let approval = BackgroundApproval(
            id: "approval-\(task.id)",
            taskID: task.id,
            command: "",
            riskLevel: "",
            status: "pending",
            executionMode: configuration.executionMode,
            codexPath: configuration.codexPath,
            workspaceRoot: configuration.workspaceRoot,
            sandboxMode: configuration.sandboxMode,
            createdAt: Date(),
            updatedAt: Date()
        )
        _ = try helperRequest(for: task, approval: approval, configuration: configuration, timeoutSeconds: 1)
            .validatedWorkspacePath()
    }

    private func helperRequest(
        for task: BackgroundTask,
        approval: BackgroundApproval,
        configuration: CodexBackgroundAgentConfiguration,
        timeoutSeconds: TimeInterval
    ) -> CodexHelperExecutionRequest {
        let workspaceRoot = normalizedPath(approval.workspaceRoot.isEmpty ? configuration.workspaceRoot : approval.workspaceRoot)
        let codexPath = normalizedCodexPath(approval.codexPath.isEmpty ? configuration.codexPath : approval.codexPath)
        let sandboxMode = approval.sandboxMode.isEmpty ? configuration.sandboxMode : approval.sandboxMode
        return CodexHelperExecutionRequest(
            schemaVersion: CodexHelperProtocol.schemaVersion,
            taskID: task.id,
            prompt: task.prompt,
            codexPath: codexPath,
            workspaceRoot: workspaceRoot,
            sandboxMode: sandboxMode.trimmingCharacters(in: .whitespacesAndNewlines),
            allowedWorkspaceRoots: [workspaceRoot],
            timeoutSeconds: timeoutSeconds
        )
    }

    private func normalizedPath(_ path: String) -> String {
        let trimmedPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty else { return "" }
        return URL(fileURLWithPath: trimmedPath)
            .standardizedFileURL
            .resolvingSymlinksInPath()
            .path
    }

    private func normalizedCodexPath(_ path: String) -> String {
        let trimmedPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty else { return "" }
        return URL(fileURLWithPath: trimmedPath)
            .standardizedFileURL
            .path
    }

    private func prepareCloudKit() async throws {
        _ = try? await database.save(CKRecordZone(zoneID: BackgroundCloudSchema.zoneID))
        let subscription = CKRecordZoneSubscription(
            zoneID: BackgroundCloudSchema.zoneID,
            subscriptionID: BackgroundCloudSchema.subscriptionID
        )
        let notificationInfo = CKSubscription.NotificationInfo()
        notificationInfo.shouldSendContentAvailable = true
        subscription.notificationInfo = notificationInfo
        _ = try? await database.save(subscription)
    }

    private func prepareCloudKitIfNeeded() async throws {
        guard !didPrepareCloudKit else { return }
        try await prepareCloudKit()
        didPrepareCloudKit = true
    }

    private func heartbeatIfNeeded(_ configuration: CodexBackgroundAgentConfiguration) async throws {
        let now = Date()
        if let lastHeartbeatAt, now.timeIntervalSince(lastHeartbeatAt) < Self.heartbeatInterval {
            return
        }

        try await upsertCurrentDevice(configuration)
        lastHeartbeatAt = now
    }

    private func upsertCurrentDevice(_ configuration: CodexBackgroundAgentConfiguration) async throws {
        let recordID = CKRecord.ID(recordName: configuration.deviceID, zoneID: BackgroundCloudSchema.zoneID)
        let record = try await existingRecord(recordID: recordID, recordType: BackgroundCloudSchema.RecordType.device)
        record[BackgroundCloudSchema.Field.name] = configuration.deviceName as CKRecordValue
        record[BackgroundCloudSchema.Field.role] = "macCompanion" as CKRecordValue
        record[BackgroundCloudSchema.Field.lastSeenAt] = Date() as CKRecordValue
        record[BackgroundCloudSchema.Field.capabilities] = ["task.poll.background", "task.execute.dry-run", "task.execute.codex-cli", "event.write"] as CKRecordValue
        cache(try await database.save(record))
        do {
            try await updateRelayIndex(deviceIDs: [configuration.deviceID])
        } catch {
            NSLog("CodexMacHelper could not index device %@: %@", configuration.deviceID, error.localizedDescription)
        }
    }

    private func createApprovalRequest(
        for task: BackgroundTask,
        configuration: CodexBackgroundAgentConfiguration
    ) async throws -> BackgroundApproval {
        let approvalID = "approval-\(task.id)"
        let recordID = CKRecord.ID(recordName: approvalID, zoneID: BackgroundCloudSchema.zoneID)
        let now = Date()
        let record = try await existingRecord(recordID: recordID, recordType: BackgroundCloudSchema.RecordType.approval)

        if record[BackgroundCloudSchema.Field.taskID] == nil {
            let command = approvalCommand(for: task, configuration: configuration)
            record[BackgroundCloudSchema.Field.taskID] = task.id as CKRecordValue
            record[BackgroundCloudSchema.Field.command] = command as CKRecordValue
            record[BackgroundCloudSchema.Field.riskLevel] = riskLevel(for: configuration) as CKRecordValue
            record[BackgroundCloudSchema.Field.status] = "pending" as CKRecordValue
            record[BackgroundCloudSchema.Field.executionMode] = configuration.executionMode as CKRecordValue
            record[BackgroundCloudSchema.Field.codexPath] = approvalCodexPath(for: configuration) as CKRecordValue
            record[BackgroundCloudSchema.Field.workspaceRoot] = approvalWorkspaceRoot(for: configuration) as CKRecordValue
            record[BackgroundCloudSchema.Field.sandboxMode] = approvalSandboxMode(for: configuration) as CKRecordValue
            record[BackgroundCloudSchema.Field.createdAt] = now as CKRecordValue
            record[BackgroundCloudSchema.Field.updatedAt] = now as CKRecordValue
            cache(try await database.save(record))
            do {
                try await updateRelayIndex(approvalIDs: [approvalID])
            } catch {
                NSLog("CodexMacHelper could not index approval %@: %@", approvalID, error.localizedDescription)
            }
            try await appendEvent(
                taskID: task.id,
                kind: "approvalRequest",
                message: "Background helper requested approval before executor access: \(command)"
            )
        }

        return try BackgroundApproval(record: record)
    }

    @discardableResult
    private func updateTaskStatus(taskID: String, status: String) async throws -> Bool {
        try await updateTaskStatusInternal(taskID: taskID, status: status, onlyIfCurrent: nil)
    }

    @discardableResult
    private func updateTaskStatus(taskID: String, status: String, onlyIfCurrent currentStatuses: Set<String>) async throws -> Bool {
        try await updateTaskStatusInternal(taskID: taskID, status: status, onlyIfCurrent: currentStatuses)
    }

    @discardableResult
    private func updateTaskStatusInternal(
        taskID: String,
        status: String,
        onlyIfCurrent currentStatuses: Set<String>?
    ) async throws -> Bool {
        let recordID = CKRecord.ID(recordName: taskID, zoneID: BackgroundCloudSchema.zoneID)
        let record = try await database.record(for: recordID)
        guard let savedRecord = try await saveTaskStatus(
            record,
            status: status,
            updatedAt: Date(),
            onlyIfCurrent: currentStatuses
        ) else {
            return false
        }

        cache(savedRecord)
        do {
            try await updateRelayIndex(taskIDs: [taskID])
        } catch {
            NSLog("CodexMacHelper could not index task %@: %@", taskID, error.localizedDescription)
        }
        do {
            try await appendEvent(taskID: taskID, kind: "status", message: "Status changed to \(statusTitle(status)).")
        } catch {
            NSLog("CodexMacHelper updated task %@ to %@ but could not append the status event: %@", taskID, status, error.localizedDescription)
        }
        return true
    }

    private func saveTaskStatus(
        _ record: CKRecord,
        status: String,
        updatedAt: Date,
        onlyIfCurrent currentStatuses: Set<String>?
    ) async throws -> CKRecord? {
        do {
            guard try applyTaskStatus(status, updatedAt: updatedAt, to: record, onlyIfCurrent: currentStatuses) else {
                cache(record)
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
                cache(serverRecord)
                return nil
            }
            return try await database.save(serverRecord)
        }
    }

    private func applyTaskStatus(
        _ status: String,
        updatedAt: Date,
        to record: CKRecord,
        onlyIfCurrent currentStatuses: Set<String>?
    ) throws -> Bool {
        if let currentStatuses {
            let currentStatus = try record.stringValue(BackgroundCloudSchema.Field.status)
            guard currentStatuses.contains(currentStatus) else {
                return false
            }
        }

        record[BackgroundCloudSchema.Field.status] = status as CKRecordValue
        record[BackgroundCloudSchema.Field.updatedAt] = updatedAt as CKRecordValue
        return true
    }

    private func updateRelayIndex(
        deviceIDs newDeviceIDs: [String] = [],
        taskIDs newTaskIDs: [String] = [],
        eventIDs newEventIDs: [String] = [],
        approvalIDs newApprovalIDs: [String] = []
    ) async throws {
        guard !newDeviceIDs.isEmpty || !newTaskIDs.isEmpty || !newEventIDs.isEmpty || !newApprovalIDs.isEmpty else {
            return
        }

        let recordID = CKRecord.ID(
            recordName: BackgroundCloudSchema.RecordName.deviceIndex,
            zoneID: BackgroundCloudSchema.zoneID
        )
        let record = try await existingRecord(
            recordID: recordID,
            recordType: BackgroundCloudSchema.RecordType.deviceIndex
        )
        let applyIndex: (CKRecord) -> Void = { record in
            if !newDeviceIDs.isEmpty {
                let existingIDs = record[BackgroundCloudSchema.Field.deviceIDs] as? [String] ?? []
                record[BackgroundCloudSchema.Field.deviceIDs] = Self.appendingUniqueIDs(newDeviceIDs, to: existingIDs) as CKRecordValue
            }
            if !newTaskIDs.isEmpty {
                let existingIDs = record[BackgroundCloudSchema.Field.taskIDs] as? [String] ?? []
                record[BackgroundCloudSchema.Field.taskIDs] = Self.appendingUniqueIDs(newTaskIDs, to: existingIDs) as CKRecordValue
            }
            if !newEventIDs.isEmpty {
                let existingIDs = record[BackgroundCloudSchema.Field.eventIDs] as? [String] ?? []
                record[BackgroundCloudSchema.Field.eventIDs] = Self.appendingUniqueIDs(newEventIDs, to: existingIDs) as CKRecordValue
            }
            if !newApprovalIDs.isEmpty {
                let existingIDs = record[BackgroundCloudSchema.Field.approvalIDs] as? [String] ?? []
                record[BackgroundCloudSchema.Field.approvalIDs] = Self.appendingUniqueIDs(newApprovalIDs, to: existingIDs) as CKRecordValue
            }
            record[BackgroundCloudSchema.Field.updatedAt] = Date() as CKRecordValue
        }
        applyIndex(record)
        cache(try await saveRecordHandlingServerChange(record, applying: applyIndex))
    }

    private func saveRecordHandlingServerChange(
        _ record: CKRecord,
        applying apply: (CKRecord) -> Void
    ) async throws -> CKRecord {
        do {
            return try await database.save(record)
        } catch {
            guard let cloudError = error as? CKError,
                  cloudError.code == .serverRecordChanged,
                  let serverRecord = cloudError.userInfo[CKRecordChangedErrorServerRecordKey] as? CKRecord else {
                throw error
            }
            apply(serverRecord)
            return try await database.save(serverRecord)
        }
    }

    private static func appendingUniqueIDs(_ newIDs: [String], to existingIDs: [String]) -> [String] {
        var mergedIDs: [String] = []
        var seenIDs = Set<String>()

        for id in existingIDs + newIDs where seenIDs.insert(id).inserted {
            mergedIDs.append(id)
        }

        return mergedIDs
    }

    private func backfillRelayIndexFromCacheIfNeeded() async throws {
        guard !didBackfillRelayIndex else { return }
        didBackfillRelayIndex = true

        try await updateRelayIndex(
            deviceIDs: cachedRecordNames(for: BackgroundCloudSchema.RecordType.device),
            taskIDs: cachedRecordNames(for: BackgroundCloudSchema.RecordType.task),
            eventIDs: cachedRecordNames(for: BackgroundCloudSchema.RecordType.taskEvent),
            approvalIDs: cachedRecordNames(for: BackgroundCloudSchema.RecordType.approval)
        )
    }

    @discardableResult
    private func appendEvent(taskID: String, kind: String, message: String) async throws -> CKRecord {
        let events = try await fetchEvents()
        let nextSequence = ((events.filter { ($0[BackgroundCloudSchema.Field.taskID] as? String) == taskID }
            .compactMap { $0[BackgroundCloudSchema.Field.sequence] as? Int }
            .max()) ?? 0) + 1
        let record = CKRecord(
            recordType: BackgroundCloudSchema.RecordType.taskEvent,
            recordID: CKRecord.ID(recordName: UUID().uuidString, zoneID: BackgroundCloudSchema.zoneID)
        )
        record[BackgroundCloudSchema.Field.taskID] = taskID as CKRecordValue
        record[BackgroundCloudSchema.Field.sequence] = nextSequence as CKRecordValue
        record[BackgroundCloudSchema.Field.kind] = kind as CKRecordValue
        record[BackgroundCloudSchema.Field.message] = message as CKRecordValue
        record[BackgroundCloudSchema.Field.createdAt] = Date() as CKRecordValue
        let savedRecord = try await database.save(record)
        cache(savedRecord)
        do {
            try await updateRelayIndex(eventIDs: [savedRecord.recordID.recordName])
        } catch {
            NSLog("CodexMacHelper could not index event %@: %@", savedRecord.recordID.recordName, error.localizedDescription)
        }
        return savedRecord
    }

    private func approval(for taskID: String) async throws -> BackgroundApproval? {
        let recordID = CKRecord.ID(recordName: "approval-\(taskID)", zoneID: BackgroundCloudSchema.zoneID)
        do {
            let record = try await database.record(for: recordID)
            return try BackgroundApproval(record: record)
        } catch {
            if let cloudError = error as? CKError, cloudError.code == .unknownItem {
                return nil
            }
            throw error
        }
    }

    private func fetchTasks() async throws -> [BackgroundTask] {
        try await fetchRecords(recordType: BackgroundCloudSchema.RecordType.task).compactMap { try? BackgroundTask(record: $0) }
    }

    private func fetchEvents() async throws -> [CKRecord] {
        try await fetchRecords(recordType: BackgroundCloudSchema.RecordType.taskEvent)
    }

    private func liveTaskStatus(taskID: String) async throws -> String? {
        let recordID = CKRecord.ID(recordName: taskID, zoneID: BackgroundCloudSchema.zoneID)
        do {
            let record = try await database.record(for: recordID)
            return try record.stringValue(BackgroundCloudSchema.Field.status)
        } catch {
            if let cloudError = error as? CKError, cloudError.code == .unknownItem {
                return nil
            }
            throw error
        }
    }

    private func fetchRecords(recordType: String) async throws -> [CKRecord] {
        try await refreshRecordCache()
        guard let records = cachedRecordsByType[recordType]?.values else { return [] }
        return Array(records)
    }

    private func refreshRecordCache() async throws {
        do {
            try await refreshRecordCacheUsingCurrentToken()
        } catch {
            guard isChangeTokenExpired(error) else { throw error }
            resetRecordCache()
            try await refreshRecordCacheUsingCurrentToken()
        }
    }

    private func refreshRecordCacheUsingCurrentToken() async throws {
        var nextChangeToken = zoneChangeToken
        var moreComing = true

        while moreComing {
            let page = try await database.recordZoneChanges(
                inZoneWith: BackgroundCloudSchema.zoneID,
                since: nextChangeToken,
                desiredKeys: nil,
                resultsLimit: 200
            )

            for result in page.modificationResultsByID {
                guard let modification = try? result.value.get() else { continue }
                cache(modification.record)
            }

            for deletion in page.deletions {
                cachedRecordsByType[deletion.recordType]?[deletion.recordID] = nil
            }

            nextChangeToken = page.changeToken
            moreComing = page.moreComing
        }

        zoneChangeToken = nextChangeToken
    }

    private func resetRecordCache() {
        cachedRecordsByType = [:]
        zoneChangeToken = nil
    }

    @discardableResult
    private func recordCloudKitBackoffIfNeeded(for error: any Error) -> Date? {
        guard let retryAfterSeconds = cloudKitRetryAfterSeconds(for: error) else { return nil }
        let retryAt = Date().addingTimeInterval(retryAfterSeconds)
        nextCloudKitPollAllowedAt = retryAt
        NSLog(
            "CodexMacHelper CloudKit throttled; polling paused for %@ until %@",
            cloudKitBackoffWaitDescription(until: retryAt),
            retryAt.formatted(date: .omitted, time: .shortened)
        )
        return retryAt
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

    private func isChangeTokenExpired(_ error: Error) -> Bool {
        guard let cloudError = error as? CKError else { return false }
        return cloudError.code == .changeTokenExpired
    }

    private func cache(_ record: CKRecord) {
        cachedRecordsByType[record.recordType, default: [:]][record.recordID] = record
    }

    private func cachedRecordNames(for recordType: String) -> [String] {
        guard let records = cachedRecordsByType[recordType] else { return [] }
        return records.keys.map(\.recordName)
    }

    private func existingRecord(recordID: CKRecord.ID, recordType: String) async throws -> CKRecord {
        do {
            return try await database.record(for: recordID)
        } catch {
            if let cloudError = error as? CKError, cloudError.code == .unknownItem {
                return CKRecord(recordType: recordType, recordID: recordID)
            }
            throw error
        }
    }

    private func approvalCommand(for task: BackgroundTask, configuration: CodexBackgroundAgentConfiguration) -> String {
        if configuration.executionMode == "dryRun" {
            return "Run the background dry-run executor for workspace alias '\(task.workspaceAlias)'. No shell commands or file writes will be performed."
        }
        return "Run `codex exec` at \(approvalCodexPath(for: configuration)) in \(approvalWorkspaceRoot(for: configuration)) using \(sandboxTitle(approvalSandboxMode(for: configuration))) sandbox."
    }

    private func riskLevel(for configuration: CodexBackgroundAgentConfiguration) -> String {
        if configuration.executionMode == "dryRun" {
            return "low"
        }
        return approvalSandboxMode(for: configuration) == "read-only" ? "medium" : "high"
    }

    private func approvalCodexPath(for configuration: CodexBackgroundAgentConfiguration) -> String {
        guard configuration.executionMode == "codexCLI" else { return configuration.codexPath }
        return normalizedCodexPath(configuration.codexPath)
    }

    private func approvalWorkspaceRoot(for configuration: CodexBackgroundAgentConfiguration) -> String {
        guard configuration.executionMode == "codexCLI" else { return configuration.workspaceRoot }
        return normalizedPath(configuration.workspaceRoot)
    }

    private func approvalSandboxMode(for configuration: CodexBackgroundAgentConfiguration) -> String {
        configuration.sandboxMode.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func sandboxTitle(_ sandbox: String) -> String {
        switch sandbox {
        case "read-only": "Read Only"
        case "workspace-write": "Workspace Write"
        default: sandbox
        }
    }

    private func statusTitle(_ status: String) -> String {
        switch status {
        case "queued": "Queued"
        case "running": "Running"
        case "needsApproval": "Needs Approval"
        case "done": "Done"
        case "failed": "Failed"
        case "cancelled": "Cancelled"
        default: status
        }
    }
}

private final class CodexMacHelperXPCService: NSObject, CodexMacHelperXPCProtocol {
    private let runner: CodexHelperRunner

    init(runner: CodexHelperRunner) {
        self.runner = runner
    }

    func execute(_ requestData: Data, withReply reply: @escaping (Data) -> Void) {
        reply(runner.run(requestData: requestData))
    }

    func cancelTask(_ taskID: String, withReply reply: @escaping (Bool) -> Void) {
        reply(runner.cancel(taskID: taskID))
    }
}

private final class CodexMacHelperListenerDelegate: NSObject, NSXPCListenerDelegate {
    private let service: CodexMacHelperXPCService

    init(runner: CodexHelperRunner) {
        self.service = CodexMacHelperXPCService(runner: runner)
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        newConnection.setCodeSigningRequirement(allowedXPCClientRequirement)
        newConnection.exportedInterface = NSXPCInterface(with: CodexMacHelperXPCProtocol.self)
        newConnection.exportedObject = service
        newConnection.resume()
        NSLog(
            "CodexMacHelper accepted XPC connection from pid %d requiring %@ signed by team %@.",
            newConnection.processIdentifier,
            allowedXPCClientBundleIdentifier,
            allowedXPCClientTeamIdentifier
        )
        return true
    }
}

private extension BackgroundTask {
    init(record: CKRecord) throws {
        self.init(
            id: record.recordID.recordName,
            targetDeviceID: try record.stringValue(BackgroundCloudSchema.Field.targetDeviceID),
            workspaceAlias: try record.stringValue(BackgroundCloudSchema.Field.workspaceAlias),
            prompt: try record.stringValue(BackgroundCloudSchema.Field.prompt),
            status: try record.stringValue(BackgroundCloudSchema.Field.status),
            createdAt: try record.dateValue(BackgroundCloudSchema.Field.createdAt),
            updatedAt: try record.dateValue(BackgroundCloudSchema.Field.updatedAt)
        )
    }
}

private extension BackgroundApproval {
    init(record: CKRecord) throws {
        self.init(
            id: record.recordID.recordName,
            taskID: try record.stringValue(BackgroundCloudSchema.Field.taskID),
            command: try record.stringValue(BackgroundCloudSchema.Field.command),
            riskLevel: try record.stringValue(BackgroundCloudSchema.Field.riskLevel),
            status: try record.stringValue(BackgroundCloudSchema.Field.status),
            executionMode: record.optionalStringValue(BackgroundCloudSchema.Field.executionMode) ?? "dryRun",
            codexPath: record.optionalStringValue(BackgroundCloudSchema.Field.codexPath) ?? "",
            workspaceRoot: record.optionalStringValue(BackgroundCloudSchema.Field.workspaceRoot) ?? "",
            sandboxMode: record.optionalStringValue(BackgroundCloudSchema.Field.sandboxMode) ?? "read-only",
            createdAt: try record.dateValue(BackgroundCloudSchema.Field.createdAt),
            updatedAt: try record.dateValue(BackgroundCloudSchema.Field.updatedAt)
        )
    }
}

private extension CKRecord {
    func stringValue(_ key: String) throws -> String {
        guard let value = self[key] as? String else {
            throw BackgroundAgentError.cloudRecordMissing(key)
        }
        return value
    }

    func optionalStringValue(_ key: String) -> String? {
        self[key] as? String
    }

    func dateValue(_ key: String) throws -> Date {
        guard let value = self[key] as? Date else {
            throw BackgroundAgentError.cloudRecordMissing(key)
        }
        return value
    }
}

private func runOnce() {
    let input = FileHandle.standardInput.readDataToEndOfFile()
    let output = CodexHelperRunner().run(requestData: input)
    FileHandle.standardOutput.write(output)
}

private func runService() {
    Task {
        await BackgroundCloudAgent(runner: CodexHelperRunner()).run()
    }

    let listener = NSXPCListener(machServiceName: machServiceName)
    let delegate = CodexMacHelperListenerDelegate(runner: CodexHelperRunner())
    listener.delegate = delegate
    listener.resume()
    RunLoop.main.run()
}

if CommandLine.arguments.contains("--run-once") {
    runOnce()
} else {
    runService()
}
