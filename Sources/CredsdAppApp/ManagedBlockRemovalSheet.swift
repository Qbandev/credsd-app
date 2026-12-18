import SwiftUI
import CredsdAppCore

/// The masked diff of deleting an integration's managed blocks from ~/.aws/config, with a confirm.
/// A timestamped backup is made before anything is written.
struct ManagedBlockRemovalSheet: View {
    @Environment(\.dismiss) private var dismiss
    let preview: ManagedBlockRemovalPreview
    let onConfirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(UIText.RemoveIntegration.title(preview.integrationName)).font(.headline)
            Text(preview.hasBlocks ? UIText.RemoveIntegration.bodyWithBlocks : UIText.RemoveIntegration.bodyWithoutBlocks)
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                Text(preview.maskedDiff)
                    .font(.system(.caption, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(height: 220)
            .padding(8)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Spacer()
                Button(UIText.Settings.cancel, role: .cancel) { dismiss() }
                Button(preview.hasBlocks ? UIText.RemoveIntegration.removeBlocks : UIText.RemoveIntegration.remove, role: .destructive) { onConfirm(); dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 560)
    }
}
