import Foundation

/// Masks 12-digit AWS account IDs and strips noisy credsd output before logging or display.
public enum AccountMasker {
    public static let placeholder = "<acct>"

    private static let twelveDigits = try! NSRegularExpression(pattern: #"[0-9]{12}"#)

    /// Replaces every 12-digit sequence with `<acct>`.
    public static func maskTwelveDigitIDs(in text: String) -> String {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return twelveDigits.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: placeholder)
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
