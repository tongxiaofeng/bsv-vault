import Foundation
import Kernel

/// A refusal or failure reported by the Go kernel.
struct KernelError: LocalizedError, Equatable {
    /// Stable reject code such as `wrong_wallet`, or nil for other errors.
    let code: String?
    let detail: String

    init(_ error: NSError?) {
        let text = error?.localizedDescription ?? "unknown kernel error"
        if text.hasPrefix("REJECT:") {
            let parts = text.dropFirst(7).split(separator: ":", maxSplits: 1)
            code = parts.first.map(String.init)
            detail = parts.count > 1 ? String(parts[1]) : ""
        } else {
            code = nil
            detail = text
        }
    }

    var errorDescription: String? {
        guard let code else { return detail }
        return KernelError.titles[code].map { "\($0)\n\(detail)" } ?? detail
    }

    static let titles: [String: String] = [
        "bad_format": String(localized: "无法识别这条消息"),
        "wrong_network": String(localized: "网络不匹配"),
        "wrong_wallet": String(localized: "不是这个钱包的请求"),
        "missing_source": String(localized: "缺少源交易"),
        "source_mismatch": String(localized: "源交易与输入不符"),
        "input_not_ours": String(localized: "输入不属于本账户"),
        "mixed_accounts": String(localized: "输入来自多个账户"),
        "unknown_script": String(localized: "输出含未知脚本类型"),
        "bad_amounts": String(localized: "金额不合法"),
        "fee_over_limit": String(localized: "手续费超过上限"),
        "fee_needs_confirmation": String(localized: "手续费偏高，需要二次确认"),
        "bad_headers": String(localized: "区块头校验失败"),
        "bad_proof": String(localized: "入金证明校验失败"),
    ]
}

/// Runs a kernel call that reports failure through an NSError out-parameter.
private func call<T>(_ body: (NSErrorPointer) -> T?) throws -> T {
    var error: NSError?
    let value = body(&error)
    if let error { throw KernelError(error) }
    guard let value else { throw KernelError(nil) }
    return value
}

private func parse<T: Decodable>(_ json: String) throws -> T {
    try JSONDecoder().decode(T.self, from: Data(json.utf8))
}

enum BSVNetwork: Int, Codable, CaseIterable, Identifiable {
    case mainnet = 0
    case testnet = 1
    var id: Int { rawValue }
    var title: String { self == .mainnet ? String(localized: "主网") : String(localized: "测试网") }

    /// Networks the user may pick. Testnet is a developer option: it exists only in
    /// builds compiled with TESTNET (the Debug configuration).
    static var selectable: [BSVNetwork] {
        #if TESTNET
        return allCases
        #else
        return [.mainnet]
        #endif
    }

    /// The network saved under `key`, or mainnet when the build has no testnet option.
    static func saved(forKey key: String) -> BSVNetwork {
        let stored = BSVNetwork(rawValue: UserDefaults.standard.integer(forKey: key)) ?? .mainnet
        return selectable.contains(stored) ? stored : .mainnet
    }
}

enum URType {
    static let account = KernelURAccount
    static let address = KernelURAddress
    static let signRequest = KernelURSignRequest
    static let signature = KernelURSignature
    static let deposit = KernelURDeposit
    static let paths = KernelURPaths
}

// MARK: - JSON models (mirror the Go structs)

struct AddressCheckResult: Decodable {
    let match: Bool
    let claimed: String
    let derived: String
    let path: String
    let account: Int
    let chain: Int
    let index: Int
    let isChange: Bool
}

struct SignReview: Decodable {
    struct Input: Decodable, Identifiable {
        let txid: String
        let vout: Int
        let sats: UInt64
        let address: String
        let path: String
        var id: String { "\(txid):\(vout)" }
    }
    struct Output: Decodable, Identifiable {
        let index: Int
        let address: String
        let sats: UInt64
        let kind: String
        let path: String?
        let falseChange: Bool?
        var id: Int { index }
        var isChange: Bool { kind == "change" }
    }
    let reqId: String
    let reqHash: String
    let account: Int
    let coin: Int
    let inputs: [Input]
    let outputs: [Output]
    let inputTotal: UInt64
    let externalTotal: UInt64
    let changeTotal: UInt64
    let fee: UInt64
    let feeRate: UInt64
    let signedSize: Int
    let maxFee: UInt64
    let lockTime: UInt32
    let needsFeeConfirm: Bool
    let warnings: [String]
}

