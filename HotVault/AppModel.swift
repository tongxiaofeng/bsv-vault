import SwiftUI

/// Root state: the active network with its store and header chain, and the
/// running sync.
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var network: BSVNetwork
    @Published private(set) var store: WalletStore
    @Published private(set) var tipHeight = 0
    @Published private(set) var checkpointHeight = 0
    @Published private(set) var syncing = false
    @Published private(set) var syncStatus = ""
    @Published var syncError: String?

    private(set) var headers: HeaderStore
    private var syncTask: Task<Void, Never>?
    /// Lets a cancelled run finish without touching the state of its successor.
    private var syncGeneration = 0

    init() {
        let network = BSVNetwork.saved(forKey: Prefs.networkKey)
        let store = WalletStore(network: network)
        self.network = network
        self.store = store
        headers = HeaderStore(network: network, directory: store.directory)
        refreshHeaderInfo()
    }

    private func refreshHeaderInfo() {
        let headers = self.headers
        Task {
            let tip = await headers.tipHeight
            let checkpoint = await headers.checkpointHeight
            // Ignore the answer if the network was switched meanwhile.
            guard headers === self.headers else { return }
            tipHeight = tip
            checkpointHeight = checkpoint
        }
    }

    func switchNetwork(_ next: BSVNetwork) {
        guard next != network else { return }
        cancelSync()
        UserDefaults.standard.set(next.rawValue, forKey: Prefs.networkKey)
        let store = WalletStore(network: next)
        self.store = store
        headers = HeaderStore(network: next, directory: store.directory)
        network = next
        tipHeight = 0
        checkpointHeight = 0
        syncError = nil
        refreshHeaderInfo()
    }

    func makeSource() throws -> ChainDataSource {
        try WhatsOnChainSource(apiBase: Prefs.apiBase, network: network)
    }

    // MARK: Sync

    func startSync() {
        guard syncTask == nil else { return }
        let store = self.store
        let headers = self.headers
        syncing = true
        syncError = nil
        syncStatus = String(localized: "准备同步…")
        syncGeneration += 1
        let generation = syncGeneration
        syncTask = Task { [weak self] in
            var failure: String?
            do {
                guard let self else { return }
                let engine = SyncEngine(
                    store: store, headers: headers, source: try self.makeSource(),
                    report: { [weak self] text in if self?.syncGeneration == generation { self?.syncStatus = text } },
                    onTip: { [weak self] tip in if self?.syncGeneration == generation { self?.tipHeight = tip } })
                try await engine.run()
            } catch {
                failure = describe(error)
            }
            guard let self, self.syncGeneration == generation else { return }
            self.syncError = failure
            self.syncing = false
            self.syncStatus = ""
            self.syncTask = nil
        }
    }

    func cancelSync() {
        syncTask?.cancel()
        syncTask = nil
        syncGeneration += 1
        syncing = false
        syncStatus = ""
    }

    // MARK: Spending

    /// Builds a sign request and stores it so it survives restarts (PRD H8).
    func buildRequest(accountID: String, coins: [UTXORecord], recipient: String, sats: UInt64, sendAll: Bool, feeRate: UInt64) throws -> PendingRequest {
        guard var account = store.account(accountID) else { throw AppError(String(localized: "账户不存在。")) }
        guard !coins.isEmpty else { throw AppError(String(localized: "没有选中任何可用的币。")) }
        let inputs: [SpendParams.Input] = try coins.map { coin in
            guard let tx = store.loadTx(coin.txid) else { throw AppError(String(localized: "本机缺少交易 \(String(coin.txid.prefix(12)))… 的存档，请先同步。")) }
            return .init(rawTx: tx.rawTx, vout: coin.vout, chain: coin.chain, index: coin.index)
        }
        // Change always goes to an internal address that has never been used (PRD P5).
        var changeIndex = account.nextChange
        while try store.ensureAddress(accountID: accountID, chain: 1, index: changeIndex, purpose: .change).used { changeIndex += 1 }
        let params = SpendParams(
            network: account.info.network, fingerprint: account.info.fingerprint, xpub: account.info.xpub,
            account: account.info.account, coin: account.info.coin, inputs: inputs,
            payments: [.init(address: recipient, sats: sendAll ? 0 : sats)],
            sendAll: sendAll, changeIndex: changeIndex, feeRate: feeRate, maxFee: 0)
        let built: (message: Data, info: BuiltRequestInfo)
        do {
            built = try WatchKernel.buildSignRequest(params)
        } catch let error as KernelError where error.detail.contains("larger than 1 MB") {
            throw AppError(String(localized: "签名请求超过 1 MB 上限，无法用二维码传给冷钱包。请减少选中的币，把这笔交易拆成几笔。"))
        } catch let error as KernelError where error.detail.contains("insufficient funds") || error.detail.contains("do not cover the fee") {
            throw AppError(String(localized: "选中的币不足以支付金额和手续费。"))
        }
        account.nextChange = changeIndex + 1
        store.updateAccount(account)
        let request = PendingRequest(
            id: built.info.reqId, accountID: accountID, message: built.message, info: built.info,
            inputs: coins.map(\.id), recipient: recipient,
            paySats: sendAll ? built.info.inputTotal - built.info.fee : sats,
            sendAll: sendAll, feeRate: feeRate, changeIndex: changeIndex)
        store.addRequest(request)
        return request
    }

    /// Accepts the cold side's answer only if the kernel finds it valid for this exact request (PRD H9).
    func acceptSignature(requestID: String, result: Data) throws {
        guard var request = store.request(requestID) else { throw AppError(String(localized: "请求已不存在。")) }
        let verified = try WatchKernel.verifySignResult(request: request.message, result: result)
        request.rawTx = verified.rawTx
        request.txid = verified.txid
        request.stage = .signed
        store.updateRequest(request)
    }

    func broadcast(requestID: String) async throws {
        guard var request = store.request(requestID), let rawTx = request.rawTx, let txid = request.txid else {
            throw AppError(String(localized: "这笔请求还没有通过校验的签名。"))
        }
        let source = try makeSource()
        do {
            let reported = try await source.broadcast(rawTxHex: rawTx)
            guard reported == txid.lowercased() else { throw AppError(String(localized: "广播服务返回的 txid 与本机计算的不一致：\(String(reported.prefix(64)))")) }
        } catch DataSourceError.http(_, let body) where body.lowercased().contains("already") {
            // Sent before (for example the reply was lost); the network has it.
        }
        request.stage = .broadcast
        request.broadcastAt = Date()
        store.updateRequest(request)
        store.markSpent(request.inputs, by: txid)
        // Keep the bytes so the change output can be checked before it confirms.
        if store.loadTx(txid) == nil {
            store.saveTx(ProvenTx(txid: txid, rawTx: rawTx, bump: "", height: 0, merkleRoot: ""))
        }
    }
}

