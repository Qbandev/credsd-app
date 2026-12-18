import SwiftUI
import CredsdAppCore
#if canImport(AppKit)
import AppKit
#endif

/// The menu bar item label: a key glyph with small dots showing which tiers are signed in.
struct MenuBarTitleView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        HStack(spacing: 5) {
            // the icon fills and takes the active tier's color when a profile is active, so the
            // menu bar shows at a glance whether new terminals have AWS access. The signed-in dots stay.
            Image(systemName: model.hasActiveProfile ? "key.horizontal.fill" : "key.horizontal")
                .imageScale(.small)
                .foregroundStyle(activeTint)
            if model.readOnlySignedIn {
                Circle().fill(TierStyle.color(for: .readOnly)).frame(width: 7, height: 7)
            }
            if model.operatorSignedIn {
                Circle().fill(TierStyle.color(for: .operator)).frame(width: 7, height: 7)
            }
        }
        .accessibilityLabel(Text("credsd-app"))
        .help(menuBarTooltip)
    }

    /// The active tier's color when a profile is active, otherwise the default template color.
    private var activeTint: AnyShapeStyle {
        guard let name = model.activeProfileName, let info = model.activeProfileInfo(for: name) else {
            return AnyShapeStyle(.primary)
        }
        return AnyShapeStyle(TierStyle.color(for: info.tier))
    }

    /// The status-item tooltip: the active profile, or that nothing is active.
    private var menuBarTooltip: String {
        guard let name = model.activeProfileName else { return UIText.ActiveProfile.menuBarTooltipNothing }
        return UIText.ActiveProfile.menuBarTooltip(name)
    }
}

/// True when the process is the headless screen renderer. SwiftUI ImageRenderer does not lay
/// out a `ScrollView`'s content, so the profile list renders itself unwrapped in that mode while the
/// real app keeps the scroll view.
enum PanelRenderMode {
    static var isSnapshot: Bool { ProcessInfo.processInfo.environment["CREDSDAPP_RENDER_DIR"] != nil }
}

/// Where the shared panel content is being shown: the compact menu-bar popover bounds the
/// profile list to a scroll area, while the resizable main window lets it fill the remaining height.
enum ProfileListLayout {
    case panel
    case window
}

/// A minimal wrapping row layout: it lays its subviews left to right and drops to a new line when the
/// next one would exceed the proposed width, so a badge row wraps inside the fixed-width panel rather
/// than forcing the panel wider (which SwiftUI would then centre and clip on both sides). It is pure
/// layout maths over plain capsule subviews, so ImageRenderer draws it (unlike the AppKit-backed
/// controls it renders as placeholders).
struct FlowLayout: Layout {
    var spacing: CGFloat = 4
    var lineSpacing: CGFloat = 4

    /// Walks the subview sizes once, wrapping at `maxWidth`, returning each subview's origin and the
    /// total bounding size. Shared by `sizeThatFits` and `placeSubviews` so they never disagree.
    private func arrange(_ sizes: [CGSize], maxWidth: CGFloat) -> (origins: [CGPoint], size: CGSize) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0
        for size in sizes {
            if x > 0, x + spacing + size.width > maxWidth {
                y += rowHeight + lineSpacing
                x = 0
                rowHeight = 0
            }
            let placeX = x == 0 ? 0 : x + spacing
            origins.append(CGPoint(x: placeX, y: y))
            x = placeX + size.width
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x)
        }
        return (origins, CGSize(width: widest, height: y + rowHeight))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let result = arrange(sizes, maxWidth: maxWidth)
        let width = maxWidth.isFinite ? min(result.size.width, maxWidth) : result.size.width
        return CGSize(width: width, height: result.size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let result = arrange(sizes, maxWidth: bounds.width)
        for (index, subview) in subviews.enumerated() {
            let origin = result.origins[index]
            subview.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y),
                          anchor: .topLeading, proposal: ProposedViewSize(sizes[index]))
        }
    }
}

/// A capsule button style that ImageRenderer can draw (the default macOS `Button` renders as an
/// opaque placeholder in ImageRenderer). Used for every tappable action in the redesigned panel so
/// the CI screen renders show the real controls.
struct PanelActionStyle: ButtonStyle {
    var tint: Color = .accentColor
    var filled: Bool = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .foregroundStyle(filled ? AnyShapeStyle(.white) : AnyShapeStyle(tint))
            .background(
                Capsule().fill(filled ? tint.opacity(configuration.isPressed ? 0.7 : 1.0)
                                      : tint.opacity(configuration.isPressed ? 0.28 : 0.15)))
    }
}

/// the single Copy-button tint used for every Copy action (Recent and the profile rows), so the
/// panel never mixes a blue Recent Copy with a green row Copy.
enum CopyStyle {
    static let tint: Color = .accentColor
}

/// A small coloured tag ("Agent", "Personal", "PRD", "hand-written").
struct PanelTag: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            // a stronger fill and a full-strength label keep tags readable (WCAG AA) in both
            // light and dark; the capsule no longer clips its text vertically.
            .background(color.opacity(0.18), in: Capsule())
            .foregroundStyle(color)
            .fixedSize()
    }
}

/// The shared content both the menu-bar panel and the resizable main window render: two tier
/// cards, an explicit new-terminal line, a search field, a Recent section, and the flat
/// one-row-per-profile list. A first-run view or an empty state replaces the list when appropriate,
/// and an error banner can sit over the list. The only difference between the two hosts is the
/// `layout` (how tall the list may grow) and whether the footer offers "Open window".
struct PanelContent: View {
    @EnvironmentObject var model: AppModel
    let layout: ProfileListLayout
    @Binding var activeGate: GateRequest?
    @Binding var editingRow: PanelProfileRow?
    let openSettings: () -> Void
    let onUpdate: (Integration) -> Void
    let openSetup: () -> Void
    /// Opens the main window, or nil when already in the main window (then the footer omits the item).
    let openMainWindow: (() -> Void)?
    @FocusState private var searchFocused: Bool

