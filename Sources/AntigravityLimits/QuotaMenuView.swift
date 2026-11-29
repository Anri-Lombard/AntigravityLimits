import AntigravityCore
import AppKit

/// Pure AppKit 300 pt dropdown card rendered inside an NSMenuItem and released when the menu closes.
@MainActor
final class QuotaCardView: NSView {
    private static let cardWidth: CGFloat = 300

    private let snapshot: QuotaSnapshot?
    private let insights: MenuInsights?
    private let errorMessage: String?
    private let isRefreshing: Bool
    private let now: Date

    init(
        snapshot: QuotaSnapshot?,
        insights: MenuInsights?,
        errorMessage: String?,
        isRefreshing: Bool,
        now: Date = Date()
    ) {
        self.snapshot = snapshot
        self.insights = insights
        self.errorMessage = errorMessage
        self.isRefreshing = isRefreshing
        self.now = now
        super.init(frame: NSRect(x: 0, y: 0, width: Self.cardWidth, height: 100))
        self.frame.size.height = computeHeight()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private func computeHeight() -> CGFloat {
        var y: CGFloat = 10
        y += snapshot?.accountEmail != nil ? 36 : 22

        if let errorMessage, !errorMessage.isEmpty {
            let rect = (errorMessage as NSString).boundingRect(
                with: NSSize(width: Self.cardWidth - 44, height: 200),
                options: [.usesLineFragmentOrigin],
                attributes: [.font: NSFont.systemFont(ofSize: 11)]
            )
            y += ceil(rect.height) + 18 + 8
        }

        guard let snapshot else {
            return y + 34
        }

        // Gemini box
        if snapshot.geminiWeekly != nil || snapshot.geminiFiveHour != nil {
            var h: CGFloat = 10 + 20 // top pad + title
            if snapshot.geminiWeekly != nil {
                h += 17 + 10 + 16 // Weekly label + bullet bar + pace/forecast line
                if let ins = insights, !ins.sparkline.isEmpty {
                    h += 4 + 30 + 6 // sparkline
                }
                if snapshot.geminiWeekly?.resetTime != nil {
                    h += 15
                }
                h += 8
            }
            if snapshot.geminiFiveHour != nil {
                h += 16 + 8 // 5h label + 4pt bar
                if insights?.sessionForecast != nil {
                    h += 15
                }
                if snapshot.geminiFiveHour?.resetTime != nil {
                    h += 15
                }
                h += 6
            }
            y += h + 6 + 8
        }

        // Claude & GPT compact single-row box
        if snapshot.claudeWeekly != nil || snapshot.claudeFiveHour != nil {
            y += 48 + 8
        }

        // API-equivalent cost block
        if let ins = insights {
            y += 18 // header
            if ins.isIndexing && ins.cost.cycleUSD == 0 && ins.cost.todayUSD == 0 {
                y += 18
            } else {
                y += 18 + 18 // Today + This cycle
                if ins.cost.hasUnpriced {
                    y += 14
                }
            }
            y += 4
        }

        return y + 6
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let padX: CGFloat = 14
        let contentW = bounds.width - padX * 2
        var y: CGFloat = 10

        // Header
        drawText("Antigravity", at: CGPoint(x: padX, y: y), font: .systemFont(ofSize: 13, weight: .semibold), color: .labelColor)

        let statusText: String = if isRefreshing {
            "Refreshing…"
        } else if let fetched = snapshot?.fetchedAt {
            Self.relativeUpdatedText(from: fetched, now: now)
        } else {
            ""
        }
        if !statusText.isEmpty {
            let font = NSFont.systemFont(ofSize: 10.5)
            let sz = textSize(statusText, font: font)
            drawText(statusText, at: CGPoint(x: padX + contentW - sz.width, y: y + 2), font: font, color: .tertiaryLabelColor)
        }
        y += 18

        if let email = snapshot?.accountEmail {
            drawText(email, at: CGPoint(x: padX, y: y), font: .systemFont(ofSize: 11), color: .secondaryLabelColor)
            y += 18
        } else {
            y += 4
        }

        // Error banner
        if let errorMessage, !errorMessage.isEmpty {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11),
                .foregroundColor: NSColor.systemRed,
            ]
            let textRect = (errorMessage as NSString).boundingRect(
                with: NSSize(width: contentW - 16, height: 200),
                options: [.usesLineFragmentOrigin],
                attributes: attrs
            )
            let boxH = ceil(textRect.height) + 14
            NSColor.systemRed.withAlphaComponent(0.1).setFill()
            NSBezierPath(roundedRect: NSRect(x: padX, y: y, width: contentW, height: boxH), xRadius: 6, yRadius: 6).fill()
            (errorMessage as NSString).draw(
                with: NSRect(x: padX + 8, y: y + 7, width: contentW - 16, height: ceil(textRect.height) + 2),
                options: [.usesLineFragmentOrigin],
                attributes: attrs
            )
            y += boxH + 8
        }

