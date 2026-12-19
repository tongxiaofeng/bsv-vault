import SwiftUI

/// One scanner for everything the hot wallet can send; the message type picks the next screen.
struct ScanView: View {
    @EnvironmentObject private var session: Session
    @EnvironmentObject private var netGuard: NetworkGuard
    @EnvironmentObject private var wallet: WalletData
    @Environment(\.dismiss) private var dismiss

    private enum Stage {
        case scanning
        case working(LocalizedStringKey)
        case address(AddressCheckResult)
        case review(Data, SignReview)
        case signed(Data, SignReview)
        case deposit(DepositResult)
        case refused(title: LocalizedStringKey, detail: String)
        case offlineRequired
    }

    @State private var stage = Stage.scanning

    var body: some View {
        content
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
    }

    private var title: LocalizedStringKey {
        switch stage {
        case .scanning, .working: return "扫描"
        case .address: return "地址核对"
        case .review: return "核对交易"
        case .signed: return "签名结果"
        case .deposit: return "入金核验"
        case .refused: return "已拒绝"
        case .offlineRequired: return "需要离线"
        }
    }

    @ViewBuilder private var content: some View {
        switch stage {
        case .scanning:
            ScrollView {
                URScannerView(accept: [URType.address, URType.signRequest, URType.deposit], onMessage: route)
                Text("可扫描热钱包显示的三种二维码：地址核对、签名请求、入金核验。")
                    .font(.footnote).foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
            }
        case .working(let label):
            VStack(spacing: 16) {
                ProgressView().controlSize(.large)
                Text(label).font(.headline)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .address(let result):
            AddressCheckView(result: result, onAgain: { stage = .scanning }, onDone: { dismiss() })
        case .review(let message, let review):
            SignReviewView(message: message, review: review,
                           onSigned: { stage = .signed($0, review) },
                           onRefused: { stage = .refused(title: "拒绝签名", detail: $0) },
                           onCancel: { dismiss() })
        case .signed(let signature, let review):
            SignedView(signature: signature, review: review) { dismiss() }
        case .deposit(let result):
            DepositResultView(result: result, onAgain: { stage = .scanning }, onDone: { dismiss() })
        case .refused(let title, let detail):
            RefusalView(title: title, detail: detail, onAgain: { stage = .scanning }, onDone: { dismiss() })
        case .offlineRequired:
            VStack(spacing: 12) {
                BlockedNotice()
                Button("返回") { dismiss() }
                    .buttonStyle(BigButtonStyle(color: .gray))
                    .padding()
            }
        }
    }

    private func route(type: String, message: Data) {
        switch type {
        case URType.address:
            do {
                stage = .address(try session.withVault { try $0.checkAddress(message) })
            } catch {
                stage = .refused(title: "无法核对地址", detail: error.localizedDescription)
            }
        case URType.signRequest:
            // Signing requests are not even parsed while a network is reachable.
            guard !netGuard.blocked else {
                stage = .offlineRequired
                return
            }
            stage = .working("正在校验签名请求…")
            let policy = ColdSettings.feePolicy
            session.perform({ try $0.review(message, policy: policy) }) { result in
                switch result {
                case .success(let review): stage = .review(message, review)
                case .failure(let error): stage = .refused(title: "拒绝签名", detail: error.localizedDescription)
                }
            }
        case URType.deposit:
            guard let chain = wallet.chain else {
                stage = .refused(title: "区块头链不可用", detail: wallet.chainError ?? "")
                return
            }
            stage = .working("正在校验区块头与入金证明…")
            let minConfirmations = ColdSettings.minConfirmations
            session.perform({ try $0.verifyDeposit(chain: chain, message: message, minConfirmations: minConfirmations) }) { result in
                switch result {
                case .success(let deposit):
                    wallet.record(deposit)
                    stage = .deposit(deposit)
                case .failure(let error):
                    // A failed call may have touched the in-memory chain; go back to the saved one.
                    wallet.reloadChain()
                    stage = .refused(title: "入金核验未通过", detail: error.localizedDescription)
                }
            }
        default:
            stage = .refused(title: "不支持的二维码", detail: type)
        }
    }
}

// MARK: - Address check

private struct AddressCheckView: View {
    let result: AddressCheckResult
    let onAgain: () -> Void
    let onDone: () -> Void
    @EnvironmentObject private var wallet: WalletData

    private var tint: Color { result.match ? .green : .red }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                VStack(spacing: 10) {
                    Image(systemName: result.match ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .font(.system(size: 88))
                    Text(result.match ? "一致" : "不一致")
                        .font(.system(size: 48, weight: .heavy))
                    if result.match {
                        Text("这个地址属于本钱包，可以用于收款。")
                    } else {
                        Text("热钱包给出的地址不是本钱包在该路径上的地址。不要向它付款，热钱包可能已被篡改。")
                    }
                }
                .multilineTextAlignment(.center)
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(24)
                .background(tint, in: RoundedRectangle(cornerRadius: 20))

                block("热钱包声称的地址", result.claimed, highlight: !result.match)
                block("本机派生的地址", result.derived, highlight: false)

                VStack(spacing: 8) {
                    FactRow(label: "路径", value: result.path, mono: true)
                    FactRow(label: "账户", value: "\(result.account) · \(wallet.name(of: result.account))")
                    FactRow(label: "类型", value: result.isChange ? String(localized: "找零") : String(localized: "收款"))
                    FactRow(label: "序号", value: String(result.index))
                }
                .padding()
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))

