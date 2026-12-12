import AntigravityCore
import SwiftUI

/// All points use the same clock. The solid trace begins at the first actual reading.
struct AllowancePlot: View {
    let palette: UsagePalette
    let projection: UsageProjection
    let bucket: QuotaBucket
    let scenario: PacePlan?
    @State private var hover: CGFloat?

    private var duration: Double { bucket.windowKind.durationSeconds ?? 1 }
    private var start: Date { (bucket.resetTime ?? .now).addingTimeInterval(-duration) }
    private var weekly: Bool { bucket.windowKind == .weekly }
    private var path: [CGPoint] { scenario?.path ?? projection.projected }
    private var runOut: Date? { scenario == nil ? projection.runOut : scenario?.runOut }
    private var lineColor: Color { runOut == nil ? palette.tint : palette.warning }

    let fullWeek: Bool
    var previewHover: CGFloat? = nil
    var inspect: ((Double?) -> Void)? = nil

    static func focus(_ forecast: UsageProjection) -> ClosedRange<Double> {
        if forecast.elapsedFraction > 0.76 {
            let hours = (1 - forecast.elapsedFraction) * 168
            return max(0, 1 - max(12, ceil(hours / 2) * 6) / 168)...1
        }
        if forecast.runOut != nil, let end = forecast.projected.last?.x, end * 168 < 48 {
            let tail = min(end * 2, forecast.high.last?.x ?? end)
            let span = max(6, ceil(tail * 168 / 6) * 6)
            return 0...min(1, span / 168)
        }
        return 0...1
    }

    private var scale: ClosedRange<Double> {
        if !weekly || fullWeek || scenario != nil { return 0...1 }
        return Self.focus(projection)
    }

    private var domain: Double { scale.upperBound - scale.lowerBound }
    private func fraction(_ x: Double) -> Double { scale.lowerBound + x * domain }
    private var cursor: CGFloat? { hover ?? previewHover }

    var body: some View {
        GeometryReader { geometry in
            let width = max(1, geometry.size.width - 49)
            let height = max(1, geometry.size.height - 35)
            ZStack(alignment: .topLeading) {
                Canvas { ctx, size in
                    draw(in: &ctx, width: width, height: height)
                }
                if let hover = cursor, let value = reading(at: fraction(hover)) {
                    let index = fraction(hover)
                    let range = scenario == nil ? projection.range(at: index) : nil
                    VStack(alignment: .leading, spacing: 4) {
                        Text(Readout.clock(start.addingTimeInterval(index * duration), week: weekly))
                            .font(.system(size: 11, weight: .medium)).foregroundStyle(palette.secondary)
                        Text((index > projection.elapsedFraction ? "≈ " : "") + "\(Int(value.rounded()))% left")
                            .font(.system(size: 16, weight: .semibold, design: .rounded)).monospacedDigit()
                        if let range {
                            Text("80% range  \(Int(range.lowerBound.rounded()))–\(Int(range.upperBound.rounded()))%")
                                .font(.system(size: 11, weight: .medium)).foregroundStyle(lineColor)
                        }
                    }
                    .padding(11)
                    .background(palette.background, in: RoundedRectangle(cornerRadius: 11))
                    .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(palette.rule))
                    .shadow(color: .black.opacity(0.13), radius: 9, y: 4)
                    .fixedSize()
                    .offset(x: hover * width + (hover > 0.54 ? -163 : 16), y: value < 50 ? 4 : max(4, height - 78))
                    .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case .active(let point) = phase, point.x <= width + 4 {
                    hover = min(1, max(0, (point.x - 4) / width))
                } else { hover = nil }
                inspect?(hover.map { fraction($0) })
            }
        }.accessibilityElement(children: .ignore)
            .accessibilityLabel("Remaining allowance over time. Solid line shows readings. Dashes show the estimate.")
    }

    private func reading(at fraction: Double) -> Double? {
        UsageProjection.value(fraction > projection.elapsedFraction ? path : projection.observed, at: fraction)
    }