        guard let snapshot else {
            let msg = isRefreshing ? "Loading quotas…" : "No quota data yet"
            drawText(msg, at: CGPoint(x: padX, y: y + 4), font: .systemFont(ofSize: 12), color: .secondaryLabelColor)
            return
        }

        // 1. Gemini box
        if snapshot.geminiWeekly != nil || snapshot.geminiFiveHour != nil {
            y = drawGeminiBox(in: ctx, startY: y, padX: padX, contentW: contentW, snapshot: snapshot) + 8
        }

        // 2. Claude & GPT compact single-row box
        if snapshot.claudeWeekly != nil || snapshot.claudeFiveHour != nil {
            y = drawClaudeCompactBox(startY: y, padX: padX, contentW: contentW, snapshot: snapshot) + 8
        }

        // 3. API-equivalent cost block
        if let ins = insights {
            drawCostBlock(startY: y, padX: padX, contentW: contentW, insights: ins)
        }
    }

    private func drawGeminiBox(
        in ctx: CGContext,
        startY: CGFloat,
        padX: CGFloat,
        contentW: CGFloat,
        snapshot: QuotaSnapshot
    ) -> CGFloat {
        let innerX = padX + 10
        let innerW = contentW - 20

        // Calculate box height first to fill background cleanly
        var boxH: CGFloat = 10 + 20
        if snapshot.geminiWeekly != nil {
            boxH += 17 + 10 + 16
            if let ins = insights, !ins.sparkline.isEmpty { boxH += 4 + 30 + 6 }
            if snapshot.geminiWeekly?.resetTime != nil { boxH += 15 }
            boxH += 8
        }
        if snapshot.geminiFiveHour != nil {
            boxH += 16 + 8
            if insights?.sessionForecast != nil { boxH += 15 }
            if snapshot.geminiFiveHour?.resetTime != nil { boxH += 15 }
            boxH += 6
        }
        boxH += 6

        NSColor.labelColor.withAlphaComponent(0.06).setFill()
        NSBezierPath(roundedRect: NSRect(x: padX, y: startY, width: contentW, height: boxH), xRadius: 8, yRadius: 8).fill()

        var gy = startY + 10
        drawText("Gemini", at: CGPoint(x: innerX, y: gy), font: .systemFont(ofSize: 12, weight: .semibold), color: .labelColor)
        gy += 20

        if let weekly = snapshot.geminiWeekly {
            let remaining = Int(weekly.remainingPercent.rounded())
            drawText("Weekly", at: CGPoint(x: innerX, y: gy), font: .systemFont(ofSize: 11.5, weight: .medium), color: .labelColor)

            let pctStr = "\(remaining)% left"
            let pctFont = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
            let pctSz = textSize(pctStr, font: pctFont)
            drawText(pctStr, at: CGPoint(x: innerX + innerW - pctSz.width, y: gy - 1), font: pctFont, color: .labelColor)
            gy += 17

            // Bullet bar (6pt track + fill + 1x10pt even-pace tick)
            let barY = gy + 2
            let forecast = insights?.forecast
            let barColor: NSColor = if remaining <= 0 {
                .systemRed
            } else if forecast?.p50RunsOut == true {
                .systemOrange
            } else {
                .controlAccentColor
            }

            NSColor.labelColor.withAlphaComponent(0.12).setFill()
            NSBezierPath(roundedRect: NSRect(x: innerX, y: barY, width: innerW, height: 6), xRadius: 3, yRadius: 3).fill()

            let fillW = max(2, innerW * CGFloat(weekly.remainingFraction))
            barColor.withAlphaComponent(0.92).setFill()
            NSBezierPath(roundedRect: NSRect(x: innerX, y: barY, width: fillW, height: 6), xRadius: 3, yRadius: 3).fill()

            // Even-pace tick at (1 - elapsed / 7d)
            if let pace = QuotaPace.compute(for: weekly, now: now) {
                let evenRemainingFrac = max(0, min(1, 1.0 - pace.expectedUsedPercent / 100.0))
                let tickX = floor(innerX + innerW * CGFloat(evenRemainingFrac))
                NSColor.labelColor.withAlphaComponent(0.85).setFill()
                NSBezierPath(rect: NSRect(x: tickX, y: barY - 2, width: 1.25, height: 10)).fill()
            }
            gy += 10

            // Pace + forecast line
            let (paceLine, paceColor) = Self.weeklyPaceAndForecastText(bucket: weekly, forecast: forecast, now: now)
            drawText(paceLine, at: CGPoint(x: innerX, y: gy), font: .systemFont(ofSize: 10.5), color: paceColor)
            gy += 16

            // Sparkline (252×30)
            if let ins = insights, !ins.sparkline.isEmpty, let reset = weekly.resetTime {
                gy += 4
                let sparkRect = CGRect(x: innerX, y: gy, width: innerW, height: 30)
                let cycleStart = reset.addingTimeInterval(-7 * 24 * 3600)
                Charts.drawTrajectory(
                    in: ctx,
                    rect: sparkRect,
                    cycleStart: cycleStart,
                    resetDate: reset,
                    actualPoints: ins.sparkline,
                    priorCycles: [],
                    forecast: forecast,
                    now: now,
                    style: .compact
                )
                gy += 36
            }

            if let resetText = QuotaFormatter.resetLine(for: weekly.resetTime, isWeekly: true, now: now) {
                drawText(resetText, at: CGPoint(x: innerX, y: gy), font: .systemFont(ofSize: 10.5), color: .secondaryLabelColor)
                gy += 15
            }
            gy += 8
        }

        if let fiveH = snapshot.geminiFiveHour {
            let remaining = Int(fiveH.remainingPercent.rounded())
            drawText("5-hour", at: CGPoint(x: innerX, y: gy), font: .systemFont(ofSize: 11.5, weight: .medium), color: .labelColor)
            let pctStr = "\(remaining)% left"
            let pctFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
            let pctSz = textSize(pctStr, font: pctFont)
            drawText(pctStr, at: CGPoint(x: innerX + innerW - pctSz.width, y: gy), font: pctFont, color: .labelColor)
            gy += 16

            let sForecast = insights?.sessionForecast
            let barColor: NSColor = if remaining <= 0 {
                .systemRed
            } else if sForecast?.p50RunsOut == true || remaining < 20 {
                .systemOrange
            } else {
                .controlAccentColor
            }
            NSColor.labelColor.withAlphaComponent(0.12).setFill()
            NSBezierPath(roundedRect: NSRect(x: innerX, y: gy + 1, width: innerW, height: 4), xRadius: 2, yRadius: 2).fill()
            barColor.withAlphaComponent(0.85).setFill()
            NSBezierPath(roundedRect: NSRect(x: innerX, y: gy + 1, width: max(2, innerW * CGFloat(fiveH.remainingFraction)), height: 4), xRadius: 2, yRadius: 2).fill()
            gy += 8

            if let sf = sForecast {
                let (txt, col) = Self.forecastSuffix(sf, now: now)
                if !txt.isEmpty {
                    drawText(txt, at: CGPoint(x: innerX, y: gy), font: .systemFont(ofSize: 10.5), color: col)
                    gy += 15
                }
            }
            if let resetText = QuotaFormatter.resetLine(for: fiveH.resetTime, isWeekly: false, now: now) {
                drawText(resetText, at: CGPoint(x: innerX, y: gy), font: .systemFont(ofSize: 10.5), color: .secondaryLabelColor)
                gy += 15
            }
        }

        return startY + boxH
    }

    private func drawClaudeCompactBox(
        startY: CGFloat,
        padX: CGFloat,
        contentW: CGFloat,
        snapshot: QuotaSnapshot
    ) -> CGFloat {
        let boxH: CGFloat = 48
        let innerX = padX + 10
        let innerW = contentW - 20

        NSColor.labelColor.withAlphaComponent(0.035).setFill()
        NSBezierPath(roundedRect: NSRect(x: padX, y: startY, width: contentW, height: boxH), xRadius: 8, yRadius: 8).fill()

        drawText("Claude & GPT", at: CGPoint(x: innerX, y: startY + 8), font: .systemFont(ofSize: 11.5, weight: .semibold), color: .secondaryLabelColor)

        let rowY = startY + 27
        let halfW = (innerW - 14) / 2
        if let cw = snapshot.claudeWeekly {
            drawCompactMiniBar(label: "Weekly", fraction: cw.remainingFraction, x: innerX, y: rowY, width: halfW)
        }
        if let c5 = snapshot.claudeFiveHour {
            drawCompactMiniBar(label: "5-hour", fraction: c5.remainingFraction, x: innerX + halfW + 14, y: rowY, width: halfW)
        }
        return startY + boxH
    }

    private func drawCompactMiniBar(label: String, fraction: Double, x: CGFloat, y: CGFloat, width: CGFloat) {
        let lblFont = NSFont.systemFont(ofSize: 10.5)
        let pctFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        let pctStr = "\(Int((fraction * 100).rounded()))%"
        let lblW = textSize(label, font: lblFont).width
        let pctW = textSize(pctStr, font: pctFont).width

        drawText(label, at: CGPoint(x: x, y: y), font: lblFont, color: .secondaryLabelColor)
        drawText(pctStr, at: CGPoint(x: x + width - pctW, y: y), font: pctFont, color: .secondaryLabelColor)

        let barX = x + lblW + 5
        let barW = max(18, width - lblW - pctW - 10)
        let barY = y + 4.5
        NSColor.labelColor.withAlphaComponent(0.12).setFill()
        NSBezierPath(roundedRect: NSRect(x: barX, y: barY, width: barW, height: 4), xRadius: 2, yRadius: 2).fill()

        let fillColor: NSColor = fraction <= 0 ? .systemRed : (fraction < 0.2 ? .systemOrange : .secondaryLabelColor)
        fillColor.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: NSRect(x: barX, y: barY, width: max(2, barW * CGFloat(fraction)), height: 4), xRadius: 2, yRadius: 2).fill()
    }

    private func drawCostBlock(
        startY: CGFloat,
        padX: CGFloat,
        contentW: CGFloat,
        insights: MenuInsights
    ) {
        var y = startY
        let fx = insights.usdToZAR
        let prefix = insights.cost.hasUnpriced ? "≥" : ""

        drawText("API-equivalent cost", at: CGPoint(x: padX, y: y), font: .systemFont(ofSize: 11, weight: .semibold), color: .secondaryLabelColor)
        y += 18

        if insights.isIndexing && insights.cost.cycleUSD == 0 && insights.cost.todayUSD == 0 {
            drawText("Indexing usage…", at: CGPoint(x: padX, y: y), font: .systemFont(ofSize: 11), color: .tertiaryLabelColor)
            return
        }

        let zarRightX = padX + 146
        let usdRightX = padX + 198
        let signalX = padX + 206

        let labelFont = NSFont.systemFont(ofSize: 11.5)
        let zarFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        let usdFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        let sigFont = NSFont.systemFont(ofSize: 10.5)

        // Row 1: Today
        drawText("Today", at: CGPoint(x: padX, y: y), font: labelFont, color: .labelColor)
        let todayZARStr = prefix + QuotaFormatter.formatZAR(insights.cost.todayUSD * fx)
        let todayUSDStr = QuotaFormatter.formatUSD(insights.cost.todayUSD)
        drawRightAligned(todayZARStr, rightX: zarRightX, y: y, font: zarFont, color: .labelColor)
        drawRightAligned(todayUSDStr, rightX: usdRightX, y: y + 1, font: usdFont, color: .tertiaryLabelColor)

        let (sigText, sigColor) = Self.vsUsualSignal(insights.todayVsUsual)
        if !sigText.isEmpty {
            drawText(sigText, at: CGPoint(x: signalX, y: y + 1), font: sigFont, color: sigColor)
        }
        y += 18

        // Row 2: This cycle
        drawText("This cycle", at: CGPoint(x: padX, y: y), font: labelFont, color: .labelColor)
        let cycleZARStr = prefix + QuotaFormatter.formatZAR(insights.cost.cycleUSD * fx)
        let cycleUSDStr = QuotaFormatter.formatUSD(insights.cost.cycleUSD)
        drawRightAligned(cycleZARStr, rightX: zarRightX, y: y, font: zarFont, color: .labelColor)
        drawRightAligned(cycleUSDStr, rightX: usdRightX, y: y + 1, font: usdFont, color: .tertiaryLabelColor)
        drawText("day \(insights.cycleDay) of 7", at: CGPoint(x: signalX, y: y + 1), font: sigFont, color: .tertiaryLabelColor)
        y += 18

        if insights.cost.hasUnpriced {
            let names = insights.cost.unpricedTokens.keys.sorted().prefix(2).map(QuotaFormatter.shortModelName).joined(separator: ", ")
            let note = "excl. unpriced: \(names) (\(QuotaFormatter.formatTokens(insights.cost.totalUnpricedTokens)))"
            drawText(note, at: CGPoint(x: padX, y: y), font: .systemFont(ofSize: 9.5), color: .tertiaryLabelColor)
        }
    }

    // MARK: - Copy Helpers

    static func weeklyPaceAndForecastText(bucket: QuotaBucket, forecast: Forecast?, now: Date) -> (String, NSColor) {
        let pacePart: String
        if let pace = QuotaPace.compute(for: bucket, now: now) {
            let d = pace.roundedDelta
            if abs(d) <= 1 {
                pacePart = "On pace"
            } else if d > 0 {
                pacePart = "\(d)% ahead of pace"
            } else {
                pacePart = "\(abs(d))% behind pace"
            }
        } else {
            pacePart = "New cycle"
        }

        guard let forecast else {
            return ("\(pacePart) · too early to forecast", .secondaryLabelColor)
        }
        let (suffix, color) = forecastSuffix(forecast, now: now)
        return ("\(pacePart) · \(suffix)", color)
    }

    static func forecastSuffix(_ forecast: Forecast, now: Date) -> (String, NSColor) {
        if let runOut = forecast.runOut.central {
            return ("runs out ~\(QuotaFormatter.shortDayTime(runOut, now: now))", .systemOrange)
        }
        if forecast.p90RunsOut {
            return ("could run out if heavy", .secondaryLabelColor)
        }
        let remP50 = Int(forecast.remainingAtReset.p50.rounded())
        return ("~\(remP50)% left at reset", .secondaryLabelColor)
    }

    static func vsUsualSignal(_ vs: TodayVsUsual?) -> (String, NSColor) {
        guard let vs else { return ("", .tertiaryLabelColor) }
        if vs.nDays < 5 {
            return ("\(vs.nDays)/5 days", .tertiaryLabelColor)
        }
        guard let ratio = vs.ratio else { return ("", .tertiaryLabelColor) }
        if ratio >= 1.25 {
            return (String(format: "▲ %.1f×", ratio), .systemOrange)
        }
        if ratio <= 0.80 {
            return (String(format: "▼ %.1f×", ratio), .secondaryLabelColor)
        }
        return ("≈ usual", .tertiaryLabelColor)
    }

    private static func relativeUpdatedText(from date: Date, now: Date) -> String {
        let secs = max(0, Int(now.timeIntervalSince(date)))
        if secs < 15 { return "Updated just now" }
        if secs < 60 { return "Updated \(secs)s ago" }
        let mins = secs / 60
        if mins < 60 { return "Updated \(mins)m ago" }
        return "Updated \(mins / 60)h ago"
    }

    private func textSize(_ string: String, font: NSFont) -> CGSize {
        (string as NSString).size(withAttributes: [.font: font])
    }

    private func drawText(_ string: String, at point: CGPoint, font: NSFont, color: NSColor) {
        (string as NSString).draw(at: point, withAttributes: [.font: font, .foregroundColor: color])
    }

    private func drawRightAligned(_ string: String, rightX: CGFloat, y: CGFloat, font: NSFont, color: NSColor) {
        let sz = textSize(string, font: font)
        drawText(string, at: CGPoint(x: rightX - sz.width, y: y), font: font, color: color)
    }
}
