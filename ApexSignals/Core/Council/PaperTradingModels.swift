import Foundation

// MARK: - Paper Trading & Expert Performance Domain Models (Foundation-only)

enum PaperPositionStatus: String, CaseIterable, Codable, Sendable {
    case open
    case tp1Hit
    case tp2Hit
    case tp3Hit
    case stoppedOut
    case closedManually

    var isClosed: Bool { self != .open }

    var label: String {
        switch self {
        case .open: return "OPEN"
        case .tp1Hit: return "TP1 HIT"
        case .tp2Hit: return "TP2 HIT"
        case .tp3Hit: return "TP3 HIT"
        case .stoppedOut: return "STOPPED"
        case .closedManually: return "CLOSED"
        }
    }
}

/// A simulated paper trade opened from a CouncilSignal and tracked against live prices/candles.
struct PaperPosition: Identifiable, Hashable, Codable, Sendable {
    let id: UUID
    let signalID: UUID
    let symbol: String
    let market: MarketType
    let timeframe: Timeframe
    let side: SignalSide
    let openedAt: Date
    var closedAt: Date?

    let entryPrice: Double
    var lastPrice: Double
    let initialStopLoss: Double
    /// Trails to entry after TP1 and to TP1 after TP2.
    var activeStopLoss: Double
    let tp1: Double
    let tp2: Double
    let tp3: Double

    /// Full initial base-asset quantity sized from fixed riskUSD / stopDistance.
    let quantity: Double
    let initialNotionalUSD: Double
    let riskUSD: Double

    /// Remaining open fraction: 1.0 -> 0.60 after TP1 -> 0.25 after TP2 -> 0.0 when closed.
    var remainingFraction: Double
    var tp1Hit: Bool
    var tp2Hit: Bool
    var tp3Hit: Bool

    /// Cumulative realized P&L in USD from closed tranches (partial TPs + final exit).
    var realizedPnL: Double
    var exitPrice: Double?
    var status: PaperPositionStatus

    /// Snapshot of expert votes at entry, used to score per-expert rolling win rates on close.
    let entryVotes: [ExpertVote]

    var isOpen: Bool { status == .open }

    /// Unrealized P&L in USD for the still-open fraction at `lastPrice`.
    var unrealizedPnL: Double {
        guard isOpen, remainingFraction > 0 else { return 0 }
        let delta = side == .long ? (lastPrice - entryPrice) : (entryPrice - lastPrice)
        return delta * quantity * remainingFraction
    }

    var totalPnL: Double { realizedPnL + unrealizedPnL }

    var rMultiple: Double {
        guard riskUSD > 1e-9 else { return 0 }
        return totalPnL / riskUSD
    }

    var pnlPercentOnNotional: Double {
        guard initialNotionalUSD > 1e-9 else { return 0 }
        return totalPnL / initialNotionalUSD * 100
    }
}

/// Single resolved outcome for one expert on one (symbol, timeframe), feeding the rolling 50-signal tracker.
struct ExpertOutcomeSample: Identifiable, Hashable, Codable, Sendable {
    let id: UUID
    let expert: Expert
    let symbol: String
    let timeframe: Timeframe
    let timestamp: Date
    let won: Bool
    let voteScore: Double
    let rMultiple: Double
    let positionID: UUID
}

/// Aggregated paper portfolio metrics for PortfolioView.
struct PortfolioStats: Equatable, Sendable {
    let startingBalance: Double
    let realizedBalance: Double
    let equity: Double
    let totalPnL: Double
    let totalPnLPercent: Double
    let openCount: Int
    let closedCount: Int
    let wins: Int
    let losses: Int
    let breakevens: Int
    let winRatePercent: Double?
    let profitFactor: Double?
    let maxDrawdownPercent: Double
    let averageR: Double?
    let equityCurve: [EquityPoint]

    struct EquityPoint: Identifiable, Equatable, Sendable {
        let id: Int
        let date: Date
        let equity: Double
    }
}

/// Per-expert leaderboard row (global or filtered by symbol/timeframe).
struct ExpertLeaderboardEntry: Identifiable, Equatable, Sendable {
    let expert: Expert
    let sampleCount: Int
    let wins: Int
    let losses: Int
    let winRate: Double?
    let averageR: Double?
    let adaptiveWeight: Double
    let manualWeight: Double
    let effectiveWeight: Double

    var id: Expert { expert }
}
