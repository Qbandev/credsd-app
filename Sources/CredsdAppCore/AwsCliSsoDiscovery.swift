import Foundation

/// Discovers accounts and roles via IAM Identity Center. This is the MVP discovery path and the
/// ONLY network path in the app; it is user-triggered and talks only to AWS.
///
/// Flow:
///   1. A `defer` is registered BEFORE anything else that zeroes the in-memory token buffer and
///      removes just this session's cache file (a scoped logout), so it always runs, even on error.
///   2. `aws sso login --sso-session <name>` runs only if no usable token is already cached.
///   3. The SSO access token is read from `~/.aws/sso/cache` into memory only (never argv, never
///      logged) and sent solely in the portal API's `x-amz-sso_bearer_token` header.
///   4. The portal API's ListAccounts / ListAccountRoles enumerate accounts and roles.
///
/// Why not `aws sso list-accounts`: it requires `--access-token` on argv, which exposes the token
/// to `ps`. credsd-app only cleans up the session it created this run. If it had to run
/// `aws sso login` itself (no usable token was cached), it calls the portal Logout API and removes
/// just this session's cache file on the way out. If a usable token was ALREADY cached — the user's
/// own `aws sso login` — credsd-app reuses it read-only and leaves both the server session and the
/// cache file untouched, so it never signs the user out of their CLI session or of their
/// hand-written profiles that share this sso-session. It never runs the AWS CLI's global
/// `aws sso logout`, which would clear every cached SSO token.
/// Docs:
///   https://docs.aws.amazon.com/cli/latest/reference/sso/login.html
///   https://docs.aws.amazon.com/cli/latest/reference/sso/logout.html (global; clears all tokens)
///   https://docs.aws.amazon.com/singlesignon/latest/PortalAPIReference/API_ListAccounts.html
///   https://docs.aws.amazon.com/singlesignon/latest/PortalAPIReference/API_Logout.html
public struct AwsCliSsoDiscovery: AccountDiscovery {
    private let awsPath: String
    private let runner: CommandRunner
    private let tokenStore: SsoTokenStore
    private let portal: PortalClient
    /// a per-run cancellation source the default portal reads so a throttling/5xx backoff
    /// wait is abandoned when the user cancels. Bound to the control at the start of every discovery.
    private let cancellation = CancellationBox()

    public init(
        awsPath: String,
        runner: CommandRunner,
        tokenStore: SsoTokenStore = FileSsoTokenStore(),
        portal: PortalClient? = nil
    ) {
        self.awsPath = awsPath
        self.runner = runner
        self.tokenStore = tokenStore
        let box = cancellation
        self.portal = portal ?? UrlSessionPortalClient(isCancelled: { box.isCancelled })
    }

    public var sourceName: String { "AWS IAM Identity Center" }

    public func isAvailable(config: AppConfig) -> Bool {
        FileManager.default.isExecutableFile(atPath: awsPath)
    }

