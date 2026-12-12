import AntigravityCore
import SwiftUI

struct ActivityPanel: View {
    let timeline: ActivityTimeline?
    let palette: UsagePalette
    @Bindable var selection: ForecastSelection
    let now: Date
    @State private var period: Period?
    @State private var hover: Date?
    @State private var types = false
    @State private var expanded = false

    enum Period: String { case recent = "2h", today = "Today", week = "7d", month = "30d", quarter = "90d" }

    var body: some View {
        Group {
            if let timeline, !timeline.days.isEmpty {
                charts(timeline)
            } else {
                HStack {
                    if timeline == nil { ProgressView().controlSize(.small) }
                    Text(timeline == nil ? "Reading local usage…" : "No recent activity on this Mac")
                }.foregroundStyle(palette.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.inset, in: RoundedRectangle(cornerRadius: 19, style: .continuous))
        .overlay {
            if palette.depth {
                RoundedRectangle(cornerRadius: 19, style: .continuous)
                    .strokeBorder(LinearGradient(colors: [palette.tint.opacity(0.23), Color.primary.opacity(0.05), Color.primary.opacity(0.11)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing))
                    .allowsHitTesting(false)
            }
        }
        .shadow(color: .black.opacity(palette.depth ? (palette.dark ? 0.17 : 0.055) : 0), radius: 9, y: 6)
    }

    private func available(_ data: ActivityTimeline) -> [Period] {
        var periods: [Period] = data.recent.isEmpty ? [] : [.recent]
        periods.append(.today)
        if data.days.count > 1 { periods.append(.week) }
        if data.days.count > 7 { periods.append(.month) }
        if data.days.count > 30 { periods.append(.quarter) }
        return periods
    }

    private func slices(_ data: ActivityTimeline, period: Period) -> [ActivitySlice] {
        if let focused = selection.focusedDay, let hours = data.hours[focused] { return hours }
        switch period {
        case .recent: return data.recent
        case .today: return data.days.last.flatMap { data.hours[$0.id] } ?? []
        case .week: return Array(data.days.suffix(7))
        case .month: return Array(data.days.suffix(30))
        case .quarter: return data.days
        }
    }

    private func charts(_ data: ActivityTimeline) -> some View {
        let options = available(data)
        let defaultPeriod: Period = data.days.count > 1 ? .week : options.first ?? .today
        let range = period.flatMap { options.contains($0) ? $0 : nil } ?? defaultPeriod
        let items = slices(data, period: range)
        let hourly = selection.focusedDay != nil || range == .today || range == .recent
        let focus = items.first { $0.id == hover }
        let aggregate = focus ?? ActivitySlice.combined(items)
        let cost = selection.cost && data.pricing != nil
        let total = aggregate.total
        let recent = selection.focusedDay == nil && range == .recent
        let average = ActivitySlice.average(items, cost: cost, now: now, interval: recent ? .minute : hourly ? .hour : .day)
        let unit = recent ? "5m" : hourly ? "h" : "day"
        return HStack(spacing: 21) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    if data.pricing != nil {
                        ChoiceStrip(values: [true, false], selected: $selection.cost, palette: palette) { showCost in
                            Text(showCost ? "Cost" : "Tokens")
                        }.help("Estimated API value in rand or local token count. Subscription billing is separate.")
                    } else { Text("Local tokens") }
                    Spacer(minLength: 2)
                    if let day = selection.focusedDay {
                        Button {
                            selection.focusedDay = nil
                            hover = nil
                        } label: {
                            Label(day.formatted(.dateTime.day().month(.abbreviated)), systemImage: "chevron.left")
                        }.buttonStyle(.plain).foregroundStyle(palette.tint)
                    }
                    if selection.focusedDay == nil && options.count > 1 {
                        ChoiceStrip(values: options, selected: Binding(get: { range }, set: { period = $0; hover = nil }),
                                    palette: palette) { p in Text(p.rawValue) }
                    }
                }.font(.system(size: 14, weight: .semibold)).frame(height: 30)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(Readout.value(total, cost: cost)).foregroundStyle(Color.primary).font(.system(size: 21, weight: .semibold, design: .rounded))
                        .monospacedDigit().lineLimit(1)
                    if let focus {
                        Text(hourly ? focus.id.formatted(date: .omitted, time: .shortened) :
                            focus.id.formatted(.dateTime.day().month(.abbreviated)))
                    } else if cost {
                        Text("API estimate")
                    } else {
                        Text("\(total.tokens.calls.formatted()) calls")
                    }
                    Spacer(minLength: 0)
                    if let average {
                        let text = cost ? Readout.money(average) : Readout.tokens(Int64(average.rounded()))
                        HStack(spacing: 5) {
                            HStack(spacing: 2) {
                                ForEach(0..<3, id: \.self) { _ in Capsule().frame(width: 4, height: 1.5) }
                            }
                            Text("Avg \(text) / \(unit)").monospacedDigit()
                        }.foregroundStyle(palette.secondary).help("Average of completed intervals, including quiet ones. Unpriced periods are excluded in cost mode.")
                    }
                }.font(.system(size: 12)).foregroundStyle(palette.secondary)
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .help(detail(total, cost: cost))
                ActivityBars(items: items, cost: cost, hourly: hourly, average: average, palette: palette, hover: $hover) { date in
                    if !hourly { selection.focusedDay = date; hover = nil }
                }
            }.frame(maxWidth: .infinity)
            Rectangle().fill(palette.rule).frame(width: 1)
            breakdown(aggregate, cost: cost)
                .frame(width: 272)
        }
        .padding(.vertical, 18).padding(.horizontal, 20)
    }

    private struct Share: Identifiable {
        let id: String
        let name: String
        let amount: Double
        let tip: String
        var unpriced = false
    }

    private func shares(_ group: ActivitySlice, cost: Bool) -> [Share] {
        if types {
            let value = group.total
            return [("Input", cost ? value.inputCost : Double(value.tokens.inputTokens)),
                    ("Cached", cost ? value.cacheCost : Double(value.tokens.cacheReadTokens + value.tokens.cacheWriteTokens)),
                    ("Output", cost ? value.outputCost : Double(value.tokens.outputTokens))].map { title, amount in
                Share(id: title, name: title, amount: amount, tip: detail(value, cost: cost))
            }
        }
        return group.models.map { name, value in
            Share(id: name, name: Readout.name(name), amount: cost ? value.cost : Double(value.tokens.totalTokens),
                  tip: name + "\n" + detail(value, cost: cost), unpriced: cost && value.unpriced > 0)
        }.sorted { $0.amount == $1.amount ? $0.name < $1.name : $0.amount > $1.amount }
    }

    private func breakdown(_ group: ActivitySlice, cost: Bool) -> some View {
        let rows = shares(group, cost: cost)
        let sum = rows.reduce(0) { $0 + $1.amount }
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Breakdown").font(.system(size: 14, weight: .semibold))
                Spacer()
                ChoiceStrip(values: [false, true], selected: $types, palette: palette) { byType in
                    Text(byType ? "Type" : "Model")
                }
            }
            if rows.isEmpty || sum <= 0 {
                Text(cost && group.total.unpriced > 0 ? "No prices for these models" : "No activity")
                    .foregroundStyle(palette.secondary).frame(maxHeight: .infinity)
            } else {
                if rows.count > 4 {
                    shareRows(Array(rows.prefix(3)), sum: sum, cost: cost)
                    Button { expanded.toggle() } label: {
                        HStack {
                            Text("\(rows.count - 3) more models")
                            Image(systemName: "chevron.down").font(.caption)
                        }.foregroundStyle(palette.tint).font(.system(size: 12, weight: .medium))
                    }.buttonStyle(.plain)
                    .popover(isPresented: $expanded) {
                        ScrollView { shareRows(rows, sum: sum, cost: cost).padding(16) }
                            .frame(width: 324, height: min(350, CGFloat(rows.count) * 30 + 31))
                    }
                } else {
                    shareRows(rows, sum: sum, cost: cost)
                }
                Spacer(minLength: 0)
            }
        }.frame(maxHeight: .infinity, alignment: .top)
    }

    private func shareRows(_ rows: [Share], sum: Double, cost: Bool) -> some View {
        VStack(spacing: 9) {
            ForEach(rows) { row in
                let percent = row.amount / sum
                HStack(spacing: 8) {
                    Text(row.name).lineLimit(1).truncationMode(.middle)
                        .frame(width: 102, alignment: .leading)
                    GeometryReader { proxy in
                        Capsule().fill(palette.rule).overlay(alignment: .leading) {
                            Capsule().fill(palette.tint.gradient).frame(width: proxy.size.width * percent)
                        }
                    }.frame(height: 6)
                    Text(row.unpriced ? "—" : (cost ? Readout.money(row.amount) : Readout.tokens(Int64(row.amount)))).lineLimit(1).minimumScaleFactor(0.75)
                        .monospacedDigit().frame(width: 52, alignment: .trailing)
                    Text(row.unpriced ? "—" : percent > 0 && percent < 0.01 ? "<1%" : "\(Int((100 * percent).rounded()))%")
                        .monospacedDigit().foregroundStyle(palette.secondary).frame(width: 35, alignment: .trailing)
                }.font(.system(size: 12, weight: .medium)).frame(height: 21)
                    .help(row.tip).accessibilityElement(children: .combine)
            }
        }
    }

    private func detail(_ value: ActivityTotals, cost: Bool) -> String {
        let token = value.tokens
        var info = "\(token.calls.formatted()) calls · \(token.totalTokens.formatted()) tokens\n"
        info += "Input \(Readout.tokens(token.inputTokens)) · Cached \(Readout.tokens(token.cacheReadTokens + token.cacheWriteTokens)) · Output \(Readout.tokens(token.outputTokens))"
        if cost {
            if let pricing = timeline?.pricing, pricing.usdZar > 0, value.cost > 0 {
                info += String(format: "\nAPI estimate $%.2f · R%.2f per USD", value.cost / pricing.usdZar, pricing.usdZar)
            }
            info += "\nEstimated cache savings \(QuotaFormatter.formatZAR(value.savings))"
            if value.unpriced > 0 { info += "\nExcludes \(Readout.tokens(value.unpriced)) tokens without prices." }
        }
        return info
    }
}

