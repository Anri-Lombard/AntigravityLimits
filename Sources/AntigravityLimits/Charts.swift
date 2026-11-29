import AntigravityCore
import AppKit

/// Pure CoreGraphics chart renderers — zero SwiftUI/Charts overhead, dynamic Light/Dark colors,
/// interactive hover crosshairs, floating HUD tooltips, and 2-pass anti-overlap label placement.
@MainActor
enum Charts {
    private static let weeklySeconds: Double = 7 * 24 * 3600

    enum TrajectoryStyle {
        case compact
        case overview
        case expanded
    }

    enum TodayStyle {
        case overview
        case expanded
    }

    enum DailyStackMode: Int, Sendable {
        case byModel = 0
        case byCostType = 1
    }

    // MARK: - Chart 1 (and Menu Sparkline): Weekly Trajectory & Run-out Forecast

    @discardableResult
    static func drawTrajectory(
        in ctx: CGContext,
        rect: CGRect,
        cycleStart: Date,
        resetDate: Date,
        actualPoints: [CGPoint],
        priorCycles: [PriorCycleSeries],
        forecast: Forecast?,
        now: Date,
        style: TrajectoryStyle,
        hoverPoint: CGPoint? = nil
    ) -> CGRect {
        let isCompact = (style == .compact)
        let isExpanded = (style == .expanded)

        let plotRect: CGRect = switch style {
        case .compact:
            rect
        case .overview:
            CGRect(x: rect.minX + 34, y: rect.minY + 14, width: rect.width - 34 - 108, height: rect.height - 14 - 22)
        case .expanded:
            CGRect(x: rect.minX + 46, y: rect.minY + 20, width: rect.width - 46 - 126, height: rect.height - 20 - 30)
        }

        guard plotRect.width > 10, plotRect.height > 10 else { return plotRect }

        let totalSpan = max(1, resetDate.timeIntervalSince(cycleStart))
        func mapX(_ elapsed: Double) -> CGFloat {
            plotRect.minX + CGFloat(max(0, min(1, elapsed / totalSpan))) * plotRect.width
        }
        func mapY(_ remainingPct: Double) -> CGFloat {
            plotRect.minY + CGFloat(1.0 - max(0, min(100, remainingPct)) / 100.0) * plotRect.height
        }

        // 1. Night bands (23:00–06:00 local)
        drawNightBands(
            in: ctx,
            plotRect: plotRect,
            start: cycleStart,
            end: resetDate,
            alpha: isCompact ? 0.045 : 0.035,
            mapX: mapX
        )

        // Axes & gridlines
        if !isCompact {
            drawFullTrajectoryAxes(
                in: ctx,
                rect: rect,
                plotRect: plotRect,
                cycleStart: cycleStart,
                resetDate: resetDate,
                isExpanded: isExpanded,
                mapX: mapX,
                mapY: mapY
            )
        }

        // 2. Prior-cycle ghosts
        if !isCompact {
            for (idx, prior) in priorCycles.enumerated() {
                guard prior.points.count >= 2 else { continue }
                let isMostRecent = (idx == priorCycles.count - 1)
                ctx.saveGState()
                ctx.setStrokeColor(NSColor.secondaryLabelColor.withAlphaComponent(isMostRecent ? 0.48 : 0.28).cgColor)
                ctx.setLineWidth(isExpanded ? 1.15 : 1.0)
                ctx.setLineJoin(.round)
                strokeStepLine(in: ctx, points: prior.points, mapX: mapX, mapY: mapY)
                ctx.restoreGState()

                if let last = prior.points.last {
                    let endPt = CGPoint(x: mapX(Double(last.x)), y: mapY(Double(last.y)))
                    ctx.saveGState()
                    ctx.setStrokeColor(NSColor.secondaryLabelColor.withAlphaComponent(0.6).cgColor)
                    ctx.setFillColor(NSColor.windowBackgroundColor.cgColor)
                    ctx.setLineWidth(1.0)
                    let dotRect = CGRect(x: endPt.x - 2.5, y: endPt.y - 2.5, width: 5, height: 5)
                    ctx.fillEllipse(in: dotRect)
                    ctx.strokeEllipse(in: dotRect)
                    ctx.restoreGState()

                    if let rem = prior.endedEarlyAtRemaining, isMostRecent || isExpanded {
                        let tag = isMostRecent
                            ? "last cycle · reset \(Int(rem.rounded()))%"
                            : "reset \(Int(rem.rounded()))%"
                        let f = NSFont.systemFont(ofSize: 9.5)
                        let sz = ChartTheme.textSize(tag, font: f)
                        // Place most-recent prior reset tag below-left of its dot so it never crosses the active forecast curve.
                        let tx: CGFloat
                        let ty: CGFloat
                        if isMostRecent {
                            tx = max(plotRect.minX + 4, endPt.x - sz.width - 7)
                            ty = min(plotRect.maxY - sz.height - 2, endPt.y - 4)
                        } else {
                            tx = min(plotRect.maxX - sz.width - 4, endPt.x + 6)
                            ty = max(plotRect.minY + 2, endPt.y - sz.height + 2)
                        }
                        ChartTheme.drawText(tag, at: CGPoint(x: tx, y: ty), font: f, color: .tertiaryLabelColor)
                    }
                }
            }
        }

        // 3. Even-pace diagonal (100 -> 0)
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.tertiaryLabelColor.cgColor)
        ctx.setLineWidth(isCompact ? 0.75 : 1.0)
        ctx.setLineDash(phase: 0, lengths: isCompact ? [2, 2] : [4, 3])
        ctx.move(to: CGPoint(x: mapX(0), y: mapY(100)))
        ctx.addLine(to: CGPoint(x: mapX(totalSpan), y: mapY(0)))
        ctx.strokePath()
        ctx.restoreGState()

        if !isCompact {
            let lbl = "even pace"
            let lx = mapX(totalSpan * 0.72)
            let ly = min(plotRect.maxY - 14, mapY(22) + 4)
            ChartTheme.drawText(lbl, at: CGPoint(x: lx, y: ly), font: .systemFont(ofSize: 9.5), color: .tertiaryLabelColor)
        }

        // 4. Forecast p10–p90 band + p50 dashed curve
        let riskColor: NSColor = (forecast?.p50RunsOut == true) ? .systemOrange : .controlAccentColor
        if let forecast, forecast.curves.p50.count >= 2 {
            if forecast.curves.p10.count >= 2 && forecast.curves.p90.count >= 2 {
                ctx.saveGState()
                ctx.setFillColor(riskColor.withAlphaComponent(isExpanded ? 0.16 : 0.15).cgColor)
                let upper = forecast.curves.p10 // fewer used -> higher remaining
                let lower = forecast.curves.p90 // more used -> lower remaining
                ctx.move(to: CGPoint(x: mapX(Double(upper[0].x)), y: mapY(Double(upper[0].y))))
                for pt in upper.dropFirst() {
                    ctx.addLine(to: CGPoint(x: mapX(Double(pt.x)), y: mapY(Double(pt.y))))
                }
                for pt in lower.reversed() {
                    ctx.addLine(to: CGPoint(x: mapX(Double(pt.x)), y: mapY(Double(pt.y))))
                }
                ctx.closePath()
                ctx.fillPath()
                ctx.restoreGState()
            }

            // p50 dashed curve
            ctx.saveGState()
            ctx.setStrokeColor(riskColor.cgColor)
            ctx.setLineWidth(isCompact ? 1.0 : (isExpanded ? 1.75 : 1.35))
            ctx.setLineDash(phase: 0, lengths: isCompact ? [3, 2] : [4.5, 3])
            ctx.setLineCap(.round)
            let p50 = forecast.curves.p50
            ctx.move(to: CGPoint(x: mapX(Double(p50[0].x)), y: mapY(Double(p50[0].y))))
            for pt in p50.dropFirst() {
                ctx.addLine(to: CGPoint(x: mapX(Double(pt.x)), y: mapY(Double(pt.y))))
            }
            ctx.strokePath()
            ctx.restoreGState()

            // Run-out marker when p50 crosses 0 before reset
            if let runOut = forecast.runOut.central {
                let rx = mapX(runOut.timeIntervalSince(cycleStart))
                ctx.saveGState()
                ctx.setStrokeColor(NSColor.systemOrange.cgColor)
                ctx.setLineWidth(1.0)
                if !isCompact {
                    ctx.move(to: CGPoint(x: ChartTheme.alignPixel(rx), y: plotRect.minY))
                    ctx.addLine(to: CGPoint(x: ChartTheme.alignPixel(rx), y: plotRect.maxY))
                    ctx.strokePath()
                } else {
                    ctx.move(to: CGPoint(x: ChartTheme.alignPixel(rx), y: plotRect.maxY - 5))
                    ctx.addLine(to: CGPoint(x: ChartTheme.alignPixel(rx), y: plotRect.maxY))
                    ctx.strokePath()
                }
                ctx.restoreGState()
            }
        }

        // 5. Actual step line
        if actualPoints.count >= 2 {
            ctx.saveGState()
            ctx.setStrokeColor(NSColor.labelColor.cgColor)
            ctx.setLineWidth(isCompact ? 1.5 : (isExpanded ? 2.25 : 2.0))
            ctx.setLineJoin(.round)
            ctx.setLineCap(.round)
            strokeStepLine(in: ctx, points: actualPoints, mapX: mapX, mapY: mapY)
            ctx.restoreGState()
        }

        // 6. "Now" dot
        if let last = actualPoints.last {
            let nx = mapX(Double(last.x))
            let ny = mapY(Double(last.y))
            let r: CGFloat = isCompact ? 2.3 : (isExpanded ? 3.8 : 3.2)
            ctx.saveGState()
            ctx.setFillColor(riskColor.cgColor)
            ctx.fillEllipse(in: CGRect(x: nx - r, y: ny - r, width: r * 2, height: r * 2))
            ctx.restoreGState()

            if !isCompact {
                let label = "\(Int(last.y.rounded()))% now"
                let f = NSFont.monospacedDigitSystemFont(ofSize: isExpanded ? 10.5 : 10, weight: .semibold)
                let sz = ChartTheme.textSize(label, font: f)
                let lx = min(plotRect.maxX - sz.width - 4, max(plotRect.minX + 4, nx + 7))
                let ly = max(plotRect.minY + 2, ny - sz.height - 5)
                let pill = CGRect(x: lx - 3, y: ly - 1, width: sz.width + 6, height: sz.height + 2)
                ctx.saveGState()
                NSColor.windowBackgroundColor.withAlphaComponent(0.84).setFill()
                NSBezierPath(roundedRect: pill, xRadius: 3, yRadius: 3).fill()
                ctx.restoreGState()
                ChartTheme.drawText(label, at: CGPoint(x: lx, y: ly), font: f, color: .labelColor)
            }
        }

