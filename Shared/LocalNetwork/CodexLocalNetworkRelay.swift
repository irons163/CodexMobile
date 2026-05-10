import Foundation
import CryptoKit
@preconcurrency import Network
import Security

enum CodexLocalNetwork {
    static let schemaVersion = 2
    static let serviceType = "_codexmobile._tcp"
    static let servicePrefix = "Codex-"
    static let pairingCodeLength = 6
    private static let schemaTXTKey = "schema"
    private static let modeTXTKey = "mode"
    private static let sandboxTXTKey = "sandbox"
    private static let signedTXTKey = "signed"
    private static let localCLIKey = "localCLI"
    private static let historyTXTKey = "history"
    private static let transcriptTXTKey = "transcript"

    static func serviceName(deviceID: String) -> String {
        servicePrefix + deviceID
    }

    static func deviceID(fromServiceName name: String) -> String? {
        guard name.hasPrefix(servicePrefix) else { return nil }
        let id = String(name.dropFirst(servicePrefix.count))
        return id.isEmpty ? nil : id
    }

    static func makePairingCode() -> String {
        String(format: "%06d", Int.random(in: 0...999_999))
    }

    static func normalizedPairingCode(_ code: String) -> String {
        String(code.filter(\.isNumber).prefix(pairingCodeLength))
    }

    static func txtRecord(
        executionMode: CodexExecutionMode,
        sandboxMode: CodexCLISandboxMode,
        supportsLocalCLI: Bool,
        supportsHistorySync: Bool,
        supportsTranscriptSync: Bool
    ) -> NWTXTRecord {
        NWTXTRecord([
            schemaTXTKey: String(schemaVersion),
            modeTXTKey: executionMode.rawValue,
            sandboxTXTKey: sandboxMode.rawValue,
            signedTXTKey: "1",
            localCLIKey: supportsLocalCLI ? "1" : "0",
            historyTXTKey: supportsHistorySync ? "1" : "0",
            transcriptTXTKey: supportsTranscriptSync ? "1" : "0"
        ])
    }

    static func serviceMetadata(from metadata: NWBrowser.Result.Metadata) -> CodexLocalServiceMetadata? {
        guard case .bonjour(let txtRecord) = metadata else { return nil }
        let dictionary = txtRecord.dictionary
        return CodexLocalServiceMetadata(
            schemaVersion: dictionary[schemaTXTKey].flatMap(Int.init),
            executionMode: dictionary[modeTXTKey].flatMap(CodexExecutionMode.init(rawValue:)),
            sandboxMode: dictionary[sandboxTXTKey].flatMap(CodexCLISandboxMode.init(rawValue:)),
            supportsLocalCLI: dictionary[localCLIKey] == "1",
            supportsHistorySync: dictionary[historyTXTKey] == "1",
            supportsTranscriptSync: dictionary[transcriptTXTKey] == "1"
        )
    }
}

struct CodexLocalServiceMetadata: Hashable {
    var schemaVersion: Int?
    var executionMode: CodexExecutionMode?
    var sandboxMode: CodexCLISandboxMode?
    var supportsLocalCLI: Bool
    var supportsHistorySync: Bool
    var supportsTranscriptSync: Bool
}

enum CodexLocalPairingStore {
    private static let prefix = "CodexLocalPairing.code."
    private static let trustedPrefix = "CodexLocalPairing.trustedKey."
    private static let keychainService = "com.phil.CodexMobile.localPairing.privateKey"

    static func code(for deviceID: String) -> String {
        UserDefaults.standard.string(forKey: prefix + deviceID) ?? ""
    }

    static func setCode(_ code: String, for deviceID: String) {
        let normalizedCode = CodexLocalNetwork.normalizedPairingCode(code)
        guard normalizedCode.count == CodexLocalNetwork.pairingCodeLength else { return }
        UserDefaults.standard.set(normalizedCode, forKey: prefix + deviceID)
    }

    static func clearCode(for deviceID: String) {
        UserDefaults.standard.removeObject(forKey: prefix + deviceID)
    }

    static func isTrustedKeyRegistered(for deviceID: String) -> Bool {
        UserDefaults.standard.bool(forKey: trustedPrefix + deviceID)
    }

    static func markTrustedKeyRegistered(for deviceID: String) {
        UserDefaults.standard.set(true, forKey: trustedPrefix + deviceID)
        clearCode(for: deviceID)
    }

    static func resetTrust(for deviceID: String) {
        UserDefaults.standard.removeObject(forKey: trustedPrefix + deviceID)
        clearCode(for: deviceID)
        deletePrivateKey(for: deviceID)
    }

    static func proof(for request: CodexLocalTaskRequest, companionID: String) throws -> CodexLocalPairingProof {
        let privateKey = try privateKey(for: companionID)
        let signature = try privateKey.signature(for: request.signingPayloadData())
        return CodexLocalPairingProof(
            publicKey: privateKey.publicKey.rawRepresentation.base64EncodedString(),
            signature: signature.derRepresentation.base64EncodedString()
        )
    }

    static func proof(for request: CodexLocalCancelRequest, companionID: String) throws -> CodexLocalPairingProof {
        let privateKey = try privateKey(for: companionID)
        let signature = try privateKey.signature(for: request.signingPayloadData())
        return CodexLocalPairingProof(
            publicKey: privateKey.publicKey.rawRepresentation.base64EncodedString(),
            signature: signature.derRepresentation.base64EncodedString()
        )
    }

