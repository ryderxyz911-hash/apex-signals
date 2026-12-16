import Foundation

/// Pure, deterministic, zero-lookahead historical bar-by-bar replay engine.
/// Evaluates `QuantCouncilEngine` + `RiskManager` on closed bars `0...i`, executes on `bar[i+1].open`
/// with adverse slippage & trading fees, applies conservative SL-first intrabar tie-breaks (including
/// gap-through-stop fills), 40/35/25 partial TPs with BE/TP1 trailing stops, fixed % risk sizing capped
/// by leverage, and Spot short blocking.
enum BacktestEngine {
    private static let maxSafeStartingBalance: Double = 1e15
    private static let maxSafeCurrencyMagnitude: Double = 1e100
    private static let maxSafeAccumulatorMagnitude: Double = 1e150
    private static let maxSafeEpochSeconds: Double = 1e13
    private static let maxIndicatorMagnitude: Double = 1e100
    private static let minIndicatorPrice: Double = 1e-100
    private static let minHTFBars = 30
    private static let tp1Fraction = 0.40
    private static let tp2Fraction = 0.35

    private struct PreResampledHTFBar {
        let candle: Candle
        let bucketEndEpoch: TimeInterval
        let lastSourceIndex: Int
    }

    private struct HTFTracker {
        let timeframe: Timeframe
        let bars: [PreResampledHTFBar]
        var cursor: Int = 0
        var lastEvaluatedCursor: Int = -1
        var cachedAlignment: HTFAlignment? = nil
    }

    private struct OpenPosition {
        let id: Int
        let side: SignalSide
        let entryTime: Date
        let entryBarIndex: Int
        let signalConfidence: Double
        let plannedEntry: Double
        let entryPrice: Double
        let initialStopLoss: Double
        var activeStopLoss: Double
        let tp1: Double
        let tp2: Double
        let tp3: Double
        let quantity: Double
        let notionalUSD: Double
        let riskUSD: Double
        let equityBeforeTrade: Double
        var remainingFraction: Double
        var grossPnL: Double
        var feesUSD: Double
        var weightedExitNumerator: Double
        var tp1Hit: Bool
        var tp2Hit: Bool
        var tp3Hit: Bool
        let entryVotes: [ExpertVote]
    }

    // MARK: - Public API

