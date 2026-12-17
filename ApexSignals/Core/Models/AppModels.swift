import Foundation

/// Which brain produces signals. Switchable in Settings.
enum SignalMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case quant, ai
    var id: String { rawValue }
    var title: String { self == .quant ? "Quant Council" : "AI Council" }
    var subtitle: String {
        self == .quant
            ? "On-device rule-based experts. Free, offline, fully explainable."
            : "Quant numbers + AI agents debate and vote. Uses your API key, on demand."
    }
    var icon: String { self == .quant ? "cpu" : "brain.head.profile" }
}

enum ChartEngine: String, CaseIterable, Identifiable, Codable, Sendable {
    case lightweight, native, tradingView
    var id: String { rawValue }
    var title: String {
        switch self {
        case .lightweight: return "Pro (Lightweight Charts)"
        case .native: return "Native (Swift Charts)"
        case .tradingView: return "TradingView Widget"
        }
    }
    var shortTitle: String {
        switch self {
        case .lightweight: return "Pro"
        case .native: return "Native"
        case .tradingView: return "TradingView"
        }
    }
    var icon: String {
        switch self {
        case .lightweight: return "chart.bar.xaxis"
        case .native: return "swift"
        case .tradingView: return "globe"
        }
    }
}

enum AppTheme: String, CaseIterable, Identifiable, Codable, Sendable {
    case dark, light, system
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

/// How much of the app is shown. Simple is the beginner-friendly default: plain-language verdicts and a few
/// essential settings. Pro reveals the full terminal (expert votes, backtests, weights, auto-trading).
enum ExperienceLevel: String, CaseIterable, Identifiable, Codable, Sendable {
    case simple, pro
    var id: String { rawValue }
    var title: String {
        switch self {
        case .simple: return "Simple"
        case .pro: return "Pro"
        }
    }
    var icon: String {
        switch self {
        case .simple: return "sparkles"
        case .pro: return "slider.horizontal.3"
        }
    }
    var subtitle: String {
        switch self {
        case .simple: return "Clear Buy / Sell / Wait verdicts and only the essential settings."
        case .pro: return "Full terminal: expert votes, backtests, journal, weights and auto-trading."
        }
    }
}

enum AIProvider: String, CaseIterable, Identifiable, Codable, Sendable {
    case gemini, openai, anthropic, openrouter
    var id: String { rawValue }
    var title: String {
        switch self {
        case .gemini: return "Google Gemini"
        case .openai: return "OpenAI"
        case .anthropic: return "Anthropic Claude"
        case .openrouter: return "OpenRouter"
        }
    }
    var defaultModel: String {
        switch self {
        case .gemini: return "gemini-2.5-flash"
        case .openai: return "gpt-4.1-mini"
        case .anthropic: return "claude-sonnet-4-5"
        case .openrouter: return "google/gemini-2.5-flash"
        }
    }
    var keyHint: String {
        switch self {
        case .gemini: return "AIza…"
        case .openai: return "sk-…"
        case .anthropic: return "sk-ant-…"
        case .openrouter: return "sk-or-…"
        }
    }
    var keychainAccount: String { "ai.\(rawValue).key" }
}

/// The council roster. Each expert scores a market -100 (strong sell) … +100 (strong buy).
enum Expert: String, CaseIterable, Identifiable, Codable, Sendable {
    case trend, momentum, priceAction, volume, sentiment, volatility, news, risk
    var id: String { rawValue }

    var name: String {
        switch self {
        case .trend: return "Trend"
        case .momentum: return "Momentum"
        case .priceAction: return "Price Action / SMC"
        case .volume: return "Volume & Order Flow"
        case .sentiment: return "Psychology & Sentiment"
        case .volatility: return "Volatility"
        case .news: return "News"
        case .risk: return "Risk Manager"
        }
    }

    var icon: String {
        switch self {
        case .trend: return "chart.line.uptrend.xyaxis"
        case .momentum: return "speedometer"
        case .priceAction: return "square.stack.3d.up"
        case .volume: return "chart.bar.fill"
        case .sentiment: return "brain"
        case .volatility: return "waveform.path.ecg"
        case .news: return "newspaper"
        case .risk: return "shield.lefthalf.filled"
        }
    }

    var inputs: String {
        switch self {
        case .trend: return "EMA 20/50/200, Supertrend, ADX, higher-timeframe alignment"
        case .momentum: return "RSI, MACD, Stoch RSI, divergences"
        case .priceAction: return "S/R, BOS/CHoCH, order blocks, FVGs, liquidity sweeps, candle patterns"
        case .volume: return "Volume spikes, VWAP, OBV, CVD, order-book imbalance"
        case .sentiment: return "Fear & Greed, funding, open interest, long/short ratio, liquidations"
        case .volatility: return "Bollinger Bands, ATR, squeeze breakouts"
        case .news: return "Crypto headlines read by the AI (AI Council only)"
        case .risk: return "Veto power: R:R ≥ 1.5, chop filter, timeframe conflicts, ATR stops"
        }
    }

    var aiOnly: Bool { self == .news }
    var hasVeto: Bool { self == .risk }
}
