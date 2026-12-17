import SwiftUI

/// Live Top-50 USDT Quant Setup Scanner tab.
/// Scans the top-50 pairs by 24h volume with bounded concurrency, filters & sorts setups,
/// and navigates into ChartScreen or Expert Council via AppRouter.
struct ScannerView: View {
    @Environment(ScannerService.self) private var scanner
    @Environment(WatchlistStore.self) private var watchlist
    @Environment(PortfolioStore.self) private var portfolio
    @Environment(AppSettings.self) private var settings
    @Environment(AppRouter.self) private var router
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var selectedMarket: MarketType = .futures
    @State private var selectedTimeframe: Timeframe = .m15
    @State private var selectedFilter: ScannerFilter = .all
    @State private var selectedSort: ScannerSort = .setupStrength
    @State private var didSyncDefaults = false

    private var displayedRows: [ScanResult] {
        scanner.displayedResults(filter: selectedFilter, sort: selectedSort)
    }

    private var scopeMismatch: Bool {
        !scanner.results.isEmpty && (selectedMarket != scanner.scannedMarket || selectedTimeframe != scanner.scannedTimeframe)
    }

    private var filterCounts: [ScannerFilter: Int] {
        guard !scanner.results.isEmpty else { return [:] }
        let threshold = settings.alertMinConfidence
        return [
            .all: scanner.results.count,
            .long: scanner.longCount,
            .short: scanner.shortCount,
            .highConfidence: scanner.results.filter { $0.signal.isActionable && $0.signal.confidence >= threshold }.count
        ]
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Theme.Spacing.md) {
                    ScannerHeroPanel(
                        scanner: scanner,
                        selectedMarket: selectedMarket,
                        selectedTimeframe: selectedTimeframe,
                        scopeMismatch: scopeMismatch,
                        onScan: runScan,
                        onCancel: { scanner.cancel() }
                    )

                    ScannerControlsBar(
                        selectedMarket: $selectedMarket,
                        selectedTimeframe: $selectedTimeframe,
                        selectedFilter: $selectedFilter,
                        selectedSort: $selectedSort,
                        filterCounts: filterCounts
                    )

                    if let error = scanner.errorMessage {
                        ErrorBanner(message: error) { runScan() }
                    }

                    if scanner.results.isEmpty && !scanner.isScanning && scanner.errorMessage == nil {
                        SurfaceCard(cornerRadius: Theme.Radius.xl, padding: Theme.Spacing.lg) {
                            VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                                Label("Ready to scan top 50 pairs", systemImage: "scope")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Theme.accent)
                                Text("Runs the on-device Quant Council across the top 50 tradable USDT pairs by 24h volume (4 concurrent tasks) and ranks the highest-conviction Long & Short setups.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    } else if !scanner.results.isEmpty && displayedRows.isEmpty {
                        SurfaceCard(cornerRadius: Theme.Radius.xl, padding: Theme.Spacing.lg) {
                            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                                Label("No setups match \(selectedFilter.label)", systemImage: "line.3.horizontal.decrease.circle")
                                    .font(.subheadline.weight(.semibold))
                                Text(selectedFilter == .short && scanner.scannedMarket == .spot
                                     ? "Spot markets cannot open short positions. Switch to Perpetual or select another filter."
                                     : "No scanned pairs currently meet the \(selectedFilter.label) filter criteria.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Button {
                                    if reduceMotion {
                                        selectedFilter = .all
                                    } else {
                                        withAnimation(.snappy(duration: 0.22)) { selectedFilter = .all }
                                    }
                                } label: {
                                    Text("Show All")
                                        .font(.subheadline.weight(.semibold))
                                        .frame(maxWidth: .infinity, minHeight: 44)
                                }
                                .buttonStyle(.glass)
                            }
                        }
                    } else if !displayedRows.isEmpty {
                        LazyVStack(spacing: Theme.Spacing.sm) {
                            ForEach(Array(displayedRows.enumerated()), id: \.element.id) { idx, item in
                                ScannerSetupRow(
                                    displayRank: selectedSort == .setupStrength && selectedFilter == .all ? item.rank : idx + 1,
                                    item: item,
                                    sort: selectedSort,
                                    scannedMarket: scanner.scannedMarket,
                                    scannedTimeframe: scanner.scannedTimeframe,
                                    onOpenCouncil: {
                                        router.openCouncil(
                                            symbol: item.ticker.symbol,
                                            timeframe: scanner.scannedTimeframe,
                                            market: scanner.scannedMarket
                                        )
                                    }
                                )
                            }
                        }
                    }
                }
                .padding(.horizontal, Theme.Spacing.lg)
                .padding(.bottom, Theme.Spacing.xxl)
            }
            .background(AppBackground())
            .navigationTitle(settings.isSimple ? "Discover" : "Scanner")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        if scanner.isScanning {
                            scanner.cancel()
                        } else {
                            runScan()
                        }
                    } label: {
                        Image(systemName: scanner.isScanning ? "xmark.circle" : "arrow.clockwise")
                    }
                    .accessibilityLabel(scanner.isScanning ? "Cancel scan" : "Rescan top 50 pairs")
                }
            }
            .refreshable { await performScan() }
            .navigationDestination(for: ChartRoute.self) { route in
                ChartScreen(
                    symbol: route.symbol,
                    timeframe: route.timeframe ?? settings.defaultTimeframe,
                    market: route.market ?? settings.marketType
                )
            }
            .onAppear {
                guard !didSyncDefaults else { return }
                didSyncDefaults = true
                if !scanner.results.isEmpty || scanner.isScanning {
                    selectedMarket = scanner.scannedMarket
                    selectedTimeframe = scanner.scannedTimeframe
                } else {
                    selectedMarket = settings.marketType
                    selectedTimeframe = settings.defaultTimeframe
                }
            }
            .task {
                if watchlist.allTickers.isEmpty {
                    await watchlist.refresh()
                }
            }
        }
    }

    private func runScan() {
        Task { await performScan() }
    }

    private func performScan() async {
        let cachedTickers: [Ticker]? = (selectedMarket == settings.marketType && !watchlist.allTickers.isEmpty)
            ? watchlist.allTickers
            : nil
        let weights = portfolio.effectiveWeights(timeframe: selectedTimeframe)
        await scanner.scan(
            market: selectedMarket,
            timeframe: selectedTimeframe,
            tickers: cachedTickers,
            weights: weights
        )
    }
}

