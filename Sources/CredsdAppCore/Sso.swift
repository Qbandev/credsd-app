import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Minimal SHA-1, used only to locate the AWS CLI's SSO token cache file. The AWS CLI names the
/// file `~/.aws/sso/cache/<sha1(sso_session_name)>.json`. SHA-1 here is a file-naming convention,
/// not a security primitive, so a tiny self-contained implementation avoids a dependency and works
/// on Linux and macOS alike.
enum SHA1 {
    static func hexDigest(_ message: String) -> String {
        var message = Array(message.utf8)
        let originalBitLength = UInt64(message.count) * 8
        message.append(0x80)
        while message.count % 64 != 56 { message.append(0) }
        for shift in stride(from: 56, through: 0, by: -8) {
            message.append(UInt8((originalBitLength >> UInt64(shift)) & 0xff))
        }
        var h0: UInt32 = 0x67452301, h1: UInt32 = 0xEFCDAB89, h2: UInt32 = 0x98BADCFE
        var h3: UInt32 = 0x10325476, h4: UInt32 = 0xC3D2E1F0
        for chunkStart in stride(from: 0, to: message.count, by: 64) {
            var w = [UInt32](repeating: 0, count: 80)
            for i in 0..<16 {
                let base = chunkStart + i * 4
                w[i] = (UInt32(message[base]) << 24) | (UInt32(message[base + 1]) << 16)
                    | (UInt32(message[base + 2]) << 8) | UInt32(message[base + 3])
            }
            for i in 16..<80 {
                w[i] = rotl(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1)
            }
            var a = h0, b = h1, c = h2, d = h3, e = h4
            for i in 0..<80 {
                let (f, k): (UInt32, UInt32)
                switch i {
                case 0..<20: (f, k) = ((b & c) | (~b & d), 0x5A827999)
                case 20..<40: (f, k) = (b ^ c ^ d, 0x6ED9EBA1)
                case 40..<60: (f, k) = ((b & c) | (b & d) | (c & d), 0x8F1BBCDC)
                default: (f, k) = (b ^ c ^ d, 0xCA62C1D6)
                }
                let temp = rotl(a, 5) &+ f &+ e &+ k &+ w[i]
                e = d; d = c; c = rotl(b, 30); b = a; a = temp
            }
            h0 = h0 &+ a; h1 = h1 &+ b; h2 = h2 &+ c; h3 = h3 &+ d; h4 = h4 &+ e
        }
        return [h0, h1, h2, h3, h4].map { String(format: "%08x", $0) }.joined()
    }

    private static func rotl(_ value: UInt32, _ amount: UInt32) -> UInt32 {
        (value << amount) | (value >> (32 - amount))
    }
}

/// Reads the AWS CLI's SSO access token into memory only, and can delete the single cache file for
/// one session (a scoped "logout"). credsd-app never logs, stores or displays the token.
public protocol SsoTokenStore: Sendable {
    /// The token for an sso-session in one `Data` buffer the caller owns and can zero, or nil if
    /// there is no readable, unexpired token. A token whose expiry is missing or unparseable is
    /// treated as expired (fail closed).
    func readAccessToken(sessionName: String, now: Date) -> Data?
    /// Removes just this session's cache file (scoped logout), leaving other sessions untouched.
    func removeCachedToken(sessionName: String)
    /// Whether a cache file exists for a session, regardless of token validity or expiry. Used only to
    /// record whether the user already owned this session's cache BEFORE credsd-app logs in: the app
    /// cleans up (server logout + scoped cache removal) ONLY a session it created from nothing, so a
    /// login that merely refreshes an existing (even expired) cache leaves the fresh token in place
    /// rather than destroying the login the user just completed.
    func cachedTokenFileExists(sessionName: String) -> Bool
}

extension SsoTokenStore {
    public func readAccessToken(sessionName: String) -> Data? {
        readAccessToken(sessionName: sessionName, now: Date())
    }
}

public struct FileSsoTokenStore: SsoTokenStore {
    private let cacheDirectory: URL
    public init(cacheDirectory: URL? = nil) {
        self.cacheDirectory = cacheDirectory
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".aws/sso/cache")
    }

    func cacheFileURL(sessionName: String) -> URL {
        cacheDirectory.appendingPathComponent("\(SHA1.hexDigest(sessionName)).json")
    }

    public func readAccessToken(sessionName: String, now: Date) -> Data? {
        let url = cacheFileURL(sessionName: sessionName)
        guard let data = try? Data(contentsOf: url),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }
        // Fail closed: require an expiry that parses and is still in the future.
        guard let expiresAt = object["expiresAt"] as? String,
              let expiry = Self.parseExpiry(expiresAt), expiry > now else {
            return nil
        }
        guard let token = object["accessToken"] as? String, !token.isEmpty else { return nil }
        return Data(token.utf8)
    }

    public func removeCachedToken(sessionName: String) {
        try? FileManager.default.removeItem(at: cacheFileURL(sessionName: sessionName))
    }

    public func cachedTokenFileExists(sessionName: String) -> Bool {
        FileManager.default.fileExists(atPath: cacheFileURL(sessionName: sessionName).path)
    }

    static func parseExpiry(_ value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }
}

