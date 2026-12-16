import Foundation

/// Thread-safe, non-`@MainActor` trading guard-rail engine enforcing Paper default,
/// Testnet-before-Live gating, Face ID elevation, risk-based sizing, leverage capping,
/// mandatory SL/TP validation, and the Discipline Guard emergency kill-switch.
final class TradingSafetyController: @unchecked Sendable {
    private let lock = NSLock()
    private var _mode: ExecutionMode
    private var _isEmergencyPaused: Bool
    private var _testnetValidated: Bool

    init(
        mode: ExecutionMode = .paper,
        isEmergencyPaused: Bool = false,
        testnetValidated: Bool = false
    ) {
        self._mode = mode
        self._isEmergencyPaused = isEmergencyPaused
        self._testnetValidated = testnetValidated
    }

    var mode: ExecutionMode {
        get { withLock { _mode } }
        set { withLock { _mode = newValue } }
    }

    var isEmergencyPaused: Bool {
        get { withLock { _isEmergencyPaused } }
        set { withLock { _isEmergencyPaused = newValue } }
    }

    var testnetValidated: Bool {
        get { withLock { _testnetValidated } }
        set { withLock { _testnetValidated = newValue } }
    }

    func pauseAutoTrading() {
        withLock { _isEmergencyPaused = true }
    }

    func resumeAutoTrading() {
        withLock { _isEmergencyPaused = false }
    }

    // MARK: - Risk-Based Position Sizing

    /// Computes position size from fixed `%` equity risk and Entry -> Stop-Loss distance,
    /// hard-clamping notional value to `equity * maxLeverage` and returning actual `riskUSD`
    /// (`quantity * abs(entry - stopLoss)`).
    static func computePositionSizing(
        equity: Double,
        riskPercent: Double,
        entry: Double,
        stopLoss: Double,
        maxLeverage: Double
    ) throws -> PositionSizingResult {
        guard equity.isFinite, equity > 0,
              riskPercent.isFinite, riskPercent > 0, riskPercent <= 100.0,
              entry.isFinite, entry > 0,
              stopLoss.isFinite, stopLoss > 0,
              maxLeverage.isFinite, maxLeverage > 0 else {
            throw TradingSafetyError.invalidPriceGeometry
        }

        let stopDistance = abs(entry - stopLoss)
        guard stopDistance.isFinite, stopDistance > 0 else {
            throw TradingSafetyError.invalidPriceGeometry
        }

        let targetRiskUSD = equity * (riskPercent / 100.0)
        let rawQuantity = targetRiskUSD / stopDistance
        let rawNotionalUSD = rawQuantity * entry
        let maxNotionalUSD = equity * maxLeverage

        guard rawQuantity.isFinite, rawQuantity > 0,
              rawNotionalUSD.isFinite, maxNotionalUSD.isFinite, maxNotionalUSD > 0 else {
            throw TradingSafetyError.invalidPriceGeometry
        }

        var finalQuantity: Double
        let finalNotionalUSD: Double
        if rawNotionalUSD > maxNotionalUSD {
            finalQuantity = maxNotionalUSD / entry
            while finalQuantity * entry > maxNotionalUSD, finalQuantity.nextDown > 0 {
                finalQuantity = finalQuantity.nextDown
            }
            finalNotionalUSD = min(maxNotionalUSD, finalQuantity * entry)
        } else {
            finalQuantity = rawQuantity
            finalNotionalUSD = rawNotionalUSD
        }

        let actualRiskUSD = finalQuantity * stopDistance
        let effectiveLeverage = min(maxLeverage, finalNotionalUSD / equity)

        guard finalQuantity.isFinite, finalQuantity > 0,
              finalQuantity * entry <= maxNotionalUSD,
              finalNotionalUSD.isFinite, finalNotionalUSD > 0,
              actualRiskUSD.isFinite, actualRiskUSD > 0,
              effectiveLeverage.isFinite, effectiveLeverage > 0 else {
            throw TradingSafetyError.invalidPriceGeometry
        }

        return PositionSizingResult(
            quantity: finalQuantity,
            notionalUSD: finalNotionalUSD,
            riskUSD: actualRiskUSD,
            effectiveLeverage: effectiveLeverage
        )
    }

    // MARK: - Order Intent Validation

    static func validateOrderIntent(
        _ intent: OrderIntent,
        market: MarketType,
        config: TradingSafetyConfig
    ) throws {
        try TradingValidation.validatePreFlight(
            intent,
            market: market,
            maxLeverage: config.maxLeverage
        )
    }

    // MARK: - Execution Mode Transition State Machine

