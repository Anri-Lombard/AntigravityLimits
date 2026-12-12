import AntigravityCore
import SwiftUI

struct GaugeReading: View {
    let bucket: QuotaBucket
    let color: Color
    let now: Date
    private var ink: Color {
        if bucket.expired(at: now) { return .secondary }
        if bucket.remainingFraction == 0 { return .red }
        if bucket.remainingFraction < 0.15 { return .orange }
        return color
    }

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().stroke(.primary.opacity(0.09), lineWidth: 5)
                if bucket.remainingFraction > 0 && !bucket.expired(at: now) {
                    Circle().trim(from: 0, to: bucket.remainingFraction)
                        .stroke(ink.gradient, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                Text(bucket.percentText(at: now)).font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(bucket.remainingFraction == 0 ? Color.red : .primary).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75).padding(4)
            }.frame(width: 52, height: 52).padding(3)
            VStack(alignment: .leading, spacing: 4) {
                Text(bucket.shortLabel).font(.system(size: 13, weight: .medium)).lineLimit(2)
                if let reset = bucket.resetTime {
                    Label(bucket.expired(at: now) ? "Due" : QuotaFormatter.compactDuration(reset.timeIntervalSince(now)),
                          systemImage: "arrow.clockwise")
                        .labelStyle(ResetStyle()).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(bucket.shortLabel), \(bucket.percentText(at: now)) left. \(resetTip)")
        .help(resetTip)
    }

    private var resetTip: String {
        guard let reset = bucket.resetTime else { return "Reset time unavailable" }
        return bucket.expired(at: now) ? "Waiting for the new limit" : "Resets \(reset.formatted())"
    }

    private struct ResetStyle: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 3) { configuration.icon.font(.system(size: 10, weight: .medium)); configuration.title }
        }
    }
}

struct CompactReading: View {
    let bucket: QuotaBucket
    let color: Color
    let now: Date
    var body: some View {
        HStack {
            Text(bucket.shortLabel).lineLimit(1).frame(minWidth: 48, alignment: .leading)
            ProgressView(value: bucket.expired(at: now) ? 0 : bucket.remainingFraction).tint(color)
            Text(bucket.percentText(at: now)).monospacedDigit().frame(width: 39, alignment: .trailing)
            if let reset = bucket.resetTime {
                Text(bucket.expired(at: now) ? "Due" : QuotaFormatter.compactDuration(reset.timeIntervalSince(now)))
                    .foregroundStyle(.secondary).frame(width: 60, alignment: .trailing)
            }
        }.font(.callout).accessibilityElement(children: .combine)
        .help(bucket.resetTime.map { "Resets \($0.formatted())" } ?? bucket.displayName)
    }
}

/// X is elapsed fraction of this week, Y is the remaining share. Never fill unobserved days.
struct WeeklyPlot: View {
    let points: [CGPoint]
    let color: Color

    var body: some View {
        Canvas { context, size in
            let box = CGRect(origin: .zero, size: size).insetBy(dx: 3, dy: 3)
            func point(_ p: CGPoint) -> CGPoint {
                CGPoint(x: box.minX + p.x * box.width, y: box.maxY - p.y * box.height)
            }
            var line = Path()
            line.move(to: point(CGPoint(x: 0, y: 1)))
            line.addLine(to: point(CGPoint(x: 1, y: 0)))
            context.stroke(line, with: .color(.secondary.opacity(0.65)), style: .init(lineWidth: 1, dash: [3, 3]))
            guard let first = points.first, let last = points.last else { return }
            var trace = Path()
            trace.move(to: point(first))
            for entry in points.dropFirst() { trace.addLine(to: point(entry)) }
            var area = trace
            area.addLine(to: CGPoint(x: point(last).x, y: box.maxY))
            area.addLine(to: CGPoint(x: point(first).x, y: box.maxY))
            area.closeSubpath()
            context.fill(area, with: .linearGradient(.init(colors: [color.opacity(0.28), color.opacity(0.03)]),
                                                   startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            context.stroke(trace, with: .color(color), style: .init(lineWidth: 2, lineJoin: .round))
            context.fill(Path(ellipseIn: CGRect(x: point(last).x - 3, y: point(last).y - 3, width: 6, height: 6)),
                         with: .color(color))
        }.accessibilityHidden(true)
    }
}

struct DailyTokensView: View {
    let tokens: [String: Int]
    let color: Color
    @State private var hovered: String?

    var body: some View {
        if !tokens.isEmpty {
            let days = Array(tokens.keys.sorted().suffix(14))
            let maximum = max(1, days.compactMap { tokens[$0] }.max() ?? 1)
            let selected = hovered ?? days.last ?? ""
            VStack(spacing: 6) {
                HStack(alignment: .bottom, spacing: 4) {
                    ForEach(days, id: \.self) { date in
                        let count = tokens[date] ?? 0
                        VStack(spacing: 0) {
                            Spacer(minLength: 0)
                            RoundedRectangle(cornerRadius: 3).fill(color.opacity(date == selected ? 1 : 0.48))
                                .frame(height: max(1, 58 * Double(count) / Double(maximum)))
                        }.frame(height: 58).contentShape(Rectangle())
                            .onHover { over in hovered = over ? date : nil }
                            .accessibilityElement().accessibilityLabel("\(date), \(count) tokens")
                    }
                }
                HStack {
                    Text(selected)
                    Spacer()
                    Text("\((tokens[selected] ?? 0).formatted()) tokens").monospacedDigit()
                }.font(.callout)
            }
        }
    }
}
