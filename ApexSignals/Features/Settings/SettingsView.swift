import SwiftUI

struct SettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(MarketDataService.self) private var market
    @Environment(PortfolioStore.self) private var portfolio

    private let balanceChoices: [Double] = [1_000, 5_000, 10_000, 25_000, 100_000]

    var body: some View {
        @Bindable var settings = settings
        NavigationStack {
            Form {
                Section {
                    Picker("Mode", selection: $settings.signalMode) {
                        ForEach(SignalMode.allCases) { Label($0.title, systemImage: $0.icon).tag($0) }
                    }
                    NavigationLink {
                        ExpertsSettingsView()
                    } label: {
                        LabeledContent("Experts & Weights", value: "\(settings.enabledExperts.count) of \(Expert.allCases.count)")
                    }
                    Toggle("Adaptive weights (last 50)", isOn: $settings.useAdaptiveWeights)
                } header: {
                    Text("Signal engine")
                } footer: {
                    Text(settings.signalMode.subtitle)
                }

                Section {
                    NavigationLink {
                        AIProvidersView()
                    } label: {
                        LabeledContent("Provider", value: settings.aiProvider.title)
                    }
                } header: {
                    Text("AI Council")
                } footer: {
                    Text("The AI Council only runs when you tap “Ask the Council”, which keeps API costs low. Keys are stored in the iOS Keychain.")
                }

                Section {
                    Picker("Primary exchange", selection: $settings.primaryExchange) {
                        ForEach(ExchangeID.selectable) { Text($0.displayName).tag($0) }
                    }
                    Toggle("Automatic fallback", isOn: $settings.autoFallback)
                    Picker("Market", selection: $settings.marketType) {
                        ForEach(MarketType.allCases) { Text($0.label).tag($0) }
                    }
                    Picker("Default timeframe", selection: $settings.defaultTimeframe) {
                        ForEach(Timeframe.chartChoices) { Text($0.label).tag($0) }
                    }
                    LabeledContent("Spot source", value: market.source(for: .spot).displayName)
                    LabeledContent("Perp source", value: market.source(for: .futures).displayName)
                } header: {
                    Text("Market data")
                } footer: {
                    Text("If your primary exchange is blocked or down, Apex switches automatically to the other exchange, then to OKX. For Binance spot it also tries Binance's public data mirror. Binance blocks US IP addresses.")
                }

                Section("Chart") {
                    Picker("Engine", selection: $settings.chartEngine) {
                        ForEach(ChartEngine.allCases) { Label($0.title, systemImage: $0.icon).tag($0) }
                    }
                    Toggle("Signal lines (Entry / SL / TP)", isOn: $settings.showSignalOverlay)
                    Toggle("EMA 20 / 50 / 200", isOn: $settings.showEMA)
                    Toggle("Volume", isOn: $settings.showVolume)
                }

                Section("Appearance") {
                    Picker("Theme", selection: $settings.theme) {
                        ForEach(AppTheme.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Toggle("Haptics", isOn: $settings.haptics)
                }

                Section {
                    Toggle("Auto paper trade signals", isOn: $settings.autoPaperTrade)
                    Stepper(value: $settings.paperRiskPercent, in: 0.5...5.0, step: 0.5) {
                        LabeledContent("Risk per trade", value: String(format: "%.1f%%", settings.paperRiskPercent))
                    }
                    Picker("Starting balance", selection: $settings.paperStartingBalance) {
                        ForEach(balanceChoices, id: \.self) { val in
                            Text("$" + Format.compact(val)).tag(val)
                        }
                    }
                    .onChange(of: settings.paperStartingBalance) { _, _ in
                        portfolio.recomputeStats()
                    }
                    Toggle(isOn: $settings.autoTradingEnabled) {
                        HStack {
                            Text("Real auto-trading")
                            PhaseBadge(phase: 5)
                        }
                    }
                    .disabled(true)
                } header: {
                    Text("Trading")
                } footer: {
                    Text("Paper trades size positions by fixed % risk (capped at 5× equity) and bank 40%/35%/25% at TP1/TP2/TP3 with breakeven trailing stops. Real auto-trading arrives in Phase 5.")
                }

                Section("About") {
                    LabeledContent("Version", value: Bundle.main.appVersion)
                    NavigationLink("Risk disclaimer") { DisclaimerView() }
                    Link(destination: URL(string: "https://www.tradingview.com/lightweight-charts/")!) {
                        LabeledContent("Charts", value: "TradingView Lightweight Charts™")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(AppBackground())
            .navigationTitle("Settings")
        }
    }
}

struct ExpertsSettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(PortfolioStore.self) private var portfolio

    var body: some View {
        @Bindable var settings = settings
        let weights = portfolio.effectiveWeights()
        Form {
            Section {
                Toggle("Adaptive weighting (rolling 50)", isOn: $settings.useAdaptiveWeights)
                Button("Reset manual sliders to 1.0×") {
                    settings.resetManualWeights()
                }
                .foregroundStyle(Theme.cyan)
            } footer: {
                Text(settings.useAdaptiveWeights
                     ? "Effective weight = adaptive win-rate multiplier (0.25×–2.0×) × your manual slider."
                     : "Adaptive weighting is off. Council votes use your manual slider multipliers directly.")
            }

            ForEach(Expert.allCases) { expert in
                let stat = AdaptiveWeightEngine.stats(for: expert, samples: portfolio.expertSamples)
                let eff = weights[expert] ?? 1.0
                Section {
                    Toggle(isOn: Binding(get: { settings.isEnabled(expert) },
                                         set: { settings.setExpert(expert, enabled: $0) })) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(expert.name)
                                    if expert.hasVeto {
                                        Text("VETO").font(.caption2.weight(.heavy)).foregroundStyle(Theme.amber)
                                    }
                                    if expert.aiOnly {
                                        Text("AI").font(.caption2.weight(.heavy)).foregroundStyle(Theme.violet)
                                    }
                                }
                                Text(expert.inputs).font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: expert.icon).foregroundStyle(expert.hasVeto ? Theme.amber : Theme.accent)
                        }
                    }
                    .tint(Theme.accent)

                    if !expert.hasVeto {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("Manual multiplier")
                                    .font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                Text(String(format: "%.1f×", settings.manualWeight(for: expert)))
                                    .font(.caption.weight(.bold)).monospacedDigit()
                            }
                            Slider(value: Binding(
                                get: { settings.manualWeight(for: expert) },
                                set: { settings.setManualWeight($0, for: expert) }
                            ), in: 0.0...2.0, step: 0.1)
                            .tint(Theme.accent)

                            HStack {
                                if let wr = stat.rawWinRate {
                                    Text(String(format: "Tracked WR %.0f%% (%d) · Adaptive %.2f×", wr * 100, stat.sampleCount, stat.multiplier))
                                        .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                                } else {
                                    Text("Adaptive 1.00× (no closed signals yet)")
                                        .font(.caption2).foregroundStyle(.tertiary)
                                }
                                Spacer()
                                Text(String(format: "Effective %.2f×", eff))
                                    .font(.caption2.weight(.bold)).foregroundStyle(Theme.cyan).monospacedDigit()
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(AppBackground())
        .navigationTitle("Experts & Weights")
    }
}

struct AIProvidersView: View {
    @Environment(AppSettings.self) private var settings
    @State private var keys: [AIProvider: String] = [:]
    @State private var saved: AIProvider?

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section("Active provider") {
                Picker("Provider", selection: $settings.aiProvider) {
                    ForEach(AIProvider.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            ForEach(AIProvider.allCases) { provider in
                Section {
                    SecureField(provider.keyHint, text: Binding(
                        get: { keys[provider] ?? "" },
                        set: { keys[provider] = $0 }))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.body.monospaced())
                    TextField("Model", text: Binding(
                        get: { settings.model(for: provider) },
                        set: { settings.setModel($0, for: provider) }))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    HStack {
                        Button("Save key") {
                            Keychain.set(keys[provider]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                                         for: provider.keychainAccount)
                            saved = provider
                        }
                        .buttonStyle(.glassProminent)
                        Spacer()
                        if Keychain.has(provider.keychainAccount) {
                            Label(saved == provider ? "Saved" : "Key stored", systemImage: "checkmark.seal.fill")
                                .font(.caption).foregroundStyle(Theme.up)
                            Button(role: .destructive) {
                                Keychain.delete(provider.keychainAccount)
                                keys[provider] = ""
                                saved = nil
                            } label: {
                                Image(systemName: "trash")
                                    .frame(minWidth: 44, minHeight: 44)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Delete \(provider.title) API key")
                        }
                    }
                } header: {
                    Text(provider.title)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(AppBackground())
        .navigationTitle("AI Providers")
        .onAppear {
            for p in AIProvider.allCases { keys[p] = Keychain.get(p.keychainAccount) ?? "" }
        }
    }
}

struct DisclaimerView: View {
    var body: some View {
        ScrollView {
            SurfaceCard {
                VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                    Label("Not financial advice", systemImage: "exclamationmark.shield.fill")
                        .font(.headline).foregroundStyle(Theme.amber)
                    Text("Apex Signals is a decision-support tool. No indicator, expert system, or AI can predict markets reliably. Signals can and will be wrong.")
                    Text("Crypto, and leveraged perpetual futures in particular, can lose you more than you expect, very quickly. Only trade money you can afford to lose. Always use a stop-loss.")
                    Text("Judge each expert by its tracked results (paper trading and backtests), not by its confidence score.")
                }
                .font(.subheadline)
            }
            .padding(Theme.Spacing.lg)
        }
        .background(AppBackground())
        .navigationTitle("Disclaimer")
    }
}

extension Bundle {
    var appVersion: String {
        let v = infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        let b = infoDictionary?["CFBundleVersion"] as? String ?? "0"
        return "\(v) (\(b))"
    }
}
