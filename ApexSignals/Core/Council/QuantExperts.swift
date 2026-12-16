import Foundation

private func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double {
    min(hi, max(lo, v))
}

// MARK: - 1. Trend Expert

enum TrendExpert {
    static func evaluate(bundle: IndicatorBundle, htf: [HTFAlignment], weight: Double) -> ExpertVote {
        guard let close = bundle.lastClose, bundle.candles.count >= 25 else {
            return ExpertVote(expert: .trend, score: 0, confidence: 0, weight: weight,
                              reasons: ["Not enough candles for trend analysis"], metrics: [:],
                              vetoReason: nil, isActive: false)
        }

        var score = 0.0
        var reasons: [String] = []
        var metrics: [String: String] = [:]

        // EMA 20 / 50 / 200 stack & price position
        let e20 = bundle.lastEMA20
        let e50 = bundle.lastEMA50
        let e200 = bundle.lastEMA200
        var emaAlign = 0
        if let e20 { emaAlign += close >= e20 ? 1 : -1 }
        if let e50 { emaAlign += close >= e50 ? 1 : -1 }
        if let e200 { emaAlign += close >= e200 ? 1 : -1 }

        if let e20, let e50, let e200 {
            if close > e20 && e20 > e50 && e50 > e200 {
                score += 35
                reasons.append("Full bullish EMA stack (Price > 20 > 50 > 200)")
                metrics["EMA Stack"] = "Bullish 3/3"
            } else if close < e20 && e20 < e50 && e50 < e200 {
                score -= 35
                reasons.append("Full bearish EMA stack (Price < 20 < 50 < 200)")
                metrics["EMA Stack"] = "Bearish 3/3"
            } else {
                score += Double(emaAlign) * 9.0
                reasons.append(emaAlign > 0 ? "Price above \(emaAlign)/3 key EMAs" : emaAlign < 0 ? "Price below \(-emaAlign)/3 key EMAs" : "Mixed EMA alignment")
                metrics["EMA Stack"] = "\(emaAlign > 0 ? "+" : "")\(emaAlign)/3"
            }
        } else {
            score += Double(emaAlign) * 12.0
            metrics["EMA Stack"] = "\(emaAlign > 0 ? "+" : "")\(emaAlign)"
        }

        // EMA 20 slope (last 5 bars)
        if bundle.ema20.count >= 6,
           let cur = bundle.ema20.last ?? nil,
           let prev = bundle.ema20[bundle.ema20.count - 6],
           prev > 1e-12 {
            let slopePct = (cur - prev) / prev * 100
            if slopePct > 0.15 { score += 10 }
            else if slopePct < -0.15 { score -= 10 }
        }

        // Supertrend (10, 3.0)
        if let st = bundle.lastSupertrend {
            score += st.isBullish ? 25 : -25
            reasons.append(st.isBullish ? "Supertrend bullish (support \(Format.price(st.value)))"
                                        : "Supertrend bearish (resistance \(Format.price(st.value)))")
            metrics["Supertrend"] = st.isBullish ? "Bullish" : "Bearish"
        }

        // ADX & Directional Indicators (+DI / -DI)
        if let adx = bundle.lastADX {
            metrics["ADX"] = String(format: "%.1f", adx.adx)
            metrics["+DI / -DI"] = String(format: "%.0f / %.0f", adx.plusDI, adx.minusDI)
            let diDiff = adx.plusDI - adx.minusDI
            if adx.adx >= 20 {
                let diScore = clamp(diDiff * 0.85, -22, 22)
                score += diScore
                let strength = adx.adx >= 35 ? "Strong" : "Healthy"
                reasons.append("\(strength) trend (ADX \(String(format: "%.1f", adx.adx)), \(diDiff >= 0 ? "+DI leads" : "-DI leads"))")
            } else if adx.adx < 16 {
                // Dampen trend conviction in sideways chop
                score *= 0.65
                reasons.append("Weak trend strength (ADX \(String(format: "%.1f", adx.adx)))")
            }
        }

        // Higher-timeframe alignment
        if !htf.isEmpty {
            let avgHTF = htf.map(\.trendScore).reduce(0, +) / Double(htf.count)
            let htfBoost = clamp(avgHTF * 0.20, -18, 18)
            score += htfBoost
            let alignedDesc = htf.map { "\($0.timeframe.label) \($0.bias.label)" }.joined(separator: ", ")
            reasons.append("HTF trend: \(alignedDesc)")
            metrics["HTF"] = alignedDesc
        }

        let finalScore = clamp(score, -100, 100)
        let confidence = clamp(0.45 + abs(finalScore) / 180.0, 0.35, 1.0)
        return ExpertVote(expert: .trend, score: finalScore, confidence: confidence, weight: weight,
                          reasons: reasons, metrics: metrics, vetoReason: nil, isActive: true)
    }

