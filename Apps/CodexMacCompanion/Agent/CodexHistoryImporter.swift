import Foundation

struct CodexHistoryImporter {
    private let codexDirectory: URL
    private let fileManager: FileManager
    private let metadataReadLimit = 256 * 1024
    private let transcriptChunkLimit = 48 * 1024
    private let transcriptItemTextLimit = 18 * 1024

    init(
        codexDirectory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true),
        fileManager: FileManager = .default
    ) {
        self.codexDirectory = codexDirectory
        self.fileManager = fileManager
    }

    func loadSessions(sourceDeviceID: String, syncedAt: Date = Date()) throws -> [CodexHistorySession] {
        let indexedSessions = loadSessionIndex()
        let sessionFiles = try sessionFileURLs()

        var sessionsByID: [String: CodexHistorySession] = [:]
        for fileURL in sessionFiles {
            guard let metadata = parseSessionMetadata(from: fileURL) else { continue }
            let indexedSession = indexedSessions[metadata.codexSessionID]
            let title = normalizedTitle(
                indexedSession?.threadName,
                workspaceRoot: metadata.workspaceRoot,
                codexSessionID: metadata.codexSessionID
            )
            let updatedAt = indexedSession?.updatedAt ?? metadata.updatedAt
            let session = CodexHistorySession(
                id: "history-\(metadata.codexSessionID)",
                codexSessionID: metadata.codexSessionID,
                sourceDeviceID: sourceDeviceID,
                title: title,
                workspaceRoot: metadata.workspaceRoot,
                model: metadata.model,
                createdAt: metadata.createdAt,
                updatedAt: updatedAt,
                syncedAt: syncedAt,
                fullTranscriptItemCount: 0,
                fullTranscriptChunkCount: 0,
                fullTranscriptSyncedAt: nil
            )

            if let existing = sessionsByID[session.id], existing.updatedAt > session.updatedAt {
                continue
            }
            sessionsByID[session.id] = session
        }

        return sessionsByID.values.sorted { $0.updatedAt > $1.updatedAt }
    }

    func loadTranscriptChunks(
        for session: CodexHistorySession,
        sourceDeviceID: String,
        syncedAt: Date = Date()
    ) throws -> [CodexHistoryTranscriptChunk] {
        guard let fileURL = try sessionFileURL(codexSessionID: session.codexSessionID) else {
            throw CodexHistoryImportError.sessionFileNotFound(session.codexSessionID)
        }

        let items = try parseTranscriptItems(from: fileURL, sessionID: session.id)
        return try makeTranscriptChunks(
            items: items,
            sessionID: session.id,
            sourceDeviceID: sourceDeviceID,
            syncedAt: syncedAt
        )
    }


    private func sessionFileURL(codexSessionID: String) throws -> URL? {
        try sessionFileURLs().first { fileURL in
            fallbackSessionID(from: fileURL) == codexSessionID || parseSessionMetadata(from: fileURL)?.codexSessionID == codexSessionID
        }
    }

    private func parseTranscriptItems(from fileURL: URL, sessionID: String) throws -> [CodexHistoryTranscriptItem] {
        var output: [CodexHistoryTranscriptItem] = []
        var sequence = 1
        let fallbackDate = modificationDate(for: fileURL) ?? Date()

        try readLines(from: fileURL) { line in
            guard let object = jsonObject(from: line),
                  let payload = object["payload"] as? [String: Any] else {
                return
            }

            let createdAt = (object["timestamp"] as? String).flatMap(parseDate) ?? fallbackDate
            switch payload["type"] as? String {
            case "message":
                appendMessage(
                    payload,
                    sessionID: sessionID,
                    createdAt: createdAt,
                    phase: object["phase"] as? String,
                    output: &output,
                    sequence: &sequence
                )
            case "function_call":
                appendToolCall(
                    payload,
                    sessionID: sessionID,
                    createdAt: createdAt,
                    output: &output,
                    sequence: &sequence
                )
            case "function_call_output", "custom_tool_call_output":
                appendToolOutput(
                    payload,
                    title: "Tool output",
                    sessionID: sessionID,
                    createdAt: createdAt,
                    output: &output,
                    sequence: &sequence
                )
            case "custom_tool_call":
                appendCustomToolCall(
                    payload,
                    sessionID: sessionID,
                    createdAt: createdAt,
                    output: &output,
                    sequence: &sequence
                )
            case "exec_command_end":
                appendExecCommand(
                    payload,
                    sessionID: sessionID,
                    createdAt: createdAt,
                    output: &output,
                    sequence: &sequence
                )
            case "patch_apply_end":
                appendPatchApply(
                    payload,
                    sessionID: sessionID,
                    createdAt: createdAt,
                    output: &output,
                    sequence: &sequence
                )
            case "mcp_tool_call_end":
                appendMCPTool(
                    payload,
                    sessionID: sessionID,
                    createdAt: createdAt,
                    output: &output,
                    sequence: &sequence
                )
            default:
                break
            }
        }

        return output
    }

    private func appendMessage(
        _ payload: [String: Any],
        sessionID: String,
        createdAt: Date,
        phase: String?,
        output: inout [CodexHistoryTranscriptItem],
        sequence: inout Int
    ) {
        guard let roleRaw = payload["role"] as? String,
              let role = CodexHistoryTranscriptRole(rawValue: roleRaw),
              let content = payload["content"] as? [[String: Any]] else {
            return
        }

        let text = content.compactMap { item -> String? in
            guard let type = item["type"] as? String,
                  type == "input_text" || type == "output_text" else {
                return nil
            }
            return item["text"] as? String
        }
        .joined(separator: "\n")
        .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !shouldSkipMessage(role: roleRaw, text: text) else { return }
        appendTranscriptItem(
            role: role,
            text: text,
            sessionID: sessionID,
            createdAt: createdAt,
            phase: phase,
            output: &output,
            sequence: &sequence
        )
    }

    private func appendToolCall(
        _ payload: [String: Any],
        sessionID: String,
        createdAt: Date,
        output: inout [CodexHistoryTranscriptItem],
        sequence: inout Int
    ) {
        let name = payload["name"] as? String ?? "tool"
        let arguments = payload["arguments"] as? String ?? ""
        appendTranscriptItem(
            role: .tool,
            text: "Call `\(name)`\n\(arguments)",
            sessionID: sessionID,
            createdAt: createdAt,
            phase: "tool-call",
            output: &output,
            sequence: &sequence
        )
    }

    private func appendCustomToolCall(
        _ payload: [String: Any],
        sessionID: String,
        createdAt: Date,
        output: inout [CodexHistoryTranscriptItem],
        sequence: inout Int
    ) {
        let name = payload["name"] as? String ?? "custom tool"
        let input = payload["input"] as? String ?? ""
        appendTranscriptItem(
            role: .tool,
            text: "Call `\(name)`\n\(input)",
            sessionID: sessionID,
            createdAt: createdAt,
            phase: "tool-call",
            output: &output,
            sequence: &sequence
        )
    }

    private func appendToolOutput(
        _ payload: [String: Any],
        title: String,
        sessionID: String,
        createdAt: Date,
        output: inout [CodexHistoryTranscriptItem],
        sequence: inout Int
    ) {
        let body = (payload["output"] as? String) ?? ""
        appendTranscriptItem(
            role: .tool,
            text: "\(title)\n\(body)",
            sessionID: sessionID,
            createdAt: createdAt,
            phase: "tool-output",
            output: &output,
            sequence: &sequence
        )
    }

    private func appendExecCommand(
        _ payload: [String: Any],
        sessionID: String,
        createdAt: Date,
        output: inout [CodexHistoryTranscriptItem],
        sequence: inout Int
    ) {
        let command = (payload["command"] as? [String])?.joined(separator: " ") ?? "shell command"
        let cwd = payload["cwd"] as? String ?? ""
        let status = payload["status"] as? String ?? "finished"
        let exitCode = payload["exit_code"].map { "\($0)" } ?? "unknown"
        let body = [
            "Command: \(command)",
            cwd.isEmpty ? nil : "CWD: \(cwd)",
            "Status: \(status), exit \(exitCode)",
            payload["aggregated_output"] as? String,
            payload["formatted_output"] as? String,
            payload["stdout"] as? String,
            payload["stderr"] as? String
        ]
        .compactMap { $0?.nilIfBlank }
        .joined(separator: "\n")

        appendTranscriptItem(
            role: .tool,
            text: body,
            sessionID: sessionID,
            createdAt: createdAt,
            phase: "exec",
            output: &output,
            sequence: &sequence
        )
    }

    private func appendPatchApply(
        _ payload: [String: Any],
        sessionID: String,
        createdAt: Date,
        output: inout [CodexHistoryTranscriptItem],
        sequence: inout Int
    ) {
        let success = (payload["success"] as? Bool).map { $0 ? "success" : "failed" } ?? "finished"
        let body = [
            "Patch apply \(success)",
            payload["stdout"] as? String,
            payload["stderr"] as? String
        ]
        .compactMap { $0?.nilIfBlank }
        .joined(separator: "\n")

        appendTranscriptItem(
            role: .tool,
            text: body,
            sessionID: sessionID,
            createdAt: createdAt,
            phase: "patch",
            output: &output,
            sequence: &sequence
        )
    }

    private func appendMCPTool(
        _ payload: [String: Any],
        sessionID: String,
        createdAt: Date,
        output: inout [CodexHistoryTranscriptItem],
        sequence: inout Int
    ) {
        let invocation = payload["invocation"] as? [String: Any]
        let server = invocation?["server"] as? String ?? "mcp"
        let tool = invocation?["tool"] as? String ?? "tool"
        let result = payload["result"].map { compactJSONString($0) } ?? ""
        appendTranscriptItem(
            role: .tool,
            text: "MCP `\(server).\(tool)`\n\(result)",
            sessionID: sessionID,
            createdAt: createdAt,
            phase: "mcp",
            output: &output,
            sequence: &sequence
        )
    }

    private func appendTranscriptItem(
        role: CodexHistoryTranscriptRole,
        text: String,
        sessionID: String,
        createdAt: Date,
        phase: String?,
        output: inout [CodexHistoryTranscriptItem],
        sequence: inout Int
    ) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        for fragment in fragments(from: trimmed, maximumLength: transcriptItemTextLimit) {
            output.append(CodexHistoryTranscriptItem(
                id: "\(sessionID)-item-\(sequence)",
                sessionID: sessionID,
                sequence: sequence,
                role: role,
                phase: phase,
                text: fragment,
                createdAt: createdAt
            ))
            sequence += 1
        }
    }

    private func makeTranscriptChunks(
        items: [CodexHistoryTranscriptItem],
        sessionID: String,
        sourceDeviceID: String,
        syncedAt: Date
    ) throws -> [CodexHistoryTranscriptChunk] {
        let encoder = JSONEncoder()
        var chunks: [CodexHistoryTranscriptChunk] = []
        var pending: [CodexHistoryTranscriptItem] = []

        for item in items {
            let candidate = pending + [item]
            let candidateData = try encoder.encode(candidate)
            if !pending.isEmpty, candidateData.count > transcriptChunkLimit {
                try appendChunk(
                    items: pending,
                    sessionID: sessionID,
                    sourceDeviceID: sourceDeviceID,
                    syncedAt: syncedAt,
                    output: &chunks,
                    encoder: encoder
                )
                pending = [item]
            } else {
                pending = candidate
            }
        }

        if !pending.isEmpty {
            try appendChunk(
                items: pending,
                sessionID: sessionID,
                sourceDeviceID: sourceDeviceID,
                syncedAt: syncedAt,
                output: &chunks,
                encoder: encoder
            )
        }

        return chunks
    }

    private func appendChunk(
        items: [CodexHistoryTranscriptItem],
        sessionID: String,
        sourceDeviceID: String,
        syncedAt: Date,
        output: inout [CodexHistoryTranscriptChunk],
        encoder: JSONEncoder
    ) throws {
        let chunkIndex = output.count
        let data = try encoder.encode(items)
        guard let text = String(data: data, encoding: .utf8) else {
            throw CodexHistoryImportError.transcriptEncodingFailed
        }
        output.append(CodexHistoryTranscriptChunk(
            id: CodexHistoryTranscriptChunk.recordID(sessionID: sessionID, chunkIndex: chunkIndex),
            sessionID: sessionID,
            sourceDeviceID: sourceDeviceID,
            chunkIndex: chunkIndex,
            itemCount: items.count,
            text: text,
            createdAt: items.first?.createdAt ?? syncedAt,
            syncedAt: syncedAt
        ))
    }

    private func shouldSkipMessage(role: String, text: String) -> Bool {
        guard role != "developer" else { return true }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("<environment_context>")
            || trimmed.hasPrefix("<permissions instructions>")
            || trimmed.hasPrefix("<app-context>")
            || trimmed.hasPrefix("<collaboration_mode>")
            || trimmed.hasPrefix("<skills_instructions>")
            || trimmed.hasPrefix("<plugins_instructions>")
    }

    private func fragments(from text: String, maximumLength: Int) -> [String] {
        guard text.count > maximumLength else { return [text] }
        var output: [String] = []
        var start = text.startIndex
        while start < text.endIndex {
            let end = text.index(start, offsetBy: maximumLength, limitedBy: text.endIndex) ?? text.endIndex
            output.append(String(text[start..<end]))
            start = end
        }
        return output
    }

    private func compactJSONString(_ value: Any) -> String {
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted]),
              let text = String(data: data, encoding: .utf8) else {
            return "\(value)"
        }
        return text
    }

    private func readLines(from fileURL: URL, handler: (String) -> Void) throws {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }

        let newline = Data([0x0A])
        var pending = Data()
        while true {
            let data = try handle.read(upToCount: 64 * 1024) ?? Data()
            if data.isEmpty { break }
            pending.append(data)

            while let range = pending.range(of: newline) {
                let lineData = pending[..<range.lowerBound]
                handler(String(decoding: lineData, as: UTF8.self))
                pending.removeSubrange(..<range.upperBound)
            }
        }

        if !pending.isEmpty {
            handler(String(decoding: pending, as: UTF8.self))
        }
    }

    private func sessionFileURLs() throws -> [URL] {
        let sessionsDirectory = codexDirectory.appendingPathComponent("sessions", isDirectory: true)
        guard fileManager.fileExists(atPath: sessionsDirectory.path) else { return [] }
        guard let enumerator = fileManager.enumerator(
            at: sessionsDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let urls = enumerator.compactMap { entry -> URL? in
            guard let url = entry as? URL, url.pathExtension == "jsonl" else { return nil }
            return url
        }

        return urls.sorted {
            (modificationDate(for: $0) ?? .distantPast) > (modificationDate(for: $1) ?? .distantPast)
        }
    }

    private func loadSessionIndex() -> [String: IndexedSession] {
        let indexURL = codexDirectory.appendingPathComponent("session_index.jsonl")
        guard let contents = try? String(contentsOf: indexURL, encoding: .utf8) else { return [:] }

        var output: [String: IndexedSession] = [:]
        for line in contents.split(whereSeparator: \.isNewline) {
            guard let object = jsonObject(from: String(line)),
                  let id = object["id"] as? String else {
                continue
            }

            let threadName = object["thread_name"] as? String
            let updatedAt = (object["updated_at"] as? String).flatMap(parseDate)
            output[id] = IndexedSession(threadName: threadName, updatedAt: updatedAt)
        }
        return output
    }

    private func parseSessionMetadata(from fileURL: URL) -> ParsedSessionMetadata? {
        let fileUpdatedAt = modificationDate(for: fileURL) ?? Date.distantPast
        guard let contents = leadingText(from: fileURL) else { return nil }

        var codexSessionID: String?
        var workspaceRoot = ""
        var model = "unknown"
        var createdAt: Date?
        var latestSeenAt = fileUpdatedAt

        for line in contents.split(whereSeparator: \.isNewline).prefix(160) {
            guard let object = jsonObject(from: String(line)) else { continue }
            if let timestamp = (object["timestamp"] as? String).flatMap(parseDate) {
                createdAt = createdAt ?? timestamp
                latestSeenAt = max(latestSeenAt, timestamp)
            }

            guard let payload = object["payload"] as? [String: Any] else { continue }
            switch object["type"] as? String {
            case "session_meta":
                codexSessionID = codexSessionID ?? payload["id"] as? String
                workspaceRoot = (payload["cwd"] as? String) ?? workspaceRoot
                if let timestamp = (payload["timestamp"] as? String).flatMap(parseDate) {
                    createdAt = createdAt ?? timestamp
                }
            case "turn_context":
                workspaceRoot = (payload["cwd"] as? String) ?? workspaceRoot
                model = (payload["model"] as? String) ?? model
            default:
                continue
            }

            if codexSessionID != nil, !workspaceRoot.isEmpty, model != "unknown" {
                break
            }
        }

        let fallbackID = fallbackSessionID(from: fileURL)
        guard let sessionID = codexSessionID ?? fallbackID.nilIfEmpty else { return nil }

        return ParsedSessionMetadata(
            codexSessionID: sessionID,
            workspaceRoot: workspaceRoot,
            model: model,
            createdAt: createdAt ?? fileUpdatedAt,
            updatedAt: latestSeenAt
        )
    }

    private func leadingText(from fileURL: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return nil }
        defer { try? handle.close() }

        guard let data = try? handle.read(upToCount: metadataReadLimit), !data.isEmpty else { return nil }
        if let string = String(data: data, encoding: .utf8) {
            return string
        }
        return String(decoding: data, as: UTF8.self)
    }

    private func fallbackSessionID(from fileURL: URL) -> String {
        fileURL
            .deletingPathExtension()
            .lastPathComponent
            .replacingOccurrences(of: "rollout-", with: "")
    }

    private func normalizedTitle(_ title: String?, workspaceRoot: String, codexSessionID: String) -> String {
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }

        let workspaceName = URL(fileURLWithPath: workspaceRoot).lastPathComponent
        if !workspaceName.isEmpty {
            return workspaceName
        }

        return "Codex session \(codexSessionID.prefix(8))"
    }

    private func modificationDate(for url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    private func jsonObject(from line: String) -> [String: Any]? {
        guard let data = line.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return object
    }

    private func parseDate(_ string: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: string) {
            return date
        }

        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: string)
    }
}

enum CodexHistoryImportError: Error, LocalizedError {
    case sessionFileNotFound(String)
    case transcriptEncodingFailed

    var errorDescription: String? {
        switch self {
        case .sessionFileNotFound(let id):
            "Could not find local Codex session file for \(id)."
        case .transcriptEncodingFailed:
            "Could not encode transcript chunk for CloudKit."
        }
    }
}

private struct IndexedSession {
    var threadName: String?
    var updatedAt: Date?
}

private struct ParsedSessionMetadata {
    var codexSessionID: String
    var workspaceRoot: String
    var model: String
    var createdAt: Date
    var updatedAt: Date
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }

    var nilIfBlank: String? {
        trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self
    }
}
