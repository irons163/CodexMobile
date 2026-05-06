import Foundation
import Observation
import ServiceManagement

enum CodexHelperServiceDefinition {
    static let plistName = "com.phil.CodexMacHelper.plist"
    static let machServiceName = "com.phil.CodexMacHelper"
}

enum CodexHelperServiceState: Equatable {
    case notRegistered
    case enabled
    case requiresApproval
    case bundledNeedsRegister
    case notFound
    case unknown

    var title: String {
        switch self {
        case .notRegistered:
            "Not Registered"
        case .enabled:
            "Enabled"
        case .requiresApproval:
            "Requires Approval"
        case .bundledNeedsRegister:
            "Bundled, Needs Register"
        case .notFound:
            "Not Found"
        case .unknown:
            "Unknown"
        }
    }
}

@MainActor
@Observable
final class CodexHelperServiceController {
    private let service = SMAppService.agent(plistName: CodexHelperServiceDefinition.plistName)

    private(set) var state = CodexHelperServiceState.unknown
    private(set) var statusText = "Unknown"
    private(set) var statusDetail: String?
    private(set) var lastMessage: String?

    init() {
        refresh()
    }

    func refresh() {
        let status = service.status
        let plistExists = Self.bundledPlistExists()
        let state = Self.describeState(status, bundledPlistExists: plistExists)
        self.state = state
        statusText = state.title
        statusDetail = Self.detail(for: state)
    }

    func register() {
        do {
            try service.register()
            lastMessage = "Helper registration requested. macOS may require approval in System Settings > General > Login Items."
        } catch {
            lastMessage = error.localizedDescription
        }
        refresh()
    }

    func unregister() {
        do {
            try service.unregister()
            lastMessage = "Helper unregistered."
        } catch {
            lastMessage = error.localizedDescription
        }
        refresh()
    }

    private static func bundledPlistExists() -> Bool {
        let plistURL = Bundle.main.bundleURL
            .appendingPathComponent("Contents")
            .appendingPathComponent("Library")
            .appendingPathComponent("LaunchAgents")
            .appendingPathComponent(CodexHelperServiceDefinition.plistName)
        return FileManager.default.fileExists(atPath: plistURL.path)
    }

    private static func describeState(_ status: SMAppService.Status, bundledPlistExists: Bool) -> CodexHelperServiceState {
        switch status {
        case .notRegistered:
            .notRegistered
        case .enabled:
            .enabled
        case .requiresApproval:
            .requiresApproval
        case .notFound:
            bundledPlistExists ? .bundledNeedsRegister : .notFound
        @unknown default:
            .unknown
        }
    }

    private static func detail(for state: CodexHelperServiceState) -> String? {
        switch state {
        case .bundledNeedsRegister:
            "The LaunchAgent plist is inside the app bundle, but macOS has not registered this helper yet."
        case .notFound:
            "The bundled LaunchAgent plist is missing from Contents/Library/LaunchAgents."
        case .requiresApproval:
            "Approve the helper in System Settings > General > Login Items."
        default:
            nil
        }
    }
}

private final class XPCReplyBox<Response: Sendable>: @unchecked Sendable {
    private let continuation: CheckedContinuation<Response, any Error>
    private let connection: NSXPCConnection
    private let lock = NSLock()
    private var didResume = false

    init(continuation: CheckedContinuation<Response, any Error>, connection: NSXPCConnection) {
        self.continuation = continuation
        self.connection = connection
    }

    func resume(_ result: Result<Response, any Error>) {
        lock.lock()
        if didResume {
            lock.unlock()
            return
        }
        didResume = true
        lock.unlock()

        connection.invalidate()
        switch result {
        case .success(let response):
            continuation.resume(returning: response)
        case .failure(let error):
            continuation.resume(throwing: error)
        }
    }
}

struct CodexHelperClient {
    private static let cancellationTimeoutSeconds: TimeInterval = 10
    private static let helperReplyGraceSeconds: TimeInterval = 10

    var machServiceName = CodexHelperServiceDefinition.machServiceName

    func execute(_ request: CodexHelperExecutionRequest) async throws -> [CodexHelperEvent] {
        let requestData = try JSONEncoder().encode(request)
        let responseData = try await send(
            requestData,
            timeoutSeconds: request.timeoutSeconds + Self.helperReplyGraceSeconds
        )
        return try decodeEvents(from: responseData)
    }

