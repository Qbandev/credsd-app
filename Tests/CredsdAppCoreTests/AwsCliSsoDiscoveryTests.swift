import XCTest
@testable import CredsdAppCore

/// In-memory token store: hands out a canned token and records scoped-logout calls. No real files.
/// `availableAfterReads` lets a test model "the cache is empty until login populates it": the first
/// N reads return nil, later reads return the token.
private final class FakeTokenStore: SsoTokenStore, @unchecked Sendable {
    var token: Data?
    var availableAfterReads = 0
    /// Whether a cache file existed BEFORE discovery (valid OR expired), independent of
    /// `readAccessToken`'s validity result. true models "the user already owned this sso-session".
    var cacheFileExists = false
    private var reads = 0
    private(set) var removedSessions: [String] = []
    init(token: String?) { self.token = token.map { Data($0.utf8) } }
    func readAccessToken(sessionName: String, now: Date) -> Data? {
        reads += 1
        return reads <= availableAfterReads ? nil : token
    }
    func removeCachedToken(sessionName: String) { removedSessions.append(sessionName) }
    func cachedTokenFileExists(sessionName: String) -> Bool { cacheFileExists }
}

/// In-memory portal client: records the token it was handed and returns canned JSON, or throws.
/// Thread-safe because account-role reads now run concurrently: a lock guards all
/// mutable state, and it tracks peak in-flight role reads so a test can prove the concurrency bound.
private final class FakePortalClient: PortalClient, @unchecked Sendable {
    var accountsJSON = #"{"accountList":[{"accountId":"123456789012","accountName":"Alpha"}]}"#
    var rolesJSON = #"{"roleList":[{"roleName":"AdministratorAccess","accountId":"123456789012"}]}"#
    var failAccounts = false
    var failLogout = false
    /// Optional per-account role names; when set, `listAccountRoles` returns these for the account.
    var rolesByAccount: [String: [String]] = [:]
    /// A small artificial delay per role read so concurrency is observable without being flaky.
    var roleReadDelay: TimeInterval = 0
    /// Invoked (inside the lock) on each role read with the current in-flight count, so a test can
    /// cancel after the first read starts.
    var onRoleRead: ((_ inFlight: Int) -> Void)?

    private let lock = NSLock()
    private var _seenTokens: [String] = []
    private var _logoutCount = 0
    private var _inFlight = 0
    private(set) var maxInFlight = 0

    var seenTokens: [String] { lock.lock(); defer { lock.unlock() }; return _seenTokens }
    var logoutCount: Int { lock.lock(); defer { lock.unlock() }; return _logoutCount }

    func listAccounts(token: Data, region: String) throws -> String {
        lock.lock(); _seenTokens.append(String(decoding: token, as: UTF8.self)); lock.unlock()
        if failAccounts { throw DiscoveryError.commandFailed("portal 500 for /assignment/accounts") }
        return accountsJSON
    }

    func listAccountRoles(token: Data, region: String, accountID: String) throws -> String {
        lock.lock()
        _seenTokens.append(String(decoding: token, as: UTF8.self))
        _inFlight += 1
        maxInFlight = max(maxInFlight, _inFlight)
        let inFlightNow = _inFlight
        lock.unlock()
        onRoleRead?(inFlightNow)
        if roleReadDelay > 0 { Thread.sleep(forTimeInterval: roleReadDelay) }
        lock.lock(); _inFlight -= 1; lock.unlock()
        if let roles = rolesByAccount[accountID] {
            let list = roles.map { #"{"roleName":"\#($0)","accountId":"\#(accountID)"}"# }.joined(separator: ",")
            return #"{"roleList":[\#(list)]}"#
        }
        return rolesJSON
    }

    func logout(token: Data, region: String) throws {
        lock.lock(); _seenTokens.append(String(decoding: token, as: UTF8.self)); _logoutCount += 1; lock.unlock()
        if failLogout { throw DiscoveryError.commandFailed("portal Logout 500") }
    }
}

final class AwsCliSsoDiscoveryTests: XCTestCase {
    private let secretToken = "SECRET-sso-access-token-value"

    private func integration() -> Integration {
        Integration(
            displayName: "Test",
            startURL: "https://example.awsapps.com/start",
            ssoRegion: "us-east-1",
            defaultRegion: "us-east-2",
            ssoSessionName: "test-session",
            readOnlyTier: CredentialTierConfig(credentialName: "agent"),
            operatorTier: CredentialTierConfig(credentialName: "operator")
        )
    }

