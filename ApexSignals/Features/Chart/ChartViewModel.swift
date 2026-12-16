import Foundation
import Observation

/// Drives one chart screen: initial history, live candle updates, overlays, and live Quant Council signal.
@MainActor
@Observable
final class ChartViewModel {
    let symbol: String
    var timeframe: Timeframe
    var market: MarketType

    private(set) var candles: [Candle] = []
    private(set) var ema20: [Double?] = []
    private(set) var ema50: [Double?] = []
    private(set) var ema200: [Double?] = []
    private(set) var rsi: [Double?] = []
    private(set) var isLoading = false
    private(set) var isLive = false
    private(set) var errorMessage: String?

    private struct ChartScope: Equatable {
        let timeframe: Timeframe
        let market: MarketType
    }

    private(set) var signal: CouncilSignal?
    private(set) var context: MarketContext?

    private(set) var quantSignal: CouncilSignal?
    private(set) var aiOutcome: AICouncilOutcome?
    private(set) var aiError: String?
    private(set) var lastAlertResult: AlertDispatchResult?

    private var localAskingScopes: Set<String> = []
    private var localEvaluatingCounts: [String: Int] = [:]

    /// Increments on every full history load; chart engines redraw everything.
    private(set) var revision = 0
    /// Increments on every live update; chart engines patch the last bar.
    private(set) var liveTick = 0
    /// Increments whenever signal levels change; chart engines redraw Entry/SL/TP lines.
    private(set) var signalRevision = 0

    @ObservationIgnored private var service: MarketDataService?
    @ObservationIgnored private var council: CouncilRunner?
    @ObservationIgnored private var portfolio: PortfolioStore?
    @ObservationIgnored private var alerts: AlertService?
    @ObservationIgnored private var shouldAutoPaperTrade: (() -> Bool)?
    @ObservationIgnored private var onFreshSignal: ((CouncilSignal) async -> Void)?
    @ObservationIgnored private var councilTask: Task<Void, Never>?
    @ObservationIgnored private var attachedScope: ChartScope?
    @ObservationIgnored private var loadedCandlesScope: ChartScope?
    @ObservationIgnored private var scopeGeneration: Int = 0

    init(symbol: String, timeframe: Timeframe, market: MarketType) {
        self.symbol = symbol
        self.timeframe = timeframe
        self.market = market
    }

    var isAskingAI: Bool {
        let key = CouncilRunner.cacheKey(symbol: symbol, market: market, timeframe: timeframe)
        return localAskingScopes.contains(key) || (council?.isAskingAI(symbol: symbol, market: market, timeframe: timeframe) ?? false)
    }

    var isEvaluatingCouncil: Bool {
        let key = CouncilRunner.cacheKey(symbol: symbol, market: market, timeframe: timeframe)
        return (localEvaluatingCounts[key] ?? 0) > 0 || (council?.isEvaluating.contains(key) ?? false)
    }

    func attach(_ service: MarketDataService,
                council: CouncilRunner? = nil,
                portfolio: PortfolioStore? = nil,
                alerts: AlertService? = nil,
                shouldAutoPaperTrade: (() -> Bool)? = nil,
                onFreshSignal: ((CouncilSignal) async -> Void)? = nil) {
        self.service = service
        self.council = council
        self.portfolio = portfolio
        self.alerts = alerts
        self.shouldAutoPaperTrade = shouldAutoPaperTrade
        self.onFreshSignal = onFreshSignal

        let newScope = ChartScope(timeframe: timeframe, market: market)
        let scopeChanged = (attachedScope != nil && attachedScope != newScope)
            || (loadedCandlesScope != nil && loadedCandlesScope != newScope)

        if scopeChanged {
            councilTask?.cancel()
            councilTask = nil
            scopeGeneration &+= 1
            candles = []
            ema20 = []
            ema50 = []
            ema200 = []
            rsi = []
            errorMessage = nil
            isLive = false
            loadedCandlesScope = nil
            revision &+= 1
        }
        attachedScope = newScope

        let cachedQuant = council?.cachedResult(symbol: symbol, market: market, timeframe: timeframe)
        let cachedAI = council?.cachedAIOutcome(symbol: symbol, market: market, timeframe: timeframe)
        self.quantSignal = cachedQuant?.signal
        self.aiOutcome = cachedAI
        self.context = cachedQuant?.context
        self.aiError = council?.aiError(symbol: symbol, market: market, timeframe: timeframe)
        self.lastAlertResult = nil
        self.signal = cachedAI?.signal ?? cachedQuant?.signal
        self.signalRevision += 1
    }

    var last: Candle? { candles.last }
    var source: ExchangeID? { service?.source(for: market) }
    var pricePrecision: Int { Format.decimals(for: last?.close ?? 1) }

    var trend: TrendSnapshot {
        TrendSnapshot.make(close: last?.close, ema20: ema20.last ?? nil, ema50: ema50.last ?? nil,
                           ema200: ema200.last ?? nil, rsi: rsi.last ?? nil)
    }

