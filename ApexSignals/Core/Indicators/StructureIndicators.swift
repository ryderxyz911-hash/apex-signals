import Foundation

// MARK: - Smart Money Concepts (SMC) & Price Action Models

enum MarketDirection: String, Codable, Sendable {
    case bullish, bearish
}

struct SwingPoint: Equatable, Codable, Sendable {
    let index: Int
    let price: Double
    let time: Date
    let isHigh: Bool
}

struct SupportResistanceZone: Equatable, Codable, Sendable {
    let price: Double
    let low: Double
    let high: Double
    let touches: Int
    let isResistance: Bool
}

struct StructureEvent: Equatable, Codable, Sendable {
    enum Kind: String, Codable, Sendable {
        case bos = "BOS"
        case choch = "CHoCH"
    }
    let kind: Kind
    let direction: MarketDirection
    let index: Int
    let brokenLevel: Double
    let closePrice: Double
}

struct OrderBlock: Equatable, Codable, Sendable {
    let direction: MarketDirection
    let index: Int
    let low: Double
    let high: Double
    let mitigated: Bool

    var midpoint: Double { (low + high) * 0.5 }
}

struct FairValueGap: Equatable, Codable, Sendable {
    let direction: MarketDirection
    let index: Int
    let low: Double
    let high: Double
    let mitigated: Bool

    var midpoint: Double { (low + high) * 0.5 }
}

struct LiquiditySweep: Equatable, Codable, Sendable {
    /// `.bullish` = sell-side liquidity swept (wick below swing low, closed back above).
    /// `.bearish` = buy-side liquidity swept (wick above swing high, closed back below).
    let direction: MarketDirection
    let index: Int
    let sweptLevel: Double
    let extreme: Double
    let close: Double
}

enum CandlestickPatternKind: String, Codable, Sendable {
    case bullishEngulfing = "Bullish Engulfing"
    case bearishEngulfing = "Bearish Engulfing"
    case hammer = "Hammer"
    case shootingStar = "Shooting Star"
    case morningStar = "Morning Star"
    case eveningStar = "Evening Star"
    case doji = "Doji"
}

struct CandlestickPattern: Equatable, Codable, Sendable {
    let kind: CandlestickPatternKind
    let direction: MarketDirection?
    let index: Int
}

enum DivergenceKind: String, Codable, Sendable {
    case regularBullish = "Bullish Divergence"
    case regularBearish = "Bearish Divergence"
    case hiddenBullish = "Hidden Bullish Divergence"
    case hiddenBearish = "Hidden Bearish Divergence"

    var direction: MarketDirection {
        switch self {
        case .regularBullish, .hiddenBullish: return .bullish
        case .regularBearish, .hiddenBearish: return .bearish
        }
    }
}

struct DivergenceSignal: Equatable, Codable, Sendable {
    let kind: DivergenceKind
    let startIndex: Int
    let endIndex: Int
    /// Relative strength 0...1 based on RSI spread.
    let strength: Double
}

// MARK: - Structure & Pattern Detection

enum StructureIndicators {
    /// Confirmed fractal swing highs & lows using `left` and `right` surrounding bars.
    static func swings(_ candles: [Candle], left: Int = 3, right: Int = 3) -> [SwingPoint] {
        let n = candles.count
        guard left > 0, right > 0, n > left + right else { return [] }
        var out: [SwingPoint] = []
        for i in left..<(n - right) {
            let h = candles[i].high
            let l = candles[i].low
            var isHigh = true
            var isLow = true
            for j in (i - left)..<i {
                if candles[j].high > h { isHigh = false }
                if candles[j].low < l { isLow = false }
                if !isHigh && !isLow { break }
            }
            if isHigh || isLow {
                for j in (i + 1)...(i + right) {
                    if candles[j].high >= h { isHigh = false }
                    if candles[j].low <= l { isLow = false }
                    if !isHigh && !isLow { break }
                }
            }
            if isHigh {
                out.append(SwingPoint(index: i, price: h, time: candles[i].time, isHigh: true))
            }
            if isLow {
                out.append(SwingPoint(index: i, price: l, time: candles[i].time, isHigh: false))
            }
        }
        return out
    }

