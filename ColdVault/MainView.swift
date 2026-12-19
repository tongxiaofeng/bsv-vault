import Combine
import SwiftUI

struct MainView: View {
    @EnvironmentObject private var session: Session
    @EnvironmentObject private var wallet: WalletData

    var body: some View {
        NavigationStack {
            HomeView()
        }
        .onAppear { wallet.load(network: session.network) }
        .onChangeCompat(of: session.network) { wallet.load(network: $0) }
    }
}

private struct HomeView: View {
    @EnvironmentObject private var session: Session
    @EnvironmentObject private var netGuard: NetworkGuard
    @EnvironmentObject private var wallet: WalletData

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if session.justSetUp {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label("钱包已建好", systemImage: "checkmark.seal.fill").font(.headline).foregroundColor(.green)
                            Spacer()
                            Button { session.justSetUp = false } label: { Image(systemName: "xmark") }
                                .foregroundColor(.secondary).accessibilityLabel(Text("关闭"))
                        }
                        Text("下一步：在另一台联网的手机上安装本 App 并选择“热钱包”，然后在这里进入“账户”导出账户二维码，让热钱包扫描。")
                            .font(.subheadline)
                    }
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
                }
                if session.shouldMigrate { MigrationNotice() }
                VStack(spacing: 6) {
                    Text("钱包指纹").font(.subheadline).foregroundColor(.secondary)
                    FingerprintBadge(value: session.fingerprint)
                    HStack(spacing: 8) {
                        Text(verbatim: session.network.title)
                            .font(.subheadline.weight(.semibold))
                            .padding(.vertical, 3).padding(.horizontal, 10)
                            .background((session.network == .mainnet ? Color.blue : Color.orange).opacity(0.2), in: Capsule())
                        if session.usesPassphrase {
                            Label("含口令", systemImage: "key.fill").font(.subheadline).foregroundColor(.secondary)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding()
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))

                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("区块头高度").foregroundColor(.secondary)
                        Spacer()
                        Text(verbatim: String(wallet.tipHeight))
                            .font(.system(.title, design: .monospaced).weight(.bold))
                            .textSelection(.disabled)
                    }
                    if let problem = wallet.chainError {
                        Text(verbatim: problem).font(.footnote).foregroundColor(.red)
                    } else {
                        Text("在热钱包里输入这个高度，以生成下一批区块头和入金核验二维码。")
                            .font(.footnote).foregroundColor(.secondary)
                    }
                    Divider()
                    HStack {
                        Image(systemName: netGuard.online ? "wifi.exclamationmark" : "checkmark.shield.fill")
                        if !netGuard.online {
                            Text("离线：可以签名")
                        } else if netGuard.bypass {
                            Text("已联网（调试放行）")
                        } else {
                            Text("已联网：签名与导出已停用")
                        }
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(netGuard.online ? .red : .green)
                }
                .padding()
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))

                NavigationLink { ScanView() } label: {
                    Label("扫描", systemImage: "qrcode.viewfinder")
                        .font(.title2.weight(.bold))
                        .frame(maxWidth: .infinity, minHeight: 84)
                        .foregroundColor(.white)
                        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 18))
                }
                Text("地址核对 · 签名请求 · 入金核验")
                    .font(.footnote).foregroundColor(.secondary)

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible())], spacing: 12) {
                    NavigationLink { AccountsView() } label: { tile("账户", "square.stack.3d.up") }
                    NavigationLink { AddressesView(account: 0) } label: { tile("地址", "list.number") }
                    NavigationLink { DepositsView() } label: { tile("已核验入金", "checkmark.seal") }
                    NavigationLink { ColdSettingsView() } label: { tile("设置", "gearshape") }
                }

                Button { session.lock() } label: {
                    Label("锁定", systemImage: "lock.fill")
                }
                .buttonStyle(BigButtonStyle(color: .gray))
            }
            .padding()
        }
        .navigationTitle("冷钱包")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func tile(_ title: LocalizedStringKey, _ icon: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.title)
            Text(title).font(.headline)
        }
        .frame(maxWidth: .infinity, minHeight: 92)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
    }
}

