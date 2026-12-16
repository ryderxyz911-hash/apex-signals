import SwiftUI
import Charts

/// Real Phase 2 Portfolio tab: paper account balance, equity curve, open & closed paper trades,
/// per-expert leaderboard filterable by coin/TF, and signal history.
struct PortfolioView: View {
    @Environment(PortfolioStore.self) private var portfolio
    @Environment(AppSettings.self) private var settings

    enum SectionTab: String, CaseIterable, Identifiable {
        case positions = "Positions"
        case leaderboard = "Leaderboard"
        case signals = "Signals"
        var id: String { rawValue }
    }

    @State private var activeTab: SectionTab = .positions
    @State private var filterSymbol: String? = nil
    @State private var filterTimeframe: Timeframe? = nil
    @State private var showResetConfirm = false

    private var stats: PortfolioStats { portfolio.stats }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    accountHeroCard
                    kpiGrid
                    if stats.equityCurve.count > 1 {
                        equityCurveCard
                    }

                    Picker("View", selection: $activeTab) {
                        ForEach(SectionTab.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)

                    switch activeTab {
                    case .positions:
                        positionsSection
                    case .leaderboard:
                        leaderboardSection
                    case .signals:
                        signalsSection
                    }

                    roadmapFooter
                }
                .padding(.horizontal)
                .padding(.bottom, 24)
            }
            .background(AppBackground())
            .navigationTitle("Portfolio")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button(role: .destructive) {
                            showResetConfirm = true
                        } label: {
                            Label("Reset paper account", systemImage: "arrow.counterclockwise")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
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
                ChartScreen(symbol: route.symbol, timeframe: settings.defaultTimeframe, market: settings.marketType)
            }
        }
    }

    // MARK: - Hero Balance Card

    private var accountHeroCard: some View {
        let pnlColor = Theme.change(stats.totalPnL)
        return GlassCard(cornerRadius: 26, tint: stats.totalPnL == 0 ? nil : pnlColor, padding: 18) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    HStack(spacing: 6) {
                        Text("Paper account").font(.headline)
                        Text(settings.autoPaperTrade ? "AUTO" : "MANUAL")
                            .font(.caption2.weight(.heavy))
                            .foregroundStyle(settings.autoPaperTrade ? Theme.up : Theme.amber)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background((settings.autoPaperTrade ? Theme.up : Theme.amber).opacity(0.18), in: .capsule)
                    }
                    Spacer()
                    Text("\(stats.openCount) open · \(stats.closedCount) closed")
                        .font(.caption).foregroundStyle(.secondary)
                }

                HStack(alignment: .firstTextBaseline) {
                    Text("$" + Format.price(stats.equity))
                        .font(.system(size: 36, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText(value: stats.equity))
                        .animation(.snappy, value: stats.equity)
                    Spacer()
                    ChangePill(percent: stats.totalPnLPercent)
                }

                HStack(spacing: 16) {
                    subStat("Net P&L", (stats.totalPnL >= 0 ? "+$" : "-$") + Format.price(abs(stats.totalPnL)), pnlColor)
                    subStat("Realized", "$" + Format.price(stats.realizedBalance), .primary)
                    subStat("Risk / Trade", String(format: "%.1f%%", settings.paperRiskPercent), Theme.cyan)
                }
            }
        }
    }

    private func subStat(_ title: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.caption.weight(.bold)).foregroundStyle(color).monospacedDigit()
        }
    }

    // MARK: - KPI Grid

    private var kpiGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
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
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: icon).foregroundStyle(color)
                Spacer()
                Text(title).font(.caption2).foregroundStyle(.secondary)
            }
            Text(value).font(.title3.weight(.bold)).monospacedDigit()
            Text(subtitle).font(.caption2).foregroundStyle(.tertiary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
    }

    // MARK: - Equity Curve

    private var equityCurveCard: some View {
        let curve = stats.equityCurve
        let lo = (curve.map(\.equity).min() ?? stats.startingBalance) * 0.998
        let hi = (curve.map(\.equity).max() ?? stats.startingBalance) * 1.002
        let color = stats.equity >= stats.startingBalance ? Theme.up : Theme.down

        return GlassCard(cornerRadius: 24, padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                SectionHeader(title: "Equity curve", icon: "waveform.path.ecg", trailing: "\(curve.count - 1) pts")
                Chart {
                    RuleMark(y: .value("Start", stats.startingBalance))
                        .foregroundStyle(Color.secondary.opacity(0.35))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    ForEach(curve) { pt in
                        AreaMark(x: .value("Trade", pt.id),
                                 yStart: .value("Base", lo),
                                 yEnd: .value("Equity", pt.equity))
                            .foregroundStyle(LinearGradient(colors: [color.opacity(0.32), color.opacity(0.0)],
                                                            startPoint: .top, endPoint: .bottom))
                            .interpolationMethod(.catmullRom)
                        LineMark(x: .value("Trade", pt.id), y: .value("Equity", pt.equity))
                            .foregroundStyle(color)
                            .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round))
                            .interpolationMethod(.catmullRom)
                    }
                }
                .chartXAxis(.hidden)
                .chartYScale(domain: lo...(hi > lo ? hi : lo + 1))
                .chartYAxis {
                    AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
                        AxisGridLine().foregroundStyle(Color.secondary.opacity(0.12))
                        AxisValueLabel {
                            if let v = value.as(Double.self) {
                                Text("$" + Format.compact(v)).font(.system(size: 9)).monospacedDigit()
                            }
                        }
                    }
                }
                .frame(height: 120)
            }
        }
    }

    // MARK: - Positions Tab

    @ViewBuilder
    private var positionsSection: some View {
        if portfolio.openPositions.isEmpty && portfolio.closedPositions.isEmpty {
            GlassCard(cornerRadius: 22, padding: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Waiting for your first paper trade", systemImage: "tray")
                        .font(.subheadline.weight(.semibold))
                    Text("Open any chart or tap the Council tab. Qualifying Quant Council signals automatically open a paper position and track TP1–TP3 or SL live.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        } else {
            if !portfolio.openPositions.isEmpty {
                SectionHeader(title: "Open positions", icon: "flame.fill", trailing: "\(portfolio.openPositions.count)")
                    .padding(.horizontal, 4)
                ForEach(portfolio.openPositions) { pos in
                    PaperPositionCard(position: pos) {
                        portfolio.closePosition(id: pos.id)
                    }
                }
            }

            if !portfolio.closedPositions.isEmpty {
                SectionHeader(title: "Closed history", icon: "checkmark.seal.fill", trailing: "\(portfolio.closedPositions.count)")
                    .padding(.horizontal, 4)
                    .padding(.top, 4)
                ForEach(portfolio.closedPositions.prefix(30)) { pos in
                    PaperPositionCard(position: pos, onClose: nil)
                }
            }
        }
    }

    // MARK: - Per-Expert Leaderboard Tab

    private var leaderboardSection: some View {
        let entries = portfolio.leaderboard(symbol: filterSymbol, timeframe: filterTimeframe)
        return VStack(spacing: 10) {
            // Coin & Timeframe filter bar
            HStack(spacing: 8) {
                Menu {
                    Button("All Coins") { filterSymbol = nil }
                    ForEach(portfolio.trackedSymbols, id: \.self) { sym in
                        Button(Symbol.base(of: sym)) { filterSymbol = sym }
                    }
                } label: {
                    Label(filterSymbol.map { Symbol.base(of: $0) } ?? "All Coins", systemImage: "bitcoinsign.circle")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10).padding(.vertical, 6)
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
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .glassEffect(.regular.interactive(), in: .capsule)
                }

                Spacer()
                Text("Rolling 50").font(.caption2).foregroundStyle(.secondary)
            }

            ForEach(Array(entries.enumerated()), id: \.element.id) { idx, entry in
                LeaderboardRow(rank: idx + 1, entry: entry, adaptiveEnabled: settings.useAdaptiveWeights)
            }
        }
    }

    // MARK: - Signals History Tab

    @ViewBuilder
    private var signalsSection: some View {
        if portfolio.signalHistory.isEmpty {
            GlassCard(cornerRadius: 22, padding: 18) {
                Text("No signals logged yet. Open any coin chart or the Expert Council tab to evaluate pairs.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } else {
            ForEach(portfolio.signalHistory.prefix(40)) { sig in
                NavigationLink(value: ChartRoute(symbol: sig.symbol)) {
                    HStack(spacing: 12) {
                        CoinAvatar(base: Symbol.base(of: sig.symbol), size: 34)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(Symbol.base(of: sig.symbol)).font(.subheadline.weight(.bold))
                                Text(sig.timeframe.label)
                                    .font(.caption2.weight(.bold))
                                    .padding(.horizontal, 5).padding(.vertical, 2)
                                    .background(Color.primary.opacity(0.08), in: .capsule)
                                Text(sig.market.shortLabel).font(.caption2).foregroundStyle(.secondary)
                            }
                            Text(sig.summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        VStack(alignment: .trailing, spacing: 4) {
                            SignalBadgePill(signal: sig, compact: true)
                            Text(sig.timestamp, style: .relative)
                                .font(.caption2).foregroundStyle(.tertiary)
                        }
                    }
                    .padding(12)
                    .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 18))
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Upcoming Phases Footer

    private var roadmapFooter: some View {
        VStack(spacing: 10) {
            roadmapCard("Backtester", "Replay the council over months of history before trusting a setup.", "clock.arrow.circlepath", 3)
            roadmapCard("Trade journal & discipline guard", "Mood/thesis logging, weekly AI review, daily loss limit & tilt lock.", "lock.shield.fill", 4)
        }
        .padding(.top, 6)
    }

    private func roadmapCard(_ title: String, _ text: String, _ icon: String, _ phase: Int) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.title3).foregroundStyle(Theme.violet)
                .frame(width: 36, height: 36)
                .glassEffect(.regular.tint(Theme.violet.opacity(0.28)), in: .circle)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(title).font(.subheadline.weight(.semibold))
                    Spacer()
                    PhaseBadge(phase: phase)
                }
                Text(text).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
    }
}

// MARK: - Paper Position Card

struct PaperPositionCard: View {
    let position: PaperPosition
    let onClose: (() -> Void)?

    private var pnlColor: Color { Theme.change(position.totalPnL) }

    var body: some View {
        GlassCard(cornerRadius: 22, tint: position.isOpen ? position.side.color : nil, padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    CoinAvatar(base: Symbol.base(of: position.symbol), size: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(Symbol.base(of: position.symbol)).font(.subheadline.weight(.bold))
                            Text(position.side.label)
                                .font(.caption2.weight(.heavy))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(position.side.color, in: .capsule)
                            Text(position.timeframe.label)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        Text("\(position.status.label) · \(position.openedAt, style: .relative) ago")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text((position.totalPnL >= 0 ? "+$" : "-$") + Format.price(abs(position.totalPnL)))
                            .font(.subheadline.weight(.bold)).monospacedDigit()
                            .foregroundStyle(pnlColor)
                        Text(String(format: "%+.2fR", position.rMultiple))
                            .font(.caption2.weight(.semibold)).monospacedDigit()
                            .foregroundStyle(pnlColor.opacity(0.85))
                    }
                }

                // Target progress pills
                HStack(spacing: 6) {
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
                        Button("Close", role: .destructive, action: onClose)
                            .buttonStyle(.glass)
                            .controlSize(.mini)
                    }
                }
            }
        }
    }

    private func levelPill(_ label: String, _ price: Double, _ color: Color, hit: Bool) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 2) {
                if hit { Image(systemName: "checkmark").font(.system(size: 7, weight: .black)) }
                Text(label).font(.system(size: 9, weight: .bold))
            }
            .foregroundStyle(hit ? .black : color)
            Text(Format.price(price))
                .font(.system(size: 9.5, weight: .semibold)).monospacedDigit()
                .foregroundStyle(hit ? .black : .primary)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(hit ? color : color.opacity(0.12), in: .rect(cornerRadius: 8))
    }
}

// MARK: - Expert Leaderboard Row

struct LeaderboardRow: View {
    let rank: Int
    let entry: ExpertLeaderboardEntry
    let adaptiveEnabled: Bool

    var body: some View {
        HStack(spacing: 12) {
            Text("#\(rank)")
                .font(.caption.weight(.heavy)).monospacedDigit()
                .foregroundStyle(rank == 1 && entry.sampleCount > 0 ? Theme.amber : .secondary)
                .frame(width: 24)

            Image(systemName: entry.expert.icon)
                .font(.subheadline)
                .foregroundStyle(entry.expert.aiOnly ? Theme.violet : Theme.accent)
                .frame(width: 34, height: 34)
                .glassEffect(.regular.tint((entry.expert.aiOnly ? Theme.violet : Theme.accent).opacity(0.25)), in: .circle)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(entry.expert.name).font(.subheadline.weight(.semibold))
                    if entry.expert.aiOnly {
                        Text("AI").font(.caption2.weight(.heavy)).foregroundStyle(Theme.violet)
                    }
                }
                HStack(spacing: 8) {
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

            VStack(alignment: .trailing, spacing: 3) {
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
        }
        .padding(12)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
    }
}
