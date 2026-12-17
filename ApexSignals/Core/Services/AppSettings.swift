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
        static let experience = "experienceLevel"
        static let hasSeenWelcome = "hasSeenWelcome"
        static let haptics = "haptics"
        static let signalMode = "signalMode"
        static let enabledExperts = "enabledExperts"
        static let aiProvider = "aiProvider"
        static let aiModelPrefix = "aiModel."
        static let watchlist = "watchlist"
        static let autoTradingEnabled = "autoTradingEnabled"
        static let useAdaptiveWeights = "useAdaptiveWeights"
        static let manualWeightPrefix = "manualWeight."
        static let autoPaperTrade = "autoPaperTrade"
        static let paperStartingBalance = "paperStartingBalance"
        static let paperRiskPercent = "paperRiskPercent"
        static let showSignalOverlay = "showSignalOverlay"
        static let localAlertsEnabled = "localAlertsEnabled"
        static let telegramAlertsEnabled = "telegramAlertsEnabled"
        static let alertMinConfidence = "alertMinConfidence"
    }

    var primaryExchange: ExchangeID { didSet { defaults.set(primaryExchange.rawValue, forKey: Key.primaryExchange) } }
    var autoFallback: Bool { didSet { defaults.set(autoFallback, forKey: Key.autoFallback) } }
    var marketType: MarketType { didSet { defaults.set(marketType.rawValue, forKey: Key.marketType) } }
    var defaultTimeframe: Timeframe { didSet { defaults.set(defaultTimeframe.rawValue, forKey: Key.timeframe) } }
    var chartEngine: ChartEngine { didSet { defaults.set(chartEngine.rawValue, forKey: Key.chartEngine) } }
    var showEMA: Bool { didSet { defaults.set(showEMA, forKey: Key.showEMA) } }
    var showVolume: Bool { didSet { defaults.set(showVolume, forKey: Key.showVolume) } }
    var showSignalOverlay: Bool { didSet { defaults.set(showSignalOverlay, forKey: Key.showSignalOverlay) } }
    var theme: AppTheme { didSet { defaults.set(theme.rawValue, forKey: Key.theme) } }
    var experience: ExperienceLevel { didSet { defaults.set(experience.rawValue, forKey: Key.experience) } }
    var hasSeenWelcome: Bool { didSet { defaults.set(hasSeenWelcome, forKey: Key.hasSeenWelcome) } }
    /// True for the beginner-friendly default experience.
    var isSimple: Bool { experience == .simple }
    var haptics: Bool { didSet { defaults.set(haptics, forKey: Key.haptics) } }
    var signalMode: SignalMode { didSet { defaults.set(signalMode.rawValue, forKey: Key.signalMode) } }
    var enabledExperts: Set<Expert> {
        didSet { defaults.set(enabledExperts.map(\.rawValue).sorted(), forKey: Key.enabledExperts) }
    }
    var useAdaptiveWeights: Bool { didSet { defaults.set(useAdaptiveWeights, forKey: Key.useAdaptiveWeights) } }
    /// Manual multiplier slider per expert (0.0 ... 2.0, default 1.0).
    var manualExpertWeights: [Expert: Double] {
        didSet {
            for (expert, weight) in manualExpertWeights {
                defaults.set(weight, forKey: Key.manualWeightPrefix + expert.rawValue)
            }
        }
    }
    var autoPaperTrade: Bool { didSet { defaults.set(autoPaperTrade, forKey: Key.autoPaperTrade) } }
    var paperStartingBalance: Double { didSet { defaults.set(paperStartingBalance, forKey: Key.paperStartingBalance) } }
    var paperRiskPercent: Double { didSet { defaults.set(paperRiskPercent, forKey: Key.paperRiskPercent) } }
    var aiProvider: AIProvider { didSet { defaults.set(aiProvider.rawValue, forKey: Key.aiProvider) } }
    var aiModels: [AIProvider: String] {
        didSet { for (p, m) in aiModels { defaults.set(m, forKey: Key.aiModelPrefix + p.rawValue) } }
    }
    var watchlist: [String] { didSet { defaults.set(watchlist, forKey: Key.watchlist) } }
    /// Phase 5. Stored now so the toggle position survives updates.
    var autoTradingEnabled: Bool { didSet { defaults.set(autoTradingEnabled, forKey: Key.autoTradingEnabled) } }
    /// Incremented whenever Keychain entries change so SwiftUI views re-read Keychain status.
    var credentialsVersion: Int = 0
    var localAlertsEnabled: Bool { didSet { defaults.set(localAlertsEnabled, forKey: Key.localAlertsEnabled) } }
    var telegramAlertsEnabled: Bool { didSet { defaults.set(telegramAlertsEnabled, forKey: Key.telegramAlertsEnabled) } }
    var alertMinConfidence: Double {
        didSet {
            let clamped = alertMinConfidence.isFinite ? max(30.0, min(95.0, alertMinConfidence)) : 65.0
            if alertMinConfidence != clamped {
                alertMinConfidence = clamped
                return
            }
            defaults.set(clamped, forKey: Key.alertMinConfidence)
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        func value<T: RawRepresentable>(_ key: String, _ fallback: T) -> T where T.RawValue == String {
            defaults.string(forKey: key).flatMap(T.init(rawValue:)) ?? fallback
        }
        func bool(_ key: String, _ fallback: Bool) -> Bool {
            defaults.object(forKey: key) == nil ? fallback : defaults.bool(forKey: key)
        }
        func double(_ key: String, _ fallback: Double) -> Double {
            defaults.object(forKey: key) == nil ? fallback : defaults.double(forKey: key)
        }
        primaryExchange = value(Key.primaryExchange, ExchangeID.binance)
        autoFallback = bool(Key.autoFallback, true)
        marketType = value(Key.marketType, MarketType.futures)
        defaultTimeframe = value(Key.timeframe, Timeframe.m15)
        chartEngine = value(Key.chartEngine, ChartEngine.lightweight)
        showEMA = bool(Key.showEMA, true)
        showVolume = bool(Key.showVolume, true)
        showSignalOverlay = bool(Key.showSignalOverlay, true)
        theme = value(Key.theme, AppTheme.dark)
        experience = value(Key.experience, ExperienceLevel.simple)
        hasSeenWelcome = bool(Key.hasSeenWelcome, false)
        haptics = bool(Key.haptics, true)
        signalMode = value(Key.signalMode, SignalMode.quant)
        if let stored = defaults.stringArray(forKey: Key.enabledExperts) {
            enabledExperts = Set(stored.compactMap(Expert.init(rawValue:)))
        } else {
            enabledExperts = Set(Expert.allCases)
        }
        useAdaptiveWeights = bool(Key.useAdaptiveWeights, true)
        var loadedWeights: [Expert: Double] = [:]
        for expert in Expert.allCases {
            loadedWeights[expert] = max(0.0, min(2.0, double(Key.manualWeightPrefix + expert.rawValue, 1.0)))
        }
        manualExpertWeights = loadedWeights
        autoPaperTrade = bool(Key.autoPaperTrade, true)
        paperStartingBalance = max(100.0, double(Key.paperStartingBalance, 10_000.0))
        paperRiskPercent = max(0.25, min(5.0, double(Key.paperRiskPercent, 1.0)))
        aiProvider = value(Key.aiProvider, AIProvider.gemini)
        var models: [AIProvider: String] = [:]
        for p in AIProvider.allCases {
            models[p] = defaults.string(forKey: Key.aiModelPrefix + p.rawValue) ?? p.defaultModel
        }
        aiModels = models
        let wl = defaults.stringArray(forKey: Key.watchlist) ?? []
        watchlist = wl.isEmpty ? Symbol.defaultWatchlist : wl
        autoTradingEnabled = bool(Key.autoTradingEnabled, false)
        localAlertsEnabled = bool(Key.localAlertsEnabled, false)
        telegramAlertsEnabled = bool(Key.telegramAlertsEnabled, false)
        let rawMinConf = double(Key.alertMinConfidence, 65.0)
        alertMinConfidence = rawMinConf.isFinite ? max(30.0, min(95.0, rawMinConf)) : 65.0
    }

    func isEnabled(_ expert: Expert) -> Bool { enabledExperts.contains(expert) }

    func setExpert(_ expert: Expert, enabled: Bool) {
        if enabled { enabledExperts.insert(expert) } else { enabledExperts.remove(expert) }
    }

    func manualWeight(for expert: Expert) -> Double {
        manualExpertWeights[expert] ?? 1.0
    }

    func setManualWeight(_ value: Double, for expert: Expert) {
        manualExpertWeights[expert] = max(0.0, min(2.0, value))
    }

    func resetManualWeights() {
        var reset: [Expert: Double] = [:]
        for expert in Expert.allCases { reset[expert] = 1.0 }
        manualExpertWeights = reset
    }

    func model(for provider: AIProvider) -> String { aiModels[provider] ?? provider.defaultModel }

    func setModel(_ model: String, for provider: AIProvider) { aiModels[provider] = model }

    func bumpCredentialsVersion() {
        credentialsVersion &+= 1
    }

    /// Data sources in the order they should be tried.
    var dataSourceOrder: [ExchangeID] {
        guard autoFallback else { return [primaryExchange] }
        let others = ExchangeID.selectable.filter { $0 != primaryExchange }
        return [primaryExchange] + others + [.okx]
    }
}
