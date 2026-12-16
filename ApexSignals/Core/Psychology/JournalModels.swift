import Foundation

// MARK: - Trade Journal Domain Models

/// Emotional state tag recorded before or during a trade.
enum TradingMood: String, CaseIterable, Identifiable, Codable, Sendable {
    case calm
    case confident
    case fomo
    case fearful
    case tilted
    case revenge
    case patient

    var id: String { rawValue }

    /// Marks negative behavioral states associated with emotional trading leaks.
    var isEmotionalLeak: Bool {
        switch self {
        case .fomo, .fearful, .tilted, .revenge:
            return true
        case .calm, .confident, .patient:
            return false
        }
    }

    var displayName: String {
        switch self {
        case .calm: return "Calm"
        case .confident: return "Confident"
        case .fomo: return "FOMO"
        case .fearful: return "Fearful"
        case .tilted: return "Tilted"
        case .revenge: return "Revenge"
        case .patient: return "Patient"
        }
    }

    var sfSymbol: String {
        switch self {
        case .calm: return "wind"
        case .confident: return "checkmark.seal.fill"
        case .fomo: return "flame.fill"
        case .fearful: return "exclamationmark.shield.fill"
        case .tilted: return "bolt.trianglebadge.exclamationmark.fill"
        case .revenge: return "arrow.uturn.backward.circle.fill"
        case .patient: return "hourglass"
        }
    }
}

/// Pre-trade checklist item embedded in each `JournalEntry`.
struct JournalChecklistItem: Identifiable, Hashable, Codable, Sendable {
    let id: UUID
    var title: String
    var isChecked: Bool

    init(id: UUID = UUID(), title: String, isChecked: Bool = false) {
        self.id = id
        self.title = title
        self.isChecked = isChecked
    }

    private static let defaultTitles: [String] = [
        "Higher-timeframe trend & structure aligned",
        "Stop-loss placed at clear invalidation level",
        "Position sized within max risk % limit",
        "Risk-to-reward meets minimum 1.5R plan",
        "Calm emotional state — no FOMO or revenge"
    ]

    static let defaults: [JournalChecklistItem] = defaultTitles.map {
        JournalChecklistItem(id: UUID(), title: $0, isChecked: false)
    }

    static func freshDefaults() -> [JournalChecklistItem] {
        defaultTitles.map { JournalChecklistItem(id: UUID(), title: $0, isChecked: false) }
    }
}

/// Structured pre-trade plan and post-trade psychological reflection record.
/// Keep exact 17-field memberwise order and mutable editable properties (no custom `init` in struct body).
struct JournalEntry: Identifiable, Hashable, Codable, Sendable {
    let id: UUID
    let createdAt: Date
    var updatedAt: Date
    let positionID: UUID?
    let signalID: UUID?
    let symbol: String
    let market: MarketType
    let timeframe: Timeframe
    let side: SignalSide
    var mood: TradingMood
    var preTradeThesis: String
    var checklist: [JournalChecklistItem]
    var postTradeReflection: String
    var lessonLearned: String
    var slDisciplineFollowed: Bool
    var outcomePnL: Double?
    var outcomeR: Double?
}

extension JournalEntry {
    var checklistCompletionRatio: Double {
        guard !checklist.isEmpty else { return 0.0 }
        let checked = checklist.filter(\.isChecked).count
        return Double(checked) / Double(checklist.count)
    }

    init(
        from position: PaperPosition,
        mood: TradingMood = .calm,
        preTradeThesis: String = "",
        checklist: [JournalChecklistItem] = JournalChecklistItem.freshDefaults(),
        postTradeReflection: String = "",
        lessonLearned: String = "",
        slDisciplineFollowed: Bool = true,
        now: Date = .now
    ) {
        self.id = UUID()
        self.createdAt = now
        self.updatedAt = now
        self.positionID = position.id
        self.signalID = position.signalID
        self.symbol = position.symbol
        self.market = position.market
        self.timeframe = position.timeframe
        self.side = position.side
        self.mood = mood
        self.preTradeThesis = preTradeThesis
        self.checklist = checklist
        self.postTradeReflection = postTradeReflection
        self.lessonLearned = lessonLearned
        self.slDisciplineFollowed = slDisciplineFollowed
        self.outcomePnL = position.isOpen ? nil : position.realizedPnL
        self.outcomeR = position.isOpen ? nil : position.rMultiple
    }

