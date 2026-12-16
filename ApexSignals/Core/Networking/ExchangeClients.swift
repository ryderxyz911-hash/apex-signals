import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A source of market data. All symbols use the unified `BASEUSDT` format.
protocol ExchangeClient: AnyObject, Sendable {
    var id: ExchangeID { get }
    func candles(symbol: String, timeframe: Timeframe, market: MarketType, limit: Int, endTime: Date?) async throws -> [Candle]
    /// All tradable USDT tickers for the market.
    func tickers(market: MarketType) async throws -> [Ticker]
    func tickerStream(symbols: [String], market: MarketType) -> AsyncThrowingStream<TickerUpdate, Error>
    func candleStream(symbol: String, timeframe: Timeframe, market: MarketType) -> AsyncThrowingStream<Candle, Error>

    // Phase 2: Order book & futures derivatives feeds
    func orderBook(symbol: String, market: MarketType, limit: Int) async throws -> OrderBookSnapshot
    func fundingRate(symbol: String) async throws -> FundingSnapshot
    func openInterest(symbol: String) async throws -> OpenInterestSnapshot
    func longShortRatio(symbol: String) async throws -> LongShortSnapshot
    func recentLiquidations(symbol: String) async throws -> LiquidationSummary
}

extension ExchangeClient {
    func candles(symbol: String, timeframe: Timeframe, market: MarketType, limit: Int) async throws -> [Candle] {
        try await candles(symbol: symbol, timeframe: timeframe, market: market, limit: limit, endTime: nil)
    }

    static func nextEndTimeMs(earliestOpenMs: Int64, exchange: ExchangeID) -> Int64 {
        ExchangePagination.nextEndTimeMs(earliestOpenMs: earliestOpenMs, exchange: exchange)
    }
}

/// Pure pagination cursor and timestamp helpers shared across Binance, Bybit, OKX, and `MarketDataService`.
enum ExchangePagination {
    /// Exact integer ceiling in IEEE 754 `Double` (`2^53 - 1`, ~year 287,396 CE).
    /// Guarantees zero precision loss and strictly avoids `Int64(Double)` overflow traps.
    static let maxSafeEpochMsDouble: Double = 9_007_199_254_740_991.0

    /// Computes the next backward pagination cursor (epoch milliseconds) from the
    /// earliest candle open timestamp returned on the current page.
    /// - Binance (`endTime`) and Bybit (`end`) are inclusive, so step back by 1ms.
    /// - OKX (`after`) returns records strictly older than `after`, so reuse `earliestOpenMs` verbatim.
    /// - Returns `0` for `earliestOpenMs <= 0` (including `Int64.min`) without overflowing.
    static func nextEndTimeMs(earliestOpenMs: Int64, exchange: ExchangeID) -> Int64 {
        guard earliestOpenMs > 0 else { return 0 }
        switch exchange {
        case .binance, .bybit:
            return earliestOpenMs - 1
        case .okx:
            return earliestOpenMs
        }
    }

    /// Maximum candles per single REST request for the given exchange, market, and pagination state.
    static func maxPageLimit(exchange: ExchangeID, market: MarketType, hasEndTime: Bool) -> Int {
        switch exchange {
        case .binance:
            return market == .spot ? BinanceClient.spotMaxCandleLimit : BinanceClient.futuresMaxCandleLimit
        case .bybit:
            return BybitClient.maxCandleLimit
        case .okx:
            return hasEndTime ? OKXClient.historyMaxCandleLimit : OKXClient.recentMaxCandleLimit
        }
    }

    /// Safely converts a `Date` to rounded Unix epoch milliseconds (`Int64`),
    /// returning `nil` for non-finite (`NaN`, `±Inf`) or out-of-range dates without ever trapping.
    static func epochMilliseconds(from date: Date) -> Int64? {
        let seconds = date.timeIntervalSince1970
        guard seconds.isFinite else { return nil }
        let scaled = (seconds * 1000.0).rounded()
        guard scaled.isFinite,
              scaled >= -maxSafeEpochMsDouble,
              scaled <= maxSafeEpochMsDouble else {
            return nil
        }
        return Int64(scaled)
    }
}