        // 7. Right-margin direct labels using 2-pass anti-overlap solver
        if !isCompact {
            let rightX = plotRect.maxX + 8
            let rightAvailW = max(50, rect.maxX - rightX - 2)

            ctx.saveGState()
            ctx.setStrokeColor(NSColor.separatorColor.cgColor)
            ctx.setLineWidth(0.75)
            ctx.move(to: CGPoint(x: ChartTheme.alignPixel(plotRect.maxX), y: plotRect.minY))
            ctx.addLine(to: CGPoint(x: ChartTheme.alignPixel(plotRect.maxX), y: plotRect.maxY))
            ctx.strokePath()
            ctx.restoreGState()

            let resetHdr = "resets by \(QuotaFormatter.shortDayTime(resetDate, now: now))"
            let hdrFont = NSFont.systemFont(ofSize: 9.5)
            let hdrSize = ChartTheme.textSize(resetHdr, font: hdrFont)
            ChartTheme.drawText(
                resetHdr,
                at: CGPoint(x: plotRect.maxX - hdrSize.width - 2, y: plotRect.minY - 14),
                font: hdrFont,
                color: .tertiaryLabelColor
            )

            if let forecast {
                struct MarginItem {
                    let id: Int
                    let desiredY: CGFloat
                    let height: CGFloat
                    let draw: (CGFloat) -> Void
                }
                var items: [MarginItem] = []

                if let runOut = forecast.runOut.central {
                    let mainH: CGFloat = forecast.runOut.early != nil ? 26 : 13
                    items.append(MarginItem(id: 0, desiredY: plotRect.maxY - mainH - 4, height: mainH) { y in
                        ChartTheme.drawTextTruncated(
                            "runs out ~\(QuotaFormatter.shortDayTime(runOut, now: now))",
                            in: CGRect(x: rightX, y: y, width: rightAvailW, height: 14),
                            font: .systemFont(ofSize: 10.5, weight: .semibold),
                            color: .systemOrange
                        )
                        if let early = forecast.runOut.early {
                            let lateTxt = forecast.runOut.late.map { QuotaFormatter.shortDayTime($0, now: now) } ?? "lasts"
                            ChartTheme.drawTextTruncated(
                                "\(QuotaFormatter.shortDayTime(early, now: now))–\(lateTxt)",
                                in: CGRect(x: rightX, y: y + 13, width: rightAvailW, height: 12),
                                font: .systemFont(ofSize: 9.5),
                                color: .tertiaryLabelColor
                            )
                        }
                    })
                } else {
                    let rem = forecast.remainingAtReset
                    items.append(MarginItem(id: 0, desiredY: mapY(rem.p50) - 10, height: 26) { y in
                        ChartTheme.drawTextTruncated(
                            "~\(Int(rem.p50.rounded()))% left",
                            in: CGRect(x: rightX, y: y, width: rightAvailW, height: 14),
                            font: .monospacedDigitSystemFont(ofSize: isExpanded ? 12 : 11, weight: .semibold),
                            color: .labelColor
                        )
                        ChartTheme.drawTextTruncated(
                            "p10–90: \(Int(rem.p10.rounded()))–\(Int(rem.p90.rounded()))%",
                            in: CGRect(x: rightX, y: y + 14, width: rightAvailW, height: 12),
                            font: .monospacedDigitSystemFont(ofSize: 9.5, weight: .regular),
                            color: .tertiaryLabelColor
                        )
                    })

                    let slRem = max(0, 100 - forecast.straightLineUsedAtReset)
                    let slY = mapY(slRem)
                    drawResetTick(in: ctx, x: plotRect.maxX, y: slY)
                    items.append(MarginItem(id: 1, desiredY: slY - 6, height: 12) { y in
                        ChartTheme.drawTextTruncated(
                            "linear \(Int(slRem.rounded()))%",
                            in: CGRect(x: rightX, y: y, width: rightAvailW, height: 12),
                            font: .monospacedDigitSystemFont(ofSize: 9.5, weight: .regular),
                            color: .tertiaryLabelColor
                        )
                    })

                    if let r24 = forecast.recent24hUsedAtReset {
                        let r24Rem = max(0, 100 - r24)
                        let r24Y = mapY(r24Rem)
                        drawResetTick(in: ctx, x: plotRect.maxX, y: r24Y)
                        items.append(MarginItem(id: 2, desiredY: r24Y - 6, height: 12) { y in
                            ChartTheme.drawTextTruncated(
                                "24h \(Int(r24Rem.rounded()))%",
                                in: CGRect(x: rightX, y: y, width: rightAvailW, height: 12),
                                font: .monospacedDigitSystemFont(ofSize: 9.5, weight: .regular),
                                color: .tertiaryLabelColor
                            )
                        })
                    }
                }

                let resolved = ChartTheme.resolveVerticalLabels(
                    items.map { .init(id: $0.id, desiredY: $0.desiredY, height: $0.height) },
                    minY: plotRect.minY,
                    maxY: plotRect.maxY,
                    gap: 3
                )
                for item in items {
                    if let y = resolved[item.id] {
                        item.draw(y)
                    }
                }
            }
        }

        // 8. Interactive hover crosshair & floating HUD tooltip
        if !isCompact, let hp = hoverPoint, plotRect.insetBy(dx: -2, dy: -2).contains(hp) {
            let clampedX = max(plotRect.minX, min(plotRect.maxX, hp.x))
            let frac = Double((clampedX - plotRect.minX) / plotRect.width)
            let elapsed = frac * totalSpan
            let hoverDate = cycleStart.addingTimeInterval(elapsed)
            let nowElapsed = max(0, min(totalSpan, now.timeIntervalSince(cycleStart)))

            // Crosshair hairline
            ctx.saveGState()
            ctx.setStrokeColor(ChartTheme.crosshairColor.cgColor)
            ctx.setLineWidth(1.0)
            ctx.setLineDash(phase: 0, lengths: [3, 2])
            ctx.move(to: CGPoint(x: ChartTheme.alignPixel(clampedX), y: plotRect.minY))
            ctx.addLine(to: CGPoint(x: ChartTheme.alignPixel(clampedX), y: plotRect.maxY))
            ctx.strokePath()
            ctx.restoreGState()

            let evenLeft = max(0, min(100, 100.0 * (1.0 - elapsed / totalSpan)))
            let dayNum = min(7, max(1, Int(floor(elapsed / 86400.0)) + 1))
            let elapsedHours = Int((elapsed / 3600.0).rounded())

            let titleFmt = DateFormatter()
            titleFmt.dateFormat = "EEE d MMM · HH:mm"
            let title = titleFmt.string(from: hoverDate)

            var rows: [ChartTheme.TooltipRow] = []
            var focusY = mapY(evenLeft)

            if elapsed <= nowElapsed + 60 {
                let subtitle = "Day \(dayNum) · +\(elapsedHours)h into cycle"
                if let actualLeft = sampleStepSeries(actualPoints, atX: elapsed) {
                    let ay = mapY(actualLeft)
                    focusY = ay
                    drawRingedDot(in: ctx, center: CGPoint(x: clampedX, y: ay), color: .labelColor)
                    let used = max(0, 100 - actualLeft)
                    rows.append(.init(
                        swatch: .labelColor,
                        label: "Actual",
                        value: String(format: "%.0f%% left (%.0f%% used)", actualLeft, used),
                        bold: true
                    ))

                    let delta = Int((evenLeft - actualLeft).rounded()) // positive = ahead of pace (burned more)
                    let paceNote = if abs(delta) <= 1 { "on pace" }
                        else if delta > 0 { "+\(delta)% ahead" }
                        else { "\(delta)% behind" }
                    rows.append(.init(
                        swatch: .tertiaryLabelColor,
                        label: "Even pace",
                        value: String(format: "%.0f%% (%@)", evenLeft, paceNote),
                        valueColor: .secondaryLabelColor
                    ))
                } else {
                    rows.append(.init(
                        swatch: .tertiaryLabelColor,
                        label: "Even pace",
                        value: String(format: "%.0f%% left", evenLeft),
                        valueColor: .secondaryLabelColor
                    ))
                }

                if let lastPrior = priorCycles.last,
                   let priorLeft = sampleStepSeries(lastPrior.points, atX: elapsed)
                {
                    drawRingedDot(in: ctx, center: CGPoint(x: clampedX, y: mapY(priorLeft)), color: .secondaryLabelColor, radius: 2.8)
                    rows.append(.init(
                        swatch: NSColor.secondaryLabelColor.withAlphaComponent(0.55),
                        label: "Last cycle",
                        value: String(format: "%.0f%% left", priorLeft),
                        valueColor: .secondaryLabelColor
                    ))
                }

                ChartTheme.drawTooltip(
                    in: ctx,
                    anchor: CGPoint(x: clampedX, y: focusY),
                    bounds: plotRect,
                    title: title,
                    subtitle: subtitle,
                    rows: rows,
                    footer: isExpanded ? nil : "Click card to expand"
                )
            } else if let forecast {
                let futureSec = max(0, hoverDate.timeIntervalSince(now))
                let subtitle = "Forecast · in \(QuotaFormatter.compactDuration(futureSec))"

                if let p50 = sampleLinearSeries(forecast.curves.p50, atX: elapsed) {
                    let y50 = mapY(p50)
                    focusY = y50
                    drawRingedDot(in: ctx, center: CGPoint(x: clampedX, y: y50), color: riskColor)
                    rows.append(.init(
                        swatch: riskColor,
                        label: "Forecast p50",
                        value: String(format: "%.0f%% left", p50),
                        valueColor: forecast.p50RunsOut && p50 <= 1 ? .systemOrange : .labelColor,
                        bold: true
                    ))
                }
                if let p10High = sampleLinearSeries(forecast.curves.p10, atX: elapsed),
                   let p90Low = sampleLinearSeries(forecast.curves.p90, atX: elapsed)
                {
                    drawRingedDot(in: ctx, center: CGPoint(x: clampedX, y: mapY(p10High)), color: riskColor.withAlphaComponent(0.55), radius: 2.5)
                    drawRingedDot(in: ctx, center: CGPoint(x: clampedX, y: mapY(p90Low)), color: riskColor.withAlphaComponent(0.55), radius: 2.5)
                    rows.append(.init(
                        swatch: riskColor.withAlphaComponent(0.55),
                        label: "p10–p90 range",
                        value: String(format: "%.0f–%.0f%% left", min(p90Low, p10High), max(p90Low, p10High)),
                        valueColor: .secondaryLabelColor
                    ))
                }
                rows.append(.init(
                    swatch: .tertiaryLabelColor,
                    label: "Even pace",
                    value: String(format: "%.0f%% left", evenLeft),
                    valueColor: .secondaryLabelColor
                ))

                ChartTheme.drawTooltip(
                    in: ctx,
                    anchor: CGPoint(x: clampedX, y: focusY),
                    bounds: plotRect,
                    title: title,
                    subtitle: subtitle,
                    rows: rows,
                    footer: isExpanded ? nil : "Click card to expand"
                )
            }
        }

