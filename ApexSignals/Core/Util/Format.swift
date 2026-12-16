import Foundation

enum Format {
    /// Decimal places that make sense for a given price magnitude.
    static func decimals(for price: Double) -> Int {
        let p = abs(price)
        switch p {
        case 0: return 2
        case 1000...: return 2
        case 10..<1000: return 3
        case 1..<10: return 4
        case 0.01..<1: return 5
        case 0.0001..<0.01: return 7
        default: return 9
        }
    }

    static func price(_ value: Double) -> String {
        let d = decimals(for: value)
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.minimumFractionDigits = d
        f.maximumFractionDigits = d
        f.usesGroupingSeparator = true
        return f.string(from: NSNumber(value: value)) ?? String(format: "%.\(d)f", value)
    }

    static func percent(_ value: Double, signed: Bool = true) -> String {
        let s = String(format: "%.2f%%", value)
        return signed && value > 0 ? "+" + s : s
    }

    static func compact(_ value: Double) -> String {
        let v = abs(value)
        let sign = value < 0 ? "-" : ""
        switch v {
        case 1_000_000_000_000...: return sign + String(format: "%.2fT", v / 1_000_000_000_000)
        case 1_000_000_000...: return sign + String(format: "%.2fB", v / 1_000_000_000)
        case 1_000_000...: return sign + String(format: "%.2fM", v / 1_000_000)
        case 1_000...: return sign + String(format: "%.1fK", v / 1_000)
        default: return sign + String(format: "%.0f", v)
        }
    }

    /// Parses user-entered decimal text cleanly across both dot-decimal (US: `"66,400.50"`, `"1,000"`)
    /// and comma-decimal (EU: `"66400,50"`, `"0,0045"`, `"66.400,50"`) inputs.
    static func parseDecimal(_ raw: String, locale: Locale = .current) -> Double? {
        var cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "$", with: "")
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\u{00A0}", with: "")
            .replacingOccurrences(of: "\u{202F}", with: "")
        guard !cleaned.isEmpty else { return nil }

        let hasDot = cleaned.contains(".")
        let hasComma = cleaned.contains(",")

        if hasDot && hasComma {
            if let lastDot = cleaned.lastIndex(of: "."), let lastComma = cleaned.lastIndex(of: ",") {
                if lastComma > lastDot {
                    cleaned = cleaned.replacingOccurrences(of: ".", with: "")
                    cleaned = cleaned.replacingOccurrences(of: ",", with: ".")
                } else {
                    cleaned = cleaned.replacingOccurrences(of: ",", with: "")
                }
            }
        } else if hasComma {
            let commaCount = cleaned.filter { $0 == "," }.count
            if commaCount > 1 {
                guard isValidGrouping(cleaned, separator: ",") else { return nil }
                cleaned = cleaned.replacingOccurrences(of: ",", with: "")
            } else {
                let usesCommaDecimal = locale.decimalSeparator == ","
                if !usesCommaDecimal && isValidGrouping(cleaned, separator: ",") {
                    cleaned = cleaned.replacingOccurrences(of: ",", with: "")
                } else {
                    cleaned = cleaned.replacingOccurrences(of: ",", with: ".")
                }
            }
        } else if hasDot {
            let dotCount = cleaned.filter { $0 == "." }.count
            if dotCount > 1 {
                guard isValidGrouping(cleaned, separator: ".") else { return nil }
                cleaned = cleaned.replacingOccurrences(of: ".", with: "")
            }
        }

        guard isPlainDecimal(cleaned), let value = Double(cleaned), value.isFinite else {
            return nil
        }
        return value
    }

    private static func isValidGrouping(_ text: String, separator: Character) -> Bool {
        var body = text[...]
        if body.first == "+" || body.first == "-" {
            body = body.dropFirst()
        }
        let parts = body.split(separator: separator, omittingEmptySubsequences: false)
        guard parts.count >= 2, let first = parts.first else { return false }
        guard (1...3).contains(first.count),
              first.first != "0",
              first.allSatisfy({ ("0"..."9").contains($0) }) else {
            return false
        }
        return parts.dropFirst().allSatisfy { part in
            part.count == 3 && part.allSatisfy { ("0"..."9").contains($0) }
        }
    }

    private static func isPlainDecimal(_ text: String) -> Bool {
        var body = text[...]
        if body.first == "+" || body.first == "-" {
            body = body.dropFirst()
        }
        guard !body.isEmpty else { return false }
        var sawDigit = false
        var sawDot = false
        for ch in body {
            if ("0"..."9").contains(ch) {
                sawDigit = true
            } else if ch == "." && !sawDot {
                sawDot = true
            } else {
                return false
            }
        }
        return sawDigit
    }
}