extension ExchangeID {
    static func nextEndTimeMs(earliestOpenMs: Int64, exchange: ExchangeID) -> Int64 {
        ExchangePagination.nextEndTimeMs(earliestOpenMs: earliestOpenMs, exchange: exchange)
    }

    func nextEndTimeMs(earliestOpenMs: Int64) -> Int64 {
        ExchangePagination.nextEndTimeMs(earliestOpenMs: earliestOpenMs, exchange: self)
    }
}

private func isExchangeCancellation(_ error: Error) -> Bool {
    if error is CancellationError || Task.isCancelled { return true }
    if let urlError = error as? URLError, urlError.code == .cancelled { return true }
    return false
}

private func resolveEndTimeMs(_ endTime: Date?) throws -> Int64? {
    guard let endTime else { return nil }
    guard let ms = ExchangePagination.epochMilliseconds(from: endTime) else {
        throw APIError.invalidURL
    }
    return ms
}

private func isJSONBool(_ value: Any) -> Bool {
    if type(of: value) == Bool.self { return true }
    if let n = value as? NSNumber {
        #if canImport(Darwin)
        return CFGetTypeID(n) == CFBooleanGetTypeID()
        #else
        return type(of: n) == type(of: NSNumber(value: true))
        #endif
    }
    return false
}

private func finiteCandleNumber(_ value: Any) -> Double? {
    guard !isJSONBool(value), let parsed = optNum(value), parsed.isFinite else {
        return nil
    }
    return parsed
}

private func validatedCandle(openMs: Double,
                             open o: Double,
                             high h: Double,
                             low l: Double,
                             close c: Double,
                             volume v: Double,
                             isClosed: Bool) -> Candle? {
    let maxMag = 1e100
    let minPrice = 1e-100
    guard openMs.isFinite, openMs >= 0, openMs <= ExchangePagination.maxSafeEpochMsDouble,
          o.isFinite, h.isFinite, l.isFinite, c.isFinite, v.isFinite,
          o >= minPrice, h >= minPrice, l >= minPrice, c >= minPrice,
          o <= maxMag, h <= maxMag, l <= maxMag, c <= maxMag,
          h >= l,
          v >= 0, v <= maxMag else {
        return nil
    }
    let normalizedHigh = max(h, max(o, c))
    let normalizedLow = min(l, min(o, c))
    return Candle(
        time: Date(timeIntervalSince1970: openMs / 1000.0),
        open: o,
        high: normalizedHigh,
        low: normalizedLow,
        close: c,
        volume: v,
        isClosed: isClosed
    )
}

private func fetchExchangeJSON(url: URL, transport: any HTTPTransport) async throws -> Any {
    try Task.checkCancellation()
    var request = URLRequest(url: url)
    request.httpMethod = "GET"
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    let (data, status) = try await transport.send(request)
    guard (200..<300).contains(status) else {
        throw APIError.badStatus(status, url.host ?? "server")
    }
    return try JSONSerialization.jsonObject(with: data)
}

/// Thread-safe "which mirror worked last" memory for clients with several hosts.
final class HostPreference: @unchecked Sendable {
    private let lock = NSLock()
    private var index: [MarketType: Int] = [:]

    func get(_ market: MarketType) -> Int {
        lock.lock(); defer { lock.unlock() }
        return index[market] ?? 0
    }

    func set(_ market: MarketType, _ value: Int) {
        lock.lock(); index[market] = value; lock.unlock()
    }
}

// MARK: - Binance

final class BinanceClient: ExchangeClient, @unchecked Sendable {
    static let spotMaxCandleLimit = 1000
    static let futuresMaxCandleLimit = 1500

    let id = ExchangeID.binance
    private let preference = HostPreference()
    private let transport: any HTTPTransport

    init(transport: any HTTPTransport = URLSessionTransport.standard) {
        self.transport = transport
    }

