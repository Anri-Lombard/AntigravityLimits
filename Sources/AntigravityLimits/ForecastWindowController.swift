import AntigravityCore
import AppKit
import SwiftUI

@MainActor @Observable
final class ForecastSelection {
    var provider: UsageProvider = .antigravity
    var session = false
    var cost = true
    var plannedRate: Double?
    var focusedDay: Date?
    var fullWeek = false
    var previewHover: CGFloat?

    func select(_ provider: UsageProvider, cost: Bool? = nil) {
        self.provider = provider
        if let cost { self.cost = cost }
        session = false
        fullWeek = false
        plannedRate = nil
        focusedDay = nil
    }
}

@MainActor
final class ForecastWindowController: NSWindowController, NSWindowDelegate {
    let selection = ForecastSelection()
    var onClose: (() -> Void)?

    init(model: Dashboard, refresh: @escaping () -> Void) {
        let win = UsageWindow(contentRect: NSRect(x: 0, y: 0, width: 812, height: 654),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        win.title = "Usage forecast"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.minSize = NSSize(width: 710, height: 600)
        win.isReleasedWhenClosed = false
        let content = TimelineView(.periodic(from: .now, by: 60)) { [selection] time in
            ForecastScreen(model: model, selection: selection, now: time.date, refresh: refresh)
        }
        let host = NSHostingView(rootView: content.ignoresSafeArea())
        host.sizingOptions = []
        win.contentView = host
        win.setFrameAutosaveName("UsageForecastSingle")
        if !win.setFrameUsingName("UsageForecastSingle") { win.center() }
        super.init(window: win)
        win.delegate = self
        win.selection = selection
        win.refresh = refresh
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func windowWillClose(_ notification: Notification) { onClose?() }
}

private final class UsageWindow: NSWindow {
    weak var selection: ForecastSelection?
    var refresh: (() -> Void)?

    override func cancelOperation(_ sender: Any?) {
        if selection?.plannedRate != nil { selection?.plannedRate = nil }
        else if selection?.focusedDay != nil { selection?.focusedDay = nil }
        else { performClose(sender) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
            switch event.charactersIgnoringModifiers {
            case "1": selection?.select(.antigravity)
            case "2": selection?.select(.codex)
            case "r": refresh?()
            case "w": performClose(nil)
            default: return super.performKeyEquivalent(with: event)
            }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

struct ForecastScreen: View {
    let model: Dashboard
    @Bindable var selection: ForecastSelection
    let now: Date
    let refresh: () -> Void
    @Environment(\.colorScheme) private var scheme

    private var palette: UsagePalette { .init(scheme: scheme, provider: selection.provider) }
    private var google: Bool { selection.provider == .antigravity }
    private var source: Allowance { google ? model.google : model.chat }

    var body: some View {
        VStack(spacing: 0) {
            header
            VStack(spacing: 16) {
                if let primary = google ? source.snapshot?.geminiGroup : source.snapshot?.groups.first,
                   let main = primary.buckets.first(where: { $0.windowKind == .weekly }) ?? primary.buckets.first {
                    let session = primary.buckets.first { $0.windowKind == .fiveHour }
                    let bucket = selection.session ? session ?? main : main
                    if let reset = bucket.resetTime, reset > now, bucket.windowKind.durationSeconds != nil {
                        let sample = source.snapshot?.fetchedAt ?? now
                        let historical = bucket.windowKind == .weekly ? source.history.weekly : source.history.session
                        let estimate = google ? (bucket.windowKind == .weekly ? model.insights?.forecast : model.insights?.sessionForecast) : (bucket.windowKind == .weekly ? model.chatWeekly : model.chatSession)
                        let projection = UsageProjection(bucket: bucket, entries: historical, forecast: estimate, now: sample)
                        ForecastHero(bucket: bucket, projection: projection, selection: selection, palette: palette,
                                     hasSession: session != nil && session != main, stale: source.isStale(at: now),
                                     now: now, sample: sample, reset: reset)
                    } else {
                        unavailable(bucket.expired(at: now) ? "Waiting for the new allowance" : "Reset time unavailable",
                                    detail: bucket.percentText(at: now))
                    }
                } else {
                    unavailable(source.error ?? (source.refreshing ? "Checking limits…" : "Limits unavailable"), detail: nil)
                }
                ActivityPanel(timeline: google ? model.googleActivity : model.chatActivity,
                              palette: palette, selection: selection, now: now)
                    .id(selection.provider)
                    .frame(height: 201)
            }
            .padding(.horizontal, 30).padding(.bottom, 25).padding(.top, 12)
        }
        .background {
            ZStack {
                palette.background
                LinearGradient(colors: [palette.tint.opacity(palette.dark ? 0.07 : 0.038), .clear],
                               startPoint: .topLeading, endPoint: .center)
            }.ignoresSafeArea()
        }
        .tint(palette.tint)
    }

    private var header: some View {
        ZStack {
            ChoiceStrip(values: UsageProvider.allCases, selected: Binding(get: { selection.provider },
                set: { selection.select($0) }), palette: palette, roomy: true) { provider in
                HStack(spacing: 6) {
                    Image(nsImage: provider.icon).resizable().frame(width: 19, height: 19)
                        .foregroundStyle(selection.provider == provider ? provider.tint(scheme) : palette.secondary)
                    Text(provider.rawValue)
                }.help(provider == .codex ? "ChatGPT via Codex (⌘2)" : "Antigravity · Gemini (⌘1)")
            }
            HStack(spacing: 10) {
                Spacer()
                if source.isStale(at: now) {
                    Label("Saved", systemImage: "exclamationmark.triangle").foregroundStyle(palette.warning)
                        .help(source.error ?? "Showing the last reading")
                } else if let updated = source.snapshot?.fetchedAt {
                    Text(updated.formatted(date: .omitted, time: .shortened))
                        .foregroundStyle(palette.secondary).help("Last updated \(updated.formatted())")
                }
                Button(action: refresh) {
                    Image(systemName: "arrow.clockwise").frame(width: 24, height: 24)
                        .symbolEffect(.pulse, isActive: source.refreshing)
                }.buttonStyle(.plain).disabled(source.refreshing).help("Refresh (⌘R)").accessibilityLabel("Refresh")
            }.font(.system(size: 12, weight: .medium)).padding(.trailing, 26)
        }.frame(height: 62)
    }

    private func unavailable(_ text: String, detail: String?) -> some View {
        VStack(spacing: 8) {
            if let detail { Text(detail).font(.largeTitle.bold()) }
            Text(text).foregroundStyle(palette.secondary)
            if !source.refreshing { Button("Refresh", action: refresh) }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct ForecastHero: View {
    let bucket: QuotaBucket
    let projection: UsageProjection
    @Bindable var selection: ForecastSelection
    let palette: UsagePalette
    let hasSession: Bool
    let stale: Bool
    let now: Date
    let sample: Date
    let reset: Date
    private var weekly: Bool { bucket.windowKind == .weekly }
    private var budget: Double { PacePlan.budget(bucket: bucket, now: sample) ?? 0 }
    private var unit: String { weekly ? "day" : "hour" }
    private var plan: PacePlan? {
        selection.plannedRate.flatMap { PacePlan(bucket: bucket, now: sample, rate: $0) }
    }
    private var out: Date? { plan == nil ? projection.runOut : plan?.runOut }
    private var estimate: Double? { plan?.remaining ?? projection.remainingAtReset }
    private var early: Bool { projection.elapsedFraction < 0.1 && weekly }

    var body: some View {
        VStack(spacing: 12) {
            HStack(alignment: .center, spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    if hasSession {
                        Button {
                            selection.session.toggle()
                            selection.plannedRate = nil
                        } label: {
                            HStack(spacing: 5) {
                                Text(weekly ? "Weekly limit" : "5-hour limit")
                                Image(systemName: "arrow.left.arrow.right").font(.system(size: 10, weight: .semibold))
                            }.foregroundStyle(palette.tint)
                        }.buttonStyle(.plain).help(weekly ? "Switch to 5-hour limit" : "Switch to weekly limit")
                    } else { Text(weekly ? "Weekly limit" : bucket.shortLabel) }
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(bucket.percentText(at: now)).font(.system(size: 43, weight: .semibold, design: .rounded))
                            .foregroundStyle(Color.primary).monospacedDigit()
                        Text("left").font(.system(size: 18, weight: .medium))
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                metric(title: "Resets in", value: QuotaFormatter.compactDuration(reset.timeIntervalSince(now)),
                       note: Readout.clock(reset, week: weekly), ink: .primary)
                if stale || bucket.remainingFraction <= 0 {
                    metric(title: "Forecast", value: stale ? "Paused" : "Used up",
                           note: stale ? "Refresh to update" : "Waiting for reset", ink: palette.secondary)
                } else if let out {
                    metric(title: plan == nil ? "May run out" : "Runs out", value: QuotaFormatter.shortDayTime(out, now: now),
                           note: explanation, ink: palette.warning)
                } else if let estimate {
                    metric(title: "Left at reset", value: "≈ \(Int(estimate.rounded()))%", note: explanation, ink: palette.tint)
                } else {
                    metric(title: "Even pace", value: rateText(budget), note: "Early in the cycle", ink: palette.tint)
                }
            }
            .font(.system(size: 13, weight: .medium)).foregroundStyle(palette.secondary)
            .padding(.horizontal, 5)
            AllowancePlot(palette: palette, projection: projection, bucket: bucket, scenario: plan,
                          fullWeek: selection.fullWeek, previewHover: selection.previewHover)
                .opacity(stale ? 0.45 : 1)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.top, 4)
            controls.frame(height: 31)
        }
    }

    private var explanation: String {
        if plan != nil { return "Your scenario" }
        if !projection.isPaceBand, let band = projection.range(at: 1), out == nil {
            return "80% range  \(Int(band.lowerBound.rounded()))–\(Int(band.upperBound.rounded()))%"
        }
        if projection.quality == "Prior cycles" || projection.quality.hasPrefix("History") { return "Based on past use" }
        if early {
            let span = projection.elapsedFraction - (projection.observed.first?.x ?? 0)
            if span > 0 { return "Based on " + QuotaFormatter.compactDuration(span * 604800) }
            return "If this pace continues"
        }
        return "At the current pace"
    }

    private func rateText(_ rate: Double) -> String {
        String(format: "%.1f", rate) + "% / " + unit
    }

    private func metric(title: String, value: String, note: String, ink: Color) -> some View {
        HStack(spacing: 23) {
            Rectangle().fill(palette.rule).frame(width: 1, height: 49)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                Text(value).font(.system(size: 23, weight: .semibold, design: .rounded))
                    .monospacedDigit().foregroundStyle(ink)
                Text(note).font(.system(size: 12))
            }.lineLimit(1).minimumScaleFactor(0.82)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var controls: some View {
        HStack(spacing: 12) {
            if let rate = selection.plannedRate {
                Text("What if").fontWeight(.semibold)
                PaceSlider(rate: rate, maximum: max(weekly ? 30 : 50, min(100, ceil(budget * 2))), palette: palette,
                           unit: unit) { selection.plannedRate = $0 }
                Text(rateText(rate)).monospacedDigit().frame(minWidth: 84, alignment: .trailing)
                    .foregroundStyle(palette.tint).fontWeight(.semibold)
                Button("Reset") { selection.plannedRate = nil }.buttonStyle(.plain).foregroundStyle(palette.tint)
                    .help("Return to the measured forecast")
            } else {
                HStack(spacing: 6) {
                    Capsule().fill(palette.tint).frame(width: 19, height: 3)
                    Text("Actual")
                }
                if !projection.projected.isEmpty {
                    HStack(spacing: 6) {
                        HStack(spacing: 3) {
                            ForEach(0..<3, id: \.self) { _ in Capsule().frame(width: 5, height: 2) }
                        }.foregroundStyle(out == nil ? palette.tint : palette.warning)
                        Text("Forecast")
                    }.help(projection.quality)
                }
                if projection.hasBand {
                    HStack(spacing: 5) {
                        let ink = out == nil ? palette.tint : palette.warning
                        RoundedRectangle(cornerRadius: 2).fill(ink.opacity(0.26)).frame(width: 16, height: 10)
                            .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(ink.opacity(0.48)))
                        Text(projection.isPaceBand ? "80% pace range" : "80% range")
                    }.help(projection.isPaceBand
                           ? "Middle 80% of resampled usage rates, assuming work continues. Hover to see the range."
                           : "Middle 80% of simulated outcomes at each time. Hover for percentages.")
                }
                if weekly && AllowancePlot.focus(projection) != 0...1 {
                    Button { selection.fullWeek.toggle() } label: {
                        Image(systemName: selection.fullWeek ? "plus.magnifyingglass" : "minus.magnifyingglass")
                            .frame(width: 22, height: 24)
                    }.buttonStyle(.plain).help(selection.fullWeek ? "Focus on the forecast" : "Show full week")
                        .accessibilityLabel(selection.fullWeek ? "Focus on forecast" : "Show full week")
                }
                Spacer(minLength: 2)
                if !stale && bucket.remainingFraction > 0 {
                    if budget < 100 && estimate != nil {
                        Text("Even pace  " + rateText(budget)).monospacedDigit()
                            .help("How much of the full allowance you can use per \(unit) until reset")
                    }
                    Button {
                        selection.plannedRate = min(100, (budget * 2).rounded(.down) / 2)
                    } label: {
                        Label("Try a pace", systemImage: "slider.horizontal.3").foregroundStyle(palette.tint)
                            .padding(.vertical, 6).padding(.horizontal, 10)
                            .background(palette.tint.opacity(0.09), in: Capsule())
                    }.buttonStyle(.plain).help("Preview a different usage rate")
                }
            }
        }.font(.system(size: 12, weight: .medium)).foregroundStyle(palette.secondary)
    }
}
private struct PaceSlider: View {
    let rate: Double
    let maximum: Double
    let palette: UsagePalette
    let unit: String
    let change: (Double) -> Void

    private func set(_ value: Double) { change(max(0, min(maximum, (value * 2).rounded() / 2))) }

    var body: some View {
        GeometryReader { proxy in
            let span = max(1, proxy.size.width - 18)
            let offset = span * min(1, rate / maximum)
            ZStack(alignment: .leading) {
                Capsule().fill(palette.rule).frame(height: 5)
                Capsule().fill(palette.tint).frame(width: offset + 9, height: 5)
                Circle().fill(palette.tint).frame(width: 18, height: 18)
                    .overlay(Circle().strokeBorder(.white, lineWidth: 2))
                    .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
                    .offset(x: offset)
            }
            .frame(height: 28).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { gesture in
                set((gesture.location.x - 9) / span * maximum)
            })
        }
        .frame(height: 28)
        .focusable()
        .onMoveCommand { direction in
            if direction == .left || direction == .down { set(rate - 0.5) }
            if direction == .right || direction == .up { set(rate + 0.5) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Percent per \(unit)")
        .accessibilityValue(String(format: "%.1f", rate))
        .accessibilityAdjustableAction { direction in set(rate + (direction == .increment ? 0.5 : -0.5)) }
    }
}
