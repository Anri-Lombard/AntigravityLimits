import AntigravityCore
import AppKit
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private static let statusPositionKey = "NSStatusItem Preferred Position Item-0"

    private var statusItem: NSStatusItem!
    private var menu: NSMenu!
    private var forecastWindow: ForecastWindowController?

    private let client = QuotaClient()
    private let historyStore = QuotaHistoryStore()
    private let usageScanner = LocalUsageScanner()
    private let iconImage = MenuBarIcon.makeTemplateImage(size: 15)

    private var snapshot: QuotaSnapshot?
    private var insights: MenuInsights?
    private var lastError: String?
    private var isRefreshing = false
    private var isIndexingUsage = false
    private var isSigningIn = false
    private var refreshTask: Task<Void, Never>?
    private var refreshTimer: Timer?
    private var wakeObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        // Seed far-right placement once before creating the status item; never overwrite a user's ⌘-drag.
        if UserDefaults.standard.object(forKey: Self.statusPositionKey) == nil {
            UserDefaults.standard.set(1.0, forKey: Self.statusPositionKey)
        }

        menu = NSMenu()
        menu.delegate = self
        createStatusItem()

        updateStatusBarTitle()
        refresh(force: true)

        // Coalesced 2-minute poll keeps CPU wakeups near zero.
        let timer = Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refresh(force: true)
            }
        }
        timer.tolerance = 15
        refreshTimer = timer

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refresh(force: true)
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        refreshTimer?.invalidate()
        refreshTask?.cancel()
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
    }

    private func createStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.menu = menu
        if let button = statusItem.button {
            button.image = iconImage
            button.imagePosition = .imageLeading
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        rebuildMenu()
        refresh(force: false)
    }

    func menuDidClose(_ menu: NSMenu) {
        // Release the custom card view immediately so idle memory stays minimal.
        menu.removeAllItems()
    }

    private func rebuildMenu() {
        menu.removeAllItems()

        let cardItem = NSMenuItem()
        cardItem.view = QuotaCardView(
            snapshot: snapshot,
            insights: insights,
            errorMessage: lastError,
            isRefreshing: isRefreshing
        )
        menu.addItem(cardItem)
        menu.addItem(.separator())

        let forecastItem = NSMenuItem(
            title: "Usage & Forecast…",
            action: #selector(openForecastOverview),
            keyEquivalent: "u"
        )
        forecastItem.target = self
        menu.addItem(forecastItem)

        let dailyCostsItem = NSMenuItem(
            title: "Daily Costs…",
            action: #selector(openForecastDailyCosts),
            keyEquivalent: "d"
        )
        dailyCostsItem.target = self
        menu.addItem(dailyCostsItem)
        menu.addItem(.separator())

        let refreshItem = NSMenuItem(
            title: isRefreshing ? "Refreshing…" : "Refresh Now",
            action: #selector(refreshClicked),
            keyEquivalent: "r"
        )
        refreshItem.target = self
        refreshItem.isEnabled = !isRefreshing
        menu.addItem(refreshItem)

        let loginItem = NSMenuItem(
            title: "Launch at Login",
            action: #selector(toggleLaunchAtLogin),
            keyEquivalent: ""
        )
        loginItem.target = self
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(loginItem)

        // Holding ⌥ reveals "Move to Far Right" to re-seed rightmost menu bar placement.
        let pinRightItem = NSMenuItem(
            title: "Move to Far Right",
            action: #selector(moveToFarRightClicked),
            keyEquivalent: ""
        )
        pinRightItem.target = self
        pinRightItem.isAlternate = true
        pinRightItem.keyEquivalentModifierMask = [.option]
        menu.addItem(pinRightItem)

        let signInTitle = isSigningIn
            ? "Waiting for Browser Sign-In…"
            : (snapshot == nil ? "Sign in with Google…" : "Re-sign in with Google…")
        let signInItem = NSMenuItem(
            title: signInTitle,
            action: #selector(signInClicked),
            keyEquivalent: ""
        )
        signInItem.target = self
        signInItem.isEnabled = !isSigningIn
        menu.addItem(signInItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "Quit AntigravityLimits",
            action: #selector(quitClicked),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)
    }

    private func refresh(force: Bool) {
        if !force, let fetched = snapshot?.fetchedAt, Date().timeIntervalSince(fetched) < 30 {
            return
        }
        if isRefreshing { return }
        isRefreshing = true
        let isFirstUsageIndex = (insights == nil)
        if isFirstUsageIndex { isIndexingUsage = true }

        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.isRefreshing = false
                self.isIndexingUsage = false
                self.updateStatusBarTitle()
            }

            // 1. Live quota fetch + history record.
            var fetchedSnap = self.snapshot
            do {
                let result = try await self.client.fetchSnapshot()
                fetchedSnap = result
                self.snapshot = result
                self.lastError = result.geminiWeekly == nil
                    ? "Gemini quota missing from API response (Antigravity client version may need updating)."
                    : nil
            } catch is CancellationError {
                return
            } catch {
                self.lastError = error.localizedDescription
            }

            // Paint menu bar immediately with live quota before waiting for any cold SQLite scan.
            self.updateStatusBarTitle()

            // 2. Background utility refresh of history, incremental SQLite scanner, and insights.
            let historyStore = self.historyStore
            let scanner = self.usageScanner
            let snapCopy = fetchedSnap
            let shouldUpdateWindow = (self.forecastWindow != nil)

            let computed = await Task.detached(priority: .utility) { () -> (MenuInsights, WindowModel?) in
                let now = Date()
                let pricing = PricingConfig.loadOrSeed()
                let history: QuotaHistoryData
                if let snapCopy {
                    history = await historyStore.record(snapshot: snapCopy)
                } else {
                    history = await historyStore.load()
                }
                let usage = await scanner.refresh(now: now)
                let menuIns = AnalyticsEngine.buildMenuInsights(
                    snapshot: snapCopy,
                    history: history,
                    usage: usage,
                    pricing: pricing,
                    isIndexing: false,
                    now: now
                )
                let winModel: WindowModel? = shouldUpdateWindow
                    ? AnalyticsEngine.buildWindowModel(
                        snapshot: snapCopy,
                        history: history,
                        usage: usage,
                        pricing: pricing,
                        isIndexing: false,
                        now: now
                    )
                    : nil
                return (menuIns, winModel)
            }.value

            if Task.isCancelled { return }
            self.insights = computed.0
            if let winModel = computed.1 {
                self.forecastWindow?.update(model: winModel)
            }
        }
    }

    private func updateStatusBarTitle() {
        guard let button = statusItem.button else { return }
        let display = QuotaFormatter.menuBarDisplay(snapshot: snapshot, forecast: insights?.forecast)
        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)

        let title = NSMutableAttributedString(
            string: " " + display.primaryText,
            attributes: [.font: font]
        )
        if let suffix = display.warningSuffix {
            title.append(NSAttributedString(
                string: " · " + suffix,
                attributes: [
                    .font: font,
                    .foregroundColor: NSColor.systemOrange,
                ]
            ))
        }
        button.attributedTitle = title
        button.setAccessibilityTitle(display.accessibilityText)
    }

    @objc private func openForecastOverview() {
        openForecastWindow(initialTab: .overview)
    }

    @objc private func openForecastDailyCosts() {
        openForecastWindow(initialTab: .dailyCosts)
    }

    private func openForecastWindow(initialTab: ForecastTab) {
        if let existing = forecastWindow {
            existing.selectTab(initialTab)
            existing.showWindow(nil)
            NSApp.activate(ignoringOtherApps: true)
            existing.window?.makeKeyAndOrderFront(nil)
            return
        }

        let controller = ForecastWindowController(initialTab: initialTab)
        controller.onClose = { [weak self] in
            self?.forecastWindow = nil
        }
        forecastWindow = controller
        controller.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        controller.window?.makeKeyAndOrderFront(nil)

        let historyStore = self.historyStore
        let scanner = self.usageScanner
        let snapCopy = self.snapshot
        Task.detached(priority: .userInitiated) {
            let now = Date()
            let pricing = PricingConfig.loadOrSeed()
            let history = await historyStore.load()
            let usage = await scanner.refresh(now: now)
            let model = AnalyticsEngine.buildWindowModel(
                snapshot: snapCopy,
                history: history,
                usage: usage,
                pricing: pricing,
                isIndexing: false,
                now: now
            )
            await MainActor.run { [weak self] in
                self?.insights = model.insights
                self?.forecastWindow?.update(model: model)
                self?.updateStatusBarTitle()
            }
        }
    }

    @objc private func refreshClicked() {
        refresh(force: true)
    }

    @objc private func moveToFarRightClicked() {
        // Removing clears macOS's cached position; re-seeding before recreation puts us back at the right edge.
        NSStatusBar.system.removeStatusItem(statusItem)
        UserDefaults.standard.set(1.0, forKey: Self.statusPositionKey)
        createStatusItem()
        updateStatusBarTitle()
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            lastError = "Launch at login failed: \(error.localizedDescription)"
        }
    }

    @objc private func signInClicked() {
        guard !isSigningIn else { return }
        isSigningIn = true
        Task { [weak self] in
            guard let self else { return }
            defer { self.isSigningIn = false }
            do {
                _ = try await self.client.signInInteractive { url in
                    await MainActor.run { NSWorkspace.shared.open(url) }
                }
                self.lastError = nil
                self.refresh(force: true)
            } catch {
                self.lastError = error.localizedDescription
            }
        }
    }

    @objc private func quitClicked() {
        NSApp.terminate(nil)
    }
}

