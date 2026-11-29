import AntigravityCore
import AppKit

enum ForecastTab: Int, CaseIterable, Sendable {
    case overview = 0
    case trajectory = 1
    case todayVsUsual = 2
    case dailyCosts = 3

    var title: String {
        switch self {
        case .overview: "Overview"
        case .trajectory: "Trajectory"
        case .todayVsUsual: "Today vs Usual"
        case .dailyCosts: "Daily Costs"
        }
    }
}

/// On-demand native Usage & Forecast window (840×660 default, min 720×580, resizable).
/// Pure AppKit + CoreGraphics — closed = nil controller + 0 MB resident memory.
@MainActor
final class ForecastWindowController: NSWindowController, NSWindowDelegate {
    private let canvasView = ForecastCanvasView()
    var onClose: (() -> Void)?

    init(initialTab: ForecastTab = .overview) {
        let win = ForecastWindow(
            contentRect: NSRect(x: 0, y: 0, width: 840, height: 660),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "Usage & Forecast"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.minSize = NSSize(width: 720, height: 580)
        win.isReleasedWhenClosed = false
        win.contentView = canvasView
        win.setFrameAutosaveName("UsageForecastV2")
        if !win.setFrameUsingName("UsageForecastV2") {
            win.center()
        }
        canvasView.activeTab = initialTab
        super.init(window: win)
        win.delegate = self
        win.onSwitchTab = { [weak self] tab in
            self?.selectTab(tab)
        }
        win.onEscape = { [weak self] in
            guard let self else { return true }
            if self.canvasView.activeTab != .overview {
                self.selectTab(.overview)
                return false
            }
            return true
        }
        win.onStepDay = { [weak self] delta in
            self?.canvasView.stepSelectedDay(by: delta) ?? false
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func selectTab(_ tab: ForecastTab) {
        canvasView.selectTab(tab)
    }

    func update(model: WindowModel?) {
        canvasView.setModel(model)
    }

    func windowWillClose(_ notification: Notification) {
        canvasView.setModel(nil)
        onClose?()
    }

    // MARK: - Offscreen Retina Preview Renderer (--render-preview)

    static func renderPreviewPNGs(model: WindowModel, to directory: URL) throws -> [URL] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let size = NSSize(width: 840, height: 660)
        let view = ForecastCanvasView(frame: NSRect(origin: .zero, size: size))
        view.setModel(model)

        // Pick peak day for Daily Costs preview so Day Inspector shows rich multi-model breakdown + 24h sparkline.
        let peakDayIndex: Int = {
            if let peak = model.usageInsights.peakDay,
               let idx = model.dailyCosts.firstIndex(where: { Calendar.current.isDate($0.dayStart, inSameDayAs: peak.dayStart) })
            {
                return idx
            }
            return max(0, model.dailyCosts.count - 1)
        }()

        struct Shot {
            let filename: String
            let tab: ForecastTab
            let appearanceName: NSAppearance.Name
            let selectedDay: Int?
            let stackMode: Charts.DailyStackMode
            let hoverPoint: CGPoint?
        }

        let shots: [Shot] = [
            Shot(filename: "overview_light.png", tab: .overview, appearanceName: .aqua, selectedDay: nil, stackMode: .byModel, hoverPoint: nil),
            Shot(filename: "overview_dark.png", tab: .overview, appearanceName: .darkAqua, selectedDay: nil, stackMode: .byModel, hoverPoint: nil),
            Shot(filename: "trajectory_light.png", tab: .trajectory, appearanceName: .aqua, selectedDay: nil, stackMode: .byModel, hoverPoint: nil),
            Shot(filename: "trajectory_dark.png", tab: .trajectory, appearanceName: .darkAqua, selectedDay: nil, stackMode: .byModel, hoverPoint: nil),
            Shot(filename: "today_vs_usual_light.png", tab: .todayVsUsual, appearanceName: .aqua, selectedDay: nil, stackMode: .byModel, hoverPoint: nil),
            Shot(filename: "today_vs_usual_dark.png", tab: .todayVsUsual, appearanceName: .darkAqua, selectedDay: nil, stackMode: .byModel, hoverPoint: nil),
            Shot(filename: "daily_costs_light.png", tab: .dailyCosts, appearanceName: .aqua, selectedDay: peakDayIndex, stackMode: .byModel, hoverPoint: nil),
            Shot(filename: "daily_costs_dark.png", tab: .dailyCosts, appearanceName: .darkAqua, selectedDay: peakDayIndex, stackMode: .byModel, hoverPoint: nil),
            Shot(filename: "daily_costs_cost_type_dark.png", tab: .dailyCosts, appearanceName: .darkAqua, selectedDay: peakDayIndex, stackMode: .byCostType, hoverPoint: nil),
            // Explicit hover crosshair + floating HUD tooltip verification shots
            Shot(filename: "trajectory_hover_dark.png", tab: .trajectory, appearanceName: .darkAqua, selectedDay: nil, stackMode: .byModel, hoverPoint: CGPoint(x: 470, y: 245)),
            Shot(filename: "today_vs_usual_hover_light.png", tab: .todayVsUsual, appearanceName: .aqua, selectedDay: nil, stackMode: .byModel, hoverPoint: CGPoint(x: 292, y: 280)),
        ]

        var written: [URL] = []
        for shot in shots {
            view.selectTab(shot.tab)
            view.setStackModeForPreview(shot.stackMode)
            if let sel = shot.selectedDay {
                view.selectDayForPreview(index: sel)
            }
            view.setHoverForPreview(shot.hoverPoint)

            let appearance = NSAppearance(named: shot.appearanceName) ?? NSAppearance.currentDrawing()
            view.appearance = appearance

            let url = directory.appendingPathComponent(shot.filename)
            try renderView(view, size: size, scale: 2, appearance: appearance, to: url)
            written.append(url)
        }
        return written
    }

    private static func renderView(
        _ view: NSView,
        size: NSSize,
        scale: Int,
        appearance: NSAppearance,
        to url: URL
    ) throws {
        let pxW = Int(size.width) * scale
        let pxH = Int(size.height) * scale
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pxW,
            pixelsHigh: pxH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            throw NSError(domain: "AntigravityLimits.Preview", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate bitmap"])
        }
        rep.size = size

        guard let gfx = NSGraphicsContext(bitmapImageRep: rep) else {
            throw NSError(domain: "AntigravityLimits.Preview", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to create graphics context"])
        }

        appearance.performAsCurrentDrawingAppearance {
            NSGraphicsContext.saveGraphicsState()
            let cg = gfx.cgContext
            cg.saveGState()
            cg.translateBy(x: 0, y: size.height)
            cg.scaleBy(x: 1, y: -1)
            let flippedCtx = NSGraphicsContext(cgContext: cg, flipped: true)
            NSGraphicsContext.current = flippedCtx
            view.draw(NSRect(origin: .zero, size: size))
            flippedCtx.flushGraphics()
            cg.restoreGState()
            NSGraphicsContext.restoreGraphicsState()
        }

        guard let png = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "AntigravityLimits.Preview", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
        }
        try png.write(to: url, options: .atomic)
    }
}

/// Supports ⌘1–⌘4 tab switching, Esc pop/close, ⌘W close, and ←/→ day stepping even as an `.accessory` app.
private final class ForecastWindow: NSWindow {
    var onSwitchTab: ((ForecastTab) -> Void)?
    /// Returns true if window should close, false if handled by popping back to Overview.
    var onEscape: (() -> Bool)?
    /// Returns true if day stepping was handled.
    var onStepDay: ((Int) -> Bool)?

    override func cancelOperation(_ sender: Any?) {
        if onEscape?() ?? true {
            close()
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command) {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "w":
                close()
                return true
            case "1":
                onSwitchTab?(.overview)
                return true
            case "2":
                onSwitchTab?(.trajectory)
                return true
            case "3":
                onSwitchTab?(.todayVsUsual)
                return true
            case "4":
                onSwitchTab?(.dailyCosts)
                return true
            default:
                break
            }
        }
        if event.keyCode == 53 { // Escape
            if onEscape?() ?? true {
                close()
            }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123: // Left arrow
            if onStepDay?(-1) == true { return }
        case 124: // Right arrow
            if onStepDay?(1) == true { return }
        case 53: // Escape
            if onEscape?() ?? true {
                close()
            }
            return
        default:
            break
        }
        super.keyDown(with: event)
    }
}

// MARK: - Interactive Pure-AppKit Canvas

@MainActor
private final class ForecastCanvasView: NSView {
    private var model: WindowModel?
    var activeTab: ForecastTab = .overview
    private var stackMode: Charts.DailyStackMode = .byModel
    private var selectedDayIndex: Int = 0
    private var hasInitializedSelection = false
    private var dailyScrollOffsetX: CGFloat = 0
    private var hasInitializedScroll = false

    private var hoverLocation: CGPoint?
    private var trackingArea: NSTrackingArea?

    // Drag-to-scroll state for Daily Costs viewport
    private var isPointerDownInDailyViewport = false
    private var isDraggingDailyScroll = false
    private var dragStartX: CGFloat = 0
    private var dragStartScrollX: CGFloat = 0

    // Interactive hit-test regions updated every layout/draw pass
    private var backButtonRect: CGRect = .zero
    private var tabRects: [ForecastTab: CGRect] = [:]
    private var overviewCardRects: [ForecastTab: CGRect] = [:]
    private var stackModeRects: [Charts.DailyStackMode: CGRect] = [:]
    private var dailyBarsCardRect: CGRect = .zero
    private var dailyBarsLayout: Charts.DailyBarsLayout?
    private var prevDayButtonRect: CGRect = .zero
    private var nextDayButtonRect: CGRect = .zero

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    func setModel(_ newModel: WindowModel?) {
        model = newModel
        if let bars = newModel?.dailyCosts, !bars.isEmpty {
            if !hasInitializedSelection || selectedDayIndex >= bars.count {
                selectedDayIndex = bars.count - 1
                hasInitializedSelection = true
            }
        } else {
            selectedDayIndex = 0
            hasInitializedSelection = false
            hasInitializedScroll = false
        }
        needsDisplay = true
    }

    func selectTab(_ tab: ForecastTab) {
        guard activeTab != tab else { return }
        activeTab = tab
        if tab == .dailyCosts, !hasInitializedScroll {
            anchorDailyScrollToRight()
        }
        needsDisplay = true
    }

    func selectDayForPreview(index: Int) {
        guard let bars = model?.dailyCosts, !bars.isEmpty else { return }
        selectedDayIndex = max(0, min(bars.count - 1, index))
        hasInitializedSelection = true
        ensureSelectedDayVisible()
        needsDisplay = true
    }

    func setStackModeForPreview(_ mode: Charts.DailyStackMode) {
        stackMode = mode
        needsDisplay = true
    }

