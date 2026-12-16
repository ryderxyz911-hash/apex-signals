import SwiftUI

// MARK: - UI-Only TradingMood Accent Color (Keeps JournalModels.swift Foundation-Only)

extension TradingMood {
    var accentColor: Color {
        switch self {
        case .calm: return Theme.cyan
        case .confident: return Theme.up
        case .patient: return Theme.accent
        case .fomo, .fearful: return Theme.amber
        case .tilted, .revenge: return Theme.down
        }
    }
}

// MARK: - Trade Journal Tab Content (Embedded inside PortfolioView ScrollView)

/// Filterable Trade Journal feed, Mood-vs-Win-Rate breakdown analytics, and manual-only
/// entry point to the Weekly AI Review sheet.
/// Never auto-triggers AI calls from `.task` or `.onAppear`.
struct JournalView: View {
    var onOpenWeeklyReview: () -> Void

    private enum EntrySheet: Identifiable {
        case create
        case edit(JournalEntry)

        var id: String {
            switch self {
            case .create: return "journal-create"
            case .edit(let entry): return "journal-edit-\(entry.id.uuidString)"
            }
        }
    }

    @Environment(PsychologyStore.self) private var psychology
    @Environment(PortfolioStore.self) private var portfolio

    @State private var selectedMood: TradingMood? = nil
    @State private var outcomeFilter: JournalOutcomeFilter = .all
    @State private var searchQuery: String = ""
    @State private var entryPendingDelete: JournalEntry? = nil
    @State private var activeEntrySheet: EntrySheet? = nil

    private var filteredEntries: [JournalEntry] {
        psychology.filteredEntries(
            mood: selectedMood,
            outcomeFilter: outcomeFilter,
            query: searchQuery
        )
    }

    private var moodStats: [MoodPerformanceStat] {
        psychology.moodBreakdown
    }

