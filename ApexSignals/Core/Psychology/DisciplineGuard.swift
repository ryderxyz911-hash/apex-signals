import Foundation

// MARK: - Discipline Guard Models

/// Mode-agnostic trade outcome representation consumed by `DisciplineGuard` and `WeeklyAIReviewService`.
/// Constructible from Phase 2 `PaperPosition` (via extension) and Phase 5 live/testnet records.
struct TradeOutcomeSummary: Identifiable, Equatable, Codable, Sendable {
    let id: UUID
    let symbol: String
    let side: SignalSide
    let openedAt: Date
    let closedAt: Date?
    let realizedPnL: Double
    let isOpen: Bool
    let modeTag: String
}

extension TradeOutcomeSummary {
    init(from position: PaperPosition, modeTag: String = "PAPER") {
        self.id = position.id
        self.symbol = position.symbol
        self.side = position.side
        self.openedAt = position.openedAt
        self.closedAt = position.closedAt
        self.realizedPnL = position.realizedPnL
        self.isOpen = position.isOpen
        self.modeTag = modeTag
    }
}

/// User-configurable behavioral risk & anti-tilt rules.
struct DisciplineConfig: Codable, Equatable, Sendable {
    var isEnabled: Bool = true
    var dailyLossLimitPercent: Double = 3.0
    var dailyLossLimitUSD: Double = 0.0
    var maxConsecutiveLosses: Int = 3
    var cooldownMinutes: Int = 60
    var maxTradesPerDay: Int = 6
    var overtradeWindowMinutes: Int = 60
    var overtradeMaxInWindow: Int = 3
    var warnOnStopLossWidenOrRemove: Bool = true

    init(
        isEnabled: Bool = true,
        dailyLossLimitPercent: Double = 3.0,
        dailyLossLimitUSD: Double = 0.0,
        maxConsecutiveLosses: Int = 3,
        cooldownMinutes: Int = 60,
        maxTradesPerDay: Int = 6,
        overtradeWindowMinutes: Int = 60,
        overtradeMaxInWindow: Int = 3,
        warnOnStopLossWidenOrRemove: Bool = true
    ) {
        self.isEnabled = isEnabled
        self.dailyLossLimitPercent = dailyLossLimitPercent
        self.dailyLossLimitUSD = dailyLossLimitUSD
        self.maxConsecutiveLosses = maxConsecutiveLosses
        self.cooldownMinutes = cooldownMinutes
        self.maxTradesPerDay = maxTradesPerDay
        self.overtradeWindowMinutes = overtradeWindowMinutes
        self.overtradeMaxInWindow = overtradeMaxInWindow
        self.warnOnStopLossWidenOrRemove = warnOnStopLossWidenOrRemove
    }
}

/// Real-time discipline gate output used by UI lock banners and Phase 5 auto-trading kill-switch.
enum GuardStatus: Equatable, Codable, Sendable {
    case clear
    case warning(reasons: [String])
    case locked(reason: String, unlocksAt: Date?)

    var isLocked: Bool {
        if case .locked = self { return true }
        return false
    }

    var isWarning: Bool {
        if case .warning = self { return true }
        return false
    }
}

/// Evaluated daily/streak metrics paired with the resulting `GuardStatus`.
struct DisciplineSnapshot: Equatable, Sendable {
    let status: GuardStatus
    let dailyRealizedPnL: Double
    let dailyLossPercent: Double
    let consecutiveLosses: Int
    let tradesToday: Int
    let tradesInOvertradeWindow: Int

    static let clear = DisciplineSnapshot(
        status: .clear,
        dailyRealizedPnL: 0,
        dailyLossPercent: 0,
        consecutiveLosses: 0,
        tradesToday: 0,
        tradesInOvertradeWindow: 0
    )
}

// MARK: - Discipline Guard Evaluator

enum DisciplineGuard {
    private static let floatTolerance: Double = 1e-12

