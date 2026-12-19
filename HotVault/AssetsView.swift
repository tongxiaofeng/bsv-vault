import SwiftUI

/// Sums for a set of coins, split by what may actually be spent.
struct Balance {
    var spendable: UInt64 = 0
    var unconfirmed: UInt64 = 0
    var unproven: UInt64 = 0
    var outgoing: UInt64 = 0
    var frozenCount = 0

    @MainActor
    init(_ coins: [UTXORecord], store: WalletStore) {
        let reserved = store.reservedIDs
        for coin in coins {
            if coin.frozen {
                frozenCount += 1
            } else if coin.spentBy != nil || coin.spentInMempool {
                outgoing += coin.sats
            } else if coin.proof == .verified {
                // Coins held by an unsigned request are still ours and proven.
                if reserved.contains(coin.id) { outgoing += coin.sats } else { spendable += coin.sats }
            } else if coin.proof == .unconfirmed {
                unconfirmed += coin.sats
            } else {
                unproven += coin.sats
            }
        }
    }
}

struct AssetsView: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var store: WalletStore

    var body: some View {
        NavigationStack {
            Group {
                if store.accounts.isEmpty {
                    NoAccountView()
                } else {
                    list
                }
            }
            .navigationTitle("资产")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    if app.syncing {
                        Button("停止") { app.cancelSync() }
                    } else {
                        Button { app.startSync() } label: { Image(systemName: "arrow.clockwise") }
                            .disabled(store.accounts.isEmpty)
                            .accessibilityLabel("同步")
                    }
                }
            }
        }
    }

    private var list: some View {
        let all = Array(store.utxos.values)
        let total = Balance(all, store: store)
        let frozen = all.filter(\.frozen)
        return List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("可用（已验证）").font(.footnote).foregroundStyle(.secondary)
                    AmountText(sats: total.spendable, font: .system(.largeTitle, design: .rounded))
                    BalanceDetail(balance: total)
                }
                .padding(.vertical, 4)
                SyncStatusRows()
            }
            Section("账户") {
                ForEach(store.accounts) { account in
                    NavigationLink {
                        AccountAssetsView(accountID: account.id)
                    } label: {
                        let balance = Balance(all.filter { $0.accountID == account.id }, store: store)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(account.name).font(.headline)
                            SatsText(sats: balance.spendable)
                            BalanceDetail(balance: balance)
                        }
                    }
                }
            }
            if !frozen.isEmpty {
                Section {
                    ForEach(frozenByAddress(frozen), id: \.address) { group in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(group.count) 个 1 聪输出").font(.subheadline)
                            Text(group.address).font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("已冻结：疑似代币 / Ordinals（共 \(frozen.count) 个）")
                } footer: {
                    Text("正好 1 聪的输出可能承载代币或 Ordinals。它们只读列出，不计入余额，也不会被选中花费。")
                }
            }
        }
        .refreshable { app.startSync() }
    }

    private func frozenByAddress(_ coins: [UTXORecord]) -> [(address: String, count: Int)] {
        Dictionary(grouping: coins, by: \.address).map { (address: $0.key, count: $0.value.count) }.sorted { $0.address < $1.address }
    }
}

private struct BalanceDetail: View {
    let balance: Balance
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if balance.unconfirmed > 0 { Text("未确认 \(Amount.bsv(balance.unconfirmed)) BSV").foregroundStyle(.orange) }
            if balance.outgoing > 0 { Text("转出中 \(Amount.bsv(balance.outgoing)) BSV").foregroundStyle(.secondary) }
            if balance.unproven > 0 { Text("未通过验证 \(Amount.bsv(balance.unproven)) BSV（不计入可用）").foregroundStyle(.red) }
        }
        .font(.footnote).monospacedDigit()
    }
}

private struct SyncStatusRows: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var store: WalletStore

    var body: some View {
        if app.syncing {
            HStack(spacing: 10) {
                ProgressView()
                Text(app.syncStatus).font(.footnote).foregroundStyle(.secondary)
            }
        }
        ErrorText(text: app.syncError)
        LabeledContent("上次同步") {
            if let last = store.meta.lastSync {
                Text(last, format: .dateTime.month().day().hour().minute())
            } else {
                Text("从未")
            }
        }
        .font(.footnote)
        LabeledContent("区块头高度", value: app.tipHeight > 0 ? String(localized: "\(String(app.tipHeight))（检查点 \(String(app.checkpointHeight))）") : "—")
            .font(.footnote)
        LabeledContent("网络", value: app.network.title).font(.footnote)
    }
}

/// Addresses of one account with their balances.
struct AccountAssetsView: View {
    @EnvironmentObject private var store: WalletStore
    let accountID: String
    @State private var showEmpty = false