    init(
        from signal: CouncilSignal,
        mood: TradingMood = .calm,
        preTradeThesis: String = "",
        checklist: [JournalChecklistItem] = JournalChecklistItem.freshDefaults(),
        now: Date = .now
    ) {
        self.id = UUID()
        self.createdAt = now
        self.updatedAt = now
        self.positionID = nil
        self.signalID = signal.id
        self.symbol = signal.symbol
        self.market = signal.market
        self.timeframe = signal.timeframe
        self.side = signal.side != .neutral ? signal.side : signal.proposedSide
        self.mood = mood
        self.preTradeThesis = preTradeThesis
        self.checklist = checklist
        self.postTradeReflection = ""
        self.lessonLearned = ""
        self.slDisciplineFollowed = true
        self.outcomePnL = nil
        self.outcomeR = nil
    }
}

/// Filter category for the trade journal feed.
enum JournalOutcomeFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case wins
    case losses
    case unlinked

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .all: return "All"
        case .wins: return "Wins"
        case .losses: return "Losses"
        case .unlinked: return "Unlinked"
        }
    }
}

/// Aggregated win-rate & P&L performance grouped by `TradingMood`.
struct MoodPerformanceStat: Identifiable, Equatable, Sendable {
    var id: String { mood.rawValue }
    let mood: TradingMood
    let totalEntries: Int
    let closedCount: Int
    let wins: Int
    let losses: Int
    let winRatePercent: Double
    let averagePnL: Double
    let totalPnL: Double
}

// MARK: - Journal Analytics & Filtering

enum JournalAnalytics {
    /// Computes mood-vs-win-rate breakdown deterministically ordered by `totalEntries` desc, then `mood.rawValue` asc.
    static func moodBreakdown(entries: [JournalEntry]) -> [MoodPerformanceStat] {
        guard !entries.isEmpty else { return [] }

        let grouped = Dictionary(grouping: entries, by: \.mood)
        let stats: [MoodPerformanceStat] = grouped.map { mood, group in
            let closedPnLs: [Double] = group.compactMap { entry in
                guard let pnl = entry.outcomePnL, pnl.isFinite else { return nil }
                return pnl
            }
            let closedCount = closedPnLs.count
            let wins = closedPnLs.filter { $0 > 0 }.count
            let losses = closedPnLs.filter { $0 < 0 }.count
            let decided = wins + losses
            let winRate = decided > 0 ? (Double(wins) / Double(decided)) * 100.0 : 0.0
            let rawTotal = closedPnLs.reduce(0.0, +)
            let totalPnL = rawTotal.isFinite ? rawTotal : 0.0
            let rawAverage = closedCount > 0 ? totalPnL / Double(closedCount) : 0.0
            let averagePnL = rawAverage.isFinite ? rawAverage : 0.0

            return MoodPerformanceStat(
                mood: mood,
                totalEntries: group.count,
                closedCount: closedCount,
                wins: wins,
                losses: losses,
                winRatePercent: winRate.isFinite ? winRate : 0.0,
                averagePnL: averagePnL,
                totalPnL: totalPnL
            )
        }

        return stats.sorted { lhs, rhs in
            if lhs.totalEntries != rhs.totalEntries {
                return lhs.totalEntries > rhs.totalEntries
            }
            return lhs.mood.rawValue < rhs.mood.rawValue
        }
    }

    /// Filters journal entries by optional mood, outcome category, and case-insensitive search query.
    static func filter(
        entries: [JournalEntry],
        mood: TradingMood?,
        outcomeFilter: JournalOutcomeFilter,
        query: String
    ) -> [JournalEntry] {
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        return entries.filter { entry in
            if let mood, entry.mood != mood {
                return false
            }

            switch outcomeFilter {
            case .all:
                break
            case .wins:
                guard let pnl = entry.outcomePnL, pnl.isFinite, pnl > 0 else { return false }
            case .losses:
                guard let pnl = entry.outcomePnL, pnl.isFinite, pnl < 0 else { return false }
            case .unlinked:
                guard entry.positionID == nil && entry.outcomePnL == nil else { return false }
            }

            if !normalizedQuery.isEmpty {
                let matchesText =
                    entry.symbol.lowercased().contains(normalizedQuery)
                    || entry.preTradeThesis.lowercased().contains(normalizedQuery)
                    || entry.postTradeReflection.lowercased().contains(normalizedQuery)
                    || entry.lessonLearned.lowercased().contains(normalizedQuery)
                if !matchesText {
                    return false
                }
            }

            return true
        }
    }
}
