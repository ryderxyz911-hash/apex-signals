import Foundation

// MARK: - Fear & Greed Index (alternative.me)

enum FearGreedClient {
    static let endpoint = URL(string: "https://api.alternative.me/fng/?limit=2")!

    static func fetch() async throws -> FearGreedReading {
        let data = try await HTTP.get(endpoint)
        guard let reading = parse(data) else {
            throw APIError.decoding("Fear & Greed")
        }
        return reading
    }

    static func parse(_ data: Data) -> FearGreedReading? {
        guard let root = jsonObject(data),
              let rows = root["data"] as? [[String: Any]],
              let first = rows.first,
              let val = optNum(first["value"]) else { return nil }
        let value = max(0, min(100, Int(val.rounded())))
        let classification = (first["value_classification"] as? String) ?? classify(value)
        let ts = optNum(first["timestamp"]).map { Date(timeIntervalSince1970: $0) } ?? Date()
        let prev = rows.dropFirst().first.flatMap { optNum($0["value"]) }.map { max(0, min(100, Int($0.rounded()))) }
        return FearGreedReading(value: value, classification: classification, previousValue: prev, timestamp: ts)
    }

    static func classify(_ value: Int) -> String {
        switch value {
        case ..<25: return "Extreme Fear"
        case 25..<45: return "Fear"
        case 45..<56: return "Neutral"
        case 56..<76: return "Greed"
        default: return "Extreme Greed"
        }
    }
}

// MARK: - Shared OKX Contract Value Cache

private final class OKXContractValueCache: @unchecked Sendable {
    static let shared = OKXContractValueCache()
    private let lock = NSLock()
    private var values: [String: Double] = [:]

    func get(_ instId: String) -> Double? {
        lock.lock(); defer { lock.unlock() }
        return values[instId]
    }

    func set(_ instId: String, value: Double) {
        guard value > 0 else { return }
        lock.lock(); values[instId] = value; lock.unlock()
    }
}

// MARK: - Helpers

private func parseBookLevels(_ raw: Any?) -> [OrderBookLevel] {
    guard let rows = raw as? [[Any]] else { return [] }
    return rows.compactMap { row in
        guard row.count >= 2 else { return nil }
        let p = num(row[0]), q = num(row[1])
        guard p > 0, q > 0 else { return nil }
        return OrderBookLevel(price: p, quantity: q)
    }
}

// MARK: - Binance Derivatives & Order Book

extension BinanceClient {
    private static func validDepthLimit(_ requested: Int) -> Int {
        for bucket in [5, 10, 20, 50, 100] where requested <= bucket { return bucket }
        return 100
    }

    func orderBook(symbol: String, market: MarketType, limit: Int) async throws -> OrderBookSnapshot {
        try await withHosts(market) { base in
            let url = try HTTP.url("\(base)/depth", [
                "symbol": symbol,
                "limit": String(Self.validDepthLimit(limit))
            ])
            let data = try await HTTP.get(url)
            guard let snap = Self.parseOrderBook(data, symbol: symbol, market: market) else {
                throw APIError.decoding("Binance order book")
            }
            return snap
        }
    }

    static func parseOrderBook(_ data: Data, symbol: String, market: MarketType) -> OrderBookSnapshot? {
        guard let root = jsonObject(data) else { return nil }
        let bids = parseBookLevels(root["bids"]).sorted { $0.price > $1.price }
        let asks = parseBookLevels(root["asks"]).sorted { $0.price < $1.price }
        guard !bids.isEmpty, !asks.isEmpty else { return nil }
        return OrderBookSnapshot(symbol: symbol, market: market, timestamp: Date(), bids: bids, asks: asks)
    }

    func fundingRate(symbol: String) async throws -> FundingSnapshot {
        let url = try HTTP.url("https://fapi.binance.com/fapi/v1/premiumIndex", ["symbol": symbol])
        let data = try await HTTP.get(url)
        guard let snap = Self.parseFunding(data, symbol: symbol) else {
            throw APIError.decoding("Binance funding")
        }
        return snap
    }

