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

    /// Beginner-friendly verb shown in Simple mode.
    var plainLabel: String {
        switch self {
        case .long: return "Buy"
        case .short: return "Sell"
        case .neutral: return "Wait"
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

    /// Plain-language badge for Simple mode.
    var plainBadgeText: String {
        if isVetoed { return "Not now" }
        return side.plainLabel
    }

    /// One-line explanation of what the verdict means, for Simple mode.
    var plainExplanation: String {
        if isVetoed { return "The risk manager says this setup is too risky right now." }
        switch side {
        case .long: return "Most experts expect the price to go up."
        case .short: return "Most experts expect the price to go down."
        case .neutral: return "No clear edge. Waiting is a position too."
        }
    }
}

extension AIProvider {
    var shortLabel: String {
        switch self {
        case .gemini: return "Gemini"
        case .openai: return "OpenAI"
        case .anthropic: return "Claude"
        case .openrouter: return "OpenRouter"
        }
    }
}

// MARK: - Compact Signal Pill (Markets & Chart Strip)

struct SignalBadgePill: View {
    @Environment(AppSettings.self) private var settings
    let signal: CouncilSignal
    var compact: Bool = true

    var body: some View {
        let fg: Color = {
            if signal.isVetoed || signal.side == .neutral { return signal.accentColor }
            return signal.side == .long ? .black : .white
        }()
        HStack(spacing: Theme.Spacing.xs) {
            Image(systemName: signal.isVetoed ? "hand.raised.fill" : signal.side.icon)
                .font(.caption2.weight(.bold))
            Text(settings.isSimple ? signal.plainBadgeText : signal.badgeText)
                .font(compact ? .caption2.weight(.heavy) : .caption.weight(.heavy))
            if !signal.isVetoed && signal.side != .neutral {
                Text("\(Int(signal.confidence.rounded()))%")
                    .font(compact ? .caption2.weight(.bold) : .caption.weight(.bold))
                    .monospacedDigit()
            }
        }
        .foregroundStyle(fg)
        .padding(.horizontal, compact ? Theme.Spacing.sm : Theme.Spacing.md)
        .padding(.vertical, Theme.Spacing.xs)
        .background(
            signal.isVetoed || signal.side == .neutral
                ? AnyShapeStyle(signal.accentColor.opacity(0.18))
                : AnyShapeStyle(signal.accentColor.gradient),
            in: .capsule
        )
    }
}

// MARK: - Animated Confidence Gauge Card (Content Layer + Control Button)

struct ConfidenceGaugeCard: View {
    let signal: CouncilSignal
    let isEvaluating: Bool
    var onPaperTrade: (() -> Void)? = nil
    var hasOpenPaperTrade: Bool = false
    var disciplineStatus: GuardStatus = .clear
    var executionMode: ExecutionMode = .paper
    var onSemiAutoTrade: (() -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppSettings.self) private var settings

    private var scoreFraction: Double {
        max(0, min(1, (signal.rawScore + 100) / 200))
    }

    private var verb: String {
        settings.isSimple ? signal.side.plainLabel : signal.side.label
    }

    @ViewBuilder
    var body: some View {
        if settings.isSimple {
            simpleBody
        } else {
            proBody
        }
    }

    // MARK: Simple (beginner) layout

    private var simpleBody: some View {
        SurfaceCard(cornerRadius: Theme.Radius.card,
                    tint: signal.side == .neutral && !signal.isVetoed ? nil : signal.accentColor,
                    padding: Theme.Spacing.xl) {
            VStack(alignment: .leading, spacing: Theme.Spacing.lg) {
                simpleVerdictHeader
                simpleConfidenceBar
                Text(signal.plainExplanation)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if signal.isVetoed {
                    simpleVetoNote
                }
                if let plan = signal.tradePlan, !signal.isVetoed {
                    SimpleTradePlan(plan: plan)
                    if signal.isActionable {
                        tradeExecutionActionSection
                        Text("Practice trades use virtual money, so nothing real is at risk.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var simpleVerdictHeader: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.md) {
            Image(systemName: signal.isVetoed ? "hand.raised.fill" : signal.side.icon)
                .font(.title2.weight(.bold))
                .foregroundStyle(signal.accentColor)
                .accessibilityHidden(true)
            Text(signal.plainBadgeText)
                .font(.largeTitle.weight(.heavy))
                .foregroundStyle(signal.accentColor)
            if isEvaluating { ProgressView().controlSize(.small) }
            Spacer(minLength: 0)
            Text(signal.timeframe.label)
                .font(.caption.weight(.bold))
                .padding(.horizontal, Theme.Spacing.md)
                .padding(.vertical, Theme.Spacing.xs)
                .background(Theme.surfaceElevated, in: .capsule)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(signal.plainBadgeText), \(signal.timeframe.label) timeframe")
    }

    private var simpleConfidenceBar: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            HStack {
                Text("How sure are we?").font(.footnote).foregroundStyle(.secondary)
                Spacer()
                Text("\(Int(signal.confidence.rounded()))%")
                    .font(.footnote.weight(.bold))
                    .monospacedDigit()
            }
            ProgressView(value: max(0, min(100, signal.confidence)), total: 100)
                .tint(signal.accentColor)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Confidence \(Int(signal.confidence.rounded())) percent")
    }

    @ViewBuilder
    private var simpleVetoNote: some View {
        if !signal.vetoReasons.isEmpty {
            VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                Label("Why we're waiting", systemImage: "shield.slash.fill")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(Theme.amber)
                ForEach(signal.vetoReasons, id: \.self) { reason in
                    Text("• " + reason).font(.footnote)
                }
            }
            .padding(Theme.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.amber.opacity(0.14), in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
        }
    }

    // MARK: Pro layout

    private var proBody: some View {
        SurfaceCard(cornerRadius: Theme.Radius.card,
                    tint: signal.side == .neutral && !signal.isVetoed ? nil : signal.accentColor,
                    padding: Theme.Spacing.lg) {
            VStack(alignment: .leading, spacing: Theme.Spacing.lg) {
                HStack(spacing: Theme.Spacing.lg) {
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
                            .animation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0.15), value: signal.rawScore)

                        VStack(spacing: 2) {
                            Text(String(format: "%+.0f", signal.rawScore))
                                .font(.title2.weight(.heavy).monospacedDigit())
                                .foregroundStyle(signal.accentColor)
                                .contentTransition(.numericText(value: signal.rawScore))
                            Text("\(Int(signal.confidence.rounded()))% CONF")
                                .font(.caption2.weight(.bold))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 96, height: 96)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Consensus score \(Int(signal.rawScore.rounded())), \(Int(signal.confidence.rounded())) percent confidence")

                    VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                        HStack(spacing: Theme.Spacing.sm) {
                            SignalBadgePill(signal: signal, compact: false)
                            if isEvaluating {
                                ProgressView().controlSize(.mini)
                            }
                            Spacer(minLength: 0)
                            Text(signal.timeframe.label)
                                .font(.caption2.weight(.heavy))
                                .padding(.horizontal, Theme.Spacing.sm)
                                .padding(.vertical, Theme.Spacing.xs)
                                .background(Theme.surfaceElevated, in: .capsule)
                        }
                        Text(signal.summary)
                            .font(.subheadline.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                        if !signal.htfConfirmations.isEmpty {
                            HStack(spacing: Theme.Spacing.sm) {
                                Text("MTF")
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
                    VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                        Label("Risk Manager Veto (\(signal.proposedSide.label) blocked)", systemImage: "shield.slash.fill")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Theme.amber)
                        ForEach(signal.vetoReasons, id: \.self) { reason in
                            HStack(alignment: .top, spacing: Theme.Spacing.sm) {
                                Text("•").foregroundStyle(Theme.amber)
                                Text(reason).font(.caption).foregroundStyle(.primary)
                            }
                        }
                    }
                    .padding(Theme.Spacing.md)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.amber.opacity(0.14), in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
                }

                if let plan = signal.tradePlan {
                    TradePlanGrid(plan: plan, isVetoed: signal.isVetoed)
                    if signal.isActionable {
                        tradeExecutionActionSection
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var tradeExecutionActionSection: some View {
        if signal.market == .spot && signal.side == .short {
            Label("Spot short orders are blocked. Switch to Perpetual Futures to short.", systemImage: "xmark.octagon.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.amber)
                .fixedSize(horizontal: false, vertical: true)
        } else if executionMode.isSemiAuto {
            semiAutoActionSection
        } else if executionMode.isFullAuto {
            fullAutoInfoSection
        } else {
            paperTradeActionSection(prominent: true)
        }
    }

    @ViewBuilder
    private var semiAutoActionSection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            if let onSemiAutoTrade {
                switch disciplineStatus {
                case .locked(let reason, _):
                    Button(action: {}) {
                        Label("Execution Locked", systemImage: "lock.shield.fill")
                            .font(.subheadline.weight(.bold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.glass)
                    .disabled(true)

                    Label(reason, systemImage: "exclamationmark.shield.fill")
                        .font(.caption)
                        .foregroundStyle(Theme.down)
                        .fixedSize(horizontal: false, vertical: true)

                case .warning:
                    Button(action: onSemiAutoTrade) {
                        Label("Execute \(executionMode.badgeText) \(verb) (Caution)", systemImage: "faceid")
                            .font(.subheadline.weight(.bold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(executionMode.isLive ? Theme.down : Theme.amber)

                case .clear:
                    Button(action: onSemiAutoTrade) {
                        Label("Execute \(executionMode.badgeText) \(verb)", systemImage: "faceid")
                            .font(.subheadline.weight(.bold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(executionMode.isLive ? Theme.down : signal.side.color)
                }
            }

            if hasOpenPaperTrade {
                Label("Paper position active", systemImage: "checkmark.circle.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.up)
            } else if let onPaperTrade, !disciplineStatus.isLocked {
                Button(action: onPaperTrade) {
                    Label("Log Paper \(verb)", systemImage: "doc.text.fill")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.glass)
            }
        }
    }

    @ViewBuilder
    private var fullAutoInfoSection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            HStack(spacing: Theme.Spacing.sm) {
                ExecutionModeBadge(mode: executionMode, compact: true)
                Text(disciplineStatus.isLocked
                     ? "Full-Auto halted by Discipline Guard lock."
                     : "Guarded Full-Auto monitors qualifying foreground signals.")
                    .font(.caption)
                    .foregroundStyle(disciplineStatus.isLocked ? Theme.down : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            paperTradeActionSection(prominent: false)
        }
    }

    @ViewBuilder
    private func paperTradeActionSection(prominent: Bool) -> some View {
        if hasOpenPaperTrade {
            Label("Paper position active", systemImage: "checkmark.circle.fill")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.up)
        } else if let onPaperTrade, !(signal.market == .spot && signal.side == .short) {
            switch disciplineStatus {
            case .locked(let reason, _):
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    Button(action: {}) {
                        Label("Paper Entry Locked", systemImage: "lock.shield.fill")
                            .font(.subheadline.weight(.bold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.glass)
                    .disabled(true)

                    Label(reason, systemImage: "exclamationmark.shield.fill")
                        .font(.caption)
                        .foregroundStyle(Theme.down)
                        .fixedSize(horizontal: false, vertical: true)
                }

            case .warning:
                if prominent {
                    Button(action: onPaperTrade) {
                        Label("Open Paper \(verb) (Caution)", systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline.weight(.bold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(Theme.amber)
                } else {
                    Button(action: onPaperTrade) {
                        Label("Log Paper \(verb) (Caution)", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.glass)
                }

            case .clear:
                if prominent {
                    Button(action: onPaperTrade) {
                        Label("Open Paper \(verb)", systemImage: "bolt.fill")
                            .font(.subheadline.weight(.bold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(signal.side.color)
                } else {
                    Button(action: onPaperTrade) {
                        Label("Log Paper \(verb)", systemImage: "doc.text.fill")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.glass)
                }
            }
        }
    }
}

/// Beginner trade plan: three plain-language rows instead of the Entry / SL / TP1-3 grid.
struct SimpleTradePlan: View {
    let plan: TradePlan

    var body: some View {
        VStack(spacing: Theme.Spacing.sm) {
            row("Enter near", Format.price(plan.entry), Theme.cyan, "scope")
            row("Exit if wrong", Format.price(plan.stopLoss), Theme.down, "xmark.shield.fill")
            row("Take profit", Format.price(plan.tp1), Theme.up, "flag.checkered")
        }
    }

    private func row(_ title: String, _ value: String, _ color: Color, _ icon: String) -> some View {
        HStack(spacing: Theme.Spacing.md) {
            Image(systemName: icon)
                .foregroundStyle(color)
                .frame(width: 24)
                .accessibilityHidden(true)
            Text(title).font(.subheadline)
            Spacer()
            Text(value)
                .font(.subheadline.weight(.bold))
                .monospacedDigit()
        }
        .padding(.horizontal, Theme.Spacing.md)
        .frame(minHeight: 44)
        .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

struct HTFChip: View {
    let alignment: HTFAlignment

    var body: some View {
        HStack(spacing: Theme.Spacing.xs) {
            Text(alignment.timeframe.label)
            Image(systemName: alignment.bias.icon)
                .font(.caption2.weight(.bold))
        }
        .font(.caption2.weight(.bold))
        .foregroundStyle(alignment.bias.color)
        .padding(.horizontal, Theme.Spacing.sm)
        .padding(.vertical, Theme.Spacing.xs)
        .background(alignment.bias.color.opacity(0.15), in: .capsule)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(alignment.timeframe.label) timeframe \(alignment.bias.label)")
    }
}

struct TradePlanGrid: View {
    let plan: TradePlan
    var isVetoed: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            HStack(spacing: Theme.Spacing.sm) {
                levelTile("Entry", Format.price(plan.entry), Theme.cyan, subtitle: nil)
                levelTile("Stop Loss", Format.price(plan.stopLoss), Theme.down,
                          subtitle: String(format: "-%.2f%%", plan.riskDistancePercent))
            }
            HStack(spacing: Theme.Spacing.sm) {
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
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            HStack(spacing: Theme.Spacing.xs) {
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
        .padding(.horizontal, Theme.Spacing.md)
        .padding(.vertical, Theme.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Live Derivatives & Sentiment Strip (Content Layer)

struct MarketContextStrip: View {
    let context: MarketContext

    var body: some View {
        if context.orderBook != nil || context.hasAnyDerivativesData {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Theme.Spacing.sm) {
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
            }
            .scrollClipDisabled()
        }
    }

    private func chip(title: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.caption.weight(.semibold)).foregroundStyle(color).monospacedDigit()
        }
        .padding(.horizontal, Theme.Spacing.md)
        .padding(.vertical, Theme.Spacing.sm)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Expandable Expert Vote Card (Content Layer — Zero Glass-on-Glass)

struct ExpandableExpertVoteCard: View {
    let expert: Expert
    let vote: ExpertVote?
    let stat: AdaptiveWeightEngine.AdaptiveResult?
    let effectiveWeight: Double
    @Binding var isOn: Bool
    let mode: SignalMode
    var showToggle: Bool = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false

    private var unavailable: Bool { expert.aiOnly && mode == .quant }

    private var showWeightAndStats: Bool {
        !expert.hasVeto && (!expert.aiOnly || vote?.isActive == true || (stat?.sampleCount ?? 0) > 0)
    }

    private var accentColor: Color {
        if let vote {
            if vote.isVeto { return Theme.amber }
            if !vote.isActive { return .secondary }
            return vote.bias.color
        }
        return expert.hasVeto ? Theme.amber : Theme.accent
    }

    var body: some View {
        SurfaceCard(cornerRadius: Theme.Radius.xl,
                    tint: vote?.isVeto == true ? Theme.amber : nil,
                    padding: Theme.Spacing.lg) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                HStack(alignment: .center, spacing: Theme.Spacing.md) {
                    Image(systemName: expert.icon)
                        .font(.headline)
                        .foregroundStyle(accentColor)
                        .frame(width: 40, height: 40)
                        .background(accentColor.opacity(0.14), in: .circle)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                        HStack(spacing: Theme.Spacing.sm) {
                            Text(expert.name).font(.subheadline.weight(.semibold))
                            if expert.hasVeto {
                                Text("VETO").font(.caption2.weight(.heavy)).foregroundStyle(Theme.amber)
                            }
                            if expert.aiOnly {
                                Text("AI").font(.caption2.weight(.heavy)).foregroundStyle(Theme.violet)
                            }
                        }

                        HStack(spacing: Theme.Spacing.sm) {
                            if showWeightAndStats {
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
                            } else if showWeightAndStats {
                                Text("WR: collecting trades")
                                    .font(.caption2).foregroundStyle(.tertiary)
                            }
                        }
                    }

                    Spacer(minLength: Theme.Spacing.xs)

                    if let vote {
                        scorePill(vote)
                    }

                    if showToggle {
                        Toggle(expert.name, isOn: $isOn)
                            .labelsHidden()
                            .tint(Theme.accent)
                            .disabled(unavailable)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { toggleExpand() }

                if let vote, vote.isActive, !expert.hasVeto {
                    ScoreDivergingBar(score: vote.score)
                }

                if let firstReason = vote?.reasons.first {
                    Button(action: toggleExpand) {
                        HStack(alignment: .top, spacing: Theme.Spacing.sm) {
                            Text(firstReason)
                                .font(.caption)
                                .foregroundStyle(vote?.isVeto == true ? Theme.amber : .secondary)
                                .multilineTextAlignment(.leading)
                                .lineLimit(expanded ? nil : 1)
                            Spacer(minLength: Theme.Spacing.xs)
                            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.tertiary)
                        }
                        .frame(minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(expanded ? "Collapse \(expert.name) details" : "Expand \(expert.name) details")
                } else {
                    Text(expert.inputs)
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(expanded ? nil : 2)
                }

                if expanded, let vote {
                    VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                        if vote.reasons.count > 1 {
                            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                                ForEach(Array(vote.reasons.dropFirst().enumerated()), id: \.offset) { _, reason in
                                    HStack(alignment: .top, spacing: Theme.Spacing.sm) {
                                        Text("•").foregroundStyle(accentColor)
                                        Text(reason).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        if !vote.metrics.isEmpty {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: Theme.Spacing.sm)], spacing: Theme.Spacing.sm) {
                                ForEach(vote.metrics.sorted(by: { $0.key < $1.key }), id: \.key) { k, v in
                                    HStack(spacing: Theme.Spacing.xs) {
                                        Text(k).font(.caption2).foregroundStyle(.secondary)
                                        Spacer(minLength: 2)
                                        Text(v).font(.caption2.weight(.semibold)).monospacedDigit()
                                    }
                                    .padding(.horizontal, Theme.Spacing.sm)
                                    .padding(.vertical, Theme.Spacing.xs)
                                    .background(Theme.surfaceElevated, in: RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
                                }
                            }
                        }
                    }
                    .padding(.top, Theme.Spacing.xs)
                    .transition(.opacity)
                }
            }
        }
        .opacity(unavailable || !isOn ? 0.55 : 1)
    }

    private func toggleExpand() {
        if reduceMotion {
            expanded.toggle()
        } else {
            withAnimation(.snappy(duration: 0.24)) { expanded.toggle() }
        }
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
            label = expert.aiOnly ? (mode == .ai ? "IDLE" : "AI") : "OFF"
            fg = .secondary
            bg = Theme.surfaceElevated
        } else if expert.hasVeto {
            label = "OK"
            fg = .black
            bg = Theme.up
        } else {
            label = String(format: "%+.0f", vote.score)
            fg = vote.bias == .long ? .black : vote.bias == .short ? .white : .primary
            bg = vote.bias == .neutral ? Theme.surfaceElevated : vote.bias.color
        }
        return Text(label)
            .font(.caption.weight(.heavy))
            .monospacedDigit()
            .foregroundStyle(fg)
            .padding(.horizontal, Theme.Spacing.sm)
            .padding(.vertical, Theme.Spacing.xs)
            .background(bg, in: .capsule)
    }
}

struct ScoreDivergingBar: View {
    let score: Double // -100 ... +100
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            let half = geo.size.width * 0.5
            let mag = min(1.0, abs(score) / 100.0) * half
            let color: Color = score >= 15 ? Theme.up : score <= -15 ? Theme.down : .secondary
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.surfaceElevated)
                Rectangle()
                    .fill(Color.primary.opacity(0.25))
                    .frame(width: 1)
                    .offset(x: half)
                Capsule()
                    .fill(color.gradient)
                    .frame(width: max(2, mag))
                    .offset(x: score >= 0 ? half : half - mag)
                    .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: score)
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }
}

// MARK: - Phase 3 AI Council & Alert Components (Content Layer)

struct EngineModeBadge: View {
    enum Style {
        case quant
        case ai(provider: AIProvider, fromCache: Bool)
        case aiReady(provider: AIProvider)
        case aiKeyNeeded
    }

    let style: Style

    private var descriptor: (icon: String, label: String, color: Color) {
        switch style {
        case .quant:
            return ("cpu", "QUANT · ON-DEVICE", Theme.up)
        case .ai(let provider, let fromCache):
            let suffix = fromCache ? " · CACHED" : ""
            return ("sparkles", "AI · \(provider.shortLabel.uppercased())\(suffix)", Theme.violet)
        case .aiReady(let provider):
            return ("sparkles", "AI · \(provider.shortLabel.uppercased()) · READY", Theme.violet)
        case .aiKeyNeeded:
            return ("key.slash.fill", "AI · KEY NEEDED", Theme.amber)
        }
    }

    var body: some View {
        let info = descriptor
        HStack(spacing: Theme.Spacing.xs) {
            Image(systemName: info.icon)
                .font(.caption2.weight(.bold))
                .accessibilityHidden(true)
            Text(info.label)
                .font(.caption2.weight(.heavy))
                .lineLimit(1)
        }
        .foregroundStyle(info.color)
        .padding(.horizontal, Theme.Spacing.sm)
        .padding(.vertical, Theme.Spacing.xs)
        .background(info.color.opacity(0.16), in: .capsule)
        .accessibilityElement(children: .combine)
    }
}

struct AIModeratorSummaryCard: View {
    let outcome: AICouncilOutcome

    var body: some View {
        SurfaceCard(cornerRadius: Theme.Radius.xl, tint: Theme.violet, padding: Theme.Spacing.lg) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                HStack(alignment: .center, spacing: Theme.Spacing.sm) {
                    Label("AI Moderator", systemImage: "sparkles")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Theme.violet)
                    Spacer(minLength: Theme.Spacing.xs)
                    HStack(spacing: Theme.Spacing.xs) {
                        Image(systemName: outcome.fromCache ? "bolt.fill" : "sparkles")
                            .font(.caption2.weight(.bold))
                            .accessibilityHidden(true)
                        Text(outcome.fromCache ? "Cached" : "Fresh")
                            .font(.caption2.weight(.heavy))
                    }
                    .foregroundStyle(outcome.fromCache ? Theme.cyan : Theme.violet)
                    .padding(.horizontal, Theme.Spacing.sm)
                    .padding(.vertical, Theme.Spacing.xs)
                    .background((outcome.fromCache ? Theme.cyan : Theme.violet).opacity(0.16), in: .capsule)
                }

                Text("\(outcome.provider.title) · \(outcome.model)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                if !outcome.moderatorSynthesis.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(outcome.moderatorSynthesis)
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !outcome.keyRisk.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                        Label("Key Risk", systemImage: "exclamationmark.shield.fill")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Theme.amber)
                        Text(outcome.keyRisk)
                            .font(.caption)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(Theme.Spacing.md)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.amber.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

struct NewsHeadlinesCard: View {
    let headlines: [NewsHeadline]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showAll = false

    private var visibleHeadlines: [NewsHeadline] {
        showAll ? headlines : Array(headlines.prefix(4))
    }

    var body: some View {
        SurfaceCard(cornerRadius: Theme.Radius.xl, padding: Theme.Spacing.lg) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                HStack(spacing: Theme.Spacing.sm) {
                    Image(systemName: "newspaper.fill")
                        .foregroundStyle(Theme.violet)
                        .accessibilityHidden(true)
                    Text("Headlines Reviewed")
                        .font(.subheadline.weight(.bold))
                    Spacer()
                    Text("\(headlines.count)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                    ForEach(visibleHeadlines) { item in
                        headlineRow(item)
                    }
                }

                if headlines.count > 4 {
                    Button {
                        if reduceMotion {
                            showAll.toggle()
                        } else {
                            withAnimation(.snappy(duration: 0.22)) { showAll.toggle() }
                        }
                    } label: {
                        Text(showAll ? "Show fewer headlines" : "Show all \(headlines.count) headlines")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.cyan)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private func headlineRow(_ item: NewsHeadline) -> some View {
        if let rawURL = item.url,
           let url = URL(string: rawURL),
           let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https" {
            Link(destination: url) {
                headlineBody(item, hasLink: true)
            }
            .buttonStyle(.plain)
        } else {
            headlineBody(item, hasLink: false)
        }
    }

    private func headlineBody(_ item: NewsHeadline, hasLink: Bool) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            HStack(alignment: .top, spacing: Theme.Spacing.sm) {
                Text(item.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                Spacer(minLength: Theme.Spacing.xs)
                if hasLink {
                    Image(systemName: "arrow.up.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
            }

            HStack(spacing: Theme.Spacing.sm) {
                Text(item.source)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                if let published = item.publishedAt {
                    Text(published, style: .relative)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                }
                Spacer(minLength: 0)
                if let hint = item.sentimentHint?.trimmingCharacters(in: .whitespacesAndNewlines), !hint.isEmpty {
                    sentimentPill(hint)
                }
            }
        }
        .padding(Theme.Spacing.sm)
        .frame(maxWidth: .infinity, minHeight: hasLink ? 44 : nil, alignment: .leading)
        .background(Theme.surfaceElevated, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func sentimentPill(_ hint: String) -> some View {
        let lower = hint.lowercased()
        let icon: String
        let color: Color
        if lower.contains("bull") || lower.contains("pos") {
            icon = "arrow.up.right"
            color = Theme.up
        } else if lower.contains("bear") || lower.contains("neg") {
            icon = "arrow.down.right"
            color = Theme.down
        } else {
            icon = "arrow.left.arrow.right"
            color = Theme.amber
        }
        return HStack(spacing: 2) {
            Image(systemName: icon)
                .font(.caption2.weight(.bold))
                .accessibilityHidden(true)
            Text(hint.capitalized)
                .font(.caption2.weight(.bold))
        }
        .foregroundStyle(color)
        .padding(.horizontal, Theme.Spacing.sm)
        .padding(.vertical, 2)
        .background(color.opacity(0.16), in: .capsule)
    }
}

struct AlertDispatchStatusRow: View {
    let result: AlertDispatchResult

    private var deliveredChannels: [String] {
        var channels: [String] = []
        if result.localSent { channels.append("Local") }
        if result.telegramMessageId != nil { channels.append("Telegram") }
        return channels
    }

    private var hasVisibleStatus: Bool {
        !deliveredChannels.isEmpty || (result.telegramError?.isEmpty == false)
    }

    var body: some View {
        if hasVisibleStatus {
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                if !deliveredChannels.isEmpty {
                    Label("Alert sent via \(deliveredChannels.joined(separator: " & "))", systemImage: "bell.badge.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.up)
                }
                if let err = result.telegramError, !err.isEmpty {
                    Label("Telegram alert failed: \(err)", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(Theme.amber)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, Theme.Spacing.md)
            .padding(.vertical, Theme.Spacing.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surfaceElevated, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
            .accessibilityElement(children: .combine)
        }
    }
}

#Preview("Council AI Components") {
    let newsVote = ExpertVote(
        expert: .news,
        score: 64,
        confidence: 0.82,
        weight: 1.15,
        reasons: [
            "Spot BTC ETF inflows accelerated for a fourth consecutive session.",
            "Macro liquidity headlines remain constructive ahead of weekly close."
        ],
        metrics: ["Headlines": "2", "Tone": "Bullish"],
        vetoReason: nil,
        isActive: true
    )
    let samplePlan = TradePlan(
        side: .long,
        entry: 94_250,
        stopLoss: 92_400,
        tp1: 97_025,
        tp2: 98_875,
        tp3: 101_650,
        atr: 1_230,
        riskDistancePercent: 1.96,
        riskRewardTP1: 1.5,
        riskRewardTP2: 2.5,
        riskRewardTP3: 4.0,
        spotNote: nil
    )
    let sampleSignal = CouncilSignal(
        id: UUID(),
        symbol: "BTCUSDT",
        market: .futures,
        timeframe: .h1,
        timestamp: Date(),
        mode: .ai,
        side: .long,
        proposedSide: .long,
        rawScore: 58,
        confidence: 76,
        votes: [newsVote],
        htfConfirmations: [
            HTFAlignment(timeframe: .h4, bias: .long, trendScore: 62, adx: 29, supertrendBullish: true, summary: "Uptrend"),
            HTFAlignment(timeframe: .d1, bias: .long, trendScore: 54, adx: 26, supertrendBullish: true, summary: "Uptrend")
        ],
        tradePlan: samplePlan,
        vetoReasons: [],
        isVetoed: false,
        summary: "AI Council consensus bullish across trend, momentum, and news catalysts."
    )
    let sampleOutcome = AICouncilOutcome(
        signal: sampleSignal,
        moderatorSynthesis: "Trend and momentum structure align with fresh ETF inflow headlines. Pullbacks into the 94.2k demand shelf offer clean 1.5R–4.0R upside with Risk Manager sign-off.",
        keyRisk: "Funding has ticked slightly positive; a sudden sweep below 92.4k invalidates the breakout.",
        headlines: [
            NewsHeadline(
                id: "h1",
                title: "Spot Bitcoin ETFs record $410M net inflows as institutional demand climbs",
                source: "CoinDesk",
                url: "https://www.coindesk.com",
                publishedAt: Date().addingTimeInterval(-1800),
                currencies: ["BTC"],
                sentimentHint: "bullish"
            ),
            NewsHeadline(
                id: "h2",
                title: "Perpetual funding rates stay balanced despite BTC testing local range highs",
                source: "Cointelegraph",
                url: "https://cointelegraph.com",
                publishedAt: Date().addingTimeInterval(-5400),
                currencies: ["BTC"],
                sentimentHint: "neutral"
            )
        ],
        fromCache: false,
        provider: .gemini,
        model: AIProvider.gemini.defaultModel
    )
    let sampleStat = AdaptiveWeightEngine.AdaptiveResult(
        multiplier: 1.15,
        rawWinRate: 0.64,
        sampleCount: 14,
        wins: 9,
        losses: 5,
        averageR: 0.72
    )
    ScrollView {
        VStack(spacing: Theme.Spacing.md) {
            HStack {
                EngineModeBadge(style: .quant)
                EngineModeBadge(style: .ai(provider: .gemini, fromCache: true))
            }
            AIModeratorSummaryCard(outcome: sampleOutcome)
            NewsHeadlinesCard(headlines: sampleOutcome.headlines)
            AlertDispatchStatusRow(result: AlertDispatchResult(
                localSent: true,
                telegramMessageId: 42,
                localSkippedReason: nil,
                telegramError: nil
            ))
            ExpandableExpertVoteCard(
                expert: .news,
                vote: newsVote,
                stat: sampleStat,
                effectiveWeight: 1.15,
                isOn: .constant(true),
                mode: .ai
            )
        }
        .padding(Theme.Spacing.lg)
    }
    .background(AppBackground())
    .preferredColorScheme(.dark)
}
