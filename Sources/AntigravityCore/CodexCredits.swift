import CryptoKit
import Foundation

public enum CodexCredits: Sendable, Equatable {
    case balance(Double), unlimited, available, unavailable

    static func parse(_ object: [String: Any]?) -> Self? {
        guard let object else { return nil }
        if object["unlimited"] as? Bool == true { return .unlimited }
        let raw = object["balance"]
        var amount: Double?
        if let s = raw as? String { amount = Double(s) }
        if let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { amount = n.doubleValue }
        if let amount, amount.isFinite { return .balance(amount) }
        guard let has = (object["hasCredits"] ?? object["has_credits"]) as? Bool else { return nil }
        return has ? .available : .unavailable
    }
}

public struct CreditReading: Codable, Equatable, Sendable {
    public let date: Date
    public let balance: Double
    let reset: Date
    let plan: String?
    let owner: Data?
    let exhausted: Bool

    static func ownerKey(_ account: String?) -> Data? {
        guard let account, !account.isEmpty else { return nil }
        return Data(SHA256.hash(data: Data(account.utf8)))
    }
}

public extension QuotaSnapshot {
    var creditReading: CreditReading? {
        guard case let .balance(value) = credits,
              let reset = groups.first(where: { $0.id == "codex" })?.buckets
                .first(where: { $0.windowKind == .weekly })?.resetTime,
              reset > fetchedAt else { return nil }
        return CreditReading(date: fetchedAt, balance: value, reset: reset, plan: plan,
                             owner: CreditReading.ownerKey(creditAccount), exhausted: exhaustedUntil != nil)
    }

    var exhaustedUntil: Date? {
        groups.first(where: { $0.id == "codex" })?.buckets.compactMap { bucket -> Date? in
            guard bucket.remainingFraction == 0, bucket.windowKind != .other,
                  let reset = bucket.resetTime, reset > fetchedAt else { return nil }
            return reset
        }.max()
    }
}

/// A balance is shared across products. Differences are net changes, never per-request charges.
public struct CreditTrend: Sendable {
    public let readings: [CreditReading]
    public let netUsed: Double?
    public let hourlyRate: Double?
    public let rateSpan: TimeInterval
    public let end: Date?
    public let atReset: Double?
    public var runOut: Date? { atReset == 0 ? end : nil }

    public init?(snapshot: QuotaSnapshot, local: [CreditReading], live: [CreditReading]) {
        guard let current = snapshot.creditReading else { return nil }
        // Concurrent threads can replay older balances, so never sum individual drops.
        let start = current.reset.addingTimeInterval(-604800)
        var bins = [Int: CreditReading]()
        for samples in [local, live] {
            var latest = [Int: CreditReading]()
            for p in samples where current.owner != nil && p.owner == current.owner && p.plan == current.plan &&
                abs(p.reset.timeIntervalSince(current.reset)) < 300 &&
                p.date >= start && p.date < current.date && p.balance.isFinite {
                let minute = Int(p.date.timeIntervalSince(start) / 60)
                if latest[minute]?.date ?? .distantPast < p.date { latest[minute] = p }
            }
            bins.merge(latest) { _, newer in newer }
        }
        bins[Int(current.date.timeIntervalSince(start) / 60)] = current
        let points = bins.values.sorted { $0.date < $1.date }
        readings = points
        netUsed = points.count > 1 ? points[0].balance - current.balance : nil

        // Use elapsed time including quiet minutes. Stop at the allowance reset.
        let window = points.filter { current.date.timeIntervalSince($0.date) <= 7200 }
        var startIndex = 0
        for i in window.indices.dropFirst() {
            let prior = window[i - 1], next = window[i]
            // Overlapping threads can briefly replay a higher balance. A sustained
            // increase or a long gap breaks the pace sample (e.g. a top-up).
            let replay = i + 1 < window.count && window[i + 1].balance <= prior.balance &&
                window[i + 1].date.timeIntervalSince(next.date) <= 120
            if !prior.exhausted || next.date.timeIntervalSince(prior.date) > 1800 || (next.balance > prior.balance && !replay) {
                startIndex = i
            }
        }
        let recent = window[startIndex...]
        let first = window[startIndex]
        let span = current.date.timeIntervalSince(first.date)
        rateSpan = span
        let pairs = zip(recent, recent.dropFirst())
        let drops = pairs.filter { $0.balance > $1.balance }
        let decrease = first.balance - current.balance
        if let reset = snapshot.exhaustedUntil, current.balance > 0, decrease > 0,
           span >= 1800, drops.count >= 3,
           let last = drops.last, current.date.timeIntervalSince(last.1.date) <= 1800 {
            let rate = decrease / span
            hourlyRate = rate * 3600
            let duration = current.balance / rate
            if duration <= reset.timeIntervalSince(current.date) {
                end = current.date.addingTimeInterval(duration)
                atReset = 0
            } else {
                end = reset
                atReset = max(0, current.balance - rate * reset.timeIntervalSince(current.date))
            }
        } else {
            hourlyRate = nil
            end = nil
            atReset = nil
        }
    }
}

/// Keep live samples separate from the older, unscoped percentage history.
public actor CreditStore {
    private let url: URL
    public init(url: URL = QuotaHistoryStore.appSupportDir().appendingPathComponent("codex_credits.json")) {
        self.url = url
    }

    public func record(_ snapshot: QuotaSnapshot) -> [CreditReading] {
        guard let current = snapshot.creditReading, let owner = current.owner else { return [] }
        var history = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([CreditReading].self, from: $0) } ?? []
        history.removeAll { sample in
            if sample.reset <= current.date { return true }
            guard sample.owner == owner else { return false }
            return abs(sample.reset.timeIntervalSince(current.reset)) >= 300 || sample.date >= current.date ||
                Calendar.current.isDate(sample.date, equalTo: current.date, toGranularity: .minute)
        }
        history.append(current)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(history).write(to: url, options: .atomic)
        return history.filter { $0.owner == owner }
    }
}
