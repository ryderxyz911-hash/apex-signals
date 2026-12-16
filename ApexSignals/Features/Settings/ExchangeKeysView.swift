import SwiftUI

/// Manages iOS Keychain-stored Binance & Bybit Testnet/Live API keys and runs the mandatory
/// withdrawal-disabled permission audit before unlocking trading.
struct ExchangeKeysView: View {
    private enum KeyField: Hashable {
        case apiKey
        case apiSecret
    }

    @Environment(TradingCoordinator.self) private var trading
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @FocusState private var focusedField: KeyField?

    // Local selection keeps browsing keys non-destructive to active execution mode.
    @State private var selectedExchange: TradingExchange = .binance
    @State private var selectedEnvironment: TradingEnvironment = .testnet
    @State private var binanceTestnetMarket: MarketType = .futures

    @State private var apiKeyText: String = ""
    @State private var apiSecretText: String = ""
    @State private var savedKeySnapshot: String = ""
    @State private var savedSecretSnapshot: String = ""

    @State private var saveError: String? = nil
    @State private var saveSuccess: String? = nil
    @State private var auditError: String? = nil
    @State private var showDeleteConfirm: Bool = false
    @State private var didSeedInitialScope: Bool = false
    @State private var auditFeedbackTrigger: Int = 0

    private var hasUnsavedChanges: Bool {
        apiKeyText.trimmingCharacters(in: .whitespacesAndNewlines) != savedKeySnapshot
            || apiSecretText.trimmingCharacters(in: .whitespacesAndNewlines) != savedSecretSnapshot
    }

    private var scopeKey: String {
        "\(selectedExchange.rawValue).\(selectedEnvironment.rawValue)"
    }

    private var effectiveAuditMarket: MarketType {
        if selectedExchange == .binance && selectedEnvironment == .testnet {
            return binanceTestnetMarket
        }
        return settings.marketType
    }

