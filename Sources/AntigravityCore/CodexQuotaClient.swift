import Foundation
import Darwin

/// Only asks the local Codex client for account metadata and usage. It owns sign-in and renewal.
public actor CodexQuotaClient {
    private let executableURL: URL
    private let timeout: TimeInterval

    public init() {
        let paths = ["/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
                     "/opt/homebrew/bin/codex", "/usr/local/bin/codex",
                     "/Applications/Codex.app/Contents/Resources/codex",
                     FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/codex").path]
        executableURL = URL(fileURLWithPath: paths.first(where: FileManager.default.isExecutableFile) ?? paths[0])
        timeout = 12
    }

    init(executableURL: URL, timeout: TimeInterval) {
        self.executableURL = executableURL
        self.timeout = timeout
    }

    public func fetchSnapshot() async throws -> QuotaSnapshot {
        let data = try await request(usage: false)
        return try Self.parseSnapshot(from: data, now: Date())
    }

    public func fetchUsage() async throws -> [String: Int] {
        try Self.parseUsage(from: await request(usage: true))
    }

    private func request(usage: Bool) async throws -> Data {
        guard FileManager.default.isExecutableFile(atPath: executableURL.path) else { throw CodexQuotaError.notInstalled }
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async { [executableURL, timeout] in
                do {
                    let data = try Self.exchange(url: executableURL, timeout: timeout, usage: usage)
                    continuation.resume(returning: data)
                } catch {
                    continuation.resume(throwing: error as? CodexQuotaError ?? .invalidResponse)
                }
            }
        }
    }

    /// Keep stdin open through the matching reply. Notifications may arrive between replies.
    private static func exchange(url: URL, timeout: TimeInterval, usage: Bool) throws -> Data {
        let process = Process()
        let input = Pipe(), output = Pipe()
        process.executableURL = url
        process.arguments = ["app-server", "--listen", "stdio://"]
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (environment["PATH"] ?? "/usr/bin:/bin")
        process.environment = environment
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { throw CodexQuotaError.launchFailed }
        let reader = output.fileHandleForReading, writer = input.fileHandleForWriting
        defer {
            try? writer.close()
            try? reader.close()
            if process.isRunning { process.terminate() }
        }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var pending = Data()
        func send(_ line: String) throws { try writer.write(contentsOf: Data((line + "\n").utf8)) }
        func receive(_ id: Int) throws -> Data {
            while true {
                let remaining = deadline - ProcessInfo.processInfo.systemUptime
                guard remaining > 0 else { throw CodexQuotaError.timedOut }
                if let end = pending.firstIndex(of: 10) {
                    let data = Data(pending[..<end])
                    pending.removeSubrange(...end)
                    guard let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          message["id"] as? Int == id else { continue }
                    return data
                }
                var descriptor = pollfd(fd: reader.fileDescriptor, events: Int16(POLLIN), revents: 0)
                let status = poll(&descriptor, 1, Int32(ceil(remaining * 1000)))
                if status < 0 && errno == EINTR { continue }
                if status == 0 { throw CodexQuotaError.timedOut }
                guard status > 0, pending.count < 4_194_304 else { throw CodexQuotaError.invalidResponse }
                var bytes = [UInt8](repeating: 0, count: 16384)
                let length = Darwin.read(reader.fileDescriptor, &bytes, bytes.count)
                if length < 0 && errno == EINTR { continue }
                guard length > 0 else { throw CodexQuotaError.invalidResponse }
                pending.append(contentsOf: bytes.prefix(length))
            }
        }
        try send(#"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"Limits","version":"3.3"}}}"#)
        _ = try receive(1)
        try send(#"{"method":"initialized","params":{}}"#)
        if usage {
            try send(#"{"id":2,"method":"account/usage/read","params":{}}"#)
            return try receive(2)
        }
        try send(#"{"id":2,"method":"account/read","params":{}}"#)
        var result = try receive(2)
        try send(#"{"id":3,"method":"account/rateLimits/read","params":{}}"#)
        result.append(10)
        result.append(try receive(3))
        return result
    }

    private typealias Object = [String: Any]
    private static func result(_ data: Data, id: Int) throws -> Object {
        for line in data.split(separator: 10) {
            guard let response = try? JSONSerialization.jsonObject(with: line) as? Object,
                  response["id"] as? Int == id else { continue }
            if response["error"] != nil { throw CodexQuotaError.serverFailed }
            if let payload = response["result"] as? Object { return payload }
        }
        throw CodexQuotaError.invalidResponse
    }

    static func parseSnapshot(from data: Data, now: Date) throws -> QuotaSnapshot {
        let response = try result(data, id: 3)
        let account = try? result(data, id: 2)["account"] as? Object
        let single = (response["rateLimits"] ?? response["rate_limit"]) as? Object
        var pools = response["rateLimitsByLimitId"] as? [String: Object] ?? [:]
        if let single {
            let key = single["limitId"] as? String ?? "codex"
            if pools[key] == nil { pools[key] = single }
        }
        let keys = pools.keys.sorted { ($0 == "codex" ? 0 : 1, $0) < ($1 == "codex" ? 0 : 1, $1) }
        let groups = keys.compactMap { key -> QuotaGroup? in
            guard let pool = pools[key] else { return nil }
            let buckets = pool.keys.sorted().compactMap { field -> QuotaBucket? in
                guard let window = pool[field] as? Object,
                      let used = (window["usedPercent"] ?? window["used_percent"]) as? Double,
                      used.isFinite, used >= 0 else { return nil }
                let minutes = window["windowDurationMins"] as? Int ?? (window["limit_window_seconds"] as? Int).map { $0 / 60 }
                let reset = (window["resetsAt"] ?? window["reset_at"]) as? Double
                let kind: QuotaBucket.WindowKind = switch minutes {
                case 300: .fiveHour
                case 10080: .weekly
                default: .other
                }
                let label = minutes.map { $0 % 60 == 0 ? "\($0 / 60)-hour" : "\($0) min" } ?? field.capitalized
                return QuotaBucket(id: key + "-" + field, displayName: kind == .other ? label : kind.shortTitle,
                                   windowKind: kind, remainingFraction: max(0, 100 - used) / 100,
                                   resetTime: reset.map(Date.init(timeIntervalSince1970:)), description: nil)
            }
            guard !buckets.isEmpty else { return nil }
            let rank: (QuotaBucket) -> Int = { $0.windowKind == .weekly ? 0 : ($0.windowKind == .fiveHour ? 1 : 2) }
            let name = pool["limitName"] as? String ?? key.replacingOccurrences(of: "_", with: " ").capitalized
            return QuotaGroup(id: key, displayName: key == "codex" ? "Codex" : name, description: nil,
                              buckets: buckets.sorted { rank($0) < rank($1) })
        }
        let fallback = (single?["limitId"] as? String ?? "codex") == "codex" ? single : nil
        let pool = pools["codex"]
        let credits = CodexCredits.parse((pool?["credits"] ?? fallback?["credits"]) as? Object)
        guard !groups.isEmpty || credits != nil else { throw CodexQuotaError.noLimitsAvailable }
        return QuotaSnapshot(groups: groups, fetchedAt: now, accountEmail: account?["email"] as? String,
                             credits: credits, creditAccount: response["accountId"] as? String,
                             plan: pool?["planType"] as? String)
    }

    static func parseUsage(from data: Data) throws -> [String: Int] {
        let response = try result(data, id: 2)
        var totals = [String: Int]()
        for day in response["dailyUsageBuckets"] as? [Object] ?? [] {
            if let date = day["startDate"] as? String, let value = (day["tokens"] ?? day["totalTokens"]) as? Int,
               value >= 0 { totals[date] = value }
        }
        return totals
    }
}

public enum CodexQuotaError: LocalizedError, Sendable, Equatable {
    case notInstalled, launchFailed, timedOut, serverFailed, invalidResponse, noLimitsAvailable
    public var errorDescription: String? {
        switch self {
        case .notInstalled: "Install Codex and sign in with ChatGPT."
        case .launchFailed: "Couldn’t start Codex. Check the installation."
        case .timedOut: "Codex timed out. Try refreshing."
        case .serverFailed: "Can’t read limits. Check your ChatGPT sign-in in Codex."
        case .invalidResponse: "No response from Codex. Check for an update."
        case .noLimitsAvailable: "No limits reported for this account."
        }
    }
}