private struct ActivityBars: View {
    let items: [ActivitySlice]
    let cost: Bool
    let hourly: Bool
    let average: Double?
    let palette: UsagePalette
    @Binding var hover: Date?
    let select: (Date) -> Void

    var body: some View {
        let amounts = items.map { cost ? $0.total.cost : Double($0.total.tokens.totalTokens) }
        let maximum = max(0.001, amounts.max() ?? 0) * 1.05
        GeometryReader { proxy in
            let step = proxy.size.width / CGFloat(max(1, items.count))
            let width = min(32, step * 0.71)
            let height = max(1, proxy.size.height - 21)
            ZStack(alignment: .topLeading) {
                ForEach(items.indices, id: \.self) { i in
                    let date = items[i].id
                    let selected = hover == date
                    let h = height * (amounts[i] / maximum)
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        if palette.depth && h > 0 {
                            GlassColumn(tint: palette.tint, highlighted: selected)
                                .frame(width: width, height: max(h, 2))
                                .opacity(hover == nil || selected ? 1 : 0.46)
                        } else {
                            RoundedRectangle(cornerRadius: min(4, width / 3))
                                .fill(h == 0 ? palette.rule : palette.tint.opacity(selected ? 1 : (hover == nil ? 0.82 : 0.34)))
                                .frame(width: width, height: max(h, 2))
                        }
                    }
                    .frame(width: step, height: height)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        if inside { hover = date } else if hover == date { hover = nil }
                    }
                    .onTapGesture { select(date) }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(date.formatted()), \(Readout.value(items[i].total, cost: cost))")
                    .accessibilityAction { select(date) }
                    .offset(x: CGFloat(i) * step)
                }
                if let average, average > 0 {
                    let guide = Path { path in
                        let y = height * (1 - average / maximum)
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: proxy.size.width, y: y))
                    }
                    ZStack {
                        guide.stroke(palette.inset, lineWidth: 2.5)
                        guide.stroke(palette.secondary, style: .init(lineWidth: 1.35, dash: [4, 3]))
                    }.allowsHitTesting(false)
                }
                if let first = items.first, let last = items.last {
                    HStack {
                        Text(label(first.id))
                        Spacer()
                        if items.count > 5 { Text(label(items[items.count / 2].id)); Spacer() }
                        Text(label(last.id))
                    }.font(.system(size: 11)).foregroundStyle(palette.secondary).offset(y: height + 7)
                }
            }
        }
    }

    private func label(_ date: Date) -> String {
        hourly ? date.formatted(date: .omitted, time: .shortened) : date.formatted(.dateTime.day().month(.abbreviated))
    }
}

