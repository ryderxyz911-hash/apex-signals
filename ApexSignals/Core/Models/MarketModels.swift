import Foundation

// MARK: - Timeframe

enum Timeframe: String, CaseIterable, Identifiable, Codable, Sendable {
    case m1 = "1m", m3 = "3m", m5 = "5m", m15 = "15m", m30 = "30m"
    case h1 = "1h", h2 = "2h", h4 = "4h", h6 = "6h", h12 = "12h"
    case d1 = "1d", w1 = "1w"

    var id: String { rawValue }

    /// Short label shown in the UI chips.
    var label: String {
        switch self {
        case .d1: return "1D"
        case .w1: return "1W"
        default: return rawValue
        }
    }

    var seconds: TimeInterval {
        switch self {
        case .m1: return 60
        case .m3: return 180
        case .m5: return 300
        case .m15: return 900
        case .m30: return 1800
        case .h1: return 3600
        case .h2: return 7200
        case .h4: return 14400
        case .h6: return 21600
        case .h12: return 43200
        case .d1: return 86400
        case .w1: return 604800
        }
    }

    var binanceInterval: String { rawValue }

    var bybitInterval: String {
        switch self {
        case .m1: return "1"
        case .m3: return "3"
        case .m5: return "5"
        case .m15: return "15"
        case .m30: return "30"
        case .h1: return "60"
        case .h2: return "120"
        case .h4: return "240"
        case .h6: return "360"
        case .h12: return "720"
        case .d1: return "D"
        case .w1: return "W"
        }
    }

    var okxBar: String {
        switch self {
        case .m1, .m3, .m5, .m15, .m30: return rawValue
        case .h1: return "1H"
        case .h2: return "2H"
        case .h4: return "4H"
        case .h6: return "6Hutc"
        case .h12: return "12Hutc"
        case .d1: return "1Dutc"
        case .w1: return "1Wutc"
        }
    }

    var tradingViewInterval: String {
        switch self {
        case .d1: return "D"
        case .w1: return "W"
        default: return bybitInterval
        }
    }

    /// The next two higher timeframes, used for multi-timeframe confirmation.
    var confirmationTimeframes: [Timeframe] {
        let all = Timeframe.allCases
        guard let i = all.firstIndex(of: self) else { return [] }
        // Skip one step on very low timeframes so confirmation is meaningful (1m -> 5m, 15m).
        let ladder: [Timeframe] = [.m1, .m5, .m15, .h1, .h4, .d1, .w1]
        if let li = ladder.firstIndex(of: self) {
            return Array(ladder.dropFirst(li + 1).prefix(2))
        }
        let higher = ladder.filter { $0.seconds > all[i].seconds }
        return Array(higher.prefix(2))
    }

    /// Timeframes offered in the chart chip bar.
    static let chartChoices: [Timeframe] = [.m1, .m3, .m5, .m15, .m30, .h1, .h2, .h4, .h12, .d1, .w1]
}

// MARK: - Market / exchange

enum MarketType: String, CaseIterable, Identifiable, Codable, Sendable {
    case spot, futures
    var id: String { rawValue }
    var label: String { self == .spot ? "Spot" : "Perpetual" }
    var shortLabel: String { self == .spot ? "SPOT" : "PERP" }
}

enum ExchangeID: String, CaseIterable, Identifiable, Codable, Sendable {
    case binance, bybit, okx
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .binance: return "Binance"
        case .bybit: return "Bybit"
        case .okx: return "OKX"
        }
    }
    /// Exchanges the user can choose as primary. OKX is used as a silent last-resort fallback.
    static let selectable: [ExchangeID] = [.binance, .bybit]
}

// MARK: - Candle

struct Candle: Identifiable, Hashable, Codable, Sendable {
    /// Candle open time.
    let time: Date
    var open: Double
    var high: Double
    var low: Double
    var close: Double
    var volume: Double
    var isClosed: Bool

    var id: TimeInterval { time.timeIntervalSince1970 }
    var isBullish: Bool { close >= open }
    var bodyHigh: Double { max(open, close) }
    var bodyLow: Double { min(open, close) }
    var range: Double { high - low }
}

// MARK: - Ticker

struct Ticker: Identifiable, Hashable, Sendable {
    let symbol: String
    var lastPrice: Double
    /// 24h change in percent units (2.5 == +2.5 %).
    var changePercent: Double
    var high24h: Double
    var low24h: Double
    /// 24h volume in quote currency (USDT).
    var quoteVolume: Double

    var id: String { symbol }
    var baseAsset: String { Symbol.base(of: symbol) }
}

/// Partial ticker update coming from a live stream (fields may be missing on delta messages).
struct TickerUpdate: Sendable {
    let symbol: String
    var lastPrice: Double?
    var changePercent: Double?
    var high24h: Double?
    var low24h: Double?
    var quoteVolume: Double?
}

extension Ticker {
    mutating func apply(_ u: TickerUpdate) {
        if let v = u.lastPrice { lastPrice = v }
        if let v = u.changePercent { changePercent = v }
        if let v = u.high24h { high24h = v }
        if let v = u.low24h { low24h = v }
        if let v = u.quoteVolume { quoteVolume = v }
    }

    init(update u: TickerUpdate) {
        self.init(symbol: u.symbol,
                  lastPrice: u.lastPrice ?? 0,
                  changePercent: u.changePercent ?? 0,
                  high24h: u.high24h ?? 0,
                  low24h: u.low24h ?? 0,
                  quoteVolume: u.quoteVolume ?? 0)
    }
}

// MARK: - Symbol helpers

enum Symbol {
    static let quote = "USDT"

    static func base(of symbol: String) -> String {
        symbol.hasSuffix(quote) ? String(symbol.dropLast(quote.count)) : symbol
    }

    /// Stablecoins and fiat pairs that never produce useful trading signals.
    static let excludedBases: Set<String> = [
        "USDC", "FDUSD", "TUSD", "USDP", "DAI", "BUSD", "EUR", "GBP", "TRY", "BRL", "AEUR",
        "USDE", "PYUSD", "USD1", "XUSD", "BFUSD", "RLUSD", "USDS", "EURI", "UST", "USTC"
    ]

    static func isTradable(_ symbol: String) -> Bool {
        guard symbol.hasSuffix(quote) else { return false }
        let base = base(of: symbol)
        if base.isEmpty || excludedBases.contains(base) { return false }
        // Binance leveraged tokens.
        for suffix in ["UP", "DOWN", "BULL", "BEAR"] where base.hasSuffix(suffix) && base.count > suffix.count + 1 {
            return false
        }
        return true
    }

    static let defaultWatchlist = ["BTCUSDT", "ETHUSDT", "SOLUSDT", "BNBUSDT", "XRPUSDT"]
}
