import SwiftUI
import UIKit

/// Full chart screen: live price header, Liquid Glass timeframe bar, switchable chart engine
/// with Entry/SL/TP overlays, live Quant signal strip, and manual-only AI Council trigger.
struct ChartScreen: View {
    let symbol: String

    @Environment(MarketDataService.self) private var market
    @Environment(AppSettings.self) private var settings
    @Environment(WatchlistStore.self) private var store
    @Environment(CouncilRunner.self) private var council
    @Environment(PortfolioStore.self) private var portfolio
    @Environment(AlertService.self) private var alerts
    @Environment(PsychologyStore.self) private var psychology
    @Environment(TradingCoordinator.self) private var trading
    @Environment(AutoTradeSignalDispatcher.self) private var autoTradeDispatcher
    @Environment(AppRouter.self) private var router
    @Environment(\.colorScheme) private var scheme
    @State private var vm: ChartViewModel
    @State private var engineOverride: ChartEngine?
    @State private var showFullScreen = false
    @State private var activeSheet: ChartSheet? = nil
    @State private var pendingOrderConfirmation: CouncilSignal? = nil

    private enum ChartSheet: Identifiable {
        case council
        case orderConfirmation(CouncilSignal)

        var id: String {
            switch self {
            case .council: return "council"
            case .orderConfirmation(let signal): return "order-\(signal.id.uuidString)"
            }
        }
    }

    init(symbol: String, timeframe: Timeframe, market: MarketType) {
        self.symbol = symbol
        _vm = State(initialValue: ChartViewModel(symbol: symbol, timeframe: timeframe, market: market))
    }

    private var engine: ChartEngine { engineOverride ?? settings.chartEngine }
    private var ticker: Ticker? { store.ticker(symbol) }

    private var actionableSemiAutoSignal: CouncilSignal? {
        guard trading.executionMode.isSemiAuto,
              let sig = vm.signal,
              sig.isActionable,
              !(sig.market == .spot && sig.side == .short) else {
            return nil
        }
        return sig
    }

    private var hasProminentTradingControl: Bool {
        (trading.executionMode.isFullAuto && !trading.isEmergencyPaused)
            || actionableSemiAutoSignal != nil
    }

    private var hasAIKey: Bool {
        _ = settings.credentialsVersion
        return !(council.secretStore.get(settings.aiProvider.keychainAccount)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty
    }

    var body: some View {
        @Bindable var vm = vm
        VStack(spacing: Theme.Spacing.md) {
            PriceHeader(symbol: symbol, ticker: ticker, last: vm.last, isLive: vm.isLive,
                        source: vm.source, market: vm.market)
            if psychology.disciplineSnapshot.status != .clear {
                DisciplineBanner(
                    status: psychology.disciplineSnapshot.status,
                    compact: true,
                    onLockExpired: refreshDiscipline
                )
            }
            if trading.executionMode != .paper {
                AutoTradingStatusControl(
                    compact: true,
                    semiAutoActionTitle: actionableSemiAutoSignal.map {
                        "Execute \(trading.executionMode.badgeText) \($0.side.label)"
                    },
                    onSemiAutoAction: actionableSemiAutoSignal.map { sig in
                        { activeSheet = .orderConfirmation(sig) }
                    }
                )
            }
            TimeframeBar(selection: $vm.timeframe)
            chartCard
            HStack(spacing: Theme.Spacing.sm) {
                CouncilSignalStrip(
                    trend: vm.trend,
                    signal: vm.signal,
                    aiOutcome: vm.aiOutcome,
                    isEvaluating: vm.isEvaluatingCouncil || vm.isAskingAI,
                    timeframe: vm.timeframe,
                    onTap: { activeSheet = .council }
                )

                if !settings.isSimple || settings.signalMode == .ai {
                    askAIChartButton
                }
            }
        }
        .padding(.horizontal, Theme.Spacing.lg)
        .padding(.bottom, Theme.Spacing.sm)
        .background(AppBackground())
        .navigationTitle(Symbol.base(of: symbol))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbarItems }
        .task(id: "\(vm.timeframe.rawValue)-\(vm.market.rawValue)") {
            refreshDiscipline()
            vm.attach(
                market,
                council: council,
                portfolio: portfolio,
                alerts: alerts,
                shouldAutoPaperTrade: { trading.executionMode == .paper },
                onFreshSignal: { freshSignal in
                    await autoTradeDispatcher.evaluateIfFullAuto(
                        signal: freshSignal,
                        trading: trading,
                        portfolio: portfolio,
                        psychology: psychology,
                        settings: settings
                    )
                }
            )
            await vm.run()
        }
        .onChange(of: settings.marketType) { _, newValue in vm.market = newValue }
        .sensoryFeedback(.selection, trigger: vm.timeframe) { _, _ in settings.haptics }
        .sensoryFeedback(.impact(weight: .light), trigger: engine) { _, _ in settings.haptics }
        .fullScreenCover(isPresented: $showFullScreen) {
            FullScreenChart(vm: vm, engine: engine)
                .environment(settings)
        }
        .sheet(item: $activeSheet, onDismiss: handleSheetDismissed) { sheet in
            switch sheet {
            case .council:
                ChartCouncilSheet(vm: vm) { sig in
                    pendingOrderConfirmation = sig
                    activeSheet = nil
                }
                .presentationDetents([.medium, .large])
            case .orderConfirmation(let sig):
                OrderConfirmationSheet(signal: sig)
            }
        }
    }