    static func run(candles: [Candle],
                    config: BacktestConfig,
                    onProgress: (@Sendable (Double) -> Void)? = nil) throws -> BacktestResult {
        if Task.isCancelled { throw BacktestError.cancelled }

        let cfg = sanitizeConfig(config)
        let validCandles = sanitizeCandles(candles)
        let effectiveWarmup = cfg.warmupBars
        let required = effectiveWarmup + 2

        guard validCandles.count >= required else {
            throw BacktestError.insufficientCandles(found: validCandles.count, required: required)
        }

        let primaryWindowSize = max(300, effectiveWarmup)
        let slip = cfg.slippageBps / 10_000.0
        let feeRate = cfg.feeBps / 10_000.0

        // Pre-bucket confirmation HTFs once for O(N) strictly causal zero-lookahead lookup.
        var htfTrackers: [HTFTracker] = cfg.timeframe.confirmationTimeframes
            .filter { $0.seconds > cfg.timeframe.seconds }
            .map { htf in
                HTFTracker(timeframe: htf, bars: preResampleForReplay(validCandles, to: htf))
            }

        var runningEquity = cfg.startingBalance
        var peakEquity = cfg.startingBalance
        var maxDrawdownPercent = 0.0

        var equityCurve: [PortfolioStats.EquityPoint] = [
            PortfolioStats.EquityPoint(id: 0, date: validCandles[effectiveWarmup].time, equity: runningEquity)
        ]

        var trades: [BacktestTrade] = []
        var tradeReturns: [Double] = []
        var wins = 0
        var losses = 0
        var breakevens = 0
        var grossProfit = 0.0
        var grossLoss = 0.0
        var nextTradeID = 1

        var openPos: OpenPosition? = nil
        var pendingSignal: CouncilSignal? = nil

        func closeTranche(_ pos: inout OpenPosition, fraction: Double, execPrice: Double) {
            let frac = max(0.0, min(pos.remainingFraction, fraction))
            guard frac > 0, execPrice.isFinite, execPrice > 0 else { return }

            let delta = pos.side == .long ? (execPrice - pos.entryPrice) : (pos.entryPrice - execPrice)
            let rawGross = delta * pos.quantity * frac
            let safeTrancheGross = saturateSigned(rawGross, limit: maxSafeCurrencyMagnitude, fallbackSign: delta)
            pos.grossPnL = saturateSigned(
                pos.grossPnL + safeTrancheGross,
                limit: maxSafeCurrencyMagnitude,
                fallbackSign: safeTrancheGross
            )

            if feeRate > 0 {
                let rawFee = (pos.quantity * frac * execPrice) * feeRate
                let safeTrancheFee = saturateNonNegative(rawFee, limit: maxSafeCurrencyMagnitude)
                pos.feesUSD = saturateNonNegative(pos.feesUSD + safeTrancheFee, limit: maxSafeCurrencyMagnitude)
            }

            let trancheExitWeight = frac * execPrice
            if trancheExitWeight.isFinite {
                let nextWeight = pos.weightedExitNumerator + trancheExitWeight
                pos.weightedExitNumerator = nextWeight.isFinite ? nextWeight : Double.greatestFiniteMagnitude
            } else {
                pos.weightedExitNumerator = Double.greatestFiniteMagnitude
            }

            pos.remainingFraction = max(0.0, pos.remainingFraction - frac)
        }

        func finalizeTrade(_ pos: OpenPosition,
                           exitReason: BacktestExitReason,
                           finalExitPrice: Double,
                           exitTime: Date,
                           exitBarIndex: Int) {
            let safeGross = saturateSigned(pos.grossPnL, limit: maxSafeCurrencyMagnitude)
            let safeFees = saturateNonNegative(pos.feesUSD, limit: maxSafeCurrencyMagnitude)
            // safeGross ∈ [-1e100, +1e100] and safeFees ∈ [0, +1e100], so
            // netPnL = safeGross - safeFees ∈ [-2e100, +1e100] is always finite and preserves exact gross - fees.
            let netPnL = safeGross - safeFees
            let rawR = pos.riskUSD > 1e-12 ? (netPnL / pos.riskUSD) : 0.0
            let rMultiple = saturateSigned(rawR, limit: maxSafeCurrencyMagnitude, fallbackSign: netPnL)
            let weightedExit = (pos.weightedExitNumerator.isFinite && pos.weightedExitNumerator > 0)
                ? pos.weightedExitNumerator
                : finalExitPrice

            let trade = BacktestTrade(
                id: pos.id,
                symbol: cfg.symbol,
                market: cfg.market,
                timeframe: cfg.timeframe,
                side: pos.side,
                entryTime: pos.entryTime,
                exitTime: exitTime,
                entryBarIndex: pos.entryBarIndex,
                exitBarIndex: exitBarIndex,
                signalConfidence: pos.signalConfidence,
                plannedEntry: pos.plannedEntry,
                entryPrice: pos.entryPrice,
                exitPrice: weightedExit,
                finalExitPrice: finalExitPrice,
                initialStopLoss: pos.initialStopLoss,
                tp1: pos.tp1,
                tp2: pos.tp2,
                tp3: pos.tp3,
                quantity: pos.quantity,
                notionalUSD: pos.notionalUSD,
                riskUSD: pos.riskUSD,
                tp1Hit: pos.tp1Hit,
                tp2Hit: pos.tp2Hit,
                tp3Hit: pos.tp3Hit,
                grossPnL: safeGross,
                feesUSD: safeFees,
                netPnL: netPnL,
                rMultiple: rMultiple,
                exitReason: exitReason,
                entryVotes: pos.entryVotes
            )
            trades.append(trade)

            if pos.equityBeforeTrade > 1e-9 {
                let ret = netPnL / pos.equityBeforeTrade
                if ret.isFinite { tradeReturns.append(ret) }
            }

            if netPnL > 1e-6 {
                wins += 1
                grossProfit = saturateNonNegative(grossProfit + netPnL, limit: maxSafeAccumulatorMagnitude)
            } else if netPnL < -1e-6 {
                losses += 1
                grossLoss = saturateNonNegative(grossLoss + abs(netPnL), limit: maxSafeAccumulatorMagnitude)
            } else {
                breakevens += 1
            }

            runningEquity = saturateSigned(runningEquity + netPnL, limit: maxSafeAccumulatorMagnitude, fallbackSign: netPnL)
            if runningEquity > peakEquity {
                peakEquity = runningEquity
            }
            if peakEquity > 1e-9 {
                let dd: Double
                if runningEquity <= 0 {
                    dd = 100.0
                } else {
                    dd = min(100.0, max(0.0, (peakEquity - runningEquity) / peakEquity * 100.0))
                }
                if dd.isFinite && dd > maxDrawdownPercent {
                    maxDrawdownPercent = dd
                }
            }

            equityCurve.append(
                PortfolioStats.EquityPoint(id: trades.count, date: exitTime, equity: runningEquity)
            )
        }

        let totalEvalBars = max(1, validCandles.count - effectiveWarmup)
        var lastReportedProgress = 0.0
        onProgress?(0.0)

        for barIndex in effectiveWarmup..<validCandles.count {
            if Task.isCancelled { throw BacktestError.cancelled }

            let bar = validCandles[barIndex]

            // Step A: Fill pending signal from barIndex - 1 at barIndex's open (zero lookahead).
            if let signal = pendingSignal {
                pendingSignal = nil
                if openPos == nil,
                   runningEquity > 1e-6,
                   let plan = signal.tradePlan,
                   signal.side != .neutral,
                   !(cfg.market == .spot && signal.side == .short) {
                    let rawEntry = bar.open
                    let execEntry = signal.side == .long
                        ? rawEntry * (1.0 + slip)
                        : rawEntry * (1.0 - slip)

                    let geometryValid: Bool
                    if signal.side == .long {
                        geometryValid = rawEntry.isFinite && execEntry.isFinite
                            && plan.stopLoss.isFinite && plan.tp1.isFinite && plan.tp2.isFinite && plan.tp3.isFinite
                            && execEntry > 0
                            && plan.stopLoss > 0
                            && rawEntry > plan.stopLoss
                            && execEntry > plan.stopLoss
                            && execEntry < plan.tp1
                            && plan.tp1 <= plan.tp2
                            && plan.tp2 <= plan.tp3
                    } else {
                        geometryValid = rawEntry.isFinite && execEntry.isFinite
                            && plan.stopLoss.isFinite && plan.tp1.isFinite && plan.tp2.isFinite && plan.tp3.isFinite
                            && execEntry > 0
                            && plan.tp3 > 0
                            && rawEntry < plan.stopLoss
                            && execEntry < plan.stopLoss
                            && execEntry > plan.tp1
                            && plan.tp1 >= plan.tp2
                            && plan.tp2 >= plan.tp3
                    }

                    if geometryValid {
                        let riskDistance = abs(execEntry - plan.stopLoss)
                        let minRiskDistance = max(Double.leastNormalMagnitude, execEntry * 1e-12)
                        if riskDistance.isFinite && riskDistance > minRiskDistance {
                            let targetRiskUSD = runningEquity * (cfg.riskPercent / 100.0)
                            let qtyByRisk = targetRiskUSD / riskDistance
                            let qtyByLeverage = (runningEquity * cfg.maxLeverage) / execEntry
                            let quantity = min(qtyByRisk, qtyByLeverage)
                            let entryNotional = quantity * execEntry
                            let effectiveRiskUSD = quantity * riskDistance
                            let entryFee = feeRate > 0 ? (entryNotional * feeRate) : 0.0

                            if quantity.isFinite && quantity > 0
                                && entryNotional.isFinite && entryNotional > 0
                                && effectiveRiskUSD.isFinite && effectiveRiskUSD > 1e-12
                                && entryFee.isFinite && entryFee >= 0 {
                                openPos = OpenPosition(
                                    id: nextTradeID,
                                    side: signal.side,
                                    entryTime: bar.time,
                                    entryBarIndex: barIndex,
                                    signalConfidence: signal.confidence,
                                    plannedEntry: plan.entry,
                                    entryPrice: execEntry,
                                    initialStopLoss: plan.stopLoss,
                                    activeStopLoss: plan.stopLoss,
                                    tp1: plan.tp1,
                                    tp2: plan.tp2,
                                    tp3: plan.tp3,
                                    quantity: quantity,
                                    notionalUSD: entryNotional,
                                    riskUSD: effectiveRiskUSD,
                                    equityBeforeTrade: runningEquity,
                                    remainingFraction: 1.0,
                                    grossPnL: 0.0,
                                    feesUSD: saturateNonNegative(entryFee, limit: maxSafeCurrencyMagnitude),
                                    weightedExitNumerator: 0.0,
                                    tp1Hit: false,
                                    tp2Hit: false,
                                    tp3Hit: false,
                                    entryVotes: signal.votes
                                )
                                nextTradeID += 1
                            }
                        }
                    }
                }
            }

            // Step B: Intrabar position management (conservative SL-first + gap-aware SL fill + 40/35/25 partial TPs).
            if var pos = openPos {
                let hitSL = pos.side == .long
                    ? (bar.low <= pos.activeStopLoss)
                    : (bar.high >= pos.activeStopLoss)

                if hitSL {
                    let stopBase = pos.side == .long
                        ? min(pos.activeStopLoss, bar.open)
                        : max(pos.activeStopLoss, bar.open)
                    let rawSlFill = pos.side == .long
                        ? max(Double.leastNormalMagnitude, stopBase * (1.0 - slip))
                        : stopBase * (1.0 + slip)
                    let slFill = rawSlFill.isFinite ? rawSlFill : stopBase

                    closeTranche(&pos, fraction: pos.remainingFraction, execPrice: slFill)
                    let reason: BacktestExitReason = pos.tp2Hit
                        ? .tp2ThenStopped
                        : (pos.tp1Hit ? .tp1ThenStopped : .stoppedOut)
                    finalizeTrade(pos, exitReason: reason, finalExitPrice: slFill, exitTime: bar.time, exitBarIndex: barIndex)
                    openPos = nil
                } else {
                    let hitTP1 = pos.side == .long ? (bar.high >= pos.tp1) : (bar.low <= pos.tp1)
                    if !pos.tp1Hit && hitTP1 {
                        closeTranche(&pos, fraction: min(pos.remainingFraction, tp1Fraction), execPrice: pos.tp1)
                        pos.tp1Hit = true
                        pos.activeStopLoss = pos.entryPrice
                    }

                    let hitTP2 = pos.side == .long ? (bar.high >= pos.tp2) : (bar.low <= pos.tp2)
                    if !pos.tp2Hit && hitTP2 {
                        closeTranche(&pos, fraction: min(pos.remainingFraction, tp2Fraction), execPrice: pos.tp2)
                        pos.tp2Hit = true
                        pos.activeStopLoss = pos.tp1
                    }

                    let hitTP3 = pos.side == .long ? (bar.high >= pos.tp3) : (bar.low <= pos.tp3)
                    if !pos.tp3Hit && hitTP3 {
                        closeTranche(&pos, fraction: pos.remainingFraction, execPrice: pos.tp3)
                        pos.tp3Hit = true
                        finalizeTrade(pos, exitReason: .tp3Hit, finalExitPrice: pos.tp3, exitTime: bar.time, exitBarIndex: barIndex)
                        openPos = nil
                    } else {
                        openPos = pos
                    }
                }
            }

            // Step C: Force-close any position still open on the final bar so equity & trade list reconcile.
            if barIndex == validCandles.count - 1, var pos = openPos {
                let rawEodFill = pos.side == .long
                    ? max(Double.leastNormalMagnitude, bar.close * (1.0 - slip))
                    : bar.close * (1.0 + slip)
                let eodFill = rawEodFill.isFinite ? rawEodFill : bar.close
                closeTranche(&pos, fraction: pos.remainingFraction, execPrice: eodFill)
                finalizeTrade(pos, exitReason: .closedEndOfTest, finalExitPrice: eodFill, exitTime: bar.time, exitBarIndex: barIndex)
                openPos = nil
            }

            // Step D: Evaluate Quant Council on strictly causal window [start...barIndex] for next-bar entry.
            if openPos == nil && barIndex < validCandles.count - 1 && runningEquity > 1e-6 {
                let startIdx = max(0, barIndex - primaryWindowSize + 1)
                let window = Array(validCandles[startIdx...barIndex])
                if isIndicatorSafeWindow(window) {
                    let bundle = IndicatorBundle.compute(from: window)
                    let currentBarCloseEpoch = bar.time.timeIntervalSince1970 + cfg.timeframe.seconds
                    var htfConfirmations: [HTFAlignment] = []
                    htfConfirmations.reserveCapacity(htfTrackers.count)

                    for tIdx in 0..<htfTrackers.count {
                        while htfTrackers[tIdx].cursor < htfTrackers[tIdx].bars.count {
                            let nextHTF = htfTrackers[tIdx].bars[htfTrackers[tIdx].cursor]
                            if nextHTF.bucketEndEpoch <= currentBarCloseEpoch + 1e-6 && nextHTF.lastSourceIndex <= barIndex {
                                htfTrackers[tIdx].cursor += 1
                            } else {
                                break
                            }
                        }

                        let cursor = htfTrackers[tIdx].cursor
                        if cursor != htfTrackers[tIdx].lastEvaluatedCursor {
                            if cursor >= minHTFBars {
                                let htfStart = max(0, cursor - 300)
                                let htfSlice = htfTrackers[tIdx].bars[htfStart..<cursor].map(\.candle)
                                if isIndicatorSafeWindow(htfSlice) {
                                    let htfBundle = IndicatorBundle.compute(from: htfSlice)
                                    htfTrackers[tIdx].cachedAlignment = TrendExpert.htfAlignment(
                                        timeframe: htfTrackers[tIdx].timeframe,
                                        bundle: htfBundle
                                    )
                                } else {
                                    htfTrackers[tIdx].cachedAlignment = nil
                                }
                            } else {
                                htfTrackers[tIdx].cachedAlignment = nil
                            }
                            htfTrackers[tIdx].lastEvaluatedCursor = cursor
                        }

                        if let alignment = htfTrackers[tIdx].cachedAlignment {
                            htfConfirmations.append(alignment)
                        }
                    }

                    let signal = QuantCouncilEngine.evaluate(
                        symbol: cfg.symbol,
                        market: cfg.market,
                        timeframe: cfg.timeframe,
                        bundle: bundle,
                        context: .empty,
                        htfConfirmations: htfConfirmations,
                        enabledExperts: cfg.enabledExperts,
                        weights: cfg.weights,
                        riskConfig: cfg.riskConfig,
                        timestamp: bar.time
                    )

                    if signal.isActionable,
                       signal.confidence.isFinite,
                       signal.confidence >= cfg.minConfidence,
                       !(cfg.market == .spot && signal.side == .short) {
                        pendingSignal = signal
                    }
                }
            }

            let stepIndex = barIndex - effectiveWarmup + 1
            let progress = Double(stepIndex) / Double(totalEvalBars)
            if progress - lastReportedProgress >= 0.01 || stepIndex % 16 == 0 {
                lastReportedProgress = progress
                onProgress?(min(0.999, progress))
            }
        }

        let totalTrades = trades.count
        let decisive = wins + losses
        let winRatePercent = decisive > 0 ? (Double(wins) / Double(decisive) * 100.0) : 0.0

        let profitFactor: Double?
        if grossLoss > 1e-9 {
            let ratio = grossProfit / grossLoss
            profitFactor = ratio.isFinite ? ratio : nil
        } else {
            profitFactor = nil
        }

        let netPnL = saturateSigned(
            runningEquity - cfg.startingBalance,
            limit: maxSafeAccumulatorMagnitude,
            fallbackSign: runningEquity
        )
        let rawNetPnLPct = cfg.startingBalance > 1e-9 ? (netPnL / cfg.startingBalance * 100.0) : 0.0
        let netPnLPercent = rawNetPnLPct.isFinite
            ? rawNetPnLPct
            : (netPnL > 0 ? maxSafeAccumulatorMagnitude : (netPnL < 0 ? -maxSafeAccumulatorMagnitude : 0.0))

        let totalFeesUSD = trades.reduce(0.0) { acc, t in
            saturateNonNegative(acc + t.feesUSD, limit: maxSafeAccumulatorMagnitude)
        }
        let sumR = trades.reduce(0.0) { acc, t in
            saturateSigned(acc + t.rMultiple, limit: maxSafeAccumulatorMagnitude, fallbackSign: t.rMultiple)
        }
        let expectancyR: Double = totalTrades > 0 ? (sumR / Double(totalTrades)) : 0.0
        let sumNet = trades.reduce(0.0) { acc, t in
            saturateSigned(acc + t.netPnL, limit: maxSafeAccumulatorMagnitude, fallbackSign: t.netPnL)
        }
        let expectancyUSD: Double = totalTrades > 0 ? (sumNet / Double(totalTrades)) : 0.0

        let sharpeLikeRatio = computeSharpeLikeRatio(
            tradeReturns: tradeReturns,
            startDate: validCandles[effectiveWarmup].time,
            endDate: validCandles[validCandles.count - 1].time,
            timeframeSeconds: cfg.timeframe.seconds
        )

        let perExpertAccuracy = computeExpertAccuracy(from: trades)

        onProgress?(1.0)

        return BacktestResult(
            config: cfg,
            trades: trades,
            totalTrades: totalTrades,
            wins: wins,
            losses: losses,
            breakevens: breakevens,
            winRatePercent: winRatePercent.isFinite ? winRatePercent : 0.0,
            profitFactor: profitFactor,
            maxDrawdownPercent: maxDrawdownPercent.isFinite ? maxDrawdownPercent : 0.0,
            netPnL: netPnL,
            netPnLPercent: netPnLPercent,
            expectancyR: expectancyR.isFinite ? expectancyR : 0.0,
            expectancyUSD: expectancyUSD.isFinite ? expectancyUSD : 0.0,
            sharpeLikeRatio: sharpeLikeRatio,
            totalFeesUSD: totalFeesUSD,
            equityCurve: equityCurve,
            perExpertAccuracy: perExpertAccuracy
        )
    }

