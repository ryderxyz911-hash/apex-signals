import Foundation

/// Thread-safe, non-`@MainActor` order execution engine coordinating safety validation,
/// Keychain credential lookup, Face ID confirmation (Semi-auto), exchange dispatch,
/// emergency pause latching on SL fail-safe, and secret-scrubbed audit logging.
final class OrderExecutor: @unchecked Sendable {
    let binanceClient: BinanceTradingClient
    let bybitClient: BybitTradingClient
    let secretStore: any SecretStore
    let biometric: any BiometricAuthenticating
    let safetyController: TradingSafetyController

    private let lock = NSLock()
    private var _auditLog: [ExecutionAuditEntry] = []

    init(
        binanceClient: BinanceTradingClient = BinanceTradingClient(),
        bybitClient: BybitTradingClient = BybitTradingClient(),
        secretStore: any SecretStore = KeychainSecretStore(),
        biometric: any BiometricAuthenticating = SystemBiometricAuthenticator(),
        safetyController: TradingSafetyController = TradingSafetyController()
    ) {
        self.binanceClient = binanceClient
        self.bybitClient = bybitClient
        self.secretStore = secretStore
        self.biometric = biometric
        self.safetyController = safetyController
    }

    var auditLog: [ExecutionAuditEntry] {
        withLock { _auditLog }
    }

    func clearAuditLog() {
        withLock { _auditLog.removeAll() }
    }

    // MARK: - Semi-Auto Execution (Face ID Per Trade)

    func executeSemiAuto(
        intent: OrderIntent,
        exchange: TradingExchange,
        environment: TradingEnvironment,
        disciplineStatus: GuardStatus = .clear
    ) async throws -> LiveOrderReceipt {
        try await executeSemiAutoInternal(
            intent: intent,
            exchange: exchange,
            environment: environment,
            disciplineStatus: disciplineStatus,
            config: TradingSafetyConfig(),
            postAuthValidator: nil,
            expectedCredentialFingerprint: nil
        )
    }

    func executeSemiAuto(
        intent: OrderIntent,
        exchange: TradingExchange,
        environment: TradingEnvironment,
        disciplineStatus: GuardStatus,
        config: TradingSafetyConfig
    ) async throws -> LiveOrderReceipt {
        try await executeSemiAutoInternal(
            intent: intent,
            exchange: exchange,
            environment: environment,
            disciplineStatus: disciplineStatus,
            config: config,
            postAuthValidator: nil,
            expectedCredentialFingerprint: nil
        )
    }

