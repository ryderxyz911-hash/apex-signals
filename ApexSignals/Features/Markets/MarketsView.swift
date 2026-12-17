import SwiftUI
import Charts

struct MarketsView: View {
    @Environment(WatchlistStore.self) private var store
    @Environment(AppSettings.self) private var settings
    @Environment(MarketDataService.self) private var market
    @Environment(CouncilRunner.self) private var council
    @Environment(PortfolioStore.self) private var portfolio
    @Environment(TradingCoordinator.self) private var trading
    @State private var showAdd = false
    @State private var editMode: EditMode = .inactive
    @State private var isScanningWatchlist = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    MarketPulseCard()
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    if let error = store.errorMessage, store.allTickers.isEmpty {
                        ErrorBanner(message: error) { Task { await store.reload() } }
                            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    }
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

                if store.symbols.isEmpty {
                    Section {
                        ContentUnavailableView {
                            Label("Your watchlist is empty", systemImage: "star")
                        } description: {
                            Text("Add a coin to see its price and a simple Buy / Sell / Wait signal.")
                        } actions: {
                            Button("Add a coin") { showAdd = true }
                                .buttonStyle(.glassProminent)
                                .tint(Theme.accent)
                        }
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }

                Section {
                    ForEach(store.symbols, id: \.self) { symbol in
                        NavigationLink(value: ChartRoute(symbol: symbol)) {
                            WatchRow(symbol: symbol,
                                     ticker: store.ticker(symbol),
                                     sparkline: store.sparklines[symbol],
                                     signal: council.latestSignal(for: symbol))
                        }
                        .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                        .contextMenu {
                            Button(role: .destructive) { store.remove(symbol) } label: {
                                Label("Remove from watchlist", systemImage: "star.slash")
                            }
                        }
                    }
                    .onDelete { store.remove(atOffsets: $0) }
                    .onMove { store.move(fromOffsets: $0, toOffset: $1) }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                } header: {
                    HStack {
                        Text("Watchlist").font(.headline).foregroundStyle(.primary)
                        Spacer()
                        Button {
                            Task { await scanWatchlist() }
                        } label: {
                            HStack(spacing: 4) {
                                if isScanningWatchlist {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Image(systemName: "bolt.horizontal.circle")
                                }
                                Text(isScanningWatchlist ? "Updating…" : (settings.isSimple ? "Update signals" : "Scan Signals"))
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.accent)
                            .frame(minHeight: 44)
                        }
                        .disabled(isScanningWatchlist)
                    }
                    .textCase(nil)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(AppBackground())
            .environment(\.editMode, $editMode)
            .navigationTitle(settings.isSimple ? "Markets" : "Apex Signals")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(editMode.isEditing ? "Done" : "Edit") {
                        withAnimation { editMode = editMode.isEditing ? .inactive : .active }
                    }
                }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { showAdd = true } label: { Image(systemName: "plus") }
                            .accessibilityLabel("Add coin to watchlist")
                    }
            }
            .refreshable {
                await store.refresh()
                await scanWatchlist()
            }
            .task(id: "\(settings.marketType.rawValue)-\(settings.defaultTimeframe.rawValue)") {
                await scanWatchlist()
            }
            .navigationDestination(for: ChartRoute.self) { route in
                ChartScreen(
                    symbol: route.symbol,
                    timeframe: route.timeframe ?? settings.defaultTimeframe,
                    market: route.market ?? settings.marketType
                )
            }
            .sheet(isPresented: $showAdd) {
                AddSymbolSheet()
                    .presentationDetents([.medium, .large])
            }
        }
    }

    private func scanWatchlist() async {
        guard !isScanningWatchlist else { return }
        isScanningWatchlist = true
        defer { isScanningWatchlist = false }
        let tf = settings.defaultTimeframe
        let m = settings.marketType
        for sym in store.symbols {
            if Task.isCancelled { break }
            let weights = portfolio.effectiveWeights(symbol: sym, timeframe: tf)
            if let res = await council.evaluate(symbol: sym, timeframe: tf, market: m, weights: weights) {
                portfolio.recordSignal(res.signal, allowAutoPaperTrade: trading.executionMode == .paper)
            }
        }
    }
}

// MARK: - Pulse card (Content Layer)

struct MarketPulseCard: View {
    @Environment(WatchlistStore.self) private var store
    @Environment(AppSettings.self) private var settings
    @Environment(MarketDataService.self) private var market

    private var breadth: (up: Int, down: Int) {
        let top = store.allTickers.prefix(100)
        let up = top.filter { $0.changePercent >= 0 }.count
        return (up, top.count - up)
    }

