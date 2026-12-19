import SwiftUI

/// The last line of defence: everything the transaction does, in large type, before a held confirmation.
struct SignReviewView: View {
    let message: Data
    let review: SignReview
    let onSigned: (Data) -> Void
    let onRefused: (String) -> Void
    let onCancel: () -> Void

    @EnvironmentObject private var session: Session
    @EnvironmentObject private var netGuard: NetworkGuard
    @EnvironmentObject private var wallet: WalletData

    @State private var feeConfirmed = false
    @State private var falseChangeAcknowledged = false
    @State private var showInputs = false
    @State private var signing = false
    @State private var notice: String?

    private var external: [SignReview.Output] { review.outputs.filter { !$0.isChange } }
    private var change: [SignReview.Output] { review.outputs.filter(\.isChange) }
    private var hasFalseChange: Bool { review.outputs.contains { $0.falseChange == true } }

    private var canSign: Bool {
        !signing && !netGuard.blocked
            && (!review.needsFeeConfirm || feeConfirmed)
            && (!hasFalseChange || falseChangeAcknowledged)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("从账户 \(review.account) · \(wallet.name(of: review.account)) 支出")
                    .font(.headline)

                ForEach(Array(Set(review.warnings)).sorted(), id: \.self) { warningCard($0) }

                sectionTitle("对外支付（\(external.count)）")
                if external.isEmpty {
                    Text("没有对外支付：除手续费外，全部资金回到本钱包。")
                        .font(.title3)
                }
                ForEach(external) { output in
                    externalCard(output)
                }

                if !change.isEmpty {
                    sectionTitle("找零（\(change.count)）")
                    ForEach(change) { output in
                        changeCard(output)
                    }
                }

                totals

                DisclosureGroup(isExpanded: $showInputs) {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(review.inputs) { input in
                            VStack(alignment: .leading, spacing: 4) {
                                AmountText(sats: input.sats, font: .system(.headline, design: .rounded))
                                ChunkedAddress(address: input.address, font: .system(.footnote, design: .monospaced))
                                Text(verbatim: "\(input.path) · \(input.txid.prefix(12))…:\(input.vout)")
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundColor(.secondary)
                            }
                            Divider()
                        }
                    }
                    .padding(.top, 8)
                } label: {
                    Text("输入（\(review.inputs.count)）").font(.headline)
                }

                Text(verbatim: String(localized: "请求 \(review.reqId) · 哈希 \(String(review.reqHash.prefix(16)))…"))
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundColor(.secondary)