    var body: some View {
        let _ = settings.credentialsVersion
        let hasStored = trading.hasCredentials(exchange: selectedExchange, environment: selectedEnvironment)
        let masked = trading.maskedAPIKey(exchange: selectedExchange, environment: selectedEnvironment)
        let report = trading.permissionReport(exchange: selectedExchange, environment: selectedEnvironment)

        Form {
            targetScopeSection
            credentialsSection(hasStored: hasStored, maskedKey: masked)
            permissionAuditSection(hasStored: hasStored, report: report)
        }
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(AppBackground())
        .navigationTitle("Exchange Keys")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") {
                    focusedField = nil
                }
                .fontWeight(.semibold)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: saveError)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: saveSuccess)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: trading.isAuditingPermissions)
        .sensoryFeedback(.impact(weight: .light), trigger: auditFeedbackTrigger) { _, _ in settings.haptics }
        .confirmationDialog(
            "Delete \(selectedExchange.displayName) \(selectedEnvironment.displayName) keys?",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("Delete Keys", role: .destructive) {
                deleteStoredCredentials()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes your \(selectedExchange.displayName) \(selectedEnvironment.displayName) API key and secret from the iOS Keychain and invalidates any cached permission audit.")
        }
        .onAppear {
            if !didSeedInitialScope {
                selectedExchange = trading.selectedExchange
                binanceTestnetMarket = settings.marketType
                didSeedInitialScope = true
            }
            loadCredentialsForCurrentScope()
        }
        .onChange(of: scopeKey) { _, _ in
            focusedField = nil
            saveError = nil
            saveSuccess = nil
            auditError = nil
            loadCredentialsForCurrentScope()
        }
        .onChange(of: apiKeyText) { _, newValue in
            if newValue.trimmingCharacters(in: .whitespacesAndNewlines) != savedKeySnapshot {
                saveSuccess = nil
            }
        }
        .onChange(of: apiSecretText) { _, newValue in
            if newValue.trimmingCharacters(in: .whitespacesAndNewlines) != savedSecretSnapshot {
                saveSuccess = nil
            }
        }
    }

    // MARK: - Sections

    private var targetScopeSection: some View {
        Section {
            Picker("Exchange", selection: $selectedExchange) {
                ForEach(TradingExchange.allCases) { exchange in
                    Text(exchange.displayName).tag(exchange)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityLabel("Exchange")

            Picker("Environment", selection: $selectedEnvironment) {
                Text("Testnet").tag(TradingEnvironment.testnet)
                Text("Live").tag(TradingEnvironment.live)
            }
            .pickerStyle(.segmented)
            .accessibilityLabel("Environment")

            if selectedExchange == .binance && selectedEnvironment == .testnet {
                Picker("Binance Testnet Market", selection: $binanceTestnetMarket) {
                    ForEach(MarketType.allCases) { market in
                        Text(market.label).tag(market)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityLabel("Binance Testnet market")
            }
        } header: {
            Text("Target Exchange & Environment")
        } footer: {
            if selectedExchange == .binance && selectedEnvironment == .testnet {
                Text("Binance separates Spot Testnet (testnet.binance.vision) and Futures Testnet (testnet.binancefuture.com) keys. Select the market matching your Testnet key before verifying.")
            } else {
                Text("Viewing or editing keys here does not change your active trading exchange until you update it in Auto-Trading Settings.")
            }
        }
    }

    private func credentialsSection(hasStored: Bool, maskedKey: String?) -> some View {
        let emphasizeSave = !hasStored || hasUnsavedChanges

        return Section {
            if let maskedKey {
                LabeledContent("Stored Key") {
                    HStack(spacing: Theme.Spacing.xs) {
                        Image(systemName: "key.fill")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(Theme.up)
                            .accessibilityHidden(true)
                        Text(maskedKey)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Stored API key \(maskedKey)")
            }

            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Text("API Key")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)

                TextField("Paste \(selectedExchange.displayName) \(selectedEnvironment.displayName) API key", text: $apiKeyText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.next)
                    .focused($focusedField, equals: .apiKey)
                    .onSubmit { focusedField = .apiSecret }
                    .font(.body.monospaced())
                    .accessibilityLabel("\(selectedExchange.displayName) \(selectedEnvironment.displayName) API Key")
            }

            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Text("API Secret")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)

                SecureField("Paste \(selectedExchange.displayName) \(selectedEnvironment.displayName) API secret", text: $apiSecretText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textContentType(.password)
                    .submitLabel(.done)
                    .focused($focusedField, equals: .apiSecret)
                    .onSubmit { focusedField = nil }
                    .font(.body.monospaced())
                    .accessibilityLabel("\(selectedExchange.displayName) \(selectedEnvironment.displayName) API Secret")
            }

            HStack(spacing: Theme.Spacing.md) {
                if emphasizeSave {
                    saveButton
                        .buttonStyle(.glassProminent)
                } else {
                    saveButton
                        .buttonStyle(.glass)
                }

                Spacer()

                if hasStored {
                    Label("Keychain", systemImage: "checkmark.seal.fill")
                        .font(.caption)
                        .foregroundStyle(Theme.up)

                    Button(role: .destructive) {
                        showDeleteConfirm = true
                    } label: {
                        Image(systemName: "trash")
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Delete \(selectedExchange.displayName) \(selectedEnvironment.displayName) keys")
                }
            }

            if let saveError {
                Label(saveError, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(Theme.down)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let saveSuccess {
                Label(saveSuccess, systemImage: "checkmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(Theme.up)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            HStack(spacing: Theme.Spacing.sm) {
                Text("Credentials")
                Spacer()
                ExecutionModeBadge(environment: selectedEnvironment, compact: true)
            }
        } footer: {
            Text("Keys are encrypted in the iOS Keychain (AfterFirstUnlockThisDeviceOnly) and are never written to UserDefaults or logs. Always disable Withdrawals when creating an exchange API key.")
        }
    }

    private var saveButton: some View {
        Button {
            saveEnteredCredentials()
        } label: {
            Text("Save to Keychain")
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: 44)
        }
    }

    private func permissionAuditSection(hasStored: Bool, report: APIKeyPermissionReport?) -> some View {
        let canVerify = hasStored && !hasUnsavedChanges && !trading.isAuditingPermissions
        let emphasizeVerify = hasStored && !hasUnsavedChanges

        return Section {
            PermissionAuditStatusCard(
                exchange: selectedExchange,
                environment: selectedEnvironment,
                hasStored: hasStored,
                hasUnsavedChanges: hasUnsavedChanges,
                isAuditing: trading.isAuditingPermissions,
                emphasizeVerify: emphasizeVerify,
                canVerify: canVerify,
                report: report,
                auditError: auditError,
                onVerify: { runPermissionAudit() }
            )
            .listRowInsets(EdgeInsets(top: Theme.Spacing.xs, leading: 0, bottom: Theme.Spacing.xs, trailing: 0))
            .listRowBackground(Color.clear)
        } header: {
            Text("Withdrawal-Disabled Permission Audit")
        } footer: {
            Text("Apex queries your exchange key restrictions and hard-rejects any key with Withdrawals enabled or read-only permissions.")
        }
    }

    // MARK: - Actions

    private func loadCredentialsForCurrentScope() {
        let keyAccount = Keychain.Account.tradingAPIKey(exchange: selectedExchange, environment: selectedEnvironment)
        let secretAccount = Keychain.Account.tradingAPISecret(exchange: selectedExchange, environment: selectedEnvironment)
        let storedKey = trading.secretStore.get(keyAccount) ?? ""
        let storedSecret = trading.secretStore.get(secretAccount) ?? ""
        apiKeyText = storedKey
        apiSecretText = storedSecret
        savedKeySnapshot = storedKey.trimmingCharacters(in: .whitespacesAndNewlines)
        savedSecretSnapshot = storedSecret.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func saveEnteredCredentials() {
        focusedField = nil
        auditError = nil

        let trimmedKey = apiKeyText.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSecret = apiSecretText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty, !trimmedSecret.isEmpty else {
            saveSuccess = nil
            saveError = "Enter both an API Key and an API Secret before saving."
            return
        }

        trading.saveCredentials(
            apiKey: trimmedKey,
            apiSecret: trimmedSecret,
            exchange: selectedExchange,
            environment: selectedEnvironment
        )

        // Honest read-back verification before displaying any Keychain save confirmation.
        let keyAccount = Keychain.Account.tradingAPIKey(exchange: selectedExchange, environment: selectedEnvironment)
        let secretAccount = Keychain.Account.tradingAPISecret(exchange: selectedExchange, environment: selectedEnvironment)
        let verifiedKey = trading.secretStore.get(keyAccount)
        let verifiedSecret = trading.secretStore.get(secretAccount)

        if verifiedKey == trimmedKey && verifiedSecret == trimmedSecret {
            apiKeyText = trimmedKey
            apiSecretText = trimmedSecret
            savedKeySnapshot = trimmedKey
            savedSecretSnapshot = trimmedSecret
            saveError = nil
            saveSuccess = "Saved to iOS Keychain. Run Verify Permissions next."
        } else {
            saveSuccess = nil
            saveError = "Keychain verification failed: could not confirm credentials were written."
        }
    }

    private func deleteStoredCredentials() {
        focusedField = nil
        auditError = nil
        trading.deleteCredentials(exchange: selectedExchange, environment: selectedEnvironment)

        if !trading.hasCredentials(exchange: selectedExchange, environment: selectedEnvironment) {
            apiKeyText = ""
            apiSecretText = ""
            savedKeySnapshot = ""
            savedSecretSnapshot = ""
            saveError = nil
            saveSuccess = "Removed credentials from iOS Keychain."
        } else {
            saveSuccess = nil
            saveError = "Could not confirm credentials were deleted from the iOS Keychain."
        }
    }

    private func runPermissionAudit() {
        focusedField = nil
        auditError = nil
        let targetExchange = selectedExchange
        let targetEnv = selectedEnvironment
        let market = effectiveAuditMarket
        Task {
            let result = await trading.auditPermissions(
                exchange: targetExchange,
                environment: targetEnv,
                market: market
            )
            auditFeedbackTrigger &+= 1
            if selectedExchange == targetExchange && selectedEnvironment == targetEnv {
                switch result {
                case .success:
                    auditError = nil
                case .failure(let error):
                    auditError = error.localizedDescription
                }
            }
        }
    }
}

// MARK: - Permission Audit Status Card (Content Layer — Solid SurfaceCard)

private struct PermissionAuditStatusCard: View {
    let exchange: TradingExchange
    let environment: TradingEnvironment
    let hasStored: Bool
    let hasUnsavedChanges: Bool
    let isAuditing: Bool
    let emphasizeVerify: Bool
    let canVerify: Bool
    let report: APIKeyPermissionReport?
    let auditError: String?
    let onVerify: () -> Void

    private var statusInfo: (title: String, icon: String, color: Color, tint: Color?) {
        guard let report else {
            return ("Not Audited Yet", "shield.lefthalf.filled", .secondary, nil)
        }
        if report.withdrawalsEnabled {
            return ("REJECTED — Withdrawals Enabled", "xmark.octagon.fill", Theme.down, Theme.down)
        }
        if report.isReadOnly || !report.passedSafetyCheck {
            return ("REJECTED — Read-Only Key", "lock.slash.fill", Theme.down, Theme.down)
        }
        return ("Trade-Only Verified", "checkmark.shield.fill", Theme.up, Theme.up)
    }

    var body: some View {
        let info = statusInfo
        SurfaceCard(cornerRadius: Theme.Radius.xl, tint: info.tint, padding: Theme.Spacing.md) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                HStack(alignment: .center, spacing: Theme.Spacing.sm) {
                    Image(systemName: info.icon)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(info.color)
                        .accessibilityHidden(true)

                    Text(info.title)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(info.color)
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: Theme.Spacing.xs)

                    ExecutionModeBadge(environment: environment, compact: true)
                }

                if let report {
                    VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                        capabilityRow(
                            title: "Withdrawals",
                            value: report.withdrawalsEnabled ? "ENABLED (Blocked)" : "OFF (Safe)",
                            icon: report.withdrawalsEnabled ? "xmark.octagon.fill" : "checkmark.circle.fill",
                            color: report.withdrawalsEnabled ? Theme.down : Theme.up
                        )
                        capabilityRow(
                            title: "Spot Trading",
                            value: report.canTradeSpot ? "Enabled" : "Off",
                            icon: report.canTradeSpot ? "checkmark.circle.fill" : "minus.circle",
                            color: report.canTradeSpot ? Theme.up : .secondary
                        )
                        capabilityRow(
                            title: "Perpetual Futures",
                            value: report.canTradeFutures ? "Enabled" : "Off",
                            icon: report.canTradeFutures ? "checkmark.circle.fill" : "minus.circle",
                            color: report.canTradeFutures ? Theme.up : .secondary
                        )
                        capabilityRow(
                            title: "IP Restriction",
                            value: report.ipRestricted ? "Restricted" : "Unrestricted",
                            icon: report.ipRestricted ? "lock.fill" : "globe",
                            color: report.ipRestricted ? Theme.cyan : .secondary
                        )

                        if !report.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text(report.note)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                } else {
                    Text("Verify your \(exchange.displayName) \(environment.displayName) API key to confirm withdrawals are disabled and trading permissions are active.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let auditError {
                    Label(auditError, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(Theme.down)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if emphasizeVerify {
                    verifyButton
                        .buttonStyle(.glassProminent)
                        .tint(Theme.accent)
                        .disabled(!canVerify)
                } else {
                    verifyButton
                        .buttonStyle(.glass)
                        .disabled(!canVerify)
                }

                if !hasStored {
                    Text("Save your API Key and API Secret above before running permission verification.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else if hasUnsavedChanges {
                    Text("Save your updated credentials above before verifying permissions.")
                        .font(.caption2)
                        .foregroundStyle(Theme.amber)
                }
            }
        }
    }

    private var verifyButton: some View {
        Button(action: onVerify) {
            HStack(spacing: Theme.Spacing.sm) {
                if isAuditing {
                    ProgressView().controlSize(.small)
                    Text("Verifying Permissions…")
                        .font(.subheadline.weight(.bold))
                } else {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.subheadline.weight(.bold))
                    Text("Verify Permissions")
                        .font(.subheadline.weight(.bold))
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44)
        }
    }

    private func capabilityRow(title: String, value: String, icon: String, color: Color) -> some View {
        HStack(spacing: Theme.Spacing.sm) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: Theme.Spacing.xs)
            Image(systemName: icon)
                .font(.caption2.weight(.bold))
                .foregroundStyle(color)
                .accessibilityHidden(true)
            Text(value)
                .font(.caption.weight(.semibold))
                .foregroundStyle(color)
        }
        .accessibilityElement(children: .combine)
    }
}

#Preview("Exchange Keys") {
    let ud = UserDefaults(suiteName: "preview.exchange.keys") ?? .standard
    let settings = AppSettings(defaults: ud)
    let keyStore = InMemorySecretStore(initial: [
        Keychain.Account.tradingAPIKey(exchange: .binance, environment: .testnet): "test-binance-key-12345678",
        Keychain.Account.tradingAPISecret(exchange: .binance, environment: .testnet): "test-binance-secret-value"
    ])
    let trading = TradingCoordinator(settings: settings, secretStore: keyStore, defaults: ud)

    NavigationStack {
        ExchangeKeysView()
    }
    .environment(settings)
    .environment(trading)
    .preferredColorScheme(.dark)
}
