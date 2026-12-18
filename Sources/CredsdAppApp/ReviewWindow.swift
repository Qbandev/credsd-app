import SwiftUI
import CredsdAppCore
#if canImport(AppKit)
import AppKit
#endif

/// The standalone "Update account list" window. It survives the menu-bar panel
/// closing, shows the discovery progress with Cancel, then a review of only the NEW profiles with
/// per-row checkboxes and Select all / Select none, collapsed lists for the rest, and a collapsed
/// masked diff of the change to ~/.aws/config. Applying writes only the ticked profiles, after a
/// timestamped backup. Escape cancels; closing discards unwritten results.
struct ReviewWindowView: View {
    @EnvironmentObject var model: AppModel
    #if canImport(AppKit)
    @Environment(\.dismiss) private var dismiss
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(UIText.Review.title).font(.title2.weight(.semibold))
            content
        }
        .padding(20)
        .frame(width: 620, alignment: .leading)
        .frame(minHeight: 260, alignment: .top)
        // the window is content-sized (windowResizability), so the height must be the content's ideal
        // height, not an open-ended range, or the window keeps its opening size when results arrive
        .fixedSize(horizontal: false, vertical: true)
        #if canImport(AppKit)
        // The window-tagging NSViewRepresentable draws as an opaque placeholder under ImageRenderer,
        // so attach it only in the real app.
        .background { if !PanelRenderMode.isSnapshot { ReviewWindowConfigurator() } }
        .onExitCommand { closeWindow() }
        .onDisappear { model.dismissReview() }
        // a discovery that ends without a result (sign in first, daemon error) has nothing to show:
        // the reason is in the panel's banner, so close the window instead of leaving a spinner.
        // onAppear covers a run that ended before the window first drew.
        .onChange(of: model.reviewPhase == nil) { _, idle in if idle { closeWindow() } }
        .onAppear { if model.reviewPhase == nil { closeWindow() } }
        // the results area measures its own height after the first layout pass, and the window follows it
        .onPreferenceChange(ReviewContentHeightKey.self) { _ in if isShowingResults { keepWindowOnScreen() } }
        #endif
    }

    @ViewBuilder private var content: some View {
        switch model.reviewPhase {
        case .results:
            if let preview = model.roleRefreshPreview {
                ReviewResultsView(preview: preview, onApply: { keep, removeStale in
                    model.applyRoleRefresh(keepingNewProfiles: keep, removingStale: removeStale)
                }, onClose: { closeWindow() })
            } else {
                progress(UIText.Review.starting, showCancel: false)
            }
        case .writing:
            progress(UIText.Review.writing, showCancel: false)
        case .cancelling:
            progress(UIText.Review.cancelling, showCancel: false)
        case .readingRoles(let done, let total):
            progress(UIText.Review.readingRoles(done: done, total: total), showCancel: true)
        case .findingAccounts, .starting:
            progress(UIText.Review.starting, showCancel: true)
        case .done(let added):
            doneView(added: added)
        case .finished, .none:
            // Nothing in flight: the window has done its job and can close.
            progress(UIText.Review.starting, showCancel: false)
        }
    }

    private func progress(_ text: String, showCancel: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                if PanelRenderMode.isSnapshot {
                    Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.small)
                }
                Text(text).font(.body)
            }
            Text(UIText.Review.backupNote).font(.caption).foregroundStyle(.secondary)
            if showCancel {
                HStack {
                    Spacer()
                    Button(UIText.Review.cancel) { model.cancelDiscovery() }
                        .buttonStyle(PanelActionStyle(tint: .gray))
                        .disabled(model.isCancellingDiscovery)
                }
            }
        }
    }

    private func doneView(added: Int) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(UIText.Review.added(added), systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green).font(.body)
            HStack {
                Spacer()
                Button(UIText.Review.done) { closeWindow() }
                    .buttonStyle(PanelActionStyle(tint: .accentColor, filled: true))
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private var isShowingResults: Bool {
        if case .results? = model.reviewPhase { return true }
        return false
    }

    #if canImport(AppKit)
    /// The window grows with its content (see the body); when it does, its bottom edge can land below
    /// the screen, so once SwiftUI has resized it, pull it back on screen.
    private func keepWindowOnScreen() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue == StandaloneReviewWindow.identifier }) else { return }
            window.setFrame(window.constrainFrameRect(window.frame, to: window.screen), display: true, animate: true)
        }
    }
    #endif

    private func closeWindow() {
        model.dismissReview()
        #if canImport(AppKit)
        dismiss()
        #endif
    }
}

