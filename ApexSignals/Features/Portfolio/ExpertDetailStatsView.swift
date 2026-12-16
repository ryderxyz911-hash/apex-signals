import SwiftUI

/// Detailed per-expert statistics screen pushed from PortfolioView's Leaderboard.
/// Displays rolling-50 accuracy, adaptive vs. manual vs. effective weights,
/// per-symbol and per-timeframe breakdowns, and recent scored outcomes.
struct ExpertDetailStatsView: View {
    let expert: Expert
    let initialTimeframe: Timeframe?
    let initialSymbol: String?

    @Environment(PortfolioStore.self) private var portfolio
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var scopeTimeframe: Timeframe?
    @State private var scopeSymbol: String?

    init(expert: Expert, timeframe: Timeframe? = nil, symbol: String? = nil) {
        self.expert = expert
        self.initialTimeframe = timeframe
        self.initialSymbol = symbol
        _scopeTimeframe = State(initialValue: timeframe)
        _scopeSymbol = State(initialValue: symbol)
    }

    private var hasScopeFilter: Bool {
        scopeSymbol != nil || scopeTimeframe != nil
    }

    private var expertAllSamples: [ExpertOutcomeSample] {
        portfolio.expertSamples
            .filter { $0.expert == expert }
            .sorted { $0.timestamp > $1.timestamp }
    }

    private var scopedSamples: [ExpertOutcomeSample] {
        expertAllSamples.filter { sample in
            if let sym = scopeSymbol, sample.symbol != sym { return false }
            if let tf = scopeTimeframe, sample.timeframe != tf { return false }
            return true
        }
    }

    private var rollingStats: AdaptiveWeightEngine.AdaptiveResult {
        AdaptiveWeightEngine.stats(
            for: expert,
            symbol: scopeSymbol,
            timeframe: scopeTimeframe,
            samples: portfolio.expertSamples
        )
    }

    private var manualWeight: Double {
        settings.manualWeight(for: expert)
    }

    private var adaptiveWeight: Double {
        rollingStats.multiplier
    }

    private var effectiveWeight: Double {
        portfolio.effectiveWeights(symbol: scopeSymbol, timeframe: scopeTimeframe)[expert] ?? manualWeight
    }

    private var signalParticipationCount: Int {
        portfolio.signalHistory.filter { sig in
            sig.votes.contains { $0.expert == expert && $0.isActive && $0.bias != .neutral }
        }.count
    }

