import XCTest
@testable import Vault

/// Runs both halves of the wallet in one process, through the same Swift facade
/// the app uses: the cold side exports and signs, the hot side imports, builds
/// requests and checks results. Messages pass as the bytes a QR code would carry.
final class CrossDeviceFlowTests: XCTestCase {
    private let network = BSVNetwork.testnet
    private var cold: Vault!
    private var account: ImportedAccount!

    override func setUpWithError() throws {
        cold = try Vault(entropy: Data(repeating: 7, count: 32), passphrase: Data(), network: network, coinType: SeedKernel.ownCoinType)
        account = try WatchKernel.importAccount(try cold.exportAccount(0, name: "Savings"))
    }

    override func tearDown() {
        cold?.close()
    }

    // MARK: Setup

    func testImportedAccountMatchesTheColdWallet() throws {
        XCTAssertEqual(account.fingerprint, cold.fingerprint)
        XCTAssertEqual(account.name, "Savings")
        XCTAssertEqual(account.coin, 236)
        XCTAssertEqual(account.network, network.rawValue)
        XCTAssertEqual(account.firstAddress, try cold.address(account: 0, chain: 0, index: 0))
        for (chain, index) in [(0, 0), (0, 19), (1, 0), (1, 7)] {
            XCTAssertEqual(try WatchKernel.address(xpub: account.xpub, network: network.rawValue, chain: chain, index: index),
                           try cold.address(account: 0, chain: chain, index: index))
        }
    }

    func testPassphraseMakesADifferentWallet() throws {
        let other = try Vault(entropy: Data(repeating: 7, count: 32), passphrase: Data("TestPass1".utf8), network: network, coinType: 236)
        XCTAssertNotEqual(other.fingerprint, cold.fingerprint)
        XCTAssertNotEqual(try other.address(account: 0, chain: 0, index: 0), account.firstAddress)
    }

    func testColdConfirmsAddressesShownByTheHotWallet() throws {
        let check = try WatchKernel.addressCheck(account, chain: 0, index: 5)
        let result = try cold.checkAddress(check)
        XCTAssertTrue(result.match)
        XCTAssertEqual(result.index, 5)
        XCTAssertFalse(result.isChange)
        XCTAssertEqual(result.derived, try cold.address(account: 0, chain: 0, index: 5))
    }

    func testAddressCheckForAnotherWalletIsRefused() throws {
        let stranger = try Vault(entropy: Data(repeating: 9, count: 32), passphrase: Data(), network: network, coinType: 236)
        let check = try WatchKernel.addressCheck(account, chain: 0, index: 0)
        XCTAssertThrowsError(try stranger.checkAddress(check)) { error in
            XCTAssertEqual((error as? KernelError)?.code, "wrong_wallet")
        }
    }

    func testPathProbeOffersEveryCandidateCoinType() throws {
        let accounts = try WatchKernel.importPathProbe(try cold.exportPathProbe())
        XCTAssertEqual(accounts.map(\.coin), SeedKernel.probeCoinTypes)
        XCTAssertEqual(Set(accounts.map(\.fingerprint)), [cold.fingerprint])
        XCTAssertEqual(accounts.first?.firstAddress, account.firstAddress)
    }

    // MARK: Spending

    private func externalAddress() throws -> String {
        let other = try Vault(entropy: Data(repeating: 9, count: 32), passphrase: Data(), network: network, coinType: 236)
        return try other.address(account: 0, chain: 0, index: 0)
    }

    private func request(paying sats: UInt64, to address: String, sendAll: Bool = false, coin: UInt64 = 100_000)
        throws -> (message: Data, info: BuiltRequestInfo, source: Data) {
        let source = try TestTx.paying(address: try cold.address(account: 0, chain: 0, index: 3), sats: coin)
        let params = SpendParams(
            network: network.rawValue, fingerprint: account.fingerprint, xpub: account.xpub, account: 0, coin: account.coin,
            inputs: [.init(rawTx: source.hex, vout: 0, chain: 0, index: 3)],
            payments: [.init(address: address, sats: sats)],
            sendAll: sendAll, changeIndex: 2, feeRate: 100, maxFee: 10_000)
        let built = try WatchKernel.buildSignRequest(params)
        return (built.message, built.info, source)
    }

    func testPaymentIsReviewedSignedAndVerified() throws {
        let to = try externalAddress()
        let req = try request(paying: 40_000, to: to)
        XCTAssertEqual(req.info.inputTotal, 100_000)
        XCTAssertEqual(req.info.changeAddress, try cold.address(account: 0, chain: 1, index: 2))

        let review = try cold.review(req.message, policy: FeePolicy())
        XCTAssertEqual(review.inputTotal, 100_000)
        XCTAssertEqual(review.externalTotal, 40_000)
        XCTAssertEqual(review.fee, req.info.fee)
        XCTAssertEqual(review.changeTotal, req.info.change)
        XCTAssertEqual(review.inputTotal, review.externalTotal + review.changeTotal + review.fee)
        XCTAssertFalse(review.needsFeeConfirm)
        XCTAssertTrue(review.warnings.isEmpty, "\(review.warnings)")
        let external = review.outputs.filter { !$0.isChange }
        XCTAssertEqual(external.map(\.address), [to])
        XCTAssertEqual(review.outputs.filter(\.isChange).map(\.address), [req.info.changeAddress])

        let result = try cold.sign(req.message, policy: FeePolicy(), feeConfirmed: false)
        let verified = try WatchKernel.verifySignResult(request: req.message, result: result)
        let info = try WatchKernel.inspectTx(try XCTUnwrap(Data(hex: verified.rawTx)), network: network.rawValue)
        XCTAssertEqual(info.txid, verified.txid)
        XCTAssertTrue(info.outputs.contains { $0.address == to && $0.sats == 40_000 })
        XCTAssertEqual(info.spends.count, 1)
    }

