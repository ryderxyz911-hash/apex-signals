import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Observation)
import Observation
#endif

/// UI-facing `@MainActor @Observable` coordinator bridging SwiftUI trading views with
/// `TradingSafetyController`, `OrderExecutor`, `BinanceTradingClient`, `BybitTradingClient`,
/// and Keychain-backed `SecretStore`.
///
/// Cold-start invariant: `executionMode` ALWAYS initializes to `.paper` and NEVER restores
/// Live or Testnet execution mode from `UserDefaults`.
@MainActor
@Observable
final class TradingCoordinator {
    @ObservationIgnored let settings: AppSettings
    @ObservationIgnored let secretStore: any SecretStore
    @ObservationIgnored let binanceClient: BinanceTradingClient
    @ObservationIgnored let bybitClient: BybitTradingClient
    @ObservationIgnored let biometric: any BiometricAuthenticating
    @ObservationIgnored let safetyController: TradingSafetyController
    @ObservationIgnored let executor: OrderExecutor
    @ObservationIgnored private let defaults: UserDefaults

    private enum StorageKeys {
        static let selectedExchange = "trading.selectedExchange"
        static let safetyConfig = "trading.safetyConfig"
    }

    var selectedExchange: TradingExchange {
        didSet {
            defaults.set(selectedExchange.rawValue, forKey: StorageKeys.selectedExchange)
            if oldValue != selectedExchange {
                clearAllLivePositions()
                if !suppressExchangeSwitchDowngrade {
                    if !safetyController.testnetValidated {
                        validatedTestnetExchanges.remove(oldValue)
                    }
                    securityGeneration &+= 1
                    if executionMode != .paper || safetyController.mode != .paper {
                        safetyController.mode = .paper
                    }
                    safetyController.testnetValidated = validatedTestnetExchanges.contains(selectedExchange)
                    syncStateFromController()
                }
            }
        }
    }

    var safetyConfig: TradingSafetyConfig {
        didSet { persistSafetyConfig() }
    }

    private(set) var executionMode: ExecutionMode = .paper
    private(set) var isEmergencyPaused: Bool = false
    private(set) var isForegrounded: Bool = true
    private(set) var testnetValidated: Bool = false
    private(set) var validatedTestnetExchanges: Set<TradingExchange> = []
    private(set) var lastPermissionReport: APIKeyPermissionReport?
    private(set) var permissionReports: [String: APIKeyPermissionReport] = [:]
    private(set) var livePositions: [ExchangePosition] = []
    private(set) var receipts: [LiveOrderReceipt] = []
    private(set) var closedOutcomes: [TradeOutcomeSummary] = []
    private(set) var auditLog: [ExecutionAuditEntry] = []
    private(set) var isAuditingPermissions: Bool = false
    private(set) var isRefreshingPositions: Bool = false
    private(set) var isExecutingOrder: Bool = false
    private(set) var lastError: String?
    private(set) var lastStatusMessage: String?

    @ObservationIgnored private var suppressExchangeSwitchDowngrade = false
    @ObservationIgnored private var securityGeneration: UInt64 = 0
    @ObservationIgnored private var activeAuditCount = 0
    @ObservationIgnored private var activeOrderCount = 0
    @ObservationIgnored private var activeRefreshCount = 0
    @ObservationIgnored private var positionFirstSeenAt: [String: Date] = [:]
    @ObservationIgnored private var auditedCredentialHashes: [String: String] = [:]
    @ObservationIgnored private var auditSequences: [String: UInt64] = [:]
    @ObservationIgnored private var refreshSequence: UInt64 = 0

    @MainActor
    private final class SemiAutoPostAuthFailure {
        var error: TradingSafetyError?
        var validatorInvoked: Bool = false
    }

    init(
        settings: AppSettings? = nil,
        secretStore: (any SecretStore)? = nil,
        binanceClient: BinanceTradingClient? = nil,
        bybitClient: BybitTradingClient? = nil,
        biometric: (any BiometricAuthenticating)? = nil,
        safetyController: TradingSafetyController? = nil,
        executor: OrderExecutor? = nil,
        defaults: UserDefaults = .standard
    ) {
        let resolvedSettings = settings ?? AppSettings(defaults: defaults)
        let resolvedSecretStore = secretStore ?? executor?.secretStore ?? KeychainSecretStore()
        let resolvedBinance = binanceClient ?? executor?.binanceClient ?? BinanceTradingClient()
        let resolvedBybit = bybitClient ?? executor?.bybitClient ?? BybitTradingClient()
        let resolvedBiometric = biometric ?? executor?.biometric ?? SystemBiometricAuthenticator()
        let resolvedSafety = safetyController ?? executor?.safetyController ?? TradingSafetyController(mode: .paper)
        // Enforce safe Paper cold-start invariant on every coordinator launch.
        resolvedSafety.mode = .paper

        let resolvedExecutor = executor ?? OrderExecutor(
            binanceClient: resolvedBinance,
            bybitClient: resolvedBybit,
            secretStore: resolvedSecretStore,
            biometric: resolvedBiometric,
            safetyController: resolvedSafety
        )

        self.settings = resolvedSettings
        self.secretStore = resolvedSecretStore
        self.binanceClient = resolvedBinance
        self.bybitClient = resolvedBybit
        self.biometric = resolvedBiometric
        self.safetyController = resolvedSafety
        self.executor = resolvedExecutor
        self.defaults = defaults

        if let rawExchange = defaults.string(forKey: StorageKeys.selectedExchange),
           let exchange = TradingExchange(rawValue: rawExchange) {
            self.selectedExchange = exchange
        } else {
            self.selectedExchange = .binance
        }

        if let data = defaults.data(forKey: StorageKeys.safetyConfig),
           let decoded = try? JSONDecoder().decode(TradingSafetyConfig.self, from: data) {
            self.safetyConfig = decoded
        } else {
            self.safetyConfig = TradingSafetyConfig()
        }

        self.executionMode = .paper
        self.isEmergencyPaused = resolvedSafety.isEmergencyPaused
        self.testnetValidated = resolvedSafety.testnetValidated
        self.auditLog = resolvedExecutor.auditLog
        self.settings.autoTradingEnabled = false
    }

    // MARK: - Keychain Credential Management

    func saveCredentials(
        apiKey: String,
        apiSecret: String,
        exchange: TradingExchange,
        environment: TradingEnvironment
    ) {
        guard environment != .paper else { return }
        securityGeneration &+= 1
        _ = bumpAuditSequence(exchange: exchange, environment: environment)
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSecret = apiSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        let keyAccount = Keychain.Account.tradingAPIKey(exchange: exchange, environment: environment)
        let secretAccount = Keychain.Account.tradingAPISecret(exchange: exchange, environment: environment)

        _ = secretStore.set(trimmedKey, for: keyAccount)
        _ = secretStore.set(trimmedSecret, for: secretAccount)
        settings.bumpCredentialsVersion()

        let cacheKey = Self.reportKey(exchange: exchange, environment: environment)
        permissionReports.removeValue(forKey: cacheKey)
        auditedCredentialHashes.removeValue(forKey: cacheKey)
        if lastPermissionReport?.exchange == exchange && lastPermissionReport?.environment == environment {
            lastPermissionReport = nil
        }
        clearPositions(exchange: exchange, environment: environment)
        if environment == .testnet {
            validatedTestnetExchanges.remove(exchange)
            if exchange == selectedExchange {
                safetyController.testnetValidated = false
                testnetValidated = false
            }
        }
        if executionMode.environment == environment
            || safetyController.mode.environment == environment
            || (environment == .testnet && (executionMode.isLive || safetyController.mode.isLive)) {
            safetyController.mode = .paper
            clearAllLivePositions()
            syncStateFromController()
        }
        lastError = nil
        if trimmedKey.isEmpty && trimmedSecret.isEmpty {
            lastStatusMessage = "Cleared \(exchange.displayName) \(environment.displayName) credentials from Keychain."
        } else {
            lastStatusMessage = "Saved \(exchange.displayName) \(environment.displayName) credentials to Keychain."
        }
    }

