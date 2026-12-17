import SwiftUI
import CredsdAppCore
#if canImport(AppKit)
import AppKit
#endif

/// Controls the app's activation policy. credsd-app is menu-bar-first (LSUIElement), so the app is
/// `.accessory` except while Settings is open, when it becomes `.regular` so that window can own the
/// foreground.
/// Docs: https://developer.apple.com/documentation/appkit/nsapplication/activationpolicy
enum DockPolicy {
    static func apply(regular: Bool) {
        #if canImport(AppKit)
        NSApp?.setActivationPolicy(regular ? .regular : .accessory)
        #endif
    }

    /// recompute the Dock icon from the live window list — shown while any app window (main,
    /// review, setup wizard, Settings) is open, hidden when none are.
    @MainActor static func refresh() {
        #if canImport(AppKit)
        apply(regular: WindowActivation.shouldShowInDock(openWindowCount: DockWindowCounter.openWindowCount()))
        #endif
    }
}

#if canImport(AppKit)
/// AppKit glue: applies the Dock policy at launch and opens the panel (or Settings as a last resort)
/// when the user reopens the app. The app icon is the bundled AppIcon.icns, not a runtime override.
/// Docs: https://developer.apple.com/documentation/appkit/nsapplicationdelegate/applicationshouldhandlereopen(_:hasvisiblewindows:)
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// the light periodic refresh (every 5 minutes) that keeps the menu-bar dots fresh while the
    /// app sits idle. Retained so it lives for the app's lifetime.
    private var refreshTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let loadedConfig = (try? AppConfigStore.load())?.config
        // start diagnostics (and the opt-in file log) before anything else logs, and record the
        // app start with its version so `log show` has a clear anchor for a session.
        Diagnostics.shared.configure(
            subsystem: Bundle.main.bundleIdentifier,
            fileLoggingEnabled: loadedConfig?.saveDiagnosticLog ?? false
        )
        let appVersion = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "unknown"
        Diagnostics.shared.event(.app, "app.start", fields: [.token("version", appVersion)], level: .notice)

        // resolve the login-shell PATH once, off the main actor, so the `$SHELL -l` spawn
        // never blocks the UI. Until it is cached, callers use the safe default PATH.
        // refresh ONCE at launch, after priming, so the dots are current the first
        // time the menu opens — not only after .onAppear.
        let configForLookups = loadedConfig ?? AppConfig()
        Task.detached(priority: .utility) {
            LoginShellPATH.prime()
            AppDelegate.logResolvedToolLocations(config: configForLookups)
            await MainActor.run {
                AppModel.current?.refresh()
                // self-repair first — if an earlier version left an unparseable managed
                // [default] (e.g. a line missing the credential_process key), rewrite it deactivated
                // so the AWS CLI parses the file again, with a one-line notice.
                AppModel.current?.repairManagedDefaultIfInvalid()
                // nothing is active at launch — empty any [default] a previous run left active,
                // so a fresh session starts with no AWS access until the user clicks a profile.
                AppModel.current?.deactivateActiveProfileSynchronously()
                // and sign Personal out of credsd, whether or not this app activated it: a session
                // left over from a quit that timed out, a crash or another tool is signed out too.
                AppModel.current?.signOutPersonalInBackground(reason: .launch)
                // the ONE shell probe — run once at launch, in its own task (it spawns
                // the user's login+interactive shell, re-running their rc files). It reads the
                // variables that override the active [default] in new terminals, so the panel can warn.
                AppModel.current?.probeShellProfileOverrideIfNeeded()
                // the opt-in launch update check (no-op unless the user enabled it).
                AppModel.current?.checkForUpdatesAtLaunchIfEnabled()
            }
        }
        // the app is always menu-bar-only at launch (`.accessory`); it becomes `.regular` only
        // while Settings is open.
        DockPolicy.apply(regular: false)
        // no runtime icon override — the bundled AppIcon.icns (rendered by scripts/make-icon.sh)
        // is the app icon, so Finder, Spotlight and a shown Dock icon all use the real artwork. The
        // menu-bar item keeps its template SF Symbol (set in MenuBarTitleView), which is correct for
        // the status bar.
        // a light timer, at most every 5 minutes, so idle dots do not go stale. refresh() does
        // its work off the main actor, so the timer only kicks it off.
        let timer = Timer(timeInterval: 300, repeats: true) { _ in
            Task { @MainActor in AppModel.current?.refresh() }
        }
        timer.tolerance = 60 // let the OS coalesce it; idle CPU stays near zero.
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer

        // keep the Dock icon in step with the live window list — shown while any app window is
        // open, hidden when none are. willClose fires before the window leaves the list, so recompute
        // on the next run-loop turn.
        NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in DockPolicy.refresh() }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { _ in
            DispatchQueue.main.async { DockPolicy.refresh() }
        }

        // deactivate and sign Personal out when the Mac is about to shut down or log out.
        // willPowerOff is delivered on the main queue before termination, so the synchronous write
        // (tiny file) and the capped sign-out complete first; launch is the backstop for a sign-out
        // that did not finish.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppModel.current?.signOutPersonalAtExit() }
        }

        // a Timer does not fire while the Mac is asleep, so the Personal time-box can elapse
        // during sleep without the scheduled auto-deactivate running. On wake, expire it if it is now
        // past, then refresh so the UI reflects the ended session.
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    guard let model = AppModel.current else { return }
                    if let expiry = model.personalActivationExpiry, ActivationTimeBox.hasExpired(expiry: expiry) {
                        model.expirePersonalTimeBox()
                    }
                    model.refresh()
                }
            }
        }
    }

    /// Cmd-Q, a logout, or any normal termination must leave nothing active and Personal signed out.
    /// AppKit calls this on the main thread; both steps are synchronous so they finish before the
    /// process exits (the sign-out is capped, see `PersonalTeardown.exitCap`).
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { AppModel.current?.signOutPersonalAtExit() }
    }

    // reopening the app (Finder/Spotlight/Dock icon) must bring the user back to
    // their work. A discovery/review window wins so a reopen never hides it; otherwise it shows the
    // SAME menu-bar panel the status-item icon shows. Settings is only a last resort when the panel
    // cannot be shown programmatically — reopen never opens Settings on purpose.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        let setup = SetupWindow.current()
        let review = StandaloneReviewWindow.current()
        let main = MainWindow.current()
        let openWindowByID = AppModel.current?.openWindowByID
        // The priority (discovery/review windows first, then the main window, then the panel) is the
        // one pure decision in WindowActivation.reopenTarget, so this handler only carries it out.
        // The main window counts as showable when it is already open or the SwiftUI openWindow bridge
        // can open it.
        let target = WindowActivation.reopenTarget(
            setupWindowOpen: setup != nil,
            reviewWindowOpen: review != nil,
            mainWindowShown: main != nil || openWindowByID != nil)
        switch target {
        case .setupWindow:
            if let setup { bringToFront(setup) }
        case .reviewWindow:
            if let review { bringToFront(review) }
        case .mainWindow:
            if let main {
                bringToFront(main)
            } else if let openWindowByID {
                NSApp.activate(ignoringOtherApps: true)
                openWindowByID(MainWindow.identifier)
            }
        case .panel:
            // Fallback only if the SwiftUI openWindow bridge is not wired yet: show the panel.
            _ = MenuBarPanel.present()
        }
        DockPolicy.refresh()
        Diagnostics.shared.event(.app, "app.reopen", fields: [.enumValue("target", target)], level: .notice)
        return true
    }

    private func bringToFront(_ window: NSWindow) {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    /// log where creds and aws actually resolved (picked source and path, and how many
    /// candidates were rejected) once at launch, off the main actor, so the Unified Log shows the
    /// same facts `credsd-app doctor` prints.
    static func logResolvedToolLocations(config: AppConfig) {
        let creds = ExecutableLocator.lookupCreds(
            configuredPath: config.credsBinaryPath,
            loginShellPATH: LoginShellPATH.cachedOrDefault(),
            home: FileManager.default.homeDirectoryForCurrentUser.path
        )
        Diagnostics.shared.event(.app, "creds.lookup.result", fields: [
            .token("picked", creds.picked?.source.rawValue ?? "none"),
            .path("path", creds.path ?? "none"),
            .count("rejected", creds.candidates.filter { !$0.acceptable }.count),
        ], level: .notice)
        let aws = ExecutableLocator.lookupAws(
            configuredPath: config.awsBinaryPath,
            loginShellPATH: LoginShellPATH.cachedOrDefault()
        )
        Diagnostics.shared.event(.app, "aws.lookup.result", fields: [
            .token("picked", aws.picked?.source.rawValue ?? "none"),
            .path("path", aws.path ?? "none"),
            .count("rejected", aws.rejected.count),
        ], level: .notice)
    }
}
#endif

