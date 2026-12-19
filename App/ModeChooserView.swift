import SwiftUI

/// The first two screens of setup, before a mode is picked: what the product is, then
/// which of its two roles this device takes.
struct SetupIntroFlow: View {
    @State private var showingChooser = false

    var body: some View {
        if showingChooser {
            ModeChooserView { showingChooser = false }
        } else {
            WelcomeView { showingChooser = true }
        }
    }
}

private struct WelcomeView: View {
    let onStart: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                Image("Logo")
                    .resizable().scaledToFit()
                    .frame(width: 120, height: 120)
                    .clipShape(RoundedRectangle(cornerRadius: 27, style: .continuous))
                    .shadow(color: .black.opacity(0.2), radius: 12, y: 6)
                    .padding(.top, 40)
                    .accessibilityHidden(true)
                VStack(spacing: 8) {
                    Text("BSV 金库").font(.largeTitle.bold())
                    Text("把私钥留在一台永不联网的设备上").font(.title3).foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
                VStack(alignment: .leading, spacing: 18) {
                    point("iphone.slash", String(localized: "两台设备，各司其职"),
                          String(localized: "冷钱包离线保管种子并签名，热钱包联网查看余额、构造和广播交易。"))
                    point("qrcode.viewfinder", String(localized: "只用二维码交换数据"),
                          String(localized: "两台设备之间没有网络、蓝牙或数据线，传递的内容你都能在屏幕上逐项核对。"))
                    point("checkmark.shield", String(localized: "不托管，不收集"),
                          String(localized: "没有账号，没有服务器，没有统计和广告。资金只由你的助记词控制。"))
                }
                .padding(.horizontal, 8)
            }
            .padding(24)
        }
        .safeAreaInset(edge: .bottom) {
            WizardFooter {
                Button("开始设置", action: onStart).buttonStyle(WizardPrimaryButtonStyle())
                Text("设置大约需要 10 分钟。冷钱包需要纸和笔。").font(.footnote).foregroundColor(.secondary)
            }
        }
    }

    private func point(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.title2).foregroundColor(.accentColor).frame(width: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundColor(.secondary)
            }
        }
    }
}

/// Step 1: pick what this device is. Nothing is stored yet; the mode locks when the wallet is set up.
struct ModeChooserView: View {
    @EnvironmentObject private var modes: ModeStore
    let onBack: () -> Void
    @State private var picked: AppMode?

    var body: some View {
        VStack(spacing: 0) {
            WizardHeader(title: String(localized: "选择模式"), step: 1,
                         total: picked == .hot ? WizardSteps.hotTotal : WizardSteps.coldTotal, onBack: onBack)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("这台设备用作什么？").font(.title.bold())
                    Text("你需要两台设备，各装一份本 App。先设置冷钱包，再设置热钱包。")
                        .foregroundColor(.secondary)
                    card(.cold, icon: "snowflake", tint: .blue,
                         title: String(localized: "冷钱包 · 离线签名"),
                         subtitle: String(localized: "新建或恢复钱包"),
                         points: [String(localized: "生成并保管 24 个助记词"),
                                  String(localized: "审核并签名交易"),
                                  String(localized: "必须始终保持离线：飞行模式，关闭 Wi-Fi 和蓝牙"),
                                  String(localized: "建议使用恢复出厂设置后的专用旧 iPhone")])
                    card(.hot, icon: "flame.fill", tint: .orange,
                         title: String(localized: "热钱包 · 联网观察"),
                         subtitle: String(localized: "导入冷钱包的账户"),
                         points: [String(localized: "查看余额和收款地址"),
                                  String(localized: "构造交易，交给冷钱包签名后广播"),
                                  String(localized: "永远接触不到私钥和种子"),
                                  String(localized: "用你日常联网的手机即可")])
                    Label("钱包设置完成后模式即锁定，App 内没有切换入口。在那之前可以随时返回重选。", systemImage: "lock.fill")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
                .padding(24)
            }
        }
        .safeAreaInset(edge: .bottom) {
            WizardFooter {
                Button(buttonTitle) { if let picked { modes.pick(picked) } }
                    .buttonStyle(WizardPrimaryButtonStyle())
                    .disabled(picked == nil)
            }
        }
    }

    private var buttonTitle: String {
        switch picked {
        case .cold: return String(localized: "设置为冷钱包")
        case .hot: return String(localized: "设置为热钱包")
        case .none: return String(localized: "请先选择一种模式")
        }
    }

    private func card(_ mode: AppMode, icon: String, tint: Color, title: String, subtitle: String, points: [String]) -> some View {
        Button { picked = mode } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top) {
                    Image(systemName: icon).font(.title2).foregroundColor(tint).frame(width: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.title3.bold())
                        Text(subtitle).font(.subheadline).foregroundColor(tint)
                    }
                    Spacer()
                    Image(systemName: picked == mode ? "checkmark.circle.fill" : "circle")
                        .font(.title2).foregroundColor(picked == mode ? tint : .secondary)
                }
                ForEach(points, id: \.self) { point in
                    Label(point, systemImage: "checkmark").font(.subheadline).foregroundColor(.primary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(picked == mode ? tint : .clear, lineWidth: 2))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(title), \(subtitle)"))
        .accessibilityHint(Text(verbatim: points.joined(separator: "; ")))
        .accessibilityAddTraits(picked == mode ? [.isButton, .isSelected] : .isButton)
    }
}
