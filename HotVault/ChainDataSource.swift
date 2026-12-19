import Foundation

struct RemoteUTXO: Equatable {
    let txid: String
    let vout: Int
    let sats: UInt64
    /// 0 while unconfirmed.
    let height: Int
    let spentInMempool: Bool
}

/// Bulk header files offered by the data source.
struct HeaderFileIndex {
    struct Range: Equatable {
        let from: Int
        let to: Int
        let url: URL
    }
    var ranges: [Range] = []
    /// Headers after the last range up to the tip.
    var latest: URL?
}

enum TxStatus: Equatable {
    case notFound
    case unconfirmed
    case confirmed(height: Int)
}

enum DataSourceError: LocalizedError {
    case badURL
    case http(Int, String)
    case badResponse(String)

    var errorDescription: String? {
        switch self {
        case .badURL: return String(localized: "数据源地址无效，请在设置中检查。")
        case .http(429, _): return String(localized: "数据源限制了请求频率（429）。请过几分钟再试。")
        case .http(let code, let body):
            let detail = Self.readable(body)
            if detail.isEmpty { return String(localized: "数据源返回错误 \(String(code))。") }
            return String(localized: "数据源返回错误 \(String(code))：\(detail)")
        case .badResponse(let what): return String(localized: "数据源返回了无法识别的内容（\(what)）。")
        }
    }

    /// A short plain-text form of an error body: an HTML error page (a proxy's or the
    /// server's) says nothing the status code doesn't, so it is left out.
    private static func readable(_ body: String) -> String {
        let text = body.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if text.isEmpty || text.hasPrefix("<") { return "" }
        return text.count > 160 ? String(text.prefix(160)) + "…" : text
    }
}

/// Where chain data comes from. Nothing it returns is trusted: transactions
/// are re-hashed and proofs are checked against our own header chain.
protocol ChainDataSource {
    func tipHeight() async throws -> Int
    /// One raw 80-byte header.
    func header(height: Int) async throws -> Data
    func headerFiles() async throws -> HeaderFileIndex
    func download(_ url: URL) async throws -> Data
    func unspent(address: String) async throws -> [RemoteUTXO]
    func hasHistory(address: String) async throws -> Bool
    /// Of these addresses (at most `bulkAddressLimit`), the ones with any confirmed or
    /// unconfirmed history. Two requests however many addresses are asked about.
    func usedAddresses(_ addresses: [String]) async throws -> Set<String>
    func rawTx(txid: String) async throws -> Data
    func beef(txid: String) async throws -> Data
    func txStatus(txid: String) async throws -> TxStatus
    /// Returns the txid the service reports.
    func broadcast(rawTxHex: String) async throws -> String
}