    public func discoverAccounts(integration: Integration, control: DiscoveryControl) throws -> DiscoveryResult {
        let started = Date()
        // let the default portal's backoff waits observe this run's cancellation.
        cancellation.bind(control.isCancelled)
        guard let session = integration.ssoSessionName, !session.isEmpty else {
            throw DiscoveryError.notSupported(
                "Set an sso-session name on the integration (a matching sso-session block must exist in ~/.aws/config)."
            )
        }

        let region = integration.ssoRegion
        // The token lives in exactly one Data buffer that credsd-app owns. The defer is registered
        // before login so cleanup always runs, even on error: it invalidates the token server-side
        // (portal Logout), zeroes the exact buffer with resetBytes, then removes the scoped cache
        // file. Residual plaintext copies that Foundation makes internally (the JSON String the
        // store decoded, the header String built here) cannot be zeroed; documented in README.
        var token = Data()
        var logoutWarning: String?
        var didServerLogout = false
        // true only when credsd-app ran `aws sso login` itself this run. The server logout and
        // the scoped cache removal happen ONLY then, so a reused (user-created) token is left intact.
        var didLoginThisRun = false
        // Whether a cache file existed BEFORE credsd-app may log in — valid or expired. A "no usable
        // token" (expired) cache is still the USER's session: when a login this run refreshes it, the
        // fresh token is left in place. credsd-app owns — and fully cleans up — ONLY a
        // session it created from nothing (no prior cache file).
        let priorCacheExisted = tokenStore.cachedTokenFileExists(sessionName: session)
        // invalidate the token server-side exactly once and record a warning if it fails. Runs
        // only when credsd-app created the session this run from no cache. Called explicitly
        // on the success path (so the warning reaches the returned result) and from the defer on any
        // error path.
        func serverLogout() {
            guard didLoginThisRun, !priorCacheExisted, !token.isEmpty, !didServerLogout else { return }
            didServerLogout = true
            do {
                try portal.logout(token: token, region: region)
            } catch {
                logoutWarning = "Update account list could not end the SSO session on the server; the local token cache was still cleared. Sign out in the AWS access portal if you want the token revoked now."
                Diagnostics.shared.event(.sso, "sso.portal.logout.failed", level: .error)
            }
        }
        defer {
            serverLogout()
            // The in-memory buffer is credsd-app's own copy, so it is always zeroed. The on-disk cache
            // is removed ONLY when credsd-app created the session this run from no prior cache.
            // When a cache file already existed — the user's own sso-session, valid or expired —
            // a login this run refreshed it, so the fresh token is LEFT exactly as `aws sso login`
            // wrote it; deleting or reverting it would throw away the login the user just completed
            // and force an immediate re-login.
            if !token.isEmpty { token.resetBytes(in: 0..<token.count) }
            if didLoginThisRun, !priorCacheExisted {
                tokenStore.removeCachedToken(sessionName: session)
            }
        }

        // the sso-session name and the start URL host must never reach a log in clear (the
        // opt-in file log included), so only a short hash of the session name is recorded.
        Diagnostics.shared.event(.sso, "sso.discover.start", fields: [.sha8("session", SHA1.hexDigest(session))], level: .notice)
        // read straight into the single owned buffer, with no intermediate binding, so the
        // defer zeroes every byte that was ever read — including this first (pre-login) read.
        token = tokenStore.readAccessToken(sessionName: session) ?? Data()
        if token.isEmpty {
            let login = try run(["sso", "login", "--sso-session", session])
                Diagnostics.shared.event(.sso, "aws.sso.login.end", fields: [.exitCode(login.exitCode)], level: login.succeeded ? .notice : .error)
            guard login.succeeded else {
                throw DiscoveryError.commandFailed("aws sso login failed: \(login.sanitizedCombined)")
            }
            didLoginThisRun = true
            token = tokenStore.readAccessToken(sessionName: session) ?? Data()
        }
        // if no token can be read even after `aws sso login`, say so clearly — but WITHOUT
        // naming the sso-session, since this message reaches the log — instead of failing
        // silently. The scoped cache is still cleaned up by the defer.
        guard !token.isEmpty else {
            throw DiscoveryError.noAccessToken(
                "No SSO access token was found in ~/.aws/sso/cache, even after aws sso login. "
                + "Run `aws sso login` for this integration's sso-session and try Update account list again.")
        }

        // on cancel, credsd-app ends the SSO session on the server ONLY when it logged in this run
        // from no prior cache; a reused session is left as it was. This drives the cancel message.
        let endsSessionOnCancel = didLoginThisRun && !priorCacheExisted
        if control.isCancelled() { throw DiscoveryError.cancelled(signedOutSession: endsSessionOnCancel) }
        let accountsJSON = try portal.listAccounts(token: token, region: region)
        let accounts = try SsoOutputParser.parseAccounts(accountsJSON)
        // Read each account's roles concurrently, bounded so the portal is not flooded.
        // Previously this was a sequential map: ~87s for 47 accounts. The portal client paginates and
        // backs off on 429 internally; cancellation and progress are reported per completed account.
        let rolesByAccount = try fetchRolesConcurrently(accounts: accounts, token: token, region: region,
                                                        control: control, endsSessionOnCancel: endsSessionOnCancel)
        let discovered = accounts.map { account in
            DiscoveredAccount(accountID: account.accountID, accountName: account.accountName,
                              roles: rolesByAccount[account.accountID] ?? [])
        }
        let totalRoles = discovered.reduce(0) { $0 + $1.roles.count }
        Diagnostics.shared.event(.sso, "sso.discover.end", fields: [
            .count("accounts", discovered.count),
            .count("roles", totalRoles),
            .durationMs(Int(Date().timeIntervalSince(started) * 1000)),
            .count("concurrency", control.maxConcurrentRoleRequests),
        ], level: .notice)
        // Invalidate the token server-side now, before returning, so a logout failure is captured
        // as a warning the Refresh roles sheet can show (the defer then only zeroes and clears the cache).
        serverLogout()
        return DiscoveryResult(accounts: discovered, warnings: logoutWarning.map { [$0] } ?? [])
    }