    /// Resamples lower-timeframe candles into epoch-aligned higher-timeframe candles.
    static func resample(_ candles: [Candle], to targetTimeframe: Timeframe) -> [Candle] {
        let valid = sanitizeCandles(candles)
        guard !valid.isEmpty else { return [] }
        let htfSec = targetTimeframe.seconds
        guard htfSec > 0 else { return [] }

        var sourceStep: TimeInterval = 0
        if valid.count >= 2 {
            var minPositiveGap = Double.infinity
            for i in 1..<valid.count {
                let gap = valid[i].time.timeIntervalSince1970 - valid[i - 1].time.timeIntervalSince1970
                if gap > 1e-6 && gap < minPositiveGap {
                    minPositiveGap = gap
                }
            }
            if minPositiveGap.isFinite {
                sourceStep = minPositiveGap
            }
        }

        struct Bucket {
            let startEpoch: TimeInterval
            var open: Double
            var high: Double
            var low: Double
            var close: Double
            var volume: Double
            var lastCandle: Candle
        }

        var buckets: [Bucket] = []
        for c in valid {
            let epoch = c.time.timeIntervalSince1970
            let bucketStart = floor(epoch / htfSec) * htfSec
            if let lastIdx = buckets.indices.last, abs(buckets[lastIdx].startEpoch - bucketStart) < 1e-6 {
                buckets[lastIdx].high = max(buckets[lastIdx].high, c.high)
                buckets[lastIdx].low = min(buckets[lastIdx].low, c.low)
                buckets[lastIdx].close = c.close
                let nextVol = buckets[lastIdx].volume + c.volume
                if nextVol.isFinite { buckets[lastIdx].volume = nextVol }
                buckets[lastIdx].lastCandle = c
            } else {
                buckets.append(Bucket(
                    startEpoch: bucketStart,
                    open: c.open,
                    high: c.high,
                    low: c.low,
                    close: c.close,
                    volume: c.volume,
                    lastCandle: c
                ))
            }
        }

        return buckets.enumerated().map { idx, b in
            let isClosed: Bool
            if idx < buckets.count - 1 {
                isClosed = true
            } else if valid.count == 1 {
                isClosed = valid[0].isClosed
            } else {
                let lastEnd = b.lastCandle.time.timeIntervalSince1970 + sourceStep
                isClosed = b.lastCandle.isClosed && sourceStep > 0 && lastEnd >= (b.startEpoch + htfSec - 1e-6)
            }
            return Candle(
                time: Date(timeIntervalSince1970: b.startEpoch),
                open: b.open,
                high: b.high,
                low: b.low,
                close: b.close,
                volume: b.volume,
                isClosed: isClosed
            )
        }
    }

