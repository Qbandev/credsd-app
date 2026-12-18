import Foundation

/// Parses the non-secret output of `creds list --format json` into credential sessions. credsd-app
/// requires the JSON form (credsd 0.3.0+); there is no text-table fallback.
public enum CredsListParser {
    /// Parses `creds list --format json`: the flat array of `{ "name", "kind", "status", "tags" }`
    /// objects v0.4.0 emits. Only `name` and `status` are read; `kind` and `tags` are ignored.
    /// Returns nil if the text is not that JSON array, so the caller can report the exit and stderr.
    /// Ref: https://github.com/aws/credential-daemon/blob/v0.4.0/docs/reference/commands.md (creds list)
    public static func parseJSON(_ json: String) -> [CredentialSession]? {
        guard let data = json.data(using: .utf8),
              let array = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
            return nil
        }
        return array.compactMap { item in
            guard let name = item["name"] as? String else { return nil }
            let statusRaw = (item["status"] as? String) ?? ""
            return CredentialSession(name: name, status: CredentialStatus.classify(statusRaw), statusText: statusRaw)
        }
    }
}
