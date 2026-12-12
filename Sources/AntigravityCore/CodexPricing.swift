import Foundation

extension PricingConfig {
    static let codexLongContextMarker = "#codex-long-context"
    static let codexLongContextThreshold: Int64 = 272_000

    static func codexDisplayModel(_ model: String) -> String {
        model.replacingOccurrences(of: Self.codexLongContextMarker, with: "")
    }

    static func isCodexLongContext(_ model: String) -> Bool {
        model.hasSuffix(Self.codexLongContextMarker)
    }

    static func supportsCodexLongContextPricing(_ model: String) -> Bool {
        let base = codexDisplayModel(model).lowercased()
        return codexRates.contains { base == $0.prefix || base.hasPrefix($0.prefix + "-") }
    }

    // Standard text rates, 12 Dec 2026. See pricing references in README.
    private static let codexRates = [
        ModelRate(prefix: "gpt-6.2-astra", inputPerMillion: 8, outputPerMillion: 40, cacheReadPerMillion: 0.40),
        ModelRate(prefix: "gpt-6-astra", inputPerMillion: 10, outputPerMillion: 50, cacheReadPerMillion: 1),
        ModelRate(prefix: "gpt-6.3-astra", inputPerMillion: 8, outputPerMillion: 40, cacheReadPerMillion: 0.40),
        ModelRate(prefix: "gpt-5.6-terra", inputPerMillion: 2, outputPerMillion: 12, cacheReadPerMillion: 0.20),
        ModelRate(prefix: "gpt-6-luna", inputPerMillion: 0.10, outputPerMillion: 0.50, cacheReadPerMillion: 0.01),
        ModelRate(prefix: "gpt-6.2-sol", inputPerMillion: 2, outputPerMillion: 10, cacheReadPerMillion: 0.10),
        ModelRate(prefix: "gpt-6.1-terra", inputPerMillion: 1, outputPerMillion: 5, cacheReadPerMillion: 0.05),
    ]

    /// Preserve explicit model overrides in the user's pricing file.
    public func forCodex() -> PricingConfig {
        var merged = self
        for rate in Self.codexRates where !merged.models.contains(where: { $0.prefix.lowercased() == rate.prefix }) {
            merged.models.append(rate)
        }
        return merged
    }
}
