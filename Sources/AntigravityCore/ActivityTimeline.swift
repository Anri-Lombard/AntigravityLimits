import Foundation

/// Local activity and account allowance are deliberately different units.
public struct ActivityTotals: Sendable {
    public var tokens = TokenUsage()
    public var inputCost = 0.0
    public var cacheCost = 0.0
    public var outputCost = 0.0
    public var savings = 0.0
    public var unpriced: Int64 = 0
    public var cost: Double { inputCost + cacheCost + outputCost }
    public init() {}

    public mutating func add(_ other: ActivityTotals) {
        tokens.add(other.tokens)
        inputCost += other.inputCost
        outputCost += other.outputCost
        cacheCost += other.cacheCost
        savings += other.savings
        unpriced += other.unpriced
    }
}

public struct ActivitySlice: Sendable, Identifiable {
    public let id: Date
    public var models: [String: ActivityTotals] = [:]
    public var total = ActivityTotals()
    public init(id: Date) { self.id = id }

    mutating func add(_ amount: ActivityTotals, model: String) {
        models[model, default: .init()].add(amount)
        total.add(amount)
    }

    public static func combined(_ slices: [ActivitySlice]) -> ActivitySlice {
        var result = ActivitySlice(id: slices.first?.id ?? .distantPast)
        for slice in slices {
            for (model, amount) in slice.models { result.add(amount, model: model) }
        }
        return result
    }
}

public struct ActivityTimeline: Sendable {
    public let days: [ActivitySlice]
    public let hours: [Date: [ActivitySlice]]
    public let recent: [ActivitySlice]
    public let pricing: PricingConfig?
    public var today: ActivityTotals? { days.last?.total }

    public init(usage: UsageCacheSnapshot, pricing: PricingConfig?, now: Date, fiveMinutes: [Int64: [String: TokenUsage]] = [:], calendar: Calendar = .current, codex: Bool = false) {
        self.pricing = pricing
        let last = Int64(now.timeIntervalSince1970) / 300
        recent = fiveMinutes.isEmpty ? [] : (last - 23...last).map { index in
            var slice = ActivitySlice(id: Date(timeIntervalSince1970: Double(index * 300)))
            for (model, usage) in fiveMinutes[index] ?? [:] {
                let amount = Self.priced(usage, model: model, pricing: pricing)
                slice.add(amount, model: PricingConfig.codexDisplayModel(model))
            }
            return slice
        }
        let today = calendar.startOfDay(for: now)
        let first = calendar.date(byAdding: .day, value: codex || pricing == nil ? -29 : -89, to: today) ?? today
        var byDay = [Date: ActivitySlice]()
        var byHour = [Date: ActivitySlice]()
        for (index, map) in usage.halfHours {
            let date = Date(timeIntervalSince1970: Double(index) * 1800)
            guard date >= first, date <= now, let hour = calendar.dateInterval(of: .hour, for: date)?.start else { continue }
            let day = calendar.startOfDay(for: date)
            for (name, tokens) in map where tokens.totalTokens > 0 {
                let amount = Self.priced(tokens, model: name, pricing: pricing)
                let displayName = PricingConfig.codexDisplayModel(name)
                byDay[day, default: ActivitySlice(id: day)].add(amount, model: displayName)
                byHour[hour, default: ActivitySlice(id: hour)].add(amount, model: displayName)
            }
        }
        var series = [ActivitySlice]()
        var profiles = [Date: [ActivitySlice]]()
        if var day = byDay.keys.min() {
            while day <= today, let next = calendar.date(byAdding: .day, value: 1, to: day), day < next {
                series.append(byDay[day] ?? ActivitySlice(id: day))
                let times = stride(from: day, to: next, by: 3600)
                profiles[day] = times.map { byHour[$0] ?? ActivitySlice(id: $0) }
                day = next
            }
        }
        days = series
        hours = profiles
    }

    private static func priced(_ tokens: TokenUsage, model: String, pricing: PricingConfig?) -> ActivityTotals {
        var amount = ActivityTotals()
        amount.tokens = tokens
        guard let pricing else { return amount }
        let baseModel = PricingConfig.codexDisplayModel(model)
        guard let cost = pricing.costUSD(model: baseModel, input: tokens.inputTokens, output: tokens.outputTokens, cacheRead: tokens.cacheReadTokens, cacheWrite: tokens.cacheWriteTokens) else {
            amount.unpriced = tokens.totalTokens
            return amount
        }
        let isLong = PricingConfig.isCodexLongContext(model) && PricingConfig.supportsCodexLongContextPricing(model)
        amount.inputCost = cost.inputCost * (isLong ? 2 : 1) * pricing.usdZar
        amount.cacheCost = cost.cacheCost * (isLong ? 2 : 1) * pricing.usdZar
        amount.outputCost = cost.outputCost * (isLong ? 1.5 : 1) * pricing.usdZar
        amount.savings = (pricing.cacheSavedUSD(model: baseModel, cacheRead: tokens.cacheReadTokens, cacheWrite: tokens.cacheWriteTokens) ?? 0) * (isLong ? 2 : 1) * pricing.usdZar
        return amount
    }
}

public extension QuotaHistoryData {
    /// Live readings win. Logs supply older samples, never a replacement for live status.
    func including(_ logs: QuotaHistoryData) -> QuotaHistoryData {
        func merge(_ live: [QuotaHistoryEntry], _ local: [QuotaHistoryEntry]) -> [QuotaHistoryEntry] {
            var byMinute = [Int64: QuotaHistoryEntry]()
            for entry in local + live {
                let minute = Int64(entry.capturedAt.timeIntervalSince1970 / 60)
                byMinute[minute] = entry
            }
            return byMinute.values.sorted { $0.capturedAt < $1.capturedAt }
        }
        return .init(weekly: merge(weekly, logs.weekly), session: merge(session, logs.session))
    }
}
