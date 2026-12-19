import LocalAuthentication
import SwiftUI

enum SettingsKey {
    static let network = "cold.network"
    static let confirmFeeSats = "cold.fee.confirmSats"
    static let confirmFeeRate = "cold.fee.confirmRate"
    static let hardFeeSats = "cold.fee.hardSats"
    static let minConfirmations = "cold.minConfirmations"
    static let biometric = "cold.biometric"
    static let guardBypass = "cold.debug.guardBypass"
}

/// Non-secret preferences read at the point of use.
enum ColdSettings {
    static var feePolicy: FeePolicy {
        let d = UserDefaults.standard
        var policy = FeePolicy()
        if let v = d.object(forKey: SettingsKey.confirmFeeSats) as? Int, v >= 0 { policy.ConfirmFeeSats = UInt64(v) }
        if let v = d.object(forKey: SettingsKey.confirmFeeRate) as? Int, v >= 0 { policy.ConfirmFeeRate = UInt64(v) }
        if let v = d.object(forKey: SettingsKey.hardFeeSats) as? Int, v >= 0 { policy.HardFeeSats = UInt64(v) }
        return policy
    }

    static var minConfirmations: Int {
        let v = UserDefaults.standard.object(forKey: SettingsKey.minConfirmations) as? Int ?? 6
        return min(max(v, 1), 10_000)
    }

    static var biometricEnabled: Bool { UserDefaults.standard.bool(forKey: SettingsKey.biometric) }
}

enum Biometrics {
    static var available: Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
    }

    static var name: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        return context.biometryType == .touchID ? "Touch ID" : "Face ID"
    }

    static func verify(reason: String, completion: @escaping (Bool) -> Void) {
        LAContext().evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason) { ok, _ in
            DispatchQueue.main.async { completion(ok) }
        }
    }
}

enum SessionError: LocalizedError {
    case locked
    var errorDescription: String? { String(localized: "钱包已锁定。") }
}

/// Holds the unlocked seed in memory only, and decides which root screen shows.
final class Session: ObservableObject {
    enum Phase { case onboarding, locked, unlocked }

    @Published private(set) var phase: Phase
    @Published private(set) var fingerprint: String
    @Published private(set) var usesPassphrase: Bool
    /// BIP44 coin type of the wallet: 236 unless the phrase was imported from another wallet.
    @Published private(set) var coinType: Int
    /// True for an imported phrase whose funds are better moved to a wallet created here.
    @Published private(set) var shouldMigrate: Bool
    @Published var network: BSVNetwork {
        didSet { UserDefaults.standard.set(network.rawValue, forKey: SettingsKey.network) }
    }

    static let backgroundTimeout: TimeInterval = 60

    private var entropy = Data()
    private var passphrase = Data()
    private var backgroundedAt: Date?
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    private var pendingLock: DispatchWorkItem?
    private let work = DispatchQueue(label: "vault.work", qos: .userInitiated)

    init() {
        let meta = SecureStore.meta()
        phase = SecureStore.hasWallet ? .locked : .onboarding
        fingerprint = meta?.fingerprint ?? ""
        usesPassphrase = meta?.usesPassphrase ?? false
        coinType = meta?.coin ?? SeedKernel.ownCoinType
        shouldMigrate = meta?.shouldMigrate ?? false
        network = BSVNetwork.saved(forKey: SettingsKey.network)
    }

    /// Enters the unlocked state. `passphrase` is the NFKD UTF-8 BIP39 passphrase, or empty.
    func begin(entropy: Data, passphrase: Data) {
        let meta = SecureStore.meta()
        fingerprint = meta?.fingerprint ?? ""
        usesPassphrase = meta?.usesPassphrase ?? false
        coinType = meta?.coin ?? SeedKernel.ownCoinType
        shouldMigrate = meta?.shouldMigrate ?? false
        self.entropy = entropy
        self.passphrase = passphrase
        phase = .unlocked
    }

    func lock() {
        zero()
        if phase == .unlocked { phase = .locked }
    }

    /// True right after the setup wizard finished; the home screen then shows what to do next.
    @Published var justSetUp = false

    /// Erases the wallet at the user's request. Nothing erases it automatically.
    func wipe() {
        zero()
        SecureStore.wipe()
        Storage.removeAll()
        UserDefaults.standard.removeObject(forKey: SettingsKey.biometric)
        fingerprint = ""
        usesPassphrase = false
        coinType = SeedKernel.ownCoinType
        shouldMigrate = false
        phase = .onboarding
        // With the seed gone the device is free to be set up again from the mode choice.
        ModeStore.shared.resetAfterColdErase()
    }

    private func zero() {
        if !entropy.isEmpty { entropy.resetBytes(in: 0..<entropy.count) }
        if !passphrase.isEmpty { passphrase.resetBytes(in: 0..<passphrase.count) }
        entropy = Data()
        passphrase = Data()
    }

    // MARK: - Vault access

    /// Opens a vault for one short operation on the calling thread.
    func withVault<T>(_ body: (Vault) throws -> T) throws -> T {
        guard phase == .unlocked else { throw SessionError.locked }
        let vault = try Vault(entropy: entropy, passphrase: passphrase, network: network, coinType: coinType)
        defer { vault.close() }
        return try body(vault)
    }

    /// Opens a vault for one operation off the main thread; `completion` runs on the main thread.
    func perform<T>(_ body: @escaping (Vault) throws -> T, completion: @escaping (Result<T, Error>) -> Void) {
        guard phase == .unlocked else {
            completion(.failure(SessionError.locked))
            return
        }
        let entropy = self.entropy, passphrase = self.passphrase, network = self.network, coinType = self.coinType
        work.async {
            let result = Result { () throws -> T in
                let vault = try Vault(entropy: entropy, passphrase: passphrase, network: network, coinType: coinType)
                defer { vault.close() }
                return try body(vault)
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    // MARK: - Background locking

    func didEnterBackground() {
        guard phase == .unlocked, backgroundedAt == nil else { return }
        backgroundedAt = Date()
        // iOS suspends the app before the timeout; the expiration handler clears the seed first.
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "lock") { [weak self] in
            self?.lock()
            self?.endBackgroundTask()
        }
        let item = DispatchWorkItem { [weak self] in
            self?.lock()
            self?.endBackgroundTask()
        }
        pendingLock = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Session.backgroundTimeout, execute: item)
    }

    func didBecomeActive() {
        pendingLock?.cancel()
        pendingLock = nil
        if let since = backgroundedAt, Date().timeIntervalSince(since) >= Session.backgroundTimeout { lock() }
        backgroundedAt = nil
        endBackgroundTask()
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
}

extension String {
    /// BIP39 passphrase bytes (NFKD, UTF-8).
    var bip39PassphraseData: Data { Data(decomposedStringWithCompatibilityMapping.utf8) }
}
