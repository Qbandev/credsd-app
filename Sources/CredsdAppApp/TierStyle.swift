import SwiftUI
import CredsdAppCore

/// Maps a tier color tag to a system color. green = Agent (read-only), purple = Personal (your own
/// permissions). Production is never a tier color: it is shown as a red outline plus a PRD tag.
enum TierStyle {
    static func color(_ tag: TierColorTag) -> Color {
        switch tag {
        case .green: return .green
        case .purple: return .purple
        }
    }

    static func color(for tier: CredentialTier) -> Color { color(tier.colorTag) }
}

/// The small red PRD tag shown only on production accounts.
struct ProductionTag: View {
    var body: some View {
        Text("PRD")
            .font(.caption2.weight(.bold))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Color.red.opacity(0.15), in: Capsule())
            .foregroundStyle(.red)
            .accessibilityLabel(Text("production"))
    }
}

