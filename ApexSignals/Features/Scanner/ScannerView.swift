import SwiftUI

/// Scanner tab. Phase 1: ranks the top-50 USDT pairs by volume/movers/volatility.
/// Phase 3 adds council setup-strength ranking.
struct ScannerView: View {
    @Environment(WatchlistStore.self) private var store
    @Environment(AppSettings.self) private var settings

    enum Ranking: String, CaseIterable, Identifiable {
        case volume = "Volume", gainers = "Gainers", losers = "Losers", volatility = "Volatility"
        var id: String { rawValue }
    }

    @State private var ranking: Ranking = .volume

    private var universe: [Ticker] { Array(store.allTickers.prefix(50)) }

    private func rangePercent(_ t: Ticker) -> Double {
        t.low24h > 0 ? (t.high24h - t.low24h) / t.low24h * 100 : 0
    }

    private var rows: [Ticker] {
        switch ranking {
        case .volume: return universe
        case .gainers: return universe.sorted { $0.changePercent > $1.changePercent }
        case .losers: return universe.sorted { $0.changePercent < $1.changePercent }
        case .volatility: return universe.sorted { rangePercent($0) > rangePercent($1) }
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Theme.Spacing.md) {
                    SurfaceCard(cornerRadius: Theme.Radius.xl, tint: Theme.violet, padding: Theme.Spacing.md) {
                        HStack(alignment: .top, spacing: Theme.Spacing.md) {
                            Image(systemName: "scope")
                                .font(.title2).foregroundStyle(Theme.violet)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                                HStack {
                                    Text("Setup scanner").font(.headline)
                                    PhaseBadge(phase: 3)
                                }
                                Text("The council will rank these 50 pairs by setup strength. For now, sort by volume, movers or volatility.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }

                    Picker("Ranking", selection: $ranking) {
                        ForEach(Ranking.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)

                    if store.allTickers.isEmpty {
                        if let error = store.errorMessage {
                            ErrorBanner(message: error) { Task { await store.reload() } }
                        } else {
                            ProgressView().padding(.top, Theme.Spacing.xxl)
                        }
                    }

                    LazyVStack(spacing: Theme.Spacing.sm) {
                        ForEach(Array(rows.enumerated()), id: \.element.symbol) { index, t in
                            NavigationLink(value: ChartRoute(symbol: t.symbol)) {
                                ScannerRow(rank: index + 1, ticker: t, range: rangePercent(t), ranking: ranking)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, Theme.Spacing.lg)
                .padding(.bottom, Theme.Spacing.xl)
            }
            .background(AppBackground())
            .navigationTitle("Scanner")
            .refreshable { await store.refresh() }
            .navigationDestination(for: ChartRoute.self) { route in
                ChartScreen(symbol: route.symbol, timeframe: settings.defaultTimeframe, market: settings.marketType)
            }
            .task {
                // Keep rankings fresh while the tab is visible.
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 30_000_000_000)
                    if Task.isCancelled { break }
                    await store.refresh()
                }
            }
        }
    }
}

struct ScannerRow: View {
    let rank: Int
    let ticker: Ticker
    let range: Double
    let ranking: ScannerView.Ranking

    var body: some View {
        SurfaceCard(cornerRadius: Theme.Radius.lg, padding: Theme.Spacing.md) {
            HStack(spacing: Theme.Spacing.md) {
                Text("\(rank)")
                    .font(.caption.weight(.bold)).monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 24)
                CoinAvatar(base: ticker.baseAsset, size: 36)
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    Text(ticker.baseAsset).font(.subheadline.weight(.semibold))
                    Text(ranking == .volatility ? String(format: "Range %.1f%%", range) : "Vol $" + Format.compact(ticker.quoteVolume))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: Theme.Spacing.xs) {
                    Text(Format.price(ticker.lastPrice)).font(.subheadline.weight(.semibold)).monospacedDigit()
                    ChangePill(percent: ticker.changePercent, compact: true)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}
