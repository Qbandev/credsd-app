import Foundation

/// The plan for "Remove integration": the ~/.aws/config text with this integration's managed block
/// and its sso-session block removed, a masked diff, and whether anything is actually removed. The
/// App's Remove flow builds this (so the logic is tested here, not in the view) and writes
/// `newConfig` through the existing safe-write path. Lines outside credsd-app's markers are untouched.
public struct RemovalPlan: Sendable, Equatable {
    public let newConfig: String
    public let maskedDiff: String
    /// False when the integration owns no block in the file; the App then drops the integration
    /// with no write, so there is a SINGLE Remove flow rather than two destructive choices.
    public let hasBlocks: Bool
    /// non-nil when the plan refused to run (e.g. the config is not valid UTF-8). The caller
    /// must then change NOTHING — not ~/.aws/config and not the stored integration.
    public let refusedReason: String?

    public init(newConfig: String, maskedDiff: String, hasBlocks: Bool, refusedReason: String? = nil) {
        self.newConfig = newConfig
        self.maskedDiff = maskedDiff
        self.hasBlocks = hasBlocks
        self.refusedReason = refusedReason
    }

    /// Builds the plan from the raw ~/.aws/config bytes. a file that is not valid UTF-8 is
    /// refused (nothing is decoded, diffed or removed), so Remove never lossily rewrites it or drops
    /// the integration on a file it could not read.
    public static func make(configData: Data, integration: Integration, label: String = "config") -> RemovalPlan {
        guard let text = try? AWSConfigFile.decodeText(configData) else {
            return RemovalPlan(newConfig: "", maskedDiff: "", hasBlocks: false,
                               refusedReason: "\(AWSConfigFile.ReadError.notUTF8)")
        }
        return make(configText: text, integration: integration, label: label)
    }

    public static func make(configText: String, integration: Integration, label: String = "config") -> RemovalPlan {
        var updated = ManagedConfigBlock.removeManagedBlock(integrationID: integration.id, from: configText)
        if let session = integration.ssoSessionName, !session.isEmpty {
            updated = ManagedConfigBlock.removeManagedBlock(
                integrationID: ManagedConfigBlock.ssoSessionBlockID(sessionName: session), from: updated)
        }
        let hasBlocks = updated != configText
        let diff = hasBlocks
            ? ConfigDiff.unified(old: configText, new: updated, label: label)
            : "No credsd-app blocks to delete in \(label)."
        return RemovalPlan(newConfig: updated, maskedDiff: diff, hasBlocks: hasBlocks)
    }
}
