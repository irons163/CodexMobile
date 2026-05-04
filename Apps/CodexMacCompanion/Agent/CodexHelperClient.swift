import Foundation
import Observation
import ServiceManagement

enum CodexHelperServiceDefinition {
    static let plistName = "com.phil.CodexMacHelper.plist"
    static let machServiceName = "com.phil.CodexMacHelper"
}

@MainActor
@Observable
final class CodexHelperServiceController {
    private let service = SMAppService.agent(plistName: CodexHelperServiceDefinition.plistName)

    private(set) var statusText = "Unknown"
    private(set) var statusDetail: String?
    private(set) var lastMessage: String?

    init() {
        refresh()
    }

    func refresh() {
        let status = service.status
        let plistExists = Self.bundledPlistExists()
        statusText = Self.describe(status, bundledPlistExists: plistExists)
        statusDetail = Self.detail(for: status, bundledPlistExists: plistExists)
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

    private static func describe(_ status: SMAppService.Status, bundledPlistExists: Bool) -> String {
        switch status {
        case .notRegistered:
            "Not Registered"
        case .enabled:
            "Enabled"
        case .requiresApproval:
            "Requires Approval"
        case .notFound:
            bundledPlistExists ? "Bundled, Needs Register" : "Not Found"
        @unknown default:
            "Unknown"
        }
    }

    private static func detail(for status: SMAppService.Status, bundledPlistExists: Bool) -> String? {
        switch status {
        case .notFound where bundledPlistExists:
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

struct CodexHelperClient {
    var machServiceName = CodexHelperServiceDefinition.machServiceName

    func execute(_ request: CodexHelperExecutionRequest) async throws -> [CodexHelperEvent] {
        let requestData = try JSONEncoder().encode(request)
        let responseData = try await send(requestData)
        return try decodeEvents(from: responseData)
    }

    func cancelTask(_ taskID: String) async throws -> Bool {
        try await withCheckedThrowingContinuation { continuation in
            let connection = NSXPCConnection(machServiceName: machServiceName, options: [])
            connection.remoteObjectInterface = NSXPCInterface(with: CodexMacHelperXPCProtocol.self)

            var didResume = false
            func resumeOnce(_ result: Result<Bool, Error>) {
                guard !didResume else { return }
                didResume = true
                connection.invalidate()
                continuation.resume(with: result)
            }

            connection.invalidationHandler = {
                resumeOnce(.failure(CodexHelperClientError.connectionInvalidated))
            }
            connection.interruptionHandler = {
                resumeOnce(.failure(CodexHelperClientError.connectionInterrupted))
            }

            connection.resume()

            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ error in
                resumeOnce(.failure(error))
            }) as? CodexMacHelperXPCProtocol else {
                resumeOnce(.failure(CodexHelperClientError.proxyUnavailable))
                return
            }

            proxy.cancelTask(taskID) { didCancel in
                resumeOnce(.success(didCancel))
            }
        }
    }

    private func send(_ requestData: Data) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let connection = NSXPCConnection(machServiceName: machServiceName, options: [])
            connection.remoteObjectInterface = NSXPCInterface(with: CodexMacHelperXPCProtocol.self)

            var didResume = false
            func resumeOnce(_ result: Result<Data, Error>) {
                guard !didResume else { return }
                didResume = true
                connection.invalidate()
                continuation.resume(with: result)
            }

            connection.invalidationHandler = {
                resumeOnce(.failure(CodexHelperClientError.connectionInvalidated))
            }
            connection.interruptionHandler = {
                resumeOnce(.failure(CodexHelperClientError.connectionInterrupted))
            }

            connection.resume()

            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ error in
                resumeOnce(.failure(error))
            }) as? CodexMacHelperXPCProtocol else {
                resumeOnce(.failure(CodexHelperClientError.proxyUnavailable))
                return
            }

            proxy.execute(requestData) { responseData in
                resumeOnce(.success(responseData))
            }
        }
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
        }
    }
}
