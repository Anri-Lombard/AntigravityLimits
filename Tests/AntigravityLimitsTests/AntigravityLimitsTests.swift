import Foundation
import Testing
@testable import AntigravityCore

struct AntigravityLimitsTests {
    private let sampleJSON = """
    {
      "groups": [
        {
          "displayName": "Claude and GPT models",
          "buckets": [
            {
              "bucketId": "3p-weekly",
              "displayName": "Weekly Limit Remaining",
              "window": "weekly",
              "resetTime": "2026-12-04T12:54:31Z",
              "remainingFraction": 0.4559707
            },
            {
              "bucketId": "3p-5h",
              "displayName": "Five Hour Limit Remaining",
              "window": "5h",
              "remainingFraction": 1
            }
          ]
        },
        {
          "displayName": "Gemini Models",
          "buckets": [
            {
              "bucketId": "gemini-5h",
              "displayName": "Five Hour Limit Remaining",
              "window": "5h",
              "resetTime": "2026-11-28T20:30:44Z",
              "remainingFraction": 0.991192
            },
            {
              "bucketId": "gemini-weekly",
              "displayName": "Weekly Limit Remaining",
              "window": "weekly",
              "resetTime": "2026-12-03T07:01:48Z",
              "remainingFraction": 0.7388149
            }
          ]
        }
      ]
    }
    """

    @Test
    func parsesSummaryAndAlwaysSelectsGeminiWeeklyForMenuBar() throws {
        let now = try #require(QuotaFormatter.parseISO8601("2026-11-28T17:00:00Z"))
        let snap = try QuotaSummaryParser.parse(
            data: Data(sampleJSON.utf8),
            accountEmail: "user@example.com",
            now: now
        )

        #expect(snap.groups.first?.displayName == "Gemini Models")
        #expect(snap.groups.first?.buckets.first?.id == "gemini-weekly")
        #expect(snap.claudeWeekly?.id == "3p-weekly")

        let display = QuotaFormatter.menuBarDisplay(snapshot: snap, forecast: nil, now: now)
        #expect(display.primaryText == "74% -8%")
        #expect(display.warningSuffix == nil)
    }

    @Test
    func parsesGroupModelSubtitlesAndSurfacesExtraGroups() throws {
        let json = """
        {
          "groups": [
            {
              "displayName": "Gemini Models",
              "description": "Models within this group: Gemini 4 Neon, Gemini 4 Carbon, Gemini 4 Hydrogen",
              "buckets": [
                { "bucketId": "gemini-weekly", "window": "weekly", "remainingFraction": 0.56 },
                { "bucketId": "gemini-5h", "window": "5h", "remainingFraction": 0.98 }
              ]
            },
            {
              "displayName": "Claude and GPT models",
              "description": "Models within this group: Claude Opus 5.5, Claude Sonnet 5.5",
              "buckets": [
                { "bucketId": "3p-weekly", "window": "weekly", "remainingFraction": 1.0 },
                { "bucketId": "3p-5h", "window": "5h", "remainingFraction": 1.0 }
              ]
            },
            {
              "displayName": "Experimental Models",
              "description": "Models within this group: Future Model X",
              "buckets": [
                { "bucketId": "exp-5h", "window": "5h", "remainingFraction": 0.8 }
              ]
            }
          ]
        }
        """
        let snap = try QuotaSummaryParser.parse(data: Data(json.utf8), accountEmail: nil)
        #expect(snap.geminiGroup?.modelsSubtitle == "Gemini 4 Neon, Gemini 4 Carbon, Gemini 4 Hydrogen")
        #expect(snap.claudeGroup?.modelsSubtitle == "Claude Opus 5.5, Claude Sonnet 5.5")
        #expect(snap.extraGroups.count == 1)
        #expect(snap.extraGroups.first?.displayName == "Experimental Models")
        #expect(snap.extraGroups.first?.modelsSubtitle == "Future Model X")
    }