    private var positionSideLookup: [UUID: SignalSide] {
        Dictionary(
            portfolio.closedPositions.map { ($0.id, $0.side) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    private var symbolBreakdown: [ExpertBreakdownItem] {
        let filtered = expertAllSamples.filter { sample in
            if let tf = scopeTimeframe, sample.timeframe != tf { return false }
            return true
        }
        let symbols = Set(filtered.map(\.symbol))
        let rows: [ExpertBreakdownItem] = symbols.map { sym in
            let stat = AdaptiveWeightEngine.stats(
                for: expert,
                symbol: sym,
                timeframe: scopeTimeframe,
                samples: portfolio.expertSamples
            )
            return ExpertBreakdownItem(
                id: sym,
                title: Symbol.base(of: sym) + "/USDT",
                stat: stat
            )
        }
        return rows.sorted { lhs, rhs in
            if lhs.stat.sampleCount != rhs.stat.sampleCount {
                return lhs.stat.sampleCount > rhs.stat.sampleCount
            }
            let lwr = lhs.stat.rawWinRate ?? -1
            let rwr = rhs.stat.rawWinRate ?? -1
            if lwr != rwr { return lwr > rwr }
            return lhs.title < rhs.title
        }
    }

    private var timeframeBreakdown: [ExpertBreakdownItem] {
        let filtered = expertAllSamples.filter { sample in
            if let sym = scopeSymbol, sample.symbol != sym { return false }
            return true
        }
        let activeTFs = Set(filtered.map(\.timeframe))
        let rows: [ExpertBreakdownItem] = Timeframe.allCases.compactMap { tf in
            guard activeTFs.contains(tf) else { return nil }
            let stat = AdaptiveWeightEngine.stats(
                for: expert,
                symbol: scopeSymbol,
                timeframe: tf,
                samples: portfolio.expertSamples
            )
            return ExpertBreakdownItem(
                id: tf.rawValue,
                title: tf.label,
                stat: stat
            )
        }
        return rows.sorted { lhs, rhs in
            if lhs.stat.sampleCount != rhs.stat.sampleCount {
                return lhs.stat.sampleCount > rhs.stat.sampleCount
            }
            return (lhs.stat.rawWinRate ?? -1) > (rhs.stat.rawWinRate ?? -1)
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: Theme.Spacing.md) {
                ExpertHeaderSection(
                    expert: expert,
                    isEnabled: settings.isEnabled(expert),
                    scopeSymbol: scopeSymbol,
                    scopeTimeframe: scopeTimeframe,
                    onResetScope: resetScope
                )

                ExpertKPIGrid(
                    stats: rollingStats,
                    signalParticipationCount: signalParticipationCount
                )

                if !expert.hasVeto {
                    ExpertWeightsSection(
                        adaptiveWeight: adaptiveWeight,
                        manualWeight: manualWeight,
                        effectiveWeight: effectiveWeight,
                        adaptiveEnabled: settings.useAdaptiveWeights,
                        sampleCount: rollingStats.sampleCount
                    )
                }

                if scopedSamples.isEmpty {
                    ExpertEmptyStatsView(
                        expert: expert,
                        hasGlobalSamples: !expertAllSamples.isEmpty,
                        hasScopeFilter: hasScopeFilter,
                        onResetScope: resetScope
                    )
                } else {
                    if !symbolBreakdown.isEmpty {
                        ExpertBreakdownSection(
                            title: "By coin",
                            icon: "bitcoinsign.circle",
                            items: symbolBreakdown
                        )
                    }

                    if !timeframeBreakdown.isEmpty {
                        ExpertBreakdownSection(
                            title: "By timeframe",
                            icon: "clock",
                            items: timeframeBreakdown
                        )
                    }

                    SectionHeader(
                        title: "Recent scored outcomes",
                        icon: "checkmark.seal.fill",
                        trailing: "\(min(scopedSamples.count, 30)) of \(scopedSamples.count)"
                    )
                    .padding(.horizontal, Theme.Spacing.xs)

                    let lookup = positionSideLookup
                    ForEach(scopedSamples.prefix(30)) { sample in
                        ExpertOutcomeRow(sample: sample, positionSide: lookup[sample.positionID])
                    }
                }
            }
            .padding(.horizontal, Theme.Spacing.lg)
            .padding(.bottom, Theme.Spacing.xxl)
        }
        .background(AppBackground())
        .navigationTitle(expert.name)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func resetScope() {
        if reduceMotion {
            scopeSymbol = nil
            scopeTimeframe = nil
        } else {
            withAnimation(.snappy(duration: 0.22)) {
                scopeSymbol = nil
                scopeTimeframe = nil
            }
        }
    }
}

// MARK: - Subviews (Content Layer)

private struct ExpertBreakdownItem: Identifiable {
    let id: String
    let title: String
    let stat: AdaptiveWeightEngine.AdaptiveResult
}

private struct ExpertHeaderSection: View {
    let expert: Expert
    let isEnabled: Bool
    let scopeSymbol: String?
    let scopeTimeframe: Timeframe?
    let onResetScope: () -> Void

    private var accentColor: Color {
        if expert.hasVeto { return Theme.amber }
        if expert.aiOnly { return Theme.violet }
        return Theme.accent
    }

    private var scopeLabel: String? {
        var parts: [String] = []
        if let sym = scopeSymbol { parts.append(Symbol.base(of: sym)) }
        if let tf = scopeTimeframe { parts.append(tf.label) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var body: some View {
        SurfaceCard(cornerRadius: Theme.Radius.card, tint: accentColor, padding: Theme.Spacing.lg) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                HStack(alignment: .center, spacing: Theme.Spacing.md) {
                    Image(systemName: expert.icon)
                        .font(.title3)
                        .foregroundStyle(accentColor)
                        .frame(width: 44, height: 44)
                        .background(accentColor.opacity(0.16), in: .circle)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                        HStack(spacing: Theme.Spacing.sm) {
                            Text(expert.name).font(.headline)
                            if expert.hasVeto {
                                Text("VETO")
                                    .font(.caption2.weight(.heavy))
                                    .foregroundStyle(Theme.amber)
                                    .padding(.horizontal, Theme.Spacing.sm)
                                    .padding(.vertical, 2)
                                    .background(Theme.amber.opacity(0.16), in: .capsule)
                            }
                            if expert.aiOnly {
                                Text("AI")
                                    .font(.caption2.weight(.heavy))
                                    .foregroundStyle(Theme.violet)
                                    .padding(.horizontal, Theme.Spacing.sm)
                                    .padding(.vertical, 2)
                                    .background(Theme.violet.opacity(0.16), in: .capsule)
                            }
                        }

                        Label(isEnabled ? "Active in Council" : "Disabled in Settings",
                              systemImage: isEnabled ? "checkmark.circle.fill" : "pause.circle")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(isEnabled ? Theme.up : .secondary)
                    }
                    Spacer(minLength: 0)
                }

                Text(expert.inputs)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let scope = scopeLabel {
                    HStack(spacing: Theme.Spacing.md) {
                        Label("Scope: \(scope)", systemImage: "line.3.horizontal.decrease.circle")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.cyan)
                        Spacer()
                        Button(action: onResetScope) {
                            Text("Show All Scope")
                                .font(.caption.weight(.semibold))
                                .frame(minWidth: 44, minHeight: 44)
                        }
                        .buttonStyle(.glass)
                    }
                }
            }
        }
    }
}

private struct ExpertKPIGrid: View {
    let stats: AdaptiveWeightEngine.AdaptiveResult
    let signalParticipationCount: Int

