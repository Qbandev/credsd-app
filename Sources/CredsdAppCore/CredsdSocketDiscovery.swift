import Foundation

/// Lists what one signed-in `aws-idc-sso` credential holds, over the credsd socket:
/// `credential/accounts`, then `credential/roles` for each account. Both are ungated and strict
/// (only `credential`, and `account_id` for roles). It never signs in: a credential with no
/// session answers `REAUTH_REQUIRED`, which the caller reports as "sign in first".
///
/// Every call renews the sealed token under the per-user write lock that `credential/get` also
/// needs, so at most `maxConcurrentRoleRequests` (default 2) roles calls run at once.
/// Ref: https://github.com/aws/credential-daemon tag v0.4.0 — `docs/reference/api.md`
/// "`credential/accounts`, `credential/roles`".
public struct CredsdSocketDiscovery: Sendable {
    public static let callTimeout: TimeInterval = 60
    public static let maxConcurrentRoleRequests = 2

    private let client: CredsdClient
    public init(client: CredsdClient = .live()) { self.client = client }

    private struct AccountsResult: Decodable {
        let accounts: [Entry]
        struct Entry: Decodable { let id: String; let name: String }
    }

    private struct RolesResult: Decodable {
        let roles: [Entry]
        struct Entry: Decodable { let name: String }
    }

    /// Every account the credential's sign-in holds, with all of its roles. The first failing call
    /// stops the run and is thrown; a cancel throws `DiscoveryError.cancelled`.
    public func discover(credential: String, control: DiscoveryControl) throws -> [DiscoveredAccount] {
        if control.isCancelled() { throw DiscoveryError.cancelled(signedOutSession: false) }
        let listing = try client.call("credential/accounts", params: ["credential": credential],
                                      timeout: Self.callTimeout, as: AccountsResult.self)
        for entry in listing.accounts where !Self.isAccountID(entry.id) {
            throw CredsdSocketError.protocolViolation("an account id was not twelve digits")
        }
        let rolesByAccount = try fetchRoles(credential: credential, accountIDs: listing.accounts.map(\.id), control: control)
        return listing.accounts.map {
            DiscoveredAccount(accountID: $0.id, accountName: $0.name, roles: rolesByAccount[$0.id] ?? [])
        }
    }

    private static func isAccountID(_ value: String) -> Bool {
        value.utf8.count == 12 && value.utf8.allSatisfy { $0 >= 0x30 && $0 <= 0x39 }
    }

    private func fetchRoles(credential: String, accountIDs: [String], control: DiscoveryControl) throws -> [String: [String]] {
        let queue = DispatchQueue(label: "io.github.qbandev.credsd-app.roles", attributes: .concurrent)
        let group = DispatchGroup()
        let gate = DispatchSemaphore(value: min(control.maxConcurrentRoleRequests, Self.maxConcurrentRoleRequests))
        let collector = RoleCollector()
        for accountID in accountIDs {
            if control.isCancelled() || collector.hasError { break }
            gate.wait()
            group.enter()
            queue.async {
                defer { gate.signal(); group.leave() }
                if control.isCancelled() || collector.hasError { return }
                do {
                    let result = try client.call("credential/roles", params: ["credential": credential, "account_id": accountID],
                                                 timeout: Self.callTimeout, as: RolesResult.self)
                    control.onProgress(collector.record(accountID: accountID, roles: result.roles.map(\.name)), accountIDs.count)
                } catch {
                    collector.recordError(error)
                }
            }
        }
        group.wait()
        if control.isCancelled() { throw DiscoveryError.cancelled(signedOutSession: false) }
        if let error = collector.firstError { throw error }
        return collector.rolesByAccount
    }
}

/// Lock-guarded collector for the concurrent roles calls, so the worker closures share state through
/// a Sendable reference instead of capturing `var`s.
private final class RoleCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var roles: [String: [String]] = [:]
    private var error: Error?

    var hasError: Bool { lock.lock(); defer { lock.unlock() }; return error != nil }
    var firstError: Error? { lock.lock(); defer { lock.unlock() }; return error }
    var rolesByAccount: [String: [String]] { lock.lock(); defer { lock.unlock() }; return roles }

    /// Stores an account's roles and returns how many accounts are done (for the progress callback).
    func record(accountID: String, roles newRoles: [String]) -> Int {
        lock.lock(); defer { lock.unlock() }
        roles[accountID] = newRoles
        return roles.count
    }

    func recordError(_ newError: Error) {
        lock.lock(); defer { lock.unlock() }
        if error == nil { error = newError }
    }
}
