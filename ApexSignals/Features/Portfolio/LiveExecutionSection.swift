import SwiftUI

/// Displays Testnet/Live exchange positions and newest-first execution audit log inside `PortfolioView`,
/// strictly separated on solid `SurfaceCard`s with unambiguous `PAPER` / `TESTNET` / `LIVE` badges.
struct LiveExecutionSection: View {
    @Environment(TradingCoordinator.self) private var trading
    @Environment(AppSettings.self) private var settings
    @Environment(AppRouter.self) private var router

    var showEmergencyControl: Bool = false

    private var hasNonPaperActivity: Bool {
        trading.executionMode != .paper || !trading.livePositions.isEmpty || !trading.auditLog.isEmpty
    }

    private var hasActiveCredentials: Bool {
        let _ = settings.credentialsVersion
        guard trading.executionMode != .paper else { return false }
        return trading.hasCredentials(
            exchange: trading.selectedExchange,
            environment: trading.executionMode.environment
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            if !hasNonPaperActivity {
                paperIdleSummaryCard
            } else {
                positionsHeaderRow

                if showEmergencyControl && trading.executionMode.isFullAuto {
                    AutoTradingStatusControl(compact: false)
                }

                if let error = trading.lastError, !error.isEmpty {
                    ErrorBanner(message: error) {
                        if trading.executionMode != .paper && hasActiveCredentials {
                            Task { await trading.refreshPositions() }
                        }
                    }
                }

                exchangePositionsBody
                executionAuditSection
            }
        }
    }

    // MARK: - Paper Idle Summary

    private var paperIdleSummaryCard: some View {
        SurfaceCard(cornerRadius: Theme.Radius.xl, tint: Theme.cyan, padding: Theme.Spacing.md) {
            HStack(alignment: .center, spacing: Theme.Spacing.md) {
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    HStack(spacing: Theme.Spacing.sm) {
                        ExecutionModeBadge(environment: .paper, compact: true)
                        Text("Exchange Execution")
                            .font(.subheadline.weight(.semibold))
                    }
                    Text("All trades are simulated in Paper mode. Configure Binance or Bybit keys in Settings to test on Testnet or unlock Live.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: Theme.Spacing.xs)
                Button {
                    router.openSettings()
                } label: {
                    Text("Setup")
                        .font(.caption.weight(.semibold))
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.glass)
                .accessibilityLabel("Configure Auto-Trading in Settings")
            }
        }
    }

    // MARK: - Exchange Positions Header & States

    private var positionsHeaderRow: some View {
        HStack(alignment: .center, spacing: Theme.Spacing.sm) {
            SectionHeader(title: "Exchange Positions", icon: "building.columns.fill")

            ExecutionModeBadge(
                mode: trading.executionMode,
                isPaused: trading.isEmergencyPaused,
                compact: true
            )

            Button {
                Task { await trading.refreshPositions() }
            } label: {
                Group {
                    if trading.isRefreshingPositions {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption.weight(.bold))
                    }
                }
                .frame(minWidth: 44, minHeight: 44)
            }
            .buttonStyle(.glass)
            .disabled(trading.executionMode == .paper || trading.isRefreshingPositions || !hasActiveCredentials)
            .accessibilityLabel("Refresh exchange positions")
        }
        .padding(.horizontal, Theme.Spacing.xs)
    }

