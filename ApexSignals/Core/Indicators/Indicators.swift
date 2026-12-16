import Foundation

// MARK: - Indicator Data Types

struct MACDPoint: Equatable, Codable, Sendable {
    let macd: Double
    let signal: Double?
    let histogram: Double?
}

struct StochRSIPoint: Equatable, Codable, Sendable {
    /// 0 ... 100
    let k: Double
    /// 0 ... 100
    let d: Double?
}

struct ADXPoint: Equatable, Codable, Sendable {
    /// 0 ... 100
    let adx: Double
    /// 0 ... 100
    let plusDI: Double
    /// 0 ... 100
    let minusDI: Double
}

struct SupertrendPoint: Equatable, Codable, Sendable {
    let value: Double
    let isBullish: Bool
    let upperBand: Double
    let lowerBand: Double
}

struct BollingerPoint: Equatable, Codable, Sendable {
    let upper: Double
    let middle: Double
    let lower: Double
    /// (upper - lower) / middle
    let bandwidth: Double
    /// (price - lower) / (upper - lower)
    let percentB: Double
}

struct KeltnerPoint: Equatable, Codable, Sendable {
    let upper: Double
    let middle: Double
    let lower: Double
}

struct SqueezeSnapshot: Equatable, Codable, Sendable {
    let isSqueezing: Bool
    /// Consecutive bars currently in squeeze (or held right before firing).
    let barsInSqueeze: Int
    /// True if a multi-bar squeeze released within the last 3 bars.
    let justFired: Bool
    /// Positive = bullish momentum bias, negative = bearish momentum bias.
    let momentum: Double

    static let none = SqueezeSnapshot(isSqueezing: false, barsInSqueeze: 0, justFired: false, momentum: 0)
}

