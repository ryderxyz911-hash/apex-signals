import SwiftUI
import Charts

/// Historical Backtester section inside PortfolioView.
/// Configures and replays the on-device Quant Council bar-by-bar with realistic SL-first intrabar fills,
/// partial TP1-TP3 scaling, fees, and slippage.
struct BacktestView: View {
    @Environment(BacktestStore.self) private var backtestStore
    @Environment(AppSettings.self) private var settings
    @Environment(WatchlistStore.self) private var watchlist
    @Environment(PortfolioStore.self) private var portfolio
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var selectedSymbol: String = "BTCUSDT"
    @State private var customSymbolInput: String = ""
    @State private var customSymbolError: String? = nil
    @State private var selectedMarket: MarketType = .futures
    @State private var selectedTimeframe: Timeframe = .h1
    @State private var selectedLookback: BacktestLookback = .days30
    @State private var showAdvanced: Bool = false
    @State private var feeBps: Double = 4.0
    @State private var slippageBps: Double = 5.0
    @State private var riskPercent: Double = 1.0
    @State private var maxLeverage: Double = 5.0
    @State private var minConfidence: Double = 45.0
    @State private var showAllTrades: Bool = false
    @State private var didSyncDefaults: Bool = false

    private static let fallbackSymbols = [
        "BTCUSDT", "ETHUSDT", "SOLUSDT", "BNBUSDT",
        "XRPUSDT", "DOGEUSDT", "AVAXUSDT", "LINKUSDT"
    ]

    private var symbolChoices: [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        let merged = watchlist.symbols + Self.fallbackSymbols + [selectedSymbol]
        for sym in merged {
            if seen.insert(sym).inserted {
                ordered.append(sym)
            }
        }
        return ordered
    }

