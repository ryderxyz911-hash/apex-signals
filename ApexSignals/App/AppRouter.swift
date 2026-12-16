import Foundation
import Observation

enum AppTab: Hashable {
    case markets, council, scanner, portfolio, settings
}

/// Navigation value for opening a chart from any tab.
/// Default parameters preserve full source compatibility with `ChartRoute(symbol:)`.
struct ChartRoute: Hashable {
    let symbol: String
    let timeframe: Timeframe?
    let market: MarketType?

    init(symbol: String, timeframe: Timeframe? = nil, market: MarketType? = nil) {
        self.symbol = symbol
        self.timeframe = timeframe
        self.market = market
    }
}

struct CouncilNavigationRequest: Equatable, Sendable {
    let symbol: String
    let timeframe: Timeframe?
    let market: MarketType?
}

/// Coordinates cross-tab navigation (e.g. Scanner -> Council or missing-API-key -> Settings).
@MainActor
@Observable
final class AppRouter {
    var selectedTab: AppTab = .markets
    private(set) var pendingCouncilSymbol: String?
    private(set) var pendingCouncilTimeframe: Timeframe?
    private(set) var pendingCouncilMarket: MarketType?
    /// Monotonic counter so `CouncilView.onChange` triggers even when re-opening the same pair.
    private(set) var councilRequestNonce: Int = 0

    func openCouncil(symbol: String, timeframe: Timeframe? = nil, market: MarketType? = nil) {
        pendingCouncilSymbol = symbol
        pendingCouncilTimeframe = timeframe
        pendingCouncilMarket = market
        councilRequestNonce &+= 1
        selectedTab = .council
    }

    @discardableResult
    func consumeCouncilRequest() -> CouncilNavigationRequest? {
        guard let symbol = pendingCouncilSymbol else { return nil }
        let request = CouncilNavigationRequest(
            symbol: symbol,
            timeframe: pendingCouncilTimeframe,
            market: pendingCouncilMarket
        )
        pendingCouncilSymbol = nil
        pendingCouncilTimeframe = nil
        pendingCouncilMarket = nil
        return request
    }

    func openSettings() {
        selectedTab = .settings
    }
}
