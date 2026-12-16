import Foundation

// MARK: - 8. Risk Manager (Veto Power + ATR/Structure SL & TP1–TP3)

enum RiskManager {
    struct Evaluation: Sendable {
        let vote: ExpertVote
        let tradePlan: TradePlan?
        let vetoReasons: [String]
        var isVetoed: Bool { !vetoReasons.isEmpty }
    }

    static func evaluate(bundle: IndicatorBundle,
                         market: MarketType,
                         proposedSide: SignalSide,
                         weightedScore: Double,
                         htfConfirmations: [HTFAlignment],
                         config: RiskConfig = .default,
                         enforceVeto: Bool = true) -> Evaluation {
        guard let close = bundle.lastClose, close > 0 else {
            let vote = ExpertVote(expert: .risk, score: 0, confidence: 0, weight: 1,
                                  reasons: ["No price data available"], metrics: [:],
                                  vetoReason: nil, isActive: false)
            return Evaluation(vote: vote, tradePlan: nil, vetoReasons: [])
        }

        let atr = max(bundle.lastATR ?? (close * 0.015), close * 0.001)
        let atrPct = atr / close * 100
        let adx = bundle.lastADX?.adx

        var metrics: [String: String] = [
            "ATR%": String(format: "%.2f%%", atrPct)
        ]
        if let adx { metrics["ADX"] = String(format: "%.1f", adx) }

        // Below conviction threshold -> Neutral (not a veto, simply no setup yet).
        guard proposedSide != .neutral, abs(weightedScore) >= config.minScoreThreshold else {
            let reason = "Council score (\(String(format: "%+.0f", weightedScore))) below ±\(Int(config.minScoreThreshold)) threshold — no trade"
            let vote = ExpertVote(expert: .risk, score: 0, confidence: 0.7, weight: 1,
                                  reasons: [reason], metrics: metrics, vetoReason: nil, isActive: true)
            return Evaluation(vote: vote, tradePlan: nil, vetoReasons: [])
        }

        // 1. Compute ATR + Structure-aware SL & TP1–TP3
        let plan = buildTradePlan(entry: close, side: proposedSide, atr: atr, bundle: bundle, market: market)
        metrics["R:R TP1"] = String(format: "%.2fR", plan.riskRewardTP1)
        metrics["SL Dist"] = String(format: "%.2f%%", plan.riskDistancePercent)

        var vetoes: [String] = []
        var notes: [String] = []

        // 2. Chop filter (low ADX without an active squeeze breakout)
        if let adx, adx < config.minTrendADX && !bundle.squeeze.justFired {
            vetoes.append("Choppy market (ADX \(String(format: "%.1f", adx)) < \(Int(config.minTrendADX))) — wait for trend or squeeze fire")
        }

        // 3. Higher-timeframe conflict check
        let opposingHTFs = htfConfirmations.filter { $0.bias == proposedSide.opposite && abs($0.trendScore) >= 20 }
        if htfConfirmations.count >= 2 && opposingHTFs.count == htfConfirmations.count {
            let labels = opposingHTFs.map(\.timeframe.label).joined(separator: " & ")
            vetoes.append("Higher-timeframe conflict: \(labels) both oppose \(proposedSide.label)")
        } else if htfConfirmations.count == 1, let only = opposingHTFs.first, abs(only.trendScore) >= 35 {
            vetoes.append("Higher-timeframe conflict: \(only.timeframe.label) strongly opposes \(proposedSide.label)")
        }

        // 4. Minimum Risk/Reward >= 1.5R check
        if plan.riskRewardTP1 < config.minRiskReward {
            vetoes.append(String(format: "R:R %.2f:1 below %.1f:1 minimum (nearby opposing S/R)", plan.riskRewardTP1, config.minRiskReward))
        }

        // 5. Extreme volatility spike guard
        if atrPct > config.maxSingleBarATRPercent {
            vetoes.append(String(format: "Abnormal volatility spike (ATR %.1f%% > %.0f%% cap)", atrPct, config.maxSingleBarATRPercent))
        }

        let effectiveVetoes = enforceVeto ? vetoes : []
        if effectiveVetoes.isEmpty {
            notes.append(String(format: "Approved: SL %.2f%% away · TP1 %.2fR · TP2 %.2fR · TP3 %.2fR",
                                plan.riskDistancePercent, plan.riskRewardTP1, plan.riskRewardTP2, plan.riskRewardTP3))
            if let spotNote = plan.spotNote { notes.append(spotNote) }
            if !enforceVeto && !vetoes.isEmpty {
                notes.append("Risk Manager veto disabled in Settings (\(vetoes.count) warning(s) bypassed)")
            }
        } else {
            notes = effectiveVetoes
        }

        let vote = ExpertVote(
            expert: .risk,
            score: effectiveVetoes.isEmpty ? (proposedSide == .long ? 25 : -25) : 0,
            confidence: 0.95,
            weight: 1.0,
            reasons: notes,
            metrics: metrics,
            vetoReason: effectiveVetoes.first,
            isActive: enforceVeto
        )
        return Evaluation(vote: vote, tradePlan: plan, vetoReasons: effectiveVetoes)
    }

