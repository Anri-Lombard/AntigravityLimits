import Foundation

public extension ActivitySlice {
    /// The reference line uses finished periods, including quiet ones.
    static func average(_ items: [ActivitySlice], cost: Bool, now: Date,
                        interval: Calendar.Component, calendar: Calendar = .current) -> Double? {
        let values = items.compactMap { item -> Double? in
            let end = interval == .minute ? item.id.addingTimeInterval(300) :
                calendar.date(byAdding: interval, value: 1, to: item.id)
            guard let end, end <= now, !cost || item.total.unpriced == 0 else { return nil }
            return cost ? item.total.cost : Double(item.total.tokens.totalTokens)
        }
        guard values.count >= 2 else { return nil }
        return values.reduce(0, +) / Double(values.count)
    }
}