    @Test
    func menuBarAddsRunOutSuffixOnlyWhenForecastCentralRunsOut() throws {
        let now = try #require(QuotaFormatter.parseISO8601("2026-11-28T17:00:00Z"))
        let reset = now.addingTimeInterval(5 * 24 * 3600)
        let bucket = QuotaBucket(
            id: "gemini-weekly",
            displayName: "Weekly",
            windowKind: .weekly,
            remainingFraction: 0.5,
            resetTime: reset,
            description: nil
        )
        let snap = QuotaSnapshot(
            groups: [QuotaGroup(id: "gemini", displayName: "Gemini Models", description: nil, buckets: [bucket])],
            fetchedAt: now,
            accountEmail: nil
        )
        let forecast = Forecast(
            cycleStart: reset.addingTimeInterval(-7 * 24 * 3600),
            reset: reset,
            now: now,
            usedNow: 50,
            atReset: .init(p10: 95, p50: 130, p90: 160),
            runOut: .init(
                early: now.addingTimeInterval(36 * 3600),
                central: now.addingTimeInterval(48 * 3600),
                late: nil
            ),
            straightLineUsedAtReset: 175,
            recent24hUsedAtReset: 150,
            curves: .init(p10: [], p50: [], p90: []),
            quality: .bootstrap(days: 6)
        )
        let display = QuotaFormatter.menuBarDisplay(snapshot: snap, forecast: forecast, now: now)
        #expect(display.primaryText == "50% +21%")
        #expect(display.warningSuffix == "2d")
    }

    @Test
    func pricingMatchesLongestPrefixAndFlagsUnpriced() {
        let pricing = PricingConfig.defaultConfig
        #expect(pricing.rate(for: "gemini-4-neon")?.inputPerMillion == 3.0)
        #expect(pricing.rate(for: "gemini-4-hydrogen-tiered-xhigh")?.outputPerMillion == 7.5)
        #expect(pricing.rate(for: "claude-opus-5-5-high")?.outputPerMillion == 20.0)
        #expect(pricing.rate(for: "some-future-unpriced-model") == nil)

        let cost = pricing.costUSD(
            model: "gemini-4-neon",
            input: 1_000_000,
            output: 1_000_000,
            cacheRead: 10_000_000,
            cacheWrite: 0
        )
        #expect(cost != nil)
        #expect(abs((cost?.total ?? 0) - 19.5) < 0.001)
    }

    @Test
    func bootstrapForecastClampsNegativeNightlyDriftAndStaysDeterministic() throws {
        let cal = Calendar(identifier: .gregorian)
        let now = try #require(QuotaFormatter.parseISO8601("2026-11-28T17:00:00Z"))
        let reset = try #require(QuotaFormatter.parseISO8601("2026-12-03T07:00:00Z"))
        let cycleStart = reset.addingTimeInterval(-7 * 24 * 3600)

        // Build 5 prior full days of steady ~10%/day burn with a -0.5% nightly drift each day
        // plus current cycle rising points.
        var entries: [QuotaHistoryEntry] = []
        let prevReset = try #require(QuotaFormatter.parseISO8601("2026-11-28T07:00:00Z"))
        var used = 0.0
        for dayOffset in 0..<5 {
            let base = prevReset.addingTimeInterval(Double(dayOffset - 7) * 86400)
            for h in stride(from: 6, through: 22, by: 2) {
                used += 1.2
                entries.append(QuotaHistoryEntry(capturedAt: base.addingTimeInterval(Double(h) * 3600), resetsAt: prevReset, usedPercent: used))
            }
            // Nightly negative drift should be clamped to 0, not subtracted!
            entries.append(QuotaHistoryEntry(capturedAt: base.addingTimeInterval(23.5 * 3600), resetsAt: prevReset, usedPercent: max(0, used - 0.6)))
        }

        // Current cycle: rising snapshots up to 26% used
        for (idx, pct) in [4.0, 11.0, 19.0, 26.0].enumerated() {
            let t = cycleStart.addingTimeInterval(Double(idx + 1) * 12 * 3600)
            entries.append(QuotaHistoryEntry(capturedAt: t, resetsAt: reset, usedPercent: pct))
        }

        let liveBucket = QuotaBucket(
            id: "gemini-weekly",
            displayName: "Weekly",
            windowKind: .weekly,
            remainingFraction: 0.74,
            resetTime: reset,
            description: nil
        )
        let snap = QuotaSnapshot(
            groups: [QuotaGroup(id: "gemini", displayName: "Gemini Models", description: nil, buckets: [liveBucket])],
            fetchedAt: now,
            accountEmail: "test@example.com"
        )
        let history = QuotaHistoryData(weekly: entries, session: [])
        let ins1 = AnalyticsEngine.buildMenuInsights(
            snapshot: snap,
            history: history,
            usage: UsageCacheSnapshot(),
            pricing: .defaultConfig,
            isIndexing: false,
            now: now,
            calendar: cal
        )
        let ins2 = AnalyticsEngine.buildMenuInsights(
            snapshot: snap,
            history: history,
            usage: UsageCacheSnapshot(),
            pricing: .defaultConfig,
            isIndexing: false,
            now: now,
            calendar: cal
        )

        #expect(ins1.forecast != nil)
        #expect(ins1.forecast == ins2.forecast)
        #expect(ins1.earlyResetCount == 1)
        #expect((ins1.forecast?.atReset.p50 ?? 0) > 50)
        #expect((ins1.forecast?.atReset.p50 ?? 200) < 95)
    }