// MARK: - Pure-Swift Indicator Math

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

    /// Wilder's smoothed moving average (RMA), aligned to input.
    static func rma(_ values: [Double], period: Int) -> [Double?] {
        guard period > 0, values.count >= period else { return Array(repeating: nil, count: values.count) }
        var out = [Double?](repeating: nil, count: values.count)
        var prev = values[0..<period].reduce(0, +) / Double(period)
        out[period - 1] = prev
        let p = Double(period)
        for i in period..<values.count {
            prev = (prev * (p - 1.0) + values[i]) / p
            out[i] = prev
        }
        return out
    }

    /// Population standard deviation over a rolling window (matches TradingView Bollinger Bands).
    static func stdDev(_ values: [Double], period: Int) -> [Double?] {
        guard period > 0, values.count >= period else { return Array(repeating: nil, count: values.count) }
        var out = [Double?](repeating: nil, count: values.count)
        let p = Double(period)
        for i in (period - 1)..<values.count {
            let slice = values[(i - period + 1)...i]
            let mean = slice.reduce(0, +) / p
            let variance = slice.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / p
            out[i] = sqrt(max(0, variance))
        }
        return out
    }

    /// Wilder's RSI.
    static func rsi(_ values: [Double], period: Int = 14) -> [Double?] {
        guard period > 0, values.count > period else { return Array(repeating: nil, count: values.count) }
        var out = [Double?](repeating: nil, count: values.count)
        var gain = 0.0, loss = 0.0
        for i in 1...period {
            let d = values[i] - values[i - 1]
            if d >= 0 { gain += d } else { loss -= d }
        }
        gain /= Double(period); loss /= Double(period)
        out[period] = loss == 0 ? (gain == 0 ? 50 : 100) : 100 - 100 / (1 + gain / loss)
        for i in (period + 1)..<values.count {
            let d = values[i] - values[i - 1]
            gain = (gain * Double(period - 1) + max(d, 0)) / Double(period)
            loss = (loss * Double(period - 1) + max(-d, 0)) / Double(period)
            out[i] = loss == 0 ? (gain == 0 ? 50 : 100) : 100 - 100 / (1 + gain / loss)
        }
        return out
    }

    /// MACD (12, 26, 9 by default).
    static func macd(_ values: [Double], fast: Int = 12, slow: Int = 26, signal: Int = 9) -> [MACDPoint?] {
        let n = values.count
        guard fast > 0, slow > fast, signal > 0, n >= slow else {
            return Array(repeating: nil, count: n)
        }
        let fastEMA = ema(values, period: fast)
        let slowEMA = ema(values, period: slow)
        var macdLine = [Double?](repeating: nil, count: n)
        var validIndices: [Int] = []
        var validValues: [Double] = []
        for i in 0..<n {
            if let f = fastEMA[i], let s = slowEMA[i] {
                let m = f - s
                macdLine[i] = m
                validIndices.append(i)
                validValues.append(m)
            }
        }
        let signalOnValid = ema(validValues, period: signal)
        var out = [MACDPoint?](repeating: nil, count: n)
        for (pos, idx) in validIndices.enumerated() {
            let m = validValues[pos]
            let sig = signalOnValid[pos]
            let hist = sig.map { m - $0 }
            out[idx] = MACDPoint(macd: m, signal: sig, histogram: hist)
        }
        return out
    }

    /// Stochastic RSI (0...100).
    static func stochRSI(_ values: [Double],
                         rsiPeriod: Int = 14,
                         stochPeriod: Int = 14,
                         kSmooth: Int = 3,
                         dSmooth: Int = 3) -> [StochRSIPoint?] {
        let n = values.count
        let rsiValues = rsi(values, period: rsiPeriod)
        var validIndices: [Int] = []
        var validRSI: [Double] = []
        for i in 0..<n {
            if let v = rsiValues[i] {
                validIndices.append(i)
                validRSI.append(v)
            }
        }
        guard validRSI.count >= stochPeriod else { return Array(repeating: nil, count: n) }

        var rawK: [Double] = []
        var rawIndices: [Int] = []
        for i in (stochPeriod - 1)..<validRSI.count {
            let window = validRSI[(i - stochPeriod + 1)...i]
            let lo = window.min() ?? 0
            let hi = window.max() ?? 100
            let span = hi - lo
            let k: Double
            if span > 1e-12 {
                k = (validRSI[i] - lo) / span * 100.0
            } else if validRSI[i] >= 70 {
                k = 100.0
            } else if validRSI[i] <= 30 {
                k = 0.0
            } else {
                k = 50.0
            }
            rawK.append(max(0, min(100, k)))
            rawIndices.append(validIndices[i])
        }

        let kLineOpt = sma(rawK, period: max(1, kSmooth))
        var kVals: [Double] = []
        var kIndices: [Int] = []
        for (pos, optK) in kLineOpt.enumerated() {
            if let kv = optK {
                kVals.append(kv)
                kIndices.append(rawIndices[pos])
            }
        }
        let dLineOpt = sma(kVals, period: max(1, dSmooth))

        var out = [StochRSIPoint?](repeating: nil, count: n)
        for (pos, idx) in kIndices.enumerated() {
            out[idx] = StochRSIPoint(k: kVals[pos], d: dLineOpt[pos])
        }
        return out
    }

    // MARK: - Volatility & Trend

    static func trueRange(_ candles: [Candle]) -> [Double] {
        guard !candles.isEmpty else { return [] }
        var out = [Double](repeating: 0, count: candles.count)
        out[0] = max(0, candles[0].high - candles[0].low)
        for i in 1..<candles.count {
            let prevClose = candles[i - 1].close
            let hl = candles[i].high - candles[i].low
            let hc = abs(candles[i].high - prevClose)
            let lc = abs(candles[i].low - prevClose)
            out[i] = max(hl, hc, lc)
        }
        return out
    }

    /// Wilder's Average True Range.
    static func atr(_ candles: [Candle], period: Int = 14) -> [Double?] {
        rma(trueRange(candles), period: period)
    }

    /// Wilder's ADX, +DI, -DI.
    static func adx(_ candles: [Candle], period: Int = 14) -> [ADXPoint?] {
        let n = candles.count
        guard period > 0, n >= period * 2 else { return Array(repeating: nil, count: n) }

        var tr = [Double](repeating: 0, count: n)
        var plusDM = [Double](repeating: 0, count: n)
        var minusDM = [Double](repeating: 0, count: n)
        tr[0] = max(0, candles[0].high - candles[0].low)

        for i in 1..<n {
            let upMove = candles[i].high - candles[i - 1].high
            let downMove = candles[i - 1].low - candles[i].low
            plusDM[i] = (upMove > downMove && upMove > 0) ? upMove : 0
            minusDM[i] = (downMove > upMove && downMove > 0) ? downMove : 0
            let prevClose = candles[i - 1].close
            tr[i] = max(candles[i].high - candles[i].low,
                        abs(candles[i].high - prevClose),
                        abs(candles[i].low - prevClose))
        }

        // Seed sums across bars 1...period (standard Wilder initialization).
        var smoothTR = tr[1...period].reduce(0, +)
        var smoothPlus = plusDM[1...period].reduce(0, +)
        var smoothMinus = minusDM[1...period].reduce(0, +)

        var dxValues: [Double] = []
        var plusDIs: [Double] = []
        var minusDIs: [Double] = []
        var dxIndices: [Int] = []

        func recordDX(at idx: Int) {
            let pDI = smoothTR > 1e-12 ? 100.0 * smoothPlus / smoothTR : 0
            let mDI = smoothTR > 1e-12 ? 100.0 * smoothMinus / smoothTR : 0
            let denom = pDI + mDI
            let dx = denom > 1e-12 ? 100.0 * abs(pDI - mDI) / denom : 0
            dxValues.append(dx)
            plusDIs.append(pDI)
            minusDIs.append(mDI)
            dxIndices.append(idx)
        }

        recordDX(at: period)
        let p = Double(period)
        for i in (period + 1)..<n {
            smoothTR = smoothTR - (smoothTR / p) + tr[i]
            smoothPlus = smoothPlus - (smoothPlus / p) + plusDM[i]
            smoothMinus = smoothMinus - (smoothMinus / p) + minusDM[i]
            recordDX(at: i)
        }

        guard dxValues.count >= period else { return Array(repeating: nil, count: n) }
        var out = [ADXPoint?](repeating: nil, count: n)
        var adxVal = dxValues[0..<period].reduce(0, +) / p
        out[dxIndices[period - 1]] = ADXPoint(adx: adxVal, plusDI: plusDIs[period - 1], minusDI: minusDIs[period - 1])
        for k in period..<dxValues.count {
            adxVal = (adxVal * (p - 1.0) + dxValues[k]) / p
            out[dxIndices[k]] = ADXPoint(adx: adxVal, plusDI: plusDIs[k], minusDI: minusDIs[k])
        }
        return out
    }

    /// Standard Supertrend (period 10, multiplier 3.0).
    static func supertrend(_ candles: [Candle], period: Int = 10, multiplier: Double = 3.0) -> [SupertrendPoint?] {
        let n = candles.count
        let atrSeries = atr(candles, period: period)
        var out = [SupertrendPoint?](repeating: nil, count: n)

        var prevFinalUpper: Double?
        var prevFinalLower: Double?
        var prevBullish = true

        for i in 0..<n {
            guard let a = atrSeries[i] else { continue }
            let hl2 = (candles[i].high + candles[i].low) * 0.5
            let basicUpper = hl2 + multiplier * a
            let basicLower = hl2 - multiplier * a

            let finalUpper: Double
            let finalLower: Double
            if let pUpper = prevFinalUpper, let pLower = prevFinalLower, i > 0 {
                let prevClose = candles[i - 1].close
                finalUpper = (basicUpper < pUpper || prevClose > pUpper) ? basicUpper : pUpper
                finalLower = (basicLower > pLower || prevClose < pLower) ? basicLower : pLower
            } else {
                finalUpper = basicUpper
                finalLower = basicLower
            }

            let isBullish: Bool
            if let pUpper = prevFinalUpper, let pLower = prevFinalLower {
                if !prevBullish && candles[i].close > pUpper {
                    isBullish = true
                } else if prevBullish && candles[i].close < pLower {
                    isBullish = false
                } else {
                    isBullish = prevBullish
                }
            } else {
                isBullish = candles[i].close >= hl2
            }

            let value = isBullish ? finalLower : finalUpper
            out[i] = SupertrendPoint(value: value, isBullish: isBullish, upperBand: finalUpper, lowerBand: finalLower)
            prevFinalUpper = finalUpper
            prevFinalLower = finalLower
            prevBullish = isBullish
        }
        return out
    }

    /// Bollinger Bands (20, 2.0 by default).
    static func bollingerBands(_ values: [Double], period: Int = 20, multiplier: Double = 2.0) -> [BollingerPoint?] {
        let n = values.count
        let mid = sma(values, period: period)
        let sd = stdDev(values, period: period)
        var out = [BollingerPoint?](repeating: nil, count: n)
        for i in 0..<n {
            guard let m = mid[i], let s = sd[i] else { continue }
            let upper = m + multiplier * s
            let lower = m - multiplier * s
            let width = m > 1e-12 ? (upper - lower) / m : 0
            let span = upper - lower
            let pctB = span > 1e-12 ? (values[i] - lower) / span : 0.5
            out[i] = BollingerPoint(upper: upper, middle: m, lower: lower, bandwidth: width, percentB: pctB)
        }
        return out
    }

    /// Keltner Channels (EMA 20 ± 1.5 × ATR 20).
    static func keltnerChannels(_ candles: [Candle],
                                emaPeriod: Int = 20,
                                atrPeriod: Int = 20,
                                multiplier: Double = 1.5) -> [KeltnerPoint?] {
        let n = candles.count
        let closes = candles.map(\.close)
        let mid = ema(closes, period: emaPeriod)
        let atrSeries = atr(candles, period: atrPeriod)
        var out = [KeltnerPoint?](repeating: nil, count: n)
        for i in 0..<n {
            guard let m = mid[i], let a = atrSeries[i] else { continue }
            out[i] = KeltnerPoint(upper: m + multiplier * a, middle: m, lower: m - multiplier * a)
        }
        return out
    }

    /// TTM-style Bollinger-inside-Keltner volatility squeeze state & breakout direction.
    static func squeeze(_ candles: [Candle],
                        bb: [BollingerPoint?],
                        kc: [KeltnerPoint?],
                        momentumPeriod: Int = 20) -> SqueezeSnapshot {
        let n = candles.count
        guard n >= momentumPeriod else { return .none }

        var flags = [Bool](repeating: false, count: n)
        for i in 0..<n {
            if let b = bb[i], let k = kc[i] {
                flags[i] = b.lower > k.lower && b.upper < k.upper
            }
        }

        // Current squeeze count
        var barsInSqueeze = 0
        var i = n - 1
        while i >= 0 && flags[i] {
            barsInSqueeze += 1
            i -= 1
        }
        let isSqueezing = flags[n - 1]

        // Check whether a >=3-bar squeeze released within the last 3 bars.
        var justFired = false
        var releasedBars = 0
        if !isSqueezing {
            for releaseIdx in max(1, n - 3)..<n {
                if !flags[releaseIdx] && flags[releaseIdx - 1] {
                    var count = 0
                    var j = releaseIdx - 1
                    while j >= 0 && flags[j] { count += 1; j -= 1 }
                    if count >= 3 {
                        justFired = true
                        releasedBars = count
                        break
                    }
                }
            }
        }

        // Momentum oscillator relative to Donchian/SMA midline (normalized by ATR or price).
        let window = candles[(n - momentumPeriod)..<n]
        let hh = window.map(\.high).max() ?? candles[n - 1].close
        let ll = window.map(\.low).min() ?? candles[n - 1].close
        let smaClose = window.map(\.close).reduce(0, +) / Double(momentumPeriod)
        let midline = ((hh + ll) * 0.5 + smaClose) * 0.5
        let scale = max(hh - ll, candles[n - 1].close * 0.001)
        let momentum = (candles[n - 1].close - midline) / scale

        return SqueezeSnapshot(
            isSqueezing: isSqueezing,
            barsInSqueeze: isSqueezing ? barsInSqueeze : releasedBars,
            justFired: justFired,
            momentum: momentum
        )
    }

    // MARK: - Volume & Order Flow

    /// Session VWAP resetting at UTC midnight (or rolling from start if all bars are on one UTC day).
    static func vwap(_ candles: [Candle]) -> [Double?] {
        guard !candles.isEmpty else { return [] }
        var out = [Double?](repeating: nil, count: candles.count)
        var cumPV = 0.0
        var cumVol = 0.0
        var currentDay: Int64?

        for (i, c) in candles.enumerated() {
            let day = Int64(floor(c.time.timeIntervalSince1970 / 86_400.0))
            if let cur = currentDay, cur != day {
                cumPV = 0
                cumVol = 0
            }
            currentDay = day
            let typical = (c.high + c.low + c.close) / 3.0
            cumPV += typical * c.volume
            cumVol += c.volume
            out[i] = cumVol > 1e-12 ? cumPV / cumVol : typical
        }
        return out
    }

    /// On-Balance Volume.
    static func obv(_ candles: [Candle]) -> [Double] {
        guard !candles.isEmpty else { return [] }
        var out = [Double](repeating: 0, count: candles.count)
        var running = 0.0
        for i in 1..<candles.count {
            if candles[i].close > candles[i - 1].close {
                running += candles[i].volume
            } else if candles[i].close < candles[i - 1].close {
                running -= candles[i].volume
            }
            out[i] = running
        }
        return out
    }

    /// Cumulative Volume Delta approximation from OHLCV candles:
    /// barDelta = volume * (2*close - high - low) / (high - low).
    static func cvd(_ candles: [Candle]) -> [Double] {
        guard !candles.isEmpty else { return [] }
        var out = [Double](repeating: 0, count: candles.count)
        var running = 0.0
        for (i, c) in candles.enumerated() {
            let span = c.high - c.low
            let barDelta: Double
            if span > 1e-12 {
                let pressure = (2.0 * c.close - c.high - c.low) / span // -1 ... +1
                barDelta = c.volume * pressure
            } else {
                barDelta = c.close >= c.open ? c.volume * 0.25 : -c.volume * 0.25
            }
            running += barDelta
            out[i] = running
        }
        return out
    }

    /// Volume divided by its rolling SMA (values > 1.8 indicate a volume spike).
    static func volumeRatio(_ candles: [Candle], period: Int = 20) -> [Double?] {
        let vols = candles.map(\.volume)
        let avg = sma(vols, period: period)
        return zip(vols, avg).map { v, a in
            guard let a, a > 1e-12 else { return nil }
            return v / a
        }
    }
}

/// Simple factual trend read used on the chart screen.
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
