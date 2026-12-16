import Foundation
#if canImport(CoreFoundation) && !os(Linux)
import CoreFoundation
#endif

// MARK: - Core Trading Enums

enum TradingEnvironment: String, CaseIterable, Identifiable, Codable, Sendable {
    case paper
    case testnet
    case live

    var id: String { rawValue }

    var badgeText: String {
        switch self {
        case .paper: return "PAPER"
        case .testnet: return "TESTNET"
        case .live: return "LIVE"
        }
    }

    var displayName: String {
        switch self {
        case .paper: return "Paper"
        case .testnet: return "Testnet"
        case .live: return "Live"
        }
    }
}

enum TradingExchange: String, CaseIterable, Identifiable, Codable, Sendable {
    case binance
    case bybit

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .binance: return "Binance"
        case .bybit: return "Bybit"
        }
    }
}

enum ExecutionMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case paper
    case testnetSemiAuto
    case testnetFullAuto
    case liveSemiAuto
    case liveGuardedFullAuto

    var id: String { rawValue }

    var environment: TradingEnvironment {
        switch self {
        case .paper: return .paper
        case .testnetSemiAuto, .testnetFullAuto: return .testnet
        case .liveSemiAuto, .liveGuardedFullAuto: return .live
        }
    }

    var isLive: Bool { environment == .live }

    var isSemiAuto: Bool {
        switch self {
        case .testnetSemiAuto, .liveSemiAuto: return true
        case .paper, .testnetFullAuto, .liveGuardedFullAuto: return false
        }
    }

    var isFullAuto: Bool {
        switch self {
        case .testnetFullAuto, .liveGuardedFullAuto: return true
        case .paper, .testnetSemiAuto, .liveSemiAuto: return false
        }
    }

    var badgeText: String { environment.badgeText }

    var displayName: String {
        switch self {
        case .paper: return "Paper"
        case .testnetSemiAuto: return "Testnet Semi-Auto"
        case .testnetFullAuto: return "Testnet Full-Auto"
        case .liveSemiAuto: return "Live Semi-Auto"
        case .liveGuardedFullAuto: return "Live Guarded Full-Auto"
        }
    }
}

// MARK: - Permission Report & Safety Errors

struct APIKeyPermissionReport: Equatable, Codable, Sendable {
    let exchange: TradingExchange
    let environment: TradingEnvironment
    let canTradeSpot: Bool
    let canTradeFutures: Bool
    let withdrawalsEnabled: Bool
    let isReadOnly: Bool
    let ipRestricted: Bool
    let note: String

    var passedSafetyCheck: Bool {
        !withdrawalsEnabled && !isReadOnly && (canTradeSpot || canTradeFutures)
    }
}

enum TradingSafetyError: Error, LocalizedError, Equatable, Sendable {
    case missingCredentials
    case withdrawalsEnabledRejected
    case readOnlyKeyRejected
    case missingTradingPermission(MarketType)
    case testnetNotValidated
    case biometricFailed(String)
    case spotShortBlocked
    case missingStopLossOrTakeProfit
    case invalidPriceGeometry
    case leverageExceedsCap(requested: Double, cap: Double)
    case disciplineGuardLocked(String)
    case autoTradingPaused
    case notForegrounded
    case maxOpenPositionsReached(Int)
    case duplicatePosition(String)
    case confidenceTooLow
    case slAttachFailedEmergencyClosed(String)
    case exchangeError(code: Int, message: String)

