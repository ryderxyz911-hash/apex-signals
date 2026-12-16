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

    private(set) var signal: CouncilSignal?
    private(set) var context: MarketContext?
    private(set) var isEvaluatingCouncil = false

    private(set) var quantSignal: CouncilSignal?
    private(set) var aiOutcome: AICouncilOutcome?
    private(set) var isAskingAI = false
    private(set) var aiError: String?
    private(set) var lastAlertResult: AlertDispatchResult?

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
    @ObservationIgnored private var councilTask: Task<Void, Never>?

    init(symbol: String, timeframe: Timeframe, market: MarketType) {
        self.symbol = symbol
        self.timeframe = timeframe
        self.market = market
    }

    func attach(_ service: MarketDataService,
                council: CouncilRunner? = nil,
                portfolio: PortfolioStore? = nil,
                alerts: AlertService? = nil) {
        self.service = service
        self.council = council
        self.portfolio = portfolio
        self.alerts = alerts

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
        councilTask?.cancel()
        isLoading = true
        errorMessage = nil
        var attempt = 0
        while !Task.isCancelled {
            do {
                let history = try await service.candles(symbol: symbol, timeframe: timeframe, market: market, limit: 500)
                if Task.isCancelled { break }
                candles = history
                recompute()
                revision += 1
                errorMessage = nil
                isLoading = false

                scheduleCouncilEvaluation()

                for try await live in service.candleStream(symbol: symbol, timeframe: timeframe, market: market) {
                    if !isLive { isLive = true }
                    attempt = 0
                    if !apply(live) { break } // gap detected → re-sync history
                }
            } catch {
                if Task.isCancelled { break }
                if candles.isEmpty { errorMessage = error.localizedDescription }
            }
            isLive = false
            isLoading = false
            if Task.isCancelled { break }
            attempt += 1
            let delay = min(30.0, pow(2.0, Double(min(attempt, 5))))
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        }
        councilTask?.cancel()
        isLive = false
    }

    func refreshCouncil() async {
        await evaluateCouncil()
    }

    /// Manual-only trigger ("Ask the Council"). Never invoked during chart load or timeframe switches.
    @discardableResult
    func askAICouncil(forceRefresh: Bool = false) async -> AICouncilOutcome? {
        guard let council else { return nil }
        guard !isAskingAI else { return aiOutcome }
        isAskingAI = true
        aiError = nil
        defer { isAskingAI = false }

        let weights = portfolio?.effectiveWeights(symbol: symbol, timeframe: timeframe) ?? [:]
        let outcome = await council.askAICouncil(
            symbol: symbol,
            timeframe: timeframe,
            market: market,
            primaryCandles: candles.count >= 30 ? candles : nil,
            weights: weights,
            forceRefresh: forceRefresh
        )
        if let outcome {
            aiOutcome = outcome
            aiError = nil
            signal = outcome.signal
            if let cachedQuant = council.cachedResult(symbol: symbol, market: market, timeframe: timeframe) {
                quantSignal = cachedQuant.signal
                context = cachedQuant.context
            }
            portfolio?.recordSignal(outcome.signal, allowAutoPaperTrade: true)
            signalRevision += 1
            if outcome.signal.isActionable {
                lastAlertResult = await alerts?.handleSignal(outcome.signal)
            }
        } else {
            aiError = council.aiError(symbol: symbol, market: market, timeframe: timeframe)
        }
        return outcome
    }

    private func scheduleCouncilEvaluation() {
        councilTask?.cancel()
        councilTask = Task { [weak self] in
            await self?.evaluateCouncil()
        }
    }

    private func evaluateCouncil() async {
        guard let council, candles.count >= 30 else { return }
        isEvaluatingCouncil = true
        defer { isEvaluatingCouncil = false }
        let weights = portfolio?.effectiveWeights(symbol: symbol, timeframe: timeframe) ?? [:]
        if let result = await council.evaluate(
            symbol: symbol,
            timeframe: timeframe,
            market: market,
            primaryCandles: candles,
            weights: weights
        ) {
            quantSignal = result.signal
            context = result.context
            if aiOutcome == nil {
                signal = result.signal
                signalRevision += 1
            }
            portfolio?.recordSignal(result.signal, allowAutoPaperTrade: true)
            if result.signal.isActionable {
                lastAlertResult = await alerts?.handleSignal(result.signal)
            }
        }
    }

    /// Returns false when the stream skipped candles and history must be reloaded.
    @discardableResult
    func apply(_ c: Candle) -> Bool {
        guard let lastCandle = candles.last else { return true }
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
