import CommonCrypto
import CryptoKit
import Foundation
import Security

enum SecureStoreError: LocalizedError {
    case noWallet
    case wrongPIN
    case lockedOut(seconds: Int)
    case keychain(OSStatus)
    case crypto(String)

    var errorDescription: String? {
        switch self {
        case .noWallet: return String(localized: "本机没有钱包数据。")
        case .wrongPIN: return String(localized: "PIN 不正确。")
        case .lockedOut(let seconds): return String(localized: "错误次数过多，请在 \(SecureStore.format(seconds: seconds)) 后重试。")
        case .keychain(let status): return String(localized: "钥匙串错误（\(String(status))）。")
        case .crypto(let detail): return String(localized: "加密存储错误：\(detail)")
        }
    }
}

/// Seed storage: AES-GCM under a PIN-derived key, wrapped again by a
/// device-bound P-256 key (Secure Enclave on real hardware).
enum SecureStore {
    struct Meta: Codable {
        var version = 1
        var fingerprint: String
        var usesPassphrase: Bool
        var salt: Data
        var iterations: Int
        /// BIP44 coin type the wallet derives under. Absent in wallets stored before
        /// imports were possible, which are all on 236.
        var coinType: Int?
        /// Length of the recovery phrase; absent means 24.
        var wordCount: Int?

        var coin: Int { coinType ?? SeedKernel.ownCoinType }
        var words: Int { wordCount ?? 24 }
        /// A phrase from another wallet: shorter than the 24 words made here, or on
        /// another wallet's path. Its funds are better moved to a wallet created here.
        var shouldMigrate: Bool { words < 24 || coin != SeedKernel.ownCoinType }
    }

    private struct Failures: Codable {
        var count = 0
        var last = Date.distantPast
    }

    /// Failures from this count on impose a growing wait before the next try. Wrong
    /// PINs never erase the wallet: the wait is what limits guessing.
    static let delayFrom = 5
    private static let maxDelay = 3600.0

    private static let service = "money.bsv.vault.cold"
    private static let blobAccount = "seed.blob"
    private static let metaAccount = "seed.meta"
    private static let failuresAccount = "pin.failures"
    private static let keyTag = Data("money.bsv.vault.cold.wrapkey".utf8)
    private static let aad = Data("coldvault-seed-v1".utf8)
    private static let iterations = 600_000
    private static let wrapAlgorithm = SecKeyAlgorithm.eciesEncryptionCofactorVariableIVX963SHA256AESGCM

    // MARK: - Public API

    static var hasWallet: Bool {
        meta() != nil && read(blobAccount) != nil && loadWrapKey() != nil
    }

    static func meta() -> Meta? {
        guard let data = read(metaAccount) else { return nil }
        return try? JSONDecoder().decode(Meta.self, from: data)
    }

    /// Stores a new seed, replacing whatever was there. Slow (PBKDF2): call off the main thread.
    static func create(entropy: Data, pin: String, fingerprint: String, usesPassphrase: Bool, coinType: Int) throws {
        wipe()
        var salt = Data(count: 16)
        let status = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        guard status == errSecSuccess else { throw SecureStoreError.keychain(status) }

        let key = try deriveKey(pin: pin, salt: salt, iterations: iterations)
        guard let inner = try AES.GCM.seal(entropy, using: key, authenticating: aad).combined else {
            throw SecureStoreError.crypto("seal")
        }
        let wrapKey = try createWrapKey()
        var error: Unmanaged<CFError>?
        guard let publicKey = SecKeyCopyPublicKey(wrapKey),
              let outer = SecKeyCreateEncryptedData(publicKey, wrapAlgorithm, inner as CFData, &error) as Data? else {
            throw SecureStoreError.crypto(describe(error))
        }
        do {
            try write(blobAccount, outer)
            let meta = Meta(fingerprint: fingerprint, usesPassphrase: usesPassphrase, salt: salt, iterations: iterations,
                            coinType: coinType, wordCount: entropy.count * 3 / 4)
            try write(metaAccount, try JSONEncoder().encode(meta))
        } catch {
            wipe()
            throw error
        }
    }

