import SwiftUI

/// Settings sub-screen exposing all 9 `DisciplineConfig` behavioral guard rules alongside
/// a live Content-Layer session status preview.
struct DisciplineSettingsView: View {
    @Environment(PsychologyStore.self) private var psychology
    @Environment(PortfolioStore.self) private var portfolio
    @Environment(TradingCoordinator.self) private var trading

    @State private var usdLimitText: String = ""
    @State private var usdLimitError: String? = nil
    @State private var showResetConfirm: Bool = false
    @FocusState private var isUSDFieldFocused: Bool

    var body: some View {
        Form {
            liveStatusSection
            dailyLossSection
            tiltCooldownSection
            overtradeSection
            stopLossSection
            resetSection
        }
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(AppBackground())
        .navigationTitle("Discipline Guard")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") {
                    commitUSDLimit()
                    isUSDFieldFocused = false
                }
                .fontWeight(.semibold)
            }
        }
        .confirmationDialog("Reset discipline rules?", isPresented: $showResetConfirm, titleVisibility: .visible) {
            Button("Reset Rules to Defaults", role: .destructive) {
                psychology.config = DisciplineConfig()
                syncUSDTextFromConfig()
                usdLimitError = nil
                refreshSnapshot()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Restores daily loss cap (3%), 3-loss tilt lock (60m), 6 trades/day cap, overtrade threshold (3 in 60m), and stop-loss widening warnings.")
        }
        .onAppear {
            syncUSDTextFromConfig()
            refreshSnapshot()
        }
        .onChange(of: psychology.config) { _, _ in
            refreshSnapshot()
        }
        .onChange(of: isUSDFieldFocused) { _, focused in
            if !focused {
                commitUSDLimit()
            }
        }
    }

    // MARK: - Form Sections

    private var liveStatusSection: some View {
        Section {
            DisciplineStatusPreviewCard(
                isEnabled: psychology.config.isEnabled,
                maxConsecutiveLosses: psychology.config.maxConsecutiveLosses,
                snapshot: psychology.disciplineSnapshot,
                onLockExpired: refreshSnapshot
            )
            .listRowInsets(EdgeInsets(top: Theme.Spacing.xs, leading: 0, bottom: Theme.Spacing.xs, trailing: 0))
            .listRowBackground(Color.clear)

            Toggle(isOn: Binding(
                get: { psychology.config.isEnabled },
                set: { psychology.config.isEnabled = $0 }
            )) {
                Label("Enable Discipline Guard", systemImage: "lock.shield.fill")
            }
            .tint(Theme.accent)
        } header: {
            Text("Live status")
        } footer: {
            Text(
                psychology.config.isEnabled
                    ? "Evaluates today's realized P&L, loss streak, and order frequency in real time. Hard locks pause paper and auto entries until cooldown or midnight reset."
                    : "Discipline Guard is off. New paper entries will not be blocked and stop-loss widening warnings are muted until re-enabled."
            )
        }
    }

    private var dailyLossSection: some View {
        Section {
            Stepper(
                value: Binding(
                    get: { psychology.config.dailyLossLimitPercent },
                    set: { newVal in
                        let clamped = max(0.0, min(25.0, (newVal * 10.0).rounded() / 10.0))
                        psychology.config.dailyLossLimitPercent = clamped
                    }
                ),
                in: 0.0...25.0,
                step: 0.5
            ) {
                LabeledContent("Daily loss limit (%)") {
                    Text(psychology.config.dailyLossLimitPercent > 0
                         ? String(format: "%.1f%%", psychology.config.dailyLossLimitPercent)
                         : "Off")
                        .monospacedDigit()
                        .foregroundStyle(psychology.config.dailyLossLimitPercent > 0 ? .primary : .secondary)
                }
            }

            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Text("Daily loss limit (USD)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)

                HStack(spacing: Theme.Spacing.sm) {
                    TextField("0 = disabled (e.g. 500)", text: $usdLimitText)
                        .keyboardType(.decimalPad)
                        .font(.body.monospacedDigit())
                        .focused($isUSDFieldFocused)
                        .padding(.horizontal, Theme.Spacing.md)
                        .frame(minHeight: 44)
                        .background(
                            Theme.surfaceElevated,
                            in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                        )
                        .accessibilityLabel("Daily loss limit in US dollars")

                    Button {
                        commitUSDLimit()
                        isUSDFieldFocused = false
                    } label: {
                        Text("Apply")
                            .font(.subheadline.weight(.semibold))
                            .frame(minWidth: 64, minHeight: 44)
                    }
                    .buttonStyle(.glass)
                    .accessibilityLabel("Apply daily USD loss limit")
                }

                if let err = usdLimitError {
                    Label(err, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(Theme.down)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(psychology.config.dailyLossLimitUSD > 0
                         ? "Active cap: $\(Format.price(psychology.config.dailyLossLimitUSD)) realized loss per day."
                         : "Currently disabled (0 USD). Percentage limit still applies if set above.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            .padding(.vertical, Theme.Spacing.xs)
        } header: {
            Text("Daily loss cap")
        } footer: {
            Text("Locks new entries until local midnight once today's realized loss hits either the % of equity cap or the fixed USD cap. Set either field to 0 to disable it independently.")
        }
        .disabled(!psychology.config.isEnabled)
        .opacity(psychology.config.isEnabled ? 1.0 : 0.55)
    }

    private var tiltCooldownSection: some View {
        Section {
            Stepper(
                value: Binding(
                    get: { psychology.config.maxConsecutiveLosses },
                    set: { psychology.config.maxConsecutiveLosses = max(0, min(10, $0)) }
                ),
                in: 0...10,
                step: 1
            ) {
                LabeledContent("Max consecutive losses") {
                    Text(psychology.config.maxConsecutiveLosses > 0
                         ? "\(psychology.config.maxConsecutiveLosses) losses"
                         : "Off")
                        .monospacedDigit()
                        .foregroundStyle(psychology.config.maxConsecutiveLosses > 0 ? .primary : .secondary)
                }
            }

            Stepper(
                value: Binding(
                    get: { psychology.config.cooldownMinutes },
                    set: { psychology.config.cooldownMinutes = max(0, min(480, $0)) }
                ),
                in: 0...480,
                step: 15
            ) {
                LabeledContent("Cooldown timer") {
                    Text(Self.formatMinutes(psychology.config.cooldownMinutes))
                        .monospacedDigit()
                        .foregroundStyle(psychology.config.cooldownMinutes > 0 ? .primary : .secondary)
                }
            }
        } header: {
            Text("Tilt lock & cooldown")
        } footer: {
            Text("Pauses new entries after back-to-back losing trades so you step away before revenge trading. Set either rule to 0 to turn off tilt cooldown.")
        }
        .disabled(!psychology.config.isEnabled)
        .opacity(psychology.config.isEnabled ? 1.0 : 0.55)
    }

    private var overtradeSection: some View {
        Section {
            Stepper(
                value: Binding(
                    get: { psychology.config.maxTradesPerDay },
                    set: { psychology.config.maxTradesPerDay = max(0, min(50, $0)) }
                ),
                in: 0...50,
                step: 1
            ) {
                LabeledContent("Max trades per day") {
                    Text(psychology.config.maxTradesPerDay > 0
                         ? "\(psychology.config.maxTradesPerDay) trades"
                         : "Unlimited")
                        .monospacedDigit()
                        .foregroundStyle(psychology.config.maxTradesPerDay > 0 ? .primary : .secondary)
                }
            }

            Stepper(
                value: Binding(
                    get: { psychology.config.overtradeMaxInWindow },
                    set: { psychology.config.overtradeMaxInWindow = max(0, min(20, $0)) }
                ),
                in: 0...20,
                step: 1
            ) {
                LabeledContent("Overtrade warning threshold") {
                    Text(psychology.config.overtradeMaxInWindow > 0
                         ? "\(psychology.config.overtradeMaxInWindow) trades"
                         : "Off")
                        .monospacedDigit()
                        .foregroundStyle(psychology.config.overtradeMaxInWindow > 0 ? .primary : .secondary)
                }
            }

            Stepper(
                value: Binding(
                    get: { psychology.config.overtradeWindowMinutes },
                    set: { psychology.config.overtradeWindowMinutes = max(0, min(240, $0)) }
                ),
                in: 0...240,
                step: 15
            ) {
                LabeledContent("Overtrade rolling window") {
                    Text(Self.formatMinutes(psychology.config.overtradeWindowMinutes))
                        .monospacedDigit()
                        .foregroundStyle(psychology.config.overtradeWindowMinutes > 0 ? .primary : .secondary)
                }
            }
        } header: {
            Text("Trade frequency & overtrading")
        } footer: {
            Text("Max trades per day triggers a hard lock until midnight. Reaching the overtrade threshold inside the rolling window displays a caution warning and confirmation prompt.")
        }
        .disabled(!psychology.config.isEnabled)
        .opacity(psychology.config.isEnabled ? 1.0 : 0.55)
    }

    private var stopLossSection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { psychology.config.warnOnStopLossWidenOrRemove },
                set: { psychology.config.warnOnStopLossWidenOrRemove = $0 }
            )) {
                Text("Warn when widening or removing SL")
            }
            .tint(Theme.accent)
        } header: {
            Text("Stop-loss discipline")
        } footer: {
            Text("Prompts for confirmation if you try to widen a stop-loss away from entry or remove it. Tightening a stop or moving to breakeven is always allowed without interruption.")
        }
        .disabled(!psychology.config.isEnabled)
        .opacity(psychology.config.isEnabled ? 1.0 : 0.55)
    }

    private var resetSection: some View {
        Section {
            Button(role: .destructive) {
                showResetConfirm = true
            } label: {
                Label("Reset Rules to Defaults", systemImage: "arrow.counterclockwise")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
        }
    }

    // MARK: - Helpers

    private func refreshSnapshot() {
        _ = psychology.refreshCombinedDiscipline(
            portfolio: portfolio,
            trading: trading
        )
    }

    private func syncUSDTextFromConfig() {
        let current = psychology.config.dailyLossLimitUSD
        if current <= 0 {
            usdLimitText = ""
        } else if current.rounded() == current {
            usdLimitText = String(format: "%.0f", current)
        } else {
            usdLimitText = String(format: "%.2f", current)
        }
    }

    private func commitUSDLimit() {
        let trimmed = usdLimitText.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmed.isEmpty {
            usdLimitError = nil
            psychology.config.dailyLossLimitUSD = 0.0
            return
        }

        guard let parsed = Format.parseDecimal(trimmed), parsed >= 0 else {
            usdLimitError = "Enter a valid non-negative USD amount (or leave blank for Off)."
            return
        }

        let capped = min(parsed, 10_000_000.0)
        usdLimitError = nil
        psychology.config.dailyLossLimitUSD = capped
        syncUSDTextFromConfig()
    }

    private static func formatMinutes(_ minutes: Int) -> String {
        guard minutes > 0 else { return "Off" }
        if minutes < 60 {
            return "\(minutes) min"
        }
        let hours = minutes / 60
        let rem = minutes % 60
        return String(format: "%dh %02dm", hours, rem)
    }
}