    static func proof(for request: CodexLocalHistoryRequest, companionID: String) throws -> CodexLocalPairingProof {
        let privateKey = try privateKey(for: companionID)
        let signature = try privateKey.signature(for: request.signingPayloadData())
        return CodexLocalPairingProof(
            publicKey: privateKey.publicKey.rawRepresentation.base64EncodedString(),
            signature: signature.derRepresentation.base64EncodedString()
        )
    }

    static func proof(for request: CodexLocalTranscriptRequest, companionID: String) throws -> CodexLocalPairingProof {
        let privateKey = try privateKey(for: companionID)
        let signature = try privateKey.signature(for: request.signingPayloadData())
        return CodexLocalPairingProof(
            publicKey: privateKey.publicKey.rawRepresentation.base64EncodedString(),
            signature: signature.derRepresentation.base64EncodedString()
        )
    }

    private static func privateKey(for deviceID: String) throws -> P256.Signing.PrivateKey {
        if let data = try loadPrivateKeyData(for: deviceID) {
            return try P256.Signing.PrivateKey(rawRepresentation: data)
        }

        let privateKey = P256.Signing.PrivateKey()
        try savePrivateKeyData(privateKey.rawRepresentation, for: deviceID)
        return privateKey
    }

    private static func loadPrivateKeyData(for deviceID: String) throws -> Data? {
        var query = keychainQuery(for: deviceID)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw CodexLocalNetworkError.keyStoreUnavailable("Could not load the local pairing key.")
        }
        return item as? Data
    }

    private static func savePrivateKeyData(_ data: Data, for deviceID: String) throws {
        deletePrivateKey(for: deviceID)

        var item = keychainQuery(for: deviceID)
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw CodexLocalNetworkError.keyStoreUnavailable("Could not save the local pairing key.")
        }
    }

    private static func deletePrivateKey(for deviceID: String) {
        SecItemDelete(keychainQuery(for: deviceID) as CFDictionary)
    }

    private static func keychainQuery(for deviceID: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: deviceID
        ]
    }
}

enum CodexLocalPairedControllerStore {
    private static let controllerIndexKey = "CodexLocalPairing.controllerIDs"
    private static let publicKeyPrefix = "CodexLocalPairing.controllerPublicKey."

    static var pairedControllerCount: Int {
        controllerIDs.count
    }

    static func publicKey(for controllerID: String) -> String? {
        UserDefaults.standard.string(forKey: publicKeyPrefix + controllerID)
    }

    static func setPublicKey(_ publicKey: String, for controllerID: String) {
        UserDefaults.standard.set(publicKey, forKey: publicKeyPrefix + controllerID)
        var ids = Set(controllerIDs)
        ids.insert(controllerID)
        saveControllerIDs(ids)
    }

    static func clearPublicKey(for controllerID: String) {
        UserDefaults.standard.removeObject(forKey: publicKeyPrefix + controllerID)
        var ids = Set(controllerIDs)
        ids.remove(controllerID)
        saveControllerIDs(ids)
    }

    static func clearAll() {
        for controllerID in controllerIDs {
            UserDefaults.standard.removeObject(forKey: publicKeyPrefix + controllerID)
        }
        UserDefaults.standard.removeObject(forKey: controllerIndexKey)
    }

    private static var controllerIDs: [String] {
        UserDefaults.standard.stringArray(forKey: controllerIndexKey) ?? []
    }

    private static func saveControllerIDs(_ ids: Set<String>) {
        UserDefaults.standard.set(ids.sorted(), forKey: controllerIndexKey)
    }
}

struct CodexLocalCompanion: Identifiable, Hashable {
    var id: String
    var name: String
    var endpoint: NWEndpoint
    var discoveredAt: Date
    var schemaVersion: Int?
    var executionMode: CodexExecutionMode?
    var sandboxMode: CodexCLISandboxMode?
    var supportsLocalCLI: Bool
    var supportsHistorySync: Bool
    var supportsTranscriptSync: Bool

    var supportsCompatibleSchema: Bool {
        schemaVersion == CodexLocalNetwork.schemaVersion
    }

    var supportsImmediateLocalTasks: Bool {
        supportsCompatibleSchema && executionMode != .codexCLI
    }

    var localRelayStatusText: String {
        guard supportsCompatibleSchema else {
            return "Local companion uses an incompatible LAN protocol. Update both apps before using signed LAN."
        }

        return switch executionMode {
        case .dryRun:
            "LAN dry-run ready. Signed requests run before CloudKit."
        case .codexCLI:
            supportsLocalCLI ? "LAN Codex CLI ready. Signed mobile approval skips CloudKit." : "Mac is in Codex CLI. Executor approval still uses CloudKit."
        case nil:
            "Local network available. Signed LAN will be tried before CloudKit."
        }
    }

    var device: CodexDevice {
        var capabilities = DeviceIdentity.capabilities(for: .macCompanion) + ["task.relay.local", "task.relay.local.signed"]
        if supportsImmediateLocalTasks {
            capabilities.append("task.relay.local.dry-run")
        }
        if supportsLocalCLI {
            capabilities.append("task.relay.local.codex-cli")
        }
        if supportsHistorySync {
            capabilities.append("history.sync.local.metadata")
        }
        if supportsTranscriptSync {
            capabilities.append("history.sync.local.transcript")
        }
        return CodexDevice(
            id: id,
            name: name,
            role: .macCompanion,
            lastSeenAt: discoveredAt,
            capabilities: capabilities.sorted()
        )
    }

