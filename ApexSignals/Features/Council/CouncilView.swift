import SwiftUI

/// Live Expert Council tab: pick any watchlist coin + timeframe, view animated confidence gauge,
/// multi-timeframe confirmation, Risk Manager veto/plan, derivatives sentiment, and expandable expert votes.
struct CouncilView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(CouncilRunner.self) private var council
    @Environment(PortfolioStore.self) private var portfolio
    @Environment(WatchlistStore.self) private var watchlist

    @State private var selectedSymbol: String = "BTCUSDT"
    @State private var selectedTimeframe: Timeframe = .m15
    @State private var didSyncDefaults = false

    private var availableSymbols: [String] {
        var list = watchlist.symbols
        if !list.contains(selectedSymbol) { list.insert(selectedSymbol, at: 0) }
        return list
    }

    private var result: CouncilAnalysisResult? {
        council.cachedResult(symbol: selectedSymbol, market: settings.marketType, timeframe: selectedTimeframe)
    }

    private var signal: CouncilSignal? { result?.signal }

    private var isEvaluating: Bool {
        council.isEvaluating.contains(CouncilRunner.cacheKey(symbol: selectedSymbol,
                                                             market: settings.marketType,
                                                             timeframe: selectedTimeframe))
    }

    private var hasOpenPaper: Bool {
        portfolio.openPositions.contains {
            $0.symbol == selectedSymbol && $0.market == settings.marketType && $0.timeframe == selectedTimeframe
        }
    }

    var body: some View {
        @Bindable var settings = settings
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: Theme.Spacing.md) {
                    pairSelectorCard

                    SurfaceCard(cornerRadius: Theme.Radius.card, padding: Theme.Spacing.lg) {
                        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                            HStack {
                                Text("Signal engine").font(.subheadline.weight(.semibold))
                                Spacer()
                                if settings.signalMode == .ai {
                                    PhaseBadge(phase: 3)
                                } else {
                                    Text("LIVE · ON-DEVICE")
                                        .font(.caption2.weight(.heavy))
                                        .foregroundStyle(Theme.up)
                                        .padding(.horizontal, Theme.Spacing.sm)
                                        .padding(.vertical, Theme.Spacing.xs)
                                        .background(Theme.up.opacity(0.16), in: .capsule)
                                }
                            }
                            Picker("Mode", selection: $settings.signalMode) {
                                ForEach(SignalMode.allCases) { Label($0.title, systemImage: $0.icon).tag($0) }
                            }
                            .pickerStyle(.segmented)
                            Text(settings.signalMode == .quant
                                 ? "All 7 quant experts + Risk Manager veto run locally with multi-timeframe confirmation."
                                 : "AI Council (“Ask the Council” LLM debate + News expert) lands in Phase 3. Showing live Quant Council below.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }

                    if let signal {
                        ConfidenceGaugeCard(
                            signal: signal,
                            isEvaluating: isEvaluating,
                            onPaperTrade: { portfolio.openPaperTrade(from: signal) },
                            hasOpenPaperTrade: hasOpenPaper
                        )
                    } else if isEvaluating {
                        SurfaceCard(cornerRadius: Theme.Radius.card, padding: Theme.Spacing.xl) {
                            HStack(spacing: Theme.Spacing.md) {
                                ProgressView()
                                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                                    Text("Running Quant Council…").font(.headline)
                                    Text("Fetching \(selectedTimeframe.label) + \(selectedTimeframe.confirmationTimeframes.map(\.label).joined(separator: " & ")) candles and derivatives feeds.")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    } else if let err = council.lastError {
                        ErrorBanner(message: err) { Task { await evaluateNow() } }
                    }

                    if let context = result?.context {
                        MarketContextStrip(context: context)
                    }

                    HStack {
                        Text("Expert votes").font(.headline)
                        Spacer()
                        Text(settings.useAdaptiveWeights ? "Adaptive weights ON" : "Manual weights")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Theme.cyan)
                        Text("· \(settings.enabledExperts.count)/\(Expert.allCases.count)")
                            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                    .padding(.horizontal, Theme.Spacing.xs)
                    .padding(.top, Theme.Spacing.xs)

                    let weights = portfolio.effectiveWeights(symbol: selectedSymbol, timeframe: selectedTimeframe)
                    ForEach(Expert.allCases) { expert in
                        let vote = signal?.votes.first(where: { $0.expert == expert })
                        let stat = AdaptiveWeightEngine.stats(
                            for: expert,
                            symbol: selectedSymbol,
                            timeframe: selectedTimeframe,
                            samples: portfolio.expertSamples
                        )
                        ExpandableExpertVoteCard(
                            expert: expert,
                            vote: vote,
                            stat: stat,
                            effectiveWeight: weights[expert] ?? 1.0,
                            isOn: Binding(get: { settings.isEnabled(expert) },
                                          set: { newVal in
                                              settings.setExpert(expert, enabled: newVal)
                                              Task { await evaluateNow() }
                                          }),
                            mode: settings.signalMode
                        )
                    }

                    Text("Tap any expert card to inspect its full reasoning and indicator metrics. Weights adapt automatically to each expert's rolling 50-signal win rate and can be overridden in Settings.")
                        .font(.caption).foregroundStyle(.secondary)
                        .padding(.horizontal, Theme.Spacing.xs)
                }
                .padding(.horizontal, Theme.Spacing.lg)
                .padding(.bottom, Theme.Spacing.xxl)
            }
            .background(AppBackground())
            .navigationTitle("Expert Council")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink(value: ChartRoute(symbol: selectedSymbol)) {
                        Image(systemName: "chart.xyaxis.line")
                    }
                    .accessibilityLabel("Open \(Symbol.base(of: selectedSymbol)) chart")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { Task { await evaluateNow() } } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(isEvaluating)
                    .accessibilityLabel("Refresh Quant Council")
                }
            }
            .navigationDestination(for: ChartRoute.self) { route in
                ChartScreen(symbol: route.symbol, timeframe: selectedTimeframe, market: settings.marketType)
            }
            .refreshable { await evaluateNow() }
            .task(id: "\(selectedSymbol)-\(selectedTimeframe.rawValue)-\(settings.marketType.rawValue)") {
                if !didSyncDefaults {
                    didSyncDefaults = true
                    selectedSymbol = watchlist.symbols.first ?? "BTCUSDT"
                    selectedTimeframe = settings.defaultTimeframe
                }
                await evaluateNow()
            }
            .sensoryFeedback(.selection, trigger: selectedSymbol) { _, _ in settings.haptics }
            .sensoryFeedback(.selection, trigger: selectedTimeframe) { _, _ in settings.haptics }
        }
    }

    private var pairSelectorCard: some View {
        VStack(spacing: Theme.Spacing.sm) {
            ScrollView(.horizontal, showsIndicators: false) {
                GlassEffectContainer(spacing: Theme.Spacing.sm) {
                    HStack(spacing: Theme.Spacing.sm) {
                        ForEach(availableSymbols, id: \.self) { sym in
                            Button {
                                withAnimation(.snappy(duration: 0.22)) { selectedSymbol = sym }
                            } label: {
                                HStack(spacing: Theme.Spacing.xs) {
                                    Text(Symbol.base(of: sym)).font(.subheadline.weight(.bold))
                                    if let cached = council.cachedSignal(symbol: sym, market: settings.marketType, timeframe: selectedTimeframe),
                                       cached.side != .neutral {
                                        Circle()
                                            .fill(cached.accentColor)
                                            .frame(width: 8, height: 8)
                                    }
                                }
                            }
                            .buttonStyle(GlassChipStyle(selected: sym == selectedSymbol))
                        }
                    }
                    .padding(.horizontal, Theme.Spacing.xs)
                }
            }
            .scrollClipDisabled()

            TimeframeBar(selection: $selectedTimeframe)
        }
    }

    private func evaluateNow() async {
        let weights = portfolio.effectiveWeights(symbol: selectedSymbol, timeframe: selectedTimeframe)
        if let res = await council.evaluate(
            symbol: selectedSymbol,
            timeframe: selectedTimeframe,
            market: settings.marketType,
            weights: weights
        ) {
            portfolio.recordSignal(res.signal, allowAutoPaperTrade: true)
        }
    }
}

#Preview {
    let settings = AppSettings(defaults: UserDefaults(suiteName: "preview-council")!)
    let market = MarketDataService(settings: settings)
    let watchlist = WatchlistStore(market: market, settings: settings)
    let council = CouncilRunner(market: market, settings: settings)
    let portfolio = PortfolioStore(settings: settings)
    CouncilView()
        .environment(settings)
        .environment(market)
        .environment(watchlist)
        .environment(council)
        .environment(portfolio)
}
