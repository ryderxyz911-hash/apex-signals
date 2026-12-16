import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Local Notifications & Telegram Bot alert configuration screen.
struct AlertsSettingsView: View {
    private enum TelegramField: Hashable {
        case botToken
        case chatId
    }

    @Environment(AppSettings.self) private var settings
    @Environment(AlertService.self) private var alerts
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @FocusState private var focusedField: TelegramField?
    @State private var botToken: String = ""
    @State private var chatId: String = ""
    @State private var savedTokenSnapshot: String = ""
    @State private var savedChatIdSnapshot: String = ""
    @State private var saveError: String? = nil
    @State private var saveSuccess: String? = nil
    @State private var suppressPriorTestStatus: Bool = false
    @State private var showDeleteConfirmation: Bool = false
    @State private var didLoadStoredCredentials: Bool = false
    @State private var testFeedbackTrigger: Int = 0

    private var hasUnsavedChanges: Bool {
        botToken.trimmingCharacters(in: .whitespacesAndNewlines) != savedTokenSnapshot
            || chatId.trimmingCharacters(in: .whitespacesAndNewlines) != savedChatIdSnapshot
    }

    private var confidencePercent: Int {
        Int(settings.alertMinConfidence.rounded())
    }

    var body: some View {
        @Bindable var settings = settings
        let _ = settings.credentialsVersion
        let hasStoredTelegram = alerts.hasTelegramCredentials()
        let showPriorError = hasStoredTelegram && !suppressPriorTestStatus && alerts.lastTelegramError != nil

        Form {
            Section {
                Toggle("Local signal alerts", isOn: $settings.localAlertsEnabled)

                LabeledContent("Permission") {
                    permissionStatusLabel
                }

                if alerts.authorizationState == .notDetermined {
                    Button {
                        Task { await alerts.requestLocalPermission() }
                    } label: {
                        Text("Allow Notifications")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.glass)
                } else if alerts.authorizationState == .denied {
                    VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                        Text("Notifications are turned off for Apex Signals. Enable them in iOS Settings to receive high-confidence signal alerts.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Button {
                            openAppNotificationSettings()
                        } label: {
                            Label("Open iOS Settings", systemImage: "gear")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.glass)
                    }
                    .padding(.vertical, Theme.Spacing.xs)
                }
            } header: {
                Text("Local notifications")
            } footer: {
                Text("Fires on actionable, non-vetoed signals that meet your confidence threshold (15-minute cooldown per setup).")
            }

            Section {
                VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                    HStack {
                        Text("Minimum confidence")
                        Spacer()
                        Text("\(confidencePercent)%")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(Theme.accent)
                            .monospacedDigit()
                    }
                    Slider(value: $settings.alertMinConfidence, in: 30...95, step: 5)
                        .tint(Theme.accent)
                        .accessibilityLabel("Minimum alert confidence")
                        .accessibilityValue("\(confidencePercent) percent")
                }
                .padding(.vertical, Theme.Spacing.xs)
            } header: {
                Text("Alert threshold")
            } footer: {
                Text("Applies to both Local and Telegram alerts (range 30%–95%).")
            }

