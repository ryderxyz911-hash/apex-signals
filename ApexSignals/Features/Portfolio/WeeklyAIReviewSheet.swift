import SwiftUI

/// Manual-only Weekly AI Review sheet inspecting the past 7 days of trade outcomes and journal logs.
/// STRICT POLICY: Never invokes `generateWeeklyReview` from `.task` or `.onAppear` — generation
/// requires an explicit tap on "Generate Weekly AI Review" or "Refresh".
/// Contains ZERO nested `.sheet` or `.fullScreenCover` modifiers.
struct WeeklyAIReviewSheet: View {
    /// Optional sample review used strictly by SwiftUI `#Preview`s when `psychology.cachedReview` is empty.
    var previewReview: WeeklyAIReview? = nil

    @Environment(PsychologyStore.self) private var psychology
    @Environment(PortfolioStore.self) private var portfolio
    @Environment(AppSettings.self) private var settings
    @Environment(AppRouter.self) private var router
    @Environment(\.dismiss) private var dismiss

    @State private var generationTask: Task<Void, Never>? = nil
    @State private var generationToken: UInt64 = 0
    @State private var showClearCacheConfirm: Bool = false

    private var hasActiveAPIKey: Bool {
        _ = settings.credentialsVersion
        let key = psychology.secretStore.get(settings.aiProvider.keychainAccount) ?? ""
        return !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var liveSummary: WeeklyTradingSummary {
        psychology.weeklySummary(positions: portfolio.positions)
    }

    private var recentEntryCount: Int {
        WeeklyAIReviewService.windowEntries(from: psychology.entries, now: Date()).count
    }

    private var hasWeeklyData: Bool {
        liveSummary.totalTrades > 0 || recentEntryCount > 0
    }

    private var hasMatchingCache: Bool {
        psychology.hasValidCachedReview(positions: portfolio.positions)
    }

    private var activeReview: WeeklyAIReview? {
        psychology.cachedReview ?? previewReview
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: Theme.Spacing.md) {
                    if !hasActiveAPIKey {
                        WeeklyMissingKeyCard(provider: settings.aiProvider) {
                            dismiss()
                            router.openSettings()
                        }
                    }

                    WeeklyReviewControlCard(
                        provider: settings.aiProvider,
                        model: settings.model(for: settings.aiProvider),
                        isGenerating: psychology.isGeneratingReview,
                        hasAPIKey: hasActiveAPIKey,
                        hasWeeklyData: hasWeeklyData,
                        hasCachedReview: psychology.cachedReview != nil,
                        hasMatchingCache: hasMatchingCache,
                        onGenerate: { startGeneration(forceRefresh: false) },
                        onRefresh: { startGeneration(forceRefresh: true) },
                        onCancel: cancelGeneration,
                        onRequestClearCache: { showClearCacheConfirm = true }
                    )

                    if let errorMessage = psychology.reviewError {
                        ErrorBanner(message: errorMessage) {
                            startGeneration(forceRefresh: true)
                        }
                    }

                    if let review = activeReview {
                        WeeklyDisciplineHeroCard(
                            review: review,
                            isCacheFresh: hasMatchingCache
                        )

                        WeeklyStatsSummaryCard(
                            summary: review.summary,
                            maxConsecutiveLosses: psychology.config.maxConsecutiveLosses
                        )

                        WeeklySessionsCard(sessions: review.summary.sessions)

                        if !review.behavioralInsights.isEmpty {
                            WeeklyListSectionCard(
                                title: "Behavioral Insights",
                                icon: "brain.head.profile",
                                bulletIcon: "lightbulb.fill",
                                accentColor: Theme.cyan,
                                items: review.behavioralInsights
                            )
                        }

                        if !review.topLeaks.isEmpty {
                            WeeklyTopLeaksCard(leaks: review.topLeaks)
                        }

                        if !review.strengths.isEmpty {
                            WeeklyListSectionCard(
                                title: "Strengths",
                                icon: "checkmark.seal.fill",
                                bulletIcon: "checkmark.circle.fill",
                                accentColor: Theme.up,
                                items: review.strengths
                            )
                        }

                        if !review.actionItems.isEmpty {
                            WeeklyActionItemsCard(items: review.actionItems)
                        }
                    } else if !hasWeeklyData {
                        WeeklyEmptyActivityCard()
                    } else {
                        WeeklyStatsSummaryCard(
                            summary: liveSummary,
                            maxConsecutiveLosses: psychology.config.maxConsecutiveLosses
                        )
                        WeeklySessionsCard(sessions: liveSummary.sessions)
                    }
                }
                .padding(Theme.Spacing.lg)
            }
            .background(AppBackground())
            .navigationTitle("Weekly AI Review")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmationDialog(
                "Clear cached Weekly AI Review?",
                isPresented: $showClearCacheConfirm,
                titleVisibility: .visible
            ) {
                Button("Clear Cache", role: .destructive) {
                    clearCache()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Removes the saved review from this device. You can generate a fresh review anytime.")
            }
            .onDisappear {
                generationToken &+= 1
                generationTask?.cancel()
                generationTask = nil
            }
        }
    }

    private func startGeneration(forceRefresh: Bool) {
        generationTask?.cancel()
        generationToken &+= 1
        let token = generationToken
        let positionsSnapshot = portfolio.positions
        generationTask = Task {
            await psychology.generateWeeklyReview(
                positions: positionsSnapshot,
                forceRefresh: forceRefresh
            )
            if generationToken == token {
                generationTask = nil
            }
        }
    }

    private func cancelGeneration() {
        generationToken &+= 1
        generationTask?.cancel()
        generationTask = nil
    }

    private func clearCache() {
        generationToken &+= 1
        generationTask?.cancel()
        generationTask = nil
        psychology.clearCachedReview()
    }
}

