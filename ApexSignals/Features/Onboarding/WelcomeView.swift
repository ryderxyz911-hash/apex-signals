import SwiftUI

/// First-launch sheet: explains the app in three lines and lets the user pick Simple or Pro.
/// Content layer is solid; the single call-to-action uses a Liquid Glass prominent button.
struct WelcomeView: View {
    @Environment(AppSettings.self) private var settings
    let onFinish: () -> Void

    var body: some View {
        @Bindable var settings = settings
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.xxl) {
                header
                VStack(alignment: .leading, spacing: Theme.Spacing.lg) {
                    WelcomePoint(icon: "chart.line.uptrend.xyaxis", color: Theme.up,
                                 title: "Watch the market",
                                 text: "Live prices for the coins you follow, in one clean list.")
                    WelcomePoint(icon: "bolt.circle.fill", color: Theme.cyan,
                                 title: "Get a clear verdict",
                                 text: "Every coin gets a Buy, Sell or Wait signal with a confidence score.")
                    WelcomePoint(icon: "graduationcap.fill", color: Theme.amber,
                                 title: "Practice risk-free",
                                 text: "Try signals with virtual money before you ever risk a cent.")
                }
                levelPicker(selection: $settings.experience)
                Button {
                    onFinish()
                } label: {
                    Text("Get Started")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.glassProminent)
                .tint(Theme.accent)
                Text("Apex Signals is a research tool, not financial advice. You can change this anytime in Settings.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(Theme.Spacing.xl)
        }
        .background(AppBackground())
        .interactiveDismissDisabled()
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            Image(systemName: "waveform.path.ecg")
                .font(.largeTitle.weight(.bold))
                .foregroundStyle(Theme.accent)
                .accessibilityHidden(true)
            Text("Welcome to Apex Signals")
                .font(.largeTitle.weight(.bold))
            Text("Simple trading signals for crypto.")
                .font(.title3)
                .foregroundStyle(.secondary)
        }
        .padding(.top, Theme.Spacing.xxl)
    }

    private func levelPicker(selection: Binding<ExperienceLevel>) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            Text("How do you want to use it?").font(.headline)
            ForEach(ExperienceLevel.allCases) { level in
                LevelCard(level: level, isSelected: selection.wrappedValue == level) {
                    selection.wrappedValue = level
                }
            }
        }
    }
}

private struct WelcomePoint: View {
    let icon: String
    let color: Color
    let title: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Spacing.lg) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(color)
                .frame(width: 36)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct LevelCard: View {
    let level: ExperienceLevel
    let isSelected: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: Theme.Spacing.md) {
                Image(systemName: level.icon)
                    .font(.title3)
                    .foregroundStyle(isSelected ? Theme.accent : .secondary)
                    .frame(width: 32)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    Text(level.title).font(.headline).foregroundStyle(.primary)
                    Text(level.subtitle).font(.footnote).foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? Theme.accent : .secondary)
                    .accessibilityHidden(true)
            }
            .padding(Theme.Spacing.lg)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.xl, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.xl, style: .continuous)
                    .strokeBorder(isSelected ? Theme.accent : Theme.hairline, lineWidth: isSelected ? 2 : 1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(level.title). \(level.subtitle)")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}

#Preview("Welcome") {
    WelcomeView(onFinish: {})
        .environment(AppSettings(defaults: UserDefaults(suiteName: "welcome-preview") ?? .standard))
        .preferredColorScheme(.dark)
}