    @Test
    func protobufSeekReaderDecodesTurnAndStepMetadata() {
        // Construct minimal gen_metadata protobuf:
        // f4 = "exec-123"
        // f1 = chat { f4 = usage { f1 = 1535, f2 = 1000, f3 = 250, f5 = 5000 }, f19 = "gemini-4-neon" }
        func varint(_ v: UInt64) -> [UInt8] {
            var x = v
            var out: [UInt8] = []
            repeat {
                var b = UInt8(x & 0x7F)
                x >>= 7
                if x != 0 { b |= 0x80 }
                out.append(b)
            } while x != 0
            return out
        }
        func fieldVarint(_ num: Int, _ val: UInt64) -> [UInt8] {
            varint(UInt64(num << 3)) + varint(val)
        }
        func fieldBytes(_ num: Int, _ payload: [UInt8]) -> [UInt8] {
            varint(UInt64((num << 3) | 2)) + varint(UInt64(payload.count)) + payload
        }

        let usage = fieldVarint(1, 1535) + fieldVarint(2, 1000) + fieldVarint(3, 250) + fieldVarint(5, 5000)
        let bigSkippedField = [UInt8](repeating: 0x41, count: 5000)
        let chat = fieldBytes(2, bigSkippedField) + fieldBytes(4, usage) + fieldBytes(19, Array("gemini-4-neon".utf8))
        let root = fieldBytes(4, Array("exec-123".utf8)) + fieldBytes(1, chat)

        let parsed = ProtoBlobReader.parseGenMetadata(bytes: root)
        #expect(parsed?.executionID == "exec-123")
        #expect(parsed?.resolvedModelName == "gemini-4-neon")
        #expect(parsed?.inputTokens == 1000)
        #expect(parsed?.outputTokens == 250)
        #expect(parsed?.cacheReadTokens == 5000)
    }