    @ViewBuilder
    private var exchangePositionsBody: some View {
        if trading.isRefreshingPositions && trading.livePositions.isEmpty {
            SurfaceCard(cornerRadius: Theme.Radius.xl, padding: Theme.Spacing.lg) {
                HStack(spacing: Theme.Spacing.md) {
                    ProgressView()
                    VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                        Text("Syncing \(trading.selectedExchange.displayName) positions…")
                            .font(.subheadline.weight(.semibold))
                        Text("Fetching open \(trading.executionMode.environment.displayName) positions and mark prices.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } else if trading.livePositions.isEmpty {
            SurfaceCard(cornerRadius: Theme.Radius.xl, padding: Theme.Spacing.lg) {
                HStack(alignment: .center, spacing: Theme.Spacing.md) {
                    VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                        Label("No open exchange positions", systemImage: "tray")
                            .font(.subheadline.weight(.semibold))
                        Text(
                            trading.executionMode == .paper
                                ? "Currently in Paper mode. Switch to Testnet or Live in Settings to query exchange positions."
                                : (hasActiveCredentials
                                   ? "Open positions on \(trading.selectedExchange.displayName) \(trading.executionMode.environment.displayName) will appear here."
                                   : "Add your \(trading.selectedExchange.displayName) \(trading.executionMode.environment.displayName) API keys in Settings to sync positions.")
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: Theme.Spacing.xs)
                    if trading.executionMode != .paper && hasActiveCredentials {
                        Button {
                            Task { await trading.refreshPositions() }
                        } label: {
                            Text("Refresh")
                                .font(.caption.weight(.semibold))
                                .frame(minWidth: 44, minHeight: 44)
                        }
                        .buttonStyle(.glass)
                        .disabled(trading.isRefreshingPositions)
                    }
                }
            }
        } else {
            LazyVStack(spacing: Theme.Spacing.sm) {
                ForEach(trading.livePositions) { pos in
                    ExchangePositionCard(position: pos)
                }
            }
        }
    }

    // MARK: - Execution Audit Log (Newest First)

    private var executionAuditSection: some View {
        let recentEntries = Array(trading.auditLog.reversed().prefix(30))
        return VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            SectionHeader(
                title: "Execution Log",
                icon: "list.bullet.rectangle.portrait",
                trailing: "\(trading.auditLog.count)"
            )
            .padding(.horizontal, Theme.Spacing.xs)
            .padding(.top, Theme.Spacing.xs)

            if recentEntries.isEmpty {
                SurfaceCard(cornerRadius: Theme.Radius.xl, padding: Theme.Spacing.lg) {
                    Label("No exchange execution events recorded yet.", systemImage: "clock.arrow.circlepath")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                LazyVStack(spacing: Theme.Spacing.sm) {
                    ForEach(recentEntries) { entry in
                        ExecutionAuditLogRow(entry: entry)
                    }
                }
            }
        }
    }
}

// MARK: - Exchange Position Card (Content Layer — Solid SurfaceCard)

private struct ExchangePositionCard: View {
    let position: ExchangePosition

    private var pnlColor: Color {
        position.unrealizedPnL == 0 ? .primary : Theme.change(position.unrealizedPnL)
    }

    private var formattedPnL: String {
        (position.unrealizedPnL >= 0 ? "+$" : "-$") + Format.price(abs(position.unrealizedPnL))
    }

    var body: some View {
        SurfaceCard(
            cornerRadius: Theme.Radius.xl,
            tint: position.environment == .live ? Theme.down : position.side.color,
            padding: Theme.Spacing.md
        ) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                HStack(spacing: Theme.Spacing.md) {
                    CoinAvatar(base: Symbol.base(of: position.symbol), size: 36)

                    VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                        HStack(spacing: Theme.Spacing.xs) {
                            Text(Symbol.base(of: position.symbol))
                                .font(.subheadline.weight(.bold))
                            Text(position.side.label)
                                .font(.caption2.weight(.heavy))
                                .foregroundStyle(position.side == .long ? .black : .white)
                                .padding(.horizontal, Theme.Spacing.sm)
                                .padding(.vertical, 2)
                                .background(position.side.color, in: .capsule)
                            ExecutionModeBadge(environment: position.environment, compact: true)
                        }
                        Text("\(position.exchange.displayName) · \(position.market.shortLabel) · \(TradingFormatting.decimal(position.leverage, maxFractionDigits: 1))×")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }

                    Spacer(minLength: Theme.Spacing.xs)

                    VStack(alignment: .trailing, spacing: Theme.Spacing.xs) {
                        Text(formattedPnL)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(pnlColor)
                            .monospacedDigit()
                        Text("Qty \(TradingFormatting.decimal(position.quantity, maxFractionDigits: 6))")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }

                HStack(spacing: Theme.Spacing.xs) {
                    metricPill("Entry", "$" + Format.price(position.entryPrice), Theme.cyan)
                    metricPill("Mark", "$" + Format.price(position.markPrice), .primary)
                    if let sl = position.stopLoss, sl > 0 {
                        metricPill("SL", "$" + Format.price(sl), Theme.down)
                    }
                    if let tp = position.takeProfit, tp > 0 {
                        metricPill("TP", "$" + Format.price(tp), Theme.up)
                    }
                    if let liq = position.liquidationPrice, liq > 0 {
                        metricPill("Liq", "$" + Format.price(liq), Theme.amber)
                    }
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func metricPill(_ title: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2.weight(.bold))
                .foregroundStyle(color)
            Text(value)
                .font(.caption2.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(.horizontal, Theme.Spacing.xs)
        .padding(.vertical, Theme.Spacing.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surfaceElevated, in: RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
    }
}

// MARK: - Execution Audit Log Row (Content Layer — Solid SurfaceCard)

private struct ExecutionAuditLogRow: View {
    let entry: ExecutionAuditEntry

    private var statusColor: Color {
        entry.succeeded ? Theme.up : Theme.down
    }

    private var statusIcon: String {
        entry.succeeded ? "checkmark.circle.fill" : "xmark.octagon.fill"
    }

    var body: some View {
        SurfaceCard(cornerRadius: Theme.Radius.lg, tint: entry.succeeded ? nil : Theme.down, padding: Theme.Spacing.md) {
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                HStack(alignment: .center, spacing: Theme.Spacing.sm) {
                    Image(systemName: statusIcon)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(statusColor)
                        .accessibilityHidden(true)

                    Text("\(Symbol.base(of: entry.symbol)) \(entry.side.label)")
                        .font(.caption.weight(.bold))

                    ExecutionModeBadge(environment: entry.environment, compact: true)

                    Spacer(minLength: Theme.Spacing.xs)

                    Text(entry.timestamp, style: .relative)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                }

                HStack(spacing: Theme.Spacing.sm) {
                    Text(entry.action)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    if let orderId = entry.orderId, !orderId.isEmpty {
                        Text("ID \(orderId)")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }

                if !entry.detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(entry.detail)
                        .font(.caption)
                        .foregroundStyle(entry.succeeded ? .secondary : Theme.down)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

#Preview("Live Execution Section") {
    let ud = UserDefaults(suiteName: "preview.live.execution") ?? .standard
    let settings = AppSettings(defaults: ud)
    let keyStore = InMemorySecretStore()
    let psychology = PsychologyStore(settings: settings, secretStore: keyStore, defaults: ud)
    let trading = TradingCoordinator(settings: settings, secretStore: keyStore, defaults: ud)
    let router = AppRouter()

    ScrollView {
        LiveExecutionSection(showEmergencyControl: true)
            .padding(Theme.Spacing.lg)
    }
    .background(AppBackground())
    .environment(trading)
    .environment(psychology)
    .environment(settings)
    .environment(router)
    .preferredColorScheme(.dark)
}