// MARK: - Missing API Key Recovery Card (Content Layer + Control Button)

private struct WeeklyMissingKeyCard: View {
    let provider: AIProvider
    let onOpenSettings: () -> Void

    var body: some View {
        SurfaceCard(cornerRadius: Theme.Radius.xl, tint: Theme.amber, padding: Theme.Spacing.lg) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                HStack(spacing: Theme.Spacing.sm) {
                    Image(systemName: "key.fill")
                        .font(.headline)
                        .foregroundStyle(Theme.amber)
                        .accessibilityHidden(true)
                    Text("Missing \(provider.title) API Key")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Theme.amber)
                }

                Text("Open Settings → AI Council → Provider (\(provider.title)) and save your API key in the iOS Keychain.")
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)

                Button(action: onOpenSettings) {
                    Label("Open Settings", systemImage: "gearshape.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.glass)
            }
        }
    }
}

// MARK: - Manual Generation & Cache Control Card

private struct WeeklyReviewControlCard: View {
    let provider: AIProvider
    let model: String
    let isGenerating: Bool
    let hasAPIKey: Bool
    let hasWeeklyData: Bool
    let hasCachedReview: Bool
    let hasMatchingCache: Bool
    let onGenerate: () -> Void
    let onRefresh: () -> Void
    let onCancel: () -> Void
    let onRequestClearCache: () -> Void

    private var canRunAI: Bool {
        hasAPIKey && hasWeeklyData && !isGenerating
    }