    private var hasActiveFilters: Bool {
        selectedMood != nil
            || outcomeFilter != .all
            || !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var hasValidCache: Bool {
        psychology.hasValidCachedReview(positions: portfolio.positions)
    }

    var body: some View {
        VStack(spacing: Theme.Spacing.md) {
            JournalActionHeaderCard(
                entryCount: psychology.entries.count,
                cachedReview: psychology.cachedReview,
                hasValidCache: hasValidCache,
                onCreateEntry: { activeEntrySheet = .create },
                onOpenWeeklyReview: onOpenWeeklyReview
            )

            JournalMoodAnalyticsCard(stats: moodStats)

            JournalMoodFilterBar(selectedMood: $selectedMood)

            JournalOutcomeFilterBar(selection: $outcomeFilter)

            JournalSearchCard(query: $searchQuery)

            if filteredEntries.isEmpty {
                JournalEmptyStateCard(
                    isGlobalEmpty: psychology.entries.isEmpty && !hasActiveFilters,
                    onCreateEntry: { activeEntrySheet = .create },
                    onClearFilters: clearFilters
                )
            } else {
                LazyVStack(spacing: Theme.Spacing.sm) {
                    SectionHeader(
                        title: "Journal Entries",
                        icon: "book.closed.fill",
                        trailing: "\(filteredEntries.count) shown"
                    )
                    .padding(.horizontal, Theme.Spacing.xs)

                    ForEach(filteredEntries) { entry in
                        JournalEntryRow(
                            entry: entry,
                            onEdit: { activeEntrySheet = .edit(entry) },
                            onRequestDelete: { entryPendingDelete = entry }
                        )
                    }
                }
            }
        }
        .sheet(item: $activeEntrySheet) { sheet in
            switch sheet {
            case .create:
                JournalEntrySheet(mode: .newStandalone)
            case .edit(let entry):
                let linkedPos = entry.positionID.flatMap { id in
                    portfolio.positions.first(where: { $0.id == id })
                }
                JournalEntrySheet(mode: .edit(entry, linkedPosition: linkedPos))
            }
        }
        .confirmationDialog(
            "Delete journal entry?",
            isPresented: Binding(
                get: { entryPendingDelete != nil },
                set: { if !$0 { entryPendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = entryPendingDelete {
                Button("Delete \(Symbol.base(of: target.symbol)) Entry", role: .destructive) {
                    psychology.deleteEntry(id: target.id)
                    entryPendingDelete = nil
                }
            }
            Button("Cancel", role: .cancel) {
                entryPendingDelete = nil
            }
        } message: {
            Text("This permanently removes the journal note, checklist, and reflection from your device.")
        }
    }

    private func clearFilters() {
        selectedMood = nil
        outcomeFilter = .all
        searchQuery = ""
    }
}

// MARK: - Header & Weekly AI Review CTA Card (Content Layer + Control Buttons)

private struct JournalActionHeaderCard: View {
    let entryCount: Int
    let cachedReview: WeeklyAIReview?
    let hasValidCache: Bool
    let onCreateEntry: () -> Void
    let onOpenWeeklyReview: () -> Void

    var body: some View {
        SurfaceCard(cornerRadius: Theme.Radius.card, tint: Theme.violet, padding: Theme.Spacing.lg) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                HStack(alignment: .center, spacing: Theme.Spacing.sm) {
                    VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                        Text("Trade Journal")
                            .font(.headline)
                        Text("\(entryCount) \(entryCount == 1 ? "entry" : "entries") logged")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }

                    Spacer(minLength: Theme.Spacing.xs)

                    Button(action: onCreateEntry) {
                        Label("New Entry", systemImage: "plus")
                            .font(.caption.weight(.bold))
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .buttonStyle(.glass)
                    .accessibilityLabel("Create new journal entry")
                }

                if let cached = cachedReview {
                    HStack(spacing: Theme.Spacing.sm) {
                        Image(systemName: "sparkles")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Theme.violet)
                            .accessibilityHidden(true)

                        Text("Last review: \(cached.disciplineScore)/100 · \(cached.generatedAt, style: .relative) ago")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()

                        Spacer(minLength: Theme.Spacing.xs)

                        if hasValidCache {
                            HStack(spacing: Theme.Spacing.xs) {
                                Image(systemName: "internaldrive.fill")
                                    .font(.caption2.weight(.bold))
                                    .accessibilityHidden(true)
                                Text("CACHED")
                                    .font(.caption2.weight(.heavy))
                            }
                            .foregroundStyle(Theme.cyan)
                            .padding(.horizontal, Theme.Spacing.sm)
                            .padding(.vertical, 2)
                            .background(Theme.cyan.opacity(0.16), in: .capsule)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }

                Button(action: onOpenWeeklyReview) {
                    Label("Generate Weekly AI Review", systemImage: "sparkles")
                        .font(.subheadline.weight(.bold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.glassProminent)
                .tint(Theme.violet)
                .accessibilityHint("Opens Weekly AI Review sheet to manually generate or inspect your 7-day behavioral review")
            }
        }
    }
}

// MARK: - Mood vs. Win Rate Analytics Card (Content Layer)

private struct JournalMoodAnalyticsCard: View {
    let stats: [MoodPerformanceStat]

    var body: some View {
        SurfaceCard(cornerRadius: Theme.Radius.card, padding: Theme.Spacing.lg) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                SectionHeader(
                    title: "Mood vs. Win Rate",
                    icon: "chart.bar.xaxis",
                    trailing: stats.isEmpty ? nil : "\(stats.count) moods"
                )

                if stats.isEmpty {
                    Text("Log journal entries with mood tags and link them to closed paper trades to uncover emotional leaks and your highest-edge mindset.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(spacing: Theme.Spacing.md) {
                        ForEach(stats) { stat in
                            MoodAnalyticsItemView(stat: stat)
                        }
                    }
                }
            }
        }
    }
}

private struct MoodAnalyticsItemView: View {
    let stat: MoodPerformanceStat

    private var decidedCount: Int { stat.wins + stat.losses }

    private var winRateColor: Color {
        guard decidedCount > 0 else { return .secondary }
        if stat.winRatePercent >= 55 { return Theme.up }
        if stat.winRatePercent <= 42 { return Theme.down }
        return .primary
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            HStack(alignment: .top, spacing: Theme.Spacing.sm) {
                Image(systemName: stat.mood.sfSymbol)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(stat.mood.accentColor)
                    .frame(width: 24)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: Theme.Spacing.sm) {
                        Text(stat.mood.displayName)
                            .font(.subheadline.weight(.semibold))

                        if stat.mood.isEmotionalLeak {
                            HStack(spacing: 2) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.caption2.weight(.bold))
                                    .accessibilityHidden(true)
                                Text("Leak")
                                    .font(.caption2.weight(.heavy))
                            }
                            .foregroundStyle(Theme.amber)
                            .padding(.horizontal, Theme.Spacing.sm)
                            .padding(.vertical, 2)
                            .background(Theme.amber.opacity(0.16), in: .capsule)
                        }
                    }

                    Text("\(stat.totalEntries) \(stat.totalEntries == 1 ? "entry" : "entries") · \(stat.wins)W–\(stat.losses)L")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                Spacer(minLength: Theme.Spacing.xs)

                VStack(alignment: .trailing, spacing: 2) {
                    Text(decidedCount > 0 ? String(format: "%.0f%%", stat.winRatePercent) : "—")
                        .font(.subheadline.weight(.heavy))
                        .monospacedDigit()
                        .foregroundStyle(winRateColor)

                    if stat.closedCount > 0 {
                        Text(Self.formatSignedUSD(stat.totalPnL) + " · Avg " + Self.formatSignedUSD(stat.averagePnL))
                            .font(.caption2.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(Theme.change(stat.totalPnL))
                    } else {
                        Text("Open / Unlinked")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            }

            ProgressView(value: decidedCount > 0 ? stat.winRatePercent : 0, total: 100)
                .tint(stat.mood.accentColor)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilitySummary)
    }

    private var accessibilitySummary: String {
        let leakNote = stat.mood.isEmotionalLeak ? ", emotional leak mood" : ""
        let wr = decidedCount > 0 ? String(format: "%.0f percent win rate", stat.winRatePercent) : "no decided trades"
        let pnl = stat.closedCount > 0 ? ", total \(Self.formatSignedUSD(stat.totalPnL))" : ""
        return "\(stat.mood.displayName)\(leakNote), \(stat.totalEntries) entries, \(stat.wins) wins, \(stat.losses) losses, \(wr)\(pnl)"
    }

    private static func formatSignedUSD(_ value: Double) -> String {
        (value >= 0 ? "+$" : "-$") + Format.price(abs(value))
    }
}

// MARK: - Control-Layer Horizontal Filter Bars (GlassEffectContainer + GlassChipStyle)

private struct JournalMoodFilterBar: View {
    @Binding var selectedMood: TradingMood?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var moodNamespace

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            GlassEffectContainer(spacing: Theme.Spacing.sm) {
                HStack(spacing: Theme.Spacing.sm) {
                    Button {
                        select(nil)
                    } label: {
                        HStack(spacing: Theme.Spacing.xs) {
                            Image(systemName: "square.grid.2x2")
                                .font(.caption.weight(.bold))
                                .accessibilityHidden(true)
                            Text("All")
                                .font(.caption.weight(.semibold))
                        }
                    }
                    .buttonStyle(GlassChipStyle(selected: selectedMood == nil))
                    .glassEffectID("all", in: moodNamespace)
                    .accessibilityLabel("Filter all moods")

                    ForEach(TradingMood.allCases) { mood in
                        Button {
                            select(mood)
                        } label: {
                            HStack(spacing: Theme.Spacing.xs) {
                                Image(systemName: mood.sfSymbol)
                                    .font(.caption.weight(.bold))
                                    .accessibilityHidden(true)
                                Text(mood.displayName)
                                    .font(.caption.weight(.semibold))
                            }
                        }
                        .buttonStyle(
                            GlassChipStyle(
                                selected: selectedMood == mood,
                                tint: mood.isEmotionalLeak ? Theme.amber : Theme.accent,
                                selectedForeground: .black
                            )
                        )
                        .glassEffectID(mood.rawValue, in: moodNamespace)
                        .accessibilityLabel("Filter mood \(mood.displayName)\(mood.isEmotionalLeak ? ", emotional leak" : "")")
                    }
                }
                .padding(.horizontal, Theme.Spacing.xs)
            }
        }
        .scrollClipDisabled()
    }

