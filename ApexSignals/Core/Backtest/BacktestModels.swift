import Foundation

enum BacktestLookback: Int, CaseIterable, Identifiable, Codable, Sendable {
    case days7 = 7
    case days14 = 14
    case days30 = 30
    case days90 = 90
    case days180 = 180

    var id: Int { rawValue }
    var label: String { "\(rawValue)D" }

    func targetCandleCount(for timeframe: Timeframe,
                           warmupBars: Int = 200,
                           maxCandles: Int = 5_000) -> Int {
        let tfSec = max(60.0, timeframe.seconds)
        let lookbackBars = Int(ceil(Double(rawValue) * 86_400.0 / tfSec))
        let safeWarmup = max(35, min(warmupBars, 2_000))
        let safeCap = max(safeWarmup + 20, maxCandles)
        return min(safeCap, max(safeWarmup + 20, lookbackBars + safeWarmup))
    }
}

struct BacktestConfig: Codable, Equatable, Sendable {
    var symbol: String
    var market: MarketType
    var timeframe: Timeframe
    var startingBalance: Double
    var riskPercent: Double
    var maxLeverage: Double
    var feeBps: Double
    var slippageBps: Double
    var minConfidence: Double
    var warmupBars: Int
    var enabledExperts: Set<Expert>
    var weights: [Expert: Double]
    var riskConfig: RiskConfig

    init(symbol: String,
         market: MarketType = .futures,
         timeframe: Timeframe = .h1,
         startingBalance: Double = 10_000.0,
         riskPercent: Double = 1.0,
         maxLeverage: Double = 5.0,
         feeBps: Double = 4.0,
         slippageBps: Double = 5.0,
         minConfidence: Double = 45.0,
         warmupBars: Int = 200,
         enabledExperts: Set<Expert> = Set(Expert.allCases),
         weights: [Expert: Double] = [:],
         riskConfig: RiskConfig = .default) {
        self.symbol = symbol
        self.market = market
        self.timeframe = timeframe
        self.startingBalance = startingBalance
        self.riskPercent = riskPercent
        self.maxLeverage = maxLeverage
        self.feeBps = feeBps
        self.slippageBps = slippageBps
        self.minConfidence = minConfidence
        self.warmupBars = warmupBars
        self.enabledExperts = enabledExperts
        self.weights = weights
        self.riskConfig = riskConfig
    }
}

enum BacktestExitReason: String, CaseIterable, Codable, Hashable, Sendable {
    case stoppedOut
    case tp1ThenStopped
    case tp2ThenStopped
    case tp3Hit
    case closedEndOfTest

    var label: String {
        switch self {
        case .stoppedOut: return "STOPPED"
        case .tp1ThenStopped: return "TP1 + BE"
        case .tp2ThenStopped: return "TP2 + TRAIL"
        case .tp3Hit: return "TP3 HIT"
        case .closedEndOfTest: return "END OF TEST"
        }
    }
}

struct BacktestTrade: Identifiable, Hashable, Codable, Sendable {
    /// Deterministic 1-based sequential trade index so repeated runs satisfy `r1.trades == r2.trades`.
    let id: Int
    let symbol: String
    let market: MarketType
    let timeframe: Timeframe
    let side: SignalSide
    let entryTime: Date
    let exitTime: Date
    let entryBarIndex: Int
    let exitBarIndex: Int
    let signalConfidence: Double
    let plannedEntry: Double
    /// Actual fill entry price after adverse entry slippage.
    let entryPrice: Double
    /// Volume-weighted average fill price across all closed tranches.
    let exitPrice: Double
    /// Fill price of the final closing tranche (SL fill, TP3, or end-of-test close).
    let finalExitPrice: Double
    let initialStopLoss: Double
    let tp1: Double
    let tp2: Double
    let tp3: Double
    let quantity: Double
    let notionalUSD: Double
    let riskUSD: Double
    let tp1Hit: Bool
    let tp2Hit: Bool
    let tp3Hit: Bool
    let grossPnL: Double
    let feesUSD: Double
    let netPnL: Double
    let rMultiple: Double
    let exitReason: BacktestExitReason
    let entryVotes: [ExpertVote]
}

struct ExpertBacktestStat: Identifiable, Hashable, Codable, Sendable {
    let expert: Expert
    let sampleCount: Int
    let wins: Int
    let losses: Int
    /// Win rate in `0.0 ... 100.0` percentage units.
    let winRatePercent: Double
    let averageR: Double

    var id: Expert { expert }
    /// Fraction `0.0 ... 1.0` matching `ExpertLeaderboardEntry.winRate`.
    var winRate: Double { winRatePercent / 100.0 }
}

struct BacktestResult: Equatable, Sendable {
    let config: BacktestConfig
    let trades: [BacktestTrade]
    let totalTrades: Int
    let wins: Int
    let losses: Int
    let breakevens: Int
    let winRatePercent: Double
    let profitFactor: Double?
    let maxDrawdownPercent: Double
    let netPnL: Double
    let netPnLPercent: Double
    let expectancyR: Double
    let expectancyUSD: Double
    let sharpeLikeRatio: Double?
    let totalFeesUSD: Double
    let equityCurve: [PortfolioStats.EquityPoint]
    let perExpertAccuracy: [ExpertBacktestStat]

    var finalEquity: Double {
        equityCurve.last?.equity ?? (config.startingBalance + netPnL)
    }
}

/// Strictly locked to 2 cases per `PROJECT.md` Interface Contracts.
enum BacktestError: Error, LocalizedError, Equatable, Sendable {
    case insufficientCandles(found: Int, required: Int)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .insufficientCandles(let found, let required):
            return "Need at least \(required) valid candles to run this backtest (found \(found))."
        case .cancelled:
            return "Backtest was cancelled."
        }
    }
}