// MARK: - Accounts

struct AccountsView: View {
    @EnvironmentObject private var session: Session
    @EnvironmentObject private var wallet: WalletData
    @State private var adding = false
    @State private var newName = ""

    var body: some View {
        List {
            Section {
                ForEach(wallet.accounts) { account in
                    NavigationLink { AccountDetailView(index: account.index) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: account.name).font(.headline)
                            Text(verbatim: account.path(coinType: session.coinType))
                                .font(.system(.footnote, design: .monospaced)).foregroundColor(.secondary)
                        }
                    }
                }
            } footer: {
                Text("每个账户是一条独立的硬化路径，彼此的地址和资金互不交叉。账户名称只保存在本机。")
            }
            Section {
                Button { newName = ""; adding = true } label: { Label("添加账户", systemImage: "plus") }
            }
        }
        .navigationTitle("账户")
        .alert("添加账户", isPresented: $adding) {
            TextField("名称", text: $newName)
            Button("添加") { wallet.addAccount(name: newName) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("新账户使用下一个序号。")
        }
    }
}

private struct AccountDetailView: View {
    let index: Int
    @EnvironmentObject private var session: Session
    @EnvironmentObject private var wallet: WalletData
    @State private var renaming = false
    @State private var newName = ""

    var body: some View {
        List {
            Section {
                FactRow(label: "名称", value: wallet.name(of: index))
                FactRow(label: "序号", value: String(index))
                FactRow(label: "路径", value: "m/44'/\(session.coinType)'/\(index)'", mono: true)
                Button("重命名") { newName = wallet.name(of: index); renaming = true }
            }
            Section {
                NavigationLink { ExportAccountView(index: index) } label: {
                    Label("导出到热钱包", systemImage: "qrcode")
                }
                NavigationLink { AddressesView(account: index) } label: {
                    Label("查看地址", systemImage: "list.number")
                }
            } footer: {
                Text("导出的是账户扩展公钥（xpub）：它不能花钱，但能看到这个账户的全部地址和余额，请只给自己的热钱包扫描。")
            }
        }
        .navigationTitle(Text(verbatim: wallet.name(of: index)))
        .alert("重命名账户", isPresented: $renaming) {
            TextField("名称", text: $newName)
            Button("保存") { wallet.rename(account: index, to: newName) }
            Button("取消", role: .cancel) {}
        }
    }
}

/// Shows the account-export QR only on request and hides it again after a minute.
private struct ExportAccountView: View {
    let index: Int
    @EnvironmentObject private var session: Session
    @EnvironmentObject private var wallet: WalletData

    static let visibleSeconds = 60
    @State private var message: Data?
    @State private var remaining = 0
    @State private var failure: String?

    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        OfflineOnly {
            ScrollView {
                VStack(spacing: 16) {
                    if let message {
                        URDisplayView(type: URType.account, message: message)
                        Text("\(remaining) 秒后自动隐藏")
                            .font(.headline).monospacedDigit()
                        Text("用热钱包扫描。注意周围的摄像头。")
                            .font(.footnote).foregroundColor(.secondary)
                        Button("立即隐藏") { self.message = nil }
                            .buttonStyle(BigButtonStyle(color: .gray))
                    } else {
                        Image(systemName: "qrcode").font(.system(size: 72)).foregroundColor(.secondary)
                        Text(verbatim: wallet.name(of: index)).font(.title2.bold())
                        Text("二维码包含这个账户的扩展公钥、路径、主密钥指纹和网络（\(session.network.title)）。拿到它的人可以看到本账户的所有地址与余额，但不能动用资金。")
                            .multilineTextAlignment(.center)
                        if let failure {
                            Text(verbatim: failure).foregroundColor(.red)
                        }
                        Button("显示导出二维码", action: show)
                            .buttonStyle(BigButtonStyle())
                        Text("二维码最多显示 \(ExportAccountView.visibleSeconds) 秒。")
                            .font(.footnote).foregroundColor(.secondary)
                    }
                }
                .padding(24)
            }
        }
        .navigationTitle("导出账户")
        .navigationBarTitleDisplayMode(.inline)
        .onReceive(tick) { _ in
            guard message != nil else { return }
            remaining -= 1
            if remaining <= 0 { message = nil }
        }
        .onDisappear { message = nil }
    }

    private func show() {
        do {
            let name = wallet.name(of: index)
            message = try session.withVault { try $0.exportAccount(index, name: name) }
            remaining = ExportAccountView.visibleSeconds
            failure = nil
        } catch {
            failure = error.localizedDescription
        }
    }
}

