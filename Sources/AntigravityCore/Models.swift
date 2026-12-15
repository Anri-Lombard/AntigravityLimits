import Foundation

public struct QuotaBucket: Sendable, Equatable, Identifiable {
    public enum WindowKind: String, Sendable, Equatable {
        case fiveHour = "5h"
        case weekly = "weekly"
        case other

        public var durationSeconds: TimeInterval? {
            switch self {
            case .fiveHour: 5 * 3600
            case .weekly: 7 * 24 * 3600
            case .other: nil
            }
        }

        public var shortTitle: String {
            switch self {
            case .fiveHour: "5-hour"
            case .weekly: "Weekly"
            case .other: "Quota"
            }
        }
    }

    public let id: String
    public let displayName: String
    public let windowKind: WindowKind
    public let remainingFraction: Double
    public let resetTime: Date?
    public let description: String?

    public init(
        id: String,
        displayName: String,
        windowKind: WindowKind,
        remainingFraction: Double,
        resetTime: Date?,
        description: String?
    ) {
        self.id = id
        self.displayName = displayName
        self.windowKind = windowKind
        self.remainingFraction = min(1, max(0, remainingFraction))
        self.resetTime = resetTime
        self.description = description
    }

    public var remainingPercent: Double { remainingFraction * 100 }
    public var usedPercent: Double { (1 - remainingFraction) * 100 }
}

public struct QuotaGroup: Sendable, Equatable, Identifiable {
    public let id: String
    public let displayName: String
    public let description: String?
    public let buckets: [QuotaBucket]

    public init(id: String, displayName: String, description: String?, buckets: [QuotaBucket]) {
        self.id = id
        self.displayName = displayName
        self.description = description
        self.buckets = buckets
    }