    func executeSemiAutoInternal(
        intent: OrderIntent,
        exchange: TradingExchange,
        environment: TradingEnvironment,
        disciplineStatus: GuardStatus = .clear,
        config: TradingSafetyConfig = TradingSafetyConfig(),
        postAuthValidator: (@Sendable () async -> Bool)? = nil,
        expectedCredentialFingerprint: String? = nil
    ) async throws -> LiveOrderReceipt {
        let resolvedMode = auditMode(for: environment, isFullAuto: false)

        if case .locked(let reason, _) = disciplineStatus {
            let error = TradingSafetyError.disciplineGuardLocked(reason)
            appendAudit(
                exchange: exchange,
                environment: environment,
                mode: resolvedMode,
                symbol: intent.symbol,
                market: intent.market,
                side: intent.side,
                action: "semiAuto.blocked",
                succeeded: false,
                detail: error.localizedDescription,
                orderId: nil,
                secrets: []
            )
            throw error
        }

        do {
            try TradingSafetyController.validateOrderIntent(intent, market: intent.market, config: config)
        } catch {
            appendAudit(
                exchange: exchange,
                environment: environment,
                mode: resolvedMode,
                symbol: intent.symbol,
                market: intent.market,
                side: intent.side,
                action: "semiAuto.validationFailed",
                succeeded: false,
                detail: error.localizedDescription,
                orderId: nil,
                secrets: []
            )
            throw error
        }

        guard environment != .paper else {
            let error = TradingSafetyError.exchangeError(
                code: -1,
                message: "Paper environment cannot execute live or testnet exchange orders."
            )
            appendAudit(
                exchange: exchange,
                environment: environment,
                mode: resolvedMode,
                symbol: intent.symbol,
                market: intent.market,
                side: intent.side,
                action: "semiAuto.paperBlocked",
                succeeded: false,
                detail: error.localizedDescription,
                orderId: nil,
                secrets: []
            )
            throw error
        }

        let creds: (key: String, secret: String)
        do {
            creds = try loadCredentials(exchange: exchange, environment: environment)
        } catch {
            appendAudit(
                exchange: exchange,
                environment: environment,
                mode: resolvedMode,
                symbol: intent.symbol,
                market: intent.market,
                side: intent.side,
                action: "semiAuto.missingCredentials",
                succeeded: false,
                detail: error.localizedDescription,
                orderId: nil,
                secrets: []
            )
            throw error
        }

        if let expectedCredentialFingerprint,
           TradingValidation.credentialFingerprint(key: creds.key, secret: creds.secret) != expectedCredentialFingerprint {
            let error = TradingSafetyError.missingCredentials
            appendAudit(
                exchange: exchange,
                environment: environment,
                mode: resolvedMode,
                symbol: intent.symbol,
                market: intent.market,
                side: intent.side,
                action: "semiAuto.credentialsChanged",
                succeeded: false,
                detail: "Credentials changed or no longer match the audited API key before Face ID confirmation.",
                orderId: nil,
                secrets: auditSecrets(initialSecret: creds.secret, exchange: exchange, environment: environment)
            )
            throw error
        }

        let authReason = "Confirm \(environment.badgeText) \(intent.side.label) \(intent.symbol) on \(exchange.displayName)."
        let authResult = await biometric.authenticate(reason: authReason)
        if case .failure(let authError) = authResult {
            let secrets = auditSecrets(initialSecret: creds.secret, exchange: exchange, environment: environment)
            let safeAuthError = sanitizeError(authError, secrets: secrets)
            appendAudit(
                exchange: exchange,
                environment: environment,
                mode: resolvedMode,
                symbol: intent.symbol,
                market: intent.market,
                side: intent.side,
                action: "semiAuto.biometricRejected",
                succeeded: false,
                detail: safeAuthError.localizedDescription,
                orderId: nil,
                secrets: secrets
            )
            throw safeAuthError
        }

        let postAuthCreds = try? loadCredentials(exchange: exchange, environment: environment)
        let postAuthFingerprintMatches: Bool
        if let postAuthCreds {
            if let expectedCredentialFingerprint {
                postAuthFingerprintMatches =
                    TradingValidation.credentialFingerprint(key: postAuthCreds.key, secret: postAuthCreds.secret) == expectedCredentialFingerprint
            } else {
                postAuthFingerprintMatches = true
            }
        } else {
            postAuthFingerprintMatches = false
        }
        guard let postAuthCreds,
              postAuthCreds.key == creds.key,
              postAuthCreds.secret == creds.secret,
              postAuthFingerprintMatches else {
            let error = TradingSafetyError.missingCredentials
            appendAudit(
                exchange: exchange,
                environment: environment,
                mode: resolvedMode,
                symbol: intent.symbol,
                market: intent.market,
                side: intent.side,
                action: "semiAuto.credentialsChanged",
                succeeded: false,
                detail: "Credentials changed or were removed during Face ID confirmation.",
                orderId: nil,
                secrets: auditSecrets(initialSecret: creds.secret, exchange: exchange, environment: environment)
            )
            throw error
        }

        if let postAuthValidator {
            let stillValid = await postAuthValidator()
            guard stillValid else {
                let error = TradingSafetyError.missingCredentials
                appendAudit(
                    exchange: exchange,
                    environment: environment,
                    mode: resolvedMode,
                    symbol: intent.symbol,
                    market: intent.market,
                    side: intent.side,
                    action: "semiAuto.stateInvalidated",
                    succeeded: false,
                    detail: "Trading mode, exchange, or credentials changed during Face ID confirmation.",
                    orderId: nil,
                    secrets: auditSecrets(initialSecret: creds.secret, exchange: exchange, environment: environment)
                )
                throw error
            }
        }

        do {
            let receipt = try await dispatchOrder(
                intent: intent,
                exchange: exchange,
                apiKey: creds.key,
                apiSecret: creds.secret,
                environment: environment,
                maxLeverage: config.maxLeverage
            )
            let summary = "Filled \(TradingFormatting.decimal(receipt.filledQuantity)) @ \(TradingFormatting.decimal(receipt.averageEntryPrice)) (SL=\(receipt.stopLossOrderId ?? "none"), TPs=\(receipt.takeProfitOrderIds.count))"
            appendAudit(
                exchange: exchange,
                environment: environment,
                mode: resolvedMode,
                symbol: receipt.symbol,
                market: receipt.market,
                side: receipt.side,
                action: "semiAuto.executed",
                succeeded: true,
                detail: summary,
                orderId: receipt.entryOrderId,
                secrets: auditSecrets(initialSecret: creds.secret, exchange: exchange, environment: environment)
            )
            return receipt
        } catch {
            if case TradingSafetyError.slAttachFailedEmergencyClosed = error {
                safetyController.pauseAutoTrading()
            }
            appendAudit(
                exchange: exchange,
                environment: environment,
                mode: resolvedMode,
                symbol: intent.symbol,
                market: intent.market,
                side: intent.side,
                action: "semiAuto.failed",
                succeeded: false,
                detail: error.localizedDescription,
                orderId: nil,
                secrets: auditSecrets(initialSecret: creds.secret, exchange: exchange, environment: environment)
            )
            throw error
        }
    }