    func deleteCredentials(exchange: TradingExchange, environment: TradingEnvironment) {
        guard environment != .paper else { return }
        securityGeneration &+= 1
        _ = bumpAuditSequence(exchange: exchange, environment: environment)
        secretStore.delete(Keychain.Account.tradingAPIKey(exchange: exchange, environment: environment))
        secretStore.delete(Keychain.Account.tradingAPISecret(exchange: exchange, environment: environment))
        settings.bumpCredentialsVersion()

        let cacheKey = Self.reportKey(exchange: exchange, environment: environment)
        permissionReports.removeValue(forKey: cacheKey)
        auditedCredentialHashes.removeValue(forKey: cacheKey)
        if lastPermissionReport?.exchange == exchange && lastPermissionReport?.environment == environment {
            lastPermissionReport = nil
        }
        clearPositions(exchange: exchange, environment: environment)
        if environment == .testnet {
            validatedTestnetExchanges.remove(exchange)
            if exchange == selectedExchange {
                safetyController.testnetValidated = false
                testnetValidated = false
            }
        }
        if executionMode.environment == environment
            || safetyController.mode.environment == environment
            || (environment == .testnet && (executionMode.isLive || safetyController.mode.isLive)) {
            safetyController.mode = .paper
            clearAllLivePositions()
            syncStateFromController()
        }
        lastError = nil
        lastStatusMessage = "Removed \(exchange.displayName) \(environment.displayName) credentials from Keychain."
    }