    var body: some View {
        VStack(spacing: Theme.Spacing.md) {
            BacktestConfigPanel(
                selectedSymbol: $selectedSymbol,
                customSymbolInput: $customSymbolInput,
                customSymbolError: customSymbolError,
                selectedMarket: $selectedMarket,
                selectedTimeframe: $selectedTimeframe,
                selectedLookback: $selectedLookback,
                showAdvanced: $showAdvanced,
                feeBps: $feeBps,
                slippageBps: $slippageBps,
                riskPercent: $riskPercent,
                maxLeverage: $maxLeverage,
                minConfidence: $minConfidence,
                symbolChoices: symbolChoices,
                isRunning: backtestStore.isRunning,
                onApplyCustomSymbol: applyCustomSymbol,
                onRun: runBacktest,
                onCancel: { backtestStore.cancel() }
            )

            if backtestStore.isRunning {
                BacktestProgressView(
                    progress: backtestStore.progress,
                    statusMessage: backtestStore.statusMessage,
                    fetchedCount: backtestStore.fetchedCandleCount,
                    onCancel: { backtestStore.cancel() }
                )
            } else if let err = backtestStore.lastError {
                ErrorBanner(message: err, retry: runBacktest)
            } else if backtestStore.phase == .cancelled && backtestStore.lastResult == nil {
                SurfaceCard(cornerRadius: Theme.Radius.xl, tint: Theme.amber, padding: Theme.Spacing.md) {
                    HStack(spacing: Theme.Spacing.md) {
                        Image(systemName: "stop.circle.fill")
                            .foregroundStyle(Theme.amber)
                            .accessibilityHidden(true)
                        Text("Backtest cancelled before completion. Adjust settings or tap Run Backtest to try again.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if let result = backtestStore.lastResult {
                BacktestResultsSummary(
                    result: result,
                    onClear: { backtestStore.clear() }
                )

                if result.equityCurve.count > 1 {
                    BacktestEquityChartView(
                        curve: result.equityCurve,
                        startingBalance: result.config.startingBalance,
                        finalEquity: result.finalEquity
                    )
                }

                BacktestExpertAccuracyView(stats: result.perExpertAccuracy)

                BacktestTradesSection(
                    trades: result.trades,
                    showAll: $showAllTrades
                )
            } else if !backtestStore.isRunning && backtestStore.lastError == nil && backtestStore.phase != .cancelled {
                BacktestIdleEmptyView(
                    symbol: selectedSymbol,
                    market: selectedMarket,
                    timeframe: selectedTimeframe,
                    lookback: selectedLookback
                )
            }
        }
        .onAppear {
            guard !didSyncDefaults else { return }
            didSyncDefaults = true
            if let prev = backtestStore.lastConfig {
                selectedSymbol = prev.symbol
                selectedMarket = prev.market
                selectedTimeframe = prev.timeframe
                feeBps = prev.feeBps
                slippageBps = prev.slippageBps
                riskPercent = prev.riskPercent
                maxLeverage = prev.maxLeverage
                minConfidence = prev.minConfidence
            } else {
                selectedSymbol = watchlist.symbols.first ?? "BTCUSDT"
                selectedMarket = settings.marketType
                selectedTimeframe = settings.defaultTimeframe
                riskPercent = settings.paperRiskPercent
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: backtestStore.phase)
    }

    private func applyCustomSymbol() {
        let cleaned = customSymbolInput
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
            .replacingOccurrences(of: "/", with: "")
            .replacingOccurrences(of: "-", with: "")
        guard !cleaned.isEmpty else {
            customSymbolError = "Enter a coin symbol (e.g. ARB or ARBUSDT)."
            return
        }
        let candidate = cleaned.hasSuffix("USDT") ? cleaned : "\(cleaned)USDT"
        guard Symbol.isTradable(candidate) else {
            customSymbolError = "Enter a valid tradable coin (e.g. ARB or ARBUSDT)."
            return
        }
        customSymbolError = nil
        selectedSymbol = candidate
        customSymbolInput = ""
    }

    private func runBacktest() {
        let weights = portfolio.effectiveWeights(symbol: selectedSymbol, timeframe: selectedTimeframe)
        let config = backtestStore.makeConfig(
            symbol: selectedSymbol,
            market: selectedMarket,
            timeframe: selectedTimeframe,
            startingBalance: settings.paperStartingBalance,
            riskPercent: riskPercent,
            maxLeverage: maxLeverage,
            feeBps: feeBps,
            slippageBps: slippageBps,
            minConfidence: minConfidence,
            warmupBars: 200,
            weights: weights
        )
        showAllTrades = false
        backtestStore.start(config: config, lookback: selectedLookback)
    }
}

// MARK: - Config Panel (Control-Layer Lookback Bar + Solid Content-Layer Form Card)

private struct BacktestConfigPanel: View {
    @Binding var selectedSymbol: String
    @Binding var customSymbolInput: String
    let customSymbolError: String?
    @Binding var selectedMarket: MarketType
    @Binding var selectedTimeframe: Timeframe
    @Binding var selectedLookback: BacktestLookback
    @Binding var showAdvanced: Bool
    @Binding var feeBps: Double
    @Binding var slippageBps: Double
    @Binding var riskPercent: Double
    @Binding var maxLeverage: Double
    @Binding var minConfidence: Double
    let symbolChoices: [String]
    let isRunning: Bool
    let onApplyCustomSymbol: () -> Void
    let onRun: () -> Void
    let onCancel: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var lookbackNamespace

    private var estimatedBars: Int {
        selectedLookback.targetCandleCount(for: selectedTimeframe)
    }

    var body: some View {
        VStack(spacing: Theme.Spacing.sm) {
            ScrollView(.horizontal, showsIndicators: false) {
                GlassEffectContainer(spacing: Theme.Spacing.sm) {
                    HStack(spacing: Theme.Spacing.sm) {
                        ForEach(BacktestLookback.allCases) { lb in
                            Button {
                                if reduceMotion {
                                    selectedLookback = lb
                                } else {
                                    withAnimation(.snappy(duration: 0.22)) { selectedLookback = lb }
                                }
                            } label: {
                                Text(lb.label)
                                    .font(.footnote.weight(.bold))
                                    .monospacedDigit()
                            }
                            .buttonStyle(GlassChipStyle(selected: lb == selectedLookback))
                            .glassEffectID(lb, in: lookbackNamespace)
                            .accessibilityLabel("Lookback \(lb.rawValue) days")
                        }
                    }
                    .padding(.horizontal, Theme.Spacing.xs)
                }
            }
            .scrollClipDisabled()

            SurfaceCard(cornerRadius: Theme.Radius.card, padding: Theme.Spacing.lg) {
                VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                    HStack {
                        Text("Historical backtest")
                            .font(.headline)
                        Spacer()
                        Text("\(estimatedBars) bars")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }

                    HStack(spacing: Theme.Spacing.sm) {
                        Menu {
                            ForEach(symbolChoices, id: \.self) { sym in
                                Button {
                                    selectedSymbol = sym
                                } label: {
                                    Text("\(Symbol.base(of: sym))/USDT")
                                }
                            }
                        } label: {
                            HStack(spacing: Theme.Spacing.sm) {
                                CoinAvatar(base: Symbol.base(of: selectedSymbol), size: 24)
                                Text("\(Symbol.base(of: selectedSymbol))/USDT")
                                    .font(.subheadline.weight(.bold))
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .frame(minHeight: 44)
                        }
                        .buttonStyle(.glass)
                        .accessibilityLabel("Select coin, currently \(Symbol.base(of: selectedSymbol))")

                        Spacer(minLength: Theme.Spacing.xs)

                        Picker("Market", selection: $selectedMarket) {
                            ForEach(MarketType.allCases) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .fixedSize()
                    }

                    HStack(spacing: Theme.Spacing.md) {
                        Text("Timeframe")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Menu {
                            ForEach(Timeframe.chartChoices) { tf in
                                Button(tf.label) { selectedTimeframe = tf }
                            }
                        } label: {
                            HStack(spacing: Theme.Spacing.xs) {
                                Image(systemName: "clock")
                                    .font(.caption)
                                Text(selectedTimeframe.label)
                                    .font(.subheadline.weight(.bold))
                                    .monospacedDigit()
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(minWidth: 72, minHeight: 44)
                        }
                        .buttonStyle(.glass)
                        .accessibilityLabel("Timeframe \(selectedTimeframe.label)")
                    }

                    VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                        Text("Custom pair")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        HStack(spacing: Theme.Spacing.sm) {
                            TextField("e.g. ARB or SUIUSDT", text: $customSymbolInput)
                                .textInputAutocapitalization(.characters)
                                .autocorrectionDisabled()
                                .submitLabel(.done)
                                .onSubmit(onApplyCustomSymbol)
                                .padding(.horizontal, Theme.Spacing.md)
                                .frame(minHeight: 44)
                                .background(Theme.surfaceElevated, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
                                .accessibilityLabel("Custom trading pair")

                            Button(action: onApplyCustomSymbol) {
                                Text("Use")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(minWidth: 44, minHeight: 44)
                            }
                            .buttonStyle(.glass)
                        }
                        if let customSymbolError {
                            Label(customSymbolError, systemImage: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(Theme.down)
                        }
                    }

                    DisclosureGroup("Fees, Slippage & Risk", isExpanded: $showAdvanced) {
                        VStack(spacing: Theme.Spacing.sm) {
                            Stepper(value: $feeBps, in: 0...50, step: 1) {
                                LabeledContent("Fee") {
                                    Text("\(Int(feeBps)) bps").monospacedDigit().foregroundStyle(.secondary)
                                }
                            }
                            Stepper(value: $slippageBps, in: 0...50, step: 1) {
                                LabeledContent("Slippage") {
                                    Text("\(Int(slippageBps)) bps").monospacedDigit().foregroundStyle(.secondary)
                                }
                            }
                            Stepper(value: $riskPercent, in: 0.25...5.0, step: 0.25) {
                                LabeledContent("Risk / Trade") {
                                    Text(String(format: "%.2f%%", riskPercent)).monospacedDigit().foregroundStyle(.secondary)
                                }
                            }
                            Stepper(value: $maxLeverage, in: 1...20, step: 1) {
                                LabeledContent("Max Leverage") {
                                    Text(String(format: "%.0f×", maxLeverage)).monospacedDigit().foregroundStyle(.secondary)
                                }
                            }
                            Stepper(value: $minConfidence, in: 20...85, step: 5) {
                                LabeledContent("Min Confidence") {
                                    Text("\(Int(minConfidence))%").monospacedDigit().foregroundStyle(.secondary)
                                }
                            }
                        }
                        .font(.subheadline)
                        .padding(.top, Theme.Spacing.sm)
                    }
                    .tint(Theme.cyan)

                    if isRunning {
                        Button(action: onCancel) {
                            Label("Cancel Backtest", systemImage: "stop.fill")
                                .font(.subheadline.weight(.bold))
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.glass)
                        .tint(Theme.amber)
                    } else {
                        Button(action: onRun) {
                            Label("Run Backtest", systemImage: "play.fill")
                                .font(.subheadline.weight(.bold))
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.glassProminent)
                        .tint(Theme.accent)
                    }
                }
            }
        }
    }
}

// MARK: - Progress, Summary, Chart, Expert Accuracy & Trade Rows (Content Layer)

private struct BacktestProgressView: View {
    let progress: Double
    let statusMessage: String?
    let fetchedCount: Int
    let onCancel: () -> Void

    private var clampedProgress: Double { min(1.0, max(0.0, progress)) }

    var body: some View {
        SurfaceCard(cornerRadius: Theme.Radius.xl, tint: Theme.cyan, padding: Theme.Spacing.lg) {
            VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                HStack {
                    Text(statusMessage ?? "Running backtest…")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("\(Int((clampedProgress * 100).rounded()))%")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Theme.cyan)
                        .monospacedDigit()
                }
                ProgressView(value: clampedProgress)
                    .tint(Theme.cyan)
                HStack {
                    if fetchedCount > 0 {
                        Text("\(fetchedCount) candles loaded")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    } else {
                        Text("Paginating historical candles from exchange…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(action: onCancel) {
                        Text("Cancel")
                            .font(.caption.weight(.semibold))
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .buttonStyle(.glass)
                }
            }
        }
    }
}

private struct BacktestResultsSummary: View {
    let result: BacktestResult
    let onClear: () -> Void

    private var decisiveTrades: Int { result.wins + result.losses }

    private var winRateText: String {
        decisiveTrades > 0 ? String(format: "%.1f%%", result.winRatePercent) : "—"
    }

    private var profitFactorText: String {
        if let pf = result.profitFactor {
            return pf >= 99.9 ? "∞" : String(format: "%.2f", pf)
        }
        return (result.wins > 0 && result.losses == 0) ? "∞" : "—"
    }

    private var profitFactorSubtitle: String {
        if result.totalTrades == 0 { return "No trades" }
        if result.losses == 0 && result.wins > 0 { return "Zero losses" }
        return "Gross win / loss"
    }

    private var netPnLText: String {
        (result.netPnL >= 0 ? "+$" : "-$") + Format.price(abs(result.netPnL))
    }

    private var expectancySubtitle: String {
        guard result.totalTrades > 0 else { return "No trades" }
        let prefix = result.expectancyUSD >= 0 ? "+$" : "-$"
        return prefix + Format.price(abs(result.expectancyUSD)) + " / trade"
    }

    var body: some View {
        VStack(spacing: Theme.Spacing.md) {
            SurfaceCard(
                cornerRadius: Theme.Radius.card,
                tint: result.totalTrades > 0 ? Theme.change(result.netPnL) : nil,
                padding: Theme.Spacing.lg
            ) {
                VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                    HStack {
                        Text("\(Symbol.base(of: result.config.symbol)) · \(result.config.market.shortLabel) · \(result.config.timeframe.label)")
                            .font(.subheadline.weight(.bold))
                        Spacer()
                        Button(action: onClear) {
                            Text("Clear")
                                .font(.caption.weight(.semibold))
                                .frame(minWidth: 44, minHeight: 44)
                        }
                        .buttonStyle(.glass)
                        .accessibilityLabel("Clear backtest results")
                    }

                    HStack(alignment: .firstTextBaseline) {
                        Text(netPnLText)
                            .font(.title.weight(.bold))
                            .foregroundStyle(result.totalTrades > 0 ? Theme.change(result.netPnL) : .primary)
                            .monospacedDigit()
                        Spacer()
                        ChangePill(percent: result.netPnLPercent)
                    }

                    Text("Final equity \((result.finalEquity < 0 ? "-$" : "$") + Format.price(abs(result.finalEquity))) · Start \((result.config.startingBalance < 0 ? "-$" : "$") + Format.price(abs(result.config.startingBalance)))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: Theme.Spacing.md),
                    GridItem(.flexible(), spacing: Theme.Spacing.md)
                ],
                spacing: Theme.Spacing.md
            ) {
                kpiTile(
                    title: "Win rate",
                    value: winRateText,
                    subtitle: "\(result.wins)W · \(result.losses)L\(result.breakevens > 0 ? " · \(result.breakevens)BE" : "")",
                    icon: "target",
                    color: decisiveTrades > 0 ? (result.winRatePercent >= 50 ? Theme.up : Theme.down) : .secondary
                )
                kpiTile(
                    title: "Profit factor",
                    value: profitFactorText,
                    subtitle: profitFactorSubtitle,
                    icon: "chart.line.uptrend.xyaxis",
                    color: (result.profitFactor ?? (result.wins > 0 && result.losses == 0 ? 2.0 : 0.0)) >= 1.2 ? Theme.up : Theme.amber
                )
                kpiTile(
                    title: "Max drawdown",
                    value: String(format: "%.2f%%", result.maxDrawdownPercent),
                    subtitle: "Peak-to-trough",
                    icon: "arrow.down.right",
                    color: result.maxDrawdownPercent > 15 ? Theme.down : Theme.cyan
                )
                kpiTile(
                    title: "Expectancy",
                    value: result.totalTrades > 0 ? String(format: "%+.2fR", result.expectancyR) : "—",
                    subtitle: expectancySubtitle,
                    icon: "bolt.fill",
                    color: result.expectancyR >= 0 ? Theme.up : Theme.down
                )
                kpiTile(
                    title: "Sharpe-like",
                    value: result.sharpeLikeRatio.map { String(format: "%.2f", $0) } ?? "—",
                    subtitle: result.totalTrades < 2 ? "Need ≥ 2 trades" : "Risk-adjusted",
                    icon: "waveform.path.ecg",
                    color: (result.sharpeLikeRatio ?? 0) >= 1.0 ? Theme.up : Theme.cyan
                )
                kpiTile(
                    title: "Trades & Fees",
                    value: "\(result.totalTrades)",
                    subtitle: "Fees $\(Format.price(result.totalFeesUSD))",
                    icon: "list.number",
                    color: Theme.violet
                )
            }
        }
    }

    private func kpiTile(title: String, value: String, subtitle: String, icon: String, color: Color) -> some View {
        SurfaceCard(cornerRadius: Theme.Radius.xl, padding: Theme.Spacing.md) {
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                HStack {
                    Image(systemName: icon)
                        .foregroundStyle(color)
                        .accessibilityHidden(true)
                    Spacer()
                    Text(title)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Text(value)
                    .font(.title3.weight(.bold))
                    .monospacedDigit()
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct BacktestEquityChartView: View {
    let curve: [PortfolioStats.EquityPoint]
    let startingBalance: Double
    let finalEquity: Double

    private var yDomain: ClosedRange<Double> {
        let vals = curve.map(\.equity).filter(\.isFinite)
        let rawMin = min(vals.min() ?? startingBalance, startingBalance)
        let rawMax = max(vals.max() ?? startingBalance, startingBalance)
        let span = max(rawMax - rawMin, max(1.0, abs(startingBalance) * 0.01))
        let pad = span * 0.08
        return (rawMin - pad)...(rawMax + pad)
    }

    private var lineColor: Color {
        finalEquity >= startingBalance ? Theme.up : Theme.down
    }

    var body: some View {
        let domain = yDomain
        let color = lineColor

        SurfaceCard(cornerRadius: Theme.Radius.card, padding: Theme.Spacing.lg) {
            VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                SectionHeader(title: "Backtest equity curve", icon: "waveform.path.ecg", trailing: "\(curve.count - 1) trades")
                Chart {
                    RuleMark(y: .value("Start", startingBalance))
                        .foregroundStyle(Color.secondary.opacity(0.35))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    ForEach(curve) { pt in
                        AreaMark(
                            x: .value("Trade", pt.id),
                            yStart: .value("Base", domain.lowerBound),
                            yEnd: .value("Equity", pt.equity)
                        )
                        .foregroundStyle(
                            LinearGradient(
                                colors: [color.opacity(0.28), color.opacity(0.0)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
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
                .frame(height: 140)
                .accessibilityLabel("Backtest equity curve from \((startingBalance < 0 ? "-$" : "$") + Format.price(abs(startingBalance))) to \((finalEquity < 0 ? "-$" : "$") + Format.price(abs(finalEquity)))")
            }
        }
    }
}

private struct BacktestExpertAccuracyView: View {
    let stats: [ExpertBacktestStat]

    var body: some View {
        SurfaceCard(cornerRadius: Theme.Radius.card, padding: Theme.Spacing.lg) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                SectionHeader(title: "Expert accuracy", icon: "person.3.sequence.fill", trailing: "\(stats.count) active")
                if stats.isEmpty {
                    Text("No decisive expert votes were recorded during this replay.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(spacing: Theme.Spacing.sm) {
                        ForEach(stats) { stat in
                            HStack(spacing: Theme.Spacing.md) {
                                Image(systemName: stat.expert.icon)
                                    .font(.subheadline)
                                    .foregroundStyle(Theme.accent)
                                    .frame(width: 32, height: 32)
                                    .background(Theme.accent.opacity(0.14), in: .circle)
                                    .accessibilityHidden(true)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(stat.expert.name)
                                        .font(.subheadline.weight(.semibold))
                                    Text("\(stat.wins)W–\(stat.losses)L · \(stat.sampleCount) votes")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                }

                                Spacer()

                                VStack(alignment: .trailing, spacing: 2) {
                                    Text(String(format: "%.0f%%", stat.winRatePercent))
                                        .font(.subheadline.weight(.bold))
                                        .foregroundStyle(stat.winRatePercent >= 55 ? Theme.up : stat.winRatePercent <= 42 ? Theme.down : .primary)
                                        .monospacedDigit()
                                    Text(String(format: "%+.2fR", stat.averageR))
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(stat.averageR >= 0 ? Theme.up : Theme.down)
                                        .monospacedDigit()
                                }
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            }
        }
    }
}

private struct BacktestTradesSection: View {
    let trades: [BacktestTrade]
    @Binding var showAll: Bool

    private var displayedTrades: [BacktestTrade] {
        let reversed = Array(trades.reversed())
        return showAll ? reversed : Array(reversed.prefix(50))
    }

    var body: some View {
        VStack(spacing: Theme.Spacing.sm) {
            if trades.isEmpty {
                SurfaceCard(cornerRadius: Theme.Radius.xl, padding: Theme.Spacing.lg) {
                    VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                        Label("No trades triggered under these rules", systemImage: "tray")
                            .font(.subheadline.weight(.semibold))
                        Text("Try a longer lookback, lower Min Confidence in Fees, Slippage & Risk, or switch timeframes.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                SectionHeader(title: "Simulated trades", icon: "list.bullet.rectangle", trailing: "\(trades.count)")
                    .padding(.horizontal, Theme.Spacing.xs)

                LazyVStack(spacing: Theme.Spacing.sm) {
                    ForEach(displayedTrades) { trade in
                        BacktestTradeRow(trade: trade)
                    }
                }

                if trades.count > 50 {
                    Button {
                        showAll.toggle()
                    } label: {
                        Text(showAll ? "Show latest 50 trades" : "Show all \(trades.count) trades")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.glass)
                }
            }
        }
    }
}

private struct BacktestTradeRow: View {
    let trade: BacktestTrade

    private var pnlColor: Color { Theme.change(trade.netPnL) }
    private var pnlText: String { (trade.netPnL >= 0 ? "+$" : "-$") + Format.price(abs(trade.netPnL)) }

    var body: some View {
        SurfaceCard(cornerRadius: Theme.Radius.lg, padding: Theme.Spacing.md) {
            VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                HStack(spacing: Theme.Spacing.sm) {
                    Text("#\(trade.id)")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()

                    HStack(spacing: 2) {
                        Image(systemName: trade.side.icon)
                            .font(.caption2.weight(.bold))
                            .accessibilityHidden(true)
                        Text(trade.side.label)
                            .font(.caption2.weight(.heavy))
                    }
                    .foregroundStyle(trade.side == .long ? .black : .white)
                    .padding(.horizontal, Theme.Spacing.sm)
                    .padding(.vertical, 2)
                    .background(trade.side.color, in: .capsule)

                    Text(trade.exitReason.label)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, Theme.Spacing.sm)
                        .padding(.vertical, 2)
                        .background(Theme.surfaceElevated, in: .capsule)

                    Spacer(minLength: Theme.Spacing.xs)

                    Text(pnlText)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(pnlColor)
                        .monospacedDigit()
                }

                HStack(spacing: Theme.Spacing.sm) {
                    Text("E \(Format.price(trade.entryPrice)) → X \(Format.price(trade.exitPrice)) · Fee $\(Format.price(trade.feesUSD))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                    Spacer(minLength: Theme.Spacing.xs)
                    Text(String(format: "%+.2fR", trade.rMultiple))
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(pnlColor)
                        .monospacedDigit()
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct BacktestIdleEmptyView: View {
    let symbol: String
    let market: MarketType
    let timeframe: Timeframe
    let lookback: BacktestLookback

    var body: some View {
        SurfaceCard(cornerRadius: Theme.Radius.xl, padding: Theme.Spacing.lg) {
            VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                Label("Ready to replay \(Symbol.base(of: symbol))", systemImage: "clock.arrow.circlepath")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.accent)
                Text("Simulates the on-device Quant Council bar-by-bar over \(lookback.label) of \(market.label) \(timeframe.label) candles with conservative stop-loss-first intrabar fills, partial TP1–TP3 exits, fees, and slippage.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

#Preview("Backtest View") {
    let settings = AppSettings(defaults: UserDefaults(suiteName: "preview.backtest") ?? .standard)
    let market = MarketDataService(settings: settings)
    let watchlist = WatchlistStore(market: market, settings: settings)
    let portfolio = PortfolioStore(settings: settings)
    let backtest = BacktestStore(market: market, settings: settings)
    NavigationStack {
        ScrollView {
            BacktestView()
                .padding(.horizontal, Theme.Spacing.lg)
                .padding(.bottom, Theme.Spacing.xxl)
        }
        .background(AppBackground())
        .navigationTitle("Backtest")
    }
    .environment(settings)
    .environment(market)
    .environment(watchlist)
    .environment(portfolio)
    .environment(backtest)
    .preferredColorScheme(.dark)
}