@main
@MainActor
struct AntigravityLimitsMain {
    static func main() {
        let args = CommandLine.arguments
        if let idx = args.firstIndex(of: "--render-preview"), idx + 1 < args.count {
            let outDir = URL(fileURLWithPath: args[idx + 1], isDirectory: true)
            runRenderPreview(to: outDir)
            return
        }

        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }

    private static func runRenderPreview(to outputDir: URL) {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)

        // Load real cached quota history, usage cache, and pricing synchronously via a lightweight semaphore.
        let historyStore = QuotaHistoryStore()
        let usageScanner = LocalUsageScanner()
        let pricing = PricingConfig.loadOrSeed()

        let sem = DispatchSemaphore(value: 0)
        final class LoadedBox: @unchecked Sendable {
            var history = QuotaHistoryData()
            var usage = UsageCacheSnapshot()
        }
        let box = LoadedBox()
        Task.detached(priority: .userInitiated) {
            box.history = await historyStore.load()
            box.usage = await usageScanner.loadCached()
            sem.signal()
        }
        sem.wait()

        let now = Date()
        var geminiBuckets: [QuotaBucket] = []
        if let lastW = box.history.weekly.last {
            geminiBuckets.append(QuotaBucket(
                id: "gemini-weekly",
                displayName: "Weekly",
                windowKind: .weekly,
                remainingFraction: lastW.remainingPercent / 100.0,
                resetTime: lastW.resetsAt,
                description: nil
            ))
        }
        if let lastS = box.history.session.last {
            geminiBuckets.append(QuotaBucket(
                id: "gemini-5h",
                displayName: "5-hour",
                windowKind: .fiveHour,
                remainingFraction: lastS.remainingPercent / 100.0,
                resetTime: lastS.resetsAt,
                description: nil
            ))
        }
        let snapshot: QuotaSnapshot? = geminiBuckets.isEmpty
            ? nil
            : QuotaSnapshot(
                groups: [QuotaGroup(id: "gemini", displayName: "Gemini", description: nil, buckets: geminiBuckets)],
                fetchedAt: box.history.weekly.last?.capturedAt ?? now,
                accountEmail: nil
            )

        let model = AnalyticsEngine.buildWindowModel(
            snapshot: snapshot,
            history: box.history,
            usage: box.usage,
            pricing: pricing,
            isIndexing: false,
            now: now
        )

        do {
            let urls = try ForecastWindowController.renderPreviewPNGs(model: model, to: outputDir)
            for u in urls {
                print("RENDERED: \(u.path)")
            }
            exit(0)
        } catch {
            fputs("render-preview failed: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
}
