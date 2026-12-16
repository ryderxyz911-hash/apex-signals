import SwiftUI

struct SettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(MarketDataService.self) private var market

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
                        LabeledContent("Experts", value: "\(settings.enabledExperts.count) of \(Expert.allCases.count)")
                    }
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
                    Text("Paper trading arrives in Phase 2. Real trading arrives in Phase 5 with testnet first, Face ID confirmation, trade-only API keys, leverage caps and fixed % risk per trade.")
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

    var body: some View {
        Form {
            Section {
                ForEach(Expert.allCases) { expert in
                    Toggle(isOn: Binding(get: { settings.isEnabled(expert) },
                                         set: { settings.setExpert(expert, enabled: $0) })) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(expert.name)
                                Text(expert.inputs).font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: expert.icon).foregroundStyle(expert.hasVeto ? Theme.amber : Theme.accent)
                        }
                    }
                    .tint(Theme.accent)
                }
            } footer: {
                Text("Turn experts on or off to compare their results. Vote weights adapt automatically to each expert's tracked win rate, and you'll get manual override sliders in Phase 2.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(AppBackground())
        .navigationTitle("Experts")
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
                            } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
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
            GlassCard {
                VStack(alignment: .leading, spacing: 12) {
                    Label("Not financial advice", systemImage: "exclamationmark.shield.fill")
                        .font(.headline).foregroundStyle(Theme.amber)
                    Text("Apex Signals is a decision-support tool. No indicator, expert system, or AI can predict markets reliably. Signals can and will be wrong.")
                    Text("Crypto, and leveraged perpetual futures in particular, can lose you more than you expect, very quickly. Only trade money you can afford to lose. Always use a stop-loss.")
                    Text("Judge each expert by its tracked results (paper trading and backtests, Phase 2+), not by its confidence score.")
                }
                .font(.subheadline)
            }
            .padding()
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