    private var winRateText: String {
        stats.rawWinRate.map { String(format: "%.1f%%", $0 * 100) } ?? "—"
    }

    private var avgRText: String {
        stats.averageR.map { String(format: "%+.2fR", $0) } ?? "—"
    }

    var body: some View {
        LazyVGrid(
            columns: [
                GridItem(.flexible(), spacing: Theme.Spacing.md),
                GridItem(.flexible(), spacing: Theme.Spacing.md)
            ],
            spacing: Theme.Spacing.md
        ) {
            metricTile(
                title: "Rolling-50 WR",
                value: winRateText,
                subtitle: stats.sampleCount > 0 ? "\(stats.wins)W · \(stats.losses)L" : "No closed signals",
                icon: "target",
                color: (stats.rawWinRate ?? 0.5) >= 0.55 ? Theme.up : (stats.rawWinRate ?? 0.5) <= 0.42 ? Theme.down : .secondary
            )
            metricTile(
                title: "Average R",
                value: avgRText,
                subtitle: "Per resolved vote",
                icon: "bolt.fill",
                color: (stats.averageR ?? 0) >= 0 ? Theme.up : Theme.down
            )
            metricTile(
                title: "Scored votes",
                value: "\(stats.sampleCount)",
                subtitle: "Window max \(AdaptiveWeightEngine.rollingWindow)",
                icon: "checkmark.seal",
                color: Theme.cyan
            )
            metricTile(
                title: "Signal votes",
                value: "\(signalParticipationCount)",
                subtitle: "Directional in history",
                icon: "waveform.path.ecg",
                color: Theme.violet
            )
        }
    }

