import SwiftUI

/// Semi-Auto Face ID trade confirmation sheet displaying pre-filled fixed-% risk sizing,
/// hard-capped leverage, mandatory Entry / Stop-Loss / TP1–TP3 levels, Discipline Guard status,
/// and post-fill execution receipt. Zero nested sheets or modals.
struct OrderConfirmationSheet: View {
    let signal: CouncilSignal

    @Environment(TradingCoordinator.self) private var trading
    @Environment(PortfolioStore.self) private var portfolio
    @Environment(PsychologyStore.self) private var psychology
    @Environment(AppSettings.self) private var settings
    @Environment(AppRouter.self) private var router
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var intent: OrderIntent? = nil
    @State private var preflightError: String? = nil
    @State private var executionError: String? = nil
    @State private var receipt: LiveOrderReceipt? = nil
    @State private var isSubmitting: Bool = false
    @State private var fillFeedbackTrigger: Int = 0

    private var accountEquity: Double {
        let raw = portfolio.stats.equity
        return (raw.isFinite && raw > 0) ? raw : max(100.0, settings.paperStartingBalance)
    }

    private var targetEnvironment: TradingEnvironment {
        trading.executionMode.environment
    }

    private var isDisciplineLocked: Bool {
        psychology.disciplineSnapshot.status.isLocked
    }

    private var readinessBlocker: String? {
        let _ = settings.credentialsVersion
        if trading.executionMode == .paper {
            return "Execution mode is currently Paper. Switch to Testnet or Live Semi-Auto in Auto-Trading Settings to place exchange orders."
        }
        if !trading.hasCredentials(exchange: trading.selectedExchange, environment: targetEnvironment) {
            return "Missing \(trading.selectedExchange.displayName) \(targetEnvironment.displayName) API keys in Keychain. Configure them in Auto-Trading Settings."
        }
        if targetEnvironment == .live {
            if !trading.testnetValidated {
                return TradingSafetyError.testnetNotValidated.localizedDescription
            }
            if trading.permissionReport(exchange: trading.selectedExchange, environment: .live)?.passedSafetyCheck != true {
                return "Live API key has not passed the withdrawal-disabled permission audit."
            }
        }
        return preflightError
    }

