import SwiftUI

extension EnvironmentValues {
    @Entry var orbitPreviewTime: Double = 0.42
}

struct OrbGauge: View {
    @Environment(\.orbitPreviewTime) private var previewTime
    let palette: UsagePalette
    let amount: Double
    let caption: String
    let motion: Bool
    var customText: String? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tilt = CGSize.zero
    @State private var rotation = 0.0
    @GestureState private var drag = CGSize.zero
    private var text: String {
        if let customText { return customText }
        if amount > 0 && amount < 1 { return "<1%" }
        if amount > 99 && amount < 100 { return ">99%" }
        return "\(Int(amount.rounded()))%"
    }

    var body: some View {
        GeometryReader { geo in
            let diameter = min(geo.size.width / 1.62, geo.size.height / 1.18)
            let moving = motion && !reduceMotion
            let scene = OrbitFrame(level: amount / 100, violet: palette.provider == .antigravity,
                                   light: !palette.dark, yaw: rotation + tilt.width + drag.width / 54,
                                   pitch: min(1, max(-1, tilt.height - drag.height / 110)), time: previewTime)
            ZStack {
                if OrbitRenderer.shared == nil {
                    Circle().trim(from: 0, to: amount / 100)
                        .stroke(palette.tint, style: .init(lineWidth: 7, lineCap: .round))
                        .rotationEffect(.degrees(-90)).frame(width: diameter, height: diameter)
                } else if CommandLine.arguments.contains("--render-preview"),
                          let image = OrbitRenderer.shared?.image(scene, width: Int(geo.size.width * 2), height: Int(geo.size.height * 2)) {
                    Image(decorative: image, scale: 2).resizable()
                } else {
                    OrbitSurface(frame: scene, moving: moving).allowsHitTesting(false)
                }
                VStack(spacing: 1) {
                    Text(text).font(.system(size: min(56, diameter * 0.228), weight: .semibold, design: .rounded))
                        .monospacedDigit().tracking(-1.1).lineLimit(1).minimumScaleFactor(0.48)
                    Text(caption).font(.system(size: min(14, diameter * 0.077), weight: .medium))
                        .lineLimit(1).minimumScaleFactor(0.82)
                }
                .foregroundStyle(palette.dark ? Color.white : Color(red: 0.04, green: 0.09, blue: 0.18))
                .shadow(color: palette.dark ? .black.opacity(0.8) : .white.opacity(0.95), radius: 5, y: 1)
                .frame(width: diameter * 0.80, height: diameter * 0.68)
                .background(RadialGradient(colors: [palette.dark ? .black.opacity(0.44) : .white.opacity(0.58), .clear],
                                           center: .center, startRadius: 0, endRadius: diameter * 0.36))
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case let .active(p) = phase, moving {
                    tilt = CGSize(width: (p.x / max(1, geo.size.width) - 0.5) * 0.93,
                                  height: (0.5 - p.y / max(1, geo.size.height)) * 0.95)
                } else { tilt = .zero }
            }
            .gesture(DragGesture(minimumDistance: 1)
                .updating($drag) { event, value, _ in value = event.translation }
                .onEnded { rotation += $0.translation.width / 54 })
            .help("Drag to turn the rings. Move across the forecast to see the level change.")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(text) \(caption)")
        }
    }
}
