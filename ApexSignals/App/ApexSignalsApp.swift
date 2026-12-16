import SwiftUI

@main
struct ApexSignalsApp: App {
    @State private var settings: AppSettings
    @State private var market: MarketDataService
    @State private var watchlist: WatchlistStore

    init() {
        let settings = AppSettings()
        let market = MarketDataService(settings: settings)
        _settings = State(initialValue: settings)
        _market = State(initialValue: market)
        _watchlist = State(initialValue: WatchlistStore(market: market, settings: settings))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(settings)
                .environment(market)
                .environment(watchlist)
        }
    }
}

enum AppTab: Hashable {
    case markets, council, scanner, portfolio, settings
}

/// Navigation value for opening a chart from any list.
struct ChartRoute: Hashable {
    let symbol: String
}

struct RootView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(WatchlistStore.self) private var watchlist
    @Environment(\.scenePhase) private var scenePhase
    @State private var selection: AppTab = .markets
    @State private var wentToBackground = false

    var body: some View {
        TabView(selection: $selection) {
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
        .sensoryFeedback(.selection, trigger: selection) { _, _ in settings.haptics }
        .task { await watchlist.start() }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                wentToBackground = true
                watchlist.stop()
            case .active where wentToBackground:
                wentToBackground = false
                Task { await watchlist.start() }
            default:
                break
            }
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
