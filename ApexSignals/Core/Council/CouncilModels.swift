import Foundation

// MARK: - Signal Direction & Trade Plan

enum SignalSide: String, CaseIterable, Codable, Sendable {
    case long, short, neutral

    var label: String {
        switch self {
        case .long: return "LONG"
        case .short: return "SHORT"
        case .neutral: return "NEUTRAL"
        }
    }

    var opposite: SignalSide {
        switch self {
        case .long: return .short
        case .short: return .long
        case .neutral: return .neutral
        }
    }
}

/// One expert's structured vote inside the council.
struct ExpertVote: Identifiable, Hashable, Codable, Sendable {
    let expert: Expert
    /// -100 (strong sell/short) ... +100 (strong buy/long).
    let score: Double
    /// 0.0 ... 1.0 internal conviction / data completeness.
    let confidence: Double
    /// Effective weight applied in the weighted consensus.
    let weight: Double
    let reasons: [String]
    let metrics: [String: String]
    let vetoReason: String?
    let isActive: Bool

    var id: Expert { expert }

    var bias: SignalSide {
        if score >= 15 { return .long }
        if score <= -15 { return .short }
        return .neutral
    }

    var isVeto: Bool { vetoReason != nil }
}

/// Higher-timeframe trend summary used for multi-timeframe confirmation.
struct HTFAlignment: Identifiable, Hashable, Codable, Sendable {
    let timeframe: Timeframe
    let bias: SignalSide
    /// -100 ... +100 higher-timeframe trend score.
    let trendScore: Double
    let adx: Double?
    let supertrendBullish: Bool?
    let summary: String

    var id: Timeframe { timeframe }
}

/// Actionable ATR- and structure-based execution levels produced by the Risk Manager.
struct TradePlan: Hashable, Codable, Sendable {
    let side: SignalSide
    let entry: Double
    let stopLoss: Double
    let tp1: Double
    let tp2: Double
    let tp3: Double
    let atr: Double
    /// Stop-loss distance as a percentage of entry price.
    let riskDistancePercent: Double
    let riskRewardTP1: Double
    let riskRewardTP2: Double
    let riskRewardTP3: Double
    let spotNote: String?

    var riskDistance: Double { abs(entry - stopLoss) }
}

/// Complete output of a Quant (or AI) Council evaluation.
struct CouncilSignal: Identifiable, Hashable, Codable, Sendable {
    let id: UUID
    let symbol: String
    let market: MarketType
    let timeframe: Timeframe
    let timestamp: Date
    let mode: SignalMode
    /// Final actionable side (`.neutral` if vetoed or below conviction threshold).
    let side: SignalSide
    /// Directional bias before Risk Manager veto, so UI can display what was vetoed.
    let proposedSide: SignalSide
    /// Weighted consensus score (-100 ... +100).
    let rawScore: Double
    /// Overall signal confidence (0 ... 100).
    let confidence: Double
    let votes: [ExpertVote]
    let htfConfirmations: [HTFAlignment]
    let tradePlan: TradePlan?
    let vetoReasons: [String]
    let isVetoed: Bool
    let summary: String

    var isActionable: Bool { !isVetoed && side != .neutral && tradePlan != nil }

    var activeDirectionalVotes: [ExpertVote] {
        votes.filter { $0.isActive && !$0.expert.hasVeto }
    }

    var agreeingCount: Int {
        guard proposedSide != .neutral else { return 0 }
        return activeDirectionalVotes.filter { $0.bias == proposedSide }.count
    }

    var htfAlignedCount: Int {
        guard proposedSide != .neutral else { return 0 }
        return htfConfirmations.filter { $0.bias == proposedSide }.count
    }
}

struct RiskConfig: Hashable, Codable, Sendable {
    var minRiskReward: Double = 1.5
    var minTrendADX: Double = 16.0
    var minScoreThreshold: Double = 18.0
    var maxSingleBarATRPercent: Double = 12.0

    static let `default` = RiskConfig()
}