    /// Standalone higher-timeframe trend score (used by multi-timeframe confirmation runner).
    static func htfAlignment(timeframe: Timeframe, bundle: IndicatorBundle) -> HTFAlignment {
        let vote = evaluate(bundle: bundle, htf: [], weight: 1.0)
        let bias: SignalSide
        if vote.score >= 15 { bias = .long }
        else if vote.score <= -15 { bias = .short }
        else { bias = .neutral }
        let summary = vote.reasons.first ?? "Neutral structure"
        return HTFAlignment(
            timeframe: timeframe,
            bias: bias,
            trendScore: vote.score,
            adx: bundle.lastADX?.adx,
            supertrendBullish: bundle.lastSupertrend?.isBullish,
            summary: summary
        )
    }
}

// MARK: - 2. Momentum Expert

enum MomentumExpert {
    static func evaluate(bundle: IndicatorBundle, weight: Double) -> ExpertVote {
        guard bundle.candles.count >= 30 else {
            return ExpertVote(expert: .momentum, score: 0, confidence: 0, weight: weight,
                              reasons: ["Not enough candles for momentum analysis"], metrics: [:],
                              vetoReason: nil, isActive: false)
        }

        var score = 0.0
        var reasons: [String] = []
        var metrics: [String: String] = [:]

        // RSI (14)
        if let rsi = bundle.lastRSI {
            metrics["RSI(14)"] = String(format: "%.1f", rsi)
            switch rsi {
            case ..<25:
                score += 28
                reasons.append("RSI deeply oversold (\(String(format: "%.1f", rsi))) — bounce zone")
            case 25..<33:
                score += 18
                reasons.append("RSI oversold (\(String(format: "%.1f", rsi)))")
            case 33..<47:
                score -= 12
                reasons.append("RSI bearish momentum (\(String(format: "%.1f", rsi)))")
            case 53..<68:
                score += 16
                reasons.append("RSI bullish momentum (\(String(format: "%.1f", rsi)))")
            case 68..<78:
                score -= 10
                reasons.append("RSI extended (\(String(format: "%.1f", rsi)))")
            case 78...:
                score -= 26
                reasons.append("RSI overbought exhaustion (\(String(format: "%.1f", rsi)))")
            default:
                reasons.append("RSI neutral (\(String(format: "%.1f", rsi)))")
            }
        }

        // MACD (12, 26, 9)
        let n = bundle.macd.count
        if let cur = bundle.lastMACD, let hist = cur.histogram {
            let prevHist = n >= 2 ? bundle.macd[n - 2]?.histogram : nil
            let rising = prevHist.map { hist > $0 } ?? false
            metrics["MACD Hist"] = String(format: "%+.4f", hist)

            if let prev = prevHist, prev <= 0 && hist > 0 {
                score += 32
                reasons.append("Fresh bullish MACD crossover")
            } else if let prev = prevHist, prev >= 0 && hist < 0 {
                score -= 32
                reasons.append("Fresh bearish MACD crossover")
            } else if hist > 0 {
                score += rising ? 22 : 10
                reasons.append(rising ? "MACD histogram positive & expanding" : "MACD positive (momentum easing)")
            } else if hist < 0 {
                score -= !rising ? 22 : 10
                reasons.append(!rising ? "MACD histogram negative & expanding" : "MACD negative (selling easing)")
            }
        }

        // Stochastic RSI (14, 14, 3, 3)
        let sn = bundle.stochRSI.count
        if let cur = bundle.lastStochRSI, let d = cur.d {
            metrics["StochRSI"] = String(format: "K %.0f / D %.0f", cur.k, d)
            let prev = sn >= 2 ? bundle.stochRSI[sn - 2] : nil
            let crossedUp = (prev.flatMap { p in p.d.map { p.k <= $0 } } ?? false) && cur.k > d
            let crossedDown = (prev.flatMap { p in p.d.map { p.k >= $0 } } ?? false) && cur.k < d

            if crossedUp && cur.k < 35 {
                score += 24
                reasons.append("StochRSI bullish cross out of oversold")
            } else if crossedDown && cur.k > 65 {
                score -= 24
                reasons.append("StochRSI bearish cross out of overbought")
            } else if cur.k < 20 && cur.k > d {
                score += 14
                reasons.append("StochRSI turning up from oversold")
            } else if cur.k > 80 && cur.k < d {
                score -= 14
                reasons.append("StochRSI turning down from overbought")
            }
        }

        // RSI Divergences
        if let latestDiv = bundle.rsiDivergences.max(by: { $0.endIndex < $1.endIndex }) {
            let mag: Double
            switch latestDiv.kind {
            case .regularBullish: mag = 30 * max(0.5, latestDiv.strength)
            case .regularBearish: mag = -30 * max(0.5, latestDiv.strength)
            case .hiddenBullish: mag = 18 * max(0.5, latestDiv.strength)
            case .hiddenBearish: mag = -18 * max(0.5, latestDiv.strength)
            }
            score += mag
            reasons.append(latestDiv.kind.rawValue)
            metrics["Divergence"] = latestDiv.kind.rawValue
        }

        let finalScore = clamp(score, -100, 100)
        let confidence = clamp(0.45 + abs(finalScore) / 170.0, 0.35, 1.0)
        return ExpertVote(expert: .momentum, score: finalScore, confidence: confidence, weight: weight,
                          reasons: reasons, metrics: metrics, vetoReason: nil, isActive: true)
    }
}

