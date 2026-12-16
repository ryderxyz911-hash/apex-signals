import Foundation

/// A source of market data. All symbols use the unified `BASEUSDT` format.
protocol ExchangeClient: AnyObject, Sendable {
    var id: ExchangeID { get }
    func candles(symbol: String, timeframe: Timeframe, market: MarketType, limit: Int) async throws -> [Candle]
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
    let id = ExchangeID.binance
    private let preference = HostPreference()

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
            let i = (start + offset) % list.count
            do {
                let value = try await op(list[i].rest)
                preference.set(market, i)
                return value
            } catch {
                if error is CancellationError { throw error }
                lastError = error
            }
        }
        throw lastError
    }

    func candles(symbol: String, timeframe: Timeframe, market: MarketType, limit: Int) async throws -> [Candle] {
        try await withHosts(market) { base in
            let url = try HTTP.url("\(base)/klines", [
                "symbol": symbol, "interval": timeframe.binanceInterval, "limit": String(min(limit, 1000))
            ])
            guard let rows = try await HTTP.json(url) as? [[Any]] else { throw APIError.decoding("Binance klines") }
            let nowMs = Date().timeIntervalSince1970 * 1000
            return rows.compactMap { r in
                guard r.count >= 7 else { return nil }
                return Candle(time: Date(timeIntervalSince1970: num(r[0]) / 1000),
                              open: num(r[1]), high: num(r[2]), low: num(r[3]), close: num(r[4]),
                              volume: num(r[5]), isClosed: num(r[6]) < nowMs)
            }
        }
    }

    func tickers(market: MarketType) async throws -> [Ticker] {
        try await withHosts(market) { base in
            let url = try HTTP.url("\(base)/ticker/24hr", [:])
            guard let rows = try await HTTP.json(url) as? [[String: Any]] else { throw APIError.decoding("Binance tickers") }
            return rows.compactMap { d in
                guard let s = d["symbol"] as? String, Symbol.isTradable(s) else { return nil }
                let qv = num(d["quoteVolume"])
                guard qv > 0 else { return nil }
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
    let id = ExchangeID.bybit
    let rest = "https://api.bybit.com/v5/market"

    func category(_ m: MarketType) -> String { m == .spot ? "spot" : "linear" }
    private func wsURL(_ m: MarketType) -> URL { URL(string: "wss://stream.bybit.com/v5/public/\(category(m))")! }

    func list(_ url: URL, _ what: String) async throws -> [Any] {
        guard let root = try await HTTP.json(url) as? [String: Any] else { throw APIError.decoding(what) }
        if let code = root["retCode"] as? Int, code != 0 { throw APIError.decoding("\(what) (\(root["retMsg"] ?? code))") }
        guard let result = root["result"] as? [String: Any], let list = result["list"] as? [Any] else {
            throw APIError.decoding(what)
        }
        return list
    }

    func candles(symbol: String, timeframe: Timeframe, market: MarketType, limit: Int) async throws -> [Candle] {
        let url = try HTTP.url("\(rest)/kline", [
            "category": category(market), "symbol": symbol,
            "interval": timeframe.bybitInterval, "limit": String(min(limit, 1000))
        ])
        let rows = try await list(url, "Bybit klines").compactMap { $0 as? [Any] }
        let now = Date()
        // Bybit returns newest first.
        return rows.reversed().compactMap { r in
            guard r.count >= 6 else { return nil }
            let t = Date(timeIntervalSince1970: num(r[0]) / 1000)
            return Candle(time: t, open: num(r[1]), high: num(r[2]), low: num(r[3]), close: num(r[4]),
                          volume: num(r[5]), isClosed: t.addingTimeInterval(timeframe.seconds) <= now)
        }
    }

    func tickers(market: MarketType) async throws -> [Ticker] {
        let url = try HTTP.url("\(rest)/tickers", ["category": category(market)])
        return try await list(url, "Bybit tickers").compactMap { item in
            guard let d = item as? [String: Any], let s = d["symbol"] as? String, Symbol.isTradable(s) else { return nil }
            let qv = num(d["turnover24h"])
            guard qv > 0 else { return nil }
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
    let id = ExchangeID.okx
    let rest = "https://www.okx.com/api/v5/market"
    let apiRoot = "https://www.okx.com/api/v5"

    static func instId(_ symbol: String, _ market: MarketType) -> String {
        let base = Symbol.base(of: symbol)
        return market == .spot ? "\(base)-USDT" : "\(base)-USDT-SWAP"
    }

    static func symbol(fromInstId inst: String) -> String {
        inst.replacingOccurrences(of: "-SWAP", with: "").replacingOccurrences(of: "-", with: "")
    }

    func data(_ url: URL, _ what: String) async throws -> [Any] {
        guard let root = try await HTTP.json(url) as? [String: Any] else { throw APIError.decoding(what) }
        if let code = root["code"] as? String, code != "0" { throw APIError.decoding("\(what) (\(root["msg"] ?? code))") }
        guard let rows = root["data"] as? [Any] else { throw APIError.decoding(what) }
        return rows
    }

    private static func candle(_ r: [Any]) -> Candle? {
        guard r.count >= 6 else { return nil }
        let confirmed = r.count >= 9 ? (r[8] as? String) == "1" : true
        return Candle(time: Date(timeIntervalSince1970: num(r[0]) / 1000),
                      open: num(r[1]), high: num(r[2]), low: num(r[3]), close: num(r[4]),
                      volume: num(r[5]), isClosed: confirmed)
    }

    func candles(symbol: String, timeframe: Timeframe, market: MarketType, limit: Int) async throws -> [Candle] {
        let url = try HTTP.url("\(rest)/candles", [
            "instId": Self.instId(symbol, market), "bar": timeframe.okxBar, "limit": String(min(limit, 300))
        ])
        let rows = try await data(url, "OKX candles").compactMap { $0 as? [Any] }
        return rows.reversed().compactMap(Self.candle)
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
        guard qv > 0 else { return nil }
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
