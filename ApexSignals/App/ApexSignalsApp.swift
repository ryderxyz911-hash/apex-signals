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

    init() {
        let container = PersistenceController.makeContainer()
        let settings = AppSettings()
        let market = MarketDataService(settings: settings)
        let watchlist = WatchlistStore(market: market, settings: settings)
        let council = CouncilRunner(market: market, settings: settings)
        let portfolio = PortfolioStore(settings: settings)
        portfolio.attach(modelContext: container.mainContext)

        let router = AppRouter()
        let scanner = ScannerService(market: market, settings: settings)
        let backtest = BacktestStore(market: market, settings: settings)
        let alerts = AlertService(settings: settings)

        let psychology = PsychologyStore(settings: settings, secretStore: KeychainSecretStore())
        psychology.attach(modelContext: container.mainContext)

        // Backfill any closed position outcomes into linked journal entries and compute initial guard snapshot.
        for closed in portfolio.closedPositions {
            psychology.syncOutcome(for: closed)
        }
        psychology.refreshDiscipline(positions: portfolio.positions, accountEquity: portfolio.stats.equity)

        portfolio.isEntryLocked = { [weak psychology, weak portfolio] in
            guard let psychology, let portfolio else { return false }
            return psychology.refreshDiscipline(
                positions: portfolio.positions,
                accountEquity: portfolio.stats.equity
            ).status.isLocked
        }
        portfolio.onPositionClosed = { [weak psychology] closed in
            psychology?.syncOutcome(for: closed)
        }
        portfolio.onPortfolioChanged = { [weak psychology] positions, equity in
            psychology?.refreshDiscipline(positions: positions, accountEquity: equity)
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
        }
        .modelContainer(modelContainer)
    }
}

struct RootView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(WatchlistStore.self) private var watchlist
    @Environment(PortfolioStore.self) private var portfolio
    @Environment(PsychologyStore.self) private var psychology
    @Environment(AppRouter.self) private var router
    @Environment(AlertService.self) private var alerts
    @Environment(\.scenePhase) private var scenePhase
    @State private var wentToBackground = false

    var body: some View {
        @Bindable var router = router
        TabView(selection: $router.selectedTab) {
            Tab("Markets", systemImage: "chart.line.uptrend.xyaxis", value: AppTab.markets) {
                MarketsView()
            }
            Tab("Council", systemImage: "person.3.sequence.fill", value: AppTab.council) {
                CouncilView()
            }
            Tab("Scanner", systemImage: "scope", value: AppTab.scanner) {
                ScannerView()
            }
            Tab("Portfolio", systemImage: "briefcase.fill", value: AppTab.portfolio) {
                PortfolioView()
            }
            Tab("Settings", systemImage: "gearshape.fill", value: AppTab.settings) {
                SettingsView()
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .tint(Theme.accent)
        .preferredColorScheme(settings.theme.colorScheme)
        .sensoryFeedback(.selection, trigger: router.selectedTab) { _, _ in settings.haptics }
        .task { await watchlist.start() }
        .task { await alerts.refreshAuthorizationStatus() }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                wentToBackground = true
                watchlist.stop()
            case .active:
                psychology.refreshDiscipline(positions: portfolio.positions, accountEquity: portfolio.stats.equity)
                if wentToBackground {
                    wentToBackground = false
                    Task { await watchlist.start() }
                    Task { await alerts.refreshAuthorizationStatus() }
                }
            default:
                break
            }
        }
        .onChange(of: psychology.config) { _, _ in
            psychology.refreshDiscipline(positions: portfolio.positions, accountEquity: portfolio.stats.equity)
        }
        .onChange(of: settings.marketType) { _, _ in
            Task { await watchlist.reload() }
        }
        .onChange(of: settings.primaryExchange) { _, _ in
            Task { await watchlist.reload() }
        }
        .onChange(of: settings.autoFallback) { _, _ in
            Task { await watchlist.reload() }
        }
    }
}