/// The results phase: a summary line, a checkbox table of the NEW profiles with Select all / none,
/// collapsed lists for already-configured and not-allowed roles, and a collapsed masked diff.
private struct ReviewResultsView: View {
    let preview: RoleRefreshPreview
    /// (selected NEW profile names, stale profile names the user explicitly chose to remove).
    let onApply: (Set<String>, Set<String>) -> Void
    let onClose: () -> Void

    /// nil means "all new profiles selected" (the default, without needing onAppear); a non-nil set
    /// is the exact ticked subset.
    @State private var selection: Set<String>?
    @State private var showConfigured = false
    @State private var showNotAllowed = false
    @State private var showChanges = false
    /// stale profiles start KEPT (nothing ticked for removal); the section is opt-in.
    @State private var showStale = false
    @State private var staleToRemove: Set<String> = []

    private var summary: ReviewSummary { preview.reviewSummary }
    private var allNames: Set<String> { Set(summary.newProfiles.map(\.name)) }
    private var selected: Set<String> { selection ?? allNames }

    /// The screen's usable height, so the new-profiles table can shrink to fit a small display.
    /// nil in the headless snapshot renderer, which then uses the default maximum.
    private var visibleScreenHeight: Double? {
        #if canImport(AppKit)
        if PanelRenderMode.isSnapshot { return nil }
        return (NSScreen.main?.visibleFrame.height).map(Double.init)
        #else
        return nil
        #endif
    }

    /// Room taken by the sections the user expanded, so opening one shrinks the table instead of
    /// pushing the buttons off the screen.
    private var openSectionsHeight: Double {
        var height = 0.0
        let alreadySetUp = summary.alreadyConfigured.count + summary.alreadyManaged.count
        if showConfigured { height += ReviewLayout.sectionListHeight(rows: alreadySetUp) }
        if showNotAllowed { height += ReviewLayout.sectionListHeight(rows: summary.notAllowed.count) }
        if showStale { height += ReviewLayout.sectionListHeight(rows: preview.removedProfileNames.count) }
        if showChanges { height += ReviewLayout.diffHeight }
        return height
    }

    private var tableHeight: CGFloat {
        CGFloat(ReviewLayout.tableHeight(rows: summary.newProfiles.count,
                                         visibleScreenHeight: visibleScreenHeight,
                                         openSectionsHeight: openSectionsHeight))
    }