    func testSendAllLeavesNoChange() throws {
        let to = try externalAddress()
        let req = try request(paying: 0, to: to, sendAll: true)
        let review = try cold.review(req.message, policy: FeePolicy())
        XCTAssertEqual(review.changeTotal, 0)
        XCTAssertEqual(review.externalTotal + review.fee, 100_000)
        XCTAssertEqual(review.outputs.count, 1)
    }

    func testSigningIsRefusedByTheWrongWalletOrNetwork() throws {
        let req = try request(paying: 40_000, to: try externalAddress())
        let stranger = try Vault(entropy: Data(repeating: 9, count: 32), passphrase: Data(), network: network, coinType: 236)
        XCTAssertThrowsError(try stranger.sign(req.message, policy: FeePolicy(), feeConfirmed: false)) { error in
            XCTAssertEqual((error as? KernelError)?.code, "wrong_wallet")
        }
        let mainnet = try Vault(entropy: Data(repeating: 7, count: 32), passphrase: Data(), network: .mainnet, coinType: 236)
        XCTAssertThrowsError(try mainnet.review(req.message, policy: FeePolicy())) { error in
            XCTAssertEqual((error as? KernelError)?.code, "wrong_network")
        }
    }

    func testFeeLimitsOfTheColdDevice() throws {
        let req = try request(paying: 40_000, to: try externalAddress())
        var strict = FeePolicy()
        strict.HardFeeSats = 1
        XCTAssertThrowsError(try cold.review(req.message, policy: strict)) { error in
            XCTAssertEqual((error as? KernelError)?.code, "fee_over_limit")
        }
        var cautious = FeePolicy()
        cautious.ConfirmFeeSats = 1
        XCTAssertTrue(try cold.review(req.message, policy: cautious).needsFeeConfirm)
        XCTAssertThrowsError(try cold.sign(req.message, policy: cautious, feeConfirmed: false)) { error in
            XCTAssertEqual((error as? KernelError)?.code, "fee_needs_confirmation")
        }
        XCTAssertNoThrow(try cold.sign(req.message, policy: cautious, feeConfirmed: true))
    }

    func testHotWalletRejectsAResultForAnotherRequest() throws {
        let to = try externalAddress()
        let first = try request(paying: 40_000, to: to)
        let second = try request(paying: 30_000, to: to)
        let result = try cold.sign(first.message, policy: FeePolicy(), feeConfirmed: false)
        XCTAssertThrowsError(try WatchKernel.verifySignResult(request: second.message, result: result))
        var damaged = result
        damaged[damaged.count / 2] ^= 0x01
        XCTAssertThrowsError(try WatchKernel.verifySignResult(request: first.message, result: damaged))
    }

    /// A changed request (QR damage that slipped past the checksum, or tampering on the
    /// way) is either refused by the cold wallet, or signed as what it now says, which the
    /// cold wallet shows; the hot wallet then refuses that result for its own request.
    func testChangedRequestNeverPassesAsTheOriginal() throws {
        let req = try request(paying: 40_000, to: try externalAddress())
        let original = try cold.review(req.message, policy: FeePolicy())
        var signedAnyway = 0
        for position in 0..<req.message.count {
            var damaged = req.message
            damaged[position] ^= 0x01
            guard let result = try? cold.sign(damaged, policy: FeePolicy(), feeConfirmed: false) else { continue }
            signedAnyway += 1
            let review = try cold.review(damaged, policy: FeePolicy())
            XCTAssertNotEqual(review.reqHash, original.reqHash, "byte \(position)")
            XCTAssertThrowsError(try WatchKernel.verifySignResult(request: req.message, result: result), "byte \(position)")
        }
        // Bit flips in amounts or the request ID still make a well-formed request,
        // which is why the hash check above matters; the rest break it outright.
        XCTAssertGreaterThan(signedAnyway, 0, "the check above was exercised")
        XCTAssertLessThan(signedAnyway, req.message.count)
    }

    // MARK: Transport

    /// A long request goes over as an animated QR code; the receiver may miss frames.
    func testAnimatedQRSurvivesLostFrames() throws {
        let req = try request(paying: 40_000, to: try externalAddress())
        let encoder = try UREncoder(type: URType.signRequest, message: req.message, maxFragmentLen: 60)
        XCTAssertFalse(encoder.isSinglePart)
        let decoder = URDecoder()
        var shown = 0
        while !decoder.isComplete, shown < 1_000 {
            let part = encoder.nextPart()
            shown += 1
            if shown % 3 == 0 { continue } // every third frame is missed
            decoder.receive(part)
        }
        XCTAssertTrue(decoder.isComplete)
        XCTAssertEqual(decoder.type, URType.signRequest)
        XCTAssertEqual(decoder.message, req.message)
    }

