import SwiftUI

// MARK: - Signal Color Helpers

extension SignalSide {
    var color: Color {
        switch self {
        case .long: return Theme.up
        case .short: return Theme.down
        case .neutral: return .secondary
        }
    }

    var icon: String {
        switch self {
        case .long: return "arrow.up.right"
        case .short: return "arrow.down.right"
        case .neutral: return "minus"
        }
    }
}

extension CouncilSignal {
    var accentColor: Color {
        if isVetoed { return Theme.amber }
        return side.color
    }

    var badgeText: String {
        if isVetoed { return "VETOED" }
        return side.label
    }
}

// MARK: - Compact Signal Pill (Markets & Chart Strip)

struct SignalBadgePill: View {
    let signal: CouncilSignal
    var compact: Bool = true

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: signal.isVetoed ? "hand.raised.fill" : signal.side.icon)
                .font(.system(size: compact ? 9 : 11, weight: .bold))
            Text(signal.badgeText)
                .font(compact ? .caption2.weight(.heavy) : .caption.weight(.heavy))
            if !signal.isVetoed && signal.side != .neutral {
                Text("\(Int(signal.confidence.rounded()))%")
                    .font(compact ? .caption2.weight(.bold) : .caption.weight(.bold))
                    .monospacedDigit()
            }
        }
        .foregroundStyle(signal.isVetoed || signal.side == .neutral ? signal.accentColor : Color.black)
        .padding(.horizontal, compact ? 7 : 10)
        .padding(.vertical, compact ? 3 : 5)
        .background(
            signal.isVetoed || signal.side == .neutral
                ? AnyShapeStyle(signal.accentColor.opacity(0.18))
                : AnyShapeStyle(signal.accentColor.gradient),
            in: .capsule
        )
    }
}

// MARK: - Animated Confidence Gauge Card

struct ConfidenceGaugeCard: View {
    let signal: CouncilSignal
    let isEvaluating: Bool
    var onPaperTrade: (() -> Void)? = nil
    var hasOpenPaperTrade: Bool = false

    private var scoreFraction: Double {
        // Map -100...100 -> 0...1
        max(0, min(1, (signal.rawScore + 100) / 200))
    }

    var body: some View {
        GlassCard(cornerRadius: 26, tint: signal.side == .neutral && !signal.isVetoed ? nil : signal.accentColor, padding: 16) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 16) {
                    ZStack {
                        Circle()
                            .trim(from: 0.15, to: 0.85)
                            .stroke(Color.primary.opacity(0.12), style: StrokeStyle(lineWidth: 10, lineCap: .round))
                            .rotationEffect(.degrees(90))
                        Circle()
                            .trim(from: 0.15, to: 0.15 + 0.70 * scoreFraction)
                            .stroke(
                                AngularGradient(colors: [Theme.down, Theme.amber, Theme.up],
                                                center: .center,
                                                startAngle: .degrees(140),
                                                endAngle: .degrees(400)),
                                style: StrokeStyle(lineWidth: 10, lineCap: .round)
                            )
                            .rotationEffect(.degrees(90))
                            .animation(.spring(duration: 0.65, bounce: 0.2), value: signal.rawScore)

                        VStack(spacing: 1) {
                            Text(String(format: "%+.0f", signal.rawScore))
                                .font(.title2.weight(.heavy).monospacedDigit())
                                .foregroundStyle(signal.accentColor)
                                .contentTransition(.numericText(value: signal.rawScore))
                            Text("\(Int(signal.confidence.rounded()))% CONF")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 96, height: 96)

                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            SignalBadgePill(signal: signal, compact: false)
                            if isEvaluating {
                                ProgressView().controlSize(.mini)
                            }
                            Spacer(minLength: 0)
                            Text(signal.timeframe.label)
                                .font(.caption2.weight(.heavy))
                                .padding(.horizontal, 7).padding(.vertical, 3)
                                .background(Color.primary.opacity(0.1), in: .capsule)
                        }
                        Text(signal.summary)
                            .font(.subheadline.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                        if !signal.htfConfirmations.isEmpty {
                            HStack(spacing: 6) {
                                Text("MTF:")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                ForEach(signal.htfConfirmations) { htf in
                                    HTFChip(alignment: htf)
                                }
                            }
                        }
                    }
                }

                if signal.isVetoed && !signal.vetoReasons.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Risk Manager Veto (\(signal.proposedSide.label) blocked)", systemImage: "shield.slash.fill")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Theme.amber)
                        ForEach(signal.vetoReasons, id: \.self) { reason in
                            HStack(alignment: .top, spacing: 6) {
                                Text("•").foregroundStyle(Theme.amber)
                                Text(reason).font(.caption).foregroundStyle(.primary)
                            }
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.amber.opacity(0.14), in: .rect(cornerRadius: 14))
                }

                if let plan = signal.tradePlan {
                    TradePlanGrid(plan: plan, isVetoed: signal.isVetoed)
                    if signal.isActionable {
                        HStack {
                            if hasOpenPaperTrade {
                                Label("Paper position active", systemImage: "checkmark.circle.fill")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Theme.up)
                            } else if let onPaperTrade, !(signal.market == .spot && signal.side == .short) {
                                Button(action: onPaperTrade) {
                                    Label("Open Paper \(signal.side.label)", systemImage: "bolt.fill")
                                        .font(.caption.weight(.bold))
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.glassProminent)
                                .tint(signal.side.color)
                                .controlSize(.small)
                            }
                        }
                    }
                }
            }
        }
    }
}

