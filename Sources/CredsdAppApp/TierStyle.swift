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

