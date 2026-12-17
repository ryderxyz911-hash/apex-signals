import SwiftUI
import SwiftData

@main
struct ApexSignalsApp: App {
    private let modelContainer: ModelContainer
    @State private var settings: AppSettings
    @State private var market: MarketDataService
    @State private var watchlist: WatchlistStore
    @State private var council: CouncilRunner
    @State private var portfolio: PortfolioStore
    @State private var router: AppRouter
    @State private var scanner: ScannerService
    @State private var backtest: BacktestStore
    @State private var alerts: AlertService
    @State private var psychology: PsychologyStore
    @State private var trading: TradingCoordinator
    @State private var autoTradeDispatcher: AutoTradeSignalDispatcher

    init() {
        let container = PersistenceController.makeContainer()
        let settings = AppSettings()
        let secretStore = KeychainSecretStore()
        let market = MarketDataService(settings: settings)
        let watchlist = WatchlistStore(market: market, settings: settings)
        let council = CouncilRunner(market: market, settings: settings)
        let portfolio = PortfolioStore(settings: settings)
        portfolio.attach(modelContext: container.mainContext)

        let router = AppRouter()
        let scanner = ScannerService(market: market, settings: settings)
        let backtest = BacktestStore(market: market, settings: settings)
        let alerts = AlertService(settings: settings)

        let psychology = PsychologyStore(settings: settings, secretStore: secretStore)
        psychology.attach(modelContext: container.mainContext)

        let trading = TradingCoordinator(
            settings: settings,
            secretStore: secretStore,
            biometric: SystemBiometricAuthenticator()
        )
        let autoTradeDispatcher = AutoTradeSignalDispatcher()

        // Backfill any closed position outcomes into linked journal entries and compute initial guard snapshot.
        for closed in portfolio.closedPositions {
            psychology.syncOutcome(for: closed)
        }
        psychology.refreshCombinedDiscipline(portfolio: portfolio, trading: trading)

        portfolio.isEntryLocked = { [weak psychology, weak portfolio, weak trading] in
            guard let psychology, let portfolio, let trading else { return false }
            return psychology.refreshCombinedDiscipline(
                portfolio: portfolio,
                trading: trading
            ).status.isLocked
        }
        portfolio.onPositionClosed = { [weak psychology] closed in
            psychology?.syncOutcome(for: closed)
        }
        portfolio.onPortfolioChanged = { [weak psychology, weak portfolio, weak trading] _, _ in
            guard let psychology, let portfolio, let trading else { return }
            psychology.refreshCombinedDiscipline(portfolio: portfolio, trading: trading)
        }

        watchlist.onTickersUpdated = { [weak portfolio] tickers in
            portfolio?.updatePrices(from: tickers)
        }

        self.modelContainer = container
        _settings = State(initialValue: settings)
        _market = State(initialValue: market)
        _watchlist = State(initialValue: watchlist)
        _council = State(initialValue: council)
        _portfolio = State(initialValue: portfolio)
        _router = State(initialValue: router)
        _scanner = State(initialValue: scanner)
        _backtest = State(initialValue: backtest)
        _alerts = State(initialValue: alerts)
        _psychology = State(initialValue: psychology)
        _trading = State(initialValue: trading)
        _autoTradeDispatcher = State(initialValue: autoTradeDispatcher)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(settings)
                .environment(market)
                .environment(watchlist)
                .environment(council)
                .environment(portfolio)
                .environment(router)
                .environment(scanner)
                .environment(backtest)
                .environment(alerts)
                .environment(psychology)
                .environment(trading)
                .environment(autoTradeDispatcher)
        }
        .modelContainer(modelContainer)
    }
}

extension PsychologyStore {
    /// Evaluates Discipline Guard across both simulated paper trades and real/testnet exchange records.
    @discardableResult
    func refreshCombinedDiscipline(
        portfolio: PortfolioStore,
        trading: TradingCoordinator,
        now: Date = .now,
        calendar: Calendar = .current
    ) -> DisciplineSnapshot {
        let combined = portfolio.positions.map { TradeOutcomeSummary(from: $0) } + trading.exportTradeOutcomes()
        return refreshDiscipline(
            trades: combined,
            accountEquity: portfolio.stats.equity,
            now: now,
            calendar: calendar
        )
    }
}

