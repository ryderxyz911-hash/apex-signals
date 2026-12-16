import SwiftUI

/// Presentation modes for `JournalEntrySheet`: standalone note, linked to a paper trade, or editing an existing record.
enum JournalEntrySheetMode {
    case newStandalone
    case newFromPosition(PaperPosition)
    case edit(JournalEntry, linkedPosition: PaperPosition?)
}

/// Focused modal composer & editor for Trade Journal entries.
/// Contains ZERO nested `.sheet` or `.fullScreenCover` modifiers (single-layer modal architecture).
struct JournalEntrySheet: View {
    let mode: JournalEntrySheetMode

    @Environment(PsychologyStore.self) private var psychology
    @Environment(PortfolioStore.self) private var portfolio
    @Environment(WatchlistStore.self) private var watchlist
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss

    @State private var symbolText: String
    @State private var market: MarketType
    @State private var side: SignalSide
    @State private var timeframe: Timeframe
    @State private var mood: TradingMood
    @State private var preTradeThesis: String
    @State private var checklist: [JournalChecklistItem]
    @State private var newChecklistTitle: String = ""
    @State private var postTradeReflection: String
    @State private var lessonLearned: String
    @State private var slDisciplineFollowed: Bool
    @State private var symbolError: String? = nil

    init(mode: JournalEntrySheetMode) {
        self.mode = mode
        switch mode {
        case .newStandalone:
            _symbolText = State(initialValue: "BTCUSDT")
            _market = State(initialValue: .futures)
            _side = State(initialValue: .long)
            _timeframe = State(initialValue: .m15)
            _mood = State(initialValue: .calm)
            _preTradeThesis = State(initialValue: "")
            _checklist = State(initialValue: JournalChecklistItem.freshDefaults())
            _postTradeReflection = State(initialValue: "")
            _lessonLearned = State(initialValue: "")
            _slDisciplineFollowed = State(initialValue: true)

        case .newFromPosition(let pos):
            _symbolText = State(initialValue: pos.symbol)
            _market = State(initialValue: pos.market)
            _side = State(initialValue: pos.side)
            _timeframe = State(initialValue: pos.timeframe)
            _mood = State(initialValue: .calm)
            _preTradeThesis = State(initialValue: "")
            _checklist = State(initialValue: JournalChecklistItem.freshDefaults())
            _postTradeReflection = State(initialValue: "")
            _lessonLearned = State(initialValue: "")
            _slDisciplineFollowed = State(initialValue: true)

        case .edit(let entry, _):
            _symbolText = State(initialValue: entry.symbol)
            _market = State(initialValue: entry.market)
            _side = State(initialValue: entry.side)
            _timeframe = State(initialValue: entry.timeframe)
            _mood = State(initialValue: entry.mood)
            _preTradeThesis = State(initialValue: entry.preTradeThesis)
            _checklist = State(initialValue: entry.checklist)
            _postTradeReflection = State(initialValue: entry.postTradeReflection)
            _lessonLearned = State(initialValue: entry.lessonLearned)
            _slDisciplineFollowed = State(initialValue: entry.slDisciplineFollowed)
        }
    }

    private var navigationTitleText: String {
        switch mode {
        case .newStandalone: return "New Journal Entry"
        case .newFromPosition(let pos): return "Journal \(Symbol.base(of: pos.symbol))"
        case .edit: return "Edit Journal Entry"
        }
    }

