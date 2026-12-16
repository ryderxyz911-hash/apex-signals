import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Observation)
import Observation
#endif
#if canImport(SwiftData)
import SwiftData
#endif

/// Coordinates Discipline Guard evaluation, Trade Journal CRUD (persisted to SwiftData on Apple platforms),
/// and manual-only locally cached Weekly AI Review generation.
@MainActor
@Observable
final class PsychologyStore {
    @ObservationIgnored let settings: AppSettings
    @ObservationIgnored let secretStore: any SecretStore
    @ObservationIgnored let reviewService: WeeklyAIReviewService
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var reviewGeneration: UInt64 = 0
    #if canImport(SwiftData)
    @ObservationIgnored private var modelContext: ModelContext?
    #endif

    private enum StorageKeys {
        static let disciplineConfig = "psychology.disciplineConfig"
        static let cachedWeeklyReview = "psychology.cachedWeeklyReview"
    }

    var config: DisciplineConfig {
        didSet { persistConfig() }
    }

    private(set) var disciplineSnapshot: DisciplineSnapshot = .clear
    private(set) var entries: [JournalEntry] = []
    private(set) var cachedReview: WeeklyAIReview?
    private(set) var isGeneratingReview: Bool = false
    private(set) var reviewError: String?
    private(set) var lastReviewWasCacheHit: Bool = false

    init(
        settings: AppSettings? = nil,
        secretStore: any SecretStore = KeychainSecretStore(),
        reviewService: WeeklyAIReviewService = WeeklyAIReviewService(),
        defaults: UserDefaults = .standard
    ) {
        self.settings = settings ?? AppSettings(defaults: defaults)
        self.secretStore = secretStore
        self.reviewService = reviewService
        self.defaults = defaults

        if let data = defaults.data(forKey: StorageKeys.disciplineConfig),
           let decoded = try? JSONDecoder().decode(DisciplineConfig.self, from: data) {
            self.config = decoded
        } else {
            self.config = DisciplineConfig()
        }

        if let data = defaults.data(forKey: StorageKeys.cachedWeeklyReview),
           let decoded = try? JSONDecoder().decode(WeeklyAIReview.self, from: data) {
            self.cachedReview = decoded
        } else {
            self.cachedReview = nil
        }
    }

    // MARK: - SwiftData Attachment

    #if canImport(SwiftData)
    func attach(modelContext: ModelContext) {
        self.modelContext = modelContext
        loadEntriesFromStore()
    }

    private func loadEntriesFromStore() {
        guard let ctx = modelContext else { return }
        if let records = try? ctx.fetch(FetchDescriptor<JournalEntryRecord>(
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )) {
            entries = sortEntries(records.map { $0.toJournalEntry() })
        }
    }
    #endif

    // MARK: - Discipline Guard

    @discardableResult
    func refreshDiscipline(
        trades: [TradeOutcomeSummary],
        accountEquity: Double,
        now: Date = .now,
        calendar: Calendar = .current
    ) -> DisciplineSnapshot {
        let snapshot = DisciplineGuard.evaluate(
            trades: trades,
            accountEquity: accountEquity,
            config: config,
            now: now,
            calendar: calendar
        )
        if disciplineSnapshot != snapshot {
            disciplineSnapshot = snapshot
        }
        return snapshot
    }

    @discardableResult
    func refreshDiscipline(
        positions: [PaperPosition],
        accountEquity: Double,
        now: Date = .now,
        calendar: Calendar = .current
    ) -> DisciplineSnapshot {
        refreshDiscipline(
            trades: positions.map { TradeOutcomeSummary(from: $0) },
            accountEquity: accountEquity,
            now: now,
            calendar: calendar
        )
    }

    func validateStopLossChange(
        side: SignalSide,
        entry: Double,
        currentSL: Double,
        proposedSL: Double?
    ) -> String? {
        guard config.isEnabled, config.warnOnStopLossWidenOrRemove else { return nil }
        return DisciplineGuard.validateStopLossChange(
            side: side,
            entry: entry,
            currentSL: currentSL,
            proposedSL: proposedSL
        )
    }

    // MARK: - Trade Journal CRUD & Analytics

    func saveEntry(_ entry: JournalEntry) {
        if let idx = entries.firstIndex(where: { $0.id == entry.id }) {
            entries[idx] = entry
        } else {
            entries.append(entry)
        }
        entries = sortEntries(entries)
        lastReviewWasCacheHit = false
        persistUpsertEntry(entry)
    }

    func deleteEntry(id: UUID) {
        let previousCount = entries.count
        entries.removeAll { $0.id == id }
        if entries.count != previousCount {
            lastReviewWasCacheHit = false
        }
        persistDeleteEntry(id: id)
    }

    func entry(forPositionID positionID: UUID) -> JournalEntry? {
        entries.first { $0.positionID == positionID }
    }

    func syncOutcome(for position: PaperPosition, now: Date = .now) {
        guard !position.isOpen,
              position.realizedPnL.isFinite,
              position.rMultiple.isFinite,
              var existing = entry(forPositionID: position.id) else { return }
        let newPnL = position.realizedPnL
        let newR = position.rMultiple
        if existing.outcomePnL != newPnL || existing.outcomeR != newR {
            existing.outcomePnL = newPnL
            existing.outcomeR = newR
            existing.updatedAt = now
            saveEntry(existing)
        }
    }

    var moodBreakdown: [MoodPerformanceStat] {
        JournalAnalytics.moodBreakdown(entries: entries)
    }