    static func buildTradePlan(entry: Double,
                               side: SignalSide,
                               atr: Double,
                               bundle: IndicatorBundle,
                               market: MarketType) -> TradePlan {
        let minStop = atr * 1.1
        let defaultStop = atr * 1.6
        let maxStop = atr * 2.8

        let stopDistance: Double
        if side == .long {
            // Look for a recent swing low below entry inside a sensible stop corridor
            let candidate = bundle.swings
                .filter { !$0.isHigh && $0.price < entry }
                .suffix(8)
                .map { (entry - $0.price) + 0.25 * atr }
                .filter { $0 >= minStop && $0 <= maxStop }
                .min()
            stopDistance = candidate ?? defaultStop
        } else {
            let candidate = bundle.swings
                .filter { $0.isHigh && $0.price > entry }
                .suffix(8)
                .map { ($0.price - entry) + 0.25 * atr }
                .filter { $0 >= minStop && $0 <= maxStop }
                .min()
            stopDistance = candidate ?? defaultStop
        }

        let safeStopDist = max(stopDistance, entry * 0.002)
        let sl = side == .long ? max(entry * 0.01, entry - safeStopDist) : entry + safeStopDist
        let actualRisk = max(abs(entry - sl), entry * 0.0001)

        // Default ATR R-multiple targets
        var tp1Dist = actualRisk * 1.6
        let tp2Dist = actualRisk * 2.6
        let tp3Dist = actualRisk * 4.0

        // Check if a strong opposing S/R zone (>= 3 touches) sits directly in the way of TP1
        if side == .long {
            if let blocker = bundle.srZones.first(where: { $0.isResistance && $0.touches >= 3 && $0.low > entry }) {
                let room = max(0, blocker.low - entry - 0.1 * atr)
                if room < tp1Dist && room > 0 {
                    tp1Dist = room
                }
            }
        } else {
            if let blocker = bundle.srZones.first(where: { !$0.isResistance && $0.touches >= 3 && $0.high < entry }) {
                let room = max(0, entry - blocker.high - 0.1 * atr)
                if room < tp1Dist && room > 0 {
                    tp1Dist = room
                }
            }
        }

        let tp1 = side == .long ? entry + tp1Dist : max(entry * 0.01, entry - tp1Dist)
        let tp2 = side == .long ? entry + tp2Dist : max(entry * 0.01, entry - tp2Dist)
        let tp3 = side == .long ? entry + tp3Dist : max(entry * 0.01, entry - tp3Dist)

        let rr1 = abs(tp1 - entry) / actualRisk
        let rr2 = abs(tp2 - entry) / actualRisk
        let rr3 = abs(tp3 - entry) / actualRisk
        let riskPct = actualRisk / entry * 100

        let spotNote: String? = (market == .spot && side == .short)
            ? "Spot mode: bearish alert / hedge reference (switch to Perpetual to short)"
            : nil

        return TradePlan(
            side: side,
            entry: entry,
            stopLoss: sl,
            tp1: tp1,
            tp2: tp2,
            tp3: tp3,
            atr: atr,
            riskDistancePercent: riskPct,
            riskRewardTP1: rr1,
            riskRewardTP2: rr2,
            riskRewardTP3: rr3,
            spotNote: spotNote
        )
    }
}

// MARK: - Quant Council Engine