    /// REST + WebSocket mirrors. binance.vision is Binance's public market-data mirror
    /// and works in some regions where api.binance.com is blocked (spot only).
    private func hosts(_ market: MarketType) -> [(rest: String, ws: String)] {
        switch market {
        case .spot:
            return [("https://api.binance.com/api/v3", "wss://stream.binance.com:9443"),
                    ("https://data-api.binance.vision/api/v3", "wss://data-stream.binance.vision")]
        case .futures:
            return [("https://fapi.binance.com/fapi/v1", "wss://fstream.binance.com")]
        }
    }

    func withHosts<T>(_ market: MarketType, _ op: (String) async throws -> T) async throws -> T {
        let list = hosts(market)
        let start = preference.get(market) % list.count
        var lastError: Error = APIError.invalidURL
        for offset in 0..<list.count {
            try Task.checkCancellation()
            let i = (start + offset) % list.count
            do {
                let value = try await op(list[i].rest)
                preference.set(market, i)
                return value
            } catch {
                if isExchangeCancellation(error) { throw CancellationError() }
                lastError = error
            }
        }
        throw lastError
    }

    static func candlesURL(base: String,
                           symbol: String,
                           timeframe: Timeframe,
                           market: MarketType,
                           limit: Int,
                           endTimeMs: Int64? = nil) throws -> URL {
        let cap = market == .spot ? spotMaxCandleLimit : futuresMaxCandleLimit
        let clampedLimit = max(1, min(limit, cap))
        var query: [String: String] = [
            "symbol": symbol,
            "interval": timeframe.binanceInterval,
            "limit": String(clampedLimit)
        ]
        if let endTimeMs {
            guard endTimeMs > 0 else { throw APIError.invalidURL }
            query["endTime"] = String(endTimeMs)
        }
        return try HTTP.url("\(base)/klines", query)
    }

    static func parseCandles(_ rows: [[Any]], nowMs: Double = Date().timeIntervalSince1970 * 1000) -> [Candle] {
        rows.compactMap { r in
            guard r.count >= 7,
                  let openMs = finiteCandleNumber(r[0]),
                  let o = finiteCandleNumber(r[1]),
                  let h = finiteCandleNumber(r[2]),
                  let l = finiteCandleNumber(r[3]),
                  let c = finiteCandleNumber(r[4]),
                  let v = finiteCandleNumber(r[5]),
                  let closeMs = finiteCandleNumber(r[6]) else {
                return nil
            }
            return validatedCandle(openMs: openMs, open: o, high: h, low: l, close: c, volume: v, isClosed: closeMs < nowMs)
        }
    }

    func candles(symbol: String, timeframe: Timeframe, market: MarketType, limit: Int, endTime: Date?) async throws -> [Candle] {
        guard limit > 0 else { return [] }
        let endTimeMs = try resolveEndTimeMs(endTime)
        if let endTimeMs, endTimeMs <= 0 { return [] }
        return try await withHosts(market) { base in
            let url = try Self.candlesURL(base: base, symbol: symbol, timeframe: timeframe,
                                          market: market, limit: limit, endTimeMs: endTimeMs)
            guard let rows = try await fetchExchangeJSON(url: url, transport: self.transport) as? [[Any]] else {
                throw APIError.decoding("Binance klines")
            }
            return Self.parseCandles(rows)
        }
    }

    func tickers(market: MarketType) async throws -> [Ticker] {
        try await withHosts(market) { base in
            let url = try HTTP.url("\(base)/ticker/24hr", [:])
            guard let rows = try await fetchExchangeJSON(url: url, transport: self.transport) as? [[String: Any]] else {
                throw APIError.decoding("Binance tickers")
            }
            return rows.compactMap { d in
                guard let s = d["symbol"] as? String, Symbol.isTradable(s) else { return nil }
                let qv = num(d["quoteVolume"])
                guard qv.isFinite, qv > 0 else { return nil }
                return Ticker(symbol: s, lastPrice: num(d["lastPrice"]), changePercent: num(d["priceChangePercent"]),
                              high24h: num(d["highPrice"]), low24h: num(d["lowPrice"]), quoteVolume: qv)
            }
        }
    }

