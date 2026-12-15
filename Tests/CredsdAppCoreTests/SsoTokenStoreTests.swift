import XCTest
@testable import CredsdAppCore

/// The AWS CLI SSO token cache reader. Security property: it fails CLOSED — a missing, expired, or
/// unparseable-expiry token yields nil — and reads an unexpired token into memory only. The cache
/// file is named by sha1(session), and a scoped logout removes just that one file.
final class SsoTokenStoreTests: XCTestCase {
    private func cacheDir() -> URL { makeTempDir() }

    private func write(_ json: String, session: String, in dir: URL) throws {
        let name = "\(SHA1.hexDigest(session)).json"
        try json.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    func testReadsUnexpiredTokenIntoMemory() throws {
        let dir = cacheDir()
        try write(#"{"accessToken":"tok-abc","expiresAt":"2999-01-01T00:00:00Z"}"#, session: "corp", in: dir)
        let store = FileSsoTokenStore(cacheDirectory: dir)
        let token = store.readAccessToken(sessionName: "corp", now: Date())
        XCTAssertEqual(token.map { String(decoding: $0, as: UTF8.self) }, "tok-abc")
    }

    func testFailsClosedOnExpiredMissingAndUnparseableExpiry() throws {
        let dir = cacheDir()
        let store = FileSsoTokenStore(cacheDirectory: dir)
        // Missing file.
        XCTAssertNil(store.readAccessToken(sessionName: "absent", now: Date()))
        // Expired.
        try write(#"{"accessToken":"tok","expiresAt":"2000-01-01T00:00:00Z"}"#, session: "old", in: dir)
        XCTAssertNil(store.readAccessToken(sessionName: "old", now: Date()))
        // Unparseable expiry → treated as expired.
        try write(#"{"accessToken":"tok","expiresAt":"not-a-date"}"#, session: "bad", in: dir)
        XCTAssertNil(store.readAccessToken(sessionName: "bad", now: Date()))
        // No expiry at all → fail closed.
        try write(#"{"accessToken":"tok"}"#, session: "noexp", in: dir)
        XCTAssertNil(store.readAccessToken(sessionName: "noexp", now: Date()))
    }

    func testRemoveCachedTokenRemovesOnlyThatSession() throws {
        let dir = cacheDir()
        try write(#"{"accessToken":"a","expiresAt":"2999-01-01T00:00:00Z"}"#, session: "keep", in: dir)
        try write(#"{"accessToken":"b","expiresAt":"2999-01-01T00:00:00Z"}"#, session: "drop", in: dir)
        let store = FileSsoTokenStore(cacheDirectory: dir)
        store.removeCachedToken(sessionName: "drop")
        XCTAssertNil(store.readAccessToken(sessionName: "drop", now: Date()))
        XCTAssertNotNil(store.readAccessToken(sessionName: "keep", now: Date()), "other sessions are untouched")
    }
}