    func hasCredentials(exchange: TradingExchange, environment: TradingEnvironment) -> Bool {
        guard environment != .paper else { return false }
        let key = (secretStore.get(Keychain.Account.tradingAPIKey(exchange: exchange, environment: environment)) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = (secretStore.get(Keychain.Account.tradingAPISecret(exchange: exchange, environment: environment)) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return !key.isEmpty && !secret.isEmpty
    }

    func maskedAPIKey(exchange: TradingExchange, environment: TradingEnvironment) -> String? {
        guard environment != .paper,
              let raw = secretStore.get(Keychain.Account.tradingAPIKey(exchange: exchange, environment: environment)) else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.count <= 8 {
            return String(repeating: "•", count: trimmed.count)
        }
        return "\(trimmed.prefix(4))••••\(trimmed.suffix(4))"
    }

    func permissionReport(exchange: TradingExchange, environment: TradingEnvironment) -> APIKeyPermissionReport? {
        permissionReports[Self.reportKey(exchange: exchange, environment: environment)]
    }

    // MARK: - Startup Permission Audit & Testnet Validation

    @discardableResult
    func auditPermissions(
        exchange: TradingExchange? = nil,
        environment: TradingEnvironment,
        market: MarketType = .futures
    ) async -> Result<APIKeyPermissionReport, TradingSafetyError> {
        let targetExchange = exchange ?? selectedExchange
        guard environment != .paper else {
            let err = TradingSafetyError.exchangeError(code: -1, message: "Paper mode does not require API permission audit.")
            lastError = err.localizedDescription
            return .failure(err)
        }

        let preFlightSecrets = activeSecrets(exchange: targetExchange, environment: environment)
        let keyAccount = Keychain.Account.tradingAPIKey(exchange: targetExchange, environment: environment)
        let secretAccount = Keychain.Account.tradingAPISecret(exchange: targetExchange, environment: environment)
        let key = (secretStore.get(keyAccount) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = (secretStore.get(secretAccount) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let cacheKey = Self.reportKey(exchange: targetExchange, environment: environment)
        guard !key.isEmpty, !secret.isEmpty else {
            invalidateAuditAndDowngradeIfNeeded(exchange: targetExchange, environment: environment, cacheKey: cacheKey)
            let err = TradingSafetyError.missingCredentials
            lastError = err.localizedDescription
            return .failure(err)
        }

        let auditSeq = bumpAuditSequence(exchange: targetExchange, environment: environment)
        activeAuditCount += 1
        isAuditingPermissions = activeAuditCount > 0
        lastError = nil
        defer {
            activeAuditCount = max(0, activeAuditCount - 1)
            isAuditingPermissions = activeAuditCount > 0
        }

        func credentialsUnchanged() -> Bool {
            let currentKey = (secretStore.get(keyAccount) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let currentSecret = (secretStore.get(secretAccount) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return currentKey == key && currentSecret == secret
        }

        do {
            let report: APIKeyPermissionReport
            switch targetExchange {
            case .binance:
                report = try await binanceClient.checkPermissions(
                    apiKey: key,
                    apiSecret: secret,
                    environment: environment,
                    market: market
                )
            case .bybit:
                report = try await bybitClient.checkPermissions(
                    apiKey: key,
                    apiSecret: secret,
                    environment: environment
                )
            }

            guard auditSequences[cacheKey] == auditSeq, credentialsUnchanged() else {
                let err = TradingSafetyError.missingCredentials
                if auditSequences[cacheKey] == auditSeq {
                    lastError = "Credentials changed or audit was superseded during permission audit. Re-run permission audit."
                }
                return .failure(err)
            }

            permissionReports[cacheKey] = report
            if report.passedSafetyCheck {
                auditedCredentialHashes[cacheKey] = Self.credentialFingerprint(key: key, secret: secret)
            } else {
                auditedCredentialHashes.removeValue(forKey: cacheKey)
            }
            lastPermissionReport = report
            if environment == .testnet {
                if report.passedSafetyCheck {
                    validatedTestnetExchanges.insert(targetExchange)
                } else {
                    validatedTestnetExchanges.remove(targetExchange)
                }
                if targetExchange == selectedExchange {
                    safetyController.testnetValidated = report.passedSafetyCheck
                    testnetValidated = safetyController.testnetValidated
                }
            }
            if !report.passedSafetyCheck {
                _ = bumpAuditSequence(exchange: targetExchange, environment: environment)
                securityGeneration &+= 1
                if executionMode.environment == environment
                    || safetyController.mode.environment == environment
                    || (environment == .testnet && (executionMode.isLive || safetyController.mode.isLive)) {
                    safetyController.mode = .paper
                    clearAllLivePositions()
                    syncStateFromController()
                }
            }
            lastStatusMessage = report.note
            return .success(report)
        } catch let safetyError as TradingSafetyError {
            let isLatestAudit = (auditSequences[cacheKey] == auditSeq)
            if isLatestAudit {
                invalidateAuditAndDowngradeIfNeeded(exchange: targetExchange, environment: environment, cacheKey: cacheKey)
            }
            let secrets = mergedSecrets(preFlightSecrets, exchange: targetExchange, environment: environment)
            let safeError = sanitizeSafetyError(safetyError, secrets: secrets)
            if isLatestAudit {
                lastError = TradingFormatting.sanitizeErrorMessage(safeError.localizedDescription, secrets: secrets)
            }
            return .failure(safeError)
        } catch {
            let isLatestAudit = (auditSequences[cacheKey] == auditSeq)
            if error is CancellationError || (error as? URLError)?.code == .cancelled {
                let cancelled = TradingSafetyError.exchangeError(code: -1, message: "Permission audit cancelled.")
                if isLatestAudit {
                    lastError = cancelled.localizedDescription
                }
                return .failure(cancelled)
            }
            if isLatestAudit {
                invalidateAuditAndDowngradeIfNeeded(exchange: targetExchange, environment: environment, cacheKey: cacheKey)
            }
            let secrets = mergedSecrets(preFlightSecrets, exchange: targetExchange, environment: environment)
            let safeMessage = TradingFormatting.sanitizeErrorMessage(error.localizedDescription, secrets: secrets)
            let wrapped = TradingSafetyError.exchangeError(code: -1, message: safeMessage)
            if isLatestAudit {
                lastError = wrapped.localizedDescription
            }
            return .failure(wrapped)
        }
    }

    // MARK: - Mode Transition & Emergency Controls

    @discardableResult
    func requestModeTransition(
        to target: ExecutionMode,
        exchange: TradingExchange? = nil
    ) async -> Result<ExecutionMode, TradingSafetyError> {
        securityGeneration &+= 1
        let startGen = securityGeneration
        let startCredsVersion = settings.credentialsVersion

        let targetExchange = exchange ?? selectedExchange
        let liveCacheKey = Self.reportKey(exchange: targetExchange, environment: .live)
        let testnetCacheKey = Self.reportKey(exchange: targetExchange, environment: .testnet)
        let startTargetCreds: (key: String, secret: String)? = (target.environment == .paper)
            ? nil
            : trimmedCredentialPair(exchange: targetExchange, environment: target.environment)
        let startTestnetCreds: (key: String, secret: String)? = target.isLive
            ? trimmedCredentialPair(exchange: targetExchange, environment: .testnet)
            : nil

        var isTestnetValidated = (targetExchange == selectedExchange)
            ? safetyController.testnetValidated
            : validatedTestnetExchanges.contains(targetExchange)

        if target.isLive {
            guard isTestnetValidated else {
                syncStateFromController()
                let err = TradingSafetyError.testnetNotValidated
                lastError = err.localizedDescription
                return .failure(err)
            }

            if let expectedTestnetHash = auditedCredentialHashes[testnetCacheKey] {
                let testnetMatches: Bool
                if let tnStart = startTestnetCreds {
                    testnetMatches = Self.credentialFingerprint(key: tnStart.key, secret: tnStart.secret) == expectedTestnetHash
                } else {
                    testnetMatches = false
                }
                if !testnetMatches {
                    _ = bumpAuditSequence(exchange: targetExchange, environment: .testnet)
                    permissionReports.removeValue(forKey: testnetCacheKey)
                    auditedCredentialHashes.removeValue(forKey: testnetCacheKey)
                    if lastPermissionReport?.exchange == targetExchange && lastPermissionReport?.environment == .testnet {
                        lastPermissionReport = nil
                    }
                    validatedTestnetExchanges.remove(targetExchange)
                    if targetExchange == selectedExchange {
                        safetyController.testnetValidated = false
                        if executionMode != .paper || safetyController.mode != .paper {
                            safetyController.mode = .paper
                        }
                    }
                    syncStateFromController()
                    let err = TradingSafetyError.testnetNotValidated
                    lastError = err.localizedDescription
                    return .failure(err)
                }
            }

            if let liveReport = permissionReport(exchange: targetExchange, environment: .live) {
                if liveReport.passedSafetyCheck {
                    let liveMatches: Bool
                    if let liveStart = startTargetCreds,
                       let expectedLiveHash = auditedCredentialHashes[liveCacheKey] {
                        liveMatches = Self.credentialFingerprint(key: liveStart.key, secret: liveStart.secret) == expectedLiveHash
                    } else {
                        liveMatches = false
                    }
                    if !liveMatches {
                        _ = bumpAuditSequence(exchange: targetExchange, environment: .live)
                        permissionReports.removeValue(forKey: liveCacheKey)
                        auditedCredentialHashes.removeValue(forKey: liveCacheKey)
                        if lastPermissionReport?.exchange == targetExchange && lastPermissionReport?.environment == .live {
                            lastPermissionReport = nil
                        }
                        if targetExchange == selectedExchange && (executionMode.isLive || safetyController.mode.isLive) {
                            safetyController.mode = .paper
                        }
                        syncStateFromController()
                        let err = TradingSafetyError.missingCredentials
                        lastError = err.localizedDescription
                        return .failure(err)
                    }
                }
            } else {
                auditedCredentialHashes.removeValue(forKey: liveCacheKey)
                syncStateFromController()
                let err = TradingSafetyError.missingCredentials
                lastError = err.localizedDescription
                return .failure(err)
            }
        } else if target.environment == .testnet,
                  let expectedTestnetHash = auditedCredentialHashes[testnetCacheKey] {
            let testnetMatches: Bool
            if let tnStart = startTargetCreds {
                testnetMatches = Self.credentialFingerprint(key: tnStart.key, secret: tnStart.secret) == expectedTestnetHash
            } else {
                testnetMatches = false
            }
            if !testnetMatches {
                _ = bumpAuditSequence(exchange: targetExchange, environment: .testnet)
                permissionReports.removeValue(forKey: testnetCacheKey)
                auditedCredentialHashes.removeValue(forKey: testnetCacheKey)
                if lastPermissionReport?.exchange == targetExchange && lastPermissionReport?.environment == .testnet {
                    lastPermissionReport = nil
                }
                validatedTestnetExchanges.remove(targetExchange)
                if targetExchange == selectedExchange {
                    safetyController.testnetValidated = false
                    testnetValidated = false
                }
                isTestnetValidated = false
            }
        }

        let report = permissionReport(exchange: targetExchange, environment: target.environment)
        let preFlightSecrets: [String] = (target.environment == .paper)
            ? []
            : activeSecrets(exchange: targetExchange, environment: .live)
                + activeSecrets(exchange: targetExchange, environment: .testnet)

        let result = await safetyController.requestModeTransition(
            to: target,
            testnetValidated: isTestnetValidated,
            permissionReport: report,
            biometric: biometric
        )

        switch result {
        case .success(let newMode):
            if newMode != .paper {
                let generationValid = (securityGeneration == startGen)
                    && (settings.credentialsVersion == startCredsVersion)
                let credentialsAndChecksValid: Bool
                if newMode.isLive {
                    let liveCredsUnchanged: Bool
                    if let liveStart = startTargetCreds,
                       let liveNow = trimmedCredentialPair(exchange: targetExchange, environment: .live),
                       let expectedLiveHash = auditedCredentialHashes[liveCacheKey] {
                        liveCredsUnchanged = (liveNow.key == liveStart.key && liveNow.secret == liveStart.secret)
                            && Self.credentialFingerprint(key: liveNow.key, secret: liveNow.secret) == expectedLiveHash
                    } else {
                        liveCredsUnchanged = false
                    }

                    let testnetCredsUnchanged: Bool
                    if let tnStart = startTestnetCreds {
                        if let tnNow = trimmedCredentialPair(exchange: targetExchange, environment: .testnet) {
                            let samePair = (tnNow.key == tnStart.key && tnNow.secret == tnStart.secret)
                            if let expectedTestnetHash = auditedCredentialHashes[testnetCacheKey] {
                                testnetCredsUnchanged = samePair
                                    && Self.credentialFingerprint(key: tnNow.key, secret: tnNow.secret) == expectedTestnetHash
                            } else {
                                testnetCredsUnchanged = samePair
                            }
                        } else {
                            testnetCredsUnchanged = false
                        }
                    } else {
                        testnetCredsUnchanged = auditedCredentialHashes[testnetCacheKey] == nil
                    }

                    let liveReportValid = permissionReport(exchange: targetExchange, environment: .live)?.passedSafetyCheck == true
                    let liveTestnetStillValid = (targetExchange == selectedExchange)
                        ? safetyController.testnetValidated
                        : validatedTestnetExchanges.contains(targetExchange)
                    credentialsAndChecksValid = liveCredsUnchanged && testnetCredsUnchanged && liveReportValid && liveTestnetStillValid

                    if !liveCredsUnchanged {
                        _ = bumpAuditSequence(exchange: targetExchange, environment: .live)
                        permissionReports.removeValue(forKey: liveCacheKey)
                        auditedCredentialHashes.removeValue(forKey: liveCacheKey)
                        if lastPermissionReport?.exchange == targetExchange && lastPermissionReport?.environment == .live {
                            lastPermissionReport = nil
                        }
                    }
                    if !testnetCredsUnchanged {
                        _ = bumpAuditSequence(exchange: targetExchange, environment: .testnet)
                        permissionReports.removeValue(forKey: testnetCacheKey)
                        auditedCredentialHashes.removeValue(forKey: testnetCacheKey)
                        if lastPermissionReport?.exchange == targetExchange && lastPermissionReport?.environment == .testnet {
                            lastPermissionReport = nil
                        }
                        validatedTestnetExchanges.remove(targetExchange)
                        if targetExchange == selectedExchange {
                            safetyController.testnetValidated = false
                        }
                    }
                } else {
                    if let tnStart = startTargetCreds {
                        if let tnNow = trimmedCredentialPair(exchange: targetExchange, environment: .testnet) {
                            credentialsAndChecksValid = (tnNow.key == tnStart.key && tnNow.secret == tnStart.secret)
                        } else {
                            credentialsAndChecksValid = false
                        }
                    } else {
                        credentialsAndChecksValid = true
                    }
                }

                guard generationValid && credentialsAndChecksValid else {
                    safetyController.mode = .paper
                    syncStateFromController()
                    let err = TradingSafetyError.missingCredentials
                    lastError = err.localizedDescription
                    return .failure(err)
                }

                if targetExchange != selectedExchange {
                    if !safetyController.testnetValidated {
                        validatedTestnetExchanges.remove(selectedExchange)
                    }
                    suppressExchangeSwitchDowngrade = true
                    selectedExchange = targetExchange
                    suppressExchangeSwitchDowngrade = false
                    safetyController.testnetValidated = validatedTestnetExchanges.contains(targetExchange)
                }
            }
            let previousEnvironment = executionMode.environment
            let currentControllerMode = safetyController.mode
            if currentControllerMode != newMode
                && !Self.isPermittedModeDowngrade(from: newMode, to: currentControllerMode) {
                safetyController.mode = .paper
                securityGeneration &+= 1
                clearAllLivePositions()
                syncStateFromController()
                let err = TradingSafetyError.missingCredentials
                lastError = err.localizedDescription
                return .failure(err)
            }
            if currentControllerMode.environment != previousEnvironment {
                clearAllLivePositions()
            }
            syncStateFromController(allowedTarget: currentControllerMode)
            lastError = nil
            lastStatusMessage = "Switched execution mode to \(executionMode.displayName)."
            return .success(executionMode)

        case .failure(let error):
            syncStateFromController()
            let secrets = mergedSecrets(
                mergedSecrets(preFlightSecrets, exchange: targetExchange, environment: .live),
                exchange: targetExchange,
                environment: .testnet
            )
            let safeError = sanitizeSafetyError(error, secrets: secrets)
            lastError = TradingFormatting.sanitizeErrorMessage(safeError.localizedDescription, secrets: secrets)
            return .failure(safeError)
        }
    }

    func pauseAutoTrading() {
        safetyController.pauseAutoTrading()
        syncStateFromController()
        lastStatusMessage = "Auto-trading paused."
    }

    func resumeAutoTrading() {
        safetyController.resumeAutoTrading()
        syncStateFromController()
        lastStatusMessage = "Auto-trading resumed."
    }

    func setForegrounded(_ foregrounded: Bool) {
        isForegrounded = foregrounded
    }

    // MARK: - Semi-Auto Intent Builder & Order Execution

    func buildPreFilledIntent(
        from signal: CouncilSignal,
        accountEquity: Double
    ) throws -> OrderIntent {
        if signal.market == .spot && signal.side == .short {
            throw TradingSafetyError.spotShortBlocked
        }
        guard !signal.isVetoed, signal.side != .neutral else {
            throw TradingSafetyError.invalidPriceGeometry
        }
        guard let plan = signal.tradePlan else {
            throw TradingSafetyError.missingStopLossOrTakeProfit
        }
        guard plan.stopLoss.isFinite, plan.stopLoss > 0,
              plan.tp1.isFinite, plan.tp1 > 0 else {
            throw TradingSafetyError.missingStopLossOrTakeProfit
        }
        guard plan.tp2.isFinite, plan.tp2 >= 0,
              plan.tp3.isFinite, plan.tp3 >= 0 else {
            throw TradingSafetyError.invalidPriceGeometry
        }

        let sizingMaxLeverage = (signal.market == .spot && safetyConfig.maxLeverage.isFinite) ? min(1.0, safetyConfig.maxLeverage) : safetyConfig.maxLeverage
        let sizing = try TradingSafetyController.computePositionSizing(
            equity: accountEquity,
            riskPercent: safetyConfig.riskPercent,
            entry: plan.entry,
            stopLoss: plan.stopLoss,
            maxLeverage: sizingMaxLeverage
        )

        let optionalTP2: Double? = plan.tp2 > 0 ? plan.tp2 : nil
        let optionalTP3: Double? = plan.tp3 > 0 ? plan.tp3 : nil
        let leverage: Double
        if signal.market == .spot {
            leverage = sizingMaxLeverage
        } else if safetyConfig.maxLeverage < 1.0 {
            leverage = min(safetyConfig.maxLeverage, sizing.effectiveLeverage)
        } else {
            leverage = min(safetyConfig.maxLeverage, max(1.0, ceil(sizing.effectiveLeverage)))
        }

        let intent = OrderIntent(
            symbol: signal.symbol,
            market: signal.market,
            side: signal.side,
            quantity: sizing.quantity,
            entryPrice: plan.entry,
            stopLoss: plan.stopLoss,
            tp1: plan.tp1,
            tp2: optionalTP2,
            tp3: optionalTP3,
            leverage: leverage
        )
        try TradingSafetyController.validateOrderIntent(intent, market: signal.market, config: safetyConfig)
        return intent
    }

    @discardableResult
    func executeSemiAuto(
        intent: OrderIntent,
        exchange: TradingExchange? = nil,
        environment: TradingEnvironment? = nil,
        disciplineStatus: GuardStatus = .clear
    ) async -> Result<LiveOrderReceipt, TradingSafetyError> {
        let targetExchange = exchange ?? selectedExchange
        if environment == nil && safetyController.mode != executionMode {
            if !Self.isPermittedModeDowngrade(from: executionMode, to: safetyController.mode) {
                syncStateFromController()
                let err = TradingSafetyError.exchangeError(
                    code: -1,
                    message: "Paper environment cannot execute live or testnet exchange orders."
                )
                lastError = err.localizedDescription
                return .failure(err)
            }
            syncStateFromController()
        }
        let targetEnvironment = resolvedEnvironment(explicit: environment, targetExchange: targetExchange)
        let liveCacheKey = Self.reportKey(exchange: targetExchange, environment: .live)
        if targetEnvironment == .live {
            if let liveError = verifyAuditedLiveCredentials(exchange: targetExchange) {
                return .failure(liveError)
            }
        }
        let startLiveHash = auditedCredentialHashes[liveCacheKey]
        let expectedLiveFingerprint: String? = (targetEnvironment == .live) ? startLiveHash : nil
        let startGen = securityGeneration
        let startCredsVersion = settings.credentialsVersion
        let explicitEnv = environment
        let preFlightSecrets = activeSecrets(exchange: targetExchange, environment: targetEnvironment)
        let postAuthFailure = SemiAutoPostAuthFailure()

        activeOrderCount += 1
        isExecutingOrder = activeOrderCount > 0
        lastError = nil
        defer {
            activeOrderCount = max(0, activeOrderCount - 1)
            isExecutingOrder = activeOrderCount > 0
            auditLog = executor.auditLog
            syncStateFromController()
        }

        do {
            let receipt = try await executor.executeSemiAutoInternal(
                intent: intent,
                exchange: targetExchange,
                environment: targetEnvironment,
                disciplineStatus: disciplineStatus,
                config: safetyConfig,
                postAuthValidator: { [weak self] in
                    guard let self else { return false }
                    return await self.isSemiAutoStateStillValid(
                        startGen: startGen,
                        startCredsVersion: startCredsVersion,
                        explicitEnvironment: explicitEnv,
                        targetExchange: targetExchange,
                        targetEnvironment: targetEnvironment,
                        failureBox: postAuthFailure
                    )
                },
                expectedCredentialFingerprint: expectedLiveFingerprint
            )
            receipts.insert(receipt, at: 0)
            lastStatusMessage = "Executed \(targetEnvironment.badgeText) \(receipt.side.label) \(receipt.symbol)."
            return .success(receipt)
        } catch let safetyError as TradingSafetyError {
            if targetEnvironment == .live,
               postAuthFailure.error == nil,
               safetyError == .missingCredentials {
                if !postAuthFailure.validatorInvoked,
                   let startLiveHash,
                   auditedCredentialHashes[liveCacheKey] == startLiveHash {
                    let verifyErr = verifyAuditedLiveCredentials(exchange: targetExchange)
                    if verifyErr != .missingCredentials {
                        failClosedLiveAuditState(exchange: targetExchange)
                    }
                } else if targetExchange == selectedExchange && (executionMode.isLive || safetyController.mode.isLive) {
                    _ = verifyAuditedLiveCredentials(exchange: targetExchange)
                }
            }
            let effectiveError = (safetyError == .missingCredentials ? (postAuthFailure.error ?? safetyError) : safetyError)
            let secrets = mergedSecrets(preFlightSecrets, exchange: targetExchange, environment: targetEnvironment)
            let safeError = sanitizeSafetyError(effectiveError, secrets: secrets)
            lastError = TradingFormatting.sanitizeErrorMessage(safeError.localizedDescription, secrets: secrets)
            return .failure(safeError)
        } catch {
            let secrets = mergedSecrets(preFlightSecrets, exchange: targetExchange, environment: targetEnvironment)
            let safeMessage = TradingFormatting.sanitizeErrorMessage(error.localizedDescription, secrets: secrets)
            let wrapped = TradingSafetyError.exchangeError(code: -1, message: safeMessage)
            lastError = wrapped.localizedDescription
            return .failure(wrapped)
        }
    }

    @discardableResult
    func executeFullAuto(
        signal: CouncilSignal,
        accountEquity: Double,
        disciplineStatus: GuardStatus,
        exchange: TradingExchange? = nil,
        environment: TradingEnvironment? = nil
    ) async -> Result<LiveOrderReceipt, TradingSafetyError> {
        let targetExchange = exchange ?? selectedExchange
        if environment == nil && safetyController.mode != executionMode {
            let previousMode = executionMode
            if !Self.isPermittedModeDowngrade(from: previousMode, to: safetyController.mode) {
                syncStateFromController()
                let err: TradingSafetyError = (previousMode == .paper)
                    ? .exchangeError(
                        code: -1,
                        message: "Paper environment cannot execute live or testnet exchange orders."
                    )
                    : .autoTradingPaused
                lastError = err.localizedDescription
                return .failure(err)
            }
            syncStateFromController()
        }
        let targetEnvironment = resolvedEnvironment(explicit: environment, targetExchange: targetExchange)
        if environment == nil,
           targetExchange == selectedExchange,
           targetEnvironment != .paper,
           (!executionMode.isFullAuto || !safetyController.mode.isFullAuto) {
            lastError = TradingSafetyError.autoTradingPaused.localizedDescription
            syncStateFromController()
            return .failure(.autoTradingPaused)
        }
        let liveCacheKey = Self.reportKey(exchange: targetExchange, environment: .live)
        if targetEnvironment == .live {
            if let liveError = verifyAuditedLiveCredentials(exchange: targetExchange) {
                return .failure(liveError)
            }
        }
        let startLiveHash = auditedCredentialHashes[liveCacheKey]
        let expectedLiveFingerprint: String? = (targetEnvironment == .live) ? startLiveHash : nil
        let preFlightSecrets = activeSecrets(exchange: targetExchange, environment: targetEnvironment)

        activeOrderCount += 1
        isExecutingOrder = activeOrderCount > 0
        lastError = nil
        defer {
            activeOrderCount = max(0, activeOrderCount - 1)
            isExecutingOrder = activeOrderCount > 0
            auditLog = executor.auditLog
            syncStateFromController()
        }

        let matchingPositions = livePositions.filter {
            $0.exchange == targetExchange && $0.environment == targetEnvironment
        }
        let openSymbols = Set(matchingPositions.map(\.symbol))
        do {
            let receipt = try await executor.executeFullAutoInternal(
                signal: signal,
                exchange: targetExchange,
                environment: targetEnvironment,
                accountEquity: accountEquity,
                isForegrounded: isForegrounded,
                isEmergencyPaused: isEmergencyPaused,
                disciplineStatus: disciplineStatus,
                openPositionsCount: matchingPositions.count,
                existingSymbols: openSymbols,
                config: safetyConfig,
                expectedCredentialFingerprint: expectedLiveFingerprint
            )
            receipts.insert(receipt, at: 0)
            lastStatusMessage = "Auto-executed \(targetEnvironment.badgeText) \(receipt.side.label) \(receipt.symbol)."
            return .success(receipt)
        } catch let safetyError as TradingSafetyError {
            if targetEnvironment == .live,
               safetyError == .missingCredentials {
                if let startLiveHash,
                   auditedCredentialHashes[liveCacheKey] == startLiveHash {
                    let verifyErr = verifyAuditedLiveCredentials(exchange: targetExchange)
                    if verifyErr != .missingCredentials {
                        failClosedLiveAuditState(exchange: targetExchange)
                    }
                } else if targetExchange == selectedExchange && (executionMode.isLive || safetyController.mode.isLive) {
                    _ = verifyAuditedLiveCredentials(exchange: targetExchange)
                }
            }
            let secrets = mergedSecrets(preFlightSecrets, exchange: targetExchange, environment: targetEnvironment)
            let safeError = sanitizeSafetyError(safetyError, secrets: secrets)
            lastError = TradingFormatting.sanitizeErrorMessage(safeError.localizedDescription, secrets: secrets)
            return .failure(safeError)
        } catch {
            let secrets = mergedSecrets(preFlightSecrets, exchange: targetExchange, environment: targetEnvironment)
            let safeMessage = TradingFormatting.sanitizeErrorMessage(error.localizedDescription, secrets: secrets)
            let wrapped = TradingSafetyError.exchangeError(code: -1, message: safeMessage)
            lastError = wrapped.localizedDescription
            return .failure(wrapped)
        }
    }

    // MARK: - Positions & Discipline Guard Bridge

    func refreshPositions(
        exchange: TradingExchange? = nil,
        environment: TradingEnvironment? = nil
    ) async {
        let targetExchange = exchange ?? selectedExchange
        if safetyController.mode != executionMode {
            syncStateFromController()
        }
        let targetEnvironment = resolvedEnvironment(explicit: environment, targetExchange: targetExchange)

        guard targetExchange == selectedExchange else {
            return
        }
        if executionMode != .paper && targetEnvironment != executionMode.environment {
            return
        }

        guard targetEnvironment != .paper else {
            clearAllLivePositions()
            return
        }

        let liveCacheKey = Self.reportKey(exchange: targetExchange, environment: .live)
        let startCreds: (key: String, secret: String)
        let startLiveHash: String?
        if targetEnvironment == .live {
            switch verifyAuditedLiveCredentialPair(exchange: targetExchange) {
            case .success(let verifiedCreds):
                startCreds = verifiedCreds
                startLiveHash = auditedCredentialHashes[liveCacheKey]
            case .failure:
                return
            }
        } else {
            startLiveHash = nil
            guard let pair = trimmedCredentialPair(exchange: targetExchange, environment: targetEnvironment) else {
                lastError = TradingSafetyError.missingCredentials.localizedDescription
                return
            }
            startCreds = pair
        }

        let preFlightSecrets = [startCreds.secret]
        let startedInPaper = (executionMode == .paper)
        let startGen = securityGeneration

        refreshSequence &+= 1
        let seq = refreshSequence

        activeRefreshCount += 1
        isRefreshingPositions = activeRefreshCount > 0
        lastError = nil
        defer {
            activeRefreshCount = max(0, activeRefreshCount - 1)
            isRefreshingPositions = activeRefreshCount > 0
        }

        do {
            let fetched: [ExchangePosition]
            switch targetExchange {
            case .binance:
                fetched = try await binanceClient.fetchPositions(
                    apiKey: startCreds.key,
                    apiSecret: startCreds.secret,
                    environment: targetEnvironment
                )
            case .bybit:
                fetched = try await bybitClient.fetchPositions(
                    apiKey: startCreds.key,
                    apiSecret: startCreds.secret,
                    environment: targetEnvironment
                )
            }
            let isCurrentRefresh = (refreshSequence == seq
                && securityGeneration == startGen
                && selectedExchange == targetExchange)
            if !isCurrentRefresh {
                if targetEnvironment == .live,
                   executionMode.isLive || safetyController.mode.isLive,
                   selectedExchange == targetExchange,
                   let startLiveHash,
                   auditedCredentialHashes[liveCacheKey] == startLiveHash {
                    _ = verifyAuditedLiveCredentials(exchange: targetExchange)
                }
                return
            }
            if safetyController.mode != executionMode {
                if !Self.isPermittedModeDowngrade(from: executionMode, to: safetyController.mode) {
                    syncStateFromController()
                    return
                }
                syncStateFromController()
            }
            let modeStillValid: Bool
            if executionMode == .paper {
                modeStillValid = (startedInPaper && environment != nil && safetyController.mode == .paper)
            } else {
                modeStillValid = (executionMode.environment == targetEnvironment
                    && safetyController.mode.environment == targetEnvironment)
            }
            guard modeStillValid, refreshSequence == seq else {
                return
            }
            let nowCreds: (key: String, secret: String)
            if targetEnvironment == .live {
                switch verifyAuditedLiveCredentialPair(exchange: targetExchange) {
                case .success(let verifiedNow):
                    nowCreds = verifiedNow
                case .failure:
                    return
                }
            } else {
                guard let pair = trimmedCredentialPair(exchange: targetExchange, environment: targetEnvironment) else {
                    return
                }
                nowCreds = pair
            }
            guard nowCreds.key == startCreds.key,
                  nowCreds.secret == startCreds.secret else {
                return
            }
            livePositions = fetched
            let now = Date()
            let activeIDs = Set(fetched.map(\.id))
            positionFirstSeenAt = positionFirstSeenAt.filter { activeIDs.contains($0.key) }
            for position in fetched where positionFirstSeenAt[position.id] == nil {
                positionFirstSeenAt[position.id] = now
            }
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled {
                return
            }
            let isCurrentRefresh = (refreshSequence == seq
                && securityGeneration == startGen
                && selectedExchange == targetExchange)
            if targetEnvironment == .live,
               selectedExchange == targetExchange,
               (isCurrentRefresh
                   || ((executionMode.isLive || safetyController.mode.isLive)
                       && startLiveHash != nil
                       && auditedCredentialHashes[liveCacheKey] == startLiveHash)) {
                _ = verifyAuditedLiveCredentials(exchange: targetExchange)
            }
            if refreshSequence == seq && securityGeneration == startGen && selectedExchange == targetExchange {
                let secrets = mergedSecrets(preFlightSecrets, exchange: targetExchange, environment: targetEnvironment)
                lastError = TradingFormatting.sanitizeErrorMessage(error.localizedDescription, secrets: secrets)
            }
        }
    }

    /// Records a closed live/testnet trade outcome (deduplicating/updating by `id`) so
    /// `DisciplineGuard` enforces consecutive-loss tilt locks and daily loss caps across real trades.
    func recordClosedOutcome(_ outcome: TradeOutcomeSummary) {
        if let existingIndex = closedOutcomes.firstIndex(where: { $0.id == outcome.id }) {
            closedOutcomes[existingIndex] = outcome
        } else {
            closedOutcomes.append(outcome)
        }
    }

    /// Convenience helper constructing and recording a closed `TradeOutcomeSummary`.
    func recordClosedTrade(
        id: UUID = UUID(),
        symbol: String,
        side: SignalSide,
        openedAt: Date,
        closedAt: Date = Date(),
        realizedPnL: Double,
        environment: TradingEnvironment? = nil
    ) {
        let outcome = TradeOutcomeSummary(
            id: id,
            symbol: symbol,
            side: side,
            openedAt: openedAt,
            closedAt: closedAt,
            realizedPnL: realizedPnL,
            isOpen: false,
            modeTag: (environment ?? executionMode.environment).badgeText
        )
        recordClosedOutcome(outcome)
    }

    /// Exports live/testnet execution records into mode-agnostic `TradeOutcomeSummary` values
    /// so `DisciplineGuard` tracks realized losses and trade velocity alongside paper trades.
    func exportTradeOutcomes() -> [TradeOutcomeSummary] {
        var outcomes: [TradeOutcomeSummary] = closedOutcomes
        let closedIDs = Set(closedOutcomes.map(\.id))

        let openReceipts = receipts.filter { !closedIDs.contains($0.id) }
        for receipt in openReceipts {
            outcomes.append(
                TradeOutcomeSummary(
                    id: receipt.id,
                    symbol: receipt.symbol,
                    side: receipt.side,
                    openedAt: receipt.createdAt,
                    closedAt: nil,
                    realizedPnL: 0,
                    isOpen: true,
                    modeTag: receipt.environment.badgeText
                )
            )
        }

        let receiptKeys = Set(openReceipts.map { "\($0.environment.badgeText):\($0.symbol.uppercased())" })
        for position in livePositions {
            let key = "\(position.environment.badgeText):\(position.symbol.uppercased())"
            if !receiptKeys.contains(key) {
                outcomes.append(
                    TradeOutcomeSummary(
                        id: UUID(),
                        symbol: position.symbol,
                        side: position.side,
                        openedAt: firstSeenDate(for: position.id),
                        closedAt: nil,
                        realizedPnL: position.unrealizedPnL,
                        isOpen: true,
                        modeTag: position.environment.badgeText
                    )
                )
            }
        }
        return outcomes
    }

    // MARK: - Private Sync & Persistence Helpers

    private func resolvedEnvironment(
        explicit environment: TradingEnvironment?,
        targetExchange: TradingExchange
    ) -> TradingEnvironment {
        if let environment {
            return environment
        }
        guard targetExchange == selectedExchange else {
            return .paper
        }
        let controllerMode = safetyController.mode
        if executionMode == .paper || controllerMode == .paper {
            return .paper
        }
        if controllerMode != executionMode
            && !Self.isPermittedModeDowngrade(from: executionMode, to: controllerMode) {
            return .paper
        }
        return controllerMode.environment
    }

    private func invalidateAuditAndDowngradeIfNeeded(
        exchange: TradingExchange,
        environment: TradingEnvironment,
        cacheKey: String
    ) {
        _ = bumpAuditSequence(exchange: exchange, environment: environment)
        securityGeneration &+= 1
        permissionReports.removeValue(forKey: cacheKey)
        auditedCredentialHashes.removeValue(forKey: cacheKey)
        if lastPermissionReport?.exchange == exchange && lastPermissionReport?.environment == environment {
            lastPermissionReport = nil
        }
        if environment == .testnet {
            validatedTestnetExchanges.remove(exchange)
            if exchange == selectedExchange {
                safetyController.testnetValidated = false
                testnetValidated = false
            }
        }
        if executionMode.environment == environment
            || safetyController.mode.environment == environment
            || (environment == .testnet && (executionMode.isLive || safetyController.mode.isLive)) {
            safetyController.mode = .paper
            clearAllLivePositions()
            syncStateFromController()
        }
    }

    private func trimmedCredentialPair(
        exchange: TradingExchange,
        environment: TradingEnvironment
    ) -> (key: String, secret: String)? {
        guard environment != .paper else { return nil }
        let key = (secretStore.get(Keychain.Account.tradingAPIKey(exchange: exchange, environment: environment)) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = (secretStore.get(Keychain.Account.tradingAPISecret(exchange: exchange, environment: environment)) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !secret.isEmpty else { return nil }
        return (key, secret)
    }

    private func isSemiAutoStateStillValid(
        startGen: UInt64,
        startCredsVersion: Int,
        explicitEnvironment: TradingEnvironment?,
        targetExchange: TradingExchange,
        targetEnvironment: TradingEnvironment,
        failureBox: SemiAutoPostAuthFailure
    ) -> Bool {
        failureBox.validatorInvoked = true
        guard securityGeneration == startGen,
              settings.credentialsVersion == startCredsVersion else {
            return false
        }
        if explicitEnvironment == nil {
            let controllerMode = safetyController.mode
            if controllerMode != executionMode
                && !Self.isPermittedModeDowngrade(from: executionMode, to: controllerMode) {
                syncStateFromController()
                return false
            }
            guard selectedExchange == targetExchange,
                  executionMode.environment == targetEnvironment,
                  controllerMode.environment == targetEnvironment else {
                return false
            }
            if targetEnvironment == .live,
               let liveError = verifyAuditedLiveCredentials(exchange: targetExchange) {
                failureBox.error = liveError
                return false
            }
        } else if targetEnvironment == .live,
                  let liveError = verifyAuditedLiveCredentials(exchange: targetExchange) {
            failureBox.error = liveError
            return false
        }
        return true
    }

    private func activeSecrets(exchange: TradingExchange, environment: TradingEnvironment) -> [String] {
        guard environment != .paper else { return [] }
        let account = Keychain.Account.tradingAPISecret(exchange: exchange, environment: environment)
        var collected: [String] = []
        for candidate in [secretStore.get(account), executor.secretStore.get(account)] {
            if let raw = candidate,
               !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !collected.contains(raw) {
                collected.append(raw)
            }
        }
        return collected
    }

    private func mergedSecrets(
        _ initial: [String],
        exchange: TradingExchange,
        environment: TradingEnvironment
    ) -> [String] {
        var secrets: [String] = []
        for candidate in initial + activeSecrets(exchange: exchange, environment: environment) {
            if !candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !secrets.contains(candidate) {
                secrets.append(candidate)
            }
        }
        return secrets
    }

    private func sanitizeSafetyError(
        _ error: TradingSafetyError,
        secrets: [String]
    ) -> TradingSafetyError {
        guard !secrets.isEmpty else { return error }
        switch error {
        case .exchangeError(let code, let message):
            return .exchangeError(code: code, message: TradingFormatting.redactSecrets(message, secrets: secrets))
        case .slAttachFailedEmergencyClosed(let detail):
            return .slAttachFailedEmergencyClosed(TradingFormatting.redactSecrets(detail, secrets: secrets))
        case .biometricFailed(let reason):
            return .biometricFailed(TradingFormatting.redactSecrets(reason, secrets: secrets))
        default:
            return error
        }
    }

    private func firstSeenDate(for positionID: String) -> Date {
        if let existing = positionFirstSeenAt[positionID] {
            return existing
        }
        let now = Date()
        positionFirstSeenAt[positionID] = now
        return now
    }

    private func syncStateFromController(allowedTarget: ExecutionMode? = nil) {
        let controllerMode = safetyController.mode
        if controllerMode != executionMode {
            if let allowedTarget, allowedTarget == controllerMode {
                if controllerMode.environment != executionMode.environment {
                    clearAllLivePositions()
                }
                executionMode = controllerMode
            } else if Self.isPermittedModeDowngrade(from: executionMode, to: controllerMode) {
                if controllerMode.environment != executionMode.environment {
                    clearAllLivePositions()
                }
                executionMode = controllerMode
            } else {
                safetyController.mode = .paper
                securityGeneration &+= 1
                clearAllLivePositions()
                executionMode = .paper
            }
        }
        isEmergencyPaused = safetyController.isEmergencyPaused
        testnetValidated = safetyController.testnetValidated
        settings.autoTradingEnabled = executionMode.isFullAuto && !isEmergencyPaused
    }

    private func failClosedLiveAuditState(exchange: TradingExchange) {
        let liveCacheKey = Self.reportKey(exchange: exchange, environment: .live)
        _ = bumpAuditSequence(exchange: exchange, environment: .live)
        securityGeneration &+= 1
        permissionReports.removeValue(forKey: liveCacheKey)
        auditedCredentialHashes.removeValue(forKey: liveCacheKey)
        if lastPermissionReport?.exchange == exchange && lastPermissionReport?.environment == .live {
            lastPermissionReport = nil
        }
        if exchange == selectedExchange {
            safetyController.mode = .paper
            clearAllLivePositions()
        }
        syncStateFromController()
    }

    private func persistSafetyConfig() {
        if let data = try? JSONEncoder().encode(safetyConfig) {
            defaults.set(data, forKey: StorageKeys.safetyConfig)
        }
    }

    private func verifyAuditedLiveCredentials(exchange: TradingExchange) -> TradingSafetyError? {
        switch verifyAuditedLiveCredentialPair(exchange: exchange) {
        case .success:
            return nil
        case .failure(let error):
            return error
        }
    }

    private func verifyAuditedLiveCredentialPair(
        exchange: TradingExchange
    ) -> Result<(key: String, secret: String), TradingSafetyError> {
        let liveCacheKey = Self.reportKey(exchange: exchange, environment: .live)
        let verifiedLiveCreds: (key: String, secret: String)?
        if let report = permissionReport(exchange: exchange, environment: .live),
           report.passedSafetyCheck,
           let expectedHash = auditedCredentialHashes[liveCacheKey],
           let currentCreds = trimmedCredentialPair(exchange: exchange, environment: .live),
           Self.credentialFingerprint(key: currentCreds.key, secret: currentCreds.secret) == expectedHash {
            verifiedLiveCreds = currentCreds
        } else {
            verifiedLiveCreds = nil
        }

        guard let liveCreds = verifiedLiveCreds else {
            _ = bumpAuditSequence(exchange: exchange, environment: .live)
            securityGeneration &+= 1
            permissionReports.removeValue(forKey: liveCacheKey)
            auditedCredentialHashes.removeValue(forKey: liveCacheKey)
            if lastPermissionReport?.exchange == exchange && lastPermissionReport?.environment == .live {
                lastPermissionReport = nil
            }
            if exchange == selectedExchange && (executionMode.isLive || safetyController.mode.isLive) {
                safetyController.mode = .paper
                clearAllLivePositions()
            }
            syncStateFromController()
            lastError = TradingSafetyError.missingCredentials.localizedDescription
            return .failure(.missingCredentials)
        }

        let isTestnetStillValid = (exchange == selectedExchange)
            ? safetyController.testnetValidated
            : validatedTestnetExchanges.contains(exchange)
        if !isTestnetStillValid {
            validatedTestnetExchanges.remove(exchange)
            securityGeneration &+= 1
            if exchange == selectedExchange && (executionMode.isLive || safetyController.mode.isLive) {
                safetyController.mode = .paper
                clearAllLivePositions()
            }
            syncStateFromController()
            lastError = TradingSafetyError.testnetNotValidated.localizedDescription
            return .failure(.testnetNotValidated)
        }

        let testnetCacheKey = Self.reportKey(exchange: exchange, environment: .testnet)
        if let expectedTestnetHash = auditedCredentialHashes[testnetCacheKey] {
            let testnetMatches: Bool
            if let tnCreds = trimmedCredentialPair(exchange: exchange, environment: .testnet) {
                testnetMatches = Self.credentialFingerprint(key: tnCreds.key, secret: tnCreds.secret) == expectedTestnetHash
            } else {
                testnetMatches = false
            }
            if !testnetMatches {
                _ = bumpAuditSequence(exchange: exchange, environment: .testnet)
                permissionReports.removeValue(forKey: testnetCacheKey)
                auditedCredentialHashes.removeValue(forKey: testnetCacheKey)
                if lastPermissionReport?.exchange == exchange && lastPermissionReport?.environment == .testnet {
                    lastPermissionReport = nil
                }
                validatedTestnetExchanges.remove(exchange)
                if exchange == selectedExchange {
                    safetyController.testnetValidated = false
                }
                securityGeneration &+= 1
                if exchange == selectedExchange && (executionMode.isLive || safetyController.mode.isLive) {
                    safetyController.mode = .paper
                    clearAllLivePositions()
                }
                syncStateFromController()
                lastError = TradingSafetyError.testnetNotValidated.localizedDescription
                return .failure(.testnetNotValidated)
            }
        }

        return .success(liveCreds)
    }

    private func clearPositions(exchange: TradingExchange, environment: TradingEnvironment) {
        let removedIDs = Set(
            livePositions
                .filter { $0.exchange == exchange && $0.environment == environment }
                .map(\.id)
        )
        guard !removedIDs.isEmpty else { return }
        livePositions.removeAll { removedIDs.contains($0.id) }
        for id in removedIDs {
            positionFirstSeenAt.removeValue(forKey: id)
        }
        refreshSequence &+= 1
    }

    private func clearAllLivePositions() {
        livePositions = []
        positionFirstSeenAt.removeAll()
        refreshSequence &+= 1
    }

    @discardableResult
    private func bumpAuditSequence(exchange: TradingExchange, environment: TradingEnvironment) -> UInt64 {
        let cacheKey = Self.reportKey(exchange: exchange, environment: environment)
        let next = (auditSequences[cacheKey] ?? 0) &+ 1
        auditSequences[cacheKey] = next
        return next
    }

    private static func isPermittedModeDowngrade(from current: ExecutionMode, to candidate: ExecutionMode) -> Bool {
        if candidate == .paper { return true }
        switch (current, candidate) {
        case (.liveGuardedFullAuto, .liveSemiAuto),
             (.liveGuardedFullAuto, .testnetSemiAuto),
             (.liveGuardedFullAuto, .testnetFullAuto),
             (.liveSemiAuto, .testnetSemiAuto),
             (.testnetFullAuto, .testnetSemiAuto):
            return true
        default:
            return false
        }
    }

    private static func reportKey(exchange: TradingExchange, environment: TradingEnvironment) -> String {
        "\(exchange.rawValue).\(environment.rawValue)"
    }

    private static func credentialFingerprint(key: String, secret: String) -> String {
        TradingValidation.credentialFingerprint(key: key, secret: secret)
    }
}