    var body: some View {
        let coins = Dictionary(grouping: store.utxos(ofAccount: accountID), by: \.addressID)
        let records = store.addresses(of: accountID).filter { showEmpty ? ($0.used || $0.offered) : coins[$0.id] != nil }
        List {
            Section {
                Toggle("显示已用完和已展示的地址", isOn: $showEmpty)
            }
            ForEach([0, 1], id: \.self) { chain in
                let rows = records.filter { $0.chain == chain }
                if !rows.isEmpty {
                    Section(chain == 0 ? "收款地址" : "找零地址") {
                        ForEach(rows) { record in
                            NavigationLink {
                                AddressDetailView(addressID: record.id)
                            } label: {
                                AddressRow(record: record, coins: coins[record.id] ?? [])
                            }
                        }
                    }
                }
            }
            if records.isEmpty {
                Text("这个账户还没有余额。").foregroundStyle(.secondary)
            }
        }
        .navigationTitle(store.account(accountID)?.name ?? String(localized: "账户"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct AddressRow: View {
    @EnvironmentObject private var store: WalletStore
    let record: AddressRecord
    let coins: [UTXORecord]

    var body: some View {
        let balance = Balance(coins, store: store)
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text("#\(record.index)").font(.caption).foregroundStyle(.secondary)
                if !record.label.isEmpty { Text(record.label).font(.subheadline) }
                Spacer()
                SatsText(sats: balance.spendable).font(.subheadline)
            }
            Text(record.address).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            HStack(spacing: 8) {
                Text("\(coins.count) 个 UTXO").font(.caption2).foregroundStyle(.secondary)
                if balance.frozenCount > 0 { Text("冻结 \(balance.frozenCount)").font(.caption2).foregroundStyle(.blue) }
                if balance.unconfirmed > 0 { Text("含未确认").font(.caption2).foregroundStyle(.orange) }
                if balance.unproven > 0 { Text("有未通过验证的输出").font(.caption2).foregroundStyle(.red) }
            }
        }
    }
}

/// One address: metadata, label, and every UTXO with confirmations and proof state.
struct AddressDetailView: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var store: WalletStore
    let addressID: String
    @State private var label = ""
    @State private var checking = false

    var body: some View {
        List {
            if let record = store.addresses[addressID] {
                Section {
                    ChunkedAddress(address: record.address, font: .system(.body, design: .monospaced))
                    LabeledContent("用途", value: "\(record.purpose.title) · \(record.chain)/\(record.index)")
                    LabeledContent("状态", value: record.used ? String(localized: "已收过款") : String(localized: "未使用"))
                    HStack {
                        VerifiedBadge(verified: record.coldVerified)
                        Spacer()
                        if !record.coldVerified { Button("送冷钱包核对") { checking = true } }
                    }
                    TextField("标签", text: $label)
                        .onSubmit { saveLabel(record) }
                        .submitLabel(.done)
                }
                let coins = store.utxos.values.filter { $0.addressID == addressID }.sorted { ($0.height, $0.id) > ($1.height, $1.id) }
                Section("UTXO") {
                    if coins.isEmpty { Text("没有未花费的输出。").foregroundStyle(.secondary) }
                    ForEach(coins) { UTXORow(coin: $0, tip: app.tipHeight) }
                }
            }
        }
        .navigationTitle("地址")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { label = store.addresses[addressID]?.label ?? "" }
        .onDisappear { if let record = store.addresses[addressID] { saveLabel(record) } }
        .sheet(isPresented: $checking) { ColdCheckView(addressID: addressID) }
    }

    private func saveLabel(_ record: AddressRecord) {
        let text = label.trimmingCharacters(in: .whitespaces)
        guard text != record.label else { return }
        var updated = record
        updated.label = text
        store.updateAddress(updated)
    }
}

struct UTXORow: View {
    let coin: UTXORecord
    let tip: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                SatsText(sats: coin.sats).font(.subheadline)
                Spacer()
                if coin.frozen {
                    Text("冻结").font(.caption2).foregroundStyle(.blue)
                } else {
                    ProofBadge(state: coin.proof)
                }
            }
            Text("\(coin.txid.prefix(16))…:\(coin.vout)").font(.caption.monospaced()).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                if coin.height > 0 {
                    Text("高度 \(coin.height) · \(coin.confirmations(tip: tip)) 次确认")
                } else {
                    Text("尚未进块")
                }
                if coin.spentBy != nil || coin.spentInMempool { Text("转出中").foregroundStyle(.orange) }
            }
            .font(.caption2).foregroundStyle(.secondary)
            if let note = coin.proofNote, coin.proof != .verified {
                Text(note).font(.caption2).foregroundStyle(coin.proof == .mismatch ? .red : .secondary)
            }
        }
    }
}