    /// Fetches every account's roles with at most `control.maxConcurrentRoleRequests` reads in flight.
    /// Reports progress per completed account and stops scheduling new reads as soon as the user
    /// cancels or any read fails; the first error (or `.cancelled`) is thrown after in-flight reads
    /// drain, so the caller's `defer` still runs the token cleanup.
    private func fetchRolesConcurrently(accounts: [SsoOutputParser.AccountEntry], token: Data, region: String,
                                        control: DiscoveryControl, endsSessionOnCancel: Bool) throws -> [String: [String]] {
        let total = accounts.count
        let queue = DispatchQueue(label: "io.github.qbandev.credsd-app.roles", attributes: .concurrent)
        let group = DispatchGroup()
        let gate = DispatchSemaphore(value: control.maxConcurrentRoleRequests)
        let collector = RoleCollector()

        for account in accounts {
            if control.isCancelled() || collector.hasError { break }
            gate.wait()
            group.enter()
            queue.async {
                defer { gate.signal(); group.leave() }
                if control.isCancelled() || collector.hasError { return }
                do {
                    let rolesJSON = try self.portal.listAccountRoles(token: token, region: region, accountID: account.accountID)
                    let roles = try SsoOutputParser.parseRoleNames(rolesJSON)
                    control.onProgress(collector.record(accountID: account.accountID, roles: roles), total)
                } catch {
                    collector.recordError(error)
                }
            }
        }
        group.wait()
        if control.isCancelled() { throw DiscoveryError.cancelled(signedOutSession: endsSessionOnCancel) }
        if let error = collector.firstError { throw error }
        return collector.rolesByAccount
    }

    private func run(_ arguments: [String]) throws -> CommandResult {
        try runner.run(CommandSpec(executable: awsPath, arguments: arguments))
    }
}

/// A thread-safe holder for the current run's cancellation check, so a `struct` portal built once at
/// init can still observe a cancellation source supplied per discovery call.
final class CancellationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var source: (@Sendable () -> Bool)?
    func bind(_ source: @escaping @Sendable () -> Bool) { lock.lock(); self.source = source; lock.unlock() }
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return source?() ?? false }
}

/// Lock-guarded collector for the concurrent role reads, so the worker closures share mutable state
/// through a Sendable reference instead of capturing `var`s (clean under Swift 6 concurrency).
private final class RoleCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var roles: [String: [String]] = [:]
    private var completed = 0
    private var error: Error?

    var hasError: Bool { lock.lock(); defer { lock.unlock() }; return error != nil }
    var firstError: Error? { lock.lock(); defer { lock.unlock() }; return error }
    var rolesByAccount: [String: [String]] { lock.lock(); defer { lock.unlock() }; return roles }

    /// Stores an account's roles and returns the number completed so far (for the progress callback).
    func record(accountID: String, roles newRoles: [String]) -> Int {
        lock.lock(); defer { lock.unlock() }
        roles[accountID] = newRoles
        completed += 1
        return completed
    }

    func recordError(_ newError: Error) {
        lock.lock(); defer { lock.unlock() }
        if error == nil { error = newError }
    }
}
