import CoreGraphics
import Foundation

/// A display-ready quota path shared by provider-specific quota sources.
public struct UsageProjection: Sendable {
    public let observed: [CGPoint]
    public let projected: [CGPoint]
    public let low: [CGPoint]
    public let high: [CGPoint]
    public let runOut: Date?
    public let remainingAtReset: Double?
    public let quality: String
    public let elapsedFraction: Double

    public init(
        bucket: QuotaBucket,
        entries: [QuotaHistoryEntry],
        forecast: Forecast?,
        now: Date
    ) {
        guard let duration = bucket.windowKind.durationSeconds,
              let reset = bucket.resetTime,
              reset > now
        else {
            observed = []
            projected = []
            low = []
            high = []
            runOut = nil
            remainingAtReset = nil
            quality = "Unavailable"
            elapsedFraction = 0
            return
        }

        let start = reset.addingTimeInterval(-duration)
        let elapsed = Self.clamp(now.timeIntervalSince(start) / duration, 0, 1)
        elapsedFraction = elapsed

        let matching = entries
            .filter { entry in
                guard let entryReset = entry.resetsAt else { return false }
                return abs(entryReset.timeIntervalSince(reset)) <= 300
                    && entry.capturedAt >= start
                    && entry.capturedAt <= now
            }
            .sorted { $0.capturedAt < $1.capturedAt }

        var samples = matching.map {
            Sample(x: Self.normalized($0.capturedAt, start: start, duration: duration), remaining: $0.remainingPercent, date: $0.capturedAt)
        }
        // The live bucket is an actual measurement at `now`, not a synthetic historical sample.
        samples.append(Sample(x: elapsed, remaining: bucket.remainingPercent, date: now))
        samples = Self.coalesce(samples)
        observed = samples.map { CGPoint(x: $0.x, y: $0.remaining) }

        if let forecast,
           Self.isValid(forecast: forecast, reset: reset, duration: duration),
           abs(forecast.now.timeIntervalSince(now)) < 300,
           abs(forecast.usedNow - bucket.usedPercent) < 0.01,
           forecast.curves.p50.count >= 2
        {
            let anchor = CGPoint(x: elapsed, y: bucket.remainingPercent)
            func path(_ points: [CGPoint], until end: Date?) -> [CGPoint] {
                let stop = end.map { Self.normalized($0, start: start, duration: duration) } ?? 1
                var result = [anchor]
                for point in points {
                    let x = Self.clamp((point.x + forecast.cycleStart.timeIntervalSince(start)) / duration, 0, 1)
                    guard x > elapsed, x <= stop, end == nil || x < stop else { continue }
                    result.append(CGPoint(x: x, y: Self.clamp(point.y, 0, 100)))
                }
                if end != nil { result.append(CGPoint(x: stop, y: 0)) }
                return result
            }
            projected = path(forecast.curves.p50, until: forecast.runOut.central)
            if case .bootstrap = forecast.quality {
                low = path(forecast.curves.p90, until: forecast.runOut.early)
                high = path(forecast.curves.p10, until: forecast.runOut.late)
            } else {
                (low, high) = Self.paceBand(samples, path: projected)
            }
            runOut = forecast.runOut.central
            remainingAtReset = Self.clamp(forecast.remainingAtReset.p50, 0, 100)
            quality = Self.forecastQuality(forecast.quality)
            return
        }

        let result = Self.roughProjection(samples: samples, allEntries: entries, bucket: bucket, now: now, reset: reset, duration: duration, elapsedFraction: elapsed)
        projected = result.projected
        (low, high) = Self.paceBand(samples, path: projected)
        runOut = result.runOut
        remainingAtReset = result.remainingAtReset
        quality = result.quality
    }

    public var hasBand: Bool { low.count >= 2 && high.count >= 2 && low != high }
    public var isPaceBand: Bool { hasBand && !quality.hasPrefix("History") }