    private func wsURL(_ market: MarketType, streams: [String]) -> URL? {
        let list = hosts(market)
        let ws = list[preference.get(market) % list.count].ws
        return URL(string: "\(ws)/stream?streams=\(streams.joined(separator: "/"))")
    }

    func tickerStream(symbols: [String], market: MarketType) -> AsyncThrowingStream<TickerUpdate, Error> {
        guard !symbols.isEmpty,
              let url = wsURL(market, streams: symbols.map { "\($0.lowercased())@ticker" }) else {
            return AsyncThrowingStream { $0.finish() }
        }
        return .flatMapping(WebSocketStream.messages(url: url), Self.parseTicker)
    }

    static func parseTicker(_ data: Data) -> [TickerUpdate] {
        guard let root = jsonObject(data), let d = root["data"] as? [String: Any],
              let s = d["s"] as? String else { return [] }
        return [TickerUpdate(symbol: s, lastPrice: optNum(d["c"]), changePercent: optNum(d["P"]),
                             high24h: optNum(d["h"]), low24h: optNum(d["l"]), quoteVolume: optNum(d["q"]))]
    }

    func candleStream(symbol: String, timeframe: Timeframe, market: MarketType) -> AsyncThrowingStream<Candle, Error> {
        guard let url = wsURL(market, streams: ["\(symbol.lowercased())@kline_\(timeframe.binanceInterval)"]) else {
            return AsyncThrowingStream { $0.finish() }
        }
        return .flatMapping(WebSocketStream.messages(url: url), Self.parseKline)
    }

    static func parseKline(_ data: Data) -> [Candle] {
        guard let root = jsonObject(data), let d = root["data"] as? [String: Any],
              let k = d["k"] as? [String: Any] else { return [] }
        return [Candle(time: Date(timeIntervalSince1970: num(k["t"]) / 1000),
                       open: num(k["o"]), high: num(k["h"]), low: num(k["l"]), close: num(k["c"]),
                       volume: num(k["v"]), isClosed: (k["x"] as? Bool) ?? false)]
    }
}

// MARK: - Bybit (v5)

final class BybitClient: ExchangeClient, @unchecked Sendable {
    static let maxCandleLimit = 1000

    let id = ExchangeID.bybit
    let rest = "https://api.bybit.com/v5/market"
    private let transport: any HTTPTransport

    init(transport: any HTTPTransport = URLSessionTransport.standard) {
        self.transport = transport
    }

    func category(_ m: MarketType) -> String { m == .spot ? "spot" : "linear" }
    private func wsURL(_ m: MarketType) -> URL { URL(string: "wss://stream.bybit.com/v5/public/\(category(m))")! }

    func list(_ url: URL, _ what: String) async throws -> [Any] {
        guard let root = try await fetchExchangeJSON(url: url, transport: transport) as? [String: Any] else {
            throw APIError.decoding(what)
        }
        if let code = root["retCode"] as? Int, code != 0 { throw APIError.decoding("\(what) (\(root["retMsg"] ?? code))") }
        guard let result = root["result"] as? [String: Any], let list = result["list"] as? [Any] else {
            throw APIError.decoding(what)
        }
        return list
    }

    static func candlesURL(rest: String = "https://api.bybit.com/v5/market",
                           symbol: String,
                           timeframe: Timeframe,
                           market: MarketType,
                           limit: Int,
                           endTimeMs: Int64? = nil) throws -> URL {
        let clampedLimit = max(1, min(limit, maxCandleLimit))
        var query: [String: String] = [
            "category": market == .spot ? "spot" : "linear",
            "symbol": symbol,
            "interval": timeframe.bybitInterval,
            "limit": String(clampedLimit)
        ]
        if let endTimeMs {
            guard endTimeMs > 0 else { throw APIError.invalidURL }
            query["end"] = String(endTimeMs)
        }
        return try HTTP.url("\(rest)/kline", query)
    }