    // (existing valid): a usable token was already cached (the user's own
    // `aws sso login`), so a cache file is present and valid. credsd-app must reuse it read-only and
    // leave the server session and the cache file untouched — no login, no logout, no restore.
    func testReusedCachedTokenIsNotLoggedOutOrDeleted() throws {
        let runner = RecordingCommandRunner()
        let store = FakeTokenStore(token: secretToken)
        store.cacheFileExists = true
        let portal = FakePortalClient()
        let discovery = AwsCliSsoDiscovery(awsPath: "/usr/local/bin/aws", runner: runner, tokenStore: store, portal: portal)

        let accounts = try discovery.discoverAccounts(integration: integration()).accounts
        XCTAssertEqual(accounts.first?.accountName, "Alpha")
        XCTAssertEqual(accounts.first?.roles, ["AdministratorAccess"])
        XCTAssertFalse(runner.didRun(argumentsContain: ["sso", "login"]),
                       "login must be skipped when a usable token is already cached")
        XCTAssertEqual(portal.logoutCount, 0, "a reused session must NOT be ended on the server")
        XCTAssertEqual(store.removedSessions, [], "a reused token's cache file must be left in place")
    }

    // (existing expired): a cache file existed but held no usable (expired) token, so
    // credsd-app ran `aws sso login` to refresh it. That login wrote a FRESH token for the user's
    // own sso-session, so credsd-app must LEAVE it in place — never delete it and never end the
    // server session. Restoring the old expired bytes (the earlier behaviour) would throw away the
    // login the user just completed and force an immediate re-login. A "no usable token" does not
    // make the app own the session.
    func testExpiredCacheLoginKeepsFreshTokenAndDoesNotEndServerSession() throws {
        let runner = RecordingCommandRunner()
        runner.stub(argumentsContain: ["sso", "login"], result: .success(""))
        let store = FakeTokenStore(token: secretToken)
        store.availableAfterReads = 1   // first (pre-login) read nil (expired), then login yields a token
        store.cacheFileExists = true
        let portal = FakePortalClient()
        let discovery = AwsCliSsoDiscovery(awsPath: "/usr/local/bin/aws", runner: runner, tokenStore: store, portal: portal)

        let accounts = try discovery.discoverAccounts(integration: integration()).accounts
        XCTAssertTrue(runner.didRun(argumentsContain: ["sso", "login"]), "login must refresh an expired cache")
        XCTAssertEqual(accounts.first?.accountName, "Alpha")
        XCTAssertEqual(portal.logoutCount, 0, "the user owned this cache, so the server session must NOT be ended")
        XCTAssertEqual(store.removedSessions, [],
                       "the fresh token from login must be kept — deleting it would force an immediate re-login")
    }

    // (none): no cache file existed, so credsd-app ran `aws sso login` itself and
    // owns the session end to end: the portal Logout runs and the scoped cache file credsd-app
    // created is removed (not restored) on the way out.
    func testLoggedInSessionIsEndedAndCacheRemoved() throws {
        let runner = RecordingCommandRunner()
        runner.stub(argumentsContain: ["sso", "login"], result: .success(""))
        let store = FakeTokenStore(token: secretToken)
        store.availableAfterReads = 1
        // cacheFileExists stays false: no file existed before login (the "none" case).
        let portal = FakePortalClient()
        let discovery = AwsCliSsoDiscovery(awsPath: "/usr/local/bin/aws", runner: runner, tokenStore: store, portal: portal)

        let accounts = try discovery.discoverAccounts(integration: integration()).accounts
        XCTAssertTrue(runner.didRun(argumentsContain: ["sso", "login"]), "login must run when no token is cached")
        XCTAssertEqual(accounts.first?.accountName, "Alpha")
        XCTAssertTrue(portal.seenTokens.contains(secretToken), "the token read after login must reach the portal")
        XCTAssertEqual(portal.logoutCount, 1, "a session credsd-app created must be ended on the server")
        XCTAssertEqual(store.removedSessions, ["test-session"], "scoped logout must remove only this session")
    }

