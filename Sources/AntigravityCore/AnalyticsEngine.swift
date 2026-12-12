import CoreGraphics
import Foundation

public struct Forecast: Sendable, Equatable {
    public enum Quality: Sendable, Equatable {
        case bootstrap(days: Int)
        case rough
        case none
    }

    public struct Quantiles: Sendable, Equatable {
        public let p10: Double
        public let p50: Double
        public let p90: Double
    }

    public struct RunOutDates: Sendable, Equatable {
        public let early: Date?
        public let central: Date?
        public let late: Date?
    }

    public struct Curves: Sendable, Equatable {
        public let p10: [CGPoint]
        public let p50: [CGPoint]
        public let p90: [CGPoint]
    }

    public let cycleStart: Date
    public let reset: Date
    public let now: Date
    public let usedNow: Double
    /// Forecasted % USED at scheduled reset.
    public let atReset: Quantiles
    public let runOut: RunOutDates
    public let straightLineUsedAtReset: Double
    public let recent24hUsedAtReset: Double?
    /// Points are `(elapsedSecondsFromCycleStart, remainingPercent)`.
    public let curves: Curves
    public let quality: Quality

    public var p50RunsOut: Bool { runOut.central != nil || atReset.p50 >= 100 }
    public var p90RunsOut: Bool { runOut.early != nil || atReset.p90 >= 100 }

    public var remainingAtReset: Quantiles {
        Quantiles(
            p10: max(0, 100 - atReset.p90),
            p50: max(0, 100 - atReset.p50),
            p90: max(0, 100 - atReset.p10)
        )
    }
}

public struct TodayVsUsual: Sendable, Equatable {
    public let todayZAR: Double
    public let medianZAR: Double
    public let nDays: Int

    public var ratio: Double? {
        guard medianZAR >= 100, nDays >= 5 else { return nil }
        return todayZAR / medianZAR
    }
}

public struct CostSummary: Sendable, Equatable {
    public let todayUSD: Double
    public let cycleUSD: Double
    public let todayProjUSD: Double?
    public let unpricedTokens: [String: Int64]

    public var hasUnpriced: Bool { !unpricedTokens.isEmpty }
    public var totalUnpricedTokens: Int64 { unpricedTokens.values.reduce(0, +) }
}

/// Compact (<1 KB) summary cached on the main thread for menu bar & dropdown rendering.
public struct MenuInsights: Sendable, Equatable {
    public let forecast: Forecast?
    public let sessionForecast: Forecast?
    public let todayVsUsual: TodayVsUsual?
    public let cost: CostSummary
    public let valuePerWeeklyPctUSD: Double?
    public let usdToZAR: Double
    public let pricingAsOf: String
    public let fxDate: String
    public let earlyResetCount: Int
    public let cycleCount: Int
    public let cycleDay: Int
    /// Current cycle `(elapsedSeconds, remainingPercent)` points (<= 60) for menu sparkline.
    public let sparkline: [CGPoint]
    public let isIndexing: Bool
    public let historyDays: Int
}

public struct PriorCycleSeries: Sendable, Equatable {
    public let start: Date
    public let points: [CGPoint] // (elapsedSeconds, remainingPercent)
    public let endedEarlyAtRemaining: Double?
}

public struct ModelCostItem: Sendable, Equatable {
    public let model: String
    public let costUSD: Double?
    public let tokens: Int64
    public let calls: Int32
    public let inputTokens: Int64
    public let cacheReadTokens: Int64
    public let outputTokens: Int64
    public let inputCostUSD: Double
    public let cacheCostUSD: Double
    public let outputCostUSD: Double
    public let cacheSavedUSD: Double

    public init(
        model: String,
        costUSD: Double?,
        tokens: Int64,
        calls: Int32 = 0,
        inputTokens: Int64 = 0,
        cacheReadTokens: Int64 = 0,
        outputTokens: Int64 = 0,
        inputCostUSD: Double = 0,
        cacheCostUSD: Double = 0,
        outputCostUSD: Double = 0,
        cacheSavedUSD: Double = 0
    ) {
        self.model = model
        self.costUSD = costUSD
        self.tokens = tokens
        self.calls = calls
        self.inputTokens = inputTokens
        self.cacheReadTokens = cacheReadTokens
        self.outputTokens = outputTokens
        self.inputCostUSD = inputCostUSD
        self.cacheCostUSD = cacheCostUSD
        self.outputCostUSD = outputCostUSD
        self.cacheSavedUSD = cacheSavedUSD
    }
}

public struct DailyCostBar: Sendable, Equatable {
    public let dayStart: Date
    public let isToday: Bool
    public let isPartialFirstDay: Bool
    public let totalUSD: Double
    public let unpricedTokens: Int64
    public let models: [ModelCostItem]
    public let inputCostUSD: Double
    public let cacheCostUSD: Double
    public let outputCostUSD: Double
    public let cacheSavedUSD: Double
    public let calls: Int32
    public let totalTokens: Int64
    public let inputTokens: Int64
    public let cacheReadTokens: Int64
    public let outputTokens: Int64
    /// 24 local hourly USD totals (`0..<24`).
    public let hourlyUSD: [Double]
    public let cacheHitRate: Double?
    /// Ratio vs median full-day spend (`>= 3` full days). On `isToday`, uses intraday time-matched
    /// `todayVsUsual?.ratio` (never partial-day vs full-day). `nil` on `isPartialFirstDay` or 0-spend days.
    public let vsUsualRatio: Double?

    /// Backward-compatible alias for `totalUSD`.
    public var costUSD: Double { totalUSD }

    public init(
        dayStart: Date,
        isToday: Bool,
        isPartialFirstDay: Bool = false,
        totalUSD: Double,
        unpricedTokens: Int64 = 0,
        models: [ModelCostItem] = [],
        inputCostUSD: Double = 0,
        cacheCostUSD: Double = 0,
        outputCostUSD: Double = 0,
        cacheSavedUSD: Double = 0,
        calls: Int32 = 0,
        totalTokens: Int64 = 0,
        inputTokens: Int64 = 0,
        cacheReadTokens: Int64 = 0,
        outputTokens: Int64 = 0,
        hourlyUSD: [Double] = [Double](repeating: 0, count: 24),
        cacheHitRate: Double? = nil,
        vsUsualRatio: Double? = nil
    ) {
        self.dayStart = dayStart
        self.isToday = isToday
        self.isPartialFirstDay = isPartialFirstDay
        self.totalUSD = totalUSD
        self.unpricedTokens = unpricedTokens
        self.models = models
        self.inputCostUSD = inputCostUSD
        self.cacheCostUSD = cacheCostUSD
        self.outputCostUSD = outputCostUSD
        self.cacheSavedUSD = cacheSavedUSD
        self.calls = calls
        self.totalTokens = totalTokens
        self.inputTokens = inputTokens
        self.cacheReadTokens = cacheReadTokens
        self.outputTokens = outputTokens
        self.hourlyUSD = hourlyUSD
        self.cacheHitRate = cacheHitRate
        self.vsUsualRatio = vsUsualRatio
    }
}

public struct DayHighlight: Sendable, Equatable {
    public let dayStart: Date
    public let totalUSD: Double
    public let topModel: String?
    public let calls: Int32

    public init(dayStart: Date, totalUSD: Double, topModel: String?, calls: Int32) {
        self.dayStart = dayStart
        self.totalUSD = totalUSD
        self.topModel = topModel
        self.calls = calls
    }
}

public struct ModelShare: Sendable, Equatable {
    public let model: String
    public let costUSD: Double
    public let share: Double

    public init(model: String, costUSD: Double, share: Double) {
        self.model = model
        self.costUSD = costUSD
        self.share = share
    }
}