    static func == (lhs: CodexLocalCompanion, rhs: CodexLocalCompanion) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

struct CodexLocalPairingProof: Codable, Hashable, Sendable {
    var publicKey: String
    var signature: String
}

struct CodexLocalTaskApproval: Codable, Hashable, Sendable {
    var status: CodexApprovalStatus
    var executionMode: CodexExecutionMode
    var sandboxMode: CodexCLISandboxMode
    var approvedAt: Date
}

struct CodexLocalTaskRequest: Codable, Hashable, Sendable {
    var schemaVersion: Int
    var requestID: String
    var sourceDeviceID: String
    var sourceDeviceName: String
    var pairingCode: String
    var pairingProof: CodexLocalPairingProof?
    var localApproval: CodexLocalTaskApproval?
    var workspaceAlias: String
    var prompt: String
    var requestedAt: Date

    func signingPayloadData() throws -> Data {
        let payload = CodexLocalSigningPayload(
            schemaVersion: schemaVersion,
            requestID: requestID,
            sourceDeviceID: sourceDeviceID,
            sourceDeviceName: sourceDeviceName,
            pairingCode: CodexLocalNetwork.normalizedPairingCode(pairingCode),
            localApprovalStatus: localApproval?.status.rawValue ?? "",
            localApprovalExecutionMode: localApproval?.executionMode.rawValue ?? "",
            localApprovalSandboxMode: localApproval?.sandboxMode.rawValue ?? "",
            localApprovalApprovedAtSeconds: localApproval.map { Int64($0.approvedAt.timeIntervalSince1970) } ?? 0,
            workspaceAlias: workspaceAlias,
            prompt: prompt,
            requestedAtSeconds: Int64(requestedAt.timeIntervalSince1970)
        )
        return try JSONEncoder.codexLocalSigningPayload.encode(payload)
    }

    func hasValidPairingProof() -> Bool {
        guard let pairingProof,
              let publicKeyData = Data(base64Encoded: pairingProof.publicKey),
              let signatureData = Data(base64Encoded: pairingProof.signature),
              let publicKey = try? P256.Signing.PublicKey(rawRepresentation: publicKeyData),
              let signature = try? P256.Signing.ECDSASignature(derRepresentation: signatureData),
              let payloadData = try? signingPayloadData() else {
            return false
        }
        return publicKey.isValidSignature(signature, for: payloadData)
    }
}

struct CodexLocalCancelRequest: Codable, Hashable, Sendable {
    var schemaVersion: Int
    var taskID: String
    var sourceDeviceID: String
    var sourceDeviceName: String
    var pairingProof: CodexLocalPairingProof?
    var requestedAt: Date

    func signingPayloadData() throws -> Data {
        let payload = CodexLocalCancelSigningPayload(
            schemaVersion: schemaVersion,
            taskID: taskID,
            sourceDeviceID: sourceDeviceID,
            sourceDeviceName: sourceDeviceName,
            requestedAtSeconds: Int64(requestedAt.timeIntervalSince1970)
        )
        return try JSONEncoder.codexLocalSigningPayload.encode(payload)
    }

    func hasValidPairingProof() -> Bool {
        guard let pairingProof,
              let publicKeyData = Data(base64Encoded: pairingProof.publicKey),
              let signatureData = Data(base64Encoded: pairingProof.signature),
              let publicKey = try? P256.Signing.PublicKey(rawRepresentation: publicKeyData),
              let signature = try? P256.Signing.ECDSASignature(derRepresentation: signatureData),
              let payloadData = try? signingPayloadData() else {
            return false
        }
        return publicKey.isValidSignature(signature, for: payloadData)
    }
}

struct CodexLocalHistoryRequest: Codable, Hashable, Sendable {
    var schemaVersion: Int
    var requestID: String
    var sourceDeviceID: String
    var sourceDeviceName: String
    var pairingCode: String
    var pairingProof: CodexLocalPairingProof?
    var limit: Int
    var requestedAt: Date

    func signingPayloadData() throws -> Data {
        let payload = CodexLocalHistorySigningPayload(
            schemaVersion: schemaVersion,
            requestID: requestID,
            sourceDeviceID: sourceDeviceID,
            sourceDeviceName: sourceDeviceName,
            pairingCode: CodexLocalNetwork.normalizedPairingCode(pairingCode),
            limit: limit,
            requestedAtSeconds: Int64(requestedAt.timeIntervalSince1970)
        )
        return try JSONEncoder.codexLocalSigningPayload.encode(payload)
    }

    func hasValidPairingProof() -> Bool {
        guard let pairingProof,
              let publicKeyData = Data(base64Encoded: pairingProof.publicKey),
              let signatureData = Data(base64Encoded: pairingProof.signature),
              let publicKey = try? P256.Signing.PublicKey(rawRepresentation: publicKeyData),
              let signature = try? P256.Signing.ECDSASignature(derRepresentation: signatureData),
              let payloadData = try? signingPayloadData() else {
            return false
        }
        return publicKey.isValidSignature(signature, for: payloadData)
    }
}

struct CodexLocalTranscriptRequest: Codable, Hashable, Sendable {
    var schemaVersion: Int
    var requestID: String
    var sourceDeviceID: String
    var sourceDeviceName: String
    var pairingCode: String
    var pairingProof: CodexLocalPairingProof?
    var sessionID: String
    var codexSessionID: String
    var requestedAt: Date

    func signingPayloadData() throws -> Data {
        let payload = CodexLocalTranscriptSigningPayload(
            schemaVersion: schemaVersion,
            requestID: requestID,
            sourceDeviceID: sourceDeviceID,
            sourceDeviceName: sourceDeviceName,
            pairingCode: CodexLocalNetwork.normalizedPairingCode(pairingCode),
            sessionID: sessionID,
            codexSessionID: codexSessionID,
            requestedAtSeconds: Int64(requestedAt.timeIntervalSince1970)
        )
        return try JSONEncoder.codexLocalSigningPayload.encode(payload)
    }

