import Foundation

/// The device code and verification host surfaced from `creds login`. The code is shown to the
/// user so they can confirm it matches the browser page; it is never logged or persisted.
public struct DeviceCodeDisplay: Sendable, Equatable {
    public let code: String
    public let verificationHost: String?

    public init(code: String, verificationHost: String?) {
        self.code = code
        self.verificationHost = verificationHost
    }
}

/// Consumes `creds login` stderr lines in order and produces a `DeviceCodeDisplay` once the code
/// appears. credsd prints the "visit: https://…" line BEFORE the code line, so the host is
/// remembered and attached to the code when it arrives. Nothing here is logged.
public struct DeviceCodeTracker: Sendable, Equatable {
    private var host: String?
    private var code: String?

    public init() {}

    /// Feeds one stderr line. Returns the current display once a code has been seen (so the host
    /// from an earlier line is carried through), otherwise nil.
    @discardableResult
    public mutating func consume(_ line: String) -> DeviceCodeDisplay? {
        if let foundHost = DeviceCodePrompt.verificationHost(in: line) { host = foundHost }
        if let foundCode = DeviceCodePrompt.userCode(in: line) { code = foundCode }
        return display
    }

    public var display: DeviceCodeDisplay? {
        guard let code else { return nil }
        return DeviceCodeDisplay(code: code, verificationHost: host)
    }
}
