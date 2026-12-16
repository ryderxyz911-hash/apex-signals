import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Observation

/// One ranked setup produced by the Top-50 Quant Setup Scanner.
/// Stored property order is locked to match `PROJECT.md` Interface Contracts.
struct ScanResult: Identifiable, Hashable, Sendable {
    let id: String
    let ticker: Ticker
    let signal: CouncilSignal
    let rank: Int
    let scannedAt: Date

    var symbol: String { ticker.symbol }
    var isActionable: Bool { signal.isActionable }
    var range24hPercent: Double { ScannerService.range24hPercent(for: ticker) }
}

enum ScannerFilter: String, CaseIterable, Identifiable, Sendable {
    case all, long, short, highConfidence

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: return "All"
        case .long: return "Long"
        case .short: return "Short"
        case .highConfidence: return "High Conf"
        }
    }
}

enum ScannerSort: String, CaseIterable, Identifiable, Sendable {
    case setupStrength
    case volume
    case gainers
    case losers
    case volatility

    var id: String { rawValue }

    var label: String {
        switch self {
        case .setupStrength: return "Setup"
        case .volume: return "Volume"
        case .gainers: return "Gainers"
        case .losers: return "Losers"
        case .volatility: return "Volatility"
        }
    }
}

/// Summary returned by the pure/injectable `ScannerService.scanUniverse(...)` worker pool.
struct ScanBatchSummary: Sendable {
    let results: [ScanResult]
    let totalAttempted: Int
    let succeededCount: Int
    let failedCount: Int
    let failureDetails: [String: String]
    let scannedAt: Date
}

/// Top-50 USDT Setup Scanner service with bounded structured concurrency, shared Fear & Greed context,
/// per-pair fault absorption, deterministic strict-weak-ordering ranking, and cooperative cancellation.
@MainActor
@Observable
final class ScannerService {
    @ObservationIgnored let market: MarketDataService
    @ObservationIgnored let settings: AppSettings

    private(set) var results: [ScanResult] = []
    private(set) var isScanning: Bool = false
    /// Normalized scan progress in `0.0 ... 1.0`.
    private(set) var progress: Double = 0.0
    private(set) var scannedCount: Int = 0
    private(set) var totalCount: Int = 0
    private(set) var failedCount: Int = 0
    private(set) var lastScannedAt: Date?
    private(set) var scannedMarket: MarketType
    private(set) var scannedTimeframe: Timeframe
    private(set) var errorMessage: String?

    @ObservationIgnored private var activeCancel: (() -> Void)?
    @ObservationIgnored private var scanGeneration: UInt64 = 0

    init(market: MarketDataService, settings: AppSettings) {
        self.market = market
        self.settings = settings
        self.scannedMarket = settings.marketType
        self.scannedTimeframe = settings.defaultTimeframe
    }

    var actionableCount: Int { results.filter(\.isActionable).count }
    var longCount: Int { results.filter { $0.signal.isActionable && $0.signal.side == .long }.count }
    var shortCount: Int { results.filter { $0.signal.isActionable && $0.signal.side == .short }.count }

    func displayedResults(filter: ScannerFilter,
                          sort: ScannerSort = .setupStrength,
                          highConfidenceThreshold: Double? = nil) -> [ScanResult] {
        let threshold = highConfidenceThreshold ?? settings.alertMinConfidence
        let filtered = Self.filter(results, by: filter, highConfidenceThreshold: threshold)
        return Self.sort(filtered, by: sort)
    }

    func scan(market marketType: MarketType? = nil,
              timeframe: Timeframe? = nil,
              tickers providedTickers: [Ticker]? = nil,
              weights: [Expert: Double] = [:],
              riskConfig: RiskConfig = .default,
              topN: Int = 50,
              maxConcurrency: Int = 4) async {
        let resolvedMarket = marketType ?? settings.marketType
        let resolvedTimeframe = timeframe ?? settings.defaultTimeframe
        let enabledExperts = settings.enabledExperts
        let resolvedWeights = weights.isEmpty ? settings.manualExpertWeights : weights

        activeCancel?()
        scanGeneration &+= 1
        let gen = scanGeneration

        if resolvedMarket != scannedMarket || resolvedTimeframe != scannedTimeframe {
            results = []
        }
        scannedMarket = resolvedMarket
        scannedTimeframe = resolvedTimeframe
        isScanning = true
        progress = 0.0
        scannedCount = 0
        totalCount = 0
        failedCount = 0
        errorMessage = nil

        let runner = Task<Void, Never> { [weak self] in
            guard let self else { return }
            await self.performScan(
                marketType: resolvedMarket,
                timeframe: resolvedTimeframe,
                providedTickers: providedTickers,
                enabledExperts: enabledExperts,
                weights: resolvedWeights,
                riskConfig: riskConfig,
                topN: topN,
                maxConcurrency: maxConcurrency,
                generation: gen
            )
        }
        activeCancel = { runner.cancel() }

        await withTaskCancellationHandler {
            await runner.value
        } onCancel: {
            runner.cancel()
        }
    }

