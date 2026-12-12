import Foundation
import Testing
@testable import AntigravityCore

struct CodexPricingTests {
    @Test func addsCodexRatesAndPreservesOverrides() {
        var config = PricingConfig.defaultConfig
        config.models.append(ModelRate(prefix: "gpt-5.6-terra", inputPerMillion: 9, outputPerMillion: 9, cacheReadPerMillion: 9))
        let merged = config.forCodex()
        #expect(merged.rate(for: "gpt-6.3-astra")?.outputPerMillion == 40)
        #expect(merged.rate(for: "gpt-5.6-terra")?.inputPerMillion == 9)
    }

    @Test func scannerPricesContextPerRequestIncludingCache() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = "gpt-6.3-astra"
        let header = #"{"type":"turn_context","payload":{"model":"gpt-6.3-astra"}}"#
        func row(_ input: Int) -> String {
            #"{"type":"event_msg","timestamp":"2026-12-12T12:01:00Z","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":\#(input),"cached_input_tokens":270000,"output_tokens":100}}}}"#
        }
        let contents = [header, row(272000), row(273000)].joined(separator: "\n")
        try Data(contents.utf8).write(to: dir.appendingPathComponent("rollout.jsonl"))
        let scanner = CodexActivityScanner(sessionsURL: dir, archivedURL: dir.appendingPathComponent("empty"))
        let now = try #require(QuotaFormatter.parseISO8601("2026-12-12T12:02:00Z"))
        let scan = await scanner.refresh(now: now)
        var config = PricingConfig.defaultConfig.forCodex()
        config.usdZar = 1
        let timeline = ActivityTimeline(usage: scan.usage, pricing: config, now: now,
                                        fiveMinutes: await scanner.fiveMinutes, codex: true)
        let result = try #require(timeline.recent.last?.models[model])
        #expect(result.tokens.totalTokens == 545200)
        #expect(abs(result.inputCost - 0.064) < 0.00001)
        #expect(abs(result.cacheCost - 0.324) < 0.00001)
        #expect(abs(result.outputCost - 0.010) < 0.00001)
        #expect(abs((timeline.today?.cost ?? 0) - result.cost) < 0.00001)
    }

    @Test func pricesRecentAndHistoricalWithSameRates() {
        var config = PricingConfig.defaultConfig.forCodex()
        config.usdZar = 1
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let usage = TokenUsage(inputTokens: 1_000_000)
        let timeline = ActivityTimeline(usage: UsageCacheSnapshot(halfHours: [Int64(now.timeIntervalSince1970) / 1800: ["gpt-6.3-astra": usage]]), pricing: config, now: now, fiveMinutes: [Int64(now.timeIntervalSince1970) / 300: ["gpt-6.3-astra": usage]], codex: true)
        #expect(timeline.recent.last?.total.cost == 8)
        #expect(timeline.today?.cost == 8)
    }
    @Test func longContextPricingMergesDisplayModel() throws {
        var config = PricingConfig.defaultConfig.forCodex()
        config.usdZar = 1
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let tokens = TokenUsage(inputTokens: 1_000_000, outputTokens: 1_000_000)
        let model = "gpt-6.3-astra"
        let timeline = ActivityTimeline(usage: UsageCacheSnapshot(halfHours: [Int64(now.timeIntervalSince1970) / 1800: [model: tokens, model + PricingConfig.codexLongContextMarker: tokens]]), pricing: config, now: now, codex: true)
        let merged = try #require(timeline.days.last?.models[model])
        #expect(merged.tokens.totalTokens == 4_000_000)
        #expect(merged.cost == 124)
    }
}