private struct GlassColumn: View {
    let tint: Color
    let highlighted: Bool
    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            let cap = min(w * 0.24, 6, h * 0.44)
            let top = CGRect(x: 0, y: 0, width: w, height: cap)
            var body = Path(ellipseIn: top.offsetBy(dx: 0, dy: h - cap))
            body.addRect(CGRect(x: 0, y: cap * 0.5, width: w, height: h - cap))
            context.fill(body, with: .linearGradient(Gradient(colors: [tint.opacity(0.91), tint.opacity(0.24)]),
                                                     startPoint: .zero, endPoint: CGPoint(x: 0, y: h)))
            context.fill(body, with: .linearGradient(Gradient(stops: [
                .init(color: tint.opacity(0.38), location: 0),
                .init(color: Color.white.opacity(0.29), location: 0.13),
                .init(color: Color.white.opacity(0.08), location: 0.26),
                .init(color: .clear, location: 0.44),
                .init(color: Color.black.opacity(0.23), location: 0.87),
                .init(color: tint.opacity(0.42), location: 1)
            ]), startPoint: .zero, endPoint: CGPoint(x: w, y: 0)))
            context.fill(Path(ellipseIn: top), with: .color(tint))
            context.fill(Path(ellipseIn: top), with: .color(.white.opacity(highlighted ? 0.76 : 0.23)))
        }
        .shadow(color: tint.opacity(highlighted ? 0.36 : 0.08), radius: 5)
    }
}