// MARK: - 3. Price Action / Smart Money Concepts (SMC) Expert

enum PriceActionExpert {
    static func evaluate(bundle: IndicatorBundle, weight: Double) -> ExpertVote {
        guard let close = bundle.lastClose, bundle.candles.count >= 25 else {
            return ExpertVote(expert: .priceAction, score: 0, confidence: 0, weight: weight,
                              reasons: ["Not enough candles for SMC structure"], metrics: [:],
                              vetoReason: nil, isActive: false)
        }

        let atr = max(bundle.lastATR ?? (close * 0.01), close * 0.0005)
        let lastIdx = bundle.candles.count - 1
        var score = 0.0
        var reasons: [String] = []
        var metrics: [String: String] = [:]

        // Market Structure (BOS / CHoCH)
        if let lastEvent = bundle.structureEvents.last {
            let age = lastIdx - lastEvent.index
            let recency = age <= 12 ? 1.0 : age <= 30 ? 0.7 : 0.45
            let pts = (lastEvent.kind == .choch ? 32.0 : 24.0) * recency
            score += lastEvent.direction == .bullish ? pts : -pts
            let dir = lastEvent.direction == .bullish ? "Bullish" : "Bearish"
            reasons.append("\(dir) \(lastEvent.kind.rawValue) at \(Format.price(lastEvent.brokenLevel))")
            metrics["Structure"] = "\(dir) \(lastEvent.kind.rawValue)"
        } else if let bias = bundle.structureBias {
            score += bias == .bullish ? 14 : -14
            metrics["Structure"] = bias == .bullish ? "Bullish" : "Bearish"
        }

        // Unmitigated Order Block retest
        let activeOBs = bundle.orderBlocks.filter { !$0.mitigated }
        if let bullOB = activeOBs.last(where: { $0.direction == .bullish && close >= $0.low - 0.35 * atr && close <= $0.high + 0.65 * atr }) {
            score += 24
            reasons.append("Testing bullish Order Block (\(Format.price(bullOB.low))–\(Format.price(bullOB.high)))")
            metrics["Order Block"] = "Bullish OB"
        }
        if let bearOB = activeOBs.last(where: { $0.direction == .bearish && close >= $0.low - 0.65 * atr && close <= $0.high + 0.35 * atr }) {
            score -= 24
            reasons.append("Testing bearish Order Block (\(Format.price(bearOB.low))–\(Format.price(bearOB.high)))")
            metrics["Order Block"] = "Bearish OB"
        }

        // Unmitigated Fair Value Gap retest
        let activeFVGs = bundle.fairValueGaps.filter { !$0.mitigated }
        if activeFVGs.contains(where: { $0.direction == .bullish && close >= $0.low - 0.3 * atr && close <= $0.high + 0.4 * atr }) {
            score += 18
            reasons.append("Price retesting unmitigated bullish FVG")
            metrics["FVG"] = "Bullish"
        } else if activeFVGs.contains(where: { $0.direction == .bearish && close >= $0.low - 0.4 * atr && close <= $0.high + 0.3 * atr }) {
            score -= 18
            reasons.append("Price retesting unmitigated bearish FVG")
            metrics["FVG"] = "Bearish"
        }

        // Recent Liquidity Sweep (stop hunt / SFP)
        if let sweep = bundle.liquiditySweeps.last, lastIdx - sweep.index <= 8 {
            score += sweep.direction == .bullish ? 26 : -26
            let label = sweep.direction == .bullish ? "Sell-side liquidity sweep & reclaim" : "Buy-side liquidity sweep & rejection"
            reasons.append("\(label) at \(Format.price(sweep.sweptLevel))")
            metrics["Liquidity"] = sweep.direction == .bullish ? "Bull Sweep" : "Bear Sweep"
        }

        // Nearest Support & Resistance
        let nearestSupport = bundle.srZones.first(where: { !$0.isResistance && $0.touches >= 2 })
        let nearestResistance = bundle.srZones.first(where: { $0.isResistance && $0.touches >= 2 })
        if let sup = nearestSupport, (close - sup.high) <= 0.85 * atr {
            score += 14
            reasons.append("Near \(sup.touches)-touch support (\(Format.price(sup.price)))")
            metrics["Support"] = Format.price(sup.price)
        }
        if let res = nearestResistance, (res.low - close) <= 0.85 * atr {
            score -= 14
            reasons.append("Approaching \(res.touches)-touch resistance (\(Format.price(res.price)))")
            metrics["Resistance"] = Format.price(res.price)
        }

        // Candlestick patterns on last 3 bars
        if let pat = bundle.candlestickPatterns.last(where: { $0.direction != nil && lastIdx - $0.index <= 2 }) {
            let pts: Double
            switch pat.kind {
            case .morningStar, .eveningStar: pts = 20
            case .bullishEngulfing, .bearishEngulfing: pts = 18
            case .hammer, .shootingStar: pts = 14
            case .doji: pts = 0
            }
            score += pat.direction == .bullish ? pts : -pts
            reasons.append("\(pat.kind.rawValue) candle")
            metrics["Pattern"] = pat.kind.rawValue
        }

        if reasons.isEmpty {
            reasons.append("No active SMC zone or pattern at current price")
        }

        let finalScore = clamp(score, -100, 100)
        let confidence = clamp(0.40 + Double(min(reasons.count, 4)) * 0.12 + abs(finalScore) / 250.0, 0.35, 1.0)
        return ExpertVote(expert: .priceAction, score: finalScore, confidence: confidence, weight: weight,
                          reasons: reasons, metrics: metrics, vetoReason: nil, isActive: true)
    }
}