    /// Actionable trade plan to plot on the chart (or an active open paper position's plan on this pair/TF).
    var displayedPlan: TradePlan? {
        if let sig = signal, sig.isActionable, let plan = sig.tradePlan {
            return plan
        }
        if let open = portfolio?.openPositions.first(where: {
            $0.symbol == symbol && $0.market == market && $0.timeframe == timeframe
        }) {
            let risk = max(abs(open.entryPrice - open.activeStopLoss), open.entryPrice * 0.0001)
            return TradePlan(
                side: open.side,
                entry: open.entryPrice,
                stopLoss: open.activeStopLoss,
                tp1: open.tp1,
                tp2: open.tp2,
                tp3: open.tp3,
                atr: risk / 1.5,
                riskDistancePercent: risk / open.entryPrice * 100,
                riskRewardTP1: abs(open.tp1 - open.entryPrice) / risk,
                riskRewardTP2: abs(open.tp2 - open.entryPrice) / risk,
                riskRewardTP3: abs(open.tp3 - open.entryPrice) / risk,
                spotNote: nil
            )
        }
        return nil
    }

    /// Loads history, evaluates the Quant Council, then streams live candles until cancelled.
    func run() async {
        guard let service else { return }
        let reqScope = ChartScope(timeframe: timeframe, market: market)
        let reqGen = scopeGeneration
        defer {
            if scopeGeneration == reqGen && timeframe == reqScope.timeframe && market == reqScope.market {
                councilTask?.cancel()
                isLive = false
                isLoading = false
            }
        }
        councilTask?.cancel()
        isLoading = true
        errorMessage = nil
        var attempt = 0
        while !Task.isCancelled && scopeGeneration == reqGen && timeframe == reqScope.timeframe && market == reqScope.market {
            do {
                let history = try await service.candles(symbol: symbol, timeframe: reqScope.timeframe, market: reqScope.market, limit: 500)
                guard !Task.isCancelled, scopeGeneration == reqGen, timeframe == reqScope.timeframe, market == reqScope.market else {
                    return
                }
                candles = history
                loadedCandlesScope = reqScope
                recompute()
                revision += 1
                errorMessage = nil
                isLoading = false

                scheduleCouncilEvaluation()

                for try await live in service.candleStream(symbol: symbol, timeframe: reqScope.timeframe, market: reqScope.market) {
                    guard !Task.isCancelled, scopeGeneration == reqGen, timeframe == reqScope.timeframe, market == reqScope.market else {
                        return
                    }
                    if !isLive { isLive = true }
                    attempt = 0
                    if !apply(live) { break } // gap detected → re-sync history
                }
            } catch {
                guard !Task.isCancelled, scopeGeneration == reqGen, timeframe == reqScope.timeframe, market == reqScope.market else {
                    return
                }
                if candles.isEmpty { errorMessage = error.localizedDescription }
            }
            guard !Task.isCancelled, scopeGeneration == reqGen, timeframe == reqScope.timeframe, market == reqScope.market else {
                return
            }
            isLive = false
            isLoading = false
            attempt += 1
            let delay = min(30.0, pow(2.0, Double(min(attempt, 5))))
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        }
    }

    func refreshCouncil() async {
        await evaluateCouncil(allowFetchIfEmpty: true)
    }

    /// Manual-only trigger ("Ask the Council"). Never invoked during chart load or timeframe switches.
    @discardableResult
    func askAICouncil(forceRefresh: Bool = false) async -> AICouncilOutcome? {
        guard let council else { return nil }
        let reqScope = ChartScope(timeframe: timeframe, market: market)
        let reqKey = CouncilRunner.cacheKey(symbol: symbol, market: reqScope.market, timeframe: reqScope.timeframe)

        guard !localAskingScopes.contains(reqKey),
              !council.isAskingAI(symbol: symbol, market: reqScope.market, timeframe: reqScope.timeframe) else {
            return council.cachedAIOutcome(symbol: symbol, market: reqScope.market, timeframe: reqScope.timeframe)
        }

        localAskingScopes.insert(reqKey)
        defer { localAskingScopes.remove(reqKey) }
        if timeframe == reqScope.timeframe && market == reqScope.market {
            aiError = nil
        }

        let validCandles: [Candle]? = (loadedCandlesScope == reqScope && candles.count >= 30) ? candles : nil
        let weights = portfolio?.effectiveWeights(symbol: symbol, timeframe: reqScope.timeframe) ?? [:]
        let outcome = await council.askAICouncil(
            symbol: symbol,
            timeframe: reqScope.timeframe,
            market: reqScope.market,
            primaryCandles: validCandles,
            weights: weights,
            forceRefresh: forceRefresh
        )
        if let outcome {
            let resolvedOutcome = council.cachedAIOutcome(symbol: symbol, market: reqScope.market, timeframe: reqScope.timeframe) ?? outcome
            if timeframe == reqScope.timeframe && market == reqScope.market {
                aiOutcome = resolvedOutcome
                aiError = nil
                signal = resolvedOutcome.signal
                if let cachedQuant = council.cachedResult(symbol: symbol, market: reqScope.market, timeframe: reqScope.timeframe) {
                    quantSignal = cachedQuant.signal
                    context = cachedQuant.context
                }
                signalRevision += 1
            }
            let autoPaper = shouldAutoPaperTrade?() ?? true
            portfolio?.recordSignal(outcome.signal, allowAutoPaperTrade: autoPaper)
            if !outcome.fromCache {
                await onFreshSignal?(outcome.signal)
            }
            if outcome.signal.isActionable {
                let alertRes = await alerts?.handleSignal(outcome.signal)
                if timeframe == reqScope.timeframe && market == reqScope.market {
                    lastAlertResult = alertRes
                }
            }
        } else if timeframe == reqScope.timeframe && market == reqScope.market {
            aiError = council.aiError(symbol: symbol, market: reqScope.market, timeframe: reqScope.timeframe)
        }
        return outcome
    }