    static func parseFunding(_ data: Data, symbol: String) -> FundingSnapshot? {
        guard let root = jsonObject(data), let rate = optNum(root["lastFundingRate"]) else { return nil }
        let nextTime = optNum(root["nextFundingTime"]).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0 / 1000) : nil }
        let ts = optNum(root["time"]).map { Date(timeIntervalSince1970: $0 / 1000) } ?? Date()
        return FundingSnapshot(symbol: symbol,
                               rate: rate,
                               nextFundingTime: nextTime,
                               markPrice: optNum(root["markPrice"]),
                               indexPrice: optNum(root["indexPrice"]),
                               timestamp: ts)
    }

    func openInterest(symbol: String) async throws -> OpenInterestSnapshot {
        let histURL = try HTTP.url("https://fapi.binance.com/futures/data/openInterestHist", [
            "symbol": symbol, "period": "1h", "limit": "25"
        ])
        if let histData = try? await HTTP.get(histURL),
           let snap = Self.parseOpenInterestHist(histData, symbol: symbol) {
            return snap
        }
        let currentURL = try HTTP.url("https://fapi.binance.com/fapi/v1/openInterest", ["symbol": symbol])
        let data = try await HTTP.get(currentURL)
        guard let root = jsonObject(data), let oi = optNum(root["openInterest"]) else {
            throw APIError.decoding("Binance open interest")
        }
        let ts = optNum(root["time"]).map { Date(timeIntervalSince1970: $0 / 1000) } ?? Date()
        return OpenInterestSnapshot(symbol: symbol, openInterestCoins: oi, openInterestUSD: 0,
                                    change24hPercent: nil, timestamp: ts)
    }

    static func parseOpenInterestHist(_ data: Data, symbol: String) -> OpenInterestSnapshot? {
        guard let rows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]],
              let latest = rows.last else { return nil }
        let coins = num(latest["sumOpenInterest"])
        let usd = num(latest["sumOpenInterestValue"])
        guard coins > 0 || usd > 0 else { return nil }
        var change24h: Double? = nil
        if rows.count >= 2, let first = rows.first {
            let oldVal = num(first["sumOpenInterestValue"])
            let newVal = usd > 0 ? usd : coins
            let baseVal = oldVal > 0 ? oldVal : num(first["sumOpenInterest"])
            if baseVal > 0 {
                change24h = (newVal - baseVal) / baseVal * 100
            }
        }
        let ts = optNum(latest["timestamp"]).map { Date(timeIntervalSince1970: $0 / 1000) } ?? Date()
        return OpenInterestSnapshot(symbol: symbol, openInterestCoins: coins, openInterestUSD: usd,
                                    change24hPercent: change24h, timestamp: ts)
    }

    func longShortRatio(symbol: String) async throws -> LongShortSnapshot {
        let url = try HTTP.url("https://fapi.binance.com/futures/data/topLongShortAccountRatio", [
            "symbol": symbol, "period": "1h", "limit": "2"
        ])
        let data = try await HTTP.get(url)
        guard let snap = Self.parseLongShort(data, symbol: symbol) else {
            throw APIError.decoding("Binance L/S ratio")
        }
        return snap
    }

    static func parseLongShort(_ data: Data, symbol: String) -> LongShortSnapshot? {
        guard let rows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]],
              let latest = rows.last else { return nil }
        let ratio = optNum(latest["longShortRatio"])
        let longAcc = optNum(latest["longAccount"])
        let shortAcc = optNum(latest["shortAccount"])
        guard let l = longAcc ?? ratio.map({ $0 / (1 + $0) }),
              let s = shortAcc ?? ratio.map({ 1 / (1 + $0) }),
              l >= 0, s > 0 else { return nil }
        let r = ratio ?? (l / s)
        let ts = optNum(latest["timestamp"]).map { Date(timeIntervalSince1970: $0 / 1000) } ?? Date()
        return LongShortSnapshot(symbol: symbol, longRatio: l, shortRatio: s, ratio: r, timestamp: ts)
    }

    func recentLiquidations(symbol: String) async throws -> LiquidationSummary {
        throw APIError.unsupported("Binance public REST liquidations")
    }
}

// MARK: - Bybit (v5) Derivatives & Order Book