    func filteredEntries(
        mood: TradingMood? = nil,
        outcomeFilter: JournalOutcomeFilter = .all,
        query: String = ""
    ) -> [JournalEntry] {
        JournalAnalytics.filter(
            entries: entries,
            mood: mood,
            outcomeFilter: outcomeFilter,
            query: query
        )
    }

    // MARK: - Weekly AI Review (Manual-Only & Fingerprint-Cached)

    func weeklySummary(trades: [TradeOutcomeSummary], now: Date = .now) -> WeeklyTradingSummary {
        WeeklyAIReviewService.aggregate(trades: trades, entries: entries, now: now)
    }

    func weeklySummary(positions: [PaperPosition], now: Date = .now) -> WeeklyTradingSummary {
        weeklySummary(trades: positions.map { TradeOutcomeSummary(from: $0) }, now: now)
    }

    func hasValidCachedReview(trades: [TradeOutcomeSummary], now: Date = .now) -> Bool {
        guard let cached = cachedReview else { return false }
        let summary = weeklySummary(trades: trades, now: now)
        let windowCount = WeeklyAIReviewService.windowEntries(from: entries, now: now).count
        let fingerprint = WeeklyAIReviewService.fingerprint(summary: summary, entryCount: windowCount)
        return cached.dataFingerprint == fingerprint
    }

    func hasValidCachedReview(positions: [PaperPosition], now: Date = .now) -> Bool {
        hasValidCachedReview(trades: positions.map { TradeOutcomeSummary(from: $0) }, now: now)
    }

    /// Manually generates a Weekly AI Review or returns the locally cached review when the 7-day
    /// data fingerprint matches and `forceRefresh == false` (bypassing network completely).
    @discardableResult
    func generateWeeklyReview(
        trades: [TradeOutcomeSummary],
        now: Date = .now,
        forceRefresh: Bool = false
    ) async -> WeeklyAIReview? {
        let summary = weeklySummary(trades: trades, now: now)
        let windowCount = WeeklyAIReviewService.windowEntries(from: entries, now: now).count
        let fingerprint = WeeklyAIReviewService.fingerprint(summary: summary, entryCount: windowCount)

        if !forceRefresh, let cached = cachedReview, cached.dataFingerprint == fingerprint {
            lastReviewWasCacheHit = true
            reviewError = nil
            return cached
        }

        guard !isGeneratingReview else { return cachedReview }
        reviewGeneration &+= 1
        let gen = reviewGeneration
        isGeneratingReview = true
        lastReviewWasCacheHit = false
        reviewError = nil
        defer {
            if reviewGeneration == gen {
                isGeneratingReview = false
            }
        }

        if Task.isCancelled {
            return nil
        }

        let provider = settings.aiProvider
        let model = settings.model(for: provider)
        let apiKey = (secretStore.get(provider.keychainAccount) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        do {
            let review = try await reviewService.generateReview(
                trades: trades,
                entries: entries,
                provider: provider,
                model: model,
                apiKey: apiKey,
                now: now
            )
            guard reviewGeneration == gen, !Task.isCancelled else {
                return nil
            }
            cachedReview = review
            lastReviewWasCacheHit = false
            persistCachedReview()
            return review
        } catch {
            if Task.isCancelled
                || reviewGeneration != gen
                || error is CancellationError
                || (error as? URLError)?.code == .cancelled {
                return nil
            }
            lastReviewWasCacheHit = false
            reviewError = error.localizedDescription
            return nil
        }
    }

    @discardableResult
    func generateWeeklyReview(
        positions: [PaperPosition],
        now: Date = .now,
        forceRefresh: Bool = false
    ) async -> WeeklyAIReview? {
        await generateWeeklyReview(
            trades: positions.map { TradeOutcomeSummary(from: $0) },
            now: now,
            forceRefresh: forceRefresh
        )
    }

    func clearCachedReview() {
        reviewGeneration &+= 1
        isGeneratingReview = false
        lastReviewWasCacheHit = false
        cachedReview = nil
        reviewError = nil
        defaults.removeObject(forKey: StorageKeys.cachedWeeklyReview)
    }

    // MARK: - Persistence Helpers

    private func sortEntries(_ list: [JournalEntry]) -> [JournalEntry] {
        list.sorted { lhs, rhs in
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    private func persistConfig() {
        if let data = try? JSONEncoder().encode(config) {
            defaults.set(data, forKey: StorageKeys.disciplineConfig)
        }
    }

    private func persistCachedReview() {
        guard let review = cachedReview else {
            defaults.removeObject(forKey: StorageKeys.cachedWeeklyReview)
            return
        }
        if let data = try? JSONEncoder().encode(review) {
            defaults.set(data, forKey: StorageKeys.cachedWeeklyReview)
        }
    }

    private func persistUpsertEntry(_ entry: JournalEntry) {
        #if canImport(SwiftData)
        guard let ctx = modelContext else { return }
        let targetID = entry.id
        let descriptor = FetchDescriptor<JournalEntryRecord>(predicate: #Predicate { $0.entryID == targetID })
        if let existing = try? ctx.fetch(descriptor).first {
            existing.apply(entry)
        } else {
            ctx.insert(JournalEntryRecord(from: entry))
        }
        try? ctx.save()
        #endif
    }

    private func persistDeleteEntry(id: UUID) {
        #if canImport(SwiftData)
        guard let ctx = modelContext else { return }
        let targetID = id
        let descriptor = FetchDescriptor<JournalEntryRecord>(predicate: #Predicate { $0.entryID == targetID })
        if let existing = try? ctx.fetch(descriptor).first {
            ctx.delete(existing)
            try? ctx.save()
        }
        #endif
    }
}
