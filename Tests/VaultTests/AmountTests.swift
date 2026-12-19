import XCTest
@testable import Vault

final class AmountTests: XCTestCase {
    func testParsesDotDecimals() {
        XCTAssertEqual(Amount.sats(fromBSV: "1"), 100_000_000)
        XCTAssertEqual(Amount.sats(fromBSV: "1.5"), 150_000_000)
        XCTAssertEqual(Amount.sats(fromBSV: "0.00000001"), 1)
        XCTAssertEqual(Amount.sats(fromBSV: ".5"), 50_000_000)
        XCTAssertEqual(Amount.sats(fromBSV: "2."), 200_000_000)
        XCTAssertEqual(Amount.sats(fromBSV: "  3.25 \n"), 325_000_000)
        XCTAssertEqual(Amount.sats(fromBSV: "21000000"), 2_100_000_000_000_000)
    }

    /// The decimal pad types the locale's separator: a comma must never be dropped,
    /// which would turn 1,5 BSV into 15 BSV.
    func testParsesLocaleDecimalSeparators() {
        XCTAssertEqual(Amount.sats(fromBSV: "1,5"), 150_000_000)
        XCTAssertEqual(Amount.sats(fromBSV: "0,00000001"), 1)
        XCTAssertEqual(Amount.sats(fromBSV: "1٫5"), 150_000_000)
        XCTAssertEqual(Amount.sats(fromBSV: "١٫٥"), 150_000_000, "Arabic-Indic digits")
    }

    func testRefusesAmbiguousOrInvalidInput() {
        for text in ["", " ", ".", ",", "1.000.000", "1,000.5", "1.5.0", "abc", "1e3", "-1", "+1",
                     "0.000000001", "21000001", "999999999", "1 000", "½", "1.2a"] {
            XCTAssertNil(Amount.sats(fromBSV: text), "should refuse \(text.debugDescription)")
        }
    }

    func testFormatsWithEightDecimals() {
        XCTAssertTrue(Amount.bsv(1).hasSuffix(".00000001"))
        XCTAssertTrue(Amount.bsv(150_000_000).hasSuffix(".50000000"))
        XCTAssertTrue(Amount.bsv(0).hasPrefix("0."))
    }

    func testFormattingRoundTrips() {
        for sats: UInt64 in [0, 1, 99, 100_000_000, 123_456_789, 2_100_000_000_000_000] {
            let text = Amount.bsv(sats).replacingOccurrences(of: Locale.current.groupingSeparator ?? ",", with: "")
            XCTAssertEqual(Amount.sats(fromBSV: text), sats, text)
        }
    }
}

final class DepositPlannerTests: XCTestCase {
    func testAddressCountRoundsUp() throws {
        XCTAssertEqual(try DepositPlanner.addressCount(total: 10, cap: 10), 1)
        XCTAssertEqual(try DepositPlanner.addressCount(total: 11, cap: 10), 2)
        XCTAssertEqual(try DepositPlanner.addressCount(total: 2_000, cap: 10), 200)
    }

    func testAddressCountRefusesNonsense() {
        XCTAssertThrowsError(try DepositPlanner.addressCount(total: 0, cap: 10))
        XCTAssertThrowsError(try DepositPlanner.addressCount(total: 10, cap: 0))
        XCTAssertThrowsError(try DepositPlanner.addressCount(total: 2_001, cap: 10), "over the 200-address limit")
    }

    func testSuggestedRangeNeverExceedsCap() {
        let r = DepositPlanner.suggestedRange(total: 1_000, cap: 300, count: 4)
        XCTAssertLessThanOrEqual(r.upperBound, 300)
        XCTAssertLessThanOrEqual(r.lowerBound, r.upperBound)
    }
}