    func hasValidPairingProof() -> Bool {
        guard let pairingProof,
              let publicKeyData = Data(base64Encoded: pairingProof.publicKey),
              let signatureData = Data(base64Encoded: pairingProof.signature),
              let publicKey = try? P256.Signing.PublicKey(rawRepresentation: publicKeyData),
              let signature = try? P256.Signing.ECDSASignature(derRepresentation: signatureData),
              let payloadData = try? signingPayloadData() else {
            return false
        }
        return publicKey.isValidSignature(signature, for: payloadData)
    }
}

struct CodexLocalTaskSnapshot: Codable, Hashable, Sendable {
    var schemaVersion: Int
    var requestID: String
    var companionDevice: CodexDevice
    var task: CodexTask
    var events: [CodexTaskEvent]
    var approval: CodexApproval?
    var isFinal: Bool
    var summary: String
}

struct CodexLocalHistoryResponse: Codable, Hashable, Sendable {
    var schemaVersion: Int
    var requestID: String
    var companionDevice: CodexDevice
    var sessions: [CodexHistorySession]
    var generatedAt: Date
}

struct CodexLocalTranscriptResponse: Codable, Hashable, Sendable {
    var schemaVersion: Int
    var requestID: String
    var companionDevice: CodexDevice
    var session: CodexHistorySession
    var chunks: [CodexHistoryTranscriptChunk]
    var generatedAt: Date
}

private struct CodexLocalSigningPayload: Codable {
    var schemaVersion: Int
    var requestID: String
    var sourceDeviceID: String
    var sourceDeviceName: String
    var pairingCode: String
    var localApprovalStatus: String
    var localApprovalExecutionMode: String
    var localApprovalSandboxMode: String
    var localApprovalApprovedAtSeconds: Int64
    var workspaceAlias: String
    var prompt: String
    var requestedAtSeconds: Int64
}

private struct CodexLocalCancelSigningPayload: Codable {
    var schemaVersion: Int
    var taskID: String
    var sourceDeviceID: String
    var sourceDeviceName: String
    var requestedAtSeconds: Int64
}

private struct CodexLocalHistorySigningPayload: Codable {
    var schemaVersion: Int
    var requestID: String
    var sourceDeviceID: String
    var sourceDeviceName: String
    var pairingCode: String
    var limit: Int
    var requestedAtSeconds: Int64
}

private struct CodexLocalTranscriptSigningPayload: Codable {
    var schemaVersion: Int
    var requestID: String
    var sourceDeviceID: String
    var sourceDeviceName: String
    var pairingCode: String
    var sessionID: String
    var codexSessionID: String
    var requestedAtSeconds: Int64
}

struct CodexLocalNetworkEnvelope: Codable, Sendable {
    var kind: Kind
    var request: CodexLocalTaskRequest?
    var cancelRequest: CodexLocalCancelRequest?
    var historyRequest: CodexLocalHistoryRequest?
    var transcriptRequest: CodexLocalTranscriptRequest?
    var snapshot: CodexLocalTaskSnapshot?
    var historyResponse: CodexLocalHistoryResponse?
    var transcriptResponse: CodexLocalTranscriptResponse?
    var errorMessage: String?

    enum Kind: String, Codable, Sendable {
        case createTask
        case cancelTask
        case fetchHistory
        case fetchTranscript
        case taskSnapshot
        case historySessions
        case transcriptChunks
        case error
    }
}

enum CodexLocalNetworkError: Error, LocalizedError {
    case invalidService
    case invalidRequest
    case connectionClosed
    case connectionTimedOut(TimeInterval)
    case listenerUnavailable(String)
    case keyStoreUnavailable(String)
    case remoteError(String)

    var errorDescription: String? {
        switch self {
        case .invalidService:
            "The local companion service is not valid."
        case .invalidRequest:
            "The local relay request is not valid."
        case .connectionClosed:
            "The local relay connection closed before the task finished."
        case .connectionTimedOut(let seconds):
            "The local relay did not connect within \(Int(seconds)) seconds."
        case .listenerUnavailable(let message):
            "Local network listener is unavailable: \(message)"
        case .keyStoreUnavailable(let message):
            message
        case .remoteError(let message):
            message
        }
    }
}

@MainActor
@Observable
final class CodexLocalCompanionBrowser {
    private(set) var companions: [CodexLocalCompanion] = []
    private(set) var isBrowsing = false
    private(set) var statusMessage: String?

    @ObservationIgnored private var browser: NWBrowser?

    func start() {
        guard browser == nil else { return }

        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true

        let browser = NWBrowser(
            for: .bonjour(type: CodexLocalNetwork.serviceType, domain: nil),
            using: parameters
        )
        self.browser = browser
        isBrowsing = true
        statusMessage = "Looking for local Mac companions..."

        browser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                self?.handleBrowserState(state)
            }
        }

