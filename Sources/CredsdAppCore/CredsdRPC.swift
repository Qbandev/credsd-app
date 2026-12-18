import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Why a credsd socket call failed. Messages are masked (12-digit account ids) before they are shown.
public enum CredsdSocketError: Error, Equatable, CustomStringConvertible {
    /// No daemon answered on the socket (missing socket, refused, closed early).
    case unreachable(String)
    case timedOut
    /// The reply was not a well-formed answer to this request (bad JSON, wrong id, line over the cap).
    case protocolViolation(String)
    /// `REAUTH_REQUIRED`: the credential holds no sign-in, or Identity Center refuses its token.
    case reauthRequired
    case credentialNotFound
    case configDrifted(String)
    case providerRefused(String)
    case providerUnavailable(String)
    case roleSelectionUnsupported
    /// `INTERNAL` with `data.reason` `result_too_large`: the listing does not fit one protocol line.
    case resultTooLarge
    case internalFailure(String)
    /// Any other domain or JSON-RPC error. An unrecognised code is a failure, never a success.
    case rejected(code: String, message: String)

    public var description: String {
        switch self {
        case .unreachable(let m): return AccountMasker.maskTwelveDigitIDs(in: "credsd is not reachable: \(m)")
        case .timedOut: return "credsd did not answer in time."
        case .protocolViolation(let m): return AccountMasker.maskTwelveDigitIDs(in: "credsd sent an unexpected reply: \(m)")
        case .reauthRequired: return "The credential has no valid sign-in."
        case .credentialNotFound: return "credsd does not know this credential."
        case .configDrifted(let m): return AccountMasker.maskTwelveDigitIDs(in: m)
        case .providerRefused(let m): return AccountMasker.maskTwelveDigitIDs(in: m)
        case .providerUnavailable(let m): return AccountMasker.maskTwelveDigitIDs(in: m)
        case .roleSelectionUnsupported: return "This credential is not an IAM Identity Center sign-in, so it has no accounts or roles."
        case .resultTooLarge: return "The account list is too large for credsd to return in one reply."
        case .internalFailure(let m): return AccountMasker.maskTwelveDigitIDs(in: m)
        case .rejected(let code, let m): return AccountMasker.maskTwelveDigitIDs(in: "credsd refused the request (\(code)): \(m)")
        }
    }
}

/// What a `credential/logout` call actually did. Only the daemon's own answer says whether the
/// local session is gone, so anything that is not an answer (daemon unreachable, a write-lock
/// timeout where nothing was deleted, a timeout) is a failure and never "signed out".
/// Ref: https://github.com/aws/credential-daemon tag v0.4.0 — `docs/reference/api.md` `credential/logout`;
/// the provider values and their meaning mirror `creds logout` (`logout_report`, main.rs).
public enum LogoutOutcome: Sendable, Equatable {
    /// The local session is deleted (and SSO ended it, rejected the token, or there was nothing to end).
    case signedOut
    /// The local session is deleted, but SSO did not end its own session, which may still be live.
    case signedOutLocalOnly(String)
    /// Anything else, including a timeout: the session may still be live.
    case failed(String)

    public var isSignedOut: Bool {
        if case .failed = self { return false }
        return true
    }

    /// The outcome for the `provider` value of a successful reply. An unknown value is a failure.
    init(provider: String) {
        switch provider {
        case "none", "ended", "token_rejected", "local_only":
            self = .signedOut
        case "failed":
            self = .signedOutLocalOnly("SSO did not end the session, which may still be live.")
        default:
            self = .failed("credsd reported an unknown sign-out result (\(provider)).")
        }
    }
}

/// One request line out, one reply line back. The real transport is a Unix socket; tests use a fake.
public protocol CredsdTransport: Sendable {
    func exchange(line: Data, timeout: TimeInterval) throws -> Data
}

/// A minimal credsd JSON-RPC 2.0 client: one connection and one request per call, line-delimited,
/// strict params. No dependency and no state, so a call can run on any thread.
/// Ref: https://github.com/aws/credential-daemon tag v0.4.0 — `docs/reference/api.md` "Envelope".
public struct CredsdClient: Sendable {
    private let transport: CredsdTransport
    public init(transport: CredsdTransport) { self.transport = transport }

