import Foundation
#if canImport(LocalAuthentication)
import LocalAuthentication
#endif

/// The one real `Authenticator`: macOS LocalAuthentication, biometrics only. On platforms without
/// LocalAuthentication (Linux CI, tests) it reports `.unavailable`, so callers fall back to the
/// typed confirmation as the only check. This file is excluded from Core coverage because its body
/// is the `#if canImport(LocalAuthentication)` block, which cannot run on the Linux coverage job.
public struct TouchIDAuthenticator: Authenticator {
    public init() {}

    public func authenticate(reason: String) -> TouchIDResult {
        #if canImport(LocalAuthentication)
        let context = LAContext()
        // biometrics ONLY (no device-passcode fallback). If biometrics are unavailable we
        // report `.unavailable`, so the caller fails closed on macOS.
        let policy: LAPolicy = .deviceOwnerAuthenticationWithBiometrics

        var availabilityError: NSError?
        guard context.canEvaluatePolicy(policy, error: &availabilityError) else {
            return .unavailable(
                availabilityError?.localizedDescription ?? "Touch ID is not available on this device.")
        }

        let semaphore = DispatchSemaphore(value: 0)
        var outcome: TouchIDResult = .failed("Authentication did not complete.")
        context.evaluatePolicy(policy, localizedReason: reason) { success, evalError in
            if success {
                outcome = .success
            } else if let error = evalError as? LAError,
                      [.userCancel, .appCancel, .systemCancel].contains(error.code) {
                // distinguish a deliberate cancel (Cancel button / Esc) from a real failure.
                outcome = .cancelled
            } else {
                outcome = .failed(evalError?.localizedDescription ?? "Authentication was cancelled or failed.")
            }
            semaphore.signal()
        }
        semaphore.wait()
        return outcome
        #else
        return .unavailable("LocalAuthentication is not available on this platform.")
        #endif
    }
}
