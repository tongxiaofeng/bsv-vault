import XCTest
@testable import Vault

/// Answers the data source's requests from a table, so its parsing and error
/// handling can be tested without a network.
final class StubProtocol: URLProtocol {
    struct Reply {
        var code: Int
        var body: String
    }
    /// Keyed by "METHOD path" with the path after /test/.
    nonisolated(unsafe) static var replies: [String: [Reply]] = [:]
    nonisolated(unsafe) static var seen: [(key: String, body: Data?)] = []

    static func reset() {
        replies = [:]
        seen = []
    }

    static func on(_ key: String, _ code: Int, _ body: String) {
        replies[key, default: []].append(Reply(code: code, body: body))
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        var path = url.path
        if let range = path.range(of: "/test/") { path = String(path[range.upperBound...]) }
        if let q = url.query { path += "?" + q }
        let key = "\(request.httpMethod ?? "GET") \(path)"
        var body = request.httpBody
        if body == nil, let stream = request.httpBodyStream {
            stream.open()
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n <= 0 { break }
                data.append(buffer, count: n)
            }
            stream.close()
            body = data
        }
        Self.seen.append((key, body))
        // Replies are used in order; the last one repeats. An unknown request gets 418,
        // which the source neither retries nor mistakes for success.
        var queue = Self.replies[key] ?? []
        let reply: Reply
        if queue.count > 1 {
            reply = queue.removeFirst()
            Self.replies[key] = queue
        } else {
            reply = queue.first ?? Reply(code: 418, body: "no stub for \(key)")
        }
        let response = HTTPURLResponse(url: url, statusCode: reply.code, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class DataSourceTests: XCTestCase {
    private var source: WhatsOnChainSource!

    override func setUpWithError() throws {
        StubProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        source = try WhatsOnChainSource(apiBase: "https://api.example.test/v1/bsv", network: .testnet, configuration: config)
    }

    func testRefusesNonHTTPSBase() {
        XCTAssertThrowsError(try WhatsOnChainSource(apiBase: "http://api.example.test/v1/bsv", network: .testnet))
        XCTAssertThrowsError(try WhatsOnChainSource(apiBase: "not a url", network: .testnet))
    }

    func testTipHeight() async throws {
        StubProtocol.on("GET chain/info", 200, #"{"chain":"test","blocks":1773500}"#)
        let tip = try await source.tipHeight()
        XCTAssertEqual(tip, 1_773_500)
    }

    func testUnspentParsesAndTreats404AsEmpty() async throws {
        StubProtocol.on("GET address/a1/unspent/all", 200, #"""
        {"address":"a1","result":[
          {"height":100,"tx_pos":1,"tx_hash":"AB","value":5000,"isSpentInMempoolTx":false},
          {"tx_pos":0,"tx_hash":"cd","value":1,"isSpentInMempoolTx":true}]}
        """#)
        StubProtocol.on("GET address/a2/unspent/all", 404, "")
        let coins = try await source.unspent(address: "a1")
        XCTAssertEqual(coins, [
            RemoteUTXO(txid: "ab", vout: 1, sats: 5000, height: 100, spentInMempool: false),
            RemoteUTXO(txid: "cd", vout: 0, sats: 1, height: 0, spentInMempool: true),
        ])
        let none = try await source.unspent(address: "a2")
        XCTAssertEqual(none, [])
    }

    func testUsedAddressesCombinesConfirmedAndUnconfirmed() async throws {
        StubProtocol.on("POST addresses/confirmed/history", 200, #"""
        [{"address":"a","result":[{"tx_hash":"t1","height":5}],"error":""},
         {"address":"b","result":[],"error":""},
         {"address":"c","result":[],"error":""}]
        """#)
        StubProtocol.on("POST addresses/unconfirmed/history", 200, #"""
        [{"address":"a","result":[],"error":""},
         {"address":"b","result":[{"tx_hash":"t2"}],"error":""},
         {"address":"c","result":null,"error":""}]
        """#)
        let used = try await source.usedAddresses(["a", "b", "c"])
        XCTAssertEqual(used, ["a", "b"])
        let body = try XCTUnwrap(StubProtocol.seen.first?.body)
        XCTAssertEqual(try JSONDecoder().decode([String: [String]].self, from: body)["addresses"], ["a", "b", "c"])
    }

    /// A missing or failed entry must not read as "never used": that would hide funds.
    func testUsedAddressesRefusesIncompleteAnswers() async {
        StubProtocol.on("POST addresses/confirmed/history", 200, #"[{"address":"a","result":[],"error":""}]"#)
        await XCTAssertThrowsAsync(try await self.source.usedAddresses(["a", "b"]))

        StubProtocol.reset()
        StubProtocol.on("POST addresses/confirmed/history", 200, #"[{"address":"a","result":[],"error":"bad address"}]"#)
        await XCTAssertThrowsAsync(try await self.source.usedAddresses(["a"]))
    }

    func testUsedAddressesWithNothingAskedMakesNoRequest() async throws {
        let used = try await source.usedAddresses([])
        XCTAssertTrue(used.isEmpty)
        XCTAssertTrue(StubProtocol.seen.isEmpty)
    }

    func testHasHistoryFallsBackToUnconfirmed() async throws {
        StubProtocol.on("GET address/x/confirmed/history?limit=1", 404, "")
        StubProtocol.on("GET address/x/unconfirmed/history", 200, #"{"result":[{"tx_hash":"t"}]}"#)
        let used = try await source.hasHistory(address: "x")
        XCTAssertTrue(used)
    }

    func testHeaderIsAssembledInWireOrder() async throws {
        StubProtocol.on("GET block/1/header", 200, #"""
        {"version":1,"merkleroot":"0e3e2357e806b6cdb1f70b54c3a3a17b6714ee1f0e68bebb44a74b1efd512098",
         "time":1231469665,"nonce":2573394689,"bits":"1d00ffff",
         "previousblockhash":"000000000019d6689c085ae165831e934ff763ae46a2a6c172b3f1b60a8ce26f"}
        """#)
        let header = try await source.header(height: 1)
        // Block 1 of the main chain, the well-known 80 bytes.
        XCTAssertEqual(header.hex, "010000006fe28c0ab6f1b372c1a6a246ae63f74f931e8365e15a089c68d6190000000000982051fd1e4ba744bbbe680e1fee14677ba1a3c3540bf7b1cdb606e857233e0e61bc6649ffff001d01e36299")
    }

    func testHeaderFilesOnlyFollowTheConfiguredHost() async throws {
        StubProtocol.on("GET block/headers/resources", 200, #"""
        {"files":["https://api.example.test/v1/bsv/test/block/headers/0_9_headers.bin",
                  "https://evil.example/v1/bsv/test/block/headers/10_19_headers.bin",
                  "http://api.example.test/v1/bsv/test/block/headers/20_29_headers.bin",
                  "https://api.example.test/v1/bsv/test/block/headers/junk.bin",
                  "https://api.example.test/v1/bsv/test/block/headers/latest"]}
        """#)
        let index = try await source.headerFiles()
        XCTAssertEqual(index.ranges.map(\.from), [0])
        XCTAssertEqual(index.latest?.lastPathComponent, "latest")
    }

    func testTxStatus() async throws {
        StubProtocol.on("GET tx/hash/t1", 404, "")
        StubProtocol.on("GET tx/hash/t2", 200, #"{"blockheight":0,"confirmations":0}"#)
        StubProtocol.on("GET tx/hash/t3", 200, #"{"blockheight":700,"confirmations":3}"#)
        let s1 = try await source.txStatus(txid: "t1")
        let s2 = try await source.txStatus(txid: "t2")
        let s3 = try await source.txStatus(txid: "t3")
        XCTAssertEqual(s1, .notFound)
        XCTAssertEqual(s2, .unconfirmed)
        XCTAssertEqual(s3, .confirmed(height: 700))
    }

    func testBroadcastReturnsTxidAndDoesNotRetryServerErrors() async throws {
        StubProtocol.on("POST tx/raw", 200, "\"ABCDEF\"\n")
        let txid = try await source.broadcast(rawTxHex: "00")
        XCTAssertEqual(txid, "abcdef")

        StubProtocol.reset()
        StubProtocol.on("POST tx/raw", 500, "mempool conflict")
        await XCTAssertThrowsAsync(try await self.source.broadcast(rawTxHex: "00"))
        XCTAssertEqual(StubProtocol.seen.count, 1, "a failed broadcast is reported, not repeated")
    }

    func testRawTxRejectsNonHex() async {
        StubProtocol.on("GET tx/t/hex", 200, "<html>oops</html>")
        await XCTAssertThrowsAsync(try await self.source.rawTx(txid: "t"))
    }

    func testErrorDescriptionsHideHTMLPages() {
        XCTAssertEqual(DataSourceError.http(404, "<html><body>Not Found</body></html>").errorDescription,
                       String(localized: "数据源返回错误 \(String(404))。"))
        let plain = DataSourceError.http(400, "unknown   address\n").errorDescription ?? ""
        XCTAssertTrue(plain.hasSuffix("unknown address"), plain)
        let long = DataSourceError.http(400, String(repeating: "x", count: 500)).errorDescription ?? ""
        XCTAssertLessThan(long.count, 220)
        XCTAssertNotEqual(DataSourceError.http(429, "").errorDescription, DataSourceError.http(430, "").errorDescription)
    }
}

func XCTAssertThrowsAsync<T>(_ expression: @autoclosure () async throws -> T, file: StaticString = #filePath, line: UInt = #line) async {
    do {
        _ = try await expression()
        XCTFail("expected an error", file: file, line: line)
    } catch {}
}