// MARK: - Live Status Preview Card (Content Layer — Solid SurfaceCard)

private struct DisciplineStatusPreviewCard: View {
    let isEnabled: Bool
    let maxConsecutiveLosses: Int
    let snapshot: DisciplineSnapshot
    let onLockExpired: () -> Void

    private var descriptor: (title: String, icon: String, color: Color, detail: String?) {
        guard isEnabled else {
            return ("Guard Disabled", "shield.slash", .secondary, "Enable above to enforce daily loss and tilt protections.")
        }
        switch snapshot.status {
        case .clear:
            return ("Clear — Ready to Trade", "checkmark.shield.fill", Theme.up, nil)
        case .warning(let reasons):
            return ("Warning Active", "exclamationmark.triangle.fill", Theme.amber, reasons.joined(separator: " • "))
        case .locked(let reason, _):
            return ("Locked", "lock.shield.fill", Theme.down, reason)
        }
    }

    private var tintColor: Color? {
        guard isEnabled else { return nil }
        switch snapshot.status {
        case .clear: return Theme.up
        case .warning: return Theme.amber
        case .locked: return Theme.down
        }
    }

    var body: some View {
        let info = descriptor
        SurfaceCard(cornerRadius: Theme.Radius.xl, tint: tintColor, padding: Theme.Spacing.md) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                HStack(alignment: .center, spacing: Theme.Spacing.sm) {
                    Image(systemName: info.icon)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(info.color)
                        .accessibilityHidden(true)

                    Text(info.title)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(info.color)

                    Spacer(minLength: Theme.Spacing.xs)

                    if isEnabled, case .locked(_, let unlocksAt) = snapshot.status, let unlocksAt {
                        DisciplineCountdownPill(unlocksAt: unlocksAt, onExpired: onLockExpired)
                    }
                }

                if let detail = info.detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: Theme.Spacing.md) {
                    metricColumn(
                        title: "Daily P&L",
                        value: formattedDailyPnL,
                        color: snapshot.dailyRealizedPnL == 0 ? .primary : Theme.change(snapshot.dailyRealizedPnL)
                    )
                    Spacer(minLength: 0)
                    metricColumn(
                        title: "Loss Streak",
                        value: "\(snapshot.consecutiveLosses)",
                        color: (maxConsecutiveLosses > 0 && snapshot.consecutiveLosses >= maxConsecutiveLosses) ? Theme.down : .primary
                    )
                    Spacer(minLength: 0)
                    metricColumn(
                        title: "Trades Today",
                        value: "\(snapshot.tradesToday)",
                        color: .primary
                    )
                }
            }
        }
    }

    private var formattedDailyPnL: String {
        let sign = snapshot.dailyRealizedPnL >= 0 ? "+$" : "-$"
        return sign + Format.price(abs(snapshot.dailyRealizedPnL))
    }

    private func metricColumn(title: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(color)
        }
        .accessibilityElement(children: .combine)
    }
}