enum QuantCouncilEngine {
    static func evaluate(symbol: String,
                         market: MarketType,
                         timeframe: Timeframe,
                         bundle: IndicatorBundle,
                         context: MarketContext = .empty,
                         htfConfirmations: [HTFAlignment] = [],
                         enabledExperts: Set<Expert> = Set(Expert.allCases),
                         weights: [Expert: Double] = [:],
                         riskConfig: RiskConfig = .default,
                         timestamp: Date = Date()) -> CouncilSignal {
        func w(_ expert: Expert) -> Double {
            max(0.0, weights[expert] ?? 1.0)
        }

        var votes: [ExpertVote] = []

        if enabledExperts.contains(.trend) {
            votes.append(TrendExpert.evaluate(bundle: bundle, htf: htfConfirmations, weight: w(.trend)))
        }
        if enabledExperts.contains(.momentum) {
            votes.append(MomentumExpert.evaluate(bundle: bundle, weight: w(.momentum)))
        }
        if enabledExperts.contains(.priceAction) {
            votes.append(PriceActionExpert.evaluate(bundle: bundle, weight: w(.priceAction)))
        }
        if enabledExperts.contains(.volume) {
            votes.append(VolumeOrderFlowExpert.evaluate(bundle: bundle, context: context, weight: w(.volume)))
        }
        if enabledExperts.contains(.sentiment) {
            votes.append(SentimentExpert.evaluate(bundle: bundle, context: context, weight: w(.sentiment)))
        }
        if enabledExperts.contains(.volatility) {
            votes.append(VolatilityExpert.evaluate(bundle: bundle, weight: w(.volatility)))
        }
        if enabledExperts.contains(.news) {
            votes.append(NewsExpert.quantPlaceholder(weight: w(.news)))
        }

        // Weighted consensus across active, non-veto experts
        let activeVotes = votes.filter { $0.isActive && !$0.expert.hasVeto && $0.weight > 0 }
        var weightedSum = 0.0
        var totalWeight = 0.0
        for v in activeVotes {
            let effW = v.weight * (0.5 + 0.5 * v.confidence)
            weightedSum += v.score * effW
            totalWeight += effW
        }
        let rawScore = totalWeight > 1e-9 ? max(-100, min(100, weightedSum / totalWeight)) : 0

        let proposedSide: SignalSide
        if rawScore >= riskConfig.minScoreThreshold {
            proposedSide = .long
        } else if rawScore <= -riskConfig.minScoreThreshold {
            proposedSide = .short
        } else {
            proposedSide = .neutral
        }

        // Risk Manager evaluation (veto active when .risk is enabled)
        let riskEnabled = enabledExperts.contains(.risk)
        let riskEval = RiskManager.evaluate(
            bundle: bundle,
            market: market,
            proposedSide: proposedSide,
            weightedScore: rawScore,
            htfConfirmations: htfConfirmations,
            config: riskConfig,
            enforceVeto: riskEnabled
        )
        votes.append(riskEval.vote)

        // Overall confidence (0...100): magnitude + agreement + HTF confirmation
        let confidence: Double
        if activeVotes.isEmpty || proposedSide == .neutral {
            confidence = min(35, abs(rawScore))
        } else {
            let agreeing = activeVotes.filter { $0.bias == proposedSide }.count
            let agreementRatio = Double(agreeing) / Double(activeVotes.count)
            let htfBonus: Double
            if htfConfirmations.isEmpty {
                htfBonus = 0
            } else {
                let htfAgree = htfConfirmations.filter { $0.bias == proposedSide }.count
                let htfOppose = htfConfirmations.filter { $0.bias == proposedSide.opposite }.count
                htfBonus = Double(htfAgree) * 7.0 - Double(htfOppose) * 10.0
            }
            let base = abs(rawScore) * 0.65 + agreementRatio * 35.0 + htfBonus
            confidence = max(0, min(100, riskEval.isVetoed ? base * 0.5 : base))
        }

        let finalSide: SignalSide = riskEval.isVetoed ? .neutral : proposedSide

        let summary: String
        if riskEval.isVetoed {
            summary = "\(proposedSide.label) vetoed by Risk Manager: \(riskEval.vetoReasons.first ?? "risk rule")"
        } else if finalSide == .neutral {
            summary = "No clear edge (consensus \(String(format: "%+.0f", rawScore))) — standing aside"
        } else {
            let agreeCount = activeVotes.filter { $0.bias == finalSide }.count
            summary = "\(finalSide.label) · \(Int(confidence.rounded()))% confidence · \(agreeCount)/\(activeVotes.count) experts aligned"
        }

        return CouncilSignal(
            id: UUID(),
            symbol: symbol,
            market: market,
            timeframe: timeframe,
            timestamp: timestamp,
            mode: .quant,
            side: finalSide,
            proposedSide: proposedSide,
            rawScore: rawScore,
            confidence: confidence,
            votes: votes,
            htfConfirmations: htfConfirmations,
            tradePlan: riskEval.tradePlan,
            vetoReasons: riskEval.vetoReasons,
            isVetoed: riskEval.isVetoed,
            summary: summary
        )
    }
}
