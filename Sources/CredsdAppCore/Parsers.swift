import Foundation

/// Parses the non-secret output of `creds list --format json` into credential sessions. credsd-app
/// requires the JSON form (credsd 0.3.0+); there is no text-table fallback.
public enum CredsListParser {
    /// Parses `creds list --format json`: the flat array of `{ "name", "kind", "status", "tags" }`
    /// objects v0.3.0 emits. Only `name` and `status` are read; `kind` and `tags` are ignored.
    /// Returns nil if the text is not that JSON array, so the caller can report the exit and stderr.
    /// Ref: https://github.com/aws/credential-daemon/blob/v0.3.0/docs/reference/commands.md (creds list)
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

/// Parses JSON from the IAM Identity Center portal (`ListAccounts` / `ListAccountRoles`), whether
/// returned by the AWS CLI (`accountList` / `roleList`) or the portal REST API (same shapes).
/// Reads only account ids, names and role names; never tokens or credentials.
/// Refs: https://docs.aws.amazon.com/singlesignon/latest/PortalAPIReference/API_ListAccounts.html
///       https://docs.aws.amazon.com/singlesignon/latest/PortalAPIReference/API_ListAccountRoles.html
public enum SsoOutputParser {
    public struct AccountEntry: Sendable, Equatable {
        public let accountID: String
        public let accountName: String
    }

    public static func parseAccounts(_ json: String) throws -> [AccountEntry] {
        let object = try topLevelObject(json)
        guard let list = object["accountList"] as? [[String: Any]] else {
            throw DiscoveryError.invalidOutput("Missing accountList in ListAccounts output.")
        }
        return list.compactMap { item in
            guard let id = item["accountId"] as? String else { return nil }
            let name = (item["accountName"] as? String) ?? id
            return AccountEntry(accountID: id, accountName: name)
        }
    }

    public static func parseRoleNames(_ json: String) throws -> [String] {
        let object = try topLevelObject(json)
        guard let list = object["roleList"] as? [[String: Any]] else {
            throw DiscoveryError.invalidOutput("Missing roleList in ListAccountRoles output.")
        }
        return list.compactMap { $0["roleName"] as? String }
    }

    private static func topLevelObject(_ json: String) throws -> [String: Any] {
        guard let data = json.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw DiscoveryError.invalidOutput("Could not parse portal JSON output.")
        }
        return object
    }
}
