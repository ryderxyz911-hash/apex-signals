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
    @ObservationIgnored let aiService: AICouncilService
    @ObservationIgnored let secretStore: any SecretStore

    /// Latest cached Quant analysis per (symbol, market, timeframe).
    private(set) var latestResults: [String: CouncilAnalysisResult] = [:]
    private(set) var isEvaluating: Set<String> = []
    private(set) var lastError: String?

    /// Latest cached AI Council outcomes per (symbol, market, timeframe), kept separate from Quant baseline.
    private(set) var latestAIOutcomes: [String: AICouncilOutcome] = [:]
    private(set) var aiLoadingKeys: Set<String> = []
    private(set) var aiErrors: [String: String] = [:]
    @ObservationIgnored private var evaluatingCounts: [String: Int] = [:]

    init(market: MarketDataService,
         settings: AppSettings,
         aiService: AICouncilService = AICouncilService(),
         secretStore: any SecretStore = KeychainSecretStore()) {
        self.market = market
        self.settings = settings
        self.aiService = aiService
        self.secretStore = secretStore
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

    func cachedAIOutcome(symbol: String, market: MarketType, timeframe: Timeframe) -> AICouncilOutcome? {
        latestAIOutcomes[Self.cacheKey(symbol: symbol, market: market, timeframe: timeframe)]
    }

    func isAskingAI(symbol: String, market: MarketType, timeframe: Timeframe) -> Bool {
        aiLoadingKeys.contains(Self.cacheKey(symbol: symbol, market: market, timeframe: timeframe))
    }

    func aiError(symbol: String, market: MarketType, timeframe: Timeframe) -> String? {
        aiErrors[Self.cacheKey(symbol: symbol, market: market, timeframe: timeframe)]
    }

    /// Latest signal for a symbol in the user's current market & default timeframe (for Markets badges).
    func latestSignal(for symbol: String) -> CouncilSignal? {
        cachedSignal(symbol: symbol, market: settings.marketType, timeframe: settings.defaultTimeframe)
            ?? latestResults.values
                .filter { $0.signal.symbol == symbol && $0.signal.market == settings.marketType }
                .max(by: { $0.signal.timestamp < $1.signal.timestamp })?.signal
    }

    /// Runs a complete multi-timeframe Quant evaluation for `(symbol, timeframe, market)`.
    /// Pass `primaryCandles` when ChartViewModel already holds live candles to avoid redundant REST fetches.
    /// Always 100% Quant-only (AI Council is strictly manual-trigger via `askAICouncil`).
    @discardableResult
    func evaluate(symbol: String,
                  timeframe: Timeframe,
                  market marketType: MarketType,
                  primaryCandles: [Candle]? = nil,
                  weights: [Expert: Double] = [:],
                  riskConfig: RiskConfig = .default) async -> CouncilAnalysisResult? {
        let key = Self.cacheKey(symbol: symbol, market: marketType, timeframe: timeframe)
        evaluatingCounts[key, default: 0] += 1
        isEvaluating.insert(key)
        defer {
            let remaining = (evaluatingCounts[key] ?? 1) - 1
            if remaining <= 0 {
                evaluatingCounts.removeValue(forKey: key)
                isEvaluating.remove(key)
            } else {
                evaluatingCounts[key] = remaining
            }
        }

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
        guard !Task.isCancelled else { return nil }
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

    /// Manual-only AI Council trigger ("Ask the Council"). Never auto-invoked on chart/tab load.
    /// Preserves the Quant baseline in `latestResults` without clobbering it.
    @discardableResult
    func askAICouncil(symbol: String,
                      timeframe: Timeframe,
                      market marketType: MarketType,
                      primaryCandles: [Candle]? = nil,
                      baseline: CouncilAnalysisResult? = nil,
                      weights: [Expert: Double] = [:],
                      riskConfig: RiskConfig = .default,
                      forceRefresh: Bool = false) async -> AICouncilOutcome? {
        let key = Self.cacheKey(symbol: symbol, market: marketType, timeframe: timeframe)
        guard !aiLoadingKeys.contains(key) else {
            return latestAIOutcomes[key]
        }

        let provider = settings.aiProvider
        let model = settings.model(for: provider)
        let apiKey = (secretStore.get(provider.keychainAccount) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiKey.isEmpty else {
            aiErrors[key] = AIError.missingAPIKey(provider).localizedDescription
            return nil
        }

        aiLoadingKeys.insert(key)
        aiErrors[key] = nil
        defer { aiLoadingKeys.remove(key) }

        let resolvedBaseline: CouncilAnalysisResult
        if let provided = baseline {
            resolvedBaseline = provided
        } else if !forceRefresh, let cached = latestResults[key] {
            resolvedBaseline = cached
        } else if let computed = await evaluate(
            symbol: symbol,
            timeframe: timeframe,
            market: marketType,
            primaryCandles: primaryCandles,
            weights: weights,
            riskConfig: riskConfig
        ) {
            resolvedBaseline = computed
        } else {
            if Task.isCancelled { return nil }
            aiErrors[key] = lastError ?? "Unable to compute Quant baseline for \(Symbol.base(of: symbol))."
            return nil
        }

        let cryptoPanicToken = secretStore.get(Keychain.Account.cryptoPanicToken)

        do {
            let outcome = try await aiService.evaluate(
                symbol: symbol,
                market: marketType,
                timeframe: timeframe,
                bundle: resolvedBaseline.bundle,
                context: resolvedBaseline.context,
                htfConfirmations: resolvedBaseline.signal.htfConfirmations,
                quantBaseline: resolvedBaseline.signal,
                enabledExperts: settings.enabledExperts,
                weights: weights,
                riskConfig: riskConfig,
                provider: provider,
                model: model,
                apiKey: apiKey,
                cryptoPanicToken: cryptoPanicToken,
                forceRefresh: forceRefresh
            )
            latestAIOutcomes[key] = outcome
            aiErrors[key] = nil
            return outcome
        } catch is CancellationError {
            return nil
        } catch {
            aiErrors[key] = error.localizedDescription
            return nil
        }
    }
}
