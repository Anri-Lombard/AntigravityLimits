import AntigravityCore
import SwiftUI

enum ProviderMode: String, CaseIterable {
    case both = "Both", chat = "ChatGPT", google = "Antigravity"

    var includesGoogle: Bool { self != .chat }
    var includesChat: Bool { self != .google }
    var providers: [UsageProvider] {
        UsageProvider.allCases.filter { $0 == .codex ? includesChat : includesGoogle }
    }
    func resolve(_ preferred: UsageProvider) -> UsageProvider {
        providers.contains(preferred) ? preferred : (includesChat ? .codex : .antigravity)
    }
    static let key = "limitsProviders"
    static var saved: Self { UserDefaults.standard.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .both }
}

@MainActor @Observable
final class Dashboard {
    var appearance = AppAppearance.saved
    var mode = ProviderMode.saved
    var creditTrend: CreditTrend?
    @ObservationIgnored var localCredits = [CreditReading]()
    @ObservationIgnored var liveCredits = [CreditReading]()
    var google = Allowance()
    var chat = Allowance()
    var insights: MenuInsights?
    var googleActivity: ActivityTimeline?
    var chatActivity: ActivityTimeline?
    var chatWeekly: Forecast?
    var chatSession: Forecast?
    @ObservationIgnored var chatUsage = UsageCacheSnapshot()

    func projectChat() {
        guard let snapshot = chat.snapshot else { return }
        creditTrend = CreditTrend(snapshot: snapshot, local: localCredits, live: liveCredits)
        guard let group = snapshot.groups.first else { return }
        func estimate(_ kind: QuotaBucket.WindowKind) -> Forecast? {
            guard let bucket = group.buckets.first(where: { $0.windowKind == kind }) else { return nil }
            return AnalyticsEngine.codexForecast(bucket: bucket, history: chat.history, usage: chatUsage, now: snapshot.fetchedAt)
        }
        chatWeekly = estimate(.weekly)
        chatSession = estimate(.fiveHour)
    }

    var loginEnabled = false
    var signingIn = false
    var notice: String?
    var dailyTokens: [String: Int]?
    var tokenCheck: Date?
    var loadingTokens = false
}

enum MenuAction: Equatable {
    case refresh, overview, costs, codex, signIn, launchAtLogin, moveRight, quit, settings, providers(ProviderMode)
}

struct QuotaCardView: View {
    let model: Dashboard
    let perform: (MenuAction) -> Void
    let now: Date
    let heightLimit: CGFloat
    @State private var showTokens = false
    @State private var showModels = false
    @Environment(\.colorScheme) private var scheme