    // MARK: - Guarded Full-Auto Execution

    func executeFullAuto(
        signal: CouncilSignal,
        exchange: TradingExchange,
        environment: TradingEnvironment,
        accountEquity: Double,
        isForegrounded: Bool,
        isEmergencyPaused: Bool,
        disciplineStatus: GuardStatus,
        openPositionsCount: Int,
        existingSymbols: Set<String>,
        config: TradingSafetyConfig
    ) async throws -> LiveOrderReceipt {
        try await executeFullAutoInternal(
            signal: signal,
            exchange: exchange,
            environment: environment,
            accountEquity: accountEquity,
            isForegrounded: isForegrounded,
            isEmergencyPaused: isEmergencyPaused,
            disciplineStatus: disciplineStatus,
            openPositionsCount: openPositionsCount,
            existingSymbols: existingSymbols,
            config: config,
            expectedCredentialFingerprint: nil
        )
    }

    func executeFullAutoInternal(
        signal: CouncilSignal,
        exchange: TradingExchange,
        environment: TradingEnvironment,
        accountEquity: Double,
        isForegrounded: Bool,
        isEmergencyPaused: Bool,
        disciplineStatus: GuardStatus,
        openPositionsCount: Int,
        existingSymbols: Set<String>,
        config: TradingSafetyConfig,
        expectedCredentialFingerprint: String? = nil
    ) async throws -> LiveOrderReceipt {
        let resolvedMode = auditMode(for: environment, isFullAuto: true)

        let gateResult = safetyController.evaluateFullAutoGate(
            signal: signal,
            isForegrounded: isForegrounded,
            isEmergencyPaused: isEmergencyPaused,
            disciplineStatus: disciplineStatus,
            openPositionsCount: openPositionsCount,
            existingSymbols: existingSymbols,
            config: config
        )
        if case .failure(let gateError) = gateResult {
            appendAudit(
                exchange: exchange,
                environment: environment,
                mode: resolvedMode,
                symbol: signal.symbol,
                market: signal.market,
                side: signal.side,
                action: "fullAuto.blocked",
                succeeded: false,
                detail: gateError.localizedDescription,
                orderId: nil,
                secrets: []
            )
            throw gateError
        }

        guard environment != .paper else {
            let error = TradingSafetyError.exchangeError(
                code: -1,
                message: "Paper environment cannot execute live or testnet exchange orders."
            )
            appendAudit(
                exchange: exchange,
                environment: environment,
                mode: resolvedMode,
                symbol: signal.symbol,
                market: signal.market,
                side: signal.side,
                action: "fullAuto.paperBlocked",
                succeeded: false,
                detail: error.localizedDescription,
                orderId: nil,
                secrets: []
            )
            throw error
        }

        guard let plan = signal.tradePlan else {
            let error = TradingSafetyError.missingStopLossOrTakeProfit
            appendAudit(
                exchange: exchange,
                environment: environment,
                mode: resolvedMode,
                symbol: signal.symbol,
                market: signal.market,
                side: signal.side,
                action: "fullAuto.missingPlan",
                succeeded: false,
                detail: error.localizedDescription,
                orderId: nil,
                secrets: []
            )
            throw error
        }

        let sizingMaxLeverage = (signal.market == .spot && config.maxLeverage.isFinite) ? min(1.0, config.maxLeverage) : config.maxLeverage
        let sizing: PositionSizingResult
        do {
            sizing = try TradingSafetyController.computePositionSizing(
                equity: accountEquity,
                riskPercent: config.riskPercent,
                entry: plan.entry,
                stopLoss: plan.stopLoss,
                maxLeverage: sizingMaxLeverage
            )
        } catch {
            appendAudit(
                exchange: exchange,
                environment: environment,
                mode: resolvedMode,
                symbol: signal.symbol,
                market: signal.market,
                side: signal.side,
                action: "fullAuto.sizingFailed",
                succeeded: false,
                detail: error.localizedDescription,
                orderId: nil,
                secrets: []
            )
            throw error
        }

        let optionalTP2: Double? = (plan.tp2.isFinite && plan.tp2 > 0) ? plan.tp2 : nil
        let optionalTP3: Double? = (plan.tp3.isFinite && plan.tp3 > 0) ? plan.tp3 : nil
        let targetLeverage: Double
        if signal.market == .spot {
            targetLeverage = sizingMaxLeverage
        } else if config.maxLeverage < 1.0 {
            targetLeverage = min(config.maxLeverage, sizing.effectiveLeverage)
        } else {
            targetLeverage = min(config.maxLeverage, max(1.0, ceil(sizing.effectiveLeverage)))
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
            leverage: targetLeverage
        )

        do {
            try TradingSafetyController.validateOrderIntent(intent, market: signal.market, config: config)
        } catch {
            appendAudit(
                exchange: exchange,
                environment: environment,
                mode: resolvedMode,
                symbol: intent.symbol,
                market: intent.market,
                side: intent.side,
                action: "fullAuto.validationFailed",
                succeeded: false,
                detail: error.localizedDescription,
                orderId: nil,
                secrets: []
            )
            throw error
        }

        let creds: (key: String, secret: String)
        do {
            creds = try loadCredentials(exchange: exchange, environment: environment)
        } catch {
            appendAudit(
                exchange: exchange,
                environment: environment,
                mode: resolvedMode,
                symbol: intent.symbol,
                market: intent.market,
                side: intent.side,
                action: "fullAuto.missingCredentials",
                succeeded: false,
                detail: error.localizedDescription,
                orderId: nil,
                secrets: []
            )
            throw error
        }

        if let expectedCredentialFingerprint,
           TradingValidation.credentialFingerprint(key: creds.key, secret: creds.secret) != expectedCredentialFingerprint {
            let error = TradingSafetyError.missingCredentials
            appendAudit(
                exchange: exchange,
                environment: environment,
                mode: resolvedMode,
                symbol: intent.symbol,
                market: intent.market,
                side: intent.side,
                action: "fullAuto.credentialsChanged",
                succeeded: false,
                detail: "Credentials changed or no longer match the audited API key before order dispatch.",
                orderId: nil,
                secrets: auditSecrets(initialSecret: creds.secret, exchange: exchange, environment: environment)
            )
            throw error
        }

        do {
            let receipt = try await dispatchOrder(
                intent: intent,
                exchange: exchange,
                apiKey: creds.key,
                apiSecret: creds.secret,
                environment: environment,
                maxLeverage: config.maxLeverage
            )
            let summary = "Auto-filled \(TradingFormatting.decimal(receipt.filledQuantity)) @ \(TradingFormatting.decimal(receipt.averageEntryPrice)) (risk $\(TradingFormatting.decimal(sizing.riskUSD, maxFractionDigits: 2)), lev \(TradingFormatting.decimal(sizing.effectiveLeverage, maxFractionDigits: 2))x)"
            appendAudit(
                exchange: exchange,
                environment: environment,
                mode: resolvedMode,
                symbol: receipt.symbol,
                market: receipt.market,
                side: receipt.side,
                action: "fullAuto.executed",
                succeeded: true,
                detail: summary,
                orderId: receipt.entryOrderId,
                secrets: auditSecrets(initialSecret: creds.secret, exchange: exchange, environment: environment)
            )
            return receipt
        } catch {
            if case TradingSafetyError.slAttachFailedEmergencyClosed = error {
                safetyController.pauseAutoTrading()
            }
            appendAudit(
                exchange: exchange,
                environment: environment,
                mode: resolvedMode,
                symbol: intent.symbol,
                market: intent.market,
                side: intent.side,
                action: "fullAuto.failed",
                succeeded: false,
                detail: error.localizedDescription,
                orderId: nil,
                secrets: auditSecrets(initialSecret: creds.secret, exchange: exchange, environment: environment)
            )
            throw error
        }
    }