struct FeePolicy: Codable, Equatable {
    var ConfirmFeeSats: UInt64 = 50_000
    var ConfirmFeeRate: UInt64 = 1_000
    var HardFeeSats: UInt64 = 10_000_000

    var json: String { String(data: (try? JSONEncoder().encode(self)) ?? Data(), encoding: .utf8) ?? "" }
}

struct DepositResult: Decodable {
    struct Coin: Decodable, Identifiable {
        let txid: String
        let vout: Int
        let sats: UInt64
        let address: String
        let path: String
        let height: Int
        let confirmations: Int
        let status: String
        var id: String { "\(txid):\(vout)" }
    }
    let headersAdded: Int
    let tipHeight: Int
    let tipHash: String
    let reorg: Bool
    let reorgDepth: Int
    let weakerFork: Bool
    let coins: [Coin]
}

struct HeaderAddResult: Decodable {
    let Added: Int
    let TipHeight: Int
    let Reorg: Bool
    let ReorgDepth: Int
    let WeakerFork: Bool
}

struct ImportedAccount: Codable, Equatable {
    let network: Int
    let fingerprint: String
    let account: Int
    /// BIP44 coin type of the account's path: 236 unless the wallet was imported from elsewhere.
    let coin: Int
    let path: String
    let xpub: String
    let name: String
    let firstAddress: String

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        network = try c.decode(Int.self, forKey: .network)
        fingerprint = try c.decode(String.self, forKey: .fingerprint)
        account = try c.decode(Int.self, forKey: .account)
        // Accounts saved before imports existed carry no coin type; they are all on 236.
        coin = try c.decodeIfPresent(Int.self, forKey: .coin) ?? SeedKernel.ownCoinType
        path = try c.decode(String.self, forKey: .path)
        xpub = try c.decode(String.self, forKey: .xpub)
        name = try c.decode(String.self, forKey: .name)
        firstAddress = try c.decode(String.self, forKey: .firstAddress)
    }

    /// Identifies the account in the hot wallet's store. Accounts on 236 keep the
    /// form used before other coin types existed.
    var storeID: String {
        coin == SeedKernel.ownCoinType ? "\(fingerprint)-\(account)" : "\(fingerprint)-\(coin)-\(account)"
    }
}

struct SpendParams: Encodable {
    struct Input: Encodable {
        let rawTx: String
        let vout: Int
        let chain: Int
        let index: Int
    }
    struct Payment: Encodable {
        let address: String
        let sats: UInt64
    }
    let network: Int
    let fingerprint: String
    let xpub: String
    let account: Int
    let coin: Int
    let inputs: [Input]
    let payments: [Payment]
    let sendAll: Bool
    let changeIndex: Int
    let feeRate: UInt64
    let maxFee: UInt64
}

struct BuiltRequestInfo: Codable {
    let reqId: String
    let reqHash: String
    let fee: UInt64
    let change: UInt64
    let changeAddress: String
    let inputTotal: UInt64
    let signedSize: Int
}

struct VerifiedTx: Decodable {
    let rawTx: String
    let txid: String
}

struct TxInfo: Decodable {
    struct Output: Decodable {
        let vout: Int
        let sats: UInt64
        let address: String
        let script: String
    }
    let txid: String
    let size: Int
    let outputs: [Output]
    let spends: [String]
}

struct ProvenTx: Codable {
    let txid: String
    let rawTx: String
    let bump: String
    let height: Int
    let merkleRoot: String
}

struct DepositProofInput: Encodable {
    let rawTx: String
    let bump: String
    let chain: Int
    let index: Int
}

// MARK: - Transport

final class UREncoder {
    private let inner: KernelUREncoder
    init(type: String, message: Data, maxFragmentLen: Int) throws {
        inner = try call { KernelNewUREncoder(type, message, maxFragmentLen, $0) }
    }
    var isSinglePart: Bool { inner.isSinglePart() }
    var fragmentCount: Int { inner.fragmentCount() }
    func nextPart() -> String { inner.nextPart() }
}

