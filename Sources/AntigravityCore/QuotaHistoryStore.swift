import Foundation

public struct QuotaHistoryEntry: Codable, Sendable, Equatable {
    public let capturedAt: Date
    public let resetsAt: Date?
    public let usedPercent: Double

    public init(capturedAt: Date, resetsAt: Date?, usedPercent: Double) {
        self.capturedAt = capturedAt
        self.resetsAt = resetsAt
        self.usedPercent = min(100, max(0, usedPercent))
    }

    public var remainingPercent: Double { max(0, 100 - usedPercent) }
}

public struct QuotaHistoryData: Codable, Sendable, Equatable {
    public var weekly: [QuotaHistoryEntry]
    public var session: [QuotaHistoryEntry]

    public init(weekly: [QuotaHistoryEntry] = [], session: [QuotaHistoryEntry] = []) {
        self.weekly = weekly
        self.session = session
    }
}

public actor QuotaHistoryStore {
    public let fileURL: URL
    public let seedURL: URL?
    private var data: QuotaHistoryData?
    private static let retentionDays: TimeInterval = 90 * 24 * 3600

    public init(
        fileURL: URL = QuotaHistoryStore.defaultURL(),
        seedURL: URL? = QuotaHistoryStore.defaultSeedURL()
    ) {
        self.fileURL = fileURL
        self.seedURL = seedURL
    }

    public static func appSupportDir() -> URL {
        if let path = ProcessInfo.processInfo.environment["LIMITS_DATA_DIR"], path.hasPrefix("/") {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        // Keep the existing directory across the rename so sign-in and history survive.
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("AntigravityLimits", isDirectory: true)
    }

    public static func defaultURL() -> URL {
        appSupportDir().appendingPathComponent("quota_history.json")
    }

    public static func defaultSeedURL() -> URL {
        appSupportDir().appendingPathComponent("seed_history.json")
    }

    public func load() -> QuotaHistoryData {
        if let data { return data }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let raw = try? Data(contentsOf: fileURL),
           let decoded = try? decoder.decode(QuotaHistoryData.self, from: raw)
        {
            self.data = decoded
            return decoded
        }
        // First run: import preferred account from preserved CodexBar history if present.
        let seeded = seedURL.map { Self.importSeedHistory(from: $0) } ?? QuotaHistoryData()
        self.data = seeded
        if !seeded.weekly.isEmpty || !seeded.session.isEmpty {
            persist(seeded)
        }
        return seeded
    }

    @discardableResult
    public func record(snapshot: QuotaSnapshot) -> QuotaHistoryData {
        record(weekly: snapshot.geminiWeekly, session: snapshot.geminiFiveHour, at: snapshot.fetchedAt)
    }

    public func record(weekly: QuotaBucket?, session: QuotaBucket?, at now: Date) -> QuotaHistoryData {
        var current = load()
        var changed = false

        if let weekly {
            let entry = QuotaHistoryEntry(
                capturedAt: now,
                resetsAt: weekly.resetTime,
                usedPercent: weekly.usedPercent
            )
            if Self.shouldAppend(entry, to: current.weekly) {
                current.weekly.append(entry)
                changed = true
            }
        }

        if let session {
            let entry = QuotaHistoryEntry(
                capturedAt: now,
                resetsAt: session.resetTime,
                usedPercent: session.usedPercent
            )
            if Self.shouldAppend(entry, to: current.session) {
                current.session.append(entry)
                changed = true
            }
        }

        if changed {
            let cutoff = now.addingTimeInterval(-Self.retentionDays)
            current.weekly.removeAll { $0.capturedAt < cutoff }
            current.session.removeAll { $0.capturedAt < cutoff }
            self.data = current
            persist(current)
        }
        return current
    }

    private static func shouldAppend(_ entry: QuotaHistoryEntry, to list: [QuotaHistoryEntry]) -> Bool {
        guard let last = list.last else { return true }
        let dt = entry.capturedAt.timeIntervalSince(last.capturedAt)
        guard dt >= 0 else { return false }
        let usedChanged = abs(entry.usedPercent - last.usedPercent) >= 0.05
        let resetChanged: Bool = switch (last.resetsAt, entry.resetsAt) {
        case let (a?, b?): abs(a.timeIntervalSince(b)) > 300
        case (nil, nil): false
        default: true
        }
        return resetChanged || (dt >= 60 && usedChanged) || dt >= 15 * 60
    }

    private func persist(_ history: QuotaHistoryData) {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let encoded = try? encoder.encode(history) {
            try? encoded.write(to: fileURL, options: .atomic)
        }
    }

    public static func importSeedHistory(from url: URL) -> QuotaHistoryData {
        guard let raw = try? Data(contentsOf: url) else { return QuotaHistoryData() }
        return parseSeedHistory(data: raw)
    }

    /// Parses CodexBar's `antigravity.json` history format for the preferred account only.
    public static func parseSeedHistory(data raw: Data) -> QuotaHistoryData {
        struct SeedEntry: Decodable {
            let capturedAt: String
            let resetsAt: String?
            let usedPercent: Double
        }
        struct SeedSeries: Decodable {
            let name: String
            let windowMinutes: Int?
            let entries: [SeedEntry]
        }
        struct SeedFile: Decodable {
            let preferredAccountKey: String?
            let accounts: [String: [SeedSeries]]?
        }
        guard let decoded = try? JSONDecoder().decode(SeedFile.self, from: raw),
              let accounts = decoded.accounts,
              !accounts.isEmpty
        else { return QuotaHistoryData() }

        let seriesList: [SeedSeries]
        if let pref = decoded.preferredAccountKey, let matched = accounts[pref] {
            seriesList = matched
        } else {
            // Fall back to the account with the most recent weekly entry.
            seriesList = accounts.values.max { lhs, rhs in
                let lMax = lhs.flatMap(\.entries).compactMap { QuotaFormatter.parseISO8601($0.capturedAt) }.max() ?? .distantPast
                let rMax = rhs.flatMap(\.entries).compactMap { QuotaFormatter.parseISO8601($0.capturedAt) }.max() ?? .distantPast
                return lMax < rMax
            } ?? []
        }

        func convert(_ entries: [SeedEntry]) -> [QuotaHistoryEntry] {
            entries.compactMap { item in
                guard let captured = QuotaFormatter.parseISO8601(item.capturedAt) else { return nil }
                return QuotaHistoryEntry(
                    capturedAt: captured,
                    resetsAt: QuotaFormatter.parseISO8601(item.resetsAt),
                    usedPercent: item.usedPercent
                )
            }.sorted { $0.capturedAt < $1.capturedAt }
        }

        let weekly = seriesList
            .first { $0.name == "weekly" || $0.windowMinutes == 10080 }
            .map { convert($0.entries) } ?? []
        let session = seriesList
            .first { $0.name == "session" || $0.windowMinutes == 300 }
            .map { convert($0.entries) } ?? []

        return QuotaHistoryData(weekly: weekly, session: session)
    }
}