/// The process entry point. Normally launches the SwiftUI app; when `CREDSDAPP_RENDER_DIR` is set it
/// renders the UI screens to PNGs and exits (screen snapshots for CI review), never showing a
/// menu bar. Keeping the dispatch here means the real `App` is unchanged in the normal path.
@main
enum CredsdAppEntry {
    static func main() {
        // the headless screen renderer is a development/CI aid only, so it is compiled into DEBUG
        // builds (which render-local.sh and CI use) and left out of the release app entirely.
        #if canImport(AppKit) && DEBUG
        if ProcessInfo.processInfo.environment["CREDSDAPP_RENDER_DIR"] != nil {
            MainActor.assumeIsolated { ScreenSnapshots.run() }
            return
        }
        #endif
        CredsdAppApp.main()
    }
}

/// the menu-bar label. The status item (and so this view) is created at app launch, before
/// the panel is ever opened, so registering the Dock/Finder reopen bridge (`openWindowByID`) here
/// makes a cold-start Dock or Finder click open the main window. The old bridge lived in
/// `MainPanelView.onAppear`, which only runs after the panel's first open, so a reopen before that
/// fell back to merely presenting the panel. `MainPanelView` still re-registers it, harmlessly.
private struct MenuBarLabel: View {
    @ObservedObject var model: AppModel
    #if canImport(AppKit)
    @Environment(\.openWindow) private var openWindow
    #endif
    var body: some View {
        MenuBarTitleView(model: model)
        #if canImport(AppKit)
            .onAppear { model.openWindowByID = { id in openWindow(id: id) } }
        #endif
    }
}

