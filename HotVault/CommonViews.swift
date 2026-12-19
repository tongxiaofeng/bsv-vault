import SwiftUI

/// Account chooser shared by the tabs; hidden when there is nothing to choose.
struct AccountPicker: View {
    @EnvironmentObject private var store: WalletStore
    @Binding var selection: String

    var body: some View {
        if store.accounts.count > 1 {
            Picker("账户", selection: $selection) {
                ForEach(store.accounts) { Text($0.name).tag($0.id) }
            }
        } else if let only = store.accounts.first {
            LabeledContent("账户", value: only.name)
        }
    }
}

extension View {
    /// Keeps a selected account id valid as accounts come and go.
    func keepingAccountSelection(_ selection: Binding<String>, in store: WalletStore) -> some View {
        let fix = {
            if store.account(selection.wrappedValue) == nil { selection.wrappedValue = store.accounts.first?.id ?? "" }
        }
        return onAppear(perform: fix).onChangeCompat(of: store.accounts) { _ in fix() }
    }
}

struct NoAccountView: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "tray").font(.largeTitle).foregroundStyle(.secondary)
            Text("还没有账户").font(.headline)
            Text("在“设置”里扫描冷钱包的账户导出二维码。").font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }
}

struct ProofBadge: View {
    let state: ProofState
    var body: some View {
        Text(state.title)
            .font(.caption2).fontWeight(.medium)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .foregroundStyle(state.color)
            .background(state.color.opacity(0.15), in: Capsule())
    }
}

struct VerifiedBadge: View {
    let verified: Bool
    var body: some View {
        Label(verified ? "冷钱包已核对" : "未验证", systemImage: verified ? "checkmark.shield.fill" : "exclamationmark.shield")
            .font(.caption).foregroundStyle(verified ? .green : .orange)
    }
}

struct SatsText: View {
    let sats: UInt64
    var body: some View {
        Text("\(Amount.bsv(sats)) BSV").monospacedDigit()
    }
}

struct ErrorText: View {
    let text: String?
    var body: some View {
        if let text, !text.isEmpty {
            Label(text, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.red)
        }
    }
}

/// Shows the address-check QR for the cold device and records the user's verdict (PRD H3).
struct ColdCheckView: View {
    @EnvironmentObject private var store: WalletStore
    @Environment(\.dismiss) private var dismiss
    let addressID: String
    @State private var mismatch = false

    var body: some View {
        NavigationStack {
            ScrollView {
                if let record = store.addresses[addressID], let account = store.account(record.accountID) {
                    VStack(spacing: 16) {
                        Text("用冷钱包的“核对地址”扫描下面的二维码。冷钱包会自己派生这个地址并显示是否一致。")
                            .font(.subheadline).foregroundStyle(.secondary)
                        if let message = try? WatchKernel.addressCheck(account.info, chain: record.chain, index: record.index) {
                            URDisplayView(type: URType.address, message: message)
                        } else {
                            ErrorText(text: String(localized: "无法生成核对消息。"))
                        }
                        ChunkedAddress(address: record.address)
                        Text("路径 \(account.info.path)/\(record.chain)/\(record.index)")
                            .font(.footnote).foregroundStyle(.secondary)
                        Button {
                            var updated = record
                            updated.coldVerified = true
                            store.updateAddress(updated)
                            dismiss()
                        } label: {
                            Label("冷钱包显示一致", systemImage: "checkmark.shield").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        Button("冷钱包显示不一致", role: .destructive) { mismatch = true }
                    }
                    .padding()
                } else {
                    Text("地址不存在").padding()
                }
            }
            .navigationTitle("送冷钱包核对")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .alert("不要使用这个地址", isPresented: $mismatch) {
                Button("知道了") { dismiss() }
            } message: {
                Text("冷钱包派生的地址与本机不同，说明这台热钱包设备或导入的账户可能被篡改。请停止入金，删除账户后从冷钱包重新导入并排查。")
            }
        }
    }
}