    private var saveButtonTitle: String {
        if case .edit = mode { return "Update" }
        return "Save"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Theme.Spacing.md) {
                    contextHeaderSection

                    JournalMoodSelectorCard(selectedMood: $mood)

                    JournalChecklistSectionCard(
                        checklist: $checklist,
                        newItemTitle: $newChecklistTitle,
                        onAddItem: addChecklistItem
                    )

                    JournalNotesSectionCard(
                        preTradeThesis: $preTradeThesis,
                        postTradeReflection: $postTradeReflection,
                        lessonLearned: $lessonLearned,
                        slDisciplineFollowed: $slDisciplineFollowed
                    )
                }
                .padding(Theme.Spacing.lg)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(AppBackground())
            .navigationTitle(navigationTitleText)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saveButtonTitle) { saveAndDismiss() }
                        .fontWeight(.bold)
                }
            }
            .onAppear {
                if case .newStandalone = mode {
                    if let firstSym = watchlist.symbols.first, symbolText == "BTCUSDT" {
                        symbolText = firstSym
                    }
                    market = settings.marketType
                    timeframe = settings.defaultTimeframe
                }
            }
        }
    }

    @ViewBuilder
    private var contextHeaderSection: some View {
        switch mode {
        case .newStandalone:
            StandaloneTradeMetadataCard(
                symbolText: $symbolText,
                symbolError: $symbolError,
                market: $market,
                side: $side,
                timeframe: $timeframe,
                watchlistSymbols: watchlist.symbols
            )
        case .newFromPosition(let pos):
            LinkedTradeSummaryCard(position: resolvedPosition(for: pos))
        case .edit(let entry, let linkedPosition):
            if let pos = resolvedPosition(for: entry, fallback: linkedPosition) {
                LinkedTradeSummaryCard(position: pos)
            } else {
                ExistingEntryIdentityCard(entry: resolvedEntry(for: entry))
            }
        }
    }

    private func resolvedPosition(for snapshot: PaperPosition) -> PaperPosition {
        portfolio.positions.first(where: { $0.id == snapshot.id }) ?? snapshot
    }

    private func resolvedPosition(for entry: JournalEntry, fallback: PaperPosition?) -> PaperPosition? {
        if let posID = entry.positionID,
           let live = portfolio.positions.first(where: { $0.id == posID }) {
            return live
        }
        if let fallback,
           let live = portfolio.positions.first(where: { $0.id == fallback.id }) {
            return live
        }
        return fallback
    }

    private func resolvedEntry(for snapshot: JournalEntry) -> JournalEntry {
        psychology.entries.first(where: { $0.id == snapshot.id }) ?? snapshot
    }

    private func addChecklistItem() {
        let trimmed = newChecklistTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        checklist.append(JournalChecklistItem(id: UUID(), title: trimmed, isChecked: false))
        newChecklistTitle = ""
    }

    private func saveAndDismiss() {
        let now = Date()
        let cleanedThesis = preTradeThesis.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedReflection = postTradeReflection.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedLesson = lessonLearned.trimmingCharacters(in: .whitespacesAndNewlines)

        switch mode {
        case .newStandalone:
            guard let normalizedSymbol = normalizeSymbol(symbolText) else {
                symbolError = "Enter a valid coin symbol (e.g. BTC or BTCUSDT)."
                return
            }
            symbolError = nil
            let entry = JournalEntry(
                id: UUID(),
                createdAt: now,
                updatedAt: now,
                positionID: nil,
                signalID: nil,
                symbol: normalizedSymbol,
                market: market,
                timeframe: timeframe,
                side: side,
                mood: mood,
                preTradeThesis: cleanedThesis,
                checklist: checklist,
                postTradeReflection: cleanedReflection,
                lessonLearned: cleanedLesson,
                slDisciplineFollowed: slDisciplineFollowed,
                outcomePnL: nil,
                outcomeR: nil
            )
            psychology.saveEntry(entry)

        case .newFromPosition(let pos):
            let livePos = resolvedPosition(for: pos)
            let entry = JournalEntry(
                from: livePos,
                mood: mood,
                preTradeThesis: cleanedThesis,
                checklist: checklist,
                postTradeReflection: cleanedReflection,
                lessonLearned: cleanedLesson,
                slDisciplineFollowed: slDisciplineFollowed,
                now: now
            )
            psychology.saveEntry(entry)

        case .edit(let existing, let linkedPosition):
            let latestEntry = resolvedEntry(for: existing)
            var updated = latestEntry
            updated.updatedAt = now
            updated.mood = mood
            updated.preTradeThesis = cleanedThesis
            updated.checklist = checklist
            updated.postTradeReflection = cleanedReflection
            updated.lessonLearned = cleanedLesson
            updated.slDisciplineFollowed = slDisciplineFollowed
            let livePos = resolvedPosition(for: latestEntry, fallback: linkedPosition)
            if let livePos, !livePos.isOpen, livePos.realizedPnL.isFinite, livePos.rMultiple.isFinite {
                updated.outcomePnL = livePos.realizedPnL
                updated.outcomeR = livePos.rMultiple
            }
            psychology.saveEntry(updated)
        }

        dismiss()
    }

    private func normalizeSymbol(_ raw: String) -> String? {
        let cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
            .replacingOccurrences(of: "/", with: "")
            .replacingOccurrences(of: "-", with: "")
        guard !cleaned.isEmpty else { return nil }
        let candidate = cleaned.hasSuffix("USDT") ? cleaned : "\(cleaned)USDT"
        guard Symbol.isTradable(candidate) else { return nil }
        return candidate
    }
}

