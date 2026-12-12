import AntigravityCore
import SwiftUI

@MainActor
enum PanelPreviews {
    static func render(_ model: Dashboard, to directory: URL, now: Date, name: String = "menu") throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for scheme in [ColorScheme.light, .dark] {
            let view = QuotaCardView(model: model, perform: { _ in }, now: now, heightLimit: 720)
                .background(scheme == .dark ? Color(white: 0.13) : Color(white: 0.94))
                .environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            guard let image = renderer.cgImage, let png = NSBitmapImageRep(cgImage: image)
                .representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
            let filename = name + (scheme == .dark ? "-dark.png" : "-light.png")
            try png.write(to: directory.appendingPathComponent(filename))
        }
    }

    static func examples(to directory: URL, now: Date) throws {
        let model = Dashboard()
        func reading(_ chat: Bool, _ left: Double, _ session: Double) -> Allowance {
            let end = now.addingTimeInterval(chat ? 217200 : 145200)
            let weekly = QuotaBucket(id: chat ? "weekly" : "gemini-weekly", displayName: "Weekly", windowKind: .weekly,
                                     remainingFraction: left, resetTime: end, description: nil)
            let hour = QuotaBucket(id: chat ? "session" : "gemini-5h", displayName: "Session", windowKind: .fiveHour,
                                   remainingFraction: session, resetTime: now.addingTimeInterval(chat ? 12000 : 4200), description: nil)
            let group = QuotaGroup(id: chat ? "codex" : "gemini", displayName: chat ? "Codex" : "Gemini",
                                   description: chat ? nil : "Gemini models", buckets: chat ? [weekly] : [weekly, hour])
            var result = Allowance()
            result.snapshot = QuotaSnapshot(groups: [group], fetchedAt: now, accountEmail: nil)
            let start = end.addingTimeInterval(-604800)
            result.history.weekly = (0..<40).map { i in
                let progress = Double(i) / 40
                return QuotaHistoryEntry(capturedAt: start.addingTimeInterval(now.timeIntervalSince(start) * progress),
                                         resetsAt: end, usedPercent: (1 - left) * 100 * (progress - sin(progress * 8 * .pi) * 0.035))
            }
            return result
        }
        model.google = reading(false, 0.38, 0.62)
        model.chat = reading(true, 0.71, 0.89)
        model.insights = AnalyticsEngine.buildMenuInsights(snapshot: model.google.snapshot, history: model.google.history,
            usage: UsageCacheSnapshot(), pricing: .defaultConfig, isIndexing: false, now: now)
        try render(model, to: directory, now: now, name: "example")
        model.chat.error = "Couldn’t reach Codex. Try refreshing."
        model.google = reading(false, 0, 0.003)
        model.insights = nil
        try render(model, to: directory, now: now, name: "offline")
    }
}

extension PanelPreviews {
    static func renderForecast(_ model: Dashboard, to directory: URL, now: Date) throws {
        for provider in UsageProvider.allCases {
            for scheme in [ColorScheme.light, .dark] {
                for mode in ["", "-plan", "-range"] {
                    let compact = mode == "-plan"
                    let selection = ForecastSelection()
                    selection.select(provider, cost: !compact)
                    if compact { selection.plannedRate = 20 }
                    if mode == "-range" { selection.previewHover = provider == .codex ? 0.45 : 0.89 }
                    let view = ForecastScreen(model: model, selection: selection, now: now, refresh: {})
                        .frame(width: compact ? 710 : 812, height: compact ? 600 : 654)
                        .environment(\.colorScheme, scheme)
                    let renderer = ImageRenderer(content: view)
                    renderer.scale = 2
                    guard let image = renderer.cgImage, let png = NSBitmapImageRep(cgImage: image)
                        .representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
                    let name = provider.rawValue + mode + (scheme == .dark ? "-dark.png" : "-light.png")
                    try png.write(to: directory.appendingPathComponent(name))
                }
            }
        }
    }
}
