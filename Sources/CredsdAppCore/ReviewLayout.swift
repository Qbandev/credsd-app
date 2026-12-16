import Foundation

/// Sizes the scrolling lists in the "Update account list" review window. The window takes its
/// height from its content, so every list is bounded here: however many profiles discovery returns,
/// the window fits the screen and its Cancel and Add buttons stay visible.
public enum ReviewLayout {
    /// Height of one row in the new-profiles table (caption text, the tier badge, row padding and
    /// the spacing between rows), slightly generous so a short list never shows a scroll bar.
    public static let tableRowHeight = 24.0
    /// Height of one row in a collapsed-section list (caption2 text plus spacing).
    public static let sectionRowHeight = 16.0
    /// Height kept for everything around the table: title, summary, Select all, column headers,
    /// section titles, notes, the button row, padding and the window title bar.
    public static let reservedHeight = 380.0
    /// The table never shrinks below this, so a few rows stay visible on a small display.
    public static let minTableHeight = 96.0
    /// The table never grows past this, even on a tall display.
    public static let maxTableHeight = 440.0
    /// An expanded section's list scrolls past this height.
    public static let maxSectionListHeight = 160.0
    /// Height of the expanded "Show changes" diff.
    public static let diffHeight = 180.0

    /// Height for the new-profiles table: tall enough for every row up to a cap that leaves room
    /// for the rest of the window on the current screen and for any expanded sections.
    public static func tableHeight(rows: Int, visibleScreenHeight: Double?, openSectionsHeight: Double = 0) -> Double {
        let content = Double(max(rows, 0)) * tableRowHeight
        return min(content, tableCap(visibleScreenHeight: visibleScreenHeight, openSectionsHeight: openSectionsHeight))
    }

    /// The most the table may take. Without a screen (the snapshot renderer) it is the fixed maximum.
    public static func tableCap(visibleScreenHeight: Double?, openSectionsHeight: Double = 0) -> Double {
        guard let screen = visibleScreenHeight, screen > 0 else { return maxTableHeight }
        let room = screen - reservedHeight - max(openSectionsHeight, 0)
        return min(maxTableHeight, max(minTableHeight, room))
    }

    /// Height for an expanded section's list: every row up to the section cap.
    public static func sectionListHeight(rows: Int) -> Double {
        min(Double(max(rows, 0)) * sectionRowHeight, maxSectionListHeight)
    }
}