    @ViewBuilder
    private var askAIChartButton: some View {
        let btn = Button {
            if vm.aiOutcome != nil {
                activeSheet = .council
            } else if hasAIKey {
                let reqTF = vm.timeframe
                let reqMarket = vm.market
                Task {
                    let outcome = await vm.askAICouncil(forceRefresh: false)
                    if outcome == nil && vm.timeframe == reqTF && vm.market == reqMarket {
                        activeSheet = .council
                    }
                }
            } else {
                activeSheet = .council
            }
        } label: {
            Group {
                if vm.isAskingAI {
                    ProgressView().controlSize(.small)
                } else {
                    VStack(spacing: 2) {
                        Image(systemName: "sparkles")
                            .font(.subheadline.weight(.bold))
                        Text(vm.aiOutcome != nil ? "AI" : "Ask AI")
                            .font(.caption2.weight(.heavy))
                            .lineLimit(1)
                    }
                }
            }
            .frame(minWidth: 52, minHeight: 56)
        }
        .disabled(vm.isAskingAI || (vm.aiOutcome == nil && hasAIKey && vm.candles.count < 30))
        .accessibilityLabel(
            vm.aiOutcome != nil
                ? "Inspect AI Council verdict for \(Symbol.base(of: symbol))"
                : (hasAIKey ? "Ask the AI Council for \(Symbol.base(of: symbol))" : "Configure AI Council API key")
        )

        if hasProminentTradingControl {
            btn.buttonStyle(.glass)
        } else {
            btn.buttonStyle(.glassProminent)
                .tint(Theme.violet)
        }
    }

    private func handleSheetDismissed() {
        if let nextSignal = pendingOrderConfirmation {
            pendingOrderConfirmation = nil
            activeSheet = .orderConfirmation(nextSignal)
        }
    }

    private func refreshDiscipline() {
        _ = psychology.refreshCombinedDiscipline(portfolio: portfolio, trading: trading)
    }

