import Foundation
import Testing
@testable import AntigravityCore

struct CodexCreditTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var reset: Date { now.addingTimeInterval(3600) }

    private func snapshot(_ balance: Double, left: Double = 0, owner: String = "one", at: Date? = nil) -> QuotaSnapshot {
        let week = QuotaBucket(id: "codex-primary", displayName: "Weekly", windowKind: .weekly,
                               remainingFraction: left, resetTime: reset, description: nil)
        return QuotaSnapshot(groups: [.init(id: "codex", displayName: "Codex", description: nil, buckets: [week])],
                             fetchedAt: at ?? now, accountEmail: nil, credits: .balance(balance),
                             creditAccount: owner, plan: "test")
    }

    private func sample(_ minutesAgo: Double, _ balance: Double) -> CreditReading {
        CreditReading(date: now.addingTimeInterval(-minutesAgo * 60), balance: balance, reset: reset, plan: "test", owner: CreditReading.ownerKey("one"), exhausted: true)
    }

    @Test func parsesMainBalanceEvenAtZeroAllowance() throws {
        let json = """
        {"id":3,"result":{"rateLimitsByLimitId":{"codex":{"primary":{"usedPercent":100,"windowDurationMins":10080,"resetsAt":1800003600},"credits":{"balance":"52.125","hasCredits":true,"unlimited":false}},"other":{"credits":{"balance":999}}},"rateLimitResetCredits":{"availableCount":12}}}
        """
        let result = try CodexQuotaClient.parseSnapshot(from: Data(json.utf8), now: now)
        #expect(result.credits == .balance(52.125))
        #expect(result.exhaustedUntil == reset)
        #expect(result.groups.first?.buckets.first?.remainingFraction == 0)
    }

    @Test func missingMalformedAndUnlimitedNeverBecomeZero() {
        #expect(CodexCredits.parse(nil) == nil)
        #expect(CodexCredits.parse(["balance": "nan"]) == nil)
        #expect(CodexCredits.parse(["balance": true]) == nil)
        #expect(CodexCredits.parse(["balance": 0]) == .balance(0))
        #expect(CodexCredits.parse(["balance": -2.5]) == .balance(-2.5))
        #expect(CodexCredits.parse(["unlimited": true, "balance": "0"]) == .unlimited)
        #expect(CodexCredits.parse(["hasCredits": true]) == .available)
        #expect(CodexCredits.parse(["has_credits": false]) == .unavailable)
    }

    @Test func creditOnlyAccountDoesNotInventAWeeklyAllowance() throws {
        let data = Data(#"{"id":3,"result":{"rateLimits":{"credits":{"balance":"25"}}}}"#.utf8)
        let result = try CodexQuotaClient.parseSnapshot(from: data, now: now)
        #expect(result.credits == .balance(25))
        #expect(result.groups.isEmpty)
        #expect(result.creditReading == nil)
    }

    @Test func filtersCyclesAndPlansAndPrefersLiveOverReplay() throws {
        let old = CreditReading(date: now.addingTimeInterval(-7200), balance: 1000, reset: now, plan: "test", owner: CreditReading.ownerKey("one"), exhausted: true)
        let other = CreditReading(date: now.addingTimeInterval(-3900), balance: 800, reset: reset, plan: "other", owner: CreditReading.ownerKey("one"), exhausted: true)
        let local = [old, other, sample(60, 400), sample(30, 60), sample(30, 60), sample(15, 45), sample(-1, 12)]
        let trend = try #require(CreditTrend(snapshot: snapshot(30), local: local, live: [sample(60, 90)]))
        #expect(trend.readings.map(\.balance) == [90, 60, 45, 30])
        #expect(trend.netUsed == 60)
        #expect(trend.hourlyRate == 60)
        #expect(trend.runOut == now.addingTimeInterval(1800))
    }

    @Test func stopsAtResetAndRejectsMisleadingEstimates() throws {
        let local = [sample(45, 105), sample(30, 100), sample(15, 95)]
        let trend = try #require(CreditTrend(snapshot: snapshot(90), local: local, live: []))
        #expect(trend.runOut == nil)
        #expect(trend.end == reset)
        #expect(trend.atReset == 70)
        #expect(CreditTrend(snapshot: snapshot(90, left: 0.1), local: local, live: [])?.end == nil)
        #expect(CreditTrend(snapshot: snapshot(90), local: [], live: [])?.netUsed == nil)
        #expect(CreditTrend(snapshot: snapshot(90), local: Array(local.dropFirst(2)), live: [])?.end == nil)
        #expect(CreditTrend(snapshot: snapshot(90), local: local + [sample(10, 200)], live: [])?.end == nil)
        #expect(CreditTrend(snapshot: snapshot(0), local: local, live: [])?.end == nil)
        #expect(CreditTrend(snapshot: snapshot(90, at: reset), local: local, live: []) == nil)
    }

    @Test func doesNotUsePlanTimeToEstimateCreditPace() {
        let earlier = CreditReading(date: now.addingTimeInterval(-3600), balance: 90, reset: reset,
                                    plan: "test", owner: CreditReading.ownerKey("one"), exhausted: false)
        let local = [earlier, sample(25, 70), sample(20, 55), sample(10, 40)]
        let trend = CreditTrend(snapshot: snapshot(30), local: local, live: [])
        #expect(trend?.netUsed == 60)
        #expect(trend?.hourlyRate == nil)
    }

    @Test func requiresSameOwnerAndToleratesSmallResetDrift() throws {
        let drift = CreditReading(date: now.addingTimeInterval(-3600), balance: 90, reset: reset.addingTimeInterval(5),
                                  plan: "test", owner: CreditReading.ownerKey("one"), exhausted: true)
        let local = [drift, sample(30, 60), sample(15, 45)]
        #expect(CreditTrend(snapshot: snapshot(30), local: local, live: [])?.netUsed == 60)
        #expect(CreditTrend(snapshot: snapshot(30, owner: "two"), local: local, live: [])?.netUsed == nil)
    }

    @Test func replayDoesNotDoubleCountAndIdleGapsBreakForecast() {
        let local = [sample(60, 90), sample(40, 70), sample(39, 74), sample(38, 68), sample(20, 50)]
        let trend = CreditTrend(snapshot: snapshot(30), local: local, live: [])
        #expect(trend?.netUsed == 60)
        #expect(trend?.hourlyRate == 60)
        let gap = [sample(110, 100), sample(100, 90), sample(90, 80), sample(10, 40)]
        #expect(CreditTrend(snapshot: snapshot(30), local: gap, live: [])?.end == nil)
    }

    @Test func storedSamplesSurviveRestartAndNeverCrossAccounts() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("credits.json")
        let first = CreditStore(url: url)
        _ = await first.record(snapshot(80, at: now.addingTimeInterval(-600)))
        let second = CreditStore(url: url)
        let saved = await second.record(snapshot(75))
        #expect(saved.map(\.balance) == [80, 75])
        let switched = await second.record(snapshot(25, owner: "two"))
        #expect(switched.map(\.balance) == [25])
        let restored = await second.record(snapshot(70, at: now.addingTimeInterval(180)))
        #expect(restored.map(\.balance) == [80, 75, 70])
    }
}