        browser.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor in
                self?.update(results: results)
            }
        }

        browser.start(queue: .global(qos: .utility))
    }

    func stop() {
        browser?.cancel()
        browser = nil
        companions = []
        isBrowsing = false
        statusMessage = nil
    }

    func companion(for deviceID: String) -> CodexLocalCompanion? {
        companions.first { $0.id == deviceID }
    }

    private func handleBrowserState(_ state: NWBrowser.State) {
        switch state {
        case .ready:
            statusMessage = companions.isEmpty ? "No local Mac companion found yet." : nil
        case .failed(let error):
            statusMessage = error.localizedDescription
            isBrowsing = false
        case .cancelled:
            statusMessage = nil
            isBrowsing = false
        case .setup, .waiting:
            statusMessage = "Waiting for local network access..."
        @unknown default:
            statusMessage = "Local discovery status changed."
        }
    }

    private func update(results: Set<NWBrowser.Result>) {
        let discovered = results.compactMap { result -> CodexLocalCompanion? in
            guard case let .service(name, _, _, _) = result.endpoint,
                  let deviceID = CodexLocalNetwork.deviceID(fromServiceName: name) else {
                return nil
            }
            let serviceMetadata = CodexLocalNetwork.serviceMetadata(from: result.metadata)

            let supportsCompatibleSchema = serviceMetadata?.schemaVersion == CodexLocalNetwork.schemaVersion
            return CodexLocalCompanion(
                id: deviceID,
                name: "Local Mac \(deviceID.prefix(6))",
                endpoint: result.endpoint,
                discoveredAt: Date(),
                schemaVersion: serviceMetadata?.schemaVersion,
                executionMode: serviceMetadata?.executionMode,
                sandboxMode: serviceMetadata?.sandboxMode,
                supportsLocalCLI: supportsCompatibleSchema && (serviceMetadata?.supportsLocalCLI ?? false),
                supportsHistorySync: supportsCompatibleSchema && (serviceMetadata?.supportsHistorySync ?? false),
                supportsTranscriptSync: supportsCompatibleSchema && (serviceMetadata?.supportsTranscriptSync ?? false)
            )
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        companions = discovered
        if !discovered.isEmpty {
            statusMessage = nil
        }
    }
}

struct CodexLocalTaskClient {
    func submit(
        prompt: String,
        workspaceAlias: String,
        pairingCode: String,
        localApproval: CodexLocalTaskApproval? = nil,
        to companion: CodexLocalCompanion,
        returnAfterFirstSnapshot: Bool = false,
        onStreamError: (@MainActor (String) -> Void)? = nil,
        onSnapshot: @escaping @MainActor (CodexLocalTaskSnapshot) -> Void
    ) async throws -> CodexLocalTaskSnapshot {
        let connection = NWConnection(to: companion.endpoint, using: .tcp)
        let reader = CodexLocalLineReader(connection: connection)
        connection.start(queue: .global(qos: .userInitiated))
        try await connection.waitUntilReady()

        let requestedAt = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        var request = CodexLocalTaskRequest(
            schemaVersion: CodexLocalNetwork.schemaVersion,
            requestID: UUID().uuidString,
            sourceDeviceID: DeviceIdentity.id,
            sourceDeviceName: await DeviceIdentity.displayName,
            pairingCode: CodexLocalNetwork.normalizedPairingCode(pairingCode),
            pairingProof: nil,
            localApproval: localApproval,
            workspaceAlias: workspaceAlias.isEmpty ? "default" : workspaceAlias,
            prompt: prompt,
            requestedAt: requestedAt
        )
        request.pairingProof = try CodexLocalPairingStore.proof(for: request, companionID: companion.id)

        try await connection.sendEnvelope(
            CodexLocalNetworkEnvelope(
                kind: .createTask,
                request: request,
                cancelRequest: nil,
                historyRequest: nil,
                transcriptRequest: nil,
                snapshot: nil,
                historyResponse: nil,
                transcriptResponse: nil,
                errorMessage: nil
            )
        )

        let stream = CodexLocalTaskStream(
            connection: connection,
            reader: reader,
            onSnapshot: onSnapshot,
            onStreamError: onStreamError
        )
        return try await stream.read(returnAfterFirstSnapshot: returnAfterFirstSnapshot)
    }

    func cancel(
        taskID: String,
        to companion: CodexLocalCompanion,
        onSnapshot: @escaping @MainActor (CodexLocalTaskSnapshot) -> Void
    ) async throws -> CodexLocalTaskSnapshot {
        let connection = NWConnection(to: companion.endpoint, using: .tcp)
        let reader = CodexLocalLineReader(connection: connection)
        connection.start(queue: .global(qos: .userInitiated))
        try await connection.waitUntilReady()

        let requestedAt = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        var request = CodexLocalCancelRequest(
            schemaVersion: CodexLocalNetwork.schemaVersion,
            taskID: taskID,
            sourceDeviceID: DeviceIdentity.id,
            sourceDeviceName: await DeviceIdentity.displayName,
            pairingProof: nil,
            requestedAt: requestedAt
        )
        request.pairingProof = try CodexLocalPairingStore.proof(for: request, companionID: companion.id)

        try await connection.sendEnvelope(
            CodexLocalNetworkEnvelope(
                kind: .cancelTask,
                request: nil,
                cancelRequest: request,
                historyRequest: nil,
                transcriptRequest: nil,
                snapshot: nil,
                historyResponse: nil,
                transcriptResponse: nil,
                errorMessage: nil
            )
        )

        while true {
            let envelope = try await reader.readEnvelope()
            switch envelope.kind {
            case .taskSnapshot:
                guard let snapshot = envelope.snapshot else { throw CodexLocalNetworkError.invalidRequest }
                await onSnapshot(snapshot)
                connection.cancel()
                return snapshot
            case .error:
                connection.cancel()
                throw CodexLocalNetworkError.remoteError(envelope.errorMessage ?? "Local companion returned an error.")
            case .createTask, .cancelTask, .fetchHistory, .fetchTranscript, .historySessions, .transcriptChunks:
                break
            }
        }
    }
}

