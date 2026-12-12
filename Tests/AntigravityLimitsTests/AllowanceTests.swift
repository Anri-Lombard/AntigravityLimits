import Foundation
import Testing
@testable import AntigravityCore

struct AllowanceTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func snapshot() -> QuotaSnapshot {
        let buckets = [
            QuotaBucket(id: "gemini-weekly", displayName: "Weekly", windowKind: .weekly, remainingFraction: 0.5,
                        resetTime: now.addingTimeInterval(2 * 86400), description: nil),
            QuotaBucket(id: "gemini-5h", displayName: "5-hour", windowKind: .fiveHour, remainingFraction: 0.002,
                        resetTime: now.addingTimeInterval(60), description: nil)
        ]
        return QuotaSnapshot(groups: [QuotaGroup(id: "gemini", displayName: "Gemini", description: nil, buckets: buckets)],
                             fetchedAt: now, accountEmail: nil)
    }

    @Test func noHistoryMeansNoForecast() {
        let insights = AnalyticsEngine.buildMenuInsights(snapshot: snapshot(), history: .init(), usage: .init(),
                                                         pricing: .defaultConfig, isIndexing: false, now: now)
        #expect(insights.forecast == nil)
        #expect(insights.sessionForecast == nil)
    }

    @Test func staleAndExpiredWindowsNeverLookFresh() throws {
        var source = Allowance()
        source.snapshot = snapshot()
        let session = try #require(source.snapshot?.geminiFiveHour)
        #expect(session.percentText(at: now) == "<1%")
        #expect(session.percentText(at: now.addingTimeInterval(61)) == "–")
        #expect(!source.needsRefresh(at: now))
        #expect(source.needsRefresh(at: now.addingTimeInterval(61)))
        #expect(source.isStale(at: now.addingTimeInterval(301)))
        source.error = "Offline"
        #expect(source.isStale(at: now))
        source.refreshing = true
        #expect(!source.needsRefresh(at: now))
    }

    @Test func trendExcludesOtherCyclesAndDoesNotBackfill() throws {
        var source = Allowance()
        source.snapshot = snapshot()
        let week = try #require(source.snapshot?.geminiWeekly)
        source.history.weekly = [
            .init(capturedAt: now.addingTimeInterval(-200), resetsAt: now, usedPercent: 91),
            .init(capturedAt: now.addingTimeInterval(-100), resetsAt: week.resetTime, usedPercent: 45)
        ]
        let points = source.weeklyTrend(for: week, at: now)
        #expect(points.count == 2)
        #expect(points.first?.y == 0.55)
        #expect(points.last?.y == 0.50)
    }

    @Test func separatePoolsUseMainCodexLimitsOnlyOnce() throws {
        let json = """
        {"id":3,"result":{"rateLimits":{"primary":{"usedPercent":73,"windowDurationMins":10080}},"rateLimitsByLimitId":{"codex":{"primary":{"usedPercent":73,"windowDurationMins":10080}},"another":{"primary":{"usedPercent":25,"windowDurationMins":60}}}}}
        """
        let parsed = try CodexQuotaClient.parseSnapshot(from: Data(json.utf8), now: now)
        #expect(parsed.groups.map(\.id) == ["codex", "another"])
        #expect(parsed.groups.first?.buckets.count == 1)
        #expect(parsed.groups.first?.buckets.first?.windowKind == .weekly)
        #expect(parsed.groups.last?.buckets.first?.displayName == "1-hour")
    }

    @Test func resetWithinOneMinuteIsRecorded() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = QuotaHistoryStore(fileURL: folder.appendingPathComponent("test.json"), seedURL: nil)
        let first = try #require(snapshot().geminiWeekly)
        let next = QuotaBucket(id: "new", displayName: "New", windowKind: .weekly, remainingFraction: 1,
                               resetTime: now.addingTimeInterval(604800), description: nil)
        _ = await store.record(weekly: first, session: nil, at: now)
        let history = await store.record(weekly: next, session: nil, at: now.addingTimeInterval(10))
        #expect(history.weekly.count == 2)
        #expect(history.session.isEmpty)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHECK_LIVE_LIMITS"] == "1"))
    func liveLimits() async throws {
        async let chat = CodexQuotaClient().fetchSnapshot()
        async let google = QuotaClient().fetchSnapshot()
        for snapshot in try await [chat, google] {
            let buckets = snapshot.groups.flatMap(\.buckets)
            print("Live windows", buckets.map { $0.windowKind.rawValue })
            #expect(!buckets.isEmpty)
            #expect(buckets.contains { $0.windowKind == .weekly && !$0.expired(at: .now) })
        }
    }
}