    func cancelTask(_ taskID: String) async throws -> Bool {
        try await sendCancellation(taskID, timeoutSeconds: Self.cancellationTimeoutSeconds)
    }

    private func sendCancellation(_ taskID: String, timeoutSeconds: TimeInterval) async throws -> Bool {
        try await withCheckedThrowingContinuation { continuation in
            let connection = NSXPCConnection(machServiceName: machServiceName, options: [])
            connection.remoteObjectInterface = NSXPCInterface(with: CodexMacHelperXPCProtocol.self)
            let replyBox = XPCReplyBox(continuation: continuation, connection: connection)

            Task {
                try? await Task.sleep(nanoseconds: timeoutNanoseconds(timeoutSeconds))
                guard !Task.isCancelled else { return }
                replyBox.resume(.failure(CodexHelperClientError.timedOut(timeoutSeconds)))
            }

            connection.invalidationHandler = {
                replyBox.resume(.failure(CodexHelperClientError.connectionInvalidated))
            }
            connection.interruptionHandler = {
                replyBox.resume(.failure(CodexHelperClientError.connectionInterrupted))
            }

            connection.resume()

            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ error in
                replyBox.resume(.failure(error))
            }) as? CodexMacHelperXPCProtocol else {
                replyBox.resume(.failure(CodexHelperClientError.proxyUnavailable))
                return
            }

            proxy.cancelTask(taskID) { didCancel in
                replyBox.resume(.success(didCancel))
            }
        }
    }

    private func send(_ requestData: Data, timeoutSeconds: TimeInterval) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let connection = NSXPCConnection(machServiceName: machServiceName, options: [])
            connection.remoteObjectInterface = NSXPCInterface(with: CodexMacHelperXPCProtocol.self)
            let replyBox = XPCReplyBox(continuation: continuation, connection: connection)

            Task {
                try? await Task.sleep(nanoseconds: timeoutNanoseconds(timeoutSeconds))
                guard !Task.isCancelled else { return }
                replyBox.resume(.failure(CodexHelperClientError.timedOut(timeoutSeconds)))
            }

            connection.invalidationHandler = {
                replyBox.resume(.failure(CodexHelperClientError.connectionInvalidated))
            }
            connection.interruptionHandler = {
                replyBox.resume(.failure(CodexHelperClientError.connectionInterrupted))
            }

            connection.resume()

            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ error in
                replyBox.resume(.failure(error))
            }) as? CodexMacHelperXPCProtocol else {
                replyBox.resume(.failure(CodexHelperClientError.proxyUnavailable))
                return
            }

            proxy.execute(requestData) { responseData in
                replyBox.resume(.success(responseData))
            }
        }
    }

    private func timeoutNanoseconds(_ seconds: TimeInterval) -> UInt64 {
        let timeoutSeconds = max(1, seconds)
        return UInt64(timeoutSeconds * 1_000_000_000)
    }

    private func decodeEvents(from data: Data) throws -> [CodexHelperEvent] {
        let text = String(data: data, encoding: .utf8) ?? ""
        return try text
            .split(separator: "\n")
            .map { line in
                guard let lineData = String(line).data(using: .utf8) else {
                    throw CodexHelperClientError.invalidResponse
                }
                return try JSONDecoder().decode(CodexHelperEvent.self, from: lineData)
            }
    }
}

enum CodexHelperClientError: Error, LocalizedError {
    case connectionInvalidated
    case connectionInterrupted
    case proxyUnavailable
    case invalidResponse
    case timedOut(TimeInterval)

    var errorDescription: String? {
        switch self {
        case .connectionInvalidated:
            "Could not connect to Codex helper. Register the helper first, then approve it in System Settings if prompted."
        case .connectionInterrupted:
            "Codex helper connection was interrupted."
        case .proxyUnavailable:
            "Codex helper XPC proxy is unavailable."
        case .invalidResponse:
            "Codex helper returned an invalid response."
        case .timedOut(let seconds):
            "Timed out waiting for Codex helper after \(Int(seconds)) seconds."
        }
    }
}
