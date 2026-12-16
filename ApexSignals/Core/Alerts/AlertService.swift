import Foundation
import Observation
#if canImport(UserNotifications)
import UserNotifications
#endif

// MARK: - Alert Authorization & Dispatch Result

enum AlertAuthorizationState: String, Equatable, Sendable {
    case notDetermined
    case authorized
    case denied
    case unsupported
}

struct AlertDispatchResult: Equatable, Sendable {
    let localSent: Bool
    let telegramMessageId: Int?
    let localSkippedReason: String?
    let telegramError: String?
}

// MARK: - Local Notification Service (Cooldown-Deduped, Cross-Platform Safe)

/// Manages high-confidence local notifications with 15-minute per-(symbol, market, timeframe, side)
/// cooldown deduplication. Never accesses `UNUserNotificationCenter.current()` in `init()`.
final class LocalAlertService: @unchecked Sendable {
    static let cooldownInterval: TimeInterval = 15 * 60

    typealias DeliveryHandler = @Sendable (_ identifier: String, _ title: String, _ body: String) async throws -> Void

    private let lock = NSLock()
    private var lastNotifiedAt: [String: Date] = [:]
    private var inFlightKeys: Set<String> = []
    private let deliveryHandler: DeliveryHandler?

    init(deliveryHandler: DeliveryHandler? = nil) {
        self.deliveryHandler = deliveryHandler
    }

    static func cooldownKey(for signal: CouncilSignal) -> String {
        "\(signal.symbol)|\(signal.market.rawValue)|\(signal.timeframe.rawValue)|\(signal.side.rawValue)"
    }

    static func notificationContent(for signal: CouncilSignal) -> (title: String, body: String) {
        let base = Symbol.base(of: signal.symbol)
        let modeTag = signal.mode == .ai ? "AI" : "Quant"
        let confPct = signal.confidence.isFinite ? Int(max(0.0, min(100.0, signal.confidence)).rounded()) : 0
        let title = "\(signal.side.label) \(base) · \(signal.timeframe.label) (\(confPct)% \(modeTag))"

        let body: String
        if let plan = signal.tradePlan {
            body = "Entry \(Format.price(plan.entry)) · SL \(Format.price(plan.stopLoss)) · TP1 \(Format.price(plan.tp1)) (\(String(format: "%.1fR", plan.riskRewardTP1)))"
        } else {
            body = signal.summary
        }
        return (title, body)
    }

    /// Pure eligibility & 15-minute cooldown check.
    func shouldNotify(signal: CouncilSignal, minConfidence: Double, now: Date = Date()) -> Bool {
        guard signal.isActionable else { return false }
        guard signal.confidence.isFinite, minConfidence.isFinite else { return false }
        guard signal.confidence >= minConfidence else { return false }

        let key = Self.cooldownKey(for: signal)
        lock.lock()
        defer { lock.unlock() }
        if inFlightKeys.contains(key) {
            return false
        }
        if let previous = lastNotifiedAt[key], now.timeIntervalSince(previous) < Self.cooldownInterval {
            return false
        }
        return true
    }

    func markNotified(signal: CouncilSignal, now: Date = Date()) {
        let key = Self.cooldownKey(for: signal)
        lock.lock()
        defer { lock.unlock() }
        lastNotifiedAt[key] = now
    }

    func resetCooldowns() {
        lock.lock()
        defer { lock.unlock() }
        lastNotifiedAt.removeAll()
    }