// MARK: - Linked & Standalone Metadata Cards (Content Layer)

private struct LinkedTradeSummaryCard: View {
    let position: PaperPosition

    private var pnlColor: Color { Theme.change(position.totalPnL) }

    var body: some View {
        SurfaceCard(cornerRadius: Theme.Radius.xl, tint: position.side.color, padding: Theme.Spacing.md) {
            VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                HStack(spacing: Theme.Spacing.md) {
                    CoinAvatar(base: Symbol.base(of: position.symbol), size: 36)
                    VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                        HStack(spacing: Theme.Spacing.xs) {
                            Text("\(Symbol.base(of: position.symbol))/USDT")
                                .font(.subheadline.weight(.bold))
                            HStack(spacing: 2) {
                                Image(systemName: position.side.icon)
                                    .font(.caption2.weight(.bold))
                                    .accessibilityHidden(true)
                                Text(position.side.label)
                                    .font(.caption2.weight(.heavy))
                            }
                            .foregroundStyle(position.side == .long ? .black : .white)
                            .padding(.horizontal, Theme.Spacing.sm)
                            .padding(.vertical, 2)
                            .background(position.side.color, in: .capsule)
                        }
                        Text("\(position.market.shortLabel) · \(position.timeframe.label) · \(position.status.label)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }

                HStack(spacing: Theme.Spacing.md) {
                    metric(title: "Entry", value: Format.price(position.entryPrice), color: Theme.cyan)
                    Spacer(minLength: 0)
                    metric(title: "Active SL", value: Format.price(position.activeStopLoss), color: Theme.down)
                    Spacer(minLength: 0)
                    metric(
                        title: position.isOpen ? "Unrealized" : "Realized",
                        value: ((position.totalPnL >= 0 ? "+$" : "-$") + Format.price(abs(position.totalPnL)))
                            + String(format: " (%+.2fR)", position.rMultiple),
                        color: pnlColor
                    )
                }
            }
        }
    }

    private func metric(title: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct ExistingEntryIdentityCard: View {
    let entry: JournalEntry

    var body: some View {
        SurfaceCard(cornerRadius: Theme.Radius.xl, padding: Theme.Spacing.md) {
            HStack(spacing: Theme.Spacing.md) {
                CoinAvatar(base: Symbol.base(of: entry.symbol), size: 36)
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    HStack(spacing: Theme.Spacing.xs) {
                        Text("\(Symbol.base(of: entry.symbol))/USDT")
                            .font(.subheadline.weight(.bold))
                        Text(entry.side.label)
                            .font(.caption2.weight(.heavy))
                            .foregroundStyle(entry.side == .long ? .black : entry.side == .short ? .white : .secondary)
                            .padding(.horizontal, Theme.Spacing.sm)
                            .padding(.vertical, 2)
                            .background(entry.side == .neutral ? Theme.surfaceElevated : entry.side.color, in: .capsule)
                    }
                    Text("\(entry.market.shortLabel) · \(entry.timeframe.label) · Logged \(entry.createdAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Spacer(minLength: 0)
            }
        }
    }
}

private struct StandaloneTradeMetadataCard: View {
    @Binding var symbolText: String
    @Binding var symbolError: String?
    @Binding var market: MarketType
    @Binding var side: SignalSide
    @Binding var timeframe: Timeframe
    let watchlistSymbols: [String]

    var body: some View {
        SurfaceCard(cornerRadius: Theme.Radius.xl, padding: Theme.Spacing.lg) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                SectionHeader(title: "Trade Setup", icon: "tag.fill")

                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    Text("Symbol")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)

                    HStack(spacing: Theme.Spacing.sm) {
                        TextField("e.g. BTCUSDT or ETH", text: $symbolText)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                            .padding(.horizontal, Theme.Spacing.md)
                            .frame(minHeight: 44)
                            .background(
                                Theme.surfaceElevated,
                                in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                            )
                            .accessibilityLabel("Symbol")
                            .onChange(of: symbolText) { _, _ in
                                if symbolError != nil { symbolError = nil }
                            }

                        if !watchlistSymbols.isEmpty {
                            Menu {
                                ForEach(watchlistSymbols, id: \.self) { sym in
                                    Button(Symbol.base(of: sym)) {
                                        symbolText = sym
                                        symbolError = nil
                                    }
                                }
                            } label: {
                                Image(systemName: "star.fill")
                                    .font(.subheadline)
                                    .frame(minWidth: 44, minHeight: 44)
                            }
                            .buttonStyle(.glass)
                            .accessibilityLabel("Pick symbol from watchlist")
                        }
                    }

                    if let symbolError {
                        Label(symbolError, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(Theme.down)
                    }
                }

                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    Text("Market")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Picker("Market", selection: $market) {
                        ForEach(MarketType.allCases) { m in
                            Text(m.label).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    Text("Side")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Picker("Side", selection: $side) {
                        ForEach(SignalSide.allCases, id: \.self) { s in
                            Text(s.label).tag(s)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                HStack {
                    Text("Timeframe")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Menu {
                        ForEach(Timeframe.chartChoices) { tf in
                            Button(tf.label) { timeframe = tf }
                        }
                    } label: {
                        Label(timeframe.label, systemImage: "clock")
                            .font(.subheadline.weight(.semibold))
                            .frame(minWidth: 72, minHeight: 44)
                    }
                    .buttonStyle(.glass)
                    .accessibilityLabel("Timeframe \(timeframe.label)")
                }
            }
        }
    }
}

// MARK: - 7-Mood Selector Card (Content Layer — Solid Tiles, Zero Glass Inside SurfaceCard)

private struct JournalMoodSelectorCard: View {
    @Binding var selectedMood: TradingMood
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let columns = [
        GridItem(.flexible(), spacing: Theme.Spacing.sm),
        GridItem(.flexible(), spacing: Theme.Spacing.sm)
    ]

    var body: some View {
        SurfaceCard(cornerRadius: Theme.Radius.xl, padding: Theme.Spacing.lg) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                SectionHeader(
                    title: "Emotional State",
                    icon: "face.smiling",
                    trailing: selectedMood.displayName
                )

                LazyVGrid(columns: columns, spacing: Theme.Spacing.sm) {
                    ForEach(TradingMood.allCases) { mood in
                        let isSelected = selectedMood == mood
                        Button {
                            if reduceMotion {
                                selectedMood = mood
                            } else {
                                withAnimation(.snappy(duration: 0.2)) {
                                    selectedMood = mood
                                }
                            }
                        } label: {
                            HStack(spacing: Theme.Spacing.sm) {
                                Image(systemName: mood.sfSymbol)
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(mood.accentColor)
                                    .frame(width: 22)
                                    .accessibilityHidden(true)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(mood.displayName)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)

                                    HStack(spacing: 2) {
                                        if mood.isEmotionalLeak {
                                            Image(systemName: "exclamationmark.triangle.fill")
                                                .font(.caption2.weight(.bold))
                                                .foregroundStyle(Theme.amber)
                                                .accessibilityHidden(true)
                                        }
                                        Text(mood.isEmotionalLeak ? "Leak" : "Disciplined")
                                            .font(.caption2)
                                            .foregroundStyle(mood.isEmotionalLeak ? Theme.amber : .secondary)
                                    }
                                }

                                Spacer(minLength: 0)

                                if isSelected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.subheadline)
                                        .foregroundStyle(mood.accentColor)
                                        .accessibilityHidden(true)
                                }
                            }
                            .padding(.horizontal, Theme.Spacing.md)
                            .padding(.vertical, Theme.Spacing.sm)
                            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                            .background(
                                isSelected ? mood.accentColor.opacity(0.16) : Theme.surfaceElevated,
                                in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                                    .strokeBorder(isSelected ? mood.accentColor : Theme.hairline, lineWidth: isSelected ? 1.5 : 1)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(mood.displayName)\(mood.isEmotionalLeak ? ", emotional leak warning" : "")")
                        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                    }
                }

                if selectedMood.isEmotionalLeak {
                    HStack(alignment: .top, spacing: Theme.Spacing.sm) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Theme.amber)
                            .accessibilityHidden(true)
                        Text("Emotional leak detected (\(selectedMood.displayName)). Slow down and confirm every checklist item before sizing risk.")
                            .font(.caption)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(Theme.Spacing.md)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        Theme.amber.opacity(0.14),
                        in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                    )
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

// MARK: - Interactive Pre-Trade Checklist Card (Content Layer)

private struct JournalChecklistSectionCard: View {
    @Binding var checklist: [JournalChecklistItem]
    @Binding var newItemTitle: String
    let onAddItem: () -> Void

    private var checkedCount: Int {
        checklist.filter(\.isChecked).count
    }

    var body: some View {
        SurfaceCard(cornerRadius: Theme.Radius.xl, padding: Theme.Spacing.lg) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                SectionHeader(
                    title: "Pre-Trade Checklist",
                    icon: "checklist",
                    trailing: "\(checkedCount)/\(checklist.count)"
                )

                VStack(spacing: Theme.Spacing.xs) {
                    ForEach($checklist) { $item in
                        let itemID = item.id
                        let itemTitle = item.title
                        HStack(spacing: Theme.Spacing.sm) {
                            Button {
                                item.isChecked.toggle()
                            } label: {
                                HStack(spacing: Theme.Spacing.sm) {
                                    Image(systemName: item.isChecked ? "checkmark.circle.fill" : "circle")
                                        .font(.body)
                                        .foregroundStyle(item.isChecked ? Theme.up : .secondary)
                                        .accessibilityHidden(true)

                                    Text(itemTitle)
                                        .font(.subheadline)
                                        .foregroundStyle(item.isChecked ? .primary : .secondary)
                                        .multilineTextAlignment(.leading)
                                        .fixedSize(horizontal: false, vertical: true)

                                    Spacer(minLength: Theme.Spacing.xs)
                                }
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(itemTitle), \(item.isChecked ? "checked" : "unchecked")")

                            Button {
                                checklist.removeAll { $0.id == itemID }
                            } label: {
                                Image(systemName: "minus.circle")
                                    .font(.body)
                                    .foregroundStyle(.secondary)
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove \(itemTitle)")
                        }
                    }
                }

                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    Text("Add Checklist Item")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)

                    HStack(spacing: Theme.Spacing.sm) {
                        TextField("Custom rule (e.g. Funding rate neutral)", text: $newItemTitle)
                            .submitLabel(.done)
                            .onSubmit(onAddItem)
                            .padding(.horizontal, Theme.Spacing.md)
                            .frame(minHeight: 44)
                            .background(
                                Theme.surfaceElevated,
                                in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                            )
                            .accessibilityLabel("Add Checklist Item")

                        Button(action: onAddItem) {
                            Image(systemName: "plus")
                                .font(.subheadline.weight(.bold))
                                .frame(minWidth: 44, minHeight: 44)
                        }
                        .buttonStyle(.glass)
                        .disabled(newItemTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityLabel("Add checklist item")
                    }
                }
            }
        }
    }
}

// MARK: - Thesis, Reflection, Lesson & SL Discipline Card (Content Layer)

private struct JournalNotesSectionCard: View {
    @Binding var preTradeThesis: String
    @Binding var postTradeReflection: String
    @Binding var lessonLearned: String
    @Binding var slDisciplineFollowed: Bool

    var body: some View {
        SurfaceCard(cornerRadius: Theme.Radius.xl, padding: Theme.Spacing.lg) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                SectionHeader(title: "Thesis & Reflection", icon: "text.alignleft")

                labeledMultilineField(
                    label: "Pre-Trade Thesis",
                    placeholder: "Why this setup? Key structure, invalidation & targets…",
                    text: $preTradeThesis,
                    lineRange: 3...6
                )

                labeledMultilineField(
                    label: "Post-Trade Reflection",
                    placeholder: "Did you follow your plan? What went well or slipped?",
                    text: $postTradeReflection,
                    lineRange: 3...6
                )

                labeledMultilineField(
                    label: "Lesson Learned",
                    placeholder: "One concrete adjustment for your next trade…",
                    text: $lessonLearned,
                    lineRange: 2...5
                )

                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    Toggle(isOn: $slDisciplineFollowed) {
                        Label(
                            "SL Discipline Followed",
                            systemImage: slDisciplineFollowed ? "checkmark.shield.fill" : "exclamationmark.shield.fill"
                        )
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(slDisciplineFollowed ? Theme.up : Theme.down)
                    }
                    .tint(Theme.up)

                    Text(
                        slDisciplineFollowed
                            ? "Stop-loss stayed at planned invalidation or tightened only."
                            : "Stop-loss was widened or bypassed during this trade."
                    )
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, Theme.Spacing.xs)
            }
        }
    }