    @Test
    func tokenFormattingHandlesBillionTierAndCacheSavingsAccounting() {
        #expect(QuotaFormatter.formatTokens(4_120_000_000) == "4.12B tok")
        #expect(QuotaFormatter.formatTokens(12_500_000) == "12.5M tok")
        #expect(QuotaFormatter.formatTokens(42_000) == "42k tok")
        #expect(QuotaFormatter.formatTokens(999) == "999 tok")

        let pricing = PricingConfig.defaultConfig
        // gemini-4-neon: input $3.00/M, cacheRead $0.15/M, cacheWrite $0 -> saving $2.85/M
        let neonSaved = pricing.cacheSavedUSD(model: "gemini-4-neon", cacheRead: 10_000_000, cacheWrite: 0)
        #expect(neonSaved != nil)
        #expect(abs((neonSaved ?? 0) - 28.5) < 0.001)

        // claude-opus-5-5-high: input $4.00/M, cacheRead $0.20/M, cacheWrite $5.00/M
        // 10M cacheRead saves $38.00, 2M cacheWrite premium costs $2.00 -> net $36.00
        let opusSaved = pricing.cacheSavedUSD(model: "claude-opus-5-5-high", cacheRead: 10_000_000, cacheWrite: 2_000_000)
        #expect(opusSaved != nil)
        #expect(abs((opusSaved ?? 0) - 36.0) < 0.001)

        #expect(pricing.cacheSavedUSD(model: "unknown-future-model", cacheRead: 1_000_000, cacheWrite: 0) == nil)
    }

    @Test
    func dailyCostsPreserveFullTimelineModelStacksHourlyProfilesAndHonestyGates() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let pricing = PricingConfig.defaultConfig

        // Anchor "now" at 2026-11-29 09:15 UTC (after 08:00 so intraday ratio is active).
        let now = try #require(QuotaFormatter.parseISO8601("2026-11-29T09:15:00Z"))
        let todayStart = cal.startOfDay(for: now)

        // Build 18 calendar days of history (day -17 .. today):
        // - day -17: partial first day starting at 11:00 (should be flagged isPartialFirstDay & excluded from full-day baseline)
        // - day -10: 0-usage gap day (should still appear in dailyCosts with totalUSD == 0 and vsUsualRatio == nil)
        // - day -5: peak day (high neon + opus spend)
        // - day -2: lightest full day
        // - today (day 0): morning spend at 08:30 matching usual morning pace
        var halfHours: [Int64: [String: TokenUsage]] = [:]

        func addBucket(dayOffset: Int, hour: Int, minute: Int = 0, model: String, usage: TokenUsage) {
            let day = cal.date(byAdding: .day, value: dayOffset, to: todayStart)!
            let ts = day.addingTimeInterval(Double(hour * 3600 + minute * 60))
            let hh = Int64(ts.timeIntervalSince1970) / 1800
            var m = halfHours[hh] ?? [:]
            var u = m[model] ?? TokenUsage()
            u.add(usage)
            m[model] = u
            halfHours[hh] = m
        }

        // Partial first day (-17) starting at 11:00
        addBucket(dayOffset: -17, hour: 11, model: "gemini-4-neon", usage: TokenUsage(
            inputTokens: 1_000_000, outputTokens: 100_000, cacheReadTokens: 10_000_000, calls: 50
        ))

        // Full days (-16 .. -1), skipping -10 (gap day)
        for offset in -16 ... -1 {
            if offset == -10 { continue }
            let scale: Int64
            if offset == -5 { scale = 4 }       // peak day
            else if offset == -2 { scale = 1 }  // lightest full day
            else { scale = 2 }

            // Morning 08:30 activity (so intraday ratio at 09:15 has a meaningful median > R100)
            addBucket(dayOffset: offset, hour: 8, minute: 30, model: "gemini-4-neon", usage: TokenUsage(
                inputTokens: 1_500_000 * scale,
                outputTokens: 200_000 * scale,
                cacheReadTokens: 15_000_000 * scale,
                calls: Int32(40 * scale)
            ))
            // Afternoon 14:00 activity with second model
            addBucket(dayOffset: offset, hour: 14, minute: 0, model: "gemini-4-neon", usage: TokenUsage(
                inputTokens: 2_000_000 * scale,
                outputTokens: 300_000 * scale,
                cacheReadTokens: 20_000_000 * scale,
                calls: Int32(60 * scale)
            ))
            addBucket(dayOffset: offset, hour: 14, minute: 0, model: "claude-opus-5-5-high", usage: TokenUsage(
                inputTokens: 500_000 * scale,
                outputTokens: 100_000 * scale,
                cacheReadTokens: 5_000_000 * scale,
                calls: Int32(10 * scale)
            ))
            if offset == -1 {
                addBucket(dayOffset: offset, hour: 16, model: "unpriced-experimental", usage: TokenUsage(
                    inputTokens: 50_000, outputTokens: 10_000, calls: 2
                ))
            }
        }

