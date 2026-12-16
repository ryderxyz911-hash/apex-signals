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
}