    private func select(_ mood: TradingMood?) {
        if reduceMotion {
            selectedMood = mood
        } else {
            withAnimation(.snappy(duration: 0.22)) {
                selectedMood = mood
            }
        }
    }
}

private struct JournalOutcomeFilterBar: View {
    @Binding var selection: JournalOutcomeFilter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var outcomeNamespace

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            GlassEffectContainer(spacing: Theme.Spacing.sm) {
                HStack(spacing: Theme.Spacing.sm) {
                    ForEach(JournalOutcomeFilter.allCases) { filter in
                        Button {
                            if reduceMotion {
                                selection = filter
                            } else {
                                withAnimation(.snappy(duration: 0.22)) {
                                    selection = filter
                                }
                            }
                        } label: {
                            HStack(spacing: Theme.Spacing.xs) {
                                Image(systemName: icon(for: filter))
                                    .font(.caption.weight(.bold))
                                    .accessibilityHidden(true)
                                Text(filter.displayName)
                                    .font(.caption.weight(.semibold))
                            }
                        }
                        .buttonStyle(
                            GlassChipStyle(
                                selected: selection == filter,
                                tint: tint(for: filter),
                                selectedForeground: filter == .losses ? .white : .black
                            )
                        )
                        .glassEffectID(filter.rawValue, in: outcomeNamespace)
                    }
                }
                .padding(.horizontal, Theme.Spacing.xs)
            }
        }
        .scrollClipDisabled()
    }

    private func icon(for filter: JournalOutcomeFilter) -> String {
        switch filter {
        case .all: return "tray.full"
        case .wins: return "arrow.up.right.circle.fill"
        case .losses: return "arrow.down.right.circle.fill"
        case .unlinked: return "note.text"
        }
    }

    private func tint(for filter: JournalOutcomeFilter) -> Color {
        switch filter {
        case .all: return Theme.accent
        case .wins: return Theme.up
        case .losses: return Theme.down
        case .unlinked: return Theme.cyan
        }
    }
}

