import Foundation

/// Pure decisions about the app's window/activation behaviour, kept out of the AppKit glue so they
/// can be unit-tested (the glue itself needs a running macOS app and is covered by a manual check).
public enum WindowActivation {
    /// Whether the app should act as a `.regular` (Dock-showing) app right now. credsd-app is
    /// menu-bar-first (`.accessory`); the app shows the Dock icon while ANY app window (main window,
    /// review, setup wizard, Settings) is open, and hides it when none are. The count is the number
    /// of such windows currently open.
    public static func shouldShowInDock(openWindowCount: Int) -> Bool {
        openWindowCount > 0
    }

    /// Where reopening the app (Finder/Spotlight/Dock) lands. The setup
    /// wizard wins if it is open, then an in-flight review/progress window, otherwise the resizable
    /// main window (opened if needed). The menu-bar panel is only a fallback when the main window
    /// cannot be opened programmatically.
    public enum ReopenTarget: String, Sendable, Equatable {
        case setupWindow
        case reviewWindow
        case mainWindow
        case panel
    }

    /// Decides the reopen target from what is observable: whether the setup/review windows are open,
    /// and (when neither is) whether the main window could be shown. Pure so it is unit-tested; the
    /// AppKit glue performs the chosen action and logs it.
    public static func reopenTarget(setupWindowOpen: Bool,
                                    reviewWindowOpen: Bool,
                                    mainWindowShown: Bool) -> ReopenTarget {
        if setupWindowOpen { return .setupWindow }
        if reviewWindowOpen { return .reviewWindow }
        return mainWindowShown ? .mainWindow : .panel
    }
}
