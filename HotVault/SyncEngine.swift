import Foundation

/// One pass over headers, outgoing transactions and every address inside the
/// gap limit (PRD H4, H5, H10, H12, H18). State is saved address by address,
/// so a cancelled run picks up where it stopped.
@MainActor
final class SyncEngine {
    private let store: WalletStore
    private let headers: HeaderStore
    private let source: ChainDataSource
    private let report: (String) -> Void
    private let onTip: (Int) -> Void

    init(store: WalletStore, headers: HeaderStore, source: ChainDataSource,
         report: @escaping (String) -> Void, onTip: @escaping (Int) -> Void) {
        self.store = store
        self.headers = headers
        self.source = source
        self.report = report
        self.onTip = onTip
    }

    func run() async throws {
        report(String(localized: "同步区块头…"))
        let report = self.report
        let onTip = self.onTip
        try await headers.sync(source: source) { have, target in
            await MainActor.run {
                report(String(localized: "同步区块头 \(String(have)) / \(String(target))"))
                onTip(have)
            }
        }
        onTip(await headers.tipHeight)

        try await recheckStoredProofs()
        try await trackBroadcasts()

        // Addresses checked since an interrupted run began are skipped this time.
        // Older interruptions are not resumed: their results would be stale. The window is
        // short because a skipped address keeps its old state, so a deposit that confirmed
        // in the meantime would stay "unconfirmed" while the run reports itself as fresh.
        var resumeFrom = store.meta.runStartedAt
        if let started = resumeFrom, Date().timeIntervalSince(started) > 2 * 60 { resumeFrom = nil }
        if resumeFrom == nil { store.updateMeta { $0.runStartedAt = Date() } }
        for account in store.accounts {
            for chain in 0...1 {
                try await scan(accountID: account.id, chain: chain, resumeFrom: resumeFrom)
            }
        }
        store.updateMeta {
            $0.runStartedAt = nil
            $0.lastSync = Date()
        }
    }

    // MARK: Addresses

    private func scan(accountID: String, chain: Int, resumeFrom: Date?) async throws {
        var index = 0
        while let account = store.account(accountID) {
            let cursor = chain == 0 ? account.nextReceive : account.nextChange
            let end = max(store.lastUsedIndex(accountID: accountID, chain: chain) + 1, cursor) + account.gapLimit
            guard index < end else { break }
            try Task.checkCancellation()
            let record = try store.ensureAddress(accountID: accountID, chain: chain, index: index)
            index += 1
            if let resumeFrom, let checked = record.lastChecked, checked >= resumeFrom { continue }
            report(String(localized: "\(account.name) · \(chain == 0 ? String(localized: "收款") : String(localized: "找零"))地址 \(String(record.index + 1)) / \(String(end))"))
            try await syncAddress(record)
            // One address per request, irregularly spaced (PRD P11).
            try await Task.sleep(nanoseconds: UInt64.random(in: 80_000_000...350_000_000))
        }
        store.advanceCursor(accountID: accountID, chain: chain)
    }

    private func syncAddress(_ initial: AddressRecord) async throws {
        var record = initial
        let remote = try await source.unspent(address: record.address)
        if !record.used {
            if remote.isEmpty {
                record.used = try await source.hasHistory(address: record.address)
            } else {
                record.used = true
            }
        }
        var kept: [UTXORecord] = []
        for r in remote {
            try Task.checkCancellation()
            let id = UTXORecord.makeID(txid: r.txid, vout: r.vout)
            var coin = store.utxos[id] ?? UTXORecord(
                txid: r.txid, vout: r.vout, sats: r.sats, accountID: record.accountID, addressID: record.id,
                address: record.address, chain: record.chain, index: record.index, height: r.height, frozen: r.sats == 1)
            coin.spentInMempool = r.spentInMempool
            // A proven coin is settled; anything else (or a changed claim) is proven again.
            if coin.proof != .verified || coin.sats != r.sats {
                coin.sats = r.sats
                coin.frozen = r.sats == 1
                coin.height = r.height
                if coin.frozen {
                    // Frozen coins are never spent, so no proof is fetched for them (PRD H12).
                    coin.proof = r.height > 0 ? .unchecked : .unconfirmed
                } else {
                    coin = try await prove(coin)
                }
            }
            kept.append(coin)
        }
        store.replaceUTXOs(addressID: record.id, with: kept)
        record.lastChecked = Date()
        // Keep label and verification edits made in the UI while the request was in flight.
        if let current = store.addresses[record.id] {
            record.label = current.label
            record.coldVerified = current.coldVerified
            record.offered = current.offered
            record.purpose = current.purpose
        }
        store.updateAddress(record)
    }

    // MARK: Proofs

