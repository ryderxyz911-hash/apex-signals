import Foundation

struct PaperTradingConfig: Hashable, Codable, Sendable {
    var startingBalance: Double = 10_000.0
    var riskPercentPerTrade: Double = 1.0
    /// Cap single-trade notional to 5x equity (matches Apex Signals' leverage safety cap).
    var maxLeverageMultiple: Double = 5.0
    var minAutoTradeConfidence: Double = 45.0
    var tp1Fraction: Double = 0.40
    var tp2Fraction: Double = 0.35
    var tp3Fraction: Double = 0.25

    static let `default` = PaperTradingConfig()
}

/// Pure, deterministic paper-trading simulator & portfolio statistics calculator.
enum PaperTradingEngine {
    /// Opens a risk-sized paper position from an actionable CouncilSignal.
    /// Spot market only permits long entries; Perpetual futures allow both long and short.
    static func openPosition(from signal: CouncilSignal,
                             accountEquity: Double,
                             config: PaperTradingConfig = .default) -> PaperPosition? {
        guard signal.isActionable,
              let plan = signal.tradePlan,
              plan.entry > 0,
              plan.riskDistance > 0,
              accountEquity > 0 else { return nil }

        // Spot markets cannot open short positions.
        if signal.market == .spot && signal.side == .short {
            return nil
        }

        let targetRiskUSD = max(1.0, accountEquity * max(0.1, config.riskPercentPerTrade) / 100.0)
        var quantity = targetRiskUSD / plan.riskDistance
        let maxNotional = accountEquity * max(1.0, config.maxLeverageMultiple)
        if quantity * plan.entry > maxNotional {
            quantity = maxNotional / plan.entry
        }
        let notional = quantity * plan.entry
        let effectiveRisk = quantity * plan.riskDistance

        return PaperPosition(
            id: UUID(),
            signalID: signal.id,
            symbol: signal.symbol,
            market: signal.market,
            timeframe: signal.timeframe,
            side: signal.side,
            openedAt: signal.timestamp,
            closedAt: nil,
            entryPrice: plan.entry,
            lastPrice: plan.entry,
            initialStopLoss: plan.stopLoss,
            activeStopLoss: plan.stopLoss,
            tp1: plan.tp1,
            tp2: plan.tp2,
            tp3: plan.tp3,
            quantity: quantity,
            initialNotionalUSD: notional,
            riskUSD: effectiveRisk,
            remainingFraction: 1.0,
            tp1Hit: false,
            tp2Hit: false,
            tp3Hit: false,
            realizedPnL: 0,
            exitPrice: nil,
            status: .open,
            entryVotes: signal.votes
        )
    }

    /// Updates an open position against a live price tick or candle high/low range.
    /// Uses conservative ordering: if both SL and an unhit TP fall inside the same candle range, SL triggers first.
    static func step(_ position: PaperPosition,
                     price: Double,
                     high: Double? = nil,
                     low: Double? = nil,
                     at timestamp: Date = Date(),
                     config: PaperTradingConfig = .default) -> (position: PaperPosition, didClose: Bool) {
        guard position.isOpen, price > 0 else { return (position, false) }
        var p = position
        p.lastPrice = price
        let barHigh = max(price, high ?? price)
        let barLow = min(price, low ?? price)

        func pnl(forFraction frac: Double, exit: Double) -> Double {
            let delta = p.side == .long ? (exit - p.entryPrice) : (p.entryPrice - exit)
            return delta * p.quantity * frac
        }

        // 1. Check stop-loss first (conservative intrabar priority)
        let hitSL = p.side == .long ? (barLow <= p.activeStopLoss) : (barHigh >= p.activeStopLoss)
        if hitSL {
            p.realizedPnL += pnl(forFraction: p.remainingFraction, exit: p.activeStopLoss)
            p.remainingFraction = 0
            p.exitPrice = p.activeStopLoss
            p.closedAt = timestamp
            if p.tp2Hit {
                p.status = .tp2Hit
            } else if p.tp1Hit {
                p.status = .tp1Hit
            } else {
                p.status = .stoppedOut
            }
            return (p, true)
        }

        // 2. Check sequential Take-Profit targets
        let hitTP1 = p.side == .long ? (barHigh >= p.tp1) : (barLow <= p.tp1)
        if !p.tp1Hit && hitTP1 {
            let frac = min(p.remainingFraction, config.tp1Fraction)
            p.realizedPnL += pnl(forFraction: frac, exit: p.tp1)
            p.remainingFraction = max(0, p.remainingFraction - frac)
            p.tp1Hit = true
            // Move stop to breakeven once TP1 is banked.
            p.activeStopLoss = p.entryPrice
        }

        let hitTP2 = p.side == .long ? (barHigh >= p.tp2) : (barLow <= p.tp2)
        if !p.tp2Hit && hitTP2 {
            let frac = min(p.remainingFraction, config.tp2Fraction)
            p.realizedPnL += pnl(forFraction: frac, exit: p.tp2)
            p.remainingFraction = max(0, p.remainingFraction - frac)
            p.tp2Hit = true
            // Trail stop to TP1 once TP2 is banked.
            p.activeStopLoss = p.tp1
        }

        let hitTP3 = p.side == .long ? (barHigh >= p.tp3) : (barLow <= p.tp3)
        if !p.tp3Hit && hitTP3 {
            p.realizedPnL += pnl(forFraction: p.remainingFraction, exit: p.tp3)
            p.remainingFraction = 0
            p.tp3Hit = true
            p.exitPrice = p.tp3
            p.closedAt = timestamp
            p.status = .tp3Hit
            return (p, true)
        }

        return (p, false)
    }

