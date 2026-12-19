import SwiftUI

struct HotSettingsView: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var store: WalletStore
    @AppStorage(Prefs.apiBaseKey) private var apiBase = ""
    @AppStorage(Prefs.gapLimitKey) private var gapLimit = Prefs.defaultGapLimit
    @AppStorage(Prefs.capSatsKey) private var capSats = Prefs.defaultCapSats
    @AppStorage(QRSettings.fragmentKey) private var fragmentLen = 200
    @AppStorage(QRSettings.fpsKey) private var fps = 8.0
    @State private var importing = false
    @State private var probing = false
    @State private var capText = ""
    @State private var pendingNetwork: BSVNetwork?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(store.accounts) { account in
                        NavigationLink {
                            HotAccountDetailView(accountID: account.id)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(account.name)
                                Text("指纹 \(account.info.fingerprint) · \(account.info.path)").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Button { importing = true } label: { Label("扫描导入账户", systemImage: "qrcode.viewfinder") }
                    Button { probing = true } label: { Label("查找资金所在路径", systemImage: "point.3.connected.trianglepath.dotted") }
                } header: {
                    Text("账户（\(app.network.title)）")
                } footer: {
                    Text("账户扩展公钥只保存在本机，不会发送给任何服务器；查询链上数据时只按单个地址逐个请求。")
                }

                if BSVNetwork.selectable.count > 1 {
                    Section {
                        Picker("网络", selection: Binding(get: { app.network }, set: { pendingNetwork = $0 })) {
                            ForEach(BSVNetwork.selectable) { Text($0.title).tag($0) }
                        }
                    } header: {
                        Text("开发者选项")
                    } footer: {
                        Text("仅调试版可见。主网和测试网的账户、地址和区块头完全分开保存。")
                    }
                }

                Section {
                    TextField(Prefs.defaultAPIBase, text: $apiBase)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                        .font(.footnote.monospaced())
                    if !apiBase.isEmpty { Button("恢复默认") { apiBase = "" } }
                } header: {
                    Text("数据源")
                } footer: {
                    Text("WhatsOnChain 兼容接口的地址，不含末尾的 main / test，必须是 https。数据源说的话不被信任：每个 UTXO 都用本机校验过工作量证明的区块头核对。")
                }

                Section {
                    Stepper("地址缺口上限 \(gapLimit)", value: $gapLimit, in: 5...500, step: 5)
                    HStack {
                        Text("单地址金额上限")
                        TextField("10", text: $capText).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                        Text("BSV").foregroundStyle(.secondary)
                    }
                } header: {
                    Text("同步与分散")
                } footer: {
                    Text("同步时会在最后一个用过的地址之后继续检查这么多个未用地址；恢复旧钱包时如有遗漏可调大。单地址上限用于“分散入金计划”。")
                }

                Section {
                    VStack(alignment: .leading) {
                        Text("每帧载荷 \(fragmentLen) 字节")
                        Slider(value: Binding(get: { Double(fragmentLen) }, set: { fragmentLen = Int($0) }), in: 50...800, step: 10)
                    }
                    VStack(alignment: .leading) {
                        Text("帧率 \(Int(fps)) 帧/秒")
                        Slider(value: $fps, in: 2...20, step: 1)
                    }
                } header: {
                    Text("动画二维码")
                } footer: {
                    Text("对方摄像头较旧、扫不动时，调小每帧载荷或帧率。")
                }

                Section {
                    LabeledContent("设备模式", value: ModeNotice.name(.hot))
                } footer: {
                    Text(ModeNotice.settingsText(ModeStore.shared))
                }
                Section("关于") {
                    LabeledContent("内核版本", value: SeedKernel.kernelVersion)
                    LabeledContent("区块头检查点", value: app.checkpointHeight > 0 ? "\(app.checkpointHeight)" : "—")
                }
            }
            .navigationTitle("设置")
            .scrollDismissesKeyboard(.interactively)
            .sheet(isPresented: $importing) { ImportAccountView() }
            .sheet(isPresented: $probing) { PathProbeView() }
            .onAppear { capText = Self.plain(UInt64(max(capSats, 1))) }
            .onChangeCompat(of: capText) { text in
                if let sats = Amount.sats(fromBSV: text), sats > 0, sats <= UInt64(Int.max) { capSats = Int(sats) }
            }
            .onChangeCompat(of: gapLimit) { store.setGapLimitForAll($0) }
            .confirmationDialog("切换网络？", isPresented: Binding(get: { pendingNetwork != nil }, set: { if !$0 { pendingNetwork = nil } }), titleVisibility: .visible) {
                if let next = pendingNetwork {
                    Button("切换到\(next.title)") { app.switchNetwork(next) }
                }
            } message: {
                Text("正在进行的同步会停止。另一个网络的数据原样保留。")
            }
        }
    }

    /// Decimal BSV without grouping or trailing zeros, for the editable field.
    private static func plain(_ sats: UInt64) -> String {
        var frac = String(format: "%08llu", sats % 100_000_000)
        while frac.hasSuffix("0") { frac.removeLast() }
        return frac.isEmpty ? "\(sats / 100_000_000)" : "\(sats / 100_000_000).\(frac)"
    }
}

