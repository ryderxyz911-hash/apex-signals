import Foundation
import Observation

/// User preferences, persisted to UserDefaults. Secrets go to the Keychain, never here.
@MainActor
@Observable
final class AppSettings {
    @ObservationIgnored private let defaults: UserDefaults

    private enum Key {
        static let primaryExchange = "primaryExchange"
        static let autoFallback = "autoFallback"
        static let marketType = "marketType"
        static let timeframe = "defaultTimeframe"
        static let chartEngine = "chartEngine"
        static let showEMA = "showEMA"
        static let showVolume = "showVolume"
        static let theme = "theme"
        static let haptics = "haptics"
        static let signalMode = "signalMode"
        static let enabledExperts = "enabledExperts"
        static let aiProvider = "aiProvider"
        static let aiModelPrefix = "aiModel."
        static let watchlist = "watchlist"
        static let autoTradingEnabled = "autoTradingEnabled"
    }

    var primaryExchange: ExchangeID { didSet { defaults.set(primaryExchange.rawValue, forKey: Key.primaryExchange) } }
    var autoFallback: Bool { didSet { defaults.set(autoFallback, forKey: Key.autoFallback) } }
    var marketType: MarketType { didSet { defaults.set(marketType.rawValue, forKey: Key.marketType) } }
    var defaultTimeframe: Timeframe { didSet { defaults.set(defaultTimeframe.rawValue, forKey: Key.timeframe) } }
    var chartEngine: ChartEngine { didSet { defaults.set(chartEngine.rawValue, forKey: Key.chartEngine) } }
    var showEMA: Bool { didSet { defaults.set(showEMA, forKey: Key.showEMA) } }
    var showVolume: Bool { didSet { defaults.set(showVolume, forKey: Key.showVolume) } }
    var theme: AppTheme { didSet { defaults.set(theme.rawValue, forKey: Key.theme) } }
    var haptics: Bool { didSet { defaults.set(haptics, forKey: Key.haptics) } }
    var signalMode: SignalMode { didSet { defaults.set(signalMode.rawValue, forKey: Key.signalMode) } }
    var enabledExperts: Set<Expert> {
        didSet { defaults.set(enabledExperts.map(\.rawValue).sorted(), forKey: Key.enabledExperts) }
    }
    var aiProvider: AIProvider { didSet { defaults.set(aiProvider.rawValue, forKey: Key.aiProvider) } }
    var aiModels: [AIProvider: String] {
        didSet { for (p, m) in aiModels { defaults.set(m, forKey: Key.aiModelPrefix + p.rawValue) } }
    }
    var watchlist: [String] { didSet { defaults.set(watchlist, forKey: Key.watchlist) } }
    /// Phase 5. Stored now so the toggle position survives updates.
    var autoTradingEnabled: Bool { didSet { defaults.set(autoTradingEnabled, forKey: Key.autoTradingEnabled) } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        func value<T: RawRepresentable>(_ key: String, _ fallback: T) -> T where T.RawValue == String {
            defaults.string(forKey: key).flatMap(T.init(rawValue:)) ?? fallback
        }
        func bool(_ key: String, _ fallback: Bool) -> Bool {
            defaults.object(forKey: key) == nil ? fallback : defaults.bool(forKey: key)
        }
        primaryExchange = value(Key.primaryExchange, ExchangeID.binance)
        autoFallback = bool(Key.autoFallback, true)
        marketType = value(Key.marketType, MarketType.futures)
        defaultTimeframe = value(Key.timeframe, Timeframe.m15)
        chartEngine = value(Key.chartEngine, ChartEngine.lightweight)
        showEMA = bool(Key.showEMA, true)
        showVolume = bool(Key.showVolume, true)
        theme = value(Key.theme, AppTheme.dark)
        haptics = bool(Key.haptics, true)
        signalMode = value(Key.signalMode, SignalMode.quant)
        if let stored = defaults.stringArray(forKey: Key.enabledExperts) {
            enabledExperts = Set(stored.compactMap(Expert.init(rawValue:)))
        } else {
            enabledExperts = Set(Expert.allCases)
        }
        aiProvider = value(Key.aiProvider, AIProvider.gemini)
        var models: [AIProvider: String] = [:]
        for p in AIProvider.allCases {
            models[p] = defaults.string(forKey: Key.aiModelPrefix + p.rawValue) ?? p.defaultModel
        }
        aiModels = models
        let wl = defaults.stringArray(forKey: Key.watchlist) ?? []
        watchlist = wl.isEmpty ? Symbol.defaultWatchlist : wl
        autoTradingEnabled = bool(Key.autoTradingEnabled, false)
    }

    func isEnabled(_ expert: Expert) -> Bool { enabledExperts.contains(expert) }

    func setExpert(_ expert: Expert, enabled: Bool) {
        if enabled { enabledExperts.insert(expert) } else { enabledExperts.remove(expert) }
    }

    func model(for provider: AIProvider) -> String { aiModels[provider] ?? provider.defaultModel }

    func setModel(_ model: String, for provider: AIProvider) { aiModels[provider] = model }

    /// Data sources in the order they should be tried.
    var dataSourceOrder: [ExchangeID] {
        guard autoFallback else { return [primaryExchange] }
        let others = ExchangeID.selectable.filter { $0 != primaryExchange }
        return [primaryExchange] + others + [.okx]
    }
}