    func cancel() {
        scanGeneration &+= 1
        activeCancel?()
        activeCancel = nil
        isScanning = false
    }

    private func performScan(marketType: MarketType,
                             timeframe: Timeframe,
                             providedTickers: [Ticker]?,
                             enabledExperts: Set<Expert>,
                             weights: [Expert: Double],
                             riskConfig: RiskConfig,
                             topN: Int,
                             maxConcurrency: Int,
                             generation: UInt64) async {
        defer {
            if self.scanGeneration == generation {
                self.isScanning = false
                self.activeCancel = nil
            }
        }

        do {
            try Task.checkCancellation()
            let tickerPool: [Ticker]
            if let providedTickers, !providedTickers.isEmpty {
                tickerPool = providedTickers
            } else {
                tickerPool = try await market.tickers(market: marketType)
            }

            try Task.checkCancellation()
            guard self.scanGeneration == generation else { return }

            let universe = Self.selectTopUniverse(from: tickerPool, topN: topN)
            totalCount = universe.count
            if universe.isEmpty {
                results = []
                progress = 1.0
                scannedCount = 0
                failedCount = 0
                lastScannedAt = Date()
                return
            }

            let marketRef = self.market
            let source = marketRef.source(for: marketType)

            let summary = try await Self.scanUniverse(
                tickers: universe,
                market: marketType,
                timeframe: timeframe,
                topN: universe.count,
                maxConcurrency: maxConcurrency,
                candleLimit: 250,
                enabledExperts: enabledExperts,
                weights: weights,
                riskConfig: riskConfig,
                source: source,
                now: Date(),
                fetchFearGreed: {
                    try await marketRef.fearGreed()
                },
                fetchCandles: { symbol, tf, mkt, limit in
                    try await marketRef.candles(symbol: symbol, timeframe: tf, market: mkt, limit: limit)
                },
                onProgress: { [weak self] completed, total, failed, _ in
                    Task { @MainActor [weak self] in
                        guard let self, self.scanGeneration == generation, self.isScanning else { return }
                        if completed >= self.scannedCount {
                            self.scannedCount = completed
                            self.totalCount = total
                            self.failedCount = failed
                            self.progress = total > 0 ? min(1.0, Double(completed) / Double(total)) : 1.0
                        }
                    }
                }
            )

            try Task.checkCancellation()
            guard self.scanGeneration == generation else { return }

            results = summary.results
            scannedCount = summary.totalAttempted
            totalCount = summary.totalAttempted
            failedCount = summary.failedCount
            progress = 1.0
            lastScannedAt = summary.scannedAt

            if summary.results.isEmpty && summary.failedCount > 0 {
                errorMessage = "Unable to scan pairs (\(summary.failedCount) failed). Check connection or exchange settings."
            } else {
                errorMessage = nil
            }
        } catch is CancellationError {
            return
        } catch {
            if Task.isCancelled || Self.isCancellation(error) { return }
            guard self.scanGeneration == generation else { return }
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Pure Nonisolated Universe, Ranking, Filtering, Sorting & Worker Pool

    nonisolated static func selectTopUniverse(from tickers: [Ticker], topN: Int = 50) -> [Ticker] {
        guard topN > 0 else { return [] }

        var bestBySymbol: [String: Ticker] = [:]
        bestBySymbol.reserveCapacity(tickers.count)

        for ticker in tickers {
            guard Symbol.isTradable(ticker.symbol),
                  ticker.quoteVolume.isFinite,
                  ticker.quoteVolume > 0 else {
                continue
            }
            if let existing = bestBySymbol[ticker.symbol] {
                if ticker.quoteVolume > existing.quoteVolume {
                    bestBySymbol[ticker.symbol] = ticker
                }
            } else {
                bestBySymbol[ticker.symbol] = ticker
            }
        }

        let sorted = bestBySymbol.values.sorted { lhs, rhs in
            if lhs.quoteVolume != rhs.quoteVolume {
                return lhs.quoteVolume > rhs.quoteVolume
            }
            return lhs.symbol < rhs.symbol
        }
        return Array(sorted.prefix(topN))
    }

    /// Ranks setups deterministically with strict weak ordering safe on `NaN`/`±Infinity`:
    /// 1. Actionable setups strictly ahead of non-actionable (vetoed/neutral).
    /// 2. Actionable tier: `confidence` desc → `abs(rawScore)` desc → `symbol` asc → `id` asc.
    /// 3. Non-actionable tier: `abs(rawScore)` desc → `symbol` asc → `id` asc.
    /// Reassigns sequential 1-based `rank` (`1...items.count`).
    nonisolated static func rank(_ items: [ScanResult]) -> [ScanResult] {
        let sorted = items.sorted { lhs, rhs in
            let lAct = lhs.signal.isActionable
            let rAct = rhs.signal.isActionable
            if lAct != rAct {
                return lAct
            }

            if lAct {
                let confCmp = compareDescendingFiniteFirst(lhs.signal.confidence, rhs.signal.confidence)
                if confCmp != .orderedSame {
                    return confCmp == .orderedAscending
                }
            }

            let scoreCmp = compareDescendingFiniteFirst(
                finiteAbs(lhs.signal.rawScore),
                finiteAbs(rhs.signal.rawScore)
            )
            if scoreCmp != .orderedSame {
                return scoreCmp == .orderedAscending
            }

            return tieBreak(lhs, rhs)
        }

        return sorted.enumerated().map { idx, item in
            ScanResult(
                id: item.id,
                ticker: item.ticker,
                signal: item.signal,
                rank: idx + 1,
                scannedAt: item.scannedAt
            )
        }
    }

    nonisolated static func filter(_ items: [ScanResult],
                                   by filter: ScannerFilter,
                                   highConfidenceThreshold: Double = 65.0) -> [ScanResult] {
        switch filter {
        case .all:
            return items
        case .long:
            return items.filter { $0.signal.isActionable && $0.signal.side == .long }
        case .short:
            return items.filter { $0.signal.isActionable && $0.signal.side == .short }
        case .highConfidence:
            let threshold = highConfidenceThreshold.isFinite
                ? max(0.0, min(100.0, highConfidenceThreshold))
                : 65.0
            return items.filter {
                $0.signal.isActionable
                    && $0.signal.confidence.isFinite
                    && $0.signal.confidence >= threshold
            }
        }
    }

    nonisolated static func range24hPercent(for ticker: Ticker) -> Double {
        finiteRange24hPercent(for: ticker) ?? 0.0
    }

    nonisolated static func sort(_ items: [ScanResult], by sort: ScannerSort) -> [ScanResult] {
        switch sort {
        case .setupStrength:
            return rank(items)
        case .volume:
            return items.sorted { lhs, rhs in
                let cmp = compareDescendingFiniteFirst(lhs.ticker.quoteVolume, rhs.ticker.quoteVolume)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return tieBreak(lhs, rhs)
            }
        case .gainers:
            return items.sorted { lhs, rhs in
                let cmp = compareDescendingFiniteFirst(lhs.ticker.changePercent, rhs.ticker.changePercent)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return tieBreak(lhs, rhs)
            }
        case .losers:
            return items.sorted { lhs, rhs in
                let cmp = compareAscendingFiniteFirst(lhs.ticker.changePercent, rhs.ticker.changePercent)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return tieBreak(lhs, rhs)
            }
        case .volatility:
            return items.sorted { lhs, rhs in
                let lRange = finiteRange24hPercent(for: lhs.ticker) ?? .nan
                let rRange = finiteRange24hPercent(for: rhs.ticker) ?? .nan
                let cmp = compareDescendingFiniteFirst(lRange, rRange)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return tieBreak(lhs, rhs)
            }
        }
    }

    /// Runs `QuantCouncilEngine` across the Top-N tradable USDT pairs off `@MainActor` with
    /// strictly bounded concurrency (`1...5`, default `4`), shared single Fear & Greed fetch,
    /// graceful per-pair error absorption, and immediate cooperative cancellation propagation.
    nonisolated static func scanUniverse(
        tickers: [Ticker],
        market: MarketType,
        timeframe: Timeframe,
        topN: Int = 50,
        maxConcurrency: Int = 4,
        candleLimit: Int = 250,
        enabledExperts: Set<Expert> = Set(Expert.allCases),
        weights: [Expert: Double] = [:],
        riskConfig: RiskConfig = .default,
        source: ExchangeID? = nil,
        now: Date = Date(),
        fetchFearGreed: (@Sendable () async throws -> FearGreedReading?)? = nil,
        fetchCandles: @escaping @Sendable (_ symbol: String, _ timeframe: Timeframe, _ market: MarketType, _ limit: Int) async throws -> [Candle],
        onProgress: (@Sendable (_ completed: Int, _ total: Int, _ failed: Int, _ latest: ScanResult?) -> Void)? = nil
    ) async throws -> ScanBatchSummary {
        try Task.checkCancellation()

        let universe = selectTopUniverse(from: tickers, topN: topN)
        guard !universe.isEmpty else {
            return ScanBatchSummary(
                results: [],
                totalAttempted: 0,
                succeededCount: 0,
                failedCount: 0,
                failureDetails: [:],
                scannedAt: now
            )
        }

        var sharedFearGreed: FearGreedReading? = nil
        if let fetchFearGreed {
            do {
                try Task.checkCancellation()
                sharedFearGreed = try await fetchFearGreed()
            } catch {
                if isCancellation(error) { throw CancellationError() }
                // Non-fatal: scanner proceeds with neutral/inactive sentiment if alternative.me fails.
                sharedFearGreed = nil
            }
        }
        try Task.checkCancellation()

        let sharedContext = MarketContext(
            fearGreed: sharedFearGreed,
            source: source,
            fetchedAt: now
        )
        let sanitizedWeights = sanitizeWeights(weights)
        let sanitizedRisk = sanitizeRiskConfig(riskConfig)
        let workerLimit = max(1, min(5, maxConcurrency))
        let resolvedCandleLimit = max(30, candleLimit)
        let total = universe.count

        enum WorkerOutcome: Sendable {
            case success(ScanResult)
            case failure(symbol: String, reason: String)
        }

        var rawResults: [ScanResult] = []
        rawResults.reserveCapacity(total)
        var failedCount = 0
        var failureDetails: [String: String] = [:]
        var completed = 0

        try await withThrowingTaskGroup(of: WorkerOutcome.self) { group in
            func launchWorker(for ticker: Ticker) {
                group.addTask {
                    try Task.checkCancellation()
                    let candles: [Candle]
                    do {
                        candles = try await fetchCandles(ticker.symbol, timeframe, market, resolvedCandleLimit)
                    } catch {
                        if isCancellation(error) { throw CancellationError() }
                        return .failure(symbol: ticker.symbol, reason: error.localizedDescription)
                    }

                    try Task.checkCancellation()
                    let validCandles = sanitizeCandles(candles)
                    guard validCandles.count >= 30 else {
                        return .failure(
                            symbol: ticker.symbol,
                            reason: "Insufficient candle history (\(validCandles.count) valid bars)"
                        )
                    }

                    let bundle = IndicatorBundle.compute(from: validCandles)
                    try Task.checkCancellation()

                    let signal = QuantCouncilEngine.evaluate(
                        symbol: ticker.symbol,
                        market: market,
                        timeframe: timeframe,
                        bundle: bundle,
                        context: sharedContext,
                        htfConfirmations: [],
                        enabledExperts: enabledExperts,
                        weights: sanitizedWeights,
                        riskConfig: sanitizedRisk,
                        timestamp: now
                    )

                    return .success(ScanResult(
                        id: "\(ticker.symbol)|\(market.rawValue)|\(timeframe.rawValue)",
                        ticker: ticker,
                        signal: signal,
                        rank: 0,
                        scannedAt: now
                    ))
                }
            }

            let initialCount = min(workerLimit, total)
            var nextIndex = 0
            while nextIndex < initialCount {
                try Task.checkCancellation()
                launchWorker(for: universe[nextIndex])
                nextIndex += 1
            }

            while let outcome = try await group.next() {
                if Task.isCancelled {
                    group.cancelAll()
                    throw CancellationError()
                }
                completed += 1
                var latest: ScanResult? = nil
                switch outcome {
                case .success(let result):
                    rawResults.append(result)
                    latest = result
                case .failure(let symbol, let reason):
                    failedCount += 1
                    failureDetails[symbol] = reason
                }
                onProgress?(completed, total, failedCount, latest)

                if nextIndex < total {
                    if Task.isCancelled {
                        group.cancelAll()
                        throw CancellationError()
                    }
                    launchWorker(for: universe[nextIndex])
                    nextIndex += 1
                }
            }
        }

        try Task.checkCancellation()
        return ScanBatchSummary(
            results: Self.rank(rawResults),
            totalAttempted: total,
            succeededCount: rawResults.count,
            failedCount: failedCount,
            failureDetails: failureDetails,
            scannedAt: now
        )
    }

    // MARK: - Private Strict-Weak-Ordering & Sanitization Helpers

    private nonisolated static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError || Task.isCancelled { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        return false
    }

    private nonisolated static func finiteAbs(_ value: Double) -> Double {
        value.isFinite ? abs(value) : .nan
    }

    private nonisolated static func finiteRange24hPercent(for ticker: Ticker) -> Double? {
        guard ticker.high24h.isFinite,
              ticker.low24h.isFinite,
              ticker.low24h > 0,
              ticker.high24h >= ticker.low24h else {
            return nil
        }
        let pct = (ticker.high24h - ticker.low24h) / ticker.low24h * 100.0
        return pct.isFinite ? pct : nil
    }

    private nonisolated static func compareDescendingFiniteFirst(_ lhs: Double, _ rhs: Double) -> ComparisonResult {
        let lf = lhs.isFinite
        let rf = rhs.isFinite
        if lf != rf { return lf ? .orderedAscending : .orderedDescending }
        if !lf { return .orderedSame }
        if lhs > rhs { return .orderedAscending }
        if lhs < rhs { return .orderedDescending }
        return .orderedSame
    }

    private nonisolated static func compareAscendingFiniteFirst(_ lhs: Double, _ rhs: Double) -> ComparisonResult {
        let lf = lhs.isFinite
        let rf = rhs.isFinite
        if lf != rf { return lf ? .orderedAscending : .orderedDescending }
        if !lf { return .orderedSame }
        if lhs < rhs { return .orderedAscending }
        if lhs > rhs { return .orderedDescending }
        return .orderedSame
    }

    private nonisolated static func tieBreak(_ lhs: ScanResult, _ rhs: ScanResult) -> Bool {
        if lhs.ticker.symbol != rhs.ticker.symbol {
            return lhs.ticker.symbol < rhs.ticker.symbol
        }
        return lhs.id < rhs.id
    }

    private nonisolated static func sanitizeWeights(_ weights: [Expert: Double]) -> [Expert: Double] {
        var out: [Expert: Double] = [:]
        out.reserveCapacity(weights.count)
        for (expert, value) in weights {
            out[expert] = value.isFinite ? max(0.0, min(100.0, value)) : 1.0
        }
        return out
    }

    private nonisolated static func sanitizeRiskConfig(_ rc: RiskConfig) -> RiskConfig {
        RiskConfig(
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
    }

    private nonisolated static func sanitizeCandles(_ candles: [Candle]) -> [Candle] {
        var out: [Candle] = []
        out.reserveCapacity(candles.count)
        var strictlyAscending = true
        var prevEpoch = -Double.infinity

        for c in candles {
            let epoch = c.time.timeIntervalSince1970
            guard epoch.isFinite, abs(epoch) < 1e13,
                  c.open.isFinite, c.high.isFinite, c.low.isFinite, c.close.isFinite,
                  c.open > 0, c.high > 0, c.low > 0, c.close > 0,
                  c.volume.isFinite, c.volume >= 0, c.volume <= 1e100 else {
                continue
            }
            let high = max(c.open, max(c.high, c.close))
            let low = min(c.open, min(c.low, c.close))
            guard high <= 1e100, low >= 1e-100 else {
                continue
            }
            if epoch <= prevEpoch { strictlyAscending = false }
            prevEpoch = epoch
            out.append(Candle(
                time: c.time,
                open: c.open,
                high: high,
                low: low,
                close: c.close,
                volume: c.volume,
                isClosed: c.isClosed
            ))
        }

        if strictlyAscending { return out }
        var byEpoch: [TimeInterval: Candle] = [:]
        for c in out { byEpoch[c.time.timeIntervalSince1970] = c }
        return byEpoch.keys.sorted().compactMap { byEpoch[$0] }
    }
}
