import SwiftUI

/// Unambiguous Content-Layer capsule badge distinguishing Paper, Testnet, and Live execution environments.
/// Always pairs an SF Symbol, uppercase label (`PAPER` / `TESTNET` / `LIVE`), and semantic tint color
/// (never color-only, never `.glassEffect()`).
struct ExecutionModeBadge: View {
    let environment: TradingEnvironment
    let mode: ExecutionMode?
    let isPaused: Bool
    let compact: Bool

    init(environment: TradingEnvironment, compact: Bool = false) {
        self.environment = environment
        self.mode = nil
        self.isPaused = false
        self.compact = compact
    }

    init(mode: ExecutionMode, isPaused: Bool = false, compact: Bool = false) {
        self.environment = mode.environment
        self.mode = mode
        self.isPaused = isPaused
        self.compact = compact
    }

    private var accentColor: Color {
        switch environment {
        case .paper: return Theme.cyan
        case .testnet: return Theme.amber
        case .live: return Theme.down
        }
    }

    private var iconName: String {
        switch environment {
        case .paper: return "doc.text.fill"
        case .testnet: return "flask.fill"
        case .live: return "bolt.shield.fill"
        }
    }

    private var qualifier: String? {
        guard !compact, let mode else { return nil }
        if mode.isFullAuto {
            return isPaused ? "PAUSED" : "AUTO"
        }
        if mode.isSemiAuto {
            return "SEMI"
        }
        return nil
    }

    private var displayLabel: String {
        if let qualifier {
            return "\(environment.badgeText) · \(qualifier)"
        }
        return environment.badgeText
    }

    private var accessibilityText: String {
        guard let mode else {
            return "\(environment.displayName) trading environment"
        }
        if mode.isFullAuto && isPaused {
            return "\(mode.displayName), paused"
        }
        return mode.displayName
    }

    var body: some View {
        HStack(spacing: Theme.Spacing.xs) {
            Image(systemName: iconName)
                .font(.caption2.weight(.bold))
                .accessibilityHidden(true)

            Text(displayLabel)
                .font(compact ? .caption2.weight(.heavy) : .caption.weight(.heavy))
                .lineLimit(1)
        }
        .foregroundStyle(accentColor)
        .padding(.horizontal, compact ? Theme.Spacing.sm : Theme.Spacing.md)
        .padding(.vertical, Theme.Spacing.xs)
        .background(accentColor.opacity(0.16), in: .capsule)
        .overlay(
            Capsule()
                .strokeBorder(accentColor.opacity(0.32), lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }
}

#Preview("Execution Mode Badges") {
    VStack(alignment: .leading, spacing: Theme.Spacing.md) {
        HStack(spacing: Theme.Spacing.sm) {
            ExecutionModeBadge(environment: .paper, compact: true)
            ExecutionModeBadge(environment: .testnet, compact: true)
            ExecutionModeBadge(environment: .live, compact: true)
        }
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            ExecutionModeBadge(mode: .paper)
            ExecutionModeBadge(mode: .testnetSemiAuto)
            ExecutionModeBadge(mode: .testnetFullAuto)
            ExecutionModeBadge(mode: .liveSemiAuto)
            ExecutionModeBadge(mode: .liveGuardedFullAuto)
            ExecutionModeBadge(mode: .liveGuardedFullAuto, isPaused: true)
        }
    }
    .padding(Theme.Spacing.lg)
    .background(AppBackground())
    .preferredColorScheme(.dark)
}