// MARK: - Coin selection

/// Picks coins for a payment. By default everything comes from one address so
/// that no two addresses are linked on chain (PRD H7, P8).
enum CoinSelector {
    /// Size-based estimate for P2PKH inputs and outputs; the kernel computes the real fee.
    static func estimateFee(inputs: Int, outputs: Int, feeRate: UInt64) -> UInt64 {
        let size = UInt64(10 + 148 * inputs + 34 * outputs)
        return max(1, (size * feeRate + 999) / 1000)
    }

    /// `amount` nil means "send everything": the richest single address is emptied.
    static func automatic(candidates: [UTXORecord], amount: UInt64?, feeRate: UInt64) -> [UTXORecord] {
        let byAddress = Dictionary(grouping: candidates, by: \.addressID)
            .mapValues { $0.sorted { ($0.sats, $0.id) > ($1.sats, $1.id) } }
        func total(_ coins: [UTXORecord]) -> UInt64 { coins.reduce(0) { $0 + $1.sats } }
        guard let amount else {
            return byAddress.values.max { (total($0), $0.first?.id ?? "") < (total($1), $1.first?.id ?? "") } ?? []
        }
        func cover(_ coins: [UTXORecord]) -> [UTXORecord]? {
            var picked: [UTXORecord] = []
            var sum: UInt64 = 0
            for coin in coins {
                picked.append(coin)
                sum += coin.sats
                if sum >= amount + estimateFee(inputs: picked.count, outputs: 2, feeRate: feeRate) { return picked }
            }
            return nil
        }
        // Prefer the single address that needs the fewest inputs, then the smallest one.
        let single = byAddress.values.compactMap(cover).min {
            ($0.count, total($0), $0[0].id) < ($1.count, total($1), $1[0].id)
        }
        if let single { return single }
        // No single address is enough: fall back to the largest coins overall (caller must warn).
        return cover(candidates.sorted { ($0.sats, $0.id) > ($1.sats, $1.id) }) ?? []
    }

    static func addressCount(_ coins: [UTXORecord]) -> Int { Set(coins.map(\.addressID)).count }
}

// MARK: - Cold sync messages

/// Splits headers and deposit proofs into messages that each stay well below
/// the 1 MB transport limit (PRD H19, Q7).
enum DepositBuilder {
    static let maxHeadersPerMessage = 8000
    static let byteBudget = 700_000

    static func segments(account: ImportedAccount, startHeight: Int, headers: Data, proofs: [DepositProofInput]) throws -> [Data] {
        let size = HeaderStore.headerSize
        var parts: [(start: Int, headers: Data, proofs: [DepositProofInput])] = []
        var offset = 0
        while offset < headers.count {
            let length = min(maxHeadersPerMessage * size, headers.count - offset)
            parts.append((startHeight + offset / size, headers.subdata(in: offset..<(offset + length)), []))
            offset += length
        }
        // Proofs go after every header they depend on has been delivered.
        var used = parts.last?.headers.count ?? byteBudget
        for proof in proofs {
            let cost = (proof.rawTx.count + proof.bump.count) / 2
            if parts.isEmpty || used + cost > byteBudget {
                parts.append((startHeight + headers.count / size, Data(), []))
                used = 0
            }
            parts[parts.count - 1].proofs.append(proof)
            used += cost
        }
        do {
            return try parts.map { try WatchKernel.buildDeposit(account, startHeight: $0.start, headers: $0.headers, proofs: $0.proofs) }
        } catch let error as KernelError where error.detail.contains("larger than 1 MB") {
            throw AppError(String(localized: "有一笔入金交易太大，单条消息超过 1 MB，无法送冷钱包核验。"))
        }
    }
}
