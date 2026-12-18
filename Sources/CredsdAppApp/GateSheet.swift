import SwiftUI
import CredsdAppCore

/// Snapshot-only button-shaped label (ImageRenderer draws a real `Button` as a placeholder). Matches
/// the capsule look of `PanelActionStyle` so the rendered gate shows its real controls.
extension View {
    func buttonStyleTag(tint: Color, filled: Bool = false) -> some View {
        self.font(.caption.weight(.semibold))
            .padding(.horizontal, 12).padding(.vertical, 5)
            .foregroundStyle(filled ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .background(Capsule().fill(filled ? tint : tint.opacity(0.25)))
    }
}

/// A request to run a privileged action behind the single core gate.
struct GateRequest: Identifiable {
    let id = UUID()
    let gate: PrivilegedActionGate
    let perform: () -> Void
}

/// Typed-confirmation sheet with a Touch ID step driven by the one core `Gate`. The typed word
/// (e.g. "yes" or "prd") is checked first, then Touch ID runs off the main thread. Touch ID FAILS
/// CLOSED on macOS: if it is unavailable the action is refused, never silently allowed.
struct GateSheet: View {
    let request: GateRequest
    @Environment(\.dismiss) private var dismiss
    @State private var typed: String = ""
    @State private var error: String?
    @State private var isAuthenticating = false
    /// set when the user cancels the sheet, so a Touch ID prompt still in flight that
    /// later reports success never runs the action.
    @State private var cancelled = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(request.gate.title, systemImage: "lock.shield")
                .font(.headline)
            Text(request.gate.warning)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if request.gate.requiresTypedWord {
                HStack(spacing: 4) {
                    Text(UIText.Gate.typePrefix)
                    Text(request.gate.typedConfirmationWord).fontWeight(.semibold)
                    Text(UIText.Gate.typeSuffix)
                }
                .font(.callout)
                if PanelRenderMode.isSnapshot {
                    // ImageRenderer draws a TextField as an opaque placeholder; show the field's frame.
                    // the field starts EMPTY with a neutral hint, never the word to type,
                    // so it can't be mistaken for pre-filled.
                    Text(UIText.Gate.typeItHere)
                        .font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.gray.opacity(0.4)))
                } else {
                    TextField(UIText.Gate.typeItHere, text: $typed)
                        .textFieldStyle(.roundedBorder)
                        .disabled(isAuthenticating)
                }
            }

            if let error {
                Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                if isAuthenticating {
                    ProgressView().controlSize(.small)
                    Text(UIText.Gate.waitingForTouchID).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if PanelRenderMode.isSnapshot {
                    Text(UIText.Gate.cancel).buttonStyleTag(tint: .gray)
                    Text(UIText.Gate.confirm).buttonStyleTag(tint: .accentColor, filled: true)
                } else {
                    Button(UIText.Gate.cancel, role: .cancel) {
                        // mark the sheet cancelled so an in-flight Touch ID that later
                        // succeeds cannot run the action. a cancelled gate is logged without the
                        // action's specifics.
                        cancelled = true
                        Diagnostics.shared.event(.app, "gate.cancelled", level: .notice)
                        dismiss()
                    }
                    .keyboardShortcut(.cancelAction)
                    Button(UIText.Gate.confirm) { confirm() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(isAuthenticating || !request.gate.typedConfirmationIsValid(typed))
                }
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    private func confirm() {
        guard request.gate.typedConfirmationIsValid(typed) else {
            error = "Type \(request.gate.typedConfirmationWord) exactly."
            return
        }
        error = nil
        let gate = request.gate
        let typedValue = typed
        // The single GateRunner checks the typed word first, then Touch ID (failing closed on
        // macOS). Touch ID blocks until the user responds, so run it off the main thread.
        isAuthenticating = true
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = GateRunner.run(gate: gate, typed: typedValue, authenticator: TouchIDAuthenticator())
            DispatchQueue.main.async {
                isAuthenticating = false
                // run the action ONLY when the authenticator allowed AND the sheet was
                // not cancelled meanwhile; a Cancel during Touch ID must suppress a late success.
                if Gate.shouldPerformAction(outcome: outcome, wasCancelled: cancelled) {
                    dismiss()
                    request.perform()
                } else if !cancelled, case .refused(let note) = outcome {
                    error = note
                }
            }
        }
    }
}
