import SwiftUI

/// Form state and validation of the send screen, separate from the view for testing.
@MainActor
final class SendModel: ObservableObject {
    @Published var accountID = ""
    @Published var recipient = ""
    @Published var amountText = ""
    @Published var sendAll = false
    @Published var feeRateText = "100"
    @Published var manual = false
    @Published var manualIDs: Set<String> = []
    @Published var failure: String?

    var feeRate: UInt64? { UInt64(feeRateText).flatMap { (1...100_000).contains($0) ? $0 : nil } }
    var amount: UInt64? { Amount.sats(fromBSV: amountText).flatMap { $0 > 0 ? $0 : nil } }

    /// The coins that would be spent with the current form.
    func selection(in store: WalletStore) -> [UTXORecord] {
        let candidates = store.spendable(accountID: accountID)
        if manual { return candidates.filter { manualIDs.contains($0.id) }.sorted { $0.id < $1.id } }
        guard let feeRate, sendAll || amount != nil else { return [] }
        return CoinSelector.automatic(candidates: candidates, amount: sendAll ? nil : amount, feeRate: feeRate)
    }

    /// A reason the form cannot be turned into a request yet, or nil.
    func problem(in store: WalletStore, coins: [UTXORecord]) -> String? {
        let address = recipient.trimmingCharacters(in: .whitespacesAndNewlines)
        if address.isEmpty { return String(localized: "请输入收款地址。") }
        if !WatchKernel.isValidAddress(address, network: store.network.rawValue) { return String(localized: "收款地址无效，或不属于\(store.network.title)。") }
        guard let feeRate else { return String(localized: "费率应为 1 到 100000 sat/kB 的整数。") }
        if !sendAll, amount == nil { return String(localized: "请输入金额。") }
        if coins.isEmpty { return manual ? String(localized: "请选择要花费的币。") : String(localized: "没有足够的已验证余额。") }
        if !sendAll, let amount {
            let total = coins.reduce(UInt64(0)) { $0 + $1.sats }
            if total < amount + CoinSelector.estimateFee(inputs: coins.count, outputs: 1, feeRate: feeRate) { return String(localized: "选中的币不足以支付金额和手续费。") }
        }
        return nil
    }

    func reset() {
        recipient = ""
        amountText = ""
        sendAll = false
        manual = false
        manualIDs = []
        failure = nil
    }
}

