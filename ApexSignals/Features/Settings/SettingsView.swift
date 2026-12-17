import SwiftUI

struct SettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(MarketDataService.self) private var market
    @Environment(PortfolioStore.self) private var portfolio
    @Environment(AlertService.self) private var alerts
    @Environment(PsychologyStore.self) private var psychology
    @Environment(TradingCoordinator.self) private var trading

    private let balanceChoices: [Double] = [1_000, 5_000, 10_000, 25_000, 100_000]

    private var alertsSummary: String {
        let pct = Int(settings.alertMinConfidence.rounded())
        switch (settings.localAlertsEnabled, settings.telegramAlertsEnabled) {
        case (true, true): return "Local & Telegram · ≥\(pct)%"
        case (true, false): return "Local · ≥\(pct)%"
        case (false, true): return "Telegram · ≥\(pct)%"
        case (false, false): return "Off"
        }
    }

    private var disciplineStatusDescriptor: (text: String, icon: String, color: Color) {
        guard psychology.config.isEnabled else {
            return ("Off", "shield.slash", .secondary)
        }
        switch psychology.disciplineSnapshot.status {
        case .locked:
            return ("Locked", "lock.shield.fill", Theme.down)
        case .warning:
            return ("Warning", "exclamationmark.triangle.fill", Theme.amber)
        case .clear:
            return ("Active", "checkmark.shield.fill", Theme.up)
        }
    }

    var body: some View {
        let _ = settings.credentialsVersion
        NavigationStack {
            Form {
                experienceSection
                appearanceSection
                signalEngineSection
                if !settings.isSimple || settings.signalMode == .ai {
                    aiSection
                }
                alertsSection
                disciplineSection
                paperTradingSection
                if !settings.isSimple {
                    autoTradingSection
                    marketDataSection
                    chartSection
                }
                aboutSection
            }
            .scrollContentBackground(.hidden)
            .background(AppBackground())
            .navigationTitle("Settings")
            .task {
                await alerts.refreshAuthorizationStatus()
                _ = psychology.refreshCombinedDiscipline(portfolio: portfolio, trading: trading)
            }
        }
    }

    // MARK: - Sections

    @ViewBuilder
    private var experienceSection: some View {
        @Bindable var settings = settings
        Section {
            Picker("Experience", selection: $settings.experience) {
                ForEach(ExperienceLevel.allCases) { level in
                    Label(level.title, systemImage: level.icon).tag(level)
                }
            }
            .pickerStyle(.segmented)
        } header: {
            Text("Experience")
        } footer: {
            Text(settings.experience.subtitle)
        }
    }

    @ViewBuilder
    private var appearanceSection: some View {
        @Bindable var settings = settings
        Section {
            Picker("Theme", selection: $settings.theme) {
                ForEach(AppTheme.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            Toggle("Haptics", isOn: $settings.haptics)
        } header: {
            Text("Appearance")
        } footer: {
            Text("Dark is true black for OLED screens. System follows your iPhone setting.")
        }
    }

    @ViewBuilder
    private var signalEngineSection: some View {
        @Bindable var settings = settings
        Section {
            Picker("Signals from", selection: $settings.signalMode) {
                ForEach(SignalMode.allCases) { Label($0.title, systemImage: $0.icon).tag($0) }
            }
            if !settings.isSimple {
                NavigationLink {
                    ExpertsSettingsView()
                } label: {
                    LabeledContent("Experts & Weights") {
                        Text("\(settings.enabledExperts.count) of \(Expert.allCases.count)")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                Toggle("Adaptive weights (last 50)", isOn: $settings.useAdaptiveWeights)
            }
        } header: {
            Text("Signals")
        } footer: {
            Text(settings.signalMode.subtitle)
        }
    }

    @ViewBuilder
    private var aiSection: some View {
        let hasActiveAIKey = alerts.secretStore.has(settings.aiProvider.keychainAccount)
        Section {
            NavigationLink {
                AIProvidersView()
            } label: {
                LabeledContent("Provider") {
                    HStack(spacing: Theme.Spacing.xs) {
                        Text(settings.aiProvider.title)
                        Image(systemName: hasActiveAIKey ? "checkmark.seal.fill" : "key.slash")
                            .font(.caption)
                            .foregroundStyle(hasActiveAIKey ? Theme.up : Theme.amber)
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("AI Provider, \(settings.aiProvider.title), \(hasActiveAIKey ? "API key stored" : "API key missing")")
            }
        } header: {
            Text("AI Council")
        } footer: {
            Text("The AI Council only runs when you tap “Ask the Council”, which keeps API costs low. Keys are stored in the iOS Keychain.")
        }
    }

    @ViewBuilder
    private var alertsSection: some View {
        Section {
            NavigationLink {
                AlertsSettingsView()
            } label: {
                LabeledContent("Signal alerts") {
                    Text(alertsSummary)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Alerts")
        } footer: {
            Text("Get notified on this iPhone or via Telegram when a strong signal appears.")
        }
    }

    @ViewBuilder
    private var disciplineSection: some View {
        let guardInfo = disciplineStatusDescriptor
        Section {
            NavigationLink {
                DisciplineSettingsView()
            } label: {
                LabeledContent(settings.isSimple ? "Protect me from overtrading" : "Discipline rules") {
                    HStack(spacing: Theme.Spacing.xs) {
                        Image(systemName: guardInfo.icon)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(guardInfo.color)
                            .accessibilityHidden(true)
                        Text(guardInfo.text)
                            .foregroundStyle(guardInfo.color)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Discipline rules, status \(guardInfo.text)")
            }
        } header: {
            Text("Discipline Guard")
        } footer: {
            Text("Daily loss limits and a cool-down after losing streaks help you stay calm and avoid revenge trading.")
        }
    }

    @ViewBuilder
    private var paperTradingSection: some View {
        @Bindable var settings = settings
        Section {
            Toggle("Practice trade signals automatically", isOn: $settings.autoPaperTrade)
            if !settings.isSimple {
                Stepper(value: $settings.paperRiskPercent, in: 0.5...5.0, step: 0.5) {
                    LabeledContent("Risk per trade") {
                        Text(String(format: "%.1f%%", settings.paperRiskPercent))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                Picker("Starting balance", selection: $settings.paperStartingBalance) {
                    ForEach(balanceChoices, id: \.self) { val in
                        Text("$" + Format.compact(val))
                            .monospacedDigit()
                            .tag(val)
                    }
                }
                .onChange(of: settings.paperStartingBalance) { _, _ in
                    portfolio.recomputeStats()
                }
            }
        } header: {
            Text(settings.isSimple ? "Practice trading" : "Paper Trading")
        } footer: {
            Text(settings.isSimple
                 ? "Practice trades use virtual money so you can learn risk-free."
                 : "Paper trades size positions by fixed % risk (capped at 5× equity) and bank 40%/35%/25% at TP1/TP2/TP3 with breakeven trailing stops.")
        }
    }

    @ViewBuilder
    private var autoTradingSection: some View {
        let exchange = trading.selectedExchange
        let hasAnyExchangeKey = trading.hasCredentials(exchange: exchange, environment: .testnet)
            || trading.hasCredentials(exchange: exchange, environment: .live)
        let activeAuditPassed = trading.permissionReport(exchange: exchange, environment: .live)?.passedSafetyCheck == true
            || trading.permissionReport(exchange: exchange, environment: .testnet)?.passedSafetyCheck == true
        Section {
            NavigationLink {
                AutoTradingSettingsView()
            } label: {
                LabeledContent("Execution Mode") {
                    ExecutionModeBadge(
                        mode: trading.executionMode,
                        isPaused: trading.isEmergencyPaused,
                        compact: true
                    )
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Execution Mode, \(trading.executionMode.displayName)")
            }

            NavigationLink {
                ExchangeKeysView()
            } label: {
                LabeledContent("Exchange API Keys") {
                    HStack(spacing: Theme.Spacing.xs) {
                        Text(exchange.displayName)
                            .foregroundStyle(.secondary)
                        Image(systemName: activeAuditPassed ? "checkmark.shield.fill" : (hasAnyExchangeKey ? "key.fill" : "key.slash"))
                            .font(.caption.weight(.bold))
                            .foregroundStyle(activeAuditPassed ? Theme.up : (hasAnyExchangeKey ? Theme.cyan : Theme.amber))
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Exchange API Keys, \(exchange.displayName), \(activeAuditPassed ? "verified" : (hasAnyExchangeKey ? "stored" : "not configured"))")
            }
        } header: {
            Text("Auto-Trading")
        } footer: {
            Text("Defaults to Paper mode on every cold launch. Requires withdrawal-disabled trade-only keys, Testnet validation, and Face ID to unlock Live Semi-Auto or Guarded Full-Auto.")
        }
    }

    @ViewBuilder
    private var marketDataSection: some View {
        @Bindable var settings = settings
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
    }

    @ViewBuilder
    private var chartSection: some View {
        @Bindable var settings = settings
        Section("Chart") {
            Picker("Engine", selection: $settings.chartEngine) {
                ForEach(ChartEngine.allCases) { Label($0.title, systemImage: $0.icon).tag($0) }
            }
            Toggle("Signal lines (Entry / SL / TP)", isOn: $settings.showSignalOverlay)
            Toggle("EMA 20 / 50 / 200", isOn: $settings.showEMA)
            Toggle("Volume", isOn: $settings.showVolume)
        }
    }

    @ViewBuilder
    private var aboutSection: some View {
        Section("About") {
            LabeledContent("Version") {
                Text(Bundle.main.appVersion)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            NavigationLink("Risk disclaimer") { DisclaimerView() }
            Link(destination: URL(string: "https://www.tradingview.com/lightweight-charts/")!) {
                LabeledContent("Charts", value: "TradingView Lightweight Charts™")
            }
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
                            .accessibilityLabel("\(expert.name) manual weight")
                            .accessibilityValue(String(format: "%.1f times", settings.manualWeight(for: expert)))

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

    var body: some View {
        @Bindable var settings = settings
        let _ = settings.credentialsVersion

        Form {
            Section("Active provider") {
                Picker("Provider", selection: $settings.aiProvider) {
                    ForEach(AIProvider.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }

            ForEach(AIProvider.allCases) { provider in
                AIProviderConfigSection(provider: provider)
            }

            CryptoPanicTokenSection()
        }
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(AppBackground())
        .navigationTitle("AI Providers")
    }
}

private struct AIProviderConfigSection: View {
    let provider: AIProvider

    @Environment(AppSettings.self) private var settings
    @Environment(AlertService.self) private var alerts
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var keyText: String = ""
    @State private var savedKeySnapshot: String = ""
    @State private var saveError: String? = nil
    @State private var saveSuccess: Bool = false
    @State private var showDeleteConfirmation: Bool = false
    @State private var didLoad: Bool = false

    private var modelBinding: Binding<String> {
        Binding(
            get: { settings.model(for: provider) },
            set: { settings.setModel($0, for: provider) }
        )
    }

    var body: some View {
        let _ = settings.credentialsVersion
        let isStored = alerts.secretStore.has(provider.keychainAccount)
        let isActive = settings.aiProvider == provider

        Section {
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Text("API Key")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                SecureField(provider.keyHint, text: $keyText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textContentType(.password)
                    .submitLabel(.done)
                    .font(.body.monospaced())
                    .accessibilityLabel("\(provider.title) API Key")
            }

            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Text("Model")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                TextField(provider.defaultModel, text: modelBinding)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .font(.body.monospaced())
                    .onSubmit { normalizeModel() }
                    .accessibilityLabel("\(provider.title) Model")
            }

            HStack(spacing: Theme.Spacing.md) {
                if isActive {
                    saveButton
                        .buttonStyle(.glassProminent)
                } else {
                    saveButton
                        .buttonStyle(.glass)
                }

                Spacer()

                if isStored {
                    Label(saveSuccess ? "Saved" : "Key stored", systemImage: "checkmark.seal.fill")
                        .font(.caption)
                        .foregroundStyle(Theme.up)

                    Button(role: .destructive) {
                        showDeleteConfirmation = true
                    } label: {
                        Image(systemName: "trash")
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Delete \(provider.title) API key")
                }
            }

            if let saveError {
                Label(saveError, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(Theme.down)
            }
        } header: {
            HStack {
                Text(provider.title)
                if isActive {
                    Text("ACTIVE")
                        .font(.caption2.weight(.heavy))
                        .foregroundStyle(Theme.accent)
                }
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: saveError)
        .onAppear {
            guard !didLoad else { return }
            let stored = alerts.secretStore.get(provider.keychainAccount) ?? ""
            keyText = stored
            savedKeySnapshot = stored.trimmingCharacters(in: .whitespacesAndNewlines)
            didLoad = true
        }
        .onChange(of: keyText) { _, newValue in
            if newValue.trimmingCharacters(in: .whitespacesAndNewlines) != savedKeySnapshot {
                saveSuccess = false
            }
        }
        .onDisappear {
            normalizeModel()
        }
        .confirmationDialog("Delete \(provider.title) API key?", isPresented: $showDeleteConfirmation, titleVisibility: .visible) {
            Button("Delete Key", role: .destructive) {
                alerts.secretStore.delete(provider.keychainAccount)
                keyText = ""
                savedKeySnapshot = ""
                saveSuccess = false
                saveError = nil
                settings.bumpCredentialsVersion()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes your \(provider.title) API key from the iOS Keychain.")
        }
    }

    private var saveButton: some View {
        Button {
            saveKey()
        } label: {
            Text("Save Key")
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: 44)
        }
    }

    private func normalizeModel() {
        let trimmed = settings.model(for: provider).trimmingCharacters(in: .whitespacesAndNewlines)
        settings.setModel(trimmed.isEmpty ? provider.defaultModel : trimmed, for: provider)
    }

    private func saveKey() {
        let trimmed = keyText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            saveSuccess = false
            saveError = "Enter a \(provider.title) API key before saving."
            return
        }
        normalizeModel()
        if alerts.secretStore.set(trimmed, for: provider.keychainAccount) {
            keyText = trimmed
            savedKeySnapshot = trimmed
            saveError = nil
            saveSuccess = true
            settings.bumpCredentialsVersion()
        } else {
            saveSuccess = false
            saveError = "Could not save \(provider.title) key to the iOS Keychain."
        }
    }
}

private struct CryptoPanicTokenSection: View {
    @Environment(AppSettings.self) private var settings
    @Environment(AlertService.self) private var alerts
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var tokenText: String = ""
    @State private var savedTokenSnapshot: String = ""
    @State private var saveError: String? = nil
    @State private var saveSuccess: Bool = false
    @State private var showDeleteConfirmation: Bool = false
    @State private var didLoad: Bool = false

    var body: some View {
        let _ = settings.credentialsVersion
        let isStored = alerts.secretStore.has(Keychain.Account.cryptoPanicToken)

        Section {
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Text("CryptoPanic API Token")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                SecureField("Optional auth token", text: $tokenText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textContentType(.password)
                    .submitLabel(.done)
                    .font(.body.monospaced())
                    .accessibilityLabel("CryptoPanic API Token")
            }

            HStack(spacing: Theme.Spacing.md) {
                Button {
                    saveToken()
                } label: {
                    Text("Save Token")
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 44)
                }
                .buttonStyle(.glass)

                Spacer()

                if isStored {
                    Label(saveSuccess ? "Saved" : "Token stored", systemImage: "checkmark.seal.fill")
                        .font(.caption)
                        .foregroundStyle(Theme.up)

                    Button(role: .destructive) {
                        showDeleteConfirmation = true
                    } label: {
                        Image(systemName: "trash")
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Delete CryptoPanic API token")
                }
            }

            if let saveError {
                Label(saveError, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(Theme.down)
            }
        } header: {
            Text("Crypto News (Optional)")
        } footer: {
            Text("Used by the News expert in AI Council mode. If left blank or unavailable, Apex automatically falls back to CoinDesk and Cointelegraph RSS feeds.")
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: saveError)
        .onAppear {
            guard !didLoad else { return }
            let stored = alerts.secretStore.get(Keychain.Account.cryptoPanicToken) ?? ""
            tokenText = stored
            savedTokenSnapshot = stored.trimmingCharacters(in: .whitespacesAndNewlines)
            didLoad = true
        }
        .onChange(of: tokenText) { _, newValue in
            if newValue.trimmingCharacters(in: .whitespacesAndNewlines) != savedTokenSnapshot {
                saveSuccess = false
            }
        }
        .confirmationDialog("Delete CryptoPanic API token?", isPresented: $showDeleteConfirmation, titleVisibility: .visible) {
            Button("Delete Token", role: .destructive) {
                alerts.secretStore.delete(Keychain.Account.cryptoPanicToken)
                tokenText = ""
                savedTokenSnapshot = ""
                saveSuccess = false
                saveError = nil
                settings.bumpCredentialsVersion()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes your CryptoPanic API token from the iOS Keychain.")
        }
    }

    private func saveToken() {
        let trimmed = tokenText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            saveSuccess = false
            saveError = "Enter a CryptoPanic API token before saving."
            return
        }
        if alerts.secretStore.set(trimmed, for: Keychain.Account.cryptoPanicToken) {
            tokenText = trimmed
            savedTokenSnapshot = trimmed
            saveError = nil
            saveSuccess = true
            settings.bumpCredentialsVersion()
        } else {
            saveSuccess = false
            saveError = "Could not save CryptoPanic token to the iOS Keychain."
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

#Preview("Settings") {
    let ud = UserDefaults(suiteName: "preview.settings") ?? .standard
    let settings = AppSettings(defaults: ud)
    let market = MarketDataService(settings: settings)
    let portfolio = PortfolioStore(settings: settings)
    let previewStore = InMemorySecretStore(initial: [
        AIProvider.gemini.keychainAccount: "AIza-preview-key"
    ])
    let alerts = AlertService(settings: settings, secretStore: previewStore)
    let psychology = PsychologyStore(settings: settings, secretStore: previewStore, defaults: ud)
    let trading = TradingCoordinator(settings: settings, secretStore: previewStore, defaults: ud)
    SettingsView()
        .environment(settings)
        .environment(market)
        .environment(portfolio)
        .environment(alerts)
        .environment(psychology)
        .environment(trading)
        .preferredColorScheme(.dark)
}

#Preview("AI Providers") {
    let settings = AppSettings(defaults: UserDefaults(suiteName: "preview.aiproviders") ?? .standard)
    let previewStore = InMemorySecretStore(initial: [
        AIProvider.gemini.keychainAccount: "AIza-preview-key"
    ])
    let alerts = AlertService(settings: settings, secretStore: previewStore)
    NavigationStack {
        AIProvidersView()
    }
    .environment(settings)
    .environment(alerts)
    .preferredColorScheme(.dark)
}