    /// Clusters swing highs & lows within `0.65 * ATR` into Support & Resistance zones.
    static func supportResistance(_ candles: [Candle], swings: [SwingPoint], atr: Double) -> [SupportResistanceZone] {
        guard let lastClose = candles.last?.close, !swings.isEmpty else { return [] }
        let tol = max(atr * 0.65, lastClose * 0.0025)
        let recentSwings = swings.suffix(40)
        var clusters: [(sum: Double, low: Double, high: Double, count: Int)] = []

        for s in recentSwings {
            if let idx = clusters.firstIndex(where: { abs(($0.sum / Double($0.count)) - s.price) <= tol }) {
                clusters[idx].sum += s.price
                clusters[idx].low = min(clusters[idx].low, s.price)
                clusters[idx].high = max(clusters[idx].high, s.price)
                clusters[idx].count += 1
            } else {
                clusters.append((sum: s.price, low: s.price, high: s.price, count: 1))
            }
        }

        return clusters.map { c in
            let mean = c.sum / Double(c.count)
            return SupportResistanceZone(
                price: mean,
                low: c.low,
                high: c.high,
                touches: c.count,
                isResistance: mean > lastClose
            )
        }
        .sorted { abs($0.price - lastClose) < abs($1.price - lastClose) }
    }

    /// Detects Break of Structure (BOS) and Change of Character (CHoCH) across candle history.
    static func structureEvents(_ candles: [Candle], swings: [SwingPoint]) -> (bias: MarketDirection?, events: [StructureEvent]) {
        guard candles.count >= 10, !swings.isEmpty else { return (nil, []) }
        var swingsByConfirmIdx: [Int: [SwingPoint]] = [:]
        // A swing with right=3 is confirmed 3 bars after its index.
        let confirmLag = 3
        for s in swings {
            let confirmAt = min(candles.count - 1, s.index + confirmLag)
            swingsByConfirmIdx[confirmAt, default: []].append(s)
        }

        var lastSwingHigh: SwingPoint?
        var lastSwingLow: SwingPoint?
        var brokenHighIdx: Int?
        var brokenLowIdx: Int?
        var bias: MarketDirection?
        var events: [StructureEvent] = []

        for i in 0..<candles.count {
            if let confirmed = swingsByConfirmIdx[i] {
                for s in confirmed {
                    if s.isHigh { lastSwingHigh = s } else { lastSwingLow = s }
                }
            }
            let close = candles[i].close
            if let sh = lastSwingHigh, brokenHighIdx != sh.index, close > sh.price {
                let kind: StructureEvent.Kind = (bias == .bearish) ? .choch : .bos
                events.append(StructureEvent(kind: kind, direction: .bullish, index: i, brokenLevel: sh.price, closePrice: close))
                bias = .bullish
                brokenHighIdx = sh.index
            }
            if let sl = lastSwingLow, brokenLowIdx != sl.index, close < sl.price {
                let kind: StructureEvent.Kind = (bias == .bullish) ? .choch : .bos
                events.append(StructureEvent(kind: kind, direction: .bearish, index: i, brokenLevel: sl.price, closePrice: close))
                bias = .bearish
                brokenLowIdx = sl.index
            }
        }
        return (bias, Array(events.suffix(12)))
    }