/// Scan the cold account export, compare on both screens, then save (PRD H1).
struct ImportAccountView: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var store: WalletStore
    @Environment(\.dismiss) private var dismiss
    @State private var scanned: ImportedAccount?
    @State private var failure: String?
    @State private var scannerRound = 0

    var body: some View {
        NavigationStack {
            ScrollView {
                if let account = scanned {
                    review(account)
                } else {
                    VStack(spacing: 12) {
                        Text("在冷钱包选择“导出账户”，用这里扫描它显示的二维码。").font(.subheadline).foregroundStyle(.secondary)
                        URScannerView(accept: [URType.account]) { _, message in handle(message) }
                            .id(scannerRound)
                        ErrorText(text: failure)
                    }
                    .padding(.top)
                }
            }
            .navigationTitle("导入账户")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }

    private func review(_ account: ImportedAccount) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("请与冷钱包屏幕逐项比对，一致后再保存。").font(.headline)
            Group {
                LabeledContent("名称", value: account.name.isEmpty ? String(localized: "账户 \(String(account.account))") : account.name)
                LabeledContent("主密钥指纹", value: account.fingerprint)
                LabeledContent("派生路径", value: account.path)
                LabeledContent("网络", value: BSVNetwork(rawValue: account.network)?.title ?? String(localized: "未知"))
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("首个地址").font(.footnote).foregroundStyle(.secondary)
                ChunkedAddress(address: account.firstAddress)
            }
            ErrorText(text: failure)
            Button {
                do {
                    try store.addAccount(account, gapLimit: Prefs.gapLimit)
                    dismiss()
                    app.startSync()
                } catch {
                    failure = describe(error)
                }
            } label: {
                Text("与冷钱包一致，保存").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            Button("不一致，重新扫描", role: .destructive) {
                scanned = nil
                failure = nil
                scannerRound += 1
            }
        }
        .padding()
    }

    private func handle(_ message: Data) {
        do {
            let account = try WatchKernel.importAccount(message)
            guard account.network == app.network.rawValue else {
                let other = BSVNetwork(rawValue: account.network)?.title ?? String(localized: "另一个网络")
                if BSVNetwork.selectable.count > 1 {
                    throw AppError(String(localized: "这个账户属于\(other)，当前是\(app.network.title)。请先在设置里切换网络再导入。"))
                }
                throw AppError(String(localized: "这个账户属于\(other)，本应用只支持\(app.network.title)。"))
            }
            guard store.account(account.storeID) == nil else { throw AppError(String(localized: "这个账户已经导入过了。")) }
            scanned = account
            failure = nil
        } catch {
            failure = describe(error)
            // The scanner stops after delivering one message; start a fresh one.
            scannerRound += 1
        }
    }
}

struct HotAccountDetailView: View {
    @EnvironmentObject private var store: WalletStore
    @Environment(\.dismiss) private var dismiss
    let accountID: String
    @State private var name = ""
    @State private var confirmRemove = false

    var body: some View {
        Form {
            if let account = store.account(accountID) {
                Section("名称") {
                    TextField("账户名称", text: $name)
                        .submitLabel(.done)
                        .onSubmit { rename(account) }
                }
                Section {
                    LabeledContent("主密钥指纹", value: account.info.fingerprint)
                    LabeledContent("派生路径", value: account.info.path)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("首个地址").font(.footnote).foregroundStyle(.secondary)
                        ChunkedAddress(address: account.info.firstAddress, font: .system(.body, design: .monospaced))
                    }
                    LabeledContent("下一个收款序号", value: "\(account.nextReceive)")
                    LabeledContent("下一个找零序号", value: "\(account.nextChange)")
                    LabeledContent("已派生地址", value: String(localized: "\(String(store.addresses(of: accountID).count)) 个"))
                    LabeledContent("地址缺口上限", value: "\(account.gapLimit)")
                }
                Section {
                    Button("移除账户", role: .destructive) { confirmRemove = true }
                } footer: {
                    Text("只删除本机的观察数据（地址、标签、证明存档索引）。资金不受影响，之后可以从冷钱包重新导入。")
                }
            }
        }
        .navigationTitle("账户")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { name = store.account(accountID)?.name ?? "" }
        .onDisappear { if let account = store.account(accountID) { rename(account) } }
        .confirmationDialog("移除这个账户？", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("移除", role: .destructive) {
                store.removeAccount(accountID)
                dismiss()
            }
        } message: {
            Text("标签和入金计划会一并删除，未完成的签名请求也会作废。")
        }
    }

    private func rename(_ account: AccountRecord) {
        let text = name.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, text != account.name else { return }
        var updated = account
        updated.name = text
        store.updateAccount(updated)
    }
}
