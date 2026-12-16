import Foundation
import Observation
#if canImport(SwiftData)
import SwiftData
#endif

/// Manages paper positions, signal history, per-expert rolling 50-signal performance,
/// and adaptive weight calculation. Persists transparently to SwiftData on iOS.
@MainActor
@Observable
final class PortfolioStore {
    @ObservationIgnored let settings: AppSettings
    #if canImport(SwiftData)
    @ObservationIgnored private var modelContext: ModelContext?
    #endif

    private(set) var positions: [PaperPosition] = []
    private(set) var signalHistory: [CouncilSignal] = []
    private(set) var expertSamples: [ExpertOutcomeSample] = []
    private(set) var stats: PortfolioStats

    /// Checked before opening any paper position (manual or auto). Returns `true` when Discipline Guard is locked.
    @ObservationIgnored var isEntryLocked: (() -> Bool)?
    /// Fired whenever positions or account equity change so Discipline Guard stays synchronized.
    @ObservationIgnored var onPortfolioChanged: (([PaperPosition], Double) -> Void)?
    /// Fired whenever an open paper position closes (live tick, candle, or manual close) so linked journal entries sync P&L/R.
    @ObservationIgnored var onPositionClosed: ((PaperPosition) -> Void)?

    init(settings: AppSettings) {
        self.settings = settings
        self.stats = PaperTradingEngine.computeStats(positions: [], startingBalance: settings.paperStartingBalance)
    }

    #if canImport(SwiftData)
    func attach(modelContext: ModelContext) {
        self.modelContext = modelContext
        loadFromStore()
    }

    private func loadFromStore() {
        guard let ctx = modelContext else { return }
        if let posRecords = try? ctx.fetch(FetchDescriptor<PaperPositionRecord>(
            sortBy: [SortDescriptor(\.openedAt, order: .reverse)]
        )) {
            positions = posRecords.compactMap { $0.toPaperPosition() }
        }
        if let sigRecords = try? ctx.fetch(FetchDescriptor<SignalRecord>(
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
        )) {
            signalHistory = Array(sigRecords.prefix(200).compactMap { $0.toCouncilSignal() })
        }
        if let perfRecords = try? ctx.fetch(FetchDescriptor<ExpertPerformanceRecord>(
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
        )) {
            expertSamples = perfRecords.compactMap { $0.toSample() }
        }
        recomputeStats()
    }
    #endif

    var openPositions: [PaperPosition] { positions.filter(\.isOpen) }
    var closedPositions: [PaperPosition] { positions.filter { !$0.isOpen } }

    var tradingConfig: PaperTradingConfig {
        PaperTradingConfig(
            startingBalance: settings.paperStartingBalance,
            riskPercentPerTrade: settings.paperRiskPercent
        )
    }

    var trackedSymbols: [String] {
        let fromSamples = Set(expertSamples.map(\.symbol))
        let fromPositions = Set(positions.map(\.symbol))
        return Array(fromSamples.union(fromPositions)).sorted()
    }

    var trackedTimeframes: [Timeframe] {
        let set = Set(expertSamples.map(\.timeframe)).union(Set(positions.map(\.timeframe)))
        return Timeframe.allCases.filter { set.contains($0) }
    }

    func effectiveWeights(symbol: String? = nil, timeframe: Timeframe? = nil) -> [Expert: Double] {
        AdaptiveWeightEngine.effectiveWeights(
            symbol: symbol,
            timeframe: timeframe,
            samples: expertSamples,
            useAdaptive: settings.useAdaptiveWeights,
            manualWeights: settings.manualExpertWeights
        )
    }

    func leaderboard(symbol: String? = nil, timeframe: Timeframe? = nil) -> [ExpertLeaderboardEntry] {
        AdaptiveWeightEngine.leaderboard(
            symbol: symbol,
            timeframe: timeframe,
            samples: expertSamples,
            useAdaptive: settings.useAdaptiveWeights,
            manualWeights: settings.manualExpertWeights
        )
    }

    /// Records a newly computed signal and optionally opens an automatic paper position if eligible.
    @discardableResult
    func recordSignal(_ signal: CouncilSignal, allowAutoPaperTrade: Bool = true) -> PaperPosition? {
        // Deduplicate rapid re-evaluations of the same symbol/TF/market/side/mode within 60 seconds.
        let isDuplicate = signalHistory.contains { prev in
            prev.symbol == signal.symbol
                && prev.timeframe == signal.timeframe
                && prev.market == signal.market
                && prev.side == signal.side
                && prev.mode == signal.mode
                && abs(signal.timestamp.timeIntervalSince(prev.timestamp)) < 60
        }

        if !isDuplicate {
            signalHistory.insert(signal, at: 0)
            if signalHistory.count > 200 { signalHistory.removeLast(signalHistory.count - 200) }
            persistSignal(signal)
        }

        guard allowAutoPaperTrade,
              settings.autoPaperTrade,
              isEntryLocked?() != true,
              signal.isActionable,
              signal.confidence >= tradingConfig.minAutoTradeConfidence else { return nil }

        // Avoid stacking duplicate open paper positions on the same (symbol, market, timeframe).
        let alreadyOpen = positions.contains {
            $0.isOpen && $0.symbol == signal.symbol && $0.market == signal.market && $0.timeframe == signal.timeframe
        }
        guard !alreadyOpen else { return nil }
        return openPaperTrade(from: signal)
    }