            Section {
                Toggle("Telegram Bot alerts", isOn: $settings.telegramAlertsEnabled)

                if settings.telegramAlertsEnabled && !hasStoredTelegram {
                    Label("Add and save your Bot Token and Chat ID below for Telegram alerts to deliver.", systemImage: "exclamationmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(Theme.amber)
                }

                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    Text("Bot Token")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    SecureField("123456789:ABCdef…", text: $botToken)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.password)
                        .submitLabel(.next)
                        .focused($focusedField, equals: .botToken)
                        .onSubmit { focusedField = .chatId }
                        .font(.body.monospaced())
                        .accessibilityLabel("Telegram Bot Token")
                }

                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    Text("Chat ID")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    TextField("-1001234567890 or @channel", text: $chatId)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.numbersAndPunctuation)
                        .submitLabel(.done)
                        .focused($focusedField, equals: .chatId)
                        .onSubmit { focusedField = nil }
                        .font(.body.monospaced())
                        .accessibilityLabel("Telegram Chat ID")
                }

                HStack(spacing: Theme.Spacing.md) {
                    Button {
                        saveTelegramCredentials()
                    } label: {
                        Text("Save Credentials")
                            .font(.subheadline.weight(.semibold))
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.glassProminent)

                    Spacer()

                    if hasStoredTelegram {
                        Label("Stored", systemImage: "checkmark.seal.fill")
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
                        .accessibilityLabel("Delete Telegram credentials")
                    }
                }

                if let saveError {
                    Label(saveError, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(Theme.down)
                } else if let saveSuccess {
                    Label(saveSuccess, systemImage: "checkmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(Theme.up)
                }

                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    Button {
                        focusedField = nil
                        suppressPriorTestStatus = false
                        Task {
                            _ = await alerts.sendTelegramTestMessage()
                            testFeedbackTrigger &+= 1
                        }
                    } label: {
                        HStack(spacing: Theme.Spacing.sm) {
                            if alerts.isSendingTest {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: showPriorError ? "arrow.counterclockwise" : "paperplane.fill")
                            }
                            Text(alerts.isSendingTest
                                 ? "Sending Test Message…"
                                 : (showPriorError ? "Retry Test Message" : "Send Test Message"))
                                .font(.subheadline.weight(.semibold))
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.glass)
                    .disabled(alerts.isSendingTest || !hasStoredTelegram || hasUnsavedChanges)

                    if !hasStoredTelegram {
                        Text("Save your Bot Token and Chat ID above to enable test messages.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if hasUnsavedChanges {
                        Text("Save your updated credentials above before sending a test message.")
                            .font(.caption)
                            .foregroundStyle(Theme.amber)
                    }

                    if hasStoredTelegram && !suppressPriorTestStatus {
                        if let err = alerts.lastTelegramError {
                            Label(err, systemImage: "exclamationmark.triangle.fill")
                                .font(.footnote)
                                .foregroundStyle(Theme.down)
                        } else if let status = alerts.lastTestStatus {
                            Label(status, systemImage: "checkmark.circle.fill")
                                .font(.footnote)
                                .foregroundStyle(Theme.up)
                        }
                    }
                }
                .padding(.vertical, Theme.Spacing.xs)
            } header: {
                Text("Telegram Bot")
            } footer: {
                Text("Create a bot with @BotFather and enter your chat or channel ID. Credentials stay in the iOS Keychain and are never stored in UserDefaults.")
            }
        }
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(AppBackground())
        .navigationTitle("Alerts")
        .navigationBarTitleDisplayMode(.inline)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: alerts.authorizationState)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: alerts.isSendingTest)
        .sensoryFeedback(.impact(weight: .light), trigger: testFeedbackTrigger) { _, _ in settings.haptics }
        .confirmationDialog("Delete Telegram credentials?", isPresented: $showDeleteConfirmation, titleVisibility: .visible) {
            Button("Delete Credentials", role: .destructive) {
                deleteTelegramCredentials()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes your Telegram Bot Token and Chat ID from the iOS Keychain.")
        }
        .task {
            await alerts.refreshAuthorizationStatus()
        }
        .onAppear {
            guard !didLoadStoredCredentials else { return }
            let storedToken = alerts.secretStore.get(Keychain.Account.telegramBotToken) ?? ""
            let storedChat = alerts.secretStore.get(Keychain.Account.telegramChatId) ?? ""
            botToken = storedToken
            chatId = storedChat
            savedTokenSnapshot = storedToken.trimmingCharacters(in: .whitespacesAndNewlines)
            savedChatIdSnapshot = storedChat.trimmingCharacters(in: .whitespacesAndNewlines)
            didLoadStoredCredentials = true
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await alerts.refreshAuthorizationStatus() }
            }
        }
        .onChange(of: settings.localAlertsEnabled) { _, enabled in
            if enabled && alerts.authorizationState == .notDetermined {
                Task { await alerts.requestLocalPermission() }
            }
        }
        .onChange(of: botToken) { _, newValue in
            if newValue.trimmingCharacters(in: .whitespacesAndNewlines) != savedTokenSnapshot {
                saveSuccess = nil
            }
        }
        .onChange(of: chatId) { _, newValue in
            if newValue.trimmingCharacters(in: .whitespacesAndNewlines) != savedChatIdSnapshot {
                saveSuccess = nil
            }
        }
    }

    @ViewBuilder
    private var permissionStatusLabel: some View {
        switch alerts.authorizationState {
        case .authorized:
            Label("Allowed", systemImage: "checkmark.circle.fill")
                .font(.subheadline)
                .foregroundStyle(Theme.up)
        case .notDetermined:
            Label("Not requested", systemImage: "bell.badge")
                .font(.subheadline)
                .foregroundStyle(Theme.amber)
        case .denied:
            Label("Blocked in iOS Settings", systemImage: "bell.slash.fill")
                .font(.subheadline)
                .foregroundStyle(Theme.down)
        case .unsupported:
            Label("Unavailable", systemImage: "exclamationmark.circle")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private func saveTelegramCredentials() {
        focusedField = nil
        let trimmedToken = botToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedChat = chatId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty && !trimmedChat.isEmpty else {
            saveSuccess = nil
            saveError = "Enter both a Telegram Bot Token and a Chat ID before saving."
            return
        }

        let tokenOK = alerts.secretStore.set(trimmedToken, for: Keychain.Account.telegramBotToken)
        let chatOK = tokenOK ? alerts.secretStore.set(trimmedChat, for: Keychain.Account.telegramChatId) : false

        if tokenOK && chatOK {
            botToken = trimmedToken
            chatId = trimmedChat
            savedTokenSnapshot = trimmedToken
            savedChatIdSnapshot = trimmedChat
            saveError = nil
            saveSuccess = "Credentials saved to iOS Keychain."
            suppressPriorTestStatus = true
            settings.bumpCredentialsVersion()
        } else {
            alerts.secretStore.delete(Keychain.Account.telegramBotToken)
            alerts.secretStore.delete(Keychain.Account.telegramChatId)
            savedTokenSnapshot = ""
            savedChatIdSnapshot = ""
            saveSuccess = nil
            saveError = "Could not save Telegram credentials to the iOS Keychain."
            settings.bumpCredentialsVersion()
        }
    }

    private func deleteTelegramCredentials() {
        focusedField = nil
        alerts.secretStore.delete(Keychain.Account.telegramBotToken)
        alerts.secretStore.delete(Keychain.Account.telegramChatId)
        botToken = ""
        chatId = ""
        savedTokenSnapshot = ""
        savedChatIdSnapshot = ""
        saveSuccess = nil
        saveError = nil
        suppressPriorTestStatus = true
        settings.bumpCredentialsVersion()
    }

    private func openAppNotificationSettings() {
        #if canImport(UIKit)
        if let url = URL(string: UIApplication.openSettingsURLString) {
            openURL(url)
        }
        #endif
    }
}

#Preview("Alerts – Configured") {
    let settings = AppSettings(defaults: UserDefaults(suiteName: "preview.alerts") ?? .standard)
    let previewStore = InMemorySecretStore(initial: [
        Keychain.Account.telegramBotToken: "123456:ABC-DEF-preview",
        Keychain.Account.telegramChatId: "-100192837465"
    ])
    let alerts = AlertService(settings: settings, secretStore: previewStore)
    NavigationStack {
        AlertsSettingsView()
    }
    .environment(settings)
    .environment(alerts)
    .preferredColorScheme(.dark)
}
