import Foundation

/// Deterministic synthetic candle builder for unit testing indicators, SMC, council, and paper trading.
enum TestFixtures {
    static func makeCandles(closes: [Double],
                            spread: Double = 1.0,
                            volume: Double = 100.0,
                            startTime: TimeInterval = 1_700_000_000,
                            step: TimeInterval = 900) -> [Candle] {
        var out: [Candle] = []
        for (i, c) in closes.enumerated() {
            let open = i == 0 ? c : closes[i - 1]
            let high = max(open, c) + spread
            let low = max(0.0001, min(open, c) - spread)
            out.append(Candle(time: Date(timeIntervalSince1970: startTime + Double(i) * step),
                              open: open, high: high, low: low, close: c,
                              volume: volume, isClosed: true))
        }
        return out
    }
}

func runMilestone2IndicatorTests() {
    // 1. Edge cases: empty, 1 bar, 5 bars, flat prices — must never crash or produce NaN
    for n in [0, 1, 5, 25] {
        let flat = TestFixtures.makeCandles(closes: Array(repeating: 100.0, count: n), spread: 0)
        let b = IndicatorBundle.compute(from: flat)
        let noNaN = !(b.lastRSI?.isNaN ?? false)
            && !(b.lastATR?.isNaN ?? false)
            && !(b.lastADX?.adx.isNaN ?? false)
            && !(b.lastBollinger?.percentB.isNaN ?? false)
        check("IndicatorBundle edge n=\(n) safe", b.candles.count == n && noNaN)
    }

    // 2. RMA & StdDev
    let rmaVals = Indicators.rma([10, 10, 10, 10, 20], period: 4)
    check("RMA exact", rmaVals[3] == 10.0 && abs((rmaVals[4] ?? 0) - 12.5) < 1e-9, "\(rmaVals)")
    let sdVals = Indicators.stdDev([2, 4, 4, 4, 5, 5, 7, 9], period: 8)
    let sdLast: Double = (sdVals.last ?? nil) ?? -1.0
    check("StdDev exact", abs(sdLast - 2.0) < 1e-9, "\(sdLast)")

    // 3. MACD & StochRSI on sustained uptrend vs downtrend
    let upCloses: [Double] = (0..<80).map { i -> Double in
        let d = Double(i)
        return 100.0 + d * 1.5 + sin(d * 0.4) * 0.8
    }
    let downCloses: [Double] = (0..<80).map { i -> Double in
        let d = Double(i)
        return 300.0 - d * 1.5 + sin(d * 0.4) * 0.8
    }
    let macdUp = Indicators.macd(upCloses).last ?? nil
    let macdDown = Indicators.macd(downCloses).last ?? nil
    check("MACD uptrend positive", (macdUp?.macd ?? -1) > 0 && macdUp?.signal != nil && macdUp?.histogram != nil)
    check("MACD downtrend negative", (macdDown?.macd ?? 1) < 0)

    let srsiUp = Indicators.stochRSI(upCloses).last ?? nil
    let srsiDown = Indicators.stochRSI(downCloses).last ?? nil
    check("StochRSI bounds & direction",
          srsiUp != nil && srsiDown != nil && (0...100).contains(srsiUp!.k) && (0...100).contains(srsiDown!.k) && srsiUp!.k > srsiDown!.k,
          "up=\(String(format: "%.1f", srsiUp?.k ?? -1)) down=\(String(format: "%.1f", srsiDown?.k ?? -1))")

    // 4. ATR exactness on constant-range candles
    let constRange = (0..<30).map { i in
        Candle(time: Date(timeIntervalSince1970: 1_700_000_000 + Double(i) * 900),
               open: 100, high: 105, low: 95, close: 100, volume: 10, isClosed: true)
    }
    let atrVal = Indicators.atr(constRange, period: 14).last ?? nil
    check("ATR exact on constant range", abs((atrVal ?? 0) - 10.0) < 1e-9, "\(atrVal ?? -1)")

    // 5. ADX: strong trend vs choppy range
    let trendCandles = TestFixtures.makeCandles(closes: (0..<80).map { 100.0 + Double($0) * 2.0 }, spread: 0.5)
    let chopCandles: [Candle] = (0..<80).map { i in
        let d = Double(i)
        let mid = 100.0 + sin(d * 1.3) * 1.5
        let open = mid - (i % 2 == 0 ? 0.3 : -0.3)
        let close = mid + (i % 2 == 0 ? 0.3 : -0.3)
        return Candle(time: Date(timeIntervalSince1970: 1_700_000_000 + d * 900),
                      open: open, high: max(open, close) + 1.0, low: min(open, close) - 1.0,
                      close: close, volume: 100, isClosed: true)
    }
    let adxTrend = Indicators.adx(trendCandles, period: 14).last ?? nil
    let adxChop = Indicators.adx(chopCandles, period: 14).last ?? nil
    check("ADX strong trend", (adxTrend?.adx ?? 0) > 40 && (adxTrend?.plusDI ?? 0) > (adxTrend?.minusDI ?? 100),
          "adx=\(String(format: "%.1f", adxTrend?.adx ?? 0)) +DI=\(String(format: "%.1f", adxTrend?.plusDI ?? 0))")
    check("ADX choppy range low", (adxChop?.adx ?? 99) < 20, "adx=\(String(format: "%.1f", adxChop?.adx ?? 99))")

    // 6. Supertrend bullish then flips bearish on breakdown
    var stCloses = (0..<40).map { 100.0 + Double($0) * 1.2 }
    stCloses += (0..<25).map { 148.0 - Double($0) * 2.5 }
    let stCandles = TestFixtures.makeCandles(closes: stCloses, spread: 0.8)
    let st = Indicators.supertrend(stCandles, period: 10, multiplier: 3.0)
    check("Supertrend bullish then flips bearish",
          st[35]?.isBullish == true && st.last??.isBullish == false && (st.last??.value ?? 0) > stCandles.last!.close,
          "mid=\(String(describing: st[35]?.isBullish)) end=\(String(describing: st.last??.isBullish))")

    // 7. Bollinger + Keltner Squeeze and Breakout Fire
    var sqCandles: [Candle] = []
    for i in 0..<30 {
        let p = 100.0 + (i % 2 == 0 ? 3.5 : -3.5)
        sqCandles.append(Candle(time: Date(timeIntervalSince1970: 1_700_000_000 + Double(i) * 900),
                                open: p, high: p + 4.0, low: p - 4.0, close: p, volume: 100, isClosed: true))
    }
    for i in 30..<48 {
        // Tight consolidation (tiny stdDev while ATR stays elevated from prior volatility)
        let p = 100.0 + (i % 2 == 0 ? 0.15 : -0.15)
        sqCandles.append(Candle(time: Date(timeIntervalSince1970: 1_700_000_000 + Double(i) * 900),
                                open: p, high: p + 1.5, low: p - 1.5, close: p, volume: 60, isClosed: true))
    }
    let bbTight = Indicators.bollingerBands(sqCandles.map(\.close))
    let kcTight = Indicators.keltnerChannels(sqCandles)
    let sqActive = Indicators.squeeze(sqCandles, bb: bbTight, kc: kcTight)
    check("Bollinger/Keltner squeeze detected", sqActive.isSqueezing && sqActive.barsInSqueeze >= 3,
          "sq=\(sqActive.isSqueezing) bars=\(sqActive.barsInSqueeze)")

    // Add strong upward breakout expansion so Bollinger expands outside Keltner
    for step in 1...4 {
        let i = 47 + step
        let prevClose = sqCandles.last!.close
        let nextClose = prevClose + 4.5
        sqCandles.append(Candle(time: Date(timeIntervalSince1970: 1_700_000_000 + Double(i) * 900),
                                open: prevClose, high: nextClose + 0.3, low: prevClose - 0.2, close: nextClose, volume: 350, isClosed: true))
    }
    let bbFire = Indicators.bollingerBands(sqCandles.map(\.close))
    let kcFire = Indicators.keltnerChannels(sqCandles)
    let sqFired = Indicators.squeeze(sqCandles, bb: bbFire, kc: kcFire)
    check("Squeeze breakout fired bullish", !sqFired.isSqueezing && sqFired.justFired && sqFired.momentum > 0,
          "fired=\(sqFired.justFired) mom=\(String(format: "%.2f", sqFired.momentum))")

    // 8. VWAP UTC day reset, OBV, CVD, Volume Ratio
    let day0: TimeInterval = 1_700_006_400 // exact UTC midnight (1700006400 % 86400 == 0)
    let vwapCandles = [
        Candle(time: Date(timeIntervalSince1970: day0 + 3600), open: 100, high: 100, low: 100, close: 100, volume: 100, isClosed: true),
        Candle(time: Date(timeIntervalSince1970: day0 + 7200), open: 120, high: 120, low: 120, close: 120, volume: 100, isClosed: true),
        // Next UTC day: VWAP must reset to 200
        Candle(time: Date(timeIntervalSince1970: day0 + 86400 + 3600), open: 200, high: 200, low: 200, close: 200, volume: 50, isClosed: true)
    ]
    let vwap = Indicators.vwap(vwapCandles)
    check("VWAP calculation & UTC reset", abs((vwap[1] ?? 0) - 110.0) < 1e-9 && abs((vwap[2] ?? 0) - 200.0) < 1e-9, "\(vwap)")

    let obvUp = Indicators.obv(trendCandles)
    let cvdUp = Indicators.cvd(trendCandles)
    check("OBV & CVD rise in uptrend", (obvUp.last ?? 0) > 0 && (cvdUp.last ?? 0) > 0)

    var spikeCandles = TestFixtures.makeCandles(closes: Array(repeating: 100.0, count: 25), spread: 1.0, volume: 100)
    spikeCandles[24].volume = 350
    let vr = Indicators.volumeRatio(spikeCandles, period: 20).last ?? nil
    check("Volume spike ratio", (vr ?? 0) > 3.0, "vr=\(String(format: "%.2f", vr ?? 0))")

    // 9. SMC: Swings, BOS/CHoCH, Order Blocks, FVGs, Liquidity Sweep, Candlestick Patterns, RSI Divergence
    // Wave with higher highs & higher lows, then sharp break below prior low -> CHoCH
    let wavePrices: [Double] = [
        100, 102, 104, 106, 108, 105, 103, 101, // swing high 108 at 4, swing low 101 at 7
        103, 106, 109, 112, 115, 111, 108, 106, // BOS above 108, swing high 115 at 12, swing low 106 at 15
        109, 113, 118, 122, 117, 113, 110, 108, // BOS above 115, swing high 122 at 19
        104, 101, 98                            // CHoCH below swing low 106
    ]
    let wave = TestFixtures.makeCandles(closes: wavePrices, spread: 0.4)
    let swings = StructureIndicators.swings(wave, left: 2, right: 2)
    let (bias, events) = StructureIndicators.structureEvents(wave, swings: swings)
    let hasBOS = events.contains { $0.kind == .bos && $0.direction == .bullish }
    let hasCHoCH = events.contains { $0.kind == .choch && $0.direction == .bearish }
    check("SMC Swings + BOS + CHoCH", swings.count >= 4 && hasBOS && hasCHoCH && bias == .bearish,
          "swings=\(swings.count) events=\(events.map { "\($0.kind.rawValue)-\($0.direction.rawValue)" })")

    // Bullish Order Block + Fair Value Gap
    var smcBars = TestFixtures.makeCandles(closes: Array(repeating: 100.0, count: 20), spread: 0.6)
    let tBase: TimeInterval = 1_700_000_000 + 20 * 900
    // Bar 20: bearish candle (OB candidate)
    smcBars.append(Candle(time: Date(timeIntervalSince1970: tBase), open: 100.5, high: 100.8, low: 99.5, close: 99.6, volume: 120, isClosed: true))
    // Bar 21: strong bullish impulse (> 1.5x ATR)
    smcBars.append(Candle(time: Date(timeIntervalSince1970: tBase + 900), open: 99.6, high: 104.0, low: 99.6, close: 103.8, volume: 400, isClosed: true))
    // Bar 22: continues higher leaving an FVG between bar 20 high (100.8) and bar 22 low (103.0)
    smcBars.append(Candle(time: Date(timeIntervalSince1970: tBase + 1800), open: 103.8, high: 105.5, low: 103.0, close: 105.2, volume: 220, isClosed: true))
    let smcATR = Indicators.atr(smcBars, period: 14)
    let obs = StructureIndicators.orderBlocks(smcBars, atr: smcATR)
    let fvgs = StructureIndicators.fairValueGaps(smcBars, atr: smcATR)
    check("SMC Order Block detected", obs.contains { $0.direction == .bullish && !$0.mitigated }, "obs=\(obs.count)")
    check("SMC Fair Value Gap detected", fvgs.contains { $0.direction == .bullish && !$0.mitigated && $0.low == 100.8 && $0.high == 103.0 }, "fvgs=\(fvgs.count)")

    // Liquidity Sweep (stop hunt below prior swing low then close back above)
    var sweepBars = TestFixtures.makeCandles(closes: [105, 104, 103, 102, 100, 102, 104, 105, 106, 105, 104, 103], spread: 0.3)
    // Swing low at index 4 has low = 99.7. Add a candle that wicks to 98.5 and closes at 101.2.
    sweepBars.append(Candle(time: Date(timeIntervalSince1970: 1_700_000_000 + 12 * 900),
                            open: 102.0, high: 102.2, low: 98.5, close: 101.2, volume: 300, isClosed: true))
    let sweepSwings = StructureIndicators.swings(sweepBars, left: 2, right: 2)
    let sweeps = StructureIndicators.liquiditySweeps(sweepBars, swings: sweepSwings)
    check("SMC Liquidity Sweep detected", sweeps.contains { $0.direction == .bullish }, "sweeps=\(sweeps.count)")

    // Candlestick patterns: Bullish Engulfing + Hammer
    let patBars = [
        Candle(time: Date(timeIntervalSince1970: 1_700_000_000), open: 105, high: 106, low: 101, close: 102, volume: 100, isClosed: true),
        Candle(time: Date(timeIntervalSince1970: 1_700_000_900), open: 102, high: 102.2, low: 99.8, close: 100, volume: 120, isClosed: true),
        Candle(time: Date(timeIntervalSince1970: 1_700_001_800), open: 99.8, high: 103.5, low: 99.5, close: 103.2, volume: 220, isClosed: true),
        Candle(time: Date(timeIntervalSince1970: 1_700_002_700), open: 102.8, high: 103.0, low: 99.0, close: 102.9, volume: 180, isClosed: true)
    ]
    let pats = StructureIndicators.candlestickPatterns(patBars, lookback: 4)
    check("Candlestick patterns (Engulfing & Hammer)",
          pats.contains { $0.kind == .bullishEngulfing } && pats.contains { $0.kind == .hammer },
          "pats=\(pats.map(\.kind.rawValue))")

    // Regular Bullish RSI Divergence: sharp drop to first low (very low RSI), bounce, slower drift to lower low (higher RSI)
    var divCloses: [Double] = Array(repeating: 120.0, count: 16)
    // Sharp crash to 95 (RSI plunges < 25)
    divCloses += [115, 110, 104, 98, 95, 100, 105, 109, 111, 108]
    // Gentle pullback to lower low 93 with small up ticks along the way so RSI stays higher than at 95
    divCloses += [109, 106, 107, 103, 104, 100, 101, 97, 98, 93, 96, 99, 102]
    let divCandles = TestFixtures.makeCandles(closes: divCloses, spread: 0.2)
    let divRSI = Indicators.rsi(divCloses, period: 14)
    let divs = StructureIndicators.rsiDivergences(divCandles, rsi: divRSI, lookback: 40, pivotWindow: 2)
    check("RSI Regular Bullish Divergence", divs.contains { $0.kind == .regularBullish },
          "divs=\(divs.map(\.kind.rawValue))")
}