final class URDecoder {
    private let inner = KernelURDecoder()
    /// Returns false when the frame was not usable (foreign or damaged).
    @discardableResult func receive(_ part: String) -> Bool { (try? inner.receive(part)) != nil }
    var isComplete: Bool { inner.isComplete() }
    var progress: Double { inner.progress() }
    var type: String { inner.type() }
    var message: Data? { inner.message() }
}

// MARK: - Header chain

final class HeaderChain {
    fileprivate let inner: KernelHeaderChain
    init(network: BSVNetwork) throws {
        inner = try call { KernelNewHeaderChain(network.rawValue, $0) }
        try attachBundledHistory()
    }
    init(serialized: Data) throws {
        inner = try call { KernelLoadHeaderChain(serialized, $0) }
        try attachBundledHistory()
    }
    /// Mainnet builds carry every block header up to the checkpoint (`headers_main.bin`).
    /// The kernel accepts the file only when it matches the digest pinned in the build.
    private func attachBundledHistory() throws {
        guard !inner.isTestnet(), let url = Bundle.main.url(forResource: "headers_main", withExtension: "bin") else { return }
        try inner.attachHistory(url.path)
    }
    /// Lowest height with a known merkle root: 0 when the bundled history is present.
    var earliestHeight: Int { inner.earliestHeight() }
    var tipHeight: Int { inner.tipHeight() }
    var tipHash: String { inner.tipHash() }
    var checkpointHeight: Int { inner.checkpointHeight() }
    func serialize() -> Data { inner.serialize() ?? Data() }
    func addHeaders(startHeight: Int, raw: Data, now: Date? = Date()) throws -> HeaderAddResult {
        var error: NSError?
        let json = inner.addHeaders(startHeight, raw: raw, now: Int64(now?.timeIntervalSince1970 ?? 0), error: &error)
        if let error { throw KernelError(error) }
        return try parse(json)
    }
    /// Merkle root at a height in explorer (big-endian hex) order.
    func merkleRoot(height: Int) throws -> String {
        var error: NSError?
        let root = inner.merkleRoot(height, error: &error)
        if let error { throw KernelError(error) }
        return root
    }
}

// MARK: - Cold side

enum SeedKernel {
    /// BIP44 coin type of every wallet created in this app.
    static let ownCoinType = 236
    /// Coin types offered for a phrase imported from another wallet, ours first.
    static let probeCoinTypes: [Int] = KernelProbeCoinTypes().split(separator: ",").compactMap { Int($0) }

    enum MnemonicProblem: String { case electrum, count, invalid }
    /// Nil for a valid BIP39 phrase of 12 to 24 words.
    static func problem(mnemonic: String) -> MnemonicProblem? { MnemonicProblem(rawValue: KernelMnemonicProblem(mnemonic)) }
    static func mnemonic(entropy: Data) throws -> [String] {
        var error: NSError?
        let words = KernelMnemonicFromEntropy(entropy, &error)
        if let error { throw KernelError(error) }
        return words.split(separator: " ").map(String.init)
    }
    static func entropy(mnemonic: String) throws -> Data { try call { KernelEntropyFromMnemonic(mnemonic, $0) } }
    static let wordList: [String] = KernelWordList().split(separator: "\n").map(String.init)
    static var kernelVersion: String { KernelKernelVersion }
}

/// An unlocked seed. Keep it only for the duration of one operation.
final class Vault {
    private let inner: KernelVault
    init(entropy: Data, passphrase: Data, network: BSVNetwork, coinType: Int) throws {
        inner = try call { KernelOpenVault(entropy, passphrase, network.rawValue, coinType, $0) }
    }
    deinit { inner.close() }
    func close() { inner.close() }

    var fingerprint: String { inner.fingerprint() }