struct CodexLocalHistoryClient {
    func fetch(
        limit: Int,
        pairingCode: String,
        from companion: CodexLocalCompanion
    ) async throws -> CodexLocalHistoryResponse {
        let connection = NWConnection(to: companion.endpoint, using: .tcp)
        let reader = CodexLocalLineReader(connection: connection)
        connection.start(queue: .global(qos: .userInitiated))
        try await connection.waitUntilReady()

        let requestedAt = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        var request = CodexLocalHistoryRequest(
            schemaVersion: CodexLocalNetwork.schemaVersion,
            requestID: UUID().uuidString,
            sourceDeviceID: DeviceIdentity.id,
            sourceDeviceName: await DeviceIdentity.displayName,
            pairingCode: CodexLocalNetwork.normalizedPairingCode(pairingCode),
            pairingProof: nil,
            limit: limit,
            requestedAt: requestedAt
        )
        request.pairingProof = try CodexLocalPairingStore.proof(for: request, companionID: companion.id)

        try await connection.sendEnvelope(
            CodexLocalNetworkEnvelope(
                kind: .fetchHistory,
                request: nil,
                cancelRequest: nil,
                historyRequest: request,
                transcriptRequest: nil,
                snapshot: nil,
                historyResponse: nil,
                transcriptResponse: nil,
                errorMessage: nil
            )
        )

        while true {
            let envelope = try await reader.readEnvelope()
            switch envelope.kind {
            case .historySessions:
                guard let response = envelope.historyResponse else { throw CodexLocalNetworkError.invalidRequest }
                connection.cancel()
                return response
            case .error:
                connection.cancel()
                throw CodexLocalNetworkError.remoteError(envelope.errorMessage ?? "Local companion returned an error.")
            case .createTask, .cancelTask, .fetchHistory, .fetchTranscript, .taskSnapshot, .transcriptChunks:
                break
            }
        }
    }
}

struct CodexLocalTranscriptClient {
    func fetch(
        session: CodexHistorySession,
        pairingCode: String,
        from companion: CodexLocalCompanion
    ) async throws -> CodexLocalTranscriptResponse {
        let connection = NWConnection(to: companion.endpoint, using: .tcp)
        let reader = CodexLocalLineReader(connection: connection)
        connection.start(queue: .global(qos: .userInitiated))
        try await connection.waitUntilReady()

        let requestedAt = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        var request = CodexLocalTranscriptRequest(
            schemaVersion: CodexLocalNetwork.schemaVersion,
            requestID: UUID().uuidString,
            sourceDeviceID: DeviceIdentity.id,
            sourceDeviceName: await DeviceIdentity.displayName,
            pairingCode: CodexLocalNetwork.normalizedPairingCode(pairingCode),
            pairingProof: nil,
            sessionID: session.id,
            codexSessionID: session.codexSessionID,
            requestedAt: requestedAt
        )
        request.pairingProof = try CodexLocalPairingStore.proof(for: request, companionID: companion.id)

        try await connection.sendEnvelope(
            CodexLocalNetworkEnvelope(
                kind: .fetchTranscript,
                request: nil,
                cancelRequest: nil,
                historyRequest: nil,
                transcriptRequest: request,
                snapshot: nil,
                historyResponse: nil,
                transcriptResponse: nil,
                errorMessage: nil
            )
        )

        while true {
            let envelope = try await reader.readEnvelope()
            switch envelope.kind {
            case .transcriptChunks:
                guard let response = envelope.transcriptResponse else { throw CodexLocalNetworkError.invalidRequest }
                connection.cancel()
                return response
            case .error:
                connection.cancel()
                throw CodexLocalNetworkError.remoteError(envelope.errorMessage ?? "Local companion returned an error.")
            case .createTask, .cancelTask, .fetchHistory, .fetchTranscript, .taskSnapshot, .historySessions:
                break
            }
        }
    }
}

private final class CodexLocalTaskStream: @unchecked Sendable {
    private let connection: NWConnection
    private let reader: CodexLocalLineReader
    private let onSnapshot: @MainActor (CodexLocalTaskSnapshot) -> Void
    private let onStreamError: (@MainActor (String) -> Void)?

    init(
        connection: NWConnection,
        reader: CodexLocalLineReader,
        onSnapshot: @escaping @MainActor (CodexLocalTaskSnapshot) -> Void,
        onStreamError: (@MainActor (String) -> Void)?
    ) {
        self.connection = connection
        self.reader = reader
        self.onSnapshot = onSnapshot
        self.onStreamError = onStreamError
    }

    func read(returnAfterFirstSnapshot: Bool) async throws -> CodexLocalTaskSnapshot {
        while true {
            let envelope = try await reader.readEnvelope()
            switch envelope.kind {
            case .taskSnapshot:
                guard let snapshot = envelope.snapshot else { throw CodexLocalNetworkError.invalidRequest }
                await onSnapshot(snapshot)
                if snapshot.isFinal {
                    connection.cancel()
                    return snapshot
                }
                if returnAfterFirstSnapshot {
                    Task {
                        await drain()
                    }
                    return snapshot
                }
            case .error:
                connection.cancel()
                throw CodexLocalNetworkError.remoteError(envelope.errorMessage ?? "Local companion returned an error.")
            case .createTask, .cancelTask, .fetchHistory, .fetchTranscript, .historySessions, .transcriptChunks:
                break
            }
        }
    }