    func authorizationStatus() async -> AlertAuthorizationState {
        #if canImport(UserNotifications)
        guard Bundle.main.bundleIdentifier != nil else { return .unsupported }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional:
            return .authorized
        case .denied:
            return .denied
        case .notDetermined:
            return .notDetermined
        #if os(iOS)
        case .ephemeral:
            return .authorized
        #endif
        @unknown default:
            return .notDetermined
        }
        #else
        return .unsupported
        #endif
    }

    func requestAuthorization() async -> AlertAuthorizationState {
        #if canImport(UserNotifications)
        guard Bundle.main.bundleIdentifier != nil else { return .unsupported }
        let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound])) ?? false
        if granted {
            return .authorized
        }
        return await authorizationStatus()
        #else
        return .unsupported
        #endif
    }

    private func tryBeginDelivery(signal: CouncilSignal, minConfidence: Double, now: Date) -> String? {
        guard signal.isActionable else { return nil }
        guard signal.confidence.isFinite, minConfidence.isFinite else { return nil }
        guard signal.confidence >= minConfidence else { return nil }

        let key = Self.cooldownKey(for: signal)
        lock.lock()
        defer { lock.unlock() }
        if inFlightKeys.contains(key) {
            return nil
        }
        if let previous = lastNotifiedAt[key], now.timeIntervalSince(previous) < Self.cooldownInterval {
            return nil
        }
        inFlightKeys.insert(key)
        return key
    }

    private func finishDelivery(key: String, succeeded: Bool, now: Date) {
        lock.lock()
        defer { lock.unlock() }
        if succeeded {
            lastNotifiedAt[key] = now
        }
        inFlightKeys.remove(key)
    }

    @discardableResult
    func notifyIfEligible(signal: CouncilSignal, minConfidence: Double, now: Date = Date()) async throws -> Bool {
        guard let key = tryBeginDelivery(signal: signal, minConfidence: minConfidence, now: now) else {
            return false
        }
        var delivered = false
        defer {
            finishDelivery(key: key, succeeded: delivered, now: now)
        }

        let content = Self.notificationContent(for: signal)
        let ts = now.timeIntervalSince1970
        let epochSec: Int64 = (ts.isFinite && ts > Double(Int64.min / 2) && ts < Double(Int64.max / 2)) ? Int64(ts) : 0
        let identifier = "apex.signal.\(key).\(epochSec)"

        if let deliveryHandler {
            try await deliveryHandler(identifier, content.title, content.body)
            delivered = true
            return true
        }

        #if canImport(UserNotifications)
        guard Bundle.main.bundleIdentifier != nil else { return false }
        let unContent = UNMutableNotificationContent()
        unContent.title = content.title
        unContent.body = content.body
        unContent.sound = .default
        let request = UNNotificationRequest(identifier: identifier, content: unContent, trigger: nil)
        try await UNUserNotificationCenter.current().add(request)
        delivered = true
        return true
        #else
        return false
        #endif
    }
}

// MARK: - Coordinated Alert Service (Local Notifications + Telegram Bot)

@MainActor
@Observable
final class AlertService {
    @ObservationIgnored let settings: AppSettings
    @ObservationIgnored let secretStore: any SecretStore
    @ObservationIgnored let telegramClient: TelegramAlertClient
    @ObservationIgnored let localService: LocalAlertService

    @ObservationIgnored private var telegramLastSentAt: [String: Date] = [:]
    @ObservationIgnored private var telegramInFlightKeys: Set<String> = []

    private(set) var authorizationState: AlertAuthorizationState = .notDetermined
    private(set) var lastTelegramError: String?
    private(set) var lastTestStatus: String?
    private(set) var isSendingTest: Bool = false

    init(settings: AppSettings,
         secretStore: any SecretStore = KeychainSecretStore(),
         telegramClient: TelegramAlertClient = TelegramAlertClient(),
         localService: LocalAlertService = LocalAlertService()) {
        self.settings = settings
        self.secretStore = secretStore
        self.telegramClient = telegramClient
        self.localService = localService
    }

    func refreshAuthorizationStatus() async {
        authorizationState = await localService.authorizationStatus()
    }

    @discardableResult
    func requestLocalPermission() async -> AlertAuthorizationState {
        let state = await localService.requestAuthorization()
        authorizationState = state
        return state
    }

