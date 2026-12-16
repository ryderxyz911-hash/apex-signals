import SwiftUI
import UIKit

/// Full chart screen: live price header, timeframe chips, switchable chart engine with Entry/SL/TP overlays,
/// and interactive Quant Council signal strip.
struct ChartScreen: View {
    let symbol: String

    @Environment(MarketDataService.self) private var market
    @Environment(AppSettings.self) private var settings
    @Environment(WatchlistStore.self) private var store
    @Environment(CouncilRunner.self) private var council
    @Environment(PortfolioStore.self) private var portfolio
    @Environment(\.colorScheme) private var scheme
    @State private var vm: ChartViewModel
    @State private var engineOverride: ChartEngine?
    @State private var showFullScreen = false
    @State private var showCouncilSheet = false

    init(symbol: String, timeframe: Timeframe, market: MarketType) {
        self.symbol = symbol
        _vm = State(initialValue: ChartViewModel(symbol: symbol, timeframe: timeframe, market: market))
    }

    private var engine: ChartEngine { engineOverride ?? settings.chartEngine }
    private var ticker: Ticker? { store.ticker(symbol) }

    var body: some View {
        @Bindable var vm = vm
        VStack(spacing: 12) {
            PriceHeader(symbol: symbol, ticker: ticker, last: vm.last, isLive: vm.isLive,
                        source: vm.source, market: vm.market)
            TimeframeBar(selection: $vm.timeframe)
            chartCard
            CouncilSignalStrip(
                trend: vm.trend,
                signal: vm.signal,
                isEvaluating: vm.isEvaluatingCouncil,
                timeframe: vm.timeframe,
                onTap: { showCouncilSheet = true }
            )
        }
        .padding(.horizontal)
        .padding(.bottom, 8)
        .background(AppBackground())
        .navigationTitle(Symbol.base(of: symbol))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbarItems }
        .task(id: "\(vm.timeframe.rawValue)-\(vm.market.rawValue)") {
            vm.attach(market, council: council, portfolio: portfolio)
            await vm.run()
        }
        .onChange(of: settings.marketType) { _, newValue in vm.market = newValue }
        .sensoryFeedback(.selection, trigger: vm.timeframe) { _, _ in settings.haptics }
        .sensoryFeedback(.impact(weight: .light), trigger: engine) { _, _ in settings.haptics }
        .fullScreenCover(isPresented: $showFullScreen) {
            FullScreenChart(vm: vm, engine: engine)
                .environment(settings)
        }
        .sheet(isPresented: $showCouncilSheet) {
            ChartCouncilSheet(vm: vm)
                .presentationDetents([.medium, .large])
        }
    }

    @ToolbarContentBuilder
    private var toolbarItems: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Picker("Chart engine", selection: Binding(get: { engine }, set: { engineOverride = $0 })) {
                    ForEach(ChartEngine.allCases) { e in
                        Label(e.title, systemImage: e.icon).tag(e)
                    }
                }
                Divider()
                Toggle("Signal Lines (Entry / SL / TP)", isOn: Binding(
                    get: { settings.showSignalOverlay },
                    set: { settings.showSignalOverlay = $0 }
                ))
                Toggle("EMA 20 / 50 / 200", isOn: Binding(
                    get: { settings.showEMA },
                    set: { settings.showEMA = $0 }
                ))
                Toggle("Volume", isOn: Binding(
                    get: { settings.showVolume },
                    set: { settings.showVolume = $0 }
                ))
            } label: {
                Image(systemName: engine.icon)
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                if store.contains(symbol) { store.remove(symbol) } else { store.add(symbol) }
            } label: {
                Image(systemName: store.contains(symbol) ? "star.fill" : "star")
                    .foregroundStyle(store.contains(symbol) ? Theme.amber : .primary)
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button { showFullScreen = true } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
            }
        }
    }

    private var chartCard: some View {
        ZStack {
            ChartEngineView(vm: vm, engine: engine, settings: settings, isDark: scheme == .dark)
            if vm.isLoading && vm.candles.isEmpty {
                ProgressView().controlSize(.large)
            }
            if let error = vm.errorMessage, vm.candles.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "wifi.exclamationmark").font(.largeTitle).foregroundStyle(Theme.down)
                    Text(error).font(.footnote).multilineTextAlignment(.center).foregroundStyle(.secondary)
                }
                .padding()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(10)
        .glassEffect(.regular, in: .rect(cornerRadius: 26))
    }
}

/// Switches between the three chart engines.
struct ChartEngineView: View {
    let vm: ChartViewModel
    let engine: ChartEngine
    let settings: AppSettings
    let isDark: Bool