    var errorDescription: String? {
        switch self {
        case .missingCredentials:
            return "Exchange API key and secret are required in Keychain before trading."
        case .withdrawalsEnabledRejected:
            return "API key rejected: withdrawals are enabled. Use a trade-only API key with withdrawals disabled."
        case .readOnlyKeyRejected:
            return "API key rejected: key is read-only and lacks trading permissions."
        case .missingTradingPermission(let market):
            return "API key does not have \(market.label) trading permission enabled."
        case .testnetNotValidated:
            return "Live mode requires passing Testnet validation first."
        case .biometricFailed(let reason):
            return reason.isEmpty ? "Face ID authentication failed." : "Face ID authentication failed: \(reason)"
        case .spotShortBlocked:
            return "Spot market short orders are blocked. Switch to Perpetual Futures to open short positions."
        case .missingStopLossOrTakeProfit:
            return "Both Stop-Loss and Take-Profit levels are mandatory on every order."
        case .invalidPriceGeometry:
            return "Invalid order parameters or price geometry (entry, stop-loss, take-profit, quantity, or leverage)."
        case .leverageExceedsCap(let requested, let cap):
            return "Requested leverage (\(TradingFormatting.decimal(requested, maxFractionDigits: 2))x) exceeds safety cap (\(TradingFormatting.decimal(cap, maxFractionDigits: 2))x)."
        case .disciplineGuardLocked(let reason):
            return "Discipline Guard locked trading: \(reason)"
        case .autoTradingPaused:
            return "Auto-trading is currently paused. Resume manually after reviewing your risk status."
        case .notForegrounded:
            return "Guarded full-auto only executes while the app is foregrounded."
        case .maxOpenPositionsReached(let limit):
            return "Maximum open positions limit reached (\(limit))."
        case .duplicatePosition(let symbol):
            return "An open position already exists for \(symbol)."
        case .confidenceTooLow:
            return "Signal confidence is below the configured auto-trading threshold."
        case .slAttachFailedEmergencyClosed(let detail):
            return "Stop-loss attachment failed and an emergency market close was triggered: \(detail)"
        case .exchangeError(let code, let message):
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Exchange error (\(code))." : "Exchange error (\(code)): \(trimmed)"
        }
    }
}

// MARK: - Order, Position, Audit & Sizing Models

struct OrderIntent: Equatable, Codable, Sendable {
    let symbol: String
    let market: MarketType
    let side: SignalSide
    var quantity: Double
    var entryPrice: Double
    var stopLoss: Double
    var tp1: Double
    var tp2: Double? = nil
    var tp3: Double? = nil
    var leverage: Double
}

struct LiveOrderReceipt: Identifiable, Equatable, Codable, Sendable {
    let id: UUID
    let exchange: TradingExchange
    let environment: TradingEnvironment
    let symbol: String
    let market: MarketType
    let side: SignalSide
    let entryOrderId: String
    let stopLossOrderId: String?
    let takeProfitOrderIds: [String]
    let filledQuantity: Double
    let averageEntryPrice: Double
    let createdAt: Date
}

struct ExchangePosition: Identifiable, Equatable, Codable, Sendable {
    let id: String
    let exchange: TradingExchange
    let environment: TradingEnvironment
    let symbol: String
    let market: MarketType
    let side: SignalSide
    let quantity: Double
    let entryPrice: Double
    let markPrice: Double
    let unrealizedPnL: Double
    let leverage: Double
    let stopLoss: Double?
    let takeProfit: Double?
    let liquidationPrice: Double?
}

struct ExecutionAuditEntry: Identifiable, Equatable, Codable, Sendable {
    let id: UUID
    let timestamp: Date
    let exchange: TradingExchange
    let environment: TradingEnvironment
    let mode: ExecutionMode
    let symbol: String
    let market: MarketType
    let side: SignalSide
    let action: String
    let succeeded: Bool
    let detail: String
    let orderId: String?
}

struct PositionSizingResult: Equatable, Codable, Sendable {
    let quantity: Double
    let notionalUSD: Double
    let riskUSD: Double
    let effectiveLeverage: Double
}

struct TradingSafetyConfig: Equatable, Codable, Sendable {
    var riskPercent: Double = 1.0
    var maxLeverage: Double = 5.0
    var maxOpenPositions: Int = 3
    var minConfidence: Double = 60.0

    init(
        riskPercent: Double = 1.0,
        maxLeverage: Double = 5.0,
        maxOpenPositions: Int = 3,
        minConfidence: Double = 60.0
    ) {
        self.riskPercent = riskPercent
        self.maxLeverage = maxLeverage
        self.maxOpenPositions = maxOpenPositions
        self.minConfidence = minConfidence
    }
}

// MARK: - Canonical Keychain Account Helpers