    @ToolbarContentBuilder
    private var toolbarItems: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                if !settings.isSimple {
                    Picker("Chart engine", selection: Binding(get: { engine }, set: { engineOverride = $0 })) {
                        ForEach(ChartEngine.allCases) { e in
                            Label(e.title, systemImage: e.icon).tag(e)
                        }
                    }
                    Divider()
                }
                Toggle(settings.isSimple ? "Show trade levels" : "Signal Lines (Entry / SL / TP)", isOn: Binding(
                    get: { settings.showSignalOverlay },
                    set: { settings.showSignalOverlay = $0 }
                ))
                if !settings.isSimple {
                    Toggle("EMA 20 / 50 / 200", isOn: Binding(
                        get: { settings.showEMA },
                        set: { settings.showEMA = $0 }
                    ))
                }
                Toggle("Volume", isOn: Binding(
                    get: { settings.showVolume },
                    set: { settings.showVolume = $0 }
                ))
            } label: {
                Image(systemName: engine.icon)
            }
            .accessibilityLabel(settings.isSimple ? "Chart options" : "Chart engine and overlays")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                if store.contains(symbol) { store.remove(symbol) } else { store.add(symbol) }
            } label: {
                Image(systemName: store.contains(symbol) ? "star.fill" : "star")
                    .foregroundStyle(store.contains(symbol) ? Theme.amber : .primary)
            }
            .accessibilityLabel(store.contains(symbol) ? "Remove from watchlist" : "Add to watchlist")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button { showFullScreen = true } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
            }
            .accessibilityLabel("Full screen chart")
        }
    }

    private var chartCard: some View {
        ZStack {
            ChartEngineView(vm: vm, engine: engine, settings: settings, isDark: scheme == .dark)
            if vm.isLoading && vm.candles.isEmpty {
                ProgressView().controlSize(.large)
            }
            if let error = vm.errorMessage, vm.candles.isEmpty {
                VStack(spacing: Theme.Spacing.md) {
                    Image(systemName: "wifi.exclamationmark").font(.largeTitle).foregroundStyle(Theme.down)
                    Text(error).font(.footnote).multilineTextAlignment(.center).foregroundStyle(.secondary)
                }
                .padding(Theme.Spacing.lg)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(Theme.Spacing.sm)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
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
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
        }
    }
}

// MARK: - Header (Content Layer)

struct PriceHeader: View {
    let symbol: String
    let ticker: Ticker?
    let last: Candle?
    let isLive: Bool
    let source: ExchangeID?
    let market: MarketType

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var price: Double? { last?.close ?? ticker?.lastPrice }

    var body: some View {
        SurfaceCard(cornerRadius: Theme.Radius.card, padding: Theme.Spacing.md) {
            HStack(alignment: .center, spacing: Theme.Spacing.md) {
                CoinAvatar(base: Symbol.base(of: symbol), size: 44)
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    HStack(spacing: Theme.Spacing.sm) {
                        Text(Symbol.base(of: symbol)).font(.title3.weight(.bold))
                        Text("/USDT").font(.subheadline).foregroundStyle(.secondary)
                        Text(market.shortLabel)
                            .font(.caption2.weight(.heavy))
                            .padding(.horizontal, Theme.Spacing.sm).padding(.vertical, 2)
                            .background(Theme.violet.opacity(0.22), in: .capsule)
                    }
                    HStack(spacing: Theme.Spacing.sm) {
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
                VStack(alignment: .trailing, spacing: Theme.Spacing.xs) {
                    Text(price.map(Format.price) ?? "—")
                        .font(.title2.weight(.bold))
                        .monospacedDigit()
                        .contentTransition(.numericText(value: price ?? 0))
                        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: price)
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
                .padding(.top, Theme.Spacing.sm)
            }
        }
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.caption.weight(.semibold)).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Timeframes (Control Layer Liquid Glass)

struct TimeframeBar: View {
    @Binding var selection: Timeframe
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppSettings.self) private var settings

    /// Simple mode shows five friendly choices (plus the active one if it came from Pro).
    private var choices: [Timeframe] {
        guard settings.isSimple else { return Timeframe.chartChoices }
        let friendly: Set<Timeframe> = [.m5, .m15, .h1, .h4, .d1]
        return Timeframe.chartChoices.filter { friendly.contains($0) || $0 == selection }
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            GlassEffectContainer(spacing: Theme.Spacing.sm) {
                HStack(spacing: Theme.Spacing.sm) {
                    ForEach(choices) { tf in
                        Button {
                            if reduceMotion {
                                selection = tf
                            } else {
                                withAnimation(.snappy(duration: 0.22)) { selection = tf }
                            }
                        } label: {
                            Text(tf.label)
                                .font(.footnote.weight(.semibold))
                                .frame(minWidth: 32)
                        }
                        .buttonStyle(GlassChipStyle(selected: tf == selection))
                    }
                }
                .padding(.horizontal, Theme.Spacing.xs)
            }
        }
        .scrollClipDisabled()
    }
}