struct RootView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(WatchlistStore.self) private var watchlist
    @Environment(PortfolioStore.self) private var portfolio
    @Environment(PsychologyStore.self) private var psychology
    @Environment(TradingCoordinator.self) private var trading
    @Environment(AppRouter.self) private var router
    @Environment(AlertService.self) private var alerts
    @Environment(\.scenePhase) private var scenePhase
    @State private var wentToBackground = false

    var body: some View {
        tabView
            .tabBarMinimizeBehavior(.onScrollDown)
            .tint(Theme.accent)
            .preferredColorScheme(settings.theme.colorScheme)
            .sheet(isPresented: Binding(
                get: { !settings.hasSeenWelcome },
                set: { if !$0 { settings.hasSeenWelcome = true } }
            )) {
                WelcomeView { settings.hasSeenWelcome = true }
                    .environment(settings)
                    .presentationDetents([.large])
            }
            .sensoryFeedback(.selection, trigger: router.selectedTab) { _, _ in settings.haptics }
            .task { await watchlist.start() }
            .task { await alerts.refreshAuthorizationStatus() }
            .onChange(of: settings.marketType) { _, _ in
                Task { await watchlist.reload() }
            }
            .onChange(of: settings.primaryExchange) { _, _ in
                Task { await watchlist.reload() }
            }
            .onChange(of: settings.autoFallback) { _, _ in
                Task { await watchlist.reload() }
            }
            .modifier(RootTradingSyncModifier(wentToBackground: $wentToBackground))
    }

    private var tabView: some View {
        @Bindable var router = router
        let simple = settings.isSimple
        let signalsTitle: String = simple ? "Signals" : "Council"
        let signalsIcon: String = simple ? "bolt.circle.fill" : "person.3.sequence.fill"
        let discoverTitle: String = simple ? "Discover" : "Scanner"
        let discoverIcon: String = simple ? "sparkle.magnifyingglass" : "scope"
        return TabView(selection: $router.selectedTab) {
            Tab("Markets", systemImage: "chart.line.uptrend.xyaxis", value: AppTab.markets) {
                MarketsView()
            }
            Tab(signalsTitle, systemImage: signalsIcon, value: AppTab.council) {
                CouncilView()
            }
            Tab(discoverTitle, systemImage: discoverIcon, value: AppTab.scanner) {
                ScannerView()
            }
            Tab("Portfolio", systemImage: "briefcase.fill", value: AppTab.portfolio) {
                PortfolioView()
            }
            Tab("Settings", systemImage: "gearshape.fill", value: AppTab.settings) {
                SettingsView()
            }
        }
    }
}

private struct RootTradingSyncModifier: ViewModifier {
    @Environment(WatchlistStore.self) private var watchlist
    @Environment(PortfolioStore.self) private var portfolio
    @Environment(PsychologyStore.self) private var psychology
    @Environment(TradingCoordinator.self) private var trading
    @Environment(AlertService.self) private var alerts
    @Environment(\.scenePhase) private var scenePhase
    @Binding var wentToBackground: Bool

    func body(content: Content) -> some View {
        let lifecycleSynced = content
            .onAppear {
                trading.setForegrounded(scenePhase == .active)
                syncDisciplineAndKillSwitch()
            }
            .onChange(of: scenePhase) { _, phase in
                handleScenePhaseChange(phase)
            }
            .onChange(of: psychology.config) { _, _ in
                syncDisciplineAndKillSwitch()
            }

        lifecycleSynced
            .onChange(of: trading.receipts) { _, _ in
                syncDisciplineAndKillSwitch()
            }
            .onChange(of: trading.closedOutcomes) { _, _ in
                syncDisciplineAndKillSwitch()
            }
            .onChange(of: trading.livePositions) { _, _ in
                syncDisciplineAndKillSwitch()
            }
            .onChange(of: psychology.disciplineSnapshot.status) { _, status in
                if status.isLocked && trading.executionMode.isFullAuto && !trading.isEmergencyPaused {
                    trading.pauseAutoTrading()
                }
            }
            .onChange(of: trading.executionMode) { _, newMode in
                syncDisciplineAndKillSwitch()
                if newMode != .paper,
                   trading.hasCredentials(exchange: trading.selectedExchange, environment: newMode.environment) {
                    Task { await trading.refreshPositions() }
                }
            }
    }

    private func syncDisciplineAndKillSwitch() {
        let snap = psychology.refreshCombinedDiscipline(portfolio: portfolio, trading: trading)
        if snap.status.isLocked && trading.executionMode.isFullAuto && !trading.isEmergencyPaused {
            trading.pauseAutoTrading()
        }
    }

    private func handleScenePhaseChange(_ phase: ScenePhase) {
        trading.setForegrounded(phase == .active)
        switch phase {
        case .background:
            wentToBackground = true
            watchlist.stop()
        case .active:
            syncDisciplineAndKillSwitch()
            if wentToBackground {
                wentToBackground = false
                Task { await watchlist.start() }
                Task { await alerts.refreshAuthorizationStatus() }
                if trading.executionMode != .paper,
                   trading.hasCredentials(exchange: trading.selectedExchange, environment: trading.executionMode.environment) {
                    Task { await trading.refreshPositions() }
                }
            }
        default:
            break
        }
    }
}