// MARK: - 4. Volume & Order Flow Expert

enum VolumeOrderFlowExpert {
    static func evaluate(bundle: IndicatorBundle, context: MarketContext, weight: Double) -> ExpertVote {
        guard let last = bundle.lastCandle, bundle.candles.count >= 25 else {
            return ExpertVote(expert: .volume, score: 0, confidence: 0, weight: weight,
                              reasons: ["Not enough candles for volume analysis"], metrics: [:],
                              vetoReason: nil, isActive: false)
        }

        let atr = max(bundle.lastATR ?? (last.close * 0.01), last.close * 0.0005)
        var score = 0.0
        var reasons: [String] = []
        var metrics: [String: String] = [:]

        // Volume spike confirmation
        if let vr = bundle.lastVolumeRatio {
            metrics["Vol Ratio"] = String(format: "%.2fx", vr)
            if vr >= 1.6 {
                let dir: Double = last.isBullish ? 1.0 : -1.0
                let mag = clamp((vr - 1.0) * 14.0, 12, 26)
                score += dir * mag
                reasons.append("Volume spike (\(String(format: "%.1fx", vr)) avg) on \(last.isBullish ? "bullish" : "bearish") bar")
            } else if vr < 0.55 {
                reasons.append("Low volume participation (\(String(format: "%.2fx", vr)) avg)")
            }
        }

        // Session VWAP
        if let vwap = bundle.lastVWAP, vwap > 0 {
            let distATR = (last.close - vwap) / atr
            metrics["VWAP"] = Format.price(vwap)
            if distATR > 0.15 && distATR < 3.0 {
                score += 18
                reasons.append("Trading above session VWAP (\(Format.price(vwap)))")
            } else if distATR < -0.15 && distATR > -3.0 {
                score -= 18
                reasons.append("Trading below session VWAP (\(Format.price(vwap)))")
            } else if distATR >= 3.0 {
                score += 6
                reasons.append("Extended well above VWAP")
            } else if distATR <= -3.0 {
                score -= 6
                reasons.append("Extended well below VWAP")
            }
        }

        // OBV vs OBV EMA20
        if let curOBV = bundle.obv.last, let obvEma = bundle.obvEMA20.last ?? nil {
            if curOBV > obvEma {
                score += 16
                reasons.append("OBV trending above 20-EMA (accumulation)")
                metrics["OBV"] = "Accumulating"
            } else if curOBV < obvEma {
                score -= 16
                reasons.append("OBV trending below 20-EMA (distribution)")
                metrics["OBV"] = "Distributing"
            }
        }

        // CVD slope & price/CVD divergence over last 10 bars
        if bundle.cvd.count >= 12 {
            let n = bundle.cvd.count
            let cvdDelta = bundle.cvd[n - 1] - bundle.cvd[n - 11]
            let priceDelta = bundle.candles[n - 1].close - bundle.candles[n - 11].close
            let recentVol = bundle.candles[(n - 10)..<n].map(\.volume).reduce(0, +)
            let normCVD = recentVol > 1e-12 ? cvdDelta / recentVol : 0
            metrics["CVD Bias"] = String(format: "%+.0f%%", normCVD * 100)

            if normCVD > 0.12 {
                score += 20
                reasons.append("Positive CVD buying pressure (\(String(format: "%+.0f%%", normCVD * 100)))")
            } else if normCVD < -0.12 {
                score -= 20
                reasons.append("Negative CVD selling pressure (\(String(format: "%+.0f%%", normCVD * 100)))")
            }
            if priceDelta < -0.5 * atr && normCVD > 0.10 {
                score += 16
                reasons.append("Bullish CVD absorption divergence")
            } else if priceDelta > 0.5 * atr && normCVD < -0.10 {
                score -= 16
                reasons.append("Bearish CVD distribution divergence")
            }
        }

        // Live Order Book Imbalance (top 20 levels)
        if let ob = context.orderBook {
            let imb = ob.imbalance(levels: 20)
            metrics["Book Imb"] = String(format: "%+.0f%%", imb * 100)
            if imb > 0.18 {
                let pts = clamp(imb * 35.0, 8, 25)
                score += pts
                reasons.append("Order book bid-heavy (\(String(format: "%+.0f%%", imb * 100)))")
            } else if imb < -0.18 {
                let pts = clamp(imb * 35.0, -25, -8)
                score += pts
                reasons.append("Order book ask-heavy (\(String(format: "%+.0f%%", imb * 100)))")
            } else {
                reasons.append("Order book balanced (\(String(format: "%+.0f%%", imb * 100)))")
            }
        }

        let finalScore = clamp(score, -100, 100)
        let hasOB = context.orderBook != nil
        let confidence = clamp((hasOB ? 0.55 : 0.42) + abs(finalScore) / 200.0, 0.35, 1.0)
        return ExpertVote(expert: .volume, score: finalScore, confidence: confidence, weight: weight,
                          reasons: reasons, metrics: metrics, vetoReason: nil, isActive: true)
    }
}