    private func drain() async {
        do {
            _ = try await read(returnAfterFirstSnapshot: false)
        } catch {
            connection.cancel()
            guard let onStreamError else { return }
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            await onStreamError(message)
        }
    }
}

@MainActor
@Observable
final class CodexLocalCompanionServer {
    typealias TaskHandler = @MainActor (
        CodexLocalTaskRequest,
        @escaping @MainActor (CodexLocalTaskSnapshot) async -> Void
    ) async throws -> Void
    typealias CancelHandler = @MainActor (CodexLocalCancelRequest) async throws -> CodexLocalTaskSnapshot
    typealias HistoryHandler = @MainActor (CodexLocalHistoryRequest) async throws -> CodexLocalHistoryResponse
    typealias TranscriptHandler = @MainActor (CodexLocalTranscriptRequest) async throws -> CodexLocalTranscriptResponse

    private(set) var isRunning = false
    private(set) var statusMessage: String?
    private(set) var lastRequestSummary: String?

    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var taskHandler: TaskHandler?
    @ObservationIgnored private var cancelHandler: CancelHandler?
    @ObservationIgnored private var historyHandler: HistoryHandler?
    @ObservationIgnored private var transcriptHandler: TranscriptHandler?

    func start(
        deviceID: String,
        executionMode: CodexExecutionMode,
        sandboxMode: CodexCLISandboxMode,
        supportsLocalCLI: Bool,
        supportsHistorySync: Bool,
        supportsTranscriptSync: Bool,
        handler: @escaping TaskHandler,
        cancelHandler: @escaping CancelHandler,
        historyHandler: @escaping HistoryHandler,
        transcriptHandler: @escaping TranscriptHandler
    ) {
        guard listener == nil else { return }
        do {
            let parameters = NWParameters.tcp
            parameters.includePeerToPeer = true
            let listener = try NWListener(using: parameters)
            listener.service = NWListener.Service(
                name: CodexLocalNetwork.serviceName(deviceID: deviceID),
                type: CodexLocalNetwork.serviceType,
                txtRecord: CodexLocalNetwork.txtRecord(
                    executionMode: executionMode,
                    sandboxMode: sandboxMode,
                    supportsLocalCLI: supportsLocalCLI,
                    supportsHistorySync: supportsHistorySync,
                    supportsTranscriptSync: supportsTranscriptSync
                )
            )
            self.listener = listener
            self.taskHandler = handler
            self.cancelHandler = cancelHandler
            self.historyHandler = historyHandler
            self.transcriptHandler = transcriptHandler
            self.isRunning = true
            self.statusMessage = "Advertising local relay."

            listener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    self?.handleListenerState(state)
                }
            }

            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in
                    await self?.handle(connection: connection)
                }
            }

            listener.start(queue: .global(qos: .userInitiated))
        } catch {
            statusMessage = error.localizedDescription
            isRunning = false
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        taskHandler = nil
        cancelHandler = nil
        historyHandler = nil
        transcriptHandler = nil
        isRunning = false
        statusMessage = nil
    }

    private func handleListenerState(_ state: NWListener.State) {
        switch state {
        case .ready:
            isRunning = true
            statusMessage = "Local relay is available on this network."
        case .failed(let error):
            isRunning = false
            statusMessage = error.localizedDescription
        case .cancelled:
            isRunning = false
            statusMessage = nil
        case .setup, .waiting:
            statusMessage = "Waiting for local network access..."
        @unknown default:
            statusMessage = "Local relay status changed."
        }
    }

    private func handle(connection: NWConnection) async {
        connection.start(queue: .global(qos: .userInitiated))
        let reader = CodexLocalLineReader(connection: connection)
        do {
            try await connection.waitUntilReady()
            let envelope = try await reader.readEnvelope()
            switch envelope.kind {
            case .createTask:
                guard let request = envelope.request,
                      request.schemaVersion == CodexLocalNetwork.schemaVersion,
                      !request.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw CodexLocalNetworkError.invalidRequest
                }

                lastRequestSummary = "\(request.sourceDeviceName): \(request.workspaceAlias)"
                guard let taskHandler else { throw CodexLocalNetworkError.invalidRequest }
                try await taskHandler(request) { snapshot in
                    try? await connection.sendEnvelope(
                        CodexLocalNetworkEnvelope(
                            kind: .taskSnapshot,
                            request: nil,
                            cancelRequest: nil,
                            historyRequest: nil,
                            transcriptRequest: nil,
                            snapshot: snapshot,
                            historyResponse: nil,
                            transcriptResponse: nil,
                            errorMessage: nil
                        )
                    )
                }
            case .cancelTask:
                guard let request = envelope.cancelRequest,
                      request.schemaVersion == CodexLocalNetwork.schemaVersion,
                      !request.taskID.isEmpty else {
                    throw CodexLocalNetworkError.invalidRequest
                }

                lastRequestSummary = "\(request.sourceDeviceName): cancel \(request.taskID.prefix(8))"
                guard let cancelHandler else { throw CodexLocalNetworkError.invalidRequest }
                let snapshot = try await cancelHandler(request)
                try await connection.sendEnvelope(
                    CodexLocalNetworkEnvelope(
                        kind: .taskSnapshot,
                        request: nil,
                        cancelRequest: nil,
                        historyRequest: nil,
                        transcriptRequest: nil,
                        snapshot: snapshot,
                        historyResponse: nil,
                        transcriptResponse: nil,
                        errorMessage: nil
                    )
                )
            case .fetchHistory:
                guard let request = envelope.historyRequest,
                      request.schemaVersion == CodexLocalNetwork.schemaVersion,
                      request.limit > 0 else {
                    throw CodexLocalNetworkError.invalidRequest
                }

                lastRequestSummary = "\(request.sourceDeviceName): history"
                guard let historyHandler else { throw CodexLocalNetworkError.invalidRequest }
                let response = try await historyHandler(request)
                try await connection.sendEnvelope(
                    CodexLocalNetworkEnvelope(
                        kind: .historySessions,
                        request: nil,
                        cancelRequest: nil,
                        historyRequest: nil,
                        transcriptRequest: nil,
                        snapshot: nil,
                        historyResponse: response,
                        transcriptResponse: nil,
                        errorMessage: nil
                    )
                )
            case .fetchTranscript:
                guard let request = envelope.transcriptRequest,
                      request.schemaVersion == CodexLocalNetwork.schemaVersion,
                      !request.sessionID.isEmpty,
                      !request.codexSessionID.isEmpty else {
                    throw CodexLocalNetworkError.invalidRequest
                }

                lastRequestSummary = "\(request.sourceDeviceName): transcript"
                guard let transcriptHandler else { throw CodexLocalNetworkError.invalidRequest }
                let response = try await transcriptHandler(request)
                try await connection.sendEnvelope(
                    CodexLocalNetworkEnvelope(
                        kind: .transcriptChunks,
                        request: nil,
                        cancelRequest: nil,
                        historyRequest: nil,
                        transcriptRequest: nil,
                        snapshot: nil,
                        historyResponse: nil,
                        transcriptResponse: response,
                        errorMessage: nil
                    )
                )
            case .taskSnapshot, .historySessions, .transcriptChunks, .error:
                throw CodexLocalNetworkError.invalidRequest
            }
        } catch {
            try? await connection.sendEnvelope(
                CodexLocalNetworkEnvelope(
                    kind: .error,
                    request: nil,
                    cancelRequest: nil,
                    historyRequest: nil,
                    transcriptRequest: nil,
                    snapshot: nil,
                    historyResponse: nil,
                    transcriptResponse: nil,
                    errorMessage: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                )
            )
        }
        connection.cancel()
    }
}