struct HTFChip: View {
    let alignment: HTFAlignment

    var body: some View {
        HStack(spacing: 3) {
            Text(alignment.timeframe.label)
            Image(systemName: alignment.bias.icon)
                .font(.system(size: 8, weight: .bold))
        }
        .font(.caption2.weight(.bold))
        .foregroundStyle(alignment.bias.color)
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(alignment.bias.color.opacity(0.15), in: .capsule)
    }
}

struct TradePlanGrid: View {
    let plan: TradePlan
    var isVetoed: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                levelTile("Entry", Format.price(plan.entry), Theme.cyan, subtitle: nil)
                levelTile("Stop Loss", Format.price(plan.stopLoss), Theme.down,
                          subtitle: String(format: "-%.2f%%", plan.riskDistancePercent))
            }
            HStack(spacing: 8) {
                levelTile("TP1", Format.price(plan.tp1), Theme.up, subtitle: String(format: "%.1fR", plan.riskRewardTP1))
                levelTile("TP2", Format.price(plan.tp2), Theme.up, subtitle: String(format: "%.1fR", plan.riskRewardTP2))
                levelTile("TP3", Format.price(plan.tp3), Theme.up, subtitle: String(format: "%.1fR", plan.riskRewardTP3))
            }
            if let note = plan.spotNote {
                Text(note).font(.caption2).foregroundStyle(Theme.amber)
            }
        }
        .opacity(isVetoed ? 0.55 : 1.0)
    }

    private func levelTile(_ title: String, _ value: String, _ color: Color, subtitle: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(title).font(.caption2.weight(.bold)).foregroundStyle(color)
                if let subtitle {
                    Text(subtitle).font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            Text(value)
                .font(.caption.weight(.bold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .padding(.horizontal, 9).padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.10), in: .rect(cornerRadius: 12))
    }
}

// MARK: - Live Derivatives & Sentiment Strip

struct MarketContextStrip: View {
    let context: MarketContext

    var body: some View {
        if context.orderBook != nil || context.hasAnyDerivativesData {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if let fng = context.fearGreed {
                        chip(title: "Fear & Greed",
                             value: "\(fng.value) · \(fng.classification)",
                             color: fng.value <= 25 ? Theme.up : fng.value >= 75 ? Theme.down : Theme.amber)
                    }
                    if let fr = context.funding {
                        chip(title: "Funding",
                             value: String(format: "%+.4f%%", fr.ratePercent),
                             color: fr.ratePercent >= 0.03 ? Theme.down : fr.ratePercent <= -0.01 ? Theme.up : .primary)
                    }
                    if let oi = context.openInterest {
                        let chg = oi.change24hPercent.map { " (" + Format.percent($0) + ")" } ?? ""
                        chip(title: "Open Int", value: "$\(Format.compact(oi.openInterestUSD))\(chg)", color: Theme.cyan)
                    }
                    if let ls = context.longShort {
                        chip(title: "L/S Ratio",
                             value: String(format: "%.2f (%.0f%% L)", ls.ratio, ls.longPercent),
                             color: ls.ratio >= 2.0 ? Theme.down : ls.ratio <= 0.7 ? Theme.up : .primary)
                    }
                    if let ob = context.orderBook {
                        let imb = ob.imbalance(levels: 20)
                        chip(title: "Book Imb",
                             value: String(format: "%+.0f%%", imb * 100),
                             color: imb >= 0.15 ? Theme.up : imb <= -0.15 ? Theme.down : .primary)
                    }
                    if let liq = context.liquidations, liq.totalUSD > 0 {
                        chip(title: "Liqs",
                             value: "L $\(Format.compact(liq.longLiquidatedUSD)) · S $\(Format.compact(liq.shortLiquidatedUSD))",
                             color: liq.netImbalance < -0.2 ? Theme.up : liq.netImbalance > 0.2 ? Theme.down : Theme.amber)
                    }
                }
                .padding(.horizontal, 2)
            }
            .scrollClipDisabled()
        }
    }

    private func chip(title: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.caption.weight(.semibold)).foregroundStyle(color).monospacedDigit()
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .glassEffect(.regular, in: .rect(cornerRadius: 14))
    }
}

// MARK: - Expandable Expert Vote Card

struct ExpandableExpertVoteCard: View {
    let expert: Expert
    let vote: ExpertVote?
    let stat: AdaptiveWeightEngine.AdaptiveResult?
    let effectiveWeight: Double
    @Binding var isOn: Bool
    let mode: SignalMode
    var showToggle: Bool = true

    @State private var expanded = false

    private var unavailable: Bool { expert.aiOnly && mode == .quant }