// MARK: - 5. Psychology & Sentiment Expert (Contrarian at Extremes)

enum SentimentExpert {
    static func evaluate(bundle: IndicatorBundle, context: MarketContext, weight: Double) -> ExpertVote {
        var score = 0.0
        var reasons: [String] = []
        var metrics: [String: String] = [:]
        var feeds = 0

        // 1. Fear & Greed Index (contrarian extremes)
        if let fng = context.fearGreed {
            feeds += 1
            metrics["Fear & Greed"] = "\(fng.value) (\(fng.classification))"
            switch fng.value {
            case ..<20:
                score += 32
                reasons.append("Extreme Fear (\(fng.value)) — contrarian accumulation zone")
            case 20..<35:
                score += 15
                reasons.append("Fear sentiment (\(fng.value)) — mild contrarian bullish lean")
            case 66..<81:
                score -= 15
                reasons.append("Greed sentiment (\(fng.value)) — crowd leaning long")
            case 81...:
                score -= 32
                reasons.append("Extreme Greed (\(fng.value)) — contrarian distribution risk")
            default:
                reasons.append("Fear & Greed neutral (\(fng.value))")
            }
        }

        // 2. Perpetual Funding Rate (fade overcrowded leverage)
        if let fr = context.funding {
            feeds += 1
            let pct = fr.ratePercent // e.g., 0.01 = 0.01% per 8h
            metrics["Funding"] = String(format: "%+.4f%%", pct)
            if pct >= 0.05 {
                score -= 32
                reasons.append("Extreme positive funding (\(String(format: "%+.3f%%", pct))) — overcrowded longs")
            } else if pct >= 0.025 {
                score -= 16
                reasons.append("Elevated positive funding (\(String(format: "%+.3f%%", pct)))")
            } else if pct <= -0.03 {
                score += 32
                reasons.append("Deep negative funding (\(String(format: "%+.3f%%", pct))) — short squeeze fuel")
            } else if pct <= -0.01 {
                score += 16
                reasons.append("Negative funding (\(String(format: "%+.3f%%", pct))) — shorts paying longs")
            } else {
                reasons.append("Neutral funding (\(String(format: "%+.4f%%", pct)))")
            }
        }

        // 3. Top Trader Long/Short Ratio (contrarian crowding fade)
        if let ls = context.longShort {
            feeds += 1
            metrics["L/S Ratio"] = String(format: "%.2f (%.0f%% L)", ls.ratio, ls.longPercent)
            if ls.ratio >= 2.2 {
                score -= 22
                reasons.append("Crowded long positioning (L/S \(String(format: "%.2f", ls.ratio))) — contrarian bearish")
            } else if ls.ratio >= 1.65 {
                score -= 10
                reasons.append("Long-skewed accounts (L/S \(String(format: "%.2f", ls.ratio)))")
            } else if ls.ratio <= 0.65 {
                score += 22
                reasons.append("Crowded short positioning (L/S \(String(format: "%.2f", ls.ratio))) — contrarian bullish")
            } else if ls.ratio <= 0.85 {
                score += 10
                reasons.append("Short-skewed accounts (L/S \(String(format: "%.2f", ls.ratio)))")
            }
        }

        // 4. Open Interest 24h Change
        if let oi = context.openInterest {
            feeds += 1
            let chgStr = oi.change24hPercent.map { Format.percent($0) } ?? "n/a"
            metrics["Open Int"] = "$\(Format.compact(oi.openInterestUSD)) (\(chgStr))"
            if let chg = oi.change24hPercent {
                let priceRising: Bool = {
                    guard bundle.candles.count >= 12 else { return true }
                    return bundle.candles.last!.close >= bundle.candles[bundle.candles.count - 12].close
                }()
                if chg > 8.0 && (context.funding?.ratePercent ?? 0) > 0.025 {
                    score -= 15
                    reasons.append("OI surging \(Format.percent(chg)) with high funding — flush risk")
                } else if chg > 8.0 && (context.funding?.ratePercent ?? 0) < -0.01 {
                    score += 15
                    reasons.append("OI surging \(Format.percent(chg)) with negative funding — short squeeze setup")
                } else if chg < -6.0 && !priceRising {
                    score += 12
                    reasons.append("Leverage flushed (OI \(Format.percent(chg))) — cleaner rebound base")
                } else if chg > 3.0 {
                    score += priceRising ? 8 : -8
                    reasons.append("Rising OI (\(Format.percent(chg))) confirming \(priceRising ? "upward" : "downward") flow")
                }
            }
        }

        // 5. Recent Liquidations (contrarian capitulation fade)
        if let liq = context.liquidations, liq.totalUSD >= 10_000 {
            feeds += 1
            metrics["Liquidations"] = "L $\(Format.compact(liq.longLiquidatedUSD)) / S $\(Format.compact(liq.shortLiquidatedUSD))"
            if liq.netImbalance <= -0.35 {
                score += 18
                reasons.append("Heavy long liquidations ($\(Format.compact(liq.longLiquidatedUSD))) — contrarian flush bounce")
            } else if liq.netImbalance >= 0.35 {
                score -= 14
                reasons.append("Short liquidation cascade ($\(Format.compact(liq.shortLiquidatedUSD))) — squeeze extended")
            }
        }

        guard feeds > 0 else {
            return ExpertVote(expert: .sentiment, score: 0, confidence: 0, weight: weight,
                              reasons: ["Sentiment & derivatives feeds unavailable"], metrics: [:],
                              vetoReason: nil, isActive: false)
        }

        let finalScore = clamp(score, -100, 100)
        let dataCoverage = Double(feeds) / 5.0
        let confidence = clamp(0.30 + dataCoverage * 0.45 + abs(finalScore) / 300.0, 0.30, 1.0)
        return ExpertVote(expert: .sentiment, score: finalScore, confidence: confidence, weight: weight,
                          reasons: reasons, metrics: metrics, vetoReason: nil, isActive: true)
    }
}