private final class CodexLocalLineReader {
    private let connection: NWConnection
    private var buffer = Data()

    init(connection: NWConnection) {
        self.connection = connection
    }

    func readEnvelope() async throws -> CodexLocalNetworkEnvelope {
        let data = try await readLine()
        return try JSONDecoder.codexLocalNetwork.decode(CodexLocalNetworkEnvelope.self, from: data)
    }

    private func readLine() async throws -> Data {
        while true {
            if let newlineRange = buffer.firstRange(of: Data([0x0A])) {
                let line = buffer[..<newlineRange.lowerBound]
                buffer.removeSubrange(..<newlineRange.upperBound)
                return Data(line)
            }

            let chunk = try await connection.receiveChunk()
            guard !chunk.isEmpty else { throw CodexLocalNetworkError.connectionClosed }
            buffer.append(chunk)
        }
    }
}

private extension NWConnection {
    func waitUntilReady(timeoutSeconds: TimeInterval = 5) async throws {
        try await withCheckedThrowingContinuation { continuation in
            let box = CodexLocalVoidContinuationBox(continuation)
            let timeoutSeconds = max(1, timeoutSeconds)
            let timeoutItem = DispatchWorkItem { [weak self] in
                if box.resume(throwing: CodexLocalNetworkError.connectionTimedOut(timeoutSeconds)) {
                    self?.cancel()
                }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(
                deadline: .now() + timeoutSeconds,
                execute: timeoutItem
            )
            stateUpdateHandler = { state in
                switch state {
                case .ready:
                    box.resume()
                case .failed(let error):
                    box.resume(throwing: error)
                case .cancelled:
                    box.resume(throwing: CodexLocalNetworkError.connectionClosed)
                default:
                    break
                }
            }
        }
    }

    func sendEnvelope(_ envelope: CodexLocalNetworkEnvelope) async throws {
        var data = try JSONEncoder.codexLocalNetwork.encode(envelope)
        data.append(0x0A)
        try await withCheckedThrowingContinuation { continuation in
            let box = CodexLocalVoidContinuationBox(continuation)
            send(content: data, completion: .contentProcessed { error in
                if let error {
                    box.resume(throwing: error)
                } else {
                    box.resume()
                }
            })
        }
    }

    func receiveChunk() async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, isComplete, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                    return
                }
                if isComplete {
                    continuation.resume(throwing: CodexLocalNetworkError.connectionClosed)
                    return
                }
                continuation.resume(returning: Data())
            }
        }
    }
}

private final class CodexLocalVoidContinuationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var didResume = false
    private let continuation: CheckedContinuation<Void, any Error>

    init(_ continuation: CheckedContinuation<Void, any Error>) {
        self.continuation = continuation
    }

    @discardableResult
    func resume() -> Bool {
        lock.lock()
        guard !didResume else {
            lock.unlock()
            return false
        }
        didResume = true
        lock.unlock()

        continuation.resume()
        return true
    }

    @discardableResult
    func resume(throwing error: any Error) -> Bool {
        lock.lock()
        guard !didResume else {
            lock.unlock()
            return false
        }
        didResume = true
        lock.unlock()

        continuation.resume(throwing: error)
        return true
    }
}

private extension JSONEncoder {
    static var codexLocalSigningPayload: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}

private extension JSONEncoder {
    static var codexLocalNetwork: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}

private extension JSONDecoder {
    static var codexLocalNetwork: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