    var body: some View {
        let state = model.panelState
        VStack(alignment: .leading, spacing: 10) {
            PanelHeader()

            if let banner = state.banner {
                PanelErrorBanner(banner: banner)
            }

            if state.isFirstRun {
                PanelFirstRunPrompt(openSetup: openSetup)
            } else if state.isEmpty {
                // discovery needs a credsd sign-in, so the empty state carries the Sign in buttons
                PanelTierCards(onGate: { activeGate = $0 })
                if model.isSigningIn { PanelDeviceCodeBanner() }
                PanelEmptyState(onUpdate: onUpdate)
            } else {
                PanelTierCards(onGate: { activeGate = $0 })
                if model.isSigningIn { PanelDeviceCodeBanner() }
                PanelNonSsoNotice()
                ActiveProfileHeaderView()
                if state.showsSearchField {
                    // ⌘F focuses search; Esc clears it (handled inside PanelSearchField).
                    Button("") { searchFocused = true }
                        .keyboardShortcut("f", modifiers: .command)
                        .frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
                    PanelSearchField(text: $model.searchText, focused: $searchFocused)
                    if let summary = state.searchSummary {
                        Text(summary).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                PanelProfileList(layout: layout, onGate: { activeGate = $0 }, onEdit: { editingRow = $0 })
            }

            if let message = model.lastMessage {
                PanelToast(message: message, severity: model.lastMessageSeverity)
            }

            Divider()
            PanelFooter(openSettings: openSettings, onUpdate: onUpdate, openMainWindow: openMainWindow)
        }
    }
}

/// The redesigned menu-bar panel: the shared `PanelContent` in the compact popover size,
/// with the profile list bounded to a scroll area.
struct MainPanelView: View {
    @EnvironmentObject var model: AppModel
    @State private var activeGate: GateRequest?
    @State private var editingRow: PanelProfileRow?
    #if canImport(AppKit)
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow
    #endif

    /// The popover width and its inner content width (width minus the 12pt padding on each side).
    static let panelWidth: CGFloat = 380
    static let contentWidth: CGFloat = panelWidth - 24

    /// The popover may grow up to ~80% of the visible screen height so the account list can show many
    /// rows; the list scrolls within whatever height is left. Falls back to a fixed height off-AppKit.
    static var panelMaxHeight: CGFloat {
        #if canImport(AppKit)
        return (NSScreen.main?.visibleFrame.height ?? 900) * 0.8
        #else
        return 640
        #endif
    }

    var body: some View {
        PanelContent(layout: .panel,
                     activeGate: $activeGate,
                     editingRow: $editingRow,
                     openSettings: openSettingsAction,
                     onUpdate: startUpdate,
                     openSetup: openSetupWindow,
                     openMainWindow: openMainWindow)
            .onAppear {
                #if canImport(AppKit)
                // give AppKit reopen handling a way to open a SwiftUI Window scene by id.
                model.openWindowByID = { id in openWindow(id: id) }
                #endif
            }
            // Pin the content to the panel's inner width so no row can make it wider than the panel
            // and get centre-clipped on both sides; everything inside truncates or wraps within it.
            .frame(width: Self.contentWidth, alignment: .leading)
            .padding(12)
            .frame(width: Self.panelWidth)
            #if canImport(AppKit)
            // The MenuBarExtra window keeps its last height when the content gets shorter (for
            // example the empty state after a long list), and SwiftUI centers the content in it, which
            // leaves an empty translucent frame around the panel. Measure the content here, before the
            // height cap (a flexible frame fills whatever the window offers), and fit the window to it,
            // keeping its top edge under the menu bar.
            // (not in the headless renderer: it draws an NSViewRepresentable as an opaque placeholder)
            .background { if !PanelRenderMode.isSnapshot { GeometryReader { proxy in PanelWindowFitter(contentHeight: proxy.size.height) } } }
            #endif
            // keep the popover within a sensible height; the list scrolls inside this bound. The
            // panel may grow up to ~80% of the screen so the account list shows many rows. In a
            // headless snapshot there is no scroll view, so let the content take its natural (capped)
            // height and render top-down — SwiftUI centers an over-tall child, which would hide the
            // header — while the real popover keeps the bound.
            .frame(maxHeight: PanelRenderMode.isSnapshot ? .infinity : Self.panelMaxHeight, alignment: .top)
            .sheet(item: $activeGate) { GateSheet(request: $0) }
            .sheet(item: $model.pendingActivation) { TakeoverConfirmSheet(pending: $0).environmentObject(model) }
            .sheet(item: $editingRow) { row in
                RoleSettingsEditor(accountID: row.accountKey, role: row.roleEntry)
                    .environmentObject(model)
            }
    }

    private func openSettingsAction() {
        #if canImport(AppKit)
        SettingsPresenter.open { openSettings() }
        #endif
    }

    private func startUpdate(_ integration: Integration) {
        #if canImport(AppKit)
        openWindow(id: StandaloneReviewWindow.identifier)
        #endif
        model.runRoleRefresh(integration: integration)
    }

    private func openSetupWindow() {
        #if canImport(AppKit)
        openWindow(id: SetupWindow.identifier)
        #endif
    }

    /// the panel footer's "Open window" opens the resizable main window.
    private func openMainWindow() {
        #if canImport(AppKit)
        openWindow(id: MainWindow.identifier)
        #endif
    }
}

/// The resizable main window: the same `PanelContent`, but with the profile list
/// filling the remaining height and a minimum window size. Opened from the Dock icon, Finder reopen,
/// and the panel's "Open window".
struct MainWindowView: View {
    @EnvironmentObject var model: AppModel
    @State private var activeGate: GateRequest?
    @State private var editingRow: PanelProfileRow?
    #if canImport(AppKit)
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow
    #endif

    var body: some View {
        PanelContent(layout: .window,
                     activeGate: $activeGate,
                     editingRow: $editingRow,
                     openSettings: openSettingsAction,
                     onUpdate: startUpdate,
                     openSetup: openSetupWindow,
                     openMainWindow: nil)
            .padding(16)
            // the table needs room for six columns, so the main window opens at a generous default size.
            .frame(minWidth: 900, minHeight: 640)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .sheet(item: $activeGate) { GateSheet(request: $0) }
            .sheet(item: $model.pendingActivation) { TakeoverConfirmSheet(pending: $0).environmentObject(model) }
            .sheet(item: $editingRow) { row in
                RoleSettingsEditor(accountID: row.accountKey, role: row.roleEntry)
                    .environmentObject(model)
            }
    }

    private func openSettingsAction() {
        #if canImport(AppKit)
        SettingsPresenter.open { openSettings() }
        #endif
    }

    private func startUpdate(_ integration: Integration) {
        #if canImport(AppKit)
        openWindow(id: StandaloneReviewWindow.identifier)
        #endif
        model.runRoleRefresh(integration: integration)
    }

    private func openSetupWindow() {
        #if canImport(AppKit)
        openWindow(id: SetupWindow.identifier)
        #endif
    }
}

/// the active-profile header line. When a profile is active it reads
/// `Active: <profile> (Agent|Personal), <account>` with a Deactivate button; otherwise it states
/// plainly that nothing is active and new terminals have no AWS access. Shown in panel and window.
struct ActiveProfileHeaderView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: model.hasActiveProfile ? "checkmark.circle.fill" : "terminal")
                    .font(.caption2)
                    .foregroundStyle(model.hasActiveProfile ? AnyShapeStyle(activeTint) : AnyShapeStyle(.secondary))
                Text(model.activeProfileHeaderLine)
                    .font(.caption2)
                    .foregroundStyle(model.hasActiveProfile ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                    // Active line stays on one line with a tail ellipsis; the "Nothing is active…" line
                    // may wrap to two. The full profile name is in the tooltip.
                    .lineLimit(model.hasActiveProfile ? 1 : 2)
                    .truncationMode(.tail)
                    .help(model.activeProfileName ?? model.activeProfileHeaderLine)
                Spacer()
                if model.hasActiveProfile {
                    if PanelRenderMode.isSnapshot {
                        PanelTag(text: UIText.ActiveProfile.deactivate, color: .gray)
                    } else {
                        Button(UIText.ActiveProfile.deactivate) { model.deactivateActiveProfile() }
                            .buttonStyle(.borderless)
                            .font(.caption2)
                            .disabled(model.isBusy)
                    }
                }
            }
            if let warning = model.shellProfileOverrideWarning {
                ShellOverrideWarningView(warning: warning)
            }
        }
    }

    /// The active profile's tier color (Agent green / Personal purple), or accent when unknown.
    private var activeTint: Color {
        guard let name = model.activeProfileName, let info = model.activeProfileInfo(for: name) else { return .accentColor }
        return TierStyle.color(for: info.tier)
    }
}

