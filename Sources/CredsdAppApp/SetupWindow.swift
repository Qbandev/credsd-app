import SwiftUI
import CredsdAppCore
#if canImport(AppKit)
import AppKit
#endif

/// The first-run setup window. The wizard used to live inside the 380 pt menu-bar panel with
/// view-local state, so it was lost whenever the panel closed. It now has its own window and its
/// progress is kept on the model, so closing and reopening the window resumes exactly where it was.
struct SetupWindowView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        FirstRunView()
            .padding(20)
            .frame(width: 460, alignment: .leading)
            .frame(minHeight: 320, alignment: .top)
        #if canImport(AppKit)
            .background { if !PanelRenderMode.isSnapshot { WindowReader { $0.identifier = NSUserInterfaceItemIdentifier(SetupWindow.identifier) } } }
        #endif
    }
}