// MARK: - Explicitly Labeled Search Card (Content Layer)

private struct JournalSearchCard: View {
    @Binding var query: String

    var body: some View {
        SurfaceCard(cornerRadius: Theme.Radius.xl, padding: Theme.Spacing.md) {
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Label("Search Journal", systemImage: "magnifyingglass")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)

                HStack(spacing: Theme.Spacing.sm) {
                    TextField("Symbol, thesis, reflection, or lesson…", text: $query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                        .padding(.horizontal, Theme.Spacing.md)
                        .frame(minHeight: 44)
                        .background(
                            Theme.surfaceElevated,
                            in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                        )
                        .accessibilityLabel("Search journal entries")

                    if !query.isEmpty {
                        Button {
                            query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.body)
                                .foregroundStyle(.secondary)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear journal search")
                    }
                }
            }
        }
    }
}

// MARK: - Journal Feed Row (Content Layer — Zero .glassEffect())

private struct JournalEntryRow: View {
    let entry: JournalEntry
    let onEdit: () -> Void
    let onRequestDelete: () -> Void

    private var checkedCount: Int {
        entry.checklist.filter(\.isChecked).count
    }

    private var snippet: (label: String, text: String)? {
        let reflection = entry.postTradeReflection.trimmingCharacters(in: .whitespacesAndNewlines)
        if !reflection.isEmpty { return ("Reflection", reflection) }
        let thesis = entry.preTradeThesis.trimmingCharacters(in: .whitespacesAndNewlines)
        if !thesis.isEmpty { return ("Thesis", thesis) }
        let lesson = entry.lessonLearned.trimmingCharacters(in: .whitespacesAndNewlines)
        if !lesson.isEmpty { return ("Lesson", lesson) }
        return nil
    }