    static func parseCandles(_ rows: [[Any]], timeframe: Timeframe, now: Date = Date()) -> [Candle] {
        // Bybit returns newest first.
        rows.reversed().compactMap { r in
            guard r.count >= 6,
                  let openMs = finiteCandleNumber(r[0]),
                  let o = finiteCandleNumber(r[1]),
                  let h = finiteCandleNumber(r[2]),
                  let l = finiteCandleNumber(r[3]),
                  let c = finiteCandleNumber(r[4]),
                  let v = finiteCandleNumber(r[5]) else {
                return nil
            }
            let t = Date(timeIntervalSince1970: openMs / 1000.0)
            return validatedCandle(openMs: openMs, open: o, high: h, low: l, close: c, volume: v,
                                   isClosed: t.addingTimeInterval(timeframe.seconds) <= now)
        }
    }

    func candles(symbol: String, timeframe: Timeframe, market: MarketType, limit: Int, endTime: Date?) async throws -> [Candle] {
        guard limit > 0 else { return [] }
        let endTimeMs = try resolveEndTimeMs(endTime)
        if let endTimeMs, endTimeMs <= 0 { return [] }
        let url = try Self.candlesURL(rest: rest, symbol: symbol, timeframe: timeframe,
                                      market: market, limit: limit, endTimeMs: endTimeMs)
        let rows = try await list(url, "Bybit klines").compactMap { $0 as? [Any] }
        return Self.parseCandles(rows, timeframe: timeframe)
    }

    func tickers(market: MarketType) async throws -> [Ticker] {
        let url = try HTTP.url("\(rest)/tickers", ["category": category(market)])
        return try await list(url, "Bybit tickers").compactMap { item in
            guard let d = item as? [String: Any], let s = d["symbol"] as? String, Symbol.isTradable(s) else { return nil }
            let qv = num(d["turnover24h"])
            guard qv.isFinite, qv > 0 else { return nil }
            return Ticker(symbol: s, lastPrice: num(d["lastPrice"]), changePercent: num(d["price24hPcnt"]) * 100,
                          high24h: num(d["highPrice24h"]), low24h: num(d["lowPrice24h"]), quoteVolume: qv)
        }
    }

    private func subscribeMessages(_ topics: [String]) -> [String] {
        // Spot allows at most 10 topics per subscribe request.
        topics.chunked(into: 10).map { chunk in
            let args = chunk.map { "\"\($0)\"" }.joined(separator: ",")
            return "{\"op\":\"subscribe\",\"args\":[\(args)]}"
        }
    }

    func tickerStream(symbols: [String], market: MarketType) -> AsyncThrowingStream<TickerUpdate, Error> {
        guard !symbols.isEmpty else { return AsyncThrowingStream { $0.finish() } }
        let ws = WebSocketStream.messages(url: wsURL(market),
                                          initialMessages: subscribeMessages(symbols.map { "tickers.\($0)" }),
                                          pingMessage: "{\"op\":\"ping\"}")
        return .flatMapping(ws, Self.parseTicker)
    }

    static func parseTicker(_ data: Data) -> [TickerUpdate] {
        guard let root = jsonObject(data), let topic = root["topic"] as? String, topic.hasPrefix("tickers."),
              let d = root["data"] as? [String: Any] else { return [] }
        let symbol = (d["symbol"] as? String) ?? String(topic.dropFirst("tickers.".count))
        return [TickerUpdate(symbol: symbol, lastPrice: optNum(d["lastPrice"]),
                             changePercent: optNum(d["price24hPcnt"]).map { $0 * 100 },
                             high24h: optNum(d["highPrice24h"]), low24h: optNum(d["lowPrice24h"]),
                             quoteVolume: optNum(d["turnover24h"]))]
    }

    func candleStream(symbol: String, timeframe: Timeframe, market: MarketType) -> AsyncThrowingStream<Candle, Error> {
        let topic = "kline.\(timeframe.bybitInterval).\(symbol)"
        let ws = WebSocketStream.messages(url: wsURL(market), initialMessages: subscribeMessages([topic]),
                                          pingMessage: "{\"op\":\"ping\"}")
        return .flatMapping(ws) { Self.parseKline($0, topic: topic) }
    }