    /// Detects institutional Order Blocks: last opposite candle prior to an impulse displacement (> 1.4x ATR).
    static func orderBlocks(_ candles: [Candle], atr: [Double?]) -> [OrderBlock] {
        let n = candles.count
        guard n >= 10 else { return [] }
        let start = max(2, n - 80)
        var blocks: [OrderBlock] = []

        for i in start..<(n - 1) {
            guard let a = atr[i], a > 1e-12 else { continue }
            let c = candles[i]
            let body = abs(c.close - c.open)
            let prev = candles[i - 1]
            let next = candles[i + 1]

            // Bullish displacement: strong green candle or 2-bar surge following a bearish candle.
            let bullMove = (c.close - c.open) + max(0, next.close - next.open) * 0.5
            if !prev.isBullish && c.isBullish && body >= a * 1.15 && bullMove >= a * 1.45 {
                let obLow = prev.low
                let obHigh = max(prev.open, prev.high)
                let mitigated = candles[(i + 1)..<n].contains { $0.close < obLow }
                blocks.append(OrderBlock(direction: .bullish, index: i - 1, low: obLow, high: obHigh, mitigated: mitigated))
            }

            // Bearish displacement: strong red candle following a bullish candle.
            let bearMove = (c.open - c.close) + max(0, next.open - next.close) * 0.5
            if prev.isBullish && !c.isBullish && body >= a * 1.15 && bearMove >= a * 1.45 {
                let obLow = min(prev.open, prev.low)
                let obHigh = prev.high
                let mitigated = candles[(i + 1)..<n].contains { $0.close > obHigh }
                blocks.append(OrderBlock(direction: .bearish, index: i - 1, low: obLow, high: obHigh, mitigated: mitigated))
            }
        }
        return Array(blocks.suffix(10))
    }

    /// Detects 3-candle Fair Value Gaps (imbalances) at least 0.25× ATR wide.
    static func fairValueGaps(_ candles: [Candle], atr: [Double?]) -> [FairValueGap] {
        let n = candles.count
        guard n >= 5 else { return [] }
        let start = max(2, n - 80)
        var gaps: [FairValueGap] = []

        for i in start..<n {
            guard let a = atr[i], a > 1e-12 else { continue }
            let minGap = a * 0.25
            let c0 = candles[i - 2]
            let c2 = candles[i]

            if c2.low > c0.high && (c2.low - c0.high) >= minGap {
                let lo = c0.high, hi = c2.low
                let fillThresh = lo + (hi - lo) * 0.25
                let mitigated = (i + 1 < n) && candles[(i + 1)..<n].contains { $0.low <= fillThresh }
                gaps.append(FairValueGap(direction: .bullish, index: i - 1, low: lo, high: hi, mitigated: mitigated))
            } else if c2.high < c0.low && (c0.low - c2.high) >= minGap {
                let lo = c2.high, hi = c0.low
                let fillThresh = hi - (hi - lo) * 0.25
                let mitigated = (i + 1 < n) && candles[(i + 1)..<n].contains { $0.high >= fillThresh }
                gaps.append(FairValueGap(direction: .bearish, index: i - 1, low: lo, high: hi, mitigated: mitigated))
            }
        }
        return Array(gaps.suffix(12))
    }

    /// Detects recent liquidity sweeps (Swing Failure Patterns / stop hunts) in the last 12 bars.
    static func liquiditySweeps(_ candles: [Candle], swings: [SwingPoint]) -> [LiquiditySweep] {
        let n = candles.count
        guard n >= 10, !swings.isEmpty else { return [] }
        let checkFrom = max(0, n - 12)
        var sweeps: [LiquiditySweep] = []

        for i in checkFrom..<n {
            let c = candles[i]
            // Look at prior confirmed swings (at least 4 bars earlier, within last 60 bars).
            let priorHighs = swings.filter { $0.isHigh && $0.index <= i - 4 && $0.index >= i - 60 }
            let priorLows = swings.filter { !$0.isHigh && $0.index <= i - 4 && $0.index >= i - 60 }

            if let sweptLow = priorLows.min(by: { $0.price < $1.price }),
               c.low < sweptLow.price && c.close > sweptLow.price {
                sweeps.append(LiquiditySweep(direction: .bullish, index: i,
                                             sweptLevel: sweptLow.price, extreme: c.low, close: c.close))
            }
            if let sweptHigh = priorHighs.max(by: { $0.price < $1.price }),
               c.high > sweptHigh.price && c.close < sweptHigh.price {
                sweeps.append(LiquiditySweep(direction: .bearish, index: i,
                                             sweptLevel: sweptHigh.price, extreme: c.high, close: c.close))
            }
        }
        return sweeps
    }