    // MARK: - Private Helpers

    private static func saturateSigned(_ value: Double, limit: Double, fallbackSign: Double = 0.0) -> Double {
        if value.isFinite {
            return max(-limit, min(limit, value))
        }
        if value.isInfinite {
            return value > 0 ? limit : -limit
        }
        if fallbackSign > 0 { return limit }
        if fallbackSign < 0 { return -limit }
        return 0.0
    }

    private static func saturateNonNegative(_ value: Double, limit: Double) -> Double {
        if value.isFinite {
            return max(0.0, min(limit, value))
        }
        return (value.isInfinite && value > 0) ? limit : 0.0
    }

    private static func preResampleForReplay(_ valid: [Candle], to targetTimeframe: Timeframe) -> [PreResampledHTFBar] {
        let htfSec = targetTimeframe.seconds
        guard htfSec > 0, !valid.isEmpty else { return [] }

        struct MutableBucket {
            let startEpoch: TimeInterval
            var open: Double
            var high: Double
            var low: Double
            var close: Double
            var volume: Double
            var lastSourceIndex: Int
        }

        var buckets: [MutableBucket] = []
        for (idx, c) in valid.enumerated() {
            let epoch = c.time.timeIntervalSince1970
            let bucketStart = floor(epoch / htfSec) * htfSec
            if let lastIdx = buckets.indices.last, abs(buckets[lastIdx].startEpoch - bucketStart) < 1e-6 {
                buckets[lastIdx].high = max(buckets[lastIdx].high, c.high)
                buckets[lastIdx].low = min(buckets[lastIdx].low, c.low)
                buckets[lastIdx].close = c.close
                let nextVol = buckets[lastIdx].volume + c.volume
                if nextVol.isFinite { buckets[lastIdx].volume = nextVol }
                buckets[lastIdx].lastSourceIndex = idx
            } else {
                buckets.append(MutableBucket(
                    startEpoch: bucketStart,
                    open: c.open,
                    high: c.high,
                    low: c.low,
                    close: c.close,
                    volume: c.volume,
                    lastSourceIndex: idx
                ))
            }
        }

        return buckets.map { b in
            PreResampledHTFBar(
                candle: Candle(
                    time: Date(timeIntervalSince1970: b.startEpoch),
                    open: b.open,
                    high: b.high,
                    low: b.low,
                    close: b.close,
                    volume: b.volume,
                    isClosed: true
                ),
                bucketEndEpoch: b.startEpoch + htfSec,
                lastSourceIndex: b.lastSourceIndex
            )
        }
    }

