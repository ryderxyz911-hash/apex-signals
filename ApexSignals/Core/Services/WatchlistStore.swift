import Foundation
import Observation

/// Watchlist + all-market tickers (used by the Markets and Scanner tabs and the add-coin search).
@MainActor
@Observable
final class WatchlistStore {
    @ObservationIgnored let market: MarketDataService
    @ObservationIgnored let settings: AppSettings

    private(set) var tickers: [String: Ticker] = [:]
    private(set) var sparklines: [String: [Double]] = [:]
    /// Every tradable USDT pair, sorted by 24h quote volume.
    private(set) var allTickers: [Ticker] = []
    private(set) var isLoading = false
    private(set) var isLive = false
    private(set) var errorMessage: String?
    private(set) var lastRefresh: Date?

    @ObservationIgnored private var streamTask: Task<Void, Never>?
    @ObservationIgnored var onTickersUpdated: (([String: Ticker]) -> Void)?

    init(market: MarketDataService, settings: AppSettings) {
        self.market = market
        self.settings = settings
    }

    var symbols: [String] { settings.watchlist }

    func ticker(_ symbol: String) -> Ticker? { tickers[symbol] }

    // MARK: Lifecycle

    func start() async {
        await refresh()
        startStream()
    }

    func stop() {
        streamTask?.cancel()
        streamTask = nil
        isLive = false
    }

    /// Full reload after the market type or exchange changes.
    func reload() async {
        stop()
        tickers = [:]
        sparklines = [:]
        allTickers = []
        market.resetSources()
        await start()
    }

    func refresh() async {
        isLoading = true
        defer { isLoading = false }
        let m = settings.marketType
        do {
            let all = try await market.tickers(market: m)
            var map = tickers
            for t in all { map[t.symbol] = t }
            tickers = map
            allTickers = all.sorted { $0.quoteVolume > $1.quoteVolume }
            errorMessage = nil
            lastRefresh = Date()
            onTickersUpdated?(tickers)
        } catch {
            if !(error is CancellationError) { errorMessage = error.localizedDescription }
        }
        await loadSparklines(for: symbols)
    }

    private func loadSparklines(for list: [String]) async {
        let m = settings.marketType
        let service = market
        await withTaskGroup(of: (String, [Double]?).self) { group in
            for symbol in list {
                group.addTask {
                    let candles = try? await service.candles(symbol: symbol, timeframe: .h1, market: m, limit: 24)
                    return (symbol, candles?.map(\.close))
                }
            }
            for await (symbol, closes) in group {
                if let closes, closes.count > 1 { sparklines[symbol] = closes }
            }
        }
    }

    private func startStream() {
        streamTask?.cancel()
        let list = symbols
        let m = settings.marketType
        let service = market
        guard !list.isEmpty else { return }
        streamTask = Task { [weak self] in
            await runReconnecting({ service.tickerStream(symbols: list, market: m) },
                                  onConnectFailure: { self?.isLive = false }) { update in
                self?.apply(update)
            }
        }
    }

    private func apply(_ u: TickerUpdate) {
        if !isLive { isLive = true }
        if var t = tickers[u.symbol] {
            t.apply(u)
            tickers[u.symbol] = t
        } else {
            tickers[u.symbol] = Ticker(update: u)
        }
        if let price = u.lastPrice, var line = sparklines[u.symbol], !line.isEmpty {
            line[line.count - 1] = price
            sparklines[u.symbol] = line
        }
        if u.lastPrice != nil {
            onTickersUpdated?(tickers)
        }
    }

    // MARK: Editing

    func contains(_ symbol: String) -> Bool { settings.watchlist.contains(symbol) }

    func add(_ symbol: String) {
        guard !settings.watchlist.contains(symbol) else { return }
        settings.watchlist.append(symbol)
        startStream()
        Task { await loadSparklines(for: [symbol]) }
    }

    func remove(_ symbol: String) {
        settings.watchlist.removeAll { $0 == symbol }
        sparklines[symbol] = nil
        startStream()
    }

    func remove(atOffsets offsets: IndexSet) {
        let doomed = offsets.compactMap { settings.watchlist.indices.contains($0) ? settings.watchlist[$0] : nil }
        settings.watchlist.removeAll { doomed.contains($0) }
        startStream()
    }

    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        var list = settings.watchlist
        let moving = source.sorted().map { list[$0] }
        for i in source.sorted(by: >) { list.remove(at: i) }
        let insertAt = destination - source.filter { $0 < destination }.count
        list.insert(contentsOf: moving, at: max(0, min(insertAt, list.count)))
        settings.watchlist = list
    }
}
