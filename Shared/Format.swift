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
    ///
    /// The decimal pad types the locale's decimal separator, so "1,5" (German, French,
    /// Russian ...) and "1٫5" (Arabic) mean the same as "1.5"; digits from other scripts
    /// are read as their values. More than one separator, grouping marks or more than
    /// eight decimals are refused rather than guessed at.
    static func sats(fromBSV text: String) -> UInt64? {
        var whole = "", frac = "", inFraction = false
        for ch in text.trimmingCharacters(in: .whitespacesAndNewlines) {
            if ch == "." || ch == "," || ch == "٫" {
                guard !inFraction else { return nil }
                inFraction = true
            } else if let digit = ch.wholeNumberValue, ch.isNumber, (0...9).contains(digit), ch.unicodeScalars.count == 1,
                      ch.unicodeScalars.first!.properties.numericType == .decimal {
                if inFraction { frac.append(String(digit)) } else { whole.append(String(digit)) }
            } else {
                return nil
            }
        }
        guard !(whole.isEmpty && frac.isEmpty), frac.count <= 8, whole.count <= 8,
              let w = UInt64(whole.isEmpty ? "0" : whole), w <= 21_000_000 else { return nil }
        frac += String(repeating: "0", count: 8 - frac.count)
        guard let f = UInt64(frac) else { return nil }
        return w * 100_000_000 + f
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
