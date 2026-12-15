import AntigravityCore
import SwiftUI
import Charts

enum CreditText {
    static func number(_ value: Double) -> String {
        if value > 0 && value < 0.01 { return "<0.01" }
        return value.formatted(.number.precision(.fractionLength(0...(abs(value) < 100 ? 2 : 0))))
    }

    static func compact(_ value: Double) -> String {
        value.formatted(.number.notation(.compactName).precision(.significantDigits(1...3)))
    }

    static func balance(_ credits: CodexCredits) -> String {
        switch credits {
        case let .balance(value): number(value) + " left"
        case .unlimited: "Unlimited"
        case .available: "Available"
        case .unavailable: "Unavailable"
        }
    }

    static func change(_ amount: Double) -> String {
        number(abs(amount)) + (amount < 0 ? " net added" : " net used")
    }

    static func detail(_ trend: CreditTrend?) -> String {
        guard let start = trend?.readings.first?.date, trend?.netUsed != nil else {
            return "ChatGPT credit balance. API cost estimates are separate."
        }
        return "Balance change since \(start.formatted()). Shared across products. Top-ups reduce net use. Local readings match the account, plan and weekly reset."
    }
}

struct CreditStrip: View {
    let credits: CodexCredits
    let trend: CreditTrend?
    let stale: Bool
    let color: Color

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "circle.hexagongrid.fill")
            Text("Credits")
            Text(CreditText.balance(credits)).fontWeight(.semibold)
            Spacer(minLength: 2)
            if let used = trend?.netUsed {
                Text(CreditText.change(used)).foregroundStyle(Color.secondary)
            }
        }
        .font(.system(size: 12, weight: .medium)).monospacedDigit()
        .lineLimit(1).minimumScaleFactor(0.82).foregroundStyle(color)
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(color.opacity(0.09), in: RoundedRectangle(cornerRadius: 9))
        .opacity(stale ? 0.65 : 1)
        .accessibilityElement(children: .combine)
        .help(CreditText.detail(trend))
    }
}

struct CreditHero: View {
    let trend: CreditTrend
    let balance: Double
    let reset: Date
    let exhausted: Bool
    let stale: Bool
    let now: Date
    let palette: UsagePalette
    let selection: ForecastSelection
    @State private var cursor: Date?

    private var baseline: Double { max(0, trend.readings.first?.balance ?? balance, balance) }
    private var current: Date { trend.readings.last?.date ?? now }
    private var projected: Bool { !stale && (trend.end ?? .distantPast) > now }
    private var runOut: Bool { projected && trend.runOut != nil }
    private var accent: Color { runOut ? palette.warning : palette.tint }
    private var estimate: String {
        if stale { return "Paused" }
        if balance <= 0 { return "Depleted" }
        if projected, let date = trend.runOut { return QuotaFormatter.shortDayTime(date, now: now) }
        if projected, let left = trend.atReset { return "≈ " + CreditText.number(left) }
        return exhausted ? "Measuring" : "On plan"
    }

    private var note: String {
        if stale { return "Refresh to update" }
        if projected, let rate = trend.hourlyRate {
            return CreditText.number(rate) + " / h · last " + QuotaFormatter.compactDuration(trend.rateSpan)
        }
        if balance <= 0 { return "No credits left" }
        return exhausted ? "Waiting for steady use" : "Allowance available"
    }