/// Calls the IAM Identity Center portal API (ListAccounts / ListAccountRoles / Logout). The access
/// token is passed in one `Data` buffer and sent only in the `x-amz-sso_bearer_token` header, never
/// on argv, never logged.
/// Refs: https://docs.aws.amazon.com/singlesignon/latest/PortalAPIReference/API_ListAccounts.html
///       https://docs.aws.amazon.com/singlesignon/latest/PortalAPIReference/API_ListAccountRoles.html
///       https://docs.aws.amazon.com/singlesignon/latest/PortalAPIReference/API_Logout.html
public protocol PortalClient: Sendable {
    func listAccounts(token: Data, region: String) throws -> String
    func listAccountRoles(token: Data, region: String, accountID: String) throws -> String
    /// Invalidates the token server-side (portal Logout API). Best-effort cleanup.
    func logout(token: Data, region: String) throws
}

/// Pure throttling-backoff math for the portal client, kept separate so it is
/// unit-tested without any network. A 429 is retried after the server's `Retry-After` when it gives
/// one, otherwise after an exponentially growing delay (capped) with jitter so concurrent callers do
/// not retry in lockstep.
/// Ref: https://developer.mozilla.org/en-US/docs/Web/HTTP/Reference/Headers/Retry-After
enum PortalBackoff {
    static let base: TimeInterval = 0.5
    static let cap: TimeInterval = 8
    /// a server `Retry-After` is honored but never blindly — a hostile or buggy value can
    /// otherwise park discovery for minutes, so it is clamped to this ceiling.
    static let retryAfterCap: TimeInterval = 30

    /// `attempt` is 1 for the first retry. `jitter` in [0, 0.5] scales the exponential delay up by up
    /// to 50%. A positive `retryAfter` wins, but is clamped to `retryAfterCap`.
    static func delay(attempt: Int, retryAfter: TimeInterval?, jitter: Double) -> TimeInterval {
        if let retryAfter, retryAfter > 0 { return min(retryAfter, retryAfterCap) }
        let exponential = min(cap, base * pow(2, Double(max(0, attempt - 1))))
        return exponential * (1 + jitter)
    }

    /// Sleeps `delay` seconds in short slices so a cancellation is noticed within ~0.2s rather than
    /// after the whole backoff elapses. Returns false if cancelled before the delay ended.
    @discardableResult
    static func sleep(_ delay: TimeInterval, shouldCancel: () -> Bool) -> Bool {
        let slice: TimeInterval = 0.2
        var remaining = delay
        while remaining > 0 {
            if shouldCancel() { return false }
            let step = Swift.min(slice, remaining)
            Thread.sleep(forTimeInterval: step)
            remaining -= step
        }
        return !shouldCancel()
    }

    /// Parses a `Retry-After` header expressed as whole seconds. A date form (also valid HTTP) is not
    /// honored here; the caller then falls back to the exponential delay.
    static func parseRetryAfter(_ header: String?) -> TimeInterval? {
        guard let header = header?.trimmingCharacters(in: .whitespaces), let seconds = TimeInterval(header),
              seconds > 0 else { return nil }
        return seconds
    }

    /// Whether an HTTP status is worth retrying: throttling (429) or a transient server error (5xx).
    /// Everything else (including 4xx other than 429) is returned to the caller unchanged.
    static func isRetryableStatus(_ status: Int) -> Bool {
        status == 429 || (500...599).contains(status)
    }

    /// The portal client's retry loop with no network in it, so it is unit-tested directly.
    /// `perform` runs one attempt and returns its (data, status, Retry-After). A retryable status is
    /// retried up to `maxRetries` times, waiting `wait(delay)` between attempts; `wait` returns false
    /// to abandon the wait (cancellation), after which the last response is returned at once. `jitter`
    /// defaults to the production random jitter but is injectable so tests stay deterministic.
    static func retrying(
        maxRetries: Int,
        perform: () throws -> (Data, Int, TimeInterval?),
        jitter: () -> Double = { Double.random(in: 0...0.5) },
        wait: (TimeInterval) -> Bool
    ) rethrows -> (Data, Int) {
        var attempt = 0
        while true {
            let (data, status, retryAfter) = try perform()
            guard isRetryableStatus(status), attempt < maxRetries else { return (data, status) }
            attempt += 1
            let seconds = delay(attempt: attempt, retryAfter: retryAfter, jitter: jitter())
            guard wait(seconds) else { return (data, status) }
        }
    }
}

public struct UrlSessionPortalClient: PortalClient {
    /// a cancellation source so a throttling/5xx backoff wait can be abandoned when the user
    /// cancels Update account list. Defaults to "never cancel" so existing call sites are unchanged.
    private let isCancelled: @Sendable () -> Bool
    public init(isCancelled: @escaping @Sendable () -> Bool = { false }) { self.isCancelled = isCancelled }