    /// Sets the proof state of a coin. Network failures are thrown (the run
    /// stops and can resume); bad data from the source only marks the coin.
    private func prove(_ input: UTXORecord) async throws -> UTXORecord {
        var coin = input
        coin.proofNote = nil
        guard coin.height > 0 else {
            let raw: Data
            if let stored = store.loadTx(coin.txid), let data = Data(hex: stored.rawTx) {
                raw = data
            } else {
                raw = try await source.rawTx(txid: coin.txid)
            }
            if let problem = outputProblem(coin, rawTx: raw) {
                coin.proof = .mismatch
                coin.proofNote = problem
            } else {
                coin.proof = .unconfirmed
                if store.loadTx(coin.txid) == nil {
                    store.saveTx(ProvenTx(txid: coin.txid, rawTx: raw.hex, bump: "", height: 0, merkleRoot: ""))
                }
            }
            return coin
        }
        if coin.height < headers.earliestHeight {
            coin.proof = .beforeCheckpoint
            coin.proofNote = String(localized: "所在区块早于内置检查点（高度 \(String(headers.earliestHeight))），本机没有可用于校验的区块头。")
            return coin
        }
        let beef = try await source.beef(txid: coin.txid)
        do {
            let proven = try WatchKernel.parseBEEF(beef)
            guard proven.txid.lowercased() == coin.txid else { throw AppError(String(localized: "数据源返回了另一笔交易的证明。")) }
            guard proven.height <= (await headers.tipHeight) else {
                coin.proof = .awaitingHeaders
                return coin
            }
            let root = try await headers.merkleRoot(height: proven.height)
            guard root.lowercased() == proven.merkleRoot.lowercased() else {
                throw AppError(String(localized: "Merkle 根与本机区块头（高度 \(String(proven.height))）不符。"))
            }
            guard let raw = Data(hex: proven.rawTx) else { throw AppError(String(localized: "证明中的交易无法解析。")) }
            if let problem = outputProblem(coin, rawTx: raw) { throw AppError(problem) }
            coin.height = proven.height
            coin.proof = .verified
            store.saveTx(proven)
        } catch {
            coin.proof = .mismatch
            coin.proofNote = error.localizedDescription
        }
        return coin
    }

    /// Checks against the transaction bytes that the output pays this address this amount.
    private func outputProblem(_ coin: UTXORecord, rawTx: Data) -> String? {
        guard let info = try? WatchKernel.inspectTx(rawTx, network: store.network.rawValue) else { return String(localized: "交易无法解析。") }
        guard info.txid.lowercased() == coin.txid else { return String(localized: "交易内容与 txid 不符。") }
        guard let output = info.outputs.first(where: { $0.vout == coin.vout }) else { return String(localized: "交易没有第 \(String(coin.vout)) 个输出。") }
        guard output.address == coin.address else { return String(localized: "该输出并不支付到这个地址。") }
        guard output.sats == coin.sats else { return String(localized: "该输出金额与数据源所报不符。") }
        return nil
    }

    /// Compares every archived proof with the current header chain, so a
    /// reorganisation demotes coins without any network round trip.
    private func recheckStoredProofs() async throws {
        let tip = await headers.tipHeight
        for coin in store.utxos.values where coin.proof == .verified {
            try Task.checkCancellation()
            var ok = false
            if coin.height <= tip, let stored = store.loadTx(coin.txid), !stored.bump.isEmpty, stored.height == coin.height,
               let root = try? await headers.merkleRoot(height: coin.height) {
                ok = root.lowercased() == stored.merkleRoot.lowercased()
            }
            if !ok {
                var changed = coin
                changed.proof = .unchecked
                changed.proofNote = String(localized: "区块头链已变化，等待重新验证。")
                store.updateUTXO(changed)
            }
        }
    }

    // MARK: Outgoing transactions

    private func trackBroadcasts() async throws {
        for request in store.requests where request.stage == .broadcast {
            try Task.checkCancellation()
            guard let txid = request.txid else { continue }
            report(String(localized: "跟踪交易 \(String(txid.prefix(10)))…"))
            guard case .confirmed(let height) = try await source.txStatus(txid: txid) else { continue }
            // Believe the confirmation only with a proof that matches our headers.
            guard let proven = try? WatchKernel.parseBEEF(try await source.beef(txid: txid)),
                  proven.txid.lowercased() == txid.lowercased(),
                  let root = try? await headers.merkleRoot(height: proven.height),
                  root.lowercased() == proven.merkleRoot.lowercased() else { continue }
            store.saveTx(proven)
            var done = request
            done.stage = .confirmed
            done.confirmedHeight = proven.height > 0 ? proven.height : height
            store.updateRequest(done)
            store.removeUTXOs(request.inputs)
        }
    }
}
