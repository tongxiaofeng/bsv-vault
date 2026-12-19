import Foundation

/// File helpers. Everything is written with complete file protection and kept
/// out of backups because the xpub is in there (PRD P12).
enum Disk {
    static func directory(for network: BSVNetwork) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var dir = base.appendingPathComponent("HotVault", isDirectory: true)
            .appendingPathComponent(network == .mainnet ? "mainnet" : "testnet", isDirectory: true)
        ensure(&dir)
        return dir
    }

    static func ensure(_ dir: inout URL) {
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.complete])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
    }

    static func write(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: [.atomic, .completeFileProtection])
    }

    static func save<T: Encodable>(_ value: T, to url: URL) throws {
        try write(JSONEncoder().encode(value), to: url)
    }

    static func load<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}

/// All watch-only state of one network (PRD H13: one directory per network).
@MainActor
final class WalletStore: ObservableObject {
    let network: BSVNetwork
    let directory: URL

    @Published private(set) var accounts: [AccountRecord] = []
    @Published private(set) var addresses: [String: AddressRecord] = [:]
    @Published private(set) var utxos: [String: UTXORecord] = [:]
    @Published private(set) var requests: [PendingRequest] = []
    @Published private(set) var plans: [DepositPlan] = []
    @Published private(set) var meta = SyncMeta()
    @Published var storageError: String?

    private enum File: String {
        case accounts, addresses, utxos, requests, plans, meta
    }

    init(network: BSVNetwork, directory: URL? = nil) {
        self.network = network
        self.directory = directory ?? Disk.directory(for: network)
        accounts = Disk.load([AccountRecord].self, from: url(.accounts)) ?? []
        addresses = Disk.load([String: AddressRecord].self, from: url(.addresses)) ?? [:]
        utxos = Disk.load([String: UTXORecord].self, from: url(.utxos)) ?? [:]
        requests = Disk.load([PendingRequest].self, from: url(.requests)) ?? []
        plans = Disk.load([DepositPlan].self, from: url(.plans)) ?? []
        meta = Disk.load(SyncMeta.self, from: url(.meta)) ?? SyncMeta()
    }

    private func url(_ file: File) -> URL { directory.appendingPathComponent("\(file.rawValue).json") }

    private func save(_ file: File) {
        do {
            switch file {
            case .accounts: try Disk.save(accounts, to: url(file))
            case .addresses: try Disk.save(addresses, to: url(file))
            case .utxos: try Disk.save(utxos, to: url(file))
            case .requests: try Disk.save(requests, to: url(file))
            case .plans: try Disk.save(plans, to: url(file))
            case .meta: try Disk.save(meta, to: url(file))
            }
        } catch {
            storageError = String(localized: "保存失败：\(error.localizedDescription)")
        }
    }

    // MARK: Accounts

    func account(_ id: String) -> AccountRecord? { accounts.first { $0.id == id } }

    func addAccount(_ info: ImportedAccount, gapLimit: Int) throws {
        guard info.network == network.rawValue else { throw AppError(String(localized: "此账户属于另一个网络。")) }
        let record = AccountRecord(info: info, name: info.name.isEmpty ? String(localized: "账户 \(String(info.account))") : info.name, gapLimit: gapLimit)
        guard account(record.id) == nil else { throw AppError(String(localized: "这个账户已经导入过了。")) }
        accounts.append(record)
        save(.accounts)
    }

    func updateAccount(_ record: AccountRecord) {
        guard let i = accounts.firstIndex(where: { $0.id == record.id }) else { return }
        accounts[i] = record
        save(.accounts)
    }

    func setGapLimitForAll(_ limit: Int) {
        for i in accounts.indices { accounts[i].gapLimit = limit }
        save(.accounts)
    }

    func removeAccount(_ id: String) {
        accounts.removeAll { $0.id == id }
        addresses = addresses.filter { $0.value.accountID != id }
        utxos = utxos.filter { $0.value.accountID != id }
        requests.removeAll { $0.accountID == id }
        plans.removeAll { $0.accountID == id }
        [File.accounts, .addresses, .utxos, .requests, .plans].forEach(save)
    }