extension Keychain.Account {
    static func tradingAPIKey(exchange: TradingExchange, environment: TradingEnvironment) -> String {
        "trading.\(exchange.rawValue).\(environment.rawValue).apiKey"
    }

    static func tradingAPISecret(exchange: TradingExchange, environment: TradingEnvironment) -> String {
        "trading.\(exchange.rawValue).\(environment.rawValue).apiSecret"
    }
}

// MARK: - Internal Exchange Formatting, Redaction, JSON & Pre-Flight Validation Helpers

enum TradingFormatting {
    private static let posixLocale = Locale(identifier: "en_US_POSIX")
    private static let rfc3986Unreserved: CharacterSet = {
        var set = CharacterSet()
        set.insert(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return set
    }()

    /// Formats a finite Double as a plain POSIX decimal string with zero thousands separators
    /// and zero scientific notation (e.g. `0.00001234`, `65000.5`, `100`).
    static func decimal(_ value: Double, maxFractionDigits: Int = 8) -> String {
        guard value.isFinite else { return "0" }
        let normalized = value == 0 ? 0.0 : value
        let precision = max(0, min(12, maxFractionDigits))
        var formatted = String(format: "%.\(precision)f", locale: posixLocale, normalized)
        if formatted.contains(".") {
            while formatted.last == "0" {
                formatted.removeLast()
            }
            if formatted.last == "." {
                formatted.removeLast()
            }
        }
        if formatted == "-0" || formatted.isEmpty {
            return "0"
        }
        return formatted
    }

    /// Percent-encodes query parameter values strictly per RFC 3986 unreserved characters.
    static func rfc3986QueryValue(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: rfc3986Unreserved) ?? value
    }

    /// Redacts secrets (raw and URL-encoded variants) BEFORE truncating so secrets straddling
    /// the truncation boundary can never leak into error messages or audit logs.
    static func sanitizeErrorMessage(_ raw: String, secrets: [String], maxLength: Int = 300) -> String {
        var text = redactSecrets(raw, secrets: secrets)
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if maxLength > 0 {
            let maxScalars = maxLength > Int.max / 2 ? Int.max : maxLength * 2
            if text.unicodeScalars.count > maxScalars {
                text = String(text.unicodeScalars.prefix(maxLength)) + "..."
            } else if text.count > maxLength {
                text = String(text.prefix(maxLength)) + "..."
            }
        }
        return text
    }

    /// Performs literal code-unit and scalar-level `%XX`-hex-case-insensitive redaction
    /// (immune to trailing combining marks, variation selectors, and CGJ) followed by
    /// `LLMClient.redact` as a canonical-equivalence fallback pass.
    static func redactSecrets(_ raw: String, secrets: [String]) -> String {
        guard !raw.isEmpty, !secrets.isEmpty else { return raw }

        var baseSecrets: [String] = []
        for secret in secrets {
            let trimmed = secret.trimmingCharacters(in: .whitespacesAndNewlines)
            if !secret.isEmpty && !baseSecrets.contains(secret) {
                baseSecrets.append(secret)
            }
            if !trimmed.isEmpty && trimmed != secret && !baseSecrets.contains(trimmed) {
                baseSecrets.append(trimmed)
            }
        }
        guard !baseSecrets.isEmpty else { return raw }

        var candidates: [(value: String, isPercentEncoded: Bool)] = []
        func appendCandidate(_ value: String?, isPercentEncoded: Bool) {
            guard let value, !value.isEmpty else { return }
            let encodedWithPercent = isPercentEncoded && value.contains("%")
            if let existingIdx = candidates.firstIndex(where: { $0.value == value }) {
                if encodedWithPercent && !candidates[existingIdx].isPercentEncoded {
                    candidates[existingIdx] = (value, true)
                }
                return
            }
            candidates.append((value, encodedWithPercent))
        }

        for base in baseSecrets {
            appendCandidate(base, isPercentEncoded: false)

            let rfc = rfc3986QueryValue(base)
            appendCandidate(rfc, isPercentEncoded: true)
            if rfc.contains("%") {
                appendCandidate(lowercasePercentHex(rfc), isPercentEncoded: true)
            }

            if let queryAllowed = base.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
                appendCandidate(queryAllowed, isPercentEncoded: true)
                if queryAllowed.contains("%") {
                    appendCandidate(lowercasePercentHex(queryAllowed), isPercentEncoded: true)
                }
            }

            var comps = URLComponents()
            comps.queryItems = [URLQueryItem(name: "k", value: base)]
            if let encodedQuery = comps.percentEncodedQuery, encodedQuery.hasPrefix("k=") {
                let compValue = String(encodedQuery.dropFirst(2))
                appendCandidate(compValue, isPercentEncoded: true)
                if compValue.contains("%") {
                    appendCandidate(lowercasePercentHex(compValue), isPercentEncoded: true)
                }
            }
        }