    // MARK: - Internal Helpers

    private func loadCredentials(
        exchange: TradingExchange,
        environment: TradingEnvironment
    ) throws -> (key: String, secret: String) {
        let keyAccount = Keychain.Account.tradingAPIKey(exchange: exchange, environment: environment)
        let secretAccount = Keychain.Account.tradingAPISecret(exchange: exchange, environment: environment)
        let apiKey = secretStore.get(keyAccount) ?? ""
        let apiSecret = secretStore.get(secretAccount) ?? ""
        return try TradingValidation.validateCredentials(apiKey: apiKey, apiSecret: apiSecret)
    }

    private func dispatchOrder(
        intent: OrderIntent,
        exchange: TradingExchange,
        apiKey: String,
        apiSecret: String,
        environment: TradingEnvironment,
        maxLeverage: Double
    ) async throws -> LiveOrderReceipt {
        switch exchange {
        case .binance:
            return try await binanceClient.placeOrder(
                intent,
                apiKey: apiKey,
                apiSecret: apiSecret,
                environment: environment,
                maxLeverage: maxLeverage
            )
        case .bybit:
            return try await bybitClient.placeOrder(
                intent,
                apiKey: apiKey,
                apiSecret: apiSecret,
                environment: environment,
                maxLeverage: maxLeverage
            )
        }
    }