    /// The client for the daemon the `creds` child would reach.
    public static func live() -> CredsdClient {
        CredsdClient(transport: UnixSocketTransport(path: CredsdSocketPath.resolve()))
    }

    private struct Request: Encodable {
        let jsonrpc = "2.0"
        let id = 1
        let method: String
        let params: [String: String]
    }

    private struct Reply<Result: Decodable>: Decodable {
        let id: Int?
        let result: Result?
        let error: RpcError?
    }

    private struct RpcError: Decodable {
        let code: Int
        let message: String
        let data: Detail?
        struct Detail: Decodable { let code: String?; let reason: String? }
    }

    public func call<Result: Decodable>(_ method: String, params: [String: String], timeout: TimeInterval,
                                        as type: Result.Type) throws -> Result {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let line = try encoder.encode(Request(method: method, params: params))
        let reply: Reply<Result>
        do {
            reply = try JSONDecoder().decode(Reply<Result>.self, from: try transport.exchange(line: line, timeout: timeout))
        } catch let error as CredsdSocketError {
            throw error
        } catch {
            throw CredsdSocketError.protocolViolation("the reply was not valid JSON for \(method)")
        }
        guard reply.id == 1 || reply.error != nil else {
            throw CredsdSocketError.protocolViolation("the reply id did not match the request")
        }
        if let error = reply.error { throw Self.map(error) }
        guard let result = reply.result else {
            throw CredsdSocketError.protocolViolation("the reply had neither a result nor an error")
        }
        return result
    }

    private static func map(_ error: RpcError) -> CredsdSocketError {
        guard let code = error.data?.code else {
            return .rejected(code: String(error.code), message: error.message)
        }
        switch code {
        case "REAUTH_REQUIRED": return .reauthRequired
        case "CREDENTIAL_NOT_FOUND": return .credentialNotFound
        case "CONFIG_DRIFTED": return .configDrifted(error.message)
        case "PROVIDER_REFUSED": return .providerRefused(error.message)
        case "PROVIDER_UNAVAILABLE": return .providerUnavailable(error.message)
        case "ROLE_SELECTION_UNSUPPORTED": return .roleSelectionUnsupported
        case "INTERNAL":
            return error.data?.reason == "result_too_large" ? .resultTooLarge : .internalFailure(error.message)
        default: return .rejected(code: code, message: error.message)
        }
    }
}

extension CredsdClient {
    private struct LogoutReply: Decodable { let provider: String }

    /// Signs `credential` out of credsd (`credential/logout`). The daemon waits up to 10 s for its
    /// write lock and up to 30 s for SSO to end the session before it deletes the local one, so the
    /// default timeout covers both. Never throws: a timeout or a daemon that is not there is a
    /// `.failed`, so no caller can read it as signed out.
    public func signOut(credential: String, timeout: TimeInterval = 45) -> LogoutOutcome {
        Diagnostics.shared.event(.creds, "credsd.logout.start", "credential=\(credential)", level: .notice)
        let outcome: LogoutOutcome
        do {
            let reply = try call("credential/logout", params: ["credential": credential], timeout: timeout, as: LogoutReply.self)
            outcome = LogoutOutcome(provider: reply.provider)
        } catch {
            outcome = .failed("\(error)")
        }
        Diagnostics.shared.event(.creds, "credsd.logout.end", fields: [.flag("signedOut", outcome.isSignedOut)],
                                 level: outcome.isSignedOut ? .notice : .error)
        return outcome
    }
}

/// Dials a Unix socket path, sends one line and reads one line (at most `maxLineBytes`).
public struct UnixSocketTransport: CredsdTransport {
    /// credsd refuses a line over 1 MiB, and a client bounds the line it reads to the same limit.
    public static let maxLineBytes = 1 << 20

    public let path: String
    public init(path: String) { self.path = path }

