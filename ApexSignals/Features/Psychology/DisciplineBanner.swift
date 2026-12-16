import SwiftUI

/// Content-Layer Discipline Guard status banner displaying active lock countdowns or behavioral warnings.
/// Renders `EmptyView()` when `status == .clear` so normal trading views stay uncluttered.
struct DisciplineBanner: View {
    let status: GuardStatus
    var compact: Bool = false
    var onLockExpired: (() -> Void)? = nil
    var onOpenSettings: (() -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            switch status {
            case .clear:
                EmptyView()
            case .locked(let reason, let unlocksAt):
                lockedCard(reason: reason, unlocksAt: unlocksAt)
            case .warning(let reasons):
                warningCard(reasons: reasons)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: status)
    }

    private func lockedCard(reason: String, unlocksAt: Date?) -> some View {
        SurfaceCard(
            cornerRadius: compact ? Theme.Radius.lg : Theme.Radius.xl,
            tint: Theme.down,
            padding: compact ? Theme.Spacing.sm : Theme.Spacing.md
        ) {
            VStack(alignment: .leading, spacing: compact ? Theme.Spacing.xs : Theme.Spacing.sm) {
                HStack(alignment: .center, spacing: Theme.Spacing.sm) {
                    Image(systemName: "lock.shield.fill")
                        .font(compact ? .caption.weight(.bold) : .subheadline.weight(.bold))
                        .foregroundStyle(Theme.down)
                        .accessibilityHidden(true)

                    Text("Discipline Lock")
                        .font(compact ? .caption.weight(.bold) : .subheadline.weight(.bold))
                        .foregroundStyle(Theme.down)

                    Spacer(minLength: Theme.Spacing.xs)

                    if let unlocksAt {
                        DisciplineCountdownPill(unlocksAt: unlocksAt, onExpired: onLockExpired)
                    } else {
                        statusTag(label: "LOCKED", icon: "hand.raised.fill", color: Theme.down)
                    }
                }

                Text(reason)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .lineLimit(compact ? 2 : nil)
                    .fixedSize(horizontal: false, vertical: true)

                if !compact {
                    HStack(alignment: .center, spacing: Theme.Spacing.sm) {
                        Text("New paper and auto trade entries are paused until unlock.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        Spacer(minLength: Theme.Spacing.xs)

                        if let onOpenSettings {
                            Button(action: onOpenSettings) {
                                Text("Rules")
                                    .font(.caption.weight(.semibold))
                                    .frame(minWidth: 44, minHeight: 44)
                            }
                            .buttonStyle(.glass)
                            .accessibilityLabel("Open Discipline Guard rules")
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: onOpenSettings == nil || compact ? .combine : .contain)
        .accessibilityLabel(lockedAccessibilitySummary(reason: reason, unlocksAt: unlocksAt))
    }

    private func warningCard(reasons: [String]) -> some View {
        SurfaceCard(
            cornerRadius: compact ? Theme.Radius.lg : Theme.Radius.xl,
            tint: Theme.amber,
            padding: compact ? Theme.Spacing.sm : Theme.Spacing.md
        ) {
            VStack(alignment: .leading, spacing: compact ? Theme.Spacing.xs : Theme.Spacing.sm) {
                HStack(alignment: .center, spacing: Theme.Spacing.sm) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(compact ? .caption.weight(.bold) : .subheadline.weight(.bold))
                        .foregroundStyle(Theme.amber)
                        .accessibilityHidden(true)

                    Text("Discipline Warning")
                        .font(compact ? .caption.weight(.bold) : .subheadline.weight(.bold))
                        .foregroundStyle(Theme.amber)

                    Spacer(minLength: Theme.Spacing.xs)

                    statusTag(label: "CAUTION", icon: "exclamationmark.shield.fill", color: Theme.amber)
                }

                if compact {
                    Text(reasons.joined(separator: " • "))
                        .font(.caption)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                        ForEach(Array(reasons.enumerated()), id: \.offset) { _, item in
                            HStack(alignment: .top, spacing: Theme.Spacing.sm) {
                                Text("•")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(Theme.amber)
                                    .accessibilityHidden(true)
                                Text(item)
                                    .font(.caption)
                                    .foregroundStyle(.primary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }

                    if let onOpenSettings {
                        HStack {
                            Text("Review your pace before placing the next trade.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: Theme.Spacing.xs)
                            Button(action: onOpenSettings) {
                                Text("Rules")
                                    .font(.caption.weight(.semibold))
                                    .frame(minWidth: 44, minHeight: 44)
                            }
                            .buttonStyle(.glass)
                            .accessibilityLabel("Open Discipline Guard rules")
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: onOpenSettings == nil || compact ? .combine : .contain)
        .accessibilityLabel("Discipline Warning. \(reasons.joined(separator: ". "))")
    }

    private func statusTag(label: String, icon: String, color: Color) -> some View {
        HStack(spacing: Theme.Spacing.xs) {
            Image(systemName: icon)
                .font(.caption2.weight(.bold))
                .accessibilityHidden(true)
            Text(label)
                .font(.caption2.weight(.heavy))
        }
        .foregroundStyle(color)
        .padding(.horizontal, Theme.Spacing.sm)
        .padding(.vertical, Theme.Spacing.xs)
        .background(color.opacity(0.16), in: .capsule)
    }

    private func lockedAccessibilitySummary(reason: String, unlocksAt: Date?) -> String {
        if let unlocksAt {
            let formatted = unlocksAt.formatted(date: .omitted, time: .shortened)
            return "Discipline Lock active. \(reason). Unlocks at \(formatted)."
        }
        return "Discipline Lock active. \(reason)."
    }
}

/// Reusable leaf countdown pill scoped tightly to a single 1Hz `TimelineView` so parent screens
/// never re-render every second. Automatically notifies `onExpired` shortly after `unlocksAt`.
struct DisciplineCountdownPill: View {
    let unlocksAt: Date
    var onExpired: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: Theme.Spacing.xs) {
            Image(systemName: "clock.fill")
                .font(.caption2.weight(.bold))
                .accessibilityHidden(true)
            TimelineView(.periodic(from: .now, by: 1.0)) { context in
                Text(Self.formatRemaining(unlocksAt.timeIntervalSince(context.date)))
                    .font(.caption.weight(.bold))
                    .monospacedDigit()
            }
        }
        .foregroundStyle(Theme.down)
        .padding(.horizontal, Theme.Spacing.sm)
        .padding(.vertical, Theme.Spacing.xs)
        .background(Theme.down.opacity(0.16), in: .capsule)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Unlocks at \(unlocksAt.formatted(date: .omitted, time: .shortened))")
        .task(id: unlocksAt) {
            let remaining = unlocksAt.timeIntervalSinceNow
            if remaining > 0 {
                let delay = min(remaining + 0.25, 86_400 * 7)
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            guard !Task.isCancelled else { return }
            onExpired?()
        }
    }

    static func formatRemaining(_ interval: TimeInterval) -> String {
        let totalSeconds = max(0, Int(ceil(interval)))
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            return String(format: "%dh %02dm %02ds", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }
}

#Preview("Discipline Banner – States") {
    ScrollView {
        VStack(spacing: Theme.Spacing.md) {
            DisciplineBanner(
                status: .locked(
                    reason: "Tilt cooldown active after 3 consecutive losses (60m)",
                    unlocksAt: Date().addingTimeInterval(42 * 60 + 18)
                ),
                compact: false,
                onOpenSettings: {}
            )

            DisciplineBanner(
                status: .locked(
                    reason: "Daily loss limit reached (3.42% >= 3.00%)",
                    unlocksAt: Date().addingTimeInterval(6 * 3600 + 14 * 60)
                ),
                compact: true
            )

            DisciplineBanner(
                status: .warning(reasons: [
                    "Overtrade warning: 3 trades opened in the last 60m (limit 3)"
                ]),
                compact: false,
                onOpenSettings: {}
            )

            DisciplineBanner(status: .clear)
        }
        .padding(Theme.Spacing.lg)
    }
    .background(AppBackground())
    .preferredColorScheme(.dark)
}