    // a failed portal Logout is a non-fatal WARNING on the result (discovery still succeeds),
    // never silently swallowed. It must not leak the token. Exercised on the login path.
    func testPortalLogoutFailureIsReturnedAsWarning() throws {
        let runner = RecordingCommandRunner()
        runner.stub(argumentsContain: ["sso", "login"], result: .success(""))
        let store = FakeTokenStore(token: secretToken)
        store.availableAfterReads = 1
        let portal = FakePortalClient()
        portal.failLogout = true
        let discovery = AwsCliSsoDiscovery(awsPath: "/usr/local/bin/aws", runner: runner, tokenStore: store, portal: portal)

        let result = try discovery.discoverAccounts(integration: integration())
        XCTAssertEqual(result.accounts.first?.accountName, "Alpha", "discovery still returns its accounts")
        XCTAssertEqual(result.warnings.count, 1, "a failed portal Logout surfaces exactly one warning")
        XCTAssertFalse(result.warnings[0].contains(secretToken), "the warning must never leak the token")
        XCTAssertEqual(portal.logoutCount, 1, "logout is attempted exactly once, not retried blindly")
        XCTAssertEqual(store.removedSessions, ["test-session"], "the scoped cache is still cleared")
    }

    func testUnparseableExpiryCountsAsExpired() {
        let directory = makeTempDir()
        let store = FileSsoTokenStore(cacheDirectory: directory)
        let file = store.cacheFileURL(sessionName: "s")
        try? #"{"accessToken":"abc","expiresAt":"not-a-date"}"#.data(using: .utf8)?.write(to: file)
        XCTAssertNil(store.readAccessToken(sessionName: "s", now: Date()), "a token with an unparseable expiry must be treated as expired")
    }

    // when credsd-app created the session this run, the scoped cleanup runs even if discovery
    // then fails (the defer is registered before login).
    func testScopedLogoutRunsEvenWhenPortalFails() {
        let runner = RecordingCommandRunner()
        runner.stub(argumentsContain: ["sso", "login"], result: .success(""))
        let store = FakeTokenStore(token: secretToken)
        store.availableAfterReads = 1
        let portal = FakePortalClient()
        portal.failAccounts = true
        let discovery = AwsCliSsoDiscovery(awsPath: "/usr/local/bin/aws", runner: runner, tokenStore: store, portal: portal)

        XCTAssertThrowsError(try discovery.discoverAccounts(integration: integration())) { error in
            // the token must never reach an error message.
            XCTAssertFalse("\(error)".contains(self.secretToken), "token must not appear in errors")
            if let discoveryError = error as? DiscoveryError {
                XCTAssertFalse(discoveryError.description.contains(self.secretToken))
            }
        }
        XCTAssertEqual(store.removedSessions, ["test-session"],
                       "scoped logout must run even when discovery fails (defer registered before login)")
    }

    // a reused (user-owned) token's cache survives a discovery failure — credsd-app never
    // created the session, so it must not delete it even on the error path.
    func testReusedCacheSurvivesDiscoveryFailure() {
        let store = FakeTokenStore(token: secretToken)
        let portal = FakePortalClient()
        portal.failAccounts = true
        let discovery = AwsCliSsoDiscovery(awsPath: "/usr/local/bin/aws", runner: RecordingCommandRunner(), tokenStore: store, portal: portal)

        XCTAssertThrowsError(try discovery.discoverAccounts(integration: integration()))
        XCTAssertEqual(store.removedSessions, [], "a reused token's cache must survive a failure")
        XCTAssertEqual(portal.logoutCount, 0, "a reused session must not be ended on the server")
    }

    func testTokenIsSentToPortalButNeverOnArgv() throws {
        let runner = RecordingCommandRunner()
        let store = FakeTokenStore(token: secretToken)
        let portal = FakePortalClient()
        let discovery = AwsCliSsoDiscovery(awsPath: "/usr/local/bin/aws", runner: runner, tokenStore: store, portal: portal)
        _ = try discovery.discoverAccounts(integration: integration())

        XCTAssertTrue(portal.seenTokens.allSatisfy { $0 == secretToken }, "portal must receive the token in the header path")
        // the token must never be passed as a process argument.
        for invocation in runner.invocations {
            XCTAssertFalse(invocation.arguments.contains(where: { $0.contains(self.secretToken) }),
                           "token must never be placed on argv")
        }
    }

    func testThrowsWhenNoSsoSession() {
        var integration = integration()
        integration.ssoSessionName = nil
        let discovery = AwsCliSsoDiscovery(
            awsPath: "/usr/local/bin/aws", runner: RecordingCommandRunner(),
            tokenStore: FakeTokenStore(token: secretToken), portal: FakePortalClient()
        )
        XCTAssertThrowsError(try discovery.discoverAccounts(integration: integration))
    }

