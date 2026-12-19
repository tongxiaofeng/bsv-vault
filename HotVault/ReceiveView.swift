import SwiftUI

struct ReceiveView: View {
    @EnvironmentObject private var store: WalletStore
    @State private var accountID = ""
    @State private var current: AddressRecord?
    @State private var failure: String?
    @State private var checking = false
    @State private var confirmSkip = false

    var body: some View {
        NavigationStack {
            Group {
                if store.accounts.isEmpty {
                    NoAccountView()
                } else {
                    content
                }
            }
            .navigationTitle("收款")
        }
        .keepingAccountSelection($accountID, in: store)
        .onChangeCompat(of: accountID) { _ in refresh() }
        // A sync may find the shown address funded; move on to a fresh one (PRD P4).
        .onChangeCompat(of: store.addresses) { _ in refresh() }
        .onAppear(perform: refresh)
    }

    private var content: some View {
        List {
            Section { AccountPicker(selection: $accountID) }
            if let shown = current, let record = store.addresses[shown.id] {
                Section {
                    VStack(spacing: 14) {
                        QRCodeView(text: record.address).frame(maxWidth: 240)
                        ChunkedAddress(address: record.address)
                        HStack {
                            Text("收款地址 #\(record.index)").font(.footnote).foregroundStyle(.secondary)
                            VerifiedBadge(verified: record.coldVerified)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    if record.coldVerified {
                        Label("已在冷钱包屏幕上核对过", systemImage: "checkmark.shield.fill").foregroundStyle(.green)
                    } else {
                        Button { checking = true } label: { Label("送冷钱包核对", systemImage: "qrcode.viewfinder") }
                    }
                    Button { confirmSkip = true } label: { Label("换一个新地址", systemImage: "arrow.triangle.2.circlepath") }
                } footer: {
                    Text(record.coldVerified
                         ? "每个地址只用来收一次款；收到后这里会自动换成新地址。"
                         : "未验证：热钱包可能被篡改。入金前请用冷钱包扫描核对二维码，确认两边地址一致。")
                }
            }
            if let failure { Section { ErrorText(text: failure) } }
            Section {
                NavigationLink {
                    DepositPlansView(accountID: accountID)
                } label: {
                    Label("分散入金计划", systemImage: "square.grid.3x3")
                }
            } footer: {
                Text("把一笔大额入金按单地址上限分到多个新地址，分多次提币。")
            }
        }
        .sheet(isPresented: $checking) {
            if let current { ColdCheckView(addressID: current.id) }
        }
        .confirmationDialog("换一个新地址？", isPresented: $confirmSkip, titleVisibility: .visible) {
            Button("换新地址") {
                store.skipReceiveAddress(accountID: accountID)
                refresh()
            }
        } message: {
            Text("当前地址仍然有效并会继续被同步，但不再展示。跳过太多未使用的地址会让恢复时更难找回，请勿超过地址缺口上限。")
        }
    }

    private func refresh() {
        guard store.account(accountID) != nil else {
            current = nil
            return
        }
        do {
            let next = try store.currentReceiveAddress(accountID: accountID)
            if next.id != current?.id { current = next }
            failure = nil
        } catch {
            failure = describe(error)
        }
    }
}

// MARK: - Split deposit plans (PRD P2, H11)

struct DepositPlansView: View {
    @EnvironmentObject private var store: WalletStore
    let accountID: String
    @AppStorage(Prefs.capSatsKey) private var capSats = Prefs.defaultCapSats
    @State private var totalText = ""
    @State private var failure: String?

    private var total: UInt64? { Amount.sats(fromBSV: totalText).flatMap { $0 > 0 ? $0 : nil } }
    private var cap: UInt64 { UInt64(max(capSats, 1)) }

    var body: some View {
        List {
            Section {
                TextField("计划入金总额（BSV）", text: $totalText).keyboardType(.decimalPad)
                LabeledContent("单地址上限", value: "\(Amount.bsv(cap)) BSV")
                if let total, let count = try? DepositPlanner.addressCount(total: total, cap: cap) {
                    LabeledContent("需要新地址", value: String(localized: "\(String(count)) 个"))
                }
                Button("生成计划") { create() }.disabled(total == nil)
                ErrorText(text: failure)
            } header: {
                Text("新计划")
            } footer: {
                Text("单地址上限在“设置”里修改。每个地址请单独提币一次，尽量来自不同时间；不要用一笔交易同时打给多个地址，否则链上一眼就能看出它们属于同一人。")
            }
            let plans = store.plans.filter { $0.accountID == accountID }
            if !plans.isEmpty {
                Section("已有计划") {
                    ForEach(plans) { plan in
                        NavigationLink {
                            DepositPlanView(planID: plan.id)
                        } label: {
                            PlanRow(plan: plan)
                        }
                    }
                    .onDelete { offsets in
                        for id in offsets.map({ plans[$0].id }) { store.removePlan(id) }
                    }
                }
            }
        }
        .navigationTitle("分散入金计划")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func create() {
        guard let total else { return }
        do {
            _ = try store.createPlan(accountID: accountID, totalSats: total, capSats: cap)
            totalText = ""
            failure = nil
        } catch {
            failure = describe(error)
        }
    }
}

/// How far a plan has come, from the coins currently seen on its addresses.
struct PlanProgress {
    var funded = 0
    var received: UInt64 = 0
    var perAddress: [String: UInt64] = [:]

    @MainActor
    init(_ plan: DepositPlan, store: WalletStore) {
        let ids = Set(plan.addressIDs)
        for coin in store.utxos.values where ids.contains(coin.addressID) && !coin.frozen && coin.proof != .mismatch {
            perAddress[coin.addressID, default: 0] += coin.sats
            received += coin.sats
        }
        funded = plan.addressIDs.filter { store.addresses[$0]?.used == true }.count
    }
}

private struct PlanRow: View {
    @EnvironmentObject private var store: WalletStore
    let plan: DepositPlan

    var body: some View {
        let progress = PlanProgress(plan, store: store)
        VStack(alignment: .leading, spacing: 4) {
            Text("\(Amount.bsv(plan.totalSats)) BSV · \(plan.addressIDs.count) 个地址").font(.subheadline)
            ProgressView(value: Double(progress.funded), total: Double(max(plan.addressIDs.count, 1)))
            Text("已入金 \(progress.funded) / \(plan.addressIDs.count) 个地址 · \(plan.createdAt.formatted(date: .abbreviated, time: .omitted))")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct DepositPlanView: View {
    @EnvironmentObject private var store: WalletStore
    let planID: String

    var body: some View {
        List {
            if let plan = store.plans.first(where: { $0.id == planID }) {
                let progress = PlanProgress(plan, store: store)
                let range = DepositPlanner.suggestedRange(total: plan.totalSats, cap: plan.capSats, count: plan.addressIDs.count)
                Section {
                    LabeledContent("计划总额", value: "\(Amount.bsv(plan.totalSats)) BSV")
                    LabeledContent("单地址上限", value: "\(Amount.bsv(plan.capSats)) BSV")
                    LabeledContent("完成度", value: String(localized: "\(String(progress.funded)) / \(String(plan.addressIDs.count)) 个地址"))
                    LabeledContent("当前在这些地址上", value: "\(Amount.bsv(progress.received)) BSV")
                } footer: {
                    Text("每个地址建议入金 \(Amount.bsv(range.lowerBound)) ~ \(Amount.bsv(range.upperBound)) BSV，金额不必相同，也尽量不要是整数。入金前逐个送冷钱包核对。")
                }
                Section("地址") {
                    ForEach(plan.addressIDs, id: \.self) { id in
                        if let record = store.addresses[id] {
                            NavigationLink {
                                PlanAddressView(addressID: id, range: range)
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack {
                                        Text("#\(record.index)").font(.caption).foregroundStyle(.secondary)
                                        VerifiedBadge(verified: record.coldVerified)
                                        Spacer()
                                        if record.used {
                                            Text(progress.perAddress[id].map { "已入金 \(Amount.bsv($0))" } ?? "已入金")
                                                .font(.caption).foregroundStyle(.green)
                                        } else {
                                            Text("未入金").font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                    Text(record.address).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("入金计划")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// One plan address: QR, cold check, and copy/share for pasting into an exchange.
private struct PlanAddressView: View {
    @EnvironmentObject private var store: WalletStore
    let addressID: String
    let range: ClosedRange<UInt64>
    @State private var checking = false
    @State private var copied = false

    var body: some View {
        List {
            if let record = store.addresses[addressID] {
                Section {
                    VStack(spacing: 14) {
                        QRCodeView(text: record.address).frame(maxWidth: 220)
                        ChunkedAddress(address: record.address)
                        VerifiedBadge(verified: record.coldVerified)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                } footer: {
                    Text("建议入金 \(Amount.bsv(range.lowerBound)) ~ \(Amount.bsv(range.upperBound)) BSV")
                }
                Section {
                    if record.used {
                        Label("这个地址已经收过款，不要再向它入金。", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        if !record.coldVerified {
                            Button { checking = true } label: { Label("送冷钱包核对", systemImage: "qrcode.viewfinder") }
                        }
                        Button {
                            UIPasteboard.general.string = record.address
                            copied = true
                        } label: {
                            Label(copied ? "已复制" : "复制地址", systemImage: "doc.on.doc")
                        }
                        ShareLink(item: record.address) { Label("分享地址", systemImage: "square.and.arrow.up") }
                    }
                } footer: {
                    if !record.coldVerified, !record.used {
                        Text("未验证：复制或分享前，建议先送冷钱包核对。粘贴后再比对一次首尾各几位。")
                    }
                }
            }
        }
        .navigationTitle("计划地址")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $checking) { ColdCheckView(addressID: addressID) }
    }
}
