import CryptoKit
import Foundation
import HermesKit
import HermesPush
import LocalAuthentication
import Observation
import os

/// Signs answers that need it (`docs/widgets.md` §6, contract §6.3): Face ID or Touch ID first,
/// then the device key's signature over `WidgetAnswer.signingInput`.
@MainActor
protocol WidgetAnswerSigning: AnyObject {
    /// The key the gateway checks signatures with (P-256, X9.63, base64), or `nil` on a device
    /// without a Secure Enclave: there the check alone gates the answer.
    var publicKey: String? { get }
    /// Counts the keys this device has made: a new one has to reach the gateway.
    var generation: Int { get }
    /// Asks for Face ID, Touch ID or the device passcode, then signs. Throws when the person
    /// cancels or can't authenticate.
    func authorize(_ answer: WidgetAnswer, reason: String) async throws -> String?
}

/// A Secure Enclave P-256 key only this device holds, that only Face ID or Touch ID unlocks
/// (`.biometryCurrentSet`: enrolling another face makes a new key). A Mac without Touch ID uses
/// its password (`.userPresence`). The key's sealed blob is kept in the Keychain on this device.
@MainActor @Observable
final class DeviceWidgetSigner: WidgetAnswerSigning {
    static let shared = DeviceWidgetSigner()

    enum Failure: Error, Equatable {
        case cancelled
        /// The check couldn't run or didn't pass, and why (`docs/errors.md` §13.3 `widget.signer`).
        case refused(Problem.SignerFailure)
    }

    private static let keychain = KeychainStore(service: "\(Bundle.main.bundleIdentifier ?? "co.caffeinatedcode.hermes").widgets")
    private static let account = "signing-key"
    private static let logger = Logger(subsystem: "co.caffeinatedcode.hermes", category: "widgets")

    @ObservationIgnored private var key: SecureEnclave.P256.Signing.PrivateKey?
    /// Bumped when the key is made again, so gateways get the new one.
    @ObservationIgnored private(set) var generation = 0
    /// An answer this run went with the check alone because no key could sign: Setup says so
    /// (`docs/errors.md` §13.3 `widget.signer`).
    private(set) var signsWithoutKey = false

    var publicKey: String? {
        // Without a Secure Enclave there's no key to give, and nothing went wrong.
        guard Self.hasSecureEnclave else { return nil }
        do {
            return try currentKey().publicKey.x963Representation.base64EncodedString()
        } catch {
            // No key this device can make or read: the gateway gets no key, and the plugin's check
            // is the app's Face ID alone.
            Self.logger.notice("widgets: no signing key (\((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public))")
            return nil
        }
    }

    func authorize(_ answer: WidgetAnswer, reason: String) async throws -> String? {
        let context = LAContext()
        context.localizedCancelTitle = String(localized: "Cancel")
        let policy: LAPolicy = Self.hasBiometry ? .deviceOwnerAuthenticationWithBiometrics : .deviceOwnerAuthentication
        var error: NSError?
        guard context.canEvaluatePolicy(policy, error: &error) else {
            throw Failure.refused(Self.reason(error.flatMap { LAError.Code(rawValue: $0.code) }) ?? .noPasscode)
        }
        // The reply comes on a private queue: only its outcome crosses back.
        let outcome: LAError.Code? = await withCheckedContinuation { continuation in
            context.evaluatePolicy(policy, localizedReason: reason) { success, error in
                continuation.resume(returning: success ? nil : (error as? LAError)?.code ?? .authenticationFailed)
            }
        }
        switch outcome {
        case nil: break
        case .userCancel?, .appCancel?, .systemCancel?, .userFallback?: throw Failure.cancelled
        case let code?: throw Failure.refused(Self.reason(code) ?? .failed)
        }
        guard Self.hasSecureEnclave else { return nil }
        let input = Data(answer.signingInput.utf8)
        // The context just checked unlocks the key once, without asking again.
        if let signature = try? currentKey(context: context).signature(for: input) {
            signsWithoutKey = false
            return signature.derRepresentation.base64EncodedString()
        }
        // Faces or fingers changed since the key was made: it can never sign again. A new one signs,
        // and the gateway gets it before the answer goes (`WidgetStore`).
        discardKey()
        if let signature = try? currentKey(context: context).signature(for: input) {
            // A key that signs again ends a "Partly set up" an earlier answer left in Setup.
            signsWithoutKey = false
            return signature.derRepresentation.base64EncodedString()
        }
        // No key works on this device: the person passed the check, so the answer goes without a
        // signature, as on a device with no Secure Enclave (the plugin decides what that's worth).
        Self.logger.notice("widgets: no signing key works on this device; answering with the check alone")
        signsWithoutKey = true
        return nil
    }

    /// What a LocalAuthentication code means for the person; nil for a check that just didn't
    /// pass.
    private static func reason(_ code: LAError.Code?) -> Problem.SignerFailure? {
        switch code {
        case .passcodeNotSet?: .noPasscode
        case .biometryNotEnrolled?: .notEnrolled
        case .biometryNotAvailable?: .biometryOff
        case .biometryLockout?: .lockedOut
        default: nil
        }
    }

    /// A simulator reports a Secure Enclave but can't use a key bound to Face ID (LocalAuthentication
    /// −1020), so there the check alone gates the answer, as on a device without one.
    private static var hasSecureEnclave: Bool {
        #if targetEnvironment(simulator)
        false
        #else
        SecureEnclave.isAvailable
        #endif
    }

    private static var hasBiometry: Bool {
        let context = LAContext()
        return context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
    }

    private func currentKey(context: LAContext? = nil) throws -> SecureEnclave.P256.Signing.PrivateKey {
        guard Self.hasSecureEnclave else { throw Failure.refused(.noPasscode) }
        if let key, context == nil { return key }
        // A key the Keychain can't hand back is made again below, and the gateway gets the new one.
        if let stored = try? Self.keychain.string(for: Self.account), let data = Data(base64Encoded: stored) {
            let loaded = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: data, authenticationContext: context)
            key = loaded
            return loaded
        }
        let flags: SecAccessControlCreateFlags = Self.hasBiometry ? [.privateKeyUsage, .biometryCurrentSet] : [.privateKeyUsage, .userPresence]
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, flags, nil) else {
            throw Failure.refused(.failed)
        }
        let made = try SecureEnclave.P256.Signing.PrivateKey(accessControl: access, authenticationContext: context)
        try Self.keychain.setString(made.dataRepresentation.base64EncodedString(), for: Self.account)
        key = made
        generation += 1
        return made
    }

    private func discardKey() {
        key = nil
        do {
            try Self.keychain.removeValue(for: Self.account)
        } catch {
            // The next key replaces the stored one anyway: a stale entry only costs a failed load.
            Self.logger.notice("widgets: removing the old signing key failed (\((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public))")
        }
        generation += 1
    }
}
