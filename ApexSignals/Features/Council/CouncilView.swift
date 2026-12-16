import SwiftUI

/// Council tab. Phase 1 shows the roster and lets you pick mode + experts;
/// the voting engine lands in Phase 2 (Quant) and Phase 3 (AI).
struct CouncilView: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    GlassCard(cornerRadius: 26, padding: 16) {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text("Signal engine").font(.headline)
                                Spacer()
                                PhaseBadge(phase: settings.signalMode == .quant ? 2 : 3)
                            }
                            Picker("Mode", selection: $settings.signalMode) {
                                ForEach(SignalMode.allCases) { Label($0.title, systemImage: $0.icon).tag($0) }
                            }
                            .pickerStyle(.segmented)
                            Text(settings.signalMode.subtitle).font(.caption).foregroundStyle(.secondary)
                        }
                    }

                    ConfidenceGaugePreview()

                    HStack {
                        Text("The experts").font(.headline)
                        Spacer()
                        Text("\(settings.enabledExperts.count)/\(Expert.allCases.count) active")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 4)

                    ForEach(Expert.allCases) { expert in
                        ExpertCard(expert: expert,
                                   isOn: Binding(get: { settings.isEnabled(expert) },
                                                 set: { settings.setExpert(expert, enabled: $0) }),
                                   mode: settings.signalMode)
                    }

                    Text("Each expert scores the market from −100 (strong sell) to +100 (strong buy) and gives its reasons. Votes are weighted by each expert's tracked win rate. The Risk Manager can veto any signal.")
                        .font(.caption).foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                }
                .padding(.horizontal)
                .padding(.bottom, 24)
            }
            .background(AppBackground())
            .navigationTitle("Expert Council")
        }
    }
}

struct ExpertCard: View {
    let expert: Expert
    @Binding var isOn: Bool
    let mode: SignalMode

    private var unavailable: Bool { expert.aiOnly && mode == .quant }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: expert.icon)
                .font(.title3)
                .foregroundStyle(expert.hasVeto ? Theme.amber : Theme.accent)
                .frame(width: 40, height: 40)
                .glassEffect(.regular.tint((expert.hasVeto ? Theme.amber : Theme.accent).opacity(0.3)), in: .circle)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(expert.name).font(.subheadline.weight(.semibold))
                    if expert.hasVeto {
                        Text("VETO").font(.caption2.weight(.heavy)).foregroundStyle(Theme.amber)
                    }
                    if expert.aiOnly {
                        Text("AI").font(.caption2.weight(.heavy)).foregroundStyle(Theme.violet)
                    }
                }
                Text(expert.inputs).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Win rate: tracking starts in Phase 2")
                    .font(.caption2).foregroundStyle(.tertiary)
            }
            Spacer(minLength: 4)
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .tint(Theme.accent)
                .disabled(unavailable)
        }
        .padding(14)
        .opacity(unavailable ? 0.5 : 1)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
    }
}

/// Visual placeholder of the confidence gauge the council will drive.
struct ConfidenceGaugePreview: View {
    var body: some View {
        GlassCard(cornerRadius: 26, padding: 16) {
            HStack(spacing: 18) {
                Gauge(value: 0, in: -100...100) {
                    Text("Consensus")
                } currentValueLabel: {
                    Text("—").font(.title2.weight(.bold))
                }
                .gaugeStyle(.accessoryCircular)
                .tint(Gradient(colors: [Theme.down, Theme.amber, Theme.up]))
                .scaleEffect(1.5)
                .frame(width: 90, height: 90)

                VStack(alignment: .leading, spacing: 6) {
                    Text("Council consensus").font(.headline)
                    Text("Open any chart in Phase 2 to see each expert's vote, the weighted consensus, and entry / stop-loss / take-profit levels.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}
