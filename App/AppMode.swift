import Foundation
import Security

/// The role this installation plays. Chosen once on first launch.
enum AppMode: String {
    case cold, hot
}

/// Holds the chosen mode.
///
/// The choice lives in the keychain, not in the app's own files, so it outlives deleting the
/// app. Inside one installation there is no way to switch. A fresh installation that finds an
/// earlier choice does not silently adopt or drop it: the user is told and decides, and a
/// cold device can only be given up together with the seed it still holds.
final class ModeStore: ObservableObject {
    static let shared = ModeStore()

    /// The locked mode. Set when the setup wizard finishes its decisive step (the seed is
    /// stored, or the first account is imported) and never changed afterwards.
    @Published private(set) var mode: AppMode?
    /// The mode picked in the setup wizard but not locked yet. Kept in memory only, so the
    /// user can still go back, and quitting half-way starts the wizard again.
    @Published private(set) var pending: AppMode?
    /// When the mode was chosen, for the explanation shown to the user.
    @Published private(set) var chosenAt: Date?
    /// True when the mode was found in the keychain on an installation that has never run
    /// before, i.e. the app was deleted and installed again. Until the user decides whether
    /// to keep the earlier mode, nothing else is shown.
    @Published private(set) var earlierSetupFound = false

    private static let service = "money.bsv.vault.mode"
    private static let account = "mode"
    private static let seenKey = "mode.seenOnThisInstall"

    private struct Record: Codable {
        var mode: String
        var chosenAt: Date
    }

    private init() {
        var record = Self.read()
        // A seed in the keychain without a mode record can only mean cold.
        if record == nil, SecureStore.meta() != nil {
            record = Record(mode: AppMode.cold.rawValue, chosenAt: Date())
            if let record { Self.write(record) }
        }
        if let record, let mode = AppMode(rawValue: record.mode) {
            self.mode = mode
            self.chosenAt = record.chosenAt
            // The flag is only set once the user has answered, so quitting on the question
            // brings it back.
            earlierSetupFound = !UserDefaults.standard.bool(forKey: Self.seenKey)
        }
    }

    /// Whether the code is running as the offline signer. Anything that must never happen
    /// on a cold device (pasteboard, network) checks this.
    static var isCold: Bool { shared.active == .cold }

    /// What the app currently runs as: the locked mode, or the one being set up.
    var active: AppMode? { mode ?? pending }
    var isLocked: Bool { mode != nil }

    /// Starts setting the device up as `new`. Nothing is stored yet.
    func pick(_ new: AppMode) {
        guard mode == nil else { return }
        pending = new
    }

    /// Back to the mode choice from the wizard. Not possible once locked.
    func cancelPending() {
        guard mode == nil else { return }
        pending = nil
    }

    /// Fixes the mode for good. Does nothing if one is already set.
    @discardableResult
    func lock(_ new: AppMode) -> Bool {
        guard mode == nil else { return mode == new }
        let record = Record(mode: new.rawValue, chosenAt: Date())
        guard Self.write(record) else { return false }
        UserDefaults.standard.set(true, forKey: Self.seenKey)
        mode = new
        pending = nil
        chosenAt = record.chosenAt
        return true
    }

    /// Answer to the reinstall question: carry on in the mode found.
    func keepEarlierSetup() {
        guard earlierSetupFound else { return }
        UserDefaults.standard.set(true, forKey: Self.seenKey)
        earlierSetupFound = false
    }

    /// Answer to the reinstall question: forget the earlier mode and run the wizard again.
    /// A seed still on the device is erased with it, so no seed is ever left behind on a
    /// device that may go online.
    func discardEarlierSetup() {
        guard earlierSetupFound else { return }
        SecureStore.wipe()
        guard SecureStore.meta() == nil else { return }
        SecItemDelete(Self.query() as CFDictionary)
        mode = nil
        pending = nil
        chosenAt = nil
        earlierSetupFound = false
    }

    /// Returns to the choice screen. Only the cold wallet's erase calls this, after the seed is gone.
    func resetAfterColdErase() {
        guard mode == .cold, SecureStore.meta() == nil else { return }
        SecItemDelete(Self.query() as CFDictionary)
        mode = nil
        pending = nil
        chosenAt = nil
        earlierSetupFound = false
    }

    private static func query() -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    private static func read() -> Record? {
        var q = query()
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return try? JSONDecoder().decode(Record.self, from: data)
    }

    @discardableResult
    private static func write(_ record: Record) -> Bool {
        guard let data = try? JSONEncoder().encode(record) else { return false }
        SecItemDelete(query() as CFDictionary)
        var q = query()
        q[kSecValueData as String] = data
        // Stays on this device: never in iCloud Keychain or a backup restored elsewhere.
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }
}