        // Longest scalar sequence first so encoded/longer forms are redacted before shorter substrings.
        candidates.sort { lhs, rhs in
            let lCount = lhs.value.unicodeScalars.count
            let rCount = rhs.value.unicodeScalars.count
            if lCount != rCount { return lCount > rCount }
            return lhs.value > rhs.value
        }

        var text = raw
        for candidate in candidates {
            text = text.replacingOccurrences(of: candidate.value, with: "[REDACTED]", options: .literal)
            if candidate.isPercentEncoded {
                text = replacePercentHexCaseInsensitiveLiteral(in: text, target: candidate.value, with: "[REDACTED]")
            }
        }

        for base in baseSecrets {
            text = LLMClient.redact(text, secret: base)
        }
        return text
    }

    private static func isASCIIHexDigit(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (v >= 0x30 && v <= 0x39)
            || (v >= 0x41 && v <= 0x46)
            || (v >= 0x61 && v <= 0x66)
    }

    private static func asciiLowercase(_ scalar: UnicodeScalar) -> UnicodeScalar {
        let v = scalar.value
        if v >= 0x41 && v <= 0x5A, let lower = UnicodeScalar(v + 0x20) {
            return lower
        }
        return scalar
    }

    private static func lowercasePercentHex(_ encoded: String) -> String {
        let scalars = Array(encoded.unicodeScalars)
        var out: [UnicodeScalar] = []
        out.reserveCapacity(scalars.count)
        var i = 0
        while i < scalars.count {
            if scalars[i] == "%",
               i + 2 < scalars.count,
               isASCIIHexDigit(scalars[i + 1]),
               isASCIIHexDigit(scalars[i + 2]) {
                out.append(scalars[i])
                out.append(asciiLowercase(scalars[i + 1]))
                out.append(asciiLowercase(scalars[i + 2]))
                i += 3
            } else {
                out.append(scalars[i])
                i += 1
            }
        }
        return String(String.UnicodeScalarView(out))
    }

    /// Pure-Swift `UnicodeScalar`-level literal replacement that matches the two hex digits
    /// immediately following `%` case-insensitively while matching all other scalars exactly.
    /// Completely immune to grapheme-cluster merging with trailing combining marks or variation selectors.
    private static func replacePercentHexCaseInsensitiveLiteral(
        in text: String,
        target: String,
        with replacement: String
    ) -> String {
        guard !target.isEmpty, text.unicodeScalars.contains("%") else { return text }
        let targetScalars = Array(target.unicodeScalars)
        let sourceScalars = Array(text.unicodeScalars)
        let patLen = targetScalars.count
        let srcLen = sourceScalars.count
        guard patLen <= srcLen else { return text }

        var pattern: [(scalar: UnicodeScalar, isHexCI: Bool)] = []
        pattern.reserveCapacity(patLen)
        var k = 0
        while k < patLen {
            if targetScalars[k] == "%",
               k + 2 < patLen,
               isASCIIHexDigit(targetScalars[k + 1]),
               isASCIIHexDigit(targetScalars[k + 2]) {
                pattern.append((targetScalars[k], false))
                pattern.append((asciiLowercase(targetScalars[k + 1]), true))
                pattern.append((asciiLowercase(targetScalars[k + 2]), true))
                k += 3
            } else {
                pattern.append((targetScalars[k], false))
                k += 1
            }
        }

        let replacementScalars = Array(replacement.unicodeScalars)
        var output: [UnicodeScalar] = []
        var matchedAny = false
        var i = 0
        while i < srcLen {
            if i + patLen <= srcLen {
                var matched = true
                for j in 0..<patLen {
                    let s = sourceScalars[i + j]
                    let p = pattern[j]
                    if p.isHexCI {
                        if asciiLowercase(s) != p.scalar {
                            matched = false
                            break
                        }
                    } else if s != p.scalar {
                        matched = false
                        break
                    }
                }
                if matched {
                    if !matchedAny {
                        matchedAny = true
                        output.reserveCapacity(srcLen)
                        output.append(contentsOf: sourceScalars[0..<i])
                    }
                    output.append(contentsOf: replacementScalars)
                    i += patLen
                    continue
                }
            }
            if matchedAny {
                output.append(sourceScalars[i])
            }
            i += 1
        }
        return matchedAny ? String(String.UnicodeScalarView(output)) : text
    }

    /// Reads up to `maxBytes` of leading non-whitespace response data as UTF-8 for error redaction before truncation.
    static func utf8Snippet(from data: Data, maxBytes: Int = 65_536) -> String {
        guard !data.isEmpty else { return "" }
        let slice = LLMClient.leadingNonWhitespaceSlice(of: data, maxBytes: maxBytes)
        guard !slice.isEmpty else { return "" }
        return String(data: slice, encoding: .utf8) ?? String(decoding: slice, as: UTF8.self)
    }
}

