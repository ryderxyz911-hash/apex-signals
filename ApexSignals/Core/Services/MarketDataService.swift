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

    private func withFallback<T>(_ market: MarketType, _ op: (ExchangeClient) async throws -> T) async throws -> T {
        var failures: [String] = []
        for client in orderedClients(market) {
            do {
                let value = try await op(client)
                if activeSource[market] != client.id { activeSource[market] = client.id }
                lastError = nil
                return value
            } catch {
                if error is CancellationError { throw error }
                failures.append("\(client.id.displayName): \(error.localizedDescription)")
            }
        }
        let message = failures.joined(separator: " · ")
        lastError = message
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