    func setHoverForPreview(_ point: CGPoint?) {
        hoverLocation = point
        needsDisplay = true
    }

    @discardableResult
    func stepSelectedDay(by delta: Int) -> Bool {
        guard activeTab == .dailyCosts, let bars = model?.dailyCosts, !bars.isEmpty else { return false }
        let next = max(0, min(bars.count - 1, selectedDayIndex + delta))
        if next != selectedDayIndex {
            selectedDayIndex = next
            ensureSelectedDayVisible()
            needsDisplay = true
        }
        return true
    }

    // MARK: - Tracking Areas & Input Handling

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if activeTab == .dailyCosts, let bars = model?.dailyCosts, !bars.isEmpty {
            let layout = Charts.dailyBarsLayout(in: computeDailyBarsChartRect(for: NSRect(origin: .zero, size: newSize)), dayCount: bars.count)
            dailyScrollOffsetX = max(0, min(layout.maxScrollOffset, dailyScrollOffsetX))
        }
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        hoverLocation = pt
        updateCursor(at: pt)
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hoverLocation = nil
        NSCursor.arrow.set()
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        window?.makeFirstResponder(self)

        // 1. Top nav back pill
        if activeTab != .overview, backButtonRect.contains(pt) {
            selectTab(.overview)
            return
        }

        // 2. Top nav tab switcher
        for (tab, rect) in tabRects where rect.contains(pt) {
            selectTab(tab)
            return
        }

        // 3. Overview clickable cards
        if activeTab == .overview {
            for (tab, rect) in overviewCardRects where rect.contains(pt) {
                selectTab(tab)
                return
            }
            return
        }

        // 4. Expanded Daily Costs controls
        if activeTab == .dailyCosts {
            for (mode, rect) in stackModeRects where rect.contains(pt) {
                if stackMode != mode {
                    stackMode = mode
                    needsDisplay = true
                }
                return
            }

            if prevDayButtonRect.contains(pt) {
                stepSelectedDay(by: -1)
                return
            }
            if nextDayButtonRect.contains(pt) {
                stepSelectedDay(by: 1)
                return
            }

            if let layout = dailyBarsLayout, layout.viewportRect.contains(pt) {
                isPointerDownInDailyViewport = true
                isDraggingDailyScroll = false
                dragStartX = pt.x
                dragStartScrollX = dailyScrollOffsetX
                return
            }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard activeTab == .dailyCosts, isPointerDownInDailyViewport, let layout = dailyBarsLayout else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let dx = pt.x - dragStartX
        if abs(dx) > 4 {
            isDraggingDailyScroll = true
        }
        if isDraggingDailyScroll, layout.maxScrollOffset > 0 {
            dailyScrollOffsetX = max(0, min(layout.maxScrollOffset, dragStartScrollX - dx))
            hoverLocation = pt
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        defer {
            isPointerDownInDailyViewport = false
            isDraggingDailyScroll = false
        }
        guard activeTab == .dailyCosts, isPointerDownInDailyViewport, !isDraggingDailyScroll else { return }
        if let layout = dailyBarsLayout, let bars = model?.dailyCosts,
           let idx = layout.dayIndex(at: pt, scrollOffsetX: dailyScrollOffsetX, count: bars.count)
        {
            selectedDayIndex = idx
            ensureSelectedDayVisible()
            needsDisplay = true
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard activeTab == .dailyCosts, let layout = dailyBarsLayout, layout.maxScrollOffset > 0 else {
            super.scrollWheel(with: event)
            return
        }
        let pt = convert(event.locationInWindow, from: nil)
        guard dailyBarsCardRect.contains(pt) else {
            super.scrollWheel(with: event)
            return
        }

        let deltaX = event.scrollingDeltaX
        let deltaY = event.scrollingDeltaY
        let primaryDelta: CGFloat = abs(deltaX) >= abs(deltaY) ? deltaX : deltaY
        let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1.0 : 12.0
        dailyScrollOffsetX = max(0, min(layout.maxScrollOffset, dailyScrollOffsetX - primaryDelta * scale))
        hoverLocation = pt
        needsDisplay = true
    }

    private func updateCursor(at pt: CGPoint) {
        if activeTab != .overview, backButtonRect.contains(pt) {
            NSCursor.pointingHand.set()
            return
        }
        for rect in tabRects.values where rect.contains(pt) {
            NSCursor.pointingHand.set()
            return
        }
        if activeTab == .overview {
            for rect in overviewCardRects.values where rect.contains(pt) {
                NSCursor.pointingHand.set()
                return
            }
        } else if activeTab == .dailyCosts {
            for rect in stackModeRects.values where rect.contains(pt) {
                NSCursor.pointingHand.set()
                return
            }
            if prevDayButtonRect.contains(pt) || nextDayButtonRect.contains(pt) {
                NSCursor.pointingHand.set()
                return
            }
            if let layout = dailyBarsLayout, let bars = model?.dailyCosts,
               layout.dayIndex(at: pt, scrollOffsetX: dailyScrollOffsetX, count: bars.count) != nil
            {
                NSCursor.pointingHand.set()
                return
            }
        }
        NSCursor.arrow.set()
    }

    private func anchorDailyScrollToRight() {
        guard let bars = model?.dailyCosts, !bars.isEmpty else { return }
        let layout = Charts.dailyBarsLayout(in: computeDailyBarsChartRect(for: bounds), dayCount: bars.count)
        dailyScrollOffsetX = layout.maxScrollOffset
        hasInitializedScroll = true
    }

    private func ensureSelectedDayVisible() {
        guard let bars = model?.dailyCosts, !bars.isEmpty else { return }
        let layout = Charts.dailyBarsLayout(in: computeDailyBarsChartRect(for: bounds), dayCount: bars.count)
        guard layout.maxScrollOffset > 0 else {
            dailyScrollOffsetX = 0
            return
        }
        let barLeft = CGFloat(selectedDayIndex) * layout.slotWidth
        let barRight = barLeft + layout.slotWidth
        if barLeft < dailyScrollOffsetX + 12 {
            dailyScrollOffsetX = max(0, barLeft - 12)
        } else if barRight > dailyScrollOffsetX + layout.viewportRect.width - 12 {
            dailyScrollOffsetX = min(layout.maxScrollOffset, barRight - layout.viewportRect.width + 12)
        }
    }

    private func computeDailyBarsChartRect(for b: NSRect) -> CGRect {
        let pad: CGFloat = 18
        let w = b.width - pad * 2
        let topY: CGFloat = 108
        let inspectorH: CGFloat = 266
        let barsCardH = max(170, b.height - topY - inspectorH - 12 - 18)
        return CGRect(x: pad + 6, y: topY + 8, width: w - 12, height: barsCardH - 12)
    }

    // MARK: - Master Draw Dispatch

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        // Background
        NSColor.windowBackgroundColor.setFill()
        ctx.fill(bounds)

        // Reset hit-test areas for current view
        backButtonRect = .zero
        tabRects.removeAll()
        overviewCardRects.removeAll()
        stackModeRects.removeAll()
        dailyBarsCardRect = .zero
        dailyBarsLayout = nil
        prevDayButtonRect = .zero
        nextDayButtonRect = .zero

        // 1. Top navigation bar (y = 0..42)
        drawTopNavBar(in: ctx)

        guard let model else {
            let msg = "Loading usage & forecast…"
            let font = NSFont.systemFont(ofSize: 13)
            let sz = ChartTheme.textSize(msg, font: font)
            ChartTheme.drawText(
                msg,
                at: CGPoint(x: (bounds.width - sz.width) / 2, y: (bounds.height - sz.height) / 2),
                font: font,
                color: .secondaryLabelColor
            )
            return
        }

        if activeTab == .dailyCosts, !hasInitializedScroll {
            anchorDailyScrollToRight()
        }

        switch activeTab {
        case .overview:
            drawOverview(in: ctx, model: model)
        case .trajectory:
            drawExpandedTrajectory(in: ctx, model: model)
        case .todayVsUsual:
            drawExpandedTodayVsUsual(in: ctx, model: model)
        case .dailyCosts:
            drawExpandedDailyCostsView(in: ctx, model: model)
        }
    }

    // MARK: - Top Navigation Bar (y = 0..42)

    private func drawTopNavBar(in ctx: CGContext) {
        let navH: CGFloat = 42
        let leftX: CGFloat = 78 // clears macOS traffic lights cleanly
        var leftMaxX = leftX

        if activeTab == .overview {
            let titleFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
            let title = "Usage & Forecast"
            ChartTheme.drawText(title, at: CGPoint(x: leftX, y: 13), font: titleFont, color: .labelColor)
            leftMaxX = leftX + ChartTheme.textSize(title, font: titleFont).width
        } else {
            let backText = "‹ Overview"
            let backFont = NSFont.systemFont(ofSize: 11.5, weight: .medium)
            let textSz = ChartTheme.textSize(backText, font: backFont)
            let pillRect = CGRect(x: leftX, y: 9, width: textSz.width + 16, height: 24)
            backButtonRect = pillRect
            let isHovered = hoverLocation.map { pillRect.contains($0) } ?? false

            ctx.saveGState()
            let bg = isHovered ? ChartTheme.activeTabFill : ChartTheme.pillFill
            bg.setFill()
            NSBezierPath(roundedRect: pillRect, xRadius: 6, yRadius: 6).fill()
            if isHovered {
                ChartTheme.activeTabBorder.setStroke()
                let b = NSBezierPath(roundedRect: pillRect.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
                b.lineWidth = 1.0
                b.stroke()
            }
            ctx.restoreGState()

            ChartTheme.drawText(backText, at: CGPoint(x: pillRect.minX + 8, y: pillRect.minY + 4.5), font: backFont, color: .controlAccentColor)

            let escText = "Esc"
            let escFont = NSFont.systemFont(ofSize: 9.5, weight: .regular)
            ChartTheme.drawText(escText, at: CGPoint(x: pillRect.maxX + 6, y: 15), font: escFont, color: .tertiaryLabelColor)
            leftMaxX = pillRect.maxX + 6 + ChartTheme.textSize(escText, font: escFont).width
        }

        // Center 4-pill switcher
        let tabFontActive = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        let tabFontInactive = NSFont.systemFont(ofSize: 11.5, weight: .regular)
        let hPad: CGFloat = bounds.width < 760 ? 8 : 11
        let itemWidths = ForecastTab.allCases.map { ceil(ChartTheme.textSize($0.title, font: tabFontActive).width) + hPad * 2 }
        let innerGap: CGFloat = 2
        let containerPad: CGFloat = 2
        let totalW = itemWidths.reduce(0, +) + innerGap * CGFloat(ForecastTab.allCases.count - 1) + containerPad * 2

        let idealX = floor((bounds.width - totalW) / 2)
        let minAllowedX = leftMaxX + 12
        let containerX = max(minAllowedX, min(bounds.width - totalW - 14, idealX))
        let containerRect = CGRect(x: containerX, y: 8, width: totalW, height: 26)

        ctx.saveGState()
        ChartTheme.pillFill.setFill()
        NSBezierPath(roundedRect: containerRect, xRadius: 7, yRadius: 7).fill()
        ChartTheme.cardBorder.setStroke()
        let border = NSBezierPath(roundedRect: containerRect.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7)
        border.lineWidth = 0.75
        border.stroke()
        ctx.restoreGState()

        var tx = containerRect.minX + containerPad
        for (i, tab) in ForecastTab.allCases.enumerated() {
            let w = itemWidths[i]
            let r = CGRect(x: tx, y: containerRect.minY + containerPad, width: w, height: containerRect.height - containerPad * 2)
            tabRects[tab] = r
            let isActive = (tab == activeTab)
            let isHovered = hoverLocation.map { r.contains($0) } ?? false

            if isActive {
                ctx.saveGState()
                ChartTheme.activeTabFill.setFill()
                NSBezierPath(roundedRect: r, xRadius: 5.5, yRadius: 5.5).fill()
                ChartTheme.activeTabBorder.setStroke()
                let b = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 5.5, yRadius: 5.5)
                b.lineWidth = 1.0
                b.stroke()
                ctx.restoreGState()
            } else if isHovered {
                ctx.saveGState()
                NSColor.labelColor.withAlphaComponent(ChartTheme.isDark ? 0.06 : 0.045).setFill()
                NSBezierPath(roundedRect: r, xRadius: 5.5, yRadius: 5.5).fill()
                ctx.restoreGState()
            }

            let font = isActive ? tabFontActive : tabFontInactive
            let sz = ChartTheme.textSize(tab.title, font: font)
            ChartTheme.drawText(
                tab.title,
                at: CGPoint(x: r.minX + (r.width - sz.width) / 2, y: r.minY + (r.height - sz.height) / 2),
                font: font,
                color: isActive ? .labelColor : (isHovered ? .labelColor : .secondaryLabelColor)
            )
            tx += w + innerGap
        }

        // Right freshness status (when room permits)
        if bounds.width >= 760, let snap = model?.snapshot {
            let freshness = Self.relativeUpdatedText(from: snap.fetchedAt, now: model?.generatedAt ?? Date())
            let f = NSFont.systemFont(ofSize: 10.5)
            let sz = ChartTheme.textSize(freshness, font: f)
            let rx = bounds.width - 18 - sz.width
            if rx > containerRect.maxX + 14 {
                ChartTheme.drawText(freshness, at: CGPoint(x: rx, y: 15), font: f, color: .tertiaryLabelColor)
            }
        }

        // Bottom hairline divider
        ctx.saveGState()
        NSColor.separatorColor.withAlphaComponent(0.6).setStroke()
        ctx.setLineWidth(0.75)
        let ly = ChartTheme.alignPixel(navH)
        ctx.move(to: CGPoint(x: 0, y: ly))
        ctx.addLine(to: CGPoint(x: bounds.width, y: ly))
        ctx.strokePath()
        ctx.restoreGState()
    }

    // MARK: - View 1: Overview (⌘1)

    private func drawOverview(in ctx: CGContext, model: WindowModel) {
        let pad: CGFloat = 18
        let gutter: CGFloat = 12
        let w = bounds.width - pad * 2

        // 1. KPI Strip (y = 52..104)
        let kpiY: CGFloat = 52
        let colW = (w - gutter * 3) / 4
        drawKPIStrip(x: pad, y: kpiY, colW: colW, gutter: gutter, model: model)

        // 2. Insights Strip (y = 112..140)
        let insightsRect = CGRect(x: pad, y: 112, width: w, height: 28)
        drawInsightsStrip(in: ctx, rect: insightsRect, model: model)

        // 3. Chart Area (y = 150 .. bounds.height - 46)
        let cardsTop: CGFloat = 150
        let footerReserve: CGFloat = 44
        let availH = max(340, bounds.height - cardsTop - footerReserve)
        let heroH = floor(availH * 0.48)
        let bottomTop = cardsTop + heroH + gutter
        let bottomH = availH - heroH - gutter

        // Hero Card: Trajectory
        let heroRect = CGRect(x: pad, y: cardsTop, width: w, height: heroH)
        overviewCardRects[.trajectory] = heroRect
        let heroHovered = hoverLocation.map { heroRect.contains($0) } ?? false
        ChartTheme.drawCard(in: ctx, rect: heroRect, isHovered: heroHovered)

        let subtitle1: String = {
            switch model.insights.forecast?.quality {
            case let .bootstrap(days):
                return "Gemini weekly · % remaining · forecast from \(days)d burn"
            case .rough:
                return "Gemini weekly · % remaining · rough (few days)"
            case .some(.none), nil:
                return "Gemini weekly · % remaining · too early to forecast"
            }
        }()
        drawOverviewCardHeader(
            title: "Weekly trajectory & forecast",
            subtitle: subtitle1,
            cardRect: heroRect,
            isHovered: heroHovered,
            showExpandWord: true
        )

        Charts.drawTrajectory(
            in: ctx,
            rect: CGRect(x: heroRect.minX + 12, y: heroRect.minY + 30, width: heroRect.width - 24, height: heroRect.height - 38),
            cycleStart: model.cycleStart,
            resetDate: model.cycleReset,
            actualPoints: model.currentCyclePoints,
            priorCycles: model.priorCycles,
            forecast: model.insights.forecast,
            now: model.generatedAt,
            style: .overview,
            hoverPoint: heroHovered ? hoverLocation : nil
        )

        // Bottom Pair
        let cardW = floor((w - gutter) / 2)
        let leftCard = CGRect(x: pad, y: bottomTop, width: cardW, height: bottomH)
        let rightCard = CGRect(x: pad + cardW + gutter, y: bottomTop, width: w - cardW - gutter, height: bottomH)
        overviewCardRects[.todayVsUsual] = leftCard
        overviewCardRects[.dailyCosts] = rightCard

        // Bottom-Left: Today vs usual
        let leftHovered = hoverLocation.map { leftCard.contains($0) } ?? false
        ChartTheme.drawCard(in: ctx, rect: leftCard, isHovered: leftHovered)
        let sub2 = model.priorDayCount >= 3
            ? "API-equiv. R · n=\(model.priorDayCount) prior days"
            : "API-equiv. R · by time of day"
        drawOverviewCardHeader(
            title: "Today vs usual",
            subtitle: sub2,
            cardRect: leftCard,
            isHovered: leftHovered,
            showExpandWord: false
        )
        Charts.drawTodayVsUsual(
            in: ctx,
            rect: CGRect(x: leftCard.minX + 12, y: leftCard.minY + 28, width: leftCard.width - 24, height: leftCard.height - 36),
            model: model,
            style: .overview,
            hoverPoint: leftHovered ? hoverLocation : nil
        )

        // Bottom-Right: Daily costs & models
        let rightHovered = hoverLocation.map { rightCard.contains($0) } ?? false
        ChartTheme.drawCard(in: ctx, rect: rightCard, isHovered: rightHovered)
        let shownDays = min(14, model.dailyCosts.count)
        let sub3 = model.dailyCosts.count > 14
            ? "last 14 of \(model.dailyCosts.count)d · cycle by model"
            : "last \(shownDays)d · cycle by model"
        drawOverviewCardHeader(
            title: "Daily costs & models",
            subtitle: sub3,
            cardRect: rightCard,
            isHovered: rightHovered,
            showExpandWord: false
        )
        Charts.drawOverviewCostAndModels(
            in: ctx,
            rect: CGRect(x: rightCard.minX + 12, y: rightCard.minY + 26, width: rightCard.width - 24, height: rightCard.height - 34),
            model: model,
            hoverPoint: rightHovered ? hoverLocation : nil
        )

        // 4. Two-line Footer
        drawOverviewFooter(x: pad, width: w, y: bounds.height - 35, model: model)
    }

    private func drawInsightsStrip(in ctx: CGContext, rect: CGRect, model: WindowModel) {
        let ui = model.usageInsights
        let ins = model.insights
        let fx = ins.usdToZAR

        ctx.saveGState()
        ChartTheme.cardFill.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7).fill()
        ChartTheme.cardBorder.setStroke()
        let border = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7)
        border.lineWidth = 0.75
        border.stroke()
        ctx.restoreGState()

