import Foundation

// MARK: - AI Council Cache Key & Outcome

struct AICouncilCacheKey: Hashable, Sendable {
    let symbol: String
    let market: MarketType
    let timeframe: Timeframe
    let candleCloseEpoch: Int64
    let provider: AIProvider
    let model: String
}

struct AICouncilOutcome: Sendable {
    let signal: CouncilSignal
    let moderatorSynthesis: String
    let keyRisk: String
    let headlines: [NewsHeadline]
    let fromCache: Bool
    let provider: AIProvider
    let model: String
}

// MARK: - AI Council Orchestrator Actor

actor AICouncilService {
    private let llmClient: LLMClient
    private let newsClient: NewsClient
    private let maxCacheEntries: Int

    private var cache: [AICouncilCacheKey: AICouncilOutcome] = [:]
    private var cacheOrder: [AICouncilCacheKey] = []

    init(llmClient: LLMClient = LLMClient(),
         newsClient: NewsClient = NewsClient(),
         maxCacheEntries: Int = 50) {
        self.llmClient = llmClient
        self.newsClient = newsClient
        self.maxCacheEntries = max(1, maxCacheEntries)
    }

    func clearCache() {
        cache.removeAll()
        cacheOrder.removeAll()
    }

    func evaluate(symbol: String,
                  market: MarketType,
                  timeframe: Timeframe,
                  bundle: IndicatorBundle,
                  context: MarketContext = .empty,
                  htfConfirmations: [HTFAlignment] = [],
                  quantBaseline: CouncilSignal? = nil,
                  enabledExperts: Set<Expert> = Set(Expert.allCases),
                  weights: [Expert: Double] = [:],
                  riskConfig: RiskConfig = .default,
                  provider: AIProvider,
                  model: String,
                  apiKey: String,
                  cryptoPanicToken: String? = nil,
                  forceRefresh: Bool = false) async throws -> AICouncilOutcome {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw AIError.missingAPIKey(provider)
        }

        let baseDirectionalEnabled = Expert.allCases.filter { !$0.hasVeto && enabledExperts.contains($0) }
        guard !baseDirectionalEnabled.isEmpty else {
            throw AIError.badRequest("At least one active directional expert must be enabled for AI Council.")
        }

        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedModel = trimmedModel.isEmpty ? provider.defaultModel : trimmedModel
        let candleCloseEpoch = Self.candleCloseEpoch(for: bundle, timeframe: timeframe)

        let cacheKey = AICouncilCacheKey(
            symbol: symbol,
            market: market,
            timeframe: timeframe,
            candleCloseEpoch: candleCloseEpoch,
            provider: provider,
            model: resolvedModel
        )

        if !forceRefresh, let cached = cache[cacheKey] {
            return AICouncilOutcome(
                signal: cached.signal,
                moderatorSynthesis: cached.moderatorSynthesis,
                keyRisk: cached.keyRisk,
                headlines: cached.headlines,
                fromCache: true,
                provider: cached.provider,
                model: cached.model
            )
        }

        // Fetch news headlines (non-fatal) when .news is enabled
        let newsResult: NewsFeedResult
        if enabledExperts.contains(.news) {
            newsResult = await newsClient.fetchHeadlines(
                symbol: symbol,
                cryptoPanicToken: cryptoPanicToken,
                maxItems: 10
            )
        } else {
            newsResult = NewsFeedResult(headlines: [], sourceName: "Disabled", warning: nil)
        }

        // Never ask the LLM to invent news sentiment when zero headlines were fetched.
        let hasNewsHeadlines = !newsResult.headlines.isEmpty
        let directionalEnabled = baseDirectionalEnabled.filter { $0 != .news || hasNewsHeadlines }
        guard !directionalEnabled.isEmpty else {
            throw AIError.badRequest("At least one active directional expert must be enabled for AI Council.")
        }

        let systemPrompt = Self.buildSystemPrompt(enabledDirectionalExperts: directionalEnabled)
        let userPrompt = Self.buildUserPrompt(
            symbol: symbol,
            market: market,
            timeframe: timeframe,
            bundle: bundle,
            context: context,
            htfConfirmations: htfConfirmations,
            quantBaseline: quantBaseline,
            enabledDirectionalExperts: directionalEnabled,
            newsResult: newsResult
        )

        let request = LLMRequest(
            provider: provider,
            model: resolvedModel,
            apiKey: trimmedKey,
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            expectJSON: true,
            maxTokens: 2048,
            temperature: 0.2
        )

        let response = try await llmClient.complete(request)
        guard let jsonData = JSONExtractor.extractObject(from: response.text) else {
            throw AIError.decoding("AI response did not contain a valid JSON object.")
        }

        let payload: AICouncilResponsePayload
        do {
            payload = try JSONDecoder().decode(AICouncilResponsePayload.self, from: jsonData)
        } catch {
            throw AIError.decoding("Failed to parse AI council JSON: \(error.localizedDescription)")
        }

        func w(_ expert: Expert) -> Double {
            guard let raw = weights[expert] else { return 1.0 }
            if raw.isFinite {
                return max(0.0, min(1_000.0, raw))
            }
            // Negative infinity behaves like a negative weight (0.0); NaN / +Infinity fall back to neutral default 1.0.
            return raw == -.infinity ? 0.0 : 1.0
        }

        // Parse & sanitize directional expert votes. NEVER trust or accept LLM `.risk` votes,
        // and ignore any hallucinated `.news` vote when zero headlines were available.
        let allowedDirectional = Set(directionalEnabled)
        var votesByExpert: [Expert: ExpertVote] = [:]
        for dto in payload.votes {
            guard let expert = Self.parseExpert(dto.expert) else { continue }
            guard !expert.hasVeto else { continue } // Strip any LLM `.risk` attempt
            guard allowedDirectional.contains(expert) else { continue }
            guard votesByExpert[expert] == nil else { continue }

            let clampedScore = dto.score.isFinite ? max(-100.0, min(100.0, dto.score)) : 0.0
            let clampedConfidence = dto.confidence.isFinite ? max(0.0, min(1.0, dto.confidence)) : 0.5
            let cleanReasons = dto.reasons
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let finalReasons = cleanReasons.isEmpty ? ["AI \(expert.name) assessment"] : Array(cleanReasons.prefix(5))

            votesByExpert[expert] = ExpertVote(
                expert: expert,
                score: clampedScore,
                confidence: clampedConfidence,
                weight: w(expert),
                reasons: finalReasons,
                metrics: dto.metrics,
                vetoReason: nil,
                isActive: true
            )
        }

        guard !votesByExpert.isEmpty else {
            throw AIError.decoding("AI response contained no valid directional expert votes.")
        }

        var votes: [ExpertVote] = []
        for expert in Expert.allCases where !expert.hasVeto {
            if let vote = votesByExpert[expert] {
                votes.append(vote)
            } else if expert == .news && enabledExperts.contains(.news) {
                votes.append(NewsExpert.noHeadlinesVote(weight: w(.news), warning: newsResult.warning))
            }
        }

        // Mirror QuantCouncilEngine weighted consensus math
        let activeVotes = votes.filter { $0.isActive && !$0.expert.hasVeto && $0.weight > 0 }
        var weightedSum = 0.0
        var totalWeight = 0.0
        for v in activeVotes {
            let effW = v.weight * (0.5 + 0.5 * v.confidence)
            weightedSum += v.score * effW
            totalWeight += effW
        }
        let rawRatio = (totalWeight > 1e-9 && totalWeight.isFinite) ? (weightedSum / totalWeight) : 0.0
        let rawScore = rawRatio.isFinite ? max(-100.0, min(100.0, rawRatio)) : 0.0

        let proposedSide: SignalSide
        if rawScore >= riskConfig.minScoreThreshold {
            proposedSide = .long
        } else if rawScore <= -riskConfig.minScoreThreshold {
            proposedSide = .short
        } else {
            proposedSide = .neutral
        }

        // MANDATORY on-device RiskManager pass-through — LLM can NEVER bypass veto, ATR SL/TP, or 1.5R minimum!
        let riskEval = RiskManager.evaluate(
            bundle: bundle,
            market: market,
            proposedSide: proposedSide,
            weightedScore: rawScore,
            htfConfirmations: htfConfirmations,
            config: riskConfig,
            enforceVeto: true
        )
        votes.append(riskEval.vote)

        // Overall confidence (0...100), matching QuantCouncilEngine.evaluate
        let confidence: Double
        if activeVotes.isEmpty || proposedSide == .neutral {
            confidence = min(35.0, abs(rawScore))
        } else {
            let agreeing = activeVotes.filter { $0.bias == proposedSide }.count
            let agreementRatio = Double(agreeing) / Double(activeVotes.count)
            let htfBonus: Double
            if htfConfirmations.isEmpty {
                htfBonus = 0.0
            } else {
                let htfAgree = htfConfirmations.filter { $0.bias == proposedSide }.count
                let htfOppose = htfConfirmations.filter { $0.bias == proposedSide.opposite }.count
                htfBonus = Double(htfAgree) * 7.0 - Double(htfOppose) * 10.0
            }
            let base = abs(rawScore) * 0.65 + agreementRatio * 35.0 + htfBonus
            confidence = max(0.0, min(100.0, riskEval.isVetoed ? base * 0.5 : base))
        }

        let finalSide: SignalSide = riskEval.isVetoed ? .neutral : proposedSide

        let summary: String
        if riskEval.isVetoed {
            summary = "\(proposedSide.label) vetoed by Risk Manager: \(riskEval.vetoReasons.first ?? "risk rule")"
        } else if finalSide == .neutral {
            summary = "No clear edge (AI consensus \(String(format: "%+.0f", rawScore))) — standing aside"
        } else {
            let agreeCount = activeVotes.filter { $0.bias == finalSide }.count
            let safeConf = confidence.isFinite ? Int(max(0.0, min(100.0, confidence)).rounded()) : 0
            summary = "AI \(finalSide.label) · \(safeConf)% confidence · \(agreeCount)/\(activeVotes.count) experts aligned"
        }

        let signal = CouncilSignal(
            id: UUID(),
            symbol: symbol,
            market: market,
            timeframe: timeframe,
            timestamp: Date(),
            mode: .ai,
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

        let moderatorSynthesis = payload.moderator?.synthesis.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let keyRisk = payload.moderator?.keyRisk.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let finalSynthesis = moderatorSynthesis.isEmpty ? summary : moderatorSynthesis
        let finalKeyRisk = !keyRisk.isEmpty
            ? keyRisk
            : (riskEval.vetoReasons.first ?? "Invalidation below structural stop-loss level.")

        let outcome = AICouncilOutcome(
            signal: signal,
            moderatorSynthesis: finalSynthesis,
            keyRisk: finalKeyRisk,
            headlines: newsResult.headlines,
            fromCache: false,
            provider: provider,
            model: resolvedModel
        )

        storeInCache(key: cacheKey, outcome: outcome)
        return outcome
    }

    // MARK: - Cache Helpers

    static func candleCloseEpoch(for bundle: IndicatorBundle, timeframe: Timeframe) -> Int64 {
        guard let last = bundle.lastCandle else { return 0 }
        let epoch = last.time.timeIntervalSince1970 + timeframe.seconds
        guard epoch.isFinite, epoch > Double(Int64.min / 2), epoch < Double(Int64.max / 2) else { return 0 }
        return Int64(epoch.rounded())
    }

    private func storeInCache(key: AICouncilCacheKey, outcome: AICouncilOutcome) {
        if cache[key] == nil {
            cacheOrder.append(key)
        }
        cache[key] = outcome
        while cacheOrder.count > maxCacheEntries {
            let evicted = cacheOrder.removeFirst()
            cache.removeValue(forKey: evicted)
        }
    }

    // MARK: - Expert Key Parsing

    private static func parseExpert(_ raw: String) -> Expert? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let direct = Expert(rawValue: cleaned) {
            return direct
        }
        switch cleaned.lowercased().replacingOccurrences(of: "_", with: "").replacingOccurrences(of: "-", with: "").replacingOccurrences(of: " ", with: "") {
        case "trend": return .trend
        case "momentum": return .momentum
        case "priceaction", "smc", "priceactionsmc": return .priceAction
        case "volume", "orderflow", "volumeorderflow": return .volume
        case "sentiment", "psychology", "psychologysentiment": return .sentiment
        case "volatility": return .volatility
        case "news", "headlines": return .news
        case "risk", "riskmanager": return .risk
        default: return nil
        }
    }

    // MARK: - Compact Prompt Construction

    static func buildSystemPrompt(enabledDirectionalExperts: [Expert]) -> String {
        let expertKeys = enabledDirectionalExperts.map(\.rawValue).joined(separator: ", ")
        return """
        You are the Apex Signals AI Crypto Trading Council. Evaluate the provided quantitative indicators, smart-money structure, derivatives context, multi-timeframe alignment, and crypto news headlines from each enabled specialist persona and synthesize a moderator conclusion.

        Rules:
        1. Respond with a single valid JSON object ONLY (no markdown prose outside the JSON).
        2. Score ONLY these enabled experts: [\(expertKeys)].
        3. Do NOT include a "risk" vote or invent stop-loss/take-profit prices — the on-device Risk Manager enforces ATR stops, 1.5R minimum, chop filter, and veto rules deterministically.
        4. Each vote MUST have:
           - "expert": exact key from [\(expertKeys)]
           - "score": number from -100 (strong short) to +100 (strong long), 0 = neutral
           - "confidence": number from 0.0 to 1.0
           - "reasons": 1-3 concise factual bullets citing the provided data
           - "metrics": optional map of concise string key/value highlights
        5. Required JSON schema:
        {
          "votes": [
            {"expert": "trend", "score": 45, "confidence": 0.78, "reasons": ["..."], "metrics": {"Bias": "Bullish"}}
          ],
          "moderator": {
            "synthesis": "2-3 sentence synthesis of expert agreement and edge",
            "keyRisk": "Primary invalidation or macro risk to watch"
          }
        }
        """
    }

    static func buildUserPrompt(symbol: String,
                                market: MarketType,
                                timeframe: Timeframe,
                                bundle: IndicatorBundle,
                                context: MarketContext,
                                htfConfirmations: [HTFAlignment],
                                quantBaseline: CouncilSignal?,
                                enabledDirectionalExperts: [Expert],
                                newsResult: NewsFeedResult) -> String {
        var lines: [String] = []
        lines.append("PAIR: \(symbol) | MARKET: \(market.shortLabel) | TF: \(timeframe.label)")
        lines.append("ENABLED_EXPERTS: \(enabledDirectionalExperts.map(\.rawValue).joined(separator: ", "))")

        if let last = bundle.lastCandle {
            lines.append("LAST_BAR: O=\(fmt(last.open)) H=\(fmt(last.high)) L=\(fmt(last.low)) C=\(fmt(last.close)) V=\(fmt(last.volume, decimals: 1)) closed=\(last.isClosed)")
        }

        let recentBars = bundle.candles.suffix(5)
        if !recentBars.isEmpty {
            let barSummary = recentBars.map { c in
                let chg = c.open > 0 ? (c.close - c.open) / c.open * 100.0 : 0.0
                return "\(fmt(c.close))(\(String(format: "%+.2f%%", chg)))"
            }.joined(separator: ", ")
            lines.append("RECENT_5_CLOSES: \(barSummary)")
        }

        // Core indicators snapshot
        var indParts: [String] = []
        if let e20 = bundle.lastEMA20 { indParts.append("EMA20=\(fmt(e20))") }
        if let e50 = bundle.lastEMA50 { indParts.append("EMA50=\(fmt(e50))") }
        if let e200 = bundle.lastEMA200 { indParts.append("EMA200=\(fmt(e200))") }
        if let rsi = bundle.lastRSI { indParts.append("RSI=\(fmt(rsi, decimals: 1))") }
        if let macd = bundle.lastMACD {
            indParts.append("MACD=\(fmt(macd.macd, decimals: 4))/hist=\(fmt(macd.histogram ?? 0, decimals: 4))")
        }
        if let srsi = bundle.lastStochRSI { indParts.append("StochRSI_K=\(fmt(srsi.k, decimals: 1))") }
        if let atr = bundle.lastATR, let close = bundle.lastClose, close > 0 {
            indParts.append("ATR=\(fmt(atr))(\(fmt(atr / close * 100, decimals: 2))%)")
        }
        if let adx = bundle.lastADX {
            indParts.append("ADX=\(fmt(adx.adx, decimals: 1))(+DI=\(fmt(adx.plusDI, decimals: 1)),-DI=\(fmt(adx.minusDI, decimals: 1)))")
        }
        if let st = bundle.lastSupertrend {
            indParts.append("Supertrend=\(st.isBullish ? "BULL" : "BEAR")@\(fmt(st.value))")
        }
        if let bb = bundle.lastBollinger {
            indParts.append("BB_%B=\(fmt(bb.percentB, decimals: 2)),BW=\(fmt(bb.bandwidth, decimals: 3))")
        }
        if let vwap = bundle.lastVWAP { indParts.append("VWAP=\(fmt(vwap))") }
        if let vr = bundle.lastVolumeRatio { indParts.append("VolRatio=\(fmt(vr, decimals: 2))x") }
        indParts.append("Squeeze=\(bundle.squeeze.justFired ? "FIRED" : (bundle.squeeze.isSqueezing ? "ON(\(bundle.squeeze.barsInSqueeze)b)" : "OFF"))")

        if let lastOBV = bundle.obv.last, let obvEMA = (bundle.obvEMA20.last ?? nil) {
            indParts.append("OBV_vs_EMA=\(lastOBV >= obvEMA ? "ABOVE" : "BELOW")")
        }
        if bundle.cvd.count >= 11 && bundle.candles.count >= 11 {
            let n = bundle.cvd.count
            let recentVol = bundle.candles.suffix(10).map(\.volume).reduce(0, +)
            if recentVol > 0 {
                let cvdDelta = (bundle.cvd[n - 1] - bundle.cvd[n - 11]) / recentVol
                indParts.append("CVD10=\(String(format: "%+.2f", cvdDelta))")
            }
        }
        if !indParts.isEmpty {
            lines.append("INDICATORS: " + indParts.joined(separator: " | "))
        }

        // SMC & Price Action summary
        var smcParts: [String] = []
        if let bias = bundle.structureBias {
            smcParts.append("Bias=\(bias == .bullish ? "BULL" : "BEAR")")
        }
        if let lastEvent = bundle.structureEvents.last {
            smcParts.append("LastEvent=\(lastEvent.kind.rawValue)(\(lastEvent.direction == .bullish ? "BULL" : "BEAR"))@\(fmt(lastEvent.brokenLevel))")
        }
        if let sup = bundle.srZones.first(where: { !$0.isResistance && $0.touches >= 2 }) {
            smcParts.append("NearSupport=\(fmt(sup.price))(\(sup.touches)t)")
        }
        if let res = bundle.srZones.first(where: { $0.isResistance && $0.touches >= 2 }) {
            smcParts.append("NearResist=\(fmt(res.price))(\(res.touches)t)")
        }
        let activeOBs = bundle.orderBlocks.filter { !$0.mitigated }.suffix(2)
        if !activeOBs.isEmpty {
            let obStr = activeOBs.map { "\($0.direction == .bullish ? "Bull" : "Bear")OB[\(fmt($0.low))-\(fmt($0.high))]" }.joined(separator: ",")
            smcParts.append("OBs=\(obStr)")
        }
        let activeFVGs = bundle.fairValueGaps.filter { !$0.mitigated }.suffix(2)
        if !activeFVGs.isEmpty {
            let fvgStr = activeFVGs.map { "\($0.direction == .bullish ? "Bull" : "Bear")FVG[\(fmt($0.low))-\(fmt($0.high))]" }.joined(separator: ",")
            smcParts.append("FVGs=\(fvgStr)")
        }
        if let sweep = bundle.liquiditySweeps.last, bundle.candles.count - sweep.index <= 8 {
            smcParts.append("Sweep=\(sweep.direction == .bullish ? "Bull" : "Bear")@\(fmt(sweep.sweptLevel))")
        }
        let recentPatterns = bundle.candlestickPatterns.suffix(2)
        if !recentPatterns.isEmpty {
            smcParts.append("Patterns=" + recentPatterns.map(\.kind.rawValue).joined(separator: ","))
        }
        if let div = bundle.rsiDivergences.max(by: { $0.endIndex < $1.endIndex }) {
            smcParts.append("RSIDiv=\(div.kind.rawValue)")
        }
        if !smcParts.isEmpty {
            lines.append("SMC: " + smcParts.joined(separator: " | "))
        }

        // Higher-timeframe confirmations
        if !htfConfirmations.isEmpty {
            let htfStr = htfConfirmations.map { h in
                "\(h.timeframe.label):\(h.bias.label)(score=\(String(format: "%+.0f", h.trendScore)),ADX=\(h.adx.map { fmt($0, decimals: 1) } ?? "n/a"))"
            }.joined(separator: " | ")
            lines.append("HTF: \(htfStr)")
        }

        // MarketContext (orderbook, derivatives, Fear & Greed)
        var ctxParts: [String] = []
        if let ob = context.orderBook {
            ctxParts.append("BookImb=\(String(format: "%+.2f", ob.imbalance(levels: 20)))")
            if let sp = ob.spreadPercent { ctxParts.append("Spread=\(fmt(sp, decimals: 4))%") }
        }
        if let fr = context.funding {
            ctxParts.append("Funding=\(String(format: "%+.4f%%", fr.ratePercent))(ann \(String(format: "%+.1f%%", fr.annualizedPercent)))")
        }
        if let oi = context.openInterest {
            let chg = oi.change24hPercent.map { String(format: "%+.1f%%", $0) } ?? "n/a"
            ctxParts.append("OI_USD=\(Format.compact(oi.openInterestUSD))(24h \(chg))")
        }
        if let ls = context.longShort {
            ctxParts.append("L/S=\(fmt(ls.ratio, decimals: 2))(L \(fmt(ls.longPercent, decimals: 1))%)")
        }
        if let liq = context.liquidations, liq.totalUSD > 0 {
            ctxParts.append("Liq=\(Format.compact(liq.totalUSD))(imb \(String(format: "%+.2f", liq.netImbalance)))")
        }
        if let fg = context.fearGreed {
            ctxParts.append("FearGreed=\(fg.value)(\(fg.classification))")
        }
        if !ctxParts.isEmpty {
            lines.append("MARKET_CONTEXT: " + ctxParts.joined(separator: " | "))
        }

        // Quant baseline reference
        if let q = quantBaseline {
            let qVotes = q.activeDirectionalVotes
                .map { "\($0.expert.rawValue):\(String(format: "%+.0f", $0.score.isFinite ? $0.score : 0.0))" }
                .joined(separator: ", ")
            let safeRaw = q.rawScore.isFinite ? q.rawScore : 0.0
            let safeConf = q.confidence.isFinite ? Int(max(0.0, min(100.0, q.confidence)).rounded()) : 0
            lines.append("QUANT_BASELINE: \(q.side.label) raw=\(String(format: "%+.0f", safeRaw)) conf=\(safeConf)% [\(qVotes)]")
        }

        // News headlines
        if !newsResult.headlines.isEmpty {
            lines.append("NEWS_HEADLINES (\(newsResult.sourceName)):")
            for h in newsResult.headlines.prefix(10) {
                let titleSnippet = h.title.count > 160 ? String(h.title.prefix(160)) + "..." : h.title
                let sent = h.sentimentHint.map { " [\($0)]" } ?? ""
                lines.append("- [\(h.source)] \(titleSnippet)\(sent)")
            }
        } else if let warning = newsResult.warning {
            lines.append("NEWS_STATUS: \(warning)")
        }

        lines.append("Return valid JSON matching the schema.")
        return lines.joined(separator: "\n")
    }

    private static func fmt(_ value: Double, decimals: Int? = nil) -> String {
        guard value.isFinite else { return "0" }
        let d = decimals ?? Format.decimals(for: abs(value))
        return String(format: "%.\(d)f", value)
    }
}
