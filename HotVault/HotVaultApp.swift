import SwiftUI

struct HotRootView: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var store: WalletStore

    var body: some View {
        TabView {
            AssetsView().tabItem { Label("资产", systemImage: "bitcoinsign.circle") }
            ReceiveView().tabItem { Label("收款", systemImage: "qrcode") }
            SendView().tabItem { Label("发送", systemImage: "arrow.up.right.circle") }
            ColdSyncView().tabItem { Label("冷钱包同步", systemImage: "snowflake") }
            HotSettingsView().tabItem { Label("设置", systemImage: "gearshape") }
        }
        // Switching network replaces the store; rebuild every screen so no state crosses over (PRD H13).
        .id(app.network)
        .task(id: app.network) { if !store.accounts.isEmpty { app.startSync() } }
        .alert("存储错误", isPresented: Binding(get: { store.storageError != nil }, set: { if !$0 { store.storageError = nil } })) {
            Button("好") {}
        } message: {
            Text(store.storageError ?? "")
        }
    }
}