extension BybitClient {
    func orderBook(symbol: String, market: MarketType, limit: Int) async throws -> OrderBookSnapshot {
        let url = try HTTP.url("\(rest)/orderbook", [
            "category": category(market),
            "symbol": symbol,
            "limit": String(min(max(limit, 1), 50))
        ])
        let data = try await HTTP.get(url)
        guard let snap = Self.parseOrderBook(data, symbol: symbol, market: market) else {
            throw APIError.decoding("Bybit order book")
        }
        return snap
    }

    static func parseOrderBook(_ data: Data, symbol: String, market: MarketType) -> OrderBookSnapshot? {
        guard let root = jsonObject(data) else { return nil }
        if let code = root["retCode"] as? Int, code != 0 { return nil }
        guard let result = root["result"] as? [String: Any] else { return nil }
        let bids = parseBookLevels(result["b"]).sorted { $0.price > $1.price }
        let asks = parseBookLevels(result["a"]).sorted { $0.price < $1.price }
        guard !bids.isEmpty, !asks.isEmpty else { return nil }
        let ts = optNum(result["ts"]).map { Date(timeIntervalSince1970: $0 / 1000) } ?? Date()
        return OrderBookSnapshot(symbol: symbol, market: market, timestamp: ts, bids: bids, asks: asks)
    }

    func fundingRate(symbol: String) async throws -> FundingSnapshot {
        let url = try HTTP.url("\(rest)/tickers", ["category": "linear", "symbol": symbol])
        let data = try await HTTP.get(url)
        guard let snap = Self.parseFunding(data, symbol: symbol) else {
            throw APIError.decoding("Bybit funding")
        }
        return snap
    }

    static func parseFunding(_ data: Data, symbol: String) -> FundingSnapshot? {
        guard let root = jsonObject(data) else { return nil }
        if let code = root["retCode"] as? Int, code != 0 { return nil }
        guard let result = root["result"] as? [String: Any],
              let list = result["list"] as? [[String: Any]],
              let first = list.first,
              let rate = optNum(first["fundingRate"]) else { return nil }
        let nextTime = optNum(first["nextFundingTime"]).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0 / 1000) : nil }
        return FundingSnapshot(symbol: symbol,
                               rate: rate,
                               nextFundingTime: nextTime,
                               markPrice: optNum(first["markPrice"]),
                               indexPrice: optNum(first["indexPrice"]),
                               timestamp: Date())
    }

    func openInterest(symbol: String) async throws -> OpenInterestSnapshot {
        let histURL = try HTTP.url("\(rest)/open-interest", [
            "category": "linear", "symbol": symbol, "intervalTime": "1h", "limit": "25"
        ])
        let tickerURL = try HTTP.url("\(rest)/tickers", ["category": "linear", "symbol": symbol])
        async let histReq = HTTP.get(histURL)
        async let tickerReq = try? HTTP.get(tickerURL)
        let histData = try await histReq
        let tickerData = await tickerReq
        var price = 0.0
        var usdOverride: Double? = nil
        if let tickerData, let root = jsonObject(tickerData),
           let result = root["result"] as? [String: Any],
           let list = result["list"] as? [[String: Any]],
           let first = list.first {
            price = num(first["lastPrice"])
            usdOverride = optNum(first["openInterestValue"])
        }
        guard let snap = Self.parseOpenInterest(histData, symbol: symbol, markPrice: price, usdOverride: usdOverride) else {
            throw APIError.decoding("Bybit open interest")
        }
        return snap
    }

    static func parseOpenInterest(_ data: Data, symbol: String, markPrice: Double, usdOverride: Double? = nil) -> OpenInterestSnapshot? {
        guard let root = jsonObject(data) else { return nil }
        if let code = root["retCode"] as? Int, code != 0 { return nil }
        guard let result = root["result"] as? [String: Any],
              let list = result["list"] as? [[String: Any]],
              let newest = list.first else { return nil }
        // Bybit returns newest first.
        let coins = num(newest["openInterest"])
        guard coins > 0 else { return nil }
        let usd = usdOverride ?? (markPrice > 0 ? coins * markPrice : 0)
        var change24h: Double? = nil
        if list.count >= 2, let oldest = list.last {
            let oldCoins = num(oldest["openInterest"])
            if oldCoins > 0 { change24h = (coins - oldCoins) / oldCoins * 100 }
        }
        let ts = optNum(newest["timestamp"]).map { Date(timeIntervalSince1970: $0 / 1000) } ?? Date()
        return OpenInterestSnapshot(symbol: symbol, openInterestCoins: coins, openInterestUSD: usd,
                                    change24hPercent: change24h, timestamp: ts)
    }

    func longShortRatio(symbol: String) async throws -> LongShortSnapshot {
        let url = try HTTP.url("\(rest)/account-ratio", [
            "category": "linear", "symbol": symbol, "period": "1h", "limit": "2"
        ])
        let data = try await HTTP.get(url)
        guard let snap = Self.parseLongShort(data, symbol: symbol) else {
            throw APIError.decoding("Bybit L/S ratio")
        }
        return snap
    }

    static func parseLongShort(_ data: Data, symbol: String) -> LongShortSnapshot? {
        guard let root = jsonObject(data) else { return nil }
        if let code = root["retCode"] as? Int, code != 0 { return nil }
        guard let result = root["result"] as? [String: Any],
              let list = result["list"] as? [[String: Any]],
              let newest = list.first,
              let buy = optNum(newest["buyRatio"]),
              let sell = optNum(newest["sellRatio"]),
              sell > 0 else { return nil }
        let ts = optNum(newest["timestamp"]).map { Date(timeIntervalSince1970: $0 / 1000) } ?? Date()
        return LongShortSnapshot(symbol: symbol, longRatio: buy, shortRatio: sell, ratio: buy / sell, timestamp: ts)
    }

    func recentLiquidations(symbol: String) async throws -> LiquidationSummary {
        throw APIError.unsupported("Bybit public REST liquidations")
    }
}