    // role reads run concurrently, bounded by the control, and every account's roles
    // come back correctly mapped. The fake tracks peak in-flight reads to prove real concurrency.
    func testReadsRolesConcurrentlyWithinTheBoundAndReportsProgress() throws {
        let accountCount = 12
        let bound = 4
        let accountsJSON = manyAccountsJSON(count: accountCount)
        let portal = FakePortalClient()
        portal.accountsJSON = accountsJSON
        portal.roleReadDelay = 0.02
        for index in 0..<accountCount { portal.rolesByAccount[accountID(index)] = ["Role\(index)"] }
        let discovery = AwsCliSsoDiscovery(awsPath: "/usr/local/bin/aws", runner: RecordingCommandRunner(),
                                           tokenStore: FakeTokenStore(token: secretToken), portal: portal)
        let progressMax = Locked(0)
        let control = DiscoveryControl(maxConcurrentRoleRequests: bound,
                                       onProgress: { completed, total in
                                           XCTAssertEqual(total, accountCount)
                                           progressMax.mutate { $0 = max($0, completed) }
                                       })
        let result = try discovery.discoverAccounts(integration: integration(), control: control)
        XCTAssertEqual(result.accounts.count, accountCount)
        XCTAssertEqual(result.accounts.first { $0.accountID == accountID(5) }?.roles, ["Role5"])
        XCTAssertLessThanOrEqual(portal.maxInFlight, bound, "must never exceed the concurrency bound")
        XCTAssertGreaterThan(portal.maxInFlight, 1, "reads must actually overlap")
        XCTAssertEqual(progressMax.value, accountCount, "progress must reach every account")
    }

    // cancelling stops scheduling new reads, throws .cancelled, writes nothing, and the
    // scoped token cleanup still runs.
    func testCancellationThrowsCancelledAndStillCleansUp() {
        let accountsJSON = manyAccountsJSON(count: 20)
        let portal = FakePortalClient()
        portal.accountsJSON = accountsJSON
        portal.roleReadDelay = 0.02
        let runner = RecordingCommandRunner()
        runner.stub(argumentsContain: ["sso", "login"], result: .success(""))
        let store = FakeTokenStore(token: secretToken)
        store.availableAfterReads = 1
        let discovery = AwsCliSsoDiscovery(awsPath: "/usr/local/bin/aws", runner: runner,
                                           tokenStore: store, portal: portal)
        let cancelled = Locked(false)
        portal.onRoleRead = { _ in cancelled.mutate { $0 = true } }
        let control = DiscoveryControl(maxConcurrentRoleRequests: 2, isCancelled: { cancelled.value })
        XCTAssertThrowsError(try discovery.discoverAccounts(integration: integration(), control: control)) { error in
            // credsd-app logged in this run from no prior cache, so cancel ends the session.
            XCTAssertEqual(error as? DiscoveryError, .cancelled(signedOutSession: true))
        }
        XCTAssertEqual(store.removedSessions, ["test-session"], "cancel must still run the scoped token cleanup")
    }

    // when credsd-app reuses an existing SSO session (token present, no login this run), cancel
    // leaves the session as it was — the thrown error says signedOutSession: false.
    func testCancellationWithReusedSessionReportsNotSignedOut() {
        let portal = FakePortalClient()
        portal.accountsJSON = manyAccountsJSON(count: 20)
        portal.roleReadDelay = 0.02
        let runner = RecordingCommandRunner()
        let store = FakeTokenStore(token: secretToken) // token available on the first read → no login
        let discovery = AwsCliSsoDiscovery(awsPath: "/usr/local/bin/aws", runner: runner,
                                           tokenStore: store, portal: portal)
        let cancelled = Locked(false)
        portal.onRoleRead = { _ in cancelled.mutate { $0 = true } }
        let control = DiscoveryControl(maxConcurrentRoleRequests: 2, isCancelled: { cancelled.value })
        XCTAssertThrowsError(try discovery.discoverAccounts(integration: integration(), control: control)) { error in
            XCTAssertEqual(error as? DiscoveryError, .cancelled(signedOutSession: false))
        }
        XCTAssertEqual(store.removedSessions, [], "a reused session is never signed out on cancel")
    }