    // MARK: Addresses

    /// Returns the stored record for a derivation slot, deriving it on first use.
    @discardableResult
    func ensureAddress(accountID: String, chain: Int, index: Int, purpose: AddressRecord.Purpose? = nil) throws -> AddressRecord {
        let id = AddressRecord.makeID(accountID: accountID, chain: chain, index: index)
        if let existing = addresses[id] { return existing }
        guard let account = account(accountID) else { throw AppError(String(localized: "账户不存在。")) }
        let address = try WatchKernel.address(xpub: account.info.xpub, network: account.info.network, chain: chain, index: index)
        let record = AddressRecord(accountID: accountID, chain: chain, index: index, address: address,
                                   purpose: purpose ?? (chain == 1 ? .change : .receive))
        addresses[id] = record
        save(.addresses)
        return record
    }

    func updateAddress(_ record: AddressRecord) {
        addresses[record.id] = record
        save(.addresses)
    }

    func addresses(of accountID: String, chain: Int? = nil) -> [AddressRecord] {
        addresses.values
            .filter { $0.accountID == accountID && (chain == nil || $0.chain == chain) }
            .sorted { ($0.chain, $0.index) < ($1.chain, $1.index) }
    }

    /// Highest used index on a chain, or -1.
    func lastUsedIndex(accountID: String, chain: Int) -> Int {
        addresses.values.lazy
            .filter { $0.accountID == accountID && $0.chain == chain && $0.used }
            .map(\.index).max() ?? -1
    }

    /// The receive address to show now: the first one at or after the cursor
    /// that has never received funds (PRD P4).
    func currentReceiveAddress(accountID: String) throws -> AddressRecord {
        guard var account = account(accountID) else { throw AppError(String(localized: "账户不存在。")) }
        var index = account.nextReceive
        var record = try ensureAddress(accountID: accountID, chain: 0, index: index)
        while record.used {
            index += 1
            record = try ensureAddress(accountID: accountID, chain: 0, index: index)
        }
        if index != account.nextReceive {
            account.nextReceive = index
            updateAccount(account)
        }
        if !record.offered {
            record.offered = true
            updateAddress(record)
        }
        return record
    }

    func skipReceiveAddress(accountID: String) {
        guard var account = account(accountID) else { return }
        account.nextReceive += 1
        updateAccount(account)
    }

    /// Moves a chain's cursor past every used address.
    func advanceCursor(accountID: String, chain: Int) {
        guard var account = account(accountID) else { return }
        let next = lastUsedIndex(accountID: accountID, chain: chain) + 1
        if chain == 0, next > account.nextReceive {
            account.nextReceive = next
            updateAccount(account)
        } else if chain == 1, next > account.nextChange {
            account.nextChange = next
            updateAccount(account)
        }
    }

    // MARK: UTXOs

    func utxos(ofAccount accountID: String) -> [UTXORecord] { utxos.values.filter { $0.accountID == accountID } }

    func replaceUTXOs(addressID: String, with records: [UTXORecord]) {
        var next = utxos.filter { $0.value.addressID != addressID }
        for r in records { next[r.id] = r }
        guard next != utxos else { return }
        utxos = next
        save(.utxos)
    }

    func updateUTXO(_ record: UTXORecord) {
        utxos[record.id] = record
        save(.utxos)
    }

    func removeUTXOs(_ ids: [String]) {
        guard ids.contains(where: { utxos[$0] != nil }) else { return }
        for id in ids { utxos[id] = nil }
        save(.utxos)
    }

    func markSpent(_ ids: [String], by txid: String?) {
        for id in ids { utxos[id]?.spentBy = txid }
        save(.utxos)
    }

    /// Coins tied to a request that has not confirmed yet.
    var reservedIDs: Set<String> {
        Set(requests.filter { $0.stage != .confirmed }.flatMap(\.inputs))
    }

    /// Only proven, unfrozen, untouched coins may be spent or counted as spendable.
    func isSpendable(_ u: UTXORecord, reserved: Set<String>) -> Bool {
        u.proof == .verified && !u.frozen && u.spentBy == nil && !u.spentInMempool && !reserved.contains(u.id)
    }

