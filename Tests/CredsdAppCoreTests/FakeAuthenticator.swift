import Foundation
@testable import CredsdAppCore

/// A test `Authenticator` with no LocalAuthentication dependency: it returns a fixed result and
/// records whether it was asked, so GateRunner's "typed word checked first" rule is observable.
final class FakeAuthenticator: Authenticator, @unchecked Sendable {
    enum Behaviour { case success, failed, unavailable, cancelled }
    private let behaviour: Behaviour
    private(set) var authenticateCalls = 0

    init(_ behaviour: Behaviour) { self.behaviour = behaviour }

    func authenticate(reason: String) -> TouchIDResult {
        authenticateCalls += 1
        switch behaviour {
        case .success: return .success
        case .failed: return .failed("user cancelled")
        case .unavailable: return .unavailable("no biometrics")
        case .cancelled: return .cancelled
        }
    }
}