    func testBackoffHonorsRetryAfterThenExponentialWithJitterCapped() {
        XCTAssertEqual(PortalBackoff.delay(attempt: 1, retryAfter: 3, jitter: 0.4), 3, "Retry-After wins")
        XCTAssertEqual(PortalBackoff.delay(attempt: 1, retryAfter: 600, jitter: 0), 30, "Retry-After is clamped")
        XCTAssertFalse(PortalBackoff.sleep(5, shouldCancel: { true }), "a cancelled wait returns at once")
        XCTAssertTrue(PortalBackoff.sleep(0, shouldCancel: { false }), "a zero wait completes")
        XCTAssertEqual(PortalBackoff.delay(attempt: 1, retryAfter: nil, jitter: 0), 0.5, accuracy: 0.0001)
        XCTAssertEqual(PortalBackoff.delay(attempt: 3, retryAfter: nil, jitter: 0), 2.0, accuracy: 0.0001)
        XCTAssertEqual(PortalBackoff.delay(attempt: 20, retryAfter: nil, jitter: 0), 8.0, accuracy: 0.0001, "capped")
        XCTAssertEqual(PortalBackoff.delay(attempt: 1, retryAfter: nil, jitter: 0.5), 0.75, accuracy: 0.0001, "jitter adds up to 50%")
        XCTAssertNil(PortalBackoff.parseRetryAfter("not-a-number"))
        XCTAssertEqual(PortalBackoff.parseRetryAfter(" 7 "), 7)
    }

    // the portal retry loop, extracted so it is tested with no network, retries a transient
    // 5xx (or 429) and returns the eventual success, waiting once before each retry.
    func testPortalRetryLoopRetries5xxThenSucceeds() {
        let statuses = [503, 502, 200]
        var index = 0
        var waits = 0
        let (_, status) = PortalBackoff.retrying(
            maxRetries: 4,
            perform: { defer { index += 1 }; return (Data(), statuses[index], nil) },
            jitter: { 0 },
            wait: { _ in waits += 1; return true })
        XCTAssertEqual(status, 200, "retries the transient 5xx responses then returns the 200")
        XCTAssertEqual(waits, 2, "waited once before each of the two retries")
    }

    // a non-retryable status (any 4xx other than 429) is returned after a single attempt.
    func testPortalRetryLoopDoesNotRetryNonRetryableStatus() {
        var performs = 0
        let (_, status) = PortalBackoff.retrying(
            maxRetries: 4,
            perform: { performs += 1; return (Data(), 403, nil) },
            jitter: { 0 },
            wait: { _ in XCTFail("a 403 must not be retried"); return true })
        XCTAssertEqual(status, 403)
        XCTAssertEqual(performs, 1, "a non-retryable status is returned after a single attempt")
    }

    // a persistently failing server is retried exactly maxRetries times, then its last error
    // status is returned rather than looping forever.
    func testPortalRetryLoopStopsAtMaxRetries() {
        var performs = 0
        let (_, status) = PortalBackoff.retrying(
            maxRetries: 2,
            perform: { performs += 1; return (Data(), 500, nil) },
            jitter: { 0 },
            wait: { _ in true })
        XCTAssertEqual(status, 500, "the last error status is returned after the retries are exhausted")
        XCTAssertEqual(performs, 3, "one initial attempt plus maxRetries (2) retries")
    }

    // once the backoff wait is cancelled, no further retry happens and the last
    // response is returned at once.
    func testPortalRetryLoopStopsWhenWaitCancelled() {
        var performs = 0
        let (_, status) = PortalBackoff.retrying(
            maxRetries: 4,
            perform: { performs += 1; return (Data(), 429, nil) },
            jitter: { 0 },
            wait: { _ in false })
        XCTAssertEqual(status, 429, "a cancelled wait returns the last response at once")
        XCTAssertEqual(performs, 1, "no retry happens once the wait is cancelled")
    }

    private func accountID(_ index: Int) -> String { String(format: "%012d", 100000000000 + index) }
    private func manyAccountsJSON(count: Int) -> String {
        let entries = (0..<count).map { #"{"accountId":"\#(accountID($0))","accountName":"Acct\#($0)"}"# }
        return #"{"accountList":[\#(entries.joined(separator: ","))]}"#
    }
}

/// A tiny lock-guarded box so tests can share mutable state with concurrent portal callbacks without
/// a mock framework.
private final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value { lock.lock(); defer { lock.unlock() }; return stored }
    func mutate(_ transform: (inout Value) -> Void) { lock.lock(); transform(&stored); lock.unlock() }
}