    /// Detects candlestick reversal patterns on the most recent `lookback` bars.
    static func candlestickPatterns(_ candles: [Candle], lookback: Int = 5) -> [CandlestickPattern] {
        let n = candles.count
        guard n >= 3 else { return [] }
        let start = max(2, n - lookback)
        var out: [CandlestickPattern] = []

        for i in start..<n {
            let c = candles[i]
            let prev = candles[i - 1]
            let prev2 = candles[i - 2]
            let range = c.high - c.low
            guard range > 1e-12 else { continue }
            let body = abs(c.close - c.open)
            let upperWick = c.high - c.bodyHigh
            let lowerWick = c.bodyLow - c.low
            let prevBody = abs(prev.close - prev.open)

            // Bullish / Bearish Engulfing
            if !prev.isBullish && c.isBullish && prevBody > 0 && c.open <= prev.close && c.close >= prev.open && body > prevBody * 1.05 {
                out.append(CandlestickPattern(kind: .bullishEngulfing, direction: .bullish, index: i))
            } else if prev.isBullish && !c.isBullish && prevBody > 0 && c.open >= prev.close && c.close <= prev.open && body > prevBody * 1.05 {
                out.append(CandlestickPattern(kind: .bearishEngulfing, direction: .bearish, index: i))
            }

            // Hammer (long lower wick, small body near top)
            if lowerWick >= max(body * 2.0, range * 0.55) && upperWick <= range * 0.22 && body / range <= 0.35 {
                out.append(CandlestickPattern(kind: .hammer, direction: .bullish, index: i))
            }
            // Shooting Star (long upper wick, small body near bottom)
            if upperWick >= max(body * 2.0, range * 0.55) && lowerWick <= range * 0.22 && body / range <= 0.35 {
                out.append(CandlestickPattern(kind: .shootingStar, direction: .bearish, index: i))
            }

            // Morning Star / Evening Star (3-bar reversal)
            let p2Body = abs(prev2.close - prev2.open)
            let p2Range = max(prev2.high - prev2.low, 1e-12)
            let p1Range = max(prev.high - prev.low, 1e-12)
            if !prev2.isBullish && p2Body / p2Range > 0.5 && prevBody / p1Range < 0.35 && c.isBullish && c.close > (prev2.open + prev2.close) * 0.5 {
                out.append(CandlestickPattern(kind: .morningStar, direction: .bullish, index: i))
            } else if prev2.isBullish && p2Body / p2Range > 0.5 && prevBody / p1Range < 0.35 && !c.isBullish && c.close < (prev2.open + prev2.close) * 0.5 {
                out.append(CandlestickPattern(kind: .eveningStar, direction: .bearish, index: i))
            }

            // Doji
            if body / range < 0.10 {
                out.append(CandlestickPattern(kind: .doji, direction: nil, index: i))
            }
        }
        return out
    }