    /// The most the scrolling results area may take on this screen, so the pinned buttons always fit.
    private var scrollAreaMaxHeight: CGFloat {
        CGFloat(ReviewLayout.scrollAreaMaxHeight(visibleScreenHeight: visibleScreenHeight))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // everything above the buttons scrolls in one bounded area, so opening every section and
            // the diff on a small display never pushes Cancel or Add off the screen.
            ReviewBoundedScroll(maxHeight: scrollAreaMaxHeight) {
                results
            }
            actionRow
        }
    }

    /// The summary, the new-profiles table, the collapsed sections, the diff and the notes.
    private var results: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(summary.headline).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if summary.newProfiles.isEmpty {
                Text(UIText.Review.noNewProfiles).font(.body)
            } else {
                newProfilesTable
            }

            // "Already set up" groups both pairs the user has outside the block and pairs already in
            // credsd-app's block that are still discovered: both are kept, never offered to untick.
            let alreadySetUp = summary.alreadyConfigured + summary.alreadyManaged
            if !alreadySetUp.isEmpty {
                ReviewDisclosure(title: "\(UIText.Review.groupAlreadySetUp) · \(summary.alreadyConfiguredCount)",
                                 isOpen: $showConfigured) {
                    profileList(alreadySetUp)
                }
            }
            if !summary.notAllowed.isEmpty {
                ReviewDisclosure(title: summary.notAllowedTitle, isOpen: $showNotAllowed) {
                    Text(UIText.Review.whyNotAllowed).font(.caption2).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    profileList(summary.notAllowed, showTier: true)
                }
            }
            if !preview.removedProfileNames.isEmpty {
                ReviewDisclosure(title: UIText.Review.removeProfiles(preview.removedProfileNames.count),
                                 isOpen: $showStale) {
                    Text(UIText.Review.removeProfilesExplain).font(.caption2).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    ReviewScrollList(height: CGFloat(ReviewLayout.sectionListHeight(rows: preview.removedProfileNames.count))) {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(preview.removedProfileNames, id: \.self) { name in
                                HStack(spacing: 8) {
                                    Button { toggleStale(name) } label: {
                                        Image(systemName: staleToRemove.contains(name) ? "checkmark.square.fill" : "square")
                                            .foregroundStyle(staleToRemove.contains(name) ? Color.red : Color.secondary)
                                    }
                                    .buttonStyle(.plain)
                                    .frame(width: 20, alignment: .leading)
                                    Text(name).font(.caption).lineLimit(1).truncationMode(.middle)
                                }
                            }
                        }
                    }
                }
            }
            if preview.hasChanges {
                ReviewDisclosure(title: UIText.Review.showChanges, isOpen: $showChanges) {
                    ScrollView {
                        Text(preview.maskedDiff)
                            .font(.system(.caption, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(height: CGFloat(ReviewLayout.diffHeight))
                    .padding(8)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                }
            }

            ForEach(preview.unlistedTiers, id: \.self) { tier in
                Label(UIText.Review.signInToUpdate(tierName: tier.displayName), systemImage: "info.circle")
                    .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Text(UIText.Review.backupNote).font(.caption2).foregroundStyle(.secondary)
        }
    }

    /// Cancel and Add (or Close), pinned below the scrolling results so they are always visible.
    private var actionRow: some View {
        HStack {
            Spacer()
            Button(UIText.Review.cancel) { onClose() }
                .buttonStyle(PanelActionStyle(tint: .gray))
                .keyboardShortcut(.cancelAction)
            if summary.newProfiles.isEmpty && staleToRemove.isEmpty {
                Button(UIText.Review.close) { onClose() }
                    .buttonStyle(PanelActionStyle(tint: .accentColor, filled: true))
                    .keyboardShortcut(.defaultAction)
            } else {
                Button(UIText.Review.addProfiles(selected.count)) { onApply(selected, staleToRemove) }
                    .buttonStyle(PanelActionStyle(tint: .accentColor, filled: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(selected.isEmpty && staleToRemove.isEmpty)
            }
        }
    }

    private var newProfilesTable: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                // disable whichever action is a no-op — Select all when everything is
                // already ticked, Select none when nothing is — so neither looks active when it would
                // do nothing.
                Button(UIText.Review.selectAll) { selection = allNames }
                    .buttonStyle(PanelActionStyle(tint: .accentColor))
                    .disabled(selected == allNames)
                Button(UIText.Review.selectNone) { selection = [] }
                    .buttonStyle(PanelActionStyle(tint: .gray))
                    .disabled(selected.isEmpty)
                Spacer()
            }
            HStack(spacing: 8) {
                Spacer().frame(width: 20)
                columnHeader(UIText.Review.columnAccount, width: 140)
                columnHeader(UIText.Review.columnRole, width: 120)
                // a Tier column distinguishes two rows that share an account and role but
                // differ only by tier (e.g. an Agent `-ro` twin and a Personal twin).
                columnHeader(UIText.Review.columnTier, width: 72)
                columnHeader(UIText.Review.columnProfile, width: nil)
            }
            .padding(.top, 2)
            Divider()
            // the rows scroll inside a bounded height so a long discovery (dozens of profiles) never
            // pushes the summary or the Cancel and Add buttons off the screen.
            ReviewScrollList(height: tableHeight) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(summary.newProfiles) { profile in
                        HStack(spacing: 8) {
                            Button { toggle(profile.name) } label: {
                                Image(systemName: selected.contains(profile.name) ? "checkmark.square.fill" : "square")
                                    .foregroundStyle(selected.contains(profile.name) ? Color.accentColor : Color.secondary)
                            }
                            .buttonStyle(.plain)
                            .frame(width: 20, alignment: .leading)
                            cell(profile.accountName, width: 140)
                            cell(profile.role, width: 120)
                            tierBadge(for: profile.tier).frame(width: 72, alignment: .leading)
                            cell(profile.name, width: nil)
                        }
                        .padding(.vertical, 1)
                    }
                }
            }
        }
    }

    private func columnHeader(_ text: String, width: CGFloat?) -> some View {
        Text(text).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            .frame(width: width, alignment: .leading)
    }

    private func cell(_ text: String, width: CGFloat?) -> some View {
        Text(text).font(.caption).lineLimit(1).truncationMode(.middle)
            .frame(width: width, alignment: .leading)
    }

    private func tierBadge(for tier: CredentialTier) -> some View {
        PanelTag(text: tier == .readOnly ? UIText.List.tagAgent : UIText.List.tagPersonal,
                 color: TierStyle.color(for: tier))
            .help(tier == .readOnly ? UIText.List.tagAgentHelp : UIText.List.tagPersonalHelp)
    }

    /// A compact list of planned profiles. showTier leads each row with its tier, for the not-allowed
    /// list where the same account and role appear once per tier.
    private func profileList(_ profiles: [ManagedConfigBlock.PlannedProfile], showTier: Bool = false) -> some View {
        ReviewScrollList(height: CGFloat(ReviewLayout.sectionListHeight(rows: profiles.count))) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(profiles) { profile in
                    Text((showTier ? "\(profile.tier.displayName) · " : "") + "\(profile.accountName) · \(profile.role) · \(profile.name)")
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
        }
    }

    private func toggle(_ name: String) {
        var current = selected
        if current.contains(name) { current.remove(name) } else { current.insert(name) }
        selection = current
    }

    private func toggleStale(_ name: String) {
        if staleToRemove.contains(name) { staleToRemove.remove(name) } else { staleToRemove.insert(name) }
    }
}