/// A one-line shell-override warning: a caution icon, the generic secret-free message, and a
/// link to the README section on finding and removing the variable. Used in the Active header and the
/// takeover sheet. Snapshot-safe: ImageRenderer draws `Link` as a placeholder, so it shows a tag then.
struct ShellOverrideWarningView: View {
    let warning: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption2)
                .foregroundStyle(.orange)
            Text(warning)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if PanelRenderMode.isSnapshot {
                PanelTag(text: UIText.ActiveProfile.shellOverrideHelpLabel, color: .orange)
            } else {
                Link(UIText.ActiveProfile.shellOverrideHelpLabel, destination: HelpLinks.awsEnvVars)
                    .font(.caption2)
            }
        }
    }
}

/// the one-time confirmation before credsd-app takes over `[default]`. It explains the change
/// and shows the exact `~/.aws/config` diff, so the takeover is never silent. Confirm proceeds with
/// the activation that triggered it; Cancel changes nothing.
struct TakeoverConfirmSheet: View {
    @EnvironmentObject var model: AppModel
    let pending: PendingActivation

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(UIText.ActiveProfile.takeoverTitle, systemImage: "lock.rotation")
                .font(.headline)
            Text(UIText.ActiveProfile.takeoverBody)
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(UIText.ActiveProfile.takeoverDiffTitle).font(.caption.weight(.semibold))
            diffBox
                .frame(maxHeight: 220)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.gray.opacity(0.08)))
            if let warning = model.shellProfileOverrideWarning {
                ShellOverrideWarningView(warning: warning)
            }
            if !pending.profilesSourcingDefault.isEmpty {
                // name the profiles that source_profile = default, so the user knows they will
                // follow whatever credsd-app activates after the takeover.
                Label(UIText.ActiveProfile.sourcingDefaultWarning(pending.profilesSourcingDefault),
                      systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                if PanelRenderMode.isSnapshot {
                    // ImageRenderer draws real Buttons as a placeholder; show their capsule shapes.
                    Text(UIText.ActiveProfile.takeoverCancel).buttonStyleTag(tint: .gray)
                    Text(UIText.ActiveProfile.takeoverConfirm).buttonStyleTag(tint: .accentColor, filled: true)
                } else {
                    Button(UIText.ActiveProfile.takeoverCancel, role: .cancel) { model.cancelTakeover() }
                        .keyboardShortcut(.cancelAction)
                    Button(UIText.ActiveProfile.takeoverConfirm) { model.confirmTakeoverAndActivate() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    /// The monospaced config diff. ImageRenderer does not lay out `ScrollView` content, so in
    /// snapshot mode the diff is drawn directly; the live sheet keeps it scrollable.
    @ViewBuilder private var diffBox: some View {
        let diff = Text(pending.takeoverDiff.isEmpty ? "(no change)" : pending.takeoverDiff)
            .font(.system(.caption2, design: .monospaced))
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
        if PanelRenderMode.isSnapshot {
            diff
        } else {
            ScrollView { diff }
        }
    }
}

/// The panel's first-run state: a short welcome and a button that opens the setup window.
/// The multi-step wizard itself lives in that window, not in the panel.
private struct PanelFirstRunPrompt: View {
    let openSetup: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(UIText.Wizard.welcome, systemImage: "sparkles").font(.headline)
            Text(UIText.Wizard.checkBody).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(UIText.Wizard.Setup.title) { openSetup() }
                    .buttonStyle(PanelActionStyle(filled: true))
            }
        }
        .padding(.vertical, 4)
    }
}

/// Panel header: app name, a busy spinner, and the discovery progress with Cancel while an account
/// list update is reading roles.
private struct PanelHeader: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "key.horizontal.fill").foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text("credsd-app").font(.headline)
                Spacer()
                if let busy = model.busyMessage {
                    ProgressView().controlSize(.small)
                    Text(busy).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            if let progress = model.rolesDiscoveryProgress {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    if model.isCancellingDiscovery {
                        Text(UIText.Review.cancelling).font(.caption2).foregroundStyle(.secondary)
                    } else if progress.total > 0 {
                        Text(UIText.Review.readingRoles(done: progress.done, total: progress.total))
                            .font(.caption2).foregroundStyle(.secondary)
                    } else {
                        Text(UIText.Review.findingAccounts).font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(UIText.Review.cancel) { model.cancelDiscovery() }
                        .buttonStyle(PanelActionStyle(tint: .gray))
                        .disabled(model.isCancellingDiscovery)
                }
                .padding(8)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }
}

/// The two tier cards (Agent, Personal). Each shows the tier, its description, session state, a
/// coloured dot, and exactly one action button (Sign in / Sign out / Cancel / Sign in again).
private struct PanelTierCards: View {
    @EnvironmentObject var model: AppModel
    let onGate: (GateRequest) -> Void
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            PanelTierCard(tier: .readOnly, onGate: onGate)
            PanelTierCard(tier: .operator, onGate: onGate)
        }
    }
}

private struct PanelTierCard: View {
    @EnvironmentObject var model: AppModel
    let tier: CredentialTier
    let onGate: (GateRequest) -> Void