    var body: some View {
        switch engine {
        case .lightweight:
            LightweightChartView(vm: vm,
                                 revision: vm.revision,
                                 liveTick: vm.liveTick,
                                 signalRevision: vm.signalRevision,
                                 showEMA: settings.showEMA,
                                 showVolume: settings.showVolume,
                                 showSignalOverlay: settings.showSignalOverlay,
                                 isDark: isDark)
        case .native:
            NativeCandleChart(candles: vm.candles,
                              ema20: vm.ema20,
                              ema50: vm.ema50,
                              ema200: vm.ema200,
                              showEMA: settings.showEMA,
                              showVolume: settings.showVolume,
                              showSignalOverlay: settings.showSignalOverlay,
                              tradePlan: vm.displayedPlan,
                              precision: vm.pricePrecision)
        case .tradingView:
            TradingViewWidgetView(symbol: vm.symbol, exchange: settings.primaryExchange, market: vm.market,
                                  timeframe: vm.timeframe, isDark: isDark)
                .clipShape(.rect(cornerRadius: 18))
        }
    }
}

// MARK: - Header

struct PriceHeader: View {
    let symbol: String
    let ticker: Ticker?
    let last: Candle?
    let isLive: Bool
    let source: ExchangeID?
    let market: MarketType

    private var price: Double? { last?.close ?? ticker?.lastPrice }

    var body: some View {
        GlassCard(cornerRadius: 24, padding: 14) {
            HStack(alignment: .center, spacing: 12) {
                CoinAvatar(base: Symbol.base(of: symbol), size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(Symbol.base(of: symbol)).font(.title3.weight(.bold))
                        Text("/USDT").font(.subheadline).foregroundStyle(.secondary)
                        Text(market.shortLabel)
                            .font(.caption2.weight(.heavy))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Theme.violet.opacity(0.25), in: .capsule)
                    }
                    HStack(spacing: 6) {
                        LiveDot(isLive: isLive)
                        Text(isLive ? "LIVE" : "CONNECTING")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(isLive ? Theme.up : Theme.amber)
                        if let source {
                            Text("· \(source.displayName)").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Text(price.map(Format.price) ?? "—")
                        .font(.title2.weight(.bold))
                        .monospacedDigit()
                        .contentTransition(.numericText(value: price ?? 0))
                        .animation(.snappy, value: price)
                    if let t = ticker { ChangePill(percent: t.changePercent, compact: true) }
                }
            }
            if let t = ticker {
                HStack {
                    stat("24h High", Format.price(t.high24h))
                    Spacer()
                    stat("24h Low", Format.price(t.low24h))
                    Spacer()
                    stat("24h Vol", "$" + Format.compact(t.quoteVolume))
                }
                .padding(.top, 8)
            }
        }
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.caption.weight(.semibold)).monospacedDigit()
        }
    }
}

// MARK: - Timeframes

struct TimeframeBar: View {
    @Binding var selection: Timeframe

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            GlassEffectContainer(spacing: 6) {
                HStack(spacing: 6) {
                    ForEach(Timeframe.chartChoices) { tf in
                        Button {
                            withAnimation(.snappy) { selection = tf }
                        } label: {
                            Text(tf.label)
                                .font(.footnote.weight(.semibold))
                                .frame(minWidth: 34)
                                .padding(.vertical, 2)
                        }
                        .buttonStyle(GlassChipStyle(selected: tf == selection))
                    }
                }
                .padding(.horizontal, 2)
            }
        }
        .scrollClipDisabled()
    }
}

struct GlassChipStyle: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .foregroundStyle(selected ? Color.black : Color.primary)
            .glassEffect(selected ? .regular.tint(Theme.accent).interactive() : .regular.interactive(), in: .capsule)
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
    }
}

// MARK: - Live Council Signal Strip