    private static func sanitizeConfig(_ config: BacktestConfig) -> BacktestConfig {
        let startingBalance = (config.startingBalance.isFinite && config.startingBalance > 0)
            ? min(config.startingBalance, maxSafeStartingBalance)
            : 10_000.0
        let riskPercent = config.riskPercent.isFinite
            ? max(0.05, min(100.0, config.riskPercent))
            : 1.0
        let maxLeverage = config.maxLeverage.isFinite
            ? max(0.1, min(100.0, config.maxLeverage))
            : 5.0
        let feeBps = config.feeBps.isFinite
            ? max(0.0, min(500.0, config.feeBps))
            : 4.0
        let slippageBps = config.slippageBps.isFinite
            ? max(0.0, min(5_000.0, config.slippageBps))
            : 5.0
        let minConfidence = config.minConfidence.isFinite
            ? max(0.0, min(100.0, config.minConfidence))
            : 45.0
        let warmupBars = max(35, min(config.warmupBars, Int.max - 2))

        var sanitizedWeights: [Expert: Double] = [:]
        sanitizedWeights.reserveCapacity(config.weights.count)
        for (expert, value) in config.weights {
            sanitizedWeights[expert] = value.isFinite ? max(0.0, min(100.0, value)) : 1.0
        }

        let rc = config.riskConfig
        let sanitizedRisk = RiskConfig(
            minRiskReward: (rc.minRiskReward.isFinite && rc.minRiskReward >= 0)
                ? min(rc.minRiskReward, 100.0)
                : RiskConfig.default.minRiskReward,
            minTrendADX: (rc.minTrendADX.isFinite && rc.minTrendADX >= 0)
                ? min(rc.minTrendADX, 100.0)
                : RiskConfig.default.minTrendADX,
            minScoreThreshold: (rc.minScoreThreshold.isFinite && rc.minScoreThreshold >= 0)
                ? min(rc.minScoreThreshold, 100.0)
                : RiskConfig.default.minScoreThreshold,
            maxSingleBarATRPercent: (rc.maxSingleBarATRPercent.isFinite && rc.maxSingleBarATRPercent > 0)
                ? min(rc.maxSingleBarATRPercent, 1_000.0)
                : RiskConfig.default.maxSingleBarATRPercent
        )

        return BacktestConfig(
            symbol: config.symbol,
            market: config.market,
            timeframe: config.timeframe,
            startingBalance: startingBalance,
            riskPercent: riskPercent,
            maxLeverage: maxLeverage,
            feeBps: feeBps,
            slippageBps: slippageBps,
            minConfidence: minConfidence,
            warmupBars: warmupBars,
            enabledExperts: config.enabledExperts,
            weights: sanitizedWeights,
            riskConfig: sanitizedRisk
        )
    }

