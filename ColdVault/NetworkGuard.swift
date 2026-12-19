import Network
import SwiftUI

/// Watches for any usable network path. This is the app's only use of Network.framework.
final class NetworkGuard: ObservableObject {
    /// Assumed online until the first path report, so nothing sensitive opens early.
    @Published private(set) var online = true

    #if DEBUG
    /// Lets the always-online simulator exercise the guarded flows.
    @Published var bypass: Bool {
        didSet { UserDefaults.standard.set(bypass, forKey: SettingsKey.guardBypass) }
    }
    #else
    let bypass = false
    #endif

    private let monitor = NWPathMonitor()

    init() {
        #if DEBUG
        let stored = UserDefaults.standard.object(forKey: SettingsKey.guardBypass) as? Bool
        #if targetEnvironment(simulator)
        bypass = stored ?? true
        #else
        bypass = stored ?? false
        #endif
        #endif
        monitor.pathUpdateHandler = { [weak self] path in
            let up = path.status != .unsatisfied
            DispatchQueue.main.async { self?.online = up }
        }
        monitor.start(queue: DispatchQueue(label: "network.guard"))
    }

    /// True when sensitive operations must be refused.
    var blocked: Bool { online && !bypass }
}

/// Persistent strip shown at the top of every screen while a network is reachable.
struct NetworkBanner: View {
    @EnvironmentObject private var netGuard: NetworkGuard

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "wifi.exclamationmark")
            if netGuard.bypass {
                Text("检测到网络连接（调试模式已放行）")
            } else {
                Text("检测到网络连接：签名、助记词与导出已停用")
            }
            Spacer(minLength: 0)
        }
        .font(.footnote.weight(.semibold))
        .foregroundColor(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(Color.red)
        // The banner is on every screen and does not scroll; keep it to a few lines.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
}

/// Replaces a sensitive screen while the device is online.
struct BlockedNotice: View {
    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Image(systemName: "airplane.circle.fill")
                    .font(.system(size: 64))
                    .foregroundColor(.red)
                Text("设备已联网，此操作已停用")
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                Text("冷钱包只在完全离线时才显示助记词、创建或恢复种子、导出账户和签名。")
                    .multilineTextAlignment(.center)
                VStack(alignment: .leading, spacing: 10) {
                    Label("打开飞行模式", systemImage: "airplane")
                    Label("在“设置”中关闭 Wi-Fi", systemImage: "wifi.slash")
                    Label("在“设置”中关闭蓝牙", systemImage: "antenna.radiowaves.left.and.right.slash")
                    Label("拔掉任何网络转接器", systemImage: "cable.connector")
                }
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
                Text("iOS 不允许 App 替你关闭无线电，请手动操作。断网后此页面会自动恢复。")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(24)
        }
    }
}

/// Shows `content` only while the network guard allows sensitive work.
struct OfflineOnly<Content: View>: View {
    @EnvironmentObject private var netGuard: NetworkGuard
    @ViewBuilder var content: () -> Content

    var body: some View {
        if netGuard.blocked { BlockedNotice() } else { content() }
    }
}