    static func closeManually(_ position: PaperPosition, at price: Double, timestamp: Date = Date()) -> PaperPosition {
        guard position.isOpen, price > 0 else { return position }
        var p = position
        let delta = p.side == .long ? (price - p.entryPrice) : (p.entryPrice - price)
        p.realizedPnL += delta * p.quantity * p.remainingFraction
        p.remainingFraction = 0
        p.lastPrice = price
        p.exitPrice = price
        p.closedAt = timestamp
        p.status = .closedManually
        return p
    }

    /// Generates per-expert outcome samples from a newly closed position to update rolling adaptive weights.
    /// An expert earns a win if it voted with a winning trade OR warned against a losing trade; neutral votes abstain.
    static func scoreExperts(for closed: PaperPosition) -> [ExpertOutcomeSample] {
        guard !closed.isOpen, abs(closed.totalPnL) > 1e-6 else { return [] }
        let tradeWon = closed.totalPnL > 0
        let ts = closed.closedAt ?? Date()

        return closed.entryVotes.compactMap { vote in
            guard vote.isActive, !vote.expert.hasVeto, !vote.expert.aiOnly, vote.bias != .neutral else { return nil }
            let agreedWithTrade = (vote.bias == closed.side)
            let expertWon = (agreedWithTrade == tradeWon)
            let attributedR = agreedWithTrade ? closed.rMultiple : -closed.rMultiple
            return ExpertOutcomeSample(
                id: UUID(),
                expert: vote.expert,
                symbol: closed.symbol,
                timeframe: closed.timeframe,
                timestamp: ts,
                won: expertWon,
                voteScore: vote.score,
                rMultiple: attributedR,
                positionID: closed.id
            )
        }
    }

    /// Computes full portfolio metrics + chronological equity curve from all positions.
    static func computeStats(positions: [PaperPosition], startingBalance: Double = 10_000.0) -> PortfolioStats {
        let open = positions.filter(\.isOpen)
        let closed = positions
            .filter { !$0.isOpen }
            .sorted { ($0.closedAt ?? $0.openedAt) < ($1.closedAt ?? $1.openedAt) }

        let realizedTotal = positions.reduce(0.0) { $0 + $1.realizedPnL }
        let unrealizedTotal = open.reduce(0.0) { $0 + $1.unrealizedPnL }
        let realizedBalance = startingBalance + realizedTotal
        let equity = realizedBalance + unrealizedTotal
        let totalPnL = equity - startingBalance
        let totalPnLPct = startingBalance > 1e-9 ? totalPnL / startingBalance * 100 : 0

        var wins = 0
        var losses = 0
        var breakevens = 0
        var grossProfit = 0.0
        var grossLoss = 0.0
        var rSum = 0.0

        var curve: [PortfolioStats.EquityPoint] = []
        let startDate = positions.map(\.openedAt).min() ?? Date()
        curve.append(.init(id: 0, date: startDate, equity: startingBalance))

        var runningEquity = startingBalance
        var peakEquity = startingBalance
        var maxDrawdownPct = 0.0

        for (idx, p) in closed.enumerated() {
            let pnl = p.realizedPnL
            if pnl > 1e-6 {
                wins += 1
                grossProfit += pnl
            } else if pnl < -1e-6 {
                losses += 1
                grossLoss += abs(pnl)
            } else {
                breakevens += 1
            }
            rSum += p.rMultiple
            runningEquity += pnl
            if runningEquity > peakEquity { peakEquity = runningEquity }
            if peakEquity > 1e-9 {
                let dd = (peakEquity - runningEquity) / peakEquity * 100
                if dd > maxDrawdownPct { maxDrawdownPct = dd }
            }
            curve.append(.init(id: idx + 1, date: p.closedAt ?? p.openedAt, equity: runningEquity))
        }

        // Include live mark-to-market equity point if there are open positions.
        if !open.isEmpty {
            if equity > peakEquity { peakEquity = equity }
            if peakEquity > 1e-9 {
                let dd = (peakEquity - equity) / peakEquity * 100
                if dd > maxDrawdownPct { maxDrawdownPct = dd }
            }
            curve.append(.init(id: curve.count, date: Date(), equity: equity))
        }

        let decisive = wins + losses
        let winRate: Double? = decisive > 0 ? (Double(wins) / Double(decisive) * 100.0) : nil
        let profitFactor: Double?
        if grossLoss > 1e-9 {
            profitFactor = grossProfit / grossLoss
        } else if grossProfit > 1e-9 {
            profitFactor = 99.9
        } else {
            profitFactor = nil
        }
        let avgR: Double? = closed.isEmpty ? nil : rSum / Double(closed.count)

        return PortfolioStats(
            startingBalance: startingBalance,
            realizedBalance: realizedBalance,
            equity: equity,
            totalPnL: totalPnL,
            totalPnLPercent: totalPnLPct,
            openCount: open.count,
            closedCount: closed.count,
            wins: wins,
            losses: losses,
            breakevens: breakevens,
            winRatePercent: winRate,
            profitFactor: profitFactor,
            maxDrawdownPercent: maxDrawdownPct,
            averageR: avgR,
            equityCurve: curve
        )
    }
}