// MARK: - Addresses

struct AddressesView: View {
    @EnvironmentObject private var session: Session
    @EnvironmentObject private var wallet: WalletData

    @State var account: Int
    @State private var chain = 0
    @State private var index = 0
    @State private var address = ""
    @State private var failure: String?

    private var selection: [Int] { [account, chain, index] }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Picker("账户", selection: $account) {
                    ForEach(wallet.accounts) { Text(verbatim: "\($0.index) · \($0.name)").tag($0.index) }
                }
                .pickerStyle(.menu)
                Picker("类型", selection: $chain) {
                    Text("收款").tag(0)
                    Text("找零").tag(1)
                }
                .pickerStyle(.segmented)
                HStack {
                    Text("序号")
                    TextField("0", value: $index, format: .number.grouping(.never))
                        .keyboardType(.numberPad)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 110)
                    Stepper("序号", value: $index, in: 0...Int(Int32.max)).labelsHidden()
                }
                Text(verbatim: "m/44'/\(session.coinType)'/\(account)'/\(chain)/\(index)")
                    .font(.system(.footnote, design: .monospaced)).foregroundColor(.secondary)
                if let failure {
                    Text(verbatim: failure).foregroundColor(.red)
                } else if !address.isEmpty {
                    ChunkedAddress(address: address, font: .system(.title2, design: .monospaced))
                        .padding()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
                    QRCodeView(text: address)
                        .frame(maxWidth: 260)
                        .frame(maxWidth: .infinity)
                    Text("这是本机从种子独立派生的地址。与热钱包显示的地址逐段比对，完全一致才可用于收款。")
                        .font(.footnote).foregroundColor(.secondary)
                }
            }
            .padding()
        }
        .navigationTitle("地址")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .onAppear(perform: derive)
        .onChangeCompat(of: selection) { _ in derive() }
    }

    private func derive() {
        guard index >= 0, index <= Int(Int32.max) else {
            address = ""
            failure = String(localized: "序号超出范围。")
            return
        }
        do {
            address = try session.withVault { try $0.address(account: account, chain: chain, index: index) }
            failure = nil
        } catch {
            address = ""
            failure = error.localizedDescription
        }
    }
}

// MARK: - Verified deposits

struct DepositsView: View {
    @EnvironmentObject private var session: Session
    @EnvironmentObject private var wallet: WalletData

    var body: some View {
        List {
            if wallet.coins.isEmpty {
                Text("还没有核验过的入金。在热钱包生成“入金核验”二维码，然后在首页点“扫描”。")
                    .foregroundColor(.secondary)
            }
            ForEach(wallet.coins) { coin in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Label(coin.isConfirmed ? "已确认" : "待确认",
                              systemImage: coin.isConfirmed ? "checkmark.seal.fill" : "clock.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(coin.isConfirmed ? .green : .orange)
                        Spacer()
                        AmountText(sats: coin.sats, font: .system(.headline, design: .rounded))
                    }
                    ChunkedAddress(address: coin.address, font: .system(.footnote, design: .monospaced))
                    Text(verbatim: "\(coin.path) · \(coin.txid.prefix(12))…:\(coin.vout)")
                        .font(.system(.caption, design: .monospaced)).foregroundColor(.secondary)
                    Text("高度 \(String(coin.height)) · 核验时 \(coin.confirmations) 个确认 · \(coin.verifiedAt.formatted(date: .numeric, time: .shortened))")
                        .font(.caption).foregroundColor(.secondary)
                }
                .padding(.vertical, 4)
            }
        }
        .navigationTitle("已核验入金")
    }
}
