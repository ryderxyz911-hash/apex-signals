import SwiftUI
import Charts

/// Portfolio tab: Discipline Guard banner, paper account balance, equity curve, open & closed paper trades,
/// per-expert leaderboard (tappable to ExpertDetailStatsView), historical Backtest, Trade Journal & Weekly AI Review, and signal history.
struct PortfolioView: View {
    @Environment(PortfolioStore.self) private var portfolio
    @Environment(PsychologyStore.self) private var psychology
    @Environment(TradingCoordinator.self) private var trading
    @Environment(AppSettings.self) private var settings
    @Environment(AppRouter.self) private var router
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum SectionTab: String, CaseIterable, Identifiable {
        case positions = "Positions"
        case leaderboard = "Leaderboard"
        case backtest = "Backtest"
        case journal = "Journal"
        case signals = "Signals"

        var id: String { rawValue }

        var icon: String {
            switch self {
            case .positions: return "briefcase.fill"
            case .leaderboard: return "trophy.fill"
            case .backtest: return "clock.arrow.circlepath"
            case .journal: return "book.closed.fill"
            case .signals: return "waveform.path.ecg"
            }
        }
    }

    private enum PortfolioSheet: Identifiable {
        case journalNew
        case journalForPosition(PaperPosition)
        case editStopLoss(PaperPosition)
        case weeklyReview

        var id: String {
            switch self {
            case .journalNew: return "journal-new"
            case .journalForPosition(let p): return "journal-pos-\(p.id.uuidString)"
            case .editStopLoss(let p): return "edit-sl-\(p.id.uuidString)"
            case .weeklyReview: return "weekly-review"
            }
        }
    }

    @State private var activeTab: SectionTab = .positions
    @State private var filterSymbol: String? = nil
    @State private var filterTimeframe: Timeframe? = nil
    @State private var showResetConfirm = false
    @State private var activeSheet: PortfolioSheet? = nil

    private var stats: PortfolioStats { portfolio.stats }

    /// Simple mode keeps just the two sections beginners need; Pro shows everything.
    private var availableTabs: [SectionTab] {
        settings.isSimple ? [.positions, .journal] : SectionTab.allCases
    }

    private var currentTab: SectionTab {
        availableTabs.contains(activeTab) ? activeTab : .positions
    }

    var body: some View {
        NavigationStack {
            portfolioScrollView
                .navigationTitle("Portfolio")
                .toolbar { portfolioToolbar }
                .confirmationDialog("Reset paper account?", isPresented: $showResetConfirm, titleVisibility: .visible) {
                    Button("Reset to $\(Format.price(settings.paperStartingBalance))", role: .destructive) {
                        portfolio.resetPaperAccount()
                        refreshDiscipline()
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("This clears all paper trades, signal history, and tracked expert win rates. Your Trade Journal entries are preserved.")
                }
                .sheet(item: $activeSheet) { sheet in
                    sheetDestination(for: sheet)
                }
                .navigationDestination(for: ChartRoute.self) { route in
                    ChartScreen(
                        symbol: route.symbol,
                        timeframe: route.timeframe ?? settings.defaultTimeframe,
                        market: route.market ?? settings.marketType
                    )
                }
        }
        .modifier(PortfolioLifecycleModifier(
            onRefreshDiscipline: refreshDiscipline,
            onSyncPositionsIfNeeded: syncPositionsIfNeeded
        ))
    }

    private var portfolioScrollView: some View {
        ScrollView {
            LazyVStack(spacing: Theme.Spacing.md) {
                headerCardsSection
                activeTabSection
            }
            .padding(.horizontal, Theme.Spacing.lg)
            .padding(.bottom, Theme.Spacing.xxl)
        }
        .background(AppBackground())
        .refreshable {
            await handlePullToRefresh()
        }
    }

    @ViewBuilder
    private var headerCardsSection: some View {
        DisciplineBanner(
            status: psychology.disciplineSnapshot.status,
            onLockExpired: refreshDiscipline,
            onOpenSettings: { router.openSettings() }
        )

        if trading.executionMode != .paper {
            AutoTradingStatusControl(
                compact: false,
                onOpenSettings: { router.openSettings() }
            )
        }

        accountHeroCard

        PortfolioSectionBar(selection: $activeTab, tabs: availableTabs)

        if currentTab != .backtest && currentTab != .journal {
            kpiGrid
            if stats.equityCurve.count > 1 {
                equityCurveCard
            }
        }
    }

    @ViewBuilder
    private var activeTabSection: some View {
        switch currentTab {
        case .positions:
            positionsSection
        case .leaderboard:
            leaderboardSection
        case .backtest:
            BacktestView()
        case .journal:
            JournalView(onOpenWeeklyReview: { activeSheet = .weeklyReview })
        case .signals:
            signalsSection
        }
    }

    @ToolbarContentBuilder
    private var portfolioToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button {
                    activeSheet = .journalNew
                } label: {
                    Label("New Journal Entry", systemImage: "square.and.pencil")
                }
                Button {
                    activeSheet = .weeklyReview
                } label: {
                    Label("Weekly AI Review", systemImage: "sparkles")
                }
                Divider()
                Button(role: .destructive) {
                    showResetConfirm = true
                } label: {
                    Label("Reset Paper Account", systemImage: "arrow.counterclockwise")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .accessibilityLabel("Portfolio options")
        }
    }