// MARK: - OKX (v5) Derivatives & Order Book

extension OKXClient {
    func orderBook(symbol: String, market: MarketType, limit: Int) async throws -> OrderBookSnapshot {
        let url = try HTTP.url("\(rest)/books", [
            "instId": Self.instId(symbol, market),
            "sz": String(min(max(limit, 1), 50))
        ])
        let data = try await HTTP.get(url)
        guard let snap = Self.parseOrderBook(data, symbol: symbol, market: market) else {
            throw APIError.decoding("OKX order book")
        }
        return snap
    }

    static func parseOrderBook(_ data: Data, symbol: String, market: MarketType) -> OrderBookSnapshot? {
        guard let root = jsonObject(data), (root["code"] as? String) == "0",
              let rows = root["data"] as? [[String: Any]],
              let first = rows.first else { return nil }
        let bids = parseBookLevels(first["bids"]).sorted { $0.price > $1.price }
        let asks = parseBookLevels(first["asks"]).sorted { $0.price < $1.price }
        guard !bids.isEmpty, !asks.isEmpty else { return nil }
        let ts = optNum(first["ts"]).map { Date(timeIntervalSince1970: $0 / 1000) } ?? Date()
        return OrderBookSnapshot(symbol: symbol, market: market, timestamp: ts, bids: bids, asks: asks)
    }

    func fundingRate(symbol: String) async throws -> FundingSnapshot {
        let url = try HTTP.url("\(apiRoot)/public/funding-rate", [
            "instId": Self.instId(symbol, .futures)
        ])
        let data = try await HTTP.get(url)
        guard let snap = Self.parseFunding(data, symbol: symbol) else {
            throw APIError.decoding("OKX funding")
        }
        return snap
    }