    var body: some View {
        SurfaceCard(
            cornerRadius: Theme.Radius.xl,
            tint: entry.mood.isEmotionalLeak ? entry.mood.accentColor : nil,
            padding: Theme.Spacing.md
        ) {
            VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                Button(action: onEdit) {
                    VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                        headerRow
                        badgeRow
                        if let snippet {
                            HStack(alignment: .top, spacing: Theme.Spacing.xs) {
                                Text("\(snippet.label):")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Text(snippet.text)
                                    .font(.caption)
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens journal entry editor")

                HStack(spacing: Theme.Spacing.sm) {
                    Text("\(entry.createdAt, style: .relative) ago")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()

                    Spacer(minLength: Theme.Spacing.xs)

                    Button(action: onEdit) {
                        Label("Edit", systemImage: "pencil")
                            .font(.caption.weight(.semibold))
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .buttonStyle(.glass)
                    .accessibilityLabel("Edit \(Symbol.base(of: entry.symbol)) journal entry")

                    Button(role: .destructive, action: onRequestDelete) {
                        Image(systemName: "trash")
                            .font(.caption.weight(.semibold))
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .buttonStyle(.glass)
                    .accessibilityLabel("Delete \(Symbol.base(of: entry.symbol)) journal entry")
                }
            }
        }
    }

    private var headerRow: some View {
        HStack(alignment: .center, spacing: Theme.Spacing.md) {
            CoinAvatar(base: Symbol.base(of: entry.symbol), size: 36)

            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                HStack(spacing: Theme.Spacing.xs) {
                    Text(Symbol.base(of: entry.symbol))
                        .font(.subheadline.weight(.bold))

                    HStack(spacing: 2) {
                        Image(systemName: entry.side.icon)
                            .font(.caption2.weight(.bold))
                            .accessibilityHidden(true)
                        Text(entry.side.label)
                            .font(.caption2.weight(.heavy))
                    }
                    .foregroundStyle(entry.side == .long ? .black : entry.side == .short ? .white : .secondary)
                    .padding(.horizontal, Theme.Spacing.sm)
                    .padding(.vertical, 2)
                    .background(
                        entry.side == .neutral ? Theme.surfaceElevated : entry.side.color,
                        in: .capsule
                    )

                    Text(entry.timeframe.label)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)

                    Text(entry.market.shortLabel)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer(minLength: Theme.Spacing.xs)

            outcomeColumn
        }
    }

    @ViewBuilder
    private var outcomeColumn: some View {
        if let pnl = entry.outcomePnL {
            let color = Theme.change(pnl)
            VStack(alignment: .trailing, spacing: 2) {
                Text((pnl >= 0 ? "+$" : "-$") + Format.price(abs(pnl)))
                    .font(.subheadline.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(color)
                if let r = entry.outcomeR {
                    Text(String(format: "%+.2fR", r))
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(color.opacity(0.85))
                }
            }
        } else {
            Text(entry.positionID != nil ? "Open" : "Unlinked")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, Theme.Spacing.sm)
                .padding(.vertical, Theme.Spacing.xs)
                .background(Theme.surfaceElevated, in: .capsule)
        }
    }

    private var badgeRow: some View {
        HStack(spacing: Theme.Spacing.sm) {
            HStack(spacing: Theme.Spacing.xs) {
                Image(systemName: entry.mood.sfSymbol)
                    .font(.caption2.weight(.bold))
                    .accessibilityHidden(true)
                Text(entry.mood.displayName)
                    .font(.caption2.weight(.bold))
                if entry.mood.isEmotionalLeak {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption2.weight(.bold))
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(entry.mood.accentColor)
            .padding(.horizontal, Theme.Spacing.sm)
            .padding(.vertical, Theme.Spacing.xs)
            .background(entry.mood.accentColor.opacity(0.15), in: .capsule)

            if !entry.checklist.isEmpty {
                HStack(spacing: Theme.Spacing.xs) {
                    Image(systemName: "checklist")
                        .font(.caption2.weight(.bold))
                        .accessibilityHidden(true)
                    Text("\(checkedCount)/\(entry.checklist.count)")
                        .font(.caption2.weight(.bold))
                        .monospacedDigit()
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, Theme.Spacing.sm)
                .padding(.vertical, Theme.Spacing.xs)
                .background(Theme.surfaceElevated, in: .capsule)
            }

            HStack(spacing: Theme.Spacing.xs) {
                Image(systemName: entry.slDisciplineFollowed ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                    .font(.caption2.weight(.bold))
                    .accessibilityHidden(true)
                Text(entry.slDisciplineFollowed ? "SL Held" : "SL Violated")
                    .font(.caption2.weight(.bold))
            }
            .foregroundStyle(entry.slDisciplineFollowed ? Theme.up : Theme.down)
            .padding(.horizontal, Theme.Spacing.sm)
            .padding(.vertical, Theme.Spacing.xs)
            .background((entry.slDisciplineFollowed ? Theme.up : Theme.down).opacity(0.14), in: .capsule)
        }
    }
}

// MARK: - Empty States (Content Layer)

private struct JournalEmptyStateCard: View {
    let isGlobalEmpty: Bool
    let onCreateEntry: () -> Void
    let onClearFilters: () -> Void

    var body: some View {
        SurfaceCard(cornerRadius: Theme.Radius.xl, padding: Theme.Spacing.lg) {
            VStack(spacing: Theme.Spacing.md) {
                Image(systemName: isGlobalEmpty ? "book.closed" : "line.3.horizontal.decrease.circle")
                    .font(.title2)
                    .foregroundStyle(Theme.violet)
                    .accessibilityHidden(true)

                Text(isGlobalEmpty ? "No journal entries yet" : "No entries match your filters")
                    .font(.subheadline.weight(.bold))
                    .multilineTextAlignment(.center)

                Text(
                    isGlobalEmpty
                        ? "Record your mindset, pre-trade thesis, and checklist before entering—or tap Journal on any paper trade to sync P&L automatically."
                        : "Try clearing the mood, outcome, or search filter to see all logged entries."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

                if isGlobalEmpty {
                    Button(action: onCreateEntry) {
                        Label("New Journal Entry", systemImage: "plus")
                            .font(.subheadline.weight(.bold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(Theme.accent)
                } else {
                    Button(action: onClearFilters) {
                        Text("Clear Filters")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.glass)
                }
            }
            .frame(maxWidth: .infinity)
        }
    }
}

// MARK: - Previews

private enum JournalPreviewFactory {
    @MainActor
    static func makePopulated() -> (settings: AppSettings, portfolio: PortfolioStore, psychology: PsychologyStore) {
        let ud = UserDefaults(suiteName: "preview.journal.populated") ?? .standard
        let settings = AppSettings(defaults: ud)
        let portfolio = PortfolioStore(settings: settings)
        let psychology = PsychologyStore(settings: settings, secretStore: InMemorySecretStore(), defaults: ud)
        var checklistDone = JournalChecklistItem.freshDefaults()
        checklistDone[0].isChecked = true
        checklistDone[1].isChecked = true
        checklistDone[2].isChecked = true
        checklistDone[3].isChecked = true

        let now = Date()
        psychology.saveEntry(
            JournalEntry(
                id: UUID(),
                createdAt: now.addingTimeInterval(-7200),
                updatedAt: now.addingTimeInterval(-3600),
                positionID: UUID(),
                signalID: nil,
                symbol: "BTCUSDT",
                market: .futures,
                timeframe: .h1,
                side: .long,
                mood: .calm,
                preTradeThesis: "4H bullish structure reclaim above 67,400 with funding cooling.",
                checklist: checklistDone,
                postTradeReflection: "Waited for candle close and scaled TP1/TP2 cleanly.",
                lessonLearned: "Patience at HTF liquidity pays best.",
                slDisciplineFollowed: true,
                outcomePnL: 428.50,
                outcomeR: 2.14
            )
        )
        psychology.saveEntry(
            JournalEntry(
                id: UUID(),
                createdAt: now.addingTimeInterval(-21600),
                updatedAt: now.addingTimeInterval(-18000),
                positionID: UUID(),
                signalID: nil,
                symbol: "SOLUSDT",
                market: .futures,
                timeframe: .m15,
                side: .long,
                mood: .fomo,
                preTradeThesis: "Chased green 15m breakout candle after missing entry.",
                checklist: JournalChecklistItem.freshDefaults(),
                postTradeReflection: "Widened stop under local wick and took larger loss.",
                lessonLearned: "Skip entries more than 1 ATR away from invalidation.",
                slDisciplineFollowed: false,
                outcomePnL: -185.20,
                outcomeR: -1.42
            )
        )
        psychology.saveEntry(
            JournalEntry(
                id: UUID(),
                createdAt: now.addingTimeInterval(-43200),
                updatedAt: now.addingTimeInterval(-43200),
                positionID: nil,
                signalID: nil,
                symbol: "ETHUSDT",
                market: .spot,
                timeframe: .h4,
                side: .long,
                mood: .confident,
                preTradeThesis: "Tracking ETH/BTC reclaim with strong spot CVD.",
                checklist: checklistDone,
                postTradeReflection: "",
                lessonLearned: "Keep risk fixed at 1% even on high-conviction setups.",
                slDisciplineFollowed: true,
                outcomePnL: nil,
                outcomeR: nil
            )
        )
        return (settings, portfolio, psychology)
    }
}

#Preview("Journal – Populated") {
    let env = JournalPreviewFactory.makePopulated()

    ScrollView {
        JournalView(onOpenWeeklyReview: {})
            .padding(Theme.Spacing.lg)
    }
    .background(AppBackground())
    .environment(env.settings)
    .environment(env.portfolio)
    .environment(env.psychology)
    .preferredColorScheme(.dark)
}

#Preview("Journal – Empty") {
    let ud = UserDefaults(suiteName: "preview.journal.empty") ?? .standard
    let settings = AppSettings(defaults: ud)
    let portfolio = PortfolioStore(settings: settings)
    let psychology = PsychologyStore(settings: settings, secretStore: InMemorySecretStore(), defaults: ud)

    ScrollView {
        JournalView(onOpenWeeklyReview: {})
            .padding(Theme.Spacing.lg)
    }
    .background(AppBackground())
    .environment(settings)
    .environment(portfolio)
    .environment(psychology)
    .preferredColorScheme(.dark)
}