        // Today (offset 0) at 08:30: same morning volume as a normal (scale=2) day!
        addBucket(dayOffset: 0, hour: 8, minute: 30, model: "gemini-4-neon", usage: TokenUsage(
            inputTokens: 3_000_000,
            outputTokens: 400_000,
            cacheReadTokens: 30_000_000,
            calls: 80
        ))

        let usage = UsageCacheSnapshot(version: 1, dbs: [:], halfHours: halfHours)
        let reset = now.addingTimeInterval(4 * 86400)
        let liveBucket = QuotaBucket(
            id: "gemini-weekly",
            displayName: "Weekly",
            windowKind: .weekly,
            remainingFraction: 0.7,
            resetTime: reset,
            description: nil
        )
        let snap = QuotaSnapshot(
            groups: [QuotaGroup(id: "gemini", displayName: "Gemini Models", description: nil, buckets: [liveBucket])],
            fetchedAt: now,
            accountEmail: "test@example.com"
        )

        let model = AnalyticsEngine.buildWindowModel(
            snapshot: snap,
            history: QuotaHistoryData(),
            usage: usage,
            pricing: pricing,
            isIndexing: false,
            now: now,
            calendar: cal
        )

        // 1. All 18 calendar days present (no 14-day cap), oldest -> today.
        #expect(model.dailyCosts.count == 18)
        #expect(model.dailyCosts.first?.isPartialFirstDay == true)
        #expect(model.dailyCosts.first?.vsUsualRatio == nil)
        #expect(model.dailyCosts.last?.isToday == true)

        // 2. Gap day (-10 -> index 7) present with 0 spend and nil ratio.
        let gapDay = model.dailyCosts[7]
        #expect(gapDay.totalUSD == 0)
        #expect(gapDay.vsUsualRatio == nil)
        #expect(gapDay.models.isEmpty)

        // 3. Peak day (-5 -> index 12) has models sorted desc, hourlyUSD summing to totalUSD, vsUsualRatio ~ 2.0.
        let peakBar = model.dailyCosts[12]
        #expect(peakBar.models.count == 2)
        #expect(peakBar.models[0].model == "gemini-4-neon")
        #expect(peakBar.models[1].model == "claude-opus-5-5-high")
        #expect(peakBar.hourlyUSD.count == 24)
        #expect(abs(peakBar.hourlyUSD.reduce(0, +) - peakBar.totalUSD) < 0.0001)
        #expect(abs((peakBar.inputCostUSD + peakBar.cacheCostUSD + peakBar.outputCostUSD) - peakBar.totalUSD) < 0.0001)
        #expect(abs((peakBar.vsUsualRatio ?? 0) - 2.0) < 0.05)

        // 4. Unpriced model on day -1 is sorted last and unpricedTokens recorded.
        let yesterdayBar = model.dailyCosts[16]
        #expect(yesterdayBar.models.last?.model == "unpriced-experimental")
        #expect(yesterdayBar.models.last?.costUSD == nil)
        #expect(yesterdayBar.unpricedTokens == 60_000)

        // 5. Today morning honesty gate: intraday ratio is ~1.0 (NOT partial/full ~0.35!).
        let todayBar = try #require(model.dailyCosts.last)
        #expect(todayBar.vsUsualRatio != nil)
        #expect(abs((todayBar.vsUsualRatio ?? 0) - 1.0) < 0.05)

