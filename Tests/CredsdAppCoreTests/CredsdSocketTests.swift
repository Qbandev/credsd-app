import XCTest
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@testable import CredsdAppCore

/// A fake transport: records every request line and answers from a closure.
private final class FakeTransport: CredsdTransport, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var requests: [[String: Any]] = []
    private var inFlight = 0
    private(set) var maxInFlight = 0
    private let answer: @Sendable (String, [String: String]) throws -> String
    private let delay: TimeInterval

    /// `answer(method, params)` returns the raw reply line.
    init(delay: TimeInterval = 0, answer: @escaping @Sendable (String, [String: String]) throws -> String) {
        self.answer = answer
        self.delay = delay
    }

    func exchange(line: Data, timeout: TimeInterval) throws -> Data {
        let object = try JSONSerialization.jsonObject(with: line) as? [String: Any] ?? [:]
        lock.lock(); requests.append(object); inFlight += 1; maxInFlight = max(maxInFlight, inFlight); lock.unlock()
        defer { lock.lock(); inFlight -= 1; lock.unlock() }
        if delay > 0 { Thread.sleep(forTimeInterval: delay) }
        let method = object["method"] as? String ?? ""
        let params = object["params"] as? [String: String] ?? [:]
        return Data(try answer(method, params).utf8)
    }
}

