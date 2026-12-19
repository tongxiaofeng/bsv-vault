import SwiftUI

/// Setup for a hot device: it cannot create a wallet, it imports an account from the cold one.
struct HotSetupView: View {
    @EnvironmentObject private var modes: ModeStore
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var store: WalletStore
    let onFinish: () -> Void

    private enum Step: Int { case prepare = 2, scan, review, done }

    @State private var step = Step.prepare
    @State private var scanned: ImportedAccount?
    @State private var failure: String?
    @State private var scannerRound = 0
    @State private var confirming = false
    @State private var probing = false

    var body: some View {
        VStack(spacing: 0) {
            WizardHeader(title: String(localized: "设置热钱包"), step: step.rawValue,
                         total: WizardSteps.hotTotal, onBack: back)
            ScrollView {
                Group {
                    switch step {
                    case .prepare: prepare
                    case .scan: scan
                    case .review: review
                    case .done: done
                    }
                }
                .padding(24)
            }
        }
        .safeAreaInset(edge: .bottom) { footer }
        .sheet(isPresented: $probing) { PathProbeView() }
        .confirmationDialog(String(localized: "保存账户，并把这台设备锁定为热钱包？"), isPresented: $confirming, titleVisibility: .visible) {
            Button("保存并锁定为热钱包") { save() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("锁定后 App 内没有切换入口。要重新选择模式，需要删除并重新安装 App。")
        }
    }

    private var back: (() -> Void)? {
        switch step {
        // Before anything is stored the user may still pick the other mode.
        case .prepare: return modes.isLocked ? nil : { modes.cancelPending() }
        case .scan: return { step = .prepare }
        case .review: return { rescan() }
        case .done: return nil
        }
    }

    // MARK: Steps

    private var prepare: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("连接你的冷钱包").font(.title.bold())
            Text("热钱包不生成也不保存私钥。它从冷钱包导入一个只读的账户公钥，用来查看余额、生成收款地址和构造待签名的交易。")
                .foregroundColor(.secondary)
            VStack(alignment: .leading, spacing: 14) {
                Text("开始前，请先在冷钱包设备上：").font(.headline)
                numbered(1, String(localized: "安装本 App，选择“冷钱包”，新建或恢复钱包"))
                numbered(2, String(localized: "在冷钱包首页进入“账户”，选择要用的账户"))
                numbered(3, String(localized: "点“导出账户”，让它显示二维码"))
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
            Label("账户公钥能看到这个账户的全部地址和余额，但不能花钱。它只保存在这台设备上，不会上传到任何服务器。", systemImage: "eye")
                .font(.footnote).foregroundColor(.secondary)
            Label("查询余额时，这台设备会逐个地址向公共数据源发出请求。数据源说的任何话都要用本机验证过工作量的区块头核对后才算数。", systemImage: "network")
                .font(.footnote).foregroundColor(.secondary)
        }
    }

    private var scan: some View {
        VStack(spacing: 14) {
            Text("扫描冷钱包的账户二维码").font(.title2.bold()).frame(maxWidth: .infinity, alignment: .leading)
            Text("把摄像头对准冷钱包“导出账户”页面上的二维码。").font(.subheadline).foregroundColor(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            URScannerView(accept: [URType.account]) { _, message in handle(message) }
                .id(scannerRound)
            ErrorText(text: failure)
        }
    }

    @ViewBuilder private var review: some View {
        if let account = scanned {
            VStack(alignment: .leading, spacing: 16) {
                Text("与冷钱包逐项核对").font(.title2.bold())
                Text("下面每一项都应与冷钱包屏幕上显示的完全一致。有任何一项不同，都不要保存。")
                    .font(.subheadline).foregroundColor(.secondary)
                VStack(alignment: .leading, spacing: 12) {
                    LabeledContent("名称", value: account.name.isEmpty ? String(localized: "账户 \(String(account.account))") : account.name)
                    Divider()
                    LabeledContent("主密钥指纹", value: account.fingerprint)
                    Divider()
                    LabeledContent("派生路径", value: account.path)
                    Divider()
                    LabeledContent("网络", value: BSVNetwork(rawValue: account.network)?.title ?? String(localized: "未知"))
                    Divider()
                    VStack(alignment: .leading, spacing: 6) {
                        Text("首个地址").font(.footnote).foregroundStyle(.secondary)
                        ChunkedAddress(address: account.firstAddress)
                    }
                }
                .padding()
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
                ErrorText(text: failure)
            }
        }
    }

    private var done: some View {
        VStack(spacing: 18) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 72)).foregroundColor(.green).padding(.top, 30)
            Text("热钱包已就绪").font(.title.bold())
            Text("账户已导入，正在同步区块头和余额。第一次同步需要几分钟。")
                .multilineTextAlignment(.center).foregroundColor(.secondary)
            VStack(alignment: .leading, spacing: 14) {
                Text("接下来").font(.headline)
                numbered(1, String(localized: "在“收款”里取一个地址，先用冷钱包扫码核对，再往里转入"))
                numbered(2, String(localized: "大额入金到账后，用“冷钱包同步”让冷钱包独立核验"))
                numbered(3, String(localized: "要花钱时在“发送”里构造请求，由冷钱包审核签名"))
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
        }
    }

    @ViewBuilder private var footer: some View {
        switch step {
        case .prepare:
            WizardFooter {
                Button("冷钱包已显示二维码，开始扫描") { failure = nil; step = .scan }.buttonStyle(WizardPrimaryButtonStyle())
                Button("助记词来自其他钱包？先查找资金所在路径") { probing = true }.font(.footnote)
            }
        case .scan:
            EmptyView()
        case .review:
            WizardFooter {
                Button("与冷钱包一致，保存") { confirmOrSave() }.buttonStyle(WizardPrimaryButtonStyle())
                Button("不一致，重新扫描", role: .destructive) { rescan() }
            }
        case .done:
            WizardFooter {
                Button("进入钱包", action: onFinish).buttonStyle(WizardPrimaryButtonStyle(color: .green))
            }
        }
    }

    private func numbered(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(n)").font(.subheadline.bold()).foregroundColor(.white)
                .frame(width: 24, height: 24).background(Color.accentColor, in: Circle())
            Text(text).font(.subheadline)
        }
    }

    // MARK: Actions

    private func rescan() {
        scanned = nil
        failure = nil
        scannerRound += 1
        step = .scan
    }

    private func handle(_ message: Data) {
        do {
            let account = try WatchKernel.importAccount(message)
            if account.network != app.network.rawValue {
                let other = BSVNetwork(rawValue: account.network)
                // Only a debug build offers a second network; it follows the cold wallet's.
                guard let other, BSVNetwork.selectable.contains(other) else {
                    throw AppError(String(localized: "这个账户属于\(other?.title ?? String(localized: "另一个网络"))，本应用只支持\(app.network.title)。"))
                }
                app.switchNetwork(other)
            }
            failure = nil
            scanned = account
            step = .review
        } catch {
            failure = describe(error)
            scannerRound += 1
        }
    }

    private func confirmOrSave() {
        // The lock question is only asked when this save is what locks the device.
        if modes.isLocked { save() } else { confirming = true }
    }

    private func save() {
        guard let account = scanned else { return }
        do {
            try store.addAccount(account, gapLimit: Prefs.gapLimit)
            modes.lock(.hot)
            app.startSync()
            step = .done
        } catch {
            failure = describe(error)
        }
    }
}
