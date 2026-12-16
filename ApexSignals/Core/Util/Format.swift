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

    /// Parses user-entered decimal text cleanly across dot-decimal (US: `"66,400.50"`, `"1,000"`),
    /// comma-decimal (EU: `"66400,50"`, `"0,0045"`, `"66.400,50"`), and space-grouped
    /// (`"66 400,50"`, `"66\u{202F}400,50"`, `"1 000 000"`) inputs while strictly rejecting
    /// malformed grouping, dangling separators, internal currency symbols, or non-finite values.
    static func parseDecimal(_ raw: String, locale: Locale = .current) -> Double? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }

        // Allow optional leading sign and optional leading currency '$' (e.g. "$1,500.25", "-$1,000.25", "$-500")
        var sign = ""
        if cleaned.first == "+" || cleaned.first == "-" {
            sign = String(cleaned.removeFirst())
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if cleaned.first == "$" {
            cleaned.removeFirst()
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
            if sign.isEmpty && (cleaned.first == "+" || cleaned.first == "-") {
                sign = String(cleaned.removeFirst())
                cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        guard !cleaned.isEmpty,
              !cleaned.contains("$"),
              cleaned.first != "+",
              cleaned.first != "-" else {
            return nil
        }

        let normalizedSpaces = cleaned
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\u{202F}", with: " ")

        if normalizedSpaces.contains(" ") {
            // Space / NBSP / NNBSP thousands grouping (e.g. fr_FR "66 400,50" or "1 000 000")
            let hasComma = normalizedSpaces.contains(",")
            let hasDot = normalizedSpaces.contains(".")
            guard !(hasComma && hasDot) else { return nil }
            if let sep: Character = hasComma ? "," : (hasDot ? "." : nil) {
                let pieces = normalizedSpaces.split(separator: sep, omittingEmptySubsequences: false)
                guard pieces.count == 2,
                      isValidGrouping(String(pieces[0]), separator: " "),
                      !pieces[1].isEmpty,
                      pieces[1].allSatisfy(isASCIIDigit) else {
                    return nil
                }
                cleaned = pieces[0].replacingOccurrences(of: " ", with: "") + "." + String(pieces[1])
            } else {
                guard isValidGrouping(normalizedSpaces, separator: " ") else { return nil }
                cleaned = normalizedSpaces.replacingOccurrences(of: " ", with: "")
            }
        } else {
            let hasDot = cleaned.contains(".")
            let hasComma = cleaned.contains(",")

            if hasDot && hasComma {
                guard let lastDot = cleaned.lastIndex(of: "."), let lastComma = cleaned.lastIndex(of: ",") else {
                    return nil
                }
                if lastComma > lastDot {
                    // EU thousands '.' + decimal ',' (e.g. "66.400,50")
                    let intPart = String(cleaned[..<lastComma])
                    let fracPart = String(cleaned[cleaned.index(after: lastComma)...])
                    guard !intPart.contains(","),
                          isValidGrouping(intPart, separator: "."),
                          !fracPart.isEmpty,
                          fracPart.allSatisfy(isASCIIDigit) else {
                        return nil
                    }
                    cleaned = intPart.replacingOccurrences(of: ".", with: "") + "." + fracPart
                } else {
                    // US thousands ',' + decimal '.' (e.g. "66,400.50")
                    let intPart = String(cleaned[..<lastDot])
                    let fracPart = String(cleaned[cleaned.index(after: lastDot)...])
                    guard !intPart.contains("."),
                          isValidGrouping(intPart, separator: ","),
                          !fracPart.isEmpty,
                          fracPart.allSatisfy(isASCIIDigit) else {
                        return nil
                    }
                    cleaned = intPart.replacingOccurrences(of: ",", with: "") + "." + fracPart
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
                        let parts = cleaned.split(separator: ",", omittingEmptySubsequences: false)
                        guard parts.count == 2,
                              !parts[0].isEmpty,
                              !parts[1].isEmpty,
                              parts[0].allSatisfy(isASCIIDigit),
                              parts[1].allSatisfy(isASCIIDigit) else {
                            return nil
                        }
                        cleaned = "\(parts[0]).\(parts[1])"
                    }
                }
            } else if hasDot {
                let dotCount = cleaned.filter { $0 == "." }.count
                if dotCount > 1 {
                    guard isValidGrouping(cleaned, separator: ".") else { return nil }
                    cleaned = cleaned.replacingOccurrences(of: ".", with: "")
                } else {
                    let parts = cleaned.split(separator: ".", omittingEmptySubsequences: false)
                    guard parts.count == 2,
                          !parts[0].isEmpty,
                          !parts[1].isEmpty,
                          parts[0].allSatisfy(isASCIIDigit),
                          parts[1].allSatisfy(isASCIIDigit) else {
                        return nil
                    }
                }
            }
        }

        let candidate = sign + cleaned
        guard isPlainDecimal(candidate), let value = Double(candidate), value.isFinite else {
            return nil
        }
        return value
    }

    private static func isASCIIDigit(_ ch: Character) -> Bool {
        guard let ascii = ch.asciiValue else { return false }
        return ascii >= 48 && ascii <= 57
    }

    private static func isValidGrouping(_ text: String, separator: Character) -> Bool {
        let parts = text.split(separator: separator, omittingEmptySubsequences: false)
        guard parts.count >= 2, let first = parts.first else { return false }
        guard (1...3).contains(first.count),
              first.first != "0",
              first.allSatisfy(isASCIIDigit) else {
            return false
        }
        return parts.dropFirst().allSatisfy { part in
            part.count == 3 && part.allSatisfy(isASCIIDigit)
        }
    }

    private static func isPlainDecimal(_ text: String) -> Bool {
        var body = text[...]
        if body.first == "+" || body.first == "-" {
            body = body.dropFirst()
        }
        guard !body.isEmpty else { return false }
        let parts = body.split(separator: ".", omittingEmptySubsequences: false)
        switch parts.count {
        case 1:
            return !parts[0].isEmpty && parts[0].allSatisfy(isASCIIDigit)
        case 2:
            return !parts[0].isEmpty
                && !parts[1].isEmpty
                && parts[0].allSatisfy(isASCIIDigit)
                && parts[1].allSatisfy(isASCIIDigit)
        default:
            return false
        }
    }
}