private func ok(_ result: String) -> String { #"{"jsonrpc":"2.0","id":1,"result":\#(result)}"# }
private func failure(code: Int = -32000, message: String = "m", data: String? = nil) -> String {
    #"{"jsonrpc":"2.0","id":1,"error":{"code":\#(code),"message":"\#(message)"\#(data.map { ",\"data\":" + $0 } ?? "")}}"#
}

/// `credential/logout`: the daemon's own answer decides whether the session is gone. A reply that is
/// not an answer (an error, a timeout, an unknown value) must never read as signed out.
final class CredsdSocketLogoutTests: XCTestCase {
    private func outcome(_ reply: @escaping @Sendable () throws -> String) -> LogoutOutcome {
        CredsdClient(transport: FakeTransport { _, _ in try reply() }).signOut(credential: "operator")
    }

    func testEveryProviderValueMapsToItsOutcome() {
        for provider in ["none", "ended", "token_rejected", "local_only"] {
            XCTAssertEqual(outcome { ok(#"{"signed_out":true,"provider":"\#(provider)"}"#) }, .signedOut, provider)
        }
        let local = outcome { ok(#"{"signed_out":true,"provider":"failed","start_url":"https://x.example/start"}"#) }
        guard case .signedOutLocalOnly(let reason) = local else { return XCTFail("failed provider must be local-only, got \(local)") }
        XCTAssertFalse(reason.contains("x.example"), "the start URL is never surfaced")
        XCTAssertTrue(local.isSignedOut)
    }

    func testAnUnknownProviderValueIsAFailure() {
        let unknown = outcome { ok(#"{"signed_out":true,"provider":"something_new"}"#) }
        XCTAssertFalse(unknown.isSignedOut)
    }

    func testErrorsAndSilenceAreFailures() {
        // a write-lock timeout (nothing was deleted), a missing credential and a dead daemon
        XCTAssertFalse(outcome { failure(data: #"{"code":"INTERNAL"}"#) }.isSignedOut)
        XCTAssertFalse(outcome { failure(data: #"{"code":"CREDENTIAL_NOT_FOUND"}"#) }.isSignedOut)
        XCTAssertFalse(outcome { throw CredsdSocketError.unreachable("no socket") }.isSignedOut)
        XCTAssertFalse(outcome { throw CredsdSocketError.timedOut }.isSignedOut)
    }

    func testRequestCarriesOnlyTheCredentialAndTheTimeout() throws {
        let fake = FakeTransport { _, _ in ok(#"{"signed_out":false,"provider":"none"}"#) }
        XCTAssertEqual(CredsdClient(transport: fake).signOut(credential: "operator"), .signedOut)
        let request = try XCTUnwrap(fake.requests.first)
        XCTAssertEqual(request["method"] as? String, "credential/logout")
        XCTAssertEqual(request["params"] as? [String: String], ["credential": "operator"])
    }
}

final class CredsdSocketClientTests: XCTestCase {
    private struct Echo: Decodable { let ok: Bool }

    func testRequestIsOneStrictJsonRpcLine() throws {
        let fake = FakeTransport { _, _ in ok(#"{"ok":true}"#) }
        _ = try CredsdClient(transport: fake).call("credential/roles", params: ["credential": "agent", "account_id": "111111111111"],
                                                    timeout: 5, as: Echo.self)
        let request = try XCTUnwrap(fake.requests.first)
        XCTAssertEqual(Set(request.keys), ["jsonrpc", "id", "method", "params"])
        XCTAssertEqual(request["jsonrpc"] as? String, "2.0")
        XCTAssertEqual(request["method"] as? String, "credential/roles")
        XCTAssertEqual(request["params"] as? [String: String], ["credential": "agent", "account_id": "111111111111"])
    }

    func testDomainErrorCodesMapToTypedErrors() {
        let table: [(String, CredsdSocketError)] = [
            (#"{"code":"REAUTH_REQUIRED"}"#, .reauthRequired),
            (#"{"code":"CREDENTIAL_NOT_FOUND"}"#, .credentialNotFound),
            (#"{"code":"CONFIG_DRIFTED"}"#, .configDrifted("m")),
            (#"{"code":"PROVIDER_REFUSED"}"#, .providerRefused("m")),
            (#"{"code":"PROVIDER_UNAVAILABLE"}"#, .providerUnavailable("m")),
            (#"{"code":"ROLE_SELECTION_UNSUPPORTED"}"#, .roleSelectionUnsupported),
            (#"{"code":"INTERNAL","reason":"result_too_large"}"#, .resultTooLarge),
            (#"{"code":"INTERNAL"}"#, .internalFailure("m")),
            (#"{"code":"SOMETHING_NEW"}"#, .rejected(code: "SOMETHING_NEW", message: "m")),
        ]
        for (data, expected) in table {
            let client = CredsdClient(transport: FakeTransport { _, _ in failure(data: data) })
            XCTAssertThrowsError(try client.call("credential/accounts", params: ["credential": "a"], timeout: 5, as: Echo.self), data) {
                XCTAssertEqual($0 as? CredsdSocketError, expected, data)
            }
        }
    }

    func testJsonRpcErrorWithoutDomainCodeIsRejectedByNumericCode() {
        let client = CredsdClient(transport: FakeTransport { _, _ in failure(code: -32602) })
        XCTAssertThrowsError(try client.call("credential/accounts", params: ["credential": "a"], timeout: 5, as: Echo.self)) {
            XCTAssertEqual($0 as? CredsdSocketError, .rejected(code: "-32602", message: "m"))
        }
    }

    func testGarbageAndWrongIdAreProtocolViolations() {
        for reply in ["not json", #"{"jsonrpc":"2.0","id":2,"result":{"ok":true}}"#, #"{"jsonrpc":"2.0","id":1}"#] {
            let client = CredsdClient(transport: FakeTransport { _, _ in reply })
            XCTAssertThrowsError(try client.call("credential/accounts", params: ["credential": "a"], timeout: 5, as: Echo.self), reply) {
                guard case .protocolViolation = $0 as? CredsdSocketError else { return XCTFail("\($0) for \(reply)") }
            }
        }
    }

    func testErrorDescriptionsMaskAccountIds() {
        XCTAssertFalse(CredsdSocketError.providerRefused("no account 123456789012 here").description.contains("123456789012"))
    }
}

final class CredsdSocketPathTests: XCTestCase {
    func testUserSocketWhenItIsASocketElseSystem() {
        let user = CredsdSocketPath.userSocket(home: "/Users/someone")
        XCTAssertEqual(CredsdSocketPath.resolve(home: "/Users/someone", isSocket: { $0 == user }), user)
        XCTAssertEqual(CredsdSocketPath.resolve(home: "/Users/someone", isSocket: { _ in false }), CredsdSocketPath.systemSocket)
    }

    #if os(macOS)
    func testMacPaths() {
        XCTAssertEqual(CredsdSocketPath.userSocket(home: "/Users/x"), "/Users/x/Library/Application Support/credsd/credsd.sock")
        XCTAssertEqual(CredsdSocketPath.systemSocket, "/var/run/credsd/credsd.sock")
        XCTAssertEqual(CredsdSocketPath.systemDataDir, "/Library/Application Support/credsd")
    }
    #else
    func testLinuxPaths() {
        XCTAssertEqual(CredsdSocketPath.userSocket(home: "/home/x"), "/home/x/.local/share/credsd/credsd.sock")
        XCTAssertEqual(CredsdSocketPath.userDataDir(home: "/home/x"), "/home/x/.local/share/credsd")
        XCTAssertEqual(CredsdSocketPath.systemDataDir, "/var/lib/credsd")
    }
    #endif

    func testIsSocketFileRejectsRegularFilesAndMissingPaths() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("credsd-path-\(UUID().uuidString)")
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertFalse(CredsdSocketPath.isSocketFile(file.path))
        XCTAssertFalse(CredsdSocketPath.isSocketFile(file.path + ".missing"))
    }
}

/// The real Unix-socket transport against a tiny in-process server on a short /tmp path.
final class UnixSocketTransportTests: XCTestCase {
    /// Binds a listener, accepts one connection on a background thread, reads a line and answers `reply`.
    /// `holdOpen` keeps the connection open and silent that long after the request, before the reply;
    /// `silentAfter` keeps it open and silent that long after the reply.
    private func serve(reply: Data, closeWithoutNewline: Bool = false, holdOpen: TimeInterval = 0,
                       silentAfter: TimeInterval = 0) throws -> (path: String, received: () -> Data) {
        let path = "/tmp/cd-\(UUID().uuidString.prefix(8)).sock"
        #if canImport(Darwin)
        let streamType = SOCK_STREAM
        #else
        let streamType = Int32(SOCK_STREAM.rawValue)
        #endif
        let listener = socket(AF_UNIX, streamType, 0)
        XCTAssertGreaterThanOrEqual(listener, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8CString)
        withUnsafeMutableBytes(of: &address.sun_path) { destination in bytes.withUnsafeBytes { destination.copyMemory(from: $0) } }
        // inside an XCTestCase a bare `bind` is NSObject's instance method on macOS, so name the C function
        #if canImport(Darwin)
        let systemBind = Darwin.bind
        #else
        let systemBind = Glibc.bind
        #endif
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { systemBind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        XCTAssertEqual(bound, 0)
        XCTAssertEqual(listen(listener, 1), 0)
        addTeardownBlock { close(listener); unlink(path) }
        let box = ReceivedBox()
        Thread.detachNewThread {
            let connection = accept(listener, nil, nil)
            guard connection >= 0 else { return }
            defer { close(connection) }
            // the client may hang up mid-reply (the oversize case): a write to it must fail, not kill the run.
            #if canImport(Darwin)
            var noSigPipe: Int32 = 1
            setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            let sendFlags: Int32 = 0
            #else
            let sendFlags = Int32(MSG_NOSIGNAL)
            #endif
            var chunk = [UInt8](repeating: 0, count: 4096)
            var request = Data()
            while !request.contains(0x0A) {
                let count = recv(connection, &chunk, chunk.count, 0)
                if count <= 0 { break }
                request.append(chunk, count: count)
            }
            box.set(request)
            if holdOpen > 0 { Thread.sleep(forTimeInterval: holdOpen) }
            var sent = 0
            reply.withUnsafeBytes { buffer in
                while sent < reply.count {
                    let count = send(connection, buffer.baseAddress! + sent, reply.count - sent, sendFlags)
                    if count <= 0 { break }
                    sent += count
                }
            }
            if silentAfter > 0 { Thread.sleep(forTimeInterval: silentAfter) }
        }
        return (path, { box.get() })
    }

    private final class ReceivedBox: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        func set(_ value: Data) { lock.lock(); data = value; lock.unlock() }
        func get() -> Data { lock.lock(); defer { lock.unlock() }; return data }
    }

    func testRoundTripSendsOneNewlineTerminatedLine() throws {
        let server = try serve(reply: Data("{\"ok\":true}\n".utf8))
        XCTAssertTrue(CredsdSocketPath.isSocketFile(server.path))
        let reply = try UnixSocketTransport(path: server.path).exchange(line: Data("ping".utf8), timeout: 5)
        XCTAssertEqual(String(decoding: reply, as: UTF8.self), "{\"ok\":true}")
        XCTAssertEqual(String(decoding: server.received(), as: UTF8.self), "ping\n")
    }

    func testReplyOverOneMiBIsAProtocolViolation() throws {
        let server = try serve(reply: Data(repeating: 0x61, count: UnixSocketTransport.maxLineBytes + 70_000))
        XCTAssertThrowsError(try UnixSocketTransport(path: server.path).exchange(line: Data("x".utf8), timeout: 5)) {
            guard case .protocolViolation = $0 as? CredsdSocketError else { return XCTFail("\($0)") }
        }
    }

    func testConnectionClosedBeforeNewlineIsAProtocolViolation() throws {
        let server = try serve(reply: Data("{\"partial\"".utf8))
        XCTAssertThrowsError(try UnixSocketTransport(path: server.path).exchange(line: Data("x".utf8), timeout: 5)) {
            guard case .protocolViolation = $0 as? CredsdSocketError else { return XCTFail("\($0)") }
        }
    }

    /// The exit teardown hands each credential what is left of one budget, so a call can get under a
    /// second. A zero socket timeout means "wait forever", so that must still be a real timeout.
    func testASubSecondTimeoutTimesOutInsteadOfWaitingForever() throws {
        let server = try serve(reply: Data(), holdOpen: 4)
        let started = Date()
        XCTAssertThrowsError(try UnixSocketTransport(path: server.path).exchange(line: Data("x".utf8), timeout: 0.5)) {
            guard case .timedOut = $0 as? CredsdSocketError else { return XCTFail("\($0)") }
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
    }

    /// The timeout covers the whole exchange. A reply that stops partway must not restart the wait:
    /// at quit, every call shares one 5-second budget.
    func testAPartialReplyDoesNotExtendTheTimeout() throws {
        let server = try serve(reply: Data("{\"partial\"".utf8), holdOpen: 0.8, silentAfter: 4)
        let started = Date()
        XCTAssertThrowsError(try UnixSocketTransport(path: server.path).exchange(line: Data("x".utf8), timeout: 1)) {
            guard case .timedOut = $0 as? CredsdSocketError else { return XCTFail("\($0)") }
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.4)
    }

    func testMissingSocketIsUnreachable() {
        XCTAssertThrowsError(try UnixSocketTransport(path: "/tmp/cd-missing-\(UUID().uuidString.prefix(8)).sock")
            .exchange(line: Data("x".utf8), timeout: 5)) {
            guard case .unreachable = $0 as? CredsdSocketError else { return XCTFail("\($0)") }
        }
    }
}

final class CredsdSocketDiscoveryTests: XCTestCase {
    private let ids = ["111111111111", "222222222222", "333333333333", "444444444444"]

    private func accountsReply() -> String {
        ok(#"{"credential":"agent","accounts":["#
           + ids.enumerated().map { #"{"id":"\#($1)","name":"acct-\#($0)","email":"e","servable":true}"# }.joined(separator: ",")
           + "]}")
    }

    private func transport(delay: TimeInterval = 0, rolesFailFor: String? = nil) -> FakeTransport {
        let accounts = accountsReply()
        return FakeTransport(delay: delay) { method, params in
            switch method {
            case "credential/accounts": return accounts
            case "credential/roles":
                if params["account_id"] == rolesFailFor { return failure(data: #"{"code":"PROVIDER_REFUSED"}"#) }
                return ok(#"{"credential":"agent","account_id":"\#(params["account_id"] ?? "")","roles":[{"name":"ReadOnly","servable":true},{"name":"Admin","servable":false}]}"#)
            default: return failure(code: -32601)
            }
        }
    }

    func testListsEveryAccountWithAllItsRolesAndStrictParams() throws {
        let fake = transport()
        let accounts = try CredsdSocketDiscovery(client: CredsdClient(transport: fake))
            .discoverAccounts(credential: "agent", control: DiscoveryControl())
        XCTAssertEqual(accounts.map(\.accountID), ids)
        XCTAssertEqual(accounts.map(\.accountName), ["acct-0", "acct-1", "acct-2", "acct-3"])
        XCTAssertEqual(accounts[0].roles, ["ReadOnly", "Admin"])
        let methods = fake.requests.compactMap { $0["method"] as? String }
        XCTAssertEqual(methods.first, "credential/accounts")
        XCTAssertEqual(methods.filter { $0 == "credential/roles" }.count, ids.count)
        for request in fake.requests {
            let keys = Set((request["params"] as? [String: String] ?? [:]).keys)
            XCTAssertEqual(keys, request["method"] as? String == "credential/accounts" ? ["credential"] : ["credential", "account_id"])
        }
    }

    func testRolesCallsRunAtMostTwoAtOnce() throws {
        let fake = transport(delay: 0.05)
        _ = try CredsdSocketDiscovery(client: CredsdClient(transport: fake))
            .discoverAccounts(credential: "agent", control: DiscoveryControl())
        XCTAssertLessThanOrEqual(fake.maxInFlight, 2)
        XCTAssertGreaterThanOrEqual(fake.maxInFlight, 1)
    }

    func testProgressReachesTheAccountCount() throws {
        final class Progress: @unchecked Sendable { let lock = NSLock(); var last = 0; var total = 0 }
        let progress = Progress()
        _ = try CredsdSocketDiscovery(client: CredsdClient(transport: transport()))
            .discoverAccounts(credential: "agent", control: DiscoveryControl(onProgress: { done, total in
                progress.lock.lock(); progress.last = max(progress.last, done); progress.total = total; progress.lock.unlock()
            }))
        XCTAssertEqual(progress.last, ids.count)
        XCTAssertEqual(progress.total, ids.count)
    }

    func testCancelStopsAndThrowsCancelled() {
        final class Flag: @unchecked Sendable { let lock = NSLock(); var on = false }
        let flag = Flag()
        let control = DiscoveryControl(onProgress: { _, _ in flag.lock.lock(); flag.on = true; flag.lock.unlock() },
                                       isCancelled: { flag.lock.lock(); defer { flag.lock.unlock() }; return flag.on })
        XCTAssertThrowsError(try CredsdSocketDiscovery(client: CredsdClient(transport: transport(delay: 0.02)))
            .discoverAccounts(credential: "agent", control: control)) {
            XCTAssertEqual($0 as? DiscoveryError, .cancelled)
        }
    }

    func testReauthRequiredOnAccountsIsThrown() {
        let fake = FakeTransport { _, _ in failure(data: #"{"code":"REAUTH_REQUIRED"}"#) }
        XCTAssertThrowsError(try CredsdSocketDiscovery(client: CredsdClient(transport: fake))
            .discoverAccounts(credential: "agent", control: DiscoveryControl())) {
            XCTAssertEqual($0 as? CredsdSocketError, .reauthRequired)
        }
    }

    func testARolesFailureStopsTheRunWithThatError() {
        XCTAssertThrowsError(try CredsdSocketDiscovery(client: CredsdClient(transport: transport(rolesFailFor: ids[1])))
            .discoverAccounts(credential: "agent", control: DiscoveryControl())) {
            XCTAssertEqual($0 as? CredsdSocketError, .providerRefused("m"))
        }
    }

    func testAMalformedAccountIdIsAProtocolViolation() {
        let fake = FakeTransport { _, _ in ok(#"{"credential":"agent","accounts":[{"id":"12ab","name":"n"}]}"#) }
        XCTAssertThrowsError(try CredsdSocketDiscovery(client: CredsdClient(transport: fake))
            .discoverAccounts(credential: "agent", control: DiscoveryControl())) {
            guard case .protocolViolation = $0 as? CredsdSocketError else { return XCTFail("\($0)") }
        }
    }

    func testAnEmptyAccountListIsAnEmptyResult() throws {
        let fake = FakeTransport { _, _ in ok(#"{"credential":"agent","accounts":[]}"#) }
        XCTAssertEqual(try CredsdSocketDiscovery(client: CredsdClient(transport: fake))
            .discoverAccounts(credential: "agent", control: DiscoveryControl()), [])
    }
}
