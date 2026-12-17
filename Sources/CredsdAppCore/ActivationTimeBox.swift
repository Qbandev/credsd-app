import Foundation

/// A signed-in Personal session is time-boxed. After the chosen duration the app deactivates
/// `[default]` when it holds Personal, signs Personal out of credsd and notifies, so an operator
/// session is never left live indefinitely. The Agent tier has no time limit. This is deliberately one constant (the default) and one small set of options, so the
/// policy is easy to change or remove.
///
/// Pure value type — the chosen duration, the remaining-time text, and whether a session has
/// expired are all computed here and unit-tested; the app only schedules a timer and shows the text.
public enum ActivationTimeBox {
    /// The Personal time-box options offered in Settings. `oneHour` is the default.
    public enum Duration: String, Codable, Sendable, Equatable, CaseIterable {
        case fifteenMinutes
        case oneHour
        case fourHours

        /// The single default used when the user has not chosen otherwise.
        public static let `default`: Duration = .oneHour

        public var seconds: TimeInterval {
            switch self {
            case .fifteenMinutes: return 15 * 60
            case .oneHour: return 60 * 60
            case .fourHours: return 4 * 60 * 60
            }
        }

        public var label: String {
            switch self {
            case .fifteenMinutes: return "15 minutes"
            case .oneHour: return "1 hour"
            case .fourHours: return "4 hours"
            }
        }
    }

    /// The moment a Personal session first seen signed in at `start` expires.
    public static func expiry(start: Date, duration: Duration) -> Date {
        start.addingTimeInterval(duration.seconds)
    }

    /// Whether an activation that expires at `expiry` has expired by `now`.
    public static func hasExpired(expiry: Date, now: Date = Date()) -> Bool {
        now >= expiry
    }

    /// A short remaining-time string for the Personal card, e.g. "59m left", "3h 59m left", "expired".
    /// Rounds up to the next whole minute so a fresh 1-hour box reads "1h 0m left", not "59m".
    public static func remainingDescription(expiry: Date, now: Date = Date()) -> String {
        let remaining = expiry.timeIntervalSince(now)
        guard remaining > 0 else { return "expired" }
        let totalMinutes = Int(ceil(remaining / 60))
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        return hours > 0 ? "\(hours)h \(minutes)m left" : "\(minutes)m left"
    }
}