    private var canSubmit: Bool {
        !isSubmitting
            && receipt == nil
            && intent != nil
            && readinessBlocker == nil
            && !isDisciplineLocked
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: Theme.Spacing.md) {
                    if let receipt {
                        OrderReceiptSection(receipt: receipt)

                        Button {
                            dismiss()
                        } label: {
                            Label("Done", systemImage: "checkmark.circle.fill")
                                .font(.subheadline.weight(.bold))
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.glassProminent)
                        .tint(Theme.accent)
                    } else {
                        OrderConfirmationHero(
                            signal: signal,
                            exchange: trading.selectedExchange,
                            environment: targetEnvironment
                        )

                        if psychology.disciplineSnapshot.status != .clear {
                            DisciplineBanner(
                                status: psychology.disciplineSnapshot.status,
                                onLockExpired: { _ = refreshDiscipline() },
                                onOpenSettings: {
                                    dismiss()
                                    router.openSettings()
                                }
                            )
                        }

                        if let intent {
                            OrderSizingBreakdown(
                                intent: intent,
                                accountEquity: accountEquity,
                                safetyConfig: trading.safetyConfig
                            )

                            OrderLevelsBreakdown(intent: intent)
                        }

                        if let blocker = readinessBlocker {
                            SurfaceCard(cornerRadius: Theme.Radius.lg, tint: Theme.down, padding: Theme.Spacing.md) {
                                VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                                    Label(blocker, systemImage: "exclamationmark.shield.fill")
                                        .font(.footnote)
                                        .foregroundStyle(Theme.down)
                                        .fixedSize(horizontal: false, vertical: true)

                                    if trading.executionMode == .paper
                                        || !trading.hasCredentials(exchange: trading.selectedExchange, environment: targetEnvironment) {
                                        Button {
                                            dismiss()
                                            router.openSettings()
                                        } label: {
                                            Text("Open Settings")
                                                .font(.caption.weight(.semibold))
                                                .frame(minWidth: 44, minHeight: 44)
                                        }
                                        .buttonStyle(.glass)
                                    }
                                }
                            }
                        }

                        if let executionError {
                            ErrorBanner(message: executionError) {
                                self.executionError = nil
                            }
                        }

                        submitActionSection
                    }
                }
                .padding(Theme.Spacing.lg)
            }
            .background(AppBackground())
            .navigationTitle(receipt == nil ? "Confirm Order" : "Order Filled")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(isSubmitting)
            .toolbar {
                if receipt == nil {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                            .disabled(isSubmitting)
                    }
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: receipt != nil)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: isSubmitting)
            .sensoryFeedback(.success, trigger: fillFeedbackTrigger) { _, _ in settings.haptics }
            .onAppear {
                _ = refreshDiscipline()
                prepareIntent()
            }
        }
    }

    @ViewBuilder
    private var submitActionSection: some View {
        if isDisciplineLocked {
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Button(action: {}) {
                    Label("Order Blocked by Discipline Guard", systemImage: "lock.shield.fill")
                        .font(.subheadline.weight(.bold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.glass)
                .disabled(true)

                Text("Real and testnet order submission is disabled until your Discipline Guard lock expires.")
                    .font(.caption)
                    .foregroundStyle(Theme.down)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Button {
                    Task { await submitWithFaceID() }
                } label: {
                    HStack(spacing: Theme.Spacing.sm) {
                        if isSubmitting {
                            ProgressView().controlSize(.small)
                            Text("Authenticating & Submitting…")
                                .font(.subheadline.weight(.bold))
                        } else {
                            Image(systemName: "faceid")
                                .font(.subheadline.weight(.bold))
                            Text("Confirm with Face ID")
                                .font(.subheadline.weight(.bold))
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.glassProminent)
                .tint(targetEnvironment == .live ? Theme.down : Theme.accent)
                .disabled(!canSubmit)

                Text("Submits market entry plus mandatory Stop-Loss and Take-Profit orders on \(trading.selectedExchange.displayName) \(targetEnvironment.displayName).")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Actions

    @discardableResult
    private func refreshDiscipline() -> DisciplineSnapshot {
        psychology.refreshCombinedDiscipline(portfolio: portfolio, trading: trading)
    }

    private func prepareIntent() {
        do {
            intent = try trading.buildPreFilledIntent(from: signal, accountEquity: accountEquity)
            preflightError = nil
        } catch {
            intent = nil
            preflightError = error.localizedDescription
        }
    }

    private func submitWithFaceID() async {
        guard !isSubmitting, let currentIntent = intent else { return }
        let snap = refreshDiscipline()
        guard !snap.status.isLocked else { return }

        isSubmitting = true
        executionError = nil
        defer { isSubmitting = false }

        // `executeSemiAuto` invokes Face ID biometric authentication internally once.
        let result = await trading.executeSemiAuto(
            intent: currentIntent,
            disciplineStatus: snap.status
        )

        switch result {
        case .success(let filled):
            receipt = filled
            fillFeedbackTrigger &+= 1
            _ = refreshDiscipline()
            await trading.refreshPositions()
            _ = refreshDiscipline()
        case .failure(let error):
            executionError = error.localizedDescription
            _ = refreshDiscipline()
        }
    }
}

// MARK: - Decomposed Content-Layer Subviews (Solid SurfaceCard)

private struct OrderConfirmationHero: View {
    let signal: CouncilSignal
    let exchange: TradingExchange
    let environment: TradingEnvironment

    var body: some View {
        SurfaceCard(
            cornerRadius: Theme.Radius.card,
            tint: environment == .live ? Theme.down : signal.side.color,
            padding: Theme.Spacing.lg
        ) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                HStack(alignment: .center, spacing: Theme.Spacing.sm) {
                    ExecutionModeBadge(environment: environment)
                    Text(exchange.displayName)
                        .font(.subheadline.weight(.semibold))
                    Text(signal.market.shortLabel)
                        .font(.caption2.weight(.heavy))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, Theme.Spacing.sm)
                        .padding(.vertical, 2)
                        .background(Theme.surfaceElevated, in: .capsule)
                    Spacer(minLength: Theme.Spacing.xs)
                    SignalBadgePill(signal: signal, compact: true)
                }

                HStack(spacing: Theme.Spacing.md) {
                    CoinAvatar(base: Symbol.base(of: signal.symbol), size: 44)
                    VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                        HStack(spacing: Theme.Spacing.xs) {
                            Text(Symbol.base(of: signal.symbol))
                                .font(.title3.weight(.bold))
                            Text("/USDT")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Text("\(signal.timeframe.label) Council · \(Int(signal.confidence.rounded()))% confidence")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Spacer(minLength: 0)
                }

                if environment == .live {
                    HStack(alignment: .top, spacing: Theme.Spacing.sm) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Theme.down)
                            .accessibilityHidden(true)
                        Text("LIVE FUNDS: This order will execute on your real \(exchange.displayName) account after Face ID approval.")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.down)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(Theme.Spacing.sm)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.down.opacity(0.14), in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
                }
            }
        }
    }
}

private struct OrderSizingBreakdown: View {
    let intent: OrderIntent
    let accountEquity: Double
    let safetyConfig: TradingSafetyConfig

    private var notionalUSD: Double {
        intent.quantity * intent.entryPrice
    }

    private var riskUSD: Double {
        intent.quantity * abs(intent.entryPrice - intent.stopLoss)
    }

    private var actualRiskPercent: Double {
        accountEquity > 0 ? (riskUSD / accountEquity) * 100.0 : safetyConfig.riskPercent
    }

    var body: some View {
        SurfaceCard(cornerRadius: Theme.Radius.xl, padding: Theme.Spacing.lg) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                SectionHeader(title: "Risk Sizing", icon: "scalemass.fill")

                HStack(spacing: Theme.Spacing.md) {
                    metricTile(
                        title: "Quantity",
                        value: "\(TradingFormatting.decimal(intent.quantity, maxFractionDigits: 6)) \(Symbol.base(of: intent.symbol))",
                        color: .primary
                    )
                    metricTile(
                        title: "Leverage",
                        value: "\(TradingFormatting.decimal(intent.leverage, maxFractionDigits: 1))× (cap \(Int(safetyConfig.maxLeverage.rounded()))×)",
                        color: intent.leverage > 3 ? Theme.amber : Theme.cyan
                    )
                }

                HStack(spacing: Theme.Spacing.md) {
                    metricTile(
                        title: "Fixed Risk",
                        value: "$\(Format.price(riskUSD)) (\(String(format: "%.2f%%", actualRiskPercent)))",
                        color: Theme.down
                    )
                    metricTile(
                        title: "Notional",
                        value: "$\(Format.price(notionalUSD))",
                        color: Theme.cyan
                    )
                }
            }
        }
    }

    private func metricTile(title: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.weight(.bold))
                .foregroundStyle(color)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .padding(Theme.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surfaceElevated, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

private struct OrderLevelsBreakdown: View {
    let intent: OrderIntent

    private var slDistancePercent: Double {
        guard intent.entryPrice > 0 else { return 0 }
        return abs(intent.entryPrice - intent.stopLoss) / intent.entryPrice * 100.0
    }

    var body: some View {
        SurfaceCard(cornerRadius: Theme.Radius.xl, padding: Theme.Spacing.lg) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                SectionHeader(title: "Mandatory Bracket Levels", icon: "shield.checkered")

                levelRow(title: "Entry (Market)", value: "$" + Format.price(intent.entryPrice), subtitle: nil, color: Theme.cyan)
                levelRow(
                    title: "Stop-Loss (Mandatory)",
                    value: "$" + Format.price(intent.stopLoss),
                    subtitle: String(format: "-%.2f%%", slDistancePercent),
                    color: Theme.down
                )
                levelRow(title: "Take-Profit 1", value: "$" + Format.price(intent.tp1), subtitle: rMultipleLabel(for: intent.tp1), color: Theme.up)

                if let tp2 = intent.tp2 {
                    levelRow(title: "Take-Profit 2", value: "$" + Format.price(tp2), subtitle: rMultipleLabel(for: tp2), color: Theme.up)
                }
                if let tp3 = intent.tp3 {
                    levelRow(title: "Take-Profit 3", value: "$" + Format.price(tp3), subtitle: rMultipleLabel(for: tp3), color: Theme.up)
                }
            }
        }
    }

    private func rMultipleLabel(for target: Double) -> String? {
        let risk = abs(intent.entryPrice - intent.stopLoss)
        guard risk > 0 else { return nil }
        return String(format: "%.1fR", abs(target - intent.entryPrice) / risk)
    }

    private func levelRow(title: String, value: String, subtitle: String?, color: Color) -> some View {
        HStack(spacing: Theme.Spacing.sm) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(color)
            Spacer(minLength: Theme.Spacing.xs)
            if let subtitle {
                Text(subtitle)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Text(value)
                .font(.subheadline.weight(.bold))
                .monospacedDigit()
        }
        .padding(.horizontal, Theme.Spacing.md)
        .padding(.vertical, Theme.Spacing.sm)
        .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

private struct OrderReceiptSection: View {
    let receipt: LiveOrderReceipt

    var body: some View {
        SurfaceCard(cornerRadius: Theme.Radius.card, tint: Theme.up, padding: Theme.Spacing.lg) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                HStack(spacing: Theme.Spacing.sm) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.title3)
                        .foregroundStyle(Theme.up)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Order Submitted")
                            .font(.headline)
                            .foregroundStyle(Theme.up)
                        Text("\(receipt.exchange.displayName) · \(Symbol.base(of: receipt.symbol))/USDT \(receipt.side.label)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: Theme.Spacing.xs)
                    ExecutionModeBadge(environment: receipt.environment, compact: true)
                }

                Divider()

                receiptRow("Filled Quantity", "\(TradingFormatting.decimal(receipt.filledQuantity, maxFractionDigits: 6)) \(Symbol.base(of: receipt.symbol))")
                receiptRow("Average Entry", "$" + Format.price(receipt.averageEntryPrice))
                receiptRow("Entry Order ID", receipt.entryOrderId)
                if let slID = receipt.stopLossOrderId {
                    receiptRow("Stop-Loss ID", slID)
                }
                if !receipt.takeProfitOrderIds.isEmpty {
                    receiptRow("Take-Profit IDs", receipt.takeProfitOrderIds.joined(separator: ", "))
                }
                receiptRow("Timestamp", receipt.createdAt.formatted(date: .abbreviated, time: .standard))
            }
        }
    }

    private func receiptRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.sm) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: Theme.Spacing.sm)
            Text(value)
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }
}