    var body: some View {
        @Bindable var settings = settings
        SurfaceCard(cornerRadius: Theme.Radius.card, padding: Theme.Spacing.lg) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                HStack(spacing: Theme.Spacing.sm) {
                    HStack(spacing: Theme.Spacing.sm) {
                        LiveDot(isLive: store.isLive)
                        Text(store.isLive ? "Live" : "Connecting…")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(store.isLive ? Theme.up : Theme.amber)
                        if !settings.isSimple {
                            Text("· \(market.source(for: settings.marketType).displayName)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Picker("Market", selection: $settings.marketType) {
                        ForEach(MarketType.allCases) { Text(settings.isSimple && $0 == .futures ? "Futures" : $0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                }

                if let btc = store.ticker("BTCUSDT") {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Bitcoin").font(.caption).foregroundStyle(.secondary)
                            Text("$" + Format.price(btc.lastPrice))
                                .font(.largeTitle.weight(.bold))
                                .monospacedDigit()
                                .contentTransition(.numericText(value: btc.lastPrice))
                                .animation(.snappy(duration: 0.22), value: btc.lastPrice)
                        }
                        Spacer()
                        ChangePill(percent: btc.changePercent)
                    }
                }

                if !settings.isSimple, !store.allTickers.isEmpty {
                    let b = breadth
                    VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                        HStack {
                            Text("Market breadth · top 100").font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Text("\(b.up) ▲  \(b.down) ▼").font(.caption.weight(.semibold)).monospacedDigit()
                        }
                        GeometryReader { geo in
                            let total = max(1, b.up + b.down)
                            HStack(spacing: 2) {
                                Capsule().fill(Theme.up.gradient)
                                    .frame(width: geo.size.width * CGFloat(b.up) / CGFloat(total))
                                Capsule().fill(Theme.down.gradient)
                            }
                        }
                        .frame(height: 6)
                        .accessibilityHidden(true)
                    }
                }
            }
        }
    }
}

// MARK: - Row (Content Layer — solid OLED surface for 120fps scrolling)

struct WatchRow: View {
    @Environment(AppSettings.self) private var settings
    let symbol: String
    let ticker: Ticker?
    let sparkline: [Double]?
    let signal: CouncilSignal?

    var body: some View {
        SurfaceCard(cornerRadius: Theme.Radius.xl, padding: Theme.Spacing.md) {
            HStack(spacing: Theme.Spacing.md) {
                CoinAvatar(base: Symbol.base(of: symbol))
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    HStack(spacing: Theme.Spacing.sm) {
                        Text(Symbol.base(of: symbol)).font(.headline)
                        if let signal {
                            SignalBadgePill(signal: signal, compact: true)
                        }
                    }
                    if !settings.isSimple {
                        Text(ticker.map { "Vol $" + Format.compact($0.quoteVolume) } ?? "USDT")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: Theme.Spacing.xs)
                if let sparkline, sparkline.count > 1 {
                    Sparkline(values: sparkline, positive: (ticker?.changePercent ?? 0) >= 0)
                        .frame(width: 64, height: 32)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .trailing, spacing: Theme.Spacing.xs) {
                    Text(ticker.map { Format.price($0.lastPrice) } ?? "—")
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .contentTransition(.numericText(value: ticker?.lastPrice ?? 0))
                        .animation(.snappy(duration: 0.22), value: ticker?.lastPrice)
                    if let t = ticker { ChangePill(percent: t.changePercent, compact: true) }
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct Sparkline: View {
    let values: [Double]
    let positive: Bool

    var body: some View {
        let lo = values.min() ?? 0
        let hi = values.max() ?? 1
        let color = positive ? Theme.up : Theme.down
        Chart {
            ForEach(Array(values.enumerated()), id: \.offset) { i, v in
                AreaMark(x: .value("i", i), yStart: .value("lo", lo), yEnd: .value("v", v))
                    .foregroundStyle(LinearGradient(colors: [color.opacity(0.35), color.opacity(0)],
                                                    startPoint: .top, endPoint: .bottom))
                    .interpolationMethod(.catmullRom)
                LineMark(x: .value("i", i), y: .value("v", v))
                    .foregroundStyle(color)
                    .lineStyle(StrokeStyle(lineWidth: 1.6, lineCap: .round))
                    .interpolationMethod(.catmullRom)
            }
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartLegend(.hidden)
        .chartYScale(domain: lo...(hi > lo ? hi : lo + 1))
        .allowsHitTesting(false)
    }
}

// MARK: - Add coin

struct AddSymbolSheet: View {
    @Environment(WatchlistStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var results: [Ticker] {
        let q = query.trimmingCharacters(in: .whitespaces).uppercased()
        let list = q.isEmpty ? store.allTickers : store.allTickers.filter { $0.baseAsset.contains(q) }
        return Array(list.prefix(150))
    }

    var body: some View {
        NavigationStack {
            List(results) { t in
                Button {
                    if store.contains(t.symbol) { store.remove(t.symbol) } else { store.add(t.symbol) }
                } label: {
                    HStack(spacing: 12) {
                        CoinAvatar(base: t.baseAsset, size: 32)
                        VStack(alignment: .leading) {
                            Text(t.baseAsset).font(.headline).foregroundStyle(.primary)
                            Text("Vol $" + Format.compact(t.quoteVolume)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(Format.percent(t.changePercent)).font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.change(t.changePercent)).monospacedDigit()
                        Image(systemName: store.contains(t.symbol) ? "checkmark.circle.fill" : "plus.circle")
                            .foregroundStyle(store.contains(t.symbol) ? Theme.accent : .secondary)
                            .font(.title3)
                    }
                }
            }
            .overlay {
                if store.allTickers.isEmpty { ProgressView("Loading markets…") }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search coin (e.g. PEPE)")
            .navigationTitle("Add to Watchlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
