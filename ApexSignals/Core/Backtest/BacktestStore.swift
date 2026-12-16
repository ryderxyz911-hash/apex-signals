import Foundation
import Observation

/// Observable MainActor coordinator for historical candle pagination + off-main-thread backtest execution.
@MainActor
@Observable
final class BacktestStore {
    enum Phase: String, Equatable, Sendable {
        case idle
        case fetchingCandles
        case simulating
        case completed
        case cancelled
        case failed
    }

    @ObservationIgnored let market: MarketDataService
    @ObservationIgnored let settings: AppSettings

    private(set) var phase: Phase = .idle
    private(set) var isRunning: Bool = false
    /// Normalized overall progress in `0.0 ... 1.0`.
    private(set) var progress: Double = 0.0
    private(set) var statusMessage: String?
    private(set) var fetchedCandleCount: Int = 0
    private(set) var lastResult: BacktestResult?
    private(set) var lastConfig: BacktestConfig?
    private(set) var lastError: String?

    /// Ergonomic aliases for SwiftUI views.
    var result: BacktestResult? { lastResult }
    var errorMessage: String? { lastError }
    var statusText: String? { statusMessage }

    @ObservationIgnored private var activeCancel: (() -> Void)?
    @ObservationIgnored private var runGeneration: UInt64 = 0

    init(market: MarketDataService, settings: AppSettings) {
        self.market = market
        self.settings = settings
    }

    func makeConfig(symbol: String,
                    market: MarketType? = nil,
                    timeframe: Timeframe? = nil,
                    startingBalance: Double? = nil,
                    riskPercent: Double? = nil,
                    maxLeverage: Double = 5.0,
                    feeBps: Double = 4.0,
                    slippageBps: Double = 5.0,
                    minConfidence: Double = 45.0,
                    warmupBars: Int = 200,
                    weights: [Expert: Double]? = nil,
                    riskConfig: RiskConfig = .default) -> BacktestConfig {
        BacktestConfig(
            symbol: symbol,
            market: market ?? settings.marketType,
            timeframe: timeframe ?? settings.defaultTimeframe,
            startingBalance: startingBalance ?? settings.paperStartingBalance,
            riskPercent: riskPercent ?? settings.paperRiskPercent,
            maxLeverage: maxLeverage,
            feeBps: feeBps,
            slippageBps: slippageBps,
            minConfidence: minConfidence,
            warmupBars: warmupBars,
            enabledExperts: settings.enabledExperts,
            weights: weights ?? settings.manualExpertWeights,
            riskConfig: riskConfig
        )
    }

    func start(config: BacktestConfig, lookback: BacktestLookback) {
        let target = lookback.targetCandleCount(for: config.timeframe, warmupBars: config.warmupBars)
        start(config: config, targetCandles: target)
    }

    func start(config: BacktestConfig, targetCandles: Int) {
        activeCancel?()
        runGeneration &+= 1
        let gen = runGeneration
        beginRun(config: config, initialPhase: .fetchingCandles, status: "Fetching historical candles...")
        let task = Task { [weak self] in
            guard let self else { return }
            _ = await self.performOnlineRun(
                config: config,
                targetCandles: targetCandles,
                interPageDelayNanoseconds: 100_000_000,
                generation: gen
            )
        }
        activeCancel = { task.cancel() }
    }

    @discardableResult
    func run(config: BacktestConfig,
             lookback: BacktestLookback,
             interPageDelayNanoseconds: UInt64 = 100_000_000) async -> BacktestResult? {
        let target = lookback.targetCandleCount(for: config.timeframe, warmupBars: config.warmupBars)
        return await run(
            config: config,
            targetCandles: target,
            interPageDelayNanoseconds: interPageDelayNanoseconds
        )
    }

    @discardableResult
    func run(config: BacktestConfig,
             targetCandles: Int,
             interPageDelayNanoseconds: UInt64 = 100_000_000) async -> BacktestResult? {
        activeCancel?()
        runGeneration &+= 1
        let gen = runGeneration
        beginRun(config: config, initialPhase: .fetchingCandles, status: "Fetching historical candles...")

        let runner = Task<BacktestResult?, Never> { [weak self] in
            guard let self else { return nil }
            return await self.performOnlineRun(
                config: config,
                targetCandles: targetCandles,
                interPageDelayNanoseconds: interPageDelayNanoseconds,
                generation: gen
            )
        }
        activeCancel = { runner.cancel() }

        return await withTaskCancellationHandler {
            await runner.value
        } onCancel: {
            runner.cancel()
        }
    }

    @discardableResult
    func run(candles: [Candle], config: BacktestConfig) async -> BacktestResult? {
        activeCancel?()
        runGeneration &+= 1
        let gen = runGeneration
        beginRun(config: config, initialPhase: .simulating, status: "Simulating \(candles.count) bars...")
        fetchedCandleCount = candles.count

        let runner = Task<BacktestResult?, Never> { [weak self] in
            guard let self else { return nil }
            return await self.performOfflineRun(candles: candles, config: config, generation: gen)
        }
        activeCancel = { runner.cancel() }

        return await withTaskCancellationHandler {
            await runner.value
        } onCancel: {
            runner.cancel()
        }
    }