// MARK: - 6. Volatility Expert

enum VolatilityExpert {
    static func evaluate(bundle: IndicatorBundle, weight: Double) -> ExpertVote {
        guard let close = bundle.lastClose, let bb = bundle.lastBollinger, bundle.candles.count >= 25 else {
            return ExpertVote(expert: .volatility, score: 0, confidence: 0, weight: weight,
                              reasons: ["Not enough candles for volatility analysis"], metrics: [:],
                              vetoReason: nil, isActive: false)
        }

        var score = 0.0
        var reasons: [String] = []
        var metrics: [String: String] = [:]

        metrics["BB %B"] = String(format: "%.2f", bb.percentB)
        metrics["BB Width"] = String(format: "%.2f%%", bb.bandwidth * 100)
        if let atr = bundle.lastATR, close > 0 {
            metrics["ATR%"] = String(format: "%.2f%%", atr / close * 100)
        }

        // 1. Bollinger / Keltner Squeeze Breakout
        let sq = bundle.squeeze
        if sq.justFired {
            let dir: Double = sq.momentum >= 0 ? 1.0 : -1.0
            score += dir * 48
            reasons.append("Squeeze breakout fired \(sq.momentum >= 0 ? "bullish" : "bearish") after \(sq.barsInSqueeze) bars")
            metrics["Squeeze"] = sq.momentum >= 0 ? "Fired Bull" : "Fired Bear"
        } else if sq.isSqueezing {
            let lean = clamp(sq.momentum * 24.0, -16, 16)
            score += lean
            reasons.append("Volatility squeeze active (\(sq.barsInSqueeze) bars) — breakout coiling")
            metrics["Squeeze"] = "Coiling (\(sq.barsInSqueeze))"
        } else {
            metrics["Squeeze"] = "Normal"
        }

        // 2. Bollinger %B (regime-aware: trend-walk vs mean-reversion)
        let isTrending = (bundle.lastADX?.adx ?? 0) >= 22
        if isTrending {
            if bb.percentB > 0.85 {
                score += 22
                reasons.append("Walking upper Bollinger Band in active trend")
            } else if bb.percentB < 0.15 {
                score -= 22
                reasons.append("Walking lower Bollinger Band in active trend")
            } else if bb.percentB > 0.55 {
                score += 10
            } else if bb.percentB < 0.45 {
                score -= 10
            }
        } else {
            if bb.percentB < 0.08 {
                score += 28
                reasons.append("Stretched below lower Bollinger Band — mean-reversion long")
            } else if bb.percentB > 0.92 {
                score -= 28
                reasons.append("Stretched above upper Bollinger Band — mean-reversion short")
            } else if bb.percentB < 0.25 {
                score += 12
                reasons.append("Near lower Bollinger Band")
            } else if bb.percentB > 0.75 {
                score -= 12
                reasons.append("Near upper Bollinger Band")
            }
        }

        // 3. ATR Volatility Expansion confirmation
        let recentATRs = bundle.atr.suffix(20).compactMap { $0 }
        if let curATR = bundle.lastATR, recentATRs.count >= 10, let last = bundle.lastCandle {
            let avgATR = recentATRs.reduce(0, +) / Double(recentATRs.count)
            if avgATR > 1e-12 && curATR > avgATR * 1.25 {
                let dir: Double = last.isBullish ? 1.0 : -1.0
                score += dir * 14
                reasons.append("ATR expanding (\(String(format: "%.2fx", curATR / avgATR)) avg) with \(last.isBullish ? "bullish" : "bearish") impulse")
            }
        }

        if reasons.isEmpty {
            reasons.append("Normal volatility regime (BB %B \(String(format: "%.2f", bb.percentB)))")
        }

        let finalScore = clamp(score, -100, 100)
        let confidence = clamp(0.42 + (sq.justFired ? 0.25 : 0) + abs(finalScore) / 220.0, 0.35, 1.0)
        return ExpertVote(expert: .volatility, score: finalScore, confidence: confidence, weight: weight,
                          reasons: reasons, metrics: metrics, vetoReason: nil, isActive: true)
    }
}

// MARK: - 7. News Expert (AI Mode Only)

enum NewsExpert {
    static func quantPlaceholder(weight: Double) -> ExpertVote {
        ExpertVote(expert: .news,
                   score: 0,
                   confidence: 0,
                   weight: weight,
                   reasons: ["Crypto headline analysis activates in AI Council mode — tap Ask the Council."],
                   metrics: ["Mode": "AI Only"],
                   vetoReason: nil,
                   isActive: false)
    }

    static func noHeadlinesVote(weight: Double, warning: String? = nil) -> ExpertVote {
        let reason = warning?.isEmpty == false
            ? "News feed unavailable (\(warning!)) — standing aside on headlines."
            : "No recent crypto headlines available for this pair."
        return ExpertVote(expert: .news,
                          score: 0,
                          confidence: 0,
                          weight: weight,
                          reasons: [reason],
                          metrics: ["Headlines": "0"],
                          vetoReason: nil,
                          isActive: false)
    }
}