        // 6. Before 08:00, today's vsUsualRatio MUST be nil.
        let earlyNow = try #require(QuotaFormatter.parseISO8601("2026-11-29T07:30:00Z"))
        let earlyModel = AnalyticsEngine.buildWindowModel(
            snapshot: snap,
            history: QuotaHistoryData(),
            usage: usage,
            pricing: pricing,
            isIndexing: false,
            now: earlyNow,
            calendar: cal
        )
        #expect(earlyModel.dailyCosts.last?.vsUsualRatio == nil)

        // 7. UsageInsights accuracy & honesty.
        let ui = model.usageInsights
        #expect(ui.fullDayCount == 15) // 16 days (-16..-1) minus 1 gap day (-10)
        #expect(ui.peakDay?.dayStart == peakBar.dayStart)
        #expect(ui.lightestFullDay?.dayStart == model.dailyCosts[15].dayStart) // day -2 (not partial day -17!)
        #expect(ui.medianFullDayUSD != nil)
        #expect(ui.meanFullDayUSD != nil)
        #expect(ui.projected30dUSD != nil)
        #expect(abs((ui.projected30dUSD ?? 0) - (ui.meanFullDayUSD ?? 0) * 30.0) < 0.01)
        #expect((ui.cacheHitRate ?? 0) > 0.85)
        #expect(ui.cacheSavedUSD > 100)
        #expect((ui.cacheSavingsMultiplier ?? 0) > 1.5)
        #expect(ui.orderedModelKeys.first == "gemini-4-neon")
        #expect(ui.dominantHistoryModel?.model == "gemini-4-neon")
        #expect(ui.typicalHourlyUSD.count == 24)
        #expect(ui.typicalHourlyUSD[8] > 0 && ui.typicalHourlyUSD[14] > 0 && ui.typicalHourlyUSD[3] == 0)
        #expect(model.cycleReset == reset)
        #expect(model.cycleStart == reset.addingTimeInterval(-7 * 86400))
    }

    @Test
    func usageInsightsRespectHonestyGatesWithShortHistory() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = try #require(QuotaFormatter.parseISO8601("2026-11-29T12:00:00Z"))
        let yesterday = cal.date(byAdding: .day, value: -1, to: cal.startOfDay(for: now))!
        let hh = Int64(yesterday.addingTimeInterval(6 * 3600).timeIntervalSince1970) / 1800

        let usage = UsageCacheSnapshot(
            version: 1,
            dbs: [:],
            halfHours: [hh: ["gemini-4-neon": TokenUsage(inputTokens: 1_000_000, outputTokens: 100_000, cacheReadTokens: 5_000_000, calls: 10)]]
        )
        let model = AnalyticsEngine.buildWindowModel(
            snapshot: nil,
            history: QuotaHistoryData(),
            usage: usage,
            pricing: .defaultConfig,
            isIndexing: false,
            now: now,
            calendar: cal
        )

        #expect(model.usageInsights.fullDayCount == 1)
        #expect(model.usageInsights.medianFullDayUSD == nil)
        #expect(model.usageInsights.meanFullDayUSD == nil)
        #expect(model.usageInsights.projected30dUSD == nil)
        #expect(model.usageInsights.lightestFullDay == nil)
        #expect(model.dailyCosts.allSatisfy { $0.vsUsualRatio == nil })
    }

    @Test
    func cachedUsageFileDecodesWithoutInvalidationAndBuildsSaneWindowModel() throws {
        let cacheURL = LocalUsageScanner.defaultCacheURL()
        guard let raw = try? Data(contentsOf: cacheURL) else { return }
        let usage = try JSONDecoder().decode(UsageCacheSnapshot.self, from: raw)
        #expect(usage.version == 1)
        guard let latestHH = usage.halfHours.keys.max() else { return }

        let now = Date(timeIntervalSince1970: Double(latestHH * 1800 + 900))
        let pricing = PricingConfig.loadOrSeed()
        let model = AnalyticsEngine.buildWindowModel(
            snapshot: nil,
            history: QuotaHistoryData(),
            usage: usage,
            pricing: pricing,
            isIndexing: false,
            now: now
        )

        #expect(!model.dailyCosts.isEmpty)
        #expect(model.usageInsights.typicalHourlyUSD.count == 24)
        #expect(model.usageInsights.totalHistoryUSD.isFinite && model.usageInsights.totalHistoryUSD >= 0)
        #expect(model.usageInsights.cacheSavedUSD.isFinite && model.usageInsights.cacheSavedUSD >= 0)
        if let hit = model.usageInsights.cacheHitRate {
            #expect(hit >= 0 && hit <= 1)
        }
        for bar in model.dailyCosts {
            #expect(bar.hourlyUSD.count == 24)
            #expect(bar.totalUSD.isFinite && bar.totalUSD >= 0)
            #expect(abs(bar.hourlyUSD.reduce(0, +) - bar.totalUSD) < 0.01)
            if let r = bar.vsUsualRatio {
                #expect(r.isFinite && r >= 0)
            }
        }
    }

    @Test
    func valuePerWeeklyPctDoesNotDoubleCountAdjacentHourlyIntervals() throws {
        let base = try #require(QuotaFormatter.parseISO8601("2026-11-24T00:59:20Z"))
        let reset = try #require(QuotaFormatter.parseISO8601("2026-12-01T00:00:00Z"))
        var entries: [QuotaHistoryEntry] = []
        var halfHours: [Int64: [String: TokenUsage]] = [:]

        // 55 consecutive hourly snapshots: each hour burns 1% and spends $20 in Gemini ($10 per 30m) + $10 in Claude.
        // gemini-4-neon output is $15/1M -> 666_667 output tokens = $10.00 per half-hour.
        var used = 1.0
        for h in 0..<56 {
            let t = base.addingTimeInterval(Double(h) * 3600)
            entries.append(QuotaHistoryEntry(capturedAt: t, resetsAt: reset, usedPercent: used))
            if h < 55 {
                let s0 = Int64(floor(t.timeIntervalSince1970 / 1800.0))
                for offset: Int64 in [1, 2] {
                    let b = s0 + offset
                    // Alternate slightly so Pearson r is well-defined (non-zero variance).
                    let scale: Int64 = (h % 2 == 0) ? 1 : 2
                    halfHours[b] = [
                        "gemini-4-neon": TokenUsage(outputTokens: 666_667 * scale, calls: 5),
                        "claude-opus-5-5-high": TokenUsage(outputTokens: 500_000, calls: 2),
                    ]
                }
                used += (h % 2 == 0) ? 1.0 : 2.0
            }
        }

        let ins = AnalyticsEngine.buildMenuInsights(
            snapshot: nil,
            history: QuotaHistoryData(weekly: entries, session: []),
            usage: UsageCacheSnapshot(version: 1, dbs: [:], halfHours: halfHours),
            pricing: .defaultConfig,
            isIndexing: false,
            now: base.addingTimeInterval(56 * 3600)
        )
        let val = try #require(ins.valuePerWeeklyPctUSD)
        #expect(abs(val - 20.0) < 1.0)
    }

    @Test
    func userAgentTracksNewerInstalledAntigravityWithoutRegressingBelowFloor() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ag-ua-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let newerPlist = tmpDir.appendingPathComponent("newer.plist")
        let olderPlist = tmpDir.appendingPathComponent("older.plist")
        try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleShortVersionString": "2.41.3"],
            format: .xml,
            options: 0
        ).write(to: newerPlist)
        try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleShortVersionString": "2.9.1"],
            format: .xml,
            options: 0
        ).write(to: olderPlist)

        #expect(QuotaClient.resolveUserAgent(plistPaths: [newerPlist.path]).hasPrefix("antigravity/hub/2.41.3 "))
        #expect(QuotaClient.resolveUserAgent(plistPaths: [olderPlist.path]).hasPrefix("antigravity/hub/2.36.0 "))
        #expect(QuotaClient.resolveUserAgent(plistPaths: ["/nonexistent/Info.plist"]).hasPrefix("antigravity/hub/2.36.0 "))
    }
}