    func spendable(accountID: String) -> [UTXORecord] {
        let reserved = reservedIDs
        return utxos(ofAccount: accountID).filter { isSpendable($0, reserved: reserved) }
    }

    // MARK: Transaction archive

    private var txDirectory: URL {
        var dir = directory.appendingPathComponent("tx", isDirectory: true)
        Disk.ensure(&dir)
        return dir
    }

    private func txURL(_ txid: String) -> URL {
        // Txids reach here from the network; keep only hex so they cannot escape the folder.
        let safe = txid.lowercased().filter { $0.isHexDigit }
        return txDirectory.appendingPathComponent("\(safe).json")
    }

    func saveTx(_ tx: ProvenTx) {
        do { try Disk.save(tx, to: txURL(tx.txid)) } catch { storageError = String(localized: "保存失败：\(error.localizedDescription)") }
    }

    func loadTx(_ txid: String) -> ProvenTx? { Disk.load(ProvenTx.self, from: txURL(txid)) }

    // MARK: Requests

    func request(_ id: String) -> PendingRequest? { requests.first { $0.id == id } }

    func addRequest(_ request: PendingRequest) {
        requests.insert(request, at: 0)
        save(.requests)
    }

    func updateRequest(_ request: PendingRequest) {
        guard let i = requests.firstIndex(where: { $0.id == request.id }) else { return }
        requests[i] = request
        save(.requests)
    }

    func removeRequest(_ id: String) {
        guard let r = request(id) else { return }
        if r.stage != .confirmed { markSpent(r.inputs, by: nil) }
        requests.removeAll { $0.id == id }
        save(.requests)
    }

    // MARK: Deposit plans

    /// Reserves `count` fresh receive addresses for a plan.
    func createPlan(accountID: String, totalSats: UInt64, capSats: UInt64) throws -> DepositPlan {
        let count = try DepositPlanner.addressCount(total: totalSats, cap: capSats)
        // Make sure the cursor is not sitting on a used address.
        var index = try currentReceiveAddress(accountID: accountID).index
        var ids: [String] = []
        while ids.count < count {
            var record = try ensureAddress(accountID: accountID, chain: 0, index: index)
            index += 1
            // The address on screen in the receive tab may already be with a sender.
            if record.used || record.offered { continue }
            record.purpose = .plan
            record.offered = true
            addresses[record.id] = record
            ids.append(record.id)
        }
        save(.addresses)
        if var account = account(accountID) {
            account.nextReceive = index
            updateAccount(account)
        }
        let plan = DepositPlan(accountID: accountID, totalSats: totalSats, capSats: capSats, addressIDs: ids)
        plans.insert(plan, at: 0)
        save(.plans)
        return plan
    }

    func removePlan(_ id: String) {
        plans.removeAll { $0.id == id }
        save(.plans)
    }

    // MARK: Meta

    func updateMeta(_ change: (inout SyncMeta) -> Void) {
        change(&meta)
        save(.meta)
    }
}

/// Arithmetic of the split-deposit plan, kept free of storage for testing.
enum DepositPlanner {
    static let maxAddresses = 200

    static func addressCount(total: UInt64, cap: UInt64) throws -> Int {
        guard total > 0, cap > 0 else { throw AppError(String(localized: "请输入总金额和单地址上限。")) }
        let n = (total + cap - 1) / cap
        guard n <= UInt64(maxAddresses) else { throw AppError(String(localized: "需要 \(String(n)) 个地址，超过一次计划的上限 \(String(maxAddresses)) 个；请提高单地址上限或分几次计划。")) }
        return Int(n)
    }

    /// Suggested amount per address: around an even share, never above the cap.
    static func suggestedRange(total: UInt64, cap: UInt64, count: Int) -> ClosedRange<UInt64> {
        let even = (total + UInt64(count) - 1) / UInt64(max(count, 1))
        let low = min(even / 10 * 9, cap)
        return low...cap
    }
}
