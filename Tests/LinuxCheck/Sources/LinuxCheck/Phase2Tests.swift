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

func runMilestone3CouncilTests() {
    // 1. Clean uptrend with aligned HTFs -> Approved LONG with valid SL < Entry < TP1 < TP2 < TP3 and R:R >= 1.5
    let bullCloses: [Double] = (0..<240).map { i -> Double in
        let d = Double(i)
        return 100.0 + d * 0.65 + sin(d * 0.5) * 1.1
    }
    let bullCandles = TestFixtures.makeCandles(closes: bullCloses, spread: 0.6, volume: 150)
    let bullBundle = IndicatorBundle.compute(from: bullCandles)
    let bullBook = OrderBookSnapshot(
        symbol: "BTCUSDT", market: .futures, timestamp: Date(),
        bids: [OrderBookLevel(price: bullCandles.last!.close - 0.5, quantity: 100)],
        asks: [OrderBookLevel(price: bullCandles.last!.close + 0.5, quantity: 20)]
    )
    let bullCtx = MarketContext(
        orderBook: bullBook,
        funding: FundingSnapshot(symbol: "BTCUSDT", rate: -0.0004, nextFundingTime: nil, markPrice: nil, indexPrice: nil, timestamp: Date()),
        openInterest: OpenInterestSnapshot(symbol: "BTCUSDT", openInterestCoins: 1000, openInterestUSD: 50_000_000, change24hPercent: 9.5, timestamp: Date()),
        longShort: LongShortSnapshot(symbol: "BTCUSDT", longRatio: 0.35, shortRatio: 0.65, ratio: 0.54, timestamp: Date()),
        liquidations: LiquidationSummary(symbol: "BTCUSDT", events: [
            LiquidationEvent(id: "1", symbol: "BTCUSDT", side: .longLiquidated, price: 250, notionalUSD: 150_000, timestamp: Date())
        ], timestamp: Date()),
        fearGreed: FearGreedReading(value: 14, classification: "Extreme Fear", previousValue: 20, timestamp: Date())
    )
    let alignedBullHTF = [
        HTFAlignment(timeframe: .h1, bias: .long, trendScore: 65, adx: 32, supertrendBullish: true, summary: "Uptrend"),
        HTFAlignment(timeframe: .h4, bias: .long, trendScore: 55, adx: 28, supertrendBullish: true, summary: "Uptrend")
    ]
    let bullSig = QuantCouncilEngine.evaluate(
        symbol: "BTCUSDT", market: .futures, timeframe: .m15,
        bundle: bullBundle, context: bullCtx, htfConfirmations: alignedBullHTF
    )
    let plan = bullSig.tradePlan
    check("Council approved LONG",
          bullSig.side == .long && !bullSig.isVetoed && bullSig.isActionable && bullSig.confidence >= 50,
          "side=\(bullSig.side.label) score=\(String(format: "%+.1f", bullSig.rawScore)) conf=\(String(format: "%.0f%%", bullSig.confidence))")
    check("Council LONG TradePlan geometry & >= 1.5R",
          plan != nil && plan!.stopLoss < plan!.entry && plan!.entry < plan!.tp1 && plan!.tp1 < plan!.tp2 && plan!.tp2 < plan!.tp3 && plan!.riskRewardTP1 >= 1.5,
          plan.map { "E=\(Format.price($0.entry)) SL=\(Format.price($0.stopLoss)) TP1=\(Format.price($0.tp1)) RR=\(String(format: "%.2f", $0.riskRewardTP1))" } ?? "nil")

    // Verify every expert produced expected votes
    let trendVote = bullSig.votes.first { $0.expert == .trend }
    let volVote = bullSig.votes.first { $0.expert == .volume }
    let sentVote = bullSig.votes.first { $0.expert == .sentiment }
    let newsVote = bullSig.votes.first { $0.expert == .news }
    check("Trend expert bullish in uptrend", (trendVote?.score ?? 0) > 30, "score=\(trendVote?.score ?? 0)")
    check("Volume/OrderFlow bullish with bid wall", (volVote?.score ?? 0) > 20, "score=\(volVote?.score ?? 0)")
    check("Sentiment contrarian bullish on Extreme Fear + neg funding", (sentVote?.score ?? 0) > 40, "score=\(sentVote?.score ?? 0)")
    check("News expert inactive in Quant mode", newsVote?.isActive == false)

    // 2. Sentiment contrarian bearish on Extreme Greed + high funding + crowded longs
    let greedCtx = MarketContext(
        funding: FundingSnapshot(symbol: "BTCUSDT", rate: 0.0008, nextFundingTime: nil, markPrice: nil, indexPrice: nil, timestamp: Date()),
        openInterest: OpenInterestSnapshot(symbol: "BTCUSDT", openInterestCoins: 1000, openInterestUSD: 50_000_000, change24hPercent: 12.0, timestamp: Date()),
        longShort: LongShortSnapshot(symbol: "BTCUSDT", longRatio: 0.74, shortRatio: 0.26, ratio: 2.85, timestamp: Date()),
        fearGreed: FearGreedReading(value: 88, classification: "Extreme Greed", previousValue: 80, timestamp: Date())
    )
    let bearSent = SentimentExpert.evaluate(bundle: bullBundle, context: greedCtx, weight: 1.0)
    check("Sentiment contrarian bearish on Extreme Greed + crowded longs", bearSent.score < -50, "score=\(bearSent.score)")

    // 3. Clean downtrend -> Approved SHORT with TP3 < TP2 < TP1 < Entry < SL
    let bearCloses: [Double] = (0..<240).map { i -> Double in
        let d = Double(i)
        return 400.0 - d * 0.75 + sin(d * 0.5) * 1.0
    }
    let bearBundle = IndicatorBundle.compute(from: TestFixtures.makeCandles(closes: bearCloses, spread: 0.6, volume: 150))
    let alignedBearHTF = [
        HTFAlignment(timeframe: .h1, bias: .short, trendScore: -60, adx: 30, supertrendBullish: false, summary: "Downtrend"),
        HTFAlignment(timeframe: .h4, bias: .short, trendScore: -50, adx: 26, supertrendBullish: false, summary: "Downtrend")
    ]
    let bearSig = QuantCouncilEngine.evaluate(
        symbol: "BTCUSDT", market: .futures, timeframe: .m15,
        bundle: bearBundle, context: greedCtx, htfConfirmations: alignedBearHTF
    )
    let bPlan = bearSig.tradePlan
    check("Council approved SHORT",
          bearSig.side == .short && !bearSig.isVetoed && bPlan != nil && bPlan!.stopLoss > bPlan!.entry && bPlan!.entry > bPlan!.tp1 && bPlan!.tp1 > bPlan!.tp2 && bPlan!.tp2 > bPlan!.tp3,
          "side=\(bearSig.side.label) score=\(String(format: "%+.1f", bearSig.rawScore))")

    // 4. Risk Manager VETO #1: HTF conflict (both higher TFs strongly bearish while setup is bullish)
    let opposingHTF = [
        HTFAlignment(timeframe: .h1, bias: .short, trendScore: -60, adx: 30, supertrendBullish: false, summary: "Downtrend"),
        HTFAlignment(timeframe: .h4, bias: .short, trendScore: -55, adx: 28, supertrendBullish: false, summary: "Downtrend")
    ]
    let htfVetoSig = QuantCouncilEngine.evaluate(
        symbol: "BTCUSDT", market: .futures, timeframe: .m15,
        bundle: bullBundle, context: bullCtx, htfConfirmations: opposingHTF
    )
    check("Risk Manager VETO on HTF conflict",
          htfVetoSig.isVetoed && htfVetoSig.side == .neutral && htfVetoSig.proposedSide == .long && htfVetoSig.vetoReasons.contains { $0.contains("Higher-timeframe conflict") },
          "vetoes=\(htfVetoSig.vetoReasons)")

    // 5. Risk Manager VETO #2: Chop filter (ADX < 16)
    let chopCandles: [Candle] = (0..<80).map { i in
        let d = Double(i)
        let mid = 100.0 + sin(d * 1.3) * 1.5
        let open = mid - (i % 2 == 0 ? 0.3 : -0.3)
        let close = mid + (i % 2 == 0 ? 0.3 : -0.3)
        return Candle(time: Date(timeIntervalSince1970: 1_700_000_000 + d * 900),
                      open: open, high: max(open, close) + 1.0, low: min(open, close) - 1.0,
                      close: close, volume: 100, isClosed: true)
    }
    let chopBundle = IndicatorBundle.compute(from: chopCandles)
    let chopEval = RiskManager.evaluate(bundle: chopBundle, market: .futures, proposedSide: .long,
                                        weightedScore: 45, htfConfirmations: alignedBullHTF)
    check("Risk Manager VETO on choppy market (ADX < 16)",
          chopEval.isVetoed && chopEval.vetoReasons.contains { $0.contains("Choppy market") },
          "vetoes=\(chopEval.vetoReasons)")

    // 6. Risk Manager VETO #3: Opposing 3-touch resistance capping R:R < 1.5
    let ceilingPrices: [Double] = [
        100, 102, 105, 108, 110.0, 107, 104, 102, // touch 1 at 110
        104, 107, 110.0, 106, 103, 101,           // touch 2 at 110
        104, 107, 110.0, 106, 104, 105, 107, 108.8 // touch 3 at 110, now sitting right below 110!
    ]
    let ceilingCandles = TestFixtures.makeCandles(closes: ceilingPrices, spread: 0.4)
    let ceilingBundle = IndicatorBundle.compute(from: ceilingCandles)
    let rrEval = RiskManager.evaluate(bundle: ceilingBundle, market: .futures, proposedSide: .long,
                                      weightedScore: 50, htfConfirmations: alignedBullHTF)
    check("Risk Manager VETO on R:R < 1.5 below resistance",
          rrEval.isVetoed && rrEval.vetoReasons.contains { $0.contains("R:R") },
          "rr=\(String(format: "%.2f", rrEval.tradePlan?.riskRewardTP1 ?? -1)) vetoes=\(rrEval.vetoReasons)")

    // 7. Disabling Risk Manager in enabledExperts bypasses veto
    var noRiskExperts = Set(Expert.allCases)
    noRiskExperts.remove(.risk)
    let bypassed = QuantCouncilEngine.evaluate(
        symbol: "BTCUSDT", market: .futures, timeframe: .m15,
        bundle: bullBundle, context: bullCtx, htfConfirmations: opposingHTF,
        enabledExperts: noRiskExperts
    )
    check("Disabling Risk Manager bypasses veto", !bypassed.isVetoed && bypassed.side == .long)

    // 8. Custom manual/adaptive weights influence consensus score
    let heavySentiment = QuantCouncilEngine.evaluate(
        symbol: "BTCUSDT", market: .futures, timeframe: .m15,
        bundle: bullBundle, context: greedCtx, htfConfirmations: alignedBullHTF,
        weights: [.trend: 0.2, .momentum: 0.2, .priceAction: 0.2, .volume: 0.2, .volatility: 0.2, .sentiment: 3.0]
    )
    check("Custom expert weights shift consensus",
          heavySentiment.rawScore < bullSig.rawScore - 20,
          "default=\(String(format: "%+.1f", bullSig.rawScore)) heavyBearSent=\(String(format: "%+.1f", heavySentiment.rawScore))")
}