    /// Concise model list parsed from the API's group description (e.g. "Gemini 4 Neon, Gemini 4 Carbon, Gemini 4 Hydrogen").
    public var modelsSubtitle: String? {
        guard var raw = description?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let prefix = "models within this group:"
        if raw.lowercased().hasPrefix(prefix) {
            raw = String(raw.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return raw.isEmpty ? nil : raw
    }
}

public struct QuotaSnapshot: Sendable, Equatable {
    public let groups: [QuotaGroup]
    public let fetchedAt: Date
    public let accountEmail: String?

    public let credits: CodexCredits?
    let creditAccount: String?
    let plan: String?

    public init(groups: [QuotaGroup], fetchedAt: Date, accountEmail: String?, credits: CodexCredits? = nil,
                creditAccount: String? = nil, plan: String? = nil) {
        self.credits = credits
        self.creditAccount = creditAccount ?? accountEmail
        self.plan = plan
        self.groups = groups
        self.fetchedAt = fetchedAt
        self.accountEmail = accountEmail
    }

    public func bucket(id: String) -> QuotaBucket? {
        for group in groups {
            if let match = group.buckets.first(where: { $0.id == id }) {
                return match
            }
        }
        return nil
    }

    public var geminiGroup: QuotaGroup? {
        groups.first(where: { $0.buckets.contains(where: { $0.id == "gemini-weekly" || $0.id == "gemini-5h" }) })
            ?? groups.first(where: { $0.displayName.localizedCaseInsensitiveContains("gemini") })
    }

    public var claudeGroup: QuotaGroup? {
        groups.first(where: { $0.buckets.contains(where: { $0.id == "3p-weekly" || $0.id == "3p-5h" }) })
            ?? groups.first(where: {
                $0.id != geminiGroup?.id && !$0.displayName.localizedCaseInsensitiveContains("gemini")
            })
    }

    public var extraGroups: [QuotaGroup] {
        let primaryIDs = Set([geminiGroup?.id, claudeGroup?.id].compactMap { $0 })
        return groups.filter { !primaryIDs.contains($0.id) }
    }

    public var geminiWeekly: QuotaBucket? {
        bucket(id: "gemini-weekly")
            ?? geminiGroup?.buckets.first(where: { $0.windowKind == .weekly })
    }

    public var geminiFiveHour: QuotaBucket? {
        bucket(id: "gemini-5h")
            ?? geminiGroup?.buckets.first(where: { $0.windowKind == .fiveHour })
    }

    public var claudeWeekly: QuotaBucket? {
        bucket(id: "3p-weekly")
            ?? claudeGroup?.buckets.first(where: { $0.windowKind == .weekly })
    }

    public var claudeFiveHour: QuotaBucket? {
        bucket(id: "3p-5h")
            ?? claudeGroup?.buckets.first(where: { $0.windowKind == .fiveHour })
    }
}

public struct QuotaPace: Sendable, Equatable {
    /// Positive means ahead of even pace (using faster than linear); negative means behind pace (reserve).
    public let deltaPercent: Double
    public let expectedUsedPercent: Double
    public let actualUsedPercent: Double
    public let etaSeconds: TimeInterval?
    public let willLastToReset: Bool

    public var isDeficit: Bool { deltaPercent > 0.5 }
    public var isReserve: Bool { deltaPercent < -0.5 }
    public var roundedDelta: Int { Int(deltaPercent.rounded()) }

    public var signedDeltaText: String {
        let value = roundedDelta
        if value > 0 { return "+\(value)%" }
        if value < 0 { return "\(value)%" }
        return "0%"
    }

    public static func compute(for bucket: QuotaBucket, now: Date = Date()) -> QuotaPace? {
        guard let duration = bucket.windowKind.durationSeconds,
              let resetTime = bucket.resetTime
        else { return nil }

        let timeUntilReset = resetTime.timeIntervalSince(now)
        guard timeUntilReset > 0, timeUntilReset <= duration else { return nil }

        let elapsed = max(0, min(duration, duration - timeUntilReset))
        guard elapsed / duration >= 0.01 else { return nil }

        let expected = (elapsed / duration) * 100
        let actual = bucket.usedPercent
        let delta = actual - expected

        var etaSeconds: TimeInterval?
        var willLast = false

        if actual >= 100 {
            etaSeconds = 0
        } else if actual <= 0 {
            willLast = true
        } else {
            let ratePerSecond = actual / elapsed
            let remaining = 100 - actual
            let candidate = remaining / ratePerSecond
            if candidate >= timeUntilReset {
                willLast = true
            } else {
                etaSeconds = candidate
            }
        }

        return QuotaPace(
            deltaPercent: delta,
            expectedUsedPercent: expected,
            actualUsedPercent: actual,
            etaSeconds: etaSeconds,
            willLastToReset: willLast
        )
    }
}

// MARK: - Pricing Config

public struct ModelRate: Codable, Sendable, Equatable {
    public let prefix: String
    public let inputPerMillion: Double
    public let outputPerMillion: Double
    public let cacheReadPerMillion: Double
    public let cacheWritePerMillion: Double

    public init(
        prefix: String,
        inputPerMillion: Double,
        outputPerMillion: Double,
        cacheReadPerMillion: Double,
        cacheWritePerMillion: Double = 0
    ) {
        self.prefix = prefix
        self.inputPerMillion = inputPerMillion
        self.outputPerMillion = outputPerMillion
        self.cacheReadPerMillion = cacheReadPerMillion
        self.cacheWritePerMillion = cacheWritePerMillion
    }
}

public struct PricingConfig: Codable, Sendable, Equatable {
    public var asOf: String
    public var fxDate: String
    public var usdZar: Double
    public var models: [ModelRate]

    public static let defaultConfig = PricingConfig(
        asOf: "28 Nov 2026",
        fxDate: "27 Nov",
        usdZar: 17.37,
        models: [
            ModelRate(prefix: "gemini-4-neon", inputPerMillion: 3.00, outputPerMillion: 15.00, cacheReadPerMillion: 0.15),
            ModelRate(prefix: "gemini-4-hydrogen", inputPerMillion: 1.50, outputPerMillion: 7.50, cacheReadPerMillion: 0.075),
            ModelRate(prefix: "gemini-4-carbon", inputPerMillion: 2.00, outputPerMillion: 10.00, cacheReadPerMillion: 0.20),
            ModelRate(prefix: "gemini-4-argon", inputPerMillion: 2.00, outputPerMillion: 10.00, cacheReadPerMillion: 0.10),
            ModelRate(prefix: "gemini-3.8-flash", inputPerMillion: 0.75, outputPerMillion: 3.75, cacheReadPerMillion: 0.075),
            ModelRate(prefix: "gemini-3.7-flash", inputPerMillion: 0.50, outputPerMillion: 3.00, cacheReadPerMillion: 0.05),
            ModelRate(prefix: "gemini-3.1-pro", inputPerMillion: 2.00, outputPerMillion: 12.00, cacheReadPerMillion: 0.20),
            ModelRate(prefix: "claude-opus-5-5", inputPerMillion: 4.00, outputPerMillion: 20.00, cacheReadPerMillion: 0.20, cacheWritePerMillion: 5.00),
            ModelRate(prefix: "claude-sonnet-5-5", inputPerMillion: 2.00, outputPerMillion: 10.00, cacheReadPerMillion: 0.10, cacheWritePerMillion: 2.50),
            ModelRate(prefix: "claude-opus-4-6", inputPerMillion: 5.00, outputPerMillion: 25.00, cacheReadPerMillion: 0.50, cacheWritePerMillion: 6.25),
            ModelRate(prefix: "claude-sonnet-4-6", inputPerMillion: 3.00, outputPerMillion: 15.00, cacheReadPerMillion: 0.30, cacheWritePerMillion: 3.75),
        ]
    )

    public static func defaultURL() -> URL {
        QuotaHistoryStore.appSupportDir()
            .appendingPathComponent("pricing.json")
    }

    public static func loadOrSeed(at url: URL = defaultURL()) -> PricingConfig {
        if let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode(PricingConfig.self, from: data)
        {
            return decoded
        }
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(defaultConfig) {
            try? data.write(to: url, options: .atomic)
        }
        return defaultConfig
    }

    /// Longest prefix match so routing suffixes (`-tiered-high`, `-xhigh`, `-high`) reuse base pricing.
    public func rate(for model: String) -> ModelRate? {
        let lower = model.lowercased()
        var best: ModelRate?
        for candidate in models {
            let pref = candidate.prefix.lowercased()
            if lower.hasPrefix(pref) {
                if best == nil || pref.count > best!.prefix.count {
                    best = candidate
                }
            }
        }
        return best
    }

    public func costUSD(model: String, input: Int64, output: Int64, cacheRead: Int64, cacheWrite: Int64) -> (total: Double, inputCost: Double, cacheCost: Double, outputCost: Double)? {
        guard let r = rate(for: model) else { return nil }
        let inC = Double(input) * r.inputPerMillion / 1_000_000.0
        let crC = Double(cacheRead) * r.cacheReadPerMillion / 1_000_000.0
        let cwC = Double(cacheWrite) * r.cacheWritePerMillion / 1_000_000.0
        let outC = Double(output) * r.outputPerMillion / 1_000_000.0
        return (inC + crC + cwC + outC, inC, crC + cwC, outC)
    }

    /// Estimated USD saved by prompt caching relative to billing `cacheRead` at `inputPerMillion`,
    /// net of any `cacheWrite` premium above `inputPerMillion`.
    public func cacheSavedUSD(model: String, cacheRead: Int64, cacheWrite: Int64) -> Double? {
        guard let r = rate(for: model) else { return nil }
        let readSaving = Double(cacheRead) * max(0, r.inputPerMillion - r.cacheReadPerMillion) / 1_000_000.0
        let writePremium = Double(cacheWrite) * max(0, r.cacheWritePerMillion - r.inputPerMillion) / 1_000_000.0
        return max(0, readSaving - writePremium)
    }
}

// MARK: - Formatting

public enum QuotaFormatter {
    public struct MenuBarDisplay: Sendable, Equatable {
        public let primaryText: String
        public let warningSuffix: String?
        public let accessibilityText: String

        public var fullText: String {
            if let warningSuffix { return "\(primaryText) · \(warningSuffix)" }
            return primaryText
        }
    }

    public static func menuBarDisplay(
        snapshot: QuotaSnapshot?,
        forecast: Forecast?,
        now: Date = Date()
    ) -> MenuBarDisplay {
        guard let weekly = snapshot?.geminiWeekly else {
            return MenuBarDisplay(primaryText: "–", warningSuffix: nil, accessibilityText: "Antigravity limits")
        }
        if weekly.remainingFraction <= 0 {
            let untilReset = weekly.resetTime.map { max(0, $0.timeIntervalSince(now)) } ?? 0
            let suffix = untilReset > 0 ? compactDuration(untilReset) : "reset"
            return MenuBarDisplay(
                primaryText: "0%",
                warningSuffix: suffix,
                accessibilityText: "Antigravity Gemini weekly exhausted, resets in \(suffix)"
            )
        }

        let pace = QuotaPace.compute(for: weekly, now: now)
        let percent = weekly.percentText(at: now)
        let primary = pace.map { "\(percent) \($0.signedDeltaText)" } ?? percent

        if let runOut = forecast?.runOut.central, runOut < (weekly.resetTime ?? .distantFuture) {
            let eta = max(0, runOut.timeIntervalSince(now))
            let suffix = compactDuration(eta)
            return MenuBarDisplay(
                primaryText: primary,
                warningSuffix: suffix,
                accessibilityText: "Antigravity Gemini weekly \(percent) left, runs out in \(suffix)"
            )
        }

        return MenuBarDisplay(
            primaryText: primary,
            warningSuffix: nil,
            accessibilityText: "Antigravity Gemini weekly \(percent) left"
        )
    }

    public static func menuBarText(snapshot: QuotaSnapshot?, forecast: Forecast? = nil, now: Date = Date()) -> String {
        menuBarDisplay(snapshot: snapshot, forecast: forecast, now: now).fullText
    }

    public static func compactDuration(_ seconds: TimeInterval) -> String {
        let totalMinutes = max(0, Int((seconds / 60).rounded()))
        if totalMinutes == 0 { return "now" }
        let days = totalMinutes / (24 * 60)
        let hours = (totalMinutes % (24 * 60)) / 60
        let minutes = totalMinutes % 60
        if days > 0 {
            return hours > 0 ? "\(days)d \(hours)h" : "\(days)d"
        }
        if hours > 0 {
            return minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h"
        }
        return "\(minutes)m"
    }

    public static func shortDayTime(_ date: Date, now: Date = Date()) -> String {
        let fmt = DateFormatter()
        fmt.locale = .current
        let cal = Calendar.current
        if cal.isDate(date, inSameDayAs: now) {
            fmt.dateFormat = "HH:mm"
        } else {
            fmt.dateFormat = "EEE HH:mm"
        }
        return fmt.string(from: date)
    }

    public static func resetLine(for resetTime: Date?, isWeekly: Bool, now: Date = Date()) -> String? {
        guard let resetTime else { return nil }
        let remaining = resetTime.timeIntervalSince(now)
        guard remaining > 0 else { return "Resetting soon" }
        let clock = shortDayTime(resetTime, now: now)
        if isWeekly {
            return "Resets by \(clock) · \(compactDuration(remaining))"
        }
        return "Resets \(clock) · \(compactDuration(remaining))"
    }

    public static func formatZAR(_ value: Double) -> String {
        let absVal = abs(value)
        if absVal >= 100_000 {
            return String(format: "R%.0fk", value / 1_000)
        }
        if absVal >= 1_000 {
            let k = value / 1_000
            if absVal >= 10_000 {
                return String(format: "R%.1fk", k)
            }
            return String(format: "R%.1fk", k)
        }
        return String(format: "R%.0f", value)
    }

    public static func formatUSD(_ value: Double) -> String {
        let absVal = abs(value)
        if absVal >= 1_000 {
            return String(format: "$%.1fk", value / 1_000)
        }
        return String(format: "$%.0f", value)
    }

    public static func formatTokens(_ count: Int64) -> String {
        if count >= 1_000_000_000 {
            return String(format: "%.2fB tok", Double(count) / 1_000_000_000)
        }
        if count >= 1_000_000 {
            return String(format: "%.1fM tok", Double(count) / 1_000_000)
        }
        if count >= 1_000 {
            return String(format: "%.0fk tok", Double(count) / 1_000)
        }
        return "\(count) tok"
    }

    public static func shortModelName(_ raw: String) -> String {
        var name = raw.lowercased()
        for prefix in ["gemini-4-", "gemini-", "claude-"] {
            if name.hasPrefix(prefix) {
                name = String(name.dropFirst(prefix.count))
                break
            }
        }
        name = name.replacingOccurrences(of: "-tiered-", with: "-")
        name = name.replacingOccurrences(of: "opus-5-5-high", with: "opus 5.5")
        name = name.replacingOccurrences(of: "opus-5-5", with: "opus 5.5")
        name = name.replacingOccurrences(of: "sonnet-5-5-high", with: "sonnet 5.5")
        name = name.replacingOccurrences(of: "sonnet-5-5", with: "sonnet 5.5")
        return name
    }

    public static func parseISO8601(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: raw) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: raw)
    }
}