    /// `timeout` bounds the whole exchange, not each step: at quit every call shares one budget.
    public func exchange(line: Data, timeout: TimeInterval) throws -> Data {
        let deadline = Date().addingTimeInterval(timeout)
        let descriptor = try connectedSocket(timeout: timeout)
        defer { close(descriptor) }
        try writeAll(line + Data([0x0A]), on: descriptor, deadline: deadline)
        return try readLine(from: descriptor, deadline: deadline)
    }

    /// Sets a send or receive timeout. A zero timeval means "never time out", so a budget under a
    /// millisecond must not round down to it.
    private static func setTimeout(_ option: Int32, _ timeout: TimeInterval, on descriptor: Int32) {
        let seconds = max(timeout, 0.001)
        var wait = timeval(tv_sec: Int(seconds), tv_usec: .init((seconds - seconds.rounded(.down)) * 1_000_000))
        setsockopt(descriptor, SOL_SOCKET, option, &wait, socklen_t(MemoryLayout<timeval>.size))
    }

    private func connectedSocket(timeout: TimeInterval) throws -> Int32 {
        #if canImport(Darwin)
        let streamType = SOCK_STREAM
        #else
        let streamType = Int32(SOCK_STREAM.rawValue)
        #endif
        let descriptor = socket(AF_UNIX, streamType, 0)
        guard descriptor >= 0 else { throw CredsdSocketError.unreachable("could not create a socket") }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8CString)
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
            close(descriptor)
            throw CredsdSocketError.unreachable("the socket path is too long")
        }
        withUnsafeMutableBytes(of: &address.sun_path) { destination in
            bytes.withUnsafeBytes { destination.copyMemory(from: $0) }
        }
        Self.setTimeout(SO_RCVTIMEO, timeout, on: descriptor)
        Self.setTimeout(SO_SNDTIMEO, timeout, on: descriptor)
        #if canImport(Darwin)
        var noSigPipe: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        #endif
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else {
            close(descriptor)
            throw CredsdSocketError.unreachable(String(cString: strerror(errno)))
        }
        return descriptor
    }

    private func writeAll(_ data: Data, on descriptor: Int32, deadline: Date) throws {
        #if canImport(Darwin)
        let flags: Int32 = 0
        #else
        let flags = Int32(MSG_NOSIGNAL)
        #endif
        var sent = 0
        try data.withUnsafeBytes { buffer in
            while sent < data.count {
                let left = deadline.timeIntervalSinceNow
                if left <= 0 { throw CredsdSocketError.timedOut }
                // like the read, each send waits only for what is left of the one deadline
                Self.setTimeout(SO_SNDTIMEO, left, on: descriptor)
                let count = send(descriptor, buffer.baseAddress! + sent, data.count - sent, flags)
                if count < 0 {
                    throw errno == EAGAIN || errno == EWOULDBLOCK ? CredsdSocketError.timedOut
                        : CredsdSocketError.unreachable(String(cString: strerror(errno)))
                }
                sent += count
            }
        }
    }

    private func readLine(from descriptor: Int32, deadline: Date) throws -> Data {
        var received = Data()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            if let newline = received.firstIndex(of: 0x0A), newline <= Self.maxLineBytes {
                return received.prefix(upTo: newline)
            }
            if received.count > Self.maxLineBytes {
                throw CredsdSocketError.protocolViolation("the reply line is over 1 MiB")
            }
            let left = deadline.timeIntervalSinceNow
            if left <= 0 { throw CredsdSocketError.timedOut }
            // each wait gets only what is left, so a reply that stops partway cannot restart the clock
            Self.setTimeout(SO_RCVTIMEO, left, on: descriptor)
            let count = recv(descriptor, &chunk, chunk.count, 0)
            if count < 0 {
                throw errno == EAGAIN || errno == EWOULDBLOCK ? CredsdSocketError.timedOut
                    : CredsdSocketError.unreachable(String(cString: strerror(errno)))
            }
            if count == 0 { throw CredsdSocketError.protocolViolation("the connection closed before a full reply") }
            received.append(chunk, count: count)
        }
    }
}