    /// Evaluates trade history against behavioral guard rules in a pure, deterministic manner.
    static func evaluate(
        trades: [TradeOutcomeSummary],
        accountEquity: Double,
        config: DisciplineConfig,
        now: Date = .now,
        calendar: Calendar = .current
    ) -> DisciplineSnapshot {
        let startOfDay = calendar.startOfDay(for: now)
        let nextMidnight = calendar.date(byAdding: .day, value: 1, to: startOfDay)
            ?? startOfDay.addingTimeInterval(86_400)

        // Daily realized P&L: closed trades whose effective close falls within [startOfDay, now].
        let rawDailyPnL = trades.reduce(0.0) { acc, trade in
            guard !trade.isOpen, trade.realizedPnL.isFinite else { return acc }
            let effectiveClose = trade.closedAt ?? trade.openedAt
            guard effectiveClose >= startOfDay, effectiveClose <= now else { return acc }
            return acc + trade.realizedPnL
        }
        let dailyRealizedPnL = rawDailyPnL.isFinite ? rawDailyPnL : 0.0

        // Daily loss percent: guarded against non-positive or non-finite equity.
        let dailyLossPercent: Double
        if dailyRealizedPnL < 0, accountEquity.isFinite, accountEquity > 0 {
            let pct = (-dailyRealizedPnL / accountEquity) * 100.0
            dailyLossPercent = pct.isFinite ? pct : 0.0
        } else {
            dailyLossPercent = 0.0
        }

        // Trades opened today within [startOfDay, now].
        let tradesToday = trades.reduce(0) { count, trade in
            (trade.openedAt >= startOfDay && trade.openedAt <= now) ? count + 1 : count
        }

        // Trades opened inside the rolling overtrade velocity window [now - window, now].
        let tradesInOvertradeWindow: Int
        if config.overtradeWindowMinutes > 0 {
            let windowStart = now.addingTimeInterval(-TimeInterval(config.overtradeWindowMinutes) * 60.0)
            tradesInOvertradeWindow = trades.reduce(0) { count, trade in
                (trade.openedAt >= windowStart && trade.openedAt <= now) ? count + 1 : count
            }
        } else {
            tradesInOvertradeWindow = 0
        }

        // Consecutive losing streak from closed trades with effectiveClose <= now, chronologically ordered.
        let closedChronological = trades
            .filter { !$0.isOpen && $0.realizedPnL.isFinite && ($0.closedAt ?? $0.openedAt) <= now }
            .sorted { lhs, rhs in
                let lhsClose = lhs.closedAt ?? lhs.openedAt
                let rhsClose = rhs.closedAt ?? rhs.openedAt
                if lhsClose != rhsClose { return lhsClose < rhsClose }
                if lhs.openedAt != rhs.openedAt { return lhs.openedAt < rhs.openedAt }
                return lhs.id.uuidString < rhs.id.uuidString
            }

        var consecutiveLosses = 0
        var lastLossClosedAt: Date?
        for trade in closedChronological.reversed() {
            if trade.realizedPnL.isFinite && trade.realizedPnL < 0 {
                if lastLossClosedAt == nil {
                    lastLossClosedAt = trade.closedAt ?? trade.openedAt
                }
                consecutiveLosses += 1
            } else {
                break
            }
        }

        guard config.isEnabled else {
            return DisciplineSnapshot(
                status: .clear,
                dailyRealizedPnL: dailyRealizedPnL,
                dailyLossPercent: dailyLossPercent,
                consecutiveLosses: consecutiveLosses,
                tradesToday: tradesToday,
                tradesInOvertradeWindow: tradesInOvertradeWindow
            )
        }

        // Collect all active hard locks; simultaneous breaches keep the latest unlock timestamp.
        var lockReasons: [String] = []
        var unlockDates: [Date] = []

        if config.dailyLossLimitPercent.isFinite,
           config.dailyLossLimitPercent > 0,
           dailyLossPercent > 0,
           dailyLossPercent >= config.dailyLossLimitPercent * (1.0 - floatTolerance) {
            lockReasons.append(
                String(
                    format: "Daily loss limit reached (%.2f%% >= %.2f%%)",
                    dailyLossPercent,
                    config.dailyLossLimitPercent
                )
            )
            unlockDates.append(nextMidnight)
        }

        if config.dailyLossLimitUSD.isFinite,
           config.dailyLossLimitUSD > 0,
           dailyRealizedPnL < 0,
           (-dailyRealizedPnL) >= config.dailyLossLimitUSD * (1.0 - floatTolerance) {
            lockReasons.append(
                String(
                    format: "Daily USD loss limit reached ($%.2f >= $%.2f)",
                    -dailyRealizedPnL,
                    config.dailyLossLimitUSD
                )
            )
            unlockDates.append(nextMidnight)
        }

        if config.maxTradesPerDay > 0, tradesToday >= config.maxTradesPerDay {
            lockReasons.append("Daily trade cap reached (\(tradesToday)/\(config.maxTradesPerDay) trades)")
            unlockDates.append(nextMidnight)
        }

        if config.maxConsecutiveLosses > 0,
           consecutiveLosses >= config.maxConsecutiveLosses,
           config.cooldownMinutes > 0,
           let lastLossClosedAt {
            let tiltUnlock = lastLossClosedAt.addingTimeInterval(TimeInterval(config.cooldownMinutes) * 60.0)
            if now < tiltUnlock {
                lockReasons.append(
                    "Tilt cooldown active after \(consecutiveLosses) consecutive losses (\(config.cooldownMinutes)m)"
                )
                unlockDates.append(tiltUnlock)
            }
        }

        if !lockReasons.isEmpty {
            return DisciplineSnapshot(
                status: .locked(reason: lockReasons.joined(separator: " • "), unlocksAt: unlockDates.max()),
                dailyRealizedPnL: dailyRealizedPnL,
                dailyLossPercent: dailyLossPercent,
                consecutiveLosses: consecutiveLosses,
                tradesToday: tradesToday,
                tradesInOvertradeWindow: tradesInOvertradeWindow
            )
        }

        // Non-blocking warnings (overtrade velocity).
        var warningReasons: [String] = []
        if config.overtradeMaxInWindow > 0,
           config.overtradeWindowMinutes > 0,
           tradesInOvertradeWindow >= config.overtradeMaxInWindow {
            warningReasons.append(
                "Overtrade warning: \(tradesInOvertradeWindow) trades opened in the last \(config.overtradeWindowMinutes)m (limit \(config.overtradeMaxInWindow))"
            )
        }

        let status: GuardStatus = warningReasons.isEmpty ? .clear : .warning(reasons: warningReasons)
        return DisciplineSnapshot(
            status: status,
            dailyRealizedPnL: dailyRealizedPnL,
            dailyLossPercent: dailyLossPercent,
            consecutiveLosses: consecutiveLosses,
            tradesToday: tradesToday,
            tradesInOvertradeWindow: tradesInOvertradeWindow
        )
    }

    /// Validates a proposed stop-loss adjustment.
    /// Returns a non-nil discipline warning if the SL is removed, invalid, or widened away from entry;
    /// returns `nil` if unchanged, tightened, or moved to/beyond breakeven.
    static func validateStopLossChange(
        side: SignalSide,
        entry: Double,
        currentSL: Double,
        proposedSL: Double?
    ) -> String? {
        guard let proposed = proposedSL else {
            return "Removing your stop-loss exposes this trade to uncapped downside risk."
        }
        guard proposed.isFinite, proposed > 0 else {
            return "Stop-loss must be a valid positive price."
        }
        guard currentSL.isFinite, currentSL > 0 else {
            return nil
        }

        switch side {
        case .long:
            if proposed < currentSL {
                return String(
                    format: "Widening stop-loss downward on LONG (%.4f -> %.4f) violates your planned risk.",
                    currentSL,
                    proposed
                )
            }
            return nil
        case .short:
            if proposed > currentSL {
                return String(
                    format: "Widening stop-loss upward on SHORT (%.4f -> %.4f) violates your planned risk.",
                    currentSL,
                    proposed
                )
            }
            return nil
        case .neutral:
            return nil
        }
    }
}
