import SwiftUI

/// Reusable Content-Layer status & emergency control strip for active Testnet/Live execution modes.
/// Provides an immediate 1-tap "Pause Auto-Trading" button in Guarded Full-Auto mode, safe Resume
/// gated by Discipline Guard, and optional Semi-Auto execution shortcut.
struct AutoTradingStatusControl: View {
    @Environment(TradingCoordinator.self) private var trading
    @Environment(PsychologyStore.self) private var psychology
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var compact: Bool = false
    var semiAutoActionTitle: String? = nil
    var onSemiAutoAction: (() -> Void)? = nil
    var onOpenSettings: (() -> Void)? = nil

    private var isDisciplineLocked: Bool {
        psychology.disciplineSnapshot.status.isLocked
    }

    private var disciplineLockReason: String? {
        if case .locked(let reason, _) = psychology.disciplineSnapshot.status {
            return reason
        }
        return nil
    }

    private var surfaceTint: Color {
        if trading.executionMode.isFullAuto && trading.isEmergencyPaused {
            return Theme.amber
        }
        switch trading.executionMode.environment {
        case .paper: return Theme.cyan
        case .testnet: return Theme.amber
        case .live: return Theme.down
        }
    }

    var body: some View {
        SurfaceCard(
            cornerRadius: compact ? Theme.Radius.lg : Theme.Radius.xl,
            tint: surfaceTint,
            padding: compact ? Theme.Spacing.sm : Theme.Spacing.md
        ) {
            VStack(alignment: .leading, spacing: compact ? Theme.Spacing.xs : Theme.Spacing.sm) {
                headerRow

                if trading.executionMode.isFullAuto {
                    fullAutoControlRow
                } else if trading.executionMode.isSemiAuto,
                          let onSemiAutoAction,
                          let actionTitle = semiAutoActionTitle {
                    semiAutoActionRow(title: actionTitle, action: onSemiAutoAction)
                }

                if !compact {
                    statusFeedbackRow
                } else if let error = trading.lastError, !error.isEmpty {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(Theme.down)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: trading.isEmergencyPaused)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: trading.executionMode)
        .sensoryFeedback(.warning, trigger: trading.isEmergencyPaused) { _, paused in
            settings.haptics && paused
        }
    }

    private var headerRow: some View {
        HStack(alignment: .center, spacing: Theme.Spacing.sm) {
            ExecutionModeBadge(
                mode: trading.executionMode,
                isPaused: trading.isEmergencyPaused,
                compact: compact
            )

            Text(trading.selectedExchange.displayName)
                .font(compact ? .caption.weight(.semibold) : .subheadline.weight(.semibold))
                .foregroundStyle(.primary)

            Spacer(minLength: Theme.Spacing.xs)

            if trading.executionMode.isFullAuto {
                if trading.isEmergencyPaused {
                    HStack(spacing: Theme.Spacing.xs) {
                        Image(systemName: "pause.circle.fill")
                            .font(.caption2.weight(.bold))
                            .accessibilityHidden(true)
                        Text("PAUSED")
                            .font(.caption2.weight(.heavy))
                    }
                    .foregroundStyle(Theme.amber)
                    .padding(.horizontal, Theme.Spacing.sm)
                    .padding(.vertical, Theme.Spacing.xs)
                    .background(Theme.amber.opacity(0.16), in: .capsule)
                } else {
                    HStack(spacing: Theme.Spacing.xs) {
                        Image(systemName: trading.isForegrounded ? "bolt.fill" : "moon.fill")
                            .font(.caption2.weight(.bold))
                            .accessibilityHidden(true)
                        Text(trading.isForegrounded ? "ACTIVE" : "BG HALTED")
                            .font(.caption2.weight(.heavy))
                    }
                    .foregroundStyle(trading.isForegrounded ? Theme.up : Theme.amber)
                    .padding(.horizontal, Theme.Spacing.sm)
                    .padding(.vertical, Theme.Spacing.xs)
                    .background((trading.isForegrounded ? Theme.up : Theme.amber).opacity(0.16), in: .capsule)
                }
            } else if let onOpenSettings, !compact {
                Button(action: onOpenSettings) {
                    Text("Settings")
                        .font(.caption.weight(.semibold))
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.glass)
                .accessibilityLabel("Open Auto-Trading Settings")
            }
        }
    }

    @ViewBuilder
    private var fullAutoControlRow: some View {
        if !trading.isEmergencyPaused {
            Button(role: .destructive) {
                trading.pauseAutoTrading()
            } label: {
                Label("Pause Auto-Trading", systemImage: "pause.circle.fill")
                    .font(compact ? .caption.weight(.bold) : .subheadline.weight(.bold))
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.glassProminent)
            .tint(Theme.down)
            .accessibilityLabel("Pause Auto-Trading immediately")
        } else {
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Button {
                    trading.resumeAutoTrading()
                } label: {
                    Label("Resume Auto-Trading", systemImage: "play.circle.fill")
                        .font(compact ? .caption.weight(.bold) : .subheadline.weight(.bold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.glass)
                .disabled(isDisciplineLocked)
                .accessibilityLabel("Resume Auto-Trading")

                if let reason = disciplineLockReason {
                    Label("Resume blocked by Discipline Lock: \(reason)", systemImage: "lock.shield.fill")
                        .font(.caption2)
                        .foregroundStyle(Theme.down)
                        .fixedSize(horizontal: false, vertical: true)
                } else if !compact {
                    Text("Auto-trading is paused. Review open risk before resuming foreground execution.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func semiAutoActionRow(title: String, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            Button(action: action) {
                Label(title, systemImage: isDisciplineLocked ? "lock.shield.fill" : "faceid")
                    .font(compact ? .caption.weight(.bold) : .subheadline.weight(.bold))
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.glassProminent)
            .tint(trading.executionMode.isLive ? Theme.down : Theme.accent)
            .disabled(isDisciplineLocked)
            .accessibilityLabel(title)

            if let reason = disciplineLockReason {
                Label(reason, systemImage: "lock.shield.fill")
                    .font(.caption2)
                    .foregroundStyle(Theme.down)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var statusFeedbackRow: some View {
        if let error = trading.lastError, !error.isEmpty {
            Label(error, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(Theme.down)
                .fixedSize(horizontal: false, vertical: true)
        } else if let status = trading.lastStatusMessage, !status.isEmpty {
            Label(status, systemImage: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(Theme.up)
                .fixedSize(horizontal: false, vertical: true)
        } else if trading.executionMode.isFullAuto {
            Text("Risk \(String(format: "%.2f%%", trading.safetyConfig.riskPercent)) · Max \(Int(trading.safetyConfig.maxLeverage.rounded()))× · Min \(Int(trading.safetyConfig.minConfidence.rounded()))% conf · Max \(trading.safetyConfig.maxOpenPositions) open")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }
}

// MARK: - Foreground Guarded Full-Auto Signal Dispatcher

/// Deduplicates and dispatches fresh Council signals into `TradingCoordinator.executeFullAuto`
/// while Guarded Full-Auto is active, foregrounded, and not emergency-paused.
@MainActor
@Observable
final class AutoTradeSignalDispatcher {
    private static let maxTrackedSignalIDs = 500

    @ObservationIgnored private var evaluatedSignalIDs: Set<UUID> = []
    @ObservationIgnored private var evaluatedSignalOrder: [UUID] = []
    @ObservationIgnored private var inFlightSymbols: Set<String> = []

    private(set) var lastDispatchedSignalID: UUID?

    init() {}

    func evaluateIfFullAuto(
        signal: CouncilSignal,
        trading: TradingCoordinator,
        portfolio: PortfolioStore,
        psychology: PsychologyStore,
        settings: AppSettings
    ) async {
        guard trading.executionMode.isFullAuto,
              trading.isForegrounded,
              !trading.isEmergencyPaused else {
            return
        }

        guard signal.isActionable,
              !(signal.market == .spot && signal.side == .short) else {
            return
        }

        guard signal.confidence.isFinite,
              trading.safetyConfig.minConfidence.isFinite,
              signal.confidence >= trading.safetyConfig.minConfidence else {
            return
        }

        guard !evaluatedSignalIDs.contains(signal.id) else {
            return
        }

        let symbolKey = signal.symbol.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !symbolKey.isEmpty, !inFlightSymbols.contains(symbolKey) else {
            return
        }

        recordEvaluatedSignalID(signal.id)
        inFlightSymbols.insert(symbolKey)
        defer { inFlightSymbols.remove(symbolKey) }

        let rawEquity = portfolio.stats.equity
        let accountEquity = (rawEquity.isFinite && rawEquity > 0)
            ? rawEquity
            : max(100.0, settings.paperStartingBalance)

        // Always refresh combined Discipline Guard immediately before dispatch.
        // Do NOT early-return when locked: calling `executeFullAuto` latches
        // `isEmergencyPaused = true` and records `fullAuto.blocked` in the audit log.
        let snapshot = psychology.refreshCombinedDiscipline(portfolio: portfolio, trading: trading)

        let result = await trading.executeFullAuto(
            signal: signal,
            accountEquity: accountEquity,
            disciplineStatus: snapshot.status
        )

        if case .success = result {
            lastDispatchedSignalID = signal.id
            _ = psychology.refreshCombinedDiscipline(portfolio: portfolio, trading: trading)
            await trading.refreshPositions()
            _ = psychology.refreshCombinedDiscipline(portfolio: portfolio, trading: trading)
        }
    }

    private func recordEvaluatedSignalID(_ id: UUID) {
        if evaluatedSignalIDs.insert(id).inserted {
            evaluatedSignalOrder.append(id)
            while evaluatedSignalOrder.count > Self.maxTrackedSignalIDs {
                let oldest = evaluatedSignalOrder.removeFirst()
                evaluatedSignalIDs.remove(oldest)
            }
        }
    }
}

#Preview("Auto-Trading Controls") {
    let ud = UserDefaults(suiteName: "preview.autotrading.controls") ?? .standard
    let settings = AppSettings(defaults: ud)
    let keyStore = InMemorySecretStore()
    let safety = TradingSafetyController(mode: .paper)
    let trading = TradingCoordinator(settings: settings, secretStore: keyStore, safetyController: safety, defaults: ud)
    let psychology = PsychologyStore(settings: settings, secretStore: keyStore, defaults: ud)

    VStack(spacing: Theme.Spacing.md) {
        AutoTradingStatusControl(compact: false)
        AutoTradingStatusControl(compact: true, semiAutoActionTitle: "Execute TESTNET LONG", onSemiAutoAction: {})
    }
    .padding(Theme.Spacing.lg)
    .background(AppBackground())
    .environment(settings)
    .environment(trading)
    .environment(psychology)
    .preferredColorScheme(.dark)
}