/// The app itself: a menu-bar MenuBarExtra panel plus a Settings window. No main window. The app is
/// `.accessory` (menu-bar-only) and becomes `.regular` only while Settings is open (see `DockPolicy`).
struct CredsdAppApp: App {
    @StateObject private var model = AppModel()
    #if canImport(AppKit)
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #endif

    var body: some Scene {
        MenuBarExtra {
            MainPanelView()
                .environmentObject(model)
                .onAppear { model.refresh() }
        } label: {
            MenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.window)
        #if canImport(AppKit)
        // route the macOS menu "Settings…" command (and ⌘,) through SettingsPresenter, so the
        // Settings window comes to the front and becomes key in this `.accessory` app — the default
        // command opens it behind the frontmost app.
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button(UIText.Footer.settings) { SettingsPresenter.openFromMenu() }
                    .keyboardShortcut(",", modifiers: .command)
            }
        }
        #endif

        Settings {
            SettingsView()
                .environmentObject(model)
                .frame(width: 580, height: 560)
                .onAppear { model.refresh() }
        }

        #if canImport(AppKit)
        // the resizable main window — the same content as the menu-bar panel, in
        // a real titled window. SwiftUI persists its frame across launches by the scene id.
        Window(UIText.Window.mainTitle, id: MainWindow.identifier) {
            MainWindowView()
                .environmentObject(model)
                .onAppear { model.refresh() }
        }
        .defaultSize(width: 900, height: 640)
        .windowResizability(.contentMinSize)

        // the standalone "Update account list" review window. It is opened on demand
        // from the panel and survives the panel closing, so discovery progress and review stay put.
        Window(UIText.Review.title, id: StandaloneReviewWindow.identifier) {
            ReviewWindowView()
                .environmentObject(model)
        }
        .windowResizability(.contentSize)

        // the first-run wizard in its own window (not inside the menu-bar panel), so it is
        // not dismissed when the panel closes and its state (kept on the model) survives a reopen.
        Window(UIText.Wizard.welcome, id: SetupWindow.identifier) {
            SetupWindowView()
                .environmentObject(model)
        }
        .windowResizability(.contentSize)
        #endif
    }
}