    @discardableResult
    func openPaperTrade(from signal: CouncilSignal) -> PaperPosition? {
        guard isEntryLocked?() != true else { return nil }
        guard let pos = PaperTradingEngine.openPosition(
            from: signal,
            accountEquity: max(100, stats.equity),
            config: tradingConfig
        ) else { return nil }
        positions.insert(pos, at: 0)
        persistNewPosition(pos)
        recomputeStats()
        return pos
    }

    /// Updates all open paper positions using live watchlist/market tickers.
    func updatePrices(from tickers: [String: Ticker]) {
        guard !openPositions.isEmpty else { return }
        var changed = false
        var newlyClosed: [PaperPosition] = []
        for i in positions.indices where positions[i].isOpen {
            guard let ticker = tickers[positions[i].symbol], ticker.lastPrice > 0 else { continue }
            let result = PaperTradingEngine.step(
                positions[i],
                price: ticker.lastPrice,
                at: Date(),
                config: tradingConfig
            )
            if result.position != positions[i] {
                positions[i] = result.position
                persistUpdatedPosition(result.position)
                changed = true
                if result.didClose {
                    recordExpertOutcomes(for: result.position)
                    newlyClosed.append(result.position)
                }
            }
        }
        if changed { recomputeStats() }
        for closed in newlyClosed {
            onPositionClosed?(closed)
        }
    }

    /// Updates open positions for a given `(symbol, market)` using a live candle's high/low/close.
    func updateWithCandle(_ candle: Candle, symbol: String, market: MarketType) {
        var changed = false
        var newlyClosed: [PaperPosition] = []
        for i in positions.indices where positions[i].isOpen && positions[i].symbol == symbol && positions[i].market == market {
            // Only inspect candle high/low if candle started after position opened, else use close.
            let useRange = candle.time >= positions[i].openedAt
            let result = PaperTradingEngine.step(
                positions[i],
                price: candle.close,
                high: useRange ? candle.high : nil,
                low: useRange ? candle.low : nil,
                at: Date(),
                config: tradingConfig
            )
            if result.position != positions[i] {
                positions[i] = result.position
                persistUpdatedPosition(result.position)
                changed = true
                if result.didClose {
                    recordExpertOutcomes(for: result.position)
                    newlyClosed.append(result.position)
                }
            }
        }
        if changed { recomputeStats() }
        for closed in newlyClosed {
            onPositionClosed?(closed)
        }
    }

    func closePosition(id: UUID, at price: Double? = nil) {
        guard let idx = positions.firstIndex(where: { $0.id == id && $0.isOpen }) else { return }
        let exitPx = price ?? positions[idx].lastPrice
        let closed = PaperTradingEngine.closeManually(positions[idx], at: exitPx, timestamp: Date())
        positions[idx] = closed
        persistUpdatedPosition(closed)
        recordExpertOutcomes(for: closed)
        recomputeStats()
        onPositionClosed?(closed)
    }

    /// Updates the active stop-loss on an open paper position and persists to SwiftData.
    /// Caller should validate widening/removal via `PsychologyStore.validateStopLossChange(...)` first.
    @discardableResult
    func updateStopLoss(positionID: UUID, newStopLoss: Double) -> Bool {
        guard newStopLoss.isFinite, newStopLoss > 0,
              let idx = positions.firstIndex(where: { $0.id == positionID && $0.isOpen }) else {
            return false
        }
        positions[idx].activeStopLoss = newStopLoss
        persistUpdatedPosition(positions[idx])
        return true
    }

    func resetPaperAccount() {
        positions = []
        expertSamples = []
        signalHistory = []
        #if canImport(SwiftData)
        if let ctx = modelContext {
            try? ctx.delete(model: PaperPositionRecord.self)
            try? ctx.delete(model: ExpertPerformanceRecord.self)
            try? ctx.delete(model: SignalRecord.self)
            try? ctx.save()
        }
        #endif
        recomputeStats()
    }

    func recomputeStats() {
        stats = PaperTradingEngine.computeStats(positions: positions, startingBalance: settings.paperStartingBalance)
        onPortfolioChanged?(positions, stats.equity)
    }

    private func recordExpertOutcomes(for closed: PaperPosition) {
        let samples = PaperTradingEngine.scoreExperts(for: closed)
        guard !samples.isEmpty else { return }
        expertSamples.insert(contentsOf: samples, at: 0)
        persistSamples(samples)
    }

    // MARK: - SwiftData Sync

    private func persistSignal(_ signal: CouncilSignal) {
        #if canImport(SwiftData)
        guard let ctx = modelContext else { return }
        ctx.insert(SignalRecord(from: signal))
        try? ctx.save()
        #endif
    }

    private func persistNewPosition(_ pos: PaperPosition) {
        #if canImport(SwiftData)
        guard let ctx = modelContext else { return }
        ctx.insert(PaperPositionRecord(from: pos))
        try? ctx.save()
        #endif
    }

    private func persistUpdatedPosition(_ pos: PaperPosition) {
        #if canImport(SwiftData)
        guard let ctx = modelContext else { return }
        let targetID = pos.id
        let descriptor = FetchDescriptor<PaperPositionRecord>(predicate: #Predicate { $0.positionID == targetID })
        if let existing = try? ctx.fetch(descriptor).first {
            existing.apply(pos)
            try? ctx.save()
        }
        #endif
    }

    private func persistSamples(_ samples: [ExpertOutcomeSample]) {
        #if canImport(SwiftData)
        guard let ctx = modelContext else { return }
        for s in samples { ctx.insert(ExpertPerformanceRecord(from: s)) }
        try? ctx.save()
        #endif
    }
}