    /// Returns the entropy for a correct PIN. Slow (PBKDF2): call off the main thread.
    static func unlock(pin: String) throws -> Data {
        guard let meta = meta(), let blob = read(blobAccount), let wrapKey = loadWrapKey() else {
            throw SecureStoreError.noWallet
        }
        let wait = lockoutRemaining()
        if wait > 0 { throw SecureStoreError.lockedOut(seconds: wait) }

        var error: Unmanaged<CFError>?
        guard let inner = SecKeyCreateDecryptedData(wrapKey, wrapAlgorithm, blob as CFData, &error) as Data? else {
            throw SecureStoreError.crypto(describe(error))
        }

        // Count the attempt before checking it, so killing the app mid-check cannot dodge the counter.
        var failures = loadFailures()
        failures.count += 1
        failures.last = Date()
        try write(failuresAccount, try JSONEncoder().encode(failures))

        let key = try deriveKey(pin: pin, salt: meta.salt, iterations: meta.iterations)
        guard let box = try? AES.GCM.SealedBox(combined: inner),
              let entropy = try? AES.GCM.open(box, using: key, authenticating: aad) else {
            throw SecureStoreError.wrongPIN
        }
        delete(failuresAccount)
        return entropy
    }

    static var failureCount: Int { loadFailures().count }

    /// Seconds until the next PIN attempt is allowed.
    static func lockoutRemaining() -> Int {
        let failures = loadFailures()
        guard failures.count >= delayFrom else { return 0 }
        let delay = min(maxDelay, 30.0 * pow(2.0, Double(min(failures.count - delayFrom, 16))))
        let elapsed = Date().timeIntervalSince(failures.last)
        // A clock moved backwards must not shorten the wait.
        if elapsed < 0 { return Int(delay) }
        return max(0, Int((delay - elapsed).rounded(.up)))
    }

    /// Erases the seed, its wrapping key and all bookkeeping.
    static func wipe() {
        delete(blobAccount)
        delete(metaAccount)
        delete(failuresAccount)
        SecItemDelete(wrapKeyQuery() as CFDictionary)
    }

    static func format(seconds: Int) -> String {
        seconds >= 60 ? String(localized: "\(String(seconds / 60)) 分 \(String(seconds % 60)) 秒") : String(localized: "\(String(seconds)) 秒")
    }

    // MARK: - Key derivation

    private static func deriveKey(pin: String, salt: Data, iterations: Int) throws -> SymmetricKey {
        var out = [UInt8](repeating: 0, count: 32)
        defer { for i in out.indices { out[i] = 0 } }
        let status = salt.withUnsafeBytes { saltBytes in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pin, pin.utf8.count,
                                 saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                 CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(iterations),
                                 &out, out.count)
        }
        guard status == kCCSuccess else { throw SecureStoreError.crypto("pbkdf2 \(status)") }
        return SymmetricKey(data: out)
    }

    // MARK: - Wrapping key

    private static func wrapKeyQuery() -> [String: Any] {
        [kSecClass as String: kSecClassKey,
         kSecAttrApplicationTag as String: keyTag,
         kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom]
    }

    private static func loadWrapKey() -> SecKey? {
        var query = wrapKeyQuery()
        query[kSecReturnRef as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let item else { return nil }
        return (item as! SecKey)
    }

    private static func createWrapKey() throws -> SecKey {
        SecItemDelete(wrapKeyQuery() as CFDictionary)
        var privateAttrs: [String: Any] = [
            kSecAttrIsPermanent as String: true,
            kSecAttrApplicationTag as String: keyTag,
        ]
        var attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits as String: 256,
        ]
        var error: Unmanaged<CFError>?
        #if targetEnvironment(simulator)
        // No Secure Enclave in the simulator: a plain Keychain key stands in.
        privateAttrs[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        #else
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                                           .privateKeyUsage, &error) else {
            throw SecureStoreError.crypto(describe(error))
        }
        privateAttrs[kSecAttrAccessControl as String] = access
        attrs[kSecAttrTokenID as String] = kSecAttrTokenIDSecureEnclave
        #endif
        attrs[kSecPrivateKeyAttrs as String] = privateAttrs
        guard let key = SecKeyCreateRandomKey(attrs as CFDictionary, &error) else {
            throw SecureStoreError.crypto(describe(error))
        }
        return key
    }

    private static func describe(_ error: Unmanaged<CFError>?) -> String {
        guard let error else { return "unknown" }
        return (error.takeRetainedValue() as Error).localizedDescription
    }

    // MARK: - Keychain items

    private static func itemQuery(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account,
         kSecAttrSynchronizable as String: false]
    }

    private static func read(_ account: String) -> Data? {
        var query = itemQuery(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }

    private static func write(_ account: String, _ data: Data) throws {
        delete(account)
        var query = itemQuery(account)
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw SecureStoreError.keychain(status) }
    }

    private static func delete(_ account: String) {
        SecItemDelete(itemQuery(account) as CFDictionary)
    }

    private static func loadFailures() -> Failures {
        guard let data = read(failuresAccount), let f = try? JSONDecoder().decode(Failures.self, from: data) else {
            return Failures()
        }
        return f
    }
}