    private static func sanitizeCandles(_ candles: [Candle]) -> [Candle] {
        var normalized: [Candle] = []
        normalized.reserveCapacity(candles.count)
        var isStrictlyAscending = true
        var prevEpoch = -Double.infinity

        for c in candles {
            let epoch = c.time.timeIntervalSince1970
            guard epoch.isFinite, abs(epoch) < maxSafeEpochSeconds,
                  c.open.isFinite, c.high.isFinite, c.low.isFinite, c.close.isFinite,
                  c.open > 0, c.high > 0, c.low > 0, c.close > 0,
                  c.volume.isFinite, c.volume >= 0 else {
                continue
            }
            let high = max(c.open, max(c.high, c.close))
            let low = min(c.open, min(c.low, c.close))
            let clean = Candle(
                time: c.time,
                open: c.open,
                high: high,
                low: low,
                close: c.close,
                volume: c.volume,
                isClosed: c.isClosed
            )
            if epoch <= prevEpoch {
                isStrictlyAscending = false
            }
            prevEpoch = epoch
            normalized.append(clean)
        }

        if isStrictlyAscending {
            return normalized
        }

        // Deduplicate by timestamp (latest occurrence wins) and sort strictly ascending.
        var byEpoch: [TimeInterval: Candle] = [:]
        byEpoch.reserveCapacity(normalized.count)
        for c in normalized {
            byEpoch[c.time.timeIntervalSince1970] = c
        }
        return byEpoch.keys.sorted().compactMap { byEpoch[$0] }
    }

