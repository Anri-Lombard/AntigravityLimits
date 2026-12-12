import Foundation

/// A user-selected constant rate, expressed in percentage points per day or per hour.
public struct PacePlan: Sendable {
    public let remaining: Double
    public let runOut: Date?
    public let path: [CGPoint]

    public init?(bucket: QuotaBucket, now: Date, rate: Double) {
        guard let duration = bucket.windowKind.durationSeconds, let reset = bucket.resetTime,
              reset > now, rate >= 0, rate.isFinite else { return nil }
        let unit = bucket.windowKind == .weekly ? 86400.0 : 3600.0
        let seconds = reset.timeIntervalSince(now)
        let available = bucket.remainingPercent
        let untilEmpty = rate > 0 ? unit * available / rate : .infinity
        remaining = max(0, available - rate * seconds / unit)
        runOut = untilEmpty < seconds ? now.addingTimeInterval(untilEmpty) : nil
        path = [CGPoint(x: max(0, 1 - seconds / duration), y: available),
                CGPoint(x: max(0, 1 - (seconds - min(seconds, untilEmpty)) / duration), y: remaining)]
    }

    public static func budget(bucket: QuotaBucket, now: Date) -> Double? {
        guard bucket.windowKind.durationSeconds != nil, let reset = bucket.resetTime, reset > now else { return nil }
        let unit = bucket.windowKind == .weekly ? 86400.0 : 3600.0
        return bucket.remainingPercent * unit / reset.timeIntervalSince(now)
    }
}