                if review.needsFeeConfirm {
                    Toggle(isOn: $feeConfirmed) {
                        Text("我确认支付这笔偏高的手续费").font(.headline)
                    }
                    .padding()
                    .background(Color.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 14))
                }
                if hasFalseChange {
                    Toggle(isOn: $falseChangeAcknowledged) {
                        Text("我明白标红的输出会把钱付给外部地址").font(.headline)
                    }
                    .padding()
                    .background(Color.red.opacity(0.15), in: RoundedRectangle(cornerRadius: 14))
                }

                if let notice {
                    Label(notice, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout.weight(.semibold))
                        .foregroundColor(.red)
                }
                if netGuard.blocked {
                    Label("设备已联网，无法签名。请开启飞行模式并关闭 Wi-Fi 和蓝牙。", systemImage: "wifi.exclamationmark")
                        .font(.callout.weight(.semibold))
                        .foregroundColor(.red)
                }
                if signing {
                    HStack { ProgressView(); Text("正在签名…") }
                }
                Text("逐项核对上面的地址和金额后，按住下面的按钮完成签名。")
                    .font(.footnote).foregroundColor(.secondary)
                HoldToConfirmButton(title: "按住签名", enabled: canSign, action: authorize)
                Button("不签名，返回", action: onCancel)
                    .buttonStyle(BigButtonStyle(color: .gray))
                    .disabled(signing)
            }
            .padding()
        }
        .navigationBarBackButtonHidden(signing)
    }

    // MARK: - Pieces

    private func sectionTitle(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.title2.bold()).padding(.top, 4)
    }

    private func externalCard(_ output: SignReview.Output) -> some View {
        let isFalse = output.falseChange == true
        return VStack(alignment: .leading, spacing: 10) {
            if isFalse {
                Label("声称是找零但不属于本钱包", systemImage: "exclamationmark.octagon.fill")
                    .font(.headline)
                    .foregroundColor(.red)
            }
            AmountText(sats: output.sats, font: .system(size: 32, weight: .bold, design: .rounded))
            ChunkedAddress(address: output.address, font: .system(.title2, design: .monospaced))
            Text("输出 #\(output.index)").font(.caption).foregroundColor(.secondary)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background((isFalse ? Color.red.opacity(0.15) : Color(.secondarySystemBackground)),
                    in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(isFalse ? Color.red : Color.clear, lineWidth: 3))
    }

    private func changeCard(_ output: SignReview.Output) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("已验证属于本钱包", systemImage: "checkmark.shield.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.green)
            AmountText(sats: output.sats)
            ChunkedAddress(address: output.address, font: .system(.callout, design: .monospaced))
            Text(verbatim: output.path ?? "")
                .font(.system(.footnote, design: .monospaced))
                .foregroundColor(.secondary)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.green.opacity(0.1), in: RoundedRectangle(cornerRadius: 16))
    }

    private var totals: some View {
        VStack(spacing: 12) {
            totalRow("输入总额", review.inputTotal)
            totalRow("对外支付", review.externalTotal, emphasized: true)
            totalRow("找零", review.changeTotal)
            Divider()
            totalRow("手续费", review.fee, warn: review.needsFeeConfirm)
            HStack {
                Text("费率").foregroundColor(.secondary)
                Spacer()
                Text("\(String(review.feeRate)) sat/kB · 约 \(review.signedSize) 字节")
                    .monospacedDigit()
                    .foregroundColor(review.needsFeeConfirm ? .orange : .primary)
            }
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private func totalRow(_ label: LocalizedStringKey, _ sats: UInt64, emphasized: Bool = false, warn: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).font(emphasized ? .headline : .body).foregroundColor(emphasized ? .primary : .secondary)
            Spacer()
            AmountText(sats: sats, font: .system(emphasized ? .title2 : .title3, design: .rounded))
                .foregroundColor(warn ? .orange : .primary)
        }
    }

    private func warningCard(_ code: String) -> some View {
        let text: Text
        var color = Color.orange
        switch code {
        case "high_fee":
            text = Text("手续费偏高：\(Amount.bsv(review.fee)) BSV（\(String(review.feeRate)) sat/kB），超过了本机设置的提醒阈值。多付的手续费无法追回。")
        case "locktime":
            text = Text("这笔交易设置了锁定时间（nLockTime = \(String(review.lockTime))），可能要到指定的区块高度或时间之后才能上链。普通转账不需要它。")
        case "false_change":
            color = .red
            text = Text("有输出声称是找零，但本机按给出的路径派生后发现它不属于本钱包。它已被当作对外支付并标红，热钱包可能已被篡改。")
        case "tx_version":
            text = Text("交易版本号不常见。普通转账使用版本 1 或 2。")
        default:
            text = Text(verbatim: code)
        }
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
            text
        }
        .font(.callout.weight(.semibold))
        .foregroundColor(color)
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
    }

    // MARK: - Signing

    private func authorize() {
        guard canSign else { return }
        notice = nil
        guard ColdSettings.biometricEnabled else {
            sign()
            return
        }
        // Fails closed: if biometrics are enabled but unusable, nothing is signed.
        guard Biometrics.available else {
            notice = String(localized: "已启用生物识别验证，但它现在不可用。请在系统设置中恢复，或解锁后在本 App 设置里关闭。")
            return
        }
        Biometrics.verify(reason: String(localized: "确认签名这笔交易")) { ok in
            if ok { sign() } else { notice = String(localized: "生物识别未通过，没有签名。") }
        }
    }

    private func sign() {
        guard canSign else { return }
        signing = true
        let policy = ColdSettings.feePolicy
        let confirmed = feeConfirmed
        let request = message
        session.perform({ try $0.sign(request, policy: policy, feeConfirmed: confirmed) }) { result in
            signing = false
            switch result {
            case .success(let signature):
                wallet.log(review)
                onSigned(signature)
            case .failure(let error):
                onRefused(error.localizedDescription)
            }
        }
    }
}

struct SignedView: View {
    let signature: Data
    let review: SignReview
    let onDone: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Label("已签名", systemImage: "checkmark.seal.fill")
                    .font(.title.bold())
                    .foregroundColor(.green)
                URDisplayView(type: URType.signature, message: signature)
                Text("用热钱包扫描这个二维码。热钱包会校验签名并广播交易。")
                    .multilineTextAlignment(.center)
                VStack(spacing: 8) {
                    HStack {
                        Text("对外支付").foregroundColor(.secondary)
                        Spacer()
                        AmountText(sats: review.externalTotal, font: .system(.headline, design: .rounded))
                    }
                    HStack {
                        Text("手续费").foregroundColor(.secondary)
                        Spacer()
                        AmountText(sats: review.fee, font: .system(.headline, design: .rounded))
                    }
                }
                .padding()
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
                Button("完成", action: onDone).buttonStyle(BigButtonStyle())
            }
            .padding()
        }
        .navigationBarBackButtonHidden(true)
    }
}