    /// The demo account on bsv.money/review/ (site/review/demo-account.png) must stay importable,
    /// since App Review tests the hot wallet with it.
    func testReviewDemoAccountImports() throws {
        let decoder = URDecoder()
        decoder.receive("UR:BSV-ACCOUNT/OLADADAOAEAXFYWMKTFTGYAALSCYLAAEAEDWCYLAAEAEWPCYLAAEAEAEAHKSJLKSJOKPIDENFXGEHKHKGOFYHFEMIEIHINJYFLGOHFJLETGMISJPISKTGMGRESIMFXHFIYFPFXGLJKIDGSGUEMGUIOIYFPESGTJKJSIHJSIEHTFYIAJSKKGLIMEOFEHTFDEMFEHFKPINJTGRIAJLIEHSIHKKJKJKJSIMIDGSGLJOKOKKFLHTEEJOJKKTECIEGUFXIMGEFGFXGSHKINJKHDFDGUJPHTKSAMJLFPJOJOCXGMIHKOINIHKTCXFYIHJNJLBTBDBWZE")
        XCTAssertTrue(decoder.isComplete)
        XCTAssertEqual(decoder.type, URType.account)
        let demo = try WatchKernel.importAccount(try XCTUnwrap(decoder.message))
        XCTAssertEqual(demo.fingerprint, "eb773a51")
        XCTAssertEqual(demo.firstAddress, "1FjQD5PnSP3KwypqMcH8VQQK8CoENzrvUo")
        XCTAssertEqual(demo.name, "App Review Demo")
    }

    func testDecoderIgnoresForeignFrames() {
        let decoder = URDecoder()
        XCTAssertFalse(decoder.receive("https://example.com"))
        XCTAssertFalse(decoder.receive("UR:BSV-PATHS/NOT-BYTEWORDS"))
        XCTAssertFalse(decoder.isComplete)
    }

    // MARK: Recovery phrase

    func testMnemonicRoundTripsAndIsValidated() throws {
        for size in [16, 20, 24, 28, 32] {
            let entropy = Data((0..<size).map { UInt8(($0 * 37 + size) & 0xff) })
            let words = try SeedKernel.mnemonic(entropy: entropy)
            XCTAssertEqual(words.count, size * 3 / 4)
            XCTAssertNil(SeedKernel.problem(mnemonic: words.joined(separator: " ")))
            XCTAssertEqual(try SeedKernel.entropy(mnemonic: words.joined(separator: " ")), entropy)
        }
        let twelve = try SeedKernel.mnemonic(entropy: Data(repeating: 1, count: 16))
        XCTAssertEqual(SeedKernel.problem(mnemonic: twelve.dropLast().joined(separator: " ")), .count)
        var swapped = twelve
        swapped.swapAt(0, 1)
        if swapped != twelve {
            XCTAssertEqual(SeedKernel.problem(mnemonic: swapped.joined(separator: " ")), .invalid, "checksum")
        }
        XCTAssertEqual(SeedKernel.wordList.count, 2048)
    }
}

/// Minimal transactions for tests.
enum TestTx {
    /// A one-input, one-output version-1 transaction paying `sats` to a P2PKH address.
    static func paying(address: String, sats: UInt64) throws -> Data {
        let hash = try XCTUnwrap(Base58.decodeCheck(address)).dropFirst()
        XCTAssertEqual(hash.count, 20)
        var tx = Data([1, 0, 0, 0, 1])
        tx.append(Data(repeating: 0x11, count: 32))
        tx.append(contentsOf: [0, 0, 0, 0, 0, 0xff, 0xff, 0xff, 0xff, 1])
        withUnsafeBytes(of: sats.littleEndian) { tx.append(contentsOf: $0) }
        tx.append(contentsOf: [25, 0x76, 0xa9, 0x14])
        tx.append(hash)
        tx.append(contentsOf: [0x88, 0xac, 0, 0, 0, 0])
        return tx
    }
}

enum Base58 {
    private static let alphabet = Array("123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz")

    /// Version byte and payload, without the four checksum bytes (not checked here).
    static func decodeCheck(_ text: String) -> Data? {
        var bytes: [UInt8] = []
        for ch in text {
            guard var carry = alphabet.firstIndex(of: ch) else { return nil }
            for i in bytes.indices.reversed() {
                carry += Int(bytes[i]) * 58
                bytes[i] = UInt8(carry & 0xff)
                carry >>= 8
            }
            while carry > 0 {
                bytes.insert(UInt8(carry & 0xff), at: 0)
                carry >>= 8
            }
        }
        let zeros = text.prefix { $0 == "1" }.count
        let full = [UInt8](repeating: 0, count: zeros) + bytes
        guard full.count > 4 else { return nil }
        return Data(full.dropLast(4))
    }
}