struct SendView: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var store: WalletStore
    @StateObject private var model = SendModel()
    @State private var path: [String] = []
    @State private var confirmLink = false

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if store.accounts.isEmpty {
                    NoAccountView()
                } else {
                    form
                }
            }
            .navigationTitle("发送")
            .navigationDestination(for: String.self) { RequestView(requestID: $0) }
        }
        .keepingAccountSelection($model.accountID, in: store)
        .onChangeCompat(of: model.accountID) { _ in model.manualIDs = [] }
    }

    private var form: some View {
        let coins = model.selection(in: store)
        let problem = model.problem(in: store, coins: coins)
        let linked = CoinSelector.addressCount(coins) > 1
        return Form {
            if !store.requests.isEmpty {
                Section("签名请求与交易") {
                    ForEach(store.requests) { request in
                        NavigationLink(value: request.id) { RequestRow(request: request) }
                    }
                }
            }
            Section {
                AccountPicker(selection: $model.accountID)
                LabeledContent("可用") { SatsText(sats: store.spendable(accountID: model.accountID).reduce(0) { $0 + $1.sats }) }
            }
            Section("收款方") {
                TextField("收款人地址", text: $model.recipient, axis: .vertical)
                    .font(.system(.body, design: .monospaced))
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("粘贴") { model.recipient = (UIPasteboard.general.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
            }
            Section("金额") {
                Toggle("全部发送", isOn: $model.sendAll)
                if !model.sendAll {
                    TextField("金额（BSV）", text: $model.amountText).keyboardType(.decimalPad)
                }
                HStack {
                    Text("费率")
                    TextField("100", text: $model.feeRateText).keyboardType(.numberPad).multilineTextAlignment(.trailing)
                    Text("sat/kB").foregroundStyle(.secondary)
                }
            }
            Section {
                Toggle("手动选币", isOn: $model.manual)
                if model.manual {
                    NavigationLink {
                        CoinPickerView(accountID: model.accountID, selected: $model.manualIDs)
                    } label: {
                        LabeledContent("已选", value: String(localized: "\(String(model.manualIDs.count)) 个"))
                    }
                }
                if !coins.isEmpty {
                    LabeledContent("将花费") { SatsText(sats: coins.reduce(0) { $0 + $1.sats }) }
                    LabeledContent("输入", value: String(localized: "\(String(coins.count)) 个 UTXO，来自 \(String(CoinSelector.addressCount(coins))) 个地址"))
                }
                if linked {
                    Label("将把这些地址在链上关联", systemImage: "link").foregroundStyle(.orange)
                }
            } header: {
                Text("选币")
            } footer: {
                Text(model.manual
                     ? "只有已验证、未冻结的币可选。"
                     : (model.sendAll ? "自动选币只清空余额最大的一个地址；要一次清空多个地址，请手动选币。" : "自动选币只从单个地址取币；单个地址不够时才会跨地址，并需要你确认。"))
            }
            Section {
                Button("生成签名请求") {
                    if linked { confirmLink = true } else { build(coins) }
                }
                .disabled(problem != nil)
                ErrorText(text: model.failure ?? (model.recipient.isEmpty ? nil : problem))
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .confirmationDialog("将把这些地址在链上关联", isPresented: $confirmLink, titleVisibility: .visible) {
            Button("我明白，继续", role: .destructive) { build(coins) }
        } message: {
            Text("这笔交易同时花费 \(CoinSelector.addressCount(coins)) 个地址上的币。任何人都能据此判断这些地址属于同一人。")
        }
    }

    private func build(_ coins: [UTXORecord]) {
        guard let feeRate = model.feeRate else { return }
        do {
            let request = try app.buildRequest(
                accountID: model.accountID, coins: coins,
                recipient: model.recipient.trimmingCharacters(in: .whitespacesAndNewlines),
                sats: model.amount ?? 0, sendAll: model.sendAll, feeRate: feeRate)
            model.reset()
            path = [request.id]
        } catch {
            model.failure = describe(error)
        }
    }
}

private struct RequestRow: View {
    let request: PendingRequest
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                SatsText(sats: request.paySats).font(.subheadline)
                Spacer()
                Text(request.stage.title).font(.caption).foregroundStyle(request.stage == .confirmed ? .green : .orange)
            }
            Text(request.recipient).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        }
    }
}

/// Manual coin control (PRD H7): proven, unfrozen coins grouped by address.
struct CoinPickerView: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var store: WalletStore
    let accountID: String
    @Binding var selected: Set<String>

    var body: some View {
        let coins = store.spendable(accountID: accountID)
        let groups = Dictionary(grouping: coins, by: \.addressID)
            .map { (id: $0.key, coins: $0.value.sorted { ($0.sats, $0.id) > ($1.sats, $1.id) }) }
            .sorted { $0.id < $1.id }
        List {
            if coins.isEmpty { Text("没有可选的币。只有已验证、未冻结、未被其他请求占用的币会出现在这里。").foregroundStyle(.secondary) }
            ForEach(groups, id: \.id) { group in
                Section {
                    ForEach(group.coins) { coin in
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
                    Text(group.coins[0].address).font(.caption.monospaced()).textCase(nil)
                }
            }
        }
        .navigationTitle("选币")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("全选") { selected = Set(coins.map(\.id)) }
                Button("清空") { selected = [] }
            }
        }
        .safeAreaInset(edge: .bottom) {
            let picked = coins.filter { selected.contains($0.id) }
            VStack(spacing: 2) {
                Text("已选 \(picked.count) 个 · \(Amount.bsv(picked.reduce(0) { $0 + $1.sats })) BSV").monospacedDigit()
                if CoinSelector.addressCount(picked) > 1 {
                    Text("将把这些地址在链上关联").font(.footnote).foregroundStyle(.orange)
                }
            }
            .frame(maxWidth: .infinity).padding(10).background(.bar)
        }
    }
}

// MARK: - One request: show, scan signature, broadcast (PRD H8–H10)

