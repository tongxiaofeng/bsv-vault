import SwiftUI

/// Builds the header and deposit-proof messages for the cold device (PRD H19).
struct ColdSyncView: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var store: WalletStore
    @State private var accountID = ""
    @State private var coldHeightText = ""
    @State private var selected: Set<String> = []
    @State private var failure: String?
    @State private var building = false
    @State private var segments: [Data] = []
    @State private var showing = false

    /// Coins whose proof is archived and can be handed to the cold side.
    private var provable: [UTXORecord] {
        store.utxos(ofAccount: accountID)
            .filter { $0.proof == .verified && !$0.frozen && $0.spentBy == nil }
            .sorted { ($0.height, $0.id) > ($1.height, $1.id) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if store.accounts.isEmpty {
                    NoAccountView()
                } else {
                    form
                }
            }
            .navigationTitle("冷钱包同步")
            .navigationDestination(isPresented: $showing) { DepositSegmentsView(segments: segments) }
        }
        .keepingAccountSelection($accountID, in: store)
        .onChangeCompat(of: accountID) { _ in selected = [] }
    }

    private var form: some View {
        let coins = provable
        let coldHeight = Int(coldHeightText)
        return Form {
            Section {
                AccountPicker(selection: $accountID)
                LabeledContent("本机区块头高度", value: app.tipHeight > 0 ? "\(app.tipHeight)" : "—")
                TextField("冷钱包当前区块头高度", text: $coldHeightText).keyboardType(.numberPad)
                if let coldHeight, app.tipHeight >= coldHeight {
                    let count = app.tipHeight - coldHeight
                    LabeledContent("需要传输", value: String(localized: "\(String(count)) 个区块头，约 \(String(max(1, (count + DepositBuilder.maxHeadersPerMessage - 1) / DepositBuilder.maxHeadersPerMessage))) 段"))
                }
            } footer: {
                Text("冷钱包的区块头高度显示在它的首页。本机会导出从该高度之后到最新的区块头，冷钱包自行校验工作量证明。")
            }
            Section {
                if coins.isEmpty { Text("没有已验证的 UTXO 可供核验。").foregroundStyle(.secondary) }
                ForEach(coins) { coin in
                    Button {
                        if selected.contains(coin.id) { selected.remove(coin.id) } else { selected.insert(coin.id) }
                    } label: {
                        HStack {
                            Image(systemName: selected.contains(coin.id) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(selected.contains(coin.id) ? Color.accentColor : .secondary)
                            UTXORow(coin: coin, tip: app.tipHeight)
                        }
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                HStack {
                    Text("附带入金证明（可选）")
                    Spacer()
                    if !coins.isEmpty {
                        Button(selected.count == coins.count ? "全不选" : "全选") {
                            selected = selected.count == coins.count ? [] : Set(coins.map(\.id))
                        }
                        .font(.footnote)
                    }
                }
            }
            Section {
                Button {
                    Task { await build(coldHeight: coldHeight ?? 0, coins: coins.filter { selected.contains($0.id) }) }
                } label: {
                    if building { ProgressView() } else { Text("生成二维码") }
                }
                .disabled(coldHeight == nil || building)
                ErrorText(text: failure)
            }
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func build(coldHeight: Int, coins: [UTXORecord]) async {
        guard let account = store.account(accountID) else { return }
        building = true
        defer { building = false }
        do {
            let headers = app.headers
            let tip = await headers.tipHeight
            let checkpoint = await headers.checkpointHeight
            guard coldHeight >= checkpoint else { throw AppError(String(localized: "冷钱包高度不应低于内置检查点 \(String(checkpoint))，请核对输入。")) }
            guard coldHeight <= tip else { throw AppError(String(localized: "本机区块头（\(String(tip))）落后于冷钱包，请先在“资产”页同步。")) }
            if coldHeight == tip, coins.isEmpty { throw AppError(String(localized: "冷钱包的区块头已是最新，且没有选择要核验的入金。")) }
            let raw = try await headers.rawHeaders(from: coldHeight + 1, count: tip - coldHeight)
            // One proof covers every output of a transaction to the same address.
            var seen: Set<String> = []
            var proofs: [DepositProofInput] = []
            for coin in coins where seen.insert("\(coin.txid)/\(coin.addressID)").inserted {
                guard let tx = store.loadTx(coin.txid), !tx.bump.isEmpty else {
                    throw AppError(String(localized: "本机缺少交易 \(String(coin.txid.prefix(12)))… 的证明存档，请先同步。"))
                }
                proofs.append(DepositProofInput(rawTx: tx.rawTx, bump: tx.bump, chain: coin.chain, index: coin.index))
            }
            segments = try DepositBuilder.segments(account: account.info, startHeight: coldHeight + 1, headers: raw, proofs: proofs)
            failure = nil
            showing = true
        } catch {
            failure = describe(error)
        }
    }
}

/// Steps through the messages one at a time; the cold side must take them in order.
private struct DepositSegmentsView: View {
    let segments: [Data]
    @State private var index = 0

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if segments.indices.contains(index) {
                    Text("第 \(index + 1)/\(segments.count) 段").font(.title2.weight(.semibold)).monospacedDigit()
                    URDisplayView(type: URType.deposit, message: segments[index])
                        .id(index)
                    Text("\(segments[index].count / 1024 + 1) KB")
                        .font(.footnote).foregroundStyle(.secondary)
                    HStack {
                        Button { index -= 1 } label: { Label("上一段", systemImage: "chevron.left") }
                            .disabled(index == 0)
                        Spacer()
                        Button { index += 1 } label: { Label("下一段", systemImage: "chevron.right") }
                            .disabled(index >= segments.count - 1)
                            .buttonStyle(.borderedProminent)
                    }
                    Text(segments.count > 1
                         ? "用冷钱包的“入金核验”依次扫描。冷钱包提示本段已导入后，再点“下一段”；顺序不能跳。"
                         : "用冷钱包的“入金核验”扫描。")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .padding()
        }
        .navigationTitle("区块头与入金证明")
        .navigationBarTitleDisplayMode(.inline)
    }
}