    private var refreshing: Bool { model.google.refreshing || model.chat.refreshing }
    private var indigo: Color { scheme == .dark ? Color(red: 0.62, green: 0.61, blue: 1) : Color(red: 0.34, green: 0.30, blue: 0.84) }
    private var teal: Color { scheme == .dark ? Color(red: 0.22, green: 0.84, blue: 0.70) : Color(red: 0.00, green: 0.50, blue: 0.41) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("Limits").font(.system(size: 18, weight: .semibold))
                Spacer()
                AppearanceControl(model: model)
                if let date = [model.google.snapshot, model.chat.snapshot].compactMap({ $0?.fetchedAt }).min() {
                    Text(age(date)).foregroundStyle(.secondary).font(.callout).lineLimit(1).minimumScaleFactor(0.8)
                }
                Button { perform(.refresh) } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 22, height: 22)
                        .symbolEffect(.pulse, isActive: refreshing)
                }
                .disabled(refreshing).keyboardShortcut("r").help("Refresh limits (⌘R)")
                .accessibilityLabel("Refresh")
                Button { perform(.settings) } label: {
                    Image(systemName: "ellipsis.circle").font(.system(size: 16)).frame(width: 22, height: 22)
                }.accessibilityLabel("Settings").help("Settings and accounts")
            }
            .padding(.horizontal, 19).padding(.vertical, 13)

            ViewThatFits(in: .vertical) {
                cards.fixedSize(horizontal: false, vertical: true)
                ScrollView { cards }.frame(height: heightLimit - 56)
            }
            .frame(maxHeight: heightLimit - 56)
            .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(.plain)
        .frame(width: 380)
        .background(UsagePalette(scheme: scheme, provider: .antigravity, depth: true).background)
    }

    private var cards: some View {
        VStack(spacing: 10) {
            ChoiceStrip(values: ProviderMode.allCases, selected: Binding(get: { model.mode },
                set: { perform(.providers($0)) }), palette: UsagePalette(scheme: scheme, provider: .codex, depth: true), roomy: true) { mode in
                HStack(spacing: 5) {
                    if mode != .both {
                        let provider: UsageProvider = mode.includesChat ? .codex : .antigravity
                        Image(nsImage: provider.icon).resizable().frame(width: 17, height: 17)
                            .foregroundStyle(provider.tint(scheme))
                    }
                    Text(mode.rawValue)
                }
            }.accessibilityElement(children: .contain).accessibilityLabel("Track providers")
            if let notice = model.notice { Text(notice).font(.callout).foregroundStyle(.secondary) }
            if model.mode.includesGoogle { provider(model.google, google: true, color: indigo) }
            if model.mode.includesChat { provider(model.chat, google: false, color: teal) }
        }
        .padding([.horizontal, .bottom], 12)
    }

    private func provider(_ source: Allowance, google: Bool, color: Color) -> some View {
        let snapshot = source.snapshot
        let group = google ? snapshot?.geminiGroup ?? snapshot?.groups.first : snapshot?.groups.first
        let other = snapshot?.groups.filter { $0 != group } ?? []
        let isGemini = google && snapshot?.geminiGroup != nil
        let stale = source.isStale(at: now)
        let accent = stale ? Color.secondary : color
        return VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 7) {
                Image(nsImage: google ? MenuBarIcon.makeTemplateImage(size: 20) : MenuBarIcon.chatGPT)
                    .resizable().foregroundStyle(color).frame(width: 21, height: 21)
                Text(google ? "Antigravity" : "ChatGPT").font(.system(size: 15, weight: .semibold))
                if let group {
                    Text(isGemini ? "Gemini" : group.displayName)
                        .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                        .help(group.modelsSubtitle ?? group.displayName)
                }
                Spacer(minLength: 2)
                if stale, let date = snapshot?.fetchedAt {
                    Label("Saved", systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.callout)
                        .help("Last successful update \(date.formatted())")
                } else if let date = snapshot?.fetchedAt {
                    Image(systemName: "checkmark.circle").foregroundStyle(.secondary).help("Updated \(date.formatted())")
                        .accessibilityLabel("Updated \(age(date))")
                }
            }
            if let error = source.error {
                HStack {
                    Text(error).font(.callout).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if google {
                        Button(model.signingIn ? "Waiting…" : "Sign in") { perform(.signIn) }
                            .buttonStyle(.bordered).disabled(model.signingIn)
                    }
                }.foregroundStyle(.secondary)
            }
            if !google, let credits = snapshot?.credits {
                CreditStrip(credits: credits, trend: model.creditTrend, stale: stale, color: accent)
            }
            if let group {
                let buckets = group.buckets.sorted { rank($0) < rank($1) }
                HStack(spacing: 12) {
                    ForEach(Array(buckets.prefix(2))) { bucket in
                        GaugeReading(bucket: bucket, color: accent, now: now, violet: google)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if buckets.count == 1, let reset = buckets.first?.resetTime, reset > now {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Resets").font(.callout).foregroundStyle(.secondary)
                            Text(reset.formatted(.dateTime.day().month(.abbreviated).hour().minute())).font(.system(size: 14, weight: .medium))
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .opacity(stale ? 0.65 : 1)
                ForEach(Array(buckets.dropFirst(2))) { bucket in
                    CompactReading(bucket: bucket, color: accent, now: now)
                }
                if !stale, (google || snapshot?.credits == nil || snapshot?.exhaustedUntil == nil), let week = buckets.first(where: { $0.windowKind == .weekly }), !week.expired(at: now) {
                    let points = source.weeklyTrend(for: week, at: now)
                    let forecast = isGemini ? model.insights?.forecast : (google ? nil : model.chatWeekly)
                    let projection = UsageProjection(bucket: week, entries: source.history.weekly, forecast: forecast, now: snapshot?.fetchedAt ?? now)
                    HStack(spacing: 12) {
                        if !points.isEmpty { WeeklyPlot(points: points, color: accent).frame(width: 106, height: 28) }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(pace(week)).font(.system(size: 12, weight: .medium))
                            if let forecast, forecast.reset == week.resetTime, week.remainingFraction > 0 {
                                let (caption, tint) = Self.forecastSuffix(forecast, now: now)
                                Text(caption).font(.callout).foregroundStyle(Color(nsColor: tint))
                            } else if let out = projection.runOut, week.remainingFraction > 0 {
                                Text("At this pace, out by \(QuotaFormatter.shortDayTime(out, now: now))").font(.callout).foregroundStyle(.orange)
                            } else if let remaining = projection.remainingAtReset, remaining > 0 {
                                Text("About \(Int(remaining.rounded()))% left at reset").font(.callout).foregroundStyle(.secondary)
                            } else if let pace = QuotaPace.compute(for: week, now: now) {
                                Text("\(Int(week.usedPercent.rounded()))% used in \(Int(pace.expectedUsedPercent.rounded()))% of the week").font(.callout).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .help("Weekly allowance left. The dashed line shows an even pace until reset.")
                }
                if !stale, let forecast = (isGemini ? model.insights?.sessionForecast : (google ? nil : model.chatSession)),
                   let session = buckets.first(where: { $0.windowKind == .fiveHour }), session.remainingFraction > 0,
                   forecast.reset == session.resetTime, forecast.p50RunsOut, !session.expired(at: now) {
                    Label("5-hour limit could run out by \(QuotaFormatter.shortDayTime(forecast.runOut.central ?? forecast.reset, now: now))",
                          systemImage: "clock.badge.exclamationmark").font(.callout).foregroundStyle(.orange)
                }
                if google {
                    if !other.isEmpty || group.modelsSubtitle != nil {
                        disclosure("Models", expanded: $showModels) {
                            if let names = group.modelsSubtitle {
                                Text(names).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                            groups(other, color: accent)
                        }
                    }
                } else {
                    groups(other, color: accent)
                    if let tokens = model.dailyTokens, !tokens.isEmpty {
                        disclosure("Daily tokens", expanded: $showTokens) {
                            DailyTokensView(tokens: tokens, color: accent)
                        }
                    }
                }
            } else if source.error == nil && snapshot == nil {
                HStack { ProgressView().controlSize(.small); Text("Checking limits…").foregroundStyle(.secondary) }
            }
            if google {
                Divider()
                HStack(spacing: 10) {
                    Button { perform(.overview) } label: {
                        Label("Forecast", systemImage: "chart.xyaxis.line").foregroundStyle(color)
                    }.keyboardShortcut("u").help("Open Antigravity forecast (⌘U)")
                    Spacer()
                    Button { perform(.costs) } label: {
                        HStack(spacing: 5) {
                            if let info = model.insights {
                                let prefix = info.cost.hasUnpriced ? "≥" : ""
                                Text("API estimate today").foregroundStyle(.secondary)
                                Text(prefix + QuotaFormatter.formatZAR(info.cost.todayUSD * info.usdToZAR)).monospacedDigit()
                            } else { Text("Daily costs") }
                            Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                        }
                    }.keyboardShortcut("d").help(costTip).accessibilityLabel("Daily costs. " + costTip)
                }.font(.system(size: 12, weight: .medium))
            } else {
                Divider()
                Button { perform(.codex) } label: {
                    HStack(spacing: 5) {
                        Label("Forecast", systemImage: "chart.xyaxis.line").foregroundStyle(color)
                        Spacer()
                        if let today = model.chatActivity?.today {
                            Text("API estimate today").foregroundStyle(.secondary)
                            Text(Readout.value(today, cost: true)).monospacedDigit()
                        }
                        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }.keyboardShortcut("2").help("Open ChatGPT forecast (⌘2). Standard API value of local Codex activity. Your subscription bill is separate.")
                    .font(.system(size: 12, weight: .medium))
            }
        }
        .padding(15)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(Color.white.opacity(scheme == .dark ? 0.055 : 0.78)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.primary.opacity(0.08)))
    }

    private var costTip: String {
        guard let info = model.insights else { return "Daily costs (⌘D)" }
        let cycle = QuotaFormatter.formatZAR(info.cost.cycleUSD * info.usdToZAR)
        return "Estimated API value, not your bill.\nToday \(QuotaFormatter.formatUSD(info.cost.todayUSD)) · This cycle \(cycle) (\(QuotaFormatter.formatUSD(info.cost.cycleUSD)))" +
            (info.cost.hasUnpriced ? "\nExcludes models without prices." : "")
    }

    private func rank(_ bucket: QuotaBucket) -> Int {
        switch bucket.windowKind { case .fiveHour: 0; case .weekly: 1; case .other: 2 }
    }

    private func disclosure<Content: View>(_ title: String, expanded: Binding<Bool>,
                                           @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Button { expanded.wrappedValue.toggle() } label: {
                HStack {
                    Text(title).font(.callout.weight(.medium))
                    Spacer()
                    Image(systemName: expanded.wrappedValue ? "chevron.up" : "chevron.down").font(.caption.bold())
                }.contentShape(Rectangle())
            }.foregroundStyle(.secondary).accessibilityValue(expanded.wrappedValue ? "Expanded" : "Collapsed")
            if expanded.wrappedValue { content() }
        }
    }

    private func groups(_ groups: [QuotaGroup], color: Color) -> some View {
        ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
            VStack(alignment: .leading, spacing: 5) {
                Text(group.displayName).font(.callout.weight(.medium))
                if let names = group.modelsSubtitle {
                    Text(names).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(group.buckets) { bucket in CompactReading(bucket: bucket, color: color, now: now) }
            }
        }
    }

    private func age(_ fetched: Date) -> String {
        let elapsed = now.timeIntervalSince(fetched)
        if elapsed < 60 { return "Just now" }
        if elapsed < 3600 { return "\(Int(elapsed / 60))m ago" }
        return QuotaFormatter.compactDuration(elapsed) + " ago"
    }

    private func pace(_ bucket: QuotaBucket) -> String {
        guard bucket.remainingFraction > 0 else { return "Weekly limit reached" }
        guard let delta = QuotaPace.compute(for: bucket, now: now)?.roundedDelta else { return "\(Int(bucket.usedPercent.rounded()))% used this week" }
        if abs(delta) <= 1 { return "On pace this week" }
        return delta > 0 ? "Above weekly pace" : "Below weekly pace"
    }

    static func forecastSuffix(_ forecast: Forecast, now: Date) -> (String, NSColor) {
        if let runOut = forecast.runOut.central {
            return ("May run out by \(QuotaFormatter.shortDayTime(runOut, now: now))", .systemOrange)
        }
        if forecast.p90RunsOut { return ("May run out with heavy use", .secondaryLabelColor) }
        return ("About \(Int(forecast.remainingAtReset.p50.rounded()))% left at reset", .secondaryLabelColor)
    }

}
