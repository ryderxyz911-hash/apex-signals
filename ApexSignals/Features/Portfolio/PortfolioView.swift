import SwiftUI
import Charts

/// Portfolio tab: paper account balance, equity curve, open & closed paper trades,
/// per-expert leaderboard (tappable to ExpertDetailStatsView), historical Backtest, and signal history.
struct PortfolioView: View {
    @Environment(PortfolioStore.self) private var portfolio
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum SectionTab: String, CaseIterable, Identifiable {
        case positions = "Positions"
        case leaderboard = "Leaderboard"
        case backtest = "Backtest"
        case signals = "Signals"

        var id: String { rawValue }

        var icon: String {
            switch self {
            case .positions: return "briefcase.fill"
            case .leaderboard: return "trophy.fill"
            case .backtest: return "clock.arrow.circlepath"
            case .signals: return "waveform.path.ecg"
            }
        }
    }

    @State private var activeTab: SectionTab = .positions
    @State private var filterSymbol: String? = nil
    @State private var filterTimeframe: Timeframe? = nil
    @State private var showResetConfirm = false

    private var stats: PortfolioStats { portfolio.stats }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: Theme.Spacing.md) {
                    accountHeroCard

                    PortfolioSectionBar(selection: $activeTab)

                    if activeTab != .backtest {
                        kpiGrid
                        if stats.equityCurve.count > 1 {
                            equityCurveCard
                        }
                    }

                    switch activeTab {
                    case .positions:
                        positionsSection
                    case .leaderboard:
                        leaderboardSection
                    case .backtest:
                        BacktestView()
                    case .signals:
                        signalsSection
                    }

                    if activeTab != .backtest {
                        roadmapFooter
                    }
                }
                .padding(.horizontal, Theme.Spacing.lg)
                .padding(.bottom, Theme.Spacing.xxl)
            }
            .background(AppBackground())
            .navigationTitle("Portfolio")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button(role: .destructive) {
                            showResetConfirm = true
                        } label: {
                            Label("Reset Paper Account", systemImage: "arrow.counterclockwise")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("Paper account options")
                }
            }
            .confirmationDialog("Reset paper account?", isPresented: $showResetConfirm, titleVisibility: .visible) {
                Button("Reset to $\(Format.price(settings.paperStartingBalance))", role: .destructive) {
                    portfolio.resetPaperAccount()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This clears all paper trades, signal history, and tracked expert win rates.")
            }
            .navigationDestination(for: ChartRoute.self) { route in
                ChartScreen(
                    symbol: route.symbol,
                    timeframe: route.timeframe ?? settings.defaultTimeframe,
                    market: route.market ?? settings.marketType
                )
            }
        }
    }

    // MARK: - Hero Balance Card (Content Layer)

    private var accountHeroCard: some View {
        let pnlColor = Theme.change(stats.totalPnL)
        return SurfaceCard(cornerRadius: Theme.Radius.card, tint: stats.totalPnL == 0 ? nil : pnlColor, padding: Theme.Spacing.lg) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                HStack {
                    HStack(spacing: Theme.Spacing.sm) {
                        Text("Paper account").font(.headline)
                        Text(settings.autoPaperTrade ? "AUTO" : "MANUAL")
                            .font(.caption2.weight(.heavy))
                            .foregroundStyle(settings.autoPaperTrade ? Theme.up : Theme.amber)
                            .padding(.horizontal, Theme.Spacing.sm)
                            .padding(.vertical, Theme.Spacing.xs)
                            .background((settings.autoPaperTrade ? Theme.up : Theme.amber).opacity(0.16), in: .capsule)
                    }
                    Spacer()
                    Text("\(stats.openCount) open · \(stats.closedCount) closed")
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }

                HStack(alignment: .firstTextBaseline) {
                    Text((stats.equity < 0 ? "-$" : "$") + Format.price(abs(stats.equity)))
                        .font(.largeTitle.weight(.bold))
                        .monospacedDigit()
                        .contentTransition(.numericText(value: stats.equity))
                        .animation(reduceMotion ? nil : .snappy(duration: 0.24), value: stats.equity)
                    Spacer()
                    ChangePill(percent: stats.totalPnLPercent)
                }

                HStack(spacing: Theme.Spacing.lg) {
                    subStat("Net P&L", (stats.totalPnL >= 0 ? "+$" : "-$") + Format.price(abs(stats.totalPnL)), pnlColor)
                    subStat("Realized", (stats.realizedBalance < 0 ? "-$" : "$") + Format.price(abs(stats.realizedBalance)), .primary)
                    subStat("Risk / Trade", String(format: "%.1f%%", settings.paperRiskPercent), Theme.cyan)
                }
            }
        }
    }

    private func subStat(_ title: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.caption.weight(.bold)).foregroundStyle(color).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - KPI Grid (Content Layer)

    private var kpiGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: Theme.Spacing.md), GridItem(.flexible(), spacing: Theme.Spacing.md)],
                  spacing: Theme.Spacing.md) {
            statTile(
                "Win rate",
                stats.winRatePercent.map { String(format: "%.1f%%", $0) } ?? "—",
                subtitle: stats.closedCount > 0 ? "\(stats.wins)W · \(stats.losses)L" : "No closed trades",
                icon: "target",
                color: (stats.winRatePercent ?? 50) >= 50 ? Theme.up : Theme.down
            )
            statTile(
                "Profit factor",
                stats.profitFactor.map { $0 >= 99 ? "∞" : String(format: "%.2f", $0) } ?? "—",
                subtitle: "Gross win / loss",
                icon: "chart.line.uptrend.xyaxis",
                color: (stats.profitFactor ?? 1) >= 1.2 ? Theme.up : Theme.amber
            )
            statTile(
                "Max drawdown",
                String(format: "%.2f%%", stats.maxDrawdownPercent),
                subtitle: "Peak-to-trough",
                icon: "arrow.down.right",
                color: stats.maxDrawdownPercent > 10 ? Theme.down : Theme.cyan
            )
            statTile(
                "Avg R-multiple",
                stats.averageR.map { String(format: "%+.2fR", $0) } ?? "—",
                subtitle: "\(portfolio.signalHistory.count) signals logged",
                icon: "bolt.fill",
                color: (stats.averageR ?? 0) >= 0 ? Theme.up : Theme.down
            )
        }
    }

    private func statTile(_ title: String, _ value: String, subtitle: String, icon: String, color: Color) -> some View {
        SurfaceCard(cornerRadius: Theme.Radius.xl, padding: Theme.Spacing.md) {
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                HStack {
                    Image(systemName: icon).foregroundStyle(color).accessibilityHidden(true)
                    Spacer()
                    Text(title).font(.caption2).foregroundStyle(.secondary)
                }
                Text(value).font(.title3.weight(.bold)).monospacedDigit()
                Text(subtitle).font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - Equity Curve

    private var equityCurveDomain: ClosedRange<Double> {
        let vals = stats.equityCurve.map(\.equity).filter(\.isFinite)
        let rawMin = min(vals.min() ?? stats.startingBalance, stats.startingBalance)
        let rawMax = max(vals.max() ?? stats.startingBalance, stats.startingBalance)
        let span = max(rawMax - rawMin, max(1.0, abs(stats.startingBalance) * 0.01))
        let pad = span * 0.08
        return (rawMin - pad)...(rawMax + pad)
    }

    private var equityCurveCard: some View {
        let curve = stats.equityCurve
        let domain = equityCurveDomain
        let color = stats.equity >= stats.startingBalance ? Theme.up : Theme.down

        return SurfaceCard(cornerRadius: Theme.Radius.card, padding: Theme.Spacing.lg) {
            VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                SectionHeader(title: "Equity curve", icon: "waveform.path.ecg", trailing: "\(curve.count - 1) pts")
                Chart {
                    RuleMark(y: .value("Start", stats.startingBalance))
                        .foregroundStyle(Color.secondary.opacity(0.35))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    ForEach(curve) { pt in
                        AreaMark(x: .value("Trade", pt.id),
                                 yStart: .value("Base", domain.lowerBound),
                                 yEnd: .value("Equity", pt.equity))
                            .foregroundStyle(LinearGradient(colors: [color.opacity(0.30), color.opacity(0.0)],
                                                            startPoint: .top, endPoint: .bottom))
                            .interpolationMethod(.catmullRom)
                        LineMark(x: .value("Trade", pt.id), y: .value("Equity", pt.equity))
                            .foregroundStyle(color)
                            .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round))
                            .interpolationMethod(.catmullRom)
                    }
                }
                .chartXAxis(.hidden)
                .chartYScale(domain: domain)
                .chartYAxis {
                    AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
                        AxisGridLine().foregroundStyle(Color.secondary.opacity(0.12))
                        AxisValueLabel {
                            if let v = value.as(Double.self) {
                                Text((v < 0 ? "-$" : "$") + Format.compact(abs(v))).font(.caption2).monospacedDigit()
                            }
                        }
                    }
                }
                .frame(height: 120)
                .accessibilityLabel("Paper account equity curve")
            }
        }
    }

    // MARK: - Positions Tab

    @ViewBuilder
    private var positionsSection: some View {
        if portfolio.openPositions.isEmpty && portfolio.closedPositions.isEmpty {
            SurfaceCard(cornerRadius: Theme.Radius.xl, padding: Theme.Spacing.lg) {
                VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                    Label("Waiting for your first paper trade", systemImage: "tray")
                        .font(.subheadline.weight(.semibold))
                    Text("Open any chart or tap the Council tab. Qualifying Quant Council signals automatically open a paper position and track TP1–TP3 or SL live.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        } else {
            if !portfolio.openPositions.isEmpty {
                SectionHeader(title: "Open positions", icon: "flame.fill", trailing: "\(portfolio.openPositions.count)")
                    .padding(.horizontal, Theme.Spacing.xs)
                ForEach(portfolio.openPositions) { pos in
                    PaperPositionCard(position: pos) {
                        portfolio.closePosition(id: pos.id)
                    }
                }
            }

            if !portfolio.closedPositions.isEmpty {
                SectionHeader(title: "Closed history", icon: "checkmark.seal.fill", trailing: "\(portfolio.closedPositions.count)")
                    .padding(.horizontal, Theme.Spacing.xs)
                    .padding(.top, Theme.Spacing.xs)
                ForEach(portfolio.closedPositions.prefix(30)) { pos in
                    PaperPositionCard(position: pos, onClose: nil)
                }
            }
        }
    }

    // MARK: - Per-Expert Leaderboard Tab (Control-Layer Filter Capsules + Content Rows)

    private var leaderboardSection: some View {
        let entries = portfolio.leaderboard(symbol: filterSymbol, timeframe: filterTimeframe)
        return VStack(spacing: Theme.Spacing.sm) {
            HStack(spacing: Theme.Spacing.sm) {
                GlassEffectContainer(spacing: Theme.Spacing.sm) {
                    HStack(spacing: Theme.Spacing.sm) {
                        Menu {
                            Button("All Coins") { filterSymbol = nil }
                            ForEach(portfolio.trackedSymbols, id: \.self) { sym in
                                Button(Symbol.base(of: sym)) { filterSymbol = sym }
                            }
                        } label: {
                            Label(filterSymbol.map { Symbol.base(of: $0) } ?? "All Coins", systemImage: "bitcoinsign.circle")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                                .padding(.horizontal, Theme.Spacing.md)
                                .frame(minHeight: 44)
                                .contentShape(.capsule)
                                .glassEffect(.regular.interactive(), in: .capsule)
                        }

                        Menu {
                            Button("All Timeframes") { filterTimeframe = nil }
                            ForEach(portfolio.trackedTimeframes) { tf in
                                Button(tf.label) { filterTimeframe = tf }
                            }
                        } label: {
                            Label(filterTimeframe?.label ?? "All TFs", systemImage: "clock")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                                .padding(.horizontal, Theme.Spacing.md)
                                .frame(minHeight: 44)
                                .contentShape(.capsule)
                                .glassEffect(.regular.interactive(), in: .capsule)
                        }
                    }
                }

                Spacer()
                Text("Rolling 50").font(.caption2).foregroundStyle(.secondary)
            }

            ForEach(Array(entries.enumerated()), id: \.element.id) { idx, entry in
                NavigationLink {
                    ExpertDetailStatsView(
                        expert: entry.expert,
                        timeframe: filterTimeframe,
                        symbol: filterSymbol
                    )
                } label: {
                    LeaderboardRow(rank: idx + 1, entry: entry, adaptiveEnabled: settings.useAdaptiveWeights)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens detailed statistics for \(entry.expert.name)")
            }
        }
    }

    // MARK: - Signals History Tab

    @ViewBuilder
    private var signalsSection: some View {
        if portfolio.signalHistory.isEmpty {
            SurfaceCard(cornerRadius: Theme.Radius.xl, padding: Theme.Spacing.lg) {
                Text("No signals logged yet. Open any coin chart or the Expert Council tab to evaluate pairs.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } else {
            ForEach(portfolio.signalHistory.prefix(40)) { sig in
                NavigationLink(value: ChartRoute(symbol: sig.symbol, timeframe: sig.timeframe, market: sig.market)) {
                    SurfaceCard(cornerRadius: Theme.Radius.lg, padding: Theme.Spacing.md) {
                        HStack(spacing: Theme.Spacing.md) {
                            CoinAvatar(base: Symbol.base(of: sig.symbol), size: 36)
                            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                                HStack(spacing: Theme.Spacing.sm) {
                                    Text(Symbol.base(of: sig.symbol)).font(.subheadline.weight(.bold))
                                    Text(sig.timeframe.label)
                                        .font(.caption2.weight(.bold))
                                        .padding(.horizontal, Theme.Spacing.sm)
                                        .padding(.vertical, 2)
                                        .background(Theme.surfaceElevated, in: .capsule)
                                    Text(sig.market.shortLabel).font(.caption2).foregroundStyle(.secondary)
                                    if sig.mode == .ai {
                                        Text("AI")
                                            .font(.caption2.weight(.heavy))
                                            .foregroundStyle(Theme.violet)
                                    }
                                }
                                Text(sig.summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: Theme.Spacing.xs)
                            VStack(alignment: .trailing, spacing: Theme.Spacing.xs) {
                                SignalBadgePill(signal: sig, compact: true)
                                Text(sig.timestamp, style: .relative)
                                    .font(.caption2).foregroundStyle(.tertiary)
                                    .monospacedDigit()
                            }
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Upcoming Phases Footer (Phase 4 preserved until M2)

    private var roadmapFooter: some View {
        VStack(spacing: Theme.Spacing.sm) {
            roadmapCard("Trade journal & discipline guard", "Mood/thesis logging, weekly AI review, daily loss limit & tilt lock.", "lock.shield.fill", 4)
        }
        .padding(.top, Theme.Spacing.sm)
    }

    private func roadmapCard(_ title: String, _ text: String, _ icon: String, _ phase: Int) -> some View {
        SurfaceCard(cornerRadius: Theme.Radius.xl, padding: Theme.Spacing.md) {
            HStack(alignment: .top, spacing: Theme.Spacing.md) {
                Image(systemName: icon)
                    .font(.headline).foregroundStyle(Theme.violet)
                    .frame(width: 36, height: 36)
                    .background(Theme.violet.opacity(0.14), in: .circle)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    HStack {
                        Text(title).font(.subheadline.weight(.semibold))
                        Spacer()
                        PhaseBadge(phase: phase)
                    }
                    Text(text).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - Control-Layer Section Pill Bar

private struct PortfolioSectionBar: View {
    @Binding var selection: PortfolioView.SectionTab
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var sectionNamespace

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            GlassEffectContainer(spacing: Theme.Spacing.sm) {
                HStack(spacing: Theme.Spacing.sm) {
                    ForEach(PortfolioView.SectionTab.allCases) { tab in
                        Button {
                            if reduceMotion {
                                selection = tab
                            } else {
                                withAnimation(.snappy(duration: 0.22)) { selection = tab }
                            }
                        } label: {
                            HStack(spacing: Theme.Spacing.xs) {
                                Image(systemName: tab.icon)
                                    .font(.caption.weight(.bold))
                                    .accessibilityHidden(true)
                                Text(tab.rawValue)
                                    .font(.subheadline.weight(.semibold))
                            }
                        }
                        .buttonStyle(GlassChipStyle(selected: tab == selection))
                        .glassEffectID(tab, in: sectionNamespace)
                    }
                }
                .padding(.horizontal, Theme.Spacing.xs)
            }
        }
        .scrollClipDisabled()
    }
}

// MARK: - Paper Position Card (Content Layer + Control Button)

struct PaperPositionCard: View {
    let position: PaperPosition
    let onClose: (() -> Void)?

    private var pnlColor: Color { Theme.change(position.totalPnL) }

    var body: some View {
        SurfaceCard(cornerRadius: Theme.Radius.xl, tint: position.isOpen ? position.side.color : nil, padding: Theme.Spacing.md) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                HStack(spacing: Theme.Spacing.md) {
                    CoinAvatar(base: Symbol.base(of: position.symbol), size: 36)
                    VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                        HStack(spacing: Theme.Spacing.sm) {
                            Text(Symbol.base(of: position.symbol)).font(.subheadline.weight(.bold))
                            Text(position.side.label)
                                .font(.caption2.weight(.heavy))
                                .foregroundStyle(position.side == .long ? .black : .white)
                                .padding(.horizontal, Theme.Spacing.sm)
                                .padding(.vertical, 2)
                                .background(position.side.color, in: .capsule)
                            Text(position.timeframe.label)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        Text("\(position.status.label) · \(position.openedAt, style: .relative) ago")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: Theme.Spacing.xs) {
                        Text((position.totalPnL >= 0 ? "+$" : "-$") + Format.price(abs(position.totalPnL)))
                            .font(.subheadline.weight(.bold)).monospacedDigit()
                            .foregroundStyle(pnlColor)
                        Text(String(format: "%+.2fR", position.rMultiple))
                            .font(.caption2.weight(.semibold)).monospacedDigit()
                            .foregroundStyle(pnlColor.opacity(0.85))
                    }
                }

                HStack(spacing: Theme.Spacing.xs) {
                    levelPill("Entry", position.entryPrice, Theme.cyan, hit: false)
                    levelPill(position.tp1Hit ? "Trail SL" : "SL", position.activeStopLoss, Theme.down, hit: position.status == .stoppedOut)
                    levelPill("TP1", position.tp1, Theme.up, hit: position.tp1Hit)
                    levelPill("TP2", position.tp2, Theme.up, hit: position.tp2Hit)
                    levelPill("TP3", position.tp3, Theme.up, hit: position.tp3Hit)
                }

                if position.isOpen, let onClose {
                    HStack {
                        Text("Last \(Format.price(position.lastPrice)) · Rem \(Int((position.remainingFraction * 100).rounded()))%")
                            .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                        Spacer()
                        Button(role: .destructive, action: onClose) {
                            Text("Close Position")
                                .font(.caption.weight(.semibold))
                                .frame(minHeight: 44)
                        }
                        .buttonStyle(.glass)
                    }
                }
            }
        }
    }

    private func levelPill(_ label: String, _ price: Double, _ color: Color, hit: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 2) {
                if hit { Image(systemName: "checkmark").font(.caption2.weight(.black)) }
                Text(label).font(.caption2.weight(.bold))
            }
            .foregroundStyle(hit ? .black : color)
            Text(Format.price(price))
                .font(.caption2.weight(.semibold)).monospacedDigit()
                .foregroundStyle(hit ? .black : .primary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(.horizontal, Theme.Spacing.xs)
        .padding(.vertical, Theme.Spacing.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(hit ? color : color.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Expert Leaderboard Row (Content Layer)

struct LeaderboardRow: View {
    let rank: Int
    let entry: ExpertLeaderboardEntry
    let adaptiveEnabled: Bool

    var body: some View {
        SurfaceCard(cornerRadius: Theme.Radius.lg, padding: Theme.Spacing.md) {
            HStack(spacing: Theme.Spacing.md) {
                Text("#\(rank)")
                    .font(.caption.weight(.heavy)).monospacedDigit()
                    .foregroundStyle(rank == 1 && entry.sampleCount > 0 ? Theme.amber : .secondary)
                    .frame(width: 24)

                Image(systemName: entry.expert.icon)
                    .font(.subheadline)
                    .foregroundStyle(entry.expert.aiOnly ? Theme.violet : Theme.accent)
                    .frame(width: 36, height: 36)
                    .background((entry.expert.aiOnly ? Theme.violet : Theme.accent).opacity(0.14), in: .circle)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    HStack(spacing: Theme.Spacing.sm) {
                        Text(entry.expert.name).font(.subheadline.weight(.semibold))
                        if entry.expert.aiOnly {
                            Text("AI").font(.caption2.weight(.heavy)).foregroundStyle(Theme.violet)
                        }
                    }
                    HStack(spacing: Theme.Spacing.sm) {
                        if entry.sampleCount > 0 {
                            Text("\(entry.wins)W–\(entry.losses)L")
                                .font(.caption2.weight(.semibold)).foregroundStyle(.secondary).monospacedDigit()
                            if let avgR = entry.averageR {
                                Text(String(format: "Avg %+.2fR", avgR))
                                    .font(.caption2).foregroundStyle(avgR >= 0 ? Theme.up : Theme.down).monospacedDigit()
                            }
                        } else {
                            Text("No resolved signals yet").font(.caption2).foregroundStyle(.tertiary)
                        }
                    }
                }

                Spacer()

                VStack(alignment: .trailing, spacing: Theme.Spacing.xs) {
                    if let wr = entry.winRate {
                        Text(String(format: "%.0f%%", wr * 100))
                            .font(.subheadline.weight(.heavy)).monospacedDigit()
                            .foregroundStyle(wr >= 0.55 ? Theme.up : wr <= 0.42 ? Theme.down : .primary)
                    } else {
                        Text("—").font(.subheadline.weight(.bold)).foregroundStyle(.secondary)
                    }
                    Text(String(format: "%@ %.2fx", adaptiveEnabled ? "Eff" : "Man", entry.effectiveWeight))
                        .font(.caption2.weight(.semibold)).monospacedDigit()
                        .foregroundStyle(Theme.cyan)
                }

                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

#Preview("Portfolio") {
    let settings = AppSettings(defaults: UserDefaults(suiteName: "preview.portfolio") ?? .standard)
    let market = MarketDataService(settings: settings)
    let watchlist = WatchlistStore(market: market, settings: settings)
    let council = CouncilRunner(market: market, settings: settings)
    let portfolio = PortfolioStore(settings: settings)
    let backtest = BacktestStore(market: market, settings: settings)
    let router = AppRouter()
    let alerts = AlertService(settings: settings)
    PortfolioView()
        .environment(settings)
        .environment(market)
        .environment(watchlist)
        .environment(council)
        .environment(portfolio)
        .environment(backtest)
        .environment(router)
        .environment(alerts)
        .preferredColorScheme(.dark)
}
