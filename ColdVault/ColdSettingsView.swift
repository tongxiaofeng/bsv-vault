import SwiftUI

struct ColdSettingsView: View {
    @EnvironmentObject private var session: Session
    @EnvironmentObject private var netGuard: NetworkGuard
    @EnvironmentObject private var wallet: WalletData

    @AppStorage(SettingsKey.confirmFeeSats) private var confirmFeeSats = Int(FeePolicy().ConfirmFeeSats)
    @AppStorage(SettingsKey.confirmFeeRate) private var confirmFeeRate = Int(FeePolicy().ConfirmFeeRate)
    @AppStorage(SettingsKey.hardFeeSats) private var hardFeeSats = Int(FeePolicy().HardFeeSats)
    @AppStorage(SettingsKey.minConfirmations) private var minConfirmations = 6
    @AppStorage(SettingsKey.biometric) private var biometric = false
    @AppStorage(QRSettings.fragmentKey) private var fragmentLen = 200
    @AppStorage(QRSettings.fpsKey) private var fps = 8.0

    var body: some View {
        Form {
            if BSVNetwork.selectable.count > 1 {
                Section {
                    Picker("网络", selection: $session.network) {
                        ForEach(BSVNetwork.selectable) { Text(verbatim: $0.title).tag($0) }
                    }
                } header: {
                    Text("开发者选项")
                } footer: {
                    Text("仅调试版可见。主网与测试网的地址、区块头和入金记录分开保存。热钱包必须选择相同的网络。")
                }
            }

            Section {
                numberRow("超过此手续费需二次确认（聪）", $confirmFeeSats)
                numberRow("超过此费率需二次确认（sat/kB）", $confirmFeeRate)
                numberRow("手续费硬上限（聪）", $hardFeeSats)
            } header: {
                Text("手续费策略")
            } footer: {
                Text("手续费超过硬上限的请求会被直接拒绝；硬上限填 0 表示不设。")
            }

            Section {
                Stepper(value: $minConfirmations, in: 1...1000) {
                    Text("最少确认数：\(minConfirmations)")
                }
            } header: {
                Text("入金核验")
            } footer: {
                Text("确认数低于此值的入金只标为“待确认”。大额入金建议调高。")
            }

            Section {
                VStack(alignment: .leading) {
                    Text("每帧载荷：\(fragmentLen) 字节")
                    Slider(value: Binding(get: { Double(fragmentLen) }, set: { fragmentLen = Int($0) }),
                           in: 50...800, step: 10)
                }
                VStack(alignment: .leading) {
                    Text("帧率：\(Int(fps)) 帧/秒")
                    Slider(value: $fps, in: 2...20, step: 1)
                }
            } header: {
                Text("动画二维码")
            } footer: {
                Text("热钱包的摄像头较旧或扫描困难时，调小每帧载荷并降低帧率。")
            }

            Section {
                if Biometrics.available {
                    Toggle("签名前验证 \(Biometrics.name)", isOn: $biometric)
                } else {
                    Text("此设备没有可用的 Face ID / Touch ID。").foregroundColor(.secondary)
                }
                NavigationLink("显示助记词") { RevealMnemonicView() }
                NavigationLink("签名记录") { SignLogView() }
                NavigationLink("升级前检查") { UpgradeChecklistView() }
            } header: {
                Text("安全")
            } footer: {
                Text("生物识别是签名前的额外检查，不能代替 PIN。离开 App \(Int(Session.backgroundTimeout)) 秒后自动锁定。")
            }

            #if DEBUG
            Section {
                Toggle("忽略联网检测", isOn: $netGuard.bypass)
            } header: {
                Text("调试")
            } footer: {
                Text("仅调试构建可见，用于在始终联网的模拟器上走通流程。正式版本没有这个开关。")
            }
            #endif

            Section {
                FactRow(label: "设备模式", value: ModeNotice.name(.cold))
            } footer: {
                Text(ModeNotice.settingsText(ModeStore.shared))
            }

            Section {
                NavigationLink { WipeView() } label: {
                    Text("擦除本机钱包").foregroundColor(.red)
                }
            }

            Section {
                FactRow(label: "App 版本", value: AppInfo.version)
                FactRow(label: "签名内核", value: SeedKernel.kernelVersion)
            }
        }
        .navigationTitle("设置")
        .scrollDismissesKeyboard(.interactively)
    }

    private func numberRow(_ label: LocalizedStringKey, _ value: Binding<Int>) -> some View {
        HStack {
            Text(label)
            Spacer(minLength: 12)
            TextField("0", value: Binding(get: { value.wrappedValue }, set: { value.wrappedValue = max(0, $0) }),
                      format: .number.grouping(.never))
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .frame(width: 120)
        }
    }
}

enum AppInfo {
    static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }
}

// MARK: - Reveal mnemonic

private struct RevealMnemonicView: View {
    @EnvironmentObject private var session: Session
    @Environment(\.dismiss) private var dismiss

    @State private var words: [String] = []
    @State private var verifying = false
    @State private var message: String?