    static func parseKline(_ data: Data, topic: String) -> [Candle] {
        guard let root = jsonObject(data), (root["topic"] as? String) == topic,
              let rows = root["data"] as? [[String: Any]] else { return [] }
        return rows.map { k in
            Candle(time: Date(timeIntervalSince1970: num(k["start"]) / 1000),
                   open: num(k["open"]), high: num(k["high"]), low: num(k["low"]), close: num(k["close"]),
                   volume: num(k["volume"]), isClosed: (k["confirm"] as? Bool) ?? false)
        }
    }
}

// MARK: - OKX (v5) — last-resort fallback

final class OKXClient: ExchangeClient, @unchecked Sendable {
    static let recentMaxCandleLimit = 300
    static let historyMaxCandleLimit = 100

    let id = ExchangeID.okx
    let rest = "https://www.okx.com/api/v5/market"
    let apiRoot = "https://www.okx.com/api/v5"
    private let transport: any HTTPTransport

    init(transport: any HTTPTransport = URLSessionTransport.standard) {
        self.transport = transport
    }

    static func instId(_ symbol: String, _ market: MarketType) -> String {
        let base = Symbol.base(of: symbol)
        return market == .spot ? "\(base)-USDT" : "\(base)-USDT-SWAP"
    }

    static func symbol(fromInstId inst: String) -> String {
        inst.replacingOccurrences(of: "-SWAP", with: "").replacingOccurrences(of: "-", with: "")
    }

    func data(_ url: URL, _ what: String) async throws -> [Any] {
        guard let root = try await fetchExchangeJSON(url: url, transport: transport) as? [String: Any] else {
            throw APIError.decoding(what)
        }
        if let code = root["code"] as? String, code != "0" { throw APIError.decoding("\(what) (\(root["msg"] ?? code))") }
        guard let rows = root["data"] as? [Any] else { throw APIError.decoding(what) }
        return rows
    }

    private static func candle(_ r: [Any]) -> Candle? {
        guard r.count >= 6,
              let openMs = finiteCandleNumber(r[0]),
              let o = finiteCandleNumber(r[1]),
              let h = finiteCandleNumber(r[2]),
              let l = finiteCandleNumber(r[3]),
              let c = finiteCandleNumber(r[4]),
              let v = finiteCandleNumber(r[5]) else {
            return nil
        }
        let confirmed: Bool
        if r.count >= 9 {
            if let s = r[8] as? String {
                confirmed = (s == "1")
            } else if !isJSONBool(r[8]), let n = r[8] as? Int {
                confirmed = (n == 1)
            } else if !isJSONBool(r[8]), let n = r[8] as? NSNumber {
                confirmed = (n.intValue == 1)
            } else {
                confirmed = false
            }
        } else {
            confirmed = true
        }
        return validatedCandle(openMs: openMs, open: o, high: h, low: l, close: c, volume: v, isClosed: confirmed)
    }

    static func candlesURL(rest: String = "https://www.okx.com/api/v5/market",
                           symbol: String,
                           timeframe: Timeframe,
                           market: MarketType,
                           limit: Int,
                           endTimeMs: Int64? = nil) throws -> URL {
        if let endTimeMs {
            guard endTimeMs > 0 else { throw APIError.invalidURL }
            let clampedLimit = max(1, min(limit, historyMaxCandleLimit))
            return try HTTP.url("\(rest)/history-candles", [
                "instId": Self.instId(symbol, market),
                "bar": timeframe.okxBar,
                "limit": String(clampedLimit),
                "after": String(endTimeMs)
            ])
        } else {
            let clampedLimit = max(1, min(limit, recentMaxCandleLimit))
            return try HTTP.url("\(rest)/candles", [
                "instId": Self.instId(symbol, market),
                "bar": timeframe.okxBar,
                "limit": String(clampedLimit)
            ])
        }
    }

    static func parseCandles(_ rows: [[Any]]) -> [Candle] {
        // OKX returns newest first.
        rows.reversed().compactMap(Self.candle)
    }