    private func handlePullToRefresh() async {
        if trading.executionMode != .paper,
           trading.hasCredentials(exchange: trading.selectedExchange, environment: trading.executionMode.environment) {
            await trading.refreshPositions()
        }
        refreshDiscipline()
    }

    private func syncPositionsIfNeeded(onlyIfEmpty: Bool) {
        guard trading.executionMode != .paper,
              trading.hasCredentials(exchange: trading.selectedExchange, environment: trading.executionMode.environment),
              !trading.isRefreshingPositions else {
            return
        }
        if onlyIfEmpty && !trading.livePositions.isEmpty {
            return
        }
        Task { await trading.refreshPositions() }
    }

    @ViewBuilder
    private func sheetDestination(for sheet: PortfolioSheet) -> some View {
        switch sheet {
        case .journalNew:
            JournalEntrySheet(mode: .newStandalone)
        case .journalForPosition(let pos):
            if let existing = psychology.entry(forPositionID: pos.id) {
                JournalEntrySheet(mode: .edit(existing, linkedPosition: pos))
            } else {
                JournalEntrySheet(mode: .newFromPosition(pos))
            }
        case .editStopLoss(let pos):
            EditStopLossSheet(position: pos)
                .presentationDetents([.medium, .large])
        case .weeklyReview:
            WeeklyAIReviewSheet()
        }
    }

    private func refreshDiscipline() {
        _ = psychology.refreshCombinedDiscipline(portfolio: portfolio, trading: trading)
    }

    // MARK: - Hero Balance Card (Content Layer)