    func hasTelegramCredentials() -> Bool {
        let token = (secretStore.get(Keychain.Account.telegramBotToken) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let chatId = (secretStore.get(Keychain.Account.telegramChatId) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return !token.isEmpty && !chatId.isEmpty
    }

    func resetCooldowns() {
        localService.resetCooldowns()
        telegramLastSentAt.removeAll()
    }

    /// Evaluates a council signal against user settings and dispatches enabled Local + Telegram alerts.
    @discardableResult
    func handleSignal(_ signal: CouncilSignal, now: Date = Date()) async -> AlertDispatchResult {
        let minConfidence = settings.alertMinConfidence
        var localSent = false
        var localSkippedReason: String?
        var telegramMessageId: Int?
        var telegramError: String?

        // 1. Local Notifications
        if settings.localAlertsEnabled {
            if Task.isCancelled {
                return AlertDispatchResult(
                    localSent: false,
                    telegramMessageId: nil,
                    localSkippedReason: "Cancelled",
                    telegramError: nil
                )
            } else if !signal.isActionable {
                localSkippedReason = "Signal not actionable"
            } else if !signal.confidence.isFinite || !minConfidence.isFinite || signal.confidence < minConfidence {
                let minPct = minConfidence.isFinite ? Int(max(0.0, min(100.0, minConfidence)).rounded()) : 65
                localSkippedReason = "Confidence below \(minPct)% threshold"
            } else if !localService.shouldNotify(signal: signal, minConfidence: minConfidence, now: now) {
                localSkippedReason = "Cooldown active"
            } else {
                do {
                    localSent = try await localService.notifyIfEligible(signal: signal, minConfidence: minConfidence, now: now)
                    if !localSent {
                        localSkippedReason = localService.shouldNotify(signal: signal, minConfidence: minConfidence, now: now)
                            ? "Local notifications unavailable"
                            : "Cooldown active"
                    }
                } catch is CancellationError {
                    return AlertDispatchResult(
                        localSent: false,
                        telegramMessageId: nil,
                        localSkippedReason: "Cancelled",
                        telegramError: nil
                    )
                } catch {
                    localSkippedReason = error.localizedDescription
                }
            }
        } else {
            localSkippedReason = "Local alerts disabled"
        }

        // 2. Telegram Bot Alerts (independent 15-minute cooldown per setup, in-flight race guarded)
        if !Task.isCancelled
            && settings.telegramAlertsEnabled
            && signal.isActionable
            && signal.confidence.isFinite
            && minConfidence.isFinite
            && signal.confidence >= minConfidence {
            let key = LocalAlertService.cooldownKey(for: signal)
            let onCooldown = telegramLastSentAt[key].map { now.timeIntervalSince($0) < LocalAlertService.cooldownInterval } ?? false
            if !onCooldown && !telegramInFlightKeys.contains(key) {
                let token = (secretStore.get(Keychain.Account.telegramBotToken) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let chatId = (secretStore.get(Keychain.Account.telegramChatId) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if token.isEmpty || chatId.isEmpty {
                    let msg = TelegramAlertError.missingCredentials.localizedDescription
                    telegramError = msg
                    lastTelegramError = msg
                } else {
                    telegramInFlightKeys.insert(key)
                    defer { telegramInFlightKeys.remove(key) }
                    do {
                        let msgId = try await telegramClient.sendSignal(signal, botToken: token, chatId: chatId)
                        telegramMessageId = msgId
                        telegramLastSentAt[key] = now
                        lastTelegramError = nil
                    } catch is CancellationError {
                        // Leave lastTelegramError untouched on cooperative cancellation.
                    } catch {
                        telegramError = error.localizedDescription
                        lastTelegramError = error.localizedDescription
                    }
                }
            }
        }

        return AlertDispatchResult(
            localSent: localSent,
            telegramMessageId: telegramMessageId,
            localSkippedReason: localSkippedReason,
            telegramError: telegramError
        )
    }

    @discardableResult
    func sendTelegramTestMessage() async -> Result<Int, TelegramAlertError> {
        if Task.isCancelled {
            return .failure(.network("Cancelled"))
        }
        let token = (secretStore.get(Keychain.Account.telegramBotToken) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let chatId = (secretStore.get(Keychain.Account.telegramChatId) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, !chatId.isEmpty else {
            let err = TelegramAlertError.missingCredentials
            lastTelegramError = err.localizedDescription
            lastTestStatus = err.localizedDescription
            return .failure(err)
        }

        isSendingTest = true
        defer { isSendingTest = false }

        do {
            let messageId = try await telegramClient.sendTestMessage(botToken: token, chatId: chatId)
            lastTelegramError = nil
            lastTestStatus = "Test message sent (#\(messageId))."
            return .success(messageId)
        } catch is CancellationError {
            // Leave lastTelegramError and lastTestStatus untouched on cooperative cancellation.
            return .failure(.network("Cancelled"))
        } catch let err as TelegramAlertError {
            lastTelegramError = err.localizedDescription
            lastTestStatus = err.localizedDescription
            return .failure(err)
        } catch {
            let err = TelegramAlertError.network(TelegramAlertClient.redact(error.localizedDescription, token: token))
            lastTelegramError = err.localizedDescription
            lastTestStatus = err.localizedDescription
            return .failure(err)
        }
    }
}