struct CouncilSignalStrip: View {
    let trend: TrendSnapshot
    let signal: CouncilSignal?
    let isEvaluating: Bool
    let timeframe: Timeframe
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            GlassCard(cornerRadius: 22, tint: signal.flatMap { $0.side == .neutral && !$0.isVetoed ? nil : $0.accentColor }, padding: 12) {
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        if let signal {
                            SignalBadgePill(signal: signal, compact: false)
                            ForEach(signal.htfConfirmations) { htf in
                                HTFChip(alignment: htf)
                            }
                        } else if isEvaluating {
                            ProgressView().controlSize(.mini)
                            Text("Evaluating Quant Council…")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        } else {
                            pill("EMA20", trend.vsEMA20)
                            pill("EMA50", trend.vsEMA50)
                        }
                        Spacer(minLength: 4)
                        if let rsi = trend.rsi {
                            Text("RSI \(String(format: "%.0f", rsi))")
                                .font(.caption.weight(.bold)).monospacedDigit()
                                .foregroundStyle(rsi >= 70 ? Theme.down : rsi <= 30 ? Theme.up : .secondary)
                        }
                        Image(systemName: "chevron.up")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.secondary)
                    }

                    if let plan = signal?.tradePlan, signal?.isActionable == true {
                        HStack(spacing: 10) {
                            miniLevel("E", plan.entry, Theme.cyan)
                            miniLevel("SL", plan.stopLoss, Theme.down)
                            miniLevel("TP1", plan.tp1, Theme.up)
                            Spacer(minLength: 0)
                            Text(String(format: "%.1fR", plan.riskRewardTP1))
                                .font(.caption2.weight(.heavy)).monospacedDigit()
                                .foregroundStyle(Theme.up)
                        }
                    } else if let veto = signal?.vetoReasons.first {
                        HStack(spacing: 6) {
                            Image(systemName: "shield.slash.fill").font(.caption2).foregroundStyle(Theme.amber)
                            Text(veto).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                    }
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func miniLevel(_ k: String, _ v: Double, _ color: Color) -> some View {
        HStack(spacing: 3) {
            Text(k).font(.caption2.weight(.bold)).foregroundStyle(color)
            Text(Format.price(v)).font(.caption2.weight(.semibold)).monospacedDigit()
        }
    }

    private func pill(_ name: String, _ pos: TrendSnapshot.Position) -> some View {
        let color: Color = pos == .above ? Theme.up : pos == .below ? Theme.down : .secondary
        return HStack(spacing: 3) {
            Image(systemName: pos == .above ? "arrow.up" : pos == .below ? "arrow.down" : "minus")
                .font(.caption2.weight(.bold))
            Text(name).font(.caption2.weight(.semibold))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(color.opacity(0.14), in: .capsule)
    }
}

// MARK: - Chart Council Breakdown Sheet

struct ChartCouncilSheet: View {
    let vm: ChartViewModel
    @Environment(AppSettings.self) private var settings
    @Environment(PortfolioStore.self) private var portfolio
    @Environment(\.dismiss) private var dismiss

    private var hasOpenPaper: Bool {
        portfolio.openPositions.contains {
            $0.symbol == vm.symbol && $0.market == vm.market && $0.timeframe == vm.timeframe
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    if let signal = vm.signal {
                        ConfidenceGaugeCard(
                            signal: signal,
                            isEvaluating: vm.isEvaluatingCouncil,
                            onPaperTrade: { portfolio.openPaperTrade(from: signal) },
                            hasOpenPaperTrade: hasOpenPaper
                        )
                    } else {
                        ProgressView("Running Quant Council…").padding(.top, 30)
                    }

                    if let context = vm.context {
                        MarketContextStrip(context: context)
                    }

                    if let signal = vm.signal {
                        let weights = portfolio.effectiveWeights(symbol: vm.symbol, timeframe: vm.timeframe)
                        ForEach(signal.votes) { vote in
                            let stat = AdaptiveWeightEngine.stats(
                                for: vote.expert,
                                symbol: vm.symbol,
                                timeframe: vm.timeframe,
                                samples: portfolio.expertSamples
                            )
                            ExpandableExpertVoteCard(
                                expert: vote.expert,
                                vote: vote,
                                stat: stat,
                                effectiveWeight: weights[vote.expert] ?? 1.0,
                                isOn: .constant(settings.isEnabled(vote.expert)),
                                mode: settings.signalMode,
                                showToggle: false
                            )
                        }
                    }
                }
                .padding()
            }
            .background(AppBackground())
            .navigationTitle("\(Symbol.base(of: vm.symbol)) · \(vm.timeframe.label) Council")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { Task { await vm.refreshCouncil() } } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Full screen

struct FullScreenChart: View {
    let vm: ChartViewModel
    let engine: ChartEngine
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack(alignment: .topTrailing) {
            AppBackground()
            ChartEngineView(vm: vm, engine: engine, settings: settings, isDark: scheme == .dark)
                .padding(.horizontal, 8)
                .padding(.top, 4)
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.headline).padding(10)
            }
            .buttonStyle(.glass)
            .padding(12)
        }
        .onAppear { rotate(.landscapeRight) }
        .onDisappear { rotate(.portrait) }
    }

    private func rotate(_ mask: UIInterfaceOrientationMask) {
        guard let scene = UIApplication.shared.connectedScenes.first(where: { $0 is UIWindowScene }) as? UIWindowScene else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
    }
}