    private static func isIndicatorSafeWindow(_ window: [Candle]) -> Bool {
        for c in window {
            if c.high > maxIndicatorMagnitude || c.low < minIndicatorPrice || c.volume > maxIndicatorMagnitude {
                return false
            }
        }
        return true
    }

    private static func computeSharpeLikeRatio(tradeReturns: [Double],
                                               startDate: Date,
                                               endDate: Date,
                                               timeframeSeconds: TimeInterval) -> Double? {
        guard tradeReturns.count >= 2 else { return nil }
        let n = Double(tradeReturns.count)
        let mean = tradeReturns.reduce(0.0, +) / n
        guard mean.isFinite else { return nil }

        var sumSq = 0.0
        for r in tradeReturns {
            let d = r - mean
            sumSq += d * d
        }
        let variance = sumSq / (n - 1.0)
        guard variance.isFinite, variance >= 0 else { return nil }
        let stdDev = sqrt(variance)
        guard stdDev.isFinite, stdDev > 1e-12 else { return nil }

        let spanSeconds = max(endDate.timeIntervalSince(startDate), max(60.0, timeframeSeconds))
        let years = max(spanSeconds / (365.25 * 86_400.0), 1.0 / 365.25)
        let tradesPerYear = n / years
        let ratio = (mean / stdDev) * sqrt(tradesPerYear)
        return ratio.isFinite ? ratio : nil
    }