        var items: [(label: String, highlight: String, swatch: NSColor?)] = []

        // Chip 1: Cache hit rate + ZAR saved
        if let hit = ui.cacheHitRate, ui.cacheSavedUSD > 0 {
            let pct = Int((hit * 100).rounded())
            items.append(("Cache \(pct)% hit · ", "saved \(QuotaFormatter.formatZAR(ui.cacheSavedUSD * fx))", ChartTheme.paletteColor(slot: 1)))
        } else if let proj30 = ui.projected30dUSD {
            items.append(("30d proj. ", QuotaFormatter.formatZAR(proj30 * fx), nil))
        } else {
            items.append(("History ", "\(ins.historyDays)d tracked", nil))
        }

        // Chip 2: 1% weekly quota API value (fallback: 30d proj)
        if let valPerPct = ins.valuePerWeeklyPctUSD {
            let rPerPct = valPerPct * fx
            let rPerWk = rPerPct * 100
            items.append(("1% weekly ≈ ", "\(QuotaFormatter.formatZAR(rPerPct)) (\(QuotaFormatter.formatZAR(rPerWk))/wk)", nil))
        } else if let proj30 = ui.projected30dUSD {
            items.append(("30d run-rate ", "proj. \(QuotaFormatter.formatZAR(proj30 * fx))", nil))
        } else {
            items.append(("Total calls ", ChartTheme.formatCalls(ui.totalHistoryCalls), nil))
        }

        // Chip 3: Peak day
        if let peak = ui.peakDay {
            let fmt = DateFormatter()
            fmt.dateFormat = "d MMM"
            items.append(("Peak \(fmt.string(from: peak.dayStart)) · ", QuotaFormatter.formatZAR(peak.totalUSD * fx), nil))
        } else if let med = ui.medianFullDayUSD {
            items.append(("Median day · ", QuotaFormatter.formatZAR(med * fx), nil))
        } else {
            items.append(("Total tokens ", QuotaFormatter.formatTokens(ui.totalHistoryTokens), nil))
        }

        // Chip 4: Top model (history or cycle)
        if let top = ui.dominantHistoryModel ?? ui.dominantCycleModel {
            let short = QuotaFormatter.shortModelName(top.model)
            let pct = Int((top.share * 100).rounded())
            let col = ChartTheme.modelColor(for: top.model, orderedKeys: ui.orderedModelKeys)
            items.append(("Top: \(short) · ", "\(pct)%", col))
        } else {
            items.append(("Cycle day ", "\(ins.cycleDay) of 7", nil))
        }