                HStack(spacing: 12) {
                    Button("再扫一个", action: onAgain).buttonStyle(BigButtonStyle(color: .gray))
                    Button("完成", action: onDone).buttonStyle(BigButtonStyle())
                }
            }
            .padding()
        }
        .background(tint.opacity(0.12).ignoresSafeArea())
    }

    private func block(_ title: LocalizedStringKey, _ address: String, highlight: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline).foregroundColor(.secondary)
            ChunkedAddress(address: address, font: .system(.title2, design: .monospaced))
                .foregroundColor(highlight ? .red : .primary)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 14))
    }
}

// MARK: - Refusal

private struct RefusalView: View {
    let title: LocalizedStringKey
    let detail: String
    let onAgain: () -> Void
    let onDone: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                Image(systemName: "hand.raised.fill").font(.system(size: 72)).foregroundColor(.red)
                Text(title).font(.largeTitle.bold()).multilineTextAlignment(.center)
                Text(verbatim: detail)
                    .font(.title3)
                    .multilineTextAlignment(.center)
                    .textSelection(.disabled)
                Text("本机没有签名，也没有保存这条消息。如果你不清楚原因，请不要重试，先检查热钱包。")
                    .font(.footnote).foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                HStack(spacing: 12) {
                    Button("重新扫描", action: onAgain).buttonStyle(BigButtonStyle(color: .gray))
                    Button("返回首页", action: onDone).buttonStyle(BigButtonStyle())
                }
            }
            .padding(24)
        }
        .background(Color.red.opacity(0.08).ignoresSafeArea())
    }
}

// MARK: - Deposit result

private struct DepositResultView: View {
    let result: DepositResult
    let onAgain: () -> Void
    let onDone: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(spacing: 8) {
                    FactRow(label: "新增区块头", value: String(result.headersAdded))
                    HStack(alignment: .firstTextBaseline) {
                        Text("当前高度").foregroundColor(.secondary)
                        Spacer()
                        Text(verbatim: String(result.tipHeight))
                            .font(.system(.title, design: .monospaced).weight(.bold))
                    }
                    Text(verbatim: result.tipHash)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding()
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))

                if result.reorg {
                    notice("发生了链重组：最近 \(result.reorgDepth) 个区块被一条累积工作量更大的链取代。此前核验过的近期入金请重新核验。",
                           icon: "arrow.triangle.branch", color: .orange)
                }
                if result.weakerFork {
                    notice("热钱包提供的区块头属于一条工作量较小的分叉，本机保留了原有的链。请检查热钱包的数据来源。",
                           icon: "exclamationmark.triangle.fill", color: .red)
                }

                if result.coins.isEmpty {
                    Text("这条消息只包含区块头，没有入金证明。")
                        .foregroundColor(.secondary)
                } else {
                    Text("入金（\(result.coins.count)）").font(.headline)
                    ForEach(result.coins) { coin in
                        coinCard(coin)
                    }
                }
                Text("局限：本机只能看到热钱包送来的区块头。每个区块头都校验了工作量证明与难度，伪造 N 个确认需要真实挖出 N 个区块。大额入金请等待更多确认。")
                    .font(.footnote).foregroundColor(.secondary)
                HStack(spacing: 12) {
                    Button("继续扫描", action: onAgain).buttonStyle(BigButtonStyle(color: .gray))
                    Button("完成", action: onDone).buttonStyle(BigButtonStyle())
                }
            }
            .padding()
        }
    }

    private func notice(_ text: LocalizedStringKey, icon: String, color: Color) -> some View {
        Label(text, systemImage: icon)
            .font(.callout.weight(.semibold))
            .foregroundColor(color)
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
    }

    private func coinCard(_ coin: DepositResult.Coin) -> some View {
        let confirmed = coin.status == "confirmed"
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(confirmed ? "已确认" : "待确认", systemImage: confirmed ? "checkmark.seal.fill" : "clock.fill")
                    .font(.headline)
                    .foregroundColor(confirmed ? .green : .orange)
                Spacer()
                Text("\(coin.confirmations) 个确认").font(.subheadline).monospacedDigit()
            }
            AmountText(sats: coin.sats)
            ChunkedAddress(address: coin.address, font: .system(.body, design: .monospaced))
            Text(verbatim: String(localized: "\(coin.path) · 高度 \(String(coin.height))"))
                .font(.system(.footnote, design: .monospaced)).foregroundColor(.secondary)
            Text(verbatim: "\(coin.txid):\(coin.vout)")
                .font(.system(.caption2, design: .monospaced)).foregroundColor(.secondary)
            if !confirmed {
                Text("确认数低于设置的阈值（\(ColdSettings.minConfirmations)），暂不视为到账。稍后导入新的区块头再核验一次。")
                    .font(.footnote).foregroundColor(.orange)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
    }
}
