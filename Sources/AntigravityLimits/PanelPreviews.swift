import AntigravityCore
import SwiftUI

@MainActor
enum PanelPreviews {
    static func render(_ model: Dashboard, to directory: URL, now: Date, name: String = "menu") throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for scheme in [ColorScheme.light, .dark] {
            model.appearance = scheme == .dark ? .dark : .light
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
        model.mode = .both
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
                model.appearance = scheme == .dark ? .dark : .light
                for mode in ["", "-plan", "-range", "-classic"] {
                    let compact = mode == "-plan"
                    let selection = ForecastSelection()
                    selection.select(provider, cost: !compact)
                    selection.depth = mode != "-classic"
                    if compact {
                        selection.plannedRate = 20
                        selection.showCredits = false
                    }
                    if mode == "-range" { selection.previewHover = provider == .codex ? 0.45 : 0.89 }
                    let view = ForecastScreen(model: model, selection: selection, now: now, refresh: {})
                        .frame(width: compact ? 710 : 960, height: compact ? 600 : 702)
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

extension PanelPreviews {
    static func iconSet(at directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let orb = OrbitRenderer.shared?.image(.init(level: 0.43, violet: true, light: false, time: 1.1),
                                                     width: 1024, height: 1024) else { throw CocoaError(.featureUnsupported) }
        for size in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let pixels = size * scale
                let side = CGFloat(pixels)
                let rect = CGRect(x: 0, y: 0, width: side, height: side)
                let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                let outline = CGPath(roundedRect: rect.insetBy(dx: side * 0.075, dy: side * 0.075),
                                     cornerWidth: side * 0.19, cornerHeight: side * 0.19, transform: nil)
                ctx.addPath(outline)
                ctx.clip()
                ctx.setFillColor(CGColor(red: 0.046, green: 0.043, blue: 0.125, alpha: 1))
                ctx.fill(rect)
                ctx.interpolationQuality = .high
                ctx.draw(orb, in: rect.insetBy(dx: side * 0.061, dy: side * 0.061))
                let name = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
                let bitmap = NSBitmapImageRep(cgImage: ctx.makeImage()!)
                try bitmap.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent(name))
            }
        }
    }

    static func tour(_ model: Dashboard, to directory: URL, now: Date) throws {
        let selection = ForecastSelection()
        selection.select(.codex)
        let frames = directory.appendingPathComponent("frames")
        try FileManager.default.createDirectory(at: frames, withIntermediateDirectories: true)
        for index in 0..<288 {
            try autoreleasepool {
                let time = Double(index) / 24
                selection.previewHover = time < 1 || time > 11 ? nil : (time - 1) / 10
                let view = ForecastScreen(model: model, selection: selection, now: now, refresh: {})
                    .frame(width: 960, height: 702)
                    .environment(\.orbitPreviewTime, time)
                    .environment(\.colorScheme, .dark)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 1
                guard let image = renderer.cgImage,
                      let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
                else { throw CocoaError(.fileWriteUnknown) }
                try data.write(to: frames.appendingPathComponent(String(format: "%03d.png", index)))
            }
        }
    }
}