    private func labeledMultilineField(
        label: String,
        placeholder: String,
        text: Binding<String>,
        lineRange: ClosedRange<Int>
    ) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            Text(label)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)

            TextField(placeholder, text: text, axis: .vertical)
                .lineLimit(lineRange)
                .padding(Theme.Spacing.md)
                .background(
                    Theme.surfaceElevated,
                    in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                )
                .accessibilityLabel(label)
        }
    }
}

// MARK: - Previews

#Preview("New Standalone") {
    let ud = UserDefaults(suiteName: "preview.journal.entry.new") ?? .standard
    let settings = AppSettings(defaults: ud)
    let market = MarketDataService(settings: settings)
    let watchlist = WatchlistStore(market: market, settings: settings)
    let portfolio = PortfolioStore(settings: settings)
    let psychology = PsychologyStore(settings: settings, secretStore: InMemorySecretStore(), defaults: ud)

    JournalEntrySheet(mode: .newStandalone)
        .environment(settings)
        .environment(watchlist)
        .environment(portfolio)
        .environment(psychology)
        .preferredColorScheme(.dark)
}

#Preview("From Paper Position") {
    let ud = UserDefaults(suiteName: "preview.journal.entry.pos") ?? .standard
    let settings = AppSettings(defaults: ud)
    let market = MarketDataService(settings: settings)
    let watchlist = WatchlistStore(market: market, settings: settings)
    let portfolio = PortfolioStore(settings: settings)
    let psychology = PsychologyStore(settings: settings, secretStore: InMemorySecretStore(), defaults: ud)
    let pos = PaperPosition(
        id: UUID(),
        signalID: UUID(),
        symbol: "BTCUSDT",
        market: .futures,
        timeframe: .h1,
        side: .long,
        openedAt: Date().addingTimeInterval(-3600),
        closedAt: nil,
        entryPrice: 67_420,
        lastPrice: 68_150,
        initialStopLoss: 66_400,
        activeStopLoss: 66_400,
        tp1: 68_950,
        tp2: 70_480,
        tp3: 72_000,
        quantity: 0.1,
        initialNotionalUSD: 6_742,
        riskUSD: 102,
        remainingFraction: 1.0,
        tp1Hit: false,
        tp2Hit: false,
        tp3Hit: false,
        realizedPnL: 0,
        exitPrice: nil,
        status: .open,
        entryVotes: []
    )

    JournalEntrySheet(mode: .newFromPosition(pos))
        .environment(settings)
        .environment(watchlist)
        .environment(portfolio)
        .environment(psychology)
        .preferredColorScheme(.dark)
}