    private func metricTile(title: String, value: String, subtitle: String, icon: String, color: Color) -> some View {
        SurfaceCard(cornerRadius: Theme.Radius.xl, padding: Theme.Spacing.md) {
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                HStack {
                    Image(systemName: icon)
                        .foregroundStyle(color)
                        .accessibilityHidden(true)
                    Spacer()
                    Text(title).font(.caption2).foregroundStyle(.secondary)
                }
                Text(value).font(.title3.weight(.bold)).monospacedDigit()
                Text(subtitle).font(.caption2).foregroundStyle(.tertiary).monospacedDigit()
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct ExpertWeightsSection: View {
    let adaptiveWeight: Double
    let manualWeight: Double
    let effectiveWeight: Double
    let adaptiveEnabled: Bool
    let sampleCount: Int

    var body: some View {
        SurfaceCard(cornerRadius: Theme.Radius.card, padding: Theme.Spacing.lg) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                SectionHeader(
                    title: "Weight calculation",
                    icon: "slider.horizontal.3",
                    trailing: adaptiveEnabled ? "Adaptive ON" : "Manual only"
                )

                HStack(spacing: Theme.Spacing.sm) {
                    weightColumn("Adaptive", value: adaptiveWeight, color: Theme.up)
                    weightColumn("Manual", value: manualWeight, color: Theme.violet)
                    weightColumn("Effective", value: effectiveWeight, color: Theme.cyan)
                }

                Text(adaptiveEnabled
                     ? "Effective weight combines the rolling-50 adaptive multiplier (prior \(Int(AdaptiveWeightEngine.priorSamples)) samples, \(sampleCount) recorded) with your manual Settings slider."
                     : "Adaptive weighting is off in Settings. Council consensus uses your manual slider multiplier directly.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func weightColumn(_ title: String, value: Double, color: Color) -> some View {
        let clampedFraction = min(1.0, max(0.0, value / 2.5))
        return VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(String(format: "%.2f×", value))
                .font(.subheadline.weight(.bold))
                .foregroundStyle(color)
                .monospacedDigit()
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.surfaceElevated)
                    Capsule()
                        .fill(color.gradient)
                        .frame(width: max(4, geo.size.width * clampedFraction))
                }
            }
            .frame(height: 5)
            .accessibilityHidden(true)
        }
        .padding(Theme.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

private struct ExpertBreakdownSection: View {
    let title: String
    let icon: String
    let items: [ExpertBreakdownItem]

    var body: some View {
        SurfaceCard(cornerRadius: Theme.Radius.card, padding: Theme.Spacing.lg) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                SectionHeader(title: title, icon: icon, trailing: "\(items.count)")
                VStack(spacing: Theme.Spacing.sm) {
                    ForEach(items) { item in
                        HStack(spacing: Theme.Spacing.md) {
                            Text(item.title)
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Text("\(item.stat.wins)W–\(item.stat.losses)L")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                            VStack(alignment: .trailing, spacing: 2) {
                                if let wr = item.stat.rawWinRate {
                                    Text(String(format: "%.0f%%", wr * 100))
                                        .font(.subheadline.weight(.bold))
                                        .foregroundStyle(wr >= 0.55 ? Theme.up : wr <= 0.42 ? Theme.down : .primary)
                                        .monospacedDigit()
                                } else {
                                    Text("—").font(.subheadline.weight(.bold)).foregroundStyle(.secondary)
                                }
                                if let avgR = item.stat.averageR {
                                    Text(String(format: "%+.2fR", avgR))
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(avgR >= 0 ? Theme.up : Theme.down)
                                        .monospacedDigit()
                                }
                            }
                            .frame(minWidth: 56, alignment: .trailing)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }
}

private struct ExpertOutcomeRow: View {
    let sample: ExpertOutcomeSample
    let positionSide: SignalSide?

    private var outcomeColor: Color { sample.won ? Theme.up : Theme.down }

    var body: some View {
        SurfaceCard(cornerRadius: Theme.Radius.lg, padding: Theme.Spacing.md) {
            HStack(spacing: Theme.Spacing.md) {
                Image(systemName: sample.won ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .font(.headline)
                    .foregroundStyle(outcomeColor)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    HStack(spacing: Theme.Spacing.sm) {
                        Text(Symbol.base(of: sample.symbol))
                            .font(.subheadline.weight(.bold))
                        Text(sample.timeframe.label)
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, Theme.Spacing.sm)
                            .padding(.vertical, 2)
                            .background(Theme.surfaceElevated, in: .capsule)
                        if let positionSide, positionSide != .neutral {
                            Text(positionSide.label)
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(positionSide.color)
                        }
                    }
                    HStack(spacing: Theme.Spacing.sm) {
                        Text(String(format: "Vote %+.0f", sample.voteScore))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        Text("·")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        Text(sample.timestamp, style: .relative)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .monospacedDigit()
                    }
                }

                Spacer(minLength: Theme.Spacing.xs)

                VStack(alignment: .trailing, spacing: 2) {
                    Text(sample.won ? "WIN" : "LOSS")
                        .font(.caption2.weight(.heavy))
                        .foregroundStyle(outcomeColor)
                    Text(String(format: "%+.2fR", sample.rMultiple))
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(outcomeColor)
                        .monospacedDigit()
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct ExpertEmptyStatsView: View {
    let expert: Expert
    let hasGlobalSamples: Bool
    let hasScopeFilter: Bool
    let onResetScope: () -> Void

    var body: some View {
        SurfaceCard(cornerRadius: Theme.Radius.xl, padding: Theme.Spacing.lg) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                Label(
                    hasScopeFilter && hasGlobalSamples
                        ? "No scored outcomes in this filter"
                        : "No closed outcomes yet",
                    systemImage: "chart.bar.doc.horizontal"
                )
                .font(.subheadline.weight(.semibold))

                Text(
                    hasScopeFilter && hasGlobalSamples
                        ? "\(expert.name) has resolved trades in other coins or timeframes. Clear the filter to inspect its full rolling-50 track record."
                        : "As paper trades close at TP or SL, \(expert.name)'s directional votes are scored here and used to adapt its rolling-50 weight."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

                if hasScopeFilter && hasGlobalSamples {
                    Button(action: onResetScope) {
                        Text("View All Coins & Timeframes")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.glass)
                }
            }
        }
    }
}

#Preview("Expert Detail – Populated") {
    let settings = AppSettings(defaults: UserDefaults(suiteName: "preview.expert.populated") ?? .standard)
    let portfolio = PortfolioStore(settings: settings)
    let vote = ExpertVote(
        expert: .trend,
        score: 72,
        confidence: 0.85,
        weight: 1.0,
        reasons: ["EMA20 > EMA50 > EMA200"],
        metrics: [:],
        vetoReason: nil,
        isActive: true
    )
    let plan = TradePlan(
        side: .long,
        entry: 90_000,
        stopLoss: 88_000,
        tp1: 93_000,
        tp2: 95_000,
        tp3: 98_000,
        atr: 1_300,
        riskDistancePercent: 2.22,
        riskRewardTP1: 1.5,
        riskRewardTP2: 2.5,
        riskRewardTP3: 4.0,
        spotNote: nil
    )
    let sig = CouncilSignal(
        id: UUID(),
        symbol: "BTCUSDT",
        market: .futures,
        timeframe: .h1,
        timestamp: Date(),
        mode: .quant,
        side: .long,
        proposedSide: .long,
        rawScore: 68,
        confidence: 78,
        votes: [vote],
        htfConfirmations: [],
        tradePlan: plan,
        vetoReasons: [],
        isVetoed: false,
        summary: "Uptrend breakout"
    )
    if let pos = portfolio.openPaperTrade(from: sig) {
        portfolio.closePosition(id: pos.id, at: 94_000)
    }
    return NavigationStack {
        ExpertDetailStatsView(expert: .trend)
    }
    .environment(settings)
    .environment(portfolio)
    .preferredColorScheme(.dark)
}

#Preview("Expert Detail – Empty") {
    let settings = AppSettings(defaults: UserDefaults(suiteName: "preview.expert.empty") ?? .standard)
    let portfolio = PortfolioStore(settings: settings)
    NavigationStack {
        ExpertDetailStatsView(expert: .news)
    }
    .environment(settings)
    .environment(portfolio)
    .preferredColorScheme(.dark)
}