// MARK: - Live Council Signal Strip (Content Layer)

struct CouncilSignalStrip: View {
    @Environment(AppSettings.self) private var settings
    let trend: TrendSnapshot
    let signal: CouncilSignal?
    var aiOutcome: AICouncilOutcome? = nil
    let isEvaluating: Bool
    let timeframe: Timeframe
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            SurfaceCard(cornerRadius: Theme.Radius.xl,
                        tint: signal.flatMap { $0.side == .neutral && !$0.isVetoed ? nil : $0.accentColor },
                        padding: Theme.Spacing.md) {
                VStack(spacing: Theme.Spacing.sm) {
                    HStack(spacing: Theme.Spacing.sm) {
                        if let signal {
                            SignalBadgePill(signal: signal, compact: false)
                            if !settings.isSimple, let ai = aiOutcome {
                                HStack(spacing: 2) {
                                    Image(systemName: "sparkles")
                                        .font(.caption2.weight(.bold))
                                        .accessibilityHidden(true)
                                    Text(ai.fromCache ? "AI·C" : "AI")
                                        .font(.caption2.weight(.heavy))
                                }
                                .foregroundStyle(Theme.violet)
                                .padding(.horizontal, Theme.Spacing.sm)
                                .padding(.vertical, Theme.Spacing.xs)
                                .background(Theme.violet.opacity(0.18), in: .capsule)
                            }
                            if !settings.isSimple {
                                ForEach(signal.htfConfirmations) { htf in
                                    HTFChip(alignment: htf)
                                }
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
                        Spacer(minLength: Theme.Spacing.xs)
                        if !settings.isSimple, let rsi = trend.rsi {
                            Text("RSI \(String(format: "%.0f", rsi))")
                                .font(.caption.weight(.bold)).monospacedDigit()
                                .foregroundStyle(rsi >= 70 ? Theme.down : rsi <= 30 ? Theme.up : .secondary)
                        }
                        Image(systemName: "chevron.up")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }

                    if let plan = signal?.tradePlan, signal?.isActionable == true {
                        HStack(spacing: Theme.Spacing.md) {
                            miniLevel(settings.isSimple ? "Enter" : "E", plan.entry, Theme.cyan)
                            miniLevel(settings.isSimple ? "Stop" : "SL", plan.stopLoss, Theme.down)
                            miniLevel(settings.isSimple ? "Target" : "TP1", plan.tp1, Theme.up)
                            Spacer(minLength: 0)
                            if !settings.isSimple {
                                Text(String(format: "%.1fR", plan.riskRewardTP1))
                                    .font(.caption2.weight(.heavy)).monospacedDigit()
                                    .foregroundStyle(Theme.up)
                            }
                        }
                    } else if let veto = signal?.vetoReasons.first {
                        HStack(spacing: Theme.Spacing.sm) {
                            Image(systemName: "shield.slash.fill").font(.caption2).foregroundStyle(Theme.amber)
                            Text(veto).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(aiOutcome != nil ? "Inspect AI Council signal breakdown" : "Inspect Quant Council signal breakdown")
    }

    private func miniLevel(_ k: String, _ v: Double, _ color: Color) -> some View {
        HStack(spacing: Theme.Spacing.xs) {
            Text(k).font(.caption2.weight(.bold)).foregroundStyle(color)
            Text(Format.price(v)).font(.caption2.weight(.semibold)).monospacedDigit()
        }
    }

    private func pill(_ name: String, _ pos: TrendSnapshot.Position) -> some View {
        let color: Color = pos == .above ? Theme.up : pos == .below ? Theme.down : .secondary
        return HStack(spacing: Theme.Spacing.xs) {
            Image(systemName: pos == .above ? "arrow.up" : pos == .below ? "arrow.down" : "minus")
                .font(.caption2.weight(.bold))
            Text(name).font(.caption2.weight(.semibold))
        }
        .foregroundStyle(color)
        .padding(.horizontal, Theme.Spacing.sm).padding(.vertical, Theme.Spacing.xs)
        .background(color.opacity(0.14), in: .capsule)
    }
}

// MARK: - Chart Council Breakdown Sheet (Zero Stacked Sheets)

struct ChartCouncilSheet: View {
    let vm: ChartViewModel
    var onRequestSemiAutoOrder: ((CouncilSignal) -> Void)? = nil

    @Environment(AppSettings.self) private var settings
    @Environment(CouncilRunner.self) private var council
    @Environment(PortfolioStore.self) private var portfolio
    @Environment(PsychologyStore.self) private var psychology
    @Environment(TradingCoordinator.self) private var trading
    @Environment(AppRouter.self) private var router
    @Environment(\.dismiss) private var dismiss

    @State private var pendingWarningSignal: CouncilSignal? = nil
    @State private var showWarningConfirm = false

    private var hasOpenPaper: Bool {
        portfolio.openPositions.contains {
            $0.symbol == vm.symbol && $0.market == vm.market && $0.timeframe == vm.timeframe
        }
    }

    private var hasAIKey: Bool {
        _ = settings.credentialsVersion
        return !(council.secretStore.get(settings.aiProvider.keychainAccount)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty
    }

    private var badgeStyle: EngineModeBadge.Style {
        if let ai = vm.aiOutcome {
            return .ai(provider: ai.provider, fromCache: ai.fromCache)
        }
        return .quant
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: Theme.Spacing.md) {
                    DisciplineBanner(
                        status: psychology.disciplineSnapshot.status,
                        onLockExpired: refreshDiscipline,
                        onOpenSettings: {
                            dismiss()
                            router.openSettings()
                        }
                    )

                    if trading.executionMode != .paper {
                        AutoTradingStatusControl(
                            compact: true,
                            onOpenSettings: {
                                dismiss()
                                router.openSettings()
                            }
                        )
                    }

                    if !settings.isSimple || settings.signalMode == .ai {
                        aiControlCard
                    }

                    if let signal = vm.signal {
                        ConfidenceGaugeCard(
                            signal: signal,
                            isEvaluating: vm.isEvaluatingCouncil || vm.isAskingAI,
                            onPaperTrade: { requestPaperTrade(for: signal) },
                            hasOpenPaperTrade: hasOpenPaper,
                            disciplineStatus: psychology.disciplineSnapshot.status,
                            executionMode: trading.executionMode,
                            onSemiAutoTrade: trading.executionMode.isSemiAuto ? {
                                onRequestSemiAutoOrder?(signal)
                            } : nil
                        )
                    } else if vm.isEvaluatingCouncil || vm.isLoading {
                        ProgressView("Running Quant Council…").padding(.top, Theme.Spacing.xxl)
                    } else if let err = vm.errorMessage ?? council.lastError {
                        ErrorBanner(message: err) { Task { await vm.refreshCouncil() } }
                    } else {
                        SurfaceCard(cornerRadius: Theme.Radius.xl, padding: Theme.Spacing.lg) {
                            Label("Waiting for candle history to evaluate the Quant Council.", systemImage: "chart.bar.xaxis")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if let ai = vm.aiOutcome {
                        AIModeratorSummaryCard(outcome: ai)
                        if !ai.headlines.isEmpty {
                            NewsHeadlinesCard(headlines: ai.headlines)
                        }
                    }

                    if !settings.isSimple, let context = vm.context {
                        MarketContextStrip(context: context)
                    }

                    if let signal = vm.signal {
                        if settings.isSimple {
                            DisclosureGroup {
                                VStack(spacing: Theme.Spacing.md) {
                                    votesSection(for: signal)
                                }
                                .padding(.top, Theme.Spacing.md)
                            } label: {
                                Label("See how the experts voted", systemImage: "person.3.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(minHeight: 44, alignment: .leading)
                            }
                            .tint(Theme.accent)
                            .padding(.horizontal, Theme.Spacing.lg)
                            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.xl, style: .continuous))
                        } else {
                            votesSection(for: signal)
                        }
                    }
                }
                .padding(Theme.Spacing.lg)
            }
            .background(AppBackground())
            .navigationTitle(settings.isSimple ? "\(Symbol.base(of: vm.symbol)) Signal" : "\(Symbol.base(of: vm.symbol)) · \(vm.timeframe.label) Council")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { Task { await vm.refreshCouncil() } } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(vm.isEvaluatingCouncil)
                    .accessibilityLabel("Refresh Quant Council")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear {
                refreshDiscipline()
            }
            .confirmationDialog("Discipline Warning", isPresented: $showWarningConfirm, titleVisibility: .visible) {
                if let sig = pendingWarningSignal {
                    Button("Open Paper \(sig.side.label) Anyway", role: .destructive) {
                        executePaperTrade(for: sig)
                        pendingWarningSignal = nil
                    }
                }
                Button("Cancel", role: .cancel) {
                    pendingWarningSignal = nil
                }
            } message: {
                if case .warning(let reasons) = psychology.disciplineSnapshot.status {
                    Text(reasons.joined(separator: "\n"))
                } else {
                    Text("A discipline warning is active. Confirm you want to open this paper trade.")
                }
            }
        }
    }

    @ViewBuilder
    private func votesSection(for signal: CouncilSignal) -> some View {
        let weights = portfolio.effectiveWeights(symbol: vm.symbol, timeframe: vm.timeframe)
        let activeMode: SignalMode = vm.aiOutcome != nil ? .ai : settings.signalMode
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
                mode: activeMode,
                showToggle: false
            )
        }
    }

    private func refreshDiscipline() {
        _ = psychology.refreshCombinedDiscipline(portfolio: portfolio, trading: trading)
    }

    private func requestPaperTrade(for signal: CouncilSignal) {
        let snap = psychology.refreshCombinedDiscipline(portfolio: portfolio, trading: trading)
        switch snap.status {
        case .locked:
            return
        case .warning:
            pendingWarningSignal = signal
            showWarningConfirm = true
        case .clear:
            executePaperTrade(for: signal)
        }
    }

    private func executePaperTrade(for signal: CouncilSignal) {
        let snap = psychology.refreshCombinedDiscipline(portfolio: portfolio, trading: trading)
        guard !snap.status.isLocked else { return }
        if portfolio.openPaperTrade(from: signal) != nil {
            refreshDiscipline()
        }
    }

    private var aiControlCard: some View {
        SurfaceCard(cornerRadius: Theme.Radius.xl, padding: Theme.Spacing.lg) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                HStack(spacing: Theme.Spacing.sm) {
                    Text("Council verdict")
                        .font(.subheadline.weight(.semibold))
                    ExecutionModeBadge(
                        mode: trading.executionMode,
                        isPaused: trading.isEmergencyPaused,
                        compact: true
                    )
                    Spacer(minLength: Theme.Spacing.xs)
                    EngineModeBadge(style: badgeStyle)
                }

                askAIButton

                if !hasAIKey {
                    HStack(alignment: .center, spacing: Theme.Spacing.md) {
                        Image(systemName: "key.fill")
                            .foregroundStyle(Theme.amber)
                            .accessibilityHidden(true)
                        Text("Add your \(settings.aiProvider.title) API key in Settings to use AI Council.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: Theme.Spacing.xs)
                        Button {
                            dismiss()
                            router.openSettings()
                        } label: {
                            Text("Open Settings")
                                .font(.caption.weight(.semibold))
                                .frame(minWidth: 44, minHeight: 44)
                        }
                        .buttonStyle(.glass)
                    }
                }

                if let err = vm.aiError {
                    ErrorBanner(message: err) {
                        Task { _ = await vm.askAICouncil(forceRefresh: true) }
                    }
                }

                if let alertRes = vm.lastAlertResult {
                    AlertDispatchStatusRow(result: alertRes)
                }
            }
        }
    }

    @ViewBuilder
    private var askAIButton: some View {
        let label = HStack(spacing: Theme.Spacing.sm) {
            if vm.isAskingAI {
                ProgressView().controlSize(.small)
                Text("Consulting \(settings.aiProvider.shortLabel)…")
                    .font(.subheadline.weight(.bold))
            } else {
                Image(systemName: vm.aiOutcome == nil ? "sparkles" : "arrow.clockwise")
                    .font(.subheadline.weight(.bold))
                Text(vm.aiOutcome == nil ? "Ask the Council" : "Re-ask AI Council")
                    .font(.subheadline.weight(.bold))
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44)

        if vm.aiOutcome == nil && trading.executionMode == .paper {
            Button {
                Task { _ = await vm.askAICouncil(forceRefresh: false) }
            } label: {
                label
            }
            .buttonStyle(.glassProminent)
            .tint(Theme.violet)
            .disabled(vm.isAskingAI || !hasAIKey || vm.candles.count < 30)
        } else {
            Button {
                Task { _ = await vm.askAICouncil(forceRefresh: vm.aiOutcome != nil) }
            } label: {
                label
            }
            .buttonStyle(.glass)
            .disabled(vm.isAskingAI || !hasAIKey || vm.candles.count < 30)
        }
    }
}

// MARK: - Full screen (Control Layer Liquid Glass Close Button)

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
                .padding(.horizontal, Theme.Spacing.sm)
                .padding(.top, Theme.Spacing.xs)
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.headline)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.glass)
            .accessibilityLabel("Exit full screen")
            .padding(Theme.Spacing.md)
        }
        .onAppear { rotate(.landscapeRight) }
        .onDisappear { rotate(.portrait) }
    }

    private func rotate(_ mask: UIInterfaceOrientationMask) {
        guard let scene = UIApplication.shared.connectedScenes.first(where: { $0 is UIWindowScene }) as? UIWindowScene else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
    }
}

