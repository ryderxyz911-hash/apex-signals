import SwiftUI

/// Live Expert Council tab: evaluate any pair + timeframe with on-device Quant Council,
/// optionally trigger on-demand AI Council debate + headlines, inspect Risk Manager plans,
/// derivatives sentiment, and expandable expert votes.
struct CouncilView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(CouncilRunner.self) private var council
    @Environment(PortfolioStore.self) private var portfolio
    @Environment(WatchlistStore.self) private var watchlist
    @Environment(AlertService.self) private var alerts
    @Environment(PsychologyStore.self) private var psychology
    @Environment(TradingCoordinator.self) private var trading
    @Environment(AutoTradeSignalDispatcher.self) private var autoTradeDispatcher
    @Environment(AppRouter.self) private var router
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var selectedSymbol: String = "BTCUSDT"
    @State private var selectedTimeframe: Timeframe = .m15
    @State private var selectedMarket: MarketType = .futures
    @State private var didSyncDefaults = false
    @State private var lastAlertResult: AlertDispatchResult?
    @State private var pendingWarningSignal: CouncilSignal? = nil
    @State private var showWarningConfirm = false
    @State private var orderConfirmationSignal: CouncilSignal? = nil

    private var availableSymbols: [String] {
        var list = watchlist.symbols
        if !list.contains(selectedSymbol) { list.insert(selectedSymbol, at: 0) }
        return list
    }

    private var evaluationKey: String {
        "\(selectedSymbol)-\(selectedTimeframe.rawValue)-\(selectedMarket.rawValue)"
    }

    private var quantResult: CouncilAnalysisResult? {
        council.cachedResult(symbol: selectedSymbol, market: selectedMarket, timeframe: selectedTimeframe)
    }

    private var aiOutcome: AICouncilOutcome? {
        council.cachedAIOutcome(symbol: selectedSymbol, market: selectedMarket, timeframe: selectedTimeframe)
    }

    private var showingAIOutcome: Bool {
        settings.signalMode == .ai && aiOutcome != nil
    }

    private var displayedSignal: CouncilSignal? {
        showingAIOutcome ? aiOutcome?.signal : quantResult?.signal
    }

    private var isEvaluatingQuant: Bool {
        council.isEvaluating.contains(
            CouncilRunner.cacheKey(symbol: selectedSymbol, market: selectedMarket, timeframe: selectedTimeframe)
        )
    }

    private var isAskingAI: Bool {
        council.isAskingAI(symbol: selectedSymbol, market: selectedMarket, timeframe: selectedTimeframe)
    }

    private var aiErrorMessage: String? {
        council.aiError(symbol: selectedSymbol, market: selectedMarket, timeframe: selectedTimeframe)
    }

    private var hasAIKey: Bool {
        _ = settings.credentialsVersion
        return !(council.secretStore.get(settings.aiProvider.keychainAccount)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty
    }

    private var hasOpenPaper: Bool {
        portfolio.openPositions.contains {
            $0.symbol == selectedSymbol && $0.market == selectedMarket && $0.timeframe == selectedTimeframe
        }
    }

    private var engineBadgeStyle: EngineModeBadge.Style {
        if settings.signalMode == .quant {
            return .quant
        }
        if let ai = aiOutcome {
            return .ai(provider: ai.provider, fromCache: ai.fromCache)
        }
        return hasAIKey ? .aiReady(provider: settings.aiProvider) : .aiKeyNeeded
    }

    var body: some View {
        @Bindable var settings = settings
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: Theme.Spacing.md) {
                    pairSelectorBar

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

                    if !settings.isSimple || settings.signalMode == .ai {
                        signalEngineCard(mode: $settings.signalMode)
                    }

                    if let signal = displayedSignal {
                        ConfidenceGaugeCard(
                            signal: signal,
                            isEvaluating: isEvaluatingQuant || isAskingAI,
                            onPaperTrade: { requestPaperTrade(for: signal) },
                            hasOpenPaperTrade: hasOpenPaper,
                            disciplineStatus: psychology.disciplineSnapshot.status,
                            executionMode: trading.executionMode,
                            onSemiAutoTrade: trading.executionMode.isSemiAuto ? {
                                orderConfirmationSignal = signal
                            } : nil
                        )
                    } else if isEvaluatingQuant {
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

                    if showingAIOutcome, let ai = aiOutcome {
                        AIModeratorSummaryCard(outcome: ai)
                        if !ai.headlines.isEmpty {
                            NewsHeadlinesCard(headlines: ai.headlines)
                        }
                    }

                    if settings.isSimple {
                        simpleExpertsDisclosure
                    } else {
                        if let context = quantResult?.context {
                            MarketContextStrip(context: context)
                        }

                        expertVotesSection

                        Text("Tap any expert card to inspect its full reasoning and indicator metrics. Weights adapt automatically to each expert's rolling 50-signal win rate and can be overridden in Settings.")
                            .font(.caption).foregroundStyle(.secondary)
                            .padding(.horizontal, Theme.Spacing.xs)
                    }
                }
                .padding(.horizontal, Theme.Spacing.lg)
                .padding(.bottom, Theme.Spacing.xxl)
            }
            .background(AppBackground())
            .navigationTitle(settings.isSimple ? "Signals" : "Expert Council")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink(value: ChartRoute(symbol: selectedSymbol, timeframe: selectedTimeframe, market: selectedMarket)) {
                        Image(systemName: "chart.xyaxis.line")
                    }
                    .accessibilityLabel("Open \(Symbol.base(of: selectedSymbol)) chart")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { Task { await evaluateNow() } } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(isEvaluatingQuant)
                    .accessibilityLabel("Refresh Quant Council")
                }
            }
            .navigationDestination(for: ChartRoute.self) { route in
                ChartScreen(
                    symbol: route.symbol,
                    timeframe: route.timeframe ?? selectedTimeframe,
                    market: route.market ?? selectedMarket
                )
            }
            .refreshable { await evaluateNow() }
            .onAppear {
                applyPendingCouncilRequest()
                refreshDiscipline()
            }
            .onChange(of: router.councilRequestNonce) { _, _ in
                applyPendingCouncilRequest()
            }
            .onChange(of: settings.marketType) { _, newMarket in
                selectedMarket = newMarket
            }
            .onChange(of: evaluationKey) { _, _ in
                lastAlertResult = nil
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
            .sheet(item: $orderConfirmationSignal) { signal in
                OrderConfirmationSheet(signal: signal)
            }
            .task(id: evaluationKey) {
                if !didSyncDefaults {
                    didSyncDefaults = true
                    let prevKey = evaluationKey
                    if let req = router.consumeCouncilRequest() {
                        selectedSymbol = req.symbol
                        selectedTimeframe = req.timeframe ?? settings.defaultTimeframe
                        selectedMarket = req.market ?? settings.marketType
                    } else {
                        selectedSymbol = watchlist.symbols.first ?? "BTCUSDT"
                        selectedTimeframe = settings.defaultTimeframe
                        selectedMarket = settings.marketType
                    }
                    if evaluationKey != prevKey {
                        return
                    }
                }
                await evaluateNow()
            }
            .sensoryFeedback(.selection, trigger: selectedSymbol) { _, _ in settings.haptics }
            .sensoryFeedback(.selection, trigger: selectedTimeframe) { _, _ in settings.haptics }
        }
    }

    /// Simple mode keeps the expert breakdown one tap away instead of showing eight cards by default.
    private var simpleExpertsDisclosure: some View {
        DisclosureGroup {
            VStack(spacing: Theme.Spacing.md) {
                if let context = quantResult?.context {
                    MarketContextStrip(context: context)
                }
                expertVotesSection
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
    }

    @ViewBuilder
    private var expertVotesSection: some View {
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
        let activeMode: SignalMode = showingAIOutcome ? .ai : settings.signalMode
        ForEach(Expert.allCases) { expert in
            let vote = displayedSignal?.votes.first(where: { $0.expert == expert })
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
                mode: activeMode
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

    private func signalEngineCard(mode: Binding<SignalMode>) -> some View {
        SurfaceCard(cornerRadius: Theme.Radius.card, padding: Theme.Spacing.lg) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                HStack(spacing: Theme.Spacing.sm) {
                    Text("Signal engine").font(.subheadline.weight(.semibold))
                    Text(selectedMarket.shortLabel)
                        .font(.caption2.weight(.heavy))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, Theme.Spacing.sm)
                        .padding(.vertical, 2)
                        .background(Theme.surfaceElevated, in: .capsule)
                    ExecutionModeBadge(
                        mode: trading.executionMode,
                        isPaused: trading.isEmergencyPaused,
                        compact: true
                    )
                    Spacer(minLength: Theme.Spacing.xs)
                    EngineModeBadge(style: engineBadgeStyle)
                }

                Picker("Mode", selection: mode) {
                    ForEach(SignalMode.allCases) { Label($0.title, systemImage: $0.icon).tag($0) }
                }
                .pickerStyle(.segmented)

                Text(settings.signalMode == .quant
                     ? "All 7 quant experts + Risk Manager veto run on-device with multi-timeframe confirmation."
                     : "Uses \(settings.aiProvider.title) (\(settings.model(for: settings.aiProvider))) + live crypto headlines on demand. Cached per candle close; Risk Manager veto always enforced.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if settings.signalMode == .ai {
                    askAIButton

                    if !hasAIKey {
                        HStack(alignment: .center, spacing: Theme.Spacing.md) {
                            Image(systemName: "key.fill")
                                .foregroundStyle(Theme.amber)
                                .accessibilityHidden(true)
                            Text("Add your \(settings.aiProvider.title) API key in Settings to run AI Council.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: Theme.Spacing.xs)
                            Button {
                                router.openSettings()
                            } label: {
                                Text("Settings")
                                    .font(.caption.weight(.semibold))
                                    .frame(minWidth: 44, minHeight: 44)
                            }
                            .buttonStyle(.glass)
                        }
                    }

                    if let aiErr = aiErrorMessage {
                        ErrorBanner(message: aiErr) {
                            Task { await askAINow(forceRefresh: true) }
                        }
                    }
                }

                if let alertRes = lastAlertResult {
                    AlertDispatchStatusRow(result: alertRes)
                }
            }
        }
    }

    @ViewBuilder
    private var askAIButton: some View {
        let buttonLabel = HStack(spacing: Theme.Spacing.sm) {
            if isAskingAI {
                ProgressView().controlSize(.small)
                Text("Consulting \(settings.aiProvider.shortLabel)…")
                    .font(.subheadline.weight(.bold))
            } else {
                Image(systemName: aiOutcome == nil ? "sparkles" : "arrow.clockwise")
                    .font(.subheadline.weight(.bold))
                Text(aiOutcome == nil ? "Ask the Council" : "Re-ask Council (Fresh)")
                    .font(.subheadline.weight(.bold))
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44)

        if aiOutcome == nil && trading.executionMode == .paper {
            Button {
                Task { await askAINow(forceRefresh: false) }
            } label: {
                buttonLabel
            }
            .buttonStyle(.glassProminent)
            .tint(Theme.violet)
            .disabled(isAskingAI || !hasAIKey)
        } else {
            Button {
                Task { await askAINow(forceRefresh: aiOutcome != nil) }
            } label: {
                buttonLabel
            }
            .buttonStyle(.glass)
            .disabled(isAskingAI || !hasAIKey)
        }
    }

    private var pairSelectorBar: some View {
        VStack(spacing: Theme.Spacing.sm) {
            ScrollView(.horizontal, showsIndicators: false) {
                GlassEffectContainer(spacing: Theme.Spacing.sm) {
                    HStack(spacing: Theme.Spacing.sm) {
                        ForEach(availableSymbols, id: \.self) { sym in
                            let cached = council.cachedSignal(symbol: sym, market: selectedMarket, timeframe: selectedTimeframe)
                            Button {
                                if reduceMotion {
                                    selectedSymbol = sym
                                } else {
                                    withAnimation(.snappy(duration: 0.22)) { selectedSymbol = sym }
                                }
                            } label: {
                                HStack(spacing: Theme.Spacing.xs) {
                                    Text(Symbol.base(of: sym)).font(.subheadline.weight(.bold))
                                    if let cached, cached.side != .neutral || cached.isVetoed {
                                        Image(systemName: cached.isVetoed ? "hand.raised.fill" : cached.side.icon)
                                            .font(.caption2.weight(.bold))
                                            .foregroundStyle(sym == selectedSymbol ? Color.black : cached.accentColor)
                                            .accessibilityHidden(true)
                                    }
                                }
                            }
                            .buttonStyle(GlassChipStyle(selected: sym == selectedSymbol))
                            .accessibilityLabel(pairChipAccessibilityLabel(for: sym, cached: cached))
                        }
                    }
                    .padding(.horizontal, Theme.Spacing.xs)
                }
            }
            .scrollClipDisabled()

            TimeframeBar(selection: $selectedTimeframe)
        }
    }

    private func pairChipAccessibilityLabel(for sym: String, cached: CouncilSignal?) -> String {
        let base = Symbol.base(of: sym)
        guard let cached else { return base }
        if cached.isVetoed { return "\(base), vetoed signal" }
        if cached.side == .neutral { return base }
        return "\(base), \(cached.side.label), \(Int(cached.confidence.rounded())) percent confidence"
    }

    private func applyPendingCouncilRequest() {
        guard let req = router.consumeCouncilRequest() else { return }
        let hadSynced = didSyncDefaults
        didSyncDefaults = true
        selectedSymbol = req.symbol
        if let tf = req.timeframe {
            selectedTimeframe = tf
        } else if !hadSynced {
            selectedTimeframe = settings.defaultTimeframe
        }
        if let m = req.market {
            selectedMarket = m
        } else if !hadSynced {
            selectedMarket = settings.marketType
        }
    }

    /// Strictly Quant-only (NEVER calls `askAICouncil`).
    private func evaluateNow() async {
        let reqSym = selectedSymbol
        let reqTF = selectedTimeframe
        let reqMkt = selectedMarket
        let weights = portfolio.effectiveWeights(symbol: reqSym, timeframe: reqTF)
        if let res = await council.evaluate(
            symbol: reqSym,
            timeframe: reqTF,
            market: reqMkt,
            weights: weights
        ) {
            guard !Task.isCancelled else { return }
            portfolio.recordSignal(res.signal, allowAutoPaperTrade: trading.executionMode == .paper)
            await autoTradeDispatcher.evaluateIfFullAuto(
                signal: res.signal,
                trading: trading,
                portfolio: portfolio,
                psychology: psychology,
                settings: settings
            )
            if res.signal.isActionable {
                let alertRes = await alerts.handleSignal(res.signal)
                if selectedSymbol == reqSym && selectedTimeframe == reqTF && selectedMarket == reqMkt {
                    lastAlertResult = alertRes
                }
            }
        }
    }

    /// Strictly manual trigger from "Ask the Council" button.
    private func askAINow(forceRefresh: Bool) async {
        let reqSym = selectedSymbol
        let reqTF = selectedTimeframe
        let reqMkt = selectedMarket
        let weights = portfolio.effectiveWeights(symbol: reqSym, timeframe: reqTF)
        if let outcome = await council.askAICouncil(
            symbol: reqSym,
            timeframe: reqTF,
            market: reqMkt,
            weights: weights,
            forceRefresh: forceRefresh
        ) {
            portfolio.recordSignal(outcome.signal, allowAutoPaperTrade: trading.executionMode == .paper)
            if !outcome.fromCache {
                await autoTradeDispatcher.evaluateIfFullAuto(
                    signal: outcome.signal,
                    trading: trading,
                    portfolio: portfolio,
                    psychology: psychology,
                    settings: settings
                )
            }
            if outcome.signal.isActionable {
                let alertRes = await alerts.handleSignal(outcome.signal)
                if selectedSymbol == reqSym && selectedTimeframe == reqTF && selectedMarket == reqMkt {
                    lastAlertResult = alertRes
                }
            }
        }
    }
}

#Preview("Expert Council") {
    let ud = UserDefaults(suiteName: "preview.council") ?? .standard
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
    CouncilView()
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
