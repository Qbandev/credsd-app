import Foundation

/// Where credsd-app.app is installed. `doctor` reports which of the two standard locations hold a
/// copy and warns when both do, because the menu bar would otherwise launch whichever macOS happens
/// to pick (the installer's `--system` option can create a second copy). Pure and injectable so
/// it is testable without a real filesystem.
public enum AppInstallLocations {
    public static let appBundleName = "credsd-app.app"

    /// Which of `candidates` currently contain `credsd-app.app`, in the given order.
    public static func existing(candidates: [String], fileExists: (String) -> Bool) -> [String] {
        candidates.filter { fileExists(($0 as NSString).appendingPathComponent(appBundleName)) }
    }

    /// Lines for `doctor` plus whether both locations hold a copy. `fileExists` is injected so the
    /// decision is testable; `doctor` passes `FileManager.default.fileExists(atPath:)`.
    public static func report(
        userApplications: String,
        systemApplications: String,
        fileExists: (String) -> Bool
    ) -> (lines: [String], bothPresent: Bool) {
        let present = existing(candidates: [userApplications, systemApplications], fileExists: fileExists)
        var lines: [String] = []
        lines.append("Install locations:")
        lines.append("  \(userApplications)/\(appBundleName): " + (present.contains(userApplications) ? "present" : "not installed"))
        lines.append("  \(systemApplications)/\(appBundleName): " + (present.contains(systemApplications) ? "present" : "not installed"))
        let both = present.count == 2
        if both {
            lines.append("[warn] credsd-app is installed in both locations. Keep only one so the menu bar launches the copy you expect.")
        }
        return (lines, both)
    }
}
