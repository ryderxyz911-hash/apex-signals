import SwiftUI

/// Settings screen configuring Binance/Bybit execution mode (Paper / Testnet / Live × Semi-Auto /
/// Guarded Full-Auto), Testnet validation, Live unlock checklist with Face ID, emergency Pause/Resume,
/// and strict risk guard rails.
struct AutoTradingSettingsView: View {
    @Environment(TradingCoordinator.self) private var trading
    @Environment(PsychologyStore.self) private var psychology
    @Environment(PortfolioStore.self) private var portfolio
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var binanceTestnetMarket: MarketType = .futures
    @State private var didSeedMarket: Bool = false
    @State private var pendingMode: ExecutionMode? = nil
    @State private var auditingEnvironment: TradingEnvironment? = nil
    @State private var modeFeedbackTrigger: Int = 0

    private var isDisciplineLocked: Bool {
        psychology.disciplineSnapshot.status.isLocked
    }

    private var disciplineLockReason: String? {
        if case .locked(let reason, _) = psychology.disciplineSnapshot.status {
            return reason
        }
        return nil
    }

    var body: some View {
        @Bindable var trading = trading
        let _ = settings.credentialsVersion
        let exchange = trading.selectedExchange
        let hasTestnetKeys = trading.hasCredentials(exchange: exchange, environment: .testnet)
        let hasLiveKeys = trading.hasCredentials(exchange: exchange, environment: .live)
        let testnetReport = trading.permissionReport(exchange: exchange, environment: .testnet)
        let liveReport = trading.permissionReport(exchange: exchange, environment: .live)
        let liveGatesReady = trading.testnetValidated && (liveReport?.passedSafetyCheck == true)

        Form {
            statusAndEmergencySection
            exchangeAndValidationSection(
                exchange: exchange,
                hasTestnetKeys: hasTestnetKeys,
                hasLiveKeys: hasLiveKeys,
                testnetReport: testnetReport,
                liveReport: liveReport
            )
            executionModeSection(
                liveReport: liveReport,
                liveGatesReady: liveGatesReady
            )
            riskGuardRailsSection
        }
        .scrollContentBackground(.hidden)
        .background(AppBackground())
        .navigationTitle("Auto-Trading")
        .navigationBarTitleDisplayMode(.inline)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: trading.executionMode)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: trading.isEmergencyPaused)
        .sensoryFeedback(.selection, trigger: modeFeedbackTrigger) { _, _ in settings.haptics }
        .onAppear {
            if !didSeedMarket {
                binanceTestnetMarket = settings.marketType
                didSeedMarket = true
            }
            _ = psychology.refreshCombinedDiscipline(portfolio: portfolio, trading: trading)
        }
    }

    // MARK: - Section 1: Live Status & Emergency Control

    private var statusAndEmergencySection: some View {
        Section {
            AutoTradingSettingsStatusCard(
                mode: trading.executionMode,
                exchange: trading.selectedExchange,
                isEmergencyPaused: trading.isEmergencyPaused,
                isForegrounded: trading.isForegrounded,
                isDisciplineLocked: isDisciplineLocked,
                disciplineLockReason: disciplineLockReason,
                isSwitchingMode: pendingMode != nil,
                onPause: { trading.pauseAutoTrading() },
                onResume: { trading.resumeAutoTrading() },
                onReturnToPaper: { Task { await requestMode(.paper) } }
            )
            .listRowInsets(EdgeInsets(top: Theme.Spacing.xs, leading: 0, bottom: Theme.Spacing.xs, trailing: 0))
            .listRowBackground(Color.clear)
        } header: {
            Text("Execution Status")
        } footer: {
            Text("Apex always starts in Paper mode on every cold launch. Guarded Full-Auto runs strictly while foregrounded and halts immediately if Discipline Guard locks.")
        }
    }

    // MARK: - Section 2: Exchange, Keys & Permission Audits

    private func exchangeAndValidationSection(
        exchange: TradingExchange,
        hasTestnetKeys: Bool,
        hasLiveKeys: Bool,
        testnetReport: APIKeyPermissionReport?,
        liveReport: APIKeyPermissionReport?
    ) -> some View {
        @Bindable var trading = trading
        return Section {
            Picker("Exchange", selection: $trading.selectedExchange) {
                ForEach(TradingExchange.allCases) { item in
                    Text(item.displayName).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityLabel("Trading exchange")

            NavigationLink {
                ExchangeKeysView()
            } label: {
                LabeledContent("Exchange API Keys") {
                    HStack(spacing: Theme.Spacing.xs) {
                        Image(systemName: (hasTestnetKeys || hasLiveKeys) ? "key.fill" : "key.slash")
                            .font(.caption.weight(.bold))
                            .foregroundStyle((hasTestnetKeys || hasLiveKeys) ? Theme.up : Theme.amber)
                            .accessibilityHidden(true)
                        Text(keysSummary(hasTestnet: hasTestnetKeys, hasLive: hasLiveKeys))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
            }

            if exchange == .binance {
                Picker("Binance Testnet Market", selection: $binanceTestnetMarket) {
                    ForEach(MarketType.allCases) { market in
                        Text(market.label).tag(market)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityLabel("Binance Testnet market")
            }

            LabeledContent("Testnet Validation") {
                HStack(spacing: Theme.Spacing.xs) {
                    Image(systemName: trading.testnetValidated ? "checkmark.seal.fill" : "flask.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(trading.testnetValidated ? Theme.up : Theme.amber)
                        .accessibilityHidden(true)
                    Text(trading.testnetValidated ? "Validated" : "Not Validated")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(trading.testnetValidated ? Theme.up : Theme.amber)
                }
            }
            .accessibilityElement(children: .combine)

            LabeledContent("Testnet Key Audit") {
                PermissionAuditPill(report: testnetReport)
            }
            .accessibilityElement(children: .combine)

            LabeledContent("Live Key Audit") {
                PermissionAuditPill(report: liveReport)
            }
            .accessibilityElement(children: .combine)

            VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                Button {
                    runAudit(environment: .testnet)
                } label: {
                    HStack(spacing: Theme.Spacing.sm) {
                        if trading.isAuditingPermissions && auditingEnvironment == .testnet {
                            ProgressView().controlSize(.small)
                            Text("Validating Testnet…")
                                .font(.subheadline.weight(.semibold))
                        } else {
                            Image(systemName: "flask.fill")
                                .font(.subheadline.weight(.semibold))
                            Text("Validate Testnet")
                                .font(.subheadline.weight(.semibold))
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.glass)
                .disabled(!hasTestnetKeys || trading.isAuditingPermissions || auditingEnvironment != nil)

                if !hasTestnetKeys {
                    Text("Add your \(exchange.displayName) Testnet key in Exchange API Keys to run Testnet validation.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                if hasLiveKeys {
                    Button {
                        runAudit(environment: .live)
                    } label: {
                        HStack(spacing: Theme.Spacing.sm) {
                            if trading.isAuditingPermissions && auditingEnvironment == .live {
                                ProgressView().controlSize(.small)
                                Text("Verifying Live Key…")
                                    .font(.subheadline.weight(.semibold))
                            } else {
                                Image(systemName: "checkmark.shield.fill")
                                    .font(.subheadline.weight(.semibold))
                                Text("Verify Live Key")
                                    .font(.subheadline.weight(.semibold))
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.glass)
                    .disabled(trading.isAuditingPermissions || auditingEnvironment != nil)
                }
            }
            .padding(.vertical, Theme.Spacing.xs)
        } header: {
            Text("Exchange & Keys")
        } footer: {
            Text("Switching exchanges safely returns execution mode to Paper. Both Testnet validation and a withdrawal-disabled Live key audit are required before Live mode unlocks.")
        }
    }

    // MARK: - Section 3: Execution Mode Switcher & Live Unlock Checklist

    private func executionModeSection(
        liveReport: APIKeyPermissionReport?,
        liveGatesReady: Bool
    ) -> some View {
        Section {
            ForEach(ExecutionMode.allCases) { mode in
                ExecutionModeOptionRow(
                    mode: mode,
                    isActive: trading.executionMode == mode,
                    isPending: pendingMode == mode,
                    isAnyTransitionInFlight: pendingMode != nil,
                    liveGatesReady: liveGatesReady,
                    onSelect: { Task { await requestMode(mode) } }
                )
            }

            LiveUnlockChecklistView(
                testnetValidated: trading.testnetValidated,
                liveAuditPassed: liveReport?.passedSafetyCheck == true,
                liveWithdrawalsBlocked: liveReport?.withdrawalsEnabled == true
            )
            .padding(.vertical, Theme.Spacing.xs)

            if let error = trading.lastError, !error.isEmpty {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(Theme.down)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let status = trading.lastStatusMessage, !status.isEmpty {
                Label(status, systemImage: "checkmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(Theme.up)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("Execution Mode")
        } footer: {
            Text("Semi-Auto pre-fills risk-sized orders and requires Face ID confirmation per trade. Guarded Full-Auto executes qualifying foreground signals automatically within your hard guard rails.")
        }
    }

    // MARK: - Section 4: Risk & Guard Rails

    private var riskGuardRailsSection: some View {
        @Bindable var trading = trading
        return Section {
            VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                HStack {
                    Text("Fixed risk per trade")
                    Spacer()
                    Text(String(format: "%.2f%%", trading.safetyConfig.riskPercent))
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Theme.cyan)
                        .monospacedDigit()
                }
                Slider(value: $trading.safetyConfig.riskPercent, in: 0.25...5.0, step: 0.25)
                    .tint(Theme.accent)
                    .accessibilityLabel("Fixed risk percentage per trade")
                    .accessibilityValue(String(format: "%.2f percent", trading.safetyConfig.riskPercent))
            }
            .padding(.vertical, Theme.Spacing.xs)

            Stepper(
                value: Binding(
                    get: { trading.safetyConfig.maxLeverage },
                    set: { trading.safetyConfig.maxLeverage = max(1.0, min(10.0, $0.rounded())) }
                ),
                in: 1.0...10.0,
                step: 1.0
            ) {
                LabeledContent("Hard leverage cap") {
                    Text("\(Int(trading.safetyConfig.maxLeverage.rounded()))×")
                        .font(.subheadline.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(trading.safetyConfig.maxLeverage > 5 ? Theme.amber : .primary)
                }
            }

            Stepper(
                value: Binding(
                    get: { trading.safetyConfig.maxOpenPositions },
                    set: { trading.safetyConfig.maxOpenPositions = max(1, min(10, $0)) }
                ),
                in: 1...10,
                step: 1
            ) {
                LabeledContent("Max open positions") {
                    Text("\(trading.safetyConfig.maxOpenPositions)")
                        .font(.subheadline.weight(.bold))
                        .monospacedDigit()
                }
            }

            VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                HStack {
                    Text("Minimum signal confidence")
                    Spacer()
                    Text("\(Int(trading.safetyConfig.minConfidence.rounded()))%")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Theme.accent)
                        .monospacedDigit()
                }
                Slider(value: $trading.safetyConfig.minConfidence, in: 40...90, step: 5)
                    .tint(Theme.accent)
                    .accessibilityLabel("Minimum auto-trading signal confidence")
                    .accessibilityValue("\(Int(trading.safetyConfig.minConfidence.rounded())) percent")
            }
            .padding(.vertical, Theme.Spacing.xs)
        } header: {
            Text("Risk & Guard Rails")
        } footer: {
            Text("Enforced on every order: Spot shorts blocked, mandatory Stop-Loss + TP1–TP3 attached, emergency market close if Stop-Loss attach fails, Discipline Guard kill-switch halts Full-Auto on lock, and cold launch resets to Paper mode.")
        }
    }

    // MARK: - Helpers

    private func keysSummary(hasTestnet: Bool, hasLive: Bool) -> String {
        switch (hasTestnet, hasLive) {
        case (true, true): return "Testnet & Live"
        case (true, false): return "Testnet only"
        case (false, true): return "Live only"
        case (false, false): return "None stored"
        }
    }

    private func runAudit(environment: TradingEnvironment) {
        guard auditingEnvironment == nil, !trading.isAuditingPermissions else { return }
        let exchange = trading.selectedExchange
        let market = (exchange == .binance && environment == .testnet) ? binanceTestnetMarket : settings.marketType
        auditingEnvironment = environment
        Task {
            defer { auditingEnvironment = nil }
            _ = await trading.auditPermissions(exchange: exchange, environment: environment, market: market)
        }
    }

    private func requestMode(_ target: ExecutionMode) async {
        guard pendingMode == nil, target != trading.executionMode else { return }
        pendingMode = target
        defer { pendingMode = nil }
        let result = await trading.requestModeTransition(to: target)
        if case .success(let newMode) = result {
            modeFeedbackTrigger &+= 1
            if newMode != .paper && trading.hasCredentials(exchange: trading.selectedExchange, environment: newMode.environment) {
                await trading.refreshPositions()
            }
        }
    }
}

// MARK: - Decomposed Subviews (Content Layer — Solid SurfaceCard)

private struct AutoTradingSettingsStatusCard: View {
    let mode: ExecutionMode
    let exchange: TradingExchange
    let isEmergencyPaused: Bool
    let isForegrounded: Bool
    let isDisciplineLocked: Bool
    let disciplineLockReason: String?
    let isSwitchingMode: Bool
    let onPause: () -> Void
    let onResume: () -> Void
    let onReturnToPaper: () -> Void

    private var tintColor: Color {
        if mode.isFullAuto && isEmergencyPaused { return Theme.amber }
        switch mode.environment {
        case .paper: return Theme.cyan
        case .testnet: return Theme.amber
        case .live: return Theme.down
        }
    }

    var body: some View {
        SurfaceCard(cornerRadius: Theme.Radius.xl, tint: tintColor, padding: Theme.Spacing.md) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                HStack(alignment: .center, spacing: Theme.Spacing.sm) {
                    ExecutionModeBadge(mode: mode, isPaused: isEmergencyPaused)
                    Text(exchange.displayName)
                        .font(.subheadline.weight(.semibold))
                    Spacer(minLength: Theme.Spacing.xs)
                    HStack(spacing: Theme.Spacing.xs) {
                        Image(systemName: isForegrounded ? "iphone.radiowaves.left.and.right" : "moon.fill")
                            .font(.caption2.weight(.bold))
                            .accessibilityHidden(true)
                        Text(isForegrounded ? "Foreground" : "Paused BG")
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(isForegrounded ? Theme.up : Theme.amber)
                }

                if mode.isFullAuto {
                    if !isEmergencyPaused {
                        Button(role: .destructive, action: onPause) {
                            Label("Pause Auto-Trading", systemImage: "pause.circle.fill")
                                .font(.subheadline.weight(.bold))
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.glassProminent)
                        .tint(Theme.down)
                    } else {
                        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                            Button(action: onResume) {
                                Label("Resume Auto-Trading", systemImage: "play.circle.fill")
                                    .font(.subheadline.weight(.bold))
                                    .frame(maxWidth: .infinity, minHeight: 44)
                            }
                            .buttonStyle(.glass)
                            .disabled(isDisciplineLocked)

                            if let reason = disciplineLockReason {
                                Label("Blocked by Discipline Guard: \(reason)", systemImage: "lock.shield.fill")
                                    .font(.caption2)
                                    .foregroundStyle(Theme.down)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }

                if mode != .paper {
                    Button(action: onReturnToPaper) {
                        Label("Return to Paper Mode", systemImage: "doc.text.fill")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.glass)
                    .disabled(isSwitchingMode)
                }
            }
        }
    }
}

private struct PermissionAuditPill: View {
    let report: APIKeyPermissionReport?

    private var descriptor: (text: String, icon: String, color: Color) {
        guard let report else {
            return ("Not Audited", "minus.circle", .secondary)
        }
        if report.withdrawalsEnabled {
            return ("REJECTED · Withdrawals", "xmark.octagon.fill", Theme.down)
        }
        if report.isReadOnly || !report.passedSafetyCheck {
            return ("REJECTED · Read-Only", "lock.slash.fill", Theme.down)
        }
        return ("Trade-Only Verified", "checkmark.shield.fill", Theme.up)
    }

    var body: some View {
        let info = descriptor
        HStack(spacing: Theme.Spacing.xs) {
            Image(systemName: info.icon)
                .font(.caption2.weight(.bold))
                .accessibilityHidden(true)
            Text(info.text)
                .font(.caption.weight(.bold))
                .lineLimit(1)
        }
        .foregroundStyle(info.color)
        .accessibilityElement(children: .combine)
    }
}

private struct ExecutionModeOptionRow: View {
    let mode: ExecutionMode
    let isActive: Bool
    let isPending: Bool
    let isAnyTransitionInFlight: Bool
    let liveGatesReady: Bool
    let onSelect: () -> Void

    private var subtitle: String {
        switch mode {
        case .paper:
            return "Simulated fills · instant switch (no Face ID)"
        case .testnetSemiAuto:
            return "Testnet funds · Face ID confirmation per trade"
        case .testnetFullAuto:
            return "Testnet funds · foreground guarded auto-execution"
        case .liveSemiAuto:
            return "Real funds · Face ID required to enable & per trade"
        case .liveGuardedFullAuto:
            return "Real funds · foreground auto + Discipline kill-switch"
        }
    }

    var body: some View {
        Button(action: onSelect) {
            HStack(alignment: .center, spacing: Theme.Spacing.md) {
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    HStack(spacing: Theme.Spacing.sm) {
                        ExecutionModeBadge(environment: mode.environment, compact: true)
                        Text(mode.displayName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                    }
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: Theme.Spacing.xs)

                trailingIndicator
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isAnyTransitionInFlight)
        .accessibilityLabel("\(mode.displayName), \(isActive ? "active" : (mode.isLive && !liveGatesReady ? "locked" : "available"))")
    }

    @ViewBuilder
    private var trailingIndicator: some View {
        if isPending {
            ProgressView().controlSize(.small)
        } else if isActive {
            Image(systemName: "checkmark.circle.fill")
                .font(.headline)
                .foregroundStyle(Theme.up)
        } else if mode.isLive {
            Image(systemName: liveGatesReady ? "faceid" : "lock.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(liveGatesReady ? Theme.down : Theme.amber)
        } else {
            Image(systemName: "circle")
                .font(.subheadline)
                .foregroundStyle(.tertiary)
        }
    }
}

private struct LiveUnlockChecklistView: View {
    let testnetValidated: Bool
    let liveAuditPassed: Bool
    let liveWithdrawalsBlocked: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            Text("Live Mode Unlock Checklist")
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)

            gateRow(
                passed: testnetValidated,
                title: "1. Testnet validation passed",
                icon: testnetValidated ? "checkmark.circle.fill" : "lock.fill",
                color: testnetValidated ? Theme.up : Theme.amber
            )
            gateRow(
                passed: liveAuditPassed,
                title: liveWithdrawalsBlocked
                    ? "2. Live key REJECTED (withdrawals enabled)"
                    : "2. Live trade-only permission audit passed (withdrawals OFF)",
                icon: liveAuditPassed ? "checkmark.circle.fill" : (liveWithdrawalsBlocked ? "xmark.octagon.fill" : "lock.fill"),
                color: liveAuditPassed ? Theme.up : (liveWithdrawalsBlocked ? Theme.down : Theme.amber)
            )
            gateRow(
                passed: false,
                title: "3. Face ID confirmation on every Live mode switch",
                icon: "faceid",
                color: Theme.cyan
            )
        }
    }

    private func gateRow(passed: Bool, title: String, icon: String, color: Color) -> some View {
        HStack(alignment: .center, spacing: Theme.Spacing.sm) {
            Image(systemName: icon)
                .font(.caption.weight(.bold))
                .foregroundStyle(color)
                .frame(width: 18)
                .accessibilityHidden(true)
            Text(title)
                .font(.caption)
                .foregroundStyle(passed ? .primary : .secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

#Preview("Auto-Trading Settings") {
    let ud = UserDefaults(suiteName: "preview.autotrading.settings") ?? .standard
    let settings = AppSettings(defaults: ud)
    let keyStore = InMemorySecretStore(initial: [
        Keychain.Account.tradingAPIKey(exchange: .binance, environment: .testnet): "tn-key-12345678",
        Keychain.Account.tradingAPISecret(exchange: .binance, environment: .testnet): "tn-secret-value"
    ])
    let portfolio = PortfolioStore(settings: settings)
    let psychology = PsychologyStore(settings: settings, secretStore: keyStore, defaults: ud)
    let trading = TradingCoordinator(settings: settings, secretStore: keyStore, defaults: ud)

    NavigationStack {
        AutoTradingSettingsView()
    }
    .environment(settings)
    .environment(portfolio)
    .environment(psychology)
    .environment(trading)
    .preferredColorScheme(.dark)
}
