import Foundation

/// One provider's last successful reading. Failed refreshes never add history samples.
public struct Allowance: Sendable {
    public var snapshot: QuotaSnapshot?
    public var error: String?
    public var refreshing = false
    public var history = QuotaHistoryData()
    public init() {}

    public func needsRefresh(at now: Date) -> Bool {
        guard !refreshing else { return false }
        guard let snapshot, error == nil else { return true }
        return now.timeIntervalSince(snapshot.fetchedAt) >= 30 ||
            snapshot.groups.flatMap(\.buckets).contains { $0.expired(at: now) }
    }

    public func isStale(at now: Date) -> Bool {
        guard let snapshot else { return false }
        return error != nil || now.timeIntervalSince(snapshot.fetchedAt) > 300
    }

    public func weeklyTrend(for bucket: QuotaBucket, at now: Date) -> [CGPoint] {
        guard let reset = bucket.resetTime, bucket.windowKind == .weekly, reset > now,
              let fetched = snapshot?.fetchedAt else { return [] }
        let start = reset.addingTimeInterval(-604800)
        let points = history.weekly.compactMap { entry -> CGPoint? in
            guard let end = entry.resetsAt, abs(end.timeIntervalSince(reset)) < 300,
                  entry.capturedAt >= start, entry.capturedAt < fetched else { return nil }
            return CGPoint(x: entry.capturedAt.timeIntervalSince(start) / 604800, y: entry.remainingPercent / 100)
        }
        guard fetched >= start else { return [] }
        return points + [CGPoint(x: fetched.timeIntervalSince(start) / 604800, y: bucket.remainingFraction)]
    }
}

public extension QuotaBucket {
    func expired(at now: Date) -> Bool {
        resetTime.map { $0 <= now } ?? false
    }

    func percentText(at now: Date) -> String {
        if expired(at: now) { return "–" }
        if remainingPercent > 0 && remainingPercent < 1 { return "<1%" }
        return "\(Int(remainingPercent.rounded()))%"
    }

    var shortLabel: String {
        windowKind == .other ? displayName : windowKind.shortTitle
    }
}
