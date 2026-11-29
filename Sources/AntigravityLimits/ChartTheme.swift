import AntigravityCore
import AppKit

/// Shared Light/Dark color-blind-safe palette, surface styles, tooltip renderer, and label layout helpers.
/// All colors resolve dynamically against `NSAppearance.currentDrawing()` so live theme switches and
/// offscreen Light/Dark preview renders stay accurate.
@MainActor
enum ChartTheme {
    static var isDark: Bool {
        let match = NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua])
        return match == .darkAqua
    }

    private static func hex(_ rgb: UInt32, alpha: CGFloat = 1.0) -> NSColor {
        let r = CGFloat((rgb >> 16) & 0xFF) / 255.0
        let g = CGFloat((rgb >> 8) & 0xFF) / 255.0
        let b = CGFloat(rgb & 0xFF) / 255.0
        return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
    }

    private static func dynamic(light: UInt32, dark: UInt32, alpha: CGFloat = 1.0) -> NSColor {
        hex(isDark ? dark : light, alpha: alpha)
    }

    // MARK: - Canonical 6-Slot Color-Blind-Safe Palette

    /// Slots 0..4 correspond to `UsageInsights.orderedModelKeys[0..4]`; slot 5 is "other" (6+ models).
    static func paletteColor(slot: Int, alpha: CGFloat = 1.0) -> NSColor {
        switch slot {
        case 0: return dynamic(light: 0x2563EB, dark: 0x60A5FA, alpha: alpha) // Cobalt / Sky Blue
        case 1: return dynamic(light: 0x0D9488, dark: 0x2DD4BF, alpha: alpha) // Deep Teal / Mint Teal
        case 2: return dynamic(light: 0xD97706, dark: 0xFBBF24, alpha: alpha) // Warm Amber / Gold
        case 3: return dynamic(light: 0x7C3AED, dark: 0xA78BFA, alpha: alpha) // Indigo / Soft Lavender
        case 4: return dynamic(light: 0xDB2777, dark: 0xF472B6, alpha: alpha) // Muted Magenta / Rose
        default: return dynamic(light: 0x64748B, dark: 0x94A3B8, alpha: alpha) // Neutral Cool Slate (other)
        }
    }

    /// Maps a model key into its canonical slot (0..4) or slot 5 (`other`).
    static func modelSlot(for model: String, orderedKeys: [String]) -> Int {
        if let idx = orderedKeys.firstIndex(of: model), idx < 5 {
            return idx
        }
        return 5
    }

    static func modelColor(for model: String, orderedKeys: [String], alpha: CGFloat = 1.0) -> NSColor {
        paletteColor(slot: modelSlot(for: model, orderedKeys: orderedKeys), alpha: alpha)
    }

    /// Cost-Type Stack Palette (`By Cost Type` mode in Daily Costs).
    static func costTypeColor(index: Int, alpha: CGFloat = 1.0) -> NSColor {
        // 0 = Uncached Input (bottom), 1 = Cache Reads & Writes (middle), 2 = Output & Reasoning (top)
        paletteColor(slot: min(2, max(0, index)), alpha: alpha)
    }

    // MARK: - Surfaces & Interactive States

    static var cardFill: NSColor {
        NSColor.labelColor.withAlphaComponent(isDark ? 0.045 : 0.028)
    }

    static var cardHoverFill: NSColor {
        NSColor.labelColor.withAlphaComponent(isDark ? 0.075 : 0.05)
    }

    static var cardBorder: NSColor {
        NSColor.separatorColor.withAlphaComponent(isDark ? 0.55 : 0.5)
    }

    static var cardHoverBorder: NSColor {
        NSColor.controlAccentColor.withAlphaComponent(0.55)
    }

    static var pillFill: NSColor {
        NSColor.labelColor.withAlphaComponent(isDark ? 0.05 : 0.032)
    }

    static var activeTabFill: NSColor {
        NSColor.controlAccentColor.withAlphaComponent(isDark ? 0.18 : 0.12)
    }

    static var activeTabBorder: NSColor {
        NSColor.controlAccentColor.withAlphaComponent(0.45)
    }

    static var crosshairColor: NSColor {
        NSColor.labelColor.withAlphaComponent(0.45)
    }

    static func drawCard(
        in ctx: CGContext,
        rect: CGRect,
        cornerRadius: CGFloat = 10,
        isHovered: Bool = false
    ) {
        ctx.saveGState()
        let path = NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)
        (isHovered ? cardHoverFill : cardFill).setFill()
        path.fill()
        let borderRect = rect.insetBy(dx: 0.5, dy: 0.5)
        let borderPath = NSBezierPath(roundedRect: borderRect, xRadius: cornerRadius, yRadius: cornerRadius)
        (isHovered ? cardHoverBorder : cardBorder).setStroke()
        borderPath.lineWidth = 1.0
        borderPath.stroke()
        ctx.restoreGState()
    }

    // MARK: - Floating HUD Tooltip

    struct TooltipRow {
        let swatch: NSColor?
        let label: String
        let value: String
        let valueColor: NSColor
        let bold: Bool

        init(
            swatch: NSColor? = nil,
            label: String,
            value: String,
            valueColor: NSColor = .labelColor,
            bold: Bool = false
        ) {
            self.swatch = swatch
            self.label = label
            self.value = value
            self.valueColor = valueColor
            self.bold = bold
        }
    }

    /// Renders a crisp floating HUD tooltip, flipping left when near the right edge and clamping vertically.
    static func drawTooltip(
        in ctx: CGContext,
        anchor: CGPoint,
        bounds: CGRect,
        title: String,
        subtitle: String? = nil,
        rows: [TooltipRow],
        footer: String? = nil
    ) {
        let titleFont = NSFont.systemFont(ofSize: 11, weight: .semibold)
        let subFont = NSFont.systemFont(ofSize: 10, weight: .regular)
        let lblFont = NSFont.systemFont(ofSize: 10.5, weight: .regular)
        let valFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        let valBoldFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        let footFont = NSFont.systemFont(ofSize: 9.5, weight: .regular)

        let padX: CGFloat = 10
        let padY: CGFloat = 8
        let rowH: CGFloat = 15.5
        let colGap: CGFloat = 12

        var contentW = textSize(title, font: titleFont).width
        if let subtitle, !subtitle.isEmpty {
            contentW = max(contentW, textSize(subtitle, font: subFont).width)
        }
        for row in rows {
            let swatchW: CGFloat = row.swatch != nil ? 12 : 0
            let lw = textSize(row.label, font: lblFont).width
            let vw = textSize(row.value, font: row.bold ? valBoldFont : valFont).width
            contentW = max(contentW, swatchW + lw + colGap + vw)
        }
        if let footer, !footer.isEmpty {
            contentW = max(contentW, textSize(footer, font: footFont).width)
        }

        let boxW = ceil(min(260, max(136, contentW + padX * 2)))
        var boxH = padY * 2 + 14 // title
        if let subtitle, !subtitle.isEmpty { boxH += 13 }
        if !rows.isEmpty { boxH += 5 + CGFloat(rows.count) * rowH }
        if let footer, !footer.isEmpty { boxH += 5 + 12 }
        boxH = ceil(boxH)

        // Flip left of cursor when cursorX + boxW + 16 > bounds.maxX
        let preferRightX = anchor.x + 12
        let boxX: CGFloat = if preferRightX + boxW + 4 > bounds.maxX {
            max(bounds.minX + 4, anchor.x - boxW - 12)
        } else {
            max(bounds.minX + 4, preferRightX)
        }

        let minY = bounds.minY + 4
        let maxY = max(minY, bounds.maxY - boxH - 4)
        let boxY = max(minY, min(maxY, anchor.y - boxH * 0.4))
        let boxRect = CGRect(x: floor(boxX), y: floor(boxY), width: boxW, height: boxH)

        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -2),
            blur: 8,
            color: NSColor.black.withAlphaComponent(isDark ? 0.42 : 0.16).cgColor
        )
        let bgColor = isDark
            ? hex(0x22252A, alpha: 0.985)
            : hex(0xFFFFFF, alpha: 0.985)
        bgColor.setFill()
        NSBezierPath(roundedRect: boxRect, xRadius: 7, yRadius: 7).fill()
        ctx.restoreGState()

        ctx.saveGState()
        NSColor.separatorColor.withAlphaComponent(isDark ? 0.9 : 0.85).setStroke()
        let border = NSBezierPath(roundedRect: boxRect.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7)
        border.lineWidth = 1.0
        border.stroke()
        ctx.restoreGState()

        var y = boxRect.minY + padY
        let innerW = boxW - padX * 2
        drawTextTruncated(title, in: CGRect(x: boxRect.minX + padX, y: y, width: innerW, height: 14), font: titleFont, color: .labelColor)
        y += 14

        if let subtitle, !subtitle.isEmpty {
            drawTextTruncated(subtitle, in: CGRect(x: boxRect.minX + padX, y: y, width: innerW, height: 13), font: subFont, color: .secondaryLabelColor)
            y += 13
        }

        if !rows.isEmpty {
            y += 5
            for row in rows {
                var lx = boxRect.minX + padX
                if let swatch = row.swatch {
                    ctx.saveGState()
                    swatch.setFill()
                    NSBezierPath(roundedRect: CGRect(x: lx, y: y + 3, width: 7, height: 7), xRadius: 1.5, yRadius: 1.5).fill()
                    ctx.restoreGState()
                    lx += 11
                }
                let vf = row.bold ? valBoldFont : valFont
                let vw = textSize(row.value, font: vf).width
                let valX = boxRect.maxX - padX - vw
                let maxLblW = max(20, valX - lx - 6)
                drawTextTruncated(row.label, in: CGRect(x: lx, y: y, width: maxLblW, height: rowH), font: lblFont, color: .secondaryLabelColor)
                drawText(row.value, at: CGPoint(x: valX, y: y), font: vf, color: row.valueColor)
                y += rowH
            }
        }

        if let footer, !footer.isEmpty {
            y += 4
            drawTextTruncated(footer, in: CGRect(x: boxRect.minX + padX, y: y, width: innerW, height: 12), font: footFont, color: .tertiaryLabelColor)
        }
    }

    // MARK: - 2-Pass Anti-Overlap Label Solver

    struct VerticalLabelSlot {
        let id: Int
        let desiredY: CGFloat
        let height: CGFloat
    }

    /// Resolves vertical Y positions so adjacent labels never overlap or stack on the bottom boundary.
    /// Pass 1 sorts ascending and pushes overlapping labels down; Pass 2 clamps the last label inside
    /// `maxY` and walks *upward*, pushing earlier labels up so bottom clusters stay evenly separated.
    static func resolveVerticalLabels(
        _ slots: [VerticalLabelSlot],
        minY: CGFloat,
        maxY: CGFloat,
        gap: CGFloat = 2
    ) -> [Int: CGFloat] {
        guard !slots.isEmpty else { return [:] }
        let sorted = slots.sorted {
            if $0.desiredY == $1.desiredY { return $0.id < $1.id }
            return $0.desiredY < $1.desiredY
        }

        var ys = sorted.map { max(minY, min(maxY - $0.height, $0.desiredY)) }

        // Pass 1: push downward
        for i in 1..<ys.count {
            let minAllowed = ys[i - 1] + sorted[i - 1].height + gap
            if ys[i] < minAllowed {
                ys[i] = minAllowed
            }
        }

        // Pass 2: clamp bottom & push upward
        if let lastIdx = ys.indices.last {
            let maxLast = maxY - sorted[lastIdx].height
            if ys[lastIdx] > maxLast {
                ys[lastIdx] = maxLast
            }
            if lastIdx > 0 {
                for i in stride(from: lastIdx - 1, through: 0, by: -1) {
                    let maxAllowed = ys[i + 1] - sorted[i].height - gap
                    if ys[i] > maxAllowed {
                        ys[i] = maxAllowed
                    }
                }
            }
            // Final top clamp safeguard if container is extraordinarily tight
            if ys[0] < minY {
                ys[0] = minY
            }
        }

        var out: [Int: CGFloat] = [:]
        for (i, slot) in sorted.enumerated() {
            out[slot.id] = ys[i]
        }
        return out
    }

    // MARK: - Text & Formatting Helpers

    static func alignPixel(_ v: CGFloat) -> CGFloat {
        floor(v) + 0.5
    }

    static func textSize(_ string: String, font: NSFont) -> CGSize {
        (string as NSString).size(withAttributes: [.font: font])
    }

    static func drawText(_ string: String, at point: CGPoint, font: NSFont, color: NSColor) {
        (string as NSString).draw(at: point, withAttributes: [.font: font, .foregroundColor: color])
    }

    static func drawRightAligned(_ string: String, rightX: CGFloat, y: CGFloat, font: NSFont, color: NSColor) {
        let sz = textSize(string, font: font)
        drawText(string, at: CGPoint(x: rightX - sz.width, y: y), font: font, color: color)
    }

    static func drawTextTruncated(
        _ string: String,
        in rect: CGRect,
        font: NSFont,
        color: NSColor,
        alignment: NSTextAlignment = .left
    ) {
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail
        para.alignment = alignment
        (string as NSString).draw(
            with: rect,
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: [
                .font: font,
                .foregroundColor: color,
                .paragraphStyle: para,
            ]
        )
    }

    static func drawSwatch(in ctx: CGContext, x: CGFloat, y: CGFloat, size: CGFloat = 8, color: NSColor) {
        ctx.saveGState()
        color.setFill()
        NSBezierPath(roundedRect: CGRect(x: x, y: y, width: size, height: size), xRadius: 2, yRadius: 2).fill()
        ctx.restoreGState()
    }

    static func formatExactZAR(_ value: Double) -> String {
        let rounded = Int(value.rounded())
        let fmt = NumberFormatter()
        fmt.numberStyle = .decimal
        fmt.groupingSeparator = ","
        let body = fmt.string(from: NSNumber(value: rounded)) ?? "\(rounded)"
        return "R\(body)"
    }

    static func formatCalls(_ count: Int32) -> String {
        if count >= 10_000 {
            return String(format: "%.1fk", Double(count) / 1_000.0)
        }
        let fmt = NumberFormatter()
        fmt.numberStyle = .decimal
        fmt.groupingSeparator = ","
        return fmt.string(from: NSNumber(value: count)) ?? "\(count)"
    }

    static func formatSharePercent(_ part: Double, total: Double) -> String {
        guard part > 0, total > 0 else { return "0%" }
        let ratio = part / total
        if ratio < 0.005 { return "<1%" }
        return "\(Int((ratio * 100).rounded()))%"
    }

    static func formatRatioBadge(_ ratio: Double?) -> (String, NSColor)? {
        guard let ratio else { return nil }
        if ratio >= 1.25 {
            return (String(format: "▲ %.1f× usual", ratio), .systemOrange)
        }
        if ratio <= 0.80 {
            return (String(format: "▼ %.1f× usual", ratio), .secondaryLabelColor)
        }
        return ("≈ usual", .secondaryLabelColor)
    }

    static func niceCeil(_ value: Double) -> Double {
        guard value > 0 else { return 100 }
        let exp = pow(10.0, floor(log10(value)))
        let norm = value / exp
        let step: Double = if norm <= 1.2 { 1.2 }
        else if norm <= 1.5 { 1.5 }
        else if norm <= 2.0 { 2.0 }
        else if norm <= 2.5 { 2.5 }
        else if norm <= 3.0 { 3.0 }
        else if norm <= 4.0 { 4.0 }
        else if norm <= 5.0 { 5.0 }
        else if norm <= 6.0 { 6.0 }
        else if norm <= 8.0 { 8.0 }
        else { 10.0 }
        return step * exp
    }
}
