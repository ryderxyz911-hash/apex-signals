import Foundation
import Observation

/// Result of running a full multi-timeframe Quant Council analysis on one pair.
struct CouncilAnalysisResult: Sendable {
    let signal: CouncilSignal
    let bundle: IndicatorBundle
    let context: MarketContext
}

/// Runs multi-timeframe Quant Council evaluations: fetches primary TF + next 2 confirmation TFs +
/// order book / derivatives / Fear & Greed concurrently, then computes the weighted consensus.
@MainActor
@Observable
final class CouncilRunner {
    @ObservationIgnored let market: MarketDataService
    @ObservationIgnored let settings: AppSettings

    /// Latest cached analysis per (symbol, market, timeframe).
    private(set) var latestResults: [String: CouncilAnalysisResult] = [:]
    private(set) var isEvaluating: Set<String> = []
    private(set) var lastError: String?

    init(market: MarketDataService, settings: AppSettings) {
        self.market = market
        self.settings = settings
    }

    static func cacheKey(symbol: String, market: MarketType, timeframe: Timeframe) -> String {
        "\(symbol)|\(market.rawValue)|\(timeframe.rawValue)"
    }

    func cachedResult(symbol: String, market: MarketType, timeframe: Timeframe) -> CouncilAnalysisResult? {
        latestResults[Self.cacheKey(symbol: symbol, market: market, timeframe: timeframe)]
    }

    func cachedSignal(symbol: String, market: MarketType, timeframe: Timeframe) -> CouncilSignal? {
        cachedResult(symbol: symbol, market: market, timeframe: timeframe)?.signal
    }

    /// Latest signal for a symbol in the user's current market & default timeframe (for Markets badges).
    func latestSignal(for symbol: String) -> CouncilSignal? {
        cachedSignal(symbol: symbol, market: settings.marketType, timeframe: settings.defaultTimeframe)
            ?? latestResults.values
                .filter { $0.signal.symbol == symbol && $0.signal.market == settings.marketType }
                .max(by: { $0.signal.timestamp < $1.signal.timestamp })?.signal
    }

    /// Runs a complete multi-timeframe evaluation for `(symbol, timeframe, market)`.
    /// Pass `primaryCandles` when ChartViewModel already holds live candles to avoid redundant REST fetches.
    @discardableResult
    func evaluate(symbol: String,
                  timeframe: Timeframe,
                  market marketType: MarketType,
                  primaryCandles: [Candle]? = nil,
                  weights: [Expert: Double] = [:],
                  riskConfig: RiskConfig = .default) async -> CouncilAnalysisResult? {
        let key = Self.cacheKey(symbol: symbol, market: marketType, timeframe: timeframe)
        isEvaluating.insert(key)
        defer { isEvaluating.remove(key) }

        let service = self.market
        let htfList = timeframe.confirmationTimeframes

        // 1. Fetch primary candles (if not supplied), both confirmation TFs, and MarketContext in parallel.
        async let primaryTask: [Candle]? = {
            if let existing = primaryCandles, existing.count >= 120 { return existing }
            return try? await service.candles(symbol: symbol, timeframe: timeframe, market: marketType, limit: 300)
        }()

        async let contextTask: MarketContext = service.marketContext(symbol: symbol, market: marketType)

        async let htfTask: [HTFAlignment] = {
            await withTaskGroup(of: (Int, HTFAlignment?).self) { group in
                for (idx, htf) in htfList.enumerated() {
                    group.addTask {
                        guard let candles = try? await service.candles(symbol: symbol, timeframe: htf, market: marketType, limit: 220),
                              candles.count >= 30 else { return (idx, nil) }
                        let bundle = IndicatorBundle.compute(from: candles)
                        return (idx, TrendExpert.htfAlignment(timeframe: htf, bundle: bundle))
                    }
                }
                var collected: [(Int, HTFAlignment)] = []
                for await (idx, align) in group {
                    if let align { collected.append((idx, align)) }
                }
                return collected.sorted { $0.0 < $1.0 }.map(\.1)
            }
        }()

        let (candlesOpt, context, htfConfirmations) = await (primaryTask, contextTask, htfTask)
        guard let candles = candlesOpt, candles.count >= 30 else {
            lastError = "Not enough candle history to evaluate \(Symbol.base(of: symbol)) (\(timeframe.label))."
            return nil
        }

        let bundle = IndicatorBundle.compute(from: candles)
        let signal = QuantCouncilEngine.evaluate(
            symbol: symbol,
            market: marketType,
            timeframe: timeframe,
            bundle: bundle,
            context: context,
            htfConfirmations: htfConfirmations,
            enabledExperts: settings.enabledExperts,
            weights: weights,
            riskConfig: riskConfig
        )

        let result = CouncilAnalysisResult(signal: signal, bundle: bundle, context: context)
        latestResults[key] = result
        lastError = nil
        return result
    }
}