        return plotRect
    }

    // MARK: - Chart 2: Today vs Usual (Cumulative API Cost in ZAR)

    @discardableResult
    static func drawTodayVsUsual(
        in ctx: CGContext,
        rect: CGRect,
        model: WindowModel,
        style: TodayStyle = .overview,
        hoverPoint: CGPoint? = nil
    ) -> CGRect {
        let isExpanded = (style == .expanded)
        let fx = model.insights.usdToZAR

        let bottomReserve: CGFloat = model.busiestHoursText != nil ? 34 : 18
        let plotRect: CGRect = if isExpanded {
            CGRect(x: rect.minX + 54, y: rect.minY + 18, width: rect.width - 54 - 98, height: rect.height - 18 - 28)
        } else {
            CGRect(x: rect.minX + 38, y: rect.minY + 10, width: rect.width - 38 - 74, height: rect.height - 10 - bottomReserve)
        }

        guard plotRect.width > 20, plotRect.height > 20 else { return plotRect }

        let hasBaseline = model.priorDayCount >= 3
        let curBin = min(47, max(0, model.currentHalfHourBin))
        let todayNow = model.todayCumulativeZAR[curBin]
        let rawMax = max(
            100,
            todayNow,
            isExpanded ? (model.todayProjZAR?.high ?? model.todayProjZAR?.p50 ?? 0) : (model.todayProjZAR?.p50 ?? 0),
            hasBaseline ? (model.priorMaxCumulativeZAR.last ?? 0) : 0
        )
        let yMax = ChartTheme.niceCeil(rawMax)

        func mapX(_ bin: Int) -> CGFloat {
            plotRect.minX + CGFloat(bin + 1) / 48.0 * plotRect.width
        }
        func mapY(_ val: Double) -> CGFloat {
            plotRect.minY + CGFloat(1.0 - max(0, min(1, val / yMax))) * plotRect.height
        }

        let axisFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular)

        // Y gridlines
        let ySteps: [Double] = isExpanded
            ? [0.0, yMax * 0.25, yMax * 0.5, yMax * 0.75, yMax]
            : [0.0, yMax * 0.5, yMax]
        for val in ySteps {
            let y = ChartTheme.alignPixel(mapY(val))
            ctx.saveGState()
            ctx.setStrokeColor(NSColor.separatorColor.withAlphaComponent(val == 0 ? 0.9 : 0.45).cgColor)
            ctx.setLineWidth(val == 0 ? 0.75 : 0.5)
            ctx.move(to: CGPoint(x: plotRect.minX, y: y))
            ctx.addLine(to: CGPoint(x: plotRect.maxX, y: y))
            ctx.strokePath()
            ctx.restoreGState()

            let lbl = QuotaFormatter.formatZAR(val)
            let sz = ChartTheme.textSize(lbl, font: axisFont)
            ChartTheme.drawText(lbl, at: CGPoint(x: plotRect.minX - sz.width - 6, y: y - sz.height / 2), font: axisFont, color: .tertiaryLabelColor)
        }

        // X ticks
        let hours: [Int] = isExpanded ? [0, 3, 6, 9, 12, 15, 18, 21, 24] : [0, 6, 12, 18, 24]
        for hour in hours {
            let x = ChartTheme.alignPixel(plotRect.minX + CGFloat(hour) / 24.0 * plotRect.width)
            if isExpanded {
                ctx.saveGState()
                ctx.setStrokeColor(NSColor.tertiaryLabelColor.withAlphaComponent(0.6).cgColor)
                ctx.setLineWidth(0.75)
                ctx.move(to: CGPoint(x: x, y: plotRect.maxY))
                ctx.addLine(to: CGPoint(x: x, y: plotRect.maxY + 4))
                ctx.strokePath()
                ctx.restoreGState()
            }
            let lbl = isExpanded ? String(format: "%02d:00", hour) : String(format: "%02d", hour)
            let sz = ChartTheme.textSize(lbl, font: axisFont)
            let lx = max(plotRect.minX - 6, min(plotRect.maxX - sz.width + 6, x - sz.width / 2))
            ChartTheme.drawText(lbl, at: CGPoint(x: lx, y: plotRect.maxY + (isExpanded ? 6 : 4)), font: axisFont, color: .tertiaryLabelColor)
        }

        // Prior full days min–max band + median
        if hasBaseline {
            ctx.saveGState()
            ctx.setFillColor(NSColor.labelColor.withAlphaComponent(ChartTheme.isDark ? 0.08 : 0.065).cgColor)
            ctx.move(to: CGPoint(x: plotRect.minX, y: mapY(0)))
            for b in 0..<48 {
                ctx.addLine(to: CGPoint(x: mapX(b), y: mapY(model.priorMaxCumulativeZAR[b])))
            }
            for b in stride(from: 47, through: 0, by: -1) {
                ctx.addLine(to: CGPoint(x: mapX(b), y: mapY(model.priorMinCumulativeZAR[b])))
            }
            ctx.closePath()
            ctx.fillPath()
            ctx.restoreGState()

            ctx.saveGState()
            ctx.setStrokeColor(NSColor.secondaryLabelColor.cgColor)
            ctx.setLineWidth(isExpanded ? 1.45 : 1.25)
            ctx.move(to: CGPoint(x: plotRect.minX, y: mapY(0)))
            for b in 0..<48 {
                ctx.addLine(to: CGPoint(x: mapX(b), y: mapY(model.priorMedianCumulativeZAR[b])))
            }
            ctx.strokePath()
            ctx.restoreGState()
        } else {
            ChartTheme.drawText(
                "Need 3+ full days for baseline (have \(model.priorDayCount))",
                at: CGPoint(x: plotRect.minX + 6, y: plotRect.minY + 6),
                font: .systemFont(ofSize: 10),
                color: .tertiaryLabelColor
            )
        }

        // Today curve
        let isHeavy = (model.insights.todayVsUsual?.ratio ?? 0) >= 1.25
        let todayColor: NSColor = isHeavy ? .systemOrange : .controlAccentColor
        let nowPt = CGPoint(x: mapX(curBin), y: mapY(todayNow))

        // Projection cone (expanded) + dashed line to midnight
        if let proj = model.todayProjZAR, curBin < 47 {
            if isExpanded {
                let highPt = CGPoint(x: plotRect.maxX, y: mapY(proj.high))
                let lowPt = CGPoint(x: plotRect.maxX, y: mapY(proj.low))
                ctx.saveGState()
                ctx.setFillColor(todayColor.withAlphaComponent(0.12).cgColor)
                ctx.move(to: nowPt)
                ctx.addLine(to: highPt)
                ctx.addLine(to: lowPt)
                ctx.closePath()
                ctx.fillPath()
                ctx.restoreGState()
            }

            let endPt = CGPoint(x: plotRect.maxX, y: mapY(proj.p50))
            ctx.saveGState()
            ctx.setStrokeColor(todayColor.withAlphaComponent(0.8).cgColor)
            ctx.setLineWidth(isExpanded ? 1.5 : 1.25)
            ctx.setLineDash(phase: 0, lengths: [3.5, 2.5])
            ctx.move(to: nowPt)
            ctx.addLine(to: endPt)
            ctx.strokePath()
            ctx.restoreGState()
        }

        // Solid actual today line
        ctx.saveGState()
        ctx.setStrokeColor(todayColor.cgColor)
        ctx.setLineWidth(isExpanded ? 2.3 : 2.0)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.move(to: CGPoint(x: plotRect.minX, y: mapY(0)))
        for b in 0...curBin {
            ctx.addLine(to: CGPoint(x: mapX(b), y: mapY(model.todayCumulativeZAR[b])))
        }
        ctx.strokePath()
        ctx.restoreGState()

        // Now dot + value label
        ctx.saveGState()
        ctx.setFillColor(todayColor.cgColor)
        let dotR: CGFloat = isExpanded ? 3.6 : 3.0
        ctx.fillEllipse(in: CGRect(x: nowPt.x - dotR, y: nowPt.y - dotR, width: dotR * 2, height: dotR * 2))
        ctx.restoreGState()

        let nowLbl = QuotaFormatter.formatZAR(todayNow)
        let nowFont = NSFont.monospacedDigitSystemFont(ofSize: isExpanded ? 10.5 : 9.5, weight: .semibold)
        let nowSz = ChartTheme.textSize(nowLbl, font: nowFont)
        let nowLX: CGFloat = (nowPt.x - nowSz.width - 5) > plotRect.minX + 2
            ? (nowPt.x - nowSz.width - 5)
            : (nowPt.x + 6)
        ChartTheme.drawText(
            nowLbl,
            at: CGPoint(x: nowLX, y: max(plotRect.minY + 1, nowPt.y - nowSz.height - 3)),
            font: nowFont,
            color: todayColor
        )

        // Right-margin labels using 2-pass anti-overlap solver
        var marginSlots: [ChartTheme.VerticalLabelSlot] = []
        var marginDrawers: [Int: (CGFloat) -> Void] = [:]
        let rightX = plotRect.maxX + 6
        let rightW = max(44, rect.maxX - rightX - 2)

        if hasBaseline {
            let medEnd = model.priorMedianCumulativeZAR[47]
            marginSlots.append(.init(id: 0, desiredY: mapY(medEnd) - 6, height: 12))
            marginDrawers[0] = { y in
                ChartTheme.drawTextTruncated(
                    "usual \(QuotaFormatter.formatZAR(medEnd))",
                    in: CGRect(x: rightX, y: y, width: rightW, height: 12),
                    font: .monospacedDigitSystemFont(ofSize: 9.5, weight: .medium),
                    color: .secondaryLabelColor
                )
            }
            if isExpanded {
                let maxEnd = model.priorMaxCumulativeZAR[47]
                marginSlots.append(.init(id: 2, desiredY: mapY(maxEnd) - 6, height: 11))
                marginDrawers[2] = { y in
                    ChartTheme.drawTextTruncated(
                        "max \(QuotaFormatter.formatZAR(maxEnd))",
                        in: CGRect(x: rightX, y: y, width: rightW, height: 11),
                        font: .monospacedDigitSystemFont(ofSize: 9, weight: .regular),
                        color: .tertiaryLabelColor
                    )
                }
            }
        }
        if let proj = model.todayProjZAR, curBin < 47 {
            marginSlots.append(.init(id: 1, desiredY: mapY(proj.p50) - 6, height: 12))
            marginDrawers[1] = { y in
                ChartTheme.drawTextTruncated(
                    "proj \(QuotaFormatter.formatZAR(proj.p50))",
                    in: CGRect(x: rightX, y: y, width: rightW, height: 12),
                    font: .monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold),
                    color: todayColor
                )
            }
        }

        let resolvedMargin = ChartTheme.resolveVerticalLabels(
            marginSlots,
            minY: plotRect.minY,
            maxY: plotRect.maxY,
            gap: 3
        )
        for (id, y) in resolvedMargin {
            marginDrawers[id]?(y)
        }

        // Busiest hours footer line in overview mode (with guaranteed vertical separation from X ticks)
        if !isExpanded, let busiest = model.busiestHoursText {
            ChartTheme.drawTextTruncated(
                busiest,
                in: CGRect(x: rect.minX, y: rect.maxY - 14, width: rect.width, height: 14),
                font: .systemFont(ofSize: 10),
                color: .secondaryLabelColor
            )
        }

        // Interactive 48-bin snap hover crosshair & HUD tooltip
        if let hp = hoverPoint, plotRect.insetBy(dx: -2, dy: -2).contains(hp) {
            let rel = max(0, min(1, (hp.x - plotRect.minX) / plotRect.width))
            let bin = min(47, max(0, Int(round(rel * 48.0)) - 1))
            let bx = mapX(bin)
            let endMin = (bin + 1) * 30
            let h = endMin / 60
            let m = endMin % 60
            let timeStr = String(format: "By %02d:%02d", h, m)

            // Crosshair
            ctx.saveGState()
            ctx.setStrokeColor(ChartTheme.crosshairColor.cgColor)
            ctx.setLineWidth(1.0)
            ctx.setLineDash(phase: 0, lengths: [3, 2])
            ctx.move(to: CGPoint(x: ChartTheme.alignPixel(bx), y: plotRect.minY))
            ctx.addLine(to: CGPoint(x: ChartTheme.alignPixel(bx), y: plotRect.maxY))
            ctx.strokePath()
            ctx.restoreGState()

            var rows: [ChartTheme.TooltipRow] = []
            var focusY = plotRect.midY

            if bin <= curBin {
                let valZAR = model.todayCumulativeZAR[bin]
                let prevZAR = bin > 0 ? model.todayCumulativeZAR[bin - 1] : 0
                let stepZAR = max(0, valZAR - prevZAR)
                let valUSD = fx > 0 ? valZAR / fx : 0
                focusY = mapY(valZAR)
                drawRingedDot(in: ctx, center: CGPoint(x: bx, y: focusY), color: todayColor)

                rows.append(.init(
                    swatch: todayColor,
                    label: "Today",
                    value: "\(ChartTheme.formatExactZAR(valZAR)) (\(QuotaFormatter.formatUSD(valUSD)))",
                    bold: true
                ))
                if stepZAR > 0.5 {
                    rows.append(.init(
                        label: "This 30m",
                        value: "+\(QuotaFormatter.formatZAR(stepZAR))",
                        valueColor: .secondaryLabelColor
                    ))
                }
            } else if let proj = model.todayProjZAR, curBin < 47 {
                let t = Double(bin - curBin) / Double(47 - curBin)
                let estP50 = todayNow + (proj.p50 - todayNow) * t
                let estLow = todayNow + (proj.low - todayNow) * t
                let estHigh = todayNow + (proj.high - todayNow) * t
                focusY = mapY(estP50)
                drawRingedDot(in: ctx, center: CGPoint(x: bx, y: focusY), color: todayColor.withAlphaComponent(0.85))
                rows.append(.init(
                    swatch: todayColor.withAlphaComponent(0.85),
                    label: "Projected",
                    value: "~\(QuotaFormatter.formatZAR(estP50))",
                    bold: true
                ))
                if isExpanded {
                    rows.append(.init(
                        label: "Proj. range",
                        value: "\(QuotaFormatter.formatZAR(estLow))–\(QuotaFormatter.formatZAR(estHigh))",
                        valueColor: .secondaryLabelColor
                    ))
                }
            }

            if hasBaseline {
                let med = model.priorMedianCumulativeZAR[bin]
                let lo = model.priorMinCumulativeZAR[bin]
                let hi = model.priorMaxCumulativeZAR[bin]
                drawRingedDot(in: ctx, center: CGPoint(x: bx, y: mapY(med)), color: .secondaryLabelColor, radius: 2.8)
                rows.append(.init(
                    swatch: .secondaryLabelColor,
                    label: "Usual median",
                    value: ChartTheme.formatExactZAR(med),
                    valueColor: .secondaryLabelColor
                ))
                rows.append(.init(
                    swatch: NSColor.labelColor.withAlphaComponent(0.26),
                    label: "Prior range",
                    value: "\(QuotaFormatter.formatZAR(lo))–\(QuotaFormatter.formatZAR(hi))",
                    valueColor: .secondaryLabelColor
                ))
                if bin <= curBin, med >= 100 {
                    let ratio = model.todayCumulativeZAR[bin] / med
                    let ratioColor: NSColor = ratio >= 1.25 ? .systemOrange : .secondaryLabelColor
                    rows.append(.init(
                        label: "vs usual",
                        value: String(format: "%.1f×", ratio),
                        valueColor: ratioColor,
                        bold: ratio >= 1.25
                    ))
                }
            }

            ChartTheme.drawTooltip(
                in: ctx,
                anchor: CGPoint(x: bx, y: focusY),
                bounds: plotRect,
                title: timeStr,
                rows: rows,
                footer: isExpanded ? nil : "Click card to expand"
            )
        }

        return plotRect
    }

    // MARK: - Chart 2B: Expanded Today vs Usual — 24h Hourly Spend Rhythm

    @discardableResult
    static func drawHourlyRhythm(
        in ctx: CGContext,
        rect: CGRect,
        model: WindowModel,
        hoverPoint: CGPoint? = nil
    ) -> CGRect {
        let fx = model.insights.usdToZAR
        let plotRect = CGRect(x: rect.minX + 46, y: rect.minY + 6, width: rect.width - 46 - 14, height: rect.height - 6 - 20)
        guard plotRect.width > 40, plotRect.height > 20 else { return plotRect }

        let todayHoursUSD: [Double] = model.dailyCosts.last(where: { $0.isToday })?.hourlyUSD
            ?? [Double](repeating: 0, count: 24)
        let usualHoursUSD = model.usageInsights.typicalHourlyUSD

        let todayZAR = todayHoursUSD.map { $0 * fx }
        let usualZAR = usualHoursUSD.map { $0 * fx }
        let maxVal = max(50, todayZAR.max() ?? 0, usualZAR.max() ?? 0)
        let yMax = ChartTheme.niceCeil(maxVal)

        let slotW = plotRect.width / 24.0
        let usualW = max(5, floor(slotW * 0.68))
        let todayW = max(3, floor(slotW * 0.36))
        let axisFont = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular)

        // Y gridlines (0, mid, max)
        for val in [0.0, yMax * 0.5, yMax] {
            let y = ChartTheme.alignPixel(plotRect.minY + CGFloat(1.0 - val / yMax) * plotRect.height)
            ctx.saveGState()
            ctx.setStrokeColor(NSColor.separatorColor.withAlphaComponent(val == 0 ? 0.9 : 0.4).cgColor)
            ctx.setLineWidth(val == 0 ? 0.75 : 0.5)
            ctx.move(to: CGPoint(x: plotRect.minX, y: y))
            ctx.addLine(to: CGPoint(x: plotRect.maxX, y: y))
            ctx.strokePath()
            ctx.restoreGState()

            let lbl = QuotaFormatter.formatZAR(val)
            let sz = ChartTheme.textSize(lbl, font: axisFont)
            ChartTheme.drawText(lbl, at: CGPoint(x: plotRect.minX - sz.width - 6, y: y - sz.height / 2), font: axisFont, color: .tertiaryLabelColor)
        }

        var hoveredHour: Int?
        if let hp = hoverPoint, plotRect.contains(hp) {
            hoveredHour = min(23, max(0, Int((hp.x - plotRect.minX) / slotW)))
        }

        let currentHour = min(23, max(0, model.currentHalfHourBin / 2))
        let isHeavy = (model.insights.todayVsUsual?.ratio ?? 0) >= 1.25
        let todayColor: NSColor = isHeavy ? .systemOrange : .controlAccentColor

        for h in 0..<24 {
            let cx = plotRect.minX + (CGFloat(h) + 0.5) * slotW

            if hoveredHour == h {
                ctx.saveGState()
                NSColor.labelColor.withAlphaComponent(ChartTheme.isDark ? 0.08 : 0.06).setFill()
                NSBezierPath(roundedRect: CGRect(x: plotRect.minX + CGFloat(h) * slotW + 1, y: plotRect.minY, width: slotW - 2, height: plotRect.height), xRadius: 3, yRadius: 3).fill()
                ctx.restoreGState()
            }

            // Usual mean backdrop bar
            if h < usualZAR.count, usualZAR[h] > 0 {
                let uh = max(1.5, CGFloat(usualZAR[h] / yMax) * plotRect.height)
                let ur = CGRect(x: cx - usualW / 2, y: plotRect.maxY - uh, width: usualW, height: uh)
                ctx.saveGState()
                NSColor.secondaryLabelColor.withAlphaComponent(ChartTheme.isDark ? 0.28 : 0.22).setFill()
                NSBezierPath(roundedRect: ur, xRadius: 2, yRadius: 2).fill()
                ctx.restoreGState()
            }

            // Today's actual bar overlaid
            if h < todayZAR.count, todayZAR[h] > 0 {
                let th = max(2, CGFloat(todayZAR[h] / yMax) * plotRect.height)
                let tr = CGRect(x: cx - todayW / 2, y: plotRect.maxY - th, width: todayW, height: th)
                ctx.saveGState()
                todayColor.withAlphaComponent(h == currentHour ? 1.0 : 0.88).setFill()
                NSBezierPath(roundedRect: tr, xRadius: 1.5, yRadius: 1.5).fill()
                ctx.restoreGState()
            }

            if h % 3 == 0 {
                let lbl = String(format: "%02d", h)
                let sz = ChartTheme.textSize(lbl, font: axisFont)
                ChartTheme.drawText(lbl, at: CGPoint(x: cx - sz.width / 2, y: plotRect.maxY + 4), font: axisFont, color: .tertiaryLabelColor)
            }
        }

        // Hover HUD tooltip for hourly rhythm
        if let h = hoveredHour {
            let cx = plotRect.minX + (CGFloat(h) + 0.5) * slotW
            let tVal = h < todayZAR.count ? todayZAR[h] : 0
            let uVal = h < usualZAR.count ? usualZAR[h] : 0
            let nextH = (h + 1) % 24
            let title = String(format: "%02d:00–%02d:00", h, nextH)

            var rows: [ChartTheme.TooltipRow] = [
                .init(
                    swatch: todayColor,
                    label: h > currentHour ? "Today (future)" : "Today",
                    value: h > currentHour ? "–" : ChartTheme.formatExactZAR(tVal),
                    bold: h <= currentHour
                ),
            ]
            if model.usageInsights.fullDayCount >= 3 {
                rows.append(.init(
                    swatch: NSColor.secondaryLabelColor.withAlphaComponent(0.45),
                    label: "Usual avg",
                    value: ChartTheme.formatExactZAR(uVal),
                    valueColor: .secondaryLabelColor
                ))
            }
            ChartTheme.drawTooltip(
                in: ctx,
                anchor: CGPoint(x: cx, y: plotRect.minY + 14),
                bounds: plotRect,
                title: title,
                rows: rows
            )
        }

        return plotRect
    }

    // MARK: - Chart 3A: Overview Daily Costs (Compact Stacked Model Bars + Cycle Model Breakdown)

    static func drawOverviewCostAndModels(
        in ctx: CGContext,
        rect: CGRect,
        model: WindowModel,
        hoverPoint: CGPoint? = nil
    ) {
        let fx = model.insights.usdToZAR
        let orderedKeys = model.usageInsights.orderedModelKeys
        // Proportional top bar height so top-4 + other rows fit cleanly at 840×660 and degrade cleanly at 720×580.
        let topBarH = max(54, min(70, floor(rect.height * 0.35)))
        let topRect = CGRect(x: rect.minX, y: rect.minY + 14, width: rect.width, height: topBarH)
        let axisFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular)

        let recentBars = Array(model.dailyCosts.suffix(14))
        var hoveredBarInfo: (index: Int, bar: DailyCostBar, centerX: CGFloat, barTopY: CGFloat)?

        if !recentBars.isEmpty {
            let todayProj = model.todayProjZAR?.p50 ?? 0
            let maxZAR = max(100, recentBars.map { $0.totalUSD * fx }.max() ?? 0, todayProj)
            let yMax = maxZAR * 1.08
            let count = recentBars.count
            let slotW = topRect.width / CGFloat(max(count, 1))
            let barW = min(22, max(6, floor(slotW * 0.62)))

            // Baseline
            ctx.saveGState()
            ctx.setStrokeColor(NSColor.separatorColor.cgColor)
            ctx.setLineWidth(0.75)
            let baseY = ChartTheme.alignPixel(topRect.maxY)
            ctx.move(to: CGPoint(x: topRect.minX, y: baseY))
            ctx.addLine(to: CGPoint(x: topRect.maxX, y: baseY))
            ctx.strokePath()
            ctx.restoreGState()

            let maxIdx = recentBars.indices.max { recentBars[$0].totalUSD < recentBars[$1].totalUSD } ?? 0
            let dayFmt = DateFormatter()
            dayFmt.dateFormat = "d MMM"

            let firstCX = topRect.minX + 0.5 * slotW
            let lastCX = topRect.minX + (CGFloat(count - 1) + 0.5) * slotW
            let peakCX = topRect.minX + (CGFloat(maxIdx) + 0.5) * slotW
            let showPeakDate = (maxIdx != 0 && maxIdx != count - 1)
                && abs(peakCX - firstCX) >= 48
                && abs(peakCX - lastCX) >= 48

            for (i, bar) in recentBars.enumerated() {
                let zar = bar.totalUSD * fx
                let cx = topRect.minX + (CGFloat(i) + 0.5) * slotW
                let x = cx - barW / 2
                let totalH = zar > 0 ? CGFloat(max(2.0, (zar / yMax) * Double(topRect.height))) : 0
                let barTopY = topRect.maxY - totalH

                let hitSlot = CGRect(x: topRect.minX + CGFloat(i) * slotW, y: topRect.minY - 6, width: slotW, height: topRect.height + 16)
                let isBarHovered = hoverPoint.map { hitSlot.contains($0) } ?? false
                if isBarHovered {
                    hoveredBarInfo = (i, bar, cx, barTopY)
                    ctx.saveGState()
                    NSColor.labelColor.withAlphaComponent(ChartTheme.isDark ? 0.08 : 0.06).setFill()
                    NSBezierPath(roundedRect: CGRect(x: x - 3, y: topRect.minY, width: barW + 6, height: topRect.height), xRadius: 3, yRadius: 3).fill()
                    ctx.restoreGState()
                }

                if totalH > 0 {
                    let slices = stackedModelSlices(for: bar, orderedKeys: orderedKeys)
                    drawStackedBar(
                        in: ctx,
                        x: x,
                        baseY: topRect.maxY,
                        width: barW,
                        totalHeight: totalH,
                        slices: slices,
                        cornerRadius: 2.2
                    )
                } else {
                    // 0-spend gap day tick
                    ctx.saveGState()
                    NSColor.tertiaryLabelColor.withAlphaComponent(0.5).setFill()
                    NSBezierPath(rect: CGRect(x: x, y: topRect.maxY - 1.5, width: barW, height: 1.5)).fill()
                    ctx.restoreGState()
                }

                // Dashed projection extension on today's bar
                if bar.isToday, let proj = model.todayProjZAR, proj.p50 > zar {
                    let ph = min(topRect.height, CGFloat((proj.p50 / yMax) * Double(topRect.height)))
                    if ph > totalH + 2 {
                        let extRect = CGRect(x: x + 0.5, y: topRect.maxY - ph, width: barW - 1, height: ph - totalH)
                        ctx.saveGState()
                        ChartTheme.paletteColor(slot: 0, alpha: 0.75).setStroke()
                        let p = NSBezierPath(roundedRect: extRect, xRadius: 2, yRadius: 2)
                        p.lineWidth = 1.0
                        p.setLineDash([2, 2], count: 2, phase: 0)
                        p.stroke()
                        ctx.restoreGState()
                    }
                }

                if i == maxIdx, zar > 0 {
                    let lbl = QuotaFormatter.formatZAR(zar)
                    let sz = ChartTheme.textSize(lbl, font: axisFont)
                    ChartTheme.drawText(
                        lbl,
                        at: CGPoint(x: max(topRect.minX, min(topRect.maxX - sz.width, cx - sz.width / 2)), y: barTopY - sz.height - 2),
                        font: axisFont,
                        color: .secondaryLabelColor
                    )
                }

                if i == 0 || i == count - 1 || (i == maxIdx && showPeakDate) {
                    let lbl = bar.isToday ? "Today" : dayFmt.string(from: bar.dayStart)
                    let sz = ChartTheme.textSize(lbl, font: axisFont)
                    let lx = max(topRect.minX, min(topRect.maxX - sz.width, cx - sz.width / 2))
                    ChartTheme.drawText(
                        lbl,
                        at: CGPoint(x: lx, y: topRect.maxY + 4),
                        font: bar.isToday ? .monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold) : axisFont,
                        color: bar.isToday ? .labelColor : .tertiaryLabelColor
                    )
                }
            }
        }

        // Bottom: this cycle's cost by model (top 4 + other) with canonical color swatches
        var y = topRect.maxY + 19
        let pricedModels = model.cycleModels.filter { $0.costUSD != nil }
        let unpricedModels = model.cycleModels.filter { $0.costUSD == nil }
        let totalCycleUSD = pricedModels.compactMap(\.costUSD).reduce(0, +)

        struct ModelRow {
            let name: String
            let color: NSColor
            let usd: Double?
            let tokens: Int64
        }
        var rows: [ModelRow] = []
        for item in pricedModels.prefix(4) {
            rows.append(ModelRow(
                name: QuotaFormatter.shortModelName(item.model),
                color: ChartTheme.modelColor(for: item.model, orderedKeys: orderedKeys),
                usd: item.costUSD,
                tokens: item.tokens
            ))
        }
        if pricedModels.count > 4 {
            let restUSD = pricedModels.dropFirst(4).compactMap(\.costUSD).reduce(0, +)
            let restTok = pricedModels.dropFirst(4).reduce(0) { $0 + $1.tokens }
            rows.append(ModelRow(
                name: "other",
                color: ChartTheme.paletteColor(slot: 5),
                usd: restUSD,
                tokens: restTok
            ))
        }
        for item in unpricedModels.prefix(max(0, 5 - rows.count)) {
            rows.append(ModelRow(
                name: QuotaFormatter.shortModelName(item.model),
                color: ChartTheme.paletteColor(slot: 5, alpha: 0.55),
                usd: nil,
                tokens: item.tokens
            ))
        }

        let nameW: CGFloat = 104
        let valueW: CGFloat = 82
        let barAreaW = max(24, rect.width - nameW - valueW - 10)
        let maxModelUSD = max(1e-6, rows.compactMap(\.usd).max() ?? 1)
        let rowFont = NSFont.systemFont(ofSize: 10.5)
        let valFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        let bottomLimit = rect.maxY - 14

        for row in rows {
            if y + 13 > bottomLimit { break }
            ChartTheme.drawSwatch(in: ctx, x: rect.minX, y: y + 3, size: 7, color: row.color)
            if let usd = row.usd {
                ChartTheme.drawTextTruncated(
                    row.name,
                    in: CGRect(x: rect.minX + 11, y: y, width: nameW - 14, height: 14),
                    font: rowFont,
                    color: .labelColor
                )
                let frac = usd / maxModelUSD
                let bw = max(2.5, barAreaW * CGFloat(frac))
                let barRect = CGRect(x: rect.minX + nameW, y: y + 3.5, width: bw, height: 6)
                ctx.saveGState()
                row.color.withAlphaComponent(0.85).setFill()
                NSBezierPath(roundedRect: barRect, xRadius: 2.5, yRadius: 2.5).fill()
                ctx.restoreGState()

                let shareStr = ChartTheme.formatSharePercent(usd, total: totalCycleUSD)
                let valStr = "\(QuotaFormatter.formatZAR(usd * fx)) · \(shareStr)"
                ChartTheme.drawRightAligned(valStr, rightX: rect.maxX, y: y, font: valFont, color: .secondaryLabelColor)
            } else {
                ChartTheme.drawTextTruncated(
                    row.name,
                    in: CGRect(x: rect.minX + 11, y: y, width: nameW - 14, height: 14),
                    font: rowFont,
                    color: .tertiaryLabelColor
                )
                let note = "no price · \(QuotaFormatter.formatTokens(row.tokens))"
                ChartTheme.drawTextTruncated(
                    note,
                    in: CGRect(x: rect.minX + nameW, y: y, width: rect.width - nameW, height: 14),
                    font: .systemFont(ofSize: 10),
                    color: .tertiaryLabelColor
                )
            }
            y += 15
        }

        if let shares = model.costComponentShares {
            let inPct = Int((shares.inputShare * 100).rounded())
            let crPct = Int((shares.cacheShare * 100).rounded())
            let outPct = max(0, 100 - inPct - crPct)
            let caption = "uncached in \(inPct)% · cache \(crPct)% · output \(outPct)% of cost"
            ChartTheme.drawTextTruncated(
                caption,
                in: CGRect(x: rect.minX, y: rect.maxY - 13, width: rect.width, height: 13),
                font: .systemFont(ofSize: 9.5),
                color: .tertiaryLabelColor
            )
        }

        // Hover tooltip over stacked daily bars in Overview
        if let info = hoveredBarInfo {
            let bar = info.bar
            let dayFmt = DateFormatter()
            dayFmt.dateFormat = "EEE, d MMM"
            let title = bar.isToday ? "Today · \(dayFmt.string(from: bar.dayStart))" : dayFmt.string(from: bar.dayStart)
            var tRows: [ChartTheme.TooltipRow] = [
                .init(
                    label: "Total",
                    value: "\(ChartTheme.formatExactZAR(bar.totalUSD * fx)) (\(QuotaFormatter.formatUSD(bar.totalUSD)))",
                    bold: true
                ),
            ]
            for item in bar.models.prefix(2) where (item.costUSD ?? 0) > 0 {
                let shareStr = ChartTheme.formatSharePercent(item.costUSD ?? 0, total: bar.totalUSD)
                tRows.append(.init(
                    swatch: ChartTheme.modelColor(for: item.model, orderedKeys: orderedKeys),
                    label: QuotaFormatter.shortModelName(item.model),
                    value: "\(QuotaFormatter.formatZAR((item.costUSD ?? 0) * fx)) · \(shareStr)",
                    valueColor: .secondaryLabelColor
                ))
            }
            ChartTheme.drawTooltip(
                in: ctx,
                anchor: CGPoint(x: info.centerX, y: max(topRect.minY + 12, info.barTopY)),
                bounds: rect,
                title: title,
                rows: tRows,
                footer: "Click to inspect day by day"
            )
        }
    }

    // MARK: - Chart 3B: Expanded Daily Costs — Horizontally Scrollable Stacked Bar Chart

    struct DailyBarsLayout {
        let viewportRect: CGRect
        let plotRect: CGRect
        let slotWidth: CGFloat
        let barWidth: CGFloat
        let contentWidth: CGFloat
        let maxScrollOffset: CGFloat

        func dayIndex(at point: CGPoint, scrollOffsetX: CGFloat, count: Int) -> Int? {
            guard count > 0, viewportRect.contains(point) else { return nil }
            let localX = (point.x - viewportRect.minX) + scrollOffsetX
            let idx = Int(floor(localX / slotWidth))
            guard idx >= 0, idx < count else { return nil }
            return idx
        }

        func centerX(for index: Int, scrollOffsetX: CGFloat) -> CGFloat {
            viewportRect.minX + (CGFloat(index) + 0.5) * slotWidth - scrollOffsetX
        }
    }

    static func dailyBarsLayout(in rect: CGRect, dayCount: Int) -> DailyBarsLayout {
        let axisW: CGFloat = 50
        let rightPad: CGFloat = 12
        let topPad: CGFloat = 20 // generous headroom above max bar for selected/peak label
        let bottomPad: CGFloat = 32 // date label + clean gap + selection triangle + optional scrollbar pill

        let viewportRect = CGRect(
            x: rect.minX + axisW,
            y: rect.minY,
            width: max(40, rect.width - axisW - rightPad),
            height: rect.height
        )
        let plotRect = CGRect(
            x: viewportRect.minX,
            y: rect.minY + topPad,
            width: viewportRect.width,
            height: max(30, rect.height - topPad - bottomPad)
        )

        let slotW: CGFloat = if dayCount <= 14 {
            max(48, floor(viewportRect.width / CGFloat(max(1, dayCount))))
        } else {
            48
        }
        let barW = min(32, max(16, floor(slotW * 0.62)))
        let contentW = CGFloat(max(1, dayCount)) * slotW
        let maxScroll = max(0, contentW - viewportRect.width)

        return DailyBarsLayout(
            viewportRect: viewportRect,
            plotRect: plotRect,
            slotWidth: slotW,
            barWidth: barW,
            contentWidth: contentW,
            maxScrollOffset: maxScroll
        )
    }

    @discardableResult
    static func drawExpandedDailyCosts(
        in ctx: CGContext,
        rect: CGRect,
        model: WindowModel,
        mode: DailyStackMode,
        selectedDayIndex: Int,
        scrollOffsetX: CGFloat,
        hoverPoint: CGPoint?
    ) -> (layout: DailyBarsLayout, hoveredIndex: Int?) {
        let bars = model.dailyCosts
        let fx = model.insights.usdToZAR
        let orderedKeys = model.usageInsights.orderedModelKeys
        let layout = dailyBarsLayout(in: rect, dayCount: bars.count)
        let plotRect = layout.plotRect
        let viewportRect = layout.viewportRect

        guard !bars.isEmpty, plotRect.width > 20, plotRect.height > 20 else {
            ChartTheme.drawText(
                "No daily usage history yet",
                at: CGPoint(x: rect.midX - 70, y: rect.midY - 7),
                font: .systemFont(ofSize: 12),
                color: .secondaryLabelColor
            )
            return (layout, nil)
        }

        let clampedScroll = max(0, min(layout.maxScrollOffset, scrollOffsetX))
        let medianFullZAR = model.usageInsights.medianFullDayUSD.map { $0 * fx }
        let todayProj = model.todayProjZAR?.p50 ?? 0
        let rawMax = max(
            100,
            bars.map { $0.totalUSD * fx }.max() ?? 0,
            todayProj,
            medianFullZAR ?? 0
        )
        let yMax = ChartTheme.niceCeil(rawMax)
        func mapY(_ zar: Double) -> CGFloat {
            plotRect.minY + CGFloat(1.0 - max(0, min(1, zar / yMax))) * plotRect.height
        }

        let axisFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular)

        // 1. Pinned Left Y-Axis & full-width horizontal gridlines (clean quarters: 0%, 25%, 50%, 75%, 100%)
        for frac in [0.0, 0.25, 0.5, 0.75, 1.0] {
            let val = yMax * frac
            let y = ChartTheme.alignPixel(mapY(val))
            ctx.saveGState()
            ctx.setStrokeColor(NSColor.separatorColor.withAlphaComponent(frac == 0 ? 0.9 : 0.45).cgColor)
            ctx.setLineWidth(frac == 0 ? 0.75 : 0.5)
            ctx.move(to: CGPoint(x: plotRect.minX, y: y))
            ctx.addLine(to: CGPoint(x: plotRect.maxX, y: y))
            ctx.strokePath()
            ctx.restoreGState()

            let lbl = QuotaFormatter.formatZAR(val)
            let sz = ChartTheme.textSize(lbl, font: axisFont)
            ChartTheme.drawText(lbl, at: CGPoint(x: plotRect.minX - sz.width - 7, y: y - sz.height / 2), font: axisFont, color: .tertiaryLabelColor)
        }

        // Usual median dashed reference line
        if let medZAR = medianFullZAR, model.usageInsights.fullDayCount >= 3 {
            let my = ChartTheme.alignPixel(mapY(medZAR))
            ctx.saveGState()
            ctx.setStrokeColor(NSColor.secondaryLabelColor.withAlphaComponent(0.55).cgColor)
            ctx.setLineWidth(1.0)
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            ctx.move(to: CGPoint(x: plotRect.minX, y: my))
            ctx.addLine(to: CGPoint(x: plotRect.maxX, y: my))
            ctx.strokePath()
            ctx.restoreGState()

            let tag = "usual \(QuotaFormatter.formatZAR(medZAR))"
            let tagFont = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .medium)
            let tagSz = ChartTheme.textSize(tag, font: tagFont)
            // Place tag on whichever side has less bar/projection clutter near the usual line.
            let rightEdgeHigh = max((bars.last?.totalUSD ?? 0) * fx, todayProj) > medZAR * 0.92
            let tagX = rightEdgeHigh
                ? (plotRect.minX + 6)
                : (plotRect.maxX - tagSz.width - 8)
            let tagRect = CGRect(x: tagX, y: my - tagSz.height - 4, width: tagSz.width + 6, height: tagSz.height + 2)
            ctx.saveGState()
            NSColor.windowBackgroundColor.withAlphaComponent(0.9).setFill()
            NSBezierPath(roundedRect: tagRect, xRadius: 3, yRadius: 3).fill()
            ctx.restoreGState()
            ChartTheme.drawText(tag, at: CGPoint(x: tagRect.minX + 3, y: tagRect.minY + 1), font: tagFont, color: .secondaryLabelColor)
        }

        let hoveredIdx = hoverPoint.flatMap { layout.dayIndex(at: $0, scrollOffsetX: clampedScroll, count: bars.count) }
        let peakIdx = bars.indices.max { bars[$0].totalUSD < bars[$1].totalUSD }

        let dayFmt = DateFormatter()
        dayFmt.dateFormat = "d MMM"

        // 2. Clipped Horizontal Scroll Viewport for bars & X-axis labels
        ctx.saveGState()
        ctx.clip(to: CGRect(x: viewportRect.minX, y: rect.minY, width: viewportRect.width, height: rect.height))

        let firstVis = max(0, Int(floor(clampedScroll / layout.slotWidth)) - 1)
        let lastVis = min(bars.count - 1, Int(ceil((clampedScroll + viewportRect.width) / layout.slotWidth)) + 1)

        var hoveredAnchor: (point: CGPoint, bar: DailyCostBar)?

        if firstVis <= lastVis {
            for i in firstVis...lastVis {
                let bar = bars[i]
                let zar = bar.totalUSD * fx
                let slotLeft = viewportRect.minX + CGFloat(i) * layout.slotWidth - clampedScroll
                let cx = slotLeft + layout.slotWidth / 2
                let barX = cx - layout.barWidth / 2
                let isSelected = (i == selectedDayIndex)
                let isHovered = (i == hoveredIdx)

                // Selection or hover column wash (bounded cleanly inside plot + date area; ▲ sits cleanly below)
                if isSelected {
                    let colRect = CGRect(x: slotLeft + 3, y: plotRect.minY - 6, width: layout.slotWidth - 6, height: plotRect.height + 23)
                    ctx.saveGState()
                    NSColor.controlAccentColor.withAlphaComponent(ChartTheme.isDark ? 0.13 : 0.085).setFill()
                    NSBezierPath(roundedRect: colRect, xRadius: 6, yRadius: 6).fill()
                    NSColor.controlAccentColor.withAlphaComponent(0.32).setStroke()
                    let border = NSBezierPath(roundedRect: colRect.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
                    border.lineWidth = 1.0
                    border.stroke()
                    ctx.restoreGState()
                } else if isHovered {
                    let colRect = CGRect(x: slotLeft + 3, y: plotRect.minY - 6, width: layout.slotWidth - 6, height: plotRect.height + 23)
                    ctx.saveGState()
                    NSColor.labelColor.withAlphaComponent(ChartTheme.isDark ? 0.06 : 0.045).setFill()
                    NSBezierPath(roundedRect: colRect, xRadius: 6, yRadius: 6).fill()
                    ctx.restoreGState()
                }

                let totalH: CGFloat = zar > 0 ? max(2.5, CGFloat(zar / yMax) * plotRect.height) : 0
                let barTopY = plotRect.maxY - totalH

                if totalH > 0 {
                    let slices: [(Double, NSColor)] = switch mode {
                    case .byModel:
                        stackedModelSlices(for: bar, orderedKeys: orderedKeys)
                    case .byCostType:
                        stackedCostTypeSlices(for: bar)
                    }
                    drawStackedBar(
                        in: ctx,
                        x: barX,
                        baseY: plotRect.maxY,
                        width: layout.barWidth,
                        totalHeight: totalH,
                        slices: slices,
                        cornerRadius: 3.0
                    )
                } else {
                    ctx.saveGState()
                    NSColor.tertiaryLabelColor.withAlphaComponent(0.45).setFill()
                    NSBezierPath(rect: CGRect(x: barX, y: plotRect.maxY - 1.5, width: layout.barWidth, height: 1.5)).fill()
                    ctx.restoreGState()
                }

                // Today's projection dashed extension
                if bar.isToday, let proj = model.todayProjZAR, proj.p50 > zar {
                    let ph = min(plotRect.height, CGFloat(proj.p50 / yMax) * plotRect.height)
                    if ph > totalH + 3 {
                        let extRect = CGRect(x: barX + 0.5, y: plotRect.maxY - ph, width: layout.barWidth - 1, height: ph - totalH)
                        ctx.saveGState()
                        ChartTheme.paletteColor(slot: 0, alpha: 0.75).setStroke()
                        let p = NSBezierPath(roundedRect: extRect, xRadius: 3, yRadius: 3)
                        p.lineWidth = 1.0
                        p.setLineDash([3, 2.5], count: 2, phase: 0)
                        p.stroke()
                        ctx.restoreGState()
                    }
                }

                // Value label above bar for selected bar, hovered bar, or peak bar (if not adjacent to selected)
                let showTopVal = (zar > 0) && (
                    isSelected
                        || isHovered
                        || (i == peakIdx && abs(i - selectedDayIndex) >= 2 && (hoveredIdx == nil || abs(i - hoveredIdx!) >= 2))
                )
                if showTopVal {
                    let lbl = QuotaFormatter.formatZAR(zar)
                    let f = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: isSelected ? .semibold : .regular)
                    let sz = ChartTheme.textSize(lbl, font: f)
                    let ty = max(rect.minY + 1, barTopY - sz.height - 2)
                    ChartTheme.drawText(
                        lbl,
                        at: CGPoint(x: cx - sz.width / 2, y: ty),
                        font: f,
                        color: isSelected ? .labelColor : .secondaryLabelColor
                    )
                }

                // X-axis date label
                let dateLabel = bar.isToday ? "Today" : dayFmt.string(from: bar.dayStart)
                let dateFont = NSFont.systemFont(ofSize: 9.5, weight: isSelected ? .semibold : .regular)
                let dateSz = ChartTheme.textSize(dateLabel, font: dateFont)
                let dateColor: NSColor = if isSelected {
                    .labelColor
                } else if zar == 0 {
                    .quaternaryLabelColor
                } else {
                    .secondaryLabelColor
                }
                ChartTheme.drawText(
                    dateLabel,
                    at: CGPoint(x: cx - dateSz.width / 2, y: plotRect.maxY + 4),
                    font: dateFont,
                    color: dateColor
                )

                // ▲ marker cleanly below selection pill border
                if isSelected {
                    ctx.saveGState()
                    NSColor.controlAccentColor.setFill()
                    let tri = NSBezierPath()
                    let ty = plotRect.maxY + 20
                    tri.move(to: CGPoint(x: cx, y: ty))
                    tri.line(to: CGPoint(x: cx - 3.5, y: ty + 4.5))
                    tri.line(to: CGPoint(x: cx + 3.5, y: ty + 4.5))
                    tri.close()
                    tri.fill()
                    ctx.restoreGState()
                }

                if isHovered {
                    hoveredAnchor = (CGPoint(x: cx, y: max(plotRect.minY + 16, barTopY)), bar)
                }
            }
        }
        ctx.restoreGState()

        // 3. Subtle horizontal scroll indicator thumb when scrollable
        if layout.maxScrollOffset > 1 {
            let trackRect = CGRect(x: viewportRect.minX + 6, y: rect.maxY - 5, width: viewportRect.width - 12, height: 3)
            ctx.saveGState()
            NSColor.labelColor.withAlphaComponent(0.08).setFill()
            NSBezierPath(roundedRect: trackRect, xRadius: 1.5, yRadius: 1.5).fill()

            let thumbFrac = viewportRect.width / layout.contentWidth
            let thumbW = max(36, trackRect.width * thumbFrac)
            let progress = clampedScroll / layout.maxScrollOffset
            let thumbX = trackRect.minX + progress * (trackRect.width - thumbW)
            NSColor.secondaryLabelColor.withAlphaComponent(0.42).setFill()
            NSBezierPath(roundedRect: CGRect(x: thumbX, y: trackRect.minY, width: thumbW, height: 3), xRadius: 1.5, yRadius: 1.5).fill()
            ctx.restoreGState()
        }

        // 4. Floating HUD Tooltip on hovered bar
        if let ha = hoveredAnchor {
            let bar = ha.bar
            let fullFmt = DateFormatter()
            fullFmt.dateFormat = "EEE, d MMM yyyy"
            let title = bar.isToday ? "Today · \(fullFmt.string(from: bar.dayStart))" : fullFmt.string(from: bar.dayStart)
            var subtitle: String? = nil
            if bar.isPartialFirstDay {
                subtitle = "Partial first day of history"
            } else if let badge = ChartTheme.formatRatioBadge(bar.vsUsualRatio) {
                subtitle = badge.0
            }

            var rows: [ChartTheme.TooltipRow] = []
            if bar.totalUSD > 0 {
                rows.append(.init(
                    label: "Total",
                    value: "\(ChartTheme.formatExactZAR(bar.totalUSD * fx)) (\(QuotaFormatter.formatUSD(bar.totalUSD)))",
                    bold: true
                ))
                if mode == .byModel {
                    for item in bar.models.prefix(2) where (item.costUSD ?? 0) > 0 {
                        let shareStr = ChartTheme.formatSharePercent(item.costUSD ?? 0, total: bar.totalUSD)
                        rows.append(.init(
                            swatch: ChartTheme.modelColor(for: item.model, orderedKeys: orderedKeys),
                            label: QuotaFormatter.shortModelName(item.model),
                            value: "\(QuotaFormatter.formatZAR((item.costUSD ?? 0) * fx)) · \(shareStr)",
                            valueColor: .secondaryLabelColor
                        ))
                    }
                } else {
                    let parts: [(String, Double, Int)] = [
                        ("Uncached in", bar.inputCostUSD, 0),
                        ("Cache", bar.cacheCostUSD, 1),
                        ("Output", bar.outputCostUSD, 2),
                    ]
                    for part in parts where part.1 > 0 {
                        let shareStr = ChartTheme.formatSharePercent(part.1, total: bar.totalUSD)
                        rows.append(.init(
                            swatch: ChartTheme.costTypeColor(index: part.2),
                            label: part.0,
                            value: "\(QuotaFormatter.formatZAR(part.1 * fx)) · \(shareStr)",
                            valueColor: .secondaryLabelColor
                        ))
                    }
                }
            } else {
                rows.append(.init(label: "Usage", value: "No API spend recorded", valueColor: .secondaryLabelColor))
            }

            ChartTheme.drawTooltip(
                in: ctx,
                anchor: ha.point,
                bounds: CGRect(x: viewportRect.minX, y: rect.minY, width: viewportRect.width, height: rect.height - 10),
                title: title,
                subtitle: subtitle,
                rows: rows,
                footer: hoveredIdx == selectedDayIndex ? "Selected in Day Inspector" : "Click bar to inspect"
            )
        }

        return (layout, hoveredIdx)
    }

    // MARK: - Chart 3C: Day Inspector 24h Hourly Sparkline

    static func drawDayHourlySparkline(
        in ctx: CGContext,
        rect: CGRect,
        day: DailyCostBar,
        fx: Double,
        accentColor: NSColor,
        hoverPoint: CGPoint?
    ) {
        let plotRect = CGRect(x: rect.minX, y: rect.minY + 4, width: rect.width, height: max(20, rect.height - 18))
        guard plotRect.width > 30, plotRect.height > 16 else { return }

        let hourlyZAR = day.hourlyUSD.map { $0 * fx }
        let maxZAR = max(10, hourlyZAR.max() ?? 0)
        let slotW = plotRect.width / 24.0
        let barW = max(3, floor(slotW * 0.68))

        // Baseline
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.separatorColor.withAlphaComponent(0.75).cgColor)
        ctx.setLineWidth(0.75)
        let baseY = ChartTheme.alignPixel(plotRect.maxY)
        ctx.move(to: CGPoint(x: plotRect.minX, y: baseY))
        ctx.addLine(to: CGPoint(x: plotRect.maxX, y: baseY))
        ctx.strokePath()
        ctx.restoreGState()

        var hoveredHour: Int?
        if let hp = hoverPoint, plotRect.contains(hp) {
            hoveredHour = min(23, max(0, Int((hp.x - plotRect.minX) / slotW)))
        }

        let peakHour = hourlyZAR.indices.max { hourlyZAR[$0] < hourlyZAR[$1] }

        for h in 0..<24 {
            let cx = plotRect.minX + (CGFloat(h) + 0.5) * slotW
            let val = h < hourlyZAR.count ? hourlyZAR[h] : 0

            if hoveredHour == h {
                ctx.saveGState()
                NSColor.labelColor.withAlphaComponent(ChartTheme.isDark ? 0.08 : 0.06).setFill()
                NSBezierPath(roundedRect: CGRect(x: plotRect.minX + CGFloat(h) * slotW + 0.5, y: plotRect.minY, width: slotW - 1, height: plotRect.height), xRadius: 2, yRadius: 2).fill()
                ctx.restoreGState()
            }

            if val > 0 {
                let bh = max(2, CGFloat(val / maxZAR) * (plotRect.height - 2))
                let br = CGRect(x: cx - barW / 2, y: plotRect.maxY - bh, width: barW, height: bh)
                ctx.saveGState()
                let alpha: CGFloat = (hoveredHour == h || h == peakHour) ? 0.98 : 0.72
                accentColor.withAlphaComponent(alpha).setFill()
                NSBezierPath(roundedRect: br, xRadius: 1.5, yRadius: 1.5).fill()
                ctx.restoreGState()
            }
        }

        // X ticks at 00, 06, 12, 18, 24
        let axisFont = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular)
        for hour in [0, 6, 12, 18, 24] {
            let x = plotRect.minX + CGFloat(hour) / 24.0 * plotRect.width
            let lbl = String(format: "%02d", hour)
            let sz = ChartTheme.textSize(lbl, font: axisFont)
            let lx = max(plotRect.minX, min(plotRect.maxX - sz.width, x - sz.width / 2))
            ChartTheme.drawText(lbl, at: CGPoint(x: lx, y: plotRect.maxY + 3), font: axisFont, color: .tertiaryLabelColor)
        }

        if let h = hoveredHour {
            let cx = plotRect.minX + (CGFloat(h) + 0.5) * slotW
            let valZAR = h < hourlyZAR.count ? hourlyZAR[h] : 0
            let valUSD = h < day.hourlyUSD.count ? day.hourlyUSD[h] : 0
            let title = String(format: "%02d:00–%02d:00", h, (h + 1) % 24)
            ChartTheme.drawTooltip(
                in: ctx,
                anchor: CGPoint(x: cx, y: plotRect.minY + 10),
                bounds: rect.insetBy(dx: -8, dy: -20),
                title: title,
                rows: [
                    .init(
                        swatch: accentColor,
                        label: "Spend",
                        value: valZAR > 0 ? "\(ChartTheme.formatExactZAR(valZAR)) (\(QuotaFormatter.formatUSD(valUSD)))" : "R0",
                        bold: valZAR > 0
                    ),
                ]
            )
        }
    }

    // MARK: - Stacked Bar Helpers

    private static func stackedModelSlices(for bar: DailyCostBar, orderedKeys: [String]) -> [(Double, NSColor)] {
        var bySlot = [Double](repeating: 0, count: 6)
        for item in bar.models {
            guard let usd = item.costUSD, usd > 0 else { continue }
            let slot = ChartTheme.modelSlot(for: item.model, orderedKeys: orderedKeys)
            bySlot[slot] += usd
        }
        // Bottom = slot 0 (neon) upward through slot 5 (other)
        var out: [(Double, NSColor)] = []
        for slot in 0..<6 where bySlot[slot] > 0 {
            out.append((bySlot[slot], ChartTheme.paletteColor(slot: slot)))
        }
        return out
    }

    private static func stackedCostTypeSlices(for bar: DailyCostBar) -> [(Double, NSColor)] {
        // Bottom = Uncached Input (0), Middle = Cache (1), Top = Output (2)
        var out: [(Double, NSColor)] = []
        if bar.inputCostUSD > 0 { out.append((bar.inputCostUSD, ChartTheme.costTypeColor(index: 0))) }
        if bar.cacheCostUSD > 0 { out.append((bar.cacheCostUSD, ChartTheme.costTypeColor(index: 1))) }
        if bar.outputCostUSD > 0 { out.append((bar.outputCostUSD, ChartTheme.costTypeColor(index: 2))) }
        return out
    }

    private static func drawStackedBar(
        in ctx: CGContext,
        x: CGFloat,
        baseY: CGFloat,
        width: CGFloat,
        totalHeight: CGFloat,
        slices: [(Double, NSColor)],
        cornerRadius: CGFloat
    ) {
        let sum = slices.reduce(0.0) { $0 + $1.0 }
        guard sum > 0, totalHeight > 0 else { return }

        let fullRect = CGRect(x: x, y: baseY - totalHeight, width: width, height: totalHeight)
        ctx.saveGState()
        NSBezierPath(roundedRect: fullRect, xRadius: min(cornerRadius, totalHeight / 2), yRadius: min(cornerRadius, totalHeight / 2)).addClip()

        var cursorBottom = baseY
        for (idx, slice) in slices.enumerated() {
            let sliceH: CGFloat = if idx == slices.count - 1 {
                max(0, cursorBottom - fullRect.minY)
            } else {
                CGFloat(slice.0 / sum) * totalHeight
            }
            if sliceH <= 0 { continue }
            let r = CGRect(x: x, y: cursorBottom - sliceH, width: width, height: sliceH)
            slice.1.setFill()
            ctx.fill(r)
            cursorBottom -= sliceH
        }
        ctx.restoreGState()
    }

    // MARK: - Trajectory & Series Helpers

    private static func drawRingedDot(in ctx: CGContext, center: CGPoint, color: NSColor, radius: CGFloat = 3.5) {
        ctx.saveGState()
        NSColor.windowBackgroundColor.setFill()
        let outer = CGRect(x: center.x - radius - 1.2, y: center.y - radius - 1.2, width: (radius + 1.2) * 2, height: (radius + 1.2) * 2)
        ctx.fillEllipse(in: outer)
        color.setFill()
        let inner = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        ctx.fillEllipse(in: inner)
        ctx.restoreGState()
    }

    private static func sampleStepSeries(_ points: [CGPoint], atX target: Double) -> Double? {
        guard let first = points.first, let last = points.last else { return nil }
        if target < Double(first.x) - 1800 { return nil }
        if target > Double(last.x) + 1800 { return nil }
        var val = Double(first.y)
        for pt in points {
            if Double(pt.x) <= target {
                val = Double(pt.y)
            } else {
                break
            }
        }
        return val
    }

    private static func sampleLinearSeries(_ points: [CGPoint], atX target: Double) -> Double? {
        guard let first = points.first, let last = points.last else { return nil }
        if target <= Double(first.x) { return Double(first.y) }
        if target >= Double(last.x) { return Double(last.y) }
        for i in 1..<points.count {
            let x0 = Double(points[i - 1].x)
            let x1 = Double(points[i].x)
            if target >= x0 && target <= x1 {
                let span = max(1e-6, x1 - x0)
                let t = (target - x0) / span
                return Double(points[i - 1].y) + (Double(points[i].y) - Double(points[i - 1].y)) * t
            }
        }
        return Double(last.y)
    }

    private static func drawResetTick(in ctx: CGContext, x: CGFloat, y: CGFloat) {
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.tertiaryLabelColor.cgColor)
        ctx.setLineWidth(1.0)
        ctx.move(to: CGPoint(x: x - 3, y: ChartTheme.alignPixel(y)))
        ctx.addLine(to: CGPoint(x: x + 3, y: ChartTheme.alignPixel(y)))
        ctx.strokePath()
        ctx.restoreGState()
    }

    private static func drawFullTrajectoryAxes(
        in ctx: CGContext,
        rect: CGRect,
        plotRect: CGRect,
        cycleStart: Date,
        resetDate: Date,
        isExpanded: Bool,
        mapX: (Double) -> CGFloat,
        mapY: (Double) -> CGFloat
    ) {
        let axisFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular)
        for pct in [100, 75, 50, 25, 0] {
            let y = ChartTheme.alignPixel(mapY(Double(pct)))
            if pct == 75 || pct == 50 || pct == 25 {
                ctx.saveGState()
                ctx.setStrokeColor(NSColor.separatorColor.withAlphaComponent(0.55).cgColor)
                ctx.setLineWidth(0.5)
                ctx.move(to: CGPoint(x: plotRect.minX, y: y))
                ctx.addLine(to: CGPoint(x: plotRect.maxX, y: y))
                ctx.strokePath()
                ctx.restoreGState()
            } else if pct == 0 {
                ctx.saveGState()
                ctx.setStrokeColor(NSColor.separatorColor.cgColor)
                ctx.setLineWidth(0.75)
                ctx.move(to: CGPoint(x: plotRect.minX, y: y))
                ctx.addLine(to: CGPoint(x: plotRect.maxX, y: y))
                ctx.strokePath()
                ctx.restoreGState()
            }
            let lbl = isExpanded ? "\(pct)%" : "\(pct)"
            let sz = ChartTheme.textSize(lbl, font: axisFont)
            ChartTheme.drawText(lbl, at: CGPoint(x: plotRect.minX - sz.width - 6, y: y - sz.height / 2), font: axisFont, color: .tertiaryLabelColor)
        }

        // X ticks at local midnights
        let cal = Calendar.current
        let fmt = DateFormatter()
        fmt.dateFormat = "EEE d"
        var day = cal.startOfDay(for: cycleStart)
        if day < cycleStart {
            day = cal.date(byAdding: .day, value: 1, to: day) ?? resetDate
        }
        var lastLabelRightX: CGFloat = -.greatestFiniteMagnitude
        while day < resetDate {
            let x = ChartTheme.alignPixel(mapX(day.timeIntervalSince(cycleStart)))
            ctx.saveGState()
            ctx.setStrokeColor(NSColor.tertiaryLabelColor.cgColor)
            ctx.setLineWidth(0.75)
            ctx.move(to: CGPoint(x: x, y: plotRect.maxY))
            ctx.addLine(to: CGPoint(x: x, y: plotRect.maxY + 4))
            ctx.strokePath()
            ctx.restoreGState()

            let lbl = fmt.string(from: day)
            let sz = ChartTheme.textSize(lbl, font: axisFont)
            let lx = max(rect.minX, min(plotRect.maxX - sz.width, x - sz.width / 2))
            if lx >= lastLabelRightX + 6 {
                ChartTheme.drawText(lbl, at: CGPoint(x: lx, y: plotRect.maxY + (isExpanded ? 6 : 5)), font: axisFont, color: .tertiaryLabelColor)
                lastLabelRightX = lx + sz.width
            }
            guard let next = cal.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
    }

    private static func drawNightBands(
        in ctx: CGContext,
        plotRect: CGRect,
        start: Date,
        end: Date,
        alpha: CGFloat,
        mapX: (Double) -> CGFloat
    ) {
        let cal = Calendar.current
        var day = cal.date(byAdding: .day, value: -1, to: cal.startOfDay(for: start)) ?? start
        ctx.saveGState()
        ctx.setFillColor(NSColor.labelColor.withAlphaComponent(alpha).cgColor)
        while day < end {
            if let nightStart = cal.date(bySettingHour: 23, minute: 0, second: 0, of: day),
               let nextDay = cal.date(byAdding: .day, value: 1, to: day),
               let nightEnd = cal.date(bySettingHour: 6, minute: 0, second: 0, of: nextDay)
            {
                let clippedStart = max(start, nightStart)
                let clippedEnd = min(end, nightEnd)
                if clippedEnd > clippedStart {
                    let x0 = mapX(clippedStart.timeIntervalSince(start))
                    let x1 = mapX(clippedEnd.timeIntervalSince(start))
                    ctx.fill(CGRect(x: x0, y: plotRect.minY, width: x1 - x0, height: plotRect.height))
                }
            }
            guard let next = cal.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        ctx.restoreGState()
    }

    private static func strokeStepLine(
        in ctx: CGContext,
        points: [CGPoint],
        mapX: (Double) -> CGFloat,
        mapY: (Double) -> CGFloat
    ) {
        guard let first = points.first else { return }
        ctx.move(to: CGPoint(x: mapX(Double(first.x)), y: mapY(Double(first.y))))
        var prevY = mapY(Double(first.y))
        for pt in points.dropFirst() {
            let x = mapX(Double(pt.x))
            let y = mapY(Double(pt.y))
            ctx.addLine(to: CGPoint(x: x, y: prevY))
            ctx.addLine(to: CGPoint(x: x, y: y))
            prevY = y
        }
        ctx.strokePath()
    }
}