    /// Detects Regular and Hidden RSI divergences over the recent `lookback` window.
    static func rsiDivergences(_ candles: [Candle], rsi: [Double?], lookback: Int = 60, pivotWindow: Int = 2) -> [DivergenceSignal] {
        let n = candles.count
        guard n >= 20, rsi.count == n else { return [] }
        let start = max(pivotWindow, n - lookback)
        let end = n - pivotWindow
        guard end > start else { return [] }

        var lowPivots: [(idx: Int, price: Double, rsi: Double)] = []
        var highPivots: [(idx: Int, price: Double, rsi: Double)] = []

        for i in start..<end {
            guard let r = rsi[i] else { continue }
            var isLow = true
            var isHigh = true
            for j in (i - pivotWindow)..<i {
                if candles[j].low < candles[i].low { isLow = false }
                if candles[j].high > candles[i].high { isHigh = false }
            }
            for j in (i + 1)...(i + pivotWindow) {
                if candles[j].low <= candles[i].low { isLow = false }
                if candles[j].high >= candles[i].high { isHigh = false }
            }
            if isLow { lowPivots.append((i, candles[i].low, r)) }
            if isHigh { highPivots.append((i, candles[i].high, r)) }
        }

        var signals: [DivergenceSignal] = []

        // Compare last two low pivots for bullish divergences (recent enough: within last 20 bars).
        if lowPivots.count >= 2 {
            let p2 = lowPivots[lowPivots.count - 1]
            let p1 = lowPivots[lowPivots.count - 2]
            if n - 1 - p2.idx <= 20 && p2.idx - p1.idx >= 4 {
                let rsiDiff = abs(p2.rsi - p1.rsi)
                if p2.price < p1.price && p2.rsi > p1.rsi + 2.0 && p1.rsi < 45 {
                    signals.append(DivergenceSignal(kind: .regularBullish, startIndex: p1.idx, endIndex: p2.idx,
                                                    strength: min(1.0, rsiDiff / 20.0)))
                } else if p2.price > p1.price && p2.rsi < p1.rsi - 2.0 && p2.rsi < 55 {
                    signals.append(DivergenceSignal(kind: .hiddenBullish, startIndex: p1.idx, endIndex: p2.idx,
                                                    strength: min(1.0, rsiDiff / 20.0)))
                }
            }
        }

        // Compare last two high pivots for bearish divergences.
        if highPivots.count >= 2 {
            let p2 = highPivots[highPivots.count - 1]
            let p1 = highPivots[highPivots.count - 2]
            if n - 1 - p2.idx <= 20 && p2.idx - p1.idx >= 4 {
                let rsiDiff = abs(p2.rsi - p1.rsi)
                if p2.price > p1.price && p2.rsi < p1.rsi - 2.0 && p1.rsi > 55 {
                    signals.append(DivergenceSignal(kind: .regularBearish, startIndex: p1.idx, endIndex: p2.idx,
                                                    strength: min(1.0, rsiDiff / 20.0)))
                } else if p2.price < p1.price && p2.rsi > p1.rsi + 2.0 && p2.rsi > 45 {
                    signals.append(DivergenceSignal(kind: .hiddenBearish, startIndex: p1.idx, endIndex: p2.idx,
                                                    strength: min(1.0, rsiDiff / 20.0)))
                }
            }
        }

        return signals
    }
}

// MARK: - Unified Indicator Bundle

/// Precomputed indicator snapshot + series shared by ChartViewModel, all Quant Experts, and RiskManager.
struct IndicatorBundle: Sendable {
    let candles: [Candle]
    let ema20: [Double?]
    let ema50: [Double?]
    let ema200: [Double?]
    let rsi: [Double?]
    let macd: [MACDPoint?]
    let stochRSI: [StochRSIPoint?]
    let atr: [Double?]
    let adx: [ADXPoint?]
    let supertrend: [SupertrendPoint?]
    let bollinger: [BollingerPoint?]
    let keltner: [KeltnerPoint?]
    let squeeze: SqueezeSnapshot
    let vwap: [Double?]
    let obv: [Double]
    let obvEMA20: [Double?]
    let cvd: [Double]
    let volumeRatio: [Double?]

    // SMC & Price Action
    let swings: [SwingPoint]
    let srZones: [SupportResistanceZone]
    let structureBias: MarketDirection?
    let structureEvents: [StructureEvent]
    let orderBlocks: [OrderBlock]
    let fairValueGaps: [FairValueGap]
    let liquiditySweeps: [LiquiditySweep]
    let candlestickPatterns: [CandlestickPattern]
    let rsiDivergences: [DivergenceSignal]