    /// Derives the audit badge mode strictly from `(environment, isFullAuto)` so explicit
    /// execution calls always log matching execution type and `"PAPER"` / `"TESTNET"` / `"LIVE"` badges.
    private func auditMode(for environment: TradingEnvironment, isFullAuto: Bool) -> ExecutionMode {
        switch environment {
        case .paper:
            return .paper
        case .testnet:
            return isFullAuto ? .testnetFullAuto : .testnetSemiAuto
        case .live:
            return isFullAuto ? .liveGuardedFullAuto : .liveSemiAuto
        }
    }

    private func auditSecrets(
        initialSecret: String,
        exchange: TradingExchange,
        environment: TradingEnvironment
    ) -> [String] {
        var collected: [String] = []
        let candidates: [String?] = [
            initialSecret,
            environment == .paper ? nil : secretStore.get(Keychain.Account.tradingAPISecret(exchange: exchange, environment: environment))
        ]
        for candidate in candidates {
            guard let raw = candidate else { continue }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if !collected.contains(raw) {
                collected.append(raw)
            }
            if trimmed != raw && !collected.contains(trimmed) {
                collected.append(trimmed)
            }
        }
        return collected
    }

    private func sanitizeError(
        _ error: TradingSafetyError,
        secrets: [String]
    ) -> TradingSafetyError {
        guard !secrets.isEmpty else { return error }
        switch error {
        case .biometricFailed(let reason):
            return .biometricFailed(TradingFormatting.redactSecrets(reason, secrets: secrets))
        case .exchangeError(let code, let message):
            return .exchangeError(code: code, message: TradingFormatting.redactSecrets(message, secrets: secrets))
        case .slAttachFailedEmergencyClosed(let detail):
            return .slAttachFailedEmergencyClosed(TradingFormatting.redactSecrets(detail, secrets: secrets))
        default:
            return error
        }
    }

    private func appendAudit(
        exchange: TradingExchange,
        environment: TradingEnvironment,
        mode: ExecutionMode,
        symbol: String,
        market: MarketType,
        side: SignalSide,
        action: String,
        succeeded: Bool,
        detail: String,
        orderId: String?,
        secrets: [String]
    ) {
        let safeDetail = TradingFormatting.sanitizeErrorMessage(detail, secrets: secrets, maxLength: 400)
        let entry = ExecutionAuditEntry(
            id: UUID(),
            timestamp: Date(),
            exchange: exchange,
            environment: environment,
            mode: mode,
            symbol: symbol,
            market: market,
            side: side,
            action: action,
            succeeded: succeeded,
            detail: safeDetail,
            orderId: orderId
        )
        withLock { _auditLog.append(entry) }
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}
