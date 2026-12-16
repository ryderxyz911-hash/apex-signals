import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Observation

/// Single entry point for market data. Tries the user's primary exchange first and
/// falls back automatically (Binance → Bybit → OKX) when a source is blocked or down.
@MainActor
@Observable
final class MarketDataService {
    @ObservationIgnored let settings: AppSettings
    @ObservationIgnored private let clients: [ExchangeID: ExchangeClient]
    @ObservationIgnored private let fearGreedFetcher: @Sendable () async throws -> FearGreedReading

    /// The exchange that served the most recent successful request, per market.
    private(set) var activeSource: [MarketType: ExchangeID] = [:]
    private(set) var lastError: String?
    private(set) var cachedFearGreed: FearGreedReading?
    @ObservationIgnored private var fearGreedFetchedAt: Date?

    init(settings: AppSettings,
         clients: [ExchangeID: ExchangeClient]? = nil,
         fearGreedFetcher: (@Sendable () async throws -> FearGreedReading)? = nil) {
        self.settings = settings
        self.clients = clients ?? [
            .binance: BinanceClient(),
            .bybit: BybitClient(),
            .okx: OKXClient()
        ]
        self.fearGreedFetcher = fearGreedFetcher ?? { try await FearGreedClient.fetch() }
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
            try Task.checkCancellation()
            do {
                let value = try await op(client)
                if rememberSource && activeSource[market] != client.id { activeSource[market] = client.id }
                if rememberSource { lastError = nil }
                return value
            } catch {
                if Self.isCancellation(error) { throw CancellationError() }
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

    nonisolated static func nextEndTimeMs(earliestOpenMs: Int64, exchange: ExchangeID) -> Int64 {
        ExchangePagination.nextEndTimeMs(earliestOpenMs: earliestOpenMs, exchange: exchange)
    }

    private nonisolated static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError || Task.isCancelled { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        return false
    }

    private nonisolated static func isRateLimitError(_ error: Error) -> Bool {
        switch error {
        case APIError.badStatus(429, _), APIError.httpStatus(429, _, _):
            return true
        default:
            return false
        }
    }

    /// Pure, off-MainActor backward paginator with deduplication, strict ascending sort,
    /// unclosed-tail filtering, polite inter-page delay, HTTP 429 graceful partial stop,
    /// and immediate cooperative cancellation.
    nonisolated static func fetchPaginatedCandles(
        exchange: ExchangeID,
        market: MarketType,
        targetCount: Int,
        includeUnclosedTail: Bool = false,
        maxPages: Int = 100,
        interPageDelayNanoseconds: UInt64 = 100_000_000,
        onProgress: (@Sendable (Int, Int) async -> Void)? = nil,
        fetchPage: @Sendable (_ limit: Int, _ endTime: Date?) async throws -> [Candle]
    ) async throws -> [Candle] {
        guard targetCount > 0 else { return [] }

        let pageCap = max(1, maxPages)
        var byMs: [Int64: Candle] = [:]
        byMs.reserveCapacity(min(targetCount, 5_000))
        var cursorEndTime: Date? = nil
        var previousEarliestMs: Int64? = nil

        for pageIndex in 0..<pageCap {
            try Task.checkCancellation()
            if pageIndex > 0 && interPageDelayNanoseconds > 0 {
                try await Task.sleep(nanoseconds: interPageDelayNanoseconds)
                try Task.checkCancellation()
            }

            let maxLimit = ExchangePagination.maxPageLimit(
                exchange: exchange,
                market: market,
                hasEndTime: cursorEndTime != nil
            )
            let remaining = max(1, targetCount - byMs.count)
            let desired = (pageIndex == 0 && !includeUnclosedTail && remaining < Int.max)
                ? (remaining + 1)
                : remaining
            let requestLimit = min(maxLimit, desired)

            let page: [Candle]
            do {
                page = try await fetchPage(requestLimit, cursorEndTime)
            } catch {
                if isCancellation(error) { throw CancellationError() }
                if isRateLimitError(error) && !byMs.isEmpty {
                    break
                }
                throw error
            }

            try Task.checkCancellation()
            guard !page.isEmpty else { break }

            var pageEarliestMs: Int64? = nil
            for candle in page {
                guard let ms = ExchangePagination.epochMilliseconds(from: candle.time) else { continue }
                if let currentEarliest = pageEarliestMs {
                    if ms < currentEarliest { pageEarliestMs = ms }
                } else {
                    pageEarliestMs = ms
                }

                if !includeUnclosedTail && !candle.isClosed { continue }
                if let existing = byMs[ms] {
                    if !existing.isClosed && candle.isClosed {
                        byMs[ms] = candle
                    }
                } else {
                    byMs[ms] = candle
                }
            }

            await onProgress?(min(byMs.count, targetCount), targetCount)

            if byMs.count >= targetCount { break }
            guard let earliestMs = pageEarliestMs else { break }
            if let prev = previousEarliestMs, earliestMs >= prev { break }
            previousEarliestMs = earliestMs

            let nextMs = ExchangePagination.nextEndTimeMs(earliestOpenMs: earliestMs, exchange: exchange)
            guard nextMs > 0 else { break }
            cursorEndTime = Date(timeIntervalSince1970: Double(nextMs) / 1000.0)
        }

        let sorted = byMs.keys.sorted().compactMap { byMs[$0] }
        if sorted.count > targetCount {
            return Array(sorted.suffix(targetCount))
        }
        return sorted
    }

    nonisolated static func fetchPaginatedCandles(
        client: any ExchangeClient,
        symbol: String,
        timeframe: Timeframe,
        market: MarketType,
        targetCount: Int,
        includeUnclosedTail: Bool = false,
        maxPages: Int = 100,
        interPageDelayNanoseconds: UInt64 = 100_000_000,
        onProgress: (@Sendable (Int, Int) async -> Void)? = nil
    ) async throws -> [Candle] {
        try await fetchPaginatedCandles(
            exchange: client.id,
            market: market,
            targetCount: targetCount,
            includeUnclosedTail: includeUnclosedTail,
            maxPages: maxPages,
            interPageDelayNanoseconds: interPageDelayNanoseconds,
            onProgress: onProgress
        ) { limit, endTime in
            try await client.candles(symbol: symbol, timeframe: timeframe, market: market, limit: limit, endTime: endTime)
        }
    }

    func candles(symbol: String, timeframe: Timeframe, market: MarketType, limit: Int = 500, endTime: Date? = nil) async throws -> [Candle] {
        try await withFallback(market) {
            try await $0.candles(symbol: symbol, timeframe: timeframe, market: market, limit: limit, endTime: endTime)
        }
    }

    /// Paginates backward across the active exchange (with automatic exchange fallback) to assemble
    /// up to `targetCount` strictly ascending, deduplicated historical candles.
    func historicalCandles(symbol: String,
                           timeframe: Timeframe,
                           market: MarketType,
                           targetCount: Int,
                           includeUnclosedTail: Bool = false,
                           interPageDelayNanoseconds: UInt64 = 100_000_000,
                           onProgress: (@MainActor (Int, Int) -> Void)? = nil) async throws -> [Candle] {
        guard targetCount > 0 else { return [] }
        let progressBridge: (@Sendable (Int, Int) async -> Void)? = onProgress.map { cb in
            let bridge: @Sendable (Int, Int) async -> Void = { fetched, target in
                await MainActor.run {
                    cb(fetched, target)
                }
            }
            return bridge
        }
        return try await withFallback(market) { client in
            try await Self.fetchPaginatedCandles(
                client: client,
                symbol: symbol,
                timeframe: timeframe,
                market: market,
                targetCount: targetCount,
                includeUnclosedTail: includeUnclosedTail,
                interPageDelayNanoseconds: interPageDelayNanoseconds,
                onProgress: progressBridge
            )
        }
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
        try Task.checkCancellation()
        let reading = try await fearGreedFetcher()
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
        guard let client = clients[source(for: market)] ?? orderedClients(market).first ?? clients.values.first else {
            return AsyncThrowingStream { $0.finish() }
        }
        return client.tickerStream(symbols: symbols, market: market)
    }

    func candleStream(symbol: String, timeframe: Timeframe, market: MarketType) -> AsyncThrowingStream<Candle, Error> {
        guard let client = clients[source(for: market)] ?? orderedClients(market).first ?? clients.values.first else {
            return AsyncThrowingStream { $0.finish() }
        }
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