    var body: some View {
        OfflineOnly {
            if words.isEmpty {
                FitOrScroll {
                VStack(spacing: 16) {
                    Spacer(minLength: 0)
                    PinPad(title: "再次输入 PIN 以显示助记词", message: message, disabled: verifying, onComplete: verify)
                    if verifying { ProgressView() }
                    if session.usesPassphrase {
                        Text("这里只显示助记词。BIP39 口令不保存在本机，也不会显示。")
                            .font(.footnote).foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                    }
                    Spacer(minLength: 0)
                }
                }
            } else {
                MnemonicPager(words: words, doneTitle: "完成") { dismiss() }
            }
        }
        .navigationTitle("助记词")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { words = [] }
    }

    private func verify(_ pin: String) {
        verifying = true
        message = nil
        checkPIN(pin) { result in
            verifying = false
            switch result {
            case .success(var entropy):
                words = (try? SeedKernel.mnemonic(entropy: entropy)) ?? []
                entropy.resetBytes(in: 0..<entropy.count)
                if words.isEmpty { message = String(localized: "无法生成助记词。") }
            case .failure(let error):
                message = error.localizedDescription
            }
        }
    }
}

// MARK: - Signing log

private struct SignLogView: View {
    @EnvironmentObject private var wallet: WalletData

    var body: some View {
        List {
            if wallet.signLog.isEmpty {
                Text("还没有签名记录。").foregroundColor(.secondary)
            }
            ForEach(wallet.signLog) { entry in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(entry.time.formatted(date: .numeric, time: .shortened)).font(.subheadline)
                        Spacer()
                        AmountText(sats: entry.externalTotal, font: .system(.headline, design: .rounded))
                    }
                    Text("账户 \(entry.account) · 手续费 \(String(entry.fee)) 聪")
                        .font(.footnote).foregroundColor(.secondary)
                    Text(verbatim: String(localized: "请求 \(entry.reqId)"))
                        .font(.system(.caption, design: .monospaced)).foregroundColor(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
        }
        .navigationTitle("签名记录")
    }
}

// MARK: - Upgrade checklist (PRD C19)

private struct UpgradeChecklistView: View {
    @EnvironmentObject private var netGuard: NetworkGuard

    private let before: [LocalizedStringKey] = [
        "确认助记词（以及口令）的纸质备份完好，并记下首页显示的钱包指纹。",
        "确认没有待签名的请求：热钱包里没有等待冷钱包签名的交易。",
        "记下下面的 App 版本和签名内核版本。",
        "在系统“设置 › App Store”中保持“App 更新”关闭，只在你决定升级时才联网。",
    ]
    private let during: [LocalizedStringKey] = [
        "锁定本 App，然后才关闭飞行模式、连接可信的 Wi-Fi。",
        "只打开 App Store 更新本 App，不做任何其他事情。",
        "联网期间不要解锁本 App；即使解锁，本 App 也会拒绝显示助记词和签名。",
    ]
    private let after: [LocalizedStringKey] = [
        "更新完成后立即打开飞行模式，并在“设置”中关闭 Wi-Fi 和蓝牙。",
        "打开本 App，回到此页面，核对版本号与发布说明中公布的一致。",
        "解锁后核对首页的钱包指纹没有变化，再用“地址”功能核对一个已知地址。",
    ]

    var body: some View {
        List {
            Section {
                FactRow(label: "App 版本", value: AppInfo.version)
                FactRow(label: "签名内核", value: SeedKernel.kernelVersion)
                HStack {
                    Text("网络状态").foregroundColor(.secondary)
                    Spacer()
                    if netGuard.online {
                        Text("已联网").foregroundColor(.red)
                    } else {
                        Text("离线").foregroundColor(.green)
                    }
                }
            }
            steps("升级前", before)
            steps("升级时", during)
            steps("升级后", after)
        }
        .navigationTitle("升级前检查")
    }

    private func steps(_ title: LocalizedStringKey, _ items: [LocalizedStringKey]) -> some View {
        Section {
            ForEach(items.indices, id: \.self) { i in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("\(i + 1).").monospacedDigit().foregroundColor(.secondary)
                    Text(items[i])
                }
            }
        } header: {
            Text(title)
        }
    }
}

// MARK: - Wipe

private struct WipeView: View {
    @EnvironmentObject private var session: Session

    @State private var backedUp = false
    @State private var typed = ""
    @State private var confirming = false

    private var ready: Bool { backedUp && typed.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(String(localized: "擦除")) == .orderedSame }

    var body: some View {
        Form {
            Section {
                Label("这会从本机删除种子、账户名称、区块头和核验记录，无法撤销。", systemImage: "exclamationmark.octagon.fill")
                    .foregroundColor(.red)
                    .font(.headline)
                Text("之后只能用助记词（以及口令，如果设置过）恢复。没有备份就会永久失去资金。")
                FactRow(label: "将被擦除的钱包", value: session.fingerprint.uppercased(), mono: true)
            }
            Section {
                Toggle("我已确认助记词备份完好可用", isOn: $backedUp)
                TextField("输入“擦除”以确认", text: $typed)
                    .autocorrectionDisabled()
            }
            Section {
                Button("擦除本机钱包", role: .destructive) { confirming = true }
                    .disabled(!ready)
            }
        }
        .navigationTitle("擦除钱包")
        .confirmationDialog("确定擦除？", isPresented: $confirming, titleVisibility: .visible) {
            Button("永久擦除", role: .destructive) { session.wipe() }
            Button("取消", role: .cancel) {}
        }
    }
}
