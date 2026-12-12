import Foundation
import Testing
@testable import AntigravityCore

struct UsageProjectionTests {
    @Test
    func normalizesValidForecastAndKeepsOnlyCurrentCycleSamples() throws {
        let now = try #require(QuotaFormatter.parseISO8601("2026-12-12T12:00:00Z"))
        let reset = now.addingTimeInterval(3 * 3600)
        let start = reset.addingTimeInterval(-5 * 3600)
        let bucket = QuotaBucket(id: "codex", displayName: "Codex", windowKind: .fiveHour, remainingFraction: 0.6, resetTime: reset, description: nil)
        let forecast = makeForecast(start: start, reset: reset, now: now)
        let entries = [
            QuotaHistoryEntry(capturedAt: start.addingTimeInterval(3600), resetsAt: reset, usedPercent: 10),
            QuotaHistoryEntry(capturedAt: now.addingTimeInterval(-1800), resetsAt: reset.addingTimeInterval(600), usedPercent: 30),
            QuotaHistoryEntry(capturedAt: now.addingTimeInterval(-1800), resetsAt: reset.addingTimeInterval(3600), usedPercent: 30),
        ]

        let projection = UsageProjection(bucket: bucket, entries: entries, forecast: forecast, now: now)
        #expect(projection.quality == "History: 4 days")
        #expect(projection.observed.count == 2)
        #expect(projection.projected.count == 2)
        #expect(projection.projected.allSatisfy { $0.x >= projection.elapsedFraction && $0.x <= 1 })
        #expect(projection.low.allSatisfy { $0.y <= 100 })
        #expect(projection.high.allSatisfy { $0.y >= 0 })
    }

    @Test
    func buildsObservedRateProjectionAndRunOutWithoutProviderForecast() throws {
        let now = try #require(QuotaFormatter.parseISO8601("2026-12-12T12:00:00Z"))
        let reset = now.addingTimeInterval(3 * 3600)
        let bucket = QuotaBucket(id: "codex", displayName: "Codex", windowKind: .fiveHour, remainingFraction: 0.2, resetTime: reset, description: nil)
        let entries = [
            QuotaHistoryEntry(capturedAt: now.addingTimeInterval(-3600), resetsAt: reset, usedPercent: 60),
            QuotaHistoryEntry(capturedAt: now.addingTimeInterval(-1800), resetsAt: reset, usedPercent: 70),
        ]

        let projection = UsageProjection(bucket: bucket, entries: entries, forecast: nil, now: now)
        #expect(projection.quality == "Observed rate")
        #expect(projection.projected.count == 2)
        #expect(projection.runOut != nil)
        #expect((projection.remainingAtReset ?? 100) == 0)
        #expect(projection.projected.last?.y == 0)
    }

    @Test
    func declinesToProjectAZeroBurnSparseReading() throws {
        let now = try #require(QuotaFormatter.parseISO8601("2026-12-12T12:00:00Z"))
        let reset = now.addingTimeInterval(4 * 3600)
        let bucket = QuotaBucket(id: "codex", displayName: "Codex", windowKind: .fiveHour, remainingFraction: 1, resetTime: reset, description: nil)

        let projection = UsageProjection(bucket: bucket, entries: [], forecast: nil, now: now)
        #expect(projection.projected.isEmpty)
        #expect(projection.runOut == nil)
        #expect(projection.remainingAtReset == nil)
    }

    private func makeForecast(start: Date, reset: Date, now: Date) -> Forecast {
        let current = now.timeIntervalSince(start)
        let end = reset.timeIntervalSince(start)
        return Forecast(
            cycleStart: start,
            reset: reset,
            now: now,
            usedNow: 40,
            atReset: .init(p10: 50, p50: 70, p90: 90),
            runOut: .init(early: nil, central: nil, late: nil),
            straightLineUsedAtReset: 70,
            recent24hUsedAtReset: nil,
            curves: .init(
                p10: [CGPoint(x: current, y: 60), CGPoint(x: end, y: 50)],
                p50: [CGPoint(x: current, y: 60), CGPoint(x: end, y: 30)],
                p90: [CGPoint(x: current, y: 60), CGPoint(x: end, y: 10)]
            ),
            quality: .bootstrap(days: 4)
        )
    }
}