// MARK: - Hero Panel (Content Layer)

private struct ScannerHeroPanel: View {
    @Environment(AppSettings.self) private var settings
    let scanner: ScannerService
    let selectedMarket: MarketType
    let selectedTimeframe: Timeframe
    let scopeMismatch: Bool
    let onScan: () -> Void
    let onCancel: () -> Void

    private var clampedProgress: Double {
        min(1.0, max(0.0, scanner.progress))
    }

    var body: some View {
        SurfaceCard(cornerRadius: Theme.Radius.card, tint: Theme.accent, padding: Theme.Spacing.lg) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                HStack(alignment: .center, spacing: Theme.Spacing.sm) {
                    Image(systemName: "scope")
                        .font(.title3)
                        .foregroundStyle(Theme.accent)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(settings.isSimple ? "Find the best setups" : "Top-50 Quant Scanner")
                            .font(.headline)
                        if !scanner.results.isEmpty, settings.isSimple {
                            Text("\(scanner.actionableCount) good setups · \(scanner.longCount) Buy · \(scanner.shortCount) Sell")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        } else if !scanner.results.isEmpty {
                            Text("\(scanner.actionableCount) actionable · \(scanner.longCount)L · \(scanner.shortCount)S")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        } else {
                            Text(settings.isSimple
                                 ? "Checks the 50 biggest coins for you"
                                 : "\(selectedMarket.label) · \(selectedTimeframe.label) · On-device")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: Theme.Spacing.xs)
                    if let scannedAt = scanner.lastScannedAt, !scanner.isScanning {
                        Text(scannedAt, style: .relative)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .monospacedDigit()
                    }
                }

                if scanner.isScanning {
                    VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                        HStack {
                            Text("Scanning \(scanner.scannedCount)/\(max(scanner.totalCount, 1)) pairs…")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                            Spacer()
                            Text("\(Int((clampedProgress * 100).rounded()))%")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(Theme.accent)
                                .monospacedDigit()
                        }
                        ProgressView(value: clampedProgress)
                            .tint(Theme.accent)
                    }

                    Button(action: onCancel) {
                        Label("Cancel Scan", systemImage: "stop.fill")
                            .font(.subheadline.weight(.bold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.glass)
                    .tint(Theme.amber)
                } else {
                    Button(action: onScan) {
                        Label(settings.isSimple ? "Find best setups" : "Scan Top 50", systemImage: "magnifyingglass")
                            .font(.subheadline.weight(.bold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(Theme.accent)
                }

                if scanner.failedCount > 0 {
                    Label("\(scanner.failedCount) pairs skipped due to thin history or exchange limits.", systemImage: "exclamationmark.circle")
                        .font(.caption2)
                        .foregroundStyle(Theme.amber)
                        .monospacedDigit()
                }

                if scopeMismatch {
                    Label("Showing \(scanner.scannedMarket.shortLabel) · \(scanner.scannedTimeframe.label) results — tap Scan Top 50 to update.", systemImage: "arrow.triangle.2.circlepath")
                        .font(.caption2)
                        .foregroundStyle(Theme.cyan)
                }
            }
        }
    }
}

// MARK: - Controls Bar (Control Layer Liquid Glass)

private struct ScannerControlsBar: View {
    @Binding var selectedMarket: MarketType
    @Binding var selectedTimeframe: Timeframe
    @Binding var selectedFilter: ScannerFilter
    @Binding var selectedSort: ScannerSort
    let filterCounts: [ScannerFilter: Int]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var filterNamespace

    var body: some View {
        VStack(spacing: Theme.Spacing.sm) {
            ScrollView(.horizontal, showsIndicators: false) {
                GlassEffectContainer(spacing: Theme.Spacing.sm) {
                    HStack(spacing: Theme.Spacing.sm) {
                        Menu {
                            ForEach(MarketType.allCases) { m in
                                Button(m.label) { selectedMarket = m }
                            }
                        } label: {
                            Label(selectedMarket.label, systemImage: "arrow.left.arrow.right.circle")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                                .padding(.horizontal, Theme.Spacing.md)
                                .frame(minHeight: 44)
                                .contentShape(.capsule)
                                .glassEffect(.regular.interactive(), in: .capsule)
                        }
                        .accessibilityLabel("Market \(selectedMarket.label)")

                        Menu {
                            ForEach(Timeframe.chartChoices) { tf in
                                Button(tf.label) { selectedTimeframe = tf }
                            }
                        } label: {
                            Label(selectedTimeframe.label, systemImage: "clock")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                                .padding(.horizontal, Theme.Spacing.md)
                                .frame(minHeight: 44)
                                .contentShape(.capsule)
                                .glassEffect(.regular.interactive(), in: .capsule)
                        }
                        .accessibilityLabel("Timeframe \(selectedTimeframe.label)")

                        Menu {
                            ForEach(ScannerSort.allCases) { s in
                                Button(s.label) { selectedSort = s }
                            }
                        } label: {
                            Label("Sort: \(selectedSort.label)", systemImage: "arrow.up.arrow.down")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                                .padding(.horizontal, Theme.Spacing.md)
                                .frame(minHeight: 44)
                                .contentShape(.capsule)
                                .glassEffect(.regular.interactive(), in: .capsule)
                        }
                        .accessibilityLabel("Sort by \(selectedSort.label)")
                    }
                    .padding(.horizontal, Theme.Spacing.xs)
                }
            }
            .scrollClipDisabled()

            ScrollView(.horizontal, showsIndicators: false) {
                GlassEffectContainer(spacing: Theme.Spacing.sm) {
                    HStack(spacing: Theme.Spacing.sm) {
                        ForEach(ScannerFilter.allCases) { filter in
                            let count = filterCounts[filter]
                            Button {
                                if reduceMotion {
                                    selectedFilter = filter
                                } else {
                                    withAnimation(.snappy(duration: 0.22)) { selectedFilter = filter }
                                }
                            } label: {
                                HStack(spacing: Theme.Spacing.xs) {
                                    Text(filter.label)
                                        .font(.caption.weight(.bold))
                                    if let count {
                                        Text("\(count)")
                                            .font(.caption2.weight(.heavy))
                                            .monospacedDigit()
                                            .opacity(0.8)
                                    }
                                }
                            }
                            .buttonStyle(GlassChipStyle(selected: filter == selectedFilter))
                            .glassEffectID(filter, in: filterNamespace)
                        }
                    }
                    .padding(.horizontal, Theme.Spacing.xs)
                }
            }
            .scrollClipDisabled()
        }
    }
}

// MARK: - Ranked Setup Row (Content Layer Solid Surface, Non-Nested Interactive Controls)

private struct ScannerSetupRow: View {
    let displayRank: Int
    let item: ScanResult
    let sort: ScannerSort
    let scannedMarket: MarketType
    let scannedTimeframe: Timeframe
    let onOpenCouncil: () -> Void

    private var setupSummaryLine: String {
        if let plan = item.signal.tradePlan, item.signal.isActionable {
            return "E \(Format.price(plan.entry)) · SL \(Format.price(plan.stopLoss)) · TP1 \(String(format: "%.1fR", plan.riskRewardTP1))"
        }
        if item.signal.isVetoed, let veto = item.signal.vetoReasons.first {
            return veto
        }
        if sort == .volatility {
            return String(format: "24h Range %.1f%%", item.range24hPercent)
        }
        return "24h Vol $" + Format.compact(item.ticker.quoteVolume)
    }

    var body: some View {
        SurfaceCard(
            cornerRadius: Theme.Radius.xl,
            tint: item.signal.isActionable ? item.signal.accentColor : nil,
            padding: Theme.Spacing.md
        ) {
            VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                NavigationLink(
                    value: ChartRoute(
                        symbol: item.ticker.symbol,
                        timeframe: scannedTimeframe,
                        market: scannedMarket
                    )
                ) {
                    VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                        HStack(spacing: Theme.Spacing.md) {
                            Text("#\(displayRank)")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                                .frame(width: 28, alignment: .leading)

                            CoinAvatar(base: item.ticker.baseAsset, size: 36)

                            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                                HStack(spacing: Theme.Spacing.sm) {
                                    Text(item.ticker.baseAsset)
                                        .font(.subheadline.weight(.bold))
                                        .foregroundStyle(.primary)
                                    SignalBadgePill(signal: item.signal, compact: true)
                                }
                                Text(setupSummaryLine)
                                    .font(.caption2)
                                    .foregroundStyle(item.signal.isVetoed ? Theme.amber : .secondary)
                                    .monospacedDigit()
                                    .lineLimit(1)
                            }

                            Spacer(minLength: Theme.Spacing.xs)

                            VStack(alignment: .trailing, spacing: Theme.Spacing.xs) {
                                Text(Format.price(item.ticker.lastPrice))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .monospacedDigit()
                                ChangePill(percent: item.ticker.changePercent, compact: true)
                            }
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Divider()
                    .overlay(Theme.hairline)

                HStack(spacing: Theme.Spacing.sm) {
                    Text("\(scannedMarket.shortLabel) · \(scannedTimeframe.label) · Score \(String(format: "%+.0f", item.signal.rawScore))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Spacer(minLength: Theme.Spacing.xs)
                    Button(action: onOpenCouncil) {
                        Label("Open in Council", systemImage: "person.3.sequence.fill")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, Theme.Spacing.sm)
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.glass)
                    .accessibilityLabel("Open \(item.ticker.baseAsset) in Expert Council")
                }
            }
        }
        .contextMenu {
            Button(action: onOpenCouncil) {
                Label("Open in Council", systemImage: "person.3.sequence.fill")
            }
        }
    }
}

#Preview("Scanner") {
    let settings = AppSettings(defaults: UserDefaults(suiteName: "preview.scanner") ?? .standard)
    let market = MarketDataService(settings: settings)
    let watchlist = WatchlistStore(market: market, settings: settings)
    let council = CouncilRunner(market: market, settings: settings)
    let portfolio = PortfolioStore(settings: settings)
    let scanner = ScannerService(market: market, settings: settings)
    let router = AppRouter()
    let alerts = AlertService(settings: settings)
    let psychology = PsychologyStore(settings: settings, secretStore: InMemorySecretStore())
    ScannerView()
        .environment(settings)
        .environment(market)
        .environment(watchlist)
        .environment(council)
        .environment(portfolio)
        .environment(scanner)
        .environment(router)
        .environment(alerts)
        .environment(psychology)
        .preferredColorScheme(.dark)
}