public enum QuotaSummaryParser {
    private struct SummaryPayload: Decodable {
        let groups: [GroupPayload]?
    }

    private struct GroupPayload: Decodable {
        let displayName: String?
        let description: String?
        let buckets: [BucketPayload]?
    }

    private struct BucketPayload: Decodable {
        let bucketId: String?
        let displayName: String?
        let window: String?
        let resetTime: String?
        let description: String?
        let disabled: Bool?
        let remainingFraction: Double?
    }

    public static func parse(
        data: Data,
        accountEmail: String?,
        now: Date = Date()
    ) throws -> QuotaSnapshot {
        let payload = try JSONDecoder().decode(SummaryPayload.self, from: data)
        let groups: [QuotaGroup] = (payload.groups ?? []).compactMap { group in
            let name = group.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Quota"
            let buckets: [QuotaBucket] = (group.buckets ?? []).compactMap { bucket in
                guard bucket.disabled != true,
                      let id = bucket.bucketId?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !id.isEmpty,
                      let remaining = bucket.remainingFraction
                else { return nil }

                let kind: QuotaBucket.WindowKind = switch bucket.window?.lowercased() {
                case "5h", "5-hour", "session": .fiveHour
                case "weekly", "7d": .weekly
                default:
                    if id.contains("weekly") { .weekly }
                    else if id.contains("5h") { .fiveHour }
                    else { .other }
                }

                return QuotaBucket(
                    id: id,
                    displayName: bucket.displayName ?? kind.shortTitle,
                    windowKind: kind,
                    remainingFraction: remaining,
                    resetTime: QuotaFormatter.parseISO8601(bucket.resetTime),
                    description: bucket.description
                )
            }
            guard !buckets.isEmpty else { return nil }
            let sortedBuckets = buckets.sorted { lhs, rhs in
                let rank: (QuotaBucket.WindowKind) -> Int = {
                    switch $0 {
                    case .weekly: 0
                    case .fiveHour: 1
                    case .other: 2
                    }
                }
                return rank(lhs.windowKind) < rank(rhs.windowKind)
            }
            return QuotaGroup(
                id: name.lowercased(),
                displayName: name,
                description: group.description,
                buckets: sortedBuckets
            )
        }
        guard !groups.isEmpty else {
            throw QuotaError.parseFailed("No quota groups in response.")
        }
        let orderedGroups = groups.sorted { lhs, rhs in
            let lIsGemini = lhs.displayName.localizedCaseInsensitiveContains("gemini")
            let rIsGemini = rhs.displayName.localizedCaseInsensitiveContains("gemini")
            if lIsGemini != rIsGemini { return lIsGemini }
            return lhs.displayName < rhs.displayName
        }
        return QuotaSnapshot(groups: orderedGroups, fetchedAt: now, accountEmail: accountEmail)
    }
}

public enum QuotaError: LocalizedError, Sendable {
    case notSignedIn
    case tokenRefreshFailed(String)
    case httpError(Int, String)
    case parseFailed(String)
    case oauthClientUnavailable
    case loginFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notSignedIn: "Not signed in. Click Sign In to connect your Google account."
        case let .tokenRefreshFailed(msg): "Token refresh failed: \(msg)"
        case let .httpError(code, msg): "API error (HTTP \(code)): \(msg)"
        case let .parseFailed(msg): "Parse error: \(msg)"
        case .oauthClientUnavailable: "OAuth client credentials missing."
        case let .loginFailed(msg): "Sign-in failed: \(msg)"
        }
    }
}