    private func scheduleCouncilEvaluation() {
        councilTask?.cancel()
        councilTask = Task { [weak self] in
            await self?.evaluateCouncil()
        }
    }

    private func evaluateCouncil(allowFetchIfEmpty: Bool = false) async {
        guard let council else { return }
        let reqScope = ChartScope(timeframe: timeframe, market: market)
        let reqGen = scopeGeneration
        let reqKey = CouncilRunner.cacheKey(symbol: symbol, market: reqScope.market, timeframe: reqScope.timeframe)
        let validCandles: [Candle]? = (loadedCandlesScope == reqScope && candles.count >= 30) ? candles : nil
        guard allowFetchIfEmpty || validCandles != nil else { return }

        localEvaluatingCounts[reqKey, default: 0] += 1
        defer {
            let remaining = (localEvaluatingCounts[reqKey] ?? 1) - 1
            if remaining <= 0 {
                localEvaluatingCounts.removeValue(forKey: reqKey)
            } else {
                localEvaluatingCounts[reqKey] = remaining
            }
        }

        let weights = portfolio?.effectiveWeights(symbol: symbol, timeframe: reqScope.timeframe) ?? [:]
        let result = await council.evaluate(
            symbol: symbol,
            timeframe: reqScope.timeframe,
            market: reqScope.market,
            primaryCandles: validCandles,
            weights: weights
        )
        guard !Task.isCancelled,
              scopeGeneration == reqGen,
              timeframe == reqScope.timeframe,
              market == reqScope.market else {
            return
        }
        if let result {
            quantSignal = result.signal
            context = result.context
            if aiOutcome == nil {
                signal = result.signal
                signalRevision += 1
            }
            let autoPaper = shouldAutoPaperTrade?() ?? true
            portfolio?.recordSignal(result.signal, allowAutoPaperTrade: autoPaper)
            await onFreshSignal?(result.signal)
            if result.signal.isActionable {
                let alertRes = await alerts?.handleSignal(result.signal)
                if !Task.isCancelled,
                   scopeGeneration == reqGen,
                   timeframe == reqScope.timeframe,
                   market == reqScope.market {
                    lastAlertResult = alertRes
                }
            }
        }
    }

    /// Returns false when the stream skipped candles and history must be reloaded.
    @discardableResult
    func apply(_ c: Candle) -> Bool {
        guard let lastCandle = candles.last else { return true }
        loadedCandlesScope = ChartScope(timeframe: timeframe, market: market)
        var rolledNewBar = false
        if c.time == lastCandle.time {
            candles[candles.count - 1] = c
        } else if c.time > lastCandle.time {
            if c.time.timeIntervalSince(lastCandle.time) > timeframe.seconds * 1.5 { return false }
            var closedPrev = lastCandle
            closedPrev.isClosed = true
            candles[candles.count - 1] = closedPrev
            candles.append(c)
            rolledNewBar = true
            if candles.count > 1000 {
                candles.removeFirst(candles.count - 1000)
                recompute()
                revision += 1
                portfolio?.updateWithCandle(c, symbol: symbol, market: market)
                scheduleCouncilEvaluation()
                return true
            }
        } else {
            return true
        }
        recompute()
        liveTick += 1
        portfolio?.updateWithCandle(c, symbol: symbol, market: market)
        if rolledNewBar {
            scheduleCouncilEvaluation()
        }
        return true
    }

    private func recompute() {
        let closes = candles.map(\.close)
        ema20 = Indicators.ema(closes, period: 20)
        ema50 = Indicators.ema(closes, period: 50)
        ema200 = Indicators.ema(closes, period: 200)
        rsi = Indicators.rsi(closes, period: 14)
    }
}