    private func draw(in ctx: inout GraphicsContext, width: CGFloat, height: CGFloat) {
        let top: CGFloat = 10
        let lower = scale.lowerBound
        let span = domain
        let peak = max(UsageProjection.value(projection.observed, at: lower) ?? 0, projection.observed.filter { $0.x >= lower }.map(\.y).max() ?? 0)
        let ceiling = lower > 0 ? min(100.0, max(20.0, ceil(peak / 20) * 20)) : 100.0
        let bottom = top + height
        func x(_ fraction: Double) -> CGFloat { 4 + width * min(1, max(0, (fraction - lower) / span)) }
        func y(_ value: Double) -> CGFloat { top + height * (1 - min(100, max(0, value)) / ceiling) }
        func pt(_ p: CGPoint) -> CGPoint { CGPoint(x: x(p.x), y: y(p.y)) }
        func line(_ a: CGPoint, _ b: CGPoint, _ color: Color, dash: [CGFloat] = []) {
            var p = Path()
            p.move(to: a)
            p.addLine(to: b)
            ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: 1, dash: dash))
        }
        func label(_ text: String, _ position: CGPoint, anchor: UnitPoint) {
            ctx.draw(Text(text).font(.system(size: 11, weight: .medium)).foregroundColor(palette.secondary),
                     at: position, anchor: anchor)
        }
        for index in 0...4 {
            let amount = Int(ceiling) * index / 4
            let h = y(Double(amount))
            line(CGPoint(x: 4, y: h), CGPoint(x: width + 4, y: h), palette.rule,
                 dash: amount == 0 ? [] : [3, 4])
            label("\(amount)%", CGPoint(x: width + 45, y: h), anchor: .trailing)
        }
        let steps = width < 490 ? (width < 375 ? 3 : 4) : (domain < 1 ? (span * duration >= 86400 ? 4 : 6) : (weekly ? 7 : 5))
        for i in 0...steps {
            let f = fraction(Double(i) / Double(steps))
            let date = start.addingTimeInterval(f * duration)
            let text = weekly && span == 1 ? date.formatted(.dateTime.weekday(.abbreviated).day()) :
                (span * duration >= 86400 ? date.formatted(.dateTime.weekday(.abbreviated).hour().minute()) :
                date.formatted(date: .omitted, time: .shortened))
            let anchor: UnitPoint = i == 0 ? .leading : (i == steps ? .trailing : .center)
            label(text, CGPoint(x: x(f), y: bottom + 18), anchor: anchor)
        }
        var measured = projection.observed.filter { $0.x >= lower }
        if let edge = UsageProjection.value(projection.observed, at: lower), measured.first?.x != CGFloat(lower) {
            measured.insert(CGPoint(x: lower, y: edge), at: 0)
        }
        if let first = measured.first, let last = measured.last {
            var trace = Path()
            trace.move(to: pt(first))
            for point in measured.dropFirst() { trace.addLine(to: pt(point)) }
            var fill = trace
            fill.addLine(to: CGPoint(x: x(last.x), y: bottom))
            fill.addLine(to: CGPoint(x: x(first.x), y: bottom))
            fill.closeSubpath()
            ctx.fill(fill, with: .linearGradient(Gradient(colors: [palette.tint.opacity(0.24), palette.tint.opacity(0.018)]),
                                                   startPoint: .zero, endPoint: CGPoint(x: 0, y: bottom)))
            ctx.stroke(trace, with: .color(palette.tint), style: .init(lineWidth: 2.8, lineCap: .round, lineJoin: .round))
        }
        if scenario == nil, projection.hasBand {
            // Draw both quantiles to the same horizon even if only one has hit zero.
            let right = min(scale.upperBound, max(projection.high.last?.x ?? 1, projection.low.last?.x ?? 1))
            func boundary(_ points: [CGPoint]) -> [CGPoint] {
                var result = points.filter { $0.x < right }.map(pt)
                result.append(CGPoint(x: x(right), y: y(UsageProjection.value(points, at: right) ?? 0)))
                return result
            }
            let upper = boundary(projection.high), lowerEdge = boundary(projection.low)
            var band = Path()
            band.addLines(upper + lowerEdge.reversed())
            band.closeSubpath()
            ctx.fill(band, with: .linearGradient(Gradient(colors: [lineColor.opacity(0.12), lineColor.opacity(0.29)]),
                                                startPoint: CGPoint(x: x(projection.elapsedFraction), y: top),
                                                endPoint: CGPoint(x: x(right), y: bottom)))
            for edge in [upper, lowerEdge] {
                var border = Path()
                border.addLines(edge)
                ctx.stroke(border, with: .color(lineColor.opacity(0.48)), lineWidth: 1)
            }
        }
        if let first = path.first {
            var trace = Path()
            trace.move(to: pt(first))
            for point in path.dropFirst() {
                trace.addLine(to: pt(point))
                if point.y <= 0 { break }
            }
            if let last = path.last, scenario != nil || !projection.hasBand {
                var shade = trace
                shade.addLine(to: CGPoint(x: x(last.x), y: bottom))
                shade.addLine(to: CGPoint(x: x(first.x), y: bottom))
                shade.closeSubpath()
                ctx.fill(shade, with: .linearGradient(Gradient(colors: [lineColor.opacity(0.16), lineColor.opacity(0.012)]),
                                                      startPoint: .zero, endPoint: CGPoint(x: 0, y: bottom)))
            }
            ctx.stroke(trace, with: .color(lineColor), style: .init(lineWidth: 2.4, lineCap: .round, lineJoin: .round, dash: [5, 5]))
        }
        func dot(_ point: CGPoint, color: Color, radius: CGFloat) {
            let box = CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
            ctx.fill(Path(ellipseIn: box.insetBy(dx: -4, dy: -4)), with: .color(color.opacity(0.14)))
            ctx.fill(Path(ellipseIn: box), with: .color(color))
            ctx.stroke(Path(ellipseIn: box), with: .color(palette.background), lineWidth: 2)
        }
        if let end = runOut, end > start {
            dot(CGPoint(x: x(end.timeIntervalSince(start) / duration), y: bottom), color: palette.warning, radius: 5)
        }
        if let now = measured.last {
            let mark = pt(now)
            if mark.x > 30 && mark.x < width - 35 && !path.isEmpty {
                line(CGPoint(x: mark.x, y: top + 17), CGPoint(x: mark.x, y: bottom), palette.secondary.opacity(0.38), dash: [2, 3])
                if mark.y > top + 24 { label("Now", CGPoint(x: mark.x, y: top + 5), anchor: .center) }
            }
            dot(mark, color: palette.tint, radius: 5.5)
        }
        if let hover = cursor, let value = reading(at: fraction(hover)) {
            let index = fraction(hover)
            let column = x(index)
            line(CGPoint(x: column, y: top), CGPoint(x: column, y: bottom), palette.secondary.opacity(0.5))
            if scenario == nil, let bounds = projection.range(at: index) {
                let high = y(bounds.upperBound), low = y(bounds.lowerBound)
                line(CGPoint(x: column, y: high), CGPoint(x: column, y: low), lineColor)
                for h in [high, low] { line(CGPoint(x: column - 5, y: h), CGPoint(x: column + 5, y: h), lineColor) }
            }
            dot(CGPoint(x: column, y: y(value)), color: index > projection.elapsedFraction ? lineColor : palette.tint, radius: 4)
        }
    }
}
