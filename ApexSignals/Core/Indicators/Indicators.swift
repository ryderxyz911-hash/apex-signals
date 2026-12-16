import Foundation

/// Pure-Swift indicator math. Phase 2 experts build on top of this.
enum Indicators {
    /// Exponential moving average aligned to the input (nil until enough data).
    static func ema(_ values: [Double], period: Int) -> [Double?] {
        guard period > 0, values.count >= period else { return Array(repeating: nil, count: values.count) }
        var out = [Double?](repeating: nil, count: values.count)
        let k = 2.0 / Double(period + 1)
        var prev = values[0..<period].reduce(0, +) / Double(period)
        out[period - 1] = prev
        for i in period..<values.count {
            prev = values[i] * k + prev * (1 - k)
            out[i] = prev
        }
        return out
    }

    static func sma(_ values: [Double], period: Int) -> [Double?] {
        guard period > 0, values.count >= period else { return Array(repeating: nil, count: values.count) }
        var out = [Double?](repeating: nil, count: values.count)
        var sum = values[0..<period].reduce(0, +)
        out[period - 1] = sum / Double(period)
        for i in period..<values.count {
            sum += values[i] - values[i - period]
            out[i] = sum / Double(period)
        }
        return out
    }

    /// Wilder's RSI.
    static func rsi(_ values: [Double], period: Int = 14) -> [Double?] {
        guard values.count > period else { return Array(repeating: nil, count: values.count) }
        var out = [Double?](repeating: nil, count: values.count)
        var gain = 0.0, loss = 0.0
        for i in 1...period {
            let d = values[i] - values[i - 1]
            if d >= 0 { gain += d } else { loss -= d }
        }
        gain /= Double(period); loss /= Double(period)
        out[period] = loss == 0 ? 100 : 100 - 100 / (1 + gain / loss)
        for i in (period + 1)..<values.count {
            let d = values[i] - values[i - 1]
            gain = (gain * Double(period - 1) + max(d, 0)) / Double(period)
            loss = (loss * Double(period - 1) + max(-d, 0)) / Double(period)
            out[i] = loss == 0 ? 100 : 100 - 100 / (1 + gain / loss)
        }
        return out
    }
}

/// Simple factual trend read used on the chart screen in Phase 1 (not a signal).
struct TrendSnapshot: Equatable, Sendable {
    enum Position: Equatable, Sendable { case above, below, unknown }
    var vsEMA20: Position
    var vsEMA50: Position
    var vsEMA200: Position
    var rsi: Double?

    static func make(close: Double?, ema20: Double?, ema50: Double?, ema200: Double?, rsi: Double?) -> TrendSnapshot {
        func pos(_ e: Double?) -> Position {
            guard let close, let e else { return .unknown }
            return close >= e ? .above : .below
        }
        return TrendSnapshot(vsEMA20: pos(ema20), vsEMA50: pos(ema50), vsEMA200: pos(ema200), rsi: rsi)
    }

    /// -3 ... +3 how many EMAs price is above/below.
    var alignment: Int {
        [vsEMA20, vsEMA50, vsEMA200].reduce(0) { $0 + ($1 == .above ? 1 : $1 == .below ? -1 : 0) }
    }
}