#Preview("Edit Existing") {
    let ud = UserDefaults(suiteName: "preview.journal.entry.edit") ?? .standard
    let settings = AppSettings(defaults: ud)
    let market = MarketDataService(settings: settings)
    let watchlist = WatchlistStore(market: market, settings: settings)
    let portfolio = PortfolioStore(settings: settings)
    let psychology = PsychologyStore(settings: settings, secretStore: InMemorySecretStore(), defaults: ud)
    let existing = JournalEntry(
        id: UUID(),
        createdAt: Date().addingTimeInterval(-10_800),
        updatedAt: Date().addingTimeInterval(-7_200),
        positionID: nil,
        signalID: nil,
        symbol: "ETHUSDT",
        market: .futures,
        timeframe: .m15,
        side: .short,
        mood: .tilted,
        preTradeThesis: "Shorted breakdown without waiting for candle close.",
        checklist: JournalChecklistItem.freshDefaults(),
        postTradeReflection: "Entered out of frustration after a prior stop-out.",
        lessonLearned: "Walk away for 15 minutes after any full stop.",
        slDisciplineFollowed: false,
        outcomePnL: -140.0,
        outcomeR: -1.4
    )

    JournalEntrySheet(mode: .edit(existing, linkedPosition: nil))
        .environment(settings)
        .environment(watchlist)
        .environment(portfolio)
        .environment(psychology)
        .preferredColorScheme(.dark)
}