public struct UsageInsights: Sendable, Equatable {
    public let cacheHitRate: Double?
    public let cacheSavedUSD: Double
    public let cacheSavingsMultiplier: Double?
    public let cycleCacheHitRate: Double?
    public let cycleCacheSavedUSD: Double
    public let peakDay: DayHighlight?
    public let lightestFullDay: DayHighlight?
    public let medianFullDayUSD: Double?
    public let meanFullDayUSD: Double?
    public let fullDayCount: Int
    public let projected30dUSD: Double?
    public let dominantHistoryModel: ModelShare?
    public let dominantCycleModel: ModelShare?
    public let allHistoryModels: [ModelCostItem]
    /// Canonical model ordering across all history (descending by USD cost, then tokens) so
    /// stacked-bar palette colors stay consistent across every day.
    public let orderedModelKeys: [String]
    /// 24 local hourly mean USD values across completed full active days (`0..<24`).
    public let typicalHourlyUSD: [Double]
    public let totalHistoryUSD: Double
    public let totalHistoryCalls: Int32
    public let totalHistoryTokens: Int64

    public init(
        cacheHitRate: Double? = nil,
        cacheSavedUSD: Double = 0,
        cacheSavingsMultiplier: Double? = nil,
        cycleCacheHitRate: Double? = nil,
        cycleCacheSavedUSD: Double = 0,
        peakDay: DayHighlight? = nil,
        lightestFullDay: DayHighlight? = nil,
        medianFullDayUSD: Double? = nil,
        meanFullDayUSD: Double? = nil,
        fullDayCount: Int = 0,
        projected30dUSD: Double? = nil,
        dominantHistoryModel: ModelShare? = nil,
        dominantCycleModel: ModelShare? = nil,
        allHistoryModels: [ModelCostItem] = [],
        orderedModelKeys: [String] = [],
        typicalHourlyUSD: [Double] = [Double](repeating: 0, count: 24),
        totalHistoryUSD: Double = 0,
        totalHistoryCalls: Int32 = 0,
        totalHistoryTokens: Int64 = 0
    ) {
        self.cacheHitRate = cacheHitRate
        self.cacheSavedUSD = cacheSavedUSD
        self.cacheSavingsMultiplier = cacheSavingsMultiplier
        self.cycleCacheHitRate = cycleCacheHitRate
        self.cycleCacheSavedUSD = cycleCacheSavedUSD
        self.peakDay = peakDay
        self.lightestFullDay = lightestFullDay
        self.medianFullDayUSD = medianFullDayUSD
        self.meanFullDayUSD = meanFullDayUSD
        self.fullDayCount = fullDayCount
        self.projected30dUSD = projected30dUSD
        self.dominantHistoryModel = dominantHistoryModel
        self.dominantCycleModel = dominantCycleModel
        self.allHistoryModels = allHistoryModels
        self.orderedModelKeys = orderedModelKeys
        self.typicalHourlyUSD = typicalHourlyUSD
        self.totalHistoryUSD = totalHistoryUSD
        self.totalHistoryCalls = totalHistoryCalls
        self.totalHistoryTokens = totalHistoryTokens
    }
}

public struct TodayProjectionZAR: Sendable, Equatable {
    public let p50: Double
    public let low: Double
    public let high: Double
}

public struct CostComponentShares: Sendable, Equatable {
    public let inputShare: Double
    public let cacheShare: Double
    public let outputShare: Double
}

/// Rich model built off-main on demand when "Usage & Forecast" opens, dropped on window close.
public struct WindowModel: Sendable, Equatable {
    public let generatedAt: Date
    public let snapshot: QuotaSnapshot?
    public let insights: MenuInsights
    public let cycleStart: Date
    public let cycleReset: Date
    public let currentCyclePoints: [CGPoint] // (elapsedSeconds, remainingPercent)
    public let priorCycles: [PriorCycleSeries]
    /// 48 half-hour cumulative ZAR bins (index 0..47 -> 00:30 .. 24:00).
    public let todayCumulativeZAR: [Double]
    public let currentHalfHourBin: Int
    public let priorMedianCumulativeZAR: [Double]
    public let priorMinCumulativeZAR: [Double]
    public let priorMaxCumulativeZAR: [Double]
    public let priorDayCount: Int
    public let todayProjZAR: TodayProjectionZAR?
    public let busiestHoursText: String?
    public let dailyCosts: [DailyCostBar]
    public let cycleModels: [ModelCostItem]
    public let costComponentShares: CostComponentShares?
    public let historyStartDate: Date?
    public let typicalDailyBurnPct: Double?
    public let currentDailyBurnPct: Double?
    public let usageInsights: UsageInsights
}

public enum AnalyticsEngine {
    private static let weeklySeconds: TimeInterval = 7 * 24 * 3600
    private static let sessionSeconds: TimeInterval = 5 * 3600

