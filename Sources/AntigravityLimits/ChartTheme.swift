import AntigravityCore
import SwiftUI

enum UsageProvider: String, CaseIterable, Identifiable {
    case antigravity = "Antigravity"
    case codex = "ChatGPT"
    var id: Self { self }

    @MainActor var icon: NSImage {
        self == .codex ? MenuBarIcon.chatGPT : MenuBarIcon.makeTemplateImage(size: 20)
    }

    func tint(_ scheme: ColorScheme) -> Color {
        switch (self, scheme) {
        case (.antigravity, .dark): Color(red: 0.65, green: 0.64, blue: 1)
        case (.antigravity, _): Color(red: 0.31, green: 0.27, blue: 0.83)
        case (.codex, .dark): Color(red: 0.25, green: 0.86, blue: 0.73)
        case (.codex, _): Color(red: 0.00, green: 0.48, blue: 0.41)
        }
    }
}

struct UsagePalette {
    let scheme: ColorScheme
    let provider: UsageProvider
    var depth = false
    var tint: Color { provider.tint(scheme) }
    var dark: Bool { scheme == .dark }
    var background: Color {
        if depth { return dark ? Color(red: 0.043, green: 0.057, blue: 0.091) : Color(red: 0.961, green: 0.972, blue: 0.989) }
        return dark ? Color(red: 0.105, green: 0.11, blue: 0.128) : .white
    }
    var inset: Color {
        if depth { return dark ? Color(red: 0.076, green: 0.094, blue: 0.137) : .white.opacity(0.89) }
        return dark ? Color.white.opacity(0.042) : Color(red: 0.968, green: 0.971, blue: 0.98)
    }
    var secondary: Color { dark ? Color(white: 0.73) : Color(red: 0.36, green: 0.375, blue: 0.42) }
    var rule: Color { Color.primary.opacity(dark ? 0.13 : 0.09) }
    var warning: Color { dark ? Color(red: 1, green: 0.71, blue: 0.38) : Color(red: 0.74, green: 0.29, blue: 0.03) }
}

/// A compact keyboard-accessible selector used for time ranges and providers.
struct ChoiceStrip<Option: Hashable, Item: View>: View {
    let values: [Option]
    @Binding var selected: Option
    let palette: UsagePalette
    var roomy = false
    @ViewBuilder var item: (Option) -> Item

    var body: some View {
        HStack(spacing: 1) {
            ForEach(values, id: \.self) { option in
                let chosen = option == selected
                Button { selected = option } label: {
                    item(option)
                        .font(.system(size: roomy ? 13 : 12, weight: chosen ? .semibold : .medium))
                        .foregroundStyle(chosen ? Color.primary : palette.secondary)
                        .padding(.horizontal, roomy ? 14 : 9)
                        .frame(height: roomy ? 30 : 24)
                        .background {
                            if chosen {
                                RoundedRectangle(cornerRadius: roomy ? 9 : 7, style: .continuous)
                                    .fill(palette.depth && palette.dark ? Color(red: 0.18, green: 0.21, blue: 0.27) : palette.dark ? Color(white: 0.27) : .white)
                                    .shadow(color: .black.opacity(0.10), radius: 2, y: 1)
                            }
                        }
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }
        .padding(3)
        .background(.primary.opacity(palette.dark ? 0.065 : 0.055), in: RoundedRectangle(cornerRadius: roomy ? 12 : 10))
        .fixedSize()
    }
}

enum Readout {
    static func tokens(_ count: Int64) -> String {
        QuotaFormatter.formatTokens(count).replacingOccurrences(of: " tok", with: "")
    }

    static func money(_ value: Double) -> String {
        if value > 0 && value < 0.01 { return "<R0.01" }
        return value > 0 && value < 10 ? String(format: "R%.2f", value) : QuotaFormatter.formatZAR(value)
    }

    static func value(_ amount: ActivityTotals, cost: Bool) -> String {
        if !cost { return tokens(amount.tokens.totalTokens) }
        if amount.unpriced > 0 && amount.cost == 0 { return "No price" }
        let formatted = money(amount.cost)
        return (amount.unpriced > 0 ? "≥" : "") + formatted
    }

    static func name(_ model: String) -> String {
        if model.lowercased().hasPrefix("gpt-") {
            return "GPT-" + model.dropFirst(4).replacingOccurrences(of: "-codex", with: " Codex")
        }
        return QuotaFormatter.shortModelName(model).replacingOccurrences(of: "-", with: " ").capitalized
    }

    static func clock(_ date: Date, week: Bool) -> String {
        if week { return date.formatted(.dateTime.day().month(.abbreviated).hour().minute()) }
        return date.formatted(date: .omitted, time: .shortened)
    }
}