/// A list that scrolls inside a fixed height in the app, so long lists never grow the window past the
/// screen. The headless screen renderer draws a ScrollView as an empty box, so there the content is
/// drawn at its natural height instead (the snapshot fixtures are short).
/// The results area of the review: as tall as its content up to maxHeight, then it scrolls. Its
/// height is measured, because a ScrollView alone would take all the height it is offered. The
/// headless renderer draws a ScrollView as an empty box, so there the content is drawn unwrapped.
private struct ReviewBoundedScroll<Content: View>: View {
    let maxHeight: CGFloat
    @ViewBuilder let content: () -> Content
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        if PanelRenderMode.isSnapshot {
            content().frame(maxWidth: .infinity, alignment: .leading)
        } else {
            ScrollView(.vertical) {
                content()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(GeometryReader { proxy in
                        Color.clear.preference(key: ReviewContentHeightKey.self, value: proxy.size.height)
                    })
            }
            .onPreferenceChange(ReviewContentHeightKey.self) { contentHeight = $0 }
            .frame(height: min(max(contentHeight, 1), maxHeight))
        }
    }
}

private struct ReviewContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat { 0 }
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct ReviewScrollList<Content: View>: View {
    let height: CGFloat
    @ViewBuilder let content: () -> Content

    var body: some View {
        if PanelRenderMode.isSnapshot {
            content().frame(maxWidth: .infinity, alignment: .leading)
        } else {
            ScrollView {
                content().frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: height)
        }
    }
}

/// A custom collapsible section (chevron + title), built from a Button and @State so it renders in
/// the headless screen renderer, where a native DisclosureGroup draws as an opaque placeholder.
private struct ReviewDisclosure<Content: View>: View {
    let title: String
    @Binding var isOpen: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { isOpen.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: isOpen ? "chevron.down" : "chevron.right").font(.caption2)
                    Text(title).font(.caption.weight(.semibold))
                }
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            if isOpen { content().padding(.leading, 16) }
        }
    }
}

#if canImport(AppKit)
/// Tags the review window's NSWindow with the shared identifier so a reopen (Dock/Finder) brings it
/// to the front instead of opening the panel behind it (StandaloneReviewWindow).
private struct ReviewWindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            view.window?.identifier = NSUserInterfaceItemIdentifier(StandaloneReviewWindow.identifier)
        }
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        nsView.window?.identifier = NSUserInterfaceItemIdentifier(StandaloneReviewWindow.identifier)
    }
}
#endif
