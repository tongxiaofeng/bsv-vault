import SwiftUI

/// Result of checking a coin against the app's own header chain (PRD H5).
enum ProofState: String, Codable {
    case unchecked
    case unconfirmed
    case verified
    case mismatch
    /// Mined above our header tip; proven on the next header sync.
    case awaitingHeaders
    /// Mined below the built-in checkpoint, where this app has no headers.
    case beforeCheckpoint

    var title: String {
        switch self {
        case .unchecked: return String(localized: "待验证")
        case .unconfirmed: return String(localized: "未确认")
        case .verified: return String(localized: "已验证")
        case .mismatch: return String(localized: "证明不符")
        case .awaitingHeaders: return String(localized: "等待区块头")
        case .beforeCheckpoint: return String(localized: "早于检查点")
        }
    }

    var color: Color {
        switch self {
        case .verified: return .green
        case .mismatch: return .red
        case .unconfirmed, .awaitingHeaders: return .orange
        case .unchecked, .beforeCheckpoint: return .secondary
        }
    }
}

struct AccountRecord: Codable, Identifiable, Equatable {
    var info: ImportedAccount
    var name: String
    var nextReceive = 0
    var nextChange = 0
    var gapLimit = 20
    var addedAt = Date()

    var id: String { info.storeID }
}

struct AddressRecord: Codable, Identifiable, Equatable {
    enum Purpose: String, Codable {
        case receive, change, plan
        var title: String {
            switch self {
            case .receive: return String(localized: "收款")
            case .change: return String(localized: "找零")
            case .plan: return String(localized: "分散入金")
            }
        }
    }

    var accountID: String
    var chain: Int
    var index: Int
    var address: String
    var label = ""
    var purpose: Purpose
    var used = false
    var coldVerified = false
    /// Shown to the user as a receive address at least once.
    var offered = false
    var createdAt = Date()
    var lastChecked: Date?

    var id: String { AddressRecord.makeID(accountID: accountID, chain: chain, index: index) }
    static func makeID(accountID: String, chain: Int, index: Int) -> String { "\(accountID)/\(chain)/\(index)" }
}

struct UTXORecord: Codable, Identifiable, Equatable {
    var txid: String
    var vout: Int
    var sats: UInt64
    var accountID: String
    var addressID: String
    var address: String
    var chain: Int
    var index: Int
    /// Block height, 0 while unconfirmed.
    var height: Int
    var proof: ProofState = .unchecked
    var proofNote: String?
    /// Exactly 1 satoshi: probably a token or an Ordinal (PRD H12).
    var frozen: Bool
    /// Txid of our own broadcast transaction that spends this coin.
    var spentBy: String?
    var spentInMempool = false

    var id: String { UTXORecord.makeID(txid: txid, vout: vout) }
    static func makeID(txid: String, vout: Int) -> String { "\(txid):\(vout)" }

    func confirmations(tip: Int) -> Int { height > 0 && tip >= height ? tip - height + 1 : 0 }
}

/// A sign request kept until its transaction confirms (PRD H8–H10).
struct PendingRequest: Codable, Identifiable {
    enum Stage: String, Codable {
        case awaitingSignature, signed, broadcast, confirmed
        var title: String {
            switch self {
            case .awaitingSignature: return String(localized: "等待冷钱包签名")
            case .signed: return String(localized: "已签名，待广播")
            case .broadcast: return String(localized: "已广播，等待确认")
            case .confirmed: return String(localized: "已确认")
            }
        }
    }

    var id: String
    var accountID: String
    var createdAt = Date()
    var message: Data
    var info: BuiltRequestInfo
    var inputs: [String]
    var recipient: String
    var paySats: UInt64
    var sendAll: Bool
    var feeRate: UInt64
    var changeIndex: Int
    var stage: Stage = .awaitingSignature
    var rawTx: String?
    var txid: String?
    var broadcastAt: Date?
    var confirmedHeight: Int?
}

/// A set of fresh addresses for splitting one deposit into several (PRD P2, H11).
struct DepositPlan: Codable, Identifiable {
    var id = UUID().uuidString
    var accountID: String
    var createdAt = Date()
    var totalSats: UInt64
    var capSats: UInt64
    var addressIDs: [String]
}

struct SyncMeta: Codable {
    var lastSync: Date?
    /// Start of the address scan in progress; nil when the last one finished.
    var runStartedAt: Date?
}

enum Prefs {
    static let networkKey = "hot.network"
    static let apiBaseKey = "hot.apiBase"
    static let gapLimitKey = "hot.gapLimit"
    static let capSatsKey = "hot.capSats"

    static let defaultAPIBase = "https://api.whatsonchain.com/v1/bsv"
    static let defaultGapLimit = 20
    static let defaultCapSats = 1_000_000_000 // 10 BSV

    static var apiBase: String {
        let s = UserDefaults.standard.string(forKey: Prefs.apiBaseKey)?.trimmingCharacters(in: .whitespaces) ?? ""
        return s.isEmpty ? defaultAPIBase : s
    }
    static var gapLimit: Int {
        let v = UserDefaults.standard.integer(forKey: Prefs.gapLimitKey)
        return v == 0 ? defaultGapLimit : v
    }
    static var capSats: UInt64 {
        let v = UserDefaults.standard.integer(forKey: Prefs.capSatsKey)
        return UInt64(v <= 0 ? defaultCapSats : v)
    }
}

struct AppError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// A message for the user, or nil when the error is just a cancellation.
func describe(_ error: Error) -> String? {
    if error is CancellationError { return nil }
    if let e = error as? URLError {
        return e.code == .cancelled ? nil : String(localized: "网络错误：\(e.localizedDescription)")
    }
    return error.localizedDescription
}