    static func parseFunding(_ data: Data, symbol: String) -> FundingSnapshot? {
        guard let root = jsonObject(data), (root["code"] as? String) == "0",
              let rows = root["data"] as? [[String: Any]],
              let first = rows.first,
              let rate = optNum(first["fundingRate"]) else { return nil }
        // fundingTime is the settlement time of the current period; nextFundingTime is the period after.
        let nextTime = (optNum(first["fundingTime"]) ?? optNum(first["nextFundingTime"]))
            .flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0 / 1000) : nil }
        let ts = optNum(first["ts"]).map { Date(timeIntervalSince1970: $0 / 1000) } ?? Date()
        return FundingSnapshot(symbol: symbol,
                               rate: rate,
                               nextFundingTime: nextTime,
                               markPrice: nil,
                               indexPrice: nil,
                               timestamp: ts)
    }

    func openInterest(symbol: String) async throws -> OpenInterestSnapshot {
        let inst = Self.instId(symbol, .futures)
        let histURL = try HTTP.url("\(apiRoot)/rubik/stat/contracts/open-interest-history", [
            "instId": inst, "period": "1H", "limit": "25"
        ])
        if let histData = try? await HTTP.get(histURL),
           let snap = Self.parseOpenInterestHist(histData, symbol: symbol, instId: inst) {
            return snap
        }
        let curURL = try HTTP.url("\(apiRoot)/public/open-interest", [
            "instType": "SWAP", "instId": inst
        ])
        let curData = try await HTTP.get(curURL)
        guard let snap = Self.parseOpenInterestCurrent(curData, symbol: symbol, instId: inst) else {
            throw APIError.decoding("OKX open interest")
        }
        return snap
    }

    static func parseOpenInterestHist(_ data: Data, symbol: String, instId: String? = nil) -> OpenInterestSnapshot? {
        guard let root = jsonObject(data), (root["code"] as? String) == "0",
              let rows = root["data"] as? [[Any]],
              let newest = rows.first, newest.count >= 4 else { return nil }
        // OKX rubik history is newest first: [ts, oi(contracts), oiCcy(coins), oiUsd]
        let contracts = num(newest[1])
        let coins = num(newest[2])
        let usd = num(newest[3])
        guard coins > 0 || usd > 0 else { return nil }
        if let instId, contracts > 0, coins > 0 {
            OKXContractValueCache.shared.set(instId, value: coins / contracts)
        }
        var change24h: Double? = nil
        if rows.count >= 2, let oldest = rows.last, oldest.count >= 4 {
            let oldUsd = num(oldest[3])
            if oldUsd > 0 && usd > 0 {
                change24h = (usd - oldUsd) / oldUsd * 100
            } else {
                let oldCoins = num(oldest[2])
                if oldCoins > 0 && coins > 0 {
                    change24h = (coins - oldCoins) / oldCoins * 100
                }
            }
        }
        let ts = optNum(newest[0]).map { Date(timeIntervalSince1970: $0 / 1000) } ?? Date()
        return OpenInterestSnapshot(symbol: symbol, openInterestCoins: coins, openInterestUSD: usd,
                                    change24hPercent: change24h, timestamp: ts)
    }

    static func parseOpenInterestCurrent(_ data: Data, symbol: String, instId: String? = nil) -> OpenInterestSnapshot? {
        guard let root = jsonObject(data), (root["code"] as? String) == "0",
              let rows = root["data"] as? [[String: Any]],
              let first = rows.first else { return nil }
        let contracts = num(first["oi"])
        let coins = num(first["oiCcy"])
        let usd = num(first["oiUsd"])
        guard coins > 0 || usd > 0 else { return nil }
        if let instId, contracts > 0, coins > 0 {
            OKXContractValueCache.shared.set(instId, value: coins / contracts)
        }
        let ts = optNum(first["ts"]).map { Date(timeIntervalSince1970: $0 / 1000) } ?? Date()
        return OpenInterestSnapshot(symbol: symbol, openInterestCoins: coins, openInterestUSD: usd,
                                    change24hPercent: nil, timestamp: ts)
    }

    func longShortRatio(symbol: String) async throws -> LongShortSnapshot {
        let inst = Self.instId(symbol, .futures)
        let topURL = try HTTP.url("\(apiRoot)/rubik/stat/contracts/long-short-account-ratio-contract-top-trader", [
            "instId": inst, "period": "1H"
        ])
        if let data = try? await HTTP.get(topURL), let snap = Self.parseLongShort(data, symbol: symbol) {
            return snap
        }
        let fallbackURL = try HTTP.url("\(apiRoot)/rubik/stat/contracts/long-short-account-ratio", [
            "ccy": Symbol.base(of: symbol), "period": "1H"
        ])
        let data = try await HTTP.get(fallbackURL)
        guard let snap = Self.parseLongShort(data, symbol: symbol) else {
            throw APIError.decoding("OKX L/S ratio")
        }
        return snap
    }

    static func parseLongShort(_ data: Data, symbol: String) -> LongShortSnapshot? {
        guard let root = jsonObject(data), (root["code"] as? String) == "0",
              let rows = root["data"] as? [[Any]],
              let newest = rows.first, newest.count >= 2 else { return nil }
        let ratio = num(newest[1])
        guard ratio > 0 else { return nil }
        let longRatio = ratio / (1.0 + ratio)
        let shortRatio = 1.0 / (1.0 + ratio)
        let ts = optNum(newest[0]).map { Date(timeIntervalSince1970: $0 / 1000) } ?? Date()
        return LongShortSnapshot(symbol: symbol, longRatio: longRatio, shortRatio: shortRatio,
                                 ratio: ratio, timestamp: ts)
    }

    private func contractValueInBase(for instId: String) async -> Double {
        if let cached = OKXContractValueCache.shared.get(instId) { return cached }
        guard let url = try? HTTP.url("\(apiRoot)/public/instruments", [
            "instType": "SWAP", "instId": instId
        ]),
              let data = try? await HTTP.get(url),
              let root = jsonObject(data), (root["code"] as? String) == "0",
              let rows = root["data"] as? [[String: Any]],
              let first = rows.first else { return 1.0 }
        let ctVal = num(first["ctVal"])
        let ctMult = max(1.0, num(first["ctMult"]))
        let val = ctVal > 0 ? ctVal * ctMult : 1.0
        OKXContractValueCache.shared.set(instId, value: val)
        return val
    }

    func recentLiquidations(symbol: String) async throws -> LiquidationSummary {
        let inst = Self.instId(symbol, .futures)
        let uly = "\(Symbol.base(of: symbol))-USDT"
        let url = try HTTP.url("\(apiRoot)/public/liquidation-orders", [
            "instType": "SWAP", "uly": uly, "state": "filled", "limit": "25"
        ])
        async let liqReq = HTTP.get(url)
        async let ctValReq = contractValueInBase(for: inst)
        let data = try await liqReq
        let ctVal = await ctValReq
        guard let summary = Self.parseLiquidations(data, symbol: symbol, contractValueInBase: ctVal) else {
            throw APIError.decoding("OKX liquidations")
        }
        return summary
    }

    static func parseLiquidations(_ data: Data, symbol: String, contractValueInBase: Double = 1.0) -> LiquidationSummary? {
        guard let root = jsonObject(data), (root["code"] as? String) == "0",
              let groups = root["data"] as? [[String: Any]] else { return nil }
        var events: [LiquidationEvent] = []
        let mult = contractValueInBase > 0 ? contractValueInBase : 1.0
        for group in groups {
            guard let details = group["details"] as? [[String: Any]] else { continue }
            for (idx, d) in details.enumerated() {
                let price = num(d["bkPx"])
                let sz = num(d["sz"])
                guard price > 0, sz > 0 else { continue }
                let posSide = (d["posSide"] as? String)?.lowercased()
                let orderSide = (d["side"] as? String)?.lowercased()
                // On OKX: liquidating a long triggers a forced sell ("side":"sell", "posSide":"long").
                // Liquidating a short triggers a forced buy ("side":"buy", "posSide":"short").
                let liqSide: LiquidationSide
                if posSide == "long" {
                    liqSide = .longLiquidated
                } else if posSide == "short" {
                    liqSide = .shortLiquidated
                } else {
                    liqSide = (orderSide == "sell") ? .longLiquidated : .shortLiquidated
                }
                let tsMs = optNum(d["ts"]) ?? optNum(d["time"]) ?? (Date().timeIntervalSince1970 * 1000)
                let notional = sz * mult * price
                events.append(LiquidationEvent(
                    id: "\(Int64(tsMs))-\(idx)-\(liqSide.rawValue)",
                    symbol: symbol,
                    side: liqSide,
                    price: price,
                    notionalUSD: notional,
                    timestamp: Date(timeIntervalSince1970: tsMs / 1000)
                ))
            }
        }
        return LiquidationSummary(symbol: symbol, events: events, timestamp: Date())
    }
}