#Preview("Order Confirmation") {
    let ud = UserDefaults(suiteName: "preview.order.confirmation") ?? .standard
    let settings = AppSettings(defaults: ud)
    let keyStore = InMemorySecretStore(initial: [
        Keychain.Account.tradingAPIKey(exchange: .binance, environment: .testnet): "tn-key-preview",
        Keychain.Account.tradingAPISecret(exchange: .binance, environment: .testnet): "tn-secret-preview"
    ])
    let portfolio = PortfolioStore(settings: settings)
    let psychology = PsychologyStore(settings: settings, secretStore: keyStore, defaults: ud)
    let trading = TradingCoordinator(settings: settings, secretStore: keyStore, defaults: ud)
    let router = AppRouter()
    let samplePlan = TradePlan(
        side: .long,
        entry: 94_250.0,
        stopLoss: 92_800.0,
        tp1: 96_500.0,
        tp2: 98_200.0,
        tp3: 101_000.0,
        atr: 960.0,
        riskDistancePercent: 1.54,
        riskRewardTP1: 1.55,
        riskRewardTP2: 2.72,
        riskRewardTP3: 4.65,
        spotNote: nil
    )
    let sampleSignal = CouncilSignal(
        id: UUID(),
        symbol: "BTCUSDT",
        market: .futures,
        timeframe: .h1,
        timestamp: Date(),
        mode: .quant,
        side: .long,
        proposedSide: .long,
        rawScore: 68,
        confidence: 78,
        votes: [],
        htfConfirmations: [],
        tradePlan: samplePlan,
        vetoReasons: [],
        isVetoed: false,
        summary: "Strong bullish breakout above VWAP with positive order-book imbalance."
    )

    OrderConfirmationSheet(signal: sampleSignal)
        .environment(trading)
        .environment(portfolio)
        .environment(psychology)
        .environment(settings)
        .environment(router)
        .preferredColorScheme(.dark)
}
