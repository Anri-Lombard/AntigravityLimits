import AppKit
import SwiftUI

enum AppAppearance: String, CaseIterable {
    case light, system, dark

    private static let preferenceKey = "usageAppearance"

    static var saved: Self {
        UserDefaults.standard.string(forKey: preferenceKey).flatMap(Self.init(rawValue:)) ?? .system
    }

    @MainActor
    func apply() {
        switch self {
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .system: NSApp.appearance = nil
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    @MainActor
    func choose() {
        UserDefaults.standard.set(rawValue, forKey: Self.preferenceKey)
        apply()
    }

    var title: String {
        switch self {
        case .light: "Light"
        case .system: "Follow macOS"
        case .dark: "Dark"
        }
    }

    var icon: String {
        switch self {
        case .light: "sun.max.fill"
        case .system: "circle.lefthalf.filled"
        case .dark: "moon.fill"
        }
    }
}

struct AppearanceControl: View {
    let model: Dashboard
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 1) {
            ForEach(AppAppearance.allCases, id: \.self) { choice in
                let selected = model.appearance == choice
                Button {
                    model.appearance = choice
                    choice.choose()
                } label: {
                    Image(systemName: choice.icon)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(selected ? Color.primary : Color.secondary)
                        .frame(width: 25, height: 22)
                        .background {
                            if selected {
                                Capsule().fill(scheme == .dark ? Color(white: 0.26) : .white)
                                    .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(choice.title)
                .accessibilityLabel(choice.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(.primary.opacity(scheme == .dark ? 0.075 : 0.055), in: Capsule())
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Appearance")
    }
}