    /// Reads the same paths the graph draws. A depleted path stays at zero.
    public static func value(_ points: [CGPoint], at x: Double) -> Double? {
        guard let first = points.first, let last = points.last, x >= first.x, x <= 1 else { return nil }
        if x >= last.x { return last.y }
        var l = 0, r = points.count - 1
        while r - l > 1 {
            let mid = (l + r) / 2
            if points[mid].x <= x { l = mid } else { r = mid }
        }
        let a = points[l], b = points[r]
        return a.y + (b.y - a.y) * (x - a.x) / max(1e-12, b.x - a.x)
    }

    public func range(at x: Double) -> ClosedRange<Double>? {
        guard hasBand, x > elapsedFraction, let a = Self.value(low, at: x), let b = Self.value(high, at: x) else { return nil }
        return min(a, b)...max(a, b)
    }

    /// When there are too few full days, resample observed blocks to show sensitivity
    /// to pace. This measures uncertainty in the rate, conditional on continued use.
    private static func paceBand(_ samples: [Sample], path: [CGPoint]) -> ([CGPoint], [CGPoint]) {
        guard let first = samples.first, let last = samples.last, samples.count >= 7,
              let end = path.last, end.y < last.remaining, last.remaining > 0 else { return ([], []) }
        let span = last.date.timeIntervalSince(first.date)
        let count = min(24, Int(span / 300), samples.count - 1)
        guard count >= 6 else { return ([], []) }
        let width = span / Double(count)
        var blocks = [Double](repeating: 0, count: count)
        var changes = 0
        for (a, b) in zip(samples, samples.dropFirst()) {
            // Long gaps do not give independent observations. Never fill them with zeros.
            guard b.date.timeIntervalSince(a.date) <= max(900, width * 2) else { return ([], []) }
            let change = a.remaining - b.remaining
            if change > 0.01 {
                let i = Int(ceil(b.date.timeIntervalSince(first.date) / width)) - 1
                blocks[min(count - 1, max(0, i))] += change
                changes += 1
            }
        }
        let total = blocks.reduce(0, +)
        guard changes >= 3, total > 0 else { return ([], []) }
        var seed: UInt64 = 0x37714587
        var rates = [Double]()
        for _ in 0..<1000 {
            var sum = 0.0
            for _ in 0..<count {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                sum += blocks[Int((seed >> 32) % UInt64(count))]
            }
            rates.append(sum / total)
        }
        rates.sort()
        guard rates[899] - rates[100] > 0.001 else { return ([], []) }
        func scaled(_ rate: Double) -> [CGPoint] {
            // Continue the last slope beyond median exhaustion for slower scenarios.
            var result = [path[0]]
            for point in path.dropFirst() {
                let y = last.remaining - (last.remaining - point.y) * rate
                if y <= 0, let a = result.last {
                    result.append(CGPoint(x: a.x + (point.x - a.x) * a.y / max(1e-12, a.y - y), y: 0))
                    return result
                }
                result.append(CGPoint(x: point.x, y: y))
            }
            if end.x < 1, let point = result.last {
                let slope = rate * (last.remaining - end.y) / max(1e-12, end.x - last.x)
                let dx = min(1 - end.x, point.y / max(1e-12, slope))
                result.append(CGPoint(x: end.x + dx, y: max(0, point.y - dx * slope)))
            }
            return result
        }
        return (scaled(rates[899]), scaled(rates[100]))
    }

    private struct Sample {
        let x: Double
        let remaining: Double
        let date: Date
    }

    private struct RoughResult {
        let projected: [CGPoint]
        let runOut: Date?
        let remainingAtReset: Double?
        let quality: String
    }