        let cellW = rect.width / CGFloat(items.count)
        let regFont = NSFont.systemFont(ofSize: 10.5, weight: .regular)
        let boldFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)

        for (i, item) in items.enumerated() {
            let cellX = rect.minX + CGFloat(i) * cellW
            if i > 0 {
                ctx.saveGState()
                NSColor.separatorColor.withAlphaComponent(0.55).setStroke()
                ctx.setLineWidth(0.75)
                let lx = ChartTheme.alignPixel(cellX)
                ctx.move(to: CGPoint(x: lx, y: rect.minY + 7))
                ctx.addLine(to: CGPoint(x: lx, y: rect.maxY - 7))
                ctx.strokePath()
                ctx.restoreGState()
            }

            let attr = NSMutableAttributedString(
                string: item.label,
                attributes: [.font: regFont, .foregroundColor: NSColor.secondaryLabelColor]
            )
            attr.append(NSAttributedString(
                string: item.highlight,
                attributes: [.font: boldFont, .foregroundColor: NSColor.labelColor]
            ))
            let para = NSMutableParagraphStyle()
            para.lineBreakMode = .byTruncatingTail
            attr.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: attr.length))

            let swatchPad: CGFloat = item.swatch != nil ? 11 : 0
            let fullTextW = min(cellW - 14 - swatchPad, attr.size().width)
            let startX = cellX + max(7, (cellW - fullTextW - swatchPad) / 2)
            let textY = rect.minY + (rect.height - 13) / 2

            if let sw = item.swatch {
                ChartTheme.drawSwatch(in: ctx, x: startX, y: textY + 3, size: 7, color: sw)
            }
            attr.draw(
                with: CGRect(x: startX + swatchPad, y: textY, width: max(20, cellX + cellW - (startX + swatchPad) - 6), height: 14),
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
            )
        }
    }

    private func drawOverviewCardHeader(
        title: String,
        subtitle: String,
        cardRect: CGRect,
        isHovered: Bool,
        showExpandWord: Bool
    ) {
        let titleFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let subFont = NSFont.systemFont(ofSize: 10.5)
        let expFont = NSFont.systemFont(ofSize: 10, weight: isHovered ? .semibold : .regular)

        let expText = showExpandWord ? "Expand ⤢" : "⤢"
        let expSz = ChartTheme.textSize(expText, font: expFont)
        let expX = cardRect.maxX - 12 - expSz.width
        ChartTheme.drawText(
            expText,
            at: CGPoint(x: expX, y: cardRect.minY + 10),
            font: expFont,
            color: isHovered ? .controlAccentColor : .tertiaryLabelColor
        )

        let x = cardRect.minX + 12
        let y = cardRect.minY + 9
        ChartTheme.drawText(title, at: CGPoint(x: x, y: y), font: titleFont, color: .labelColor)
        let tw = ChartTheme.textSize(title, font: titleFont).width
        let subX = x + tw + 8
        let maxSubW = max(20, expX - subX - 8)
        ChartTheme.drawTextTruncated(
            subtitle,
            in: CGRect(x: subX, y: y + 1, width: maxSubW, height: 14),
            font: subFont,
            color: .secondaryLabelColor
        )
    }

    private func drawOverviewFooter(x: CGFloat, width: CGFloat, y: CGFloat, model: WindowModel) {
        let ins = model.insights
        let fx = ins.usdToZAR
        let footFont = NSFont.systemFont(ofSize: 9.5)

        let line1 = "Cost = public API list-price equiv. (pricing.json, as of \(ins.pricingAsOf)) · $1 = R\(String(format: "%.2f", fx)) (\(ins.fxDate))"
        ChartTheme.drawTextTruncated(line1, in: CGRect(x: x, y: y, width: width, height: 13), font: footFont, color: .tertiaryLabelColor)

        let hint = "Click any chart to expand · ⌘1–⌘4"
        let hintW = ChartTheme.textSize(hint, font: footFont).width
        ChartTheme.drawText(hint, at: CGPoint(x: x + width - hintW, y: y + 13), font: footFont, color: .tertiaryLabelColor)

        var line2Parts: [String] = []
        if ins.earlyResetCount > 0 {
            let completed = max(ins.earlyResetCount, ins.cycleCount - 1)
            line2Parts.append("Weekly resets came early in \(ins.earlyResetCount)/\(completed) prior cycles; forecasts assume scheduled reset")
        } else {
            line2Parts.append("Forecasts assume scheduled reset")
        }
        if let start = model.historyStartDate {
            let fmt = DateFormatter()
            fmt.dateFormat = "d MMM"
            line2Parts.append("history since \(fmt.string(from: start)) (\(ins.historyDays)d)")
        }
        let maxLeftW = max(100, width - hintW - 14)
        ChartTheme.drawTextTruncated(
            line2Parts.joined(separator: " · "),
            in: CGRect(x: x, y: y + 13, width: maxLeftW, height: 13),
            font: footFont,
            color: .tertiaryLabelColor
        )
    }

    // MARK: - View 2: Expanded Trajectory (⌘2)

    private func drawExpandedTrajectory(in ctx: CGContext, model: WindowModel) {
        let pad: CGFloat = 18
        let gutter: CGFloat = 12
        let w = bounds.width - pad * 2
        let ins = model.insights
        let fx = ins.usdToZAR
        let now = model.generatedAt

        // 1. Header (y = 52..94)
        let titleFont = NSFont.systemFont(ofSize: 15, weight: .semibold)
        ChartTheme.drawText("Weekly Quota Trajectory & Forecast", at: CGPoint(x: pad, y: 52), font: titleFont, color: .labelColor)

        let subtitle: String = {
            switch ins.forecast?.quality {
            case let .bootstrap(days):
                return "Gemini weekly · % remaining · hour-weighted bootstrap from \(days) days of burn · hover chart to inspect"
            case .rough:
                return "Gemini weekly · % remaining · rough estimate from limited history · hover chart to inspect"
            case .some(.none), nil:
                return "Gemini weekly · % remaining · too early in cycle to forecast"
            }
        }()
        ChartTheme.drawTextTruncated(subtitle, in: CGRect(x: pad, y: 74, width: w, height: 14), font: .systemFont(ofSize: 11), color: .secondaryLabelColor)

        // Right-aligned stat summary
        var statParts: [String] = []
        if let weekly = model.snapshot?.geminiWeekly {
            statParts.append("\(Int(weekly.remainingPercent.rounded()))% left")
        }
        if let cur = model.currentDailyBurnPct, let typ = model.typicalDailyBurnPct {
            statParts.append(String(format: "%.1f%%/d vs %.1f%% usual", cur, typ))
        }
        if !statParts.isEmpty {
            let summary = statParts.joined(separator: " · ")
            ChartTheme.drawRightAligned(
                summary,
                rightX: pad + w,
                y: 55,
                font: .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium),
                color: .secondaryLabelColor
            )
        }

        // 2. Main Interactive Trajectory Card
        let chartTop: CGFloat = 98
        let bottomH: CGFloat = 148
        let chartH = max(210, bounds.height - chartTop - bottomH - gutter - 18)
        let chartCard = CGRect(x: pad, y: chartTop, width: w, height: chartH)
        ChartTheme.drawCard(in: ctx, rect: chartCard)

        Charts.drawTrajectory(
            in: ctx,
            rect: chartCard.insetBy(dx: 12, dy: 10),
            cycleStart: model.cycleStart,
            resetDate: model.cycleReset,
            actualPoints: model.currentCyclePoints,
            priorCycles: model.priorCycles,
            forecast: ins.forecast,
            now: now,
            style: .expanded,
            hoverPoint: hoverLocation
        )

        // 3. Bottom Split (2 cards, height = 148pt)
        let splitTop = chartCard.maxY + gutter
        let halfW = floor((w - gutter) / 2)
        let leftCard = CGRect(x: pad, y: splitTop, width: halfW, height: bottomH)
        let rightCard = CGRect(x: pad + halfW + gutter, y: splitTop, width: w - halfW - gutter, height: bottomH)

        // Left Card: 5-Hour Session & Other Buckets
        ChartTheme.drawCard(in: ctx, rect: leftCard)
        var ly = leftCard.minY + 12
        let lx = leftCard.minX + 14
        let lw = leftCard.width - 28
        ChartTheme.drawText("5-Hour Session & Other Buckets", at: CGPoint(x: lx, y: ly), font: .systemFont(ofSize: 11.5, weight: .semibold), color: .labelColor)
        ly += 22

        if let fiveH = model.snapshot?.geminiFiveHour {
            let rem = Int(fiveH.remainingPercent.rounded())
            ChartTheme.drawText("Gemini 5-hour", at: CGPoint(x: lx, y: ly), font: .systemFont(ofSize: 11, weight: .medium), color: .labelColor)
            ChartTheme.drawRightAligned("\(rem)% left", rightX: lx + lw, y: ly, font: .monospacedDigitSystemFont(ofSize: 11, weight: .semibold), color: .labelColor)
            ly += 16

            let barColor: NSColor = rem <= 0 ? .systemRed : (rem < 20 || ins.sessionForecast?.p50RunsOut == true ? .systemOrange : .controlAccentColor)
            drawMiniProgressBar(in: ctx, x: lx, y: ly, width: lw, height: 5, fraction: fiveH.remainingFraction, color: barColor)
            ly += 10

            var sessionMeta: [String] = []
            if let sf = ins.sessionForecast {
                let (txt, _) = QuotaCardView.forecastSuffix(sf, now: now)
                if !txt.isEmpty { sessionMeta.append(txt) }
            }
            if let reset = QuotaFormatter.resetLine(for: fiveH.resetTime, isWeekly: false, now: now) {
                sessionMeta.append(reset)
            }
            if !sessionMeta.isEmpty {
                ChartTheme.drawTextTruncated(sessionMeta.joined(separator: " · "), in: CGRect(x: lx, y: ly, width: lw, height: 13), font: .systemFont(ofSize: 10), color: .secondaryLabelColor)
                ly += 18
            }
        } else {
            ChartTheme.drawText("Gemini 5-hour session snapshot unavailable", at: CGPoint(x: lx, y: ly), font: .systemFont(ofSize: 10.5), color: .tertiaryLabelColor)
            ly += 20
        }

        if let cw = model.snapshot?.claudeWeekly ?? model.snapshot?.claudeFiveHour {
            _ = cw
            let rowW = (lw - 14) / 2
            if let claudeW = model.snapshot?.claudeWeekly {
                drawInlineBucketRow(in: ctx, label: "Claude/GPT Weekly", fraction: claudeW.remainingFraction, x: lx, y: ly, width: rowW)
            }
            if let claude5 = model.snapshot?.claudeFiveHour {
                drawInlineBucketRow(in: ctx, label: "Claude/GPT 5h", fraction: claude5.remainingFraction, x: lx + rowW + 14, y: ly, width: rowW)
            }
            ly += 26
        }

        // Prior cycle early-reset note at bottom of left card
        let completed = max(ins.earlyResetCount, ins.cycleCount - 1)
        let resetNote: String = if ins.earlyResetCount > 0 {
            "Prior resets: \(ins.earlyResetCount)/\(completed) cycles reset early (forecasts use scheduled reset)"
        } else {
            "Prior cycles tracked: \(model.priorCycles.count) · scheduled reset \(QuotaFormatter.shortDayTime(model.cycleReset, now: now))"
        }
        ChartTheme.drawTextTruncated(
            resetNote,
            in: CGRect(x: lx, y: leftCard.maxY - 22, width: lw, height: 14),
            font: .systemFont(ofSize: 10),
            color: .tertiaryLabelColor
        )

        // Right Card: Forecast Method Comparison & Quota Value
        ChartTheme.drawCard(in: ctx, rect: rightCard)
        var ry = rightCard.minY + 12
        let rx = rightCard.minX + 14
        let rw = rightCard.width - 28
        ChartTheme.drawText("Forecast Method Comparison & Quota Value", at: CGPoint(x: rx, y: ry), font: .systemFont(ofSize: 11.5, weight: .semibold), color: .labelColor)
        ry += 22

        let rowLblFont = NSFont.systemFont(ofSize: 10.5)
        let rowValFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)

        if let f = ins.forecast {
            let rem = f.remainingAtReset
            let bootStr: String = if let runOut = f.runOut.central {
                "runs out ~\(QuotaFormatter.shortDayTime(runOut, now: now))"
            } else {
                "~\(Int(rem.p50.rounded()))% left (\(Int(rem.p10.rounded()))–\(Int(rem.p90.rounded()))%)"
            }
            drawComparisonRow(
                label: "Hour-weighted bootstrap (p50)",
                value: bootStr,
                valueColor: f.p50RunsOut ? .systemOrange : .labelColor,
                x: rx, y: ry, width: rw, labelFont: rowLblFont, valueFont: rowValFont
            )
            ry += 20

            let r24Str: String = if let r24 = f.recent24hUsedAtReset {
                r24 >= 100 ? "runs out before reset" : "~\(Int(max(0, 100 - r24).rounded()))% left"
            } else {
                "need ≥24h data"
            }
            drawComparisonRow(
                label: "Recent 24h burn rate",
                value: r24Str,
                valueColor: (f.recent24hUsedAtReset ?? 0) >= 100 ? .systemOrange : .secondaryLabelColor,
                x: rx, y: ry, width: rw, labelFont: rowLblFont, valueFont: .monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
            )
            ry += 20

            let slRem = max(0, 100 - f.straightLineUsedAtReset)
            let slStr = f.straightLineUsedAtReset >= 100 ? "runs out before reset" : "~\(Int(slRem.rounded()))% left"
            drawComparisonRow(
                label: "Straight-line cycle rate",
                value: slStr,
                valueColor: f.straightLineUsedAtReset >= 100 ? .systemOrange : .secondaryLabelColor,
                x: rx, y: ry, width: rw, labelFont: rowLblFont, valueFont: .monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
            )
        } else {
            ChartTheme.drawText("Forecast activates after ≥6 hours of usage in current cycle.", at: CGPoint(x: rx, y: ry + 10), font: .systemFont(ofSize: 10.5), color: .secondaryLabelColor)
        }

        // Divider + Quota Value footer inside right card
        let divY = ChartTheme.alignPixel(rightCard.maxY - 40)
        ctx.saveGState()
        NSColor.separatorColor.withAlphaComponent(0.55).setStroke()
        ctx.setLineWidth(0.75)
        ctx.move(to: CGPoint(x: rx, y: divY))
        ctx.addLine(to: CGPoint(x: rx + rw, y: divY))
        ctx.strokePath()
        ctx.restoreGState()

        if let valPerPct = ins.valuePerWeeklyPctUSD {
            let rPerPct = valPerPct * fx
            let rWeek = rPerPct * 100
            let line1 = "1% weekly ≈ \(QuotaFormatter.formatZAR(rPerPct)) (\(QuotaFormatter.formatUSD(valPerPct))) · 100% ≈ \(QuotaFormatter.formatZAR(rWeek))"
            ChartTheme.drawTextTruncated(line1, in: CGRect(x: rx, y: rightCard.maxY - 33, width: rw, height: 14), font: .monospacedDigitSystemFont(ofSize: 10.5, weight: .medium), color: .labelColor)
            let line2 = "This cycle: \(QuotaFormatter.formatZAR(ins.cost.cycleUSD * fx)) (\(QuotaFormatter.formatUSD(ins.cost.cycleUSD))) API equiv. · day \(ins.cycleDay) of 7"
            ChartTheme.drawTextTruncated(line2, in: CGRect(x: rx, y: rightCard.maxY - 18, width: rw, height: 13), font: .systemFont(ofSize: 9.5), color: .tertiaryLabelColor)
        } else {
            let line1 = "This cycle: \(QuotaFormatter.formatZAR(ins.cost.cycleUSD * fx)) (\(QuotaFormatter.formatUSD(ins.cost.cycleUSD))) API equiv. · day \(ins.cycleDay) of 7"
            ChartTheme.drawTextTruncated(line1, in: CGRect(x: rx, y: rightCard.maxY - 28, width: rw, height: 14), font: .systemFont(ofSize: 10.5), color: .secondaryLabelColor)
        }
    }

    // MARK: - View 3: Expanded Today vs Usual (⌘3)

    private func drawExpandedTodayVsUsual(in ctx: CGContext, model: WindowModel) {
        let pad: CGFloat = 18
        let gutter: CGFloat = 12
        let w = bounds.width - pad * 2
        let ins = model.insights
        let fx = ins.usdToZAR

        // 1. Header (y = 52..94)
        ChartTheme.drawText("Today vs Usual Intraday Spend", at: CGPoint(x: pad, y: 52), font: .systemFont(ofSize: 15, weight: .semibold), color: .labelColor)
        let sub = model.priorDayCount >= 3
            ? "Cumulative API-equivalent spend in ZAR · compared against \(model.priorDayCount) completed prior days · hover to inspect"
            : "Cumulative API-equivalent spend in ZAR · need 3+ full days for usual baseline"
        ChartTheme.drawTextTruncated(sub, in: CGRect(x: pad, y: 74, width: w, height: 14), font: .systemFont(ofSize: 11), color: .secondaryLabelColor)

        var headerStats: [String] = ["Today: \(QuotaFormatter.formatZAR(ins.cost.todayUSD * fx))"]
        if let vs = ins.todayVsUsual, vs.nDays >= 3 {
            headerStats.append("Usual by now: \(QuotaFormatter.formatZAR(vs.medianZAR))")
        }
        if let proj = model.todayProjZAR {
            headerStats.append("Midnight proj: \(QuotaFormatter.formatZAR(proj.p50))")
        }
        ChartTheme.drawRightAligned(
            headerStats.joined(separator: " · "),
            rightX: pad + w,
            y: 55,
            font: .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium),
            color: .secondaryLabelColor
        )

        // 2. Main 48-Bin Cumulative Card
        let chartTop: CGFloat = 98
        let rhythmH: CGFloat = 152
        let chartH = max(200, bounds.height - chartTop - rhythmH - gutter - 18)
        let mainCard = CGRect(x: pad, y: chartTop, width: w, height: chartH)
        ChartTheme.drawCard(in: ctx, rect: mainCard)

        Charts.drawTodayVsUsual(
            in: ctx,
            rect: mainCard.insetBy(dx: 10, dy: 10),
            model: model,
            style: .expanded,
            hoverPoint: hoverLocation
        )

        // 3. Bottom Hourly Rhythm Card (height = 152pt)
        let rhythmCard = CGRect(x: pad, y: mainCard.maxY + gutter, width: w, height: rhythmH)
        ChartTheme.drawCard(in: ctx, rect: rhythmCard)

        let hdrY = rhythmCard.minY + 10
        let title = "Hourly Spend Rhythm (00:00–23:00)"
        let titleFont = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        ChartTheme.drawText(title, at: CGPoint(x: rhythmCard.minX + 14, y: hdrY), font: titleFont, color: .labelColor)

        // Inline legend right beside title
        let isHeavy = (model.insights.todayVsUsual?.ratio ?? 0) >= 1.25
        let todayColor: NSColor = isHeavy ? .systemOrange : .controlAccentColor
        let legX = rhythmCard.minX + 14 + ChartTheme.textSize(title, font: titleFont).width + 14
        let legFont = NSFont.systemFont(ofSize: 10)
        ChartTheme.drawSwatch(in: ctx, x: legX, y: hdrY + 3, size: 7, color: todayColor)
        ChartTheme.drawText("Today", at: CGPoint(x: legX + 11, y: hdrY + 1), font: legFont, color: .secondaryLabelColor)
        let leg2X = legX + 52
        ChartTheme.drawSwatch(in: ctx, x: leg2X, y: hdrY + 3, size: 7, color: NSColor.secondaryLabelColor.withAlphaComponent(0.35))
        ChartTheme.drawText("Usual avg", at: CGPoint(x: leg2X + 11, y: hdrY + 1), font: legFont, color: .secondaryLabelColor)

        if let busiest = model.busiestHoursText {
            let maxBusiestW = max(80, rhythmCard.maxX - 14 - (leg2X + 76))
            ChartTheme.drawTextTruncated(
                busiest,
                in: CGRect(x: rhythmCard.maxX - 14 - maxBusiestW, y: hdrY + 1, width: maxBusiestW, height: 14),
                font: .systemFont(ofSize: 10.5),
                color: .secondaryLabelColor,
                alignment: .right
            )
        }

        Charts.drawHourlyRhythm(
            in: ctx,
            rect: CGRect(x: rhythmCard.minX + 10, y: rhythmCard.minY + 30, width: rhythmCard.width - 20, height: rhythmCard.height - 38),
            model: model,
            hoverPoint: hoverLocation
        )
    }

    // MARK: - View 4: Expanded Daily Costs (⌘4)

    private func drawExpandedDailyCostsView(in ctx: CGContext, model: WindowModel) {
        let pad: CGFloat = 18
        let gutter: CGFloat = 12
        let w = bounds.width - pad * 2
        let fx = model.insights.usdToZAR
        let ui = model.usageInsights

        // 1. Header Row 1 (y = 52..76)
        let title = "Daily API-Equivalent Costs"
        let titleFont = NSFont.systemFont(ofSize: 15, weight: .semibold)
        ChartTheme.drawText(title, at: CGPoint(x: pad, y: 52), font: titleFont, color: .labelColor)

        // Right: [By Model | By Cost Type] segmented pill toggle
        let toggleFont = NSFont.systemFont(ofSize: 11, weight: .medium)
        let m1W = ceil(ChartTheme.textSize("By Model", font: toggleFont).width) + 18
        let m2W = ceil(ChartTheme.textSize("By Cost Type", font: toggleFont).width) + 18
        let toggleW = m1W + m2W + 6
        let toggleRect = CGRect(x: pad + w - toggleW, y: 50, width: toggleW, height: 24)

        ctx.saveGState()
        ChartTheme.pillFill.setFill()
        NSBezierPath(roundedRect: toggleRect, xRadius: 6.5, yRadius: 6.5).fill()
        ChartTheme.cardBorder.setStroke()
        let tb = NSBezierPath(roundedRect: toggleRect.insetBy(dx: 0.5, dy: 0.5), xRadius: 6.5, yRadius: 6.5)
        tb.lineWidth = 0.75
        tb.stroke()
        ctx.restoreGState()

        let modes: [(Charts.DailyStackMode, String, CGFloat)] = [
            (.byModel, "By Model", m1W),
            (.byCostType, "By Cost Type", m2W),
        ]
        var mx = toggleRect.minX + 2
        for (mode, label, mw) in modes {
            let r = CGRect(x: mx, y: toggleRect.minY + 2, width: mw, height: toggleRect.height - 4)
            stackModeRects[mode] = r
            let isActive = (stackMode == mode)
            let isHovered = hoverLocation.map { r.contains($0) } ?? false
            if isActive {
                ctx.saveGState()
                ChartTheme.activeTabFill.setFill()
                NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5).fill()
                ChartTheme.activeTabBorder.setStroke()
                let b = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
                b.lineWidth = 1.0
                b.stroke()
                ctx.restoreGState()
            } else if isHovered {
                ctx.saveGState()
                NSColor.labelColor.withAlphaComponent(ChartTheme.isDark ? 0.06 : 0.045).setFill()
                NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5).fill()
                ctx.restoreGState()
            }
            let f = NSFont.systemFont(ofSize: 11, weight: isActive ? .semibold : .regular)
            let sz = ChartTheme.textSize(label, font: f)
            ChartTheme.drawText(
                label,
                at: CGPoint(x: r.minX + (r.width - sz.width) / 2, y: r.minY + (r.height - sz.height) / 2),
                font: f,
                color: isActive ? .labelColor : .secondaryLabelColor
            )
            mx += mw + 2
        }

        // Subtitle stats inline beside title (clipped before toggle)
        var summaryParts: [String] = ["\(model.dailyCosts.count)d", "\(QuotaFormatter.formatZAR(ui.totalHistoryUSD * fx)) total"]
        if let med = ui.medianFullDayUSD, ui.fullDayCount >= 3 {
            summaryParts.append("\(QuotaFormatter.formatZAR(med * fx))/d median")
        }
        if let proj30 = ui.projected30dUSD {
            summaryParts.append("30d proj. \(QuotaFormatter.formatZAR(proj30 * fx))")
        }
        let titleEndX = pad + ChartTheme.textSize(title, font: titleFont).width + 10
        let maxSummaryW = max(40, toggleRect.minX - titleEndX - 12)
        ChartTheme.drawTextTruncated(
            summaryParts.joined(separator: " · "),
            in: CGRect(x: titleEndX, y: 56, width: maxSummaryW, height: 14),
            font: .monospacedDigitSystemFont(ofSize: 11, weight: .regular),
            color: .secondaryLabelColor
        )

        // 2. Header Row 2: Inline Color Legend + Interaction Hint (y = 82..100)
        let hint = "⇄ Scroll / ← → days · Click bar to inspect"
        let hintFont = NSFont.systemFont(ofSize: 9.5)
        let hintW = ChartTheme.textSize(hint, font: hintFont).width
        let hintX = pad + w - hintW

        var legendItems: [(String, NSColor)] = []
        switch stackMode {
        case .byModel:
            for (idx, key) in ui.orderedModelKeys.prefix(5).enumerated() {
                legendItems.append((QuotaFormatter.shortModelName(key), ChartTheme.paletteColor(slot: idx)))
            }
            if ui.orderedModelKeys.count > 5 {
                legendItems.append(("other", ChartTheme.paletteColor(slot: 5)))
            }
        case .byCostType:
            legendItems = [
                ("Uncached Input", ChartTheme.costTypeColor(index: 0)),
                ("Cache Reads & Writes", ChartTheme.costTypeColor(index: 1)),
                ("Output & Reasoning", ChartTheme.costTypeColor(index: 2)),
            ]
        }

        let legFont = NSFont.systemFont(ofSize: 10.5)
        var lx = pad
        let legY: CGFloat = 83
        for (name, color) in legendItems {
            let itemW = 12 + ChartTheme.textSize(name, font: legFont).width
            if lx + itemW > pad + w - 10 { break }
            ChartTheme.drawSwatch(in: ctx, x: lx, y: legY + 3, size: 8, color: color)
            ChartTheme.drawText(name, at: CGPoint(x: lx + 12, y: legY), font: legFont, color: .secondaryLabelColor)
            lx += itemW + 14
        }
        if lx + 12 < hintX {
            ChartTheme.drawText(hint, at: CGPoint(x: hintX, y: legY + 1), font: hintFont, color: .tertiaryLabelColor)
        }

        // 3. Scrollable Stacked Bar Card
        let barsTop: CGFloat = 108
        let inspectorH: CGFloat = 266
        let barsCardH = max(170, bounds.height - barsTop - inspectorH - gutter - 18)
        let barsCard = CGRect(x: pad, y: barsTop, width: w, height: barsCardH)
        dailyBarsCardRect = barsCard
        ChartTheme.drawCard(in: ctx, rect: barsCard)

        let safeIdx = model.dailyCosts.isEmpty ? 0 : max(0, min(model.dailyCosts.count - 1, selectedDayIndex))
        let chartRect = CGRect(x: barsCard.minX + 6, y: barsCard.minY + 8, width: barsCard.width - 12, height: barsCard.height - 12)
        let result = Charts.drawExpandedDailyCosts(
            in: ctx,
            rect: chartRect,
            model: model,
            mode: stackMode,
            selectedDayIndex: safeIdx,
            scrollOffsetX: dailyScrollOffsetX,
            hoverPoint: hoverLocation
        )
        dailyBarsLayout = result.layout
        dailyScrollOffsetX = max(0, min(result.layout.maxScrollOffset, dailyScrollOffsetX))

        // 4. Day Inspector Panel
        let inspectorCard = CGRect(x: pad, y: barsCard.maxY + gutter, width: w, height: inspectorH)
        drawDayInspector(in: ctx, rect: inspectorCard, model: model, selectedIndex: safeIdx)
    }

    private func drawDayInspector(in ctx: CGContext, rect: CGRect, model: WindowModel, selectedIndex: Int) {
        ChartTheme.drawCard(in: ctx, rect: rect)

        guard selectedIndex >= 0, selectedIndex < model.dailyCosts.count else {
            ChartTheme.drawText("No day selected", at: CGPoint(x: rect.minX + 16, y: rect.minY + 16), font: .systemFont(ofSize: 12), color: .secondaryLabelColor)
            return
        }

        let day = model.dailyCosts[selectedIndex]
        let fx = model.insights.usdToZAR
        let orderedKeys = model.usageInsights.orderedModelKeys
        let dayCount = model.dailyCosts.count

        // --- Header Row (rect.minY + 10 .. rect.minY + 36) ---
        let hy = rect.minY + 11
        let padX: CGFloat = 14

        // Prev / Next day stepper buttons on far right
        let btnW: CGFloat = 22
        let btnH: CGFloat = 20
        let nextRect = CGRect(x: rect.maxX - padX - btnW, y: hy - 1, width: btnW, height: btnH)
        let prevRect = CGRect(x: nextRect.minX - 4 - btnW, y: hy - 1, width: btnW, height: btnH)
        prevDayButtonRect = prevRect
        nextDayButtonRect = nextRect

        drawStepperButton(in: ctx, rect: prevRect, symbol: "‹", enabled: selectedIndex > 0)
        drawStepperButton(in: ctx, rect: nextRect, symbol: "›", enabled: selectedIndex < dayCount - 1)

        // Right-aligned meta stats before steppers
        var metaParts: [String] = []
        if day.calls > 0 { metaParts.append("\(ChartTheme.formatCalls(day.calls)) calls") }
        if day.totalTokens > 0 { metaParts.append(QuotaFormatter.formatTokens(day.totalTokens)) }
        if let hit = day.cacheHitRate {
            metaParts.append("\(Int((hit * 100).rounded()))% cache hit")
        }
        let metaText = metaParts.joined(separator: " · ")
        let metaFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        let metaW = ChartTheme.textSize(metaText, font: metaFont).width
        let metaX = prevRect.minX - 10 - metaW

        // Left: Date title + Exact ZAR + USD + vs-usual badge
        let dateFmt = DateFormatter()
        dateFmt.dateFormat = "EEEE, d MMM yyyy"
        let dayTitle = day.isToday ? "Today · \(dateFmt.string(from: day.dayStart))" : dateFmt.string(from: day.dayStart)
        let titleFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
        ChartTheme.drawText(dayTitle, at: CGPoint(x: rect.minX + padX, y: hy + 1), font: titleFont, color: .labelColor)
        var cursorX = rect.minX + padX + ChartTheme.textSize(dayTitle, font: titleFont).width + 12

        let zarStr = ChartTheme.formatExactZAR(day.totalUSD * fx)
        let zarFont = NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .bold)
        ChartTheme.drawText(zarStr, at: CGPoint(x: cursorX, y: hy), font: zarFont, color: .labelColor)
        cursorX += ChartTheme.textSize(zarStr, font: zarFont).width + 6

        let usdStr = QuotaFormatter.formatUSD(day.totalUSD)
        let usdFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        ChartTheme.drawText(usdStr, at: CGPoint(x: cursorX, y: hy + 2.5), font: usdFont, color: .secondaryLabelColor)
        cursorX += ChartTheme.textSize(usdStr, font: usdFont).width + 10

        if day.isPartialFirstDay {
            let tag = "partial day"
            let f = NSFont.systemFont(ofSize: 10.5, weight: .medium)
            if cursorX + ChartTheme.textSize(tag, font: f).width + 8 < metaX {
                ChartTheme.drawText(tag, at: CGPoint(x: cursorX, y: hy + 3), font: f, color: .tertiaryLabelColor)
            }
        } else if let badge = ChartTheme.formatRatioBadge(day.vsUsualRatio) {
            let f = NSFont.systemFont(ofSize: 10.5, weight: .medium)
            if cursorX + ChartTheme.textSize(badge.0, font: f).width + 8 < metaX {
                ChartTheme.drawText(badge.0, at: CGPoint(x: cursorX, y: hy + 3), font: f, color: badge.1)
            }
        }

        if metaX > cursorX + 4 {
            ChartTheme.drawText(metaText, at: CGPoint(x: metaX, y: hy + 3), font: metaFont, color: .secondaryLabelColor)
        }

        // Divider below header
        let divY = ChartTheme.alignPixel(rect.minY + 40)
        ctx.saveGState()
        NSColor.separatorColor.withAlphaComponent(0.55).setStroke()
        ctx.setLineWidth(0.75)
        ctx.move(to: CGPoint(x: rect.minX + padX, y: divY))
        ctx.addLine(to: CGPoint(x: rect.maxX - padX, y: divY))
        ctx.strokePath()
        ctx.restoreGState()

        // --- Body Split: Left 60% Model Table | Right 40% 24h Sparkline & Cache Stats ---
        let bodyTop = rect.minY + 48
        let bodyBottom = rect.maxY - 12
        let innerW = rect.width - padX * 2
        let leftW = floor(innerW * 0.59)
        let sepX = rect.minX + padX + leftW + 12
        let rightX = sepX + 12
        let rightW = rect.maxX - padX - rightX

        // Vertical hairline divider
        ctx.saveGState()
        NSColor.separatorColor.withAlphaComponent(0.5).setStroke()
        ctx.setLineWidth(0.75)
        let vx = ChartTheme.alignPixel(sepX)
        ctx.move(to: CGPoint(x: vx, y: bodyTop))
        ctx.addLine(to: CGPoint(x: vx, y: bodyBottom))
        ctx.strokePath()
        ctx.restoreGState()

        // Left 60%: Per-Model Cost Table
        drawInspectorModelTable(
            in: ctx,
            rect: CGRect(x: rect.minX + padX, y: bodyTop, width: leftW, height: bodyBottom - bodyTop),
            day: day,
            fx: fx,
            orderedKeys: orderedKeys
        )

        // Right 40%: Selected Day's 24h Hourly Sparkline + Token / Cache Summary
        drawInspectorHourlyPanel(
            in: ctx,
            rect: CGRect(x: rightX, y: bodyTop, width: rightW, height: bodyBottom - bodyTop),
            day: day,
            fx: fx,
            orderedKeys: orderedKeys
        )
    }

    private func drawInspectorModelTable(
        in ctx: CGContext,
        rect: CGRect,
        day: DailyCostBar,
        fx: Double,
        orderedKeys: [String]
    ) {
        if day.models.isEmpty {
            ChartTheme.drawText(
                "No API usage recorded on this day.",
                at: CGPoint(x: rect.minX, y: rect.minY + 24),
                font: .systemFont(ofSize: 11.5),
                color: .tertiaryLabelColor
            )
            return
        }

        // Column stops proportioned cleanly to `rect.width`
        let colCostRight = rect.maxX
        let colTokRight = colCostRight - 72
        let colCallsRight = colTokRight - 78
        let colShareRight = colCallsRight - 56
        let colShareBarX = colShareRight - 84
        let colNameW = max(84, colShareBarX - rect.minX - 16)

        let hdrFont = NSFont.systemFont(ofSize: 9.5, weight: .medium)
        ChartTheme.drawText("Model", at: CGPoint(x: rect.minX, y: rect.minY), font: hdrFont, color: .tertiaryLabelColor)
        ChartTheme.drawText("Share", at: CGPoint(x: colShareBarX, y: rect.minY), font: hdrFont, color: .tertiaryLabelColor)
        ChartTheme.drawRightAligned("Calls", rightX: colCallsRight, y: rect.minY, font: hdrFont, color: .tertiaryLabelColor)
        ChartTheme.drawRightAligned("Tokens", rightX: colTokRight, y: rect.minY, font: hdrFont, color: .tertiaryLabelColor)
        ChartTheme.drawRightAligned("Cost", rightX: colCostRight, y: rect.minY, font: hdrFont, color: .tertiaryLabelColor)

        // Aggregate beyond 6 models into "other" if needed
        struct TableRow {
            let name: String
            let color: NSColor
            let costUSD: Double?
            let calls: Int32
            let tokens: Int64
        }
        var rows: [TableRow] = []
        let maxRows = 6
        if day.models.count <= maxRows {
            for item in day.models {
                rows.append(TableRow(
                    name: QuotaFormatter.shortModelName(item.model),
                    color: ChartTheme.modelColor(for: item.model, orderedKeys: orderedKeys),
                    costUSD: item.costUSD,
                    calls: item.calls,
                    tokens: item.tokens
                ))
            }
        } else {
            for item in day.models.prefix(maxRows - 1) {
                rows.append(TableRow(
                    name: QuotaFormatter.shortModelName(item.model),
                    color: ChartTheme.modelColor(for: item.model, orderedKeys: orderedKeys),
                    costUSD: item.costUSD,
                    calls: item.calls,
                    tokens: item.tokens
                ))
            }
            let tail = day.models.dropFirst(maxRows - 1)
            let tailUSD = tail.compactMap(\.costUSD).reduce(0, +)
            let hasPricedTail = tail.contains { $0.costUSD != nil }
            rows.append(TableRow(
                name: "other (\(tail.count))",
                color: ChartTheme.paletteColor(slot: 5),
                costUSD: hasPricedTail ? tailUSD : nil,
                calls: tail.reduce(0) { $0 + $1.calls },
                tokens: tail.reduce(0) { $0 + $1.tokens }
            ))
        }

        let nameFont = NSFont.systemFont(ofSize: 10.5, weight: .regular)
        let nameBoldFont = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        let numFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        let costBoldFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        let rowPitch: CGFloat = 22
        let shareBarW: CGFloat = 50

        var y = rect.minY + 19
        for (idx, row) in rows.enumerated() {
            if y + 16 > rect.maxY - 22 { break }

            ChartTheme.drawSwatch(in: ctx, x: rect.minX, y: y + 3, size: 8, color: row.color)
            ChartTheme.drawTextTruncated(
                row.name,
                in: CGRect(x: rect.minX + 12, y: y, width: colNameW, height: 14),
                font: idx == 0 ? nameBoldFont : nameFont,
                color: row.costUSD == nil ? .tertiaryLabelColor : .labelColor
            )

            // Share bar + %
            if let usd = row.costUSD, day.totalUSD > 0 {
                let frac = max(0, min(1, usd / day.totalUSD))
                let shareStr = ChartTheme.formatSharePercent(usd, total: day.totalUSD)
                ctx.saveGState()
                NSColor.labelColor.withAlphaComponent(ChartTheme.isDark ? 0.1 : 0.08).setFill()
                NSBezierPath(roundedRect: CGRect(x: colShareBarX, y: y + 4, width: shareBarW, height: 5), xRadius: 2.5, yRadius: 2.5).fill()
                row.color.withAlphaComponent(0.9).setFill()
                NSBezierPath(roundedRect: CGRect(x: colShareBarX, y: y + 4, width: max(2, shareBarW * CGFloat(frac)), height: 5), xRadius: 2.5, yRadius: 2.5).fill()
                ctx.restoreGState()

                ChartTheme.drawRightAligned(shareStr, rightX: colShareRight, y: y, font: numFont, color: .secondaryLabelColor)
            } else {
                ChartTheme.drawRightAligned("–", rightX: colShareRight, y: y, font: numFont, color: .tertiaryLabelColor)
            }

            // Calls
            ChartTheme.drawRightAligned(ChartTheme.formatCalls(row.calls), rightX: colCallsRight, y: y, font: numFont, color: .secondaryLabelColor)

            // Tokens
            ChartTheme.drawRightAligned(QuotaFormatter.formatTokens(row.tokens), rightX: colTokRight, y: y, font: numFont, color: .secondaryLabelColor)

            // Cost ZAR
            if let usd = row.costUSD {
                let costStr = QuotaFormatter.formatZAR(usd * fx)
                ChartTheme.drawRightAligned(
                    costStr,
                    rightX: colCostRight,
                    y: y,
                    font: idx == 0 ? costBoldFont : numFont,
                    color: idx == 0 ? .labelColor : .secondaryLabelColor
                )
            } else {
                ChartTheme.drawRightAligned("no price", rightX: colCostRight, y: y, font: .systemFont(ofSize: 10), color: .tertiaryLabelColor)
            }

            y += rowPitch
        }

        // Bottom cost-component breakdown summary
        if day.totalUSD > 0 {
            let inPct = Int((day.inputCostUSD / day.totalUSD * 100).rounded())
            let crPct = Int((day.cacheCostUSD / day.totalUSD * 100).rounded())
            let outPct = max(0, 100 - inPct - crPct)
            let breakdown = "Cost mix: uncached in \(inPct)% (\(QuotaFormatter.formatZAR(day.inputCostUSD * fx))) · cache \(crPct)% (\(QuotaFormatter.formatZAR(day.cacheCostUSD * fx))) · output \(outPct)% (\(QuotaFormatter.formatZAR(day.outputCostUSD * fx)))"
            ChartTheme.drawTextTruncated(
                breakdown,
                in: CGRect(x: rect.minX, y: rect.maxY - 14, width: rect.width, height: 14),
                font: .systemFont(ofSize: 9.5),
                color: .tertiaryLabelColor
            )
        }
    }

    private func drawInspectorHourlyPanel(
        in ctx: CGContext,
        rect: CGRect,
        day: DailyCostBar,
        fx: Double,
        orderedKeys: [String]
    ) {
        let hdrFont = NSFont.systemFont(ofSize: 11, weight: .semibold)
        ChartTheme.drawText("24h Hourly Spend", at: CGPoint(x: rect.minX, y: rect.minY), font: hdrFont, color: .labelColor)

        if let peakIdx = day.hourlyUSD.indices.max(by: { day.hourlyUSD[$0] < day.hourlyUSD[$1] }),
           day.hourlyUSD[peakIdx] > 0
        {
            let peakStr = String(format: "Peak %02d:00 · %@", peakIdx, QuotaFormatter.formatZAR(day.hourlyUSD[peakIdx] * fx))
            ChartTheme.drawRightAligned(
                peakStr,
                rightX: rect.maxX,
                y: rect.minY + 1,
                font: .monospacedDigitSystemFont(ofSize: 10, weight: .medium),
                color: .secondaryLabelColor
            )
        }

        let topModelColor: NSColor = if let top = day.models.first(where: { ($0.costUSD ?? 0) > 0 }) {
            ChartTheme.modelColor(for: top.model, orderedKeys: orderedKeys)
        } else {
            .controlAccentColor
        }

        let sparkRect = CGRect(x: rect.minX, y: rect.minY + 20, width: rect.width, height: 102)
        Charts.drawDayHourlySparkline(
            in: ctx,
            rect: sparkRect,
            day: day,
            fx: fx,
            accentColor: topModelColor,
            hoverPoint: hoverLocation
        )

        // Token & cache savings summary below sparkline
        var sy = sparkRect.maxY + 12
        let lblFont = NSFont.systemFont(ofSize: 10)
        let valFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)

        let promptVal = "\(QuotaFormatter.formatTokens(day.inputTokens)) in + \(QuotaFormatter.formatTokens(day.cacheReadTokens)) cached"
        drawInspectorStatRow(label: "Prompt", value: promptVal, valueColor: .secondaryLabelColor, x: rect.minX, y: sy, width: rect.width, lblFont: lblFont, valFont: valFont)
        sy += 17

        let outputVal = QuotaFormatter.formatTokens(day.outputTokens)
        drawInspectorStatRow(label: "Output", value: outputVal, valueColor: .secondaryLabelColor, x: rect.minX, y: sy, width: rect.width, lblFont: lblFont, valFont: valFont)
        sy += 17

        if day.cacheSavedUSD > 0 {
            let savedStr = "~\(QuotaFormatter.formatZAR(day.cacheSavedUSD * fx)) saved"
            let hitSuffix = day.cacheHitRate.map { " (\(Int(($0 * 100).rounded()))% hit)" } ?? ""
            drawInspectorStatRow(
                label: "Prompt cache",
                value: savedStr + hitSuffix,
                valueColor: ChartTheme.paletteColor(slot: 1),
                x: rect.minX,
                y: sy,
                width: rect.width,
                lblFont: lblFont,
                valFont: .monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
            )
        }
    }

    private func drawInspectorStatRow(
        label: String,
        value: String,
        valueColor: NSColor,
        x: CGFloat,
        y: CGFloat,
        width: CGFloat,
        lblFont: NSFont,
        valFont: NSFont
    ) {
        let lw = ChartTheme.textSize(label, font: lblFont).width
        ChartTheme.drawText(label, at: CGPoint(x: x, y: y), font: lblFont, color: .tertiaryLabelColor)
        let valX = x + lw + 8
        let valW = max(40, width - lw - 8)
        ChartTheme.drawTextTruncated(value, in: CGRect(x: valX, y: y, width: valW, height: 14), font: valFont, color: valueColor, alignment: .right)
    }

    private func drawStepperButton(in ctx: CGContext, rect: CGRect, symbol: String, enabled: Bool) {
        let isHovered = enabled && (hoverLocation.map { rect.contains($0) } ?? false)
        ctx.saveGState()
        let bg = isHovered ? ChartTheme.activeTabFill : ChartTheme.pillFill
        bg.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5).fill()
        let stroke = isHovered ? ChartTheme.activeTabBorder : ChartTheme.cardBorder
        stroke.setStroke()
        let b = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
        b.lineWidth = 0.75
        b.stroke()
        ctx.restoreGState()

        let f = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        let sz = ChartTheme.textSize(symbol, font: f)
        ChartTheme.drawText(
            symbol,
            at: CGPoint(x: rect.minX + (rect.width - sz.width) / 2, y: rect.minY + (rect.height - sz.height) / 2 - 1),
            font: f,
            color: enabled ? (isHovered ? .controlAccentColor : .labelColor) : .quaternaryLabelColor
        )
    }

    // MARK: - KPI Strip & Small Shared Drawing Helpers

    private func drawKPIStrip(x: CGFloat, y: CGFloat, colW: CGFloat, gutter: CGFloat, model: WindowModel) {
        let ins = model.insights
        let fx = ins.usdToZAR
        let now = model.generatedAt
        let prefix = ins.cost.hasUnpriced ? "≥" : ""

        // KPI 1: Weekly left
        let weeklyLeftStr = model.snapshot?.geminiWeekly.map { "\(Int($0.remainingPercent.rounded()))%" } ?? "–"
        let burnSub: String = if let cur = model.currentDailyBurnPct, let typ = model.typicalDailyBurnPct {
            String(format: "%.1f%%/d vs %.1f%% usual", cur, typ)
        } else {
            "Gemini weekly"
        }
        drawKPI(
            x: x, y: y, maxW: colW - 4,
            value: weeklyLeftStr,
            valueColor: (model.snapshot?.geminiWeekly?.remainingPercent ?? 100) <= 0 ? .systemRed : .labelColor,
            caption1: "weekly left",
            caption2: burnSub
        )

        // KPI 2: Forecast at reset / run-out
        let k2Value: String
        let k2Color: NSColor
        let k2Cap1: String
        let k2Cap2: String
        if let f = ins.forecast {
            if let runOut = f.runOut.central {
                k2Value = "~\(QuotaFormatter.shortDayTime(runOut, now: now))"
                k2Color = .systemOrange
                k2Cap1 = "projected run-out"
                if let e = f.runOut.early {
                    let lateStr = f.runOut.late.map { QuotaFormatter.shortDayTime($0, now: now) } ?? "lasts"
                    k2Cap2 = "\(QuotaFormatter.shortDayTime(e, now: now)) – \(lateStr)"
                } else {
                    k2Cap2 = "before reset"
                }
            } else {
                let rem = f.remainingAtReset
                k2Value = "~\(Int(rem.p50.rounded()))% left"
                k2Color = .labelColor
                k2Cap1 = "at reset (\(Int(rem.p10.rounded()))–\(Int(rem.p90.rounded()))%)"
                k2Cap2 = "by \(QuotaFormatter.shortDayTime(f.reset, now: now))"
            }
        } else {
            k2Value = "–"
            k2Color = .secondaryLabelColor
            k2Cap1 = "forecast"
            k2Cap2 = "too early in cycle"
        }
        drawKPI(x: x + colW + gutter, y: y, maxW: colW - 4, value: k2Value, valueColor: k2Color, caption1: k2Cap1, caption2: k2Cap2)

        // KPI 3: Today vs usual
        let todayZAR = prefix + QuotaFormatter.formatZAR(ins.cost.todayUSD * fx)
        let (sig, sigCol) = QuotaCardView.vsUsualSignal(ins.todayVsUsual)
        let k3Cap2: String = if let vs = ins.todayVsUsual, vs.nDays >= 3 {
            "usual \(QuotaFormatter.formatZAR(vs.medianZAR)) by now"
        } else {
            QuotaFormatter.formatUSD(ins.cost.todayUSD)
        }
        drawKPI(
            x: x + (colW + gutter) * 2, y: y, maxW: colW - 4,
            value: todayZAR,
            valueColor: .labelColor,
            inlineBadge: sig.isEmpty ? nil : (sig, sigCol),
            caption1: "today",
            caption2: k3Cap2
        )

        // KPI 4: This cycle
        let cycleZAR = prefix + QuotaFormatter.formatZAR(ins.cost.cycleUSD * fx)
        drawKPI(
            x: x + (colW + gutter) * 3, y: y, maxW: colW - 4,
            value: cycleZAR,
            valueColor: .labelColor,
            caption1: "this cycle · day \(ins.cycleDay) of 7",
            caption2: "\(QuotaFormatter.formatUSD(ins.cost.cycleUSD)) API equiv."
        )
    }

    private func drawKPI(
        x: CGFloat,
        y: CGFloat,
        maxW: CGFloat,
        value: String,
        valueColor: NSColor,
        inlineBadge: (String, NSColor)? = nil,
        caption1: String,
        caption2: String
    ) {
        let valFont = NSFont.monospacedDigitSystemFont(ofSize: 21, weight: .semibold)
        let vw = ChartTheme.textSize(value, font: valFont).width
        ChartTheme.drawTextTruncated(value, in: CGRect(x: x, y: y, width: maxW, height: 25), font: valFont, color: valueColor)

        if let badge = inlineBadge {
            let bx = x + vw + 6
            let remW = maxW - vw - 6
            if remW > 24 {
                ChartTheme.drawTextTruncated(
                    badge.0,
                    in: CGRect(x: bx, y: y + 7, width: remW, height: 15),
                    font: .systemFont(ofSize: 11, weight: .medium),
                    color: badge.1
                )
            }
        }
        ChartTheme.drawTextTruncated(caption1, in: CGRect(x: x, y: y + 26, width: maxW, height: 14), font: .systemFont(ofSize: 11), color: .secondaryLabelColor)
        ChartTheme.drawTextTruncated(caption2, in: CGRect(x: x, y: y + 40, width: maxW, height: 13), font: .systemFont(ofSize: 10), color: .tertiaryLabelColor)
    }

    private func drawMiniProgressBar(
        in ctx: CGContext,
        x: CGFloat,
        y: CGFloat,
        width: CGFloat,
        height: CGFloat,
        fraction: Double,
        color: NSColor
    ) {
        ctx.saveGState()
        NSColor.labelColor.withAlphaComponent(0.12).setFill()
        NSBezierPath(roundedRect: CGRect(x: x, y: y, width: width, height: height), xRadius: height / 2, yRadius: height / 2).fill()
        color.withAlphaComponent(0.9).setFill()
        let fillW = max(2, width * CGFloat(max(0, min(1, fraction))))
        NSBezierPath(roundedRect: CGRect(x: x, y: y, width: fillW, height: height), xRadius: height / 2, yRadius: height / 2).fill()
        ctx.restoreGState()
    }

    private func drawInlineBucketRow(in ctx: CGContext, label: String, fraction: Double, x: CGFloat, y: CGFloat, width: CGFloat) {
        let pctStr = "\(Int((fraction * 100).rounded()))%"
        ChartTheme.drawTextTruncated(label, in: CGRect(x: x, y: y, width: width - 34, height: 13), font: .systemFont(ofSize: 10), color: .secondaryLabelColor)
        ChartTheme.drawRightAligned(pctStr, rightX: x + width, y: y, font: .monospacedDigitSystemFont(ofSize: 10, weight: .medium), color: .secondaryLabelColor)
        let color: NSColor = fraction <= 0 ? .systemRed : (fraction < 0.2 ? .systemOrange : .secondaryLabelColor)
        drawMiniProgressBar(in: ctx, x: x, y: y + 15, width: width, height: 4, fraction: fraction, color: color)
    }

    private func drawComparisonRow(
        label: String,
        value: String,
        valueColor: NSColor,
        x: CGFloat,
        y: CGFloat,
        width: CGFloat,
        labelFont: NSFont,
        valueFont: NSFont
    ) {
        let vw = ChartTheme.textSize(value, font: valueFont).width
        ChartTheme.drawTextTruncated(label, in: CGRect(x: x, y: y, width: max(40, width - vw - 8), height: 15), font: labelFont, color: .secondaryLabelColor)
        ChartTheme.drawRightAligned(value, rightX: x + width, y: y, font: valueFont, color: valueColor)
    }

    private static func relativeUpdatedText(from date: Date, now: Date) -> String {
        let secs = max(0, Int(now.timeIntervalSince(date)))
        if secs < 15 { return "Updated just now" }
        if secs < 60 { return "Updated \(secs)s ago" }
        let mins = secs / 60
        if mins < 60 { return "Updated \(mins)m ago" }
        return "Updated \(mins / 60)h ago"
    }
}