struct RequestView: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var store: WalletStore
    @Environment(\.dismiss) private var dismiss
    let requestID: String
    @State private var scanning = false
    @State private var failure: String?
    @State private var busy = false
    @State private var confirmDelete = false

    var body: some View {
        List {
            if let request = store.request(requestID) {
                Section {
                    LabeledContent("状态", value: request.stage.title)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("收款方").font(.footnote).foregroundStyle(.secondary)
                        ChunkedAddress(address: request.recipient, font: .system(.body, design: .monospaced))
                    }
                    LabeledContent("金额") { SatsText(sats: request.paySats) }
                    LabeledContent("手续费") { Text("\(request.info.fee) sat（\(request.feeRate) sat/kB）").monospacedDigit() }
                    LabeledContent("输入") { Text("\(request.inputs.count) 个 · \(Amount.bsv(request.info.inputTotal)) BSV").monospacedDigit() }
                    if request.info.change > 0 {
                        LabeledContent("找零") { SatsText(sats: request.info.change) }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("找零地址（内部链 #\(request.changeIndex)）").font(.footnote).foregroundStyle(.secondary)
                            Text(request.info.changeAddress).font(.footnote.monospaced())
                        }
                    } else {
                        LabeledContent("找零", value: String(localized: "无"))
                    }
                    LabeledContent("签名后大小", value: String(localized: "\(String(request.info.signedSize)) 字节"))
                }
                stageSection(request)
                if let failure { Section { ErrorText(text: failure) } }
                if request.stage != .confirmed {
                    Section {
                        Button(request.stage == .broadcast ? "放弃跟踪并释放输入" : "取消这笔请求", role: .destructive) { confirmDelete = true }
                    } footer: {
                        if request.stage == .broadcast {
                            Text("仅当确认这笔交易没有上链、也不会再上链时才这样做。")
                        }
                    }
                }
            } else {
                Text("这笔请求已删除。").foregroundStyle(.secondary)
            }
        }
        .navigationTitle("签名请求")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $scanning) {
            NavigationStack {
                URScannerView(accept: [URType.signature]) { _, message in
                    scanning = false
                    do {
                        try app.acceptSignature(requestID: requestID, result: message)
                        failure = nil
                    } catch {
                        failure = describe(error)
                    }
                }
                .navigationTitle("扫描签名结果")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { scanning = false } } }
            }
        }
        .confirmationDialog("确定吗？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("删除请求", role: .destructive) {
                store.removeRequest(requestID)
                dismiss()
            }
        } message: {
            Text("请求删除后，冷钱包对它的签名将不再被接受，占用的币会被释放。")
        }
    }

    @ViewBuilder
    private func stageSection(_ request: PendingRequest) -> some View {
        switch request.stage {
        case .awaitingSignature:
            Section {
                URDisplayView(type: URType.signRequest, message: request.message)
                    .frame(maxWidth: .infinity)
                Button { scanning = true } label: { Label("扫描签名结果", systemImage: "qrcode.viewfinder") }
            } header: {
                Text("给冷钱包扫描")
            } footer: {
                Text("在冷钱包逐项核对收款地址、金额和手续费后签名，再回到这里扫描冷钱包显示的签名结果。")
            }
        case .signed:
            Section {
                txidRow(request)
                Button {
                    Task { await broadcast() }
                } label: {
                    if busy { ProgressView() } else { Label("广播交易", systemImage: "paperplane") }
                }
                .disabled(busy)
            } header: {
                Text("签名有效，与请求一致")
            } footer: {
                Text("广播后无法撤回。")
            }
        case .broadcast:
            Section {
                txidRow(request)
                if let at = request.broadcastAt { LabeledContent("广播时间") { Text(at, format: .dateTime) } }
                Button("立即同步") { app.startSync() }.disabled(app.syncing)
                Button("重新广播") { Task { await broadcast() } }.disabled(busy)
            } footer: {
                Text("每次同步都会查询确认情况；确认并通过本机区块头校验后，新的找零 UTXO 会连同证明一起存档。")
            }
        case .confirmed:
            Section {
                txidRow(request)
                if let height = request.confirmedHeight { LabeledContent("确认高度", value: "\(height)") }
            }
        }
    }

    private func txidRow(_ request: PendingRequest) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("txid").font(.footnote).foregroundStyle(.secondary)
            Text(request.txid ?? "").font(.footnote.monospaced()).textSelection(.enabled)
        }
    }

    private func broadcast() async {
        busy = true
        defer { busy = false }
        do {
            try await app.broadcast(requestID: requestID)
            failure = nil
        } catch {
            failure = describe(error)
        }
    }
}
