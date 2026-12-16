import Foundation
#if canImport(LocalAuthentication)
import LocalAuthentication
#endif

/// Injectable biometric authentication seam (Face ID / Touch ID on Apple platforms; mockable in tests).
protocol BiometricAuthenticating: Sendable {
    func authenticate(reason: String) async -> Result<Void, TradingSafetyError>
}

/// Production biometric authenticator backed by `LocalAuthentication` (`LAContext`) on Apple platforms.
struct SystemBiometricAuthenticator: BiometricAuthenticating {
    init() {}

    func authenticate(reason: String) async -> Result<Void, TradingSafetyError> {
        let prompt = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveReason = prompt.isEmpty ? "Authenticate to authorize trading action." : prompt

        #if canImport(LocalAuthentication)
        let context = LAContext()
        var policyError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &policyError) else {
            return .failure(.biometricFailed(Self.describe(error: policyError)))
        }

        do {
            let authenticated = try await context.evaluatePolicy(
                .deviceOwnerAuthenticationWithBiometrics,
                localizedReason: effectiveReason
            )
            if authenticated {
                return .success(())
            }
            return .failure(.biometricFailed("Biometric verification was not approved."))
        } catch {
            return .failure(.biometricFailed(Self.describe(error: error)))
        }
        #else
        return .failure(.biometricFailed("Biometric authentication is unavailable on this platform (\(effectiveReason))."))
        #endif
    }

    #if canImport(LocalAuthentication)
    private static func describe(error: Error?) -> String {
        guard let error else {
            return "Biometric authentication is unavailable on this device."
        }
        if let laError = error as? LAError {
            return describe(code: laError.code, fallback: laError.localizedDescription)
        }
        let nsError = error as NSError
        if nsError.domain == LAError.errorDomain, let code = LAError.Code(rawValue: nsError.code) {
            return describe(code: code, fallback: nsError.localizedDescription)
        }
        return error.localizedDescription
    }

    private static func describe(code: LAError.Code, fallback: String) -> String {
        switch code {
        case .authenticationFailed:
            return "Biometric verification did not match."
        case .userCancel:
            return "Biometric authentication was cancelled by the user."
        case .userFallback:
            return "Biometric fallback was selected instead of Face ID."
        case .systemCancel:
            return "Biometric authentication was interrupted by the system."
        case .appCancel:
            return "Biometric authentication was cancelled by the app."
        case .passcodeNotSet:
            return "Device passcode is not configured."
        case .biometryNotAvailable:
            return "Biometric hardware is unavailable on this device."
        case .biometryNotEnrolled:
            return "Face ID or Touch ID is not enrolled on this device."
        case .biometryLockout:
            return "Biometry is locked out after too many failed attempts. Unlock with device passcode."
        case .invalidContext:
            return "Biometric authentication context expired."
        case .notInteractive:
            return "Biometric authentication requires user interaction."
        default:
            return fallback
        }
    }
    #endif
}