    private var accountHeroCard: some View {
        let pnlColor = Theme.change(stats.totalPnL)
        let isLocked = psychology.disciplineSnapshot.status.isLocked
        return SurfaceCard(cornerRadius: Theme.Radius.card, tint: stats.totalPnL == 0 ? nil : pnlColor, padding: Theme.Spacing.lg) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                HStack {
                    HStack(spacing: Theme.Spacing.sm) {
                        Text(settings.isSimple ? "Practice account" : "Paper account").font(.headline)
                        ExecutionModeBadge(environment: .paper, compact: true)
                        Text(settings.autoPaperTrade ? "AUTO" : "MANUAL")
                            .font(.caption2.weight(.heavy))
                            .foregroundStyle(settings.autoPaperTrade ? Theme.up : Theme.amber)
                            .padding(.horizontal, Theme.Spacing.sm)
                            .padding(.vertical, Theme.Spacing.xs)
                            .background((settings.autoPaperTrade ? Theme.up : Theme.amber).opacity(0.16), in: .capsule)
                        if isLocked {
                            HStack(spacing: 2) {
                                Image(systemName: "lock.fill")
                                    .font(.caption2.weight(.bold))
                                    .accessibilityHidden(true)
                                Text("LOCKED")
                                    .font(.caption2.weight(.heavy))
                            }
                            .foregroundStyle(Theme.down)
                            .padding(.horizontal, Theme.Spacing.sm)
                            .padding(.vertical, Theme.Spacing.xs)
                            .background(Theme.down.opacity(0.16), in: .capsule)
                        }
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

                if !settings.isSimple {
                    HStack(spacing: Theme.Spacing.lg) {
                        subStat("Net P&L", (stats.totalPnL >= 0 ? "+$" : "-$") + Format.price(abs(stats.totalPnL)), pnlColor)
                        subStat("Realized", (stats.realizedBalance < 0 ? "-$" : "$") + Format.price(abs(stats.realizedBalance)), .primary)
                        subStat("Risk / Trade", String(format: "%.1f%%", settings.paperRiskPercent), Theme.cyan)
                    }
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
            if !settings.isSimple {
                statTile(
                    "Profit factor",
                    stats.profitFactor.map { $0 >= 99 ? "∞" : String(format: "%.2f", $0) } ?? "—",
                    subtitle: "Gross win / loss",
                    icon: "chart.line.uptrend.xyaxis",
                    color: (stats.profitFactor ?? 1) >= 1.2 ? Theme.up : Theme.amber
                )
            }
            statTile(
                settings.isSimple ? "Biggest drop" : "Max drawdown",
                String(format: "%.2f%%", stats.maxDrawdownPercent),
                subtitle: settings.isSimple ? "From your best balance" : "Peak-to-trough",
                icon: "arrow.down.right",
                color: stats.maxDrawdownPercent > 10 ? Theme.down : Theme.cyan
            )
            if !settings.isSimple {
                statTile(
                    "Avg R-multiple",
                    stats.averageR.map { String(format: "%+.2fR", $0) } ?? "—",
                    subtitle: "\(portfolio.signalHistory.count) signals logged",
                    icon: "bolt.fill",
                    color: (stats.averageR ?? 0) >= 0 ? Theme.up : Theme.down
                )
            }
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
        if !settings.isSimple || trading.executionMode != .paper {
            LiveExecutionSection(showEmergencyControl: false)
        }

        if portfolio.openPositions.isEmpty && portfolio.closedPositions.isEmpty {
            SurfaceCard(cornerRadius: Theme.Radius.xl, padding: Theme.Spacing.lg) {
                VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                    Label(settings.isSimple ? "No practice trades yet" : "Waiting for your first paper trade", systemImage: "tray")
                        .font(.subheadline.weight(.semibold))
                    Text(settings.isSimple
                         ? "Open a coin and tap its signal. Strong Buy or Sell signals are practised automatically with virtual money, so you can learn risk-free."
                         : "Open any chart or tap the Council tab. Qualifying Quant Council signals automatically open a paper position and track TP1–TP3 or SL live.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        } else {
            if !portfolio.openPositions.isEmpty {
                SectionHeader(title: "Open paper positions", icon: "flame.fill", trailing: "\(portfolio.openPositions.count)")
                    .padding(.horizontal, Theme.Spacing.xs)
                ForEach(portfolio.openPositions) { pos in
                    let linkedEntry = psychology.entry(forPositionID: pos.id)
                    PaperPositionCard(
                        position: pos,
                        hasJournalEntry: linkedEntry != nil,
                        journalMood: linkedEntry?.mood,
                        onEditStopLoss: { activeSheet = .editStopLoss(pos) },
                        onJournal: { activeSheet = .journalForPosition(pos) },
                        onClose: { portfolio.closePosition(id: pos.id) }
                    )
                }
            }

            if !portfolio.closedPositions.isEmpty {
                SectionHeader(title: "Closed history", icon: "checkmark.seal.fill", trailing: "\(portfolio.closedPositions.count)")
                    .padding(.horizontal, Theme.Spacing.xs)
                    .padding(.top, Theme.Spacing.xs)
                ForEach(portfolio.closedPositions.prefix(30)) { pos in
                    let linkedEntry = psychology.entry(forPositionID: pos.id)
                    PaperPositionCard(
                        position: pos,
                        hasJournalEntry: linkedEntry != nil,
                        journalMood: linkedEntry?.mood,
                        onEditStopLoss: nil,
                        onJournal: { activeSheet = .journalForPosition(pos) },
                        onClose: nil
                    )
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
}

// MARK: - Portfolio Lifecycle & Sync Modifier

private struct PortfolioLifecycleModifier: ViewModifier {
    @Environment(PortfolioStore.self) private var portfolio
    @Environment(PsychologyStore.self) private var psychology
    @Environment(TradingCoordinator.self) private var trading

    let onRefreshDiscipline: () -> Void
    let onSyncPositionsIfNeeded: (Bool) -> Void

    func body(content: Content) -> some View {
        let paperObserved = content
            .onAppear {
                onRefreshDiscipline()
                onSyncPositionsIfNeeded(true)
            }
            .onChange(of: portfolio.positions) { _, _ in
                onRefreshDiscipline()
            }
            .onChange(of: psychology.config) { _, _ in
                onRefreshDiscipline()
            }

        paperObserved
            .onChange(of: trading.receipts) { _, _ in
                onRefreshDiscipline()
            }
            .onChange(of: trading.closedOutcomes) { _, _ in
                onRefreshDiscipline()
            }
            .onChange(of: trading.livePositions) { _, _ in
                onRefreshDiscipline()
            }
            .onChange(of: trading.executionMode) { _, _ in
                onRefreshDiscipline()
                onSyncPositionsIfNeeded(false)
            }
    }
}

// MARK: - Control-Layer Section Pill Bar

private struct PortfolioSectionBar: View {
    @Binding var selection: PortfolioView.SectionTab
    var tabs: [PortfolioView.SectionTab] = PortfolioView.SectionTab.allCases
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var sectionNamespace

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            GlassEffectContainer(spacing: Theme.Spacing.sm) {
                HStack(spacing: Theme.Spacing.sm) {
                    ForEach(tabs) { tab in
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
    var hasJournalEntry: Bool = false
    var journalMood: TradingMood? = nil
    var onEditStopLoss: (() -> Void)? = nil
    var onJournal: (() -> Void)? = nil
    let onClose: (() -> Void)?

    private var pnlColor: Color { Theme.change(position.totalPnL) }

    var body: some View {
        SurfaceCard(cornerRadius: Theme.Radius.xl, tint: position.isOpen ? position.side.color : nil, padding: Theme.Spacing.md) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                HStack(spacing: Theme.Spacing.md) {
                    CoinAvatar(base: Symbol.base(of: position.symbol), size: 36)
                    VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                        HStack(spacing: Theme.Spacing.xs) {
                            Text(Symbol.base(of: position.symbol)).font(.subheadline.weight(.bold))
                            Text(position.side.label)
                                .font(.caption2.weight(.heavy))
                                .foregroundStyle(position.side == .long ? .black : .white)
                                .padding(.horizontal, Theme.Spacing.sm)
                                .padding(.vertical, 2)
                                .background(position.side.color, in: .capsule)
                            ExecutionModeBadge(environment: .paper, compact: true)
                            Text(position.timeframe.label)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        HStack(spacing: Theme.Spacing.sm) {
                            Text("\(position.status.label) · \(position.openedAt, style: .relative) ago")
                                .font(.caption2).foregroundStyle(.secondary)
                                .monospacedDigit()
                            if hasJournalEntry && (position.isOpen || onJournal == nil) {
                                linkedMoodBadge
                            }
                        }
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

                if position.isOpen {
                    VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                        Text("Last \(Format.price(position.lastPrice)) · Rem \(Int((position.remainingFraction * 100).rounded()))%")
                            .font(.caption2).foregroundStyle(.secondary).monospacedDigit()

                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: Theme.Spacing.sm) {
                                openActionButtons
                            }
                            VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                                HStack(spacing: Theme.Spacing.sm) {
                                    journalButton(closedStyle: false)
                                    editSLButton
                                }
                                closeButton
                            }
                        }
                    }
                } else if onJournal != nil {
                    HStack(spacing: Theme.Spacing.sm) {
                        if hasJournalEntry {
                            linkedMoodBadge
                        } else {
                            Text("No reflection logged")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        Spacer(minLength: Theme.Spacing.xs)
                        journalButton(closedStyle: true)
                    }
                }
            }
        }
    }

    private var linkedMoodBadge: some View {
        let color = journalMood?.accentColor ?? Theme.violet
        let icon = journalMood?.sfSymbol ?? "book.closed.fill"
        let label = journalMood?.displayName ?? "Journaled"
        return HStack(spacing: 2) {
            Image(systemName: icon)
                .font(.caption2.weight(.bold))
                .accessibilityHidden(true)
            Text(label)
                .font(.caption2.weight(.bold))
        }
        .foregroundStyle(color)
        .padding(.horizontal, Theme.Spacing.sm)
        .padding(.vertical, 2)
        .background(color.opacity(0.15), in: .capsule)
    }

    @ViewBuilder
    private var openActionButtons: some View {
        journalButton(closedStyle: false)
        editSLButton
        Spacer(minLength: 0)
        closeButton
    }

    @ViewBuilder
    private func journalButton(closedStyle: Bool) -> some View {
        if let onJournal {
            Button(action: onJournal) {
                Label(
                    hasJournalEntry ? "Edit Note" : (closedStyle ? "Reflect" : "Journal"),
                    systemImage: hasJournalEntry ? "book.closed.fill" : "square.and.pencil"
                )
                .font(.caption.weight(.semibold))
                .frame(minWidth: 44, minHeight: 44)
            }
            .buttonStyle(.glass)
            .tint(hasJournalEntry ? Theme.violet : nil)
            .accessibilityLabel(
                hasJournalEntry
                    ? "Edit linked journal entry for \(Symbol.base(of: position.symbol))"
                    : "Journal trade for \(Symbol.base(of: position.symbol))"
            )
        }
    }

    @ViewBuilder
    private var editSLButton: some View {
        if let onEditStopLoss {
            Button(action: onEditStopLoss) {
                Label("Edit SL", systemImage: "slider.horizontal.3")
                    .font(.caption.weight(.semibold))
                    .frame(minWidth: 44, minHeight: 44)
            }
            .buttonStyle(.glass)
            .accessibilityLabel("Edit stop-loss for \(Symbol.base(of: position.symbol))")
        }
    }

    @ViewBuilder
    private var closeButton: some View {
        if let onClose {
            Button(role: .destructive, action: onClose) {
                Text("Close")
                    .font(.caption.weight(.semibold))
                    .frame(minWidth: 44, minHeight: 44)
            }
            .buttonStyle(.glass)
            .accessibilityLabel("Close \(Symbol.base(of: position.symbol)) position")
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

// MARK: - Stop-Loss Edit Sheet (Zero Stacked Sheets)

private struct EditStopLossSheet: View {
    let position: PaperPosition

    @Environment(PortfolioStore.self) private var portfolio
    @Environment(PsychologyStore.self) private var psychology
    @Environment(\.dismiss) private var dismiss

    @State private var slText: String
    @State private var validationWarning: String? = nil
    @State private var pendingWidenWarning: String? = nil
    @State private var pendingProposedSL: Double? = nil
    @State private var showWidenConfirm: Bool = false
    @FocusState private var isFieldFocused: Bool

    init(position: PaperPosition) {
        self.position = position
        let decimals = Format.decimals(for: position.activeStopLoss)
        _slText = State(initialValue: String(format: "%.\(decimals)f", position.activeStopLoss))
    }

    private var parsedProposedSL: Double? {
        Format.parseDecimal(slText)
    }

    private var canMoveToBreakeven: Bool {
        switch position.side {
        case .long: return position.lastPrice > position.entryPrice && position.activeStopLoss < position.entryPrice
        case .short: return position.lastPrice < position.entryPrice && position.activeStopLoss > position.entryPrice
        case .neutral: return false
        }
    }

    private var immediateTriggerWarning: String? {
        guard let proposed = parsedProposedSL, proposed > 0 else { return nil }
        switch position.side {
        case .long where proposed >= position.lastPrice:
            return "Proposed SL is at or above current market price and will trigger immediately on the next tick."
        case .short where proposed <= position.lastPrice:
            return "Proposed SL is at or below current market price and will trigger immediately on the next tick."
        default:
            return nil
        }
    }

    private var liveDisciplineWarning: String? {
        let trimmed = slText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return psychology.validateStopLossChange(
                side: position.side,
                entry: position.entryPrice,
                currentSL: position.activeStopLoss,
                proposedSL: nil
            ) ?? DisciplineGuard.validateStopLossChange(
                side: position.side,
                entry: position.entryPrice,
                currentSL: position.activeStopLoss,
                proposedSL: nil
            )
        }
        guard let proposed = parsedProposedSL else { return nil }
        return psychology.validateStopLossChange(
            side: position.side,
            entry: position.entryPrice,
            currentSL: position.activeStopLoss,
            proposedSL: proposed
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Theme.Spacing.md) {
                    contextCard
                    inputCard
                }
                .padding(Theme.Spacing.lg)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(AppBackground())
            .navigationTitle("Edit Stop-Loss")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { isFieldFocused = false }
                        .fontWeight(.semibold)
                }
            }
            .confirmationDialog(
                "Stop-Loss Discipline Warning",
                isPresented: $showWidenConfirm,
                titleVisibility: .visible
            ) {
                Button("Widen Stop-Loss Anyway", role: .destructive) {
                    if let proposed = pendingProposedSL {
                        applyStopLoss(proposed, violatedDiscipline: true)
                    }
                }
                Button("Keep Current SL", role: .cancel) {
                    pendingProposedSL = nil
                    pendingWidenWarning = nil
                }
            } message: {
                Text(pendingWidenWarning ?? "Widening your stop-loss violates your planned risk.")
            }
        }
    }

    private var contextCard: some View {
        SurfaceCard(cornerRadius: Theme.Radius.xl, tint: position.side.color, padding: Theme.Spacing.md) {
            VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                HStack(spacing: Theme.Spacing.sm) {
                    CoinAvatar(base: Symbol.base(of: position.symbol), size: 32)
                    Text("\(Symbol.base(of: position.symbol))/USDT")
                        .font(.subheadline.weight(.bold))
                    Text(position.side.label)
                        .font(.caption2.weight(.heavy))
                        .foregroundStyle(position.side == .long ? .black : .white)
                        .padding(.horizontal, Theme.Spacing.sm)
                        .padding(.vertical, 2)
                        .background(position.side.color, in: .capsule)
                    Spacer()
                }

                HStack(spacing: Theme.Spacing.md) {
                    priceReadout("Entry", position.entryPrice, Theme.cyan)
                    Spacer(minLength: 0)
                    priceReadout("Last", position.lastPrice, .primary)
                    Spacer(minLength: 0)
                    priceReadout("Current SL", position.activeStopLoss, Theme.down)
                }
            }
        }
    }

    private var inputCard: some View {
        SurfaceCard(cornerRadius: Theme.Radius.xl, padding: Theme.Spacing.lg) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    Text("New Stop-Loss Price")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)

                    TextField(
                        Format.price(position.activeStopLoss),
                        text: Binding(
                            get: { slText },
                            set: { newValue in
                                slText = newValue
                                if !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    validationWarning = nil
                                }
                            }
                        )
                    )
                    .keyboardType(.decimalPad)
                    .submitLabel(.done)
                    .font(.body.monospacedDigit())
                    .focused($isFieldFocused)
                    .padding(.horizontal, Theme.Spacing.md)
                    .frame(minHeight: 44)
                    .background(
                        Theme.surfaceElevated,
                        in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                    )
                    .accessibilityLabel("New Stop-Loss Price")
                }

                if let warning = validationWarning ?? liveDisciplineWarning {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(Theme.amber)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let triggerWarn = immediateTriggerWarning {
                    Label(triggerWarn, systemImage: "bolt.trianglebadge.exclamationmark.fill")
                        .font(.caption)
                        .foregroundStyle(Theme.down)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: Theme.Spacing.sm) {
                    if canMoveToBreakeven {
                        Button {
                            let d = Format.decimals(for: position.entryPrice)
                            slText = String(format: "%.\(d)f", position.entryPrice)
                            validationWarning = nil
                        } label: {
                            Label("Move to Breakeven", systemImage: "equal.circle.fill")
                                .font(.caption.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.glass)
                    }

                    Button(role: .destructive) {
                        slText = ""
                        let guardMsg = psychology.validateStopLossChange(
                            side: position.side,
                            entry: position.entryPrice,
                            currentSL: position.activeStopLoss,
                            proposedSL: nil
                        ) ?? DisciplineGuard.validateStopLossChange(
                            side: position.side,
                            entry: position.entryPrice,
                            currentSL: position.activeStopLoss,
                            proposedSL: nil
                        )
                        validationWarning = guardMsg ?? "Removing your stop-loss exposes this trade to uncapped downside risk."
                    } label: {
                        Label("Remove Stop-Loss", systemImage: "shield.slash")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.glass)
                }

                Button {
                    attemptSaveStopLoss()
                } label: {
                    Label("Update Stop-Loss", systemImage: "checkmark.shield.fill")
                        .font(.subheadline.weight(.bold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.glassProminent)
                .tint(Theme.accent)
            }
        }
    }

    private func priceReadout(_ title: String, _ price: Double, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(Format.price(price))
                .font(.caption.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(color)
        }
        .accessibilityElement(children: .combine)
    }

    private func attemptSaveStopLoss() {
        let trimmed = slText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            let msg = psychology.validateStopLossChange(
                side: position.side,
                entry: position.entryPrice,
                currentSL: position.activeStopLoss,
                proposedSL: nil
            ) ?? DisciplineGuard.validateStopLossChange(
                side: position.side,
                entry: position.entryPrice,
                currentSL: position.activeStopLoss,
                proposedSL: nil
            )
            validationWarning = msg ?? "A positive stop-loss price is mandatory for paper positions."
            return
        }

        guard let proposed = parsedProposedSL, proposed > 0 else {
            validationWarning = DisciplineGuard.validateStopLossChange(
                side: position.side,
                entry: position.entryPrice,
                currentSL: position.activeStopLoss,
                proposedSL: -1
            ) ?? "Stop-loss must be a valid positive price."
            return
        }

        if let warning = psychology.validateStopLossChange(
            side: position.side,
            entry: position.entryPrice,
            currentSL: position.activeStopLoss,
            proposedSL: proposed
        ) {
            pendingProposedSL = proposed
            pendingWidenWarning = warning
            showWidenConfirm = true
        } else {
            applyStopLoss(proposed, violatedDiscipline: false)
        }
    }

    private func applyStopLoss(_ newStopLoss: Double, violatedDiscipline: Bool) {
        if portfolio.updateStopLoss(positionID: position.id, newStopLoss: newStopLoss), violatedDiscipline {
            if var linked = psychology.entry(forPositionID: position.id) {
                linked.slDisciplineFollowed = false
                linked.updatedAt = Date()
                psychology.saveEntry(linked)
            }
        }
        dismiss()
    }
}

#Preview("Portfolio") {
    let ud = UserDefaults(suiteName: "preview.portfolio") ?? .standard
    let settings = AppSettings(defaults: ud)
    let market = MarketDataService(settings: settings)
    let watchlist = WatchlistStore(market: market, settings: settings)
    let council = CouncilRunner(market: market, settings: settings)
    let portfolio = PortfolioStore(settings: settings)
    let backtest = BacktestStore(market: market, settings: settings)
    let keyStore = InMemorySecretStore()
    let psychology = PsychologyStore(settings: settings, secretStore: keyStore, defaults: ud)
    let trading = TradingCoordinator(settings: settings, secretStore: keyStore, defaults: ud)
    let dispatcher = AutoTradeSignalDispatcher()
    let router = AppRouter()
    let alerts = AlertService(settings: settings, secretStore: keyStore)
    PortfolioView()
        .environment(settings)
        .environment(market)
        .environment(watchlist)
        .environment(council)
        .environment(portfolio)
        .environment(backtest)
        .environment(psychology)
        .environment(trading)
        .environment(dispatcher)
        .environment(router)
        .environment(alerts)
        .preferredColorScheme(.dark)
}
