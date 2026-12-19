import SwiftUI

/// Shown on a fresh installation that finds a mode left behind by an earlier one. The user
/// either carries on in that mode or starts over; a cold device that still holds its seed
/// can only start over by erasing it.
struct EarlierSetupView: View {
    @EnvironmentObject private var modes: ModeStore
    @State private var confirming = false

    private var seed: SecureStore.Meta? { SecureStore.meta() }
    private var isCold: Bool { modes.mode == .cold }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Image(systemName: "clock.arrow.circlepath").font(.system(size: 52)).foregroundColor(.accentColor)
                    .padding(.top, 32)
                Text("这台设备以前设置过").font(.title.bold())
                Text(summary).foregroundColor(.secondary)

                VStack(alignment: .leading, spacing: 12) {
                    LabeledContent("之前的模式", value: ModeNotice.name(modes.mode))
                    if let when = modes.chosenAt {
                        Divider()
                        LabeledContent("设定时间", value: when.formatted(date: .abbreviated, time: .shortened))
                    }
                    if let seed {
                        Divider()
                        LabeledContent("本机钱包指纹", value: seed.fingerprint)
                    }
                }
                .padding()
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))

                if seed != nil {
                    Label("这台设备上仍保存着加密的钱包种子。继续使用需要原来的 PIN；重新设置会先把它永久擦除，之后只能用助记词恢复。", systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote).foregroundColor(.orange)
                } else if isCold {
                    Label("这台设备上已经没有钱包。继续作为冷钱包需要新建或恢复钱包。", systemImage: "info.circle")
                        .font(.footnote).foregroundColor(.secondary)
                } else {
                    Label("删除 App 时，之前导入的账户和同步数据已经一并清除。继续作为热钱包需要重新从冷钱包导入账户。", systemImage: "info.circle")
                        .font(.footnote).foregroundColor(.secondary)
                }
                if isCold {
                    Label("曾经保管过种子的设备，不建议改作联网的热钱包。", systemImage: "hand.raised")
                        .font(.footnote).foregroundColor(.secondary)
                } else {
                    Label("联网使用过的设备不适合改作冷钱包。冷钱包建议使用恢复出厂设置后的专用设备。", systemImage: "hand.raised")
                        .font(.footnote).foregroundColor(.secondary)
                }
            }
            .padding(24)
        }
        .safeAreaInset(edge: .bottom) {
            WizardFooter {
                Button(keepTitle) { modes.keepEarlierSetup() }.buttonStyle(WizardPrimaryButtonStyle())
                Button(seed != nil ? String(localized: "擦除钱包并重新设置") : String(localized: "重新选择模式"),
                       role: seed != nil ? .destructive : nil) {
                    if seed != nil { confirming = true } else { modes.discardEarlierSetup() }
                }
                .padding(.vertical, 6)
            }
        }
        .confirmationDialog(String(localized: "永久擦除这台设备上的钱包？"), isPresented: $confirming, titleVisibility: .visible) {
            Button("擦除（只能用助记词恢复）", role: .destructive) { modes.discardEarlierSetup() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("种子会从本机永久删除。没有助记词备份，就再也无法动用这个钱包里的资金。")
        }
    }

    private var summary: String {
        String(localized: "App 被删除后重新安装了。之前选定的模式保存在设备的钥匙串里，没有随 App 一起删除。你可以沿用它，也可以重新选择。")
    }

    private var keepTitle: String {
        if seed != nil { return String(localized: "继续使用这个钱包") }
        return isCold ? String(localized: "继续作为冷钱包") : String(localized: "继续作为热钱包")
    }
}
