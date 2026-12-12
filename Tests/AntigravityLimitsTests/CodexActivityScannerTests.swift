import Foundation
import Testing
@testable import AntigravityCore

struct CodexActivityScannerTests {
    @Test func scansOnlyTokenMetadata() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sessions = root.appendingPathComponent("sessions/a/b")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let log = sessions.appendingPathComponent("rollout.jsonl")
        let context = "{\"timestamp\":\"2026-12-11T12:00:00Z\",\"type\":\"turn_context\",\"payload\":{\"model\":\"gpt-test\"}}\n"
        let line = "{\"timestamp\":\"2026-12-11T12:00:00Z\",\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"rate_limits\":{\"primary\":{\"used_percent\":25,\"window_minutes\":300}},\"info\":{\"last_token_usage\":{\"input_tokens\":60,\"output_tokens\":40},\"total_token_usage\":{\"input_tokens\":60,\"output_tokens\":40}}}}\n"
        try Data((context + line).utf8).write(to: log)
        let scanner = CodexActivityScanner(sessionsURL: root.appendingPathComponent("sessions"), archivedURL: root.appendingPathComponent("archived"))
        let result = await scanner.refresh(now: try #require(QuotaFormatter.parseISO8601("2026-12-12T12:00:00Z")))
        #expect(result.usage.halfHours.values.first?["gpt-test"]?.totalTokens == 100)
        #expect(result.history.session.count == 1)
    }
}
