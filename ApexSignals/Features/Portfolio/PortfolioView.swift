import SwiftUI

/// Portfolio tab. Phase 2 adds the paper account, live positions and per-expert stats;
/// Phase 3 the backtester; Phase 4 the journal; Phase 5 real positions.
struct PortfolioView: View {
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    GlassCard(cornerRadius: 26, padding: 18) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("Paper account").font(.headline)
                                Spacer()
                                PhaseBadge(phase: 2)
                            }
                            Text("$10,000.00")
                                .font(.system(size: 38, weight: .bold, design: .rounded))
                                .monospacedDigit()
                            Text("Starting balance. Every council signal will be paper-traded automatically until it hits TP or SL.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }

                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                        statTile("Win rate", "—", "target")
                        statTile("Profit factor", "—", "chart.line.uptrend.xyaxis")
                        statTile("Max drawdown", "—", "arrow.down.right")
                        statTile("Signals", "0", "bolt.fill")
                    }

                    roadmapCard("Expert leaderboard", "Every expert's own win rate, per coin and timeframe. Lets you keep the best ones.", "trophy.fill", 2)
                    roadmapCard("Backtester", "Replay the council over months of history before trusting a setup.", "clock.arrow.circlepath", 3)
                    roadmapCard("Trade journal", "Log your mood and reasons. The AI reviews your patterns weekly.", "book.closed.fill", 4)
                    roadmapCard("Discipline guard", "Daily loss limit, tilt lock after 3 losses in a row, cooldown timer.", "lock.shield.fill", 4)
                }
                .padding(.horizontal)
                .padding(.bottom, 24)
            }
            .background(AppBackground())
            .navigationTitle("Portfolio")
        }
    }

    private func statTile(_ title: String, _ value: String, _ icon: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: icon).foregroundStyle(Theme.accent)
            Text(value).font(.title3.weight(.bold)).monospacedDigit()
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
    }

    private func roadmapCard(_ title: String, _ text: String, _ icon: String, _ phase: Int) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.title3).foregroundStyle(Theme.violet)
                .frame(width: 40, height: 40)
                .glassEffect(.regular.tint(Theme.violet.opacity(0.3)), in: .circle)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(title).font(.subheadline.weight(.semibold))
                    Spacer()
                    PhaseBadge(phase: phase)
                }
                Text(text).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
    }
}
