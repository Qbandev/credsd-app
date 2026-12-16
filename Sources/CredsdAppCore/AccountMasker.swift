import Foundation

/// Masks 12-digit AWS account IDs and strips noisy credsd output before logging or display.
public enum AccountMasker {
    public static let placeholder = "<acct>"

    /// Replaces every 12-digit sequence with `<acct>`.
    public static func maskTwelveDigitIDs(in text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"[0-9]{12}"#) else {
            return text
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: placeholder)
    }

    /// Removes `INFO` log lines and masks 12-digit numbers.
    public static func sanitizeCredsOutput(_ text: String) -> String {
        let filteredLines = text
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.contains(" INFO ") }
            .map(String.init)
        return maskTwelveDigitIDs(in: filteredLines.joined(separator: "\n"))
    }
}
