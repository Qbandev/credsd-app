import SwiftUI
import CredsdAppCore
#if canImport(AppKit)
import AppKit
#endif

#if canImport(AppKit)
/// Opens the menu-bar panel programmatically — the surface the status-item icon shows. SwiftUI's
/// `MenuBarExtra` exposes no API to open its window, so we click its status-item button directly.
/// The button is an `NSStatusBarButton` living in the app's status-bar window; `performClick`
/// toggles the panel exactly as a user click would. Used by reopen.
enum MenuBarPanel {
    /// Shows the panel and returns whether it is now (or was already) open. the earlier code
    /// checked the status-item BUTTON's window, which is the always-visible status-bar window, so it
    /// thought the panel was already open and never clicked. We instead check the panel window — a
    /// separate `MenuBarExtra` window — and only `performClick` when that panel is not visible.
    @MainActor @discardableResult
    static func present() -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        if isPanelVisible() { return true }
        guard let button = statusItemButton() else { return false }
        button.performClick(nil)
        return true
    }

    /// True when the menu-bar panel window itself is on screen (distinct from the status-bar window
    /// that merely hosts the status-item button).
    @MainActor
    static func isPanelVisible() -> Bool {
        NSApp.windows.contains { window in
            window.isVisible
                && !(window.contentView is NSStatusBarButton)
                && String(describing: type(of: window)).contains("MenuBarExtra")
        }
    }

    @MainActor
    private static func statusItemButton() -> NSStatusBarButton? {
        for window in NSApp.windows {
            if let button = window.contentView as? NSStatusBarButton { return button }
            if let button = window.contentView?.subviews.compactMap({ $0 as? NSStatusBarButton }).first {
                return button
            }
        }
        return nil
    }
}

/// The standalone discovery/review window. Its AppKit window is tagged with this
/// identifier so a reopen can detect it and bring it to the front instead of opening the panel
/// behind it. The window itself is built in the review-window work; this is the shared
/// contract both sides use.
enum StandaloneReviewWindow {
    static let identifier = "credsd-app.review"

    /// The open review/progress window, if any — the window whose identifier matches `identifier`.
    @MainActor
    static func current() -> NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue == identifier && $0.isVisible }
    }
}

/// The standalone first-run setup window. The wizard lives in its own window, not inside the
/// 380 pt panel, and its progress is kept on the model so closing the window does not lose it.
enum SetupWindow {
    static let identifier = "credsd-app.setup"

    @MainActor
    static func current() -> NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue == identifier && $0.isVisible }
    }
}

/// The resizable main window: the same content as the menu-bar panel, in a real
/// titled window that opens on a Dock-icon click, a Finder reopen, and the panel's "Open window".
enum MainWindow {
    static let identifier = "credsd-app.main"

    @MainActor
    static func current() -> NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue == identifier && $0.isVisible }
    }
}

/// Classifies the app's live windows for the Dock-icon policy: the Dock icon shows while any
/// real, titled app window (main, review, setup, Settings) is open, and hides when none are. The
/// always-present status-bar item and the transient `MenuBarExtra` popover never count.
enum DockWindowCounter {
    @MainActor
    static func openWindowCount() -> Int {
        NSApp.windows.filter { window in
            window.isVisible
                && window.styleMask.contains(.titled)
                && !(window.contentView is NSStatusBarButton)
                && !String(describing: type(of: window)).contains("MenuBarExtra")
        }.count
    }
}

/// Opens the Settings window and forces it to the front of other apps. In a menu-bar-first
/// (`.accessory`) app the system opens Settings behind the frontmost app, which is why `SettingsLink`
/// appeared to do nothing. We become a `.regular` app while Settings is open so the window
/// can own the foreground, bring it to the front explicitly, and restore the Dock policy on close.
enum SettingsPresenter {
    @MainActor
    static func open(openSettings: () -> Void) {
        Diagnostics.shared.event(.app, "settings.open", level: .notice)
        // The menu-bar panel is the key window when its Settings button is clicked; close it so the
        // Settings window is not left behind a transient panel.
        if let panelWindow = NSApp.keyWindow,
           !(panelWindow.contentView is NSStatusBarButton),
           String(describing: type(of: panelWindow)).contains("MenuBarExtra") {
            panelWindow.close()
        }
        // Settings must own the foreground in an accessory app, so show the Dock icon immediately
        // (before the window exists to be counted). Closing recomputes from the live window list.
        DockPolicy.apply(regular: true)
        openSettings()
        NSApp.activate(ignoringOtherApps: true)
        // The Settings window is created asynchronously by the Settings scene; grab it on the next
        // run-loop turn, pull it to the front, and watch for its close to restore the Dock policy.
        DispatchQueue.main.async {
            guard let settings = settingsWindow() else { return }
            settings.makeKeyAndOrderFront(nil)
            settings.orderFrontRegardless()
            observeClose(of: settings)
        }
    }

    /// open Settings from the macOS app menu's "Settings…" command (and ⌘,). A `.commands`
    /// builder has no access to the SwiftUI `openSettings` environment action, so trigger the
    /// Settings scene through the standard AppKit selector and reuse the same front-bring + Dock
    /// policy as `open(openSettings:)`, so the window comes to the front and becomes key just like
    /// the panel's Settings item does.
    @MainActor
    static func openFromMenu() {
        open {
            if #available(macOS 14, *) {
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
            } else {
                NSApp.sendAction(Selector(("showPreferencesWindow:")), to: nil, from: nil)
            }
        }
    }

    /// The Settings scene window: a titled window that can become main and is not the menu-bar panel.
    private static func settingsWindow() -> NSWindow? {
        NSApp.windows.first { window in
            window.styleMask.contains(.titled)
                && window.canBecomeMain
                && !(window.contentView is NSStatusBarButton)
        }
    }

    private static var closeObservers: [NSObjectProtocol] = []
    private static func observeClose(of window: NSWindow) {
        let token = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { _ in
            // The window is still in the list during willClose; recompute after it is removed.
            DispatchQueue.main.async { DockPolicy.refresh() }
        }
        closeObservers.append(token)
    }
}
#endif

