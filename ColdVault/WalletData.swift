import SwiftUI

/// Non-secret files in Application Support, kept out of device backups.
enum Storage {
    static let directory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var dir = base.appendingPathComponent("ColdVault", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        return dir
    }()

    static func read(_ name: String) -> Data? {
        try? Data(contentsOf: directory.appendingPathComponent(name))
    }

    static func write(_ data: Data, to name: String) {
        var url = directory.appendingPathComponent(name)
        try? data.write(to: url, options: [.atomic, .completeFileProtection])
        // An atomic write replaces the file, so the flag is set again each time.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    static func removeAll() {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        files.forEach { try? FileManager.default.removeItem(at: $0) }
    }
}

struct VaultAccount: Codable, Identifiable, Equatable {
    let index: Int
    var name: String
    var id: Int { index }
    func path(coinType: Int) -> String { "m/44'/\(coinType)'/\(index)'" }
}

struct VerifiedCoin: Codable, Identifiable {
    let txid: String
    let vout: Int
    let sats: UInt64
    let address: String
    let path: String
    let height: Int
    let confirmations: Int
    let status: String
    let verifiedAt: Date
    var id: String { "\(txid):\(vout)" }
    var isConfirmed: Bool { status == "confirmed" }
}

struct SignLogEntry: Codable, Identifiable {
    var id = UUID()
    let reqId: String
    let account: Int
    let externalTotal: UInt64
    let fee: UInt64
    let time: Date
}

/// Account names, the header chain, verified deposits and the signing log.
final class WalletData: ObservableObject {
    @Published private(set) var accounts: [VaultAccount] = []
    @Published private(set) var coins: [VerifiedCoin] = []
    @Published private(set) var signLog: [SignLogEntry] = []
    @Published private(set) var tipHeight = 0
    @Published private(set) var tipHash = ""
    @Published private(set) var checkpointHeight = 0
    @Published private(set) var chainError: String?

    private(set) var chain: HeaderChain?
    private var network = BSVNetwork.mainnet

    private static let accountsFile = "accounts.json"
    private static let logFile = "signlog.json"
    private var chainFile: String { "headers-\(network.rawValue).bin" }
    private var coinsFile: String { "deposits-\(network.rawValue).json" }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        return e
    }()
    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }()

    private func load<T: Decodable>(_ name: String) -> T? {
        Storage.read(name).flatMap { try? WalletData.decoder.decode(T.self, from: $0) }
    }

    private func save<T: Encodable>(_ value: T, to name: String) {
        if let data = try? WalletData.encoder.encode(value) { Storage.write(data, to: name) }
    }

    /// Loads everything for a network. Call after unlock and when the network setting changes.
    func load(network: BSVNetwork) {
        self.network = network
        accounts = load(WalletData.accountsFile) ?? []
        if accounts.isEmpty {
            accounts = [VaultAccount(index: 0, name: String(localized: "主金库"))]
            save(accounts, to: WalletData.accountsFile)
        }
        signLog = load(WalletData.logFile) ?? []
        coins = load(coinsFile) ?? []
        reloadChain()
    }

    /// Re-reads the header chain from disk, or starts from the built-in checkpoint.
    func reloadChain() {
        chainError = nil
        if let data = Storage.read(chainFile), let stored = try? HeaderChain(serialized: data) {
            chain = stored
        } else {
            do {
                chain = try HeaderChain(network: network)
            } catch {
                chain = nil
                chainError = error.localizedDescription
            }
        }
        publishTip()
    }

    private func publishTip() {
        tipHeight = chain?.tipHeight ?? 0
        tipHash = chain?.tipHash ?? ""
        checkpointHeight = chain?.checkpointHeight ?? 0
    }

    // MARK: - Accounts

    func name(of index: Int) -> String {
        accounts.first { $0.index == index }?.name ?? String(localized: "账户 \(String(index))")
    }

    func addAccount(name: String) {
        let next = (accounts.map(\.index).max() ?? -1) + 1
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        accounts.append(VaultAccount(index: next, name: trimmed.isEmpty ? String(localized: "金库 \(String(next))") : trimmed))
        save(accounts, to: WalletData.accountsFile)
    }

    func rename(account index: Int, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let i = accounts.firstIndex(where: { $0.index == index }) else { return }
        accounts[i].name = String(trimmed.prefix(40))
        save(accounts, to: WalletData.accountsFile)
    }

    // MARK: - Deposits

    /// Persists the chain and the verified coins after a successful deposit check.
    func record(_ result: DepositResult) {
        if let chain { Storage.write(chain.serialize(), to: chainFile) }
        publishTip()
        guard !result.coins.isEmpty else { return }
        var byID = Dictionary(uniqueKeysWithValues: coins.map { ($0.id, $0) })
        let now = Date()
        for c in result.coins {
            byID[c.id] = VerifiedCoin(txid: c.txid, vout: c.vout, sats: c.sats, address: c.address, path: c.path,
                                      height: c.height, confirmations: c.confirmations, status: c.status, verifiedAt: now)
        }
        coins = byID.values.sorted { ($0.height, $0.id) > ($1.height, $1.id) }
        save(coins, to: coinsFile)
    }

    // MARK: - Signing log

    func log(_ review: SignReview) {
        signLog.insert(SignLogEntry(reqId: review.reqId, account: review.account, externalTotal: review.externalTotal,
                                    fee: review.fee, time: Date()), at: 0)
        if signLog.count > 500 { signLog.removeLast(signLog.count - 500) }
        save(signLog, to: WalletData.logFile)
    }
}
