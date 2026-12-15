import AntigravityCore
import AppKit
import ServiceManagement
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private static let statusPositionKey = "NSStatusItem Preferred Position Item-0"

    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private var forecastWindow: ForecastWindowController?
    private let model = Dashboard()
    private let client = QuotaClient()
    private let codex = CodexQuotaClient()
    private let historyStore = QuotaHistoryStore()
    private let chatHistory = QuotaHistoryStore(
        fileURL: QuotaHistoryStore.appSupportDir().appendingPathComponent("codex_history.json"), seedURL: nil)
    private let creditStore = CreditStore()
    private let codexScanner = CodexActivityScanner()
    private var localCodexHistory = QuotaHistoryData()
    private var liveCodexHistory = QuotaHistoryData()
    private var localTask: Task<Void, Never>?
    private let usageScanner = LocalUsageScanner()
    private var refreshTimer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var chatTask: Task<Void, Never>?
    private var googleTask: Task<Void, Never>?
    private var tokenTask: Task<Void, Never>?
    private var analyticsTask: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        model.appearance.apply()
        if UserDefaults.standard.object(forKey: Self.statusPositionKey) == nil {
            UserDefaults.standard.set(1.0, forKey: Self.statusPositionKey)
        }
        popover.behavior = .transient
        popover.delegate = self
        createStatusItem()
        refresh(force: true)
        if CommandLine.arguments.contains("--forecast") { openForecastWindow(provider: .codex, cost: true) }
        if CommandLine.arguments.contains("--show-panel") { togglePanel() }
        let timer = Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh(force: true) }
        }
        timer.tolerance = 15
        refreshTimer = timer
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refresh(force: true) }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag && !popover.isShown { togglePanel() }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        refreshTimer?.invalidate()
        [googleTask, chatTask, tokenTask, localTask, analyticsTask].forEach { $0?.cancel() }
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
    }

    private func createStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePanel)
        updateStatusBarTitle()
    }

    @objc private func togglePanel() {
        guard let button = statusItem.button else { return }
        if popover.isShown { popover.performClose(nil); return }
        model.loginEnabled = SMAppService.mainApp.status == .enabled
        let height = min(720, (button.window?.screen?.visibleFrame.height ?? 800) - 48)
        let view = TimelineView(.periodic(from: .now, by: 30)) { [weak self, model] time in
            QuotaCardView(model: model, perform: { [weak self] in self?.perform($0) },
                          now: time.date, heightLimit: height)
        }
        let host = NSHostingController(rootView: view)
        host.sizingOptions = [.preferredContentSize, .intrinsicContentSize]
        popover.contentViewController = host
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        NSApp.activate()
        popover.contentViewController?.view.window?.makeKey()
        refresh(force: false)
        if Date().timeIntervalSince(model.tokenCheck ?? .distantPast) > 900 { fetchTokens() }
    }

    func popoverDidClose(_ notification: Notification) {
        popover.contentViewController = nil
        model.notice = nil
    }

    private func perform(_ action: MenuAction) {
        switch action {
        case let .providers(mode):
            guard mode != model.mode else { return }
            model.mode = mode
            UserDefaults.standard.set(mode.rawValue, forKey: ProviderMode.key)
            if !mode.includesChat {
                [chatTask, tokenTask, localTask].forEach { $0?.cancel() }
                localTask = nil
                model.chat = Allowance()
                model.dailyTokens = nil
                model.loadingTokens = false
                model.tokenCheck = nil
                model.creditTrend = nil
                model.chatActivity = nil
            }
            if !mode.includesGoogle {
                googleTask?.cancel()
                analyticsTask?.cancel()
                model.google = Allowance()
                model.insights = nil
                model.googleActivity = nil
            }
            if let selection = forecastWindow?.selection, mode.resolve(selection.provider) != selection.provider {
                selection.select(mode.resolve(selection.provider))
            }
            refresh(force: false)
            if mode.includesChat && model.tokenCheck == nil { fetchTokens() }
        case .refresh:
            refresh(force: true)
            if model.dailyTokens != nil { fetchTokens() }
        case .overview, .costs, .codex:
            popover.performClose(nil)
            openForecastWindow(provider: action == .codex ? .codex : .antigravity, cost: true)
        case .moveRight:
            popover.performClose(nil)
            NSStatusBar.system.removeStatusItem(statusItem)
            UserDefaults.standard.set(1.0, forKey: Self.statusPositionKey)
            createStatusItem()
        case .launchAtLogin:
            do {
                if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
                else { try SMAppService.mainApp.register() }
                model.loginEnabled = SMAppService.mainApp.status == .enabled
                model.notice = SMAppService.mainApp.status == .requiresApproval ?
                    "Allow Limits in System Settings → Login Items." : nil
            } catch { model.notice = "Unable to change login settings." }
        case .signIn: signIn()
        case .quit: NSApp.terminate(nil)
        case .settings: showSettings()
        }
    }

    private func showSettings() {
        guard let view = popover.contentViewController?.view else { return }
        let menu = NSMenu()
        func item(_ title: String, _ selector: Selector, key: String = "") -> NSMenuItem {
            let entry = menu.addItem(withTitle: title, action: selector, keyEquivalent: key)
            entry.target = self
            return entry
        }
        item("Open at login", #selector(toggleLogin)).state = model.loginEnabled ? .on : .off
        _ = item("Move to far right", #selector(moveRight))
        menu.addItem(.separator())
        if let email = model.google.snapshot?.accountEmail { menu.addItem(withTitle: email, action: nil, keyEquivalent: "") }
        if model.mode.includesGoogle {
            _ = item(model.signingIn ? "Waiting for Google…" : "Sign in with Google…", #selector(signIn))
        }
        if let email = model.chat.snapshot?.accountEmail { menu.addItem(withTitle: "Codex · " + email, action: nil, keyEquivalent: "") }
        menu.addItem(.separator())
        _ = item("Quit Limits", #selector(quit), key: "q")
        menu.popUp(positioning: nil, at: NSPoint(x: view.bounds.width - menu.size.width - 12, y: view.isFlipped ? 42 : view.bounds.height - 42), in: view)
    }

    @objc private func toggleLogin() { perform(.launchAtLogin) }
    @objc private func moveRight() { perform(.moveRight) }
    @objc private func quit() { perform(.quit) }

    private func fetchTokens() {
        guard model.mode.includesChat, !model.loadingTokens else { return }
        model.loadingTokens = true
        tokenTask = Task {
            defer { if !Task.isCancelled { model.loadingTokens = false } }
            do {
                let totals = try await codex.fetchUsage()
                guard !Task.isCancelled else { return }
                model.dailyTokens = totals
                model.tokenCheck = Date()
            } catch {
                guard !Task.isCancelled else { return }
                model.dailyTokens = nil
                model.tokenCheck = Date()
            }
        }
    }

    private func refresh(force: Bool) {
        let now = Date()
        updateStatusBarTitle()
        if model.mode.includesChat && !model.chat.refreshing && (force || model.chat.needsRefresh(at: now)) {
            updateCodexActivity()
            model.chat.refreshing = true
            chatTask = Task {
                defer { if !Task.isCancelled { model.chat.refreshing = false; updateStatusBarTitle() } }
                do {
                    let result = try await codex.fetchSnapshot()
                    guard !Task.isCancelled else { return }
                    let primary = result.groups.first?.buckets ?? []
                    if model.chat.snapshot?.accountEmail != result.accountEmail {
                        model.dailyTokens = nil
                        model.tokenCheck = nil
                    }
                    let balances = await creditStore.record(result)
                    guard !Task.isCancelled else { return }
                    model.liveCredits = balances
                    let history = await chatHistory.record(
                        weekly: primary.first { $0.windowKind == .weekly },
                        session: primary.first { $0.windowKind == .fiveHour }, at: result.fetchedAt)
                    guard !Task.isCancelled else { return }
                    model.chat.snapshot = result
                    model.chat.error = nil
                    liveCodexHistory = history
                    model.chat.history = liveCodexHistory.including(localCodexHistory)
                    model.projectChat()
                } catch {
                    guard !Task.isCancelled else { return }
                    model.chat.error = error.localizedDescription
                }
            }
        }
        guard model.mode.includesGoogle, !model.google.refreshing, !model.signingIn, force || model.google.needsRefresh(at: now) else { return }
        model.google.refreshing = true
        googleTask = Task {
            defer { if !Task.isCancelled { model.google.refreshing = false; updateStatusBarTitle() } }
            do {
                let result = try await client.fetchSnapshot()
                guard !Task.isCancelled else { return }
                model.google.snapshot = result
                model.google.error = nil
                let history = await historyStore.record(snapshot: result)
                guard !Task.isCancelled else { return }
                model.google.history = history
            } catch {
                let history = await historyStore.load()
                guard !Task.isCancelled else { return }
                model.google.error = Self.googleMessage(error)
                model.google.history = history
            }
            updateAnalytics()
        }
    }

    private static func googleMessage(_ error: Error) -> String {
        switch error {
        case QuotaError.notSignedIn, QuotaError.httpError(401, _): "Sign in to see your limits."
        case QuotaError.oauthClientUnavailable: "Google sign-in needs OAuth client settings."
        case QuotaError.loginFailed: "Google sign-in failed. Try again."
        case QuotaError.tokenRefreshFailed: "Couldn’t renew Google sign-in."
        case QuotaError.parseFailed: "Google returned no usable limits."
        case QuotaError.httpError(let code, _): "Google couldn’t load limits (\(code))."
        default: "Can’t reach Google. Try refreshing."
        }
    }

    @objc private func signIn() {
        guard !model.signingIn else { return }
        model.signingIn = true
        Task {
            await googleTask?.value
            do {
                _ = try await client.signInInteractive { url in await MainActor.run { NSWorkspace.shared.open(url) } }
                model.signingIn = false
                model.google = Allowance()
                model.insights = nil
                refresh(force: true)
            } catch {
                model.signingIn = false
                model.google.error = Self.googleMessage(error)
                updateStatusBarTitle()
            }
        }
    }

    private func updateCodexActivity() {
        guard localTask == nil else { return }
        localTask = Task { [codexScanner] in
            defer { if !Task.isCancelled { localTask = nil } }
            let now = Date()
            let (timeline, history, usage, credits) = await Task.detached(priority: .utility) {
                let result = await codexScanner.refresh(now: now)
                let timeline = await ActivityTimeline(usage: result.usage, pricing: PricingConfig.loadOrSeed().forCodex(), now: now, fiveMinutes: codexScanner.fiveMinutes, codex: true)
                return (timeline, result.history, result.usage, result.credits)
            }.value
            guard !Task.isCancelled else { return }
            model.localCredits = credits
            model.chatActivity = timeline
            localCodexHistory = history
            model.chat.history = liveCodexHistory.including(history)
            model.chatUsage = usage
            model.projectChat()
        }
    }

    private func updateAnalytics() {
        analyticsTask?.cancel()
        let snap = model.google.snapshot
        analyticsTask = Task { [usageScanner, historyStore] in
            let result = await Task.detached(priority: .utility) {
                let now = Date()
                let history = await historyStore.load()
                let usage = await usageScanner.refresh(now: now)
                let pricing = PricingConfig.loadOrSeed()
                let insights = AnalyticsEngine.buildMenuInsights(snapshot: snap, history: history, usage: usage,
                                                                pricing: pricing, isIndexing: false, now: now)
                return (insights, ActivityTimeline(usage: usage, pricing: pricing, now: now))
            }.value
            guard !Task.isCancelled else { return }
            model.insights = result.0
            model.googleActivity = result.1
            updateStatusBarTitle()
        }
    }

    private func updateStatusBarTitle() {
        guard let button = statusItem.button else { return }
        let now = Date()
        let gemini = model.google.snapshot?.geminiWeekly
        let chat = model.chat.snapshot?.groups.first?.buckets.first { $0.windowKind == .weekly }
        func reading(_ bucket: QuotaBucket?, _ source: Allowance) -> String {
            guard !source.isStale(at: now) else { return "–" }
            return bucket?.percentText(at: now) ?? "–"
        }
        let a = reading(gemini, model.google)
        let b = reading(chat, model.chat)
        let warning = !model.mode.includesGoogle || model.google.isStale(at: now) || gemini?.expired(at: now) == true ? nil :
            QuotaFormatter.menuBarDisplay(snapshot: model.google.snapshot, forecast: model.insights?.forecast).warningSuffix
        let credit = model.chat.snapshot?.credits
        var chatLabel = b
        if !model.chat.isStale(at: now), let until = model.chat.snapshot?.exhaustedUntil, until > now,
           case .balance(let value) = credit, value > 0 {
            chatLabel = CreditText.compact(value) + " cr"
        }
        button.image = MenuBarIcon.readings(google: model.mode.includesGoogle ? a : nil,
                                            chat: model.mode.includesChat ? chatLabel : nil)
        button.imagePosition = .imageLeading
        button.attributedTitle = NSAttributedString(string: warning.map { " \($0)" } ?? "",
            attributes: [.foregroundColor: NSColor.systemOrange, .font: NSFont.menuBarFont(ofSize: 12)])
        var summary = "Weekly remaining"
        if model.mode.includesGoogle { summary += "\nAntigravity \(a)" }
        if model.mode.includesChat {
            summary += "\nChatGPT \(b)"
            if let credit, !model.chat.isStale(at: now) { summary += "\nCredits · " + CreditText.balance(credit) }
        }
        if let gemini, !model.google.isStale(at: now), let pace = QuotaPace.compute(for: gemini, now: now) {
            summary += "\nGemini usage vs. even pace  \(pace.signedDeltaText)"
        }
        button.toolTip = summary
        button.setAccessibilityLabel(summary)
    }

    private func openForecastWindow(provider: UsageProvider, cost: Bool) {
        if forecastWindow == nil {
            let controller = ForecastWindowController(model: model) { [weak self] in self?.refresh(force: true) }
            controller.onClose = { [weak self] in self?.forecastWindow = nil }
            forecastWindow = controller
        }
        forecastWindow?.selection.select(model.mode.resolve(provider), cost: cost)
        forecastWindow?.showWindow(nil)
        NSApp.activate()
        forecastWindow?.window?.makeKeyAndOrderFront(nil)
    }
}

@main
@MainActor
struct LimitsMain {
    static func main() {
        let args = CommandLine.arguments
        if let idx = args.firstIndex(of: "--render-icon"), idx + 1 < args.count {
            do { try PanelPreviews.iconSet(at: URL(fileURLWithPath: args[idx + 1])) }
            catch { fputs("Icon rendering failed: \(error)\n", stderr); exit(1) }
            return
        }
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

        let live = CommandLine.arguments.contains("--live")
        let sem = DispatchSemaphore(value: 0)
        final class LoadedBox: @unchecked Sendable {
            var history = QuotaHistoryData()
            var usage = UsageCacheSnapshot()
            var google: QuotaSnapshot?
            var chat: QuotaSnapshot?
            var chatHistory = QuotaHistoryData()
            var activity: ActivityTimeline?
            var chatUsage = UsageCacheSnapshot()
            var credits = [CreditReading]()
        }
        let box = LoadedBox()
        Task.detached(priority: .userInitiated) {
            box.history = await historyStore.load()
            box.usage = await usageScanner.loadCached()
            if live {
                box.google = try? await QuotaClient().fetchSnapshot()
                box.chat = try? await CodexQuotaClient().fetchSnapshot()
                box.chatHistory = await QuotaHistoryStore(fileURL: QuotaHistoryStore.appSupportDir().appendingPathComponent("codex_history.json"), seedURL: nil).load()
            }
            let scanner = CodexActivityScanner()
            let local = await scanner.refresh()
            box.chatHistory = box.chatHistory.including(local.history)
            box.chatUsage = local.usage
            box.credits = local.credits
            box.activity = await ActivityTimeline(usage: local.usage, pricing: pricing.forCodex(), now: Date(), fiveMinutes: scanner.fiveMinutes, codex: true)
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

        let dashboard = Dashboard()
        dashboard.google.snapshot = box.google ?? snapshot
        dashboard.google.history = box.history
        dashboard.chat.snapshot = box.chat
        dashboard.chat.history = box.chatHistory
        dashboard.googleActivity = ActivityTimeline(usage: box.usage, pricing: pricing, now: now)
        dashboard.chatActivity = box.activity
        dashboard.mode = .both
        dashboard.localCredits = box.credits
        dashboard.chatUsage = box.chatUsage
        dashboard.projectChat()
        dashboard.insights = AnalyticsEngine.buildMenuInsights(snapshot: dashboard.google.snapshot, history: box.history, usage: box.usage, pricing: pricing, isIndexing: false, now: now)
        do {
            if live {
                guard box.google != nil, box.chat != nil else { throw CocoaError(.fileReadUnknown) }
                try PanelPreviews.render(dashboard, to: outputDir, now: now)
            } else {
                try PanelPreviews.examples(to: outputDir, now: now)
            }
            try PanelPreviews.renderForecast(dashboard, to: outputDir, now: now)
            if live && CommandLine.arguments.contains("--tour") {
                try PanelPreviews.tour(dashboard, to: outputDir, now: now)
            }
            exit(0)
        } catch {
            fputs("render-preview failed: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
}