    var body: some View {
        let card = TierCardModel(tier: tier, state: model.tierSessionState(for: tier))
        let accent = TierStyle.color(for: tier)
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Circle().fill(dotColor(card.dot, accent: accent)).frame(width: 8, height: 8)
                Text(tier == .readOnly ? UIText.Card.agentTitle : UIText.Card.personalTitle)
                    .font(.subheadline.weight(.semibold))
            }
            Text(tier == .readOnly ? UIText.Card.agentDescription : UIText.Card.personalDescription)
                .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text(stateLine(card)).font(.caption2).foregroundStyle(.secondary)
            // with the daemon unreachable the card's real state is unknown, so a Sign in
            // button would be misleading — hide it entirely and leave "Try again" (the banner) as the
            // only action. When the daemon is reachable, show the action and honour busy.
            if !model.daemonUnreachable {
                Button(card.buttonTitle) { act(card.button) }
                    .buttonStyle(PanelActionStyle(tint: accent, filled: card.button == .signIn || card.button == .signInAgain))
                    .disabled(!card.isActionable || (model.isBusy && card.button != .cancel))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(accent.opacity(0.25)))
    }

    /// The card's state, plus the Personal session's remaining time while it is signed in.
    private func stateLine(_ card: TierCardModel) -> String {
        guard tier == .operator, let remaining = model.personalActivationRemainingLine else { return card.stateText }
        return "\(card.stateText) · \(remaining)"
    }

    private func dotColor(_ dot: TierDotColor, accent: Color) -> Color {
        switch dot {
        case .green: return .green
        case .orange: return .orange
        case .grey: return Color.gray.opacity(0.5)
        case .accent: return accent
        }
    }

    private func act(_ button: TierCardButton) {
        switch button {
        case .signIn, .signInAgain:
            if tier == .readOnly {
                let gate = Gate.requirements(for: .agentSignIn(
                    target: "all accounts", boundaryChanged: model.agentBoundaryStatus == .changed))
                onGate(GateRequest(gate: gate) { model.activateAgent(acceptBoundaryChange: model.agentBoundaryStatus == .changed) })
            } else {
                let gate = Gate.requirements(for: .operatorSignInAll(anyProduction: model.anyProductionMarked))
                onGate(GateRequest(gate: gate) { model.activatePersonal() })
            }
        case .signOut:
            tier == .readOnly ? model.signOutAgent() : model.signOutPersonal()
        case .cancel:
            model.cancelLogin()
        }
    }
}

/// One flat row per profile (tier + account + role), tagged Agent/Personal, PRD and yours. The
/// primary action copies the export line when the tier is signed in, or signs that tier in.
struct PanelProfileRow: Identifiable {
    let profileName: String
    let tier: CredentialTier
    let accountKey: String
    /// the real 12-digit account id (nil for a hand-written profile with no id), used to build
    /// the activation `credential_process` line. `accountKey` falls back to the display name; this
    /// does not, so activation never passes a display name where an account id is required.
    let accountID: String?
    let accountName: String
    let isProduction: Bool
    let isHandWritten: Bool
    let roleEntry: RoleEntry
    var id: String { profileName }
    /// every profile of this row's tier that points at the same role, when there is more than one.
    var duplicateNames: [String] {
        tier == .readOnly ? roleEntry.readOnlyDuplicateNames : roleEntry.operatorDuplicateNames
    }
    /// the region the shown profile declares (its own, else the role's), used for display and activation.
    var region: String? {
        tier == .readOnly ? roleEntry.readOnlyRegion : roleEntry.operatorRegion
    }
    var duplicateHelp: String {
        UIText.List.duplicateProfilesHelp(tierLabel: tier.displayName, names: duplicateNames, shown: profileName)
    }
}

private struct PanelProfileList: View {
    @EnvironmentObject var model: AppModel
    let layout: ProfileListLayout
    let onGate: (GateRequest) -> Void
    let onEdit: (PanelProfileRow) -> Void

