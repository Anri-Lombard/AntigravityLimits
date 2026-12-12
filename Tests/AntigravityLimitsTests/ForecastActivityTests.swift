import Foundation
import Testing
@testable import AntigravityCore

struct ForecastActivityTests {
    private let now = Date(timeIntervalSince1970: 1_795_824_000)
    private func bucket(_ kind: QuotaBucket.WindowKind, hours: Double, left: Double) -> QuotaBucket {
        QuotaBucket(id: "codex", displayName: "Codex", windowKind: kind, remainingFraction: left / 100,
                    resetTime: now.addingTimeInterval(hours * 3600), description: nil)
    }

    @Test func paceEndsAtExhaustionOrReset() throws {
        let weekly = bucket(.weekly, hours: 48, left: 40)
        #expect(PacePlan.budget(bucket: weekly, now: now) == 20)
        let fast = try #require(PacePlan(bucket: weekly, now: now, rate: 40))
        #expect(fast.runOut == now.addingTimeInterval(86400))
        #expect(abs((fast.path.last?.x ?? 0) - 6.0 / 7.0) < 1e-10)
        #expect(fast.path.last?.y == 0)
        let session = bucket(.fiveHour, hours: 3, left: 30)
        let slow = try #require(PacePlan(bucket: session, now: now, rate: 5))
        #expect(slow.remaining == 15)
        #expect(slow.runOut == nil)
        #expect(slow.path.last == CGPoint(x: 1, y: 15))
        #expect(PacePlan(bucket: weekly, now: now, rate: .nan) == nil)
    }

    @Test func liveReadingsWinWithoutMixingWindows() {
        let old = QuotaHistoryEntry(capturedAt: now.addingTimeInterval(-120), resetsAt: nil, usedPercent: 4)
        let local = QuotaHistoryEntry(capturedAt: now, resetsAt: nil, usedPercent: 6)
        let live = QuotaHistoryEntry(capturedAt: now.addingTimeInterval(2), resetsAt: nil, usedPercent: 7)
        let result = QuotaHistoryData(weekly: [live]).including(.init(weekly: [local, old], session: [local]))
        #expect(result.weekly == [old, live])
        #expect(result.session == [local])
    }

    @Test func newWeekIgnoresReadingsFromAnUnrelatedFutureReset() {
        let limit = bucket(.weekly, hours: 167, left: 99)
        let entries = [-25.0, -1.0].map { offset in
            QuotaHistoryEntry(capturedAt: now.addingTimeInterval(offset * 3600),
                              resetsAt: now.addingTimeInterval(48 * 3600), usedPercent: 30 + offset)
        }
        let projection = UsageProjection(bucket: limit, entries: entries, forecast: nil, now: now)
        #expect(projection.observed.count == 1)
        #expect(projection.projected.isEmpty)
    }

    @Test func codexLearnsFromThreeOrMoreDays() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let weekly = bucket(.weekly, hours: 48, left: 50)
        let entries = (0...120).map { hour in
            QuotaHistoryEntry(capturedAt: now.addingTimeInterval(Double(hour - 120) * 3600),
                              resetsAt: weekly.resetTime, usedPercent: Double(hour) * 50 / 120)
        }
        let forecast = try #require(AnalyticsEngine.codexForecast(bucket: weekly, history: .init(weekly: entries),
                                    usage: .init(), now: now, calendar: calendar))
        let result = UsageProjection(bucket: weekly, entries: entries, forecast: forecast, now: now)
        #expect(result.quality.hasPrefix("History"))
        #expect(result.projected.first == result.observed.last)
        #expect(result.projected.last?.x == 1)
        #expect((29...31).contains(result.remainingAtReset ?? 0))
        #expect(!result.low.isEmpty && !result.high.isEmpty)
    }

    @Test func codexSessionChartStopsAtPredictedTime() throws {
        let session = bucket(.fiveHour, hours: 3, left: 20)
        let entries = (0...2).map { index in
            QuotaHistoryEntry(capturedAt: now.addingTimeInterval(Double(index - 2) * 1800),
                              resetsAt: session.resetTime, usedPercent: 40 + Double(index * 20))
        }
        let forecast = try #require(AnalyticsEngine.codexForecast(bucket: session, history: .init(session: entries),
                                    usage: .init(), now: now))
        let result = UsageProjection(bucket: session, entries: entries, forecast: forecast, now: now)
        let out = try #require(result.runOut)
        #expect(abs(out.timeIntervalSince(now) - 1800) < 1)
        #expect(result.projected.last?.y == 0)
        #expect(abs((result.projected.last?.x ?? 0) - 0.5) < 0.001)
    }

    @Test func overlappingFilesAndRepeatedTotalsCountOnce() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let active = root.appendingPathComponent("sessions"), archive = root.appendingPathComponent("archived")
        let line = #"{"timestamp":"2026-12-12T11:15:00Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":100,"cached_input_tokens":65,"output_tokens":20,"reasoning_output_tokens":10},"total_token_usage":{"total_tokens":120}}}}"#
        for folder in [active, archive] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let context = #"{"type":"turn_context","payload":{"model":"gpt-test"}}"#
            let contents = [context, line, line.replacingOccurrences(of: "11:15", with: "11:30")].joined(separator: "\n")
            try Data(contents.utf8).write(to: folder.appendingPathComponent("rollout.jsonl"))
        }
        let scanner = CodexActivityScanner(sessionsURL: active, archivedURL: archive)
        let time = try #require(QuotaFormatter.parseISO8601("2026-12-12T12:00:00Z"))
        let result = await scanner.refresh(now: time)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let chart = ActivityTimeline(usage: result.usage, pricing: nil, now: time,
                                     fiveMinutes: await scanner.fiveMinutes, calendar: calendar)
        let day = try #require(chart.days.first)
        let expected = TokenUsage(inputTokens: 35, outputTokens: 20, cacheReadTokens: 65, calls: 1)
        #expect(chart.today?.tokens == expected)
        #expect(chart.hours[day.id]?[11].models["gpt-test"]?.tokens == expected)
        #expect(ActivitySlice.combined(chart.recent).total.tokens == expected)
    }
}
