import Foundation

// MARK: - Order Book

struct OrderBookLevel: Hashable, Codable, Sendable {
    let price: Double
    let quantity: Double

    var notional: Double { price * quantity }
}

struct OrderBookSnapshot: Hashable, Codable, Sendable {
    let symbol: String
    let market: MarketType
    let timestamp: Date
    /// Sorted highest bid first.
    let bids: [OrderBookLevel]
    /// Sorted lowest ask first.
    let asks: [OrderBookLevel]

    var bestBid: Double? { bids.first?.price }
    var bestAsk: Double? { asks.first?.price }

    var midPrice: Double? {
        guard let b = bestBid, let a = bestAsk, b > 0, a > 0 else { return nil }
        return (b + a) * 0.5
    }

    var spreadPercent: Double? {
        guard let b = bestBid, let a = bestAsk, let mid = midPrice, mid > 0 else { return nil }
        return (a - b) / mid * 100
    }

    func bidNotional(levels: Int = 20) -> Double {
        bids.prefix(levels).reduce(0) { $0 + $1.notional }
    }

    func askNotional(levels: Int = 20) -> Double {
        asks.prefix(levels).reduce(0) { $0 + $1.notional }
    }

    /// Order-book imbalance in -1.0 ... +1.0 (+1 = all bids, -1 = all asks).
    func imbalance(levels: Int = 20) -> Double {
        let b = bidNotional(levels: levels)
        let a = askNotional(levels: levels)
        let total = b + a
        guard total > 0 else { return 0 }
        return (b - a) / total
    }
}

// MARK: - Futures Derivatives & Sentiment

struct FundingSnapshot: Hashable, Codable, Sendable {
    let symbol: String
    /// Raw funding rate per settlement interval (e.g. 0.0001 == +0.01%).
    let rate: Double
    let nextFundingTime: Date?
    let markPrice: Double?
    let indexPrice: Double?
    let timestamp: Date

    /// Funding rate expressed in percent (0.0001 -> 0.01).
    var ratePercent: Double { rate * 100 }
    /// Annualized funding assuming standard 8h intervals (3x/day * 365).
    var annualizedPercent: Double { rate * 100 * 3 * 365 }
}

struct OpenInterestSnapshot: Hashable, Codable, Sendable {
    let symbol: String
    /// Open interest in base asset units (coins).
    let openInterestCoins: Double
    /// Open interest in USD (quote currency).
    let openInterestUSD: Double
    /// 24-hour percentage change in open interest, if historical series was available.
    let change24hPercent: Double?
    let timestamp: Date
}

struct LongShortSnapshot: Hashable, Codable, Sendable {
    let symbol: String
    /// Fraction of accounts/positions long (0...1).
    let longRatio: Double
    /// Fraction of accounts/positions short (0...1).
    let shortRatio: Double
    /// longRatio / shortRatio.
    let ratio: Double
    let timestamp: Date

    var longPercent: Double { longRatio * 100 }
    var shortPercent: Double { shortRatio * 100 }
}

enum LiquidationSide: String, Codable, Sendable {
    /// A long position was forcibly liquidated (forced market sell).
    case longLiquidated
    /// A short position was forcibly liquidated (forced market buy).
    case shortLiquidated
}

struct LiquidationEvent: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let symbol: String
    let side: LiquidationSide
    let price: Double
    let notionalUSD: Double
    let timestamp: Date
}

struct LiquidationSummary: Hashable, Codable, Sendable {
    let symbol: String
    let events: [LiquidationEvent]
    let timestamp: Date

    var longLiquidatedUSD: Double {
        events.filter { $0.side == .longLiquidated }.reduce(0) { $0 + $1.notionalUSD }
    }

    var shortLiquidatedUSD: Double {
        events.filter { $0.side == .shortLiquidated }.reduce(0) { $0 + $1.notionalUSD }
    }

    var totalUSD: Double { longLiquidatedUSD + shortLiquidatedUSD }

    /// -1 ... +1: positive when shorts are predominantly liquidated, negative when longs are liquidated.
    var netImbalance: Double {
        let total = totalUSD
        guard total > 0 else { return 0 }
        return (shortLiquidatedUSD - longLiquidatedUSD) / total
    }
}

struct FearGreedReading: Hashable, Codable, Sendable {
    /// 0 (Extreme Fear) ... 100 (Extreme Greed).
    let value: Int
    let classification: String
    let previousValue: Int?
    let timestamp: Date

    var delta: Int? { previousValue.map { value - $0 } }
}

/// Complete supplementary market context fed into Volume/Order Flow & Psychology/Sentiment experts.
struct MarketContext: Hashable, Codable, Sendable {
    var orderBook: OrderBookSnapshot?
    var funding: FundingSnapshot?
    var openInterest: OpenInterestSnapshot?
    var longShort: LongShortSnapshot?
    var liquidations: LiquidationSummary?
    var fearGreed: FearGreedReading?
    var source: ExchangeID?
    var fetchedAt: Date

    init(orderBook: OrderBookSnapshot? = nil,
         funding: FundingSnapshot? = nil,
         openInterest: OpenInterestSnapshot? = nil,
         longShort: LongShortSnapshot? = nil,
         liquidations: LiquidationSummary? = nil,
         fearGreed: FearGreedReading? = nil,
         source: ExchangeID? = nil,
         fetchedAt: Date = Date()) {
        self.orderBook = orderBook
        self.funding = funding
        self.openInterest = openInterest
        self.longShort = longShort
        self.liquidations = liquidations
        self.fearGreed = fearGreed
        self.source = source
        self.fetchedAt = fetchedAt
    }

    static let empty = MarketContext()

    var hasAnyDerivativesData: Bool {
        funding != nil || openInterest != nil || longShort != nil || liquidations != nil || fearGreed != nil
    }
}