    /// Transitions execution mode enforcing:
    /// - `.paper`: always succeeds with 0 biometric prompts.
    /// - Testnet modes: rejects unsafe permission reports if provided; no biometric prompt required.
    /// - Live modes: requires `testnetValidated == true`, a non-nil `permissionReport` passing all
    ///   withdrawal/read-only safety checks, AND biometric Face ID approval (in that exact order).
    /// Any failure leaves `self.mode` unchanged.
    func requestModeTransition(
        to target: ExecutionMode,
        testnetValidated: Bool,
        permissionReport: APIKeyPermissionReport?,
        biometric: any BiometricAuthenticating
    ) async -> Result<ExecutionMode, TradingSafetyError> {
        switch target {
        case .paper:
            withLock { _mode = .paper }
            return .success(.paper)

        case .testnetSemiAuto, .testnetFullAuto:
            if let report = permissionReport {
                if report.withdrawalsEnabled {
                    return .failure(.withdrawalsEnabledRejected)
                }
                if report.isReadOnly || !report.passedSafetyCheck {
                    return .failure(.readOnlyKeyRejected)
                }
            }
            withLock { _mode = target }
            return .success(target)

        case .liveSemiAuto, .liveGuardedFullAuto:
            guard testnetValidated else {
                return .failure(.testnetNotValidated)
            }
            guard let report = permissionReport else {
                return .failure(.missingCredentials)
            }
            guard !report.withdrawalsEnabled else {
                return .failure(.withdrawalsEnabledRejected)
            }
            guard !report.isReadOnly, report.passedSafetyCheck else {
                return .failure(.readOnlyKeyRejected)
            }

            let authResult = await biometric.authenticate(
                reason: "Authenticate with Face ID to enable \(target.displayName) trading."
            )
            switch authResult {
            case .success:
                withLock { _mode = target }
                return .success(target)
            case .failure(let error):
                return .failure(error)
            }
        }
    }

    // MARK: - Guarded Full-Auto Gate & Kill-Switch

    /// Strictly instance-only gate for Guarded full-auto execution.
    /// Immediately latches `self.isEmergencyPaused = true` if `disciplineStatus.isLocked`.
    func evaluateFullAutoGate(
        signal: CouncilSignal,
        isForegrounded: Bool,
        isEmergencyPaused: Bool,
        disciplineStatus: GuardStatus,
        openPositionsCount: Int,
        existingSymbols: Set<String>,
        config: TradingSafetyConfig
    ) -> Result<Void, TradingSafetyError> {
        // 1. Discipline Guard kill-switch always latches emergency pause immediately.
        if case .locked(let reason, _) = disciplineStatus {
            withLock { _isEmergencyPaused = true }
            return .failure(.disciplineGuardLocked(reason))
        }

        // 2. Emergency pause check (caller flag OR latched controller flag).
        if isEmergencyPaused || withLock({ _isEmergencyPaused }) {
            return .failure(.autoTradingPaused)
        }

        // 3. Foreground-only execution constraint.
        if !isForegrounded {
            return .failure(.notForegrounded)
        }

        // 4. Spot short block.
        if signal.market == .spot && signal.side == .short {
            return .failure(.spotShortBlocked)
        }

        // 5. Minimum confidence threshold.
        if !config.minConfidence.isFinite || !signal.confidence.isFinite || signal.confidence < config.minConfidence {
            return .failure(.confidenceTooLow)
        }

        // 6. Actionable directional signal & non-empty symbol check.
        let normalizedSymbol = signal.symbol.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if signal.isVetoed || signal.side == .neutral || normalizedSymbol.isEmpty {
            return .failure(.invalidPriceGeometry)
        }

        // 7. Mandatory trade plan with valid SL + TP1/TP2/TP3 geometry.
        guard let plan = signal.tradePlan else {
            return .failure(.missingStopLossOrTakeProfit)
        }
        guard plan.stopLoss.isFinite, plan.stopLoss > 0,
              plan.tp1.isFinite, plan.tp1 > 0 else {
            return .failure(.missingStopLossOrTakeProfit)
        }
        guard plan.entry.isFinite, plan.entry > 0,
              plan.tp2.isFinite, plan.tp2 >= 0,
              plan.tp3.isFinite, plan.tp3 >= 0 else {
            return .failure(.invalidPriceGeometry)
        }
        switch signal.side {
        case .long:
            guard plan.stopLoss < plan.entry, plan.tp1 > plan.entry else {
                return .failure(.invalidPriceGeometry)
            }
            if plan.tp2 > 0 {
                guard plan.tp2 > plan.entry, plan.tp2 >= plan.tp1 else {
                    return .failure(.invalidPriceGeometry)
                }
            }
            if plan.tp3 > 0 {
                let lowerBound = plan.tp2 > 0 ? plan.tp2 : plan.tp1
                guard plan.tp3 > plan.entry, plan.tp3 >= plan.tp1, plan.tp3 >= lowerBound else {
                    return .failure(.invalidPriceGeometry)
                }
            }
        case .short:
            guard plan.stopLoss > plan.entry, plan.tp1 < plan.entry else {
                return .failure(.invalidPriceGeometry)
            }
            if plan.tp2 > 0 {
                guard plan.tp2 < plan.entry, plan.tp2 <= plan.tp1 else {
                    return .failure(.invalidPriceGeometry)
                }
            }
            if plan.tp3 > 0 {
                let upperBound = plan.tp2 > 0 ? plan.tp2 : plan.tp1
                guard plan.tp3 < plan.entry, plan.tp3 <= plan.tp1, plan.tp3 <= upperBound else {
                    return .failure(.invalidPriceGeometry)
                }
            }
        case .neutral:
            return .failure(.invalidPriceGeometry)
        }

        // 8. Concurrent open positions cap.
        if openPositionsCount >= config.maxOpenPositions {
            return .failure(.maxOpenPositionsReached(config.maxOpenPositions))
        }

        // 9. Duplicate symbol prevention (case-insensitive).
        let normalizedExisting = Set(
            existingSymbols.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
        )
        if normalizedExisting.contains(normalizedSymbol) {
            return .failure(.duplicatePosition(signal.symbol))
        }

        return .success(())
    }

    // MARK: - Synchronous Lock Helper

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}