    private static func computeExpertAccuracy(from trades: [BacktestTrade]) -> [ExpertBacktestStat] {
        struct Accumulator {
            var wins = 0
            var losses = 0
            var rSum = 0.0
        }

        var accumulators: [Expert: Accumulator] = [:]

        for trade in trades {
            // Exact parity with PaperTradingEngine.scoreExperts: skip breakevens.
            guard abs(trade.netPnL) > 1e-6 else { continue }
            let tradeWon = trade.netPnL > 0

            for vote in trade.entryVotes {
                guard vote.isActive, !vote.expert.hasVeto, vote.bias != .neutral else { continue }
                let agreed = (vote.bias == trade.side)
                let expertWon = (agreed == tradeWon)
                let attributedR = agreed ? trade.rMultiple : -trade.rMultiple

                var acc = accumulators[vote.expert] ?? Accumulator()
                if expertWon {
                    acc.wins += 1
                } else {
                    acc.losses += 1
                }
                if attributedR.isFinite {
                    acc.rSum = saturateSigned(acc.rSum + attributedR, limit: maxSafeAccumulatorMagnitude, fallbackSign: attributedR)
                }
                accumulators[vote.expert] = acc
            }
        }

        var stats: [ExpertBacktestStat] = []
        for (expert, acc) in accumulators {
            let total = acc.wins + acc.losses
            guard total > 0 else { continue }
            let wr = Double(acc.wins) / Double(total) * 100.0
            let avgR = acc.rSum / Double(total)
            stats.append(ExpertBacktestStat(
                expert: expert,
                sampleCount: total,
                wins: acc.wins,
                losses: acc.losses,
                winRatePercent: wr.isFinite ? wr : 0.0,
                averageR: avgR.isFinite ? avgR : 0.0
            ))
        }

        return stats.sorted { lhs, rhs in
            if lhs.winRatePercent != rhs.winRatePercent {
                return lhs.winRatePercent > rhs.winRatePercent
            }
            if lhs.sampleCount != rhs.sampleCount {
                return lhs.sampleCount > rhs.sampleCount
            }
            if lhs.averageR != rhs.averageR {
                return lhs.averageR > rhs.averageR
            }
            return lhs.expert.rawValue < rhs.expert.rawValue
        }
    }
}