enum TradingJSON {
    private static let nsBooleanType: Any.Type = type(of: NSNumber(value: true))

    static func isJSONBoolean(_ any: Any) -> Bool {
        if type(of: any) == Bool.self || type(of: any) == nsBooleanType {
            return true
        }
        #if canImport(CoreFoundation) && !os(Linux)
        if let number = any as? NSNumber {
            return CFGetTypeID(number) == CFBooleanGetTypeID()
        }
        #endif
        return false
    }

    static func bool(_ any: Any?) -> Bool? {
        guard let any, !(any is NSNull) else { return nil }
        if isJSONBoolean(any) {
            if let flag = any as? Bool { return flag }
            if let number = any as? NSNumber { return number.boolValue }
        }
        if let text = any as? String {
            switch text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true": return true
            case "false": return false
            default: return nil
            }
        }
        return nil
    }

    static func int(_ any: Any?) -> Int? {
        guard let any, !(any is NSNull), !isJSONBoolean(any) else { return nil }
        if let value = any as? Int { return value }
        if let value = any as? Int64 { return Int(value) }
        if let number = any as? NSNumber { return number.intValue }
        if let text = any as? String {
            return Int(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    static func double(_ any: Any?) -> Double? {
        guard let any, !(any is NSNull), !isJSONBoolean(any) else { return nil }
        if let val = any as? Double { return val.isFinite ? val : nil }
        if let val = any as? Int { return Double(val) }
        if let val = any as? Int64 { return Double(val) }
        if let number = any as? NSNumber {
            let val = number.doubleValue
            return val.isFinite ? val : nil
        }
        if let text = any as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let val = Double(trimmed), val.isFinite else { return nil }
            return val
        }
        return nil
    }

    static func idString(_ any: Any?) -> String? {
        guard let any, !(any is NSNull), !isJSONBoolean(any) else { return nil }
        if let text = any as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let value = any as? Int64 { return String(value) }
        if let value = any as? UInt64 { return String(value) }
        if let value = any as? Int { return String(value) }
        if let number = any as? NSNumber { return String(number.int64Value) }
        return nil
    }
}

enum TradingValidation {
    /// Validates order intent safety invariants. Used by `TradingSafetyController` (with leverage cap)
    /// and by exchange trading clients for zero-HTTP pre-flight rejection.
    static func validatePreFlight(
        _ intent: OrderIntent,
        market: MarketType,
        maxLeverage: Double?
    ) throws {
        if (market == .spot || intent.market == .spot) && intent.side == .short {
            throw TradingSafetyError.spotShortBlocked
        }

        let trimmedSymbol = intent.symbol.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSymbol.isEmpty, intent.side != .neutral else {
            throw TradingSafetyError.invalidPriceGeometry
        }

        guard intent.stopLoss.isFinite, intent.stopLoss > 0,
              intent.tp1.isFinite, intent.tp1 > 0 else {
            throw TradingSafetyError.missingStopLossOrTakeProfit
        }

        guard intent.entryPrice.isFinite, intent.entryPrice > 0,
              intent.quantity.isFinite, intent.quantity > 0 else {
            throw TradingSafetyError.invalidPriceGeometry
        }

        switch intent.side {
        case .long:
            guard intent.stopLoss < intent.entryPrice,
                  intent.tp1 > intent.entryPrice else {
                throw TradingSafetyError.invalidPriceGeometry
            }
            if let tp2 = intent.tp2 {
                guard tp2.isFinite, tp2 > intent.entryPrice, tp2 >= intent.tp1 else {
                    throw TradingSafetyError.invalidPriceGeometry
                }
            }
            if let tp3 = intent.tp3 {
                let lowerBound = intent.tp2 ?? intent.tp1
                guard tp3.isFinite, tp3 > intent.entryPrice, tp3 >= intent.tp1, tp3 >= lowerBound else {
                    throw TradingSafetyError.invalidPriceGeometry
                }
            }

        case .short:
            guard intent.stopLoss > intent.entryPrice,
                  intent.tp1 < intent.entryPrice else {
                throw TradingSafetyError.invalidPriceGeometry
            }
            if let tp2 = intent.tp2 {
                guard tp2.isFinite, tp2 > 0, tp2 < intent.entryPrice, tp2 <= intent.tp1 else {
                    throw TradingSafetyError.invalidPriceGeometry
                }
            }
            if let tp3 = intent.tp3 {
                let upperBound = intent.tp2 ?? intent.tp1
                guard tp3.isFinite, tp3 > 0, tp3 < intent.entryPrice, tp3 <= intent.tp1, tp3 <= upperBound else {
                    throw TradingSafetyError.invalidPriceGeometry
                }
            }

        case .neutral:
            throw TradingSafetyError.invalidPriceGeometry
        }

        guard intent.leverage.isFinite, intent.leverage > 0 else {
            throw TradingSafetyError.invalidPriceGeometry
        }

        if let maxLeverage {
            guard maxLeverage.isFinite, maxLeverage > 0 else {
                throw TradingSafetyError.leverageExceedsCap(requested: intent.leverage, cap: maxLeverage)
            }
            if intent.leverage > maxLeverage + 1e-9 {
                throw TradingSafetyError.leverageExceedsCap(requested: intent.leverage, cap: maxLeverage)
            }
        } else {
            guard intent.leverage <= 1_000.0 else {
                throw TradingSafetyError.invalidPriceGeometry
            }
        }
    }

    private static let fingerprintHexAlphabet: [UInt8] = Array("0123456789abcdef".utf8)

    static func validateCredentials(apiKey: String, apiSecret: String) throws -> (key: String, secret: String) {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSecret = apiSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty, !trimmedSecret.isEmpty else {
            throw TradingSafetyError.missingCredentials
        }
        return (trimmedKey, trimmedSecret)
    }

    /// Computes a collision-resistant length-prefixed SHA-256 lowercase hex digest over `(key, secret)`
    /// using the cross-platform pure-Swift FIPS 180-4 SHA-256 engine.
    static func credentialFingerprint(key: String, secret: String) -> String {
        let digest = HMACSigner.pureSwiftSHA256(
            Data("\(key.utf8.count):\(key)\0\(secret.utf8.count):\(secret)".utf8)
        )
        var out = [UInt8]()
        out.reserveCapacity(64)
        for byte in digest {
            out.append(fingerprintHexAlphabet[Int(byte >> 4)])
            out.append(fingerprintHexAlphabet[Int(byte & 0x0f)])
        }
        return String(decoding: out, as: UTF8.self)
    }
}
