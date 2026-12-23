import Foundation

/// Sandbox-compatible one-time request store for forwarding text between a duplicate
/// instance (launched by macOS Services or App Intents) and the already-running instance.
/// Both processes share the same App Sandbox container without needing `DistributedNotificationCenter` `userInfo`.
struct ExternalHandoffStore {
    struct Payload: Codable, Equatable {
        let text: String
        let createdAt: Date
    }

    private let directoryURL: URL
    private let fileManager: FileManager
    private let maxAge: TimeInterval

    init(
        directoryURL: URL = ExternalHandoffStore.defaultDirectoryURL(),
        fileManager: FileManager = .default,
        maxAge: TimeInterval = 30
    ) {
        self.directoryURL = directoryURL
        self.fileManager = fileManager
        self.maxAge = maxAge
    }

    static func defaultDirectoryURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("turkeng/handoff", isDirectory: true)
    }

    @discardableResult
    func write(text: String, now: Date = Date()) -> String? {
        cleanupExpired(now: now)
        do {
            try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            let token = UUID().uuidString
            let fileURL = directoryURL.appendingPathComponent("\(token).json")
            let data = try JSONEncoder().encode(Payload(text: text, createdAt: now))
            try data.write(to: fileURL, options: .atomic)
            return token
        } catch {
            return nil
        }
    }

    func consume(token: String? = nil, now: Date = Date()) -> String? {
        if let token {
            guard let normalizedUUID = UUID(uuidString: token)?.uuidString else {
                return nil
            }
            let fileURL = directoryURL.appendingPathComponent("\(normalizedUUID).json")
            return claimAndRead(at: fileURL, now: now)
        }

        guard let files = try? fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        let sorted = files
            .filter { $0.pathExtension == "json" }
            .sorted { lhs, rhs in
                let lhsDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let rhsDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return lhsDate > rhsDate
            }

        for fileURL in sorted {
            if let text = claimAndRead(at: fileURL, now: now) {
                return text
            }
        }
        return nil
    }

    /// Removes expired or orphaned handoff payloads so abandoned text never lingers on disk.
    func cleanupExpired(now: Date = Date()) {
        guard let files = try? fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        for fileURL in files {
            if fileURL.pathExtension == "json" {
                if let data = try? Data(contentsOf: fileURL),
                   let payload = try? JSONDecoder().decode(Payload.self, from: data) {
                    if now.timeIntervalSince(payload.createdAt) > maxAge {
                        try? fileManager.removeItem(at: fileURL)
                    }
                } else {
                    try? fileManager.removeItem(at: fileURL)
                }
            } else {
                let modified = (try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                if now.timeIntervalSince(modified) > maxAge {
                    try? fileManager.removeItem(at: fileURL)
                }
            }
        }
    }

    /// Atomically renames the file before reading so concurrent consumers can never claim the same payload.
    private func claimAndRead(at url: URL, now: Date) -> String? {
        let claimedURL = directoryURL.appendingPathComponent("claimed-\(UUID().uuidString).tmp")
        do {
            try fileManager.moveItem(at: url, to: claimedURL)
        } catch {
            return nil
        }
        defer { try? fileManager.removeItem(at: claimedURL) }

        guard let data = try? Data(contentsOf: claimedURL),
              let payload = try? JSONDecoder().decode(Payload.self, from: data),
              now.timeIntervalSince(payload.createdAt) <= maxAge
        else {
            return nil
        }
        return payload.text
    }
}