    var lastCandle: Candle? { candles.last }
    var lastClose: Double? { candles.last?.close }
    var lastEMA20: Double? { ema20.last ?? nil }
    var lastEMA50: Double? { ema50.last ?? nil }
    var lastEMA200: Double? { ema200.last ?? nil }
    var lastRSI: Double? { rsi.last ?? nil }
    var lastMACD: MACDPoint? { macd.last ?? nil }
    var lastStochRSI: StochRSIPoint? { stochRSI.last ?? nil }
    var lastATR: Double? { atr.last ?? nil }
    var lastADX: ADXPoint? { adx.last ?? nil }
    var lastSupertrend: SupertrendPoint? { supertrend.last ?? nil }
    var lastBollinger: BollingerPoint? { bollinger.last ?? nil }
    var lastKeltner: KeltnerPoint? { keltner.last ?? nil }
    var lastVWAP: Double? { vwap.last ?? nil }
    var lastVolumeRatio: Double? { volumeRatio.last ?? nil }

    static func compute(from candles: [Candle]) -> IndicatorBundle {
        let closes = candles.map(\.close)
        let ema20 = Indicators.ema(closes, period: 20)
        let ema50 = Indicators.ema(closes, period: 50)
        let ema200 = Indicators.ema(closes, period: 200)
        let rsi = Indicators.rsi(closes, period: 14)
        let macd = Indicators.macd(closes)
        let stochRSI = Indicators.stochRSI(closes)
        let atr = Indicators.atr(candles, period: 14)
        let adx = Indicators.adx(candles, period: 14)
        let supertrend = Indicators.supertrend(candles, period: 10, multiplier: 3.0)
        let bollinger = Indicators.bollingerBands(closes, period: 20, multiplier: 2.0)
        let keltner = Indicators.keltnerChannels(candles, emaPeriod: 20, atrPeriod: 20, multiplier: 1.5)
        let squeeze = Indicators.squeeze(candles, bb: bollinger, kc: keltner)
        let vwap = Indicators.vwap(candles)
        let obv = Indicators.obv(candles)
        let obvEMA20 = Indicators.ema(obv, period: 20)
        let cvd = Indicators.cvd(candles)
        let volumeRatio = Indicators.volumeRatio(candles, period: 20)

        let swings = StructureIndicators.swings(candles, left: 3, right: 3)
        let latestATR = (atr.last ?? nil) ?? ((candles.last?.close ?? 1) * 0.01)
        let srZones = StructureIndicators.supportResistance(candles, swings: swings, atr: latestATR)
        let (bias, events) = StructureIndicators.structureEvents(candles, swings: swings)
        let obs = StructureIndicators.orderBlocks(candles, atr: atr)
        let fvgs = StructureIndicators.fairValueGaps(candles, atr: atr)
        let sweeps = StructureIndicators.liquiditySweeps(candles, swings: swings)
        let patterns = StructureIndicators.candlestickPatterns(candles, lookback: 5)
        let divs = StructureIndicators.rsiDivergences(candles, rsi: rsi)

        return IndicatorBundle(
            candles: candles,
            ema20: ema20, ema50: ema50, ema200: ema200,
            rsi: rsi, macd: macd, stochRSI: stochRSI,
            atr: atr, adx: adx, supertrend: supertrend,
            bollinger: bollinger, keltner: keltner, squeeze: squeeze,
            vwap: vwap, obv: obv, obvEMA20: obvEMA20, cvd: cvd, volumeRatio: volumeRatio,
            swings: swings, srZones: srZones, structureBias: bias, structureEvents: events,
            orderBlocks: obs, fairValueGaps: fvgs, liquiditySweeps: sweeps,
            candlestickPatterns: patterns, rsiDivergences: divs
        )
    }
}