#Preview("Discipline Settings") {
    let ud = UserDefaults(suiteName: "preview.discipline.settings") ?? .standard
    let settings = AppSettings(defaults: ud)
    let portfolio = PortfolioStore(settings: settings)
    let psychology = PsychologyStore(settings: settings, secretStore: InMemorySecretStore(), defaults: ud)
    let trading = TradingCoordinator(settings: settings, secretStore: InMemorySecretStore(), defaults: ud)
    let sampleTrades: [TradeOutcomeSummary] = [
        TradeOutcomeSummary(
            id: UUID(),
            symbol: "BTCUSDT",
            side: .long,
            openedAt: Date().addingTimeInterval(-3600),
            closedAt: Date().addingTimeInterval(-2400),
            realizedPnL: -120,
            isOpen: false,
            modeTag: "PAPER"
        ),
        TradeOutcomeSummary(
            id: UUID(),
            symbol: "ETHUSDT",
            side: .short,
            openedAt: Date().addingTimeInterval(-2200),
            closedAt: Date().addingTimeInterval(-1200),
            realizedPnL: -145,
            isOpen: false,
            modeTag: "PAPER"
        ),
        TradeOutcomeSummary(
            id: UUID(),
            symbol: "SOLUSDT",
            side: .long,
            openedAt: Date().addingTimeInterval(-900),
            closedAt: Date().addingTimeInterval(-300),
            realizedPnL: -110,
            isOpen: false,
            modeTag: "PAPER"
        )
    ]
    let _ = psychology.refreshDiscipline(trades: sampleTrades, accountEquity: 10_000)

    NavigationStack {
        DisciplineSettingsView()
    }
    .environment(settings)
    .environment(portfolio)
    .environment(psychology)
    .environment(trading)
    .preferredColorScheme(.dark)
}
