import Foundation

struct CodexHistoryImporter {
    private let codexDirectory: URL
    private let fileManager: FileManager
    private let metadataReadLimit = 256 * 1024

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
                syncedAt: syncedAt
            )

            if let existing = sessionsByID[session.id], existing.updatedAt > session.updatedAt {
                continue
            }
            sessionsByID[session.id] = session
        }

        return sessionsByID.values.sorted { $0.updatedAt > $1.updatedAt }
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
}