    var body: some View {
        VStack(spacing: 12) {
            GeometryReader { proxy in
                HStack(spacing: 24) {
                    if selection.depth {
                        OrbGauge(palette: palette, amount: baseline > 0 ? max(0, balance) / baseline * 100 : 0,
                                 caption: "credits left", motion: selection.motion && !stale,
                                 customText: CreditText.number(balance))
                            .frame(width: proxy.size.width * 0.37)
                            .help("Fill shows the balance relative to the first reading this week.")
                    }
                    VStack(spacing: 18) {
                        HStack(spacing: 14) {
                            if !selection.depth {
                                metric("Credits left", CreditText.number(balance), "ChatGPT", .primary)
                                Divider().frame(height: 48)
                            }
                            metric((trend.netUsed ?? 0) < 0 ? "Net credits added" : "Net credits used",
                                   trend.netUsed.map { CreditText.number(abs($0)) } ?? "—",
                                   trend.netUsed == nil ? "First reading" : "Since " + Readout.clock(trend.readings[0].date, week: true), .primary)
                                .help(CreditText.detail(trend))
                            Divider().frame(height: 48)
                            metric(runOut ? "May run out" : projected ? "Credits at reset" : "Credit forecast", estimate, note, accent)
                                .help("Based on recent balance changes if this pace continues. The projection ends at the included allowance reset.")
                        }
                        plot
                    }.padding(.vertical, 6)
                }
            }
            HStack(spacing: 10) {
                Capsule().fill(palette.tint).frame(width: 17, height: 3)
                Text("Balance")
                if projected {
                    Path { path in
                        path.move(to: CGPoint(x: 0, y: 1))
                        path.addLine(to: CGPoint(x: 19, y: 1))
                    }.stroke(accent, style: StrokeStyle(lineWidth: 2, dash: [5, 2])).frame(width: 19, height: 2)
                    Text("Forecast")
                }
                Spacer()
                Text("Plan resets " + QuotaFormatter.shortDayTime(reset, now: now))
                Button {
                    selection.showCredits = false
                } label: {
                    Label("Plan limits", systemImage: "arrow.left.arrow.right").foregroundStyle(palette.tint)
                        .padding(.vertical, 6).padding(.horizontal, 10)
                        .background(palette.tint.opacity(0.09), in: Capsule())
                }.buttonStyle(.plain)
            }.font(.system(size: 12, weight: .medium)).foregroundStyle(palette.secondary).frame(height: 31)
        }
    }

    private func metric(_ title: String, _ value: String, _ note: String, _ ink: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 13, weight: .medium))
            Text(value).font(.system(size: 26, weight: .semibold, design: .rounded)).foregroundStyle(ink)
            Text(note).font(.system(size: 12))
        }.foregroundStyle(palette.secondary).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var plot: some View {
        let points = trend.readings
        let start = points.first(where: { $0.balance != points[0].balance })?.date.addingTimeInterval(-1800) ?? points[0].date
        let visible = points.filter { $0.date >= start }
        let end = projected ? (trend.end ?? current) : current
        let axisStart = min(current.addingTimeInterval(-600), visible.first?.date ?? current)
        return Chart {
            ForEach(visible, id: \.date) { point in
                LineMark(x: .value("Time", point.date), y: .value("Balance", point.balance), series: .value("Series", "Measured"))
                    .foregroundStyle(palette.tint).lineStyle(StrokeStyle(lineWidth: 2.5))
            }
            if projected, let remaining = trend.atReset {
                ForEach([current, end], id: \.self) { time in
                    LineMark(x: .value("Time", time), y: .value("Estimate", time == current ? balance : remaining),
                             series: .value("Series", "Forecast"))
                        .foregroundStyle(accent).lineStyle(StrokeStyle(lineWidth: 2.5, dash: [6, 4]))
                }
            }
            PointMark(x: .value("Time", current), y: .value("Credits", balance))
                .foregroundStyle(palette.tint).symbolSize(80)
            if let cursor, cursor >= axisStart, cursor <= end {
                let nearest = visible.min { abs($0.date.timeIntervalSince(cursor)) < abs($1.date.timeIntervalSince(cursor)) }
                let future = cursor > current
                let amount = future ? max(0, balance - (trend.hourlyRate ?? 0) * cursor.timeIntervalSince(current) / 3600) : (nearest?.balance ?? balance)
                let date = future ? cursor : (nearest?.date ?? current)
                RuleMark(x: .value("Time", date)).foregroundStyle(palette.secondary)
                    .annotation(position: .overlay, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                        VStack {
                            Text(Readout.clock(date, week: true)).font(.caption)
                            Text((future ? "≈ " : "") + CreditText.number(amount)).bold().monospacedDigit()
                        }.padding(8).background(palette.inset, in: RoundedRectangle(cornerRadius: 8))
                    }
            }
        }
        .chartXScale(domain: axisStart...end)
        .chartYAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { value in
                AxisGridLine(stroke: StrokeStyle(dash: [3, 4])).foregroundStyle(palette.rule)
                if let number = value.as(Double.self) { AxisValueLabel { Text(CreditText.compact(number)) } }
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { value in
                if let date = value.as(Date.self) {
                    AxisValueLabel { Text(QuotaFormatter.shortDayTime(date, now: now)) }
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle().fill(.clear).contentShape(Rectangle()).onContinuousHover { phase in
                    if case let .active(location) = phase, let frame = proxy.plotFrame {
                        cursor = proxy.value(atX: location.x - geo[frame].minX)
                    } else { cursor = nil }
                }
            }
        }
        .opacity(stale ? 0.55 : 1)
    }
}