    var body: some View {
        SurfaceCard(cornerRadius: Theme.Radius.card, tint: Theme.violet, padding: Theme.Spacing.lg) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                HStack(alignment: .center, spacing: Theme.Spacing.sm) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("7-Day Psychology Coach")
                            .font(.subheadline.weight(.bold))
                        Text("\(provider.title) · \(model)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: Theme.Spacing.xs)

                    if hasMatchingCache {
                        HStack(spacing: Theme.Spacing.xs) {
                            Image(systemName: "internaldrive.fill")
                                .font(.caption2.weight(.bold))
                                .accessibilityHidden(true)
                            Text("CACHED")
                                .font(.caption2.weight(.heavy))
                        }
                        .foregroundStyle(Theme.cyan)
                        .padding(.horizontal, Theme.Spacing.sm)
                        .padding(.vertical, Theme.Spacing.xs)
                        .background(Theme.cyan.opacity(0.16), in: .capsule)
                    }
                }

                if hasCachedReview && !hasMatchingCache {
                    Label("New trades or journal entries logged since last review.", systemImage: "arrow.triangle.2.circlepath")
                        .font(.caption)
                        .foregroundStyle(Theme.amber)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if isGenerating {
                    HStack(spacing: Theme.Spacing.md) {
                        ProgressView()
                        Text("Analyzing 7-day psychology data…")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Spacer(minLength: Theme.Spacing.xs)
                        Button(action: onCancel) {
                            Text("Cancel")
                                .font(.caption.weight(.bold))
                                .frame(minWidth: 64, minHeight: 44)
                        }
                        .buttonStyle(.glass)
                        .tint(Theme.amber)
                    }
                } else {
                    Button(action: onGenerate) {
                        Label("Generate Weekly AI Review", systemImage: "sparkles")
                            .font(.subheadline.weight(.bold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(Theme.violet)
                    .disabled(!canRunAI)

                    if hasCachedReview {
                        HStack(spacing: Theme.Spacing.sm) {
                            Button(action: onRefresh) {
                                Label("Refresh", systemImage: "arrow.clockwise")
                                    .font(.caption.weight(.semibold))
                                    .frame(maxWidth: .infinity, minHeight: 44)
                            }
                            .buttonStyle(.glass)
                            .disabled(!canRunAI)

                            Button(role: .destructive, action: onRequestClearCache) {
                                Label("Clear Cache", systemImage: "trash")
                                    .font(.caption.weight(.semibold))
                                    .frame(maxWidth: .infinity, minHeight: 44)
                            }
                            .buttonStyle(.glass)
                        }
                    }

                    if !hasWeeklyData {
                        Text("Log at least one journal entry or close a paper trade in the past 7 days to enable Weekly AI Review.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if !hasAPIKey {
                        Text("Save an API key for \(provider.title) in Settings to unlock AI review generation.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}

// MARK: - Empty 7-Day Activity Card

private struct WeeklyEmptyActivityCard: View {
    var body: some View {
        SurfaceCard(cornerRadius: Theme.Radius.xl, padding: Theme.Spacing.lg) {
            VStack(spacing: Theme.Spacing.md) {
                Image(systemName: "calendar.badge.clock")
                    .font(.title2)
                    .foregroundStyle(Theme.cyan)
                    .accessibilityHidden(true)

                Text("No 7-day trading activity yet")
                    .font(.subheadline.weight(.bold))

                Text("Once you close paper trades or log journal entries during the past 7 days, your local stats and UTC session patterns appear here ready for an on-demand AI review.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
        }
    }
}

// MARK: - Discipline Score & Executive Summary Hero Card

private struct WeeklyDisciplineHeroCard: View {
    let review: WeeklyAIReview
    let isCacheFresh: Bool

    private var tier: (label: String, icon: String, color: Color) {
        if review.disciplineScore >= 80 {
            return ("Strong Discipline", "checkmark.shield.fill", Theme.up)
        }
        if review.disciplineScore >= 55 {
            return ("Moderate Discipline", "shield.lefthalf.filled", Theme.amber)
        }
        return ("High Leak Risk", "exclamationmark.shield.fill", Theme.down)
    }

    var body: some View {
        let info = tier
        SurfaceCard(cornerRadius: Theme.Radius.card, tint: info.color, padding: Theme.Spacing.lg) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.xs) {
                    Text("\(review.disciplineScore)")
                        .font(.largeTitle.weight(.heavy))
                        .monospacedDigit()
                        .foregroundStyle(info.color)

                    Text("/ 100")
                        .font(.subheadline.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)

                    Spacer(minLength: Theme.Spacing.xs)

                    HStack(spacing: Theme.Spacing.xs) {
                        Image(systemName: info.icon)
                            .font(.caption2.weight(.bold))
                            .accessibilityHidden(true)
                        Text(info.label)
                            .font(.caption2.weight(.heavy))
                    }
                    .foregroundStyle(info.color)
                    .padding(.horizontal, Theme.Spacing.sm)
                    .padding(.vertical, Theme.Spacing.xs)
                    .background(info.color.opacity(0.16), in: .capsule)
                }

                ProgressView(value: Double(review.disciplineScore), total: 100)
                    .tint(info.color)
                    .accessibilityHidden(true)

                HStack(spacing: Theme.Spacing.sm) {
                    Text("\(review.provider.shortLabel) · \(review.model) · \(review.generatedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()

                    if isCacheFresh {
                        Text("CACHED")
                            .font(.caption2.weight(.heavy))
                            .foregroundStyle(Theme.cyan)
                    }
                }

                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    Text("Executive Summary")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)

                    Text(review.executiveSummary)
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

// MARK: - 7-Day Stats Summary (6 KPI Tiles)

private struct WeeklyStatsSummaryCard: View {
    let summary: WeeklyTradingSummary
    var maxConsecutiveLosses: Int = DisciplineConfig().maxConsecutiveLosses

    private let columns = [
        GridItem(.flexible(), spacing: Theme.Spacing.md),
        GridItem(.flexible(), spacing: Theme.Spacing.md)
    ]

    private var decidedTrades: Int { summary.wins + summary.losses }

    private var tiltThresholdHit: Bool {
        maxConsecutiveLosses > 0 && summary.maxConsecutiveLosses >= maxConsecutiveLosses
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            SectionHeader(title: "7-Day Stats Summary", icon: "chart.bar.fill")
                .padding(.horizontal, Theme.Spacing.xs)

            LazyVGrid(columns: columns, spacing: Theme.Spacing.md) {
                kpiTile(
                    title: "7-Day Trades",
                    value: "\(summary.totalTrades)",
                    subtitle: "\(summary.wins)W · \(summary.losses)L",
                    icon: "arrow.left.arrow.right",
                    color: Theme.cyan
                )

                kpiTile(
                    title: "Win Rate",
                    value: decidedTrades > 0 ? String(format: "%.1f%%", summary.winRatePercent) : "—",
                    subtitle: decidedTrades > 0 ? "\(decidedTrades) decided" : "No closed trades",
                    icon: "target",
                    color: decidedTrades > 0 ? (summary.winRatePercent >= 50 ? Theme.up : Theme.down) : .secondary
                )

                kpiTile(
                    title: "Net P&L",
                    value: (summary.netPnL >= 0 ? "+$" : "-$") + Format.price(abs(summary.netPnL)),
                    subtitle: "7-day realized",
                    icon: summary.netPnL >= 0 ? "arrow.up.right" : "arrow.down.right",
                    color: Theme.change(summary.netPnL)
                )

                kpiTile(
                    title: "Max Loss Streak",
                    value: "\(summary.maxConsecutiveLosses)",
                    subtitle: tiltThresholdHit
                        ? "Tilt threshold hit"
                        : (maxConsecutiveLosses == 0 ? "Tilt lock off" : "Controlled"),
                    icon: "flame.fill",
                    color: tiltThresholdHit ? Theme.down : Theme.cyan
                )

                kpiTile(
                    title: "SL Violations",
                    value: "\(summary.slViolationsCount)",
                    subtitle: summary.slViolationsCount > 0 ? "Widened / bypassed" : "All SLs respected",
                    icon: summary.slViolationsCount > 0 ? "exclamationmark.shield.fill" : "checkmark.shield.fill",
                    color: summary.slViolationsCount > 0 ? Theme.down : Theme.up
                )

                kpiTile(
                    title: "Checklist Adherence",
                    value: String(format: "%.0f%%", summary.checklistAdherencePercent),
                    subtitle: "Items completed",
                    icon: "checklist",
                    color: summary.checklistAdherencePercent >= 75 ? Theme.up : Theme.amber
                )
            }
        }
    }

    private func kpiTile(title: String, value: String, subtitle: String, icon: String, color: Color) -> some View {
        SurfaceCard(cornerRadius: Theme.Radius.xl, padding: Theme.Spacing.md) {
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                HStack {
                    Image(systemName: icon)
                        .foregroundStyle(color)
                        .accessibilityHidden(true)
                    Spacer()
                    Text(title)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Text(value)
                    .font(.title3.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 4 UTC Trading Sessions Card

private struct WeeklySessionsCard: View {
    let sessions: [SessionStat]

    var body: some View {
        SurfaceCard(cornerRadius: Theme.Radius.card, padding: Theme.Spacing.lg) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                SectionHeader(title: "UTC Sessions", icon: "globe", trailing: "4 × 6h UTC")

                VStack(spacing: Theme.Spacing.sm) {
                    ForEach(sessions) { session in
                        HStack(alignment: .center, spacing: Theme.Spacing.md) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(session.name)
                                    .font(.subheadline.weight(.semibold))
                                Text(Self.hoursSubtitle(for: session.name))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }

                            Spacer(minLength: Theme.Spacing.xs)

                            Text("\(session.trades)t · \(session.wins)W–\(session.losses)L")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()

                            VStack(alignment: .trailing, spacing: 2) {
                                let decided = session.wins + session.losses
                                Text(decided > 0 ? String(format: "%.0f%%", session.winRatePercent) : "—")
                                    .font(.caption.weight(.bold))
                                    .monospacedDigit()
                                    .foregroundStyle(decided > 0 ? (session.winRatePercent >= 50 ? Theme.up : Theme.down) : .secondary)

                                Text((session.netPnL >= 0 ? "+$" : "-$") + Format.price(abs(session.netPnL)))
                                    .font(.caption2.weight(.semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(session.trades > 0 ? Theme.change(session.netPnL) : Color.secondary)
                            }
                            .frame(minWidth: 74, alignment: .trailing)
                        }
                        .padding(Theme.Spacing.sm)
                        .background(
                            Theme.surfaceElevated,
                            in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                        )
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }

    private static func hoursSubtitle(for name: String) -> String {
        switch name.lowercased() {
        case "asia": return "00:00–05:59 UTC"
        case "london": return "06:00–11:59 UTC"
        case "ny", "new york", "us": return "12:00–17:59 UTC"
        default: return "18:00–23:59 UTC"
        }
    }
}

// MARK: - Top Behavioral Leaks Card

private struct WeeklyTopLeaksCard: View {
    let leaks: [BehavioralLeak]

    var body: some View {
        SurfaceCard(cornerRadius: Theme.Radius.card, tint: Theme.down, padding: Theme.Spacing.lg) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                SectionHeader(
                    title: "Top Behavioral Leaks",
                    icon: "exclamationmark.triangle.fill",
                    trailing: "\(leaks.count)"
                )

                VStack(spacing: Theme.Spacing.sm) {
                    ForEach(Array(leaks.enumerated()), id: \.offset) { _, leak in
                        let style = Self.severityStyle(leak.severity)
                        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                            HStack(alignment: .center, spacing: Theme.Spacing.sm) {
                                Text(leak.title)
                                    .font(.subheadline.weight(.bold))
                                    .fixedSize(horizontal: false, vertical: true)

                                Spacer(minLength: Theme.Spacing.xs)

                                HStack(spacing: 2) {
                                    Image(systemName: style.icon)
                                        .font(.caption2.weight(.bold))
                                        .accessibilityHidden(true)
                                    Text(style.label)
                                        .font(.caption2.weight(.heavy))
                                }
                                .foregroundStyle(style.color)
                                .padding(.horizontal, Theme.Spacing.sm)
                                .padding(.vertical, 2)
                                .background(style.color.opacity(0.16), in: .capsule)
                            }

                            if !leak.evidence.isEmpty {
                                Text(leak.evidence)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(Theme.Spacing.md)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            Theme.surfaceElevated,
                            in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                        )
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }

    private static func severityStyle(_ raw: String) -> (icon: String, label: String, color: Color) {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch lower {
        case "high":
            return ("exclamationmark.octagon.fill", "HIGH", Theme.down)
        case "medium":
            return ("exclamationmark.triangle.fill", "MEDIUM", Theme.amber)
        default:
            let text = lower.isEmpty ? "LOW" : lower.uppercased()
            return ("info.circle.fill", text, Theme.cyan)
        }
    }
}

// MARK: - Behavioral Insights & Strengths Card (Reused)

private struct WeeklyListSectionCard: View {
    let title: String
    let icon: String
    let bulletIcon: String
    let accentColor: Color
    let items: [String]

    var body: some View {
        SurfaceCard(cornerRadius: Theme.Radius.card, padding: Theme.Spacing.lg) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                SectionHeader(title: title, icon: icon, trailing: "\(items.count)")

                VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                    ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                        HStack(alignment: .top, spacing: Theme.Spacing.sm) {
                            Image(systemName: bulletIcon)
                                .font(.caption.weight(.bold))
                                .foregroundStyle(accentColor)
                                .padding(.top, 2)
                                .accessibilityHidden(true)
                            Text(item)
                                .font(.subheadline)
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }
}

// MARK: - Numbered Action Items Card

private struct WeeklyActionItemsCard: View {
    let items: [String]

    var body: some View {
        SurfaceCard(cornerRadius: Theme.Radius.card, tint: Theme.violet, padding: Theme.Spacing.lg) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                SectionHeader(title: "Action Items", icon: "checklist", trailing: "\(items.count)")

                VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                    ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
                        HStack(alignment: .top, spacing: Theme.Spacing.md) {
                            Text("\(idx + 1)")
                                .font(.caption.weight(.heavy))
                                .monospacedDigit()
                                .foregroundStyle(.white)
                                .frame(width: 24, height: 24)
                                .background(Theme.violet, in: .circle)
                                .accessibilityHidden(true)

                            Text(item)
                                .font(.subheadline)
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("Action item \(idx + 1): \(item)")
                    }
                }
            }
        }
    }
}

// MARK: - Previews

#Preview("Weekly AI Review – Populated") {
    let ud = UserDefaults(suiteName: "preview.weekly.populated") ?? .standard
    let settings = AppSettings(defaults: ud)
    let portfolio = PortfolioStore(settings: settings)
    let store = InMemorySecretStore(initial: [AIProvider.gemini.keychainAccount: "AIza-preview-key"])
    let psychology = PsychologyStore(settings: settings, secretStore: store, defaults: ud)
    let router = AppRouter()

    let now = Date()
    let sampleSummary = WeeklyTradingSummary(
        windowStart: now.addingTimeInterval(-7 * 86_400),
        windowEnd: now,
        totalTrades: 9,
        wins: 6,
        losses: 3,
        winRatePercent: 66.7,
        netPnL: 642.80,
        maxConsecutiveLosses: 2,
        slViolationsCount: 1,
        checklistAdherencePercent: 84.0,
        sessions: [
            SessionStat(name: "Asia", trades: 2, wins: 2, losses: 0, winRatePercent: 100.0, netPnL: 310.0),
            SessionStat(name: "London", trades: 3, wins: 2, losses: 1, winRatePercent: 66.7, netPnL: 245.5),
            SessionStat(name: "NY", trades: 3, wins: 2, losses: 1, winRatePercent: 66.7, netPnL: 212.3),
            SessionStat(name: "Late UTC", trades: 1, wins: 0, losses: 1, winRatePercent: 0.0, netPnL: -125.0)
        ]
    )
    let sampleReview = WeeklyAIReview(
        id: UUID(),
        generatedAt: now.addingTimeInterval(-900),
        dataFingerprint: "preview-fp",
        provider: .gemini,
        model: AIProvider.gemini.defaultModel,
        disciplineScore: 82,
        executiveSummary: "Strong execution during Asia and London sessions (+$555.50 combined) with 84% checklist completion. Your lone stop-loss widening occurred late in the UTC day after chasing a 15m move.",
        behavioralInsights: [
            "Trades logged as Calm or Patient won 80% of the time with clean 2.0R average payoff.",
            "Late UTC entries showed lower patience and accounted for your single SL violation.",
            "Respecting your 3-loss guard prevented tilt streaks from exceeding 2 losses."
        ],
        topLeaks: [
            BehavioralLeak(
                title: "Late UTC FOMO Entries",
                evidence: "1 loss (-$125.00) opened after 18:00 UTC with only 2/5 checklist items checked.",
                severity: "high"
            ),
            BehavioralLeak(
                title: "Post-Loss Stop Adjustment",
                evidence: "1 stop-loss violation recorded immediately following an intraday stop-out.",
                severity: "medium"
            )
        ],
        strengths: [
            "Consistent 1% fixed risk sizing across all 9 closed positions.",
            "Strong HTF alignment discipline during London and NY opens."
        ],
        actionItems: [
            "Require 4/5 checklist items before entering any trade after 18:00 UTC.",
            "Set a mandatory 15-minute review pause before editing any active stop-loss.",
            "Continue journaling pre-trade thesis before pressing Open Paper."
        ],
        summary: sampleSummary
    )

    WeeklyAIReviewSheet(previewReview: sampleReview)
        .environment(settings)
        .environment(portfolio)
        .environment(psychology)
        .environment(router)
        .preferredColorScheme(.dark)
}

#Preview("Weekly AI Review – Empty / Missing Key") {
    let ud = UserDefaults(suiteName: "preview.weekly.empty") ?? .standard
    let settings = AppSettings(defaults: ud)
    let portfolio = PortfolioStore(settings: settings)
    let psychology = PsychologyStore(settings: settings, secretStore: InMemorySecretStore(), defaults: ud)
    let router = AppRouter()

    WeeklyAIReviewSheet()
        .environment(settings)
        .environment(portfolio)
        .environment(psychology)
        .environment(router)
        .preferredColorScheme(.dark)
}