#Preview("Chart Screen") {
    let ud = UserDefaults(suiteName: "preview.chart") ?? .standard
    let settings = AppSettings(defaults: ud)
    let market = MarketDataService(settings: settings)
    let watchlist = WatchlistStore(market: market, settings: settings)
    let keyStore = InMemorySecretStore(initial: [AIProvider.gemini.keychainAccount: "AIza-preview-key"])
    let council = CouncilRunner(market: market, settings: settings, secretStore: keyStore)
    let portfolio = PortfolioStore(settings: settings)
    let alerts = AlertService(settings: settings, secretStore: keyStore)
    let psychology = PsychologyStore(settings: settings, secretStore: keyStore, defaults: ud)
    let trading = TradingCoordinator(settings: settings, secretStore: keyStore, defaults: ud)
    let dispatcher = AutoTradeSignalDispatcher()
    let router = AppRouter()
    NavigationStack {
        ChartScreen(symbol: "BTCUSDT", timeframe: .m15, market: .futures)
    }
    .environment(settings)
    .environment(market)
    .environment(watchlist)
    .environment(council)
    .environment(portfolio)
    .environment(alerts)
    .environment(psychology)
    .environment(trading)
    .environment(dispatcher)
    .environment(router)
    .preferredColorScheme(.dark)
}