    public func listAccounts(token: Data, region: String) throws -> String {
        let merged = try pagedList(path: "/assignment/accounts", query: [:], listKey: "accountList",
                                   token: token, region: region)
        return try serialize(["accountList": merged])
    }

    public func listAccountRoles(token: Data, region: String, accountID: String) throws -> String {
        let merged = try pagedList(path: "/assignment/roles", query: ["account_id": accountID], listKey: "roleList",
                                   token: token, region: region)
        return try serialize(["roleList": merged])
    }

    /// Pagination is capped so a server that keeps handing out tokens can never loop forever.
    private static let maxPortalPages = 100

    public func logout(token: Data, region: String) throws {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "portal.sso.\(region).amazonaws.com"
        components.path = "/logout"
        guard let url = components.url else { throw DiscoveryError.commandFailed("Could not build portal URL.") }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue(String(decoding: token, as: UTF8.self), forHTTPHeaderField: "x-amz-sso_bearer_token")
        // surface the HTTP status; a non-2xx result means the server session was not ended.
        let (_, status) = try sendWithRetry(request)
        guard (200..<300).contains(status) else {
            throw DiscoveryError.commandFailed("could not end the SSO session on the server (HTTP \(status)).")
        }
    }

    private func pagedList(path: String, query: [String: String], listKey: String,
                           token: Data, region: String) throws -> [[String: Any]] {
        var items: [[String: Any]] = []
        var nextToken: String?
        var seenTokens = Set<String>()
        var pages = 0
        repeat {
            pages += 1
            var components = URLComponents()
            components.scheme = "https"
            components.host = "portal.sso.\(region).amazonaws.com"
            components.path = path
            var queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
            queryItems.append(URLQueryItem(name: "max_result", value: "100"))
            if let nextToken { queryItems.append(URLQueryItem(name: "next_token", value: nextToken)) }
            components.queryItems = queryItems
            guard let url = components.url else { throw DiscoveryError.commandFailed("Could not build portal URL.") }

            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            request.setValue(String(decoding: token, as: UTF8.self), forHTTPHeaderField: "x-amz-sso_bearer_token")
            let (data, status) = try sendWithRetry(request)
            guard status == 200 else {
                throw DiscoveryError.commandFailed("Portal API \(path) returned HTTP \(status).")
            }
            guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                throw DiscoveryError.invalidOutput("Portal API \(path) returned non-JSON.")
            }
            if let page = object[listKey] as? [[String: Any]] { items.append(contentsOf: page) }
            // D-stop on an empty or repeated nextToken, so a buggy server cannot spin forever.
            if let next = object["nextToken"] as? String, !next.isEmpty, seenTokens.insert(next).inserted {
                nextToken = next
            } else {
                nextToken = nil
            }
        } while nextToken != nil && pages < Self.maxPortalPages
        return items
    }

    /// Sends a request and retries a throttled (429) or transient server (5xx) response, honoring the
    /// server's `Retry-After` header (clamped) when present and otherwise backing off
    /// exponentially with jitter. The backoff wait is cancellable: if the
    /// user cancels mid-wait, the last response is returned at once instead of sleeping it out. More
    /// retries than a single request because discovery now runs account-role reads concurrently.
    private func sendWithRetry(_ request: URLRequest, maxRetries: Int = 4) throws -> (Data, Int) {
        // The retry decision and loop live in PortalBackoff.retrying so they are tested
        // without a network; here we only supply the one real attempt and the cancellable wait.
        try PortalBackoff.retrying(
            maxRetries: maxRetries,
            perform: { try send(request) },
            wait: { PortalBackoff.sleep($0, shouldCancel: isCancelled) }
        )
    }

    private final class Box: @unchecked Sendable {
        var data = Data()
        var status = 0
        var retryAfter: TimeInterval?
        var failure: Error?
    }

    /// An ephemeral URLSession so the bearer token and the account list are never written to the
    /// shared on-disk URL cache, cookie store or credential store ("never disk"). The
    /// session is invalidated right after the request.
    /// Ref: https://developer.apple.com/documentation/foundation/urlsessionconfiguration/ephemeral
    private func send(_ request: URLRequest) throws -> (Data, Int, TimeInterval?) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let semaphore = DispatchSemaphore(value: 0)
        let box = Box()
        session.dataTask(with: request) { data, response, error in
            box.failure = error
            if let data { box.data = data }
            if let http = response as? HTTPURLResponse {
                box.status = http.statusCode
                box.retryAfter = PortalBackoff.parseRetryAfter(http.value(forHTTPHeaderField: "Retry-After"))
            }
            semaphore.signal()
        }.resume()
        semaphore.wait()
        if let failure = box.failure { throw DiscoveryError.commandFailed("Portal API request failed: \(failure.localizedDescription)") }
        return (box.data, box.status, box.retryAfter)
    }

    private func serialize(_ object: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: object)
        return String(decoding: data, as: UTF8.self)
    }
}