    private var accentColor: Color {
        if let vote {
            if vote.isVeto { return Theme.amber }
            if !vote.isActive { return .secondary }
            return vote.bias.color
        }
        return expert.hasVeto ? Theme.amber : Theme.accent
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: expert.icon)
                    .font(.title3)
                    .foregroundStyle(accentColor)
                    .frame(width: 40, height: 40)
                    .glassEffect(.regular.tint(accentColor.opacity(0.28)), in: .circle)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(expert.name).font(.subheadline.weight(.semibold))
                        if expert.hasVeto {
                            Text("VETO").font(.caption2.weight(.heavy)).foregroundStyle(Theme.amber)
                        }
                        if expert.aiOnly {
                            Text("AI").font(.caption2.weight(.heavy)).foregroundStyle(Theme.violet)
                        }
                    }

                    HStack(spacing: 8) {
                        if !expert.hasVeto && !expert.aiOnly {
                            Text(String(format: "Wt %.2fx", effectiveWeight))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        if let stat, let wr = stat.rawWinRate, stat.sampleCount > 0 {
                            Text(String(format: "WR %.0f%% (%d)", wr * 100, stat.sampleCount))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(wr >= 0.55 ? Theme.up : wr <= 0.42 ? Theme.down : .secondary)
                                .monospacedDigit()
                        } else if !expert.hasVeto && !expert.aiOnly {
                            Text("WR: collecting trades")
                                .font(.caption2).foregroundStyle(.tertiary)
                        }
                    }
                }

                Spacer(minLength: 4)

                if let vote {
                    scorePill(vote)
                }

                if showToggle {
                    Toggle("", isOn: $isOn)
                        .labelsHidden()
                        .tint(Theme.accent)
                        .disabled(unavailable)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.snappy) { expanded.toggle() }
            }

            // Score meter bar (-100 ... +100) for active directional experts
            if let vote, vote.isActive, !expert.hasVeto {
                ScoreDivergingBar(score: vote.score)
            }

            // Top summary line even when collapsed
            if let firstReason = vote?.reasons.first {
                HStack(alignment: .top, spacing: 6) {
                    Text(firstReason)
                        .font(.caption)
                        .foregroundStyle(vote?.isVeto == true ? Theme.amber : .secondary)
                        .lineLimit(expanded ? nil : 1)
                    Spacer(minLength: 4)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(.snappy) { expanded.toggle() }
                }
            } else {
                Text(expert.inputs)
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(expanded ? nil : 2)
            }

            if expanded, let vote {
                VStack(alignment: .leading, spacing: 8) {
                    if vote.reasons.count > 1 {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(vote.reasons.dropFirst().enumerated()), id: \.offset) { _, reason in
                                HStack(alignment: .top, spacing: 6) {
                                    Text("•").foregroundStyle(accentColor)
                                    Text(reason).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    if !vote.metrics.isEmpty {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 6)], spacing: 6) {
                            ForEach(vote.metrics.sorted(by: { $0.key < $1.key }), id: \.key) { k, v in
                                HStack(spacing: 4) {
                                    Text(k).font(.caption2).foregroundStyle(.secondary)
                                    Spacer(minLength: 2)
                                    Text(v).font(.caption2.weight(.semibold)).monospacedDigit()
                                }
                                .padding(.horizontal, 8).padding(.vertical, 5)
                                .background(Color.primary.opacity(0.06), in: .rect(cornerRadius: 8))
                            }
                        }
                    }
                }
                .padding(.top, 2)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(14)
        .opacity(unavailable || !isOn ? 0.55 : 1)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
    }

    private func scorePill(_ vote: ExpertVote) -> some View {
        let label: String
        let fg: Color
        let bg: Color
        if vote.isVeto {
            label = "VETO"
            fg = .black
            bg = Theme.amber
        } else if !vote.isActive {
            label = expert.aiOnly ? "AI" : "OFF"
            fg = .secondary
            bg = Color.primary.opacity(0.08)
        } else if expert.hasVeto {
            label = "OK"
            fg = .black
            bg = Theme.up
        } else {
            label = String(format: "%+.0f", vote.score)
            fg = vote.bias == .neutral ? .primary : .black
            bg = vote.bias == .neutral ? Color.primary.opacity(0.12) : vote.bias.color
        }
        return Text(label)
            .font(.caption.weight(.heavy))
            .monospacedDigit()
            .foregroundStyle(fg)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(bg, in: .capsule)
    }
}

struct ScoreDivergingBar: View {
    let score: Double // -100 ... +100

    var body: some View {
        GeometryReader { geo in
            let half = geo.size.width * 0.5
            let mag = min(1.0, abs(score) / 100.0) * half
            let color: Color = score >= 15 ? Theme.up : score <= -15 ? Theme.down : .secondary
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.10))
                Rectangle()
                    .fill(Color.primary.opacity(0.25))
                    .frame(width: 1)
                    .offset(x: half)
                Capsule()
                    .fill(color.gradient)
                    .frame(width: max(2, mag))
                    .offset(x: score >= 0 ? half : half - mag)
                    .animation(.snappy, value: score)
            }
        }
        .frame(height: 5)
    }
}
