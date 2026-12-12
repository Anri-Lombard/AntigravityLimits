import Foundation
import Testing
@testable import AntigravityCore

struct CodexQuotaTests {
    @Test
    func parsesCodexWindowsByDurationAndKeepsCodexFirst() throws {
        let json = """
        {"jsonrpc":"2.0","id":2,"result":{"account":{"email":"person@example.com"}}}
        {"jsonrpc":"2.0","id":3,"result":{"rateLimits":{"primary":{"usedPercent":20,"windowDurationMins":300,"resetsAt":1766000000},"secondary":{"usedPercent":45,"windowDurationMins":10080,"resetsAt":1766600000},"extra":{"usedPercent":10,"windowDurationMins":60,"resetsAt":1765900000}}}}
        """
        let snapshot = try CodexQuotaClient.parseSnapshot(from: Data(json.utf8), now: .distantPast)
        #expect(snapshot.groups.first?.displayName == "Codex")
        #expect(snapshot.accountEmail == "person@example.com")
        #expect(snapshot.groups.first?.buckets.map(\.windowKind) == [.weekly, .fiveHour, .other])
        #expect(snapshot.groups.first?.buckets.first?.remainingFraction == 0.55)
    }

    @Test
    func acceptsSnakeCaseAndOmitsMissingWindows() throws {
        let json = """
        {"id":3,"result":{"rate_limit":{"primary_window":{"used_percent":12.5,"limit_window_seconds":604800,"reset_at":1766600000},"secondary_window":null}}}
        """
        let snapshot = try CodexQuotaClient.parseSnapshot(from: Data(json.utf8), now: .distantPast)
        let bucket = try #require(snapshot.groups.first?.buckets.first)
        #expect(bucket.windowKind == .weekly)
        #expect(bucket.remainingPercent == 87.5)
    }

    @Test
    func rejectsAnEmptyRateLimitResponse() {
        #expect(throws: CodexQuotaError.noLimitsAvailable) {
            try CodexQuotaClient.parseSnapshot(from: Data("{\"id\":3,\"result\":{\"rateLimits\":{}}}".utf8), now: .now)
        }
    }

    @Test
    func parsesOptionalDailyUsageBuckets() throws {
        let json = """
        {"id":2,"result":{"dailyUsageBuckets":[{"startDate":"2026-12-10","tokens":1200},{"startDate":"2026-12-11","totalTokens":3456}]}}
        """
        let usage = try CodexQuotaClient.parseUsage(from: Data(json.utf8))
        #expect(usage == ["2026-12-10": 1200, "2026-12-11": 3456])
    }
}
