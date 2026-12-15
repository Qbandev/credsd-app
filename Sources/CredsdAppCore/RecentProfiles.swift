import Foundation

/// The "Recent" list: the profile names the user most recently copied, most-recent
/// first, de-duplicated, capped at `limit`, stored on this Mac only. Pure so the cap and de-dupe are
/// unit-tested. The list is hidden while the user is searching (that is a view concern, tested in
/// `PanelState`).
public enum RecentProfiles {
    public static let limit = 5

    /// Records `name` as the most recent copy: moves it to the front, removes any earlier copy, and
    /// trims to `limit`. An empty name is ignored (never stored).
    public static func record(_ name: String, into list: [String], limit: Int = limit) -> [String] {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return list }
        var result = list.filter { $0 != trimmed }
        result.insert(trimmed, at: 0)
        return Array(result.prefix(max(0, limit)))
    }

    /// The recent names that still exist as profiles, in recent order. Drops names no longer present
    /// (a removed profile should not linger in Recent), so the panel never shows a dead row.
    public static func present(_ list: [String], existingProfileNames: Set<String>) -> [String] {
        list.filter { existingProfileNames.contains($0) }
    }
}