    func address(account: Int, chain: Int, index: Int) throws -> String {
        var error: NSError?
        let a = inner.address(account, chain: chain, index: index, error: &error)
        if let error { throw KernelError(error) }
        return a
    }
    func exportAccount(_ account: Int, name: String) throws -> Data { try inner.exportAccount(account, name: name) }
    /// The bsv-paths message: account 0 under every candidate coin type.
    func exportPathProbe() throws -> Data { try inner.exportPathProbe() }
    func checkAddress(_ message: Data) throws -> AddressCheckResult {
        var error: NSError?
        let json = inner.checkAddress(message, error: &error)
        if let error { throw KernelError(error) }
        return try parse(json)
    }
    func review(_ message: Data, policy: FeePolicy) throws -> SignReview {
        var error: NSError?
        let json = inner.reviewRequest(message, policyJSON: policy.json, error: &error)
        if let error { throw KernelError(error) }
        return try parse(json)
    }
    func sign(_ message: Data, policy: FeePolicy, feeConfirmed: Bool) throws -> Data {
        do { return try inner.sign(message, policyJSON: policy.json, feeConfirmed: feeConfirmed) } catch { throw KernelError(error as NSError) }
    }
    func verifyDeposit(chain: HeaderChain, message: Data, minConfirmations: Int) throws -> DepositResult {
        var error: NSError?
        let json = inner.verifyDeposit(chain.inner, message: message, minConfirmations: minConfirmations, now: Int64(Date().timeIntervalSince1970), error: &error)
        if let error { throw KernelError(error) }
        return try parse(json)
    }
}

// MARK: - Hot side

enum WatchKernel {
    static func importAccount(_ message: Data) throws -> ImportedAccount {
        var error: NSError?
        let json = KernelImportAccount(message, &error)
        if let error { throw KernelError(error) }
        return try parse(json)
    }
    static func importPathProbe(_ message: Data) throws -> [ImportedAccount] {
        var error: NSError?
        let json = KernelImportPathProbe(message, &error)
        if let error { throw KernelError(error) }
        return try parse(json)
    }
    static func address(xpub: String, network: Int, chain: Int, index: Int) throws -> String {
        var error: NSError?
        let a = KernelAccountAddress(xpub, network, chain, index, &error)
        if let error { throw KernelError(error) }
        return a
    }
    static func addressCheck(_ a: ImportedAccount, chain: Int, index: Int) throws -> Data {
        try call { KernelBuildAddressCheck(a.network, a.fingerprint, a.xpub, a.coin, a.account, chain, index, $0) }
    }
    static func buildSignRequest(_ params: SpendParams) throws -> (message: Data, info: BuiltRequestInfo) {
        let json = String(data: try JSONEncoder().encode(params), encoding: .utf8) ?? ""
        let draft = try call { KernelBuildSignRequest(json, $0) }
        return (draft.message ?? Data(), try parse(draft.info))
    }
    static func verifySignResult(request: Data, result: Data) throws -> VerifiedTx {
        var error: NSError?
        let json = KernelVerifySignResult(request, result, &error)
        if let error { throw KernelError(error) }
        return try parse(json)
    }
    static func inspectTx(_ raw: Data, network: Int) throws -> TxInfo {
        var error: NSError?
        let json = KernelInspectTx(raw, network, &error)
        if let error { throw KernelError(error) }
        return try parse(json)
    }
    static func parseBEEF(_ beef: Data) throws -> ProvenTx {
        var error: NSError?
        let json = KernelParseBEEF(beef, &error)
        if let error { throw KernelError(error) }
        return try parse(json)
    }
    static func buildDeposit(_ a: ImportedAccount, startHeight: Int, headers: Data, proofs: [DepositProofInput]) throws -> Data {
        let json = proofs.isEmpty ? "" : (String(data: try JSONEncoder().encode(proofs), encoding: .utf8) ?? "")
        return try call { KernelBuildDeposit(a.network, a.fingerprint, a.coin, a.account, startHeight, headers, json, $0) }
    }
    static func isValidAddress(_ address: String, network: Int) -> Bool { KernelIsValidAddress(address, network) }
}

extension Data {
    init?(hex: String) {
        let chars = Array(hex.utf8)
        guard chars.count % 2 == 0 else { return nil }
        var out = Data(capacity: chars.count / 2)
        func nibble(_ c: UInt8) -> UInt8? {
            switch c {
            case 48...57: return c - 48
            case 97...102: return c - 87
            case 65...70: return c - 55
            default: return nil
            }
        }
        for i in stride(from: 0, to: chars.count, by: 2) {
            guard let h = nibble(chars[i]), let l = nibble(chars[i + 1]) else { return nil }
            out.append(h << 4 | l)
        }
        self = out
    }
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}