/// Spaces requests out; the public WhatsOnChain limit is about 3 per second.
actor RequestThrottle {
    private let interval: TimeInterval
    private var nextSlot = Date.distantPast

    init(interval: TimeInterval) { self.interval = interval }

    func wait() async throws {
        let now = Date()
        let slot = max(now, nextSlot)
        nextSlot = slot.addingTimeInterval(interval)
        let delay = slot.timeIntervalSince(now)
        if delay > 0 { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
    }

    /// After the service says "too many requests": nobody sends for `seconds`.
    func backOff(_ seconds: TimeInterval) {
        nextSlot = max(nextSlot, Date().addingTimeInterval(seconds))
    }
}

/// The most addresses one bulk request may name (WhatsOnChain allows 20).
let bulkAddressLimit = 20

final class WhatsOnChainSource: ChainDataSource {
    private let base: URL
    private let session: URLSession
    /// One throttle for every instance: the sync engine and one-off lookups (path probe)
    /// each make their own source, and together they must stay under the limit.
    private static let sharedThrottle = RequestThrottle(interval: 0.4)
    private var throttle: RequestThrottle { Self.sharedThrottle }

    /// `apiBase` is the part before the network, e.g. https://api.whatsonchain.com/v1/bsv
    /// `configuration` is for tests, which stub the transport.
    init(apiBase: String, network: BSVNetwork, configuration: URLSessionConfiguration? = nil) throws {
        let trimmed = apiBase.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: trimmed), url.scheme == "https", url.host != nil else { throw DataSourceError.badURL }
        base = url.appendingPathComponent(network == .mainnet ? "main" : "test")
        // The one place the app opens network connections. A cold device must never get here;
        // crashing is better than a signer that talks to the network.
        precondition(!ModeStore.isCold, "network code reached in cold mode")
        let config = configuration ?? URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 30
        config.waitsForConnectivity = false
        session = URLSession(configuration: config)
    }

    // MARK: Transport

    private func url(_ path: String) throws -> URL {
        guard let url = URL(string: base.absoluteString + "/" + path) else { throw DataSourceError.badURL }
        return url
    }

    /// Runs a request with throttling; retries on 429 and, for reads, on 5xx.
    private func send(_ request: URLRequest, retryServerErrors: Bool = true) async throws -> (Data, Int) {
        var attempt = 0
        while true {
            try await throttle.wait()
            let (data, response) = try await session.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let retryable = code == 429 || (retryServerErrors && (500...599).contains(code))
            guard retryable, attempt < 6 else { return (data, code) }
            attempt += 1
            if code == 429 {
                // Slows every caller down, not just this one: 2, 4, 8 ... 30 seconds.
                await throttle.backOff(min(30, pow(2, Double(attempt))))
            } else {
                try await Task.sleep(nanoseconds: UInt64(attempt) * 1_500_000_000)
            }
        }
    }

    private func get(_ path: String) async throws -> (Data, Int) {
        try await send(URLRequest(url: url(path)))
    }

    private func postJSON(_ path: String, _ body: some Encodable) async throws -> (Data, Int) {
        var request = URLRequest(url: try url(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        // Read-only lookups, so a server error is retried like a GET.
        return try await send(request)
    }

    private func getOK(_ path: String) async throws -> Data {
        let (data, code) = try await get(path)
        guard code == 200 else { throw DataSourceError.http(code, String(decoding: data, as: UTF8.self)) }
        return data
    }

    private func decode<T: Decodable>(_ type: T.Type, _ data: Data, _ what: String) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) } catch { throw DataSourceError.badResponse(what) }
    }

    private func hexBody(_ data: Data, _ what: String) throws -> Data {
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: "\"\n\r\t "))
        guard !text.isEmpty, let bytes = Data(hex: text) else { throw DataSourceError.badResponse(what) }
        return bytes
    }

    // MARK: Headers

    func tipHeight() async throws -> Int {
        struct Info: Decodable { let blocks: Int }
        return try decode(Info.self, await getOK("chain/info"), "chain/info").blocks
    }

    func header(height: Int) async throws -> Data {
        struct Header: Decodable {
            let version: Int64
            let merkleroot: String
            let time: UInt32
            let nonce: UInt32
            let bits: String
            let previousblockhash: String
        }
        let h = try decode(Header.self, await getOK("block/\(height)/header"), "block header")
        guard let prev = Data(hex: h.previousblockhash), prev.count == 32,
              let root = Data(hex: h.merkleroot), root.count == 32,
              let bits = UInt32(h.bits, radix: 16) else { throw DataSourceError.badResponse("block header") }
        var out = Data(capacity: 80)
        func le(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) } }
        le(UInt32(truncatingIfNeeded: h.version))
        out.append(contentsOf: prev.reversed())
        out.append(contentsOf: root.reversed())
        le(h.time)
        le(bits)
        le(h.nonce)
        return out
    }

    func headerFiles() async throws -> HeaderFileIndex {
        struct Resources: Decodable { let files: [String] }
        let list = try decode(Resources.self, await getOK("block/headers/resources"), "header files").files
        var index = HeaderFileIndex()
        for text in list {
            // Only follow links back to the configured host.
            guard let url = URL(string: text), url.scheme == "https", url.host == base.host else { continue }
            let name = url.lastPathComponent
            if name == "latest" {
                index.latest = url
                continue
            }
            let parts = name.split(separator: "_")
            guard parts.count == 3, parts[2] == "headers.bin", let from = Int(parts[0]), let to = Int(parts[1]), to >= from else { continue }
            index.ranges.append(.init(from: from, to: to, url: url))
        }
        index.ranges.sort { $0.from < $1.from }
        return index
    }

    func download(_ url: URL) async throws -> Data {
        let (data, code) = try await send(URLRequest(url: url))
        guard code == 200 else { throw DataSourceError.http(code, "") }
        return data
    }

    // MARK: Addresses

    func unspent(address: String) async throws -> [RemoteUTXO] {
        struct Reply: Decodable {
            struct Item: Decodable {
                let height: Int?
                let tx_pos: Int
                let tx_hash: String
                let value: UInt64
                let isSpentInMempoolTx: Bool?
            }
            let result: [Item]?
        }
        let (data, code) = try await get("address/\(address)/unspent/all")
        if code == 404 { return [] }
        guard code == 200 else { throw DataSourceError.http(code, String(decoding: data, as: UTF8.self)) }
        let items = try decode(Reply.self, data, "unspent").result ?? []
        return items.map {
            RemoteUTXO(txid: $0.tx_hash.lowercased(), vout: $0.tx_pos, sats: $0.value,
                       height: max($0.height ?? 0, 0), spentInMempool: $0.isSpentInMempoolTx ?? false)
        }
    }

    func hasHistory(address: String) async throws -> Bool {
        struct Reply: Decodable {
            struct Item: Decodable { let tx_hash: String }
            let result: [Item]?
        }
        // An address with no confirmed history answers 404.
        let (data, code) = try await get("address/\(address)/confirmed/history?limit=1")
        if code == 200, !(try decode(Reply.self, data, "history").result ?? []).isEmpty { return true }
        guard code == 200 || code == 404 else { throw DataSourceError.http(code, String(decoding: data, as: UTF8.self)) }
        let (pending, pendingCode) = try await get("address/\(address)/unconfirmed/history")
        if pendingCode == 404 { return false }
        guard pendingCode == 200 else { throw DataSourceError.http(pendingCode, String(decoding: pending, as: UTF8.self)) }
        return !(try decode(Reply.self, pending, "history").result ?? []).isEmpty
    }

    func usedAddresses(_ addresses: [String]) async throws -> Set<String> {
        precondition(addresses.count <= bulkAddressLimit, "too many addresses for one bulk request")
        guard !addresses.isEmpty else { return [] }
        struct Body: Encodable { let addresses: [String] }
        struct Entry: Decodable {
            struct Item: Decodable { let tx_hash: String }
            let address: String
            let result: [Item]?
            let error: String?
        }
        let asked = Set(addresses)
        var used = Set<String>()
        for kind in ["confirmed", "unconfirmed"] {
            let (data, code) = try await postJSON("addresses/\(kind)/history", Body(addresses: addresses))
            guard code == 200 else { throw DataSourceError.http(code, String(decoding: data, as: UTF8.self)) }
            let entries = try decode([Entry].self, data, "history")
            // Every address must come back with an answer; a missing or failed one is not "unused".
            guard Set(entries.map(\.address)).isSuperset(of: asked) else { throw DataSourceError.badResponse("history") }
            for entry in entries where asked.contains(entry.address) {
                if let error = entry.error, !error.isEmpty { throw DataSourceError.badResponse("history: \(error)") }
                if !(entry.result ?? []).isEmpty { used.insert(entry.address) }
            }
        }
        return used
    }

    // MARK: Transactions

    func rawTx(txid: String) async throws -> Data {
        try hexBody(await getOK("tx/\(txid)/hex"), "tx hex")
    }

    func beef(txid: String) async throws -> Data {
        try hexBody(await getOK("tx/\(txid)/beef"), "BEEF")
    }

    func txStatus(txid: String) async throws -> TxStatus {
        struct Reply: Decodable {
            let blockheight: Int?
            let confirmations: Int?
        }
        let (data, code) = try await get("tx/hash/\(txid)")
        if code == 404 { return .notFound }
        guard code == 200 else { throw DataSourceError.http(code, String(decoding: data, as: UTF8.self)) }
        let reply = try decode(Reply.self, data, "tx")
        if let height = reply.blockheight, height > 0, (reply.confirmations ?? 0) > 0 { return .confirmed(height: height) }
        return .unconfirmed
    }

    func broadcast(rawTxHex: String) async throws -> String {
        var request = URLRequest(url: try url("tx/raw"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["txhex": rawTxHex])
        let (data, code) = try await send(request, retryServerErrors: false)
        let body = String(decoding: data, as: UTF8.self)
        guard code == 200 else { throw DataSourceError.http(code, body) }
        return body.trimmingCharacters(in: CharacterSet(charactersIn: "\"\n\r\t ")).lowercased()
    }
}
