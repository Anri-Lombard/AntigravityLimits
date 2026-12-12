import Foundation
import Testing
@testable import AntigravityCore

struct DayRangeTests {
    @Test func bootstrapUsesDailyPathsWithOrderedQuantilesAndZeroTails() throws {
        let now = try #require(QuotaFormatter.parseISO8601("2026-12-12T00:00:00Z"))
        let reset = now.addingTimeInterval(3 * 86400)
        let start = reset.addingTimeInterval(-7 * 86400)
        let bucket = QuotaBucket(id: "weekly", displayName: "Weekly", windowKind: .weekly,
                                 remainingFraction: 0.4, resetTime: reset, description: nil)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        var history = [QuotaHistoryEntry]()
        var used = 0.0
        for (day, burn) in [4.0, 10, 16, 30].enumerated() {
            for hour in 0..<24 {
                let time = start.addingTimeInterval(Double(day * 24 + hour) * 3600)
                history.append(.init(capturedAt: time, resetsAt: reset, usedPercent: used + burn * Double(hour) / 23))
            }
            used += burn
        }
        let forecast = try #require(AnalyticsEngine.codexForecast(bucket: bucket, history: .init(weekly: history),
                                    usage: .init(), now: now, calendar: calendar))
        #expect(forecast.quality == .bootstrap(days: 4))
        #expect(forecast.curves.p90.last?.y == 0)
        #expect(forecast.curves.p10.last?.y ?? 0 > 0)
        #expect(forecast.runOut.early != nil)
        #expect(forecast.runOut.late == nil)
        let chart = UsageProjection(bucket: bucket, entries: history, forecast: forecast, now: now)
        #expect(chart.hasBand && !chart.isPaceBand)
        let firstDay = try #require(chart.range(at: 5.0 / 7))
        #expect(abs(firstDay.lowerBound - 10) < 0.01)
        #expect(abs(firstDay.upperBound - 36) < 0.01)
        for i in forecast.curves.p10.indices {
            #expect(forecast.curves.p10[i].y >= forecast.curves.p50[i].y)
            #expect(forecast.curves.p50[i].y >= forecast.curves.p90[i].y)
            if i > 0 { #expect(forecast.curves.p90[i].y <= forecast.curves.p90[i - 1].y) }
        }
    }

    @Test func earlyRangeUsesChangesAndStaysAtZeroAfterExhaustion() throws {
        let now = Date()
        let reset = now.addingTimeInterval(4 * 3600)
        let bucket = QuotaBucket(id: "codex", displayName: "Codex", windowKind: .fiveHour,
                                 remainingFraction: 0.4, resetTime: reset, description: nil)
        let history = [0.0, 10, 10, 25, 30, 30, 40, 50, 50, 55, 55, 60].enumerated().map { i, used in
            QuotaHistoryEntry(capturedAt: now.addingTimeInterval(Double(i - 12) * 300), resetsAt: reset, usedPercent: used)
        }
        let chart = UsageProjection(bucket: bucket, entries: history, forecast: nil, now: now)
        #expect(chart.isPaceBand)
        #expect(chart.range(at: 0.1) == nil)
        let bounds = try #require(chart.range(at: 0.26))
        #expect(bounds.lowerBound < 22 && bounds.upperBound > 22)
        #expect(chart.range(at: 1) == 0.0...0.0)
        #expect(UsageProjection.value(chart.projected, at: 0.95) == 0)
        let sparse = UsageProjection(bucket: bucket, entries: [history[0]], forecast: nil, now: now)
        #expect(!sparse.hasBand)
    }

    @Test func averageIncludesQuietPeriodsButSkipsUnfinishedAndMissingPrices() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let samples = [0, 2, 4, 12, 20, 100].enumerated().map { i, value in
            var slice = ActivitySlice(id: now.addingTimeInterval(Double(i - 4) * 300))
            slice.total.tokens.inputTokens = Int64(value)
            if i == 3 { slice.total.unpriced = 12 } else { slice.total.inputCost = Double(value) }
            return slice
        }
        #expect(ActivitySlice.average(samples, cost: true, now: now, interval: .minute) == 2)
        #expect(ActivitySlice.average(samples, cost: false, now: now, interval: .minute) == 4.5)
    }
}
