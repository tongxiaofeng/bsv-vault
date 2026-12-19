import SwiftUI

enum Amount {
    /// "1.23456789" with the eight decimals always shown.
    static func bsv(_ sats: UInt64) -> String {
        let whole = sats / 100_000_000
        let frac = sats % 100_000_000
        let grouped = NumberFormatter.localizedString(from: NSNumber(value: whole), number: .decimal)
        return "\(grouped).\(String(format: "%08llu", frac))"
    }

    /// Parses a decimal BSV amount without going through floating point.
    static func sats(fromBSV text: String) -> UInt64? {
        let t = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "")
        let parts = t.split(separator: ".", omittingEmptySubsequences: false)
        guard !t.isEmpty, parts.count <= 2, let whole = UInt64(parts[0].isEmpty ? "0" : parts[0]) else { return nil }
        var frac = parts.count == 2 ? String(parts[1]) : ""
        guard frac.count <= 8, frac.allSatisfy(\.isNumber), whole <= 21_000_000 else { return nil }
        frac += String(repeating: "0", count: 8 - frac.count)
        return whole * 100_000_000 + (UInt64(frac) ?? 0)
    }
}

/// An address in groups of four characters, monospaced, for comparing by eye.
struct ChunkedAddress: View {
    let address: String
    var font: Font = .system(.title3, design: .monospaced)

    var body: some View {
        Text(chunks.joined(separator: " "))
            .font(font)
            .fontWeight(.medium)
            .multilineTextAlignment(.leading)
            .textSelection(.disabled)
            .accessibilityLabel(address)
    }

    private var chunks: [String] {
        stride(from: 0, to: address.count, by: 4).map { i in
            let start = address.index(address.startIndex, offsetBy: i)
            let end = address.index(start, offsetBy: 4, limitedBy: address.endIndex) ?? address.endIndex
            return String(address[start..<end])
        }
    }
}

struct AmountText: View {
    let sats: UInt64
    var font: Font = .system(.title2, design: .rounded)
    var body: some View {
        (Text(Amount.bsv(sats)).font(font).fontWeight(.semibold).monospacedDigit()
            + Text(" BSV").font(.footnote).foregroundColor(.secondary))
    }
}