    private static func roughProjection(
        samples: [Sample],
        allEntries: [QuotaHistoryEntry],
        bucket: QuotaBucket,
        now: Date,
        reset: Date,
        duration: TimeInterval,
        elapsedFraction: Double
    ) -> RoughResult {
        let usedNow = bucket.usedPercent
        let remainingSeconds = reset.timeIntervalSince(now)
        let positiveRate: Double?
        let quality: String

        if let first = samples.first, let last = samples.last,
           samples.count >= 2, first.remaining > last.remaining,
           last.date.timeIntervalSince(first.date) >= 15 * 60
        {
            let added = max(0, first.remaining - last.remaining)
            let span = last.date.timeIntervalSince(first.date)
            positiveRate = added / span
            quality = "Observed rate"
        } else if elapsedFraction >= 0.05, usedNow > 0 {
            positiveRate = usedNow / max(1, elapsedFraction * duration)
            quality = "Rough pace"
        } else if let priorRate = historicalRate(allEntries: allEntries, now: now, duration: duration) {
            positiveRate = priorRate
            quality = "Prior cycles"
        } else {
            positiveRate = nil
            quality = "Need more history"
        }

        guard let rate = positiveRate, rate > 0 else {
            return RoughResult(projected: [], runOut: nil, remainingAtReset: nil, quality: quality)
        }

        let secondsToEmpty = bucket.remainingPercent / rate
        let runsOut = secondsToEmpty < remainingSeconds
        let endDate = runsOut ? now.addingTimeInterval(secondsToEmpty) : reset
        let endX = normalized(endDate, start: reset.addingTimeInterval(-duration), duration: duration)
        let endRemaining = runsOut ? 0 : max(0, bucket.remainingPercent - rate * remainingSeconds)
        let central = [
            CGPoint(x: elapsedFraction, y: bucket.remainingPercent),
            CGPoint(x: endX, y: endRemaining),
        ]
        return RoughResult(
            projected: central,
            runOut: runsOut ? endDate : nil,
            remainingAtReset: endRemaining,
            quality: quality
        )
    }

    /// Uses only readings from prior reset windows. Current-cycle samples stay isolated in `observed`.
    private static func historicalRate(allEntries: [QuotaHistoryEntry], now: Date, duration: Double) -> Double? {
        let groups = Dictionary(grouping: allEntries.compactMap { entry -> (Date, QuotaHistoryEntry)? in
            guard let reset = entry.resetsAt, reset <= now, entry.capturedAt <= reset, reset.timeIntervalSince(entry.capturedAt) <= duration else { return nil }
            return (reset, entry)
        }, by: { $0.0 })
        let rates = groups.values.compactMap { grouped -> Double? in
            let points = grouped.map(\.1).sorted { $0.capturedAt < $1.capturedAt }
            guard let first = points.first, let last = points.last,
                  points.count >= 2,
                  last.capturedAt.timeIntervalSince(first.capturedAt) >= min(6 * 3600, duration / 10)
            else { return nil }
            return max(0, last.usedPercent - first.usedPercent) / last.capturedAt.timeIntervalSince(first.capturedAt)
        }.filter { $0 > 0 && $0.isFinite }.sorted()
        guard !rates.isEmpty else { return nil }
        return rates[rates.count / 2]
    }

    private static func isValid(forecast: Forecast, reset: Date, duration: TimeInterval) -> Bool {
        abs(forecast.reset.timeIntervalSince(reset)) <= 300
            && abs(forecast.reset.timeIntervalSince(forecast.cycleStart) - duration) <= 300
            && forecast.now <= reset
    }

    private static func coalesce(_ samples: [Sample]) -> [Sample] {
        var unique: [Sample] = []
        for sample in samples.sorted(by: { $0.date < $1.date }) {
            if let last = unique.last, abs(last.x - sample.x) < 0.000001 {
                unique[unique.count - 1] = sample
            } else {
                unique.append(sample)
            }
        }
        return unique
    }

    private static func normalized(_ date: Date, start: Date, duration: TimeInterval) -> Double {
        clamp(date.timeIntervalSince(start) / duration, 0, 1)
    }

    private static func clamp(_ value: Double, _ lower: Double, _ upper: Double) -> Double {
        min(upper, max(lower, value))
    }

    private static func forecastQuality(_ quality: Forecast.Quality) -> String {
        switch quality {
        case let .bootstrap(days): return "History: \(days) days"
        case .rough: return "Rough pace"
        case .none: return "Need more history"
        }
    }
}
