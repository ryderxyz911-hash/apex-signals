import Foundation

/// Computes adaptive per-expert weights from each expert's rolling last-50-signal win rate
/// per (symbol, timeframe), blended with Bayesian shrinkage toward 50% and optional manual override sliders.
enum AdaptiveWeightEngine {
    static let rollingWindow = 50
    /// Pseudo-observations at 50% win rate so 1–2 early trades don't swing weights wildly.
    static let priorSamples = 5.0

    struct AdaptiveResult: Equatable, Sendable {
        let multiplier: Double
        let rawWinRate: Double?
        let sampleCount: Int
        let wins: Int
        let losses: Int
        let averageR: Double?
    }

    /// Computes adaptive multiplier (0.25 ... 2.0) and rolling stats for one expert.
    /// Prefers pair+TF samples when available, blending with global expert performance if pair sample count < 5.
    static func stats(for expert: Expert,
                      symbol: String? = nil,
                      timeframe: Timeframe? = nil,
                      samples: [ExpertOutcomeSample]) -> AdaptiveResult {
        let allForExpert = samples
            .filter { $0.expert == expert }
            .sorted { $0.timestamp > $1.timestamp }

        let pairWindow: [ExpertOutcomeSample]
        if symbol != nil || timeframe != nil {
            pairWindow = Array(allForExpert.filter { s in
                (symbol == nil || s.symbol == symbol) && (timeframe == nil || s.timeframe == timeframe)
            }.prefix(rollingWindow))
        } else {
            pairWindow = Array(allForExpert.prefix(rollingWindow))
        }

        let displayCount = pairWindow.count
        let displayWins = pairWindow.filter(\.won).count
        let displayLosses = displayCount - displayWins
        let rawWR: Double? = displayCount > 0 ? Double(displayWins) / Double(displayCount) : nil
        let avgR: Double? = displayCount > 0
            ? pairWindow.map(\.rMultiple).reduce(0, +) / Double(displayCount)
            : nil

        // Choose the weighting sample: use pair+TF when >= 5 samples, otherwise gently blend global rolling 50.
        let weightingSamples: [ExpertOutcomeSample]
        if pairWindow.count >= 5 || (symbol == nil && timeframe == nil) {
            weightingSamples = pairWindow
        } else {
            let globalWindow = Array(allForExpert.prefix(rollingWindow))
            if pairWindow.isEmpty {
                weightingSamples = globalWindow
            } else {
                // Weight pair samples 2x alongside global history until pair has >= 5 trades.
                let needed = max(0, min(globalWindow.count, 10 - pairWindow.count))
                let extra = globalWindow.filter { g in !pairWindow.contains(where: { $0.id == g.id }) }.prefix(needed)
                weightingSamples = pairWindow + extra
            }
        }

        guard !weightingSamples.isEmpty else {
            return AdaptiveResult(multiplier: 1.0, rawWinRate: nil, sampleCount: 0, wins: 0, losses: 0, averageR: nil)
        }

        let wCount = Double(weightingSamples.count)
        let wWins = Double(weightingSamples.filter(\.won).count)
        let smoothedWR = (wWins + priorSamples * 0.5) / (wCount + priorSamples)

        let multiplier: Double
        if smoothedWR >= 0.5 {
            multiplier = min(2.0, 1.0 + (smoothedWR - 0.5) * 4.0)
        } else {
            multiplier = max(0.25, 1.0 - (0.5 - smoothedWR) * 3.0)
        }

        return AdaptiveResult(
            multiplier: multiplier,
            rawWinRate: rawWR,
            sampleCount: displayCount,
            wins: displayWins,
            losses: displayLosses,
            averageR: avgR
        )
    }

    /// Computes effective council weights combining adaptive multipliers with manual Settings sliders.
    static func effectiveWeights(symbol: String? = nil,
                                 timeframe: Timeframe? = nil,
                                 samples: [ExpertOutcomeSample],
                                 useAdaptive: Bool,
                                 manualWeights: [Expert: Double]) -> [Expert: Double] {
        var out: [Expert: Double] = [:]
        for expert in Expert.allCases {
            let manual = max(0.0, min(2.0, manualWeights[expert] ?? 1.0))
            if useAdaptive && !expert.hasVeto && !expert.aiOnly {
                let adaptive = stats(for: expert, symbol: symbol, timeframe: timeframe, samples: samples).multiplier
                out[expert] = max(0.0, min(2.5, adaptive * manual))
            } else {
                out[expert] = manual
            }
        }
        return out
    }

    /// Builds a sorted per-expert leaderboard (optionally filtered by symbol and/or timeframe).
    static func leaderboard(symbol: String? = nil,
                            timeframe: Timeframe? = nil,
                            samples: [ExpertOutcomeSample],
                            useAdaptive: Bool,
                            manualWeights: [Expert: Double]) -> [ExpertLeaderboardEntry] {
        let scoringExperts = Expert.allCases.filter { !$0.hasVeto }
        return scoringExperts.map { expert in
            let s = stats(for: expert, symbol: symbol, timeframe: timeframe, samples: samples)
            let manual = max(0.0, min(2.0, manualWeights[expert] ?? 1.0))
            let adaptive = expert.aiOnly ? 1.0 : s.multiplier
            let eff = (useAdaptive && !expert.aiOnly) ? max(0.0, min(2.5, adaptive * manual)) : manual
            return ExpertLeaderboardEntry(
                expert: expert,
                sampleCount: s.sampleCount,
                wins: s.wins,
                losses: s.losses,
                winRate: s.rawWinRate,
                averageR: s.averageR,
                adaptiveWeight: adaptive,
                manualWeight: manual,
                effectiveWeight: eff
            )
        }
        .sorted { a, b in
            let wa = a.winRate ?? -1
            let wb = b.winRate ?? -1
            if abs(wa - wb) > 1e-9 { return wa > wb }
            if a.sampleCount != b.sampleCount { return a.sampleCount > b.sampleCount }
            return a.effectiveWeight > b.effectiveWeight
        }
    }
}
