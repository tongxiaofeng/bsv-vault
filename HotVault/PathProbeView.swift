import SwiftUI

/// Finds which derivation path an imported recovery phrase keeps its funds on (PRD C4).
/// The cold wallet shows the first account under each candidate path; this looks up the
/// first addresses of each and reports what it finds. The choice is then made on the cold wallet.
struct PathProbeView: View {
    @EnvironmentObject private var app: AppModel
    @Environment(\.dismiss) private var dismiss

    /// Addresses checked per chain (receive and change) on every path.
    static let addressesPerChain = 20

    struct Finding: Identifiable {
        let account: ImportedAccount
        var used = 0
        var sats: UInt64 = 0
        var checked = 0
        var id: String { account.path }
    }

    @State private var findings: [Finding] = []
    @State private var failure: String?
    @State private var running = false
    @State private var finished = false
    @State private var scannerRound = 0
    @State private var task: Task<Void, Never>?

    private var total: Int { Self.addressesPerChain * 2 }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if findings.isEmpty {
                        Text("在冷钱包恢复助记词时，到“选择派生路径”一步点“不确定？让热钱包查余额”，然后用这里扫描它显示的二维码。")
                            .font(.subheadline).foregroundStyle(.secondary)
                        URScannerView(accept: [URType.paths]) { _, message in handle(message) }
                            .id(scannerRound)
                    } else {
                        Text(failure != nil ? "查询没有完成，下面的结果不完整。" : finished ? "查询完成。请在冷钱包上选择有资金的那条路径。" : "正在查询每条路径的前 \(Self.addressesPerChain) 个收款地址和找零地址…")
                            .font(.subheadline).foregroundStyle(.secondary)
                        ForEach(findings) { finding in row(finding) }
                        if finished && failure != nil {
                            Button("重新查询") { retry() }.buttonStyle(.borderedProminent)
                        } else if finished {
                            if findings.allSatisfy({ $0.used == 0 }) {
                                Label("三条路径的前 \(Self.addressesPerChain) 个地址都没有使用记录。请核对助记词和口令；如果原钱包用的是其他路径或非 BIP39 种子，当前版本无法导入。", systemImage: "questionmark.circle")
                                    .font(.footnote).foregroundStyle(.orange)
                            }
                            Text("这里的结果来自公共数据源，只用于帮你找到路径。导入账户并同步后，余额会用区块头重新核验。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    ErrorText(text: failure)
                }
                .padding()
            }
            .navigationTitle("查找资金所在路径")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(finished ? "完成" : "取消") { dismiss() } } }
            .onDisappear { task?.cancel() }
        }
    }

    private func row(_ finding: Finding) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(verbatim: finding.account.path).font(.system(.headline, design: .monospaced))
                Spacer()
                if finding.checked < total && !finished {
                    ProgressView()
                } else if finding.used > 0 {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
            }
            if finding.used > 0 {
                Text("有使用记录的地址：\(finding.used) 个").font(.subheadline)
                HStack(spacing: 4) {
                    Text("当前余额").font(.subheadline)
                    SatsText(sats: finding.sats)
                }
            } else if finding.checked >= total {
                Text("没有使用记录").font(.subheadline).foregroundStyle(.secondary)
            }
            if finding.checked < total {
                Text("已查 \(finding.checked) / \(total)").font(.subheadline).foregroundStyle(.secondary)
            }
            Text("首个地址").font(.caption).foregroundStyle(.secondary)
            ChunkedAddress(address: finding.account.firstAddress)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(finding.used > 0 ? Color.green : .clear, lineWidth: 2))
    }

    private func handle(_ message: Data) {
        do {
            let candidates = try WatchKernel.importPathProbe(message)
            guard let first = candidates.first else { throw AppError(String(localized: "二维码里没有可查询的路径。")) }
            if first.network != app.network.rawValue {
                guard let other = BSVNetwork(rawValue: first.network), BSVNetwork.selectable.contains(other) else {
                    throw AppError(String(localized: "这个钱包不属于主网，本 App 只支持主网。"))
                }
                app.switchNetwork(other)
            }
            failure = nil
            findings = candidates.map { Finding(account: $0) }
            start()
        } catch {
            failure = describe(error)
            scannerRound += 1
        }
    }

    private func retry() {
        failure = nil
        finished = false
        findings = findings.map { Finding(account: $0.account) }
        start()
    }

    private func start() {
        running = true
        task = Task { @MainActor in
            do {
                let source = try app.makeSource()
                // Addresses are asked about in bulk, one request per path and chain for the
                // history, then one per used address for its coins. Batches are ordered so that
                // every path makes progress from the start.
                var batches: [(finding: Int, addresses: [String])] = []
                for chain in 0...1 {
                    for i in findings.indices {
                        let account = findings[i].account
                        var addresses: [String] = []
                        for index in 0..<Self.addressesPerChain {
                            addresses.append(try WatchKernel.address(xpub: account.xpub, network: account.network, chain: chain, index: index))
                        }
                        for start in stride(from: 0, to: addresses.count, by: bulkAddressLimit) {
                            batches.append((i, Array(addresses[start..<min(start + bulkAddressLimit, addresses.count)])))
                        }
                    }
                }
                try await withThrowingTaskGroup(of: (Int, Int, Int, UInt64).self) { group in
                    var next = 0
                    func add() {
                        guard next < batches.count else { return }
                        let batch = batches[next]
                        next += 1
                        group.addTask {
                            let used = try await source.usedAddresses(batch.addresses)
                            var sats: UInt64 = 0
                            for address in batch.addresses where used.contains(address) {
                                sats += try await source.unspent(address: address).reduce(0) { $0 + $1.sats }
                            }
                            return (batch.finding, batch.addresses.count, used.count, sats)
                        }
                    }
                    for _ in 0..<3 { add() }
                    while let (i, checked, used, sats) = try await group.next() {
                        findings[i].used += used
                        findings[i].sats += sats
                        findings[i].checked += checked
                        add()
                    }
                }
                finished = true
            } catch is CancellationError {
            } catch {
                failure = describe(error)
                finished = true
            }
            running = false
        }
    }
}
