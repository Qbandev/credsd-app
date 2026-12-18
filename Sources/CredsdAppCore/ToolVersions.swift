import Foundation

/// Checks the version of the `creds` command-line tool credsd-app depends on, so setup, the panel and
/// doctor can say "update this tool" instead of failing later in a confusing way.
///
/// The user-facing problem with a tool's version, or nil when it is supported or unknown. An unknown
/// version (the tool is missing or did not answer) is reported by the found or not-found checks, not
/// here, so one problem is never shown twice.
public enum ToolVersionIssue {
    public static func creds(_ output: String?) -> String? {
        guard let output, !output.isEmpty, !CredsVersion.isSupported(output) else { return nil }
        return UIText.Wizard.Setup.unsupportedVersion(reported: output, needed: CredsVersion.supportedDescription)
    }
}