    var body: some View {
        if PanelRenderMode.isSnapshot {
            listContent
        } else {
            switch layout {
            case .panel:
                // keep a minimum list height of ~6 rows so the panel never collapses to a sliver,
                // and let it take all the height the panel has left (the panel itself is capped at
                // ~80% of the screen) so many profiles are visible; the list scrolls within.
                ScrollView { listContent }.frame(minHeight: 380, maxHeight: .infinity)
            case .window:
                // A/B: fill the remaining window height.
                ScrollView { listContent }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }

    /// The recent section and flat row list. A plain VStack (not LazyVStack): the lists are bounded
    /// (tens of rows), and a lazy stack does not materialise its rows under SwiftUI ImageRenderer.
    private var listContent: some View {
        let allRows = Self.rows(from: model.filteredGroups)
        // In snapshot mode the list renders unwrapped (no ScrollView), so a high-volume fixture would
        // overflow the fixed render frame and the screenshot would show a centered mid-list crop with
        // no header. Cap the rendered rows to the first screenful so the panel/window renders from the
        // top at real dimensions; the count label still reports the true total, so the real volume and
        // the per-row layout (long-name truncation, tags) are both visible.
        // The window's table is roomier, so it renders more rows than the compact panel in a snapshot.
        let snapshotCap = layout == .window ? 14 : 7
        let rows = PanelRenderMode.isSnapshot ? Array(allRows.prefix(snapshotCap)) : allRows
        // the compact panel shows at most 3 Recent chips (noise with many profiles); the
        // roomier window keeps up to 5.
        let recentCap = layout == .panel ? 3 : 5
        let recent = model.searchText.isEmpty ? Array(model.recentProfileNames().prefix(recentCap)) : []
        return VStack(alignment: .leading, spacing: 4) {
            if !recent.isEmpty {
                Text(UIText.List.recentHeader).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(recent, id: \.self) { name in
                    HStack(spacing: 6) {
                        Image(systemName: "clock.arrow.circlepath").font(.caption2).foregroundStyle(.secondary)
                        Text(name).font(.callout).lineLimit(1).truncationMode(.middle).help(name)
                        Spacer()
                        // Recent Copy uses the same single Copy style as the row Copy below.
                        // a production Personal profile is gated (prd + Touch ID) even here.
                        Button(UIText.List.copy) {
                            gatedProfileCopy(name, model: model, onGate: onGate) { model.copyProfileForPanel(name) }
                        }
                            .buttonStyle(PanelActionStyle(tint: CopyStyle.tint))
                            .accessibilityLabel(Text(UIText.A11y.copyProfile(name)))
                    }
                    .padding(.vertical, 2)
                }
                Divider().padding(.vertical, 2)
            }
            Text(UIText.List.allAccounts(allRows.count))
                .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            // the resizable main window shows a real column table (Active, Tier, Profile, Account,
            // Role, Region) where double-click activates; the compact panel keeps the flat one-row list.
            if layout == .window {
                MainWindowProfileTable(rows: rows, onGate: onGate, onEdit: onEdit)
            } else {
                ForEach(rows) { row in
                    PanelProfileRowView(row: row, onGate: onGate, onEdit: onEdit)
                }
            }
        }
        .padding(.trailing, 2)
    }

    /// Flattens the grouped accounts into one row per profile (tier + account + role), in account
    /// then tier order (read-only before operator), which `AccountGroup`/`RoleEntry` already sort.
    static func rows(from groups: [AccountGroup]) -> [PanelProfileRow] {
        var out: [PanelProfileRow] = []
        for group in groups {
            let key = group.accountID ?? group.accountDisplayName
            for role in group.roles {
                if let name = role.readOnlyProfileName {
                    out.append(PanelProfileRow(profileName: name, tier: .readOnly, accountKey: key,
                                               accountID: group.accountID,
                                               accountName: group.accountDisplayName, isProduction: group.isProduction,
                                               isHandWritten: role.readOnlyIsHandWritten, roleEntry: role))
                }
                if let name = role.operatorProfileName {
                    out.append(PanelProfileRow(profileName: name, tier: .operator, accountKey: key,
                                               accountID: group.accountID,
                                               accountName: group.accountDisplayName, isProduction: group.isProduction,
                                               isHandWritten: role.operatorIsHandWritten, roleEntry: role))
                }
            }
        }
        return out
    }
}

/// the main window's column table (Active, Tier, Profile, Account name, Role,
/// Region) with a trailing actions menu. Double-clicking a row activates it for new terminals (or
/// deactivates the active one). Built from plain views so SwiftUI ImageRenderer draws it in the CI
/// screen renders, where a native `Table` draws only an opaque placeholder.
private struct MainWindowProfileTable: View {
    @EnvironmentObject var model: AppModel
    let rows: [PanelProfileRow]
    let onGate: (GateRequest) -> Void
    let onEdit: (PanelProfileRow) -> Void

    // One column-width definition shared by the header and every row, so they always line up. The
    // Profile column has no fixed width — it takes all the leftover space (the widest column); every
    // other column is fixed. Header and rows must apply these in the same order.
    private enum Column {
        static let active: CGFloat = 44
        static let tier: CGFloat = 72
        static let flags: CGFloat = 92
        static let account: CGFloat = 150
        static let role: CGFloat = 120
        static let region: CGFloat = 80
        static let actions: CGFloat = 28
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(UIText.List.doubleClickToActivate).font(.caption2).foregroundStyle(.secondary).padding(.bottom, 4)
            header
            Divider()
            ForEach(rows) { row in
                rowView(row)
                Divider().opacity(0.4)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            headerCell(UIText.List.columnActive, width: Column.active)
            headerCell(UIText.Review.columnTier, width: Column.tier)
            headerCell(UIText.Review.columnProfile, width: nil)
            headerCell(UIText.List.columnFlags, width: Column.flags)
            headerCell(UIText.Review.columnAccount, width: Column.account)
            headerCell(UIText.Review.columnRole, width: Column.role)
            headerCell(UIText.Review.columnRegion, width: Column.region)
            Spacer().frame(width: Column.actions)
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.secondary)
        .padding(.vertical, 4)
        .padding(.horizontal, 4)
    }

    @ViewBuilder private func headerCell(_ text: String, width: CGFloat?) -> some View {
        if let width {
            Text(text).frame(width: width, alignment: .leading)
        } else {
            Text(text).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func rowView(_ row: PanelProfileRow) -> some View {
        let isActive = model.isActiveProfile(row.profileName)
        let accent = TierStyle.color(for: row.tier)
        HStack(spacing: 8) {
            activeCell(row: row, isActive: isActive, accent: accent)
                .frame(width: Column.active, alignment: .leading)
            PanelTag(text: row.tier == .readOnly ? UIText.List.tagAgent : UIText.List.tagPersonal, color: accent)
                .fixedSize().frame(width: Column.tier, alignment: .leading)
                .help(row.tier == .readOnly ? UIText.List.tagAgentHelp : UIText.List.tagPersonalHelp)
            Text(row.profileName).font(.callout).lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(row.profileName)
            flagsCell(row).frame(width: Column.flags, alignment: .leading)
            cellText(row.accountName, width: Column.account).help(row.accountName)
            cellText(row.roleEntry.roleName, width: Column.role)
            cellText(row.region ?? "—", width: Column.region)
            actionsMenu(row).frame(width: Column.actions, alignment: .trailing)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 4)
        // the active row is highlighted with a faint wash in its tier color.
        .background { if isActive { RoundedRectangle(cornerRadius: 6).fill(accent.opacity(0.12)) } }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { toggleActive(row, isActive: isActive) }
    }

    @ViewBuilder private func activeCell(row: PanelProfileRow, isActive: Bool, accent: Color) -> some View {
        let symbol = isActive ? "checkmark.circle.fill" : "circle"
        let tint: AnyShapeStyle = isActive ? AnyShapeStyle(accent) : AnyShapeStyle(.secondary)
        if PanelRenderMode.isSnapshot {
            Image(systemName: symbol).foregroundStyle(tint)
        } else {
            Button { toggleActive(row, isActive: isActive) } label: {
                Image(systemName: symbol).foregroundStyle(tint)
            }
            .buttonStyle(.borderless)
            .disabled(model.isBusy)
            .help(isActive ? UIText.ActiveProfile.deactivate : UIText.RowMenu.activate)
        }
    }

    private func cellText(_ text: String, width: CGFloat) -> some View {
        Text(text).font(.callout).lineLimit(1).truncationMode(.tail).frame(width: width, alignment: .leading)
    }

    /// The narrow Flags column: the production/hand-written/no-Agent-twin markers moved out of the
    /// Profile column so they never crowd the profile name. PRD stays a short tag (a safety signal
    /// worth reading at a glance); hand-written and the no-Agent-twin warning are compact icons with
    /// the full explanation in their tooltip.
    @ViewBuilder private func flagsCell(_ row: PanelProfileRow) -> some View {
        HStack(spacing: 3) {
            if row.isProduction {
                PanelTag(text: UIText.List.tagProduction, color: .red).fixedSize().help(UIText.List.tagProductionHelp)
            }
            if row.isHandWritten {
                Image(systemName: "pencil").font(.caption2).foregroundStyle(.secondary)
                    .help(UIText.List.tagYoursHelp)
            }
            if row.tier == .operator, row.roleEntry.readOnlyProfileName == nil {
                Image(systemName: "exclamationmark.triangle.fill").font(.caption2).foregroundStyle(.orange)
                    .help(UIText.List.noAgentProfileHelp)
            }
            if !row.duplicateNames.isEmpty {
                Image(systemName: "square.on.square").font(.caption2).foregroundStyle(.orange)
                    .help(row.duplicateHelp)
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private func actionsMenu(_ row: PanelProfileRow) -> some View {
        if PanelRenderMode.isSnapshot {
            Image(systemName: "ellipsis.circle").foregroundStyle(.secondary)
        } else {
            Menu {
                Button(UIText.RowMenu.copyExportLine) {
                    gatedProfileCopy(row.profileName, model: model, onGate: onGate) { model.copyProfileForPanel(row.profileName) }
                }
                Button(UIText.RowMenu.copyProfileFlag) {
                    gatedProfileCopy(row.profileName, model: model, onGate: onGate) { model.copyProfileFlag(for: row.profileName) }
                }
                if model.isActiveProfile(row.profileName) {
                    Button(UIText.ActiveProfile.deactivate) { model.deactivateActiveProfile() }.disabled(model.isBusy)
                } else {
                    Button(UIText.RowMenu.activate) { activate(row) }.disabled(model.isBusy)
                }
                Button(UIText.RowMenu.renameAndRegion) { onEdit(row) }
            } label: {
                Image(systemName: "ellipsis.circle").foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel(Text(UIText.A11y.moreActions(row.profileName)))
        }
    }

    private func toggleActive(_ row: PanelProfileRow, isActive: Bool) {
        guard !model.isBusy else { return }  // the double-click has no disabled state of its own
        if isActive { model.deactivateActiveProfile() } else { activate(row) }
    }

    private func activate(_ row: PanelProfileRow) {
        model.requestActivate(profileName: row.profileName, tier: row.tier, accountID: row.accountID,
                              roleName: row.roleEntry.roleName, region: row.region,
                              accountName: row.accountName, isProduction: row.isProduction, onGate: onGate)
    }
}

/// copy a profile, but gate a production Personal profile first (typed prd + Touch ID) via
/// `operatorCopyProduction`. One helper shared by the row menu and the Recent list so no copy site
/// can put a production Personal credential line on the clipboard without the gate.
@MainActor
private func gatedProfileCopy(_ profileName: String, model: AppModel,
                              onGate: (GateRequest) -> Void, perform: @escaping () -> Void) {
    if let action = model.productionCopyGate(forProfileName: profileName) {
        onGate(GateRequest(gate: Gate.requirements(for: action), perform: perform))
    } else {
        perform()
    }
}

private struct PanelProfileRowView: View {
    @EnvironmentObject var model: AppModel
    let row: PanelProfileRow
    let onGate: (GateRequest) -> Void
    let onEdit: (PanelProfileRow) -> Void

    var body: some View {
        let state = model.tierSessionState(for: row.tier)
        let accent = TierStyle.color(for: row.tier)
        let isActive = model.isActiveProfile(row.profileName)
        HStack(alignment: .center, spacing: 8) {
            activateToggle(accent: accent, isActive: isActive)
            VStack(alignment: .leading, spacing: 3) {
                // Review: the generated profile name (account-slug + role-slug + -ro) is too long for
                // the compact panel and middle-truncated to an unreadable "acme…operator-ro". Show the
                // role on its own line (tail-truncated), the account name on its own line below it, and
                // keep the full profile name in the tooltip (and it is still what Copy/Activate use), so
                // the right action column stays aligned regardless of name length.
                Text(row.roleEntry.roleName)
                    .font(.callout)
                    .lineLimit(1).truncationMode(.tail)
                    .help(row.profileName)
                Text(row.accountName)
                    .font(.caption2).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.tail)
                    .help(row.accountName)
                // Badges wrap to as many lines as needed inside the row's width (FlowLayout), so a long
                // combination (Personal + hand-written + No Agent) can never force the row — and with
                // it the whole panel — wider than the panel and clip the content on both sides.
                // every badge carries a .help tooltip so a new user can learn what it means.
                FlowLayout(spacing: 4, lineSpacing: 3) {
                    PanelTag(text: row.tier == .readOnly ? UIText.List.tagAgent : UIText.List.tagPersonal, color: accent)
                        .help(row.tier == .readOnly ? UIText.List.tagAgentHelp : UIText.List.tagPersonalHelp)
                    if isActive {
                        // the active profile carries an "Active" badge in its tier color.
                        PanelTag(text: UIText.ActiveProfile.activeBadge, color: accent)
                            .help(UIText.ActiveProfile.activeBadge)
                    }
                    if row.isProduction {
                        PanelTag(text: UIText.List.tagProduction, color: .red)
                            .help(UIText.List.tagProductionHelp)
                    }
                    if row.isHandWritten {
                        PanelTag(text: UIText.List.tagYours, color: .gray)
                            .help(UIText.List.tagYoursHelp)
                    }
                    // a Personal row whose role has no Agent (read-only) twin is labelled, so the
                    // missing green option is explained rather than silently absent.
                    if row.tier == .operator, row.roleEntry.readOnlyProfileName == nil {
                        PanelTag(text: UIText.List.noAgentProfile, color: .orange)
                            .help(UIText.List.noAgentProfileHelp)
                    }
                    if !row.duplicateNames.isEmpty {
                        PanelTag(text: UIText.List.duplicateProfiles, color: .orange)
                            .help(row.duplicateHelp)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // the text column takes the remaining width and shrinks; it never pushes the action
            // off-screen, and the row grows to fit its two lines instead of clipping them.
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            rowPrimaryButton(state: state, accent: accent)
            if PanelRenderMode.isSnapshot {
                Image(systemName: "ellipsis.circle").foregroundStyle(.secondary)
            } else {
            Menu {
                // both copy items gate a production Personal profile (prd + Touch ID) before
                // the credential line reaches the clipboard, exactly like the row's primary Copy.
                Button(UIText.RowMenu.copyExportLine) {
                    gatedProfileCopy(row.profileName, model: model, onGate: onGate) { model.copyProfileForPanel(row.profileName) }
                }
                Button(UIText.RowMenu.copyProfileFlag) {
                    gatedProfileCopy(row.profileName, model: model, onGate: onGate) { model.copyProfileFlag(for: row.profileName) }
                }
                activateMenuItem
                Button(UIText.RowMenu.renameAndRegion) { onEdit(row) }
                productionItem
            } label: {
                Image(systemName: "ellipsis.circle").foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel(Text(UIText.A11y.moreActions(row.profileName)))
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 4)
        // the active row is highlighted with a faint wash in its tier color.
        .background {
            if isActive {
                RoundedRectangle(cornerRadius: 6).fill(accent.opacity(0.12))
            }
        }
    }

    /// the leading click-to-activate toggle — an empty circle that becomes a filled checkmark
    /// in the tier color when this profile is active. Clicking it activates (through the single gate)
    /// or, when already active, deactivates.
    @ViewBuilder private func activateToggle(accent: Color, isActive: Bool) -> some View {
        let symbol = isActive ? "checkmark.circle.fill" : "circle"
        let tint: AnyShapeStyle = isActive ? AnyShapeStyle(accent) : AnyShapeStyle(.secondary)
        if PanelRenderMode.isSnapshot {
            Image(systemName: symbol).foregroundStyle(tint)
        } else {
            Button {
                if isActive { model.deactivateActiveProfile() } else { activate() }
            } label: {
                Image(systemName: symbol).foregroundStyle(tint)
            }
            .buttonStyle(.borderless)
            .disabled(model.isBusy)
            .help(isActive ? UIText.ActiveProfile.deactivate : UIText.RowMenu.activate)
            .accessibilityLabel(Text(isActive ? UIText.ActiveProfile.deactivate : UIText.RowMenu.activate))
        }
    }

    /// Runs the activation request for this row through the model (credentials-file refusal, the
    /// single gate, and the one-time takeover confirm sheet all live there).
    private func activate() {
        model.requestActivate(profileName: row.profileName, tier: row.tier, accountID: row.accountID,
                              roleName: row.roleEntry.roleName, region: row.region,
                              accountName: row.accountName, isProduction: row.isProduction, onGate: onGate)
    }

    /// The row's single primary action. Signed in → Copy (one shared Copy style). While the tier
    /// signs in, every row shows its normal Copy, disabled, rather than a grey "Signing in…" pill —
    /// with dozens of accounts a per-row pill was noise. When the daemon's answer is
    /// unknown the row button renders visibly disabled (grey, not a filled accent) until credsd
    /// replies.
    @ViewBuilder private func rowPrimaryButton(state: TierSessionState, accent: Color) -> some View {
        switch state {
        case .signingIn:
            Button(UIText.List.copy) {}
                .buttonStyle(PanelActionStyle(tint: CopyStyle.tint))
                .disabled(true)
        case .signedIn, .expiring:
            Button(UIText.List.copy) { primary(state) }
                .buttonStyle(PanelActionStyle(tint: CopyStyle.tint))
                .disabled(model.isBusy)
        case .unknown:
            Button(UIText.List.signIn) {}
                .buttonStyle(PanelActionStyle(tint: .gray))
                .disabled(true)
        default:
            Button(UIText.List.signIn) { primary(state) }
                .buttonStyle(PanelActionStyle(tint: accent, filled: true))
                .disabled(model.isBusy)
        }
    }

    /// the menu mirror of the leading toggle — Activate this profile, or Deactivate when it is
    /// the active one.
    @ViewBuilder private var activateMenuItem: some View {
        if model.isActiveProfile(row.profileName) {
            Button(UIText.ActiveProfile.deactivate) { model.deactivateActiveProfile() }.disabled(model.isBusy)
        } else {
            Button(UIText.RowMenu.activate) { activate() }.disabled(model.isBusy)
        }
    }

    @ViewBuilder private var productionItem: some View {
        if row.isProduction {
            Button(UIText.RowMenu.unmarkProduction) {
                let gate = Gate.requirements(for: .unmarkProduction(account: row.accountName))
                onGate(GateRequest(gate: gate) { model.setProduction(accountID: row.accountKey, false) })
            }
        } else {
            Button(UIText.RowMenu.markProduction) { model.setProduction(accountID: row.accountKey, true) }
        }
    }

    private func primary(_ state: TierSessionState) {
        // the single rule lives in Core (`RowPrimaryAction`). Copying a signed-in credential
        // is NOT automatically gate-free: a Personal row on a production account still runs the prd
        // gate (typed prd + Touch ID) before the export line is revealed, matching the README.
        let action = RowPrimaryAction.decide(tier: row.tier, state: state, accountIsProduction: row.isProduction)
        if action.runsLogin {
            runSignIn()
        } else if action.requiresGate {
            // already signed in on a production account — this is a copy, not a sign-in, so it uses
            // the copy-specific gate ("Copy a production Personal profile") rather than the sign-in one.
            let gate = Gate.requirements(for: .operatorCopyProduction(
                account: row.accountName, role: row.roleEntry.roleName))
            onGate(GateRequest(gate: gate) { model.copyProfileForPanel(row.profileName) })
        } else {
            model.copyProfileForPanel(row.profileName)
        }
    }

    /// The sign-in half of the primary action: Agent always gates with Touch ID (and notes a changed
    /// boundary); Personal gates with Touch ID, plus typed prd on a production account.
    private func runSignIn() {
        if row.tier == .readOnly {
            let gate = Gate.requirements(for: .agentSignIn(
                target: "\(row.accountName) / \(row.roleEntry.roleName)",
                boundaryChanged: model.agentBoundaryStatus == .changed))
            onGate(GateRequest(gate: gate) { model.activateAgent(acceptBoundaryChange: model.agentBoundaryStatus == .changed) })
        } else {
            let gate = Gate.requirements(for: .operatorSignIn(
                account: row.accountName, role: row.roleEntry.roleName, isProduction: row.isProduction))
            onGate(GateRequest(gate: gate) { model.activatePersonal() })
        }
    }
}

/// The empty state shown when an integration exists but no profiles are configured yet.
private struct PanelEmptyState: View {
    @EnvironmentObject var model: AppModel
    let onUpdate: (Integration) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(UIText.Empty.title).font(.headline)
            Text(UIText.Empty.body).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(UIText.Empty.findMyAccounts) {
                if let integration = model.config.integration { onUpdate(integration) }
            }
            .buttonStyle(PanelActionStyle(tint: .accentColor, filled: true))
            .disabled(model.isBusy)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 24)
    }
}

/// The error banner over the list (daemon down, creds missing, etc.). Never re-runs first-run.
private struct PanelErrorBanner: View {
    @EnvironmentObject var model: AppModel
    let banner: ErrorBanner
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(banner.title).font(.caption.weight(.semibold))
                if let detail = banner.detail {
                    Text(detail).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            if let actionTitle = banner.actionTitle {
                Button(actionTitle) { model.refresh() }
                    .buttonStyle(PanelActionStyle(tint: .orange))
            }
        }
        .padding(8)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// A short-lived message line in the panel's info/warning/error colour.
private struct PanelToast: View {
    @EnvironmentObject var model: AppModel
    let message: String
    let severity: AppModel.MessageSeverity
    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Text(message).font(.caption2).foregroundStyle(color)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            // the status banner is dismissible — the X clears it immediately.
            if !PanelRenderMode.isSnapshot {
                Button { model.lastMessage = nil } label: {
                    Image(systemName: "xmark.circle.fill").font(.caption2).foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Text(UIText.A11y.dismissStatus))
            }
        }
        .padding(.vertical, 4).padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 6).fill(color.opacity(0.1)))
        // auto-hide after a few seconds so a transient status does not linger; a warning or error
        // stays a little longer. Keyed on the message so each new status restarts the timer.
        .task(id: message) {
            guard !PanelRenderMode.isSnapshot else { return }
            let seconds: UInt64 = severity == .info ? 6 : 10
            try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
            if model.lastMessage == message { model.lastMessage = nil }
        }
    }
    private var color: Color {
        switch severity {
        case .info: return .secondary
        case .warning: return .orange
        case .error: return .red
        }
    }
}

/// What a running sign-in shows: the device code (a `--remote` credential), or the sign-in link with
/// Copy (the default flow, where `creds` prints a URL and opens nothing; the app opens it itself).
private struct PanelDeviceCodeBanner: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let device = model.deviceCode {
                Text("\(UIText.DeviceCode.label): \(device.code). \(UIText.DeviceCode.checkBrowser)")
                    .font(.caption).fixedSize(horizontal: false, vertical: true)
                // show the verification domain once. When the full sign-in URL is shown below it
                // already contains the host, so the separate host line is dropped to avoid repeating it.
                if let host = device.verificationHost, model.loginURL == nil {
                    Text(host).font(.caption2).foregroundStyle(.secondary)
                }
            } else {
                Text(model.loginURL == nil ? UIText.Card.signingIn : UIText.DeviceCode.openLink)
                    .font(.caption2).foregroundStyle(.secondary)
            }
            if let url = model.loginURL {
                HStack(spacing: 6) {
                    Text(url).font(.caption).textSelection(.enabled).lineLimit(2).truncationMode(.middle)
                    Button(UIText.DeviceCode.copy) { copy(url) }
                        .buttonStyle(PanelActionStyle(tint: .accentColor))
                        .accessibilityLabel(Text(UIText.A11y.copySignInURL))
                }
            }
        }
        .padding(8)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
    }
    private func copy(_ text: String) {
        #if canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }
}

/// One line when a tier credential's declared type is not aws-idc-sso.
private struct PanelNonSsoNotice: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        if !model.nonSsoTiers.isEmpty {
            let names = model.nonSsoTiers.map { "\($0.key) (\($0.value))" }.sorted().joined(separator: ", ")
            Text(UIText.nonSsoNotice(names))
                .font(.caption2).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The search field. A plain-styled TextField so its box shows in the CI renders. ⌘F focuses it
/// (via the hidden shortcut in `PanelContent`), and Esc clears the text and drops focus.
private struct PanelSearchField: View {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.caption).foregroundStyle(.secondary)
            if PanelRenderMode.isSnapshot {
                // ImageRenderer draws a live TextField as an opaque placeholder; show the text instead.
                Text(text.isEmpty ? UIText.Search.placeholder : text)
                    .font(.callout).foregroundStyle(text.isEmpty ? Color.secondary : Color.primary)
                Spacer()
            } else {
                TextField(UIText.Search.placeholder, text: $text)
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .focused(focused)
                    .onExitCommand { text = ""; focused.wrappedValue = false }
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
    }
}

/// The footer: when the account list was last updated, and a menu of panel-wide actions.
private struct PanelFooter: View {
    @EnvironmentObject var model: AppModel
    let openSettings: () -> Void
    let onUpdate: (Integration) -> Void
    /// when set, the footer menu offers "Open window" (shown in the panel, hidden in the window).
    let openMainWindow: (() -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            // never show a stale "Updated …" when there are no accounts yet.
            Text(updatedText)
                .font(.caption2).foregroundStyle(.secondary)
            // the update is also here, not only in the ⋯ menu, so it is easy to find
            if let integration = model.config.integration, !PanelRenderMode.isSnapshot {
                Button(UIText.Footer.updateNow) { onUpdate(integration) }
                    .buttonStyle(.plain).font(.caption2).foregroundStyle(Color.accentColor)
                    .disabled(model.isBusy || model.isReviewInProgress)
                    .help(UIText.Settings.Profiles.updateTooltip)
            }
            Spacer()
            if PanelRenderMode.isSnapshot {
                // ImageRenderer draws a live Menu as an opaque placeholder; show its trigger glyph.
                Image(systemName: "ellipsis.circle").foregroundStyle(.secondary)
            } else {
            Menu {
                if let openMainWindow {
                    Button(UIText.Footer.openWindow) { openMainWindow() }
                    Divider()
                }
                if let integration = model.config.integration {
                    Button(UIText.Footer.update) { onUpdate(integration) }
                        .disabled(model.isBusy || model.isReviewInProgress)
                        .help(UIText.Settings.Profiles.updateTooltip)
                }
                Button(UIText.Footer.settings) { openSettings() }
                // Sign-out is ungated (it can only reduce access), matching the tier cards' Sign out.
                Button(UIText.Footer.signOutAll) { model.signOutAll() }.disabled(model.isBusy)
                Divider()
                Button(UIText.Footer.quit) { quit() }
            } label: {
                Image(systemName: "ellipsis.circle").foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel(Text(UIText.A11y.appMenu))
            }
        }
    }

    private var updatedText: String {
        guard !model.accountGroups.isEmpty else { return UIText.Footer.notUpdatedYet }
        return model.lastRoleRefreshRelative.map(UIText.Footer.updated) ?? UIText.Footer.neverUpdated
    }

    private func quit() {
        #if canImport(AppKit)
        // applicationWillTerminate deactivates and signs Personal out, so terminating is enough.
        NSApplication.shared.terminate(nil)
        #endif
    }
}

#if canImport(AppKit)
/// Fits the menu-bar panel's window to the measured content height (see PanelWindowFit). A zero-size
/// view whose only job is to reach the hosting window. It is not attached in the headless renderer.
private struct PanelWindowFitter: NSViewRepresentable {
    let contentHeight: CGFloat

    func makeNSView(context: Context) -> NSView { NSView(frame: .zero) }

    func updateNSView(_ view: NSView, context: Context) {
        let height = Double(contentHeight)
        // after the current layout pass, so the window is not resized while SwiftUI lays it out.
        DispatchQueue.main.async {
            guard let window = view.window, !PanelRenderMode.isSnapshot else { return }
            let frame = window.frame
            let contentRect = window.contentRect(forFrameRect: frame)
            let current = PanelWindowFit.Rect(x: frame.origin.x, y: frame.origin.y,
                                              width: frame.size.width, height: frame.size.height)
            guard let fitted = PanelWindowFit.fittedFrame(current: current,
                                                          currentContentHeight: contentRect.height,
                                                          contentHeight: height) else { return }
            window.setFrame(NSRect(x: fitted.x, y: fitted.y, width: fitted.width, height: fitted.height),
                            display: true, animate: false)
        }
    }
}
#endif
