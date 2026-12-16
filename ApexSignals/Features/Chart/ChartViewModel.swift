import Foundation
import Observation

/// Drives one chart screen: initial history, live candle updates, overlays.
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
    /// Increments on every full history load; chart engines redraw everything.
    private(set) var revision = 0
    /// Increments on every live update; chart engines patch the last bar.
    private(set) var liveTick = 0

    @ObservationIgnored private var service: MarketDataService?

    init(symbol: String, timeframe: Timeframe, market: MarketType) {
        self.symbol = symbol
        self.timeframe = timeframe
        self.market = market
    }

    func attach(_ service: MarketDataService) {
        self.service = service
    }

    var last: Candle? { candles.last }
    var source: ExchangeID? { service?.source(for: market) }
    var pricePrecision: Int { Format.decimals(for: last?.close ?? 1) }

    var trend: TrendSnapshot {
        TrendSnapshot.make(close: last?.close, ema20: ema20.last ?? nil, ema50: ema50.last ?? nil,
                           ema200: ema200.last ?? nil, rsi: rsi.last ?? nil)
    }

    /// Loads history, then streams live candles until the calling task is cancelled.
    /// Reconnects (and re-syncs history) automatically. Use from `.task(id:)`.
    func run() async {
        guard let service else { return }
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
        isLive = false
    }

    /// Returns false when the stream skipped candles and history must be reloaded.
    @discardableResult
    func apply(_ c: Candle) -> Bool {
        guard let lastCandle = candles.last else { return true }
        if c.time == lastCandle.time {
            candles[candles.count - 1] = c
        } else if c.time > lastCandle.time {
            if c.time.timeIntervalSince(lastCandle.time) > timeframe.seconds * 1.5 { return false }
            var closedPrev = lastCandle
            closedPrev.isClosed = true
            candles[candles.count - 1] = closedPrev
            candles.append(c)
            if candles.count > 1000 {
                candles.removeFirst(candles.count - 1000)
                recompute()
                revision += 1
                return true
            }
        } else {
            return true
        }
        recompute()
        liveTick += 1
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