    func cancel() {
        runGeneration &+= 1
        activeCancel?()
        activeCancel = nil
        if isRunning {
            isRunning = false
            phase = .cancelled
            statusMessage = nil
        }
    }

    func clear() {
        runGeneration &+= 1
        activeCancel?()
        activeCancel = nil
        isRunning = false
        phase = .idle
        progress = 0.0
        statusMessage = nil
        fetchedCandleCount = 0
        lastResult = nil
        lastConfig = nil
        lastError = nil
    }

    // MARK: - Internal Execution

    private func beginRun(config: BacktestConfig, initialPhase: Phase, status: String) {
        phase = initialPhase
        isRunning = true
        progress = 0.0
        fetchedCandleCount = 0
        lastConfig = config
        lastError = nil
        statusMessage = status
    }

    private func performOnlineRun(config: BacktestConfig,
                                  targetCandles: Int,
                                  interPageDelayNanoseconds: UInt64,
                                  generation: UInt64) async -> BacktestResult? {
        do {
            try Task.checkCancellation()
            let candles = try await market.historicalCandles(
                symbol: config.symbol,
                timeframe: config.timeframe,
                market: config.market,
                targetCount: targetCandles,
                includeUnclosedTail: false,
                interPageDelayNanoseconds: interPageDelayNanoseconds
            ) { [weak self] fetched, target in
                guard let self, self.runGeneration == generation, self.isRunning else { return }
                self.fetchedCandleCount = fetched
                let frac = target > 0 ? min(1.0, Double(fetched) / Double(target)) : 1.0
                let scaled = frac * 0.35
                if scaled > self.progress {
                    self.progress = scaled
                }
                self.statusMessage = "Fetching candles \(fetched)/\(target)..."
            }

            try Task.checkCancellation()
            guard self.runGeneration == generation else { return nil }

            fetchedCandleCount = candles.count
            phase = .simulating
            if progress < 0.35 { progress = 0.35 }
            statusMessage = "Simulating \(candles.count) bars..."

            let result = try await executeEngineOffMainActor(
                candles: candles,
                config: config,
                generation: generation,
                progressBase: 0.35,
                progressSpan: 0.65
            )

            guard self.runGeneration == generation else { return nil }
            lastResult = result
            lastError = nil
            progress = 1.0
            phase = .completed
            isRunning = false
            statusMessage = nil
            activeCancel = nil
            return result
        } catch is CancellationError {
            finishCancelled(generation: generation)
            return nil
        } catch BacktestError.cancelled {
            finishCancelled(generation: generation)
            return nil
        } catch {
            if Task.isCancelled {
                finishCancelled(generation: generation)
                return nil
            }
            finishFailed(error: error, generation: generation)
            return nil
        }
    }

    private func performOfflineRun(candles: [Candle],
                                   config: BacktestConfig,
                                   generation: UInt64) async -> BacktestResult? {
        do {
            try Task.checkCancellation()
            let result = try await executeEngineOffMainActor(
                candles: candles,
                config: config,
                generation: generation,
                progressBase: 0.0,
                progressSpan: 1.0
            )
            guard self.runGeneration == generation else { return nil }
            lastResult = result
            lastError = nil
            progress = 1.0
            phase = .completed
            isRunning = false
            statusMessage = nil
            activeCancel = nil
            return result
        } catch is CancellationError {
            finishCancelled(generation: generation)
            return nil
        } catch BacktestError.cancelled {
            finishCancelled(generation: generation)
            return nil
        } catch {
            if Task.isCancelled {
                finishCancelled(generation: generation)
                return nil
            }
            finishFailed(error: error, generation: generation)
            return nil
        }
    }

    private func executeEngineOffMainActor(candles: [Candle],
                                           config: BacktestConfig,
                                           generation: UInt64,
                                           progressBase: Double,
                                           progressSpan: Double) async throws -> BacktestResult {
        let worker = Task.detached(priority: .userInitiated) { () throws -> BacktestResult in
            try BacktestEngine.run(candles: candles, config: config) { [weak self] simProgress in
                let clamped = simProgress.isFinite ? max(0.0, min(1.0, simProgress)) : 0.0
                let overall = progressBase + clamped * progressSpan
                Task { @MainActor [weak self] in
                    guard let self, self.runGeneration == generation, self.isRunning else { return }
                    if overall > self.progress {
                        self.progress = overall
                    }
                }
            }
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    private func finishCancelled(generation: UInt64) {
        guard self.runGeneration == generation else { return }
        phase = .cancelled
        isRunning = false
        statusMessage = nil
        activeCancel = nil
    }

    private func finishFailed(error: Error, generation: UInt64) {
        guard self.runGeneration == generation else { return }
        lastResult = nil
        lastError = error.localizedDescription
        phase = .failed
        isRunning = false
        statusMessage = nil
        activeCancel = nil
    }
}
