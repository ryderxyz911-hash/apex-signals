import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif

// MARK: - Isolated Offline Mocks (File-Private)

private final class Phase5MockHTTPTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var responses: [Result<(Data, Int), Error>]
    private var recorded: [URLRequest] = []

    init(responses: [Result<(Data, Int), Error>] = []) {
        self.responses = responses
    }

    func enqueue(json: String, statusCode: Int = 200) {
        withLock { responses.append(.success((Data(json.utf8), statusCode))) }
    }

    func enqueue(error: Error) {
        withLock { responses.append(.failure(error)) }
    }

    var callCount: Int { withLock { recorded.count } }
    var requests: [URLRequest] { withLock { recorded } }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        let next: Result<(Data, Int), Error> = withLock {
            recorded.append(request)
            if responses.isEmpty {
                return .failure(TradingSafetyError.exchangeError(code: -999, message: "Unexpected HTTP call in Phase5MockHTTPTransport"))
            }
            return responses.removeFirst()
        }
        return try next.get()
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

private final class Phase5MockBiometric: BiometricAuthenticating, @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<Void, TradingSafetyError>
    private var _callCount: Int = 0
    private var _reasons: [String] = []

    init(result: Result<Void, TradingSafetyError> = .success(())) {
        self.result = result
    }

    var callCount: Int { withLock { _callCount } }
    var reasons: [String] { withLock { _reasons } }

    func setResult(_ newResult: Result<Void, TradingSafetyError>) {
        withLock { result = newResult }
    }

    func authenticate(reason: String) async -> Result<Void, TradingSafetyError> {
        withLock {
            _callCount += 1
            _reasons.append(reason)
            return result
        }
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

private final class Phase5GatedBiometric: BiometricAuthenticating, @unchecked Sendable {
    private let lock = NSLock()
    private var enteredContinuation: CheckedContinuation<Void, Never>?
    private var authContinuation: CheckedContinuation<Result<Void, TradingSafetyError>, Never>?
    private var hasEntered = false
    private var pendingResult: Result<Void, TradingSafetyError>?
    private var _callCount = 0

    var callCount: Int { withLock { _callCount } }

    func authenticate(reason: String) async -> Result<Void, TradingSafetyError> {
        await withCheckedContinuation { cont in
            let (waiter, immediate): (CheckedContinuation<Void, Never>?, Result<Void, TradingSafetyError>?) = withLock {
                _callCount += 1
                let readyWaiter: CheckedContinuation<Void, Never>?
                if let existingWaiter = enteredContinuation {
                    enteredContinuation = nil
                    readyWaiter = existingWaiter
                } else {
                    hasEntered = true
                    readyWaiter = nil
                }
                if let preset = pendingResult {
                    pendingResult = nil
                    return (readyWaiter, preset)
                }
                authContinuation = cont
                return (readyWaiter, nil)
            }
            waiter?.resume()
            if let immediate {
                cont.resume(returning: immediate)
            }
        }
    }

    func waitUntilEntered() async {
        await withCheckedContinuation { cont in
            let already = withLock { () -> Bool in
                if hasEntered {
                    hasEntered = false
                    return true
                }
                enteredContinuation = cont
                return false
            }
            if already {
                cont.resume()
            }
        }
    }

    func resume(with result: Result<Void, TradingSafetyError>) {
        let cont: CheckedContinuation<Result<Void, TradingSafetyError>, Never>? = withLock {
            if let existing = authContinuation {
                authContinuation = nil
                return existing
            }
            pendingResult = result
            return nil
        }
        cont?.resume(returning: result)
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

private final class Phase5MultiGatedBiometric: BiometricAuthenticating, @unchecked Sendable {
    private let lock = NSLock()
    private var pendingContinuations: [CheckedContinuation<Result<Void, TradingSafetyError>, Never>] = []
    private var arrivalWaiters: [(targetCount: Int, cont: CheckedContinuation<Void, Never>)] = []
    private var _callCount = 0

    var callCount: Int { withLock { _callCount } }

    func authenticate(reason: String) async -> Result<Void, TradingSafetyError> {
        await withCheckedContinuation { cont in
            let readyWaiters: [CheckedContinuation<Void, Never>] = withLock {
                _callCount += 1
                pendingContinuations.append(cont)
                var toResume: [CheckedContinuation<Void, Never>] = []
                arrivalWaiters.removeAll { waiter in
                    if _callCount >= waiter.targetCount {
                        toResume.append(waiter.cont)
                        return true
                    }
                    return false
                }
                return toResume
            }
            for waiter in readyWaiters {
                waiter.resume()
            }
        }
    }

    func waitUntilCallCount(_ target: Int) async {
        await withCheckedContinuation { cont in
            let already = withLock { () -> Bool in
                if _callCount >= target { return true }
                arrivalWaiters.append((target, cont))
                return false
            }
            if already {
                cont.resume()
            }
        }
    }

    func resumeNext(with result: Result<Void, TradingSafetyError>) {
        let cont: CheckedContinuation<Result<Void, TradingSafetyError>, Never>? = withLock {
            guard !pendingContinuations.isEmpty else { return nil }
            return pendingContinuations.removeFirst()
        }
        cont?.resume(returning: result)
    }

    func resumeLast(with result: Result<Void, TradingSafetyError>) {
        let cont: CheckedContinuation<Result<Void, TradingSafetyError>, Never>? = withLock {
            guard !pendingContinuations.isEmpty else { return nil }
            return pendingContinuations.removeLast()
        }
        cont?.resume(returning: result)
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

private final class Phase5TransientSecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String]
    private var oneShotOverride: (account: String, skipCount: Int, value: String?)?
    private var persistentSwapTrigger: (watchAccount: String, skipCount: Int, mutations: [String: String?])?

    init(initial: [String: String] = [:]) {
        self.storage = initial.filter { !$0.value.isEmpty }
    }

    func armOneShotRead(account: String, afterSkipping skipCount: Int = 0, returning value: String?) {
        lock.lock()
        defer { lock.unlock() }
        oneShotOverride = (account, skipCount, value)
    }

    func armPersistentSwapOnRead(
        watchAccount: String,
        afterSkipping skipCount: Int = 0,
        mutations: [String: String?]
    ) {
        lock.lock()
        defer { lock.unlock() }
        persistentSwapTrigger = (watchAccount, skipCount, mutations)
    }

    @discardableResult
    func set(_ value: String, for account: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if value.isEmpty {
            storage.removeValue(forKey: account)
        } else {
            storage[account] = value
        }
        return true
    }

    func get(_ account: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        if var trigger = persistentSwapTrigger, trigger.watchAccount == account {
            if trigger.skipCount == 0 {
                persistentSwapTrigger = nil
                for (key, value) in trigger.mutations {
                    if let value, !value.isEmpty {
                        storage[key] = value
                    } else {
                        storage.removeValue(forKey: key)
                    }
                }
                return storage[account]
            } else {
                trigger.skipCount -= 1
                persistentSwapTrigger = trigger
            }
        }
        if var override = oneShotOverride, override.account == account {
            if override.skipCount == 0 {
                oneShotOverride = nil
                return override.value
            } else {
                override.skipCount -= 1
                oneShotOverride = override
            }
        }
        return storage[account]
    }

    func delete(_ account: String) {
        _ = set("", for: account)
    }

    func has(_ account: String) -> Bool {
        (get(account) ?? "").isEmpty == false
    }
}

private final class Phase5GatedHTTPTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var pendingContinuations: [CheckedContinuation<Result<(Data, Int), Error>, Never>] = []
    private var arrivalWaiters: [(targetCount: Int, cont: CheckedContinuation<Void, Never>)] = []
    private var _callCount = 0

    var callCount: Int { withLock { _callCount } }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        let result: Result<(Data, Int), Error> = await withCheckedContinuation { cont in
            let readyWaiters: [CheckedContinuation<Void, Never>] = withLock {
                _callCount += 1
                pendingContinuations.append(cont)
                var toResume: [CheckedContinuation<Void, Never>] = []
                arrivalWaiters.removeAll { waiter in
                    if _callCount >= waiter.targetCount {
                        toResume.append(waiter.cont)
                        return true
                    }
                    return false
                }
                return toResume
            }
            for waiter in readyWaiters {
                waiter.resume()
            }
        }
        return try result.get()
    }

    func waitUntilCallCount(_ target: Int) async {
        await withCheckedContinuation { cont in
            let already = withLock { () -> Bool in
                if _callCount >= target { return true }
                arrivalWaiters.append((target, cont))
                return false
            }
            if already {
                cont.resume()
            }
        }
    }

    func resumeNext(json: String, statusCode: Int = 200) {
        resumeNext(.success((Data(json.utf8), statusCode)))
    }

    func resumeNext(error: Error) {
        resumeNext(.failure(error))
    }

    func resumeLast(json: String, statusCode: Int = 200) {
        resumeLast(.success((Data(json.utf8), statusCode)))
    }

    func resumeLast(error: Error) {
        resumeLast(.failure(error))
    }

    private func resumeNext(_ result: Result<(Data, Int), Error>) {
        let cont: CheckedContinuation<Result<(Data, Int), Error>, Never>? = withLock {
            guard !pendingContinuations.isEmpty else { return nil }
            return pendingContinuations.removeFirst()
        }
        cont?.resume(returning: result)
    }

    private func resumeLast(_ result: Result<(Data, Int), Error>) {
        let cont: CheckedContinuation<Result<(Data, Int), Error>, Never>? = withLock {
            guard !pendingContinuations.isEmpty else { return nil }
            return pendingContinuations.removeLast()
        }
        cont?.resume(returning: result)
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

private func phase5Hex(_ data: Data) -> String {
    data.map { String(format: "%02x", $0) }.joined()
}

private func phase5MakeSignal(
    symbol: String = "BTCUSDT",
    market: MarketType = .futures,
    side: SignalSide = .long,
    confidence: Double = 78.0,
    isVetoed: Bool = false,
    entry: Double = 65_000,
    stopLoss: Double = 64_000,
    tp1: Double = 67_000,
    tp2: Double = 69_000,
    tp3: Double = 71_000,
    includePlan: Bool = true
) -> CouncilSignal {
    let plan: TradePlan? = includePlan
        ? TradePlan(
            side: side,
            entry: entry,
            stopLoss: stopLoss,
            tp1: tp1,
            tp2: tp2,
            tp3: tp3,
            atr: 500,
            riskDistancePercent: abs(entry - stopLoss) / max(1, entry) * 100.0,
            riskRewardTP1: 2.0,
            riskRewardTP2: 4.0,
            riskRewardTP3: 6.0,
            spotNote: nil
        )
        : nil

    return CouncilSignal(
        id: UUID(),
        symbol: symbol,
        market: market,
        timeframe: .m15,
        timestamp: Date(timeIntervalSince1970: 1_760_000_000),
        mode: .quant,
        side: side,
        proposedSide: side,
        rawScore: side == .short ? -65 : (side == .long ? 65 : 0),
        confidence: confidence,
        votes: [],
        htfConfirmations: [],
        tradePlan: plan,
        vetoReasons: isVetoed ? ["Vetoed"] : [],
        isVetoed: isVetoed,
        summary: "Test signal"
    )
}

private func phase5ValidIntent(
    symbol: String = "BTCUSDT",
    market: MarketType = .futures,
    side: SignalSide = .long,
    quantity: Double = 0.1,
    entry: Double = 65_000,
    stopLoss: Double = 64_000,
    tp1: Double = 67_000,
    tp2: Double? = nil,
    tp3: Double? = nil,
    leverage: Double = 3.0
) -> OrderIntent {
    OrderIntent(
        symbol: symbol,
        market: market,
        side: side,
        quantity: quantity,
        entryPrice: entry,
        stopLoss: stopLoss,
        tp1: tp1,
        tp2: tp2,
        tp3: tp3,
        leverage: leverage
    )
}

// MARK: - Phase 5 Offline Unit Tests Entry Point

func runPhase5Tests() async {
    runPhase5HMACTests()
    runPhase5ModelsAndFormattingTests()
    await runPhase5BiometricTests()
    await runPhase5BinanceClientTests()
    await runPhase5BybitClientTests()
    await runPhase5SafetyControllerTests()
    await runPhase5OrderExecutorTests()
    await runPhase5CoordinatorTests()
    await runPhase5RegressionTests()
}

// MARK: - 1. HMACSigner & Crypto Vectors

private func runPhase5HMACTests() {
    // FIPS 180-4 SHA-256 boundary vectors (0B, 3B, 55B, 56B, 63B, 64B, 112B)
    check(
        "P5 SHA-256 empty (0B)",
        phase5Hex(HMACSigner.pureSwiftSHA256(Data())) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    )
    check(
        "P5 SHA-256 'abc'",
        phase5Hex(HMACSigner.pureSwiftSHA256(Data("abc".utf8))) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    )
    check(
        "P5 SHA-256 55B padding boundary",
        phase5Hex(HMACSigner.pureSwiftSHA256(Data(repeating: 0x61, count: 55))) == "9f4390f8d30c2dd92ec9f095b65e2b9ae9b0a925a5258e241c9f1e910f734318"
    )
    check(
        "P5 SHA-256 56B padding boundary (2 blocks)",
        phase5Hex(HMACSigner.pureSwiftSHA256(Data(repeating: 0x61, count: 56))) == "b35439a4ac6f0948b6d6f9e3c6af0f5f590ce20f1bde7090ef7970686ec6738a"
    )
    check(
        "P5 SHA-256 63B padding boundary",
        phase5Hex(HMACSigner.pureSwiftSHA256(Data(repeating: 0x61, count: 63))) == "7d3e74a05d7db15bce4ad9ec0658ea98e3f06eeecf16b4c6fff2da457ddc2f34"
    )
    check(
        "P5 SHA-256 64B exact block boundary",
        phase5Hex(HMACSigner.pureSwiftSHA256(Data(repeating: 0x61, count: 64))) == "ffe054fe7ae0cb6dc65c3af9b61d5209f439851db43d0ba5997337df154668eb"
    )
    check(
        "P5 SHA-256 112B multi-block NIST vector",
        phase5Hex(HMACSigner.pureSwiftSHA256(Data("abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmnoijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu".utf8)))
            == "cf5b16a778af8380036ce59e7b0492370b249b11e8f07a51afac45037afee9d1"
    )

    // Data slice (non-zero startIndex) safety
    let prefixed = Data("XXXabcYYY".utf8)
    let slice = prefixed.subdata(in: 3..<6)
    let rawSlice = prefixed[3..<6]
    check(
        "P5 SHA-256 non-zero startIndex Data slice safety",
        phase5Hex(HMACSigner.pureSwiftSHA256(slice)) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
            && phase5Hex(HMACSigner.pureSwiftSHA256(rawSlice)) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    )

    // RFC 4231 HMAC-SHA256 Test Cases 1 through 7
    let tc1 = HMACSigner.pureSwiftHMACSHA256Hex(key: Data(repeating: 0x0b, count: 20), message: Data("Hi There".utf8))
    check("P5 RFC 4231 TC1", tc1 == "b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7", tc1)

    let tc2 = HMACSigner.hmacSHA256Hex(key: "Jefe", message: "what do ya want for nothing?")
    check("P5 RFC 4231 TC2", tc2 == "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843", tc2)

    let tc3 = HMACSigner.pureSwiftHMACSHA256Hex(key: Data(repeating: 0xaa, count: 20), message: Data(repeating: 0xdd, count: 50))
    check("P5 RFC 4231 TC3", tc3 == "773ea91e36800e46854db8ebd09181a72959098b3ef8c122d9635514ced565fe", tc3)

    let tc4Key = Data((1...25).map { UInt8($0) })
    let tc4 = HMACSigner.pureSwiftHMACSHA256Hex(key: tc4Key, message: Data(repeating: 0xcd, count: 50))
    check("P5 RFC 4231 TC4", tc4 == "82558a389a443c0ea4cc819899f2083a85f0faa3e578f8077a2e3ff46729665b", tc4)

    let tc5 = HMACSigner.pureSwiftHMACSHA256Hex(key: Data(repeating: 0x0c, count: 20), message: Data("Test With Truncation".utf8))
    check("P5 RFC 4231 TC5 (full + 128-bit prefix)", tc5 == "a3b6167473100ee06e0c796c2955552bfa6f7c0a6a8aef8b93f860aab0cd20c5" && tc5.hasPrefix("a3b6167473100ee06e0c796c2955552b"), tc5)

    let tc6 = HMACSigner.pureSwiftHMACSHA256Hex(key: Data(repeating: 0xaa, count: 131), message: Data("Test Using Larger Than Block-Size Key - Hash Key First".utf8))
    check("P5 RFC 4231 TC6 (131B key)", tc6 == "60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54", tc6)

    let tc7 = HMACSigner.pureSwiftHMACSHA256Hex(
        key: Data(repeating: 0xaa, count: 131),
        message: Data("This is a test using a larger than block-size key and a larger than block-size data. The key needs to be hashed before being used by the HMAC algorithm.".utf8)
    )
    check("P5 RFC 4231 TC7 (131B key + 152B msg)", tc7 == "9b09ffa71b942fcb27635fbcd5b0e944bfdc63644f0713938a7f51535c3a35e2", tc7)

    // Key boundary lengths: 0B, 64B, 65B
    let k0 = HMACSigner.pureSwiftHMACSHA256Hex(key: Data(), message: Data("message".utf8))
    check("P5 HMAC 0B key", k0 == "eb08c1f56d5ddee07f7bdf80468083da06b64cf4fac64fe3a90883df5feacae4", k0)
    let k64 = HMACSigner.pureSwiftHMACSHA256Hex(key: Data(repeating: 0x6b, count: 64), message: Data("payload".utf8))
    check("P5 HMAC 64B key", k64 == "825fe496b2f55f2c6a78d8e3f21cff15b59fc2bcd437be6f7bda2fb2c4d8a9f4", k64)
    let k65 = HMACSigner.pureSwiftHMACSHA256Hex(key: Data(repeating: 0x6b, count: 65), message: Data("payload".utf8))
    check("P5 HMAC 65B key", k65 == "bd24b45a850e5df5a7f21642c7f47ace8444900a95d1eb8284553e273b262d22", k65)

    // CryptoKit parity test (runs on macOS/iOS CI)
    #if canImport(CryptoKit)
    let parityKeys: [Data] = [Data(), Data("Jefe".utf8), Data(repeating: 0x6b, count: 64), Data(repeating: 0xaa, count: 131)]
    let parityMsgs: [Data] = [Data(), Data("hello world".utf8), Data(repeating: 0x55, count: 200)]
    var allMatch = true
    for pk in parityKeys {
        for pm in parityMsgs {
            let ck = HMACSigner.hmacSHA256Hex(key: pk, message: pm)
            let ps = HMACSigner.pureSwiftHMACSHA256Hex(key: pk, message: pm)
            if ck != ps || ck.count != 64 { allMatch = false }
        }
    }
    check("P5 CryptoKit == PureSwift HMAC-SHA256 parity", allMatch)
    #endif

    // Binance signed query vector & trailing signature order
    let binanceQuery = BinanceTradingClient.signedQueryString(
        params: [
            ("symbol", "LTCBTC"),
            ("side", "BUY"),
            ("type", "LIMIT"),
            ("timeInForce", "GTC"),
            ("quantity", "1"),
            ("price", "0.1")
        ],
        timestampMs: 1_499_827_319_559,
        recvWindow: 5_000,
        apiSecret: "test-binance-secret-key-0123456789"
    )
    let expectedBinanceSig = "53f4a9505059244bcdd05f66f2fa059ab3b736ab72cb437122f35a8c3fe4b109"
    check(
        "P5 Binance signedQueryString exact vector + trailing signature",
        binanceQuery.hasSuffix("&signature=\(expectedBinanceSig)")
            && binanceQuery.hasPrefix("symbol=LTCBTC&side=BUY&type=LIMIT"),
        binanceQuery
    )

    // Bybit v5 GET and POST signing vectors
    let bybitGetReq = try? BybitTradingClient.buildSignedGETRequest(
        baseURL: "https://api-testnet.bybit.com",
        path: "/v5/position/list",
        queryParams: [("category", "linear"), ("settleCoin", "USDT")],
        apiKey: "XXXXXXXXXX",
        apiSecret: "bybit-test-secret-xyz",
        timestampMs: 1_658_384_431_891,
        recvWindow: "5000"
    )
    check(
        "P5 Bybit v5 GET signature + headers",
        bybitGetReq?.value(forHTTPHeaderField: "X-BAPI-SIGN") == "bd9cfda7aaca06917b61cae9744f4d79aa6bc2fa1f9b64dd744eb5b4847ea93e"
            && bybitGetReq?.value(forHTTPHeaderField: "X-BAPI-API-KEY") == "XXXXXXXXXX"
            && bybitGetReq?.value(forHTTPHeaderField: "X-BAPI-TIMESTAMP") == "1658384431891"
            && bybitGetReq?.value(forHTTPHeaderField: "X-BAPI-RECV-WINDOW") == "5000"
    )

    let bybitPostReq = try? BybitTradingClient.buildSignedPOSTRequest(
        baseURL: "https://api-testnet.bybit.com",
        path: "/v5/order/create",
        body: [
            "symbol": "BTCUSDT",
            "category": "linear",
            "side": "Buy",
            "orderType": "Market",
            "qty": "0.1",
            "stopLoss": "64000",
            "takeProfit": "68000"
        ],
        apiKey: "XXXXXXXXXX",
        apiSecret: "bybit-test-secret-xyz",
        timestampMs: 1_658_384_431_891,
        recvWindow: "5000"
    )
    let wireBody = bybitPostReq?.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
    check(
        "P5 Bybit v5 POST sortedKeys signature == exact wire body",
        bybitPostReq?.value(forHTTPHeaderField: "X-BAPI-SIGN") == "08891fbb36bcddb3ca90432137d7a97b4680d6675472fdb1c3145778f4faa5f0"
            && wireBody == "{\"category\":\"linear\",\"orderType\":\"Market\",\"qty\":\"0.1\",\"side\":\"Buy\",\"stopLoss\":\"64000\",\"symbol\":\"BTCUSDT\",\"takeProfit\":\"68000\"}",
        wireBody
    )
}

// MARK: - 2. TradingModels, Keychain Helpers & Formatting

private func runPhase5ModelsAndFormattingTests() {
    check(
        "P5 ExecutionMode badges & flags",
        ExecutionMode.paper.badgeText == "PAPER"
            && !ExecutionMode.paper.isLive && !ExecutionMode.paper.isSemiAuto && !ExecutionMode.paper.isFullAuto
            && ExecutionMode.testnetSemiAuto.badgeText == "TESTNET" && ExecutionMode.testnetSemiAuto.isSemiAuto
            && ExecutionMode.testnetFullAuto.badgeText == "TESTNET" && ExecutionMode.testnetFullAuto.isFullAuto
            && ExecutionMode.liveSemiAuto.badgeText == "LIVE" && ExecutionMode.liveSemiAuto.isLive && ExecutionMode.liveSemiAuto.isSemiAuto
            && ExecutionMode.liveGuardedFullAuto.badgeText == "LIVE" && ExecutionMode.liveGuardedFullAuto.isLive && ExecutionMode.liveGuardedFullAuto.isFullAuto
    )

    let safeReport = APIKeyPermissionReport(
        exchange: .binance,
        environment: .live,
        canTradeSpot: true,
        canTradeFutures: false,
        withdrawalsEnabled: false,
        isReadOnly: false,
        ipRestricted: true,
        note: "ok"
    )
    let withdrawReport = APIKeyPermissionReport(
        exchange: .binance,
        environment: .live,
        canTradeSpot: true,
        canTradeFutures: true,
        withdrawalsEnabled: true,
        isReadOnly: false,
        ipRestricted: false,
        note: "unsafe"
    )
    let readOnlyReport = APIKeyPermissionReport(
        exchange: .bybit,
        environment: .live,
        canTradeSpot: false,
        canTradeFutures: false,
        withdrawalsEnabled: false,
        isReadOnly: true,
        ipRestricted: false,
        note: "readonly"
    )
    check(
        "P5 APIKeyPermissionReport passedSafetyCheck truth table",
        safeReport.passedSafetyCheck && !withdrawReport.passedSafetyCheck && !readOnlyReport.passedSafetyCheck
    )

    check(
        "P5 Keychain canonical account keys",
        Keychain.Account.tradingAPIKey(exchange: .binance, environment: .testnet) == "trading.binance.testnet.apiKey"
            && Keychain.Account.tradingAPISecret(exchange: .binance, environment: .testnet) == "trading.binance.testnet.apiSecret"
            && Keychain.Account.tradingAPIKey(exchange: .bybit, environment: .live) == "trading.bybit.live.apiKey"
            && Keychain.Account.tradingAPISecret(exchange: .bybit, environment: .live) == "trading.bybit.live.apiSecret"
    )

    // OrderIntent dual ABI: Double and Double? for tp2/tp3
    let intentNonOpt = OrderIntent(
        symbol: "BTCUSDT", market: .futures, side: .long, quantity: 0.1,
        entryPrice: 65_000, stopLoss: 64_000, tp1: 67_000, tp2: 68_000, tp3: 70_000, leverage: 2.0
    )
    let intentOpt = OrderIntent(
        symbol: "BTCUSDT", market: .futures, side: .long, quantity: 0.1,
        entryPrice: 65_000, stopLoss: 64_000, tp1: 67_000, tp2: nil, tp3: nil, leverage: 2.0
    )
    check("P5 OrderIntent dual Double/Double? tp2/tp3 init", intentNonOpt.tp2 == 68_000 && intentOpt.tp2 == nil)

    // POSIX formatting: no commas, no scientific notation
    check(
        "P5 POSIX decimal formatting (no commas, no scientific notation)",
        TradingFormatting.decimal(65_432.5) == "65432.5"
            && TradingFormatting.decimal(0.00000123) == "0.00000123"
            && TradingFormatting.decimal(100.0) == "100"
            && TradingFormatting.decimal(-0.0) == "0"
    )

    // Secret redaction BEFORE 300-char truncation (secret straddling byte 290..321)
    let secret = "S3cr3t+Key/With=Special&Chars99"
    let prefix = String(repeating: "A", count: 290)
    let rawError = "\(prefix)\(secret) tail"
    let sanitized = TradingFormatting.sanitizeErrorMessage(rawError, secrets: [secret], maxLength: 300)
    check(
        "P5 secret redaction runs BEFORE truncation (straddling boundary)",
        !sanitized.contains(secret) && !sanitized.contains("S3cr3t") && sanitized.contains("[REDACTED]"),
        "len=\(sanitized.count)"
    )

    let urlEncodedSecret = "S3cr3t%2BKey%2FWith%3DSpecial%26Chars99"
    let sanitizedEncoded = TradingFormatting.sanitizeErrorMessage("upstream failed: \(urlEncodedSecret)", secrets: [secret])
    check("P5 secret redaction catches URL-encoded variant", !sanitizedEncoded.contains("S3cr3t") && sanitizedEncoded.contains("[REDACTED]"))

    // TradingJSON strict Bool vs Int 0/1 separation (prevents NSNumber bridging bugs)
    if let jsonDict = (try? JSONSerialization.jsonObject(with: Data(#"{"t":true,"f":false,"z":0,"o":1}"#.utf8))) as? [String: Any] {
        check(
            "P5 TradingJSON cleanly separates JSON Bool (true/false) from JSON Int (0/1)",
            TradingJSON.bool(jsonDict["t"]) == true
                && TradingJSON.bool(jsonDict["f"]) == false
                && TradingJSON.bool(jsonDict["z"]) == nil
                && TradingJSON.bool(jsonDict["o"]) == nil
                && TradingJSON.int(jsonDict["z"]) == 0
                && TradingJSON.int(jsonDict["o"]) == 1
                && TradingJSON.int(jsonDict["t"]) == nil
                && TradingJSON.int(jsonDict["f"]) == nil
        )
    } else {
        check("P5 TradingJSON cleanly separates JSON Bool from JSON Int", false)
    }
}

// MARK: - 3. BiometricAuth

private func runPhase5BiometricTests() async {
    let bio = SystemBiometricAuthenticator()
    #if !canImport(LocalAuthentication)
    let res = await bio.authenticate(reason: "Enable Live")
    if case .failure(.biometricFailed) = res {
        check("P5 SystemBiometricAuthenticator Linux fallback", true)
    } else {
        check("P5 SystemBiometricAuthenticator Linux fallback", false, "\(res)")
    }
    #else
    _ = bio
    check("P5 SystemBiometricAuthenticator compiles on Apple platform", true)
    #endif
}

// MARK: - 4. BinanceTradingClient

private func runPhase5BinanceClientTests() async {
    check(
        "P5 Binance exact base URLs",
        BinanceTradingClient.baseURL(environment: .testnet, market: .spot) == "https://testnet.binance.vision"
            && BinanceTradingClient.baseURL(environment: .testnet, market: .futures) == "https://testnet.binancefuture.com"
            && BinanceTradingClient.baseURL(environment: .live, market: .spot) == "https://api.binance.com"
            && BinanceTradingClient.baseURL(environment: .live, market: .futures) == "https://fapi.binance.com"
    )

    let fixedClock: @Sendable () -> Int64 = { 1_760_000_000_000 }

    // Live checkPermissions: trade-only passes
    do {
        let transport = Phase5MockHTTPTransport()
        transport.enqueue(json: #"{"ipRestrict":true,"enableWithdrawals":false,"enableReading":true,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
        let client = BinanceTradingClient(transport: transport, nowMs: fixedClock)
        let report = try await client.checkPermissions(apiKey: "live-key", apiSecret: "live-secret", environment: .live)
        let reqURL = transport.requests.first?.url?.absoluteString ?? ""
        check(
            "P5 Binance Live checkPermissions trade-only passes",
            report.passedSafetyCheck && report.canTradeSpot && report.canTradeFutures && !report.withdrawalsEnabled && report.ipRestricted
                && reqURL.hasPrefix("https://api.binance.com/sapi/v1/account/apiRestrictions?")
                && transport.requests.first?.value(forHTTPHeaderField: "X-MBX-APIKEY") == "live-key"
                && !reqURL.contains("live-secret")
        )
    } catch {
        check("P5 Binance Live checkPermissions trade-only passes", false, "\(error)")
    }

    // Live checkPermissions: withdrawals enabled HARD-REJECTED
    do {
        let transport = Phase5MockHTTPTransport()
        transport.enqueue(json: #"{"enableWithdrawals":true,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
        let client = BinanceTradingClient(transport: transport, nowMs: fixedClock)
        _ = try await client.checkPermissions(apiKey: "k", apiSecret: "s", environment: .live)
        check("P5 Binance Live withdrawals enabled hard-rejected", false, "expected throw")
    } catch let err as TradingSafetyError {
        check("P5 Binance Live withdrawals enabled hard-rejected", err == .withdrawalsEnabledRejected, "\(err)")
    } catch {
        check("P5 Binance Live withdrawals enabled hard-rejected", false, "\(error)")
    }

    // Live checkPermissions: read-only rejected
    do {
        let transport = Phase5MockHTTPTransport()
        transport.enqueue(json: #"{"enableWithdrawals":false,"enableReading":true,"enableSpotAndMarginTrading":false,"enableFutures":false}"#)
        let client = BinanceTradingClient(transport: transport, nowMs: fixedClock)
        _ = try await client.checkPermissions(apiKey: "k", apiSecret: "s", environment: .live)
        check("P5 Binance Live read-only rejected", false, "expected throw")
    } catch let err as TradingSafetyError {
        check("P5 Binance Live read-only rejected", err == .readOnlyKeyRejected, "\(err)")
    } catch {
        check("P5 Binance Live read-only rejected", false, "\(error)")
    }

    // Testnet Spot & Futures checkPermissions: NEVER /sapi/, tolerates canWithdraw: true, rejects canTrade: false
    do {
        let transport = Phase5MockHTTPTransport()
        transport.enqueue(json: #"{"canTrade":true,"canWithdraw":true,"canDeposit":true}"#)
        transport.enqueue(json: #"{"canTrade":true,"canWithdraw":true}"#)
        let client = BinanceTradingClient(transport: transport, nowMs: fixedClock)
        let spotReport = try await client.checkPermissions(apiKey: "tk", apiSecret: "ts", environment: .testnet, market: .spot)
        let futReport = try await client.checkPermissions(apiKey: "tk", apiSecret: "ts", environment: .testnet, market: .futures)
        let url0 = transport.requests[0].url?.absoluteString ?? ""
        let url1 = transport.requests[1].url?.absoluteString ?? ""
        check(
            "P5 Binance Testnet Spot & Futures never call /sapi/ and ignore Testnet canWithdraw:true",
            spotReport.passedSafetyCheck && !spotReport.withdrawalsEnabled && spotReport.canTradeSpot
                && futReport.passedSafetyCheck && !futReport.withdrawalsEnabled && futReport.canTradeFutures
                && url0.hasPrefix("https://testnet.binance.vision/api/v3/account?") && !url0.contains("/sapi/")
                && url1.hasPrefix("https://testnet.binancefuture.com/fapi/v2/account?") && !url1.contains("/sapi/")
        )
    } catch {
        check("P5 Binance Testnet Spot & Futures never call /sapi/ and ignore Testnet canWithdraw:true", false, "\(error)")
    }

    do {
        let transport = Phase5MockHTTPTransport()
        transport.enqueue(json: #"{"canTrade":false,"canWithdraw":false}"#)
        let client = BinanceTradingClient(transport: transport, nowMs: fixedClock)
        _ = try await client.checkPermissions(apiKey: "tk", apiSecret: "ts", environment: .testnet, market: .futures)
        check("P5 Binance Testnet canTrade:false rejected", false)
    } catch let err as TradingSafetyError {
        check("P5 Binance Testnet canTrade:false rejected", err == .readOnlyKeyRejected, "\(err)")
    } catch {
        check("P5 Binance Testnet canTrade:false rejected", false, "\(error)")
    }

    // Pre-flight rejections: 0 HTTP calls
    do {
        let transport = Phase5MockHTTPTransport()
        let client = BinanceTradingClient(transport: transport, nowMs: fixedClock)
        var caughtSpotShort = false
        var caughtMissingSL = false
        var caughtMissingCreds = false
        var caughtPaper = false

        do {
            _ = try await client.placeOrder(phase5ValidIntent(market: .spot, side: .short, entry: 65_000, stopLoss: 66_000, tp1: 63_000), apiKey: "k", apiSecret: "s", environment: .testnet)
        } catch let e as TradingSafetyError where e == .spotShortBlocked { caughtSpotShort = true } catch {}

        do {
            _ = try await client.placeOrder(phase5ValidIntent(stopLoss: 0), apiKey: "k", apiSecret: "s", environment: .testnet)
        } catch let e as TradingSafetyError where e == .missingStopLossOrTakeProfit { caughtMissingSL = true } catch {}

        do {
            _ = try await client.placeOrder(phase5ValidIntent(), apiKey: "", apiSecret: "s", environment: .testnet)
        } catch let e as TradingSafetyError where e == .missingCredentials { caughtMissingCreds = true } catch {}

        do {
            _ = try await client.placeOrder(phase5ValidIntent(), apiKey: "k", apiSecret: "s", environment: .paper)
        } catch is TradingSafetyError { caughtPaper = true } catch {}

        check(
            "P5 Binance placeOrder pre-flight blocks Spot short/missing SL/creds/paper with 0 HTTP calls",
            caughtSpotShort && caughtMissingSL && caughtMissingCreds && caughtPaper && transport.callCount == 0,
            "calls=\(transport.callCount)"
        )
    }

    // Binance Futures happy path with 3 distinct TPs (leverage -> entry -> algo SL -> algo TP1/TP2/TP3)
    do {
        let transport = Phase5MockHTTPTransport()
        transport.enqueue(json: #"{"leverage":3,"symbol":"BTCUSDT"}"#)
        transport.enqueue(json: #"{"orderId":1001,"executedQty":"0.1","avgPrice":"65010.5"}"#)
        transport.enqueue(json: #"{"algoId":2001,"algoStatus":"NEW"}"#)
        transport.enqueue(json: #"{"algoId":2002,"algoStatus":"NEW"}"#)
        transport.enqueue(json: #"{"algoId":2003,"algoStatus":"NEW"}"#)
        transport.enqueue(json: #"{"algoId":2004,"algoStatus":"NEW"}"#)
        let client = BinanceTradingClient(transport: transport, nowMs: fixedClock)
        let intent = phase5ValidIntent(quantity: 0.1, entry: 65_000, stopLoss: 64_000, tp1: 67_000, tp2: 69_000, tp3: 71_000, leverage: 2.5)
        let receipt = try await client.placeOrder(intent, apiKey: "k", apiSecret: "s", environment: .testnet)
        let urls = transport.requests.compactMap { $0.url?.absoluteString }
        let noConditionalOnStandardOrder = !urls.contains { $0.contains("/fapi/v1/order?") && ($0.contains("STOP_MARKET") || $0.contains("TAKE_PROFIT_MARKET")) }
        check(
            "P5 Binance Futures placeOrder uses /fapi/v1/algoOrder for SL+TP1-3 (40/35/25) & never /fapi/v1/order",
            transport.callCount == 6
                && urls[0].contains("/fapi/v1/leverage?") && urls[0].contains("leverage=3")
                && urls[1].contains("/fapi/v1/order?") && urls[1].contains("type=MARKET")
                && urls[2].contains("/fapi/v1/algoOrder?") && urls[2].contains("algoType=CONDITIONAL") && urls[2].contains("type=STOP_MARKET") && urls[2].contains("closePosition=true")
                && urls[3].contains("/fapi/v1/algoOrder?") && urls[3].contains("type=TAKE_PROFIT_MARKET") && urls[3].contains("quantity=0.04")
                && urls[4].contains("/fapi/v1/algoOrder?") && urls[4].contains("quantity=0.035")
                && urls[5].contains("/fapi/v1/algoOrder?") && urls[5].contains("quantity=0.025")
                && noConditionalOnStandardOrder
                && receipt.entryOrderId == "1001" && receipt.stopLossOrderId == "2001" && receipt.takeProfitOrderIds == ["2002", "2003", "2004"]
                && abs(receipt.averageEntryPrice - 65_010.5) < 1e-6
        )
    } catch {
        check("P5 Binance Futures placeOrder uses /fapi/v1/algoOrder for SL+TP1-3", false, "\(error)")
    }

    // Binance Futures: optional TP2 failure after SL+TP1 attached is absorbed cleanly
    do {
        let transport = Phase5MockHTTPTransport()
        transport.enqueue(json: #"{"leverage":1}"#)
        transport.enqueue(json: #"{"orderId":1010,"executedQty":"0.1","avgPrice":"65000"}"#)
        transport.enqueue(json: #"{"algoId":2010}"#)
        transport.enqueue(json: #"{"algoId":2011}"#)
        transport.enqueue(json: #"{"code":-4005,"msg":"min qty"}"#, statusCode: 400)
        let client = BinanceTradingClient(transport: transport, nowMs: fixedClock)
        let intent = phase5ValidIntent(tp1: 67_000, tp2: 69_000, tp3: 71_000, leverage: 0.25)
        let receipt = try await client.placeOrder(intent, apiKey: "k", apiSecret: "s", environment: .testnet)
        check(
            "P5 Binance Futures absorbs optional TP2/TP3 error after SL+TP1 attached & clamps <1x lev to 1",
            receipt.stopLossOrderId == "2010" && receipt.takeProfitOrderIds == ["2011"]
                && (transport.requests[0].url?.absoluteString.contains("leverage=1") ?? false)
        )
    } catch {
        check("P5 Binance Futures absorbs optional TP2/TP3 error after SL+TP1 attached", false, "\(error)")
    }

    // Binance Futures SL attach failure -> emergency reduceOnly MARKET close + secret redaction
    do {
        let secret = "BINANCE_SUPER_SECRET_XYZ_987"
        let transport = Phase5MockHTTPTransport()
        transport.enqueue(json: #"{"leverage":3}"#)
        transport.enqueue(json: #"{"orderId":3001,"executedQty":"0.2","avgPrice":"65000"}"#)
        transport.enqueue(json: "{\"code\":-4120,\"msg\":\"Order type not supported for \(secret)\"}", statusCode: 400)
        transport.enqueue(json: #"{"orderId":3002,"executedQty":"0.2","status":"FILLED"}"#)
        let client = BinanceTradingClient(transport: transport, nowMs: fixedClock)
        _ = try await client.placeOrder(phase5ValidIntent(quantity: 0.2), apiKey: "k", apiSecret: secret, environment: .testnet)
        check("P5 Binance Futures SL fail triggers emergency reduceOnly close", false, "expected throw")
    } catch let err as TradingSafetyError {
        if case .slAttachFailedEmergencyClosed(let detail) = err {
            check(
                "P5 Binance Futures SL fail triggers emergency reduceOnly close + redacts secret",
                !detail.contains("BINANCE_SUPER_SECRET_XYZ_987") && detail.contains("[REDACTED]") && detail.contains("3002"),
                detail
            )
        } else {
            check("P5 Binance Futures SL fail triggers emergency reduceOnly close + redacts secret", false, "\(err)")
        }
    } catch {
        check("P5 Binance Futures SL fail triggers emergency reduceOnly close + redacts secret", false, "\(error)")
    }

    // Verify exact emergency close request parameters
    do {
        let transport = Phase5MockHTTPTransport()
        transport.enqueue(json: #"{"leverage":2}"#)
        transport.enqueue(json: #"{"orderId":4001,"executedQty":"0.5","avgPrice":"65000"}"#)
        transport.enqueue(json: #"{"code":-1000,"msg":"SL rejected"}"#, statusCode: 500)
        transport.enqueue(json: #"{"orderId":4002}"#)
        let client = BinanceTradingClient(transport: transport, nowMs: fixedClock)
        _ = try? await client.placeOrder(phase5ValidIntent(side: .short, quantity: 0.5, entry: 65_000, stopLoss: 66_000, tp1: 63_000, leverage: 2), apiKey: "k", apiSecret: "s", environment: .testnet)
        let closeURL = transport.requests.count == 4 ? (transport.requests[3].url?.absoluteString ?? "") : ""
        check(
            "P5 Binance Futures SHORT emergency close uses opposite side=BUY & reduceOnly=true",
            transport.callCount == 4 && closeURL.contains("/fapi/v1/order?") && closeURL.contains("side=BUY") && closeURL.contains("type=MARKET") && closeURL.contains("reduceOnly=true"),
            closeURL
        )
    }

    // Binance Spot happy path (MARKET BUY -> /api/v3/orderList/oco) + Spot OCO fail emergency SELL
    do {
        let transport = Phase5MockHTTPTransport()
        transport.enqueue(json: #"{"orderId":5001,"executedQty":"0.1","cummulativeQuoteQty":"6505.0"}"#)
        transport.enqueue(json: #"{"orderListId":5002,"orderReports":[{"orderId":5003,"type":"STOP_LOSS_LIMIT"},{"orderId":5004,"type":"LIMIT_MAKER"}]}"#)
        let client = BinanceTradingClient(transport: transport, nowMs: fixedClock)
        let receipt = try await client.placeOrder(phase5ValidIntent(market: .spot, side: .long, quantity: 0.1, leverage: 1.0), apiKey: "k", apiSecret: "s", environment: .testnet)
        let url0 = transport.requests[0].url?.absoluteString ?? ""
        let url1 = transport.requests[1].url?.absoluteString ?? ""
        check(
            "P5 Binance Spot placeOrder uses /api/v3/order -> /api/v3/orderList/oco",
            transport.callCount == 2
                && url0.contains("https://testnet.binance.vision/api/v3/order?") && url0.contains("side=BUY")
                && url1.contains("https://testnet.binance.vision/api/v3/orderList/oco?") && url1.contains("side=SELL")
                && receipt.entryOrderId == "5001" && receipt.stopLossOrderId == "5003" && receipt.takeProfitOrderIds == ["5004"]
                && abs(receipt.averageEntryPrice - 65_050.0) < 1e-6
        )
    } catch {
        check("P5 Binance Spot placeOrder uses /api/v3/order -> /api/v3/orderList/oco", false, "\(error)")
    }

    do {
        let transport = Phase5MockHTTPTransport()
        transport.enqueue(json: #"{"orderId":6001,"executedQty":"0.1","cummulativeQuoteQty":"6500.0"}"#)
        transport.enqueue(json: #"{"code":-2010,"msg":"OCO failed"}"#, statusCode: 400)
        transport.enqueue(json: #"{"orderId":6002}"#)
        let client = BinanceTradingClient(transport: transport, nowMs: fixedClock)
        var gotEmergency = false
        do {
            _ = try await client.placeOrder(phase5ValidIntent(market: .spot, side: .long, quantity: 0.1, leverage: 1.0), apiKey: "k", apiSecret: "s", environment: .testnet)
        } catch let e as TradingSafetyError {
            if case .slAttachFailedEmergencyClosed = e { gotEmergency = true }
        }
        let closeURL = transport.requests.count == 3 ? (transport.requests[2].url?.absoluteString ?? "") : ""
        check(
            "P5 Binance Spot OCO fail triggers emergency MARKET SELL",
            gotEmergency && transport.callCount == 3 && closeURL.contains("/api/v3/order?") && closeURL.contains("side=SELL") && closeURL.contains("type=MARKET")
        )
    } catch {
        check("P5 Binance Spot OCO fail triggers emergency MARKET SELL", false, "\(error)")
    }

    // Binance fetchPositions filters zero positionAmt & maps negative to .short with positive qty
    do {
        let transport = Phase5MockHTTPTransport()
        transport.enqueue(json: #"""
        [
            {"symbol":"BTCUSDT","positionAmt":"0.25","entryPrice":"64000","markPrice":"65000","unRealizedProfit":"250.5","leverage":"3","liquidationPrice":"45000","positionSide":"BOTH"},
            {"symbol":"ETHUSDT","positionAmt":"0","entryPrice":"0","markPrice":"3000","unRealizedProfit":"0","leverage":"5","liquidationPrice":"0","positionSide":"BOTH"},
            {"symbol":"SOLUSDT","positionAmt":"-12.5","entryPrice":"150","markPrice":"140","unRealizedProfit":"125.0","leverage":"4","liquidationPrice":"190","positionSide":"BOTH"}
        ]
        """#)
        let client = BinanceTradingClient(transport: transport, nowMs: fixedClock)
        let positions = try await client.fetchPositions(apiKey: "k", apiSecret: "s", environment: .live)
        check(
            "P5 Binance fetchPositions filters zero & maps negative qty -> .short with positive abs qty",
            positions.count == 2
                && positions[0].symbol == "BTCUSDT" && positions[0].side == .long && abs(positions[0].quantity - 0.25) < 1e-9
                && positions[1].symbol == "SOLUSDT" && positions[1].side == .short && abs(positions[1].quantity - 12.5) < 1e-9
                && abs(positions[1].unrealizedPnL - 125.0) < 1e-9 && positions[1].liquidationPrice == 190
        )
    } catch {
        check("P5 Binance fetchPositions filters zero & maps negative qty", false, "\(error)")
    }
}

// MARK: - 5. BybitTradingClient

private func runPhase5BybitClientTests() async {
    check(
        "P5 Bybit exact base URLs",
        BybitTradingClient.baseURL(environment: .testnet) == "https://api-testnet.bybit.com"
            && BybitTradingClient.baseURL(environment: .live) == "https://api.bybit.com"
    )

    let fixedClock: @Sendable () -> Int64 = { 1_760_000_000_000 }

    // Bybit checkPermissions: trade-only passes
    do {
        let transport = Phase5MockHTTPTransport()
        transport.enqueue(json: #"{"retCode":0,"retMsg":"OK","result":{"readOnly":0,"ips":["1.2.3.4"],"permissions":{"ContractTrade":["Order","Position"],"Spot":["SpotTrade"],"Wallet":["AccountTransfer"]}}}"#)
        let client = BybitTradingClient(transport: transport, nowMs: fixedClock)
        let report = try await client.checkPermissions(apiKey: "bk", apiSecret: "bs", environment: .live)
        check(
            "P5 Bybit checkPermissions trade-only passes",
            report.passedSafetyCheck && report.canTradeSpot && report.canTradeFutures && !report.withdrawalsEnabled && report.ipRestricted
        )
    } catch {
        check("P5 Bybit checkPermissions trade-only passes", false, "\(error)")
    }

    // Bybit checkPermissions: Spot-only key returns cleanly without throwing
    do {
        let transport = Phase5MockHTTPTransport()
        transport.enqueue(json: #"{"retCode":0,"retMsg":"OK","result":{"readOnly":0,"ips":["*"],"permissions":{"ContractTrade":[],"Spot":["SpotTrade"],"Wallet":[]}}}"#)
        let client = BybitTradingClient(transport: transport, nowMs: fixedClock)
        let report = try await client.checkPermissions(apiKey: "bk", apiSecret: "bs", environment: .live)
        check(
            "P5 Bybit Spot-only key returns cleanly (canTradeSpot=true, canTradeFutures=false)",
            report.passedSafetyCheck && report.canTradeSpot && !report.canTradeFutures && !report.ipRestricted
        )
    } catch {
        check("P5 Bybit Spot-only key returns cleanly", false, "\(error)")
    }

    // Bybit checkPermissions: Withdraw in ANY bucket -> hard-rejected
    do {
        let transport = Phase5MockHTTPTransport()
        transport.enqueue(json: #"{"retCode":0,"retMsg":"OK","result":{"readOnly":0,"permissions":{"ContractTrade":["Order"],"Exchange":["subAccountWithdraw"]}}}"#)
        let client = BybitTradingClient(transport: transport, nowMs: fixedClock)
        _ = try await client.checkPermissions(apiKey: "bk", apiSecret: "bs", environment: .live)
        check("P5 Bybit withdrawal permission in any bucket hard-rejected", false)
    } catch let err as TradingSafetyError {
        check("P5 Bybit withdrawal permission in any bucket hard-rejected", err == .withdrawalsEnabledRejected, "\(err)")
    } catch {
        check("P5 Bybit withdrawal permission in any bucket hard-rejected", false, "\(error)")
    }

    // Bybit checkPermissions: readOnly == 1 -> rejected
    do {
        let transport = Phase5MockHTTPTransport()
        transport.enqueue(json: #"{"retCode":0,"retMsg":"OK","result":{"readOnly":1,"permissions":{"ContractTrade":["Order"]}}}"#)
        let client = BybitTradingClient(transport: transport, nowMs: fixedClock)
        _ = try await client.checkPermissions(apiKey: "bk", apiSecret: "bs", environment: .testnet)
        check("P5 Bybit readOnly==1 rejected", false)
    } catch let err as TradingSafetyError {
        check("P5 Bybit readOnly==1 rejected", err == .readOnlyKeyRejected, "\(err)")
    } catch {
        check("P5 Bybit readOnly==1 rejected", false, "\(error)")
    }

    // Bybit placeOrder Futures: accepts retCode 110043 on set-leverage + atomic SL & TP on /v5/order/create
    do {
        let transport = Phase5MockHTTPTransport()
        transport.enqueue(json: #"{"retCode":110043,"retMsg":"leverage not modified","result":{}}"#)
        transport.enqueue(json: #"{"retCode":0,"retMsg":"OK","result":{"orderId":"bybit-ord-123"}}"#)
        let client = BybitTradingClient(transport: transport, nowMs: fixedClock)
        let receipt = try await client.placeOrder(phase5ValidIntent(leverage: 4.0), apiKey: "bk", apiSecret: "bs", environment: .testnet)
        let levURL = transport.requests[0].url?.absoluteString ?? ""
        let ordURL = transport.requests[1].url?.absoluteString ?? ""
        let ordBody = transport.requests[1].httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        check(
            "P5 Bybit Futures placeOrder accepts retCode 110043 & sends atomic stopLoss/takeProfit",
            transport.callCount == 2
                && levURL == "https://api-testnet.bybit.com/v5/position/set-leverage"
                && ordURL == "https://api-testnet.bybit.com/v5/order/create"
                && ordBody.contains("\"stopLoss\":\"64000\"") && ordBody.contains("\"takeProfit\":\"67000\"")
                && receipt.entryOrderId == "bybit-ord-123" && receipt.stopLossOrderId != nil && !receipt.takeProfitOrderIds.isEmpty
        )
    } catch {
        check("P5 Bybit Futures placeOrder accepts retCode 110043", false, "\(error)")
    }

    // Bybit placeOrder Spot skips set-leverage (1 HTTP call only)
    do {
        let transport = Phase5MockHTTPTransport()
        transport.enqueue(json: #"{"retCode":0,"retMsg":"OK","result":{"orderId":"bybit-spot-1"}}"#)
        let client = BybitTradingClient(transport: transport, nowMs: fixedClock)
        let receipt = try await client.placeOrder(phase5ValidIntent(market: .spot, side: .long, leverage: 1.0), apiKey: "bk", apiSecret: "bs", environment: .testnet)
        check(
            "P5 Bybit Spot skips set-leverage and submits 1 atomic order",
            transport.callCount == 1 && receipt.entryOrderId == "bybit-spot-1"
                && (transport.requests[0].url?.absoluteString.hasSuffix("/v5/order/create") ?? false)
        )
    } catch {
        check("P5 Bybit Spot skips set-leverage", false, "\(error)")
    }

    // Bybit non-zero retCode on HTTP 200 throws .exchangeError and redacts secret BEFORE truncation
    do {
        let secret = "BYBIT_PRIVATE_SECRET_777"
        let pad = String(repeating: "x", count: 295)
        let transport = Phase5MockHTTPTransport()
        transport.enqueue(json: "{\"retCode\":10001,\"retMsg\":\"\(pad)\(secret) bad param\",\"result\":{}}", statusCode: 200)
        let client = BybitTradingClient(transport: transport, nowMs: fixedClock)
        _ = try await client.placeOrder(phase5ValidIntent(market: .spot, side: .long, leverage: 1.0), apiKey: "bk", apiSecret: secret, environment: .testnet)
        check("P5 Bybit non-zero retCode on HTTP 200 throws & redacts secret", false)
    } catch let err as TradingSafetyError {
        if case .exchangeError(let code, let msg) = err {
            check(
                "P5 Bybit non-zero retCode on HTTP 200 throws & redacts secret before truncation",
                code == 10001 && !msg.contains("BYBIT_PRIVATE_SECRET_777") && !msg.contains("BYBIT_PRIVATE"),
                "code=\(code) msgLen=\(msg.count)"
            )
        } else {
            check("P5 Bybit non-zero retCode on HTTP 200 throws & redacts secret", false, "\(err)")
        }
    } catch {
        check("P5 Bybit non-zero retCode on HTTP 200 throws & redacts secret", false, "\(error)")
    }

    // Bybit pre-flight Spot short -> 0 HTTP calls
    do {
        let transport = Phase5MockHTTPTransport()
        let client = BybitTradingClient(transport: transport, nowMs: fixedClock)
        var blocked = false
        do {
            _ = try await client.placeOrder(phase5ValidIntent(market: .spot, side: .short, entry: 65_000, stopLoss: 66_000, tp1: 63_000), apiKey: "k", apiSecret: "s", environment: .testnet)
        } catch let e as TradingSafetyError where e == .spotShortBlocked { blocked = true } catch {}
        check("P5 Bybit pre-flight Spot short blocked with 0 HTTP calls", blocked && transport.callCount == 0)
    }

    // Bybit fetchPositions filters size == 0, supports unrealisedPnl & unrealizedPnl, parses SL/TP/liqPrice
    do {
        let transport = Phase5MockHTTPTransport()
        transport.enqueue(json: #"""
        {"retCode":0,"retMsg":"OK","result":{"list":[
            {"symbol":"BTCUSDT","side":"Buy","size":"0.2","avgPrice":"64500","markPrice":"65500","unrealisedPnl":"200.0","leverage":"3","stopLoss":"63000","takeProfit":"68000","liqPrice":"44000","positionIdx":0},
            {"symbol":"ETHUSDT","side":"None","size":"0","avgPrice":"0","markPrice":"3000","unrealisedPnl":"0","leverage":"2","stopLoss":"","takeProfit":"","liqPrice":""},
            {"symbol":"SOLUSDT","side":"Sell","size":"10","avgPrice":"160","markPrice":"155","unrealizedPnl":"50.0","leverage":"5","stopLoss":"165","takeProfit":"145","liqPrice":"192","positionIdx":0}
        ]}}
        """#)
        let client = BybitTradingClient(transport: transport, nowMs: fixedClock)
        let positions = try await client.fetchPositions(apiKey: "bk", apiSecret: "bs", environment: .testnet)
        check(
            "P5 Bybit fetchPositions filters zero, parses unrealisedPnl/unrealizedPnl + SL/TP/liqPrice",
            positions.count == 2
                && positions[0].symbol == "BTCUSDT" && positions[0].side == .long && positions[0].stopLoss == 63_000 && positions[0].takeProfit == 68_000 && positions[0].liquidationPrice == 44_000
                && positions[1].symbol == "SOLUSDT" && positions[1].side == .short && abs(positions[1].unrealizedPnL - 50.0) < 1e-9 && positions[1].stopLoss == 165
        )
    } catch {
        check("P5 Bybit fetchPositions parsing", false, "\(error)")
    }
}

// MARK: - 6. TradingSafetyController

private func runPhase5SafetyControllerTests() async {
    let controller = TradingSafetyController()
    check(
        "P5 TradingSafetyController defaults (.paper, not paused, testnetValidated=false & writable)",
        controller.mode == .paper && !controller.isEmergencyPaused && !controller.testnetValidated
    )
    controller.testnetValidated = true
    check("P5 TradingSafetyController testnetValidated writable", controller.testnetValidated)
    controller.testnetValidated = false

    // Position sizing: unclamped 1% risk
    do {
        let sizing = try TradingSafetyController.computePositionSizing(
            equity: 10_000, riskPercent: 1.0, entry: 50_000, stopLoss: 49_000, maxLeverage: 5.0
        )
        check(
            "P5 computePositionSizing unclamped 1% risk",
            abs(sizing.quantity - 0.1) < 1e-9
                && abs(sizing.notionalUSD - 5_000) < 1e-6
                && abs(sizing.riskUSD - 100) < 1e-6
                && abs(sizing.effectiveLeverage - 0.5) < 1e-9
        )
    } catch {
        check("P5 computePositionSizing unclamped 1% risk", false, "\(error)")
    }

    // Position sizing: tight stop clamps to equity * maxLeverage & recalculates actual riskUSD
    do {
        let sizing = try TradingSafetyController.computePositionSizing(
            equity: 10_000, riskPercent: 1.0, entry: 50_000, stopLoss: 49_950, maxLeverage: 5.0
        )
        check(
            "P5 computePositionSizing tight stop clamps leverage to 5x & actual riskUSD=$50",
            abs(sizing.quantity - 1.0) < 1e-9
                && abs(sizing.notionalUSD - 50_000) < 1e-6
                && abs(sizing.riskUSD - 50.0) < 1e-6
                && abs(sizing.effectiveLeverage - 5.0) < 1e-9
        )
    } catch {
        check("P5 computePositionSizing tight stop clamps leverage", false, "\(error)")
    }

    // Position sizing: invalid inputs rejected
    let invalidSizingCases: [(Double, Double, Double, Double, Double)] = [
        (0, 1, 50_000, 49_000, 5),
        (10_000, 0, 50_000, 49_000, 5),
        (10_000, 101, 50_000, 49_000, 5),
        (10_000, 1, 50_000, 50_000, 5),
        (10_000, 1, 50_000, 49_000, 0),
        (.nan, 1, 50_000, 49_000, 5),
        (10_000, 1, .infinity, 49_000, 5)
    ]
    var allSizingRejected = true
    for c in invalidSizingCases {
        if (try? TradingSafetyController.computePositionSizing(equity: c.0, riskPercent: c.1, entry: c.2, stopLoss: c.3, maxLeverage: c.4)) != nil {
            allSizingRejected = false
        }
    }
    check("P5 computePositionSizing rejects zero/equal/NaN/Inf/>100% inputs", allSizingRejected)

    // validateOrderIntent
    let cfg = TradingSafetyConfig()
    check(
        "P5 validateOrderIntent accepts valid <1x leverage & monotonic TP1<=TP2<=TP3",
        (try? TradingSafetyController.validateOrderIntent(
            phase5ValidIntent(tp1: 67_000, tp2: 67_000, tp3: 70_000, leverage: 0.25),
            market: .futures,
            config: cfg
        )) != nil
    )

    var levCapRejected = false
    do {
        try TradingSafetyController.validateOrderIntent(phase5ValidIntent(leverage: 5.1), market: .futures, config: cfg)
    } catch let e as TradingSafetyError {
        if case .leverageExceedsCap(let req, let cap) = e, abs(req - 5.1) < 1e-9, abs(cap - 5.0) < 1e-9 {
            levCapRejected = true
        }
    } catch {}
    check("P5 validateOrderIntent rejects leverage > cap", levCapRejected)

    var invertedTP2Rejected = false
    do {
        try TradingSafetyController.validateOrderIntent(phase5ValidIntent(tp1: 67_000, tp2: 66_000), market: .futures, config: cfg)
    } catch let e as TradingSafetyError where e == .invalidPriceGeometry {
        invertedTP2Rejected = true
    } catch {}
    check("P5 validateOrderIntent rejects inverted TP2 < TP1 on Long", invertedTP2Rejected)

    // Mode transition state machine
    let bio = Phase5MockBiometric(result: .success(()))
    let goodReport = APIKeyPermissionReport(
        exchange: .binance, environment: .live, canTradeSpot: true, canTradeFutures: true,
        withdrawalsEnabled: false, isReadOnly: false, ipRestricted: true, note: "ok"
    )
    let badWithdrawReport = APIKeyPermissionReport(
        exchange: .binance, environment: .live, canTradeSpot: true, canTradeFutures: true,
        withdrawalsEnabled: true, isReadOnly: false, ipRestricted: false, note: "withdraw"
    )
    let badReadOnlyReport = APIKeyPermissionReport(
        exchange: .binance, environment: .live, canTradeSpot: false, canTradeFutures: false,
        withdrawalsEnabled: false, isReadOnly: true, ipRestricted: false, note: "ro"
    )

    let rNoTestnet = await controller.requestModeTransition(to: .liveSemiAuto, testnetValidated: false, permissionReport: goodReport, biometric: bio)
    let rNoReport = await controller.requestModeTransition(to: .liveSemiAuto, testnetValidated: true, permissionReport: nil, biometric: bio)
    let rWithdraw = await controller.requestModeTransition(to: .liveSemiAuto, testnetValidated: true, permissionReport: badWithdrawReport, biometric: bio)
    let rReadOnly = await controller.requestModeTransition(to: .liveSemiAuto, testnetValidated: true, permissionReport: badReadOnlyReport, biometric: bio)
    check(
        "P5 Live transition checks testnetValidated/report/withdraw/readOnly BEFORE Face ID (0 prompts)",
        rNoTestnet == .failure(.testnetNotValidated)
            && rNoReport == .failure(.missingCredentials)
            && rWithdraw == .failure(.withdrawalsEnabledRejected)
            && rReadOnly == .failure(.readOnlyKeyRejected)
            && bio.callCount == 0 && controller.mode == .paper
    )

    bio.setResult(.failure(.biometricFailed("User cancelled")))
    let rBioFail = await controller.requestModeTransition(to: .liveSemiAuto, testnetValidated: true, permissionReport: goodReport, biometric: bio)
    check(
        "P5 Live transition biometric failure leaves mode unchanged",
        rBioFail == .failure(.biometricFailed("User cancelled")) && bio.callCount == 1 && controller.mode == .paper
    )

    bio.setResult(.success(()))
    let rLiveOK = await controller.requestModeTransition(to: .liveGuardedFullAuto, testnetValidated: true, permissionReport: goodReport, biometric: bio)
    check("P5 Live transition succeeds when all gates + Face ID pass", rLiveOK == .success(.liveGuardedFullAuto) && controller.mode == .liveGuardedFullAuto && bio.callCount == 2)

    let bioBeforePaper = bio.callCount
    let rPaper = await controller.requestModeTransition(to: .paper, testnetValidated: false, permissionReport: nil, biometric: bio)
    check("P5 Transition to .paper always succeeds with 0 Face ID calls", rPaper == .success(.paper) && controller.mode == .paper && bio.callCount == bioBeforePaper)

    func isSuccess(_ r: Result<Void, TradingSafetyError>) -> Bool {
        if case .success = r { return true }
        return false
    }
    func failureOf(_ r: Result<Void, TradingSafetyError>) -> TradingSafetyError? {
        if case .failure(let e) = r { return e }
        return nil
    }

    // Full-auto gate + Discipline Guard kill-switch latch
    let sig = phase5MakeSignal()
    let gatePass = controller.evaluateFullAutoGate(
        signal: sig, isForegrounded: true, isEmergencyPaused: false, disciplineStatus: .clear,
        openPositionsCount: 1, existingSymbols: ["ETHUSDT"], config: cfg
    )
    check("P5 evaluateFullAutoGate passes qualifying foreground signal", isSuccess(gatePass))

    let gateBg = controller.evaluateFullAutoGate(
        signal: sig, isForegrounded: false, isEmergencyPaused: false, disciplineStatus: .clear,
        openPositionsCount: 0, existingSymbols: [], config: cfg
    )
    let gateMaxPos = controller.evaluateFullAutoGate(
        signal: sig, isForegrounded: true, isEmergencyPaused: false, disciplineStatus: .clear,
        openPositionsCount: 3, existingSymbols: ["ETHUSDT", "SOLUSDT", "XRPUSDT"], config: cfg
    )
    let gateDup = controller.evaluateFullAutoGate(
        signal: sig, isForegrounded: true, isEmergencyPaused: false, disciplineStatus: .clear,
        openPositionsCount: 1, existingSymbols: ["btcusdt"], config: cfg
    )
    let gateLowConf = controller.evaluateFullAutoGate(
        signal: phase5MakeSignal(confidence: 55.0), isForegrounded: true, isEmergencyPaused: false, disciplineStatus: .clear,
        openPositionsCount: 0, existingSymbols: [], config: cfg
    )
    let gateSpotShort = controller.evaluateFullAutoGate(
        signal: phase5MakeSignal(market: .spot, side: .short, entry: 65_000, stopLoss: 66_000, tp1: 63_000),
        isForegrounded: true, isEmergencyPaused: false, disciplineStatus: .clear,
        openPositionsCount: 0, existingSymbols: [], config: cfg
    )
    check(
        "P5 evaluateFullAutoGate enforces background/maxPos/duplicate/confidence/spotShort",
        failureOf(gateBg) == .notForegrounded
            && failureOf(gateMaxPos) == .maxOpenPositionsReached(3)
            && failureOf(gateDup) == .duplicatePosition("BTCUSDT")
            && failureOf(gateLowConf) == .confidenceTooLow
            && failureOf(gateSpotShort) == .spotShortBlocked
    )

    // Kill-switch latching on Discipline Guard lock
    let gateLock = controller.evaluateFullAutoGate(
        signal: sig, isForegrounded: true, isEmergencyPaused: false,
        disciplineStatus: .locked(reason: "3 consecutive losses", unlocksAt: nil),
        openPositionsCount: 0, existingSymbols: [], config: cfg
    )
    let gateAfterLockBeforeResume = controller.evaluateFullAutoGate(
        signal: sig, isForegrounded: true, isEmergencyPaused: false, disciplineStatus: .clear,
        openPositionsCount: 0, existingSymbols: [], config: cfg
    )
    controller.resumeAutoTrading()
    let gateAfterResume = controller.evaluateFullAutoGate(
        signal: sig, isForegrounded: true, isEmergencyPaused: false, disciplineStatus: .clear,
        openPositionsCount: 0, existingSymbols: [], config: cfg
    )
    check(
        "P5 Discipline Guard lock latches isEmergencyPaused until explicit resumeAutoTrading()",
        failureOf(gateLock) == .disciplineGuardLocked("3 consecutive losses")
            && failureOf(gateAfterLockBeforeResume) == .autoTradingPaused
            && !controller.isEmergencyPaused
            && isSuccess(gateAfterResume)
    )
}

// MARK: - 7. OrderExecutor

private func runPhase5OrderExecutorTests() async {
    let fixedClock: @Sendable () -> Int64 = { 1_760_000_000_000 }
    let secret = "EXEC_SECRET_TOP_CONFIDENTIAL_999"

    // Semi-auto happy path while safetyController.mode == .paper -> audit badge matches explicit environment ("TESTNET")
    do {
        let bTransport = Phase5MockHTTPTransport()
        bTransport.enqueue(json: #"{"leverage":3}"#)
        bTransport.enqueue(json: #"{"orderId":7001,"executedQty":"0.1","avgPrice":"65000"}"#)
        bTransport.enqueue(json: #"{"algoId":7002}"#)
        bTransport.enqueue(json: #"{"algoId":7003}"#)
        let store = InMemorySecretStore(initial: [
            Keychain.Account.tradingAPIKey(exchange: .binance, environment: .testnet): "key-1",
            Keychain.Account.tradingAPISecret(exchange: .binance, environment: .testnet): secret
        ])
        let bio = Phase5MockBiometric(result: .success(()))
        let safety = TradingSafetyController() // still .paper!
        let executor = OrderExecutor(
            binanceClient: BinanceTradingClient(transport: bTransport, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            secretStore: store,
            biometric: bio,
            safetyController: safety
        )

        let receipt = try await executor.executeSemiAuto(
            intent: phase5ValidIntent(),
            exchange: .binance,
            environment: .testnet
        )
        let audit = executor.auditLog.last
        check(
            "P5 OrderExecutor executeSemiAuto (4-param) prompts Face ID & logs TESTNET badge even if safety.mode==.paper",
            receipt.entryOrderId == "7001"
                && bio.callCount == 1
                && audit?.succeeded == true
                && audit?.mode.badgeText == "TESTNET"
                && !(audit?.detail.contains(secret) ?? true)
        )
    } catch {
        check("P5 OrderExecutor executeSemiAuto happy path", false, "\(error)")
    }

    // Semi-auto biometric rejection -> 0 HTTP calls
    do {
        let bTransport = Phase5MockHTTPTransport()
        let store = InMemorySecretStore(initial: [
            Keychain.Account.tradingAPIKey(exchange: .binance, environment: .live): "key-1",
            Keychain.Account.tradingAPISecret(exchange: .binance, environment: .live): secret
        ])
        let bio = Phase5MockBiometric(result: .failure(.biometricFailed("Denied")))
        let executor = OrderExecutor(
            binanceClient: BinanceTradingClient(transport: bTransport, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            secretStore: store,
            biometric: bio,
            safetyController: TradingSafetyController()
        )
        var gotBioFail = false
        do {
            _ = try await executor.executeSemiAuto(intent: phase5ValidIntent(), exchange: .binance, environment: .live)
        } catch let e as TradingSafetyError {
            if case .biometricFailed = e { gotBioFail = true }
        }
        check(
            "P5 OrderExecutor executeSemiAuto biometric reject -> 0 HTTP calls + LIVE audit badge",
            gotBioFail && bTransport.callCount == 0 && executor.auditLog.last?.mode.badgeText == "LIVE" && executor.auditLog.last?.succeeded == false
        )
    } catch {
        check("P5 OrderExecutor executeSemiAuto biometric reject", false, "\(error)")
    }

    // Full-auto SL attach failure -> latches safetyController.isEmergencyPaused = true + logs failed audit without secret
    do {
        let bTransport = Phase5MockHTTPTransport()
        bTransport.enqueue(json: #"{"leverage":1}"#)
        bTransport.enqueue(json: #"{"orderId":8001,"executedQty":"0.1","avgPrice":"65000"}"#)
        bTransport.enqueue(json: "{\"code\":-4120,\"msg\":\"SL rejected with \(secret)\"}", statusCode: 400)
        bTransport.enqueue(json: #"{"orderId":8002}"#)
        let store = InMemorySecretStore(initial: [
            Keychain.Account.tradingAPIKey(exchange: .binance, environment: .live): "key-1",
            Keychain.Account.tradingAPISecret(exchange: .binance, environment: .live): secret
        ])
        let safety = TradingSafetyController()
        let executor = OrderExecutor(
            binanceClient: BinanceTradingClient(transport: bTransport, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            secretStore: store,
            biometric: Phase5MockBiometric(),
            safetyController: safety
        )

        var caughtEmergency = false
        do {
            _ = try await executor.executeFullAuto(
                signal: phase5MakeSignal(),
                exchange: .binance,
                environment: .live,
                accountEquity: 10_000,
                isForegrounded: true,
                isEmergencyPaused: false,
                disciplineStatus: .clear,
                openPositionsCount: 0,
                existingSymbols: [],
                config: TradingSafetyConfig()
            )
        } catch let e as TradingSafetyError {
            if case .slAttachFailedEmergencyClosed = e { caughtEmergency = true }
        }
        let audit = executor.auditLog.last
        check(
            "P5 OrderExecutor executeFullAuto SL fail latches isEmergencyPaused & scrubs secret in audit",
            caughtEmergency && safety.isEmergencyPaused
                && audit?.succeeded == false
                && audit?.mode.badgeText == "LIVE"
                && !(audit?.detail.contains(secret) ?? true)
        )
    } catch {
        check("P5 OrderExecutor executeFullAuto SL fail latch", false, "\(error)")
    }

    // Full-auto happy path on Bybit (0 Face ID prompts per auto trade)
    do {
        let yTransport = Phase5MockHTTPTransport()
        yTransport.enqueue(json: #"{"retCode":0,"retMsg":"OK","result":{}}"#)
        yTransport.enqueue(json: #"{"retCode":0,"retMsg":"OK","result":{"orderId":"bybit-auto-42"}}"#)
        let store = InMemorySecretStore(initial: [
            Keychain.Account.tradingAPIKey(exchange: .bybit, environment: .testnet): "bybit-key",
            Keychain.Account.tradingAPISecret(exchange: .bybit, environment: .testnet): secret
        ])
        let bio = Phase5MockBiometric()
        let executor = OrderExecutor(
            binanceClient: BinanceTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: yTransport, nowMs: fixedClock),
            secretStore: store,
            biometric: bio,
            safetyController: TradingSafetyController()
        )
        let receipt = try await executor.executeFullAuto(
            signal: phase5MakeSignal(),
            exchange: .bybit,
            environment: .testnet,
            accountEquity: 10_000,
            isForegrounded: true,
            isEmergencyPaused: false,
            disciplineStatus: .clear,
            openPositionsCount: 0,
            existingSymbols: [],
            config: TradingSafetyConfig()
        )
        check(
            "P5 OrderExecutor executeFullAuto Bybit succeeds with 0 per-trade Face ID & TESTNET badge",
            receipt.entryOrderId == "bybit-auto-42" && bio.callCount == 0 && executor.auditLog.last?.mode.badgeText == "TESTNET"
        )
    } catch {
        check("P5 OrderExecutor executeFullAuto Bybit happy path", false, "\(error)")
    }
}

// MARK: - 8. TradingCoordinator (@MainActor @Observable)

@MainActor
private func runPhase5CoordinatorTests() async {
    let suiteName = "apex-phase5-coord-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.set(true, forKey: "autoTradingEnabled")

    let fixedClock: @Sendable () -> Int64 = { 1_760_000_000_000 }
    let bTransport = Phase5MockHTTPTransport()
    // 1. Testnet audit
    bTransport.enqueue(json: #"{"canTrade":true,"canWithdraw":true}"#)
    // 2. Live audit
    bTransport.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true,"ipRestrict":true}"#)
    // 3. Semi-auto order (leverage, entry, SL, TP1, TP2, TP3)
    bTransport.enqueue(json: #"{"leverage":1}"#)
    bTransport.enqueue(json: #"{"orderId":9001,"executedQty":"0.1","avgPrice":"65000"}"#)
    bTransport.enqueue(json: #"{"algoId":9002}"#)
    bTransport.enqueue(json: #"{"algoId":9003}"#)
    bTransport.enqueue(json: #"{"algoId":9004}"#)
    bTransport.enqueue(json: #"{"algoId":9005}"#)
    // 4. Refresh positions
    bTransport.enqueue(json: #"[{"symbol":"BTCUSDT","positionAmt":"0.1","entryPrice":"65000","markPrice":"65500","unRealizedProfit":"50","leverage":"1","liquidationPrice":"30000"}]"#)

    let store = InMemorySecretStore()
    let bio = Phase5MockBiometric(result: .success(()))

    let settings = AppSettings(defaults: defaults)
    let coord = TradingCoordinator(
        settings: settings,
        secretStore: store,
        binanceClient: BinanceTradingClient(transport: bTransport, nowMs: fixedClock),
        bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
        biometric: bio,
        defaults: defaults
    )

    check(
        "P5 TradingCoordinator cold-starts strictly in .paper with autoTradingEnabled=false",
        coord.executionMode == .paper && !settings.autoTradingEnabled && !coord.testnetValidated
    )

    let prevVer = settings.credentialsVersion
    coord.saveCredentials(apiKey: "TEST_API_KEY_123456", apiSecret: "TEST_SECRET_ABC", exchange: .binance, environment: .testnet)
    coord.saveCredentials(apiKey: "LIVE_API_KEY_987654", apiSecret: "LIVE_SECRET_XYZ", exchange: .binance, environment: .live)
    let defaultsDump = defaults.dictionaryRepresentation().description
    check(
        "P5 TradingCoordinator stores creds strictly in SecretStore, bumps version, never UserDefaults",
        coord.hasCredentials(exchange: .binance, environment: .testnet)
            && coord.maskedAPIKey(exchange: .binance, environment: .testnet) == "TEST••••3456"
            && settings.credentialsVersion == prevVer + 2
            && !defaultsDump.contains("TEST_SECRET_ABC")
            && !defaultsDump.contains("LIVE_SECRET_XYZ")
    )

    let testnetAudit = await coord.auditPermissions(exchange: .binance, environment: .testnet, market: .futures)
    let liveAudit = await coord.auditPermissions(exchange: .binance, environment: .live, market: .futures)
    let modeRes = await coord.requestModeTransition(to: .liveSemiAuto, exchange: .binance)

    let prefilled = try? coord.buildPreFilledIntent(from: phase5MakeSignal(), accountEquity: 10_000)
    let execRes: Result<LiveOrderReceipt, TradingSafetyError>
    if let intent = prefilled {
        execRes = await coord.executeSemiAuto(intent: intent, exchange: .binance, environment: .live)
    } else {
        execRes = .failure(.invalidPriceGeometry)
    }
    await coord.refreshPositions(exchange: .binance, environment: .live)

    let outcomes = coord.exportTradeOutcomes()
    let discSnap = DisciplineGuard.evaluate(
        trades: outcomes,
        accountEquity: 10_000,
        config: DisciplineConfig(),
        now: Date(timeIntervalSince1970: 1_760_000_010)
    )
    coord.pauseAutoTrading()
    let paused = coord.isEmergencyPaused
    coord.resumeAutoTrading()
    coord.setForegrounded(false)

    check(
        "P5 TradingCoordinator end-to-end: Testnet audit -> Live audit -> Face ID Live -> Semi-auto -> Positions -> DisciplineGuard export",
        (try? testnetAudit.get().passedSafetyCheck) == true
            && (try? liveAudit.get().passedSafetyCheck) == true
            && modeRes == .success(.liveSemiAuto)
            && coord.executionMode == .liveSemiAuto
            && (try? execRes.get().entryOrderId) == "9001"
            && coord.livePositions.count == 1
            && outcomes.count == 1 && outcomes[0].modeTag == "LIVE"
            && discSnap.tradesToday == 1
            && paused && !coord.isEmergencyPaused && !coord.isForegrounded
    )
}

// MARK: - 9. Iteration 2 Security, Safety-Rail & Numeric Regression Tests

@MainActor
private func runPhase5RegressionTests() async {
    let fixedClock: @Sendable () -> Int64 = { 1_760_000_000_000 }

    // 1. Cross-exchange isolation & per-exchange Testnet validation
    do {
        let suiteName = "apex-phase5-reg1-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let bTransport = Phase5MockHTTPTransport()
        let yTransport = Phase5MockHTTPTransport()
        // Binance Testnet + Binance Live pass
        bTransport.enqueue(json: #"{"canTrade":true,"canWithdraw":true}"#)
        bTransport.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true,"ipRestrict":true}"#)
        // Bybit Testnet pass (no Bybit Live audit!)
        yTransport.enqueue(json: #"{"retCode":0,"retMsg":"OK","result":{"readOnly":0,"permissions":{"ContractTrade":["Order"],"Spot":["SpotTrade"],"Wallet":[]}}}"#)

        let store = InMemorySecretStore()
        let bio = Phase5MockBiometric(result: .success(()))
        let coord = TradingCoordinator(
            settings: AppSettings(defaults: defaults),
            secretStore: store,
            binanceClient: BinanceTradingClient(transport: bTransport, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: yTransport, nowMs: fixedClock),
            biometric: bio,
            defaults: defaults
        )

        coord.saveCredentials(apiKey: "b-tk", apiSecret: "b-ts", exchange: .binance, environment: .testnet)
        coord.saveCredentials(apiKey: "b-lk", apiSecret: "b-ls", exchange: .binance, environment: .live)
        coord.saveCredentials(apiKey: "y-tk", apiSecret: "y-ts", exchange: .bybit, environment: .testnet)

        _ = await coord.auditPermissions(exchange: .binance, environment: .testnet, market: .futures)
        _ = await coord.auditPermissions(exchange: .binance, environment: .live, market: .futures)

        // Bybit has NOT passed Testnet validation -> blocked with .testnetNotValidated & 0 Face ID calls
        let bybitBeforeTestnet = await coord.requestModeTransition(to: .liveSemiAuto, exchange: .bybit)

        // Even after Bybit Testnet passes, Binance's Live lastPermissionReport MUST NOT unlock Bybit Live!
        _ = await coord.auditPermissions(exchange: .bybit, environment: .testnet)
        let bybitWithoutLiveAudit = await coord.requestModeTransition(to: .liveSemiAuto, exchange: .bybit)

        check(
            "P5 REG-1 Binance Testnet/Live audit cannot unlock Bybit Live transition (per-exchange isolation)",
            coord.validatedTestnetExchanges == [.binance, .bybit]
                && bybitBeforeTestnet == .failure(.testnetNotValidated)
                && bybitWithoutLiveAudit == .failure(.missingCredentials)
                && bio.callCount == 0
                && coord.executionMode == .paper
        )
    }

    // 2. Failed Live re-audit clears lastPermissionReport, downgrades active Live mode to .paper, blocks re-entry
    do {
        let suiteName = "apex-phase5-reg2-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let bTransport = Phase5MockHTTPTransport()
        bTransport.enqueue(json: #"{"canTrade":true,"canWithdraw":true}"#)
        bTransport.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true,"ipRestrict":true}"#)
        // Re-audit now returns withdrawals enabled!
        bTransport.enqueue(json: #"{"enableWithdrawals":true,"enableSpotAndMarginTrading":true,"enableFutures":true,"ipRestrict":false}"#)

        let store = InMemorySecretStore()
        let bio = Phase5MockBiometric(result: .success(()))
        let settings = AppSettings(defaults: defaults)
        let coord = TradingCoordinator(
            settings: settings,
            secretStore: store,
            binanceClient: BinanceTradingClient(transport: bTransport, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            biometric: bio,
            defaults: defaults
        )

        coord.saveCredentials(apiKey: "b-tk", apiSecret: "b-ts", exchange: .binance, environment: .testnet)
        coord.saveCredentials(apiKey: "b-lk", apiSecret: "b-ls", exchange: .binance, environment: .live)
        _ = await coord.auditPermissions(exchange: .binance, environment: .testnet, market: .futures)
        _ = await coord.auditPermissions(exchange: .binance, environment: .live, market: .futures)
        let enteredLive = await coord.requestModeTransition(to: .liveGuardedFullAuto, exchange: .binance)
        let bioAfterEnter = bio.callCount

        let reaudit = await coord.auditPermissions(exchange: .binance, environment: .live, market: .futures)
        let modeAfterReaudit = coord.executionMode
        let autoEnabledAfterReaudit = settings.autoTradingEnabled
        let lastReportAfterReaudit = coord.lastPermissionReport
        let retryLive = await coord.requestModeTransition(to: .liveSemiAuto, exchange: .binance)

        check(
            "P5 REG-2 Failed Live re-audit (withdrawals enabled) clears lastPermissionReport, downgrades to .paper & blocks re-entry",
            enteredLive == .success(.liveGuardedFullAuto)
                && reaudit == .failure(.withdrawalsEnabledRejected)
                && modeAfterReaudit == .paper
                && !autoEnabledAfterReaudit
                && lastReportAfterReaudit == nil
                && coord.permissionReport(exchange: .binance, environment: .live) == nil
                && retryLive == .failure(.missingCredentials)
                && bio.callCount == bioAfterEnter
                && coord.executionMode == .paper
        )
    }

    // 3. saveCredentials (new keys + blank wipe) and selectedExchange switch downgrade active Live mode to .paper
    do {
        let suiteName = "apex-phase5-reg3-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let bTransport = Phase5MockHTTPTransport()
        // Testnet + 3 Live audits (initial + after key rotation + after re-saving from blank wipe)
        bTransport.enqueue(json: #"{"canTrade":true,"canWithdraw":true}"#)
        bTransport.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
        bTransport.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
        bTransport.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)

        let store = InMemorySecretStore()
        let bio = Phase5MockBiometric(result: .success(()))
        let settings = AppSettings(defaults: defaults)
        let coord = TradingCoordinator(
            settings: settings,
            secretStore: store,
            binanceClient: BinanceTradingClient(transport: bTransport, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            biometric: bio,
            defaults: defaults
        )

        coord.saveCredentials(apiKey: "tk", apiSecret: "ts", exchange: .binance, environment: .testnet)
        coord.saveCredentials(apiKey: "lk1", apiSecret: "ls1", exchange: .binance, environment: .live)
        _ = await coord.auditPermissions(exchange: .binance, environment: .testnet, market: .futures)
        _ = await coord.auditPermissions(exchange: .binance, environment: .live, market: .futures)
        _ = await coord.requestModeTransition(to: .liveGuardedFullAuto, exchange: .binance)
        let wasLive1 = coord.executionMode == .liveGuardedFullAuto && settings.autoTradingEnabled

        // 3a. Key rotation downgrades to .paper
        coord.saveCredentials(apiKey: "UNAUDITED_KEY", apiSecret: "UNAUDITED_SECRET", exchange: .binance, environment: .live)
        let downgradedOnRotate = coord.executionMode == .paper && !settings.autoTradingEnabled
            && coord.permissionReport(exchange: .binance, environment: .live) == nil

        // Re-enter Live then blank wipe
        _ = await coord.auditPermissions(exchange: .binance, environment: .live, market: .futures)
        _ = await coord.requestModeTransition(to: .liveGuardedFullAuto, exchange: .binance)
        coord.saveCredentials(apiKey: "   ", apiSecret: "   ", exchange: .binance, environment: .live)
        let downgradedOnBlank = coord.executionMode == .paper && !settings.autoTradingEnabled
            && !coord.hasCredentials(exchange: .binance, environment: .live)

        // Re-save, re-audit, re-enter Live then switch selectedExchange -> .bybit
        coord.saveCredentials(apiKey: "lk2", apiSecret: "ls2", exchange: .binance, environment: .live)
        _ = await coord.auditPermissions(exchange: .binance, environment: .live, market: .futures)
        _ = await coord.requestModeTransition(to: .liveGuardedFullAuto, exchange: .binance)
        coord.selectedExchange = .bybit
        let downgradedOnSwitch = coord.executionMode == .paper && !settings.autoTradingEnabled
            && !coord.testnetValidated && !coord.safetyController.testnetValidated

        check(
            "P5 REG-3 saveCredentials (rotation + blank wipe) and selectedExchange switch downgrade active Live mode to .paper",
            wasLive1 && downgradedOnRotate && downgradedOnBlank && downgradedOnSwitch
        )
    }

    // 4. 65,520 leading ASCII spaces & 32,760 leading Unicode NBSP (\u{00A0}) + apiSecret NEVER leak prefix
    do {
        let secret = "Sup3r+S3cr3t/Boundary=Key&Chars!99"
        let prefixCheck = "Sup3r+S3"
        let asciiPayload = String(repeating: " ", count: 65_520) + secret + String(repeating: "W", count: 140_000)
        let nbspPayload = String(repeating: "\u{00A0}", count: 32_760) + secret + String(repeating: "Q", count: 140_000)

        let bTransport = Phase5MockHTTPTransport()
        bTransport.enqueue(json: asciiPayload, statusCode: 500)
        bTransport.enqueue(json: nbspPayload, statusCode: 500)
        // Also Binance Futures SL attach failure with 65,520 spaces + secret -> .slAttachFailedEmergencyClosed
        bTransport.enqueue(json: #"{"leverage":2}"#)
        bTransport.enqueue(json: #"{"orderId":9101,"executedQty":"0.1","avgPrice":"65000"}"#)
        bTransport.enqueue(json: asciiPayload, statusCode: 500)
        bTransport.enqueue(json: #"{"orderId":9102}"#)
        let binance = BinanceTradingClient(transport: bTransport, nowMs: fixedClock)

        let yTransport = Phase5MockHTTPTransport()
        yTransport.enqueue(json: asciiPayload, statusCode: 500)
        yTransport.enqueue(json: nbspPayload, statusCode: 500)
        let bybit = BybitTradingClient(transport: yTransport, nowMs: fixedClock)

        var allRedacted = true
        let probes: [() async throws -> Void] = [
            { _ = try await binance.checkPermissions(apiKey: "k", apiSecret: secret, environment: .live) },
            { _ = try await binance.checkPermissions(apiKey: "k", apiSecret: secret, environment: .live) },
            { _ = try await binance.placeOrder(phase5ValidIntent(leverage: 2), apiKey: "k", apiSecret: secret, environment: .testnet) },
            { _ = try await bybit.checkPermissions(apiKey: "k", apiSecret: secret, environment: .live) },
            { _ = try await bybit.checkPermissions(apiKey: "k", apiSecret: secret, environment: .live) }
        ]
        for probe in probes {
            do {
                try await probe()
                allRedacted = false
            } catch {
                let desc = error.localizedDescription
                if desc.contains(prefixCheck) || desc.contains(secret) || !desc.contains("[REDACTED]") {
                    allRedacted = false
                }
            }
        }
        check(
            "P5 REG-4 65,520 ASCII spaces & 32,760 NBSP leading-whitespace 500/SL-fail bodies never leak secret prefix",
            allRedacted
        )
    }

    // 5. Extreme finite leverage (1e20) rejected cleanly with 0 HTTP calls (no SIGILL crash)
    do {
        let bTransport = Phase5MockHTTPTransport()
        let yTransport = Phase5MockHTTPTransport()
        let binance = BinanceTradingClient(transport: bTransport, nowMs: fixedClock)
        let bybit = BybitTradingClient(transport: yTransport, nowMs: fixedClock)
        let hugeLevIntent = phase5ValidIntent(leverage: 1e20)

        var binanceRejected = false
        var bybitRejected = false
        do {
            _ = try await binance.placeOrder(hugeLevIntent, apiKey: "k", apiSecret: "s", environment: .testnet)
        } catch let e as TradingSafetyError where e == .invalidPriceGeometry {
            binanceRejected = true
        } catch {}
        do {
            _ = try await bybit.placeOrder(hugeLevIntent, apiKey: "k", apiSecret: "s", environment: .testnet)
        } catch let e as TradingSafetyError where e == .invalidPriceGeometry {
            bybitRejected = true
        } catch {}

        check(
            "P5 REG-5 Binance & Bybit reject leverage=1e20 with .invalidPriceGeometry and 0 HTTP calls (no SIGILL)",
            binanceRejected && bybitRejected && bTransport.callCount == 0 && yTransport.callCount == 0
        )
    }

    // 6. validateOrderIntent blocks Spot short when either intent.market == .spot OR market == .spot
    do {
        let cfg = TradingSafetyConfig()
        let spotIntent = phase5ValidIntent(market: .spot, side: .short, entry: 100, stopLoss: 105, tp1: 90, leverage: 1.0)
        let futuresIntent = phase5ValidIntent(market: .futures, side: .short, entry: 100, stopLoss: 105, tp1: 90, leverage: 1.0)

        var blockedIntentSpot = false
        var blockedParamSpot = false
        do {
            try TradingSafetyController.validateOrderIntent(spotIntent, market: .futures, config: cfg)
        } catch let e as TradingSafetyError where e == .spotShortBlocked {
            blockedIntentSpot = true
        } catch {}
        do {
            try TradingSafetyController.validateOrderIntent(futuresIntent, market: .spot, config: cfg)
        } catch let e as TradingSafetyError where e == .spotShortBlocked {
            blockedParamSpot = true
        } catch {}

        check(
            "P5 REG-6 validateOrderIntent blocks Spot short on BOTH intent.market == .spot and market == .spot",
            blockedIntentSpot && blockedParamSpot
        )
    }

    // 7. Spot tight-stop sizing caps notional <= accountEquity (1x) in BOTH buildPreFilledIntent & OrderExecutor.executeFullAuto
    do {
        let suiteName = "apex-phase5-reg7-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let spotSignal = phase5MakeSignal(
            symbol: "BTCUSDT",
            market: .spot,
            side: .long,
            confidence: 85.0,
            entry: 50_000,
            stopLoss: 49_900,
            tp1: 51_000,
            tp2: 52_000,
            tp3: 53_000
        )

        let bTransport = Phase5MockHTTPTransport()
        bTransport.enqueue(json: #"{"orderId":9201,"executedQty":"0.2","cummulativeQuoteQty":"10000.0"}"#)
        bTransport.enqueue(json: #"{"orderListId":9202,"orderReports":[{"orderId":9203,"type":"STOP_LOSS_LIMIT"},{"orderId":9204,"type":"LIMIT_MAKER"}]}"#)
        let store = InMemorySecretStore(initial: [
            Keychain.Account.tradingAPIKey(exchange: .binance, environment: .testnet): "k",
            Keychain.Account.tradingAPISecret(exchange: .binance, environment: .testnet): "s"
        ])
        let executor = OrderExecutor(
            binanceClient: BinanceTradingClient(transport: bTransport, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            secretStore: store,
            biometric: Phase5MockBiometric(),
            safetyController: TradingSafetyController()
        )
        let coord = TradingCoordinator(
            settings: AppSettings(defaults: defaults),
            secretStore: store,
            executor: executor,
            defaults: defaults
        )

        let prefilled = try? coord.buildPreFilledIntent(from: spotSignal, accountEquity: 10_000)
        let prefilledNotional = (prefilled?.quantity ?? 999) * (prefilled?.entryPrice ?? 999)

        let autoReceipt = try? await executor.executeFullAuto(
            signal: spotSignal,
            exchange: .binance,
            environment: .testnet,
            accountEquity: 10_000,
            isForegrounded: true,
            isEmergencyPaused: false,
            disciplineStatus: .clear,
            openPositionsCount: 0,
            existingSymbols: [],
            config: TradingSafetyConfig(riskPercent: 1.0, maxLeverage: 5.0)
        )
        let wireEntryQuery = bTransport.requests.first?.url?.query ?? ""

        check(
            "P5 REG-7 Spot tight-stop sizing caps notional <= equity (1x) in both buildPreFilledIntent & executeFullAuto",
            prefilled != nil
                && prefilledNotional <= 10_000.0
                && abs((prefilled?.quantity ?? 0) - 0.2) < 1e-9
                && prefilled?.leverage == 1.0
                && autoReceipt?.entryOrderId == "9201"
                && wireEntryQuery.contains("quantity=0.2")
        )
    }

    // 8. recordClosedTrade + exportTradeOutcomes triggers DisciplineGuard 3-loss .locked -> latches isEmergencyPaused with 0 HTTP calls
    do {
        let suiteName = "apex-phase5-reg8-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let bTransport = Phase5MockHTTPTransport()
        // One position refresh to verify stable positionFirstSeenAt timestamp
        bTransport.enqueue(json: #"[{"symbol":"ETHUSDT","positionAmt":"1.0","entryPrice":"3000","markPrice":"3050","unRealizedProfit":"50","leverage":"2","liquidationPrice":"1500"}]"#)

        let store = InMemorySecretStore(initial: [
            Keychain.Account.tradingAPIKey(exchange: .binance, environment: .testnet): "k",
            Keychain.Account.tradingAPISecret(exchange: .binance, environment: .testnet): "s"
        ])
        let coord = TradingCoordinator(
            settings: AppSettings(defaults: defaults),
            secretStore: store,
            binanceClient: BinanceTradingClient(transport: bTransport, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            biometric: Phase5MockBiometric(),
            defaults: defaults
        )

        await coord.refreshPositions(exchange: .binance, environment: .testnet)
        let firstExport = coord.exportTradeOutcomes()
        let secondExport = coord.exportTradeOutcomes()
        let stableTimestamp = firstExport.count == 1 && secondExport.count == 1
            && firstExport[0].openedAt == secondExport[0].openedAt

        let baseTime = Date(timeIntervalSince1970: 1_760_000_000)
        coord.recordClosedTrade(symbol: "BTCUSDT", side: .long, openedAt: baseTime, closedAt: baseTime.addingTimeInterval(60), realizedPnL: -50, environment: .testnet)
        coord.recordClosedTrade(symbol: "SOLUSDT", side: .long, openedAt: baseTime.addingTimeInterval(120), closedAt: baseTime.addingTimeInterval(180), realizedPnL: -60, environment: .testnet)
        coord.recordClosedTrade(symbol: "XRPUSDT", side: .short, openedAt: baseTime.addingTimeInterval(240), closedAt: baseTime.addingTimeInterval(300), realizedPnL: -40, environment: .testnet)

        let outcomes = coord.exportTradeOutcomes()
        let discSnap = DisciplineGuard.evaluate(
            trades: outcomes,
            accountEquity: 10_000,
            config: DisciplineConfig(),
            now: baseTime.addingTimeInterval(360)
        )
        let callsBeforeAuto = bTransport.callCount
        let autoRes = await coord.executeFullAuto(
            signal: phase5MakeSignal(symbol: "AVAXUSDT"),
            accountEquity: 10_000,
            disciplineStatus: discSnap.status,
            exchange: .binance,
            environment: .testnet
        )
        var lockedErr = false
        if case .failure(.disciplineGuardLocked) = autoRes { lockedErr = true }

        check(
            "P5 REG-8 recordClosedTrade + exportTradeOutcomes triggers DisciplineGuard 3-loss lock -> latches emergency pause (0 HTTP) & stable position timestamp",
            stableTimestamp
                && discSnap.consecutiveLosses == 3
                && discSnap.status.isLocked
                && lockedErr
                && coord.isEmergencyPaused
                && coord.safetyController.isEmergencyPaused
                && bTransport.callCount == callsBeforeAuto
        )
    }

    // 9. IEEE-754 ULP zero-overshoot invariant at entry = 3_123.45, equity = 10_000, maxLeverage = 5.0
    do {
        let sizing = try? TradingSafetyController.computePositionSizing(
            equity: 10_000,
            riskPercent: 1.0,
            entry: 3_123.45,
            stopLoss: 3_120.0,
            maxLeverage: 5.0
        )
        check(
            "P5 REG-9 computePositionSizing has zero IEEE-754 ULP overshoot (strict <= 5.0x and <= $50,000)",
            sizing != nil
                && (sizing?.effectiveLeverage ?? 99) <= 5.0
                && (sizing?.notionalUSD ?? 999_999) <= 50_000.0
        )
    }

    // 10. Bybit checkPermissions rejects integer flag "Withdraw": 1 and tolerates "Withdraw": 0 / "false"
    do {
        let transport = Phase5MockHTTPTransport()
        transport.enqueue(json: #"{"retCode":0,"retMsg":"OK","result":{"readOnly":0,"permissions":{"Spot":["SpotTrade"],"Withdraw":1}}}"#)
        transport.enqueue(json: #"{"retCode":0,"retMsg":"OK","result":{"readOnly":0,"permissions":{"Spot":["SpotTrade"],"Withdraw":0}}}"#)
        transport.enqueue(json: #"{"retCode":0,"retMsg":"OK","result":{"readOnly":0,"permissions":{"Spot":["SpotTrade"],"Withdraw":"false"}}}"#)
        transport.enqueue(json: #"{"retCode":0,"retMsg":"OK","result":{"readOnly":0,"permissions":{"Spot":["SpotTrade"],"Withdraw":"0"}}}"#)
        let bybit = BybitTradingClient(transport: transport, nowMs: fixedClock)

        var rejectedInt1 = false
        do {
            _ = try await bybit.checkPermissions(apiKey: "k", apiSecret: "s", environment: .live)
        } catch let e as TradingSafetyError where e == .withdrawalsEnabledRejected {
            rejectedInt1 = true
        } catch {}

        let rep0 = try? await bybit.checkPermissions(apiKey: "k", apiSecret: "s", environment: .live)
        let repFalse = try? await bybit.checkPermissions(apiKey: "k", apiSecret: "s", environment: .live)
        let repStr0 = try? await bybit.checkPermissions(apiKey: "k", apiSecret: "s", environment: .live)

        check(
            "P5 REG-10 Bybit rejects integer Withdraw:1 and allows Withdraw:0 / \"false\" / \"0\"",
            rejectedInt1
                && rep0?.passedSafetyCheck == true && rep0?.withdrawalsEnabled == false
                && repFalse?.passedSafetyCheck == true && repFalse?.withdrawalsEnabled == false
                && repStr0?.passedSafetyCheck == true && repStr0?.withdrawalsEnabled == false
        )
    }

    // 11. TradingCoordinator(executor:) shares the exact same safetyController (===)
    do {
        let suiteName = "apex-phase5-reg11-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let customSafety = TradingSafetyController(mode: .liveGuardedFullAuto)
        let customExec = OrderExecutor(safetyController: customSafety)
        let coord = TradingCoordinator(executor: customExec, defaults: defaults)
        check(
            "P5 REG-11 TradingCoordinator(executor:) reuses executor.safetyController (===) & resets to .paper",
            coord.safetyController === customExec.safetyController
                && coord.safetyController === customSafety
                && coord.executionMode == .paper
                && customSafety.mode == .paper
        )
    }

    // 12. evaluateFullAutoGate rejects inverted tp2/tp3, whitespace-only symbol, and minConfidence = .nan
    do {
        let controller = TradingSafetyController()
        let cfg = TradingSafetyConfig()
        func failureOf(_ r: Result<Void, TradingSafetyError>) -> TradingSafetyError? {
            if case .failure(let e) = r { return e }
            return nil
        }

        let invTP2 = controller.evaluateFullAutoGate(
            signal: phase5MakeSignal(entry: 100, stopLoss: 95, tp1: 110, tp2: 105, tp3: 120),
            isForegrounded: true, isEmergencyPaused: false, disciplineStatus: .clear,
            openPositionsCount: 0, existingSymbols: [], config: cfg
        )
        let invTP3 = controller.evaluateFullAutoGate(
            signal: phase5MakeSignal(entry: 100, stopLoss: 95, tp1: 110, tp2: 115, tp3: 112),
            isForegrounded: true, isEmergencyPaused: false, disciplineStatus: .clear,
            openPositionsCount: 0, existingSymbols: [], config: cfg
        )
        let invShortTP2 = controller.evaluateFullAutoGate(
            signal: phase5MakeSignal(side: .short, entry: 100, stopLoss: 105, tp1: 90, tp2: 95, tp3: 80),
            isForegrounded: true, isEmergencyPaused: false, disciplineStatus: .clear,
            openPositionsCount: 0, existingSymbols: [], config: cfg
        )
        let blankSym = controller.evaluateFullAutoGate(
            signal: phase5MakeSignal(symbol: "   "),
            isForegrounded: true, isEmergencyPaused: false, disciplineStatus: .clear,
            openPositionsCount: 0, existingSymbols: [], config: cfg
        )
        let nanMinConf = controller.evaluateFullAutoGate(
            signal: phase5MakeSignal(),
            isForegrounded: true, isEmergencyPaused: false, disciplineStatus: .clear,
            openPositionsCount: 0, existingSymbols: [], config: TradingSafetyConfig(minConfidence: .nan)
        )

        check(
            "P5 REG-12 evaluateFullAutoGate rejects inverted tp2/tp3, whitespace symbol, and minConfidence=.nan",
            failureOf(invTP2) == .invalidPriceGeometry
                && failureOf(invTP3) == .invalidPriceGeometry
                && failureOf(invShortTP2) == .invalidPriceGeometry
                && failureOf(blankSym) == .invalidPriceGeometry
                && failureOf(nanMinConf) == .confidenceTooLow
        )
    }

    // 13. OrderExecutor.executeSemiAuto logs .testnetSemiAuto even when safetyController.mode == .testnetFullAuto
    do {
        let bTransport = Phase5MockHTTPTransport()
        bTransport.enqueue(json: #"{"leverage":3}"#)
        bTransport.enqueue(json: #"{"orderId":9301,"executedQty":"0.1","avgPrice":"65000"}"#)
        bTransport.enqueue(json: #"{"algoId":9302}"#)
        bTransport.enqueue(json: #"{"algoId":9303}"#)
        let store = InMemorySecretStore(initial: [
            Keychain.Account.tradingAPIKey(exchange: .binance, environment: .testnet): "k",
            Keychain.Account.tradingAPISecret(exchange: .binance, environment: .testnet): "s"
        ])
        let safety = TradingSafetyController(mode: .testnetFullAuto)
        let executor = OrderExecutor(
            binanceClient: BinanceTradingClient(transport: bTransport, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            secretStore: store,
            biometric: Phase5MockBiometric(result: .success(())),
            safetyController: safety
        )

        _ = try? await executor.executeSemiAuto(
            intent: phase5ValidIntent(),
            exchange: .binance,
            environment: .testnet
        )
        check(
            "P5 REG-13 OrderExecutor.executeSemiAuto logs .testnetSemiAuto even when safetyController.mode == .testnetFullAuto",
            executor.auditLog.last?.mode == .testnetSemiAuto && executor.auditLog.last?.succeeded == true
        )
    }

    // 14. Combining-mark grapheme-cluster 64KB bombs (\u{0301} & \u{20D0}) leak 0 secret chars & cap length <= 2.4KB
    do {
        let secret = "Sup3r+S3cr3t/Binance=Key&Special?Chars!99"
        let prefixCheck = "Sup3r+S3"
        let bombAcute = "a" + String(repeating: "\u{0301}", count: 32_750) + secret + String(repeating: "Z", count: 140_000)
        let bombSymbol = "a" + String(repeating: "\u{20D0}", count: 21_834) + secret + String(repeating: "Z", count: 140_000)

        let bTransport = Phase5MockHTTPTransport()
        // 1. Binance HTTP 500 checkPermissions (\u{0301})
        bTransport.enqueue(json: bombAcute, statusCode: 500)
        // 2. Binance Futures SL-attach failure (.slAttachFailedEmergencyClosed, \u{0301})
        bTransport.enqueue(json: #"{"leverage":2}"#)
        bTransport.enqueue(json: #"{"orderId":9401,"executedQty":"0.1","avgPrice":"65000"}"#)
        bTransport.enqueue(json: bombAcute, statusCode: 500)
        bTransport.enqueue(json: #"{"orderId":9402}"#)
        // 3. Binance Spot OCO-attach failure (.slAttachFailedEmergencyClosed, \u{20D0})
        bTransport.enqueue(json: #"{"orderId":9403,"executedQty":"0.1","cummulativeQuoteQty":"6500"}"#)
        bTransport.enqueue(json: bombSymbol, statusCode: 500)
        bTransport.enqueue(json: #"{"orderId":9404}"#)
        let binance = BinanceTradingClient(transport: bTransport, nowMs: fixedClock)

        let yTransport = Phase5MockHTTPTransport()
        // 4. Bybit HTTP 500 checkPermissions (\u{0301})
        yTransport.enqueue(json: bombAcute, statusCode: 500)
        // 5. Bybit malformed HTTP 200 (\u{20D0})
        yTransport.enqueue(json: bombSymbol, statusCode: 200)
        let bybit = BybitTradingClient(transport: yTransport, nowMs: fixedClock)

        var allSafeAndBounded = true
        let probes: [() async throws -> Void] = [
            { _ = try await binance.checkPermissions(apiKey: "k", apiSecret: secret, environment: .live) },
            { _ = try await binance.placeOrder(phase5ValidIntent(leverage: 2), apiKey: "k", apiSecret: secret, environment: .testnet) },
            { _ = try await binance.placeOrder(phase5ValidIntent(market: .spot, leverage: 1), apiKey: "k", apiSecret: secret, environment: .testnet) },
            { _ = try await bybit.checkPermissions(apiKey: "k", apiSecret: secret, environment: .live) },
            { _ = try await bybit.checkPermissions(apiKey: "k", apiSecret: secret, environment: .live) }
        ]
        for probe in probes {
            do {
                try await probe()
                allSafeAndBounded = false
            } catch {
                let desc = error.localizedDescription
                if desc.contains(prefixCheck) || desc.contains(secret) || desc.utf8.count > 2_400 {
                    allSafeAndBounded = false
                }
            }
        }
        check(
            "P5 REG-14 Combining-mark 64KB bombs (\\u{0301} & \\u{20D0}) across Binance & Bybit leak 0 secret chars and cap <= 2.4KB",
            allSafeAndBounded
        )
    }

    // 15. Bybit nested dict & fractional non-zero withdraw flag rejection vs falsy acceptance
    do {
        let rejectPayloads = [
            #"{"retCode":0,"retMsg":"OK","result":{"readOnly":0,"permissions":{"Spot":["SpotTrade"],"Withdraw":{"enabled":true}}}}"#,
            #"{"retCode":0,"retMsg":"OK","result":{"readOnly":0,"permissions":{"Spot":["SpotTrade"],"Withdraw":{"coin":["USDT"]}}}}"#,
            #"{"retCode":0,"retMsg":"OK","result":{"readOnly":0,"permissions":{"Spot":["SpotTrade"],"Withdraw":{"sub":{"flag":0.5}}}}}"#,
            #"{"retCode":0,"retMsg":"OK","result":{"readOnly":0,"permissions":{"Spot":["SpotTrade"],"Withdraw":0.5}}}"#,
            #"{"retCode":0,"retMsg":"OK","result":{"readOnly":0,"permissions":{"Spot":["SpotTrade"],"Withdraw":"0.5"}}}"#
        ]
        let acceptPayloads = [
            #"{"retCode":0,"retMsg":"OK","result":{"readOnly":0,"permissions":{"Spot":["SpotTrade"],"Withdraw":{}}}}"#,
            #"{"retCode":0,"retMsg":"OK","result":{"readOnly":0,"permissions":{"Spot":["SpotTrade"],"Withdraw":{"enabled":false}}}}"#,
            #"{"retCode":0,"retMsg":"OK","result":{"readOnly":0,"permissions":{"Spot":["SpotTrade"],"Withdraw":{"limit":0}}}}"#,
            #"{"retCode":0,"retMsg":"OK","result":{"readOnly":0,"permissions":{"Spot":["SpotTrade"],"Withdraw":0.0}}}"#,
            #"{"retCode":0,"retMsg":"OK","result":{"readOnly":0,"permissions":{"Spot":["SpotTrade"],"Withdraw":"0.0"}}}"#,
            #"{"retCode":0,"retMsg":"OK","result":{"readOnly":0,"permissions":{"Spot":["SpotTrade"],"Withdraw":null}}}"#,
            #"{"retCode":0,"retMsg":"OK","result":{"readOnly":0,"permissions":{"Spot":["SpotTrade"],"Withdraw":" FALSE "}}}"#
        ]

        let transport = Phase5MockHTTPTransport()
        for p in rejectPayloads { transport.enqueue(json: p) }
        for p in acceptPayloads { transport.enqueue(json: p) }
        let bybit = BybitTradingClient(transport: transport, nowMs: fixedClock)

        var allRejected = true
        for _ in rejectPayloads {
            do {
                _ = try await bybit.checkPermissions(apiKey: "k", apiSecret: "s", environment: .live)
                allRejected = false
            } catch let e as TradingSafetyError where e == .withdrawalsEnabledRejected {
                // expected
            } catch {
                allRejected = false
            }
        }

        var allAccepted = true
        for _ in acceptPayloads {
            do {
                let rep = try await bybit.checkPermissions(apiKey: "k", apiSecret: "s", environment: .live)
                if !rep.passedSafetyCheck || rep.withdrawalsEnabled {
                    allAccepted = false
                }
            } catch {
                allAccepted = false
            }
        }

        check(
            "P5 REG-15 Bybit rejects nested truthy dict & fractional 0.5 Withdraw flags while allowing falsy/empty dicts, 0.0, null & \" FALSE \"",
            allRejected && allAccepted
        )
    }

    // 16. Cross-exchange Live mode transition aligns selectedExchange & explicit other-exchange nil environment resolves .paper
    do {
        let suiteName = "apex-phase5-reg16-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let bTransport = Phase5MockHTTPTransport()
        let yTransport = Phase5MockHTTPTransport()
        // Bybit Testnet + Live audits + Live full-auto order (set-leverage + create)
        yTransport.enqueue(json: #"{"retCode":0,"retMsg":"OK","result":{"readOnly":0,"permissions":{"ContractTrade":["Order"],"Spot":["SpotTrade"],"Wallet":[]}}}"#)
        yTransport.enqueue(json: #"{"retCode":0,"retMsg":"OK","result":{"readOnly":0,"permissions":{"ContractTrade":["Order"],"Spot":["SpotTrade"],"Wallet":[]}}}"#)
        yTransport.enqueue(json: #"{"retCode":0,"retMsg":"OK","result":{}}"#)
        yTransport.enqueue(json: #"{"retCode":0,"retMsg":"OK","result":{"orderId":"bybit-live-reg16"}}"#)

        let store = InMemorySecretStore()
        let bio = Phase5MockBiometric(result: .success(()))
        let settings = AppSettings(defaults: defaults)
        let coord = TradingCoordinator(
            settings: settings,
            secretStore: store,
            binanceClient: BinanceTradingClient(transport: bTransport, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: yTransport, nowMs: fixedClock),
            biometric: bio,
            defaults: defaults
        )

        // Unaudited Binance Live credentials exist while selectedExchange == .binance
        coord.saveCredentials(apiKey: "binance-unaudited", apiSecret: "binance-secret", exchange: .binance, environment: .live)
        // Save & audit Bybit Testnet + Bybit Live without touching selectedExchange
        coord.saveCredentials(apiKey: "bybit-tk", apiSecret: "bybit-ts", exchange: .bybit, environment: .testnet)
        coord.saveCredentials(apiKey: "bybit-lk", apiSecret: "bybit-ls", exchange: .bybit, environment: .live)
        _ = await coord.auditPermissions(exchange: .bybit, environment: .testnet)
        _ = await coord.auditPermissions(exchange: .bybit, environment: .live)

        let transRes = await coord.requestModeTransition(to: .liveGuardedFullAuto, exchange: .bybit)
        let alignedToBybit = coord.selectedExchange == .bybit
            && coord.testnetValidated
            && coord.safetyController.testnetValidated
            && coord.executionMode == .liveGuardedFullAuto

        // Default executeFullAuto routes strictly to Bybit (0 Binance HTTP calls!)
        let defaultExec = await coord.executeFullAuto(
            signal: phase5MakeSignal(),
            accountEquity: 10_000,
            disciplineStatus: .clear
        )
        let routedToBybit = (try? defaultExec.get().exchange) == .bybit && bTransport.callCount == 0

        // Explicit exchange: .binance with environment: nil MUST resolve to .paper (0 Binance calls, 0 Face ID calls)
        let bioBeforeCross = bio.callCount
        let crossFullAuto = await coord.executeFullAuto(
            signal: phase5MakeSignal(symbol: "ETHUSDT"),
            accountEquity: 10_000,
            disciplineStatus: .clear,
            exchange: .binance
        )
        let crossSemiAuto = await coord.executeSemiAuto(
            intent: phase5ValidIntent(symbol: "ETHUSDT"),
            exchange: .binance
        )
        var crossFullBlocked = false
        var crossSemiBlocked = false
        if case .failure(.exchangeError) = crossFullAuto { crossFullBlocked = true }
        if case .failure(.exchangeError) = crossSemiAuto { crossSemiBlocked = true }

        // Switching selectedExchange back to unaudited .binance downgrades to .paper
        coord.selectedExchange = .binance
        let downgradedOnSwitch = coord.executionMode == .paper
            && !settings.autoTradingEnabled
            && !coord.testnetValidated

        check(
            "P5 REG-16 Cross-exchange Live transition aligns selectedExchange to Bybit (0 Binance calls) & explicit other-exchange nil env resolves .paper",
            transRes == .success(.liveGuardedFullAuto)
                && alignedToBybit
                && routedToBybit
                && crossFullBlocked
                && crossSemiBlocked
                && bTransport.callCount == 0
                && bio.callCount == bioBeforeCross
                && downgradedOnSwitch
        )
    }

    // 17. Async TOCTOU guards (Face ID + auditPermissions), CancellationError non-downgrade, & concurrent spinner counters
    do {
        // 17a. Face ID TOCTOU: deleteCredentials, saveCredentials rotation, and selectedExchange switch roll back to .paper
        var allToctouRolledBack = true
        for scenario in 0..<3 {
            let suiteName = "apex-phase5-reg17a-\(scenario)-\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suiteName)!
            let bTransport = Phase5MockHTTPTransport()
            bTransport.enqueue(json: #"{"canTrade":true,"canWithdraw":true}"#)
            bTransport.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
            let store = InMemorySecretStore()
            let gatedBio = Phase5GatedBiometric()
            let settings = AppSettings(defaults: defaults)
            let coord = TradingCoordinator(
                settings: settings,
                secretStore: store,
                binanceClient: BinanceTradingClient(transport: bTransport, nowMs: fixedClock),
                bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
                biometric: gatedBio,
                defaults: defaults
            )
            coord.saveCredentials(apiKey: "tk", apiSecret: "ts", exchange: .binance, environment: .testnet)
            coord.saveCredentials(apiKey: "lk", apiSecret: "ls", exchange: .binance, environment: .live)
            _ = await coord.auditPermissions(exchange: .binance, environment: .testnet, market: .futures)
            _ = await coord.auditPermissions(exchange: .binance, environment: .live, market: .futures)

            let task = Task { @MainActor in
                await coord.requestModeTransition(to: .liveGuardedFullAuto, exchange: .binance)
            }
            await gatedBio.waitUntilEntered()

            switch scenario {
            case 0:
                coord.deleteCredentials(exchange: .binance, environment: .live)
            case 1:
                coord.saveCredentials(apiKey: "UNAUDITED", apiSecret: "UNAUDITED_SEC", exchange: .binance, environment: .live)
            default:
                coord.selectedExchange = .bybit
            }

            gatedBio.resume(with: .success(()))
            let res = await task.value
            if res != .failure(.missingCredentials)
                || coord.executionMode != .paper
                || coord.safetyController.mode != .paper
                || settings.autoTradingEnabled {
                allToctouRolledBack = false
            }
        }

        // 17b. auditPermissions stale response discarded when credentials rotate in-flight
        let staleSuite = "apex-phase5-reg17b-\(UUID().uuidString)"
        let staleDefaults = UserDefaults(suiteName: staleSuite)!
        let gatedTransport = Phase5GatedHTTPTransport()
        let staleCoord = TradingCoordinator(
            settings: AppSettings(defaults: staleDefaults),
            secretStore: InMemorySecretStore(),
            binanceClient: BinanceTradingClient(transport: gatedTransport, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            biometric: Phase5MockBiometric(),
            defaults: staleDefaults
        )
        staleCoord.saveCredentials(apiKey: "KEY_A", apiSecret: "SEC_A", exchange: .binance, environment: .testnet)
        let auditTask = Task { @MainActor in
            await staleCoord.auditPermissions(exchange: .binance, environment: .testnet, market: .futures)
        }
        await gatedTransport.waitUntilCallCount(1)
        staleCoord.saveCredentials(apiKey: "KEY_B_UNAUDITED", apiSecret: "SEC_B", exchange: .binance, environment: .testnet)
        gatedTransport.resumeNext(json: #"{"canTrade":true,"canWithdraw":true}"#)
        let staleRes = await auditTask.value
        let staleDiscarded = staleRes == .failure(.missingCredentials)
            && staleCoord.permissionReport(exchange: .binance, environment: .testnet) == nil
            && staleCoord.lastPermissionReport == nil
            && !staleCoord.validatedTestnetExchanges.contains(.binance)
            && !staleCoord.testnetValidated

        // 17c. CancellationError & URLError(.cancelled) in auditPermissions do NOT downgrade active Live session & leak 0 secrets
        let cancelSuite = "apex-phase5-reg17c-\(UUID().uuidString)"
        let cancelDefaults = UserDefaults(suiteName: cancelSuite)!
        let cancelSecret = "CANCEL_SECRET_TOKEN_+/=&!_99"
        let cancelTransport = Phase5MockHTTPTransport()
        cancelTransport.enqueue(json: #"{"canTrade":true,"canWithdraw":true}"#)
        cancelTransport.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
        cancelTransport.enqueue(error: CancellationError())
        cancelTransport.enqueue(error: URLError(.cancelled, userInfo: [NSLocalizedDescriptionKey: "Cancelled \(cancelSecret)"]))
        let cancelSettings = AppSettings(defaults: cancelDefaults)
        let cancelCoord = TradingCoordinator(
            settings: cancelSettings,
            secretStore: InMemorySecretStore(),
            binanceClient: BinanceTradingClient(transport: cancelTransport, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            biometric: Phase5MockBiometric(result: .success(())),
            defaults: cancelDefaults
        )
        cancelCoord.saveCredentials(apiKey: "tk", apiSecret: "ts", exchange: .binance, environment: .testnet)
        cancelCoord.saveCredentials(apiKey: "lk", apiSecret: cancelSecret, exchange: .binance, environment: .live)
        _ = await cancelCoord.auditPermissions(exchange: .binance, environment: .testnet, market: .futures)
        _ = await cancelCoord.auditPermissions(exchange: .binance, environment: .live, market: .futures)
        _ = await cancelCoord.requestModeTransition(to: .liveGuardedFullAuto, exchange: .binance)

        let cancelRes1 = await cancelCoord.auditPermissions(exchange: .binance, environment: .live, market: .futures)
        let cancelRes2 = await cancelCoord.auditPermissions(exchange: .binance, environment: .live, market: .futures)
        let cancelSafe = cancelRes1 == .failure(.exchangeError(code: -1, message: "Permission audit cancelled."))
            && cancelRes2 == .failure(.exchangeError(code: -1, message: "Permission audit cancelled."))
            && cancelCoord.executionMode == .liveGuardedFullAuto
            && cancelSettings.autoTradingEnabled
            && cancelCoord.permissionReport(exchange: .binance, environment: .live)?.passedSafetyCheck == true
            && !(cancelCoord.lastError ?? "").contains(cancelSecret)

        // 17d. Concurrent spinner counter stays true while 1 of 2 audits is still in-flight
        let spinSuite = "apex-phase5-reg17d-\(UUID().uuidString)"
        let spinDefaults = UserDefaults(suiteName: spinSuite)!
        let spinTransport = Phase5GatedHTTPTransport()
        let spinCoord = TradingCoordinator(
            settings: AppSettings(defaults: spinDefaults),
            secretStore: InMemorySecretStore(),
            binanceClient: BinanceTradingClient(transport: spinTransport, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            biometric: Phase5MockBiometric(),
            defaults: spinDefaults
        )
        spinCoord.saveCredentials(apiKey: "tk", apiSecret: "ts", exchange: .binance, environment: .testnet)
        let s1 = Task { @MainActor in await spinCoord.auditPermissions(exchange: .binance, environment: .testnet, market: .futures) }
        await spinTransport.waitUntilCallCount(1)
        let s2 = Task { @MainActor in await spinCoord.auditPermissions(exchange: .binance, environment: .testnet, market: .futures) }
        await spinTransport.waitUntilCallCount(2)
        let spinningBoth = spinCoord.isAuditingPermissions
        spinTransport.resumeNext(json: #"{"canTrade":true,"canWithdraw":true}"#)
        _ = await s1.value
        let stillSpinningAfterFirst = spinCoord.isAuditingPermissions
        spinTransport.resumeNext(json: #"{"canTrade":true,"canWithdraw":true}"#)
        _ = await s2.value
        let stoppedAfterBoth = !spinCoord.isAuditingPermissions

        check(
            "P5 REG-17 Async TOCTOU guards (Face ID & auditPermissions), CancellationError non-downgrade, & concurrent spinner counters",
            allToctouRolledBack
                && staleDiscarded
                && cancelSafe
                && spinningBoth
                && stillSpinningAfterFirst
                && stoppedAfterBoth
        )
    }

    // 18. Direct safetyController.testnetValidated revocation & override on selectedExchange with cross-exchange isolation
    do {
        let suiteName = "apex-phase5-reg18-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let bTransport = Phase5MockHTTPTransport()
        bTransport.enqueue(json: #"{"canTrade":true,"canWithdraw":true}"#)
        bTransport.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
        let yTransport = Phase5MockHTTPTransport()
        yTransport.enqueue(json: #"{"retCode":0,"retMsg":"OK","result":{"readOnly":0,"permissions":{"ContractTrade":["Order"],"Spot":["SpotTrade"],"Wallet":[]}}}"#)
        yTransport.enqueue(json: #"{"retCode":0,"retMsg":"OK","result":{"readOnly":0,"permissions":{"ContractTrade":["Order"],"Spot":["SpotTrade"],"Wallet":[]}}}"#)

        let bio = Phase5MockBiometric(result: .success(()))
        let coord = TradingCoordinator(
            settings: AppSettings(defaults: defaults),
            secretStore: InMemorySecretStore(),
            binanceClient: BinanceTradingClient(transport: bTransport, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: yTransport, nowMs: fixedClock),
            biometric: bio,
            defaults: defaults
        )
        coord.saveCredentials(apiKey: "b-tk", apiSecret: "b-ts", exchange: .binance, environment: .testnet)
        coord.saveCredentials(apiKey: "b-lk", apiSecret: "b-ls", exchange: .binance, environment: .live)
        coord.saveCredentials(apiKey: "y-tk", apiSecret: "y-ts", exchange: .bybit, environment: .testnet)
        coord.saveCredentials(apiKey: "y-lk", apiSecret: "y-ls", exchange: .bybit, environment: .live)

        _ = await coord.auditPermissions(exchange: .binance, environment: .testnet, market: .futures)
        _ = await coord.auditPermissions(exchange: .binance, environment: .live, market: .futures)
        // Direct revocation on selectedExchange (.binance) must block Live with 0 Face ID calls
        coord.safetyController.testnetValidated = false
        let revokedRes = await coord.requestModeTransition(to: .liveSemiAuto)
        let bioAfterRevoke = bio.callCount
        // Switching away and back must not resurrect revoked validation
        coord.selectedExchange = .bybit
        coord.selectedExchange = .binance
        let stayedRevokedAfterSwitch = !coord.testnetValidated && !coord.safetyController.testnetValidated

        // Audit Bybit Testnet + Live (validatedTestnetExchanges now non-empty: [.bybit])
        _ = await coord.auditPermissions(exchange: .bybit, environment: .testnet)
        _ = await coord.auditPermissions(exchange: .bybit, environment: .live)
        // Direct override = true on selectedExchange (.binance) allows Live even when validatedTestnetExchanges == [.bybit]
        coord.safetyController.testnetValidated = true
        let overrideRes = await coord.requestModeTransition(to: .liveSemiAuto)

        // Fresh coordinator: direct safetyController.testnetValidated = true on .binance MUST NOT unlock non-selected .bybit
        let isoSuite = "apex-phase5-reg18-iso-\(UUID().uuidString)"
        let isoDefaults = UserDefaults(suiteName: isoSuite)!
        let isoBio = Phase5MockBiometric(result: .success(()))
        let isoBybitTransport = Phase5MockHTTPTransport()
        isoBybitTransport.enqueue(json: #"{"retCode":0,"retMsg":"OK","result":{"readOnly":0,"permissions":{"ContractTrade":["Order"],"Spot":["SpotTrade"],"Wallet":[]}}}"#)
        let isoCoord = TradingCoordinator(
            settings: AppSettings(defaults: isoDefaults),
            secretStore: InMemorySecretStore(),
            binanceClient: BinanceTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: isoBybitTransport, nowMs: fixedClock),
            biometric: isoBio,
            defaults: isoDefaults
        )
        isoCoord.saveCredentials(apiKey: "y-lk", apiSecret: "y-ls", exchange: .bybit, environment: .live)
        _ = await isoCoord.auditPermissions(exchange: .bybit, environment: .live)
        isoCoord.safetyController.testnetValidated = true
        let nonSelectedBlocked = await isoCoord.requestModeTransition(to: .liveSemiAuto, exchange: .bybit)

        check(
            "P5 REG-18 Direct safetyController.testnetValidated revocation & override on selectedExchange with strict non-selected isolation",
            revokedRes == .failure(.testnetNotValidated)
                && bioAfterRevoke == 0
                && stayedRevokedAfterSwitch
                && overrideRes == .success(.liveSemiAuto)
                && nonSelectedBlocked == .failure(.testnetNotValidated)
                && isoBio.callCount == 0
        )
    }

    // 19. buildPreFilledIntent rejects signal.isVetoed and negative/NaN/Inf tp2/tp3 while mapping 0.0 -> nil
    do {
        let suiteName = "apex-phase5-reg19-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let coord = TradingCoordinator(settings: AppSettings(defaults: defaults), defaults: defaults)

        func throwsInvalidGeometry(_ signal: CouncilSignal) -> Bool {
            do {
                _ = try coord.buildPreFilledIntent(from: signal, accountEquity: 10_000)
                return false
            } catch let e as TradingSafetyError where e == .invalidPriceGeometry {
                return true
            } catch {
                return false
            }
        }

        let vetoedOK = throwsInvalidGeometry(phase5MakeSignal(isVetoed: true))
        let negTP2 = throwsInvalidGeometry(phase5MakeSignal(entry: 100, stopLoss: 95, tp1: 110, tp2: -50, tp3: 120))
        let nanTP2 = throwsInvalidGeometry(phase5MakeSignal(entry: 100, stopLoss: 95, tp1: 110, tp2: .nan, tp3: 120))
        let infTP2 = throwsInvalidGeometry(phase5MakeSignal(entry: 100, stopLoss: 95, tp1: 110, tp2: .infinity, tp3: 120))
        let negTP3 = throwsInvalidGeometry(phase5MakeSignal(entry: 100, stopLoss: 95, tp1: 110, tp2: 115, tp3: -1))
        let nanTP3 = throwsInvalidGeometry(phase5MakeSignal(entry: 100, stopLoss: 95, tp1: 110, tp2: 115, tp3: .nan))
        let infTP3 = throwsInvalidGeometry(phase5MakeSignal(entry: 100, stopLoss: 95, tp1: 110, tp2: 115, tp3: -.infinity))
        let zeroTPIntent = try? coord.buildPreFilledIntent(
            from: phase5MakeSignal(entry: 100, stopLoss: 95, tp1: 110, tp2: 0.0, tp3: 0.0),
            accountEquity: 10_000
        )

        check(
            "P5 REG-19 buildPreFilledIntent rejects vetoed signals and negative/NaN/Inf tp2/tp3 while mapping 0.0 to nil",
            vetoedOK && negTP2 && nanTP2 && infTP2 && negTP3 && nanTP3 && infTP3
                && zeroTPIntent != nil && zeroTPIntent?.tp2 == nil && zeroTPIntent?.tp3 == nil
        )
    }

    // 20. TradingCoordinator(executor:) shares executor.secretStore & mismatched stores still redact secrets in catch blocks
    do {
        let execSecret = "EXEC_ONLY_SECRET_+/=&!_777"
        let execStore = InMemorySecretStore(initial: [
            Keychain.Account.tradingAPIKey(exchange: .binance, environment: .testnet): "exec-key",
            Keychain.Account.tradingAPISecret(exchange: .binance, environment: .testnet): execSecret
        ])
        let cancelTransport = Phase5MockHTTPTransport()
        cancelTransport.enqueue(error: URLError(.cancelled, userInfo: [NSLocalizedDescriptionKey: "Cancelled \(execSecret)"]))
        cancelTransport.enqueue(error: URLError(.cancelled, userInfo: [NSLocalizedDescriptionKey: "Cancelled \(execSecret)"]))
        let customExec = OrderExecutor(
            binanceClient: BinanceTradingClient(transport: cancelTransport, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            secretStore: execStore,
            biometric: Phase5MockBiometric(),
            safetyController: TradingSafetyController()
        )

        // 20a. Default secretStore inherits executor.secretStore
        let suiteA = "apex-phase5-reg20a-\(UUID().uuidString)"
        let defaultsA = UserDefaults(suiteName: suiteA)!
        let sharedCoord = TradingCoordinator(executor: customExec, defaults: defaultsA)
        let sharesStore = sharedCoord.hasCredentials(exchange: .binance, environment: .testnet)
        let sharedRes = await sharedCoord.executeFullAuto(
            signal: phase5MakeSignal(),
            accountEquity: 10_000,
            disciplineStatus: .clear,
            exchange: .binance,
            environment: .testnet
        )
        var sharedErrText = sharedCoord.lastError ?? ""
        if case .failure(let e) = sharedRes { sharedErrText += " " + e.localizedDescription }

        // 20b. Explicitly mismatched secretStore + executor.secretStore still redacts execSecret
        let suiteB = "apex-phase5-reg20b-\(UUID().uuidString)"
        let defaultsB = UserDefaults(suiteName: suiteB)!
        let mismatchedCoord = TradingCoordinator(
            secretStore: InMemorySecretStore(),
            executor: customExec,
            defaults: defaultsB
        )
        let mismatchedRes = await mismatchedCoord.executeFullAuto(
            signal: phase5MakeSignal(),
            accountEquity: 10_000,
            disciplineStatus: .clear,
            exchange: .binance,
            environment: .testnet
        )
        var mismatchedErrText = mismatchedCoord.lastError ?? ""
        if case .failure(let e) = mismatchedRes { mismatchedErrText += " " + e.localizedDescription }

        check(
            "P5 REG-20 TradingCoordinator(executor:) inherits executor.secretStore & mismatched stores redact executor secrets in catch blocks",
            sharesStore
                && !sharedErrText.contains(execSecret)
                && sharedErrText.contains("[REDACTED]")
                && !mismatchedErrText.contains(execSecret)
                && mismatchedErrText.contains("[REDACTED]")
        )
    }

    // 21. exportTradeOutcomes keeps externally re-opened livePositions on closed symbols, saveCredentials blank wipe status, & 0-ULP raw quantity*entry
    do {
        let suiteName = "apex-phase5-reg21-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let bTransport = Phase5MockHTTPTransport()
        bTransport.enqueue(json: #"[{"symbol":"BTCUSDT","positionAmt":"0.25","entryPrice":"65000","markPrice":"65200","unRealizedProfit":"50","leverage":"2","liquidationPrice":"32000"}]"#)

        let store = InMemorySecretStore()
        let coord = TradingCoordinator(
            settings: AppSettings(defaults: defaults),
            secretStore: store,
            binanceClient: BinanceTradingClient(transport: bTransport, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            biometric: Phase5MockBiometric(),
            defaults: defaults
        )
        coord.saveCredentials(apiKey: "tk", apiSecret: "ts", exchange: .binance, environment: .testnet)
        let baseTime = Date(timeIntervalSince1970: 1_760_000_000)
        coord.recordClosedTrade(
            symbol: "BTCUSDT",
            side: .long,
            openedAt: baseTime,
            closedAt: baseTime.addingTimeInterval(60),
            realizedPnL: -25,
            environment: .testnet
        )
        await coord.refreshPositions(exchange: .binance, environment: .testnet)
        let outcomes = coord.exportTradeOutcomes()
        let hasClosedBTC = outcomes.contains { $0.symbol == "BTCUSDT" && !$0.isOpen }
        let hasReopenedBTC = outcomes.contains { $0.symbol == "BTCUSDT" && $0.isOpen }

        // Blank-wipe saveCredentials sets "Cleared ..." message
        coord.saveCredentials(apiKey: "   ", apiSecret: "\t\n", exchange: .binance, environment: .live)
        let blankStatusOK = coord.lastStatusMessage == "Cleared Binance Live credentials from Keychain."

        // 0-ULP raw quantity * entry <= equity * maxLeverage across 50 irregular prices x 5 leverages x 3 equities = 750 cases
        let irregularPrices: [Double] = [
            3_123.45, 67_891.23, 0.00012345, 0.007891, 0.137, 1.07, 3.14159265, 7.77,
            13.37, 19.99, 42.42, 73.19, 99.97, 123.456789, 249.83, 333.33, 517.91, 888.88,
            1_111.11, 1_987.65, 2_718.2818, 3_456.78, 4_321.09, 5_555.55, 6_789.01,
            7_654.32, 8_910.11, 9_999.99, 11_111.13, 14_285.71, 19_456.78, 23_456.79,
            29_876.54, 34_567.89, 41_234.56, 49_999.97, 54_321.12, 61_803.39, 71_428.57,
            83_333.33, 91_234.57, 98_765.43, 107_654.32, 0.0000371, 0.02917, 0.6180339,
            17.29, 271.828, 1_618.0339, 4_999.13
        ]
        let leverages: [Double] = [1.0, 2.0, 3.0, 5.0, 10.0]
        let equities: [Double] = [1_000.0, 10_000.0, 33_333.33]
        var rawOvershoots = 0
        for equity in equities {
            for maxLev in leverages {
                let cap = equity * maxLev
                for entry in irregularPrices {
                    let tightSL = entry * 0.999
                    if let res = try? TradingSafetyController.computePositionSizing(
                        equity: equity,
                        riskPercent: 1.0,
                        entry: entry,
                        stopLoss: tightSL,
                        maxLeverage: maxLev
                    ) {
                        if res.quantity * entry > cap || res.notionalUSD > cap || res.effectiveLeverage > maxLev {
                            rawOvershoots += 1
                        }
                    } else {
                        rawOvershoots += 1
                    }
                }
            }
        }

        check(
            "P5 REG-21 exportTradeOutcomes retains re-opened livePositions, saveCredentials blank wipe logs Cleared, & 0/750 raw ULP overshoots",
            outcomes.count == 2
                && hasClosedBTC
                && hasReopenedBTC
                && blankStatusOK
                && rawOvershoots == 0
        )
    }

    await runPhase5RegressionPart2(fixedClock: fixedClock)
    await runPhase5Reg33(fixedClock: fixedClock)
    await runPhase5Reg34(fixedClock: fixedClock)
    await runPhase5Reg35(fixedClock: fixedClock)
    await runPhase5Reg36(fixedClock: fixedClock)
    await runPhase5Reg37(fixedClock: fixedClock)
    await runPhase5Reg38(fixedClock: fixedClock)
    await runPhase5Reg39(fixedClock: fixedClock)
    await runPhase5Reg40(fixedClock: fixedClock)
    await runPhase5Reg41(fixedClock: fixedClock)
    await runPhase5Reg42(fixedClock: fixedClock)
    await runPhase5Reg43(fixedClock: fixedClock)
    await runPhase5Reg44(fixedClock: fixedClock)
}

@MainActor
private func runPhase5RegressionPart2(fixedClock: @escaping @Sendable () -> Int64) async {
    // 22. Fix J: Trailing combining marks / invisible variation selectors / CGJ after secrets (raw + upper/lower/mixed-case %xx) leak 0 chars
    do {
        func containsLiteral(_ haystack: String, _ needle: String) -> Bool {
            haystack.range(of: needle, options: .literal) != nil
        }

        let alnumSecret = "NhqPtmdSJYdKjVHjA7PZj4Mge3R5YNiP1e3UZjInClVN65XAbvqqM6A7H5fATj0j"
        let specialSecret = "Sup3r+S3cr3t/Key=Val&Bang!99_AbCdEfGhIjKlMnOpQrStUvWxYz012345678"
        let upperRFC = TradingFormatting.rfc3986QueryValue(specialSecret)
        let lowerRFC = upperRFC
            .replacingOccurrences(of: "%2B", with: "%2b")
            .replacingOccurrences(of: "%2F", with: "%2f")
            .replacingOccurrences(of: "%3D", with: "%3d")
        let mixedRFC = upperRFC
            .replacingOccurrences(of: "%2B", with: "%2b")
            .replacingOccurrences(of: "%3D", with: "%3d")
        let trailingMarks = ["\u{FE0F}", "\u{E0100}", "\u{034F}", "\u{0301}", "\u{20D0}", "\u{20E3}"]

        var unitRedactionOK = true
        for mark in trailingMarks {
            let safeAlnum = TradingFormatting.sanitizeErrorMessage(
                "Auth error echoing secret=\(alnumSecret)\(mark) end",
                secrets: [alnumSecret]
            )
            if containsLiteral(safeAlnum, alnumSecret)
                || containsLiteral(safeAlnum, String(alnumSecret.prefix(16)))
                || containsLiteral(safeAlnum, String(alnumSecret.suffix(16)))
                || !containsLiteral(safeAlnum, "[REDACTED]") {
                unitRedactionOK = false
            }

            for variant in [specialSecret, upperRFC, lowerRFC, mixedRFC] {
                let safeSpecial = TradingFormatting.sanitizeErrorMessage(
                    "Auth error echoing secret=\(variant)\(mark) end",
                    secrets: [specialSecret]
                )
                if containsLiteral(safeSpecial, variant)
                    || containsLiteral(safeSpecial, specialSecret)
                    || containsLiteral(safeSpecial, upperRFC)
                    || containsLiteral(safeSpecial, lowerRFC)
                    || containsLiteral(safeSpecial, mixedRFC)
                    || containsLiteral(safeSpecial, "Sup3r")
                    || containsLiteral(safeSpecial, "AbCdEfGhIjKlMnOp")
                    || containsLiteral(safeSpecial, "UvWxYz012345678")
                    || !containsLiteral(safeSpecial, "[REDACTED]") {
                    unitRedactionOK = false
                }
            }
        }

        // Verify all 8 Binance & Bybit exchange error paths with trailing invisible/combining marks
        var exchangePathsOK = true
        let exchangeProbes: [(secret: String, echo: String, mark: String)] = [
            (alnumSecret, alnumSecret, "\u{FE0F}"),
            (alnumSecret, alnumSecret, "\u{034F}"),
            (specialSecret, mixedRFC, "\u{E0100}"),
            (specialSecret, lowerRFC, "\u{0301}")
        ]
        for probe in exchangeProbes {
            let leakedSnippet = "Auth failed secret=\(probe.echo)\(probe.mark) end"
            let escapedSnippet = leakedSnippet.replacingOccurrences(of: "\"", with: "\\\"")

            let bTransport = Phase5MockHTTPTransport()
            // 1. Binance HTTP 500 checkPermissions
            bTransport.enqueue(json: leakedSnippet, statusCode: 500)
            // 2. Binance JSON HTTP 400 msg
            bTransport.enqueue(json: #"{"code":-1022,"msg":"\#(escapedSnippet)"}"#, statusCode: 400)
            // 3. Binance HTTP 500 fetchPositions (sendSignedArray)
            bTransport.enqueue(json: leakedSnippet, statusCode: 500)
            // 4. Binance Futures SL-attach .slAttachFailedEmergencyClosed
            bTransport.enqueue(json: #"{"leverage":2}"#)
            bTransport.enqueue(json: #"{"orderId":101,"executedQty":"0.1","avgPrice":"65000"}"#)
            bTransport.enqueue(json: leakedSnippet, statusCode: 500)
            bTransport.enqueue(json: #"{"orderId":102}"#)
            // 5. Binance Spot OCO-attach .slAttachFailedEmergencyClosed
            bTransport.enqueue(json: #"{"orderId":201,"executedQty":"0.1","cummulativeQuoteQty":"6500"}"#)
            bTransport.enqueue(json: leakedSnippet, statusCode: 500)
            bTransport.enqueue(json: #"{"orderId":202}"#)
            let binance = BinanceTradingClient(transport: bTransport, nowMs: fixedClock)

            let yTransport = Phase5MockHTTPTransport()
            // 6. Bybit HTTP 500 checkPermissions
            yTransport.enqueue(json: leakedSnippet, statusCode: 500)
            // 7. Bybit JSON HTTP 200 retMsg
            yTransport.enqueue(json: #"{"retCode":10004,"retMsg":"\#(escapedSnippet)","result":{}}"#, statusCode: 200)
            // 8. Bybit malformed HTTP 200
            yTransport.enqueue(json: leakedSnippet, statusCode: 200)
            let bybit = BybitTradingClient(transport: yTransport, nowMs: fixedClock)

            let calls: [() async throws -> Void] = [
                { _ = try await binance.checkPermissions(apiKey: "k", apiSecret: probe.secret, environment: .live) },
                { _ = try await binance.checkPermissions(apiKey: "k", apiSecret: probe.secret, environment: .live) },
                { _ = try await binance.fetchPositions(apiKey: "k", apiSecret: probe.secret, environment: .live) },
                { _ = try await binance.placeOrder(phase5ValidIntent(leverage: 2), apiKey: "k", apiSecret: probe.secret, environment: .testnet) },
                { _ = try await binance.placeOrder(phase5ValidIntent(market: .spot, side: .long, leverage: 1), apiKey: "k", apiSecret: probe.secret, environment: .testnet) },
                { _ = try await bybit.checkPermissions(apiKey: "k", apiSecret: probe.secret, environment: .live) },
                { _ = try await bybit.checkPermissions(apiKey: "k", apiSecret: probe.secret, environment: .live) },
                { _ = try await bybit.checkPermissions(apiKey: "k", apiSecret: probe.secret, environment: .live) }
            ]

            for call in calls {
                do {
                    try await call()
                    exchangePathsOK = false
                } catch {
                    let desc = error.localizedDescription
                    if containsLiteral(desc, probe.secret)
                        || containsLiteral(desc, probe.echo)
                        || containsLiteral(desc, String(probe.secret.prefix(16)))
                        || containsLiteral(desc, String(probe.secret.suffix(16)))
                        || !containsLiteral(desc, "[REDACTED]") {
                        exchangePathsOK = false
                    }
                }
            }
        }

        check(
            "P5 REG-22 Trailing combining marks, variation selectors & CGJ after raw/upper/lower/mixed-case %xx secrets leak 0 chars across all 8 Binance/Bybit paths",
            unitRedactionOK && exchangePathsOK
        )
    }

    // 23. Fix K: Semi-Auto Face ID TOCTOU race aborts with .missingCredentials & 0 HTTP calls across all mutations
    do {
        var allCoordinatorScenariosBlocked = true
        for scenario in 0..<4 {
            let suiteName = "apex-phase5-reg23-\(scenario)-\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suiteName)!
            let bTransport = Phase5MockHTTPTransport()
            bTransport.enqueue(json: #"{"canTrade":true,"canWithdraw":true}"#)
            bTransport.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
            let store = InMemorySecretStore()
            let gatedBio = Phase5GatedBiometric()
            let coord = TradingCoordinator(
                settings: AppSettings(defaults: defaults),
                secretStore: store,
                binanceClient: BinanceTradingClient(transport: bTransport, nowMs: fixedClock),
                bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
                biometric: gatedBio,
                defaults: defaults
            )
            coord.saveCredentials(apiKey: "TN_K", apiSecret: "TN_S", exchange: .binance, environment: .testnet)
            coord.saveCredentials(apiKey: "LIVE_K_A", apiSecret: "LIVE_S_A", exchange: .binance, environment: .live)
            _ = await coord.auditPermissions(exchange: .binance, environment: .testnet, market: .futures)
            _ = await coord.auditPermissions(exchange: .binance, environment: .live, market: .futures)

            // Transition to .liveSemiAuto first (approve transition Face ID)
            let enterTask = Task { @MainActor in
                await coord.requestModeTransition(to: .liveSemiAuto, exchange: .binance)
            }
            await gatedBio.waitUntilEntered()
            gatedBio.resume(with: .success(()))
            let enterRes = await enterTask.value
            let callsBeforeExec = bTransport.callCount

            // Launch executeSemiAuto -> suspends on Face ID
            let execTask = Task { @MainActor in
                await coord.executeSemiAuto(intent: phase5ValidIntent())
            }
            await gatedBio.waitUntilEntered()

            switch scenario {
            case 0:
                coord.deleteCredentials(exchange: .binance, environment: .live)
            case 1:
                coord.saveCredentials(apiKey: "UNAUDITED_K_B", apiSecret: "UNAUDITED_S_B", exchange: .binance, environment: .live)
            case 2:
                _ = await coord.requestModeTransition(to: .paper)
            default:
                coord.selectedExchange = .bybit
            }

            gatedBio.resume(with: .success(()))
            let execRes = await execTask.value
            let lastAudit = coord.auditLog.last
            let expectedActionOK = (lastAudit?.action == "semiAuto.credentialsChanged" || lastAudit?.action == "semiAuto.stateInvalidated")
            if enterRes != .success(.liveSemiAuto)
                || gatedBio.callCount != 2
                || execRes != .failure(.missingCredentials)
                || bTransport.callCount != callsBeforeExec
                || !expectedActionOK
                || lastAudit?.succeeded != false {
                allCoordinatorScenariosBlocked = false
            }
        }

        // Standalone OrderExecutor Bybit Live: direct secretStore delete AND swap mid-Face-ID -> 0 HTTP calls
        var standaloneBlocked = true
        for mutateMode in 0..<2 {
            let yTransport = Phase5MockHTTPTransport()
            let store = InMemorySecretStore(initial: [
                Keychain.Account.tradingAPIKey(exchange: .bybit, environment: .live): "BYBIT_LIVE_K1",
                Keychain.Account.tradingAPISecret(exchange: .bybit, environment: .live): "BYBIT_LIVE_S1"
            ])
            let gatedBio = Phase5GatedBiometric()
            let executor = OrderExecutor(
                binanceClient: BinanceTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
                bybitClient: BybitTradingClient(transport: yTransport, nowMs: fixedClock),
                secretStore: store,
                biometric: gatedBio,
                safetyController: TradingSafetyController()
            )
            let execTask = Task {
                try await executor.executeSemiAuto(
                    intent: phase5ValidIntent(),
                    exchange: .bybit,
                    environment: .live
                )
            }
            await gatedBio.waitUntilEntered()
            if mutateMode == 0 {
                store.delete(Keychain.Account.tradingAPIKey(exchange: .bybit, environment: .live))
                store.delete(Keychain.Account.tradingAPISecret(exchange: .bybit, environment: .live))
            } else {
                _ = store.set("BYBIT_ROGUE_K2", for: Keychain.Account.tradingAPIKey(exchange: .bybit, environment: .live))
                _ = store.set("BYBIT_ROGUE_S2", for: Keychain.Account.tradingAPISecret(exchange: .bybit, environment: .live))
            }
            gatedBio.resume(with: .success(()))
            var threwMissing = false
            do {
                _ = try await execTask.value
            } catch let e as TradingSafetyError where e == .missingCredentials {
                threwMissing = true
            } catch {}
            if !threwMissing
                || yTransport.callCount != 0
                || executor.auditLog.last?.action != "semiAuto.credentialsChanged" {
                standaloneBlocked = false
            }
        }

        check(
            "P5 REG-23 Semi-Auto Face ID TOCTOU race aborts with .missingCredentials & 0 HTTP calls across coordinator & standalone mutations",
            allCoordinatorScenariosBlocked && standaloneBlocked
        )
    }

    // 24. Fix L: Mid-flight credential deletion & rotation during executeSemiAuto & executeFullAuto leak 0 old/new secrets
    do {
        let oldSecret = "INFLIGHT_OLD_SECRET_+/=&!_999"
        let oldEnc = TradingFormatting.rfc3986QueryValue(oldSecret)
        let newSecret = "INFLIGHT_NEW_SECRET_+/=&!_888"
        var allZeroLeak = true

        for exchange in [TradingExchange.binance, TradingExchange.bybit] {
            for isFullAuto in [false, true] {
                for isRotate in [false, true] {
                    let suiteName = "apex-phase5-reg24-\(exchange.rawValue)-\(isFullAuto)-\(isRotate)-\(UUID().uuidString)"
                    let defaults = UserDefaults(suiteName: suiteName)!
                    let gatedTransport = Phase5GatedHTTPTransport()
                    let otherTransport = Phase5MockHTTPTransport()
                    let binClient = BinanceTradingClient(
                        transport: exchange == .binance ? gatedTransport : otherTransport,
                        nowMs: fixedClock
                    )
                    let bybClient = BybitTradingClient(
                        transport: exchange == .bybit ? gatedTransport : otherTransport,
                        nowMs: fixedClock
                    )
                    let coord = TradingCoordinator(
                        settings: AppSettings(defaults: defaults),
                        secretStore: InMemorySecretStore(),
                        binanceClient: binClient,
                        bybitClient: bybClient,
                        biometric: Phase5MockBiometric(result: .success(())),
                        defaults: defaults
                    )
                    coord.saveCredentials(apiKey: "OLD_KEY", apiSecret: oldSecret, exchange: exchange, environment: .testnet)

                    let execTask = Task { @MainActor () -> Result<LiveOrderReceipt, TradingSafetyError> in
                        if isFullAuto {
                            return await coord.executeFullAuto(
                                signal: phase5MakeSignal(),
                                accountEquity: 10_000,
                                disciplineStatus: .clear,
                                exchange: exchange,
                                environment: .testnet
                            )
                        } else {
                            return await coord.executeSemiAuto(
                                intent: phase5ValidIntent(),
                                exchange: exchange,
                                environment: .testnet
                            )
                        }
                    }

                    await gatedTransport.waitUntilCallCount(1)
                    if isRotate {
                        coord.saveCredentials(apiKey: "NEW_KEY", apiSecret: newSecret, exchange: exchange, environment: .testnet)
                    } else {
                        coord.deleteCredentials(exchange: exchange, environment: .testnet)
                    }

                    let cancelErr = URLError(
                        .cancelled,
                        userInfo: [
                            NSLocalizedDescriptionKey: "Cancelled in-flight raw=\(oldSecret) enc=\(oldEnc) new=\(newSecret)"
                        ]
                    )
                    gatedTransport.resumeNext(error: cancelErr)
                    let res = await execTask.value

                    var returnedDesc = ""
                    if case .failure(let err) = res {
                        returnedDesc = err.localizedDescription
                    } else {
                        allZeroLeak = false
                    }
                    let lastErrText = coord.lastError ?? ""
                    let auditText = coord.auditLog.map(\.detail).joined(separator: " | ")

                    for surface in [lastErrText, returnedDesc, auditText] {
                        if surface.contains(oldSecret)
                            || surface.contains(oldEnc)
                            || surface.contains("INFLIGHT_OLD_SECRET")
                            || (isRotate && surface.contains(newSecret))
                            || !surface.contains("[REDACTED]") {
                            allZeroLeak = false
                        }
                    }
                }
            }
        }

        check(
            "P5 REG-24 Mid-flight credential deletion & rotation during Binance/Bybit Semi-Auto & Full-Auto leak 0 raw or encoded secrets",
            allZeroLeak
        )
    }

    // 25. Fix M: Cross-exchange nil-env refreshPositions preserves active livePositions & stale mid-refresh discard
    do {
        let suiteName = "apex-phase5-reg25-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let bTransport = Phase5MockHTTPTransport()
        let yTransport = Phase5MockHTTPTransport()
        bTransport.enqueue(json: #"{"canTrade":true,"canWithdraw":true}"#)
        bTransport.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
        bTransport.enqueue(json: """
        [
          {"symbol":"BTCUSDT","positionAmt":"0.2","entryPrice":"65000","markPrice":"65200","unRealizedProfit":"40","leverage":"2","liquidationPrice":"32000"},
          {"symbol":"ETHUSDT","positionAmt":"1.5","entryPrice":"3000","markPrice":"3050","unRealizedProfit":"75","leverage":"2","liquidationPrice":"1500"}
        ]
        """)

        let coord = TradingCoordinator(
            settings: AppSettings(defaults: defaults),
            secretStore: InMemorySecretStore(),
            binanceClient: BinanceTradingClient(transport: bTransport, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: yTransport, nowMs: fixedClock),
            biometric: Phase5MockBiometric(result: .success(())),
            defaults: defaults
        )
        coord.safetyConfig.maxOpenPositions = 2
        coord.saveCredentials(apiKey: "b-tk", apiSecret: "b-ts", exchange: .binance, environment: .testnet)
        coord.saveCredentials(apiKey: "b-lk", apiSecret: "b-ls", exchange: .binance, environment: .live)
        _ = await coord.auditPermissions(exchange: .binance, environment: .testnet, market: .futures)
        _ = await coord.auditPermissions(exchange: .binance, environment: .live, market: .futures)
        _ = await coord.requestModeTransition(to: .liveGuardedFullAuto, exchange: .binance)

        await coord.refreshPositions()
        let binanceCallsAfterRefresh = bTransport.callCount
        let loadedTwo = coord.livePositions.count == 2

        // Cross-exchange nil-env refresh for non-selected .bybit MUST NOT wipe active Binance positions
        await coord.refreshPositions(exchange: .bybit, environment: nil)
        let preservedAfterCross = coord.livePositions.count == 2 && yTransport.callCount == 0

        // maxOpenPositions(2) enforcement still fires with 0 HTTP calls
        let maxCapBlocked = await coord.executeFullAuto(
            signal: phase5MakeSignal(symbol: "SOLUSDT"),
            accountEquity: 10_000,
            disciplineStatus: .clear
        )
        // Raise cap and verify duplicatePosition("BTCUSDT") still fires with 0 HTTP calls
        coord.safetyConfig.maxOpenPositions = 5
        let dupBlocked = await coord.executeFullAuto(
            signal: phase5MakeSignal(symbol: "BTCUSDT"),
            accountEquity: 10_000,
            disciplineStatus: .clear
        )
        let zeroExtraBinanceCalls = bTransport.callCount == binanceCallsAfterRefresh

        // Mid-refresh exchange switch discards stale nil-env response
        let staleSuite = "apex-phase5-reg25-stale-\(UUID().uuidString)"
        let staleDefaults = UserDefaults(suiteName: staleSuite)!
        let gatedB = Phase5GatedHTTPTransport()
        let staleCoord = TradingCoordinator(
            settings: AppSettings(defaults: staleDefaults),
            secretStore: InMemorySecretStore(),
            binanceClient: BinanceTradingClient(transport: gatedB, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            biometric: Phase5MockBiometric(result: .success(())),
            defaults: staleDefaults
        )
        staleCoord.saveCredentials(apiKey: "b-tk", apiSecret: "b-ts", exchange: .binance, environment: .testnet)
        _ = await staleCoord.requestModeTransition(to: .testnetFullAuto, exchange: .binance)
        let refreshTask = Task { @MainActor in
            await staleCoord.refreshPositions()
        }
        await gatedB.waitUntilCallCount(1)
        // Switch away while Binance refresh is in-flight
        staleCoord.selectedExchange = .bybit
        gatedB.resumeNext(json: #"[{"symbol":"BTCUSDT","positionAmt":"0.5","entryPrice":"65000","markPrice":"65500","unRealizedProfit":"250","leverage":"2","liquidationPrice":"32000"}]"#)
        await refreshTask.value
        let staleDiscarded = staleCoord.livePositions.isEmpty && staleCoord.selectedExchange == .bybit

        check(
            "P5 REG-25 Cross-exchange nil-env refreshPositions preserves active livePositions & enforces maxOpenPositions/duplicatePosition + discards stale mid-refresh response",
            loadedTwo
                && preservedAfterCross
                && maxCapBlocked == .failure(.maxOpenPositionsReached(2))
                && dupBlocked == .failure(.duplicatePosition("BTCUSDT"))
                && zeroExtraBinanceCalls
                && staleDiscarded
        )
    }

    // 26. Fix N: Direct secretStore.set key swap (Live & Testnet) during requestModeTransition Face ID rolls back to .paper
    do {
        var directSwapsRolledBack = true
        for swapTarget in [TradingEnvironment.live, TradingEnvironment.testnet] {
            let suiteName = "apex-phase5-reg26-\(swapTarget.rawValue)-\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suiteName)!
            let bTransport = Phase5MockHTTPTransport()
            bTransport.enqueue(json: #"{"canTrade":true,"canWithdraw":true}"#)
            bTransport.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
            let store = InMemorySecretStore()
            let gatedBio = Phase5GatedBiometric()
            let settings = AppSettings(defaults: defaults)
            let coord = TradingCoordinator(
                settings: settings,
                secretStore: store,
                binanceClient: BinanceTradingClient(transport: bTransport, nowMs: fixedClock),
                bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
                biometric: gatedBio,
                defaults: defaults
            )
            coord.saveCredentials(apiKey: "TN_KEY_A", apiSecret: "TN_SEC_A", exchange: .binance, environment: .testnet)
            coord.saveCredentials(apiKey: "LIVE_KEY_A", apiSecret: "LIVE_SEC_A", exchange: .binance, environment: .live)
            _ = await coord.auditPermissions(exchange: .binance, environment: .testnet, market: .futures)
            _ = await coord.auditPermissions(exchange: .binance, environment: .live, market: .futures)

            let transTask = Task { @MainActor in
                await coord.requestModeTransition(to: .liveGuardedFullAuto, exchange: .binance)
            }
            await gatedBio.waitUntilEntered()

            // Bypass coordinator API and mutate secretStore directly during Face ID
            _ = store.set("EXTERNAL_ROGUE_KEY", for: Keychain.Account.tradingAPIKey(exchange: .binance, environment: swapTarget))
            _ = store.set("EXTERNAL_ROGUE_SEC", for: Keychain.Account.tradingAPISecret(exchange: .binance, environment: swapTarget))

            gatedBio.resume(with: .success(()))
            let res = await transTask.value
            if res != .failure(.missingCredentials)
                || coord.executionMode != .paper
                || coord.safetyController.mode != .paper
                || settings.autoTradingEnabled {
                directSwapsRolledBack = false
            }
        }

        // Verify preserved legitimate paths: direct safetyController.testnetValidated = true override (no testnet creds) & pre-key .testnetSemiAuto
        let legitSuite = "apex-phase5-reg26-legit-\(UUID().uuidString)"
        let legitDefaults = UserDefaults(suiteName: legitSuite)!
        let legitTransport = Phase5MockHTTPTransport()
        legitTransport.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
        let legitCoord = TradingCoordinator(
            settings: AppSettings(defaults: legitDefaults),
            secretStore: InMemorySecretStore(),
            binanceClient: BinanceTradingClient(transport: legitTransport, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            biometric: Phase5MockBiometric(result: .success(())),
            defaults: legitDefaults
        )
        let preKeyTestnetOK = await legitCoord.requestModeTransition(to: .testnetSemiAuto, exchange: .binance) == .success(.testnetSemiAuto)
        legitCoord.saveCredentials(apiKey: "LIVE_ONLY_K", apiSecret: "LIVE_ONLY_S", exchange: .binance, environment: .live)
        _ = await legitCoord.auditPermissions(exchange: .binance, environment: .live, market: .futures)
        legitCoord.safetyController.testnetValidated = true
        let directOverrideOK = await legitCoord.requestModeTransition(to: .liveSemiAuto, exchange: .binance) == .success(.liveSemiAuto)

        check(
            "P5 REG-26 Direct secretStore key swap (Live & Testnet) during requestModeTransition Face ID rolls back to .paper while preserving pre-key Testnet & override paths",
            directSwapsRolledBack && preKeyTestnetOK && directOverrideOK
        )
    }

    // 27. Fix P: Default executeFullAuto mode-boundary enforcement (.liveSemiAuto/.testnetSemiAuto & direct safetyController.mode = .paper)
    do {
        var allSemiAutoBlocked = true
        for exchange in [TradingExchange.binance, TradingExchange.bybit] {
            for mode in [ExecutionMode.liveSemiAuto, ExecutionMode.testnetSemiAuto] {
                let suiteName = "apex-phase5-reg27-\(exchange.rawValue)-\(mode.rawValue)-\(UUID().uuidString)"
                let defaults = UserDefaults(suiteName: suiteName)!
                let bTransport = Phase5MockHTTPTransport()
                let yTransport = Phase5MockHTTPTransport()
                if exchange == .binance {
                    bTransport.enqueue(json: #"{"canTrade":true,"canWithdraw":true}"#)
                    bTransport.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
                } else {
                    yTransport.enqueue(json: #"{"retCode":0,"retMsg":"OK","result":{"readOnly":0,"permissions":{"ContractTrade":["Order"],"Spot":["SpotTrade"],"Wallet":[]}}}"#)
                    yTransport.enqueue(json: #"{"retCode":0,"retMsg":"OK","result":{"readOnly":0,"permissions":{"ContractTrade":["Order"],"Spot":["SpotTrade"],"Wallet":[]}}}"#)
                }
                let bio = Phase5MockBiometric(result: .success(()))
                let settings = AppSettings(defaults: defaults)
                let coord = TradingCoordinator(
                    settings: settings,
                    secretStore: InMemorySecretStore(),
                    binanceClient: BinanceTradingClient(transport: bTransport, nowMs: fixedClock),
                    bybitClient: BybitTradingClient(transport: yTransport, nowMs: fixedClock),
                    biometric: bio,
                    defaults: defaults
                )
                coord.selectedExchange = exchange
                coord.saveCredentials(apiKey: "TN_K", apiSecret: "TN_S", exchange: exchange, environment: .testnet)
                coord.saveCredentials(apiKey: "LV_K", apiSecret: "LV_S", exchange: exchange, environment: .live)
                _ = await coord.auditPermissions(exchange: exchange, environment: .testnet, market: .futures)
                _ = await coord.auditPermissions(exchange: exchange, environment: .live, market: .futures)

                let entered = await coord.requestModeTransition(to: mode, exchange: exchange)
                let bBefore = bTransport.callCount
                let yBefore = yTransport.callCount
                let bioBefore = bio.callCount

                let autoRes = await coord.executeFullAuto(
                    signal: phase5MakeSignal(),
                    accountEquity: 10_000,
                    disciplineStatus: .clear
                )
                if entered != .success(mode)
                    || settings.autoTradingEnabled
                    || autoRes != .failure(.autoTradingPaused)
                    || bTransport.callCount != bBefore
                    || yTransport.callCount != yBefore
                    || bio.callCount != bioBefore {
                    allSemiAutoBlocked = false
                }
            }
        }

        // Direct safetyController.mode = .paper blocks default executeFullAuto & executeSemiAuto with 0 HTTP & 0 Face ID calls,
        // while explicit environment: .testnet override and default executeSemiAuto in .liveSemiAuto still succeed.
        let suiteName = "apex-phase5-reg27-live-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let bTransport = Phase5MockHTTPTransport()
        bTransport.enqueue(json: #"{"canTrade":true,"canWithdraw":true}"#)
        bTransport.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
        // 1. Default executeSemiAuto in .liveSemiAuto (leverage, entry, SL, TP1)
        bTransport.enqueue(json: #"{"leverage":3}"#)
        bTransport.enqueue(json: #"{"orderId":2701,"executedQty":"0.1","avgPrice":"65000"}"#)
        bTransport.enqueue(json: #"{"algoId":2702}"#)
        bTransport.enqueue(json: #"{"algoId":2703}"#)
        // 2. Explicit environment: .testnet executeFullAuto while in .liveSemiAuto (leverage, entry, SL, TP1, TP2, TP3)
        bTransport.enqueue(json: #"{"leverage":2}"#)
        bTransport.enqueue(json: #"{"orderId":2711,"executedQty":"0.1","avgPrice":"65000"}"#)
        bTransport.enqueue(json: #"{"algoId":2712}"#)
        bTransport.enqueue(json: #"{"algoId":2713}"#)
        bTransport.enqueue(json: #"{"algoId":2714}"#)
        bTransport.enqueue(json: #"{"algoId":2715}"#)

        let bio = Phase5MockBiometric(result: .success(()))
        let settings = AppSettings(defaults: defaults)
        let coord = TradingCoordinator(
            settings: settings,
            secretStore: InMemorySecretStore(),
            binanceClient: BinanceTradingClient(transport: bTransport, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            biometric: bio,
            defaults: defaults
        )
        coord.saveCredentials(apiKey: "TN_K", apiSecret: "TN_S", exchange: .binance, environment: .testnet)
        coord.saveCredentials(apiKey: "LV_K", apiSecret: "LV_S", exchange: .binance, environment: .live)
        _ = await coord.auditPermissions(exchange: .binance, environment: .testnet, market: .futures)
        _ = await coord.auditPermissions(exchange: .binance, environment: .live, market: .futures)
        _ = await coord.requestModeTransition(to: .liveSemiAuto, exchange: .binance)

        let semiInLiveSemiOK = (try? await coord.executeSemiAuto(intent: phase5ValidIntent()).get().entryOrderId) == "2701"
        let explicitTestnetOverrideOK = (try? await coord.executeFullAuto(
            signal: phase5MakeSignal(),
            accountEquity: 10_000,
            disciplineStatus: .clear,
            exchange: .binance,
            environment: .testnet
        ).get().entryOrderId) == "2711"

        // Direct safetyController.mode = .paper from .liveSemiAuto blocks default executeSemiAuto (0 HTTP, 0 Face ID)
        coord.safetyController.mode = .paper
        let callsBeforePaperSemi = bTransport.callCount
        let bioBeforePaperSemi = bio.callCount
        let paperSemiRes = await coord.executeSemiAuto(intent: phase5ValidIntent())
        var paperSemiBlocked = false
        if case .failure(.exchangeError) = paperSemiRes { paperSemiBlocked = true }
        let paperSemiClean = paperSemiBlocked
            && bTransport.callCount == callsBeforePaperSemi
            && bio.callCount == bioBeforePaperSemi
            && coord.executionMode == .paper

        // Direct safetyController.mode = .paper from .liveGuardedFullAuto blocks default executeFullAuto (0 HTTP, 0 Face ID)
        let reenteredFull = await coord.requestModeTransition(to: .liveGuardedFullAuto, exchange: .binance) == .success(.liveGuardedFullAuto)
        coord.safetyController.mode = .paper
        let callsBeforePaperFull = bTransport.callCount
        let bioBeforePaperFull = bio.callCount
        let paperFullRes = await coord.executeFullAuto(
            signal: phase5MakeSignal(),
            accountEquity: 10_000,
            disciplineStatus: .clear
        )
        var paperFullBlocked = false
        if case .failure(.exchangeError) = paperFullRes { paperFullBlocked = true }
        let paperFullClean = reenteredFull
            && paperFullBlocked
            && bTransport.callCount == callsBeforePaperFull
            && bio.callCount == bioBeforePaperFull
            && coord.executionMode == .paper
            && !settings.autoTradingEnabled

        check(
            "P5 REG-27 Default executeFullAuto enforces .isFullAuto & live safetyController.mode (0 HTTP/Face ID) while preserving explicit env & semiAuto",
            allSemiAutoBlocked && semiInLiveSemiOK && explicitTestnetOverrideOK && paperSemiClean && paperFullClean
        )
    }

    // 28. Fix Q: Cryptographic credential-fingerprint binding blocks pre-Face-ID direct secretStore swaps (Live & Testnet) with 0 Face ID calls
    do {
        // 28a. Live key swap between auditPermissions and requestModeTransition -> .missingCredentials, 0 Face ID calls
        let liveSwapSuite = "apex-phase5-reg28-live-\(UUID().uuidString)"
        let liveSwapDefaults = UserDefaults(suiteName: liveSwapSuite)!
        let bLiveTransport = Phase5MockHTTPTransport()
        bLiveTransport.enqueue(json: #"{"canTrade":true,"canWithdraw":true}"#)
        bLiveTransport.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
        let liveStore = InMemorySecretStore()
        let liveBio = Phase5MockBiometric(result: .success(()))
        let liveCoord = TradingCoordinator(
            settings: AppSettings(defaults: liveSwapDefaults),
            secretStore: liveStore,
            binanceClient: BinanceTradingClient(transport: bLiveTransport, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            biometric: liveBio,
            defaults: liveSwapDefaults
        )
        liveCoord.saveCredentials(apiKey: "AUDITED_TN_K", apiSecret: "AUDITED_TN_S", exchange: .binance, environment: .testnet)
        liveCoord.saveCredentials(apiKey: "AUDITED_LIVE_K", apiSecret: "AUDITED_LIVE_S", exchange: .binance, environment: .live)
        _ = await liveCoord.auditPermissions(exchange: .binance, environment: .testnet, market: .futures)
        _ = await liveCoord.auditPermissions(exchange: .binance, environment: .live, market: .futures)

        _ = liveStore.set("UNAUDITED_ROGUE_K", for: Keychain.Account.tradingAPIKey(exchange: .binance, environment: .live))
        _ = liveStore.set("UNAUDITED_ROGUE_S", for: Keychain.Account.tradingAPISecret(exchange: .binance, environment: .live))
        let liveSwapRes = await liveCoord.requestModeTransition(to: .liveGuardedFullAuto, exchange: .binance)
        let liveSwapBlocked = liveSwapRes == .failure(.missingCredentials)
            && liveBio.callCount == 0
            && liveCoord.executionMode == .paper
            && liveCoord.permissionReport(exchange: .binance, environment: .live) == nil

        // 28b. Testnet key swap between auditPermissions and requestModeTransition -> .testnetNotValidated, 0 Face ID calls
        let tnSwapSuite = "apex-phase5-reg28-tn-\(UUID().uuidString)"
        let tnSwapDefaults = UserDefaults(suiteName: tnSwapSuite)!
        let bTnTransport = Phase5MockHTTPTransport()
        bTnTransport.enqueue(json: #"{"canTrade":true,"canWithdraw":true}"#)
        bTnTransport.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
        let tnStore = InMemorySecretStore()
        let tnBio = Phase5MockBiometric(result: .success(()))
        let tnCoord = TradingCoordinator(
            settings: AppSettings(defaults: tnSwapDefaults),
            secretStore: tnStore,
            binanceClient: BinanceTradingClient(transport: bTnTransport, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            biometric: tnBio,
            defaults: tnSwapDefaults
        )
        tnCoord.saveCredentials(apiKey: "AUDITED_TN_K", apiSecret: "AUDITED_TN_S", exchange: .binance, environment: .testnet)
        tnCoord.saveCredentials(apiKey: "AUDITED_LIVE_K", apiSecret: "AUDITED_LIVE_S", exchange: .binance, environment: .live)
        _ = await tnCoord.auditPermissions(exchange: .binance, environment: .testnet, market: .futures)
        _ = await tnCoord.auditPermissions(exchange: .binance, environment: .live, market: .futures)

        _ = tnStore.set("ROGUE_TN_K", for: Keychain.Account.tradingAPIKey(exchange: .binance, environment: .testnet))
        _ = tnStore.set("ROGUE_TN_S", for: Keychain.Account.tradingAPISecret(exchange: .binance, environment: .testnet))
        let tnSwapRes = await tnCoord.requestModeTransition(to: .liveGuardedFullAuto, exchange: .binance)
        let tnSwapBlocked = tnSwapRes == .failure(.testnetNotValidated)
            && tnBio.callCount == 0
            && tnCoord.executionMode == .paper
            && !tnCoord.testnetValidated
            && !tnCoord.safetyController.testnetValidated
            && !tnCoord.validatedTestnetExchanges.contains(.binance)
            && tnCoord.permissionReport(exchange: .binance, environment: .testnet) == nil

        // 28c. Preserved direct safetyController.testnetValidated = true override (no Testnet audit hash) & post-Live direct key swap protection
        let ovSuite = "apex-phase5-reg28-ov-\(UUID().uuidString)"
        let ovDefaults = UserDefaults(suiteName: ovSuite)!
        let ovTransport = Phase5MockHTTPTransport()
        ovTransport.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
        let ovStore = InMemorySecretStore()
        let ovBio = Phase5MockBiometric(result: .success(()))
        let ovCoord = TradingCoordinator(
            settings: AppSettings(defaults: ovDefaults),
            secretStore: ovStore,
            binanceClient: BinanceTradingClient(transport: ovTransport, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            biometric: ovBio,
            defaults: ovDefaults
        )
        ovCoord.saveCredentials(apiKey: "OV_LIVE_K", apiSecret: "OV_LIVE_S", exchange: .binance, environment: .live)
        _ = await ovCoord.auditPermissions(exchange: .binance, environment: .live, market: .futures)
        ovCoord.safetyController.testnetValidated = true
        let overrideSucceeded = await ovCoord.requestModeTransition(to: .liveGuardedFullAuto, exchange: .binance) == .success(.liveGuardedFullAuto)
            && ovBio.callCount == 1

        // Swap Live secret directly after entering Live -> default executeFullAuto fails closed with 0 HTTP calls and downgrades to .paper
        let callsBeforePostSwap = ovTransport.callCount
        _ = ovStore.set("POST_ENTER_ROGUE_S", for: Keychain.Account.tradingAPISecret(exchange: .binance, environment: .live))
        let postSwapExec = await ovCoord.executeFullAuto(
            signal: phase5MakeSignal(),
            accountEquity: 10_000,
            disciplineStatus: .clear
        )
        let postSwapBlocked = postSwapExec == .failure(.missingCredentials)
            && ovTransport.callCount == callsBeforePostSwap
            && ovCoord.executionMode == .paper

        check(
            "P5 REG-28 Credential-fingerprint binding rejects pre-Face-ID Live/Testnet direct secretStore swaps (0 Face ID) & post-entry swaps while preserving direct override",
            liveSwapBlocked && tnSwapBlocked && overrideSucceeded && postSwapBlocked
        )
    }

    // 29. Fix R: Delayed refreshPositions from Account A after rotation to Account B + re-entry is discarded cleanly
    do {
        let suiteName = "apex-phase5-reg29-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let gatedB = Phase5GatedHTTPTransport()
        let store = InMemorySecretStore()
        let coord = TradingCoordinator(
            settings: AppSettings(defaults: defaults),
            secretStore: store,
            binanceClient: BinanceTradingClient(transport: gatedB, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            biometric: Phase5MockBiometric(result: .success(())),
            defaults: defaults
        )

        coord.saveCredentials(apiKey: "ACCT_A_KEY", apiSecret: "ACCT_A_SEC", exchange: .binance, environment: .testnet)
        _ = await coord.requestModeTransition(to: .testnetFullAuto, exchange: .binance)

        // Start Account A refresh (suspended in-flight)
        let staleRefreshA = Task { @MainActor in
            await coord.refreshPositions()
        }
        await gatedB.waitUntilCallCount(1)

        // Rotate to Account B, re-enter exact same exchange & mode (.binance / .testnetFullAuto), and load Account B's fresh position
        coord.saveCredentials(apiKey: "ACCT_B_KEY", apiSecret: "ACCT_B_SEC", exchange: .binance, environment: .testnet)
        _ = await coord.requestModeTransition(to: .testnetFullAuto, exchange: .binance)
        let freshRefreshB = Task { @MainActor in
            await coord.refreshPositions()
        }
        await gatedB.waitUntilCallCount(2)

        // Resume Account A's delayed HTTP response FIRST (FIFO call #1) -> MUST be discarded!
        gatedB.resumeNext(json: #"[{"symbol":"STALE_ACCOUNT_A_USDT","positionAmt":"1.0","entryPrice":"100","markPrice":"105","unRealizedProfit":"5","leverage":"2","liquidationPrice":"50"}]"#)
        await staleRefreshA.value
        let discardedBeforeB = coord.livePositions.isEmpty

        // Resume Account B's fresh response (call #2) -> MUST populate Account B's position!
        gatedB.resumeNext(json: #"[{"symbol":"ACCOUNT_B_ETHUSDT","positionAmt":"2.0","entryPrice":"3000","markPrice":"3100","unRealizedProfit":"200","leverage":"2","liquidationPrice":"1500"}]"#)
        await freshRefreshB.value
        let loadedAccountB = coord.livePositions.map(\.symbol) == ["ACCOUNT_B_ETHUSDT"]

        // Also test direct secretStore.set key swap during an explicit-environment refreshPositions -> MUST be discarded without overwriting Account B!
        let explicitStale = Task { @MainActor in
            await coord.refreshPositions(exchange: .binance, environment: .testnet)
        }
        await gatedB.waitUntilCallCount(3)
        _ = store.set("ACCT_C_KEY", for: Keychain.Account.tradingAPIKey(exchange: .binance, environment: .testnet))
        _ = store.set("ACCT_C_SEC", for: Keychain.Account.tradingAPISecret(exchange: .binance, environment: .testnet))
        gatedB.resumeNext(json: #"[{"symbol":"STALE_PRE_DIRECT_SWAP_USDT","positionAmt":"5.0","entryPrice":"50","markPrice":"51","unRealizedProfit":"5","leverage":"1","liquidationPrice":"10"}]"#)
        await explicitStale.value
        let directSwapDiscarded = coord.livePositions.map(\.symbol) == ["ACCOUNT_B_ETHUSDT"]

        check(
            "P5 REG-29 Delayed refreshPositions from Account A after rotation + re-entry (and direct secretStore swap) is discarded without corrupting Account B",
            discardedBeforeB && loadedAccountB && directSwapDiscarded
        )
    }

    // 30. Fix S: Switching selectedExchange (user switch & cross-exchange requestModeTransition alignment) clears previous exchange's livePositions
    do {
        let suiteName = "apex-phase5-reg30-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let bTransport = Phase5MockHTTPTransport()
        let yTransport = Phase5MockHTTPTransport()
        // Binance Testnet + Live audits + 2 positions refreshes
        bTransport.enqueue(json: #"{"canTrade":true,"canWithdraw":true}"#)
        bTransport.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
        bTransport.enqueue(json: #"""
        [
          {"symbol":"BTCUSDT","positionAmt":"0.2","entryPrice":"65000","markPrice":"65500","unRealizedProfit":"100","leverage":"2","liquidationPrice":"32000"},
          {"symbol":"ETHUSDT","positionAmt":"1.0","entryPrice":"3000","markPrice":"3050","unRealizedProfit":"50","leverage":"2","liquidationPrice":"1500"}
        ]
        """#)
        bTransport.enqueue(json: #"""
        [
          {"symbol":"BTCUSDT","positionAmt":"0.2","entryPrice":"65000","markPrice":"65500","unRealizedProfit":"100","leverage":"2","liquidationPrice":"32000"}
        ]
        """#)
        // Bybit Testnet + Live audits
        yTransport.enqueue(json: #"{"retCode":0,"retMsg":"OK","result":{"readOnly":0,"permissions":{"ContractTrade":["Order"],"Spot":["SpotTrade"],"Wallet":[]}}}"#)
        yTransport.enqueue(json: #"{"retCode":0,"retMsg":"OK","result":{"readOnly":0,"permissions":{"ContractTrade":["Order"],"Spot":["SpotTrade"],"Wallet":[]}}}"#)

        let coord = TradingCoordinator(
            settings: AppSettings(defaults: defaults),
            secretStore: InMemorySecretStore(),
            binanceClient: BinanceTradingClient(transport: bTransport, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: yTransport, nowMs: fixedClock),
            biometric: Phase5MockBiometric(result: .success(())),
            defaults: defaults
        )
        coord.saveCredentials(apiKey: "b-tk", apiSecret: "b-ts", exchange: .binance, environment: .testnet)
        coord.saveCredentials(apiKey: "b-lk", apiSecret: "b-ls", exchange: .binance, environment: .live)
        coord.saveCredentials(apiKey: "y-tk", apiSecret: "y-ts", exchange: .bybit, environment: .testnet)
        coord.saveCredentials(apiKey: "y-lk", apiSecret: "y-ls", exchange: .bybit, environment: .live)
        _ = await coord.auditPermissions(exchange: .binance, environment: .testnet, market: .futures)
        _ = await coord.auditPermissions(exchange: .binance, environment: .live, market: .futures)
        _ = await coord.auditPermissions(exchange: .bybit, environment: .testnet)
        _ = await coord.auditPermissions(exchange: .bybit, environment: .live)
        _ = await coord.requestModeTransition(to: .liveGuardedFullAuto, exchange: .binance)

        await coord.refreshPositions()
        let loadedBinance = coord.livePositions.count == 2

        // Non-selected refreshPositions(exchange: .bybit, environment: nil) MUST still preserve Binance positions
        await coord.refreshPositions(exchange: .bybit, environment: nil)
        let preservedOnNonSelected = coord.livePositions.count == 2

        // Direct user switch to .bybit clears Binance livePositions & positionFirstSeenAt
        coord.selectedExchange = .bybit
        let clearedOnUserSwitch = coord.selectedExchange == .bybit && coord.livePositions.isEmpty && coord.exportTradeOutcomes().isEmpty

        // Switch back to .binance, re-enter Live, reload position, then cross-exchange requestModeTransition(.bybit) -> clears Binance positions!
        coord.selectedExchange = .binance
        _ = await coord.requestModeTransition(to: .liveGuardedFullAuto, exchange: .binance)
        await coord.refreshPositions()
        let reloadedBinance = coord.livePositions.count == 1
        let crossTransOK = await coord.requestModeTransition(to: .liveGuardedFullAuto, exchange: .bybit) == .success(.liveGuardedFullAuto)
        let clearedOnCrossAlignment = coord.selectedExchange == .bybit
            && coord.executionMode == .liveGuardedFullAuto
            && coord.livePositions.isEmpty

        check(
            "P5 REG-30 Switching selectedExchange (user switch & cross-exchange alignment) clears previous exchange's livePositions while preserving Fix M non-selected refresh",
            loadedBinance && preservedOnNonSelected && clearedOnUserSwitch && reloadedBinance && crossTransOK && clearedOnCrossAlignment
        )
    }

    // 31. Fix T: semiAuto.biometricRejected audit entry redacts BOTH pre-auth and post-rotation secrets (including trailing \u{FE0F})
    do {
        func containsLiteral(_ haystack: String, _ needle: String) -> Bool {
            haystack.range(of: needle, options: .literal) != nil
        }

        let oldSecret = "BIO_OLD_SECRET_+/=&!_777"
        let newSecret = "BIO_NEW_SECRET_+/=&!_888"
        let suiteName = "apex-phase5-reg31-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let gatedBio = Phase5GatedBiometric()
        let coord = TradingCoordinator(
            settings: AppSettings(defaults: defaults),
            secretStore: InMemorySecretStore(),
            binanceClient: BinanceTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            biometric: gatedBio,
            defaults: defaults
        )
        coord.saveCredentials(apiKey: "OLD_K", apiSecret: oldSecret, exchange: .binance, environment: .testnet)

        let execTask = Task { @MainActor in
            await coord.executeSemiAuto(
                intent: phase5ValidIntent(),
                exchange: .binance,
                environment: .testnet
            )
        }
        await gatedBio.waitUntilEntered()
        coord.saveCredentials(apiKey: "NEW_K", apiSecret: newSecret, exchange: .binance, environment: .testnet)
        gatedBio.resume(with: .failure(.biometricFailed("Denied old=\(oldSecret)\u{FE0F} new=\(newSecret)\u{FE0F}")))
        let res = await execTask.value

        var returnedDesc = ""
        if case .failure(let err) = res { returnedDesc = err.localizedDescription }
        let lastErrText = coord.lastError ?? ""
        let audit = coord.auditLog.last
        let auditDetail = audit?.detail ?? ""

        let allRedacted = [returnedDesc, lastErrText, auditDetail].allSatisfy { surface in
            !containsLiteral(surface, oldSecret)
                && !containsLiteral(surface, newSecret)
                && !containsLiteral(surface, "BIO_OLD_SECRET")
                && !containsLiteral(surface, "BIO_NEW_SECRET")
                && containsLiteral(surface, "[REDACTED]")
        }

        check(
            "P5 REG-31 semiAuto.biometricRejected redacts BOTH pre-auth and post-rotation secrets (including trailing \\u{FE0F}) across auditLog, lastError & failure",
            audit?.action == "semiAuto.biometricRejected" && audit?.succeeded == false && allRedacted
        )
    }

    // 32. Fix U: Extreme subnormal Double.leastNonzeroMagnitude sizing ratios throw .invalidPriceGeometry cleanly
    do {
        let subnormalCases: [(equity: Double, riskPercent: Double, entry: Double, stopLoss: Double, maxLev: Double)] = [
            (1e-300, 1.0, 2.5e23, 2.4e23, 1.0),
            (1e-300, 1.0, 2.5e23, 2.49e23, 1.0),
            (1e-300, 100.0, 2.5e23, 2.4e23, 1.0)
        ]
        var allRejected = true
        for c in subnormalCases {
            do {
                _ = try TradingSafetyController.computePositionSizing(
                    equity: c.equity,
                    riskPercent: c.riskPercent,
                    entry: c.entry,
                    stopLoss: c.stopLoss,
                    maxLeverage: c.maxLev
                )
                allRejected = false
            } catch let err as TradingSafetyError where err == .invalidPriceGeometry {
                // expected
            } catch {
                allRejected = false
            }
        }
        check(
            "P5 REG-32 Extreme subnormal Double.leastNonzeroMagnitude sizing ratios throw .invalidPriceGeometry (zero notional overshoot)",
            allRejected
        )
    }

}

@MainActor
private func runPhase5Reg33(fixedClock: @escaping @Sendable () -> Int64) async {
    // 33. Fix W1: Direct upward safetyController.mode mutations fail closed to .paper (0 HTTP, 0 Face ID) while strict downward mutations still enforce bounds
    do {
        func isPaperExchangeErr(_ r: Result<LiveOrderReceipt, TradingSafetyError>) -> Bool {
            if case .failure(.exchangeError(let code, _)) = r, code == -1 { return true }
            return false
        }

        // 33a. .paper (no prior audit) + safetyController.mode = .liveGuardedFullAuto -> Call 1 & Call 2 fail closed, 0 HTTP, 0 Face ID
        let s1 = UserDefaults(suiteName: "apex-phase5-reg33a-\(UUID().uuidString)")!
        let t1 = Phase5MockHTTPTransport()
        let b1 = Phase5MockBiometric(result: .success(()))
        let set1 = AppSettings(defaults: s1)
        let c1 = TradingCoordinator(
            settings: set1,
            secretStore: InMemorySecretStore(),
            binanceClient: BinanceTradingClient(transport: t1, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            biometric: b1,
            defaults: s1
        )
        c1.safetyController.mode = .liveGuardedFullAuto
        let c1Call1 = await c1.executeFullAuto(signal: phase5MakeSignal(), accountEquity: 10_000, disciplineStatus: .clear)
        let c1Call2 = await c1.executeFullAuto(signal: phase5MakeSignal(), accountEquity: 10_000, disciplineStatus: .clear)
        let p7OK = isPaperExchangeErr(c1Call1) && isPaperExchangeErr(c1Call2)
            && c1.executionMode == .paper && c1.safetyController.mode == .paper
            && !set1.autoTradingEnabled && t1.callCount == 0 && b1.callCount == 0

        // 33b. .paper + Live audited (0 Testnet, 0 Face ID) + safetyController.mode = .liveGuardedFullAuto -> Call 1 & Call 2 fail closed
        let s2 = UserDefaults(suiteName: "apex-phase5-reg33b-\(UUID().uuidString)")!
        let t2 = Phase5MockHTTPTransport()
        t2.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
        let b2 = Phase5MockBiometric(result: .success(()))
        let set2 = AppSettings(defaults: s2)
        let c2 = TradingCoordinator(
            settings: set2,
            secretStore: InMemorySecretStore(),
            binanceClient: BinanceTradingClient(transport: t2, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            biometric: b2,
            defaults: s2
        )
        c2.saveCredentials(apiKey: "LV_K", apiSecret: "LV_S", exchange: .binance, environment: .live)
        _ = await c2.auditPermissions(exchange: .binance, environment: .live, market: .futures)
        let t2Before = t2.callCount
        c2.safetyController.mode = .liveGuardedFullAuto
        let c2Call1 = await c2.executeFullAuto(signal: phase5MakeSignal(), accountEquity: 10_000, disciplineStatus: .clear)
        let c2Call2 = await c2.executeFullAuto(signal: phase5MakeSignal(), accountEquity: 10_000, disciplineStatus: .clear)
        let p8OK = isPaperExchangeErr(c2Call1) && isPaperExchangeErr(c2Call2)
            && c2.executionMode == .paper && c2.safetyController.mode == .paper
            && !set2.autoTradingEnabled && t2.callCount == t2Before && b2.callCount == 0

        // 33c. .liveSemiAuto + safetyController.mode = .liveGuardedFullAuto -> Call 1 returns .autoTradingPaused & resets to .paper, Call 2 fails closed
        let s3 = UserDefaults(suiteName: "apex-phase5-reg33c-\(UUID().uuidString)")!
        let t3 = Phase5MockHTTPTransport()
        t3.enqueue(json: #"{"canTrade":true,"canWithdraw":true}"#)
        t3.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
        let b3 = Phase5MockBiometric(result: .success(()))
        let set3 = AppSettings(defaults: s3)
        let c3 = TradingCoordinator(
            settings: set3,
            secretStore: InMemorySecretStore(),
            binanceClient: BinanceTradingClient(transport: t3, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            biometric: b3,
            defaults: s3
        )
        c3.saveCredentials(apiKey: "TN_K", apiSecret: "TN_S", exchange: .binance, environment: .testnet)
        c3.saveCredentials(apiKey: "LV_K", apiSecret: "LV_S", exchange: .binance, environment: .live)
        _ = await c3.auditPermissions(exchange: .binance, environment: .testnet, market: .futures)
        _ = await c3.auditPermissions(exchange: .binance, environment: .live, market: .futures)
        _ = await c3.requestModeTransition(to: .liveSemiAuto, exchange: .binance)
        let t3Before = t3.callCount
        let b3Before = b3.callCount
        c3.safetyController.mode = .liveGuardedFullAuto
        let c3Call1 = await c3.executeFullAuto(signal: phase5MakeSignal(), accountEquity: 10_000, disciplineStatus: .clear)
        let c3Call2 = await c3.executeFullAuto(signal: phase5MakeSignal(), accountEquity: 10_000, disciplineStatus: .clear)
        let p9OK = c3Call1 == .failure(.autoTradingPaused) && isPaperExchangeErr(c3Call2)
            && c3.executionMode == .paper && c3.safetyController.mode == .paper
            && !set3.autoTradingEnabled && t3.callCount == t3Before && b3.callCount == b3Before

        // 33d. .paper + Live audited (0 Testnet) + safetyController.mode = .liveSemiAuto -> executeSemiAuto Call 1 & Call 2 fail closed (0 HTTP, 0 Face ID)
        let s4 = UserDefaults(suiteName: "apex-phase5-reg33d-\(UUID().uuidString)")!
        let t4 = Phase5MockHTTPTransport()
        t4.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
        let b4 = Phase5MockBiometric(result: .success(()))
        let set4 = AppSettings(defaults: s4)
        let c4 = TradingCoordinator(
            settings: set4,
            secretStore: InMemorySecretStore(),
            binanceClient: BinanceTradingClient(transport: t4, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            biometric: b4,
            defaults: s4
        )
        c4.saveCredentials(apiKey: "LV_K", apiSecret: "LV_S", exchange: .binance, environment: .live)
        _ = await c4.auditPermissions(exchange: .binance, environment: .live, market: .futures)
        let t4Before = t4.callCount
        c4.safetyController.mode = .liveSemiAuto
        let c4Call1 = await c4.executeSemiAuto(intent: phase5ValidIntent())
        let c4Call2 = await c4.executeSemiAuto(intent: phase5ValidIntent())
        let p10OK = isPaperExchangeErr(c4Call1) && isPaperExchangeErr(c4Call2)
            && c4.executionMode == .paper && c4.safetyController.mode == .paper
            && !set4.autoTradingEnabled && t4.callCount == t4Before && b4.callCount == 0

        // 33e. .testnetSemiAuto + safetyController.mode = .testnetFullAuto -> fails closed to .paper (0 HTTP, 0 Face ID)
        let s5 = UserDefaults(suiteName: "apex-phase5-reg33e-\(UUID().uuidString)")!
        let t5 = Phase5MockHTTPTransport()
        let b5 = Phase5MockBiometric(result: .success(()))
        let set5 = AppSettings(defaults: s5)
        let c5 = TradingCoordinator(
            settings: set5,
            secretStore: InMemorySecretStore(),
            binanceClient: BinanceTradingClient(transport: t5, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            biometric: b5,
            defaults: s5
        )
        c5.saveCredentials(apiKey: "TN_K", apiSecret: "TN_S", exchange: .binance, environment: .testnet)
        _ = await c5.requestModeTransition(to: .testnetSemiAuto, exchange: .binance)
        c5.safetyController.mode = .testnetFullAuto
        let c5Call1 = await c5.executeFullAuto(signal: phase5MakeSignal(), accountEquity: 10_000, disciplineStatus: .clear)
        let c5Call2 = await c5.executeFullAuto(signal: phase5MakeSignal(), accountEquity: 10_000, disciplineStatus: .clear)
        let p11OK = c5Call1 == .failure(.autoTradingPaused) && isPaperExchangeErr(c5Call2)
            && c5.executionMode == .paper && c5.safetyController.mode == .paper
            && !set5.autoTradingEnabled && t5.callCount == 0 && b5.callCount == 0

        // 33f. Strict downward mutations (.liveGuardedFullAuto -> .liveSemiAuto and -> .paper) block Full-Auto cleanly
        let enteredFull3 = await c3.requestModeTransition(to: .liveGuardedFullAuto, exchange: .binance) == .success(.liveGuardedFullAuto)
        let t3DownBefore = t3.callCount
        let b3DownBefore = b3.callCount
        c3.safetyController.mode = .liveSemiAuto
        let downToSemi = await c3.executeFullAuto(signal: phase5MakeSignal(), accountEquity: 10_000, disciplineStatus: .clear)
        let downSemiOK = downToSemi == .failure(.autoTradingPaused)
            && c3.executionMode == .liveSemiAuto
            && !set3.autoTradingEnabled
            && t3.callCount == t3DownBefore
            && b3.callCount == b3DownBefore

        let reenteredFull3 = await c3.requestModeTransition(to: .liveGuardedFullAuto, exchange: .binance) == .success(.liveGuardedFullAuto)
        let b3PaperBefore = b3.callCount
        c3.safetyController.mode = .paper
        let downToPaper = await c3.executeFullAuto(signal: phase5MakeSignal(), accountEquity: 10_000, disciplineStatus: .clear)
        let downPaperOK = enteredFull3 && reenteredFull3
            && isPaperExchangeErr(downToPaper)
            && c3.executionMode == .paper
            && !set3.autoTradingEnabled
            && t3.callCount == t3DownBefore
            && b3.callCount == b3PaperBefore

        check(
            "P5 REG-33 Direct upward safetyController.mode mutations fail closed to .paper (0 HTTP, 0 Face ID) while strict downward mutations block Full-Auto cleanly",
            p7OK && p8OK && p9OK && p10OK && p11OK && downSemiOK && downPaperOK
        )
    }

}

@MainActor
private func runPhase5Reg34(fixedClock: @escaping @Sendable () -> Int64) async {
    // 34. Fix W2: Out-of-order concurrent auditPermissions discards superseded stale audit & prevents clobbering newer state
    do {
        // 34a. Audit #2 resolves FIRST with .withdrawalsEnabledRejected; older Audit #1 resolves SECOND with stale passing report -> discarded!
        let suiteA = "apex-phase5-reg34a-\(UUID().uuidString)"
        let defaultsA = UserDefaults(suiteName: suiteA)!
        let gatedA = Phase5GatedHTTPTransport()
        let bioA = Phase5MockBiometric(result: .success(()))
        let coordA = TradingCoordinator(
            settings: AppSettings(defaults: defaultsA),
            secretStore: InMemorySecretStore(),
            binanceClient: BinanceTradingClient(transport: gatedA, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            biometric: bioA,
            defaults: defaultsA
        )
        coordA.saveCredentials(apiKey: "LV_K", apiSecret: "LV_S", exchange: .binance, environment: .live)
        coordA.safetyController.testnetValidated = true

        let audit1 = Task { @MainActor in
            await coordA.auditPermissions(exchange: .binance, environment: .live, market: .futures)
        }
        await gatedA.waitUntilCallCount(1)
        let audit2 = Task { @MainActor in
            await coordA.auditPermissions(exchange: .binance, environment: .live, market: .futures)
        }
        await gatedA.waitUntilCallCount(2)

        // Newer Audit #2 fails with withdrawals enabled FIRST
        gatedA.resumeLast(json: #"{"enableWithdrawals":true,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
        let res2 = await audit2.value
        let after2Nil = coordA.permissionReport(exchange: .binance, environment: .live) == nil

        // Stale Audit #1 resolves SECOND with old passing payload -> MUST be discarded!
        gatedA.resumeNext(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
        let res1 = await audit1.value
        let after1StillNil = coordA.permissionReport(exchange: .binance, environment: .live) == nil
            && coordA.lastPermissionReport == nil

        let liveBlocked = await coordA.requestModeTransition(to: .liveGuardedFullAuto, exchange: .binance) == .failure(.missingCredentials)
        let zeroBioCalls = bioA.callCount == 0

        // 34b. Reverse order: Newer Audit #2 PASSES first; older Audit #1 fails second -> MUST NOT clobber newer passing report!
        let suiteB = "apex-phase5-reg34b-\(UUID().uuidString)"
        let defaultsB = UserDefaults(suiteName: suiteB)!
        let gatedB = Phase5GatedHTTPTransport()
        let coordB = TradingCoordinator(
            settings: AppSettings(defaults: defaultsB),
            secretStore: InMemorySecretStore(),
            binanceClient: BinanceTradingClient(transport: gatedB, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            biometric: Phase5MockBiometric(result: .success(())),
            defaults: defaultsB
        )
        coordB.saveCredentials(apiKey: "LV_K", apiSecret: "LV_S", exchange: .binance, environment: .live)
        let bAudit1 = Task { @MainActor in
            await coordB.auditPermissions(exchange: .binance, environment: .live, market: .futures)
        }
        await gatedB.waitUntilCallCount(1)
        let bAudit2 = Task { @MainActor in
            await coordB.auditPermissions(exchange: .binance, environment: .live, market: .futures)
        }
        await gatedB.waitUntilCallCount(2)

        gatedB.resumeLast(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
        let bRes2 = await bAudit2.value
        gatedB.resumeNext(json: #"{"enableWithdrawals":true,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
        let bRes1 = await bAudit1.value
        let newerPreserved = (try? bRes2.get().passedSafetyCheck) == true
            && bRes1 == .failure(.withdrawalsEnabledRejected)
            && coordB.permissionReport(exchange: .binance, environment: .live)?.passedSafetyCheck == true

        check(
            "P5 REG-34 Out-of-order concurrent auditPermissions discards stale passing audit & prevents stale failure from clobbering newer passing report (0 Face ID)",
            res2 == .failure(.withdrawalsEnabledRejected)
                && after2Nil
                && res1 == .failure(.missingCredentials)
                && after1StillNil
                && liveBlocked
                && zeroBioCalls
                && newerPreserved
        )
    }

}

@MainActor
private func runPhase5Reg35(fixedClock: @escaping @Sendable () -> Int64) async {
    // 35. Fix W3: Post-entry & mid-Face-ID Testnet key swap or testnetValidated=false fails closed in Live mode while preserving direct override
    do {
        // 35a. Post-entry direct Testnet secretStore swap in .liveGuardedFullAuto -> .testnetNotValidated, 0 HTTP, downgrades to .paper
        let suiteA = "apex-phase5-reg35a-\(UUID().uuidString)"
        let defaultsA = UserDefaults(suiteName: suiteA)!
        let tA = Phase5MockHTTPTransport()
        tA.enqueue(json: #"{"canTrade":true,"canWithdraw":true}"#)
        tA.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
        let storeA = InMemorySecretStore()
        let setA = AppSettings(defaults: defaultsA)
        let coordA = TradingCoordinator(
            settings: setA,
            secretStore: storeA,
            binanceClient: BinanceTradingClient(transport: tA, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            biometric: Phase5MockBiometric(result: .success(())),
            defaults: defaultsA
        )
        coordA.saveCredentials(apiKey: "TN_K", apiSecret: "TN_S", exchange: .binance, environment: .testnet)
        coordA.saveCredentials(apiKey: "LV_K", apiSecret: "LV_S", exchange: .binance, environment: .live)
        _ = await coordA.auditPermissions(exchange: .binance, environment: .testnet, market: .futures)
        _ = await coordA.auditPermissions(exchange: .binance, environment: .live, market: .futures)
        _ = await coordA.requestModeTransition(to: .liveGuardedFullAuto, exchange: .binance)
        let tABefore = tA.callCount
        _ = storeA.set("ROGUE_TN_K", for: Keychain.Account.tradingAPIKey(exchange: .binance, environment: .testnet))
        let resA = await coordA.executeFullAuto(signal: phase5MakeSignal(), accountEquity: 10_000, disciplineStatus: .clear)
        let caseAOK = resA == .failure(.testnetNotValidated)
            && tA.callCount == tABefore
            && coordA.executionMode == .paper
            && coordA.safetyController.mode == .paper
            && !coordA.testnetValidated
            && !coordA.safetyController.testnetValidated
            && !coordA.validatedTestnetExchanges.contains(.binance)
            && !setA.autoTradingEnabled

        // 35b. Post-entry safetyController.testnetValidated = false in .liveGuardedFullAuto -> .testnetNotValidated, 0 HTTP, downgrades to .paper
        let suiteB = "apex-phase5-reg35b-\(UUID().uuidString)"
        let defaultsB = UserDefaults(suiteName: suiteB)!
        let tB = Phase5MockHTTPTransport()
        tB.enqueue(json: #"{"canTrade":true,"canWithdraw":true}"#)
        tB.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
        let setB = AppSettings(defaults: defaultsB)
        let coordB = TradingCoordinator(
            settings: setB,
            secretStore: InMemorySecretStore(),
            binanceClient: BinanceTradingClient(transport: tB, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            biometric: Phase5MockBiometric(result: .success(())),
            defaults: defaultsB
        )
        coordB.saveCredentials(apiKey: "TN_K", apiSecret: "TN_S", exchange: .binance, environment: .testnet)
        coordB.saveCredentials(apiKey: "LV_K", apiSecret: "LV_S", exchange: .binance, environment: .live)
        _ = await coordB.auditPermissions(exchange: .binance, environment: .testnet, market: .futures)
        _ = await coordB.auditPermissions(exchange: .binance, environment: .live, market: .futures)
        _ = await coordB.requestModeTransition(to: .liveGuardedFullAuto, exchange: .binance)
        let tBBefore = tB.callCount
        coordB.safetyController.testnetValidated = false
        let resB = await coordB.executeFullAuto(signal: phase5MakeSignal(), accountEquity: 10_000, disciplineStatus: .clear)
        let caseBOK = resB == .failure(.testnetNotValidated)
            && tB.callCount == tBBefore
            && coordB.executionMode == .paper
            && coordB.safetyController.mode == .paper
            && !setB.autoTradingEnabled

        // 35c. Post-entry Testnet swap in .liveSemiAuto -> .testnetNotValidated, 0 Face ID, 0 HTTP, downgrades to .paper
        let suiteC = "apex-phase5-reg35c-\(UUID().uuidString)"
        let defaultsC = UserDefaults(suiteName: suiteC)!
        let tC = Phase5MockHTTPTransport()
        tC.enqueue(json: #"{"canTrade":true,"canWithdraw":true}"#)
        tC.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
        let storeC = InMemorySecretStore()
        let bioC = Phase5MockBiometric(result: .success(()))
        let coordC = TradingCoordinator(
            settings: AppSettings(defaults: defaultsC),
            secretStore: storeC,
            binanceClient: BinanceTradingClient(transport: tC, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            biometric: bioC,
            defaults: defaultsC
        )
        coordC.saveCredentials(apiKey: "TN_K", apiSecret: "TN_S", exchange: .binance, environment: .testnet)
        coordC.saveCredentials(apiKey: "LV_K", apiSecret: "LV_S", exchange: .binance, environment: .live)
        _ = await coordC.auditPermissions(exchange: .binance, environment: .testnet, market: .futures)
        _ = await coordC.auditPermissions(exchange: .binance, environment: .live, market: .futures)
        _ = await coordC.requestModeTransition(to: .liveSemiAuto, exchange: .binance)
        let tCBefore = tC.callCount
        let bioCBefore = bioC.callCount
        _ = storeC.set("ROGUE_TN_S", for: Keychain.Account.tradingAPISecret(exchange: .binance, environment: .testnet))
        let resC = await coordC.executeSemiAuto(intent: phase5ValidIntent())
        let caseCOK = resC == .failure(.testnetNotValidated)
            && bioC.callCount == bioCBefore
            && tC.callCount == tCBefore
            && coordC.executionMode == .paper

        // 35d. Mid-Face-ID during .liveSemiAuto: direct Testnet key swap AND testnetValidated=false -> .testnetNotValidated, 0 HTTP, downgrades to .paper
        var midFaceIDAllOK = true
        for variant in 0..<2 {
            let suiteD = "apex-phase5-reg35d-\(variant)-\(UUID().uuidString)"
            let defaultsD = UserDefaults(suiteName: suiteD)!
            let tD = Phase5MockHTTPTransport()
            tD.enqueue(json: #"{"canTrade":true,"canWithdraw":true}"#)
            tD.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
            let storeD = InMemorySecretStore()
            let gatedBioD = Phase5GatedBiometric()
            let coordD = TradingCoordinator(
                settings: AppSettings(defaults: defaultsD),
                secretStore: storeD,
                binanceClient: BinanceTradingClient(transport: tD, nowMs: fixedClock),
                bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
                biometric: gatedBioD,
                defaults: defaultsD
            )
            coordD.saveCredentials(apiKey: "TN_K", apiSecret: "TN_S", exchange: .binance, environment: .testnet)
            coordD.saveCredentials(apiKey: "LV_K", apiSecret: "LV_S", exchange: .binance, environment: .live)
            _ = await coordD.auditPermissions(exchange: .binance, environment: .testnet, market: .futures)
            _ = await coordD.auditPermissions(exchange: .binance, environment: .live, market: .futures)

            let enterD = Task { @MainActor in
                await coordD.requestModeTransition(to: .liveSemiAuto, exchange: .binance)
            }
            await gatedBioD.waitUntilEntered()
            gatedBioD.resume(with: .success(()))
            _ = await enterD.value
            let tDBefore = tD.callCount

            let execD = Task { @MainActor in
                await coordD.executeSemiAuto(intent: phase5ValidIntent())
            }
            await gatedBioD.waitUntilEntered()
            if variant == 0 {
                _ = storeD.set("MID_FACEID_ROGUE_TN", for: Keychain.Account.tradingAPIKey(exchange: .binance, environment: .testnet))
            } else {
                coordD.safetyController.testnetValidated = false
            }
            gatedBioD.resume(with: .success(()))
            let resD = await execD.value
            if resD != .failure(.testnetNotValidated)
                || tD.callCount != tDBefore
                || coordD.executionMode != .paper
                || coordD.safetyController.mode != .paper {
                midFaceIDAllOK = false
            }
        }

        // 35e. Direct safetyController.testnetValidated = true override (no Testnet audit hash) still executes Live Semi-Auto & Full-Auto
        let suiteE = "apex-phase5-reg35e-\(UUID().uuidString)"
        let defaultsE = UserDefaults(suiteName: suiteE)!
        let tE = Phase5MockHTTPTransport()
        tE.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
        // Live Semi-Auto (leverage, entry, SL, TP1)
        tE.enqueue(json: #"{"leverage":3}"#)
        tE.enqueue(json: #"{"orderId":3501,"executedQty":"0.1","avgPrice":"65000"}"#)
        tE.enqueue(json: #"{"algoId":3502}"#)
        tE.enqueue(json: #"{"algoId":3503}"#)
        let coordE = TradingCoordinator(
            settings: AppSettings(defaults: defaultsE),
            secretStore: InMemorySecretStore(),
            binanceClient: BinanceTradingClient(transport: tE, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            biometric: Phase5MockBiometric(result: .success(())),
            defaults: defaultsE
        )
        coordE.saveCredentials(apiKey: "LV_K", apiSecret: "LV_S", exchange: .binance, environment: .live)
        _ = await coordE.auditPermissions(exchange: .binance, environment: .live, market: .futures)
        coordE.safetyController.testnetValidated = true
        let enterE = await coordE.requestModeTransition(to: .liveSemiAuto, exchange: .binance) == .success(.liveSemiAuto)
        let execE = (try? await coordE.executeSemiAuto(intent: phase5ValidIntent()).get().entryOrderId) == "3501"

        check(
            "P5 REG-35 Post-entry & mid-Face-ID Testnet swap or testnetValidated=false fails closed in Live mode (0 HTTP) while preserving direct override",
            caseAOK && caseBOK && caseCOK && midFaceIDAllOK && enterE && execE
        )
    }

}

@MainActor
private func runPhase5Reg36(fixedClock: @escaping @Sendable () -> Int64) async {
    // 36. Fix W4: Same-exchange cross-environment transitions clear stale livePositions & positionFirstSeenAt while same-environment transitions preserve them
    do {
        let suiteName = "apex-phase5-reg36-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let bTransport = Phase5MockHTTPTransport()
        // 1. Testnet & Live audits
        bTransport.enqueue(json: #"{"canTrade":true,"canWithdraw":true}"#)
        bTransport.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
        // 2. Testnet refreshPositions returning 2 positions
        bTransport.enqueue(json: #"""
        [
          {"symbol":"BTCUSDT","positionAmt":"0.2","entryPrice":"65000","markPrice":"65500","unRealizedProfit":"100","leverage":"2","liquidationPrice":"32000"},
          {"symbol":"ETHUSDT","positionAmt":"1.0","entryPrice":"3000","markPrice":"3050","unRealizedProfit":"50","leverage":"2","liquidationPrice":"1500"}
        ]
        """#)
        // 3. Live executeFullAuto for SOLUSDT (leverage, entry, SL, TP1, TP2, TP3) — must NOT be blocked by stale Testnet positions!
        bTransport.enqueue(json: #"{"leverage":2}"#)
        bTransport.enqueue(json: #"{"orderId":3601,"executedQty":"1.0","avgPrice":"150"}"#)
        bTransport.enqueue(json: #"{"algoId":3602}"#)
        bTransport.enqueue(json: #"{"algoId":3603}"#)
        bTransport.enqueue(json: #"{"algoId":3604}"#)
        bTransport.enqueue(json: #"{"algoId":3605}"#)
        // 4. Live refreshPositions returning 1 Live position
        bTransport.enqueue(json: #"""
        [
          {"symbol":"AVAXUSDT","positionAmt":"10.0","entryPrice":"35","markPrice":"36","unRealizedProfit":"10","leverage":"2","liquidationPrice":"15"}
        ]
        """#)
        // 5. Second Live refreshPositions before audit failure downgrade
        bTransport.enqueue(json: #"""
        [
          {"symbol":"AVAXUSDT","positionAmt":"10.0","entryPrice":"35","markPrice":"36","unRealizedProfit":"10","leverage":"2","liquidationPrice":"15"}
        ]
        """#)
        // 6. Live audit failing with enableWithdrawals: true -> invalidateAuditAndDowngradeIfNeeded clears positions!
        bTransport.enqueue(json: #"{"enableWithdrawals":true,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)

        let coord = TradingCoordinator(
            settings: AppSettings(defaults: defaults),
            secretStore: InMemorySecretStore(),
            binanceClient: BinanceTradingClient(transport: bTransport, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            biometric: Phase5MockBiometric(result: .success(())),
            defaults: defaults
        )
        coord.safetyConfig.maxOpenPositions = 2
        coord.saveCredentials(apiKey: "TN_K", apiSecret: "TN_S", exchange: .binance, environment: .testnet)
        coord.saveCredentials(apiKey: "LV_K", apiSecret: "LV_S", exchange: .binance, environment: .live)
        _ = await coord.auditPermissions(exchange: .binance, environment: .testnet, market: .futures)
        _ = await coord.auditPermissions(exchange: .binance, environment: .live, market: .futures)

        _ = await coord.requestModeTransition(to: .testnetFullAuto, exchange: .binance)
        await coord.refreshPositions()
        let loadedTestnetTwo = coord.livePositions.count == 2

        // Cross-environment same-exchange: .testnetFullAuto -> .liveGuardedFullAuto clears stale Testnet positions
        let enteredLive = await coord.requestModeTransition(to: .liveGuardedFullAuto, exchange: .binance) == .success(.liveGuardedFullAuto)
        let clearedOnTestnetToLive = coord.livePositions.isEmpty && coord.exportTradeOutcomes().isEmpty

        // Live order succeeds (not falsely blocked by .maxOpenPositionsReached(2))
        let liveExec = await coord.executeFullAuto(
            signal: phase5MakeSignal(symbol: "SOLUSDT", entry: 150, stopLoss: 145, tp1: 160, tp2: 165, tp3: 170),
            accountEquity: 10_000,
            disciplineStatus: .clear
        )
        let liveOrderOK = (try? liveExec.get().entryOrderId) == "3601"

        // Same-environment transitions (.liveGuardedFullAuto <-> .liveSemiAuto) preserve livePositions & positionFirstSeenAt
        await coord.refreshPositions()
        let firstSeenBefore = coord.exportTradeOutcomes().first(where: { $0.symbol == "AVAXUSDT" })?.openedAt
        let toLiveSemi = await coord.requestModeTransition(to: .liveSemiAuto, exchange: .binance) == .success(.liveSemiAuto)
        let preservedInSemi = coord.livePositions.map(\.symbol) == ["AVAXUSDT"]
        let backToLiveFull = await coord.requestModeTransition(to: .liveGuardedFullAuto, exchange: .binance) == .success(.liveGuardedFullAuto)
        let firstSeenAfter = coord.exportTradeOutcomes().first(where: { $0.symbol == "AVAXUSDT" })?.openedAt
        let preservedSameEnv = toLiveSemi && preservedInSemi && backToLiveFull
            && coord.livePositions.map(\.symbol) == ["AVAXUSDT"]
            && firstSeenBefore != nil && firstSeenBefore == firstSeenAfter

        // Cross-environment .liveGuardedFullAuto -> .paper clears livePositions
        let toPaper = await coord.requestModeTransition(to: .paper) == .success(.paper)
        let clearedOnLiveToPaper = toPaper && coord.livePositions.isEmpty

        // Re-enter Live, load position, fail Live audit with withdrawals enabled -> invalidateAuditAndDowngradeIfNeeded clears positions
        _ = await coord.requestModeTransition(to: .liveGuardedFullAuto, exchange: .binance)
        await coord.refreshPositions()
        let loadedBeforeFailAudit = coord.livePositions.count == 1
        let failedAudit = await coord.auditPermissions(exchange: .binance, environment: .live, market: .futures)
        let clearedOnAuditDowngrade = failedAudit == .failure(.withdrawalsEnabledRejected)
            && coord.executionMode == .paper
            && coord.livePositions.isEmpty

        check(
            "P5 REG-36 Same-exchange cross-environment transitions & audit downgrade clear stale livePositions while same-environment transitions preserve them",
            loadedTestnetTwo
                && enteredLive
                && clearedOnTestnetToLive
                && liveOrderOK
                && preservedSameEnv
                && clearedOnLiveToPaper
                && loadedBeforeFailAudit
                && clearedOnAuditDowngrade
        )
    }

}

@MainActor
private func runPhase5Reg37(fixedClock: @escaping @Sendable () -> Int64) async {
    // 37. Fix W5: Out-of-order concurrent same-account refreshPositions discards stale empty snapshot & preserves maxOpenPositions/duplicatePosition
    do {
        let suiteName = "apex-phase5-reg37-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let gatedB = Phase5GatedHTTPTransport()
        let coord = TradingCoordinator(
            settings: AppSettings(defaults: defaults),
            secretStore: InMemorySecretStore(),
            binanceClient: BinanceTradingClient(transport: gatedB, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            biometric: Phase5MockBiometric(result: .success(())),
            defaults: defaults
        )
        coord.safetyConfig.maxOpenPositions = 2
        coord.saveCredentials(apiKey: "TN_K", apiSecret: "TN_S", exchange: .binance, environment: .testnet)
        _ = await coord.requestModeTransition(to: .testnetFullAuto, exchange: .binance)

        let refresh1 = Task { @MainActor in
            await coord.refreshPositions()
        }
        await gatedB.waitUntilCallCount(1)
        let refresh2 = Task { @MainActor in
            await coord.refreshPositions()
        }
        await gatedB.waitUntilCallCount(2)

        // Newer Refresh #2 resolves FIRST with 2 open positions
        gatedB.resumeLast(json: #"""
        [
          {"symbol":"BTCUSDT","positionAmt":"0.2","entryPrice":"65000","markPrice":"65500","unRealizedProfit":"100","leverage":"2","liquidationPrice":"32000"},
          {"symbol":"ETHUSDT","positionAmt":"1.0","entryPrice":"3000","markPrice":"3050","unRealizedProfit":"50","leverage":"2","liquidationPrice":"1500"}
        ]
        """#)
        await refresh2.value
        let afterNewerOK = coord.livePositions.map(\.symbol) == ["BTCUSDT", "ETHUSDT"]

        // Older Refresh #1 resolves SECOND with stale empty snapshot -> MUST be discarded!
        gatedB.resumeNext(json: "[]")
        await refresh1.value
        let afterOlderPreserved = coord.livePositions.map(\.symbol) == ["BTCUSDT", "ETHUSDT"]

        let callsBeforeGuards = gatedB.callCount
        let maxCapBlocked = await coord.executeFullAuto(
            signal: phase5MakeSignal(symbol: "SOLUSDT"),
            accountEquity: 10_000,
            disciplineStatus: .clear
        )
        coord.safetyConfig.maxOpenPositions = 5
        let dupBlocked = await coord.executeFullAuto(
            signal: phase5MakeSignal(symbol: "BTCUSDT"),
            accountEquity: 10_000,
            disciplineStatus: .clear
        )
        let zeroExtraHTTP = gatedB.callCount == callsBeforeGuards

        // Fix M compatibility: non-selected nil-env refreshPositions(exchange: .bybit, environment: nil) does NOT invalidate in-flight selected Binance refresh
        let refresh3 = Task { @MainActor in
            await coord.refreshPositions()
        }
        await gatedB.waitUntilCallCount(callsBeforeGuards + 1)
        await coord.refreshPositions(exchange: .bybit, environment: nil)
        gatedB.resumeNext(json: #"""
        [
          {"symbol":"SOLUSDT","positionAmt":"5.0","entryPrice":"150","markPrice":"155","unRealizedProfit":"25","leverage":"2","liquidationPrice":"80"}
        ]
        """#)
        await refresh3.value
        let nonSelectedDidNotDisrupt = coord.livePositions.map(\.symbol) == ["SOLUSDT"]

        check(
            "P5 REG-37 Out-of-order concurrent same-account refreshPositions discards stale empty snapshot & preserves maxOpenPositions/duplicatePosition & Fix M",
            afterNewerOK
                && afterOlderPreserved
                && maxCapBlocked == .failure(.maxOpenPositionsReached(2))
                && dupBlocked == .failure(.duplicatePosition("BTCUSDT"))
                && zeroExtraHTTP
                && nonSelectedDidNotDisrupt
        )
    }
}

@MainActor
private func runPhase5Reg38(fixedClock: @escaping @Sendable () -> Int64) async {
    // 38. Fix X1: Non-selected & mismatched-env explicit refreshPositions are 0-HTTP no-ops preserving in-flight refreshes & Full-Auto guards, while .paper explicit Testnet inspection still works
    do {
        let suiteName = "apex-phase5-reg38-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let gatedB = Phase5GatedHTTPTransport()
        let mockY = Phase5MockHTTPTransport()
        let store = InMemorySecretStore()
        let coord = TradingCoordinator(
            settings: AppSettings(defaults: defaults),
            secretStore: store,
            binanceClient: BinanceTradingClient(transport: gatedB, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: mockY, nowMs: fixedClock),
            biometric: Phase5MockBiometric(result: .success(())),
            defaults: defaults
        )
        coord.safetyConfig.maxOpenPositions = 2
        coord.saveCredentials(apiKey: "TN_K", apiSecret: "TN_S", exchange: .binance, environment: .testnet)
        coord.saveCredentials(apiKey: "LV_K", apiSecret: "LV_S", exchange: .binance, environment: .live)
        coord.saveCredentials(apiKey: "BY_TN_K", apiSecret: "BY_TN_S", exchange: .bybit, environment: .testnet)

        // Audit Binance Testnet + Live and enter .liveGuardedFullAuto
        let tnAudit = Task { @MainActor in await coord.auditPermissions(exchange: .binance, environment: .testnet, market: .futures) }
        await gatedB.waitUntilCallCount(1)
        gatedB.resumeNext(json: #"{"canTrade":true,"canWithdraw":true}"#)
        _ = await tnAudit.value

        let lvAudit = Task { @MainActor in await coord.auditPermissions(exchange: .binance, environment: .live, market: .futures) }
        await gatedB.waitUntilCallCount(2)
        gatedB.resumeNext(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
        _ = await lvAudit.value
        let enteredLive = await coord.requestModeTransition(to: .liveGuardedFullAuto, exchange: .binance) == .success(.liveGuardedFullAuto)

        // 38a. While Binance Live refresh is in-flight, explicit non-selected Bybit (success + HTTP 500) & mismatched-env Binance Testnet MUST NOT cancel it or make HTTP calls
        mockY.enqueue(json: #"{"retCode":0,"result":{"list":[{"symbol":"DOGEUSDT","side":"Buy","size":"10","avgPrice":"0.2","markPrice":"0.21","unrealisedPnl":"0.1","leverage":"2","stopLoss":"","takeProfit":"","liqPrice":"0.1"}]}}"#)
        mockY.enqueue(json: #"{"retCode":500,"retMsg":"server error"}"#, statusCode: 500)

        let liveRefresh = Task { @MainActor in await coord.refreshPositions() }
        await gatedB.waitUntilCallCount(3)
        await coord.refreshPositions(exchange: .bybit, environment: .testnet)
        await coord.refreshPositions(exchange: .bybit, environment: .testnet)
        await coord.refreshPositions(exchange: .binance, environment: .testnet)
        let zeroSpuriousDuringInFlight = (mockY.callCount == 0 && gatedB.callCount == 3)

        gatedB.resumeNext(json: #"""
        [
          {"symbol":"BTCUSDT","positionAmt":"0.2","entryPrice":"65000","markPrice":"65500","unRealizedProfit":"100","leverage":"2","liquidationPrice":"32000"},
          {"symbol":"ETHUSDT","positionAmt":"1.0","entryPrice":"3000","markPrice":"3050","unRealizedProfit":"50","leverage":"2","liquidationPrice":"1500"}
        ]
        """#)
        await liveRefresh.value
        let inFlightPreserved = coord.livePositions.map(\.symbol) == ["BTCUSDT", "ETHUSDT"]

        // 38b. Sequential non-selected Bybit Testnet & mismatched-env Binance Testnet MUST preserve Binance Live's 2 positions and Full-Auto guards
        await coord.refreshPositions(exchange: .bybit, environment: .testnet)
        await coord.refreshPositions(exchange: .binance, environment: .testnet)
        let seqPreserved = coord.livePositions.map(\.symbol) == ["BTCUSDT", "ETHUSDT"]
        let maxCapBlocked = await coord.executeFullAuto(
            signal: phase5MakeSignal(symbol: "SOLUSDT"),
            accountEquity: 10_000,
            disciplineStatus: .clear
        )
        coord.safetyConfig.maxOpenPositions = 5
        let dupBlocked = await coord.executeFullAuto(
            signal: phase5MakeSignal(symbol: "BTCUSDT"),
            accountEquity: 10_000,
            disciplineStatus: .clear
        )
        let zeroExtraHTTP = (mockY.callCount == 0 && gatedB.callCount == 3)

        // 38c. Superseded older refresh error MUST NOT overwrite newer successful refresh's lastError == nil
        let oldErrRefresh = Task { @MainActor in await coord.refreshPositions() }
        await gatedB.waitUntilCallCount(4)
        let newerOKRefresh = Task { @MainActor in await coord.refreshPositions() }
        await gatedB.waitUntilCallCount(5)
        gatedB.resumeLast(json: #"[{"symbol":"BTCUSDT","positionAmt":"0.2","entryPrice":"65000","markPrice":"65500","unRealizedProfit":"100","leverage":"2","liquidationPrice":"32000"}]"#)
        await newerOKRefresh.value
        gatedB.resumeNext(error: URLError(.timedOut))
        await oldErrRefresh.value
        let staleErrIgnored = (coord.lastError == nil && coord.livePositions.map(\.symbol) == ["BTCUSDT"])

        // 38d. Explicit refreshPositions(exchange: .binance, environment: .testnet) while in .paper on selectedExchange still works cleanly
        _ = await coord.requestModeTransition(to: .paper)
        let paperTnRefresh = Task { @MainActor in await coord.refreshPositions(exchange: .binance, environment: .testnet) }
        await gatedB.waitUntilCallCount(6)
        gatedB.resumeNext(json: #"[{"symbol":"AVAXUSDT","positionAmt":"5.0","entryPrice":"35","markPrice":"36","unRealizedProfit":"5","leverage":"2","liquidationPrice":"15"}]"#)
        await paperTnRefresh.value
        let paperInspectOK = (coord.executionMode == .paper && coord.livePositions.map(\.symbol) == ["AVAXUSDT"])

        check(
            "P5 REG-38 Scoped refreshPositions ignores non-selected/wrong-env calls (0 HTTP), preserves in-flight & Full-Auto guards, ignores stale error, & preserves .paper Testnet inspection",
            enteredLive
                && zeroSpuriousDuringInFlight
                && inFlightPreserved
                && seqPreserved
                && maxCapBlocked == .failure(.maxOpenPositionsReached(2))
                && dupBlocked == .failure(.duplicatePosition("BTCUSDT"))
                && zeroExtraHTTP
                && staleErrIgnored
                && paperInspectOK
        )
    }
}

@MainActor
private func runPhase5Reg39(fixedClock: @escaping @Sendable () -> Int64) async {
    // 39. Fix X2: refreshPositions in Live mode enforces verifyAuditedLiveCredentials pre-HTTP and post-await (Binance + Bybit)
    do {
        func makeLiveBinanceCoord() async -> (TradingCoordinator, Phase5GatedHTTPTransport, InMemorySecretStore) {
            let suiteName = "apex-phase5-reg39-b-\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suiteName)!
            let gatedB = Phase5GatedHTTPTransport()
            let store = InMemorySecretStore()
            let coord = TradingCoordinator(
                settings: AppSettings(defaults: defaults),
                secretStore: store,
                binanceClient: BinanceTradingClient(transport: gatedB, nowMs: fixedClock),
                bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
                biometric: Phase5MockBiometric(result: .success(())),
                defaults: defaults
            )
            coord.saveCredentials(apiKey: "TN_K", apiSecret: "TN_S", exchange: .binance, environment: .testnet)
            coord.saveCredentials(apiKey: "LV_K", apiSecret: "LV_S", exchange: .binance, environment: .live)
            let t1 = Task { @MainActor in await coord.auditPermissions(exchange: .binance, environment: .testnet, market: .futures) }
            await gatedB.waitUntilCallCount(1)
            gatedB.resumeNext(json: #"{"canTrade":true,"canWithdraw":true}"#)
            _ = await t1.value
            let t2 = Task { @MainActor in await coord.auditPermissions(exchange: .binance, environment: .live, market: .futures) }
            await gatedB.waitUntilCallCount(2)
            gatedB.resumeNext(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
            _ = await t2.value
            _ = await coord.requestModeTransition(to: .liveGuardedFullAuto, exchange: .binance)
            let r0 = Task { @MainActor in await coord.refreshPositions() }
            await gatedB.waitUntilCallCount(3)
            gatedB.resumeNext(json: #"""
            [
              {"symbol":"BTCUSDT","positionAmt":"0.2","entryPrice":"65000","markPrice":"65500","unRealizedProfit":"100","leverage":"2","liquidationPrice":"32000"},
              {"symbol":"ETHUSDT","positionAmt":"1.0","entryPrice":"3000","markPrice":"3050","unRealizedProfit":"50","leverage":"2","liquidationPrice":"1500"}
            ]
            """#)
            await r0.value
            return (coord, gatedB, store)
        }

        // 39a. Binance Live key swap -> default refreshPositions() makes 0 HTTP, evicts audit, clears livePositions, downgrades to .paper
        let (cLiveDef, bLiveDef, sLiveDef) = await makeLiveBinanceCoord()
        _ = sLiveDef.set("ROGUE_LIVE_K", for: Keychain.Account.tradingAPIKey(exchange: .binance, environment: .live))
        await cLiveDef.refreshPositions()
        let binanceLiveDefBlocked = (bLiveDef.callCount == 3
            && cLiveDef.executionMode == .paper
            && cLiveDef.livePositions.isEmpty
            && cLiveDef.permissionReport(exchange: .binance, environment: .live) == nil)

        // 39b. Binance Live key swap -> explicit refreshPositions(exchange: .binance, environment: .live) makes 0 HTTP & fails closed
        let (cLiveExp, bLiveExp, sLiveExp) = await makeLiveBinanceCoord()
        _ = sLiveExp.set("ROGUE_LIVE_K2", for: Keychain.Account.tradingAPIKey(exchange: .binance, environment: .live))
        await cLiveExp.refreshPositions(exchange: .binance, environment: .live)
        let binanceLiveExpBlocked = (bLiveExp.callCount == 3
            && cLiveExp.executionMode == .paper
            && cLiveExp.livePositions.isEmpty
            && cLiveExp.permissionReport(exchange: .binance, environment: .live) == nil)

        // 39c. Binance Testnet key swap & testnetValidated=false -> 0 HTTP & fails closed
        let (cTnSwap, bTnSwap, sTnSwap) = await makeLiveBinanceCoord()
        _ = sTnSwap.set("ROGUE_TN_K", for: Keychain.Account.tradingAPIKey(exchange: .binance, environment: .testnet))
        await cTnSwap.refreshPositions()
        let binanceTnSwapBlocked = (bTnSwap.callCount == 3
            && cTnSwap.executionMode == .paper
            && !cTnSwap.testnetValidated
            && cTnSwap.livePositions.isEmpty
            && cTnSwap.permissionReport(exchange: .binance, environment: .testnet) == nil)

        let (cTnFlag, bTnFlag, _) = await makeLiveBinanceCoord()
        cTnFlag.safetyController.testnetValidated = false
        await cTnFlag.refreshPositions()
        let binanceTnFlagBlocked = (bTnFlag.callCount == 3
            && cTnFlag.executionMode == .paper
            && cTnFlag.livePositions.isEmpty)

        // 39d. Bybit Live key swap -> 0 HTTP, evicts audit, clears livePositions, downgrades to .paper
        let suiteY = "apex-phase5-reg39-y-\(UUID().uuidString)"
        let defaultsY = UserDefaults(suiteName: suiteY)!
        let mockY = Phase5MockHTTPTransport()
        mockY.enqueue(json: #"{"retCode":0,"result":{"readOnly":0,"permissions":{"Spot":["SpotTrade"],"ContractTrade":["Order"]}}}"#)
        mockY.enqueue(json: #"{"retCode":0,"result":{"readOnly":0,"permissions":{"Spot":["SpotTrade"],"ContractTrade":["Order"]}}}"#)
        mockY.enqueue(json: #"{"retCode":0,"result":{"list":[{"symbol":"BTCUSDT","side":"Buy","size":"0.2","avgPrice":"65000","markPrice":"65500","unrealisedPnl":"100","leverage":"2","stopLoss":"64000","takeProfit":"67000","liqPrice":"32000"}]}}"#)
        let storeY = InMemorySecretStore()
        let coordY = TradingCoordinator(
            settings: AppSettings(defaults: defaultsY),
            secretStore: storeY,
            binanceClient: BinanceTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: mockY, nowMs: fixedClock),
            biometric: Phase5MockBiometric(result: .success(())),
            defaults: defaultsY
        )
        coordY.selectedExchange = .bybit
        coordY.saveCredentials(apiKey: "BY_TN_K", apiSecret: "BY_TN_S", exchange: .bybit, environment: .testnet)
        coordY.saveCredentials(apiKey: "BY_LV_K", apiSecret: "BY_LV_S", exchange: .bybit, environment: .live)
        _ = await coordY.auditPermissions(exchange: .bybit, environment: .testnet)
        _ = await coordY.auditPermissions(exchange: .bybit, environment: .live)
        _ = await coordY.requestModeTransition(to: .liveGuardedFullAuto, exchange: .bybit)
        await coordY.refreshPositions()
        let yCallsBeforeSwap = mockY.callCount
        _ = storeY.set("ROGUE_BYBIT_LIVE_K", for: Keychain.Account.tradingAPIKey(exchange: .bybit, environment: .live))
        await coordY.refreshPositions()
        let bybitLiveSwapBlocked = (mockY.callCount == yCallsBeforeSwap
            && coordY.executionMode == .paper
            && coordY.livePositions.isEmpty
            && coordY.permissionReport(exchange: .bybit, environment: .live) == nil)

        // 39e. Mid-HTTP Testnet invalidation during in-flight Live refreshPositions discards snapshot & downgrades to .paper
        let (cMid, bMid, sMid) = await makeLiveBinanceCoord()
        let midRefresh = Task { @MainActor in await cMid.refreshPositions() }
        await bMid.waitUntilCallCount(4)
        _ = sMid.set("ROGUE_MID_TN_K", for: Keychain.Account.tradingAPIKey(exchange: .binance, environment: .testnet))
        bMid.resumeNext(json: #"[{"symbol":"STALE_LIVE_USDT","positionAmt":"1.0","entryPrice":"100","markPrice":"101","unRealizedProfit":"1","leverage":"2","liquidationPrice":"50"}]"#)
        await midRefresh.value
        let midHttpBlocked = (cMid.executionMode == .paper
            && cMid.livePositions.isEmpty
            && !cMid.testnetValidated
            && cMid.permissionReport(exchange: .binance, environment: .testnet) == nil)

        check(
            "P5 REG-39 Live refreshPositions enforces verifyAuditedLiveCredentials pre-HTTP (default+explicit, Binance+Bybit, Live/Testnet swap & flag) and post-await mid-HTTP invalidation",
            binanceLiveDefBlocked
                && binanceLiveExpBlocked
                && binanceTnSwapBlocked
                && binanceTnFlagBlocked
                && bybitLiveSwapBlocked
                && midHttpBlocked
        )
    }
}

@MainActor
private func runPhase5Reg40(fixedClock: @escaping @Sendable () -> Int64) async {
    // 40. Fix X3 + Polish: Mid-Face-ID Live swap fails closed with tamper-latch across overlapping calls & stale auditPermissions preserves newer lastError == nil
    do {
        func makeSemiAutoIntent() -> OrderIntent {
            OrderIntent(
                symbol: "BTCUSDT",
                market: .futures,
                side: .long,
                quantity: 0.1,
                entryPrice: 65_000,
                stopLoss: 64_000,
                tp1: 67_000,
                tp2: 69_000,
                tp3: 71_000,
                leverage: 2
            )
        }

        // 40a. W3.5a: Mid-Face-ID direct Live swap in .liveSemiAuto evicts Live report, clears livePositions, downgrades to .paper -> subsequent refreshPositions makes 0 HTTP
        let suiteA = "apex-phase5-reg40a-\(UUID().uuidString)"
        let defaultsA = UserDefaults(suiteName: suiteA)!
        let transportA = Phase5MockHTTPTransport()
        transportA.enqueue(json: #"{"canTrade":true,"canWithdraw":true}"#)
        transportA.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
        transportA.enqueue(json: #"[{"symbol":"BTCUSDT","positionAmt":"0.2","entryPrice":"65000","markPrice":"65500","unRealizedProfit":"100","leverage":"2","liquidationPrice":"32000"}]"#)
        let bioA = Phase5MultiGatedBiometric()
        let storeA = InMemorySecretStore()
        let coordA = TradingCoordinator(
            settings: AppSettings(defaults: defaultsA),
            secretStore: storeA,
            binanceClient: BinanceTradingClient(transport: transportA, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            biometric: bioA,
            defaults: defaultsA
        )
        coordA.saveCredentials(apiKey: "TN_K", apiSecret: "TN_S", exchange: .binance, environment: .testnet)
        coordA.saveCredentials(apiKey: "LV_K", apiSecret: "LV_S", exchange: .binance, environment: .live)
        _ = await coordA.auditPermissions(exchange: .binance, environment: .testnet, market: .futures)
        _ = await coordA.auditPermissions(exchange: .binance, environment: .live, market: .futures)
        let transTaskA = Task { @MainActor in await coordA.requestModeTransition(to: .liveSemiAuto, exchange: .binance) }
        await bioA.waitUntilCallCount(1)
        bioA.resumeNext(with: .success(()))
        _ = await transTaskA.value
        await coordA.refreshPositions()
        let callsBeforeSwapA = transportA.callCount

        let execTaskA = Task { @MainActor in await coordA.executeSemiAuto(intent: makeSemiAutoIntent()) }
        await bioA.waitUntilCallCount(2)
        _ = storeA.set("ROGUE_LIVE_KEY", for: Keychain.Account.tradingAPIKey(exchange: .binance, environment: .live))
        bioA.resumeNext(with: .success(()))
        let resA = await execTaskA.value
        await coordA.refreshPositions()
        let w35aClosed = (resA == .failure(.missingCredentials)
            && transportA.callCount == callsBeforeSwapA
            && coordA.executionMode == .paper
            && coordA.safetyController.mode == .paper
            && coordA.permissionReport(exchange: .binance, environment: .live) == nil
            && coordA.livePositions.isEmpty)

        // 40b. X3: Overlapping executeSemiAuto calls + transient Live key tamper/restore -> BOTH calls fail closed with 0 HTTP orders!
        let suiteB = "apex-phase5-reg40b-\(UUID().uuidString)"
        let defaultsB = UserDefaults(suiteName: suiteB)!
        let transportB = Phase5MockHTTPTransport()
        transportB.enqueue(json: #"{"canTrade":true,"canWithdraw":true}"#)
        transportB.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
        let bioB = Phase5MultiGatedBiometric()
        let storeB = InMemorySecretStore()
        let coordB = TradingCoordinator(
            settings: AppSettings(defaults: defaultsB),
            secretStore: storeB,
            binanceClient: BinanceTradingClient(transport: transportB, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            biometric: bioB,
            defaults: defaultsB
        )
        coordB.saveCredentials(apiKey: "TN_K", apiSecret: "TN_S", exchange: .binance, environment: .testnet)
        coordB.saveCredentials(apiKey: "LV_K", apiSecret: "LV_S", exchange: .binance, environment: .live)
        _ = await coordB.auditPermissions(exchange: .binance, environment: .testnet, market: .futures)
        _ = await coordB.auditPermissions(exchange: .binance, environment: .live, market: .futures)
        let transTaskB = Task { @MainActor in await coordB.requestModeTransition(to: .liveSemiAuto, exchange: .binance) }
        await bioB.waitUntilCallCount(1)
        bioB.resumeNext(with: .success(()))
        _ = await transTaskB.value
        let callsBeforeOverlap = transportB.callCount

        let call1 = Task { @MainActor in await coordB.executeSemiAuto(intent: makeSemiAutoIntent()) }
        await bioB.waitUntilCallCount(2)
        let call2 = Task { @MainActor in await coordB.executeSemiAuto(intent: makeSemiAutoIntent()) }
        await bioB.waitUntilCallCount(3)
        _ = storeB.set("TAMPERED_LIVE_K", for: Keychain.Account.tradingAPIKey(exchange: .binance, environment: .live))
        bioB.resumeNext(with: .success(()))
        let res1 = await call1.value
        // Restore original Live key before call2 finishes Face ID!
        _ = storeB.set("LV_K", for: Keychain.Account.tradingAPIKey(exchange: .binance, environment: .live))
        bioB.resumeNext(with: .success(()))
        let res2 = await call2.value
        let x3Closed = (res1 == .failure(.missingCredentials)
            && res2 == .failure(.missingCredentials)
            && transportB.callCount == callsBeforeOverlap
            && coordB.executionMode == .paper
            && coordB.permissionReport(exchange: .binance, environment: .live) == nil)

        // 40c. Polish: Stale superseded auditPermissions (both passing-discarded and failing-withdrawals) MUST NOT overwrite lastError after newer audit succeeded
        let suiteC = "apex-phase5-reg40c-\(UUID().uuidString)"
        let defaultsC = UserDefaults(suiteName: suiteC)!
        let gatedC = Phase5GatedHTTPTransport()
        let coordC = TradingCoordinator(
            settings: AppSettings(defaults: defaultsC),
            secretStore: InMemorySecretStore(),
            binanceClient: BinanceTradingClient(transport: gatedC, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            biometric: Phase5MockBiometric(result: .success(())),
            defaults: defaultsC
        )
        coordC.saveCredentials(apiKey: "LV_K", apiSecret: "LV_S", exchange: .binance, environment: .live)
        let a1 = Task { @MainActor in await coordC.auditPermissions(exchange: .binance, environment: .live, market: .futures) }
        await gatedC.waitUntilCallCount(1)
        let a2 = Task { @MainActor in await coordC.auditPermissions(exchange: .binance, environment: .live, market: .futures) }
        await gatedC.waitUntilCallCount(2)
        gatedC.resumeLast(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
        let a2Res = await a2.value
        let errAfterNewerOK = coordC.lastError == nil
        gatedC.resumeNext(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
        let a1Res = await a1.value
        let errStillNilAfterStalePass = coordC.lastError == nil

        let a3 = Task { @MainActor in await coordC.auditPermissions(exchange: .binance, environment: .live, market: .futures) }
        await gatedC.waitUntilCallCount(3)
        let a4 = Task { @MainActor in await coordC.auditPermissions(exchange: .binance, environment: .live, market: .futures) }
        await gatedC.waitUntilCallCount(4)
        gatedC.resumeLast(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
        let a4Res = await a4.value
        gatedC.resumeNext(json: #"{"enableWithdrawals":true,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
        let a3Res = await a3.value
        let staleAuditLastErrorClean = (try? a2Res.get().passedSafetyCheck) == true
            && a1Res == .failure(.missingCredentials)
            && errAfterNewerOK
            && errStillNilAfterStalePass
            && (try? a4Res.get().passedSafetyCheck) == true
            && a3Res == .failure(.withdrawalsEnabledRejected)
            && coordC.lastError == nil

        check(
            "P5 REG-40 Mid-Face-ID Live swap fails closed with tamper-latch across overlapping calls (0 HTTP) & superseded auditPermissions preserves lastError == nil",
            w35aClosed && x3Closed && staleAuditLastErrorClean
        )
    }
}

@MainActor
private func runPhase5Reg41(fixedClock: @escaping @Sendable () -> Int64) async {
    // 41. Fixes Y1-Y2 + Polish: Fix X3 tamper-latch immune to unrelated credentialsVersion bumps (Semi-Auto & Full-Auto), preserves Account A->B rotation, requestModeTransition biometric redaction, & .paper refresh error guard
    do {
        let liveKeyAccount = Keychain.Account.tradingAPIKey(exchange: .binance, environment: .live)

        // 41a. chal1 Finding 1: executeSemiAuto + settings.bumpCredentialsVersion() + one-shot transient out-of-band Live key swap+restore -> Call 1 fails closed & Call 2 blocked with 0 Live HTTP orders
        let suiteA = "apex-phase5-reg41a-\(UUID().uuidString)"
        let defaultsA = UserDefaults(suiteName: suiteA)!
        let settingsA = AppSettings(defaults: defaultsA)
        let storeA = Phase5TransientSecretStore()
        let transportA = Phase5MockHTTPTransport()
        transportA.enqueue(json: #"{"canTrade":true,"canWithdraw":true}"#)
        transportA.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
        transportA.enqueue(json: #"[{"symbol":"BTCUSDT","positionAmt":"0.2","entryPrice":"65000","markPrice":"65500","unRealizedProfit":"100","leverage":"2","liquidationPrice":"32000"}]"#)
        // Enqueue full Live order sequence so any bypass would visibly execute HTTP orders
        transportA.enqueue(json: #"{"leverage":3}"#)
        transportA.enqueue(json: #"{"orderId":4101,"executedQty":"0.1","avgPrice":"65000"}"#)
        transportA.enqueue(json: #"{"algoId":4102}"#)
        transportA.enqueue(json: #"{"algoId":4103}"#)
        let bioA = Phase5MultiGatedBiometric()
        let coordA = TradingCoordinator(
            settings: settingsA,
            secretStore: storeA,
            binanceClient: BinanceTradingClient(transport: transportA, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            biometric: bioA,
            defaults: defaultsA
        )
        coordA.saveCredentials(apiKey: "TN_K", apiSecret: "TN_S", exchange: .binance, environment: .testnet)
        coordA.saveCredentials(apiKey: "LV_K", apiSecret: "LV_S", exchange: .binance, environment: .live)
        _ = await coordA.auditPermissions(exchange: .binance, environment: .testnet, market: .futures)
        _ = await coordA.auditPermissions(exchange: .binance, environment: .live, market: .futures)
        let enterA = Task { @MainActor in await coordA.requestModeTransition(to: .liveSemiAuto, exchange: .binance) }
        await bioA.waitUntilCallCount(1)
        bioA.resumeNext(with: .success(()))
        let enteredLiveSemiA = await enterA.value == .success(.liveSemiAuto)
        await coordA.refreshPositions()
        let loadedPosA = coordA.livePositions.map(\.symbol) == ["BTCUSDT"]
        let callsBeforeOverlapA = transportA.callCount

        let call1 = Task { @MainActor in await coordA.executeSemiAuto(intent: phase5ValidIntent()) }
        await bioA.waitUntilCallCount(2)
        // Unrelated AI/Telegram key save bumps credentialsVersion without touching exchange credentials or securityGeneration
        settingsA.bumpCredentialsVersion()
        let call2 = Task { @MainActor in await coordA.executeSemiAuto(intent: phase5ValidIntent()) }
        await bioA.waitUntilCallCount(3)

        // One-shot transient swap+restore fires on Call 1's OrderExecutor post-auth read and restores LV_K before TradingCoordinator catch
        storeA.armOneShotRead(account: liveKeyAccount, afterSkipping: 0, returning: "TAMPERED_LIVE_K")
        bioA.resumeNext(with: .success(()))
        let res1 = await call1.value
        let afterCall1Closed = (res1 == .failure(.missingCredentials)
            && coordA.executionMode == .paper
            && coordA.safetyController.mode == .paper
            && coordA.permissionReport(exchange: .binance, environment: .live) == nil
            && coordA.livePositions.isEmpty)

        bioA.resumeNext(with: .success(()))
        let res2 = await call2.value
        let finding1Closed = (enteredLiveSemiA
            && loadedPosA
            && afterCall1Closed
            && res2 == .failure(.missingCredentials)
            && transportA.callCount == callsBeforeOverlapA
            && coordA.executionMode == .paper
            && coordA.permissionReport(exchange: .binance, environment: .live) == nil
            && coordA.livePositions.isEmpty)

        // 41b-1. executeFullAuto parity: settings.bumpCredentialsVersion() + one-shot transient tamper -> 0 HTTP, .paper, report evicted, livePositions cleared
        let suiteB = "apex-phase5-reg41b-\(UUID().uuidString)"
        let defaultsB = UserDefaults(suiteName: suiteB)!
        let settingsB = AppSettings(defaults: defaultsB)
        let storeB = Phase5TransientSecretStore()
        let transportB = Phase5MockHTTPTransport()
        transportB.enqueue(json: #"{"canTrade":true,"canWithdraw":true}"#)
        transportB.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
        transportB.enqueue(json: #"[{"symbol":"BTCUSDT","positionAmt":"0.2","entryPrice":"65000","markPrice":"65500","unRealizedProfit":"100","leverage":"2","liquidationPrice":"32000"}]"#)
        transportB.enqueue(json: #"{"leverage":2}"#)
        transportB.enqueue(json: #"{"orderId":4111,"executedQty":"0.1","avgPrice":"3000"}"#)
        transportB.enqueue(json: #"{"algoId":4112}"#)
        transportB.enqueue(json: #"{"algoId":4113}"#)
        transportB.enqueue(json: #"{"algoId":4114}"#)
        transportB.enqueue(json: #"{"algoId":4115}"#)
        let coordB = TradingCoordinator(
            settings: settingsB,
            secretStore: storeB,
            binanceClient: BinanceTradingClient(transport: transportB, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            biometric: Phase5MockBiometric(result: .success(())),
            defaults: defaultsB
        )
        coordB.saveCredentials(apiKey: "TN_K", apiSecret: "TN_S", exchange: .binance, environment: .testnet)
        coordB.saveCredentials(apiKey: "LV_K", apiSecret: "LV_S", exchange: .binance, environment: .live)
        _ = await coordB.auditPermissions(exchange: .binance, environment: .testnet, market: .futures)
        _ = await coordB.auditPermissions(exchange: .binance, environment: .live, market: .futures)
        let enteredFullB = await coordB.requestModeTransition(to: .liveGuardedFullAuto, exchange: .binance) == .success(.liveGuardedFullAuto)
        await coordB.refreshPositions()
        let callsBeforeFullB = transportB.callCount
        let credsVersionBeforeFullB = settingsB.credentialsVersion

        // Skip read #0 (TradingCoordinator.verifyAuditedLiveCredentials pre-flight), fail read #1 (OrderExecutor.loadCredentials), restore LV_K for catch
        storeB.armOneShotRead(account: liveKeyAccount, afterSkipping: 1, returning: nil)
        let fullTask = Task { @MainActor in
            await coordB.executeFullAuto(
                signal: phase5MakeSignal(symbol: "ETHUSDT", entry: 3_000, stopLoss: 2_900, tp1: 3_200, tp2: 3_300, tp3: 3_400),
                accountEquity: 10_000,
                disciplineStatus: .clear
            )
        }
        let bumpTask = Task { @MainActor in
            settingsB.bumpCredentialsVersion()
        }
        await bumpTask.value
        let fullRes = await fullTask.value
        let fullAutoParityOK = (enteredFullB
            && settingsB.credentialsVersion == credsVersionBeforeFullB + 1
            && fullRes == .failure(.missingCredentials)
            && transportB.callCount == callsBeforeFullB
            && coordB.executionMode == .paper
            && coordB.safetyController.mode == .paper
            && coordB.permissionReport(exchange: .binance, environment: .live) == nil
            && coordB.livePositions.isEmpty)

        // 41b-2. Legitimate Account A -> Account B rotation preserves Account B's active .liveSemiAuto session when stale Account A resumes
        let suiteR = "apex-phase5-reg41r-\(UUID().uuidString)"
        let defaultsR = UserDefaults(suiteName: suiteR)!
        let transportR = Phase5MockHTTPTransport()
        transportR.enqueue(json: #"{"canTrade":true,"canWithdraw":true}"#)
        transportR.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
        transportR.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
        transportR.enqueue(json: #"[{"symbol":"ETHUSDT","positionAmt":"1.0","entryPrice":"3000","markPrice":"3050","unRealizedProfit":"50","leverage":"2","liquidationPrice":"1500"}]"#)
        let bioR = Phase5MultiGatedBiometric()
        let coordR = TradingCoordinator(
            settings: AppSettings(defaults: defaultsR),
            secretStore: InMemorySecretStore(),
            binanceClient: BinanceTradingClient(transport: transportR, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            biometric: bioR,
            defaults: defaultsR
        )
        coordR.saveCredentials(apiKey: "TN_K", apiSecret: "TN_S", exchange: .binance, environment: .testnet)
        coordR.saveCredentials(apiKey: "LV_K_A", apiSecret: "LV_S_A", exchange: .binance, environment: .live)
        _ = await coordR.auditPermissions(exchange: .binance, environment: .testnet, market: .futures)
        _ = await coordR.auditPermissions(exchange: .binance, environment: .live, market: .futures)
        let enterA2 = Task { @MainActor in await coordR.requestModeTransition(to: .liveSemiAuto, exchange: .binance) }
        await bioR.waitUntilCallCount(1)
        bioR.resumeNext(with: .success(()))
        _ = await enterA2.value

        let staleCallA = Task { @MainActor in await coordR.executeSemiAuto(intent: phase5ValidIntent()) }
        await bioR.waitUntilCallCount(2)

        // Legitimate rotation to Account B (bumps securityGeneration via saveCredentials & requestModeTransition)
        coordR.saveCredentials(apiKey: "LV_K_B", apiSecret: "LV_S_B", exchange: .binance, environment: .live)
        _ = await coordR.auditPermissions(exchange: .binance, environment: .live, market: .futures)
        let enterB = Task { @MainActor in await coordR.requestModeTransition(to: .liveSemiAuto, exchange: .binance) }
        await bioR.waitUntilCallCount(3)
        bioR.resumeLast(with: .success(()))
        let enteredAccountB = await enterB.value == .success(.liveSemiAuto)
        await coordR.refreshPositions()
        let callsBeforeStaleResume = transportR.callCount

        bioR.resumeNext(with: .success(()))
        let staleResA = await staleCallA.value
        let rotationPreservedOK = (enteredAccountB
            && staleResA == .failure(.missingCredentials)
            && transportR.callCount == callsBeforeStaleResume
            && coordR.executionMode == .liveSemiAuto
            && coordR.safetyController.mode == .liveSemiAuto
            && coordR.permissionReport(exchange: .binance, environment: .live)?.passedSafetyCheck == true
            && coordR.livePositions.map(\.symbol) == ["ETHUSDT"])

        // 41c. chal1 Finding 2: requestModeTransition biometric failure redacts raw & mixed-case RFC-3986 encoded pre/post-await Live & Testnet secrets
        let suiteBio = "apex-phase5-reg41c-\(UUID().uuidString)"
        let defaultsBio = UserDefaults(suiteName: suiteBio)!
        let transportBio = Phase5MockHTTPTransport()
        transportBio.enqueue(json: #"{"canTrade":true,"canWithdraw":true}"#)
        transportBio.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
        let gatedBio = Phase5GatedBiometric()
        let coordBio = TradingCoordinator(
            settings: AppSettings(defaults: defaultsBio),
            secretStore: InMemorySecretStore(),
            binanceClient: BinanceTradingClient(transport: transportBio, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            biometric: gatedBio,
            defaults: defaultsBio
        )
        let liveSecret = "LIVE_BIO+SEC/41=Z"
        let newLiveSecret = "NEW_BIO+SEC/41=W"
        let testnetSecret = "TN_BIO+SEC/41=Y"
        let encodedLive = TradingFormatting.rfc3986QueryValue(liveSecret)
            .replacingOccurrences(of: "%2B", with: "%2b")
            .replacingOccurrences(of: "%3D", with: "%3d")
        let encodedTestnet = TradingFormatting.rfc3986QueryValue(testnetSecret)
            .replacingOccurrences(of: "%2B", with: "%2b")
            .replacingOccurrences(of: "%3D", with: "%3d")
        coordBio.saveCredentials(apiKey: "TN_K", apiSecret: testnetSecret, exchange: .binance, environment: .testnet)
        coordBio.saveCredentials(apiKey: "LV_K", apiSecret: liveSecret, exchange: .binance, environment: .live)
        _ = await coordBio.auditPermissions(exchange: .binance, environment: .testnet, market: .futures)
        _ = await coordBio.auditPermissions(exchange: .binance, environment: .live, market: .futures)

        let transBioTask = Task { @MainActor in await coordBio.requestModeTransition(to: .liveSemiAuto, exchange: .binance) }
        await gatedBio.waitUntilEntered()
        // Rotate Live secret mid-Face-ID to verify both pre-await and post-await secrets are redacted
        coordBio.saveCredentials(apiKey: "LV_K2", apiSecret: newLiveSecret, exchange: .binance, environment: .live)
        gatedBio.resume(with: .failure(.biometricFailed("Bio leak=\(liveSecret) enc=\(encodedLive) new=\(newLiveSecret) tn=\(encodedTestnet)")))
        let bioRes = await transBioTask.value

        var bioRedactionOK = (coordBio.executionMode == .paper)
        if case .failure(let err) = bioRes, case .biometricFailed(let reason) = err {
            let lastErrText = coordBio.lastError ?? ""
            let forbidden = [liveSecret, encodedLive, newLiveSecret, testnetSecret, encodedTestnet, "LIVE_BIO", "NEW_BIO", "TN_BIO"]
            for surface in [reason, err.localizedDescription, lastErrText] {
                if !surface.contains("[REDACTED]") {
                    bioRedactionOK = false
                }
                for needle in forbidden where surface.contains(needle) {
                    bioRedactionOK = false
                }
            }
        } else {
            bioRedactionOK = false
        }

        // 41d. Cosmetic polish: .paper explicit Testnet refresh error after mid-HTTP saveCredentials (empty livePositions) does not overwrite lastError
        let suiteP = "apex-phase5-reg41d-\(UUID().uuidString)"
        let defaultsP = UserDefaults(suiteName: suiteP)!
        let gatedP = Phase5GatedHTTPTransport()
        let coordP = TradingCoordinator(
            settings: AppSettings(defaults: defaultsP),
            secretStore: InMemorySecretStore(),
            binanceClient: BinanceTradingClient(transport: gatedP, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            biometric: Phase5MockBiometric(result: .success(())),
            defaults: defaultsP
        )
        coordP.saveCredentials(apiKey: "TN_K_1", apiSecret: "TN_S_1", exchange: .binance, environment: .testnet)
        let stalePaperRefresh = Task { @MainActor in
            await coordP.refreshPositions(exchange: .binance, environment: .testnet)
        }
        await gatedP.waitUntilCallCount(1)
        coordP.saveCredentials(apiKey: "TN_K_2", apiSecret: "TN_S_2", exchange: .binance, environment: .testnet)
        gatedP.resumeNext(json: #"{"code":-1000,"msg":"stale testnet 500"}"#, statusCode: 500)
        await stalePaperRefresh.value
        let stalePaperErrIgnored = (coordP.executionMode == .paper
            && coordP.livePositions.isEmpty
            && coordP.lastError == nil)

        // Positive control: current non-superseded .paper explicit Testnet refresh HTTP 500 still reports lastError
        let currentPaperRefresh = Task { @MainActor in
            await coordP.refreshPositions(exchange: .binance, environment: .testnet)
        }
        await gatedP.waitUntilCallCount(2)
        gatedP.resumeNext(json: #"{"code":-1000,"msg":"current testnet 500"}"#, statusCode: 500)
        await currentPaperRefresh.value
        let currentPaperErrSurfaced = (coordP.lastError?.contains("current testnet 500") == true)

        check(
            "P5 REG-41 Fix X3 tamper-latch resists unrelated credentialsVersion bump (Semi-Auto & Full-Auto), preserves Account A->B rotation, redacts transition biometric leaks, & guards .paper refresh lastError",
            finding1Closed
                && fullAutoParityOK
                && rotationPreservedOK
                && bioRedactionOK
                && stalePaperErrIgnored
                && currentPaperErrSurfaced
        )
    }
}

@MainActor
private func runPhase5Reg42(fixedClock: @escaping @Sendable () -> Int64) async {
    // 42. Fix Z1: End-to-end expectedCredentialFingerprint binding across Coordinator -> OrderExecutor (Full-Auto & Semi-Auto, Binance & Bybit) & single-read Live refreshPositions, plus direct OrderExecutor biometric redaction parity
    do {
        // 42a. TradingValidation.credentialFingerprint produces 64-char lowercase hex and is length-prefixed against boundary collisions
        let fp1 = TradingValidation.credentialFingerprint(key: "a\0b", secret: "c")
        let fp2 = TradingValidation.credentialFingerprint(key: "a", secret: "b\0c")
        let fpHexChars = CharacterSet(charactersIn: "0123456789abcdef")
        let fingerprintHelperOK = (fp1.count == 64
            && fp2.count == 64
            && fp1 != fp2
            && fp1.unicodeScalars.allSatisfy { fpHexChars.contains($0) })

        // 42b. executeFullAuto (Binance & Bybit): BOTH permanent AND transient out-of-band swap to ROGUE_WITHDRAWAL_KEY after verifyAuditedLiveCredentials -> 0 Live HTTP orders, .missingCredentials, .paper, report evicted, livePositions cleared
        var fullAutoBoundOK = true
        for exchange in [TradingExchange.binance, TradingExchange.bybit] {
            for isPermanent in [true, false] {
                let suite = "apex-phase5-reg42b-\(exchange.rawValue)-\(isPermanent)-\(UUID().uuidString)"
                let defaults = UserDefaults(suiteName: suite)!
                let store = Phase5TransientSecretStore()
                let bTransport = Phase5MockHTTPTransport()
                let yTransport = Phase5MockHTTPTransport()
                let activeTransport = (exchange == .binance) ? bTransport : yTransport

                if exchange == .binance {
                    bTransport.enqueue(json: #"{"canTrade":true,"canWithdraw":true}"#)
                    bTransport.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
                    bTransport.enqueue(json: #"[{"symbol":"BTCUSDT","positionAmt":"0.2","entryPrice":"65000","markPrice":"65500","unRealizedProfit":"100","leverage":"2","liquidationPrice":"32000"}]"#)
                    bTransport.enqueue(json: #"{"leverage":2}"#)
                    bTransport.enqueue(json: #"{"orderId":4201,"executedQty":"0.1","avgPrice":"3000"}"#)
                    bTransport.enqueue(json: #"{"algoId":4202}"#)
                    bTransport.enqueue(json: #"{"algoId":4203}"#)
                } else {
                    yTransport.enqueue(json: #"{"retCode":0,"result":{"readOnly":0,"permissions":{"Spot":["SpotTrade"],"ContractTrade":["Order"],"Wallet":[]}}}"#)
                    yTransport.enqueue(json: #"{"retCode":0,"result":{"readOnly":0,"permissions":{"Spot":["SpotTrade"],"ContractTrade":["Order"],"Wallet":[]}}}"#)
                    yTransport.enqueue(json: #"{"retCode":0,"result":{"list":[{"symbol":"BTCUSDT","side":"Buy","size":"0.2","avgPrice":"65000","markPrice":"65500","unrealisedPnl":"100","leverage":"2","stopLoss":"64000","takeProfit":"67000","liqPrice":"32000"}]}}"#)
                    yTransport.enqueue(json: #"{"retCode":0,"result":{}}"#)
                    yTransport.enqueue(json: #"{"retCode":0,"result":{"orderId":"byb-4201"}}"#)
                }

                let coord = TradingCoordinator(
                    settings: AppSettings(defaults: defaults),
                    secretStore: store,
                    binanceClient: BinanceTradingClient(transport: bTransport, nowMs: fixedClock),
                    bybitClient: BybitTradingClient(transport: yTransport, nowMs: fixedClock),
                    biometric: Phase5MockBiometric(result: .success(())),
                    defaults: defaults
                )
                coord.selectedExchange = exchange
                coord.saveCredentials(apiKey: "TN_K", apiSecret: "TN_S", exchange: exchange, environment: .testnet)
                coord.saveCredentials(apiKey: "LV_K", apiSecret: "LV_S", exchange: exchange, environment: .live)
                _ = await coord.auditPermissions(exchange: exchange, environment: .testnet, market: .futures)
                _ = await coord.auditPermissions(exchange: exchange, environment: .live, market: .futures)
                let entered = await coord.requestModeTransition(to: .liveGuardedFullAuto, exchange: exchange) == .success(.liveGuardedFullAuto)
                await coord.refreshPositions()
                let callsBefore = activeTransport.callCount

                let liveKeyAcc = Keychain.Account.tradingAPIKey(exchange: exchange, environment: .live)
                let liveSecAcc = Keychain.Account.tradingAPISecret(exchange: exchange, environment: .live)
                if isPermanent {
                    store.armPersistentSwapOnRead(
                        watchAccount: liveKeyAcc,
                        afterSkipping: 1,
                        mutations: [
                            liveKeyAcc: "ROGUE_WITHDRAWAL_KEY",
                            liveSecAcc: "ROGUE_WITHDRAWAL_SECRET"
                        ]
                    )
                } else {
                    store.armOneShotRead(account: liveKeyAcc, afterSkipping: 1, returning: "ROGUE_WITHDRAWAL_KEY")
                }

                let res = await coord.executeFullAuto(
                    signal: phase5MakeSignal(symbol: "ETHUSDT", entry: 3_000, stopLoss: 2_900, tp1: 3_200, tp2: 3_300, tp3: 3_400),
                    accountEquity: 10_000,
                    disciplineStatus: .clear
                )
                let permanentVerified = !isPermanent || store.get(liveKeyAcc) == "ROGUE_WITHDRAWAL_KEY"
                if !entered
                    || res != .failure(.missingCredentials)
                    || activeTransport.callCount != callsBefore
                    || coord.executionMode != .paper
                    || coord.safetyController.mode != .paper
                    || coord.permissionReport(exchange: exchange, environment: .live) != nil
                    || !coord.livePositions.isEmpty
                    || coord.auditLog.last?.action != "fullAuto.credentialsChanged"
                    || !permanentVerified {
                    fullAutoBoundOK = false
                }
            }
        }

        // 42c. executeSemiAuto (Binance): pre-Face-ID permanent & transient rogue swap -> 0 Face ID & 0 HTTP, plus post-Face-ID transient rogue swap -> 0 HTTP
        var semiAutoBoundOK = true
        for modeCase in 0..<3 {
            let suite = "apex-phase5-reg42c-\(modeCase)-\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            let store = Phase5TransientSecretStore()
            let transport = Phase5MockHTTPTransport()
            transport.enqueue(json: #"{"canTrade":true,"canWithdraw":true}"#)
            transport.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
            transport.enqueue(json: #"[{"symbol":"BTCUSDT","positionAmt":"0.2","entryPrice":"65000","markPrice":"65500","unRealizedProfit":"100","leverage":"2","liquidationPrice":"32000"}]"#)
            transport.enqueue(json: #"{"leverage":3}"#)
            transport.enqueue(json: #"{"orderId":4211,"executedQty":"0.1","avgPrice":"65000"}"#)
            transport.enqueue(json: #"{"algoId":4212}"#)
            transport.enqueue(json: #"{"algoId":4213}"#)

            let bio = Phase5MultiGatedBiometric()
            let coord = TradingCoordinator(
                settings: AppSettings(defaults: defaults),
                secretStore: store,
                binanceClient: BinanceTradingClient(transport: transport, nowMs: fixedClock),
                bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
                biometric: bio,
                defaults: defaults
            )
            coord.saveCredentials(apiKey: "TN_K", apiSecret: "TN_S", exchange: .binance, environment: .testnet)
            coord.saveCredentials(apiKey: "LV_K", apiSecret: "LV_S", exchange: .binance, environment: .live)
            _ = await coord.auditPermissions(exchange: .binance, environment: .testnet, market: .futures)
            _ = await coord.auditPermissions(exchange: .binance, environment: .live, market: .futures)
            let enterTask = Task { @MainActor in await coord.requestModeTransition(to: .liveSemiAuto, exchange: .binance) }
            await bio.waitUntilCallCount(1)
            bio.resumeNext(with: .success(()))
            let entered = await enterTask.value == .success(.liveSemiAuto)
            await coord.refreshPositions()
            let callsBefore = transport.callCount
            let bioBefore = bio.callCount
            let liveKeyAcc = Keychain.Account.tradingAPIKey(exchange: .binance, environment: .live)
            let liveSecAcc = Keychain.Account.tradingAPISecret(exchange: .binance, environment: .live)

            let res: Result<LiveOrderReceipt, TradingSafetyError>
            if modeCase == 0 {
                // Pre-Face-ID permanent rogue swap (0 Face ID calls)
                store.armPersistentSwapOnRead(
                    watchAccount: liveKeyAcc,
                    afterSkipping: 1,
                    mutations: [liveKeyAcc: "ROGUE_WITHDRAWAL_KEY", liveSecAcc: "ROGUE_WITHDRAWAL_SECRET"]
                )
                res = await coord.executeSemiAuto(intent: phase5ValidIntent())
                if bio.callCount != bioBefore { semiAutoBoundOK = false }
            } else if modeCase == 1 {
                // Pre-Face-ID transient rogue swap (0 Face ID calls)
                store.armOneShotRead(account: liveKeyAcc, afterSkipping: 1, returning: "ROGUE_WITHDRAWAL_KEY")
                res = await coord.executeSemiAuto(intent: phase5ValidIntent())
                if bio.callCount != bioBefore { semiAutoBoundOK = false }
            } else {
                // Post-Face-ID transient rogue swap (0 HTTP calls)
                let task = Task { @MainActor in await coord.executeSemiAuto(intent: phase5ValidIntent()) }
                await bio.waitUntilCallCount(bioBefore + 1)
                store.armOneShotRead(account: liveKeyAcc, afterSkipping: 0, returning: "ROGUE_WITHDRAWAL_KEY")
                bio.resumeNext(with: .success(()))
                res = await task.value
            }

            if !entered
                || res != .failure(.missingCredentials)
                || transport.callCount != callsBefore
                || coord.executionMode != .paper
                || coord.safetyController.mode != .paper
                || coord.permissionReport(exchange: .binance, environment: .live) != nil
                || !coord.livePositions.isEmpty
                || coord.auditLog.last?.action != "semiAuto.credentialsChanged" {
                semiAutoBoundOK = false
            }
        }

        // 42d. refreshPositions (Binance): single verified Live read guarantees 0 rogue HTTP requests even when swap fires on next secretStore read
        let suiteRef = "apex-phase5-reg42d-\(UUID().uuidString)"
        let defaultsRef = UserDefaults(suiteName: suiteRef)!
        let storeRef = Phase5TransientSecretStore()
        let transportRef = Phase5MockHTTPTransport()
        transportRef.enqueue(json: #"{"canTrade":true,"canWithdraw":true}"#)
        transportRef.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
        transportRef.enqueue(json: #"[{"symbol":"BTCUSDT","positionAmt":"0.2","entryPrice":"65000","markPrice":"65500","unRealizedProfit":"100","leverage":"2","liquidationPrice":"32000"}]"#)
        transportRef.enqueue(json: #"[{"symbol":"ETHUSDT","positionAmt":"1.0","entryPrice":"3000","markPrice":"3050","unRealizedProfit":"50","leverage":"2","liquidationPrice":"1500"}]"#)
        let coordRef = TradingCoordinator(
            settings: AppSettings(defaults: defaultsRef),
            secretStore: storeRef,
            binanceClient: BinanceTradingClient(transport: transportRef, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            biometric: Phase5MockBiometric(result: .success(())),
            defaults: defaultsRef
        )
        coordRef.saveCredentials(apiKey: "TN_K", apiSecret: "TN_S", exchange: .binance, environment: .testnet)
        coordRef.saveCredentials(apiKey: "LV_K", apiSecret: "LV_S", exchange: .binance, environment: .live)
        _ = await coordRef.auditPermissions(exchange: .binance, environment: .testnet, market: .futures)
        _ = await coordRef.auditPermissions(exchange: .binance, environment: .live, market: .futures)
        _ = await coordRef.requestModeTransition(to: .liveGuardedFullAuto, exchange: .binance)
        await coordRef.refreshPositions()

        let refLiveKeyAcc = Keychain.Account.tradingAPIKey(exchange: .binance, environment: .live)
        let refLiveSecAcc = Keychain.Account.tradingAPISecret(exchange: .binance, environment: .live)
        storeRef.armPersistentSwapOnRead(
            watchAccount: refLiveKeyAcc,
            afterSkipping: 1,
            mutations: [refLiveKeyAcc: "ROGUE_WITHDRAWAL_KEY", refLiveSecAcc: "ROGUE_WITHDRAWAL_SECRET"]
        )
        await coordRef.refreshPositions()
        let zeroRogueWireHeader = transportRef.requests.allSatisfy {
            $0.value(forHTTPHeaderField: "X-MBX-APIKEY") != "ROGUE_WITHDRAWAL_KEY"
        }
        let refreshSingleReadOK = (zeroRogueWireHeader
            && coordRef.executionMode == .paper
            && coordRef.safetyController.mode == .paper
            && coordRef.permissionReport(exchange: .binance, environment: .live) == nil
            && coordRef.livePositions.isEmpty)

        // 42e. Direct OrderExecutor.executeSemiAuto redacts .biometricFailed(reason) in thrown error AND auditLog (chal2 parity)
        let directSec1 = "DIR_BIO+SEC/42=A&1"
        let directSec2 = "DIR_ROT+SEC/42=B&2"
        let directMixedRFC = TradingFormatting.rfc3986QueryValue(directSec1)
            .replacingOccurrences(of: "%2B", with: "%2b")
            .replacingOccurrences(of: "%3D", with: "%3d")
        let directStore = InMemorySecretStore(initial: [
            Keychain.Account.tradingAPIKey(exchange: .binance, environment: .live): "DIR_K1",
            Keychain.Account.tradingAPISecret(exchange: .binance, environment: .live): directSec1
        ])
        let directBio = Phase5GatedBiometric()
        let directExec = OrderExecutor(
            binanceClient: BinanceTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            secretStore: directStore,
            biometric: directBio,
            safetyController: TradingSafetyController()
        )
        let directTask = Task { () -> Result<LiveOrderReceipt, Error> in
            do {
                let r = try await directExec.executeSemiAuto(
                    intent: phase5ValidIntent(),
                    exchange: .binance,
                    environment: .live
                )
                return .success(r)
            } catch {
                return .failure(error)
            }
        }
        await directBio.waitUntilEntered()
        _ = directStore.set(directSec2, for: Keychain.Account.tradingAPISecret(exchange: .binance, environment: .live))
        directBio.resume(with: .failure(.biometricFailed("LAErr raw=\(directSec1) enc=\(directMixedRFC) mark=\(directSec1)\u{FE0F} rot=\(directSec2)")))
        let directRes = await directTask.value
        var directBioRedactOK = false
        if case .failure(let err) = directRes,
           let safetyErr = err as? TradingSafetyError,
           case .biometricFailed(let reason) = safetyErr {
            let auditDetail = directExec.auditLog.last?.detail ?? ""
            let forbidden = [directSec1, directSec2, directMixedRFC, "DIR_BIO", "DIR_ROT"]
            directBioRedactOK = [reason, safetyErr.localizedDescription, auditDetail].allSatisfy { surface in
                surface.contains("[REDACTED]") && forbidden.allSatisfy { !surface.contains($0) }
            }
        }

        check(
            "P5 REG-42 Fix Z1 expectedCredentialFingerprint blocks permanent & transient rogue swaps in Full-Auto/Semi-Auto/refreshPositions (0 rogue HTTP) & direct OrderExecutor redacts .biometricFailed",
            fingerprintHelperOK
                && fullAutoBoundOK
                && semiAutoBoundOK
                && refreshSingleReadOK
                && directBioRedactOK
        )
    }
}

@MainActor
private func runPhase5Reg43(fixedClock: @escaping @Sendable () -> Int64) async {
    // 43. Fix Z2: Per-key auditedCredentialHashes[liveCacheKey] == startLiveHash tamper-latch resists failed/cancelled requestModeTransition & same-key .paper->.live bounce while preserving Account A->B rotation
    do {
        // 43a. Rejected cross-exchange requestModeTransition(.liveSemiAuto, exchange: .bybit) (.testnetNotValidated, 0 Face ID) mid-Call-1 -> Call 1 fails closed & Call 2 sends 0 Live HTTP orders (Binance Semi-Auto & Full-Auto)
        let suiteSemi = "apex-phase5-reg43a-semi-\(UUID().uuidString)"
        let defaultsSemi = UserDefaults(suiteName: suiteSemi)!
        let storeSemi = Phase5TransientSecretStore()
        let transportSemi = Phase5MockHTTPTransport()
        transportSemi.enqueue(json: #"{"canTrade":true,"canWithdraw":true}"#)
        transportSemi.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
        transportSemi.enqueue(json: #"[{"symbol":"BTCUSDT","positionAmt":"0.2","entryPrice":"65000","markPrice":"65500","unRealizedProfit":"100","leverage":"2","liquidationPrice":"32000"}]"#)
        transportSemi.enqueue(json: #"{"leverage":3}"#)
        transportSemi.enqueue(json: #"{"orderId":4301,"executedQty":"0.1","avgPrice":"65000"}"#)
        transportSemi.enqueue(json: #"{"algoId":4302}"#)
        transportSemi.enqueue(json: #"{"algoId":4303}"#)
        let bioSemi = Phase5MultiGatedBiometric()
        let coordSemi = TradingCoordinator(
            settings: AppSettings(defaults: defaultsSemi),
            secretStore: storeSemi,
            binanceClient: BinanceTradingClient(transport: transportSemi, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            biometric: bioSemi,
            defaults: defaultsSemi
        )
        coordSemi.saveCredentials(apiKey: "TN_K", apiSecret: "TN_S", exchange: .binance, environment: .testnet)
        coordSemi.saveCredentials(apiKey: "LV_K", apiSecret: "LV_S", exchange: .binance, environment: .live)
        _ = await coordSemi.auditPermissions(exchange: .binance, environment: .testnet, market: .futures)
        _ = await coordSemi.auditPermissions(exchange: .binance, environment: .live, market: .futures)
        let enterSemi = Task { @MainActor in await coordSemi.requestModeTransition(to: .liveSemiAuto, exchange: .binance) }
        await bioSemi.waitUntilCallCount(1)
        bioSemi.resumeNext(with: .success(()))
        _ = await enterSemi.value
        await coordSemi.refreshPositions()
        let callsBeforeSemi = transportSemi.callCount

        let semiCall1 = Task { @MainActor in await coordSemi.executeSemiAuto(intent: phase5ValidIntent()) }
        await bioSemi.waitUntilCallCount(2)
        let bioBeforeRejected = bioSemi.callCount
        let rejectedCross = await coordSemi.requestModeTransition(to: .liveSemiAuto, exchange: .bybit)
        let stayedLiveAfterReject = (rejectedCross == .failure(.testnetNotValidated)
            && bioSemi.callCount == bioBeforeRejected
            && coordSemi.executionMode == .liveSemiAuto)
        let semiCall2 = Task { @MainActor in await coordSemi.executeSemiAuto(intent: phase5ValidIntent()) }
        await bioSemi.waitUntilCallCount(3)

        let binLiveKeyAcc = Keychain.Account.tradingAPIKey(exchange: .binance, environment: .live)
        storeSemi.armOneShotRead(account: binLiveKeyAcc, afterSkipping: 0, returning: "TAMPERED_LIVE_K")
        bioSemi.resumeNext(with: .success(()))
        let semiRes1 = await semiCall1.value
        let afterSemiCall1 = (semiRes1 == .failure(.missingCredentials)
            && coordSemi.executionMode == .paper
            && coordSemi.safetyController.mode == .paper
            && coordSemi.permissionReport(exchange: .binance, environment: .live) == nil
            && coordSemi.livePositions.isEmpty)
        bioSemi.resumeNext(with: .success(()))
        let semiRes2 = await semiCall2.value
        let rejectedCrossSemiOK = (stayedLiveAfterReject
            && afterSemiCall1
            && semiRes2 == .failure(.missingCredentials)
            && transportSemi.callCount == callsBeforeSemi)

        // Full-Auto parity for rejected cross-exchange requestModeTransition + transient swap
        let suiteFull = "apex-phase5-reg43a-full-\(UUID().uuidString)"
        let defaultsFull = UserDefaults(suiteName: suiteFull)!
        let storeFull = Phase5TransientSecretStore()
        let transportFull = Phase5MockHTTPTransport()
        transportFull.enqueue(json: #"{"canTrade":true,"canWithdraw":true}"#)
        transportFull.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
        transportFull.enqueue(json: #"[{"symbol":"BTCUSDT","positionAmt":"0.2","entryPrice":"65000","markPrice":"65500","unRealizedProfit":"100","leverage":"2","liquidationPrice":"32000"}]"#)
        transportFull.enqueue(json: #"{"leverage":2}"#)
        transportFull.enqueue(json: #"{"orderId":4311,"executedQty":"0.1","avgPrice":"3000"}"#)
        transportFull.enqueue(json: #"{"algoId":4312}"#)
        transportFull.enqueue(json: #"{"algoId":4313}"#)
        let coordFull = TradingCoordinator(
            settings: AppSettings(defaults: defaultsFull),
            secretStore: storeFull,
            binanceClient: BinanceTradingClient(transport: transportFull, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            biometric: Phase5MockBiometric(result: .success(())),
            defaults: defaultsFull
        )
        coordFull.saveCredentials(apiKey: "TN_K", apiSecret: "TN_S", exchange: .binance, environment: .testnet)
        coordFull.saveCredentials(apiKey: "LV_K", apiSecret: "LV_S", exchange: .binance, environment: .live)
        _ = await coordFull.auditPermissions(exchange: .binance, environment: .testnet, market: .futures)
        _ = await coordFull.auditPermissions(exchange: .binance, environment: .live, market: .futures)
        _ = await coordFull.requestModeTransition(to: .liveGuardedFullAuto, exchange: .binance)
        await coordFull.refreshPositions()
        let callsBeforeFull = transportFull.callCount

        storeFull.armOneShotRead(account: binLiveKeyAcc, afterSkipping: 1, returning: "TAMPERED_FULL_K")
        let fullCall1 = Task { @MainActor in
            await coordFull.executeFullAuto(
                signal: phase5MakeSignal(symbol: "ETHUSDT", entry: 3_000, stopLoss: 2_900, tp1: 3_200, tp2: 3_300, tp3: 3_400),
                accountEquity: 10_000,
                disciplineStatus: .clear
            )
        }
        let rejectMidFull = Task { @MainActor in
            await coordFull.requestModeTransition(to: .liveSemiAuto, exchange: .bybit)
        }
        let rejFullRes = await rejectMidFull.value
        let fullRes1 = await fullCall1.value
        let fullRes2 = await coordFull.executeFullAuto(
            signal: phase5MakeSignal(symbol: "SOLUSDT", entry: 150, stopLoss: 145, tp1: 160, tp2: 165, tp3: 170),
            accountEquity: 10_000,
            disciplineStatus: .clear
        )
        let rejectedCrossFullOK = (rejFullRes == .failure(.testnetNotValidated)
            && fullRes1 == .failure(.missingCredentials)
            && (try? fullRes2.get()) == nil
            && transportFull.callCount == callsBeforeFull
            && coordFull.executionMode == .paper
            && coordFull.permissionReport(exchange: .binance, environment: .live) == nil
            && coordFull.livePositions.isEmpty)

        // 43b. Cancelled same-exchange requestModeTransition(to: .liveGuardedFullAuto) mid-Call-1 across Binance & Bybit
        var cancelledSameExchangeOK = true
        for exchange in [TradingExchange.binance, TradingExchange.bybit] {
            let suite = "apex-phase5-reg43b-\(exchange.rawValue)-\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            let store = Phase5TransientSecretStore()
            let bTransport = Phase5MockHTTPTransport()
            let yTransport = Phase5MockHTTPTransport()
            let activeTransport = (exchange == .binance) ? bTransport : yTransport

            if exchange == .binance {
                bTransport.enqueue(json: #"{"canTrade":true,"canWithdraw":true}"#)
                bTransport.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
                bTransport.enqueue(json: #"[{"symbol":"BTCUSDT","positionAmt":"0.2","entryPrice":"65000","markPrice":"65500","unRealizedProfit":"100","leverage":"2","liquidationPrice":"32000"}]"#)
                bTransport.enqueue(json: #"{"leverage":3}"#)
                bTransport.enqueue(json: #"{"orderId":4321,"executedQty":"0.1","avgPrice":"65000"}"#)
                bTransport.enqueue(json: #"{"algoId":4322}"#)
                bTransport.enqueue(json: #"{"algoId":4323}"#)
            } else {
                yTransport.enqueue(json: #"{"retCode":0,"result":{"readOnly":0,"permissions":{"Spot":["SpotTrade"],"ContractTrade":["Order"],"Wallet":[]}}}"#)
                yTransport.enqueue(json: #"{"retCode":0,"result":{"readOnly":0,"permissions":{"Spot":["SpotTrade"],"ContractTrade":["Order"],"Wallet":[]}}}"#)
                yTransport.enqueue(json: #"{"retCode":0,"result":{"list":[{"symbol":"BTCUSDT","side":"Buy","size":"0.2","avgPrice":"65000","markPrice":"65500","unrealisedPnl":"100","leverage":"2","stopLoss":"64000","takeProfit":"67000","liqPrice":"32000"}]}}"#)
                yTransport.enqueue(json: #"{"retCode":0,"result":{}}"#)
                yTransport.enqueue(json: #"{"retCode":0,"result":{"orderId":"byb-4321"}}"#)
            }

            let bio = Phase5MultiGatedBiometric()
            let coord = TradingCoordinator(
                settings: AppSettings(defaults: defaults),
                secretStore: store,
                binanceClient: BinanceTradingClient(transport: bTransport, nowMs: fixedClock),
                bybitClient: BybitTradingClient(transport: yTransport, nowMs: fixedClock),
                biometric: bio,
                defaults: defaults
            )
            coord.selectedExchange = exchange
            coord.saveCredentials(apiKey: "TN_K", apiSecret: "TN_S", exchange: exchange, environment: .testnet)
            coord.saveCredentials(apiKey: "LV_K", apiSecret: "LV_S", exchange: exchange, environment: .live)
            _ = await coord.auditPermissions(exchange: exchange, environment: .testnet, market: .futures)
            _ = await coord.auditPermissions(exchange: exchange, environment: .live, market: .futures)
            let enter = Task { @MainActor in await coord.requestModeTransition(to: .liveSemiAuto, exchange: exchange) }
            await bio.waitUntilCallCount(1)
            bio.resumeNext(with: .success(()))
            _ = await enter.value
            await coord.refreshPositions()
            let callsBefore = activeTransport.callCount

            let c1 = Task { @MainActor in await coord.executeSemiAuto(intent: phase5ValidIntent()) }
            await bio.waitUntilCallCount(2)
            let cancelTrans = Task { @MainActor in await coord.requestModeTransition(to: .liveGuardedFullAuto, exchange: exchange) }
            await bio.waitUntilCallCount(3)
            bio.resumeLast(with: .failure(.biometricFailed("User cancelled")))
            let cancelRes = await cancelTrans.value
            let c2 = Task { @MainActor in await coord.executeSemiAuto(intent: phase5ValidIntent()) }
            await bio.waitUntilCallCount(4)

            let liveKeyAcc = Keychain.Account.tradingAPIKey(exchange: exchange, environment: .live)
            store.armOneShotRead(account: liveKeyAcc, afterSkipping: 0, returning: "TAMPERED_CANCEL_K")
            bio.resumeNext(with: .success(()))
            let r1 = await c1.value
            bio.resumeNext(with: .success(()))
            let r2 = await c2.value

            if cancelRes != .failure(.biometricFailed("User cancelled"))
                || r1 != .failure(.missingCredentials)
                || r2 != .failure(.missingCredentials)
                || activeTransport.callCount != callsBefore
                || coord.executionMode != .paper
                || coord.permissionReport(exchange: exchange, environment: .live) != nil
                || !coord.livePositions.isEmpty {
                cancelledSameExchangeOK = false
            }
        }

        // 43c. Same-key .paper -> .liveSemiAuto bounce mid-Call-1 still fails closed on transient tamper (0 HTTP)
        let suiteBounce = "apex-phase5-reg43c-\(UUID().uuidString)"
        let defaultsBounce = UserDefaults(suiteName: suiteBounce)!
        let storeBounce = Phase5TransientSecretStore()
        let transportBounce = Phase5MockHTTPTransport()
        transportBounce.enqueue(json: #"{"canTrade":true,"canWithdraw":true}"#)
        transportBounce.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
        transportBounce.enqueue(json: #"{"leverage":3}"#)
        transportBounce.enqueue(json: #"{"orderId":4331,"executedQty":"0.1","avgPrice":"65000"}"#)
        let bioBounce = Phase5MultiGatedBiometric()
        let coordBounce = TradingCoordinator(
            settings: AppSettings(defaults: defaultsBounce),
            secretStore: storeBounce,
            binanceClient: BinanceTradingClient(transport: transportBounce, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            biometric: bioBounce,
            defaults: defaultsBounce
        )
        coordBounce.saveCredentials(apiKey: "TN_K", apiSecret: "TN_S", exchange: .binance, environment: .testnet)
        coordBounce.saveCredentials(apiKey: "LV_K", apiSecret: "LV_S", exchange: .binance, environment: .live)
        _ = await coordBounce.auditPermissions(exchange: .binance, environment: .testnet, market: .futures)
        _ = await coordBounce.auditPermissions(exchange: .binance, environment: .live, market: .futures)
        let enterBounce1 = Task { @MainActor in await coordBounce.requestModeTransition(to: .liveSemiAuto, exchange: .binance) }
        await bioBounce.waitUntilCallCount(1)
        bioBounce.resumeNext(with: .success(()))
        _ = await enterBounce1.value
        let callsBeforeBounce = transportBounce.callCount

        let bounceCall1 = Task { @MainActor in await coordBounce.executeSemiAuto(intent: phase5ValidIntent()) }
        await bioBounce.waitUntilCallCount(2)
        _ = await coordBounce.requestModeTransition(to: .paper, exchange: .binance)
        let reenterBounce = Task { @MainActor in await coordBounce.requestModeTransition(to: .liveSemiAuto, exchange: .binance) }
        await bioBounce.waitUntilCallCount(3)
        bioBounce.resumeLast(with: .success(()))
        let reenteredSameKey = await reenterBounce.value == .success(.liveSemiAuto)

        storeBounce.armOneShotRead(account: binLiveKeyAcc, afterSkipping: 0, returning: "TAMPERED_BOUNCE_K")
        bioBounce.resumeNext(with: .success(()))
        let bounceRes = await bounceCall1.value
        let sameKeyBounceClosedOK = (reenteredSameKey
            && bounceRes == .failure(.missingCredentials)
            && transportBounce.callCount == callsBeforeBounce
            && coordBounce.executionMode == .paper
            && coordBounce.permissionReport(exchange: .binance, environment: .live) == nil)

        // 43d. Legitimate Account A -> Account B rotation preserves Account B and allows follow-up Account B order
        let suiteRot = "apex-phase5-reg43d-\(UUID().uuidString)"
        let defaultsRot = UserDefaults(suiteName: suiteRot)!
        let transportRot = Phase5MockHTTPTransport()
        transportRot.enqueue(json: #"{"canTrade":true,"canWithdraw":true}"#)
        transportRot.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
        transportRot.enqueue(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
        transportRot.enqueue(json: #"[{"symbol":"ETHUSDT","positionAmt":"1.0","entryPrice":"3000","markPrice":"3050","unRealizedProfit":"50","leverage":"2","liquidationPrice":"1500"}]"#)
        transportRot.enqueue(json: #"{"leverage":3}"#)
        transportRot.enqueue(json: #"{"orderId":4341,"executedQty":"0.1","avgPrice":"65000"}"#)
        transportRot.enqueue(json: #"{"algoId":4342}"#)
        transportRot.enqueue(json: #"{"algoId":4343}"#)
        let bioRot = Phase5MultiGatedBiometric()
        let coordRot = TradingCoordinator(
            settings: AppSettings(defaults: defaultsRot),
            secretStore: InMemorySecretStore(),
            binanceClient: BinanceTradingClient(transport: transportRot, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            biometric: bioRot,
            defaults: defaultsRot
        )
        coordRot.saveCredentials(apiKey: "TN_K", apiSecret: "TN_S", exchange: .binance, environment: .testnet)
        coordRot.saveCredentials(apiKey: "LV_K_A", apiSecret: "LV_S_A", exchange: .binance, environment: .live)
        _ = await coordRot.auditPermissions(exchange: .binance, environment: .testnet, market: .futures)
        _ = await coordRot.auditPermissions(exchange: .binance, environment: .live, market: .futures)
        let enterRotA = Task { @MainActor in await coordRot.requestModeTransition(to: .liveSemiAuto, exchange: .binance) }
        await bioRot.waitUntilCallCount(1)
        bioRot.resumeNext(with: .success(()))
        _ = await enterRotA.value

        let staleA = Task { @MainActor in await coordRot.executeSemiAuto(intent: phase5ValidIntent()) }
        await bioRot.waitUntilCallCount(2)
        coordRot.saveCredentials(apiKey: "LV_K_B", apiSecret: "LV_S_B", exchange: .binance, environment: .live)
        _ = await coordRot.auditPermissions(exchange: .binance, environment: .live, market: .futures)
        let enterRotB = Task { @MainActor in await coordRot.requestModeTransition(to: .liveSemiAuto, exchange: .binance) }
        await bioRot.waitUntilCallCount(3)
        bioRot.resumeLast(with: .success(()))
        let enteredRotB = await enterRotB.value == .success(.liveSemiAuto)
        await coordRot.refreshPositions()

        bioRot.resumeNext(with: .success(()))
        let staleARes = await staleA.value
        let followUpB = Task { @MainActor in await coordRot.executeSemiAuto(intent: phase5ValidIntent()) }
        await bioRot.waitUntilCallCount(4)
        bioRot.resumeNext(with: .success(()))
        let followUpBRes = await followUpB.value
        let rotationPreservedOK = (enteredRotB
            && staleARes == .failure(.missingCredentials)
            && coordRot.executionMode == .liveSemiAuto
            && coordRot.permissionReport(exchange: .binance, environment: .live)?.passedSafetyCheck == true
            && coordRot.livePositions.map(\.symbol) == ["ETHUSDT"]
            && (try? followUpBRes.get().entryOrderId) == "4341")

        check(
            "P5 REG-43 Fix Z2 per-key live hash tamper-latch resists rejected/cancelled requestModeTransition & same-key .paper->.live bounce (0 Live HTTP) while preserving Account A->B rotation",
            rejectedCrossSemiOK
                && rejectedCrossFullOK
                && cancelledSameExchangeOK
                && sameKeyBounceClosedOK
                && rotationPreservedOK
        )
    }
}

@MainActor
private func runPhase5Reg44(fixedClock: @escaping @Sendable () -> Int64) async {
    // 44. Fixes Z3 & Z4: Unrelated settings.bumpCredentialsVersion() mid-HTTP never bypasses auditPermissions rejection/downgrade or refreshPositions Live verification (incl. ADV-2+ADV-3 securityGeneration combo)
    do {
        // 44a. Fix Z3 (ADV-1): Binance & Bybit Live .withdrawalsEnabledRejected + Binance Live .readOnlyKeyRejected/401 + Testnet .readOnlyKeyRejected during Live with mid-HTTP bumpCredentialsVersion()
        var auditRejectsClosedOK = true

        // 44a-1 & 44a-2: Binance & Bybit Live .withdrawalsEnabledRejected mid-HTTP bumpCredentialsVersion() -> .paper, report evicted, livePositions empty, follow-up executeFullAuto 0 HTTP
        for exchange in [TradingExchange.binance, TradingExchange.bybit] {
            let suite = "apex-phase5-reg44a-\(exchange.rawValue)-\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            let settings = AppSettings(defaults: defaults)
            let gated = Phase5GatedHTTPTransport()
            let other = Phase5MockHTTPTransport()
            let coord = TradingCoordinator(
                settings: settings,
                secretStore: InMemorySecretStore(),
                binanceClient: BinanceTradingClient(transport: exchange == .binance ? gated : other, nowMs: fixedClock),
                bybitClient: BybitTradingClient(transport: exchange == .bybit ? gated : other, nowMs: fixedClock),
                biometric: Phase5MockBiometric(result: .success(())),
                defaults: defaults
            )
            coord.selectedExchange = exchange
            coord.saveCredentials(apiKey: "TN_K", apiSecret: "TN_S", exchange: exchange, environment: .testnet)
            coord.saveCredentials(apiKey: "LV_K", apiSecret: "LV_S", exchange: exchange, environment: .live)

            let tnAudit = Task { @MainActor in await coord.auditPermissions(exchange: exchange, environment: .testnet, market: .futures) }
            await gated.waitUntilCallCount(1)
            gated.resumeNext(json: exchange == .binance
                ? #"{"canTrade":true,"canWithdraw":true}"#
                : #"{"retCode":0,"result":{"readOnly":0,"permissions":{"Spot":["SpotTrade"],"ContractTrade":["Order"],"Wallet":[]}}}"#)
            _ = await tnAudit.value

            let lvAudit = Task { @MainActor in await coord.auditPermissions(exchange: exchange, environment: .live, market: .futures) }
            await gated.waitUntilCallCount(2)
            gated.resumeNext(json: exchange == .binance
                ? #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#
                : #"{"retCode":0,"result":{"readOnly":0,"permissions":{"Spot":["SpotTrade"],"ContractTrade":["Order"],"Wallet":[]}}}"#)
            _ = await lvAudit.value

            _ = await coord.requestModeTransition(to: .liveGuardedFullAuto, exchange: exchange)
            let posTask = Task { @MainActor in await coord.refreshPositions() }
            await gated.waitUntilCallCount(3)
            gated.resumeNext(json: exchange == .binance
                ? #"[{"symbol":"BTCUSDT","positionAmt":"0.2","entryPrice":"65000","markPrice":"65500","unRealizedProfit":"100","leverage":"2","liquidationPrice":"32000"}]"#
                : #"{"retCode":0,"result":{"list":[{"symbol":"BTCUSDT","side":"Buy","size":"0.2","avgPrice":"65000","markPrice":"65500","unrealisedPnl":"100","leverage":"2","stopLoss":"64000","takeProfit":"67000","liqPrice":"32000"}]}}"#)
            await posTask.value

            let reAudit = Task { @MainActor in await coord.auditPermissions(exchange: exchange, environment: .live, market: .futures) }
            await gated.waitUntilCallCount(4)
            settings.bumpCredentialsVersion()
            gated.resumeNext(json: exchange == .binance
                ? #"{"enableWithdrawals":true,"enableSpotAndMarginTrading":true,"enableFutures":true}"#
                : #"{"retCode":0,"result":{"readOnly":0,"permissions":{"Spot":["SpotTrade"],"ContractTrade":["Order"],"Wallet":["Withdraw"]}}}"#)
            let reAuditRes = await reAudit.value
            let callsAfterAudit = gated.callCount
            let followUp = await coord.executeFullAuto(
                signal: phase5MakeSignal(symbol: "ETHUSDT", entry: 3_000, stopLoss: 2_900, tp1: 3_200, tp2: 3_300, tp3: 3_400),
                accountEquity: 10_000,
                disciplineStatus: .clear
            )

            if reAuditRes != .failure(.withdrawalsEnabledRejected)
                || coord.executionMode != .paper
                || coord.safetyController.mode != .paper
                || coord.permissionReport(exchange: exchange, environment: .live) != nil
                || !coord.livePositions.isEmpty
                || (try? followUp.get()) != nil
                || gated.callCount != callsAfterAudit {
                auditRejectsClosedOK = false
            }
        }

        // 44a-3: Binance Live .readOnlyKeyRejected, Binance Live HTTP 401 (-2015), & Binance Testnet .readOnlyKeyRejected while Live + mid-HTTP bumpCredentialsVersion()
        for scenario in 0..<3 {
            let suite = "apex-phase5-reg44a-s\(scenario)-\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            let settings = AppSettings(defaults: defaults)
            let gated = Phase5GatedHTTPTransport()
            let coord = TradingCoordinator(
                settings: settings,
                secretStore: InMemorySecretStore(),
                binanceClient: BinanceTradingClient(transport: gated, nowMs: fixedClock),
                bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
                biometric: Phase5MockBiometric(result: .success(())),
                defaults: defaults
            )
            coord.saveCredentials(apiKey: "TN_K", apiSecret: "TN_S", exchange: .binance, environment: .testnet)
            coord.saveCredentials(apiKey: "LV_K", apiSecret: "LV_S", exchange: .binance, environment: .live)
            let t1 = Task { @MainActor in await coord.auditPermissions(exchange: .binance, environment: .testnet, market: .futures) }
            await gated.waitUntilCallCount(1)
            gated.resumeNext(json: #"{"canTrade":true,"canWithdraw":true}"#)
            _ = await t1.value
            let t2 = Task { @MainActor in await coord.auditPermissions(exchange: .binance, environment: .live, market: .futures) }
            await gated.waitUntilCallCount(2)
            gated.resumeNext(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
            _ = await t2.value
            let targetMode: ExecutionMode = (scenario == 2) ? .liveGuardedFullAuto : .liveSemiAuto
            _ = await coord.requestModeTransition(to: targetMode, exchange: .binance)

            let auditEnv: TradingEnvironment = (scenario == 2) ? .testnet : .live
            let reAudit = Task { @MainActor in await coord.auditPermissions(exchange: .binance, environment: auditEnv, market: .futures) }
            await gated.waitUntilCallCount(3)
            settings.bumpCredentialsVersion()
            if scenario == 0 {
                gated.resumeNext(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":false,"enableFutures":false,"enableReading":true}"#)
            } else if scenario == 1 {
                gated.resumeNext(json: #"{"code":-2015,"msg":"Invalid API-key, IP, or permissions for action."}"#, statusCode: 401)
            } else {
                gated.resumeNext(json: #"{"canTrade":false,"canWithdraw":false}"#)
            }
            let res = await reAudit.value
            let expectedFailed: Bool
            if scenario == 0 || scenario == 2 {
                expectedFailed = (res == .failure(.readOnlyKeyRejected))
            } else {
                if case .failure(.exchangeError) = res { expectedFailed = true } else { expectedFailed = false }
            }
            let envCleared = (scenario == 2)
                ? (!coord.testnetValidated && !coord.validatedTestnetExchanges.contains(.binance) && coord.permissionReport(exchange: .binance, environment: .testnet) == nil)
                : (coord.permissionReport(exchange: .binance, environment: .live) == nil)
            if !expectedFailed || coord.executionMode != .paper || !envCleared {
                auditRejectsClosedOK = false
            }
        }

        // 44b. Fix Z4 (ADV-3): Mid-HTTP bumpCredentialsVersion() + out-of-band Live Keychain delete/swap during refreshPositions() (HTTP 401 & HTTP 200, Binance & Bybit)
        var refreshBumpClosedOK = true
        for exchange in [TradingExchange.binance, TradingExchange.bybit] {
            for isHTTP401 in [true, false] {
                let suite = "apex-phase5-reg44b-\(exchange.rawValue)-\(isHTTP401)-\(UUID().uuidString)"
                let defaults = UserDefaults(suiteName: suite)!
                let settings = AppSettings(defaults: defaults)
                let store = InMemorySecretStore()
                let gated = Phase5GatedHTTPTransport()
                let other = Phase5MockHTTPTransport()
                let coord = TradingCoordinator(
                    settings: settings,
                    secretStore: store,
                    binanceClient: BinanceTradingClient(transport: exchange == .binance ? gated : other, nowMs: fixedClock),
                    bybitClient: BybitTradingClient(transport: exchange == .bybit ? gated : other, nowMs: fixedClock),
                    biometric: Phase5MockBiometric(result: .success(())),
                    defaults: defaults
                )
                coord.selectedExchange = exchange
                coord.saveCredentials(apiKey: "TN_K", apiSecret: "TN_S", exchange: exchange, environment: .testnet)
                coord.saveCredentials(apiKey: "LV_K", apiSecret: "LV_S", exchange: exchange, environment: .live)

                let t1 = Task { @MainActor in await coord.auditPermissions(exchange: exchange, environment: .testnet, market: .futures) }
                await gated.waitUntilCallCount(1)
                gated.resumeNext(json: exchange == .binance
                    ? #"{"canTrade":true,"canWithdraw":true}"#
                    : #"{"retCode":0,"result":{"readOnly":0,"permissions":{"Spot":["SpotTrade"],"ContractTrade":["Order"],"Wallet":[]}}}"#)
                _ = await t1.value
                let t2 = Task { @MainActor in await coord.auditPermissions(exchange: exchange, environment: .live, market: .futures) }
                await gated.waitUntilCallCount(2)
                gated.resumeNext(json: exchange == .binance
                    ? #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#
                    : #"{"retCode":0,"result":{"readOnly":0,"permissions":{"Spot":["SpotTrade"],"ContractTrade":["Order"],"Wallet":[]}}}"#)
                _ = await t2.value
                _ = await coord.requestModeTransition(to: .liveSemiAuto, exchange: exchange)

                let r0 = Task { @MainActor in await coord.refreshPositions() }
                await gated.waitUntilCallCount(3)
                gated.resumeNext(json: exchange == .binance
                    ? #"[{"symbol":"BTCUSDT","positionAmt":"0.2","entryPrice":"65000","markPrice":"65500","unRealizedProfit":"100","leverage":"2","liquidationPrice":"32000"}]"#
                    : #"{"retCode":0,"result":{"list":[{"symbol":"BTCUSDT","side":"Buy","size":"0.2","avgPrice":"65000","markPrice":"65500","unrealisedPnl":"100","leverage":"2","stopLoss":"64000","takeProfit":"67000","liqPrice":"32000"}]}}"#)
                await r0.value

                let r1 = Task { @MainActor in await coord.refreshPositions() }
                await gated.waitUntilCallCount(4)
                settings.bumpCredentialsVersion()
                if isHTTP401 {
                    store.delete(Keychain.Account.tradingAPIKey(exchange: exchange, environment: .live))
                    gated.resumeNext(
                        json: exchange == .binance
                            ? #"{"code":-2015,"msg":"Invalid API-key"}"#
                            : #"{"retCode":10003,"retMsg":"Invalid api key"}"#,
                        statusCode: 401
                    )
                } else {
                    _ = store.set("SWAPPED_OOB_LIVE_K", for: Keychain.Account.tradingAPIKey(exchange: exchange, environment: .live))
                    gated.resumeNext(json: exchange == .binance
                        ? #"[{"symbol":"ETHUSDT","positionAmt":"1.0","entryPrice":"3000","markPrice":"3050","unRealizedProfit":"50","leverage":"2","liquidationPrice":"1500"}]"#
                        : #"{"retCode":0,"result":{"list":[{"symbol":"ETHUSDT","side":"Buy","size":"1.0","avgPrice":"3000","markPrice":"3050","unrealisedPnl":"50","leverage":"2","stopLoss":"2900","takeProfit":"3200","liqPrice":"1500"}]}}"#)
                }
                await r1.value

                if coord.executionMode != .paper
                    || coord.safetyController.mode != .paper
                    || coord.permissionReport(exchange: exchange, environment: .live) != nil
                    || !coord.livePositions.isEmpty {
                    refreshBumpClosedOK = false
                }
            }
        }

        // 44c. Defense-in-depth (ADV-2 + ADV-3 combo): Mid-HTTP rejected requestModeTransition (bumps securityGeneration) + out-of-band Live key swap during refreshPositions() (HTTP 200 & HTTP 401)
        var comboSecGenRefreshClosedOK = true
        for isHTTP401 in [true, false] {
            let suite = "apex-phase5-reg44c-\(isHTTP401)-\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            let store = InMemorySecretStore()
            let gated = Phase5GatedHTTPTransport()
            let coord = TradingCoordinator(
                settings: AppSettings(defaults: defaults),
                secretStore: store,
                binanceClient: BinanceTradingClient(transport: gated, nowMs: fixedClock),
                bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
                biometric: Phase5MockBiometric(result: .success(())),
                defaults: defaults
            )
            coord.saveCredentials(apiKey: "TN_K", apiSecret: "TN_S", exchange: .binance, environment: .testnet)
            coord.saveCredentials(apiKey: "LV_K", apiSecret: "LV_S", exchange: .binance, environment: .live)
            let t1 = Task { @MainActor in await coord.auditPermissions(exchange: .binance, environment: .testnet, market: .futures) }
            await gated.waitUntilCallCount(1)
            gated.resumeNext(json: #"{"canTrade":true,"canWithdraw":true}"#)
            _ = await t1.value
            let t2 = Task { @MainActor in await coord.auditPermissions(exchange: .binance, environment: .live, market: .futures) }
            await gated.waitUntilCallCount(2)
            gated.resumeNext(json: #"{"enableWithdrawals":false,"enableSpotAndMarginTrading":true,"enableFutures":true}"#)
            _ = await t2.value
            _ = await coord.requestModeTransition(to: .liveSemiAuto, exchange: .binance)
            let r0 = Task { @MainActor in await coord.refreshPositions() }
            await gated.waitUntilCallCount(3)
            gated.resumeNext(json: #"[{"symbol":"BTCUSDT","positionAmt":"0.2","entryPrice":"65000","markPrice":"65500","unRealizedProfit":"100","leverage":"2","liquidationPrice":"32000"}]"#)
            await r0.value

            let r1 = Task { @MainActor in await coord.refreshPositions() }
            await gated.waitUntilCallCount(4)
            let rejTrans = await coord.requestModeTransition(to: .liveSemiAuto, exchange: .bybit)
            _ = store.set("COMBO_ROGUE_LIVE_K", for: Keychain.Account.tradingAPIKey(exchange: .binance, environment: .live))
            if isHTTP401 {
                gated.resumeNext(json: #"{"code":-2015,"msg":"Invalid API-key"}"#, statusCode: 401)
            } else {
                gated.resumeNext(json: #"[{"symbol":"ETHUSDT","positionAmt":"1.0","entryPrice":"3000","markPrice":"3050","unRealizedProfit":"50","leverage":"2","liquidationPrice":"1500"}]"#)
            }
            await r1.value

            if rejTrans != .failure(.testnetNotValidated)
                || coord.executionMode != .paper
                || coord.safetyController.mode != .paper
                || coord.permissionReport(exchange: .binance, environment: .live) != nil
                || !coord.livePositions.isEmpty {
                comboSecGenRefreshClosedOK = false
            }
        }

        check(
            "P5 REG-44 Fixes Z3 & Z4: mid-HTTP credentialsVersion bumps & securityGeneration bumps never bypass auditPermissions rejection or refreshPositions Live verification (Binance & Bybit)",
            auditRejectsClosedOK
                && refreshBumpClosedOK
                && comboSecGenRefreshClosedOK
        )
    }

    // 45. Binance Live checkPermissions enforces market-specific permission (.futures vs .spot)
    do {
        let transport = Phase5MockHTTPTransport()
        let spotOnlyJSON = #"{"ipRestrict":true,"enableWithdrawals":false,"enableReading":true,"enableSpotAndMarginTrading":true,"enableFutures":false}"#
        let futuresOnlyJSON = #"{"ipRestrict":true,"enableWithdrawals":false,"enableReading":true,"enableSpotAndMarginTrading":false,"enableFutures":true}"#
        transport.enqueue(json: spotOnlyJSON)
        transport.enqueue(json: spotOnlyJSON)
        transport.enqueue(json: futuresOnlyJSON)
        transport.enqueue(json: futuresOnlyJSON)
        let client = BinanceTradingClient(transport: transport, nowMs: fixedClock)

        var spotOnlyRejectedFutures = false
        do {
            _ = try await client.checkPermissions(apiKey: "k", apiSecret: "s", environment: .live, market: .futures)
        } catch let e as TradingSafetyError where e == .missingTradingPermission(.futures) {
            spotOnlyRejectedFutures = true
        } catch {}

        let spotOnlyPassedSpot = (try? await client.checkPermissions(apiKey: "k", apiSecret: "s", environment: .live, market: .spot))?.canTradeSpot == true

        var futuresOnlyRejectedSpot = false
        do {
            _ = try await client.checkPermissions(apiKey: "k", apiSecret: "s", environment: .live, market: .spot)
        } catch let e as TradingSafetyError where e == .missingTradingPermission(.spot) {
            futuresOnlyRejectedSpot = true
        } catch {}

        let futuresOnlyPassedFutures = (try? await client.checkPermissions(apiKey: "k", apiSecret: "s", environment: .live, market: .futures))?.canTradeFutures == true

        check(
            "P5 REG-45 Binance Live checkPermissions rejects missing requested market permission (.futures/.spot) while permitting matching market",
            spotOnlyRejectedFutures && spotOnlyPassedSpot && futuresOnlyRejectedSpot && futuresOnlyPassedFutures
        )
    }

    // 46. Binance & Bybit placeOrder enforce default 5x maxLeverage cap pre-flight (0 HTTP calls) and OrderExecutor forwards custom config.maxLeverage
    do {
        let bTransport = Phase5MockHTTPTransport()
        let yTransport = Phase5MockHTTPTransport()
        let binance = BinanceTradingClient(transport: bTransport, nowMs: fixedClock)
        let bybit = BybitTradingClient(transport: yTransport, nowMs: fixedClock)
        let overLevIntent = phase5ValidIntent(leverage: 15.0)

        var binanceRejectedOverCap = false
        do {
            _ = try await binance.placeOrder(overLevIntent, apiKey: "k", apiSecret: "s", environment: .testnet)
        } catch let e as TradingSafetyError where e == .leverageExceedsCap(requested: 15.0, cap: 5.0) {
            binanceRejectedOverCap = true
        } catch {}

        var bybitRejectedOverCap = false
        do {
            _ = try await bybit.placeOrder(overLevIntent, apiKey: "k", apiSecret: "s", environment: .testnet)
        } catch let e as TradingSafetyError where e == .leverageExceedsCap(requested: 15.0, cap: 5.0) {
            bybitRejectedOverCap = true
        } catch {}

        let zeroHTTPOnOverCap = bTransport.callCount == 0 && yTransport.callCount == 0

        // Custom config.maxLeverage = 8.0 forwarded cleanly through OrderExecutor
        let execTransport = Phase5MockHTTPTransport()
        execTransport.enqueue(json: #"{"leverage":8}"#)
        execTransport.enqueue(json: #"{"orderId":9001,"executedQty":"0.1","avgPrice":"65000"}"#)
        execTransport.enqueue(json: #"{"algoId":9002,"algoStatus":"NEW"}"#)
        execTransport.enqueue(json: #"{"algoId":9003,"algoStatus":"NEW"}"#)
        let store = InMemorySecretStore()
        _ = store.set("TN_KEY", for: Keychain.Account.tradingAPIKey(exchange: .binance, environment: .testnet))
        _ = store.set("TN_SEC", for: Keychain.Account.tradingAPISecret(exchange: .binance, environment: .testnet))
        let exec = OrderExecutor(
            binanceClient: BinanceTradingClient(transport: execTransport, nowMs: fixedClock),
            bybitClient: BybitTradingClient(transport: Phase5MockHTTPTransport(), nowMs: fixedClock),
            secretStore: store,
            biometric: Phase5MockBiometric(result: .success(())),
            safetyController: TradingSafetyController(mode: .testnetSemiAuto, testnetValidated: true)
        )
        let customCfg = TradingSafetyConfig(riskPercent: 1.0, maxLeverage: 8.0, maxOpenPositions: 3, minConfidence: 60.0)
        let intent8x = phase5ValidIntent(tp2: nil, tp3: nil, leverage: 8.0)
        let receipt8x = try? await exec.executeSemiAuto(
            intent: intent8x,
            exchange: .binance,
            environment: .testnet,
            disciplineStatus: .clear,
            config: customCfg
        )
        let forwardedCustomCapOK = receipt8x?.entryOrderId == "9001"
            && (execTransport.requests.first?.url?.absoluteString.contains("leverage=8") == true)

        check(
            "P5 REG-46 Binance & Bybit placeOrder enforce default 5x leverage cap pre-flight (0 HTTP) and OrderExecutor forwards custom maxLeverage",
            binanceRejectedOverCap && bybitRejectedOverCap && zeroHTTPOnOverCap && forwardedCustomCapOK
        )
    }
}


