import SwiftUI
import UIKit

@main
struct VaultApp: App {
    @StateObject private var modes = ModeStore.shared

    var body: some Scene {
        WindowGroup {
            Group {
                if modes.earlierSetupFound {
                    EarlierSetupView()
                } else {
                switch modes.active {
                case .none: SetupIntroFlow()
                // Each mode builds its own state only when it is the chosen one, so a cold
                // device never creates the hot wallet's networking objects.
                case .cold: ColdApp()
                case .hot: HotApp()
                }
                }
            }
            .environmentObject(modes)
            .task(id: modes.mode) { AppIcon.apply(for: modes.mode) }
        }
    }
}

enum ModeNotice {
    static func name(_ mode: AppMode?) -> String {
        switch mode {
        case .cold: return String(localized: "冷钱包（离线签名）")
        case .hot: return String(localized: "热钱包（联网观察）")
        case .none: return ""
        }
    }

    static func settingsText(_ store: ModeStore) -> String {
        switch store.mode {
        case .cold: return String(localized: "模式在钱包设置完成时锁定，App 内没有切换入口。要重新选择，需要先擦除本机钱包；删除并重新安装 App 时也会询问是否保留。")
        case .hot: return String(localized: "模式在导入第一个账户时锁定，App 内没有切换入口。删除并重新安装 App 时可以重新选择。要使用冷钱包，建议在另一台专用的离线设备上安装本 App。")
        case .none: return ""
        }
    }
}

/// The home-screen icon follows the mode, so the two roles are easy to tell apart.
enum AppIcon {
    static func apply(for mode: AppMode?) {
        let wanted: String? = mode == .hot ? "AppIconHot" : nil
        guard UIApplication.shared.supportsAlternateIcons, UIApplication.shared.alternateIconName != wanted else { return }
        UIApplication.shared.setAlternateIconName(wanted) { _ in }
    }
}

private struct ColdApp: View {
    @StateObject private var session = Session()
    @StateObject private var netGuard = NetworkGuard()
    @StateObject private var wallet = WalletData()

    var body: some View {
        ColdRootView()
            .environmentObject(session)
            .environmentObject(netGuard)
            .environmentObject(wallet)
    }
}

private struct HotApp: View {
    var body: some View {
        // A seed on a device that goes online is exactly what the two modes exist to prevent.
        if SecureStore.meta() != nil {
            VStack(spacing: 16) {
                Image(systemName: "exclamationmark.octagon.fill").font(.system(size: 56)).foregroundColor(.red)
                Text("这台设备上保存着冷钱包种子").font(.title2.bold())
                Text("热钱包模式不会在保存着种子的设备上运行。").multilineTextAlignment(.center).foregroundColor(.secondary)
            }
            .padding(32)
        } else {
            HotStarted()
        }
    }
}

private struct HotStarted: View {
    @StateObject private var app = AppModel()
    /// Nil until the first look at the store; then whether the wizard is still needed.
    @State private var needsSetup: Bool?

    var body: some View {
        Group {
            // Without an account there is nothing to show, so the wizard runs: on first
            // launch, and again after a reinstall wiped the app's data but not its mode.
            if needsSetup ?? app.store.accounts.isEmpty {
                HotSetupView { needsSetup = false }
            } else {
                HotRootView()
            }
        }
        .environmentObject(app)
        .environmentObject(app.store)
        .onAppear { if needsSetup == nil { needsSetup = app.store.accounts.isEmpty } }
    }
}