    func candles(symbol: String, timeframe: Timeframe, market: MarketType, limit: Int, endTime: Date?) async throws -> [Candle] {
        guard limit > 0 else { return [] }
        let endTimeMs = try resolveEndTimeMs(endTime)
        if let endTimeMs, endTimeMs <= 0 { return [] }
        let url = try Self.candlesURL(rest: rest, symbol: symbol, timeframe: timeframe,
                                      market: market, limit: limit, endTimeMs: endTimeMs)
        let rows = try await data(url, "OKX candles").compactMap { $0 as? [Any] }
        return Self.parseCandles(rows)
    }

    private static func ticker(_ d: [String: Any], _ market: MarketType) -> Ticker? {
        guard let inst = d["instId"] as? String else { return nil }
        let isSwap = inst.hasSuffix("-USDT-SWAP")
        guard (market == .spot && inst.hasSuffix("-USDT")) || (market == .futures && isSwap) else { return nil }
        let symbol = symbol(fromInstId: inst)
        guard Symbol.isTradable(symbol) else { return nil }
        let last = num(d["last"]), open = num(d["open24h"])
        // Spot volCcy24h is quoted in USDT; swap volCcy24h is in the base coin.
        let qv = isSwap ? num(d["volCcy24h"]) * last : num(d["volCcy24h"])
        guard qv.isFinite, qv > 0 else { return nil }
        return Ticker(symbol: symbol, lastPrice: last, changePercent: open > 0 ? (last - open) / open * 100 : 0,
                      high24h: num(d["high24h"]), low24h: num(d["low24h"]), quoteVolume: qv)
    }

    func tickers(market: MarketType) async throws -> [Ticker] {
        let url = try HTTP.url("\(rest)/tickers", ["instType": market == .spot ? "SPOT" : "SWAP"])
        return try await data(url, "OKX tickers").compactMap { ($0 as? [String: Any]).flatMap { Self.ticker($0, market) } }
    }

    private func subscribe(_ args: [[String: String]]) -> [String] {
        args.chunked(into: 20).compactMap { chunk in
            let payload: [String: Any] = ["op": "subscribe", "args": chunk]
            guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
            return String(data: data, encoding: .utf8)
        }
    }

    func tickerStream(symbols: [String], market: MarketType) -> AsyncThrowingStream<TickerUpdate, Error> {
        guard !symbols.isEmpty else { return AsyncThrowingStream { $0.finish() } }
        let args = symbols.map { ["channel": "tickers", "instId": Self.instId($0, market)] }
        let ws = WebSocketStream.messages(url: URL(string: "wss://ws.okx.com:8443/ws/v5/public")!,
                                          initialMessages: subscribe(args), pingMessage: "ping", pingInterval: 20)
        return .flatMapping(ws) { Self.parseTicker($0, market: market) }
    }

    static func parseTicker(_ data: Data, market: MarketType) -> [TickerUpdate] {
        guard let root = jsonObject(data), let rows = root["data"] as? [[String: Any]] else { return [] }
        return rows.compactMap { ticker($0, market) }.map {
            TickerUpdate(symbol: $0.symbol, lastPrice: $0.lastPrice, changePercent: $0.changePercent,
                         high24h: $0.high24h, low24h: $0.low24h, quoteVolume: $0.quoteVolume)
        }
    }

    func candleStream(symbol: String, timeframe: Timeframe, market: MarketType) -> AsyncThrowingStream<Candle, Error> {
        let args = [["channel": "candle\(timeframe.okxBar)", "instId": Self.instId(symbol, market)]]
        let ws = WebSocketStream.messages(url: URL(string: "wss://ws.okx.com:8443/ws/v5/business")!,
                                          initialMessages: subscribe(args), pingMessage: "ping", pingInterval: 20)
        return .flatMapping(ws, Self.parseKline)
    }

    static func parseKline(_ data: Data) -> [Candle] {
        guard let root = jsonObject(data), let rows = root["data"] as? [[Any]] else { return [] }
        return rows.compactMap(candle)
    }
}