    public static func buildMenuInsights(
        snapshot: QuotaSnapshot?,
        history: QuotaHistoryData,
        usage: UsageCacheSnapshot,
        pricing: PricingConfig,
        isIndexing: Bool,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> MenuInsights {
        let cycles = segmentWeeklyCycles(entries: history.weekly, liveBucket: snapshot?.geminiWeekly, now: now)
        let earlyCount = cycles.dropLast().filter { $0.endedEarly }.count
        let cycleCount = cycles.count

        let hourShares = computeHourOfDayShareCurve(usage: usage, pricing: pricing, now: now, calendar: calendar)
        let dailyBurnSamples = computeFullDayWeeklyBurns(cycles: cycles, now: now, calendar: calendar)

        let activeCycle = cycles.last
        let cycleStart: Date
        let resetDate: Date
        if let live = snapshot?.geminiWeekly, let r = live.resetTime {
            resetDate = r
            cycleStart = r.addingTimeInterval(-weeklySeconds)
        } else if let ac = activeCycle {
            cycleStart = ac.start
            resetDate = ac.scheduledReset
        } else {
            cycleStart = now
            resetDate = now.addingTimeInterval(weeklySeconds)
        }

        let elapsedDays = max(0, now.timeIntervalSince(cycleStart) / 86400.0)
        let cycleDay = min(7, max(1, Int(floor(elapsedDays)) + 1))

        let currentEntries = activeCycle?.entries ?? []
        let sparkline = downsamplePoints(
            currentEntries.map {
                CGPoint(
                    x: max(0, min(weeklySeconds, $0.capturedAt.timeIntervalSince(cycleStart))),
                    y: $0.remainingPercent
                )
            },
            maxCount: 60
        )

        let weeklyForecast = computeWeeklyForecast(
            liveBucket: snapshot?.geminiWeekly,
            cycleStart: cycleStart,
            resetDate: resetDate,
            currentEntries: currentEntries,
            dailyBurns: dailyBurnSamples,
            hourShares: hourShares,
            now: now,
            calendar: calendar
        )

        let sessionForecast = computeSessionForecast(
            liveBucket: snapshot?.geminiFiveHour,
            sessionEntries: history.session,
            hourShares: hourShares,
            now: now,
            calendar: calendar
        )

        let costAnalysis = computeCostAndBaseline(
            usage: usage,
            pricing: pricing,
            cycleStart: cycleStart,
            now: now,
            calendar: calendar
        )

        let valuePerPct = computeValuePerWeeklyPct(
            cycles: cycles,
            usage: usage,
            pricing: pricing
        )

        return MenuInsights(
            forecast: weeklyForecast,
            sessionForecast: sessionForecast,
            todayVsUsual: costAnalysis.todayVsUsual,
            cost: costAnalysis.summary,
            valuePerWeeklyPctUSD: valuePerPct,
            usdToZAR: pricing.usdZar,
            pricingAsOf: pricing.asOf,
            fxDate: pricing.fxDate,
            earlyResetCount: earlyCount,
            cycleCount: max(1, cycleCount),
            cycleDay: cycleDay,
            sparkline: sparkline,
            isIndexing: isIndexing,
            historyDays: costAnalysis.historyDays
        )
    }

    public static func buildWindowModel(
        snapshot: QuotaSnapshot?,
        history: QuotaHistoryData,
        usage: UsageCacheSnapshot,
        pricing: PricingConfig,
        isIndexing: Bool,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> WindowModel {
        let insights = buildMenuInsights(
            snapshot: snapshot,
            history: history,
            usage: usage,
            pricing: pricing,
            isIndexing: isIndexing,
            now: now,
            calendar: calendar
        )
        let cycles = segmentWeeklyCycles(entries: history.weekly, liveBucket: snapshot?.geminiWeekly, now: now)
        let activeCycle = cycles.last
        let cycleStart: Date
        let cycleReset: Date
        if let live = snapshot?.geminiWeekly, let r = live.resetTime {
            cycleReset = r
            cycleStart = r.addingTimeInterval(-weeklySeconds)
        } else if let ac = activeCycle {
            cycleStart = ac.start
            cycleReset = ac.scheduledReset
        } else {
            cycleStart = now
            cycleReset = now.addingTimeInterval(weeklySeconds)
        }

        let currentCyclePoints: [CGPoint] = (activeCycle?.entries ?? []).map {
            CGPoint(
                x: max(0, min(weeklySeconds, $0.capturedAt.timeIntervalSince(cycleStart))),
                y: $0.remainingPercent
            )
        }

        // Prior cycles >= 12h long.
        let priorCycles: [PriorCycleSeries] = cycles.dropLast().compactMap { c in
            guard let first = c.entries.first, let last = c.entries.last else { return nil }
            guard last.capturedAt.timeIntervalSince(first.capturedAt) >= 12 * 3600 else { return nil }
            let pts = downsamplePoints(
                c.entries.map {
                    CGPoint(
                        x: max(0, min(weeklySeconds, $0.capturedAt.timeIntervalSince(c.start))),
                        y: $0.remainingPercent
                    )
                },
                maxCount: 120
            )
            return PriorCycleSeries(
                start: c.start,
                points: pts,
                endedEarlyAtRemaining: c.endedEarly ? last.remainingPercent : nil
            )
        }

        let costAnalysis = computeCostAndBaseline(
            usage: usage,
            pricing: pricing,
            cycleStart: cycleStart,
            now: now,
            calendar: calendar
        )

        let dailyBurns = computeFullDayWeeklyBurns(cycles: cycles, now: now, calendar: calendar)
        let typicalBurn = dailyBurns.isEmpty ? nil : dailyBurns.reduce(0, +) / Double(dailyBurns.count)
        let elapsedDays = max(0.25, now.timeIntervalSince(cycleStart) / 86400.0)
        let currentBurn = snapshot?.geminiWeekly.map { $0.usedPercent / elapsedDays }

        return WindowModel(
            generatedAt: now,
            snapshot: snapshot,
            insights: insights,
            cycleStart: cycleStart,
            cycleReset: cycleReset,
            currentCyclePoints: currentCyclePoints,
            priorCycles: priorCycles,
            todayCumulativeZAR: costAnalysis.todayBinsZAR,
            currentHalfHourBin: costAnalysis.currentBin,
            priorMedianCumulativeZAR: costAnalysis.medianBinsZAR,
            priorMinCumulativeZAR: costAnalysis.minBinsZAR,
            priorMaxCumulativeZAR: costAnalysis.maxBinsZAR,
            priorDayCount: costAnalysis.priorFullDays,
            todayProjZAR: costAnalysis.todayProjZAR,
            busiestHoursText: costAnalysis.busiestHoursText,
            dailyCosts: costAnalysis.dailyCosts,
            cycleModels: costAnalysis.cycleModels,
            costComponentShares: costAnalysis.componentShares,
            historyStartDate: costAnalysis.historyStartDate,
            typicalDailyBurnPct: typicalBurn,
            currentDailyBurnPct: currentBurn,
            usageInsights: costAnalysis.usageInsights
        )
    }

    // MARK: - Cycle Segmentation

    private struct WeeklyCycle {
        let start: Date
        let scheduledReset: Date
        var entries: [QuotaHistoryEntry]
        var endedEarly: Bool
    }

    private static func segmentWeeklyCycles(
        entries: [QuotaHistoryEntry],
        liveBucket: QuotaBucket?,
        now: Date
    ) -> [WeeklyCycle] {
        var all = entries
        if let live = liveBucket {
            let liveEntry = QuotaHistoryEntry(capturedAt: now, resetsAt: live.resetTime, usedPercent: live.usedPercent)
            if let last = all.last {
                if now.timeIntervalSince(last.capturedAt) > 10 {
                    all.append(liveEntry)
                }
            } else {
                all.append(liveEntry)
            }
        }
        all.sort { $0.capturedAt < $1.capturedAt }

        var cycles: [WeeklyCycle] = []
        var current: [QuotaHistoryEntry] = []
        var currentReset: Date?
        var baseline: QuotaHistoryEntry?

        for entry in all {
            guard let r = entry.resetsAt else { continue }
            // Ignore idle 0% sliding resets before first use unless we already have active points.
            if current.isEmpty && entry.usedPercent <= 0.001 {
                baseline = entry
                continue
            }

            if let prevReset = currentReset {
                let resetShift = r.timeIntervalSince(prevReset)
                let lastUsed = current.last?.usedPercent ?? 0
                let droppedSharply = lastUsed - entry.usedPercent > 2.0
                if abs(resetShift) > 3600 || droppedSharply {
                    let endedEarly = (current.last?.capturedAt ?? now) < prevReset.addingTimeInterval(-3600)
                    cycles.append(WeeklyCycle(
                        start: prevReset.addingTimeInterval(-weeklySeconds),
                        scheduledReset: prevReset,
                        entries: current,
                        endedEarly: endedEarly
                    ))
                    current = []
                    currentReset = nil
                    if entry.usedPercent <= 0.001 { baseline = entry; continue }
                }
            }

            // An observed zero with the same reset is a real baseline for the first increase.
            if current.isEmpty, let zero = baseline, let reset = zero.resetsAt,
               abs(r.timeIntervalSince(reset)) <= 300 {
                current.append(zero)
            }
            baseline = nil
            current.append(entry)
            currentReset = r
        }

        if let r = currentReset, !current.isEmpty {
            cycles.append(WeeklyCycle(
                start: r.addingTimeInterval(-weeklySeconds),
                scheduledReset: r,
                entries: current,
                endedEarly: false
            ))
        }
        return cycles
    }

    // MARK: - Daily Burn Samples (clamping nightly negative drifts)

    private static func computeFullDayWeeklyBurns(
        cycles: [WeeklyCycle],
        now: Date,
        calendar: Calendar
    ) -> [Double] {
        let todayStart = calendar.startOfDay(for: now)
        var burnByDay: [Date: Double] = [:]
        var coverageByDay: [Date: (first: Date, last: Date)] = [:]

        for cycle in cycles {
            let pts = cycle.entries
            guard pts.count >= 2 else { continue }
            for i in 1..<pts.count {
                let prev = pts[i - 1]
                let curr = pts[i]
                let dt = curr.capturedAt.timeIntervalSince(prev.capturedAt)
                guard dt > 0, dt <= 18 * 3600 else { continue }
                // Clamp nightly negative drift (0.2–0.9 pts) to 0.
                let delta = max(0, curr.usedPercent - prev.usedPercent)
                let day = calendar.startOfDay(for: curr.capturedAt)
                guard day < todayStart else { continue }
                burnByDay[day, default: 0] += delta
                if let cov = coverageByDay[day] {
                    coverageByDay[day] = (min(cov.first, prev.capturedAt), max(cov.last, curr.capturedAt))
                } else {
                    coverageByDay[day] = (prev.capturedAt, curr.capturedAt)
                }
            }
        }

        // Keep full days (>= 14 hours span) with non-negative burn.
        var samples: [Double] = []
        for (day, burn) in burnByDay.sorted(by: { $0.key < $1.key }) {
            if let cov = coverageByDay[day], cov.last.timeIntervalSince(cov.first) >= 14 * 3600 {
                samples.append(burn)
            }
        }
        return Array(samples.suffix(21))
    }

    /// Uses Codex quota readings for the forecast and local tokens only to learn busy hours.
    public static func codexForecast(bucket: QuotaBucket, history: QuotaHistoryData, usage: UsageCacheSnapshot,
                                     now: Date, calendar: Calendar = .current) -> Forecast? {
        guard let reset = bucket.resetTime, reset > now else { return nil }
        let weights = computeHourOfDayShareCurve(usage: usage, pricing: nil, now: now, calendar: calendar)
        if bucket.windowKind == .fiveHour {
            return computeSessionForecast(liveBucket: bucket, sessionEntries: history.session, hourShares: weights,
                                          now: now, calendar: calendar)
        }
        guard bucket.windowKind == .weekly, reset.timeIntervalSince(now) <= weeklySeconds else { return nil }
        let cycles = segmentWeeklyCycles(entries: history.weekly, liveBucket: bucket, now: now)
        guard let active = cycles.last, abs(active.scheduledReset.timeIntervalSince(reset)) < 300 else { return nil }
        let days = computeFullDayWeeklyBurns(cycles: cycles, now: now, calendar: calendar)
        return computeWeeklyForecast(liveBucket: bucket, cycleStart: reset.addingTimeInterval(-weeklySeconds),
                                     resetDate: reset, currentEntries: active.entries, dailyBurns: days,
                                     hourShares: weights, now: now, calendar: calendar)
    }

    // MARK: - Hour-of-Day Share Curve S(h)

    /// Returns 25 cumulative shares `S[0]...S[24]` where `S[0] = 0`, `S[24] = 1`.
    private static func computeHourOfDayShareCurve(
        usage: UsageCacheSnapshot,
        pricing: PricingConfig?,
        now: Date,
        calendar: Calendar
    ) -> [Double] {
        let todayStart = calendar.startOfDay(for: now)
        var dayHourly: [Date: [Double]] = [:]

        for (halfHour, models) in usage.halfHours {
            let date = Date(timeIntervalSince1970: Double(halfHour * 1800))
            let day = calendar.startOfDay(for: date)
            guard day < todayStart else { continue }
            let hour = calendar.component(.hour, from: date)
            guard (0..<24).contains(hour) else { continue }
            var weight = 0.0
            for (model, tok) in models {
                guard let pricing else { weight += Double(tok.totalTokens); continue }
                if let c = pricing.costUSD(
                    model: model,
                    input: tok.inputTokens,
                    output: tok.outputTokens,
                    cacheRead: tok.cacheReadTokens,
                    cacheWrite: tok.cacheWriteTokens
                ) {
                    weight += c.total
                }
            }
            if dayHourly[day] == nil {
                dayHourly[day] = [Double](repeating: 0, count: 24)
            }
            dayHourly[day]![hour] += weight
        }

        let validDays = dayHourly.values.filter { $0.reduce(0, +) >= 10.0 }
        guard validDays.count >= 3 else {
            return (0...24).map { Double($0) / 24.0 }
        }

        var hourlyShareMeans = [Double](repeating: 0, count: 24)
        for day in validDays {
            let total = day.reduce(0, +)
            guard total > 0 else { continue }
            for h in 0..<24 {
                hourlyShareMeans[h] += day[h] / total
            }
        }
        let invN = 1.0 / Double(validDays.count)
        var cumulative = [Double](repeating: 0, count: 25)
        var acc = 0.0
        for h in 0..<24 {
            acc += hourlyShareMeans[h] * invN
            cumulative[h + 1] = min(1.0, acc)
        }
        if cumulative[24] > 0 {
            let norm = cumulative[24]
            for i in 0...24 { cumulative[i] /= norm }
        }
        cumulative[0] = 0
        cumulative[24] = 1
        return cumulative
    }

    private static func interpolatedShare(at date: Date, curve: [Double], calendar: Calendar) -> Double {
        let comps = calendar.dateComponents([.hour, .minute], from: date)
        let h = min(23, max(0, comps.hour ?? 0))
        let frac = Double(comps.minute ?? 0) / 60.0
        return curve[h] + (curve[h + 1] - curve[h]) * frac
    }

    /// Computes remaining usage-days from `start` to `end` weighting each hour by `curve`.
    private static func remainingUsageDays(
        from start: Date,
        to end: Date,
        curve: [Double],
        calendar: Calendar
    ) -> Double {
        guard end > start else { return 0 }
        let startDay = calendar.startOfDay(for: start)
        let endDay = calendar.startOfDay(for: end)
        let sStart = interpolatedShare(at: start, curve: curve, calendar: calendar)
        let sEnd = interpolatedShare(at: end, curve: curve, calendar: calendar)
        if startDay == endDay {
            return max(0, sEnd - sStart)
        }
        let fullDays = max(0, (calendar.dateComponents([.day], from: startDay, to: endDay).day ?? 0) - 1)
        return max(0, (1.0 - sStart) + Double(fullDays) + sEnd)
    }

    // MARK: - Weekly Bootstrap Forecast

    private static func computeWeeklyForecast(
        liveBucket: QuotaBucket?,
        cycleStart: Date,
        resetDate: Date,
        currentEntries: [QuotaHistoryEntry],
        dailyBurns: [Double],
        hourShares: [Double],
        now: Date,
        calendar: Calendar
    ) -> Forecast? {
        guard let live = liveBucket else { return nil }
        let elapsed = now.timeIntervalSince(cycleStart)
        let remainingTime = resetDate.timeIntervalSince(now)
        guard elapsed >= 6 * 3600, remainingTime > 0 else { return nil }

        // Gate: >= 3 rising snapshots in current cycle.
        var rising = 0
        for i in currentEntries.indices.dropFirst() {
            if currentEntries[i].usedPercent > currentEntries[i - 1].usedPercent + 0.01 {
                rising += 1
            }
        }
        guard rising >= 3 else { return nil }

        let usedNow = live.usedPercent
        let straightLine = min(200, usedNow / elapsed * weeklySeconds)

        // Recent 24h positive delta rate.
        let recent24h: Double? = {
            let cutoff = now.addingTimeInterval(-24 * 3600)
            let recent = currentEntries.filter { $0.capturedAt >= cutoff }
            guard recent.count >= 2,
                  let first = recent.first,
                  let last = recent.last
            else { return nil }
            let span = last.capturedAt.timeIntervalSince(first.capturedAt)
            guard span >= 6 * 3600 else { return nil }
            var posDelta = 0.0
            for i in 1..<recent.count {
                posDelta += max(0, recent[i].usedPercent - recent[i - 1].usedPercent)
            }
            let ratePerSec = posDelta / span
            return min(200, usedNow + ratePerSec * remainingTime)
        }()

        let remUsageDays = remainingUsageDays(from: now, to: resetDate, curve: hourShares, calendar: calendar)
        guard remUsageDays > 0 else { return nil }

        let stepCount = min(56, max(8, Int(ceil(remainingTime / 7200))))
        let dt = remainingTime / Double(stepCount)
        let shares = (0...stepCount).map { i in
            remainingUsageDays(from: now, to: now.addingTimeInterval(Double(i) * dt),
                               curve: hourShares, calendar: calendar)
        }
        let quality: Forecast.Quality
        let quantiles: [Forecast.Quantiles]
        if dailyBurns.count >= 3 {
            quality = .bootstrap(days: dailyBurns.count)
            let hour = Int64(now.timeIntervalSince1970 / 3600)
            var rng = SplitMix64(seed: UInt64(bitPattern: Int64(cycleStart.timeIntervalSince1970) ^ hour))
            let simulations = 2000
            // Each trial follows one sequence of days across all horizons.
            let days = Int(ceil(remUsageDays))
            var values = shares.map { _ in [Double](repeating: 0, count: simulations) }
            for trial in 0..<simulations {
                var sums = [0.0]
                for _ in 0..<days {
                    let draw = dailyBurns[Int(rng.next() % UInt64(dailyBurns.count))]
                    sums.append(sums[sums.count - 1] + draw)
                }
                for (i, share) in shares.enumerated() {
                    let position = min(Double(days), max(0, share))
                    let index = min(days - 1, Int(position))
                    let portion = position - Double(index)
                    values[i][trial] = usedNow + sums[index] + portion * (sums[index + 1] - sums[index])
                }
            }
            quantiles = values.map { row in
                let sorted = row.sorted()
                return .init(p10: percentile(sorted, 0.10), p50: percentile(sorted, 0.50), p90: percentile(sorted, 0.90))
            }
        } else {
            quality = .rough
            let rate = usedNow / max(0.25, elapsed / 86400)
            quantiles = shares.map { share in
                let added = rate * share
                return .init(p10: usedNow + added * 0.6, p50: usedNow + added, p90: usedNow + added * 1.6)
            }
        }

        func curve(_ key: KeyPath<Forecast.Quantiles, Double>) -> (points: [CGPoint], runOutDate: Date?) {
            var points = [CGPoint]()
            var previous = usedNow
            var out: Date?
            for (i, row) in quantiles.enumerated() {
                let used = row[keyPath: key]
                points.append(CGPoint(x: min(weeklySeconds, elapsed + Double(i) * dt), y: max(0, 100 - used)))
                if out == nil, used >= 100 {
                    let part = used > previous ? (100 - previous) / (used - previous) : 0
                    out = now.addingTimeInterval((Double(max(0, i - 1)) + max(0, min(1, part))) * dt)
                }
                previous = used
            }
            return (points, out)
        }
        let c10 = curve(\.p10), c50 = curve(\.p50), c90 = curve(\.p90)

        return Forecast(
            cycleStart: cycleStart,
            reset: resetDate,
            now: now,
            usedNow: usedNow,
            atReset: quantiles[stepCount],
            runOut: .init(early: c90.runOutDate, central: c50.runOutDate, late: c10.runOutDate),
            straightLineUsedAtReset: straightLine,
            recent24hUsedAtReset: recent24h,
            curves: .init(p10: c10.points, p50: c50.points, p90: c90.points),
            quality: quality
        )
    }

    // MARK: - 5-Hour Session Rough Forecast

    private static func computeSessionForecast(
        liveBucket: QuotaBucket?,
        sessionEntries: [QuotaHistoryEntry],
        hourShares: [Double],
        now: Date,
        calendar: Calendar
    ) -> Forecast? {
        guard let live = liveBucket, let reset = live.resetTime else { return nil }
        let start = reset.addingTimeInterval(-sessionSeconds)
        let elapsed = now.timeIntervalSince(start)
        let remaining = reset.timeIntervalSince(now)
        // Gate: >= 30 min into window and >= 2 rising snapshots.
        guard elapsed >= 30 * 60, remaining > 0 else { return nil }

        let windowPts = sessionEntries
            .filter { $0.capturedAt >= start && $0.capturedAt <= now && abs(($0.resetsAt ?? reset).timeIntervalSince(reset)) <= 300 }
            .sorted { $0.capturedAt < $1.capturedAt }

        var rising = 0
        for i in windowPts.indices.dropFirst() {
            if windowPts[i].usedPercent > windowPts[i - 1].usedPercent + 0.01 {
                rising += 1
            }
        }
        guard rising >= 2 else { return nil }

        // Recent 60-min positive delta rate.
        let recentCutoff = now.addingTimeInterval(-3600)
        let recent = windowPts.filter { $0.capturedAt >= recentCutoff }
        let ratePerHour: Double
        if recent.count >= 2, let f = recent.first, let l = recent.last, l.capturedAt.timeIntervalSince(f.capturedAt) >= 600 {
            var pos = 0.0
            for i in 1..<recent.count { pos += max(0, recent[i].usedPercent - recent[i - 1].usedPercent) }
            ratePerHour = pos / (l.capturedAt.timeIntervalSince(f.capturedAt) / 3600.0)
        } else {
            ratePerHour = live.usedPercent / (elapsed / 3600.0)
        }

        let remHours = remaining / 3600.0
        let nowShare = max(0.005, hourShareRate(at: now, curve: hourShares, calendar: calendar))
        let remUsageDays = remainingUsageDays(from: now, to: reset, curve: hourShares, calendar: calendar)
        let weightedRemHours = max(0, remUsageDays / nowShare)
        let projectedAdd = ratePerHour * min(remHours * 1.5, weightedRemHours)

        let p50 = live.usedPercent + projectedAdd
        let p10 = live.usedPercent + projectedAdd * 0.6
        let p90 = live.usedPercent + projectedAdd * 1.6

        func eta(targetEnd: Double) -> Date? {
            guard targetEnd >= 100 else { return nil }
            let add = max(0.001, targetEnd - live.usedPercent)
            let frac = max(0, min(1, (100 - live.usedPercent) / add))
            return now.addingTimeInterval(remaining * frac)
        }

        return Forecast(
            cycleStart: start,
            reset: reset,
            now: now,
            usedNow: live.usedPercent,
            atReset: .init(p10: p10, p50: p50, p90: p90),
            runOut: .init(early: eta(targetEnd: p90), central: eta(targetEnd: p50), late: eta(targetEnd: p10)),
            straightLineUsedAtReset: live.usedPercent / elapsed * sessionSeconds,
            recent24hUsedAtReset: nil,
            curves: .init(p10: [], p50: [
                CGPoint(x: elapsed, y: live.remainingPercent),
                CGPoint(x: sessionSeconds, y: max(0, 100 - p50))
            ], p90: []),
            quality: .rough
        )
    }

    private static func hourShareRate(at date: Date, curve: [Double], calendar: Calendar) -> Double {
        let h = min(23, max(0, calendar.component(.hour, from: date)))
        return max(0.005, curve[h + 1] - curve[h])
    }

    // MARK: - Cost, Today vs Usual, Model Mix, Busiest Hours, Usage Insights

    private struct CostBaselineResult {
        let summary: CostSummary
        let todayVsUsual: TodayVsUsual?
        let todayBinsZAR: [Double]
        let currentBin: Int
        let medianBinsZAR: [Double]
        let minBinsZAR: [Double]
        let maxBinsZAR: [Double]
        let priorFullDays: Int
        let todayProjZAR: TodayProjectionZAR?
        let busiestHoursText: String?
        let dailyCosts: [DailyCostBar]
        let cycleModels: [ModelCostItem]
        let componentShares: CostComponentShares?
        let historyStartDate: Date?
        let historyDays: Int
        let usageInsights: UsageInsights
    }

    private struct ModelAccum {
        var costUSD: Double?
        var tokens: Int64 = 0
        var calls: Int32 = 0
        var inputTokens: Int64 = 0
        var cacheReadTokens: Int64 = 0
        var outputTokens: Int64 = 0
        var inputCostUSD: Double = 0
        var cacheCostUSD: Double = 0
        var outputCostUSD: Double = 0
        var cacheSavedUSD: Double = 0

        mutating func add(
            usage tok: TokenUsage,
            cost: (total: Double, inputCost: Double, cacheCost: Double, outputCost: Double)?,
            savedUSD: Double?
        ) {
            tokens += tok.totalTokens
            calls += tok.calls
            inputTokens += tok.inputTokens
            cacheReadTokens += tok.cacheReadTokens
            outputTokens += tok.outputTokens
            if let cost {
                costUSD = (costUSD ?? 0) + cost.total
                inputCostUSD += cost.inputCost
                cacheCostUSD += cost.cacheCost
                outputCostUSD += cost.outputCost
            }
            if let savedUSD {
                cacheSavedUSD += savedUSD
            }
        }
    }

    private struct DayAccum {
        var binsUSD = [Double](repeating: 0, count: 48)
        var hourlyUSD = [Double](repeating: 0, count: 24)
        var models: [String: ModelAccum] = [:]
        var totalUSD: Double = 0
        var inputCostUSD: Double = 0
        var cacheCostUSD: Double = 0
        var outputCostUSD: Double = 0
        var cacheSavedUSD: Double = 0
        var unpricedTokens: Int64 = 0
        var calls: Int32 = 0
        var totalTokens: Int64 = 0
        var inputTokens: Int64 = 0
        var cacheReadTokens: Int64 = 0
        var cacheWriteTokens: Int64 = 0
        var outputTokens: Int64 = 0
    }

    private static func sortedModelItems(from map: [String: ModelAccum]) -> [ModelCostItem] {
        map.map { model, acc in
            ModelCostItem(
                model: model,
                costUSD: acc.costUSD,
                tokens: acc.tokens,
                calls: acc.calls,
                inputTokens: acc.inputTokens,
                cacheReadTokens: acc.cacheReadTokens,
                outputTokens: acc.outputTokens,
                inputCostUSD: acc.inputCostUSD,
                cacheCostUSD: acc.cacheCostUSD,
                outputCostUSD: acc.outputCostUSD,
                cacheSavedUSD: acc.cacheSavedUSD
            )
        }.sorted { lhs, rhs in
            switch (lhs.costUSD, rhs.costUSD) {
            case let (a?, b?):
                if a != b { return a > b }
                if lhs.tokens != rhs.tokens { return lhs.tokens > rhs.tokens }
                return lhs.model < rhs.model
            case (.some, nil): return true
            case (nil, .some): return false
            case (nil, nil):
                if lhs.tokens != rhs.tokens { return lhs.tokens > rhs.tokens }
                return lhs.model < rhs.model
            }
        }
    }

    private static func computeCostAndBaseline(
        usage: UsageCacheSnapshot,
        pricing: PricingConfig,
        cycleStart: Date,
        now: Date,
        calendar: Calendar
    ) -> CostBaselineResult {
        let todayStart = calendar.startOfDay(for: now)
        let fx = pricing.usdZar
        let comps = calendar.dateComponents([.hour, .minute], from: now)
        let currentBin = min(47, max(0, (comps.hour ?? 0) * 2 + ((comps.minute ?? 0) >= 30 ? 1 : 0)))

        var perDay: [Date: DayAccum] = [:]
        var todayUSD = 0.0
        var cycleUSD = 0.0
        var unpricedAll: [String: Int64] = [:]
        var cycleModelTotals: [String: ModelAccum] = [:]
        var historyModelTotals: [String: ModelAccum] = [:]

        var inCostTotal = 0.0
        var cacheCostTotal = 0.0
        var outCostTotal = 0.0
        var cycleCacheSavedUSD = 0.0
        var cycleInputTokens: Int64 = 0
        var cycleCacheReadTokens: Int64 = 0
        var cycleCacheWriteTokens: Int64 = 0

        var totalHistoryUSD = 0.0
        var totalHistoryCacheSavedUSD = 0.0
        var totalHistoryCalls: Int32 = 0
        var totalHistoryTokens: Int64 = 0
        var totalHistoryInputTokens: Int64 = 0
        var totalHistoryCacheReadTokens: Int64 = 0
        var totalHistoryCacheWriteTokens: Int64 = 0

        var earliestDate: Date?

        for (halfHour, modelMap) in usage.halfHours {
            let bucketDate = Date(timeIntervalSince1970: Double(halfHour * 1800))
            let day = calendar.startOfDay(for: bucketDate)
            guard day <= todayStart else { continue }
            if earliestDate == nil || bucketDate < earliestDate! { earliestDate = bucketDate }

            let bc = calendar.dateComponents([.hour, .minute], from: bucketDate)
            let hour = min(23, max(0, bc.hour ?? 0))
            let bin = min(47, max(0, hour * 2 + ((bc.minute ?? 0) >= 30 ? 1 : 0)))

            var dayAcc = perDay[day] ?? DayAccum()
            let isInCycle = bucketDate >= cycleStart.addingTimeInterval(-1800)
            let isToday = (day == todayStart)

            for (model, tok) in modelMap {
                let cost = pricing.costUSD(
                    model: model,
                    input: tok.inputTokens,
                    output: tok.outputTokens,
                    cacheRead: tok.cacheReadTokens,
                    cacheWrite: tok.cacheWriteTokens
                )
                let saved = pricing.cacheSavedUSD(
                    model: model,
                    cacheRead: tok.cacheReadTokens,
                    cacheWrite: tok.cacheWriteTokens
                )

                dayAcc.calls += tok.calls
                dayAcc.totalTokens += tok.totalTokens
                dayAcc.inputTokens += tok.inputTokens
                dayAcc.cacheReadTokens += tok.cacheReadTokens
                dayAcc.cacheWriteTokens += tok.cacheWriteTokens
                dayAcc.outputTokens += tok.outputTokens

                totalHistoryCalls += tok.calls
                totalHistoryTokens += tok.totalTokens
                totalHistoryInputTokens += tok.inputTokens
                totalHistoryCacheReadTokens += tok.cacheReadTokens
                totalHistoryCacheWriteTokens += tok.cacheWriteTokens

                var dm = dayAcc.models[model] ?? ModelAccum()
                dm.add(usage: tok, cost: cost, savedUSD: saved)
                dayAcc.models[model] = dm

                var hm = historyModelTotals[model] ?? ModelAccum()
                hm.add(usage: tok, cost: cost, savedUSD: saved)
                historyModelTotals[model] = hm

                if isInCycle {
                    cycleInputTokens += tok.inputTokens
                    cycleCacheReadTokens += tok.cacheReadTokens
                    cycleCacheWriteTokens += tok.cacheWriteTokens
                    var cm = cycleModelTotals[model] ?? ModelAccum()
                    cm.add(usage: tok, cost: cost, savedUSD: saved)
                    cycleModelTotals[model] = cm
                }

                if let cost {
                    dayAcc.binsUSD[bin] += cost.total
                    dayAcc.hourlyUSD[hour] += cost.total
                    dayAcc.totalUSD += cost.total
                    dayAcc.inputCostUSD += cost.inputCost
                    dayAcc.cacheCostUSD += cost.cacheCost
                    dayAcc.outputCostUSD += cost.outputCost
                    totalHistoryUSD += cost.total

                    if let saved {
                        dayAcc.cacheSavedUSD += saved
                        totalHistoryCacheSavedUSD += saved
                        if isInCycle { cycleCacheSavedUSD += saved }
                    }
                    if isToday { todayUSD += cost.total }
                    if isInCycle {
                        cycleUSD += cost.total
                        inCostTotal += cost.inputCost
                        cacheCostTotal += cost.cacheCost
                        outCostTotal += cost.outputCost
                    }
                } else {
                    dayAcc.unpricedTokens += tok.totalTokens
                    if isToday || isInCycle {
                        unpricedAll[model, default: 0] += tok.totalTokens
                    }
                }
            }

            perDay[day] = dayAcc
        }

        // Convert to cumulative ZAR arrays.
        func toCumulativeZAR(_ binsUSD: [Double]) -> [Double] {
            var out = [Double](repeating: 0, count: 48)
            var acc = 0.0
            for i in 0..<48 {
                acc += binsUSD[i] * fx
                out[i] = acc
            }
            return out
        }

        let todayBinsZAR = toCumulativeZAR(perDay[todayStart]?.binsUSD ?? [Double](repeating: 0, count: 48))

        // Identify partial first day (earliest bucket >= 10:00 local on a day prior to today).
        let sortedActiveDays = perDay.keys.sorted()
        let earliestDayStart = earliestDate.map { calendar.startOfDay(for: $0) }
        let isEarliestDayPartial: Bool = earliestDate.map { d in
            let day = calendar.startOfDay(for: d)
            return day < todayStart && calendar.component(.hour, from: d) >= 10
        } ?? false
        let firstFullDayCutoff: Date? = earliestDayStart.map { d in
            isEarliestDayPartial ? (calendar.date(byAdding: .day, value: 1, to: d) ?? d) : d
        }

        let allFullActiveDays: [Date] = sortedActiveDays.filter { day in
            day < todayStart
                && (firstFullDayCutoff == nil || day >= firstFullDayCutoff!)
                && (perDay[day]?.totalUSD ?? 0) > 0
        }
        let priorDays: [Date] = Array(allFullActiveDays.suffix(14))

        let priorCumMatrix = priorDays.map { toCumulativeZAR(perDay[$0]!.binsUSD) }
        let priorCount = priorCumMatrix.count

        var medianBins = [Double](repeating: 0, count: 48)
        var minBins = [Double](repeating: 0, count: 48)
        var maxBins = [Double](repeating: 0, count: 48)
        if priorCount > 0 {
            for b in 0..<48 {
                let vals = priorCumMatrix.map { $0[b] }.sorted()
                medianBins[b] = percentile(vals, 0.50)
                minBins[b] = vals.first ?? 0
                maxBins[b] = vals.last ?? 0
            }
        }

        // Today vs usual signal (intraday time-matched, gated >= 08:00).
        let todayNowZAR = todayBinsZAR[currentBin]
        let medianNowZAR = priorCount > 0 ? medianBins[currentBin] : 0
        let todayVsUsual: TodayVsUsual? = (comps.hour ?? 0) >= 8 && priorCount > 0
            ? TodayVsUsual(todayZAR: todayNowZAR, medianZAR: medianNowZAR, nDays: priorCount)
            : nil

        // Today projection (only after 08:00 and with >= 3 prior full days).
        var todayProjUSD: Double?
        var todayProjZAR: TodayProjectionZAR?
        if (comps.hour ?? 0) >= 8, priorCount >= 3, todayNowZAR > 0 {
            let sharesAtNow = priorCumMatrix.compactMap { row -> Double? in
                let end = row[47]
                guard end > 50 else { return nil }
                return row[currentBin] / end
            }.sorted()
            if !sharesAtNow.isEmpty {
                let medShare = max(0.15, percentile(sharesAtNow, 0.50))
                let loShare = max(0.15, sharesAtNow.first ?? medShare)
                let hiShare = min(1.0, max(medShare, sharesAtNow.last ?? medShare))
                let p50 = todayNowZAR / medShare
                let low = todayNowZAR / hiShare
                let high = todayNowZAR / loShare
                todayProjZAR = TodayProjectionZAR(p50: p50, low: low, high: high)
                todayProjUSD = p50 / fx
            }
        }

        // Busiest hours (needs >= 5 days).
        let busiestHoursText: String? = {
            let allDays = sortedActiveDays.suffix(14)
            guard allDays.count >= 5 else { return nil }
            var hourSums = [Double](repeating: 0, count: 24)
            for d in allDays {
                let hBins = perDay[d]!.hourlyUSD
                for h in 0..<24 {
                    hourSums[h] += hBins[h]
                }
            }
            let mean = hourSums.reduce(0, +) / 24.0
            guard mean > 0 else { return nil }
            let busy = (0..<24).filter { hourSums[$0] >= mean * 1.35 }
            guard !busy.isEmpty else { return nil }
            // Group consecutive hours into ranges like `07 · 10–11 · 13–14 · 19–20`.
            var groups: [(Int, Int)] = []
            for h in busy {
                if let last = groups.last, last.1 + 1 == h {
                    groups[groups.count - 1].1 = h
                } else {
                    groups.append((h, h))
                }
            }
            let formatted = groups.prefix(5).map { a, b in
                a == b ? String(format: "%02d", a) : String(format: "%02d–%02d", a, b)
            }.joined(separator: " · ")
            return "Busiest: \(formatted)"
        }()

        // Full-day distribution stats across all completed full active days (gated >= 3 full days).
        let fullDayCount = allFullActiveDays.count
        let medianFullDayUSD: Double?
        let meanFullDayUSD: Double?
        let projected30dUSD: Double?
        if fullDayCount >= 3 {
            let fullCosts = allFullActiveDays.map { perDay[$0]!.totalUSD }.sorted()
            medianFullDayUSD = percentile(fullCosts, 0.50)
            let meanVal = fullCosts.reduce(0, +) / Double(fullDayCount)
            meanFullDayUSD = meanVal
            projected30dUSD = meanVal * 30.0
        } else {
            medianFullDayUSD = nil
            meanFullDayUSD = nil
            projected30dUSD = nil
        }

        // Typical 24h mean hourly USD across completed full active days.
        var typicalHourlyUSD = [Double](repeating: 0, count: 24)
        if fullDayCount > 0 {
            let inv = 1.0 / Double(fullDayCount)
            for d in allFullActiveDays {
                let hBins = perDay[d]!.hourlyUSD
                for h in 0..<24 {
                    typicalHourlyUSD[h] += hBins[h] * inv
                }
            }
        }

        // Daily cost bars for EVERY calendar day from earliest history through today (up to 90 days, oldest -> today).
        var dailyCosts: [DailyCostBar] = []
        if let firstDay = earliestDayStart {
            let maxStart = calendar.date(byAdding: .day, value: -89, to: todayStart) ?? firstDay
            let spanStart = max(firstDay, maxStart)
            let totalSpanDays = max(0, calendar.dateComponents([.day], from: spanStart, to: todayStart).day ?? 0)
            dailyCosts.reserveCapacity(totalSpanDays + 1)

            for offset in 0...totalSpanDays {
                guard let day = calendar.date(byAdding: .day, value: offset, to: spanStart) else { continue }
                let isToday = (day == todayStart)
                let isPartialFirst = (!isToday && isEarliestDayPartial && day == firstDay)
                let acc = perDay[day]
                let totalUSD = acc?.totalUSD ?? 0
                let models = acc.map { sortedModelItems(from: $0.models) } ?? []
                let promptTok = (acc?.inputTokens ?? 0) + (acc?.cacheReadTokens ?? 0) + (acc?.cacheWriteTokens ?? 0)
                let hitRate: Double? = promptTok > 0
                    ? Double(acc?.cacheReadTokens ?? 0) / Double(promptTok)
                    : nil

                let vsUsual: Double?
                if isToday {
                    vsUsual = todayVsUsual?.ratio
                } else if isPartialFirst || totalUSD <= 0 {
                    vsUsual = nil
                } else if let med = medianFullDayUSD, med > 0 {
                    vsUsual = totalUSD / med
                } else {
                    vsUsual = nil
                }

                dailyCosts.append(DailyCostBar(
                    dayStart: day,
                    isToday: isToday,
                    isPartialFirstDay: isPartialFirst,
                    totalUSD: totalUSD,
                    unpricedTokens: acc?.unpricedTokens ?? 0,
                    models: models,
                    inputCostUSD: acc?.inputCostUSD ?? 0,
                    cacheCostUSD: acc?.cacheCostUSD ?? 0,
                    outputCostUSD: acc?.outputCostUSD ?? 0,
                    cacheSavedUSD: acc?.cacheSavedUSD ?? 0,
                    calls: acc?.calls ?? 0,
                    totalTokens: acc?.totalTokens ?? 0,
                    inputTokens: acc?.inputTokens ?? 0,
                    cacheReadTokens: acc?.cacheReadTokens ?? 0,
                    outputTokens: acc?.outputTokens ?? 0,
                    hourlyUSD: acc?.hourlyUSD ?? [Double](repeating: 0, count: 24),
                    cacheHitRate: hitRate,
                    vsUsualRatio: vsUsual
                ))
            }
        }

        // Cycle & all-history model breakdowns sorted descending by cost, unpriced at bottom.
        let cycleModels = sortedModelItems(from: cycleModelTotals)
        let allHistoryModels = sortedModelItems(from: historyModelTotals)
        let orderedModelKeys = allHistoryModels.map(\.model)

        // Peak & lightest full day callouts (honesty-gated).
        let activeBars = dailyCosts.filter { $0.totalUSD > 0 }
        let peakDay: DayHighlight? = activeBars.count >= 2
            ? activeBars.max(by: { $0.totalUSD < $1.totalUSD }).map {
                DayHighlight(
                    dayStart: $0.dayStart,
                    totalUSD: $0.totalUSD,
                    topModel: $0.models.first?.model,
                    calls: $0.calls
                )
            }
            : nil

        let fullActiveBars = dailyCosts.filter { !$0.isToday && !$0.isPartialFirstDay && $0.totalUSD > 0 }
        let lightestFullDay: DayHighlight? = fullActiveBars.count >= 3
            ? fullActiveBars.min(by: { $0.totalUSD < $1.totalUSD }).map {
                DayHighlight(
                    dayStart: $0.dayStart,
                    totalUSD: $0.totalUSD,
                    topModel: $0.models.first?.model,
                    calls: $0.calls
                )
            }
            : nil

        let dominantHistoryModel: ModelShare? = {
            guard totalHistoryUSD > 0, let top = allHistoryModels.first, let cost = top.costUSD, cost > 0 else {
                return nil
            }
            return ModelShare(model: top.model, costUSD: cost, share: cost / totalHistoryUSD)
        }()

        let dominantCycleModel: ModelShare? = {
            guard cycleUSD > 0, let top = cycleModels.first, let cost = top.costUSD, cost > 0 else {
                return nil
            }
            return ModelShare(model: top.model, costUSD: cost, share: cost / cycleUSD)
        }()

        let historyPromptTok = totalHistoryInputTokens + totalHistoryCacheReadTokens + totalHistoryCacheWriteTokens
        let cacheHitRate: Double? = historyPromptTok > 0
            ? Double(totalHistoryCacheReadTokens) / Double(historyPromptTok)
            : nil
        let cacheSavingsMultiplier: Double? = (totalHistoryUSD > 0 && totalHistoryCacheSavedUSD > 0)
            ? (totalHistoryUSD + totalHistoryCacheSavedUSD) / totalHistoryUSD
            : nil

        let cyclePromptTok = cycleInputTokens + cycleCacheReadTokens + cycleCacheWriteTokens
        let cycleCacheHitRate: Double? = cyclePromptTok > 0
            ? Double(cycleCacheReadTokens) / Double(cyclePromptTok)
            : nil

        let usageInsights = UsageInsights(
            cacheHitRate: cacheHitRate,
            cacheSavedUSD: totalHistoryCacheSavedUSD,
            cacheSavingsMultiplier: cacheSavingsMultiplier,
            cycleCacheHitRate: cycleCacheHitRate,
            cycleCacheSavedUSD: cycleCacheSavedUSD,
            peakDay: peakDay,
            lightestFullDay: lightestFullDay,
            medianFullDayUSD: medianFullDayUSD,
            meanFullDayUSD: meanFullDayUSD,
            fullDayCount: fullDayCount,
            projected30dUSD: projected30dUSD,
            dominantHistoryModel: dominantHistoryModel,
            dominantCycleModel: dominantCycleModel,
            allHistoryModels: allHistoryModels,
            orderedModelKeys: orderedModelKeys,
            typicalHourlyUSD: typicalHourlyUSD,
            totalHistoryUSD: totalHistoryUSD,
            totalHistoryCalls: totalHistoryCalls,
            totalHistoryTokens: totalHistoryTokens
        )

        let totalComponent = inCostTotal + cacheCostTotal + outCostTotal
        let componentShares: CostComponentShares? = totalComponent > 0
            ? CostComponentShares(
                inputShare: inCostTotal / totalComponent,
                cacheShare: cacheCostTotal / totalComponent,
                outputShare: outCostTotal / totalComponent
            )
            : nil

        let summary = CostSummary(
            todayUSD: todayUSD,
            cycleUSD: cycleUSD,
            todayProjUSD: todayProjUSD,
            unpricedTokens: unpricedAll
        )

        return CostBaselineResult(
            summary: summary,
            todayVsUsual: todayVsUsual,
            todayBinsZAR: todayBinsZAR,
            currentBin: currentBin,
            medianBinsZAR: medianBins,
            minBinsZAR: minBins,
            maxBinsZAR: maxBins,
            priorFullDays: priorCount,
            todayProjZAR: todayProjZAR,
            busiestHoursText: busiestHoursText,
            dailyCosts: dailyCosts,
            cycleModels: cycleModels,
            componentShares: componentShares,
            historyStartDate: earliestDate,
            historyDays: sortedActiveDays.count,
            usageInsights: usageInsights
        )
    }

    // MARK: - Value per 1% Weekly Quota (Pearson r >= 0.6, n >= 48)

    private static func computeValuePerWeeklyPct(
        cycles: [WeeklyCycle],
        usage: UsageCacheSnapshot,
        pricing: PricingConfig
    ) -> Double? {
        // Aggregate Gemini USD cost per 30-min bucket (Claude/GPT uses a separate quota pool).
        var halfHourUSD: [Int64: Double] = [:]
        for (halfHour, models) in usage.halfHours {
            var sum = 0.0
            for (model, tok) in models where model.lowercased().contains("gemini") {
                if let c = pricing.costUSD(
                    model: model,
                    input: tok.inputTokens,
                    output: tok.outputTokens,
                    cacheRead: tok.cacheReadTokens,
                    cacheWrite: tok.cacheWriteTokens
                ) {
                    sum += c.total
                }
            }
            if sum > 0 {
                halfHourUSD[halfHour] = sum
            }
        }

        var xs: [Double] = [] // weekly % delta
        var ys: [Double] = [] // USD cost in same interval (proportional overlap avoids boundary double-counting)

        for cycle in cycles {
            let pts = cycle.entries
            guard pts.count >= 2 else { continue }
            for i in 1..<pts.count {
                let s0 = pts[i - 1].capturedAt.timeIntervalSince1970
                let s1 = pts[i].capturedAt.timeIntervalSince1970
                let dt = s1 - s0
                guard dt >= 1800, dt <= 4 * 3600 else { continue }
                let dp = max(0, pts[i].usedPercent - pts[i - 1].usedPercent)
                let bStart = Int64(floor(s0 / 1800.0))
                let bEnd = Int64(floor(s1 / 1800.0))
                var cost = 0.0
                for b in bStart...bEnd {
                    guard let bucketUSD = halfHourUSD[b] else { continue }
                    let bs = Double(b * 1800)
                    let be = bs + 1800.0
                    let overlap = max(0, min(s1, be) - max(s0, bs)) / 1800.0
                    cost += bucketUSD * overlap
                }
                if dp > 0.01 || cost > 0.5 {
                    xs.append(dp)
                    ys.append(cost)
                }
            }
        }

        guard xs.count >= 48 else { return nil }
        let n = Double(xs.count)
        let meanX = xs.reduce(0, +) / n
        let meanY = ys.reduce(0, +) / n
        var cov = 0.0
        var varX = 0.0
        var varY = 0.0
        for i in 0..<xs.count {
            let dx = xs[i] - meanX
            let dy = ys[i] - meanY
            cov += dx * dy
            varX += dx * dx
            varY += dy * dy
        }
        guard varX > 0, varY > 0 else { return nil }
        let r = cov / sqrt(varX * varY)
        guard r >= 0.6 else { return nil }

        let totalPct = xs.reduce(0, +)
        let totalCost = ys.reduce(0, +)
        guard totalPct > 5 else { return nil }
        return totalCost / totalPct
    }

    // MARK: - Helpers

    private static func percentile(_ sorted: [Double], _ p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let clamped = min(1, max(0, p))
        let pos = clamped * Double(sorted.count - 1)
        let lo = Int(floor(pos))
        let hi = Int(ceil(pos))
        if lo == hi { return sorted[lo] }
        let frac = pos - Double(lo)
        return sorted[lo] + (sorted[hi] - sorted[lo]) * frac
    }

    private static func downsamplePoints(_ pts: [CGPoint], maxCount: Int) -> [CGPoint] {
        guard pts.count > maxCount, maxCount >= 2 else { return pts }
        var out: [CGPoint] = []
        out.reserveCapacity(maxCount)
        let step = Double(pts.count - 1) / Double(maxCount - 1)
        for i in 0..<maxCount {
            let idx = min(pts.count - 1, Int((Double(i) * step).rounded()))
            out.append(pts[idx])
        }
        return out
    }
}

private struct SplitMix64 {
    var state: UInt64

    init(seed: UInt64) {
        self.state = seed == 0 ? 0x9E3779B97F4A7C15 : seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
