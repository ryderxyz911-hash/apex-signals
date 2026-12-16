import Foundation
import Observation

/// Single entry point for market data. Tries the user's primary exchange first and
/// falls back automatically (Binance → Bybit → OKX) when a source is blocked or down.
@MainActor
@Observable
final class MarketDataService {
    @ObservationIgnored let settings: AppSettings
    @ObservationIgnored private let clients: [ExchangeID: ExchangeClient] = [
        .binance: BinanceClient(), .bybit: BybitClient(), .okx: OKXClient()
    ]

    /// The exchange that served the most recent successful request, per market.
    private(set) var activeSource: [MarketType: ExchangeID] = [:]
    private(set) var lastError: String?
    private(set) var cachedFearGreed: FearGreedReading?
    @ObservationIgnored private var fearGreedFetchedAt: Date?

    init(settings: AppSettings) {
        self.settings = settings
    }

    func source(for market: MarketType) -> ExchangeID {
        activeSource[market] ?? settings.dataSourceOrder.first ?? .binance
    }

    /// Clients ordered with the last working source first, then the configured order.
    private func orderedClients(_ market: MarketType) -> [ExchangeClient] {
        var order = settings.dataSourceOrder
        if let active = activeSource[market], let i = order.firstIndex(of: active), i != 0, settings.autoFallback {
            order.remove(at: i)
            order.insert(active, at: 0)
        }
        return order.compactMap { clients[$0] }
    }

    private func withFallback<T>(_ market: MarketType,
                                 rememberSource: Bool = true,
                                 _ op: (ExchangeClient) async throws -> T) async throws -> T {
        var failures: [String] = []
        for client in orderedClients(market) {
            do {
                let value = try await op(client)
                if rememberSource && activeSource[market] != client.id { activeSource[market] = client.id }
                if rememberSource { lastError = nil }
                return value
            } catch {
                if error is CancellationError { throw error }
                failures.append("\(client.id.displayName): \(error.localizedDescription)")
            }
        }
        let message = failures.joined(separator: " · ")
        if rememberSource { lastError = message }
        throw APIError.allSourcesFailed(message)
    }

    /// Call when the user changes exchange preferences so the next request starts fresh.
    func resetSources() {
        activeSource = [:]
    }

    func candles(symbol: String, timeframe: Timeframe, market: MarketType, limit: Int = 500) async throws -> [Candle] {
        try await withFallback(market) { try await $0.candles(symbol: symbol, timeframe: timeframe, market: market, limit: limit) }
    }

    func tickers(market: MarketType) async throws -> [Ticker] {
        try await withFallback(market) { try await $0.tickers(market: market) }
    }

    func orderBook(symbol: String, market: MarketType, limit: Int = 25) async throws -> OrderBookSnapshot {
        try await withFallback(market, rememberSource: false) {
            try await $0.orderBook(symbol: symbol, market: market, limit: limit)
        }
    }

    func fundingRate(symbol: String) async throws -> FundingSnapshot {
        try await withFallback(.futures, rememberSource: false) {
            try await $0.fundingRate(symbol: symbol)
        }
    }

    func openInterest(symbol: String) async throws -> OpenInterestSnapshot {
        try await withFallback(.futures, rememberSource: false) {
            try await $0.openInterest(symbol: symbol)
        }
    }

    func longShortRatio(symbol: String) async throws -> LongShortSnapshot {
        try await withFallback(.futures, rememberSource: false) {
            try await $0.longShortRatio(symbol: symbol)
        }
    }

    func recentLiquidations(symbol: String) async throws -> LiquidationSummary {
        try await withFallback(.futures, rememberSource: false) {
            try await $0.recentLiquidations(symbol: symbol)
        }
    }

    func fearGreed(forceRefresh: Bool = false) async throws -> FearGreedReading {
        if !forceRefresh,
           let cached = cachedFearGreed,
           let fetchedAt = fearGreedFetchedAt,
           Date().timeIntervalSince(fetchedAt) < 900 {
            return cached
        }
        let reading = try await FearGreedClient.fetch()
        cachedFearGreed = reading
        fearGreedFetchedAt = Date()
        return reading
    }

    /// Fetches all supplementary order-book, futures derivatives, and Fear & Greed feeds in parallel.
    /// Individual failures degrade gracefully to nil so the Quant Council never stalls.
    func marketContext(symbol: String, market: MarketType) async -> MarketContext {
        async let ob: OrderBookSnapshot? = try? await orderBook(symbol: symbol, market: market, limit: 25)
        async let fr: FundingSnapshot? = try? await fundingRate(symbol: symbol)
        async let oi: OpenInterestSnapshot? = try? await openInterest(symbol: symbol)
        async let ls: LongShortSnapshot? = try? await longShortRatio(symbol: symbol)
        async let liq: LiquidationSummary? = try? await recentLiquidations(symbol: symbol)
        async let fng: FearGreedReading? = try? await fearGreed()

        let (orderBook, funding, openInterest, longShort, liquidations, fearGreed) =
            await (ob, fr, oi, ls, liq, fng)

        return MarketContext(
            orderBook: orderBook,
            funding: funding,
            openInterest: openInterest,
            longShort: longShort,
            liquidations: liquidations,
            fearGreed: fearGreed,
            source: source(for: market),
            fetchedAt: Date()
        )
    }

    /// Live streams use whichever source last answered REST successfully.
    func tickerStream(symbols: [String], market: MarketType) -> AsyncThrowingStream<TickerUpdate, Error> {
        let client = clients[source(for: market)] ?? BinanceClient()
        return client.tickerStream(symbols: symbols, market: market)
    }

    func candleStream(symbol: String, timeframe: Timeframe, market: MarketType) -> AsyncThrowingStream<Candle, Error> {
        let client = clients[source(for: market)] ?? BinanceClient()
        return client.candleStream(symbol: symbol, timeframe: timeframe, market: market)
    }
}

/// Runs a live stream forever with exponential back-off reconnects until cancelled.
@MainActor
func runReconnecting<T>(_ makeStream: @escaping @MainActor () -> AsyncThrowingStream<T, Error>,
                        onConnectFailure: (@MainActor () async -> Void)? = nil,
                        handle: @escaping @MainActor (T) -> Void) async {
    var attempt = 0
    while !Task.isCancelled {
        var received = false
        do {
            for try await value in makeStream() {
                received = true
                attempt = 0
                handle(value)
            }
        } catch {
            // Fall through to reconnect.
        }
        if Task.isCancelled { return }
        if !received {
            attempt += 1
            await onConnectFailure?()
        }
        let delay = min(30.0, pow(2.0, Double(min(attempt, 5))))
        try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
    }
}
