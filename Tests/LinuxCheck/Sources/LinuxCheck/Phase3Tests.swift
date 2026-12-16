import Foundation
import Observation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Phase 3 Offline Test Helpers

private final class MockHTTPTransport: HTTPTransport, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (Data, Int)

    private let lock = NSLock()
    private let handler: Handler
    private(set) var recordedRequests: [URLRequest] = []

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return recordedRequests.count
    }

    var lastRequest: URLRequest? {
        lock.lock()
        defer { lock.unlock() }
        return recordedRequests.last
    }

    private func record(_ request: URLRequest) {
        lock.lock()
        recordedRequests.append(request)
        lock.unlock()
    }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        record(request)
        return try handler(request)
    }
}

private final class AsyncMockHTTPTransport: HTTPTransport, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) async throws -> (Data, Int)

    private let lock = NSLock()
    private let handler: Handler
    private(set) var recordedRequests: [URLRequest] = []

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return recordedRequests.count
    }

    private func record(_ request: URLRequest) {
        lock.lock()
        recordedRequests.append(request)
        lock.unlock()
    }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        record(request)
        return try await handler(request)
    }
}

private actor FirstCallGate {
    private var calls = 0
    private var arrivalWaiter: CheckedContinuation<Void, Never>?
    private var releaseWaiter: CheckedContinuation<Void, Never>?
    private var released = false

    func onCall() async -> Int {
        calls += 1
        let n = calls
        if n == 1 {
            if let w = arrivalWaiter {
                arrivalWaiter = nil
                w.resume()
            }
            if !released {
                await withCheckedContinuation { cont in
                    releaseWaiter = cont
                }
            }
        }
        return n
    }

    func waitForFirstCall() async {
        if calls >= 1 { return }
        await withCheckedContinuation { cont in
            arrivalWaiter = cont
        }
    }

    func release() {
        released = true
        if let w = releaseWaiter {
            releaseWaiter = nil
            w.resume()
        }
    }

    var callCount: Int { calls }
}

private actor CancellableDeliveryGate {
    private var arrived = false
    private var arrivalWaiter: CheckedContinuation<Void, Never>?
    private var deliveryWaiter: CheckedContinuation<Void, Error>?
    private var cancelled = false

    func waitForDelivery() async throws {
        arrived = true
        if let w = arrivalWaiter {
            arrivalWaiter = nil
            w.resume()
        }
        if cancelled {
            throw CancellationError()
        }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            if cancelled {
                cont.resume(throwing: CancellationError())
            } else {
                deliveryWaiter = cont
            }
        }
    }

    func waitUntilArrived() async {
        if arrived { return }
        await withCheckedContinuation { cont in
            arrivalWaiter = cont
        }
    }

    func cancelDelivery() {
        cancelled = true
        if let w = deliveryWaiter {
            deliveryWaiter = nil
            w.resume(throwing: CancellationError())
        }
    }
}

private enum Phase3Fixtures {
    static func makeBullishBundle(startTime: TimeInterval = 1_700_000_000) -> IndicatorBundle {
        var closes: [Double] = []
        var price = 100.0
        for i in 0..<240 {
            let drift = 0.25 + 0.08 * sin(Double(i) / 4.0)
            price += drift
            closes.append(price)
        }
        let candles = TestFixtures.makeCandles(closes: closes, spread: 0.7, volume: 220, startTime: startTime, step: 900)
        return IndicatorBundle.compute(from: candles)
    }

    static func makeChoppyBundle() -> IndicatorBundle {
        let candles: [Candle] = (0..<80).map { i in
            let d = Double(i)
            let mid = 100.0 + sin(d * 1.3) * 1.5
            let open = mid - (i % 2 == 0 ? 0.3 : -0.3)
            let close = mid + (i % 2 == 0 ? 0.3 : -0.3)
            return Candle(time: Date(timeIntervalSince1970: 1_700_000_000 + d * 900),
                          open: open, high: max(open, close) + 1.0, low: min(open, close) - 1.0,
                          close: close, volume: 100, isClosed: true)
        }
        return IndicatorBundle.compute(from: candles)
    }

    static func makeResistanceCeilingBundle() -> IndicatorBundle {
        var closes: [Double] = []
        for i in 0..<230 {
            let phase = i % 20
            let p: Double
            if phase < 10 { p = 98.0 + Double(phase) * 0.22 }
            else { p = 100.2 - Double(phase - 10) * 0.22 }
            closes.append(p)
        }
        closes.append(contentsOf: [98.5, 98.8, 99.1, 99.4, 99.7, 99.85, 99.95, 100.0, 100.05, 100.08])
        let candles = TestFixtures.makeCandles(closes: closes, spread: 0.35, volume: 180)
        return IndicatorBundle.compute(from: candles)
    }

    static func makeAlignedBullHTF() -> [HTFAlignment] {
        [
            HTFAlignment(timeframe: .h1, bias: .long, trendScore: 55, adx: 28, supertrendBullish: true, summary: "1h bullish"),
            HTFAlignment(timeframe: .h4, bias: .long, trendScore: 60, adx: 32, supertrendBullish: true, summary: "4h bullish")
        ]
    }

    static func makeOpposingBearHTF() -> [HTFAlignment] {
        [
            HTFAlignment(timeframe: .h1, bias: .short, trendScore: -60, adx: 30, supertrendBullish: false, summary: "1h bearish"),
            HTFAlignment(timeframe: .h4, bias: .short, trendScore: -65, adx: 34, supertrendBullish: false, summary: "4h bearish")
        ]
    }

    static func makeBullContext() -> MarketContext {
        MarketContext(
            orderBook: OrderBookSnapshot(
                symbol: "BTCUSDT", market: .futures, timestamp: Date(),
                bids: [OrderBookLevel(price: 160.0, quantity: 60), OrderBookLevel(price: 159.9, quantity: 40)],
                asks: [OrderBookLevel(price: 160.1, quantity: 18), OrderBookLevel(price: 160.2, quantity: 14)]
            ),
            funding: FundingSnapshot(symbol: "BTCUSDT", rate: -0.0005, nextFundingTime: nil, markPrice: 160, indexPrice: 160, timestamp: Date()),
            openInterest: OpenInterestSnapshot(symbol: "BTCUSDT", openInterestCoins: 1000, openInterestUSD: 160_000_000, change24hPercent: 9.5, timestamp: Date()),
            longShort: LongShortSnapshot(symbol: "BTCUSDT", longRatio: 0.42, shortRatio: 0.58, ratio: 0.72, timestamp: Date()),
            liquidations: LiquidationSummary(symbol: "BTCUSDT", events: [
                LiquidationEvent(id: "liq-1", symbol: "BTCUSDT", side: .shortLiquidated, price: 160, notionalUSD: 80_000, timestamp: Date())
            ], timestamp: Date()),
            fearGreed: FearGreedReading(value: 24, classification: "Extreme Fear", previousValue: 29, timestamp: Date()),
            source: .okx,
            fetchedAt: Date()
        )
    }

    static func makeActionableSignal(symbol: String = "BTCUSDT",
                                     market: MarketType = .futures,
                                     timeframe: Timeframe = .m15,
                                     mode: SignalMode = .ai,
                                     side: SignalSide = .long,
                                     confidence: Double = 78.0,
                                     rawScore: Double? = nil,
                                     includePlan: Bool = true,
                                     isVetoed: Bool = false,
                                     summary: String = "Strong trend + momentum alignment across HTFs") -> CouncilSignal {
        let plan: TradePlan? = includePlan ? TradePlan(
            side: side == .neutral ? .long : side,
            entry: 68_500.0,
            stopLoss: side == .short ? 69_500.0 : 67_500.0,
            tp1: side == .short ? 66_900.0 : 70_100.0,
            tp2: side == .short ? 65_900.0 : 71_100.0,
            tp3: side == .short ? 64_500.0 : 72_500.0,
            atr: 625.0,
            riskDistancePercent: 1.46,
            riskRewardTP1: 1.6,
            riskRewardTP2: 2.6,
            riskRewardTP3: 4.0,
            spotNote: market == .spot && side == .short ? "Spot mode: bearish alert only" : nil
        ) : nil

        let scoreSign = side == .short ? -1.0 : 1.0
        let votes = [
            ExpertVote(expert: .trend, score: 70 * scoreSign, confidence: 0.85, weight: 1.0, reasons: ["EMA stack aligned"], metrics: [:], vetoReason: nil, isActive: true),
            ExpertVote(expert: .momentum, score: 62 * scoreSign, confidence: 0.80, weight: 1.0, reasons: ["MACD bullish"], metrics: [:], vetoReason: nil, isActive: true),
            ExpertVote(expert: .news, score: 55 * scoreSign, confidence: 0.75, weight: 1.0, reasons: ["ETF inflow headline"], metrics: [:], vetoReason: nil, isActive: mode == .ai),
            ExpertVote(expert: .risk, score: isVetoed ? 0 : 25 * scoreSign, confidence: 0.95, weight: 1.0, reasons: [isVetoed ? "Chop filter" : "Approved"], metrics: [:], vetoReason: isVetoed ? "Chop filter" : nil, isActive: true)
        ]

        return CouncilSignal(
            id: UUID(),
            symbol: symbol,
            market: market,
            timeframe: timeframe,
            timestamp: Date(),
            mode: mode,
            side: isVetoed ? .neutral : side,
            proposedSide: side,
            rawScore: rawScore ?? (65 * scoreSign),
            confidence: confidence,
            votes: votes,
            htfConfirmations: makeAlignedBullHTF(),
            tradePlan: plan,
            vetoReasons: isVetoed ? ["Chop filter"] : [],
            isVetoed: isVetoed,
            summary: summary
        )
    }

    static func openAIWrap(_ text: String, promptTokens: Int = 420, completionTokens: Int = 180) -> Data {
        let obj: [String: Any] = [
            "id": "chatcmpl-test",
            "model": "gpt-4.1-mini",
            "choices": [
                [
                    "index": 0,
                    "finish_reason": "stop",
                    "message": [
                        "role": "assistant",
                        "content": text
                    ]
                ]
            ],
            "usage": [
                "prompt_tokens": promptTokens,
                "completion_tokens": completionTokens
            ]
        ]
        return (try? JSONSerialization.data(withJSONObject: obj)) ?? Data()
    }
}

// MARK: - Phase 3 Entrypoint

func runPhase3Tests() async {
    await runPhase3NetworkingKeychainSettingsTests()
    await runPhase3JSONExtractorAndLLMClientTests()
    await runPhase3NewsClientTests()
    await runPhase3AICouncilAndRunnerTests()
    await runPhase3AlertsTests()
    await runPhase3PaginationTests()
    await runPhase3BacktestTests()
    await runPhase3ScannerTests()
    await runPhase3PortfolioModeDedupTests()
    await runPhase3ChartScopeAndCancellationTests()
}

// MARK: - 1. Networking, Keychain / SecretStore, AppSettings

private func runPhase3NetworkingKeychainSettingsTests() async {
    // Networking: HTTP.aiSession & URLSessionTransport
    let aiCfg = HTTP.aiSession.configuration
    check("HTTP.aiSession timeouts (60s/90s)",
          aiCfg.timeoutIntervalForRequest == 60 && aiCfg.timeoutIntervalForResource == 90,
          "req=\(aiCfg.timeoutIntervalForRequest) res=\(aiCfg.timeoutIntervalForResource)")
    let aiUA = aiCfg.httpAdditionalHeaders?["User-Agent"] as? String
    check("HTTP.aiSession User-Agent", aiUA == "ApexSignals/0.3", "ua=\(aiUA ?? "nil")")
    check("HTTP.session unchanged (12s/30s)",
          HTTP.session.configuration.timeoutIntervalForRequest == 12 && HTTP.session.configuration.timeoutIntervalForResource == 30)
    check("URLSessionTransport presets",
          URLSessionTransport.standard.session === HTTP.session && URLSessionTransport.ai.session === HTTP.aiSession)

    // APIError.httpStatus
    let err451Empty = APIError.httpStatus(451, host: "fapi.binance.com", body: "   \n ")
    check("APIError.httpStatus 451 isRegionBlock & wording",
          err451Empty.isRegionBlock && (err451Empty.errorDescription ?? "").contains("blocked in your region"))
    let err403Body = APIError.httpStatus(403, host: "api.bybit.com", body: "Forbidden by WAF")
    check("APIError.httpStatus 403 isRegionBlock & body",
          err403Body.isRegionBlock && (err403Body.errorDescription ?? "").contains("Forbidden by WAF"))
    let longBody = String(repeating: "X", count: 400)
    let err500Long = APIError.httpStatus(500, host: "example.com", body: longBody)
    check("APIError.httpStatus 500 non-region & truncated",
          !err500Long.isRegionBlock && (err500Long.errorDescription ?? "").count < 300 && (err500Long.errorDescription ?? "").hasSuffix("..."))

    // SecretStore / InMemorySecretStore & Canonical Account Keys
    check("Keychain canonical account keys",
          Keychain.Account.cryptoPanicToken == "news.cryptopanic.token"
          && Keychain.Account.telegramBotToken == "alerts.telegram.botToken"
          && Keychain.Account.telegramChatId == "alerts.telegram.chatId"
          && AIProvider.gemini.keychainAccount == "ai.gemini.key")

    let store = InMemorySecretStore()
    check("InMemorySecretStore initially empty", !store.has("ai.openai.key") && store.get("ai.openai.key") == nil)
    let saved = store.set("sk-secret-123", for: "ai.openai.key")
    check("InMemorySecretStore set/get/has", saved && store.has("ai.openai.key") && store.get("ai.openai.key") == "sk-secret-123")
    let emptySaved = store.set("", for: "ai.openai.key")
    check("InMemorySecretStore empty string deletes entry", emptySaved && !store.has("ai.openai.key") && store.get("ai.openai.key") == nil)
    store.set("tok-1", for: Keychain.Account.telegramBotToken)
    store.delete(Keychain.Account.telegramBotToken)
    check("InMemorySecretStore delete", !store.has(Keychain.Account.telegramBotToken))

    #if !canImport(Security)
    // Exercise Linux static Keychain fallback ONLY when Security is absent (never touch macOS CI login keychain)
    let linuxKey = "test.linux.\(UUID().uuidString)"
    check("Linux Keychain fallback set/get/delete",
          Keychain.set("val-42", for: linuxKey) && Keychain.get(linuxKey) == "val-42" && Keychain.has(linuxKey))
    Keychain.delete(linuxKey)
    check("Linux Keychain fallback deleted", !Keychain.has(linuxKey) && Keychain.get(linuxKey) == nil)
    #endif

    // AppSettings additions & clamping
    await MainActor.run {
        let suiteName = "apex-phase3-settings-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let settings = AppSettings(defaults: defaults)

        check("AppSettings Phase 3 defaults",
              settings.credentialsVersion == 0
              && settings.localAlertsEnabled == false
              && settings.telegramAlertsEnabled == false
              && settings.alertMinConfidence == 65.0)

        settings.bumpCredentialsVersion()
        settings.bumpCredentialsVersion()
        check("AppSettings credentialsVersion bumps", settings.credentialsVersion == 2)

        settings.localAlertsEnabled = true
        settings.telegramAlertsEnabled = true

        settings.alertMinConfidence = 10.0
        check("AppSettings alertMinConfidence clamps low -> 30", settings.alertMinConfidence == 30.0)
        settings.alertMinConfidence = 120.0
        check("AppSettings alertMinConfidence clamps high -> 95", settings.alertMinConfidence == 95.0)
        settings.alertMinConfidence = .nan
        check("AppSettings alertMinConfidence guards NaN -> 65", settings.alertMinConfidence == 65.0)
        settings.alertMinConfidence = .infinity
        check("AppSettings alertMinConfidence guards Infinity -> 65", settings.alertMinConfidence == 65.0)
        settings.alertMinConfidence = 72.5

        let reloaded = AppSettings(defaults: defaults)
        check("AppSettings alert prefs persist across reload",
              reloaded.localAlertsEnabled == true
              && reloaded.telegramAlertsEnabled == true
              && reloaded.alertMinConfidence == 72.5
              && reloaded.credentialsVersion == 0)

        // Verify init clamps pre-existing out-of-range UserDefaults value
        defaults.set(999.0, forKey: "alertMinConfidence")
        let clampedReload = AppSettings(defaults: defaults)
        check("AppSettings init clamps persisted out-of-range confidence", clampedReload.alertMinConfidence == 95.0)
    }
}

// MARK: - 2. JSONExtractor & LLMClient (All 4 Providers + Quirks + Redaction)

private func runPhase3JSONExtractorAndLLMClientTests() async {
    // JSONExtractor tests
    let cleanData = JSONExtractor.extractObject(from: #"{"ok": true, "n": 42}"#)
    check("JSONExtractor clean JSON", (cleanData.flatMap(jsonObject)?["n"] as? Int) == 42)

    let fencedJSON = """
    ```json
    {"votes": [{"expert": "trend", "score": 55}]}
    ```
    """
    let fencedData = JSONExtractor.extractObject(from: fencedJSON)
    check("JSONExtractor ```json fenced", ((fencedData.flatMap(jsonObject)?["votes"] as? [[String: Any]])?.count) == 1)

    let proseWrapped = "Sure! Here is the council decision:\n```\n{\"side\": \"long\", \"nested\": {\"x\": 1}}\n```\nLet me know if you need more."
    let proseData = JSONExtractor.extractObject(from: proseWrapped)
    check("JSONExtractor prose + fence + nested", (proseData.flatMap(jsonObject)?["side"] as? String) == "long")

    let trickyStrings = #"Preamble text {"msg": "braces {inside} and escaped \"}\" and slash \\", "nested": {"k": "v}"}, "ok": true} trailing"#
    let trickyData = JSONExtractor.extractObject(from: trickyStrings)
    let trickyObj = trickyData.flatMap(jsonObject)
    check("JSONExtractor braces & escaped quotes inside string literals",
          (trickyObj?["ok"] as? Bool) == true
          && (trickyObj?["msg"] as? String) == #"braces {inside} and escaped "}" and slash \"#,
          "msg=\(trickyObj?["msg"] ?? "nil")")

    let proseWithStrayBraces = #"Note {draft} followed by {"valid": true}"#
    let strayData = JSONExtractor.extractObject(from: proseWithStrayBraces)
    check("JSONExtractor skips non-JSON {note} before valid JSON",
          (strayData.flatMap(jsonObject)?["valid"] as? Bool) == true)

    check("JSONExtractor returns nil on truncated/unbalanced/missing JSON",
          JSONExtractor.extractObject(from: #"{"a": {"b": 1}"#) == nil
          && JSONExtractor.extractObject(from: #"{"a": "unclosed}"#) == nil
          && JSONExtractor.extractObject(from: "no braces here") == nil
          && JSONExtractor.extractObject(from: "   ") == nil)

    // Regression: single-line fence + secondary JSON in prose
    let singleLineFence = "```{\"primary\": true}```\nNote: example {\"wrong\": 1}"
    let singleLineData = JSONExtractor.extractObject(from: singleLineFence)
    let singleLineObj = singleLineData.flatMap(jsonObject)
    check("JSONExtractor single-line fence extracts primary JSON over trailing prose JSON",
          (singleLineObj?["primary"] as? Bool) == true && singleLineObj?["wrong"] == nil,
          "\(singleLineObj ?? [:])")

    let singleLineTagged = "```json {\"tagged\": 7}```\nNote: {\"wrong\": 2}"
    let singleLineTaggedObj = JSONExtractor.extractObject(from: singleLineTagged).flatMap(jsonObject)
    check("JSONExtractor single-line ```json fence extracts tagged JSON",
          (singleLineTaggedObj?["tagged"] as? Int) == 7 && singleLineTaggedObj?["wrong"] == nil)

    // Regression: multiple fences where first fence has unclosed `{` and second fence is valid ```json
    let multiFenceWithBrokenFirst = """
    Explanation:
    ```text
    pseudo-code: if (x > 0) { // unclosed brace in first block
    ```
    Final JSON:
    ```json
    {"votes": [{"expert": "trend", "score": 77}]}
    ```
    """
    let multiFenceObj = JSONExtractor.extractObject(from: multiFenceWithBrokenFirst).flatMap(jsonObject)
    check("JSONExtractor skips broken first fence & extracts valid second ```json fence",
          ((multiFenceObj?["votes"] as? [[String: Any]])?.first?["score"] as? Int) == 77)

    // Regression: fenced JSON containing literal ``` inside a JSON string with CRLF line endings
    let crlfFencedWithBackticks = "```json\r\n{\"code\": \"use ```foo``` here\", \"ok\": true}\r\n```"
    let crlfObj = JSONExtractor.extractObject(from: crlfFencedWithBackticks).flatMap(jsonObject)
    check("JSONExtractor preserves fenced JSON containing literal backticks & CRLF",
          (crlfObj?["ok"] as? Bool) == true && (crlfObj?["code"] as? String) == "use ```foo``` here")

    // Regression: non-JSON balanced braces must return nil, never invalid bytes
    check("JSONExtractor returns nil on non-JSON balanced braces",
          JSONExtractor.extractObject(from: "Hello {world} this is not JSON") == nil
          && JSONExtractor.extractObject(from: #"Note {draft} followed by {"votes": [{"expert": "trend""#) == nil)

    // Regression (Iter 3): unclosed EOF ```json fence beats earlier decoy JSON and survives earlier prose `{`
    let eofDecoyInput = "Example format: {\"example\": 0}\n\nFinal answer:\n```json\n{\"real\": 42}"
    let eofDecoyObj = JSONExtractor.extractObject(from: eofDecoyInput).flatMap(jsonObject)
    check("JSONExtractor unclosed EOF ```json fence beats earlier decoy JSON",
          (eofDecoyObj?["real"] as? Int) == 42 && eofDecoyObj?["example"] == nil,
          "\(eofDecoyObj ?? [:])")

    let eofProseBraceInput = "Scratchpad: if (x > 0) { // unclosed\n```json\n{\"real\": 99}"
    let eofProseBraceObj = JSONExtractor.extractObject(from: eofProseBraceInput).flatMap(jsonObject)
    check("JSONExtractor unclosed EOF ```json fence survives earlier unclosed prose brace",
          (eofProseBraceObj?["real"] as? Int) == 99,
          "\(eofProseBraceObj ?? [:])")

    check("JSONExtractor unclosed EOF fence with truncated JSON still returns nil",
          JSONExtractor.extractObject(from: "Final:\n```json\n{\"truncated\": 1") == nil)

    // Regression (Iter 3): single-line ```json fence containing literal ```x``` inside string value
    let singleLineInnerTicks = "Schema: {\"wrong\": 1}\n```json {\"code\": \"use ```x``` here\", \"ok\": true}```"
    let singleLineInnerObj = JSONExtractor.extractObject(from: singleLineInnerTicks).flatMap(jsonObject)
    check("JSONExtractor single-line ```json fence handles inner literal triple backticks",
          (singleLineInnerObj?["ok"] as? Bool) == true
          && (singleLineInnerObj?["code"] as? String) == "use ```x``` here"
          && singleLineInnerObj?["wrong"] == nil,
          "\(singleLineInnerObj ?? [:])")

    // Regression (Iter 3): prose + unfenced JSON containing literal ```{}``` inside string value
    let unfencedInnerTicks = "Here is the council result:\n{\"note\": \"Avoid ```{}``` empty blocks\", \"votes\": [1]}"
    let unfencedInnerObj = JSONExtractor.extractObject(from: unfencedInnerTicks).flatMap(jsonObject)
    check("JSONExtractor skips false inner ```{}``` inside unfenced JSON string value",
          (unfencedInnerObj?["note"] as? String) == "Avoid ```{}``` empty blocks"
          && (unfencedInnerObj?["votes"] as? [Int]) == [1],
          "\(unfencedInnerObj ?? [:])")

    // Regression (Iter 4): multi-inline fences, unclosed single-line EOF with inner backticks, & unfenced outer JSON with ```json
    let je3b2Input = #"Use ```{``` for braces, final: ```json {"real": 42}```"#
    let je3b2Obj = JSONExtractor.extractObject(from: je3b2Input).flatMap(jsonObject)
    check("JSONExtractor (JE-3b2) closes inline ```{``` and extracts later ```json {...}``` on same line",
          (je3b2Obj?["real"] as? Int) == 42, "\(je3b2Obj ?? [:])")

    let je3b2PairedInput = #"Use ```{``` and ```}``` for braces, final: ```json {"real": 42}```"#
    let je3b2PairedObj = JSONExtractor.extractObject(from: je3b2PairedInput).flatMap(jsonObject)
    check("JSONExtractor closes multiple non-JSON inline spans before ```json {...}``` on same line",
          (je3b2PairedObj?["real"] as? Int) == 42, "\(je3b2PairedObj ?? [:])")

    let je3b1Input = #"Bad example ```{"wrong": 1}``` vs final ```json {"real": 42}```"#
    let je3b1Obj = JSONExtractor.extractObject(from: je3b1Input).flatMap(jsonObject)
    check("JSONExtractor (JE-3b1) prefers ```json {...}``` over earlier untagged inline ```{...}``` on same line",
          (je3b1Obj?["real"] as? Int) == 42 && je3b1Obj?["wrong"] == nil, "\(je3b1Obj ?? [:])")

    let je3b1TrailingNote = #"Bad ```{"wrong": 1} note``` vs final ```json {"real": 42}```"#
    let je3b1TrailingObj = JSONExtractor.extractObject(from: je3b1TrailingNote).flatMap(jsonObject)
    check("JSONExtractor handles trailing text before closing ``` in first inline JSON fence",
          (je3b1TrailingObj?["real"] as? Int) == 42 && je3b1TrailingObj?["wrong"] == nil, "\(je3b1TrailingObj ?? [:])")

    let je3cInput = "Example: {\"wrong\": 1}\n```json {\"code\": \"use ```x``` here\", \"ok\": true}"
    let je3cObj = JSONExtractor.extractObject(from: je3cInput).flatMap(jsonObject)
    check("JSONExtractor (JE-3c) unclosed single-line EOF ```json fence preserves inner literal ```x```",
          (je3cObj?["ok"] as? Bool) == true
          && (je3cObj?["code"] as? String) == "use ```x``` here"
          && je3cObj?["wrong"] == nil,
          "\(je3cObj ?? [:])")

    let je3aInput = "Here is my analysis:\n{\"note\": \"Never wrap output in ```json tags\", \"real\": 42}\nSchema reminder: {\"decoy\": 0}"
    let je3aObj = JSONExtractor.extractObject(from: je3aInput).flatMap(jsonObject)
    check("JSONExtractor (JE-3a) skips phantom multi-line ```json inside unfenced outer JSON string value",
          (je3aObj?["real"] as? Int) == 42
          && (je3aObj?["note"] as? String) == "Never wrap output in ```json tags"
          && je3aObj?["decoy"] == nil,
          "\(je3aObj ?? [:])")

    // Regression (Iter 5 / JE-4o): multi-line ```json { starting on tag line after earlier decoy JSON
    let je4oSpaced = "Schema: {\"wrong\": 0}\n```json {\n  \"real\": 8\n}\n```"
    let je4oSpacedObj = JSONExtractor.extractObject(from: je4oSpaced).flatMap(jsonObject)
    let je4oTight = "Schema: {\"wrong\": 0}\n```json{\n  \"real\": 8\n}\n```"
    let je4oTightObj = JSONExtractor.extractObject(from: je4oTight).flatMap(jsonObject)
    check("JSONExtractor (JE-4o) extracts multi-line ```json { starting on tag line over earlier decoy",
          (je4oSpacedObj?["real"] as? Int) == 8 && je4oSpacedObj?["wrong"] == nil
          && (je4oTightObj?["real"] as? Int) == 8 && je4oTightObj?["wrong"] == nil,
          "spaced=\(je4oSpacedObj ?? [:]) tight=\(je4oTightObj ?? [:])")

    // Missing API key & empty model rejected BEFORE transport
    let zeroTransport = MockHTTPTransport { _ in (Data(), 200) }
    let zeroClient = LLMClient(transport: zeroTransport)
    do {
        _ = try await zeroClient.complete(LLMRequest(provider: .openai, model: "gpt-4.1-mini", apiKey: "   \n ", systemPrompt: "sys", userPrompt: "hi"))
        check("LLMClient rejects whitespace API key", false, "expected throw")
    } catch let err as AIError {
        check("LLMClient rejects whitespace API key with 0 transport calls",
              err == .missingAPIKey(.openai) && zeroTransport.callCount == 0, "\(err)")
    } catch {
        check("LLMClient rejects whitespace API key", false, "unexpected \(error)")
    }

    do {
        _ = try zeroClient.buildURLRequest(for: LLMRequest(provider: .gemini, model: "  ", apiKey: "AIzaTestKey", systemPrompt: "sys", userPrompt: "hi"))
        check("LLMClient rejects empty model", false)
    } catch let err as AIError {
        if case .badRequest = err { check("LLMClient rejects empty model", true) }
        else { check("LLMClient rejects empty model", false, "\(err)") }
    } catch {
        check("LLMClient rejects empty model", false, "\(error)")
    }

    // --- Provider 1: Gemini ---
    do {
        let req = LLMRequest(provider: .gemini, model: "models/gemini-2.5-flash", apiKey: "AIzaSecretGemKey99", systemPrompt: "Return JSON", userPrompt: "Analyze BTC", expectJSON: true, maxTokens: 1024, temperature: 0.3)
        let urlReq = try zeroClient.buildURLRequest(for: req)
        let urlStr = urlReq.url?.absoluteString ?? ""
        let bodyObj = urlReq.httpBody.flatMap(jsonObject)
        let genCfg = bodyObj?["generationConfig"] as? [String: Any]
        check("Gemini request strips models/, header key, NOT in URL",
              urlStr == "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent"
              && !urlStr.contains("AIzaSecretGemKey99")
              && urlReq.value(forHTTPHeaderField: "x-goog-api-key") == "AIzaSecretGemKey99"
              && (genCfg?["responseMimeType"] as? String) == "application/json"
              && (genCfg?["maxOutputTokens"] as? Int) == 1024
              && bodyObj?["systemInstruction"] != nil,
              urlStr)

        let gemOK = Data("""
        {
          "candidates": [{
            "finishReason": "STOP",
            "content": {
              "parts": [
                {"thought": true, "text": "internal chain of thought should be skipped"},
                {"text": "{\\"votes\\":"},
                {"text": " []}"}
              ]
            }
          }],
          "usageMetadata": {"promptTokenCount": 310, "candidatesTokenCount": 95}
        }
        """.utf8)
        let parsed = try zeroClient.parseResponse(data: gemOK, statusCode: 200, provider: .gemini, model: "models/gemini-2.5-flash")
        check("Gemini skips thought parts & parses usage",
              parsed.text == #"{"votes": []}"# && parsed.inputTokens == 310 && parsed.outputTokens == 95 && parsed.model == "gemini-2.5-flash",
              parsed.text)

        let gemSafety = Data("""
        {"candidates":[{"finishReason":"SAFETY","content":{"parts":[]}}]}
        """.utf8)
        var gotSafety = false
        do { _ = try zeroClient.parseResponse(data: gemSafety, statusCode: 200, provider: .gemini, model: "gemini-2.5-flash") }
        catch AIError.blocked { gotSafety = true }
        check("Gemini SAFETY finishReason throws .blocked", gotSafety)

        let gemPromptBlock = Data("""
        {"promptFeedback":{"blockReason":"PROHIBITED_CONTENT"}}
        """.utf8)
        var gotPromptBlock = false
        do { _ = try zeroClient.parseResponse(data: gemPromptBlock, statusCode: 200, provider: .gemini, model: "gemini-2.5-flash") }
        catch AIError.blocked { gotPromptBlock = true }
        check("Gemini promptFeedback.blockReason throws .blocked", gotPromptBlock)
    } catch {
        check("Gemini provider tests", false, "\(error)")
    }

    // --- Provider 2: OpenAI ---
    do {
        let stdReq = LLMRequest(provider: .openai, model: "gpt-4.1-mini", apiKey: "sk-openai-test", systemPrompt: "Return JSON", userPrompt: "Analyze", expectJSON: true, maxTokens: 1500, temperature: 0.25)
        let stdURL = try zeroClient.buildURLRequest(for: stdReq)
        let stdBody = stdURL.httpBody.flatMap(jsonObject)
        let rf = stdBody?["response_format"] as? [String: Any]
        check("OpenAI gpt-4.1-mini uses max_completion_tokens, response_format, and temperature",
              stdURL.url?.absoluteString == "https://api.openai.com/v1/chat/completions"
              && stdURL.value(forHTTPHeaderField: "Authorization") == "Bearer sk-openai-test"
              && (stdBody?["max_completion_tokens"] as? Int) == 1500
              && stdBody?["max_tokens"] == nil
              && (rf?["type"] as? String) == "json_object"
              && stdBody?["temperature"] != nil)

        // Reasoning models MUST omit temperature
        let reasoningModels = ["o1", "o1-mini", "o3", "o3-mini", "o4-mini", "gpt-5", "gpt-5-mini"]
        var allOmittedTemp = true
        for rm in reasoningModels {
            let r = LLMRequest(provider: .openai, model: rm, apiKey: "sk-openai-test", systemPrompt: "JSON", userPrompt: "Hi", expectJSON: true, maxTokens: 800, temperature: 0.2)
            let b = try zeroClient.buildURLRequest(for: r).httpBody.flatMap(jsonObject)
            if b?["temperature"] != nil { allOmittedTemp = false }
        }
        check("OpenAI omits temperature for o1/o3/o4/gpt-5* reasoning models", allOmittedTemp)

        let oaiResp = try zeroClient.parseResponse(data: Phase3Fixtures.openAIWrap(#"{"ok":1}"#, promptTokens: 500, completionTokens: 120), statusCode: 200, provider: .openai, model: "gpt-4.1-mini")
        check("OpenAI parseResponse content & usage", oaiResp.text == #"{"ok":1}"# && oaiResp.inputTokens == 500 && oaiResp.outputTokens == 120)

        let oaiFilter = Data("""
        {"choices":[{"finish_reason":"content_filter","message":{"role":"assistant","content":""}}]}
        """.utf8)
        var gotFilter = false
        do { _ = try zeroClient.parseResponse(data: oaiFilter, statusCode: 200, provider: .openai, model: "gpt-4.1-mini") }
        catch AIError.blocked { gotFilter = true }
        check("OpenAI content_filter throws .blocked", gotFilter)
    } catch {
        check("OpenAI provider tests", false, "\(error)")
    }

    // --- Provider 3: Anthropic ---
    do {
        let antReq = LLMRequest(provider: .anthropic, model: "claude-sonnet-4-5", apiKey: "sk-ant-test", systemPrompt: "System JSON", userPrompt: "User prompt", expectJSON: true, maxTokens: 2048, temperature: 0.2)
        let antURL = try zeroClient.buildURLRequest(for: antReq)
        let antBody = antURL.httpBody.flatMap(jsonObject)
        check("Anthropic headers, top-level system, max_tokens, no response_format",
              antURL.url?.absoluteString == "https://api.anthropic.com/v1/messages"
              && antURL.value(forHTTPHeaderField: "x-api-key") == "sk-ant-test"
              && antURL.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01"
              && (antBody?["system"] as? String) == "System JSON"
              && (antBody?["max_tokens"] as? Int) == 2048
              && antBody?["response_format"] == nil)

        let antMulti = Data("""
        {
          "model": "claude-sonnet-4-5",
          "content": [
            {"type": "thinking", "thinking": "ignore me"},
            {"type": "text", "text": "{\\"votes\\": "},
            {"type": "text", "text": "[]}"}
          ],
          "usage": {"input_tokens": 250, "output_tokens": 80}
        }
        """.utf8)
        let antParsed = try zeroClient.parseResponse(data: antMulti, statusCode: 200, provider: .anthropic, model: "claude-sonnet-4-5")
        check("Anthropic concatenates all text blocks & parses usage",
              antParsed.text == #"{"votes": []}"# && antParsed.inputTokens == 250 && antParsed.outputTokens == 80)

        let ant529 = Data("""
        {"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}
        """.utf8)
        var got529 = false
        do { _ = try zeroClient.parseResponse(data: ant529, statusCode: 529, provider: .anthropic, model: "claude-sonnet-4-5") }
        catch AIError.serverError(let code, _) { got529 = (code == 529) }
        check("Anthropic HTTP 529 overloaded maps to .serverError(529, ...)", got529)
    } catch {
        check("Anthropic provider tests", false, "\(error)")
    }

    // --- Provider 4: OpenRouter ---
    do {
        let orReq = LLMRequest(provider: .openrouter, model: "google/gemini-2.5-flash", apiKey: "sk-or-test", systemPrompt: "Sys", userPrompt: "Prompt", expectJSON: true, maxTokens: 1200, temperature: 0.2)
        let orURL = try zeroClient.buildURLRequest(for: orReq)
        let orBody = orURL.httpBody.flatMap(jsonObject)
        check("OpenRouter headers (HTTP-Referer, X-Title), max_tokens, no forced response_format",
              orURL.url?.absoluteString == "https://openrouter.ai/api/v1/chat/completions"
              && orURL.value(forHTTPHeaderField: "Authorization") == "Bearer sk-or-test"
              && orURL.value(forHTTPHeaderField: "HTTP-Referer") == "https://github.com/ryderxyz911-hash/apex-signals"
              && orURL.value(forHTTPHeaderField: "X-Title") == "Apex Signals"
              && (orBody?["max_tokens"] as? Int) == 1200
              && orBody?["response_format"] == nil)

        // HTTP 200 with root "error" object MUST throw!
        let or200RateLimit = Data("""
        {"error":{"code":429,"message":"Upstream rate limit exceeded. Try again in 15s"}}
        """.utf8)
        var gotOR200Err = false
        do { _ = try zeroClient.parseResponse(data: or200RateLimit, statusCode: 200, provider: .openrouter, model: "google/gemini-2.5-flash") }
        catch AIError.rateLimited(let retry) { gotOR200Err = (retry == 15) }
        check("OpenRouter HTTP 200 root error detected (.rateLimited(15))", gotOR200Err)

        let or200ServerErr = Data("""
        {"error":{"code":502,"message":"Upstream provider crashed"}}
        """.utf8)
        var gotOR502 = false
        do { _ = try zeroClient.parseResponse(data: or200ServerErr, statusCode: 200, provider: .openrouter, model: "google/gemini-2.5-flash") }
        catch AIError.serverError(let code, _) { gotOR502 = (code == 502) }
        check("OpenRouter HTTP 200 root 502 error detected", gotOR502)
    } catch {
        check("OpenRouter provider tests", false, "\(error)")
    }

    // --- HTTP Error Mapping & Secret Key Redaction ---
    do {
        let secretKey = "sk-super-secret-leak-test-987654"
        let leakyHTTPTransport = MockHTTPTransport { _ in
            let body = Data("{\"error\":{\"message\":\"Invalid key \(secretKey) rejected\"}}".utf8)
            return (body, 401)
        }
        let leakyClient = LLMClient(transport: leakyHTTPTransport)
        do {
            _ = try await leakyClient.complete(LLMRequest(provider: .openai, model: "gpt-4.1-mini", apiKey: secretKey, systemPrompt: "s", userPrompt: "u"))
            check("LLMClient redacts key on HTTP 401", false)
        } catch let err as AIError {
            let desc = err.localizedDescription
            let isUnauth: Bool = { if case .unauthorized = err { return true }; return false }()
            check("LLMClient maps 401 -> .unauthorized & redacts API key",
                  isUnauth && !desc.contains(secretKey) && desc.contains("[REDACTED]"), desc)
        }

        let leakyNetTransport = MockHTTPTransport { _ in
            throw NSError(domain: "Net", code: -1001, userInfo: [NSLocalizedDescriptionKey: "Timeout sending \(secretKey)"])
        }
        let leakyNetClient = LLMClient(transport: leakyNetTransport)
        do {
            _ = try await leakyNetClient.complete(LLMRequest(provider: .gemini, model: "gemini-2.5-flash", apiKey: secretKey, systemPrompt: "s", userPrompt: "u"))
            check("LLMClient redacts key on transport error", false)
        } catch let err as AIError {
            let desc = err.localizedDescription
            let isNet: Bool = { if case .network = err { return true }; return false }()
            check("LLMClient maps transport error -> .network & redacts key",
                  isNet && !desc.contains(secretKey) && desc.contains("[REDACTED]"), desc)
        }

        var got404 = false
        do { _ = try zeroClient.parseResponse(data: Data("{\"error\":{\"message\":\"Model missing\"}}".utf8), statusCode: 404, provider: .openai, model: "bad-model") }
        catch AIError.modelNotFound { got404 = true }
        check("LLMClient maps HTTP 404 -> .modelNotFound", got404)

        // Regression: "error": null (NSNull) on HTTP 200 across all 4 providers MUST succeed
        let gemNullErr = Data("""
        {"error":null,"candidates":[{"finishReason":"STOP","content":{"parts":[{"text":"{\\"ok\\":1}"}]}}]}
        """.utf8)
        let oaiNullErr = Data("""
        {"error":null,"choices":[{"finish_reason":"stop","message":{"role":"assistant","content":"{\\"ok\\":2}"}}]}
        """.utf8)
        let antNullErr = Data("""
        {"error":null,"type":"message","content":[{"type":"text","text":"{\\"ok\\":3}"}]}
        """.utf8)
        let orNullErr = Data("""
        {"error":null,"choices":[{"finish_reason":"stop","message":{"role":"assistant","content":"{\\"ok\\":4}"}}]}
        """.utf8)
        let rGem = try zeroClient.parseResponse(data: gemNullErr, statusCode: 200, provider: .gemini, model: "gemini-2.5-flash")
        let rOai = try zeroClient.parseResponse(data: oaiNullErr, statusCode: 200, provider: .openai, model: "gpt-4.1-mini")
        let rAnt = try zeroClient.parseResponse(data: antNullErr, statusCode: 200, provider: .anthropic, model: "claude-sonnet-4-5")
        let rOr = try zeroClient.parseResponse(data: orNullErr, statusCode: 200, provider: .openrouter, model: "google/gemini-2.5-flash")
        check("LLMClient ignores JSON \"error\": null across all 4 providers on HTTP 200",
              rGem.text == #"{"ok":1}"# && rOai.text == #"{"ok":2}"#
              && rAnt.text == #"{"ok":3}"# && rOr.text == #"{"ok":4}"#)

        // Regression: HTTP 400 with "error": null falls back to root "message"
        var got400FallbackMsg = ""
        do {
            _ = try zeroClient.parseResponse(
                data: Data(#"{"error":null,"message":"Specific upstream detail"}"#.utf8),
                statusCode: 400, provider: .openrouter, model: "google/gemini-2.5-flash"
            )
        } catch AIError.badRequest(let msg) {
            got400FallbackMsg = msg
        }
        check("LLMClient HTTP 400 with \"error\": null falls back to root \"message\"",
              got400FallbackMsg == "Specific upstream detail", got400FallbackMsg)

        // Regression: OpenRouter message.refusal maps to AIError.blocked
        let orRefusal = Data("""
        {"choices":[{"finish_reason":"stop","message":{"role":"assistant","content":null,"refusal":"Cannot fulfill policy request"}}]}
        """.utf8)
        var gotORRefusal = ""
        do {
            _ = try zeroClient.parseResponse(data: orRefusal, statusCode: 200, provider: .openrouter, model: "openai/gpt-4.1-mini")
        } catch AIError.blocked(let reason) {
            gotORRefusal = reason
        }
        check("OpenRouter message.refusal throws AIError.blocked",
              gotORRefusal == "Cannot fulfill policy request", gotORRefusal)

        // Regression: Secret redaction BEFORE 300-char / 512-byte truncation (JSON + raw error body)
        let boundarySecret = "sk-adversarial-SECRET-KEY-9988776655"
        let jsonStraddleTransport = MockHTTPTransport { _ in
            let msg = String(repeating: "A", count: 290) + boundarySecret + " trailing"
            return (Data("{\"error\":{\"message\":\"\(msg)\"}}".utf8), 500)
        }
        let jsonStraddleClient = LLMClient(transport: jsonStraddleTransport)
        do {
            _ = try await jsonStraddleClient.complete(LLMRequest(provider: .openai, model: "gpt-4.1-mini", apiKey: boundarySecret, systemPrompt: "s", userPrompt: "u"))
            check("LLMClient redacts JSON secret straddling char 300", false)
        } catch let err as AIError {
            let desc = err.localizedDescription
            check("LLMClient redacts JSON secret straddling char 300 before truncation",
                  !desc.contains("sk-adversa") && !desc.contains(boundarySecret) && desc.contains("[REDACTED]"), desc)
        }

        let rawStraddleTransport = MockHTTPTransport { _ in
            let raw = String(repeating: "B", count: 285) + boundarySecret + String(repeating: "C", count: 220) + boundarySecret + " end"
            return (Data(raw.utf8), 502)
        }
        let rawStraddleClient = LLMClient(transport: rawStraddleTransport)
        do {
            _ = try await rawStraddleClient.complete(LLMRequest(provider: .openrouter, model: "google/gemini-2.5-flash", apiKey: boundarySecret, systemPrompt: "s", userPrompt: "u"))
            check("LLMClient redacts raw body secret straddling char 300 & byte 512", false)
        } catch let err as AIError {
            let desc = err.localizedDescription
            check("LLMClient redacts raw body secret straddling char 300 before truncation",
                  !desc.contains("sk-adversa") && !desc.contains(boundarySecret) && desc.contains("[REDACTED]"), desc)
        }

        // Regression: LLMClient.redact handles RFC 3986, URLQueryItem, lowercase & mixed-case %xx percent encoding
        let specialSecret = "tok=secret&part=42:end"
        let rfcEncoded = "https://example.com/?k=tok%3Dsecret%26part%3D42%3Aend&x=1"
        let lowerEncoded = "https://example.com/?k=tok%3dsecret%26part%3d42%3aend&x=1"
        let mixedEncoded = "https://example.com/?k=tok%3dsecret%26part%3D42%3aend&x=1"
        let mixedAmpSecret = "key=&val:9"
        let mixedAmpInput = "err key%3d%26val%3a9 and KEY%3D%26VAL%3A9"
        let redactedRFC = LLMClient.redact(rfcEncoded, secret: specialSecret)
        let redactedLower = LLMClient.redact(lowerEncoded, secret: specialSecret)
        let redactedMixed = LLMClient.redact(mixedEncoded, secret: specialSecret)
        let redactedMixedAmp = LLMClient.redact(mixedAmpInput, secret: mixedAmpSecret)
        check("LLMClient.redact scrubs RFC 3986, lowercase & mixed-case %xx escapes while keeping literals case-sensitive",
              !redactedRFC.contains("secret") && redactedRFC.contains("k=[REDACTED]")
              && !redactedLower.contains("secret") && redactedLower.contains("k=[REDACTED]")
              && !redactedMixed.contains("secret") && redactedMixed.contains("k=[REDACTED]")
              && redactedMixedAmp == "err [REDACTED] and KEY%3D%26VAL%3A9",
              "rfc=\(redactedRFC) lower=\(redactedLower) mixed=\(redactedMixed) amp=\(redactedMixedAmp)")

        // Regression (Iter 3): 65KB leading whitespace padding before secret straddling byte 65,536
        let wsPadTransport = MockHTTPTransport { _ in
            let body = String(repeating: " ", count: 65_526) + boundarySecret + " trailing gateway error"
            return (Data(body.utf8), 502)
        }
        let wsPadClient = LLMClient(transport: wsPadTransport)
        do {
            _ = try await wsPadClient.complete(LLMRequest(provider: .openai, model: "gpt-4.1-mini", apiKey: boundarySecret, systemPrompt: "s", userPrompt: "u"))
            check("LLMClient redacts 65KB whitespace-padded HTTP 502 secret", false)
        } catch let err as AIError {
            let desc = err.localizedDescription
            check("LLMClient drops leading whitespace before 65KB slice & redacts HTTP 502 secret",
                  !desc.contains("sk-adversa") && !desc.contains(boundarySecret) && desc.contains("[REDACTED]"), desc)
        }

        // Regression (Iter 4 & 5): Multi-byte Unicode whitespace straddling 64KB boundary (U+3000, U+2003, U+200B, odd U+00A0 + ASCII) + 198KB all-whitespace
        let unicodePadCases: [(String, String)] = [
            ("U+3000 x 43687", String(repeating: "\u{3000}", count: 43_687) + boundarySecret + " trailing"),
            ("U+2003 x 43686", String(repeating: "\u{2003}", count: 43_686) + boundarySecret + " trailing"),
            ("U+200B x 21842", String(repeating: "\u{200B}", count: 21_842) + boundarySecret + " trailing"),
            ("odd U+00A0 + 65520 spaces", "\u{00A0} " + String(repeating: "\u{00A0}", count: 32_767) + String(repeating: " ", count: 65_520) + boundarySecret + " trailing"),
            ("straddling U+00A0 + spaces", "\u{00A0}" + String(repeating: " ", count: 65_533) + "\u{00A0}" + String(repeating: " ", count: 65_524) + boundarySecret + " trailing")
        ]
        for (label, rawBody) in unicodePadCases {
            let uniTransport = MockHTTPTransport { _ in (Data(rawBody.utf8), 502) }
            let uniClient = LLMClient(transport: uniTransport)
            do {
                _ = try await uniClient.complete(LLMRequest(provider: .openai, model: "gpt-4.1-mini", apiKey: boundarySecret, systemPrompt: "s", userPrompt: "u"))
                check("LLMClient redacts HTTP 502 secret after \(label)", false)
            } catch let err as AIError {
                let desc = err.localizedDescription
                check("LLMClient redacts HTTP 502 secret after \(label)",
                      !desc.contains("sk-adversa") && !desc.contains(boundarySecret) && desc.contains("[REDACTED]"), desc)
            }
        }

        let allIdeographicData = Data(String(repeating: "\u{3000}", count: 66_000).utf8)
        let slicedAllWS = LLMClient.leadingNonWhitespaceSlice(of: allIdeographicData)
        check("LLMClient.leadingNonWhitespaceSlice returns empty Data on 198KB all-U+3000",
              slicedAllWS.isEmpty, "bytes=\(slicedAllWS.count)")

        let allWS502Transport = MockHTTPTransport { _ in (allIdeographicData, 502) }
        let allWS502Client = LLMClient(transport: allWS502Transport)
        do {
            _ = try await allWS502Client.complete(LLMRequest(provider: .openai, model: "gpt-4.1-mini", apiKey: boundarySecret, systemPrompt: "s", userPrompt: "u"))
            check("LLMClient 198KB all-U+3000 HTTP 502 returns empty detail without U+FFFD", false)
        } catch AIError.serverError(let code, let detail) {
            check("LLMClient 198KB all-U+3000 HTTP 502 returns empty detail without U+FFFD",
                  code == 502 && detail.isEmpty && !detail.contains("\u{FFFD}"), "code=\(code) detail=\(detail.debugDescription)")
        }

        let allZWSPData = Data(String(repeating: "\u{200B}", count: 66_000).utf8)
        let slicedAllZWSP = LLMClient.leadingNonWhitespaceSlice(of: allZWSPData)
        check("LLMClient.leadingNonWhitespaceSlice returns empty Data on 198KB all-U+200B",
              slicedAllZWSP.isEmpty, "bytes=\(slicedAllZWSP.count)")

        let allZWSP502Transport = MockHTTPTransport { _ in (allZWSPData, 502) }
        let allZWSP502Client = LLMClient(transport: allZWSP502Transport)
        do {
            _ = try await allZWSP502Client.complete(LLMRequest(provider: .openai, model: "gpt-4.1-mini", apiKey: boundarySecret, systemPrompt: "s", userPrompt: "u"))
            check("LLMClient 198KB all-U+200B HTTP 502 returns empty detail without U+FFFD", false)
        } catch AIError.serverError(let code, let detail) {
            check("LLMClient 198KB all-U+200B HTTP 502 returns empty detail without U+FFFD",
                  code == 502 && detail.isEmpty && !detail.contains("\u{FFFD}"), "code=\(code) detail=\(detail.debugDescription)")
        }
    } catch {
        check("LLMClient error redaction tests", false, "\(error)")
    }
}

// MARK: - 3. NewsClient (CryptoPanic + CoinDesk CDATA RSS + Cointelegraph RSS + Fallback)

private func runPhase3NewsClientTests() async {
    let cryptoPanicJSON = Data("""
    {
      "results": [
        {
          "id": 1001,
          "title": "Bitcoin spot ETFs record $650M daily net inflow",
          "url": "https://example.com/btc-etf",
          "published_at": "2026-12-15T12:00:00Z",
          "source": {"title": "CoinDesk"},
          "currencies": [{"code": "BTC"}],
          "votes": {"positive": 18, "negative": 2}
        },
        {
          "id": 1002,
          "title": "Macro risk-off hits altcoin liquidity",
          "url": "https://example.com/macro",
          "published_at": "2026-12-15T11:30:00Z",
          "source": {"title": "The Block"},
          "currencies": [],
          "votes": {"positive": 1, "negative": 9}
        }
      ]
    }
    """.utf8)

    do {
        let parsedCP = try NewsClient.parseCryptoPanic(data: cryptoPanicJSON, baseSymbol: "BTC")
        check("NewsClient parseCryptoPanic count, currencies, sentiment",
              parsedCP.count == 2
              && parsedCP[0].currencies == ["BTC"]
              && parsedCP[0].sentimentHint == "bullish"
              && parsedCP[0].publishedAt != nil
              && parsedCP[1].sentimentHint == "bearish")
    } catch {
        check("NewsClient parseCryptoPanic", false, "\(error)")
    }

    let coinDeskCDATAXML = Data("""
    <?xml version="1.0" encoding="UTF-8"?>
    <rss version="2.0"><channel><title>CoinDesk</title>
      <item>
        <title><![CDATA[Bitcoin Breaks Key Resistance as Institutional Flows Surge]]></title>
        <link>https://coindesk.com/btc-breakout</link>
        <guid>cd-1</guid>
        <pubDate>Tue, 15 Dec 2026 10:00:00 +0000</pubDate>
      </item>
      <item>
        <title><![CDATA[Global Central Banks Signal Steady Rates]]></title>
        <link>https://coindesk.com/macro-rates</link>
        <guid>cd-2</guid>
        <pubDate>Tue, 15 Dec 2026 11:00:00 +0000</pubDate>
      </item>
    </channel></rss>
    """.utf8)

    let cdItems = NewsClient.parseRSS(data: coinDeskCDATAXML, sourceName: "CoinDesk", baseSymbol: "BTC")
    check("NewsClient parseRSS handles CDATA + RFC2822 dates + BTC match",
          cdItems.count == 2
          && cdItems[0].title == "Bitcoin Breaks Key Resistance as Institutional Flows Surge"
          && cdItems[0].currencies.contains("BTC")
          && cdItems[0].publishedAt != nil
          && !cdItems[1].currencies.contains("BTC"),
          "n=\(cdItems.count) first=\(cdItems.first?.title ?? "nil")")

    let coinTelegraphPlainXML = Data("""
    <?xml version="1.0" encoding="UTF-8"?>
    <rss version="2.0"><channel><title>Cointelegraph</title>
      <item>
        <title>Bitcoin Breaks Key Resistance as Institutional Flows Surge</title>
        <link>https://cointelegraph.com/dup-btc</link>
        <pubDate>Tue, 15 Dec 2026 10:05:00 +0000</pubDate>
      </item>
      <item>
        <title>New Solution for DeFi Custody &amp; Security</title>
        <link>https://cointelegraph.com/sol-word-boundary</link>
        <pubDate>Tue, 15 Dec 2026 12:00:00 +0000</pubDate>
      </item>
    </channel></rss>
    """.utf8)

    let ctItems = NewsClient.parseRSS(data: coinTelegraphPlainXML, sourceName: "Cointelegraph", baseSymbol: "SOL")
    check("NewsClient parseRSS plain XML decodes entities & enforces word boundaries (Solution != SOL)",
          ctItems.count == 2
          && ctItems[1].title == "New Solution for DeFi Custody & Security"
          && !ctItems[1].currencies.contains("SOL"))

    // Primary CryptoPanic success
    let cpTransport = MockHTTPTransport { req in
        if req.url?.host == "cryptopanic.com" {
            return (cryptoPanicJSON, 200)
        }
        return (Data(), 500)
    }
    let cpClient = NewsClient(transport: cpTransport)
    let cpFeed = await cpClient.fetchHeadlines(symbol: "BTCUSDT", cryptoPanicToken: "cp-token-abc", maxItems: 5)
    check("NewsClient uses CryptoPanic primary when token succeeds",
          cpFeed.sourceName == "CryptoPanic" && cpFeed.warning == nil && cpFeed.headlines.count == 2 && cpTransport.callCount == 1)

    // CryptoPanic fails -> automatic RSS fallback with explicit RSS Accept header, dedup, and relevance priority
    let fallbackTransport = MockHTTPTransport { req in
        let host = req.url?.host ?? ""
        if host == "cryptopanic.com" {
            return (Data("{\"detail\":\"invalid token\"}".utf8), 403)
        }
        if host.contains("coindesk.com") {
            return (coinDeskCDATAXML, 200)
        }
        if host.contains("cointelegraph.com") {
            return (coinTelegraphPlainXML, 200)
        }
        return (Data(), 404)
    }
    let fbClient = NewsClient(transport: fallbackTransport)
    let fbFeed = await fbClient.fetchHeadlines(symbol: "BTCUSDT", cryptoPanicToken: "cp-secret-xyz", maxItems: 10)
    let rssAcceptOK = fallbackTransport.recordedRequests
        .filter { ($0.url?.host ?? "").contains("coindesk") || ($0.url?.host ?? "").contains("cointelegraph") }
        .allSatisfy { ($0.value(forHTTPHeaderField: "Accept") ?? "").contains("application/rss+xml") }
    check("NewsClient CryptoPanic failure falls back to RSS, sets Accept, deduplicates & prioritizes BTC",
          fbFeed.headlines.count == 3
          && fbFeed.headlines.first?.currencies.contains("BTC") == true
          && fbFeed.sourceName.contains("RSS")
          && fbFeed.warning != nil
          && !(fbFeed.warning ?? "").contains("cp-secret-xyz")
          && rssAcceptOK,
          "n=\(fbFeed.headlines.count) first=\(fbFeed.headlines.first?.title ?? "nil") warn=\(fbFeed.warning ?? "nil")")

    // All sources fail -> non-fatal graceful degradation with redacted token
    let allFailTransport = MockHTTPTransport { _ in
        throw NSError(domain: "Net", code: -1009, userInfo: [NSLocalizedDescriptionKey: "Offline for cp-leak-token-777"])
    }
    let failClient = NewsClient(transport: allFailTransport)
    let emptyFeed = await failClient.fetchHeadlines(symbol: "ETHUSDT", cryptoPanicToken: "cp-leak-token-777", maxItems: 5)
    check("NewsClient all-fail returns empty non-fatal result & redacts token",
          emptyFeed.headlines.isEmpty
          && emptyFeed.sourceName == "Unavailable"
          && emptyFeed.warning != nil
          && !(emptyFeed.warning ?? "").contains("cp-leak-token-777"),
          emptyFeed.warning ?? "nil")

    // Regression: URLQueryItem-encoded cryptoPanicToken with `=` & `&` MUST be redacted from warnings
    let specialCPToken = "tok=secret&part=42"
    let urlEchoTransport = MockHTTPTransport { req in
        throw NSError(domain: "Net", code: -1001, userInfo: [
            NSLocalizedDescriptionKey: "Failed GET \(req.url?.absoluteString ?? "")"
        ])
    }
    let urlEchoClient = NewsClient(transport: urlEchoTransport)
    let urlEchoFeed = await urlEchoClient.fetchHeadlines(symbol: "BTCUSDT", cryptoPanicToken: specialCPToken, maxItems: 5)
    let urlEchoWarn = urlEchoFeed.warning ?? ""
    check("NewsClient redacts URLQueryItem-encoded cryptoPanicToken (= and &) in warning",
          !urlEchoWarn.contains("tok%3D") && !urlEchoWarn.contains("secret")
          && !urlEchoWarn.contains("part%3D42") && urlEchoWarn.contains("auth_token=[REDACTED]"),
          urlEchoWarn)

    // Regression: 1000* meme prefix stripped in CryptoPanic `currencies` query param
    let memeTransport = MockHTTPTransport { req in
        if req.url?.host == "cryptopanic.com" {
            return (cryptoPanicJSON, 200)
        }
        return (Data(), 500)
    }
    let memeClient = NewsClient(transport: memeTransport)
    _ = await memeClient.fetchHeadlines(symbol: "1000PEPEUSDT", cryptoPanicToken: "cp-meme-tok", maxItems: 5)
    let memeQuery = memeTransport.lastRequest?.url?.query ?? ""
    check("NewsClient strips 1000 prefix for CryptoPanic currencies query (1000PEPEUSDT -> PEPE)",
          memeQuery.contains("currencies=PEPE") && !memeQuery.contains("currencies=1000PEPE"),
          memeQuery)

    // Regression (Iter 3): 10000* and 1000000* perpetual multipliers strip cleanly while numeric bases stay intact
    _ = await memeClient.fetchHeadlines(symbol: "10000SATSUSDT", cryptoPanicToken: "cp-meme-tok", maxItems: 5)
    let satsQuery = memeTransport.lastRequest?.url?.query ?? ""
    _ = await memeClient.fetchHeadlines(symbol: "1000000MOGUSDT", cryptoPanicToken: "cp-meme-tok", maxItems: 5)
    let mogQuery = memeTransport.lastRequest?.url?.query ?? ""
    _ = await memeClient.fetchHeadlines(symbol: "1000USDT", cryptoPanicToken: "cp-meme-tok", maxItems: 5)
    let num1000Query = memeTransport.lastRequest?.url?.query ?? ""
    _ = await memeClient.fetchHeadlines(symbol: "10000USDT", cryptoPanicToken: "cp-meme-tok", maxItems: 5)
    let num10000Query = memeTransport.lastRequest?.url?.query ?? ""
    check("NewsClient strips 10000*/1000000* multipliers & preserves numeric bases (1000USDT/10000USDT)",
          satsQuery.contains("currencies=SATS") && !satsQuery.contains("currencies=0SATS")
          && mogQuery.contains("currencies=MOG") && !mogQuery.contains("currencies=000MOG")
          && num1000Query.contains("currencies=1000")
          && num10000Query.contains("currencies=10000"),
          "sats=\(satsQuery) mog=\(mogQuery) 1000=\(num1000Query) 10000=\(num10000Query)")

    // Regression (Iter 3): non-finite CryptoPanic vote strings never trap Double->Int conversion
    let nanVotesCP = Data("""
    {"results":[{"id":77,"title":"BTC update","source":{"title":"Test"},"currencies":[{"code":"BTC"}],"votes":{"positive":"nan","negative":"inf"}}]}
    """.utf8)
    let nanVotesParsed = (try? NewsClient.parseCryptoPanic(data: nanVotesCP, baseSymbol: "BTC")) ?? []
    check("NewsClient.parseCryptoPanic guards non-finite vote strings safely",
          nanVotesParsed.count == 1 && nanVotesParsed[0].sentimentHint == nil)

    // Regression: maxItems <= 0 returns empty result with 0 transport calls
    let zeroMaxTransport = MockHTTPTransport { _ in (coinDeskCDATAXML, 200) }
    let zeroMaxClient = NewsClient(transport: zeroMaxTransport)
    let resZero = await zeroMaxClient.fetchHeadlines(symbol: "BTCUSDT", cryptoPanicToken: "cp-tok", maxItems: 0)
    let resNeg = await zeroMaxClient.fetchHeadlines(symbol: "BTCUSDT", cryptoPanicToken: "cp-tok", maxItems: -5)
    check("NewsClient maxItems <= 0 returns [] with 0 network calls",
          resZero.headlines.isEmpty && resZero.sourceName == "None" && resZero.warning == nil
          && resNeg.headlines.isEmpty && resNeg.sourceName == "None" && resNeg.warning == nil
          && zeroMaxTransport.callCount == 0)

    // Regression: &amp;lt; is NOT double-decoded into <, and detected currencies are deterministically ordered
    let entityAndOrderXML = Data("""
    <?xml version="1.0" encoding="UTF-8"?>
    <rss version="2.0"><channel><title>CoinDesk</title>
      <item>
        <title><![CDATA[Solana, Ethereum &amp; Bitcoin: &amp;lt;tag&amp;gt; Guide]]></title>
        <link>https://coindesk.com/order</link>
        <pubDate>Tue, 15 Dec 2026 12:00:00 +0000</pubDate>
      </item>
    </channel></rss>
    """.utf8)
    let entityItems = NewsClient.parseRSS(data: entityAndOrderXML, sourceName: "CoinDesk", baseSymbol: "AVAX")
    check("NewsClient decodeHTMLEntities avoids double-decoding &amp;lt; and sorts detected currencies deterministically",
          entityItems.count == 1
          && entityItems[0].title == "Solana, Ethereum & Bitcoin: &lt;tag&gt; Guide"
          && entityItems[0].currencies == ["BTC", "ETH", "SOL"],
          "title=\(entityItems.first?.title ?? "nil") cur=\(entityItems.first?.currencies ?? [])")
}

// MARK: - 4. AICouncilService, News Adaptive Weights, and CouncilRunner

private func runPhase3AICouncilAndRunnerTests() async {
    let bullBundle = Phase3Fixtures.makeBullishBundle(startTime: 1_700_000_000)
    let bullCtx = Phase3Fixtures.makeBullContext()
    let bullHTF = Phase3Fixtures.makeAlignedBullHTF()
    let quantBaseline = QuantCouncilEngine.evaluate(
        symbol: "BTCUSDT", market: .futures, timeframe: .m15,
        bundle: bullBundle, context: bullCtx, htfConfirmations: bullHTF
    )

    // Verify compact prompt includes "JSON" and stays compact (never dumps raw 240-bar array)
    let sysPrompt = AICouncilService.buildSystemPrompt(enabledDirectionalExperts: Expert.allCases.filter { !$0.hasVeto })
    let sampleNews = NewsFeedResult(headlines: [
        NewsHeadline(id: "1", title: "Bitcoin ETF inflows surge", source: "CoinDesk", url: nil, publishedAt: Date(), currencies: ["BTC"], sentimentHint: "bullish")
    ], sourceName: "CoinDesk RSS", warning: nil)
    let usrPrompt = AICouncilService.buildUserPrompt(
        symbol: "BTCUSDT", market: .futures, timeframe: .m15,
        bundle: bullBundle, context: bullCtx, htfConfirmations: bullHTF,
        quantBaseline: quantBaseline, enabledDirectionalExperts: Expert.allCases.filter { !$0.hasVeto },
        newsResult: sampleNews
    )
    check("AICouncil prompt includes JSON & stays compact",
          sysPrompt.contains("JSON") && usrPrompt.contains("JSON")
          && usrPrompt.contains("INDICATORS:") && usrPrompt.contains("MARKET_CONTEXT:")
          && usrPrompt.contains("NEWS_HEADLINES") && usrPrompt.count < 4000,
          "usrLen=\(usrPrompt.count)")

    // Regression (Iter 3): AICouncilService.buildUserPrompt guards non-finite quantBaseline confidence/rawScore
    let nanBaseline = Phase3Fixtures.makeActionableSignal(confidence: .nan, rawScore: .infinity)
    let nanPrompt = AICouncilService.buildUserPrompt(
        symbol: "BTCUSDT", market: .futures, timeframe: .m15,
        bundle: bullBundle, context: bullCtx, htfConfirmations: bullHTF,
        quantBaseline: nanBaseline, enabledDirectionalExperts: [.trend],
        newsResult: sampleNews
    )
    check("AICouncilService.buildUserPrompt guards NaN/Infinity quantBaseline without crashing",
          nanPrompt.contains("conf=0%") && nanPrompt.contains("raw=+0"))

    // Mock LLM returning fenced JSON with out-of-range score/confidence AND an attempted `.risk` override!
    let mockLLMResponseText = """
    ```json
    {
      "votes": [
        {"expert": "trend", "score": 160, "confidence": 1.8, "reasons": ["Strong uptrend"], "metrics": {"EMA": "Bullish"}},
        {"expert": "momentum", "score": 72, "confidence": 0.85, "reasons": ["RSI healthy"]},
        {"expert": "priceAction", "score": 65, "confidence": 0.75, "reasons": ["Bullish BOS"]},
        {"expert": "volume", "score": 58, "confidence": 0.70, "reasons": ["Buy volume"]},
        {"expert": "sentiment", "score": 60, "confidence": 0.80, "reasons": ["Negative funding + fear"]},
        {"expert": "volatility", "score": 50, "confidence": 0.65, "reasons": ["Expansion"]},
        {"expert": "news", "score": -145, "confidence": -0.4, "reasons": ["Short-term macro caution"]},
        {"expert": "risk", "score": 100, "confidence": 1.0, "reasons": ["LLM attempting to bypass risk"]}
      ],
      "moderator": {
        "synthesis": "Broad bullish technical alignment with slight macro headline caution.",
        "keyRisk": "Loss of EMA20 support invalidates breakout."
      }
    }
    ```
    """

    let llmTransport = MockHTTPTransport { _ in
        (Phase3Fixtures.openAIWrap(mockLLMResponseText), 200)
    }
    let rssXML = Data("""
    <rss version="2.0"><channel><item>
      <title><![CDATA[Bitcoin institutional demand accelerates]]></title>
      <link>https://coindesk.com/btc</link>
      <pubDate>Tue, 15 Dec 2026 12:00:00 +0000</pubDate>
    </item></channel></rss>
    """.utf8)
    let newsTransport = MockHTTPTransport { _ in (rssXML, 200) }
    let aiService = AICouncilService(
        llmClient: LLMClient(transport: llmTransport),
        newsClient: NewsClient(transport: newsTransport)
    )

    // Missing API key rejected before hitting transport
    do {
        _ = try await aiService.evaluate(
            symbol: "BTCUSDT", market: .futures, timeframe: .m15,
            bundle: bullBundle, context: bullCtx, htfConfirmations: bullHTF,
            quantBaseline: quantBaseline, provider: .openai, model: "gpt-4.1-mini", apiKey: "  "
        )
        check("AICouncilService rejects empty API key", false)
    } catch let err as AIError {
        check("AICouncilService rejects empty API key with 0 transport calls",
              err == .missingAPIKey(.openai) && llmTransport.callCount == 0 && newsTransport.callCount == 0)
    } catch {
        check("AICouncilService rejects empty API key", false, "\(error)")
    }

    // Fresh evaluation: clamping, `.risk` stripping, `.news` active, cache miss -> hit -> forceRefresh -> new candle
    do {
        let outcome = try await aiService.evaluate(
            symbol: "BTCUSDT", market: .futures, timeframe: .m15,
            bundle: bullBundle, context: bullCtx, htfConfirmations: bullHTF,
            quantBaseline: quantBaseline, provider: .openai, model: "gpt-4.1-mini", apiKey: "sk-test-ai"
        )
        let trendVote = outcome.signal.votes.first { $0.expert == .trend }
        let newsVote = outcome.signal.votes.first { $0.expert == .news }
        let riskVotes = outcome.signal.votes.filter { $0.expert == .risk }

        check("AICouncilService clamps scores [-100,100] & confidence [0,1] (1.8 -> 1.0)",
              trendVote?.score == 100.0 && trendVote?.confidence == 1.0
              && newsVote?.score == -100.0 && newsVote?.confidence == 0.0,
              "trend=(\(trendVote?.score ?? -999), \(trendVote?.confidence ?? -1)) news=(\(newsVote?.score ?? -999), \(newsVote?.confidence ?? -1))")
        check("AICouncilService strips LLM .risk vote & appends deterministic RiskManager vote",
              riskVotes.count == 1
              && !(riskVotes[0].reasons.joined().contains("LLM attempting"))
              && outcome.signal.mode == .ai
              && outcome.signal.isActionable
              && outcome.signal.tradePlan != nil)
        check("AICouncilService activates .news vote & populates headlines/moderator",
              newsVote?.isActive == true
              && !outcome.headlines.isEmpty
              && outcome.moderatorSynthesis.contains("bullish")
              && outcome.keyRisk.contains("EMA20")
              && outcome.fromCache == false)

        // Cache hit on same candle close epoch -> 0 extra LLM calls
        let callsAfterFirst = llmTransport.callCount
        let cached = try await aiService.evaluate(
            symbol: "BTCUSDT", market: .futures, timeframe: .m15,
            bundle: bullBundle, context: bullCtx, htfConfirmations: bullHTF,
            quantBaseline: quantBaseline, provider: .openai, model: "gpt-4.1-mini", apiKey: "sk-test-ai"
        )
        check("AICouncilService cache hit returns fromCache == true with 0 extra LLM calls",
              cached.fromCache == true && llmTransport.callCount == callsAfterFirst)

        // forceRefresh bypasses cache
        let refreshed = try await aiService.evaluate(
            symbol: "BTCUSDT", market: .futures, timeframe: .m15,
            bundle: bullBundle, context: bullCtx, htfConfirmations: bullHTF,
            quantBaseline: quantBaseline, provider: .openai, model: "gpt-4.1-mini", apiKey: "sk-test-ai",
            forceRefresh: true
        )
        check("AICouncilService forceRefresh bypasses cache",
              refreshed.fromCache == false && llmTransport.callCount == callsAfterFirst + 1)

        // New candle close epoch misses cache
        let newerBundle = Phase3Fixtures.makeBullishBundle(startTime: 1_700_000_900)
        let newer = try await aiService.evaluate(
            symbol: "BTCUSDT", market: .futures, timeframe: .m15,
            bundle: newerBundle, context: bullCtx, htfConfirmations: bullHTF,
            quantBaseline: quantBaseline, provider: .openai, model: "gpt-4.1-mini", apiKey: "sk-test-ai"
        )
        check("AICouncilService new candleCloseEpoch misses cache",
              newer.fromCache == false && llmTransport.callCount == callsAfterFirst + 2)
    } catch {
        check("AICouncilService fresh + cache tests", false, "\(error)")
    }

    // Mandatory RiskManager veto enforcement (Chop ADX < 16, Opposing HTF, R:R < 1.5 ceiling)
    // Even if enabledExperts omits .risk AND LLM votes +95 unanimously, RiskManager MUST still veto!
    let unanimousBullLLM = """
    {"votes":[
      {"expert":"trend","score":95,"confidence":0.95,"reasons":["Super bullish"]},
      {"expert":"momentum","score":90,"confidence":0.95,"reasons":["Strong"]},
      {"expert":"news","score":85,"confidence":0.90,"reasons":["Bullish news"]},
      {"expert":"risk","score":100,"confidence":1.0,"reasons":["Bypass attempt"]}
    ],"moderator":{"synthesis":"All bull","keyRisk":"None"}}
    """
    let vetoService = AICouncilService(
        llmClient: LLMClient(transport: MockHTTPTransport { _ in (Phase3Fixtures.openAIWrap(unanimousBullLLM), 200) }),
        newsClient: NewsClient(transport: newsTransport)
    )
    var expertsWithoutRisk = Set(Expert.allCases)
    expertsWithoutRisk.remove(.risk)

    do {
        // 1) Chop veto (ADX < 16)
        let chopOutcome = try await vetoService.evaluate(
            symbol: "BTCUSDT", market: .futures, timeframe: .m15,
            bundle: Phase3Fixtures.makeChoppyBundle(), context: bullCtx, htfConfirmations: bullHTF,
            enabledExperts: expertsWithoutRisk, provider: .openai, model: "gpt-4.1-mini", apiKey: "sk-test"
        )
        check("AICouncilService mandatory RiskManager chop veto cannot be bypassed",
              chopOutcome.signal.isVetoed && chopOutcome.signal.side == .neutral
              && !chopOutcome.signal.isActionable && chopOutcome.signal.proposedSide == .long
              && chopOutcome.signal.vetoReasons.contains(where: { $0.contains("Choppy market") }),
              chopOutcome.signal.vetoReasons.joined(separator: "; "))

        // 2) Opposing HTF veto
        let htfOutcome = try await vetoService.evaluate(
            symbol: "ETHUSDT", market: .futures, timeframe: .m15,
            bundle: bullBundle, context: bullCtx, htfConfirmations: Phase3Fixtures.makeOpposingBearHTF(),
            enabledExperts: expertsWithoutRisk, provider: .openai, model: "gpt-4.1-mini", apiKey: "sk-test"
        )
        check("AICouncilService mandatory RiskManager opposing-HTF veto",
              htfOutcome.signal.isVetoed && htfOutcome.signal.side == .neutral && !htfOutcome.signal.isActionable,
              htfOutcome.signal.vetoReasons.joined(separator: "; "))

        // 3) Resistance ceiling R:R < 1.5 veto
        let rrOutcome = try await vetoService.evaluate(
            symbol: "SOLUSDT", market: .futures, timeframe: .m15,
            bundle: Phase3Fixtures.makeResistanceCeilingBundle(), context: bullCtx, htfConfirmations: bullHTF,
            enabledExperts: expertsWithoutRisk, provider: .openai, model: "gpt-4.1-mini", apiKey: "sk-test"
        )
        check("AICouncilService mandatory RiskManager R:R < 1.5 veto",
              rrOutcome.signal.isVetoed && rrOutcome.signal.side == .neutral
              && rrOutcome.signal.vetoReasons.contains(where: { $0.contains("R:R") }),
              rrOutcome.signal.vetoReasons.joined(separator: "; "))
    } catch {
        check("AICouncilService mandatory RiskManager veto tests", false, "\(error)")
    }

    // Malformed LLM output throws AIError.decoding
    let badJSONService = AICouncilService(
        llmClient: LLMClient(transport: MockHTTPTransport { _ in (Phase3Fixtures.openAIWrap("Not JSON at all"), 200) }),
        newsClient: NewsClient(transport: newsTransport)
    )
    var gotDecodeErr = false
    do {
        _ = try await badJSONService.evaluate(
            symbol: "BTCUSDT", market: .futures, timeframe: .m15,
            bundle: bullBundle, provider: .openai, model: "gpt-4.1-mini", apiKey: "sk-test"
        )
    } catch AIError.decoding { gotDecodeErr = true }
    catch {}
    check("AICouncilService malformed response throws AIError.decoding", gotDecodeErr)

    // Regression: When headlines are empty, AICouncilService excludes .news from prompt,
    // ignores any hallucinated LLM .news vote, and emits inactive NewsExpert.noHeadlinesVote
    let failingNewsTransport = MockHTTPTransport { _ in (Data(), 503) }
    let hallucinatedNewsLLM = """
    {"votes":[
      {"expert":"trend","score":75,"confidence":0.85,"reasons":["Strong uptrend"]},
      {"expert":"news","score":90,"confidence":0.95,"reasons":["Hallucinated headline rally"]}
    ],"moderator":{"synthesis":"Uptrend confirmed","keyRisk":"Pullback"}}
    """
    let hallucinationLLMTransport = MockHTTPTransport { _ in (Phase3Fixtures.openAIWrap(hallucinatedNewsLLM), 200) }
    let noNewsService = AICouncilService(
        llmClient: LLMClient(transport: hallucinationLLMTransport),
        newsClient: NewsClient(transport: failingNewsTransport)
    )
    do {
        let noNewsOutcome = try await noNewsService.evaluate(
            symbol: "BTCUSDT", market: .futures, timeframe: .m15,
            bundle: bullBundle, context: bullCtx, htfConfirmations: bullHTF,
            enabledExperts: [.trend, .news, .risk],
            provider: .openai, model: "gpt-4.1-mini", apiKey: "sk-test"
        )
        let reqBodyStr = hallucinationLLMTransport.lastRequest?.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        let newsVotes = noNewsOutcome.signal.votes.filter { $0.expert == .news }
        check("AICouncilService ignores hallucinated .news vote when 0 headlines & emits inactive noHeadlinesVote",
              noNewsOutcome.headlines.isEmpty
              && newsVotes.count == 1
              && newsVotes[0].isActive == false
              && newsVotes[0].score == 0.0
              && !reqBodyStr.contains("ENABLED_EXPERTS: trend, news"),
              "news=\(newsVotes.first.map { "active=\($0.isActive) score=\($0.score)" } ?? "nil")")
    } catch {
        check("AICouncilService zero-headline .news guard", false, "\(error)")
    }

    // Regression: 0 directional experts (e.g. [.risk] or [] or [.news] with failed feeds) throws .badRequest with 0 LLM calls
    let zeroDirLLMTransport = MockHTTPTransport { _ in (Phase3Fixtures.openAIWrap(unanimousBullLLM), 200) }
    let zeroDirNewsTransport = MockHTTPTransport { _ in (Data(), 503) }
    let zeroDirService = AICouncilService(
        llmClient: LLMClient(transport: zeroDirLLMTransport),
        newsClient: NewsClient(transport: zeroDirNewsTransport)
    )
    var riskOnlyRejected = false
    do {
        _ = try await zeroDirService.evaluate(
            symbol: "BTCUSDT", market: .futures, timeframe: .m15,
            bundle: bullBundle, enabledExperts: [.risk],
            provider: .openai, model: "gpt-4.1-mini", apiKey: "sk-test"
        )
    } catch AIError.badRequest {
        riskOnlyRejected = true
    } catch {}
    check("AICouncilService rejects enabledExperts:[.risk] with .badRequest and 0 LLM/news calls",
          riskOnlyRejected && zeroDirLLMTransport.callCount == 0 && zeroDirNewsTransport.callCount == 0)

    var newsOnlyEmptyRejected = false
    do {
        _ = try await zeroDirService.evaluate(
            symbol: "BTCUSDT", market: .futures, timeframe: .m15,
            bundle: bullBundle, enabledExperts: [.news],
            provider: .openai, model: "gpt-4.1-mini", apiKey: "sk-test"
        )
    } catch AIError.badRequest {
        newsOnlyEmptyRejected = true
    } catch {}
    check("AICouncilService rejects enabledExperts:[.news] with 0 headlines via .badRequest and 0 LLM calls",
          newsOnlyEmptyRejected && zeroDirLLMTransport.callCount == 0)

    // Regression (Iter 4): Non-finite (.infinity, -.infinity, .nan) & huge finite (1e308) weights never invert SHORT/neutral into +100 LONG
    let bearishTwoVotesLLM = """
    {"votes":[
      {"expert":"trend","score":-80,"confidence":0.8,"reasons":["Bearish EMA stack"]},
      {"expert":"momentum","score":-60,"confidence":0.8,"reasons":["Bearish MACD"]}
    ],"moderator":{"synthesis":"Unanimous bearish","keyRisk":"Short squeeze"}}
    """
    let bearWeightService = AICouncilService(
        llmClient: LLMClient(transport: MockHTTPTransport { _ in (Phase3Fixtures.openAIWrap(bearishTwoVotesLLM), 200) }),
        newsClient: NewsClient(transport: newsTransport)
    )
    do {
        let infWeightOut = try await bearWeightService.evaluate(
            symbol: "BTCUSDT", market: .futures, timeframe: .m15,
            bundle: bullBundle, enabledExperts: [.trend, .momentum],
            weights: [.trend: .infinity, .momentum: 1.0],
            provider: .openai, model: "gpt-4.1-mini", apiKey: "sk-test", forceRefresh: true
        )
        check("AICouncilService +Infinity weight preserves bearish SHORT consensus (never inverts to +100 LONG)",
              infWeightOut.signal.rawScore.isFinite && infWeightOut.signal.rawScore < 0
              && abs(infWeightOut.signal.rawScore - (-70.0)) < 1e-6
              && infWeightOut.signal.proposedSide == .short
              && infWeightOut.signal.side != .long,
              "raw=\(infWeightOut.signal.rawScore) proposed=\(infWeightOut.signal.proposedSide) side=\(infWeightOut.signal.side)")

        let overflowWeightOut = try await bearWeightService.evaluate(
            symbol: "BTCUSDT", market: .futures, timeframe: .m15,
            bundle: bullBundle, enabledExperts: [.trend, .momentum],
            weights: [.trend: 1e308, .momentum: 1e308],
            provider: .openai, model: "gpt-4.1-mini", apiKey: "sk-test", forceRefresh: true
        )
        check("AICouncilService 1e308 weights cap cleanly and preserve bearish SHORT consensus",
              overflowWeightOut.signal.rawScore.isFinite && overflowWeightOut.signal.rawScore < 0
              && abs(overflowWeightOut.signal.rawScore - (-70.0)) < 1e-6
              && overflowWeightOut.signal.proposedSide == .short
              && overflowWeightOut.signal.side != .long,
              "raw=\(overflowWeightOut.signal.rawScore) proposed=\(overflowWeightOut.signal.proposedSide)")

        let negInfWeightOut = try await bearWeightService.evaluate(
            symbol: "BTCUSDT", market: .futures, timeframe: .m15,
            bundle: bullBundle, enabledExperts: [.trend, .momentum],
            weights: [.trend: -.infinity, .momentum: 1.0],
            provider: .openai, model: "gpt-4.1-mini", apiKey: "sk-test", forceRefresh: true
        )
        check("AICouncilService -Infinity weight sanitizes to 0.0 (excluded) and keeps remaining momentum vote",
              abs(negInfWeightOut.signal.rawScore - (-60.0)) < 1e-6 && negInfWeightOut.signal.proposedSide == .short,
              "raw=\(negInfWeightOut.signal.rawScore)")

        let soleNeutralLLM = """
        {"votes":[{"expert":"trend","score":0,"confidence":0.8,"reasons":["Flat"]}],"moderator":{"synthesis":"Neutral","keyRisk":"Chop"}}
        """
        let soleNeutralService = AICouncilService(
            llmClient: LLMClient(transport: MockHTTPTransport { _ in (Phase3Fixtures.openAIWrap(soleNeutralLLM), 200) }),
            newsClient: NewsClient(transport: newsTransport)
        )
        let soleNeutralOut = try await soleNeutralService.evaluate(
            symbol: "BTCUSDT", market: .futures, timeframe: .m15,
            bundle: bullBundle, enabledExperts: [.trend],
            weights: [.trend: .infinity],
            provider: .openai, model: "gpt-4.1-mini", apiKey: "sk-test", forceRefresh: true
        )
        check("AICouncilService sole neutral vote (0.0) with +Infinity weight returns 0.0 .neutral (never +100 .long)",
              soleNeutralOut.signal.rawScore == 0.0
              && soleNeutralOut.signal.proposedSide == .neutral
              && soleNeutralOut.signal.side == .neutral,
              "raw=\(soleNeutralOut.signal.rawScore) side=\(soleNeutralOut.signal.side)")

        let soleBearLLM = """
        {"votes":[{"expert":"trend","score":-80,"confidence":0.9,"reasons":["Strong downtrend"]}],"moderator":{"synthesis":"Bearish","keyRisk":"Bounce"}}
        """
        let soleBearService = AICouncilService(
            llmClient: LLMClient(transport: MockHTTPTransport { _ in (Phase3Fixtures.openAIWrap(soleBearLLM), 200) }),
            newsClient: NewsClient(transport: newsTransport)
        )
        let soleBearOut = try await soleBearService.evaluate(
            symbol: "BTCUSDT", market: .futures, timeframe: .m15,
            bundle: bullBundle, enabledExperts: [.trend],
            weights: [.trend: .infinity],
            provider: .openai, model: "gpt-4.1-mini", apiKey: "sk-test", forceRefresh: true
        )
        let soleBearNaNOut = try await soleBearService.evaluate(
            symbol: "BTCUSDT", market: .futures, timeframe: .m15,
            bundle: bullBundle, enabledExperts: [.trend],
            weights: [.trend: .nan],
            provider: .openai, model: "gpt-4.1-mini", apiKey: "sk-test", forceRefresh: true
        )
        check("AICouncilService sole bearish vote (-80) with +Infinity or NaN weight returns -80.0 .short (never +100 .long)",
              abs(soleBearOut.signal.rawScore - (-80.0)) < 1e-6 && soleBearOut.signal.proposedSide == .short
              && abs(soleBearNaNOut.signal.rawScore - (-80.0)) < 1e-6 && soleBearNaNOut.signal.proposedSide == .short,
              "infRaw=\(soleBearOut.signal.rawScore) nanRaw=\(soleBearNaNOut.signal.rawScore)")
    } catch {
        check("AICouncilService non-finite/overflow weight sanitization tests", false, "\(error)")
    }

    // --- News Expert Scoring & Adaptive Weights ---
    let quantSignal = QuantCouncilEngine.evaluate(
        symbol: "BTCUSDT", market: .futures, timeframe: .m15,
        bundle: bullBundle, context: bullCtx, htfConfirmations: bullHTF
    )
    if var qPos = PaperTradingEngine.openPosition(from: quantSignal, accountEquity: 10_000) {
        qPos = PaperTradingEngine.closeManually(qPos, at: qPos.tp3)
        let qSamples = PaperTradingEngine.scoreExperts(for: qPos)
        check("Quant placeholder .news (isActive == false) excluded from scoreExperts",
              !qSamples.contains(where: { $0.expert == .news }))
    } else {
        check("Quant placeholder .news setup", false, "Could not open Quant paper position")
    }

    let aiSignal = Phase3Fixtures.makeActionableSignal(mode: .ai, side: .long, confidence: 82.0)
    if var aiPos = PaperTradingEngine.openPosition(from: aiSignal, accountEquity: 10_000) {
        aiPos = PaperTradingEngine.closeManually(aiPos, at: aiPos.tp3)
        let aiSamples = PaperTradingEngine.scoreExperts(for: aiPos)
        let newsSample = aiSamples.first { $0.expert == .news }
        check("Active AI .news vote IS scored by PaperTradingEngine.scoreExperts",
              newsSample != nil && newsSample?.won == true && (newsSample?.rMultiple ?? 0) > 0)

        let newsHistory = (0..<10).map { i in
            ExpertOutcomeSample(
                id: UUID(), expert: .news, symbol: "BTCUSDT", timeframe: .m15,
                timestamp: Date().addingTimeInterval(Double(i) * 60),
                won: true, voteScore: 65, rMultiple: 2.0, positionID: UUID()
            )
        }
        let newsStat = AdaptiveWeightEngine.stats(for: .news, symbol: "BTCUSDT", timeframe: .m15, samples: newsHistory)
        let effWeights = AdaptiveWeightEngine.effectiveWeights(
            symbol: "BTCUSDT", timeframe: .m15, samples: newsHistory, useAdaptive: true, manualWeights: [.news: 1.0]
        )
        let board = AdaptiveWeightEngine.leaderboard(
            symbol: "BTCUSDT", timeframe: .m15, samples: newsHistory, useAdaptive: true, manualWeights: [.news: 1.0]
        )
        let boardNews = board.first { $0.expert == .news }
        check("AdaptiveWeightEngine tracks & weights active .news samples",
              newsStat.sampleCount == 10 && newsStat.wins == 10 && newsStat.multiplier > 1.5
              && (effWeights[.news] ?? 0) > 1.5
              && boardNews?.sampleCount == 10 && boardNews?.winRate == 1.0
              && (boardNews?.effectiveWeight ?? 0) > 1.5,
              "mult=\(newsStat.multiplier) eff=\(effWeights[.news] ?? 0)")
    } else {
        check("Active AI .news paper position setup", false)
    }

    // --- CouncilRunner Manual-Only AI Trigger ---
    let runnerSuite = "apex-phase3-runner-\(UUID().uuidString)"
    let runnerSettings = await MainActor.run {
        let s = AppSettings(defaults: UserDefaults(suiteName: runnerSuite)!)
        s.aiProvider = .openai
        return s
    }
    let runnerMarket = await MainActor.run { MarketDataService(settings: runnerSettings) }
    let runnerLLMTransport = MockHTTPTransport { _ in (Phase3Fixtures.openAIWrap(unanimousBullLLM), 200) }
    let runnerAIService = AICouncilService(
        llmClient: LLMClient(transport: runnerLLMTransport),
        newsClient: NewsClient(transport: newsTransport)
    )
    let runnerSecrets = InMemorySecretStore()
    let runner = await MainActor.run {
        CouncilRunner(market: runnerMarket, settings: runnerSettings, aiService: runnerAIService, secretStore: runnerSecrets)
    }
    let baselineResult = CouncilAnalysisResult(signal: quantBaseline, bundle: bullBundle, context: bullCtx)

    // 1) Missing API key sets aiError without invoking LLM
    let noKeyOutcome = await runner.askAICouncil(symbol: "BTCUSDT", timeframe: .m15, market: .futures, baseline: baselineResult)
    let noKeyErr = await MainActor.run { runner.aiError(symbol: "BTCUSDT", market: .futures, timeframe: .m15) }
    check("CouncilRunner.askAICouncil with missing key sets aiError & makes 0 LLM calls",
          noKeyOutcome == nil && noKeyErr != nil && runnerLLMTransport.callCount == 0)

    // 2) Valid key populates latestAIOutcomes without clobbering Quant baseline
    runnerSecrets.set("sk-runner-test-key", for: AIProvider.openai.keychainAccount)
    let aiOutcome = await runner.askAICouncil(symbol: "BTCUSDT", timeframe: .m15, market: .futures, baseline: baselineResult)
    let (cachedAI, cachedQuant, isAsking, errAfter) = await MainActor.run {
        (
            runner.cachedAIOutcome(symbol: "BTCUSDT", market: .futures, timeframe: .m15),
            runner.cachedSignal(symbol: "BTCUSDT", market: .futures, timeframe: .m15),
            runner.isAskingAI(symbol: "BTCUSDT", market: .futures, timeframe: .m15),
            runner.aiError(symbol: "BTCUSDT", market: .futures, timeframe: .m15)
        )
    }
    check("CouncilRunner.askAICouncil populates latestAIOutcomes without clobbering latestResults",
          aiOutcome != nil
          && cachedAI?.signal.mode == .ai
          && cachedQuant == nil // latestResults wasn't mutated with AI signal
          && !isAsking
          && errAfter == nil
          && runnerLLMTransport.callCount == 1)
}

// MARK: - 5. TelegramAlertClient, LocalAlertService & AlertService

private func runPhase3AlertsTests() async {
    // HTML escaping
    check("TelegramAlertClient.escapeHTML",
          TelegramAlertClient.escapeHTML("A & B <tag> > 0") == "A &amp; B &lt;tag&gt; &gt; 0")

    // Normal actionable signal formatting
    let sig = Phase3Fixtures.makeActionableSignal(symbol: "BTCUSDT", market: .futures, timeframe: .h1, mode: .ai, side: .long, confidence: 81.4)
    let formatted = TelegramAlertClient.formatSignalAlert(sig)
    check("TelegramAlertClient.formatSignalAlert includes Side/Pair/TF/Conf/Entry/SL/TP1-3/R:R/Summary",
          formatted.contains("LONG") && formatted.contains("BTC/USDT")
          && formatted.contains("PERP") && formatted.contains("1h")
          && formatted.contains("AI Council") && formatted.contains("81%")
          && formatted.contains("Entry:") && formatted.contains("Stop Loss:")
          && formatted.contains("TP1:") && formatted.contains("TP2:") && formatted.contains("TP3:")
          && formatted.contains("1.60R") && formatted.contains("Summary:")
          && formatted.count <= TelegramAlertClient.maxMessageLength)

    // nil tradePlan formatting
    let noPlanSig = Phase3Fixtures.makeActionableSignal(side: .neutral, confidence: 20, includePlan: false)
    let noPlanText = TelegramAlertClient.formatSignalAlert(noPlanSig)
    check("TelegramAlertClient.formatSignalAlert handles nil tradePlan",
          noPlanText.contains("NEUTRAL") && noPlanText.contains("No active trade plan"))

    // > 4096 safe truncation with special HTML chars
    let hugeSummary = String(repeating: "Breakout <EMA20> & volume > avg! ", count: 250)
    let hugeSig = Phase3Fixtures.makeActionableSignal(summary: hugeSummary)
    let hugeFormatted = TelegramAlertClient.formatSignalAlert(hugeSig)
    let hasBalancedB = hugeFormatted.components(separatedBy: "<b>").count == hugeFormatted.components(separatedBy: "</b>").count
    let hasBalancedCode = hugeFormatted.components(separatedBy: "<code>").count == hugeFormatted.components(separatedBy: "</code>").count
    let noBrokenTrailingAmp = !hugeFormatted.hasSuffix("&") && !hugeFormatted.hasSuffix("&amp") && !hugeFormatted.hasSuffix("<")
    check("TelegramAlertClient.formatSignalAlert truncates safely <= 4096 without breaking tags/entities",
          hugeFormatted.count <= 4096 && hugeFormatted.hasSuffix("...") && hasBalancedB && hasBalancedCode && noBrokenTrailingAmp,
          "len=\(hugeFormatted.count)")

    // Telegram sendMessage / sendSignal / sendTestMessage wire payload
    let tgTransport = MockHTTPTransport { _ in
        (Data(#"{"ok":true,"result":{"message_id":777}}"#.utf8), 200)
    }
    let tgClient = TelegramAlertClient(transport: tgTransport)
    do {
        let msgId = try await tgClient.sendSignal(sig, botToken: "123456:ABC-DEF", chatId: "-100999888")
        let req = tgTransport.lastRequest
        let body = req?.httpBody.flatMap(jsonObject)
        let previewOpts = body?["link_preview_options"] as? [String: Any]
        check("TelegramAlertClient.sendSignal wire payload & message_id",
              msgId == 777
              && req?.url?.absoluteString == "https://api.telegram.org/bot123456:ABC-DEF/sendMessage"
              && (body?["chat_id"] as? String) == "-100999888"
              && (body?["parse_mode"] as? String) == "HTML"
              && (previewOpts?["is_disabled"] as? Bool) == true)

        let testId = try await tgClient.sendTestMessage(botToken: "123456:ABC-DEF", chatId: "-100999888")
        check("TelegramAlertClient.sendTestMessage returns message_id", testId == 777)
    } catch {
        check("TelegramAlertClient send tests", false, "\(error)")
    }

    // Missing credentials throws .missingCredentials with 0 transport calls
    let emptyTGTransport = MockHTTPTransport { _ in (Data(), 200) }
    let emptyTGClient = TelegramAlertClient(transport: emptyTGTransport)
    do {
        _ = try await emptyTGClient.sendTestMessage(botToken: "   ", chatId: "12345")
        check("TelegramAlertClient rejects empty credentials", false)
    } catch let err as TelegramAlertError {
        check("TelegramAlertClient rejects empty credentials with 0 transport calls",
              err == .missingCredentials && emptyTGTransport.callCount == 0)
    } catch {
        check("TelegramAlertClient rejects empty credentials", false, "\(error)")
    }

    // Telegram API error & transport error REDACT bot token
    let secretBotToken = "99887766:SECRET_BOT_TOKEN_XYZ"
    let errTGTransport = MockHTTPTransport { _ in
        (Data("{\"ok\":false,\"error_code\":401,\"description\":\"Unauthorized bot\(secretBotToken)\"}".utf8), 401)
    }
    let errTGClient = TelegramAlertClient(transport: errTGTransport)
    do {
        _ = try await errTGClient.sendTestMessage(botToken: secretBotToken, chatId: "42")
        check("TelegramAlertClient API error redacts bot token", false)
    } catch let err as TelegramAlertError {
        let desc = err.localizedDescription
        let isAPIErr: Bool = { if case .apiError(let c, _) = err { return c == 401 }; return false }()
        check("TelegramAlertClient API error maps code & redacts bot token",
              isAPIErr && !desc.contains(secretBotToken) && desc.contains("[REDACTED]"), desc)
    } catch {
        check("TelegramAlertClient API error redacts bot token", false, "\(error)")
    }

    let netErrTGTransport = MockHTTPTransport { _ in
        throw NSError(domain: "Net", code: -1001, userInfo: [NSLocalizedDescriptionKey: "Failed https://api.telegram.org/bot\(secretBotToken)/sendMessage"])
    }
    let netErrTGClient = TelegramAlertClient(transport: netErrTGTransport)
    do {
        _ = try await netErrTGClient.sendTestMessage(botToken: secretBotToken, chatId: "42")
        check("TelegramAlertClient network error redacts bot token", false)
    } catch let err as TelegramAlertError {
        let desc = err.localizedDescription
        check("TelegramAlertClient network error redacts bot token",
              !desc.contains(secretBotToken) && desc.contains("[REDACTED]"), desc)
    } catch {
        check("TelegramAlertClient network error redacts bot token", false, "\(error)")
    }

    // --- LocalAlertService pure eligibility + 15-minute cooldown dedup ---
    let local = LocalAlertService()
    let t0 = Date(timeIntervalSince1970: 1_750_000_000)
    let highConf = Phase3Fixtures.makeActionableSignal(symbol: "BTCUSDT", market: .futures, timeframe: .m15, side: .long, confidence: 75.0)
    let lowConf = Phase3Fixtures.makeActionableSignal(symbol: "BTCUSDT", market: .futures, timeframe: .m15, side: .long, confidence: 55.0)
    let vetoedHighConf = Phase3Fixtures.makeActionableSignal(symbol: "BTCUSDT", market: .futures, timeframe: .m15, side: .long, confidence: 90.0, isVetoed: true)
    let diffSide = Phase3Fixtures.makeActionableSignal(symbol: "BTCUSDT", market: .futures, timeframe: .m15, side: .short, confidence: 75.0)
    let diffTF = Phase3Fixtures.makeActionableSignal(symbol: "BTCUSDT", market: .futures, timeframe: .h1, side: .long, confidence: 75.0)

    check("LocalAlertService rejects low confidence & non-actionable vetoed signals",
          !local.shouldNotify(signal: lowConf, minConfidence: 65.0, now: t0)
          && !local.shouldNotify(signal: vetoedHighConf, minConfidence: 65.0, now: t0)
          && local.shouldNotify(signal: highConf, minConfidence: 65.0, now: t0))

    local.markNotified(signal: highConf, now: t0)
    check("LocalAlertService 15m cooldown blocks +5m/+14m59s and allows +15m01s",
          !local.shouldNotify(signal: highConf, minConfidence: 65.0, now: t0.addingTimeInterval(5 * 60))
          && !local.shouldNotify(signal: highConf, minConfidence: 65.0, now: t0.addingTimeInterval(15 * 60 - 1))
          && local.shouldNotify(signal: highConf, minConfidence: 65.0, now: t0.addingTimeInterval(15 * 60 + 1)))

    check("LocalAlertService cooldown scoped to (symbol, market, TF, side)",
          local.shouldNotify(signal: diffSide, minConfidence: 65.0, now: t0.addingTimeInterval(60))
          && local.shouldNotify(signal: diffTF, minConfidence: 65.0, now: t0.addingTimeInterval(60)))

    let content = LocalAlertService.notificationContent(for: highConf)
    check("LocalAlertService.notificationContent formats title & body",
          content.title.contains("LONG") && content.title.contains("BTC") && content.body.contains("Entry") && content.body.contains("TP1"))

    // --- AlertService coordinator with InMemorySecretStore + mock dispatcher (NEVER touches UNUserNotificationCenter) ---
    final class DeliveredBox: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [(String, String, String)] = []
        func append(_ id: String, _ title: String, _ body: String) {
            lock.lock(); items.append((id, title, body)); lock.unlock()
        }
        var count: Int { lock.lock(); defer { lock.unlock() }; return items.count }
    }
    let delivered = DeliveredBox()
    let mockLocal = LocalAlertService { id, title, body in
        delivered.append(id, title, body)
    }
    let alertSecrets = InMemorySecretStore(initial: [
        Keychain.Account.telegramBotToken: "112233:TEST_TOKEN",
        Keychain.Account.telegramChatId: "-100123456"
    ])
    let alertTGTransport = MockHTTPTransport { _ in
        (Data(#"{"ok":true,"result":{"message_id":901}}"#.utf8), 200)
    }
    let alertSuite = "apex-phase3-alerts-\(UUID().uuidString)"
    let alertSettings = await MainActor.run {
        let s = AppSettings(defaults: UserDefaults(suiteName: alertSuite)!)
        s.localAlertsEnabled = true
        s.telegramAlertsEnabled = true
        s.alertMinConfidence = 70.0
        return s
    }
    let alertService = await MainActor.run {
        AlertService(
            settings: alertSettings,
            secretStore: alertSecrets,
            telegramClient: TelegramAlertClient(transport: alertTGTransport),
            localService: mockLocal
        )
    }

    let r1 = await alertService.handleSignal(highConf, now: t0)
    check("AlertService dispatches both local & Telegram when eligible",
          r1.localSent && r1.telegramMessageId == 901 && delivered.count == 1 && alertTGTransport.callCount == 1)

    // Repeat inside 15m window -> cooldown suppresses both
    let r2 = await alertService.handleSignal(highConf, now: t0.addingTimeInterval(300))
    check("AlertService suppresses repeat local & Telegram within 15m cooldown",
          !r2.localSent && r2.telegramMessageId == nil && delivered.count == 1 && alertTGTransport.callCount == 1)

    // After 15m01s -> both fire again
    let r3 = await alertService.handleSignal(highConf, now: t0.addingTimeInterval(901))
    check("AlertService dispatches again after 15m cooldown expires",
          r3.localSent && r3.telegramMessageId == 901 && delivered.count == 2 && alertTGTransport.callCount == 2)

    // Test message via AlertService
    let testRes = await alertService.sendTelegramTestMessage()
    let testStatus = await MainActor.run { alertService.lastTestStatus }
    let testOK: Bool = { if case .success(901) = testRes { return true }; return false }()
    check("AlertService.sendTelegramTestMessage succeeds & updates status",
          testOK && (testStatus ?? "").contains("#901"))

    // --- Regression: Telegram non-JSON error truncation-split token & percent-encoded %3A token ---
    let straddleBotToken = "123456789:AAH_super_secret_bot_token_XYZ987"
    let tgStraddleTransport = MockHTTPTransport { _ in
        let body = String(repeating: "A", count: 285) + "bot\(straddleBotToken) trailing gateway error"
        return (Data(body.utf8), 400)
    }
    let tgStraddleClient = TelegramAlertClient(transport: tgStraddleTransport)
    do {
        _ = try await tgStraddleClient.sendTestMessage(botToken: straddleBotToken, chatId: "42")
        check("TelegramAlertClient redacts non-JSON error token straddling char 300", false)
    } catch let err as TelegramAlertError {
        let desc = err.localizedDescription
        check("TelegramAlertClient redacts non-JSON error token straddling char 300 before truncation",
              !desc.contains("123456789") && !desc.contains("AAH_") && desc.contains("bot[REDACTED]"), desc)
    } catch {
        check("TelegramAlertClient non-JSON straddle redaction", false, "\(error)")
    }

    let tgPctTransport = MockHTTPTransport { _ in
        throw NSError(domain: "Net", code: -1001, userInfo: [
            NSLocalizedDescriptionKey: "Proxy failed for https://api.telegram.org/bot123456789%3AAAH_super_secret_bot_token_XYZ987/sendMessage"
        ])
    }
    let tgPctClient = TelegramAlertClient(transport: tgPctTransport)
    do {
        _ = try await tgPctClient.sendTestMessage(botToken: straddleBotToken, chatId: "42")
        check("TelegramAlertClient redacts percent-encoded %3A bot token", false)
    } catch let err as TelegramAlertError {
        let desc = err.localizedDescription
        check("TelegramAlertClient redacts percent-encoded %3A bot token",
              !desc.contains("123456789") && !desc.contains("XYZ987") && desc.contains("bot[REDACTED]"), desc)
    } catch {
        check("TelegramAlertClient percent-encoded redaction", false, "\(error)")
    }

    // --- Regression: Emoji-heavy formatSignalAlert respects Telegram UTF-16 4096-unit limit ---
    let emojiSummary = String(repeating: "🟢🚀", count: 3000)
    let emojiSig = Phase3Fixtures.makeActionableSignal(summary: emojiSummary)
    let emojiFormatted = TelegramAlertClient.formatSignalAlert(emojiSig)
    let emojiBalancedB = emojiFormatted.components(separatedBy: "<b>").count == emojiFormatted.components(separatedBy: "</b>").count
    let emojiBalancedCode = emojiFormatted.components(separatedBy: "<code>").count == emojiFormatted.components(separatedBy: "</code>").count
    check("TelegramAlertClient.formatSignalAlert bounds emoji payload to utf16.count <= 4096 with balanced tags",
          emojiFormatted.utf16.count <= 4096 && emojiFormatted.count <= 4096
          && emojiFormatted.hasSuffix("...") && emojiBalancedB && emojiBalancedCode,
          "utf16=\(emojiFormatted.utf16.count) chars=\(emojiFormatted.count)")

    // --- Regression: Concurrent overlapping LocalAlertService.notifyIfEligible delivers exactly once ---
    let localGate = FirstCallGate()
    let raceLocal = LocalAlertService { _, _, _ in
        _ = await localGate.onCall()
    }
    let raceSig = Phase3Fixtures.makeActionableSignal(symbol: "ETHUSDT", market: .futures, timeframe: .h1, side: .long, confidence: 88.0)
    let localTaskA = Task {
        (try? await raceLocal.notifyIfEligible(signal: raceSig, minConfidence: 65.0, now: t0)) ?? false
    }
    await localGate.waitForFirstCall()
    let localResB = (try? await raceLocal.notifyIfEligible(signal: raceSig, minConfidence: 65.0, now: t0)) ?? false
    await localGate.release()
    let localResA = await localTaskA.value
    let localDeliveries = await localGate.callCount
    check("LocalAlertService concurrent overlapping notifyIfEligible delivers exactly 1 notification",
          localResA == true && localResB == false && localDeliveries == 1,
          "A=\(localResA) B=\(localResB) deliveries=\(localDeliveries)")

    // --- Regression: Concurrent overlapping AlertService.handleSignal sends exactly 1 Telegram message ---
    let tgGate = FirstCallGate()
    let gatedTGTransport = AsyncMockHTTPTransport { _ in
        let n = await tgGate.onCall()
        return (Data("{\"ok\":true,\"result\":{\"message_id\":\(500 + n)}}".utf8), 200)
    }
    let raceSuite = "apex-phase3-race-\(UUID().uuidString)"
    let raceSettings = await MainActor.run {
        let s = AppSettings(defaults: UserDefaults(suiteName: raceSuite)!)
        s.localAlertsEnabled = false
        s.telegramAlertsEnabled = true
        s.alertMinConfidence = 65.0
        return s
    }
    let raceAlertService = await MainActor.run {
        AlertService(
            settings: raceSettings,
            secretStore: alertSecrets,
            telegramClient: TelegramAlertClient(transport: gatedTGTransport),
            localService: LocalAlertService { _, _, _ in }
        )
    }
    let tgTaskA = Task { @MainActor in
        await raceAlertService.handleSignal(raceSig, now: t0)
    }
    await tgGate.waitForFirstCall()
    let tgResB = await raceAlertService.handleSignal(raceSig, now: t0)
    await tgGate.release()
    let tgResA = await tgTaskA.value
    let tgCalls = gatedTGTransport.callCount
    check("AlertService concurrent overlapping handleSignal sends exactly 1 Telegram message",
          tgResA.telegramMessageId == 501 && tgResB.telegramMessageId == nil && tgCalls == 1,
          "A=\(String(describing: tgResA.telegramMessageId)) B=\(String(describing: tgResB.telegramMessageId)) calls=\(tgCalls)")

    // --- Regression: NaN confidence reports threshold skip reason (NOT "Cooldown active") ---
    let nanSettings = await MainActor.run {
        let s = AppSettings(defaults: UserDefaults(suiteName: "apex-phase3-nan-\(UUID().uuidString)")!)
        s.localAlertsEnabled = true
        s.telegramAlertsEnabled = true
        s.alertMinConfidence = 70.0
        return s
    }
    let nanTGTransport = MockHTTPTransport { _ in (Data(#"{"ok":true,"result":{"message_id":1}}"#.utf8), 200) }
    let nanAlertService = await MainActor.run {
        AlertService(
            settings: nanSettings,
            secretStore: alertSecrets,
            telegramClient: TelegramAlertClient(transport: nanTGTransport),
            localService: LocalAlertService { _, _, _ in }
        )
    }
    let nanSig = Phase3Fixtures.makeActionableSignal(confidence: .nan)
    let nanRes = await nanAlertService.handleSignal(nanSig, now: t0)
    check("AlertService.handleSignal with NaN confidence reports threshold reason (not Cooldown active)",
          !nanRes.localSent && nanRes.telegramMessageId == nil && nanTGTransport.callCount == 0
          && (nanRes.localSkippedReason ?? "").contains("threshold")
          && nanRes.localSkippedReason != "Cooldown active",
          "reason=\(nanRes.localSkippedReason ?? "nil")")

    // --- Regression: CancellationError during Telegram dispatch does not pollute lastTelegramError ---
    let cancelTGTransport = AsyncMockHTTPTransport { _ in
        throw CancellationError()
    }
    let cancelAlertService = await MainActor.run {
        AlertService(
            settings: raceSettings,
            secretStore: alertSecrets,
            telegramClient: TelegramAlertClient(transport: cancelTGTransport),
            localService: LocalAlertService { _, _, _ in }
        )
    }
    let cancelRes = await cancelAlertService.handleSignal(raceSig, now: t0.addingTimeInterval(3600))
    let cancelLastErr = await MainActor.run { cancelAlertService.lastTelegramError }
    check("AlertService.handleSignal leaves lastTelegramError nil on CancellationError",
          cancelRes.telegramMessageId == nil && cancelRes.telegramError == nil && cancelLastErr == nil,
          "err=\(cancelLastErr ?? "nil")")

    // --- Regression (Iter 3): 65KB leading whitespace + mixed-case %xx redaction in TelegramAlertClient ---
    let tgWsPadTransport = MockHTTPTransport { _ in
        let body = String(repeating: " ", count: 65_526) + "bot\(straddleBotToken) upstream proxy failure"
        return (Data(body.utf8), 500)
    }
    let tgWsPadClient = TelegramAlertClient(transport: tgWsPadTransport)
    do {
        _ = try await tgWsPadClient.sendTestMessage(botToken: straddleBotToken, chatId: "42")
        check("TelegramAlertClient drops leading whitespace before 65KB slice & redacts HTTP 500 bot token", false)
    } catch let err as TelegramAlertError {
        let desc = err.localizedDescription
        check("TelegramAlertClient drops leading whitespace before 65KB slice & redacts HTTP 500 bot token",
              !desc.contains("123456789") && !desc.contains("AAH_") && desc.contains("bot[REDACTED]"), desc)
    } catch {
        check("TelegramAlertClient 65KB whitespace redaction", false, "\(error)")
    }

    let mixedTGToken = "123456:AAH=secret&end"
    let mixedTGText = "POST https://api.telegram.org/bot123456%3aAAH%3Dsecret%26end/sendMessage failed (123456%3AAAH%3dsecret%26end)"
    let redactedMixedTG = TelegramAlertClient.redact(mixedTGText, token: mixedTGToken)
    check("TelegramAlertClient.redact scrubs mixed-case %3a/%3d/%26 percent escapes",
          !redactedMixedTG.contains("123456") && !redactedMixedTG.contains("secret")
          && redactedMixedTG.contains("bot[REDACTED]") && redactedMixedTG.contains("([REDACTED])"),
          redactedMixedTG)

    // --- Regression (Iter 3): AlertService.handleSignal cancellation during local dispatch never falls through to Telegram ---
    let cancelGateWithCreds = CancellableDeliveryGate()
    let cancelLocalWithCreds = LocalAlertService { _, _, _ in
        try await withTaskCancellationHandler {
            try await cancelGateWithCreds.waitForDelivery()
        } onCancel: {
            Task { await cancelGateWithCreds.cancelDelivery() }
        }
    }
    let cancelFallthroughTGTransport = MockHTTPTransport { _ in
        (Data(#"{"ok":true,"result":{"message_id":999}}"#.utf8), 200)
    }
    let cancelBothSettings = await MainActor.run {
        let s = AppSettings(defaults: UserDefaults(suiteName: "apex-phase3-cancel-fallthrough-\(UUID().uuidString)")!)
        s.localAlertsEnabled = true
        s.telegramAlertsEnabled = true
        s.alertMinConfidence = 65.0
        return s
    }
    let cancelWithCredsService = await MainActor.run {
        AlertService(
            settings: cancelBothSettings,
            secretStore: alertSecrets,
            telegramClient: TelegramAlertClient(transport: cancelFallthroughTGTransport),
            localService: cancelLocalWithCreds
        )
    }
    let cancelTaskWithCreds = Task { @MainActor in
        await cancelWithCredsService.handleSignal(raceSig, now: t0.addingTimeInterval(7200))
    }
    await cancelGateWithCreds.waitUntilArrived()
    cancelTaskWithCreds.cancel()
    let cancelWithCredsRes = await cancelTaskWithCreds.value
    let cancelWithCredsLastErr = await MainActor.run { cancelWithCredsService.lastTelegramError }
    check("AlertService.handleSignal cancelled during local dispatch returns Cancelled & makes 0 Telegram calls",
          !cancelWithCredsRes.localSent
          && cancelWithCredsRes.localSkippedReason == "Cancelled"
          && cancelWithCredsRes.telegramMessageId == nil
          && cancelWithCredsRes.telegramError == nil
          && cancelFallthroughTGTransport.callCount == 0
          && cancelWithCredsLastErr == nil,
          "res=\(cancelWithCredsRes) tgCalls=\(cancelFallthroughTGTransport.callCount)")

    // Same cancellation test with MISSING Telegram credentials -> must leave lastTelegramError == nil
    let cancelGateNoCreds = CancellableDeliveryGate()
    let cancelLocalNoCreds = LocalAlertService { _, _, _ in
        try await withTaskCancellationHandler {
            try await cancelGateNoCreds.waitForDelivery()
        } onCancel: {
            Task { await cancelGateNoCreds.cancelDelivery() }
        }
    }
    let cancelNoCredsService = await MainActor.run {
        AlertService(
            settings: cancelBothSettings,
            secretStore: InMemorySecretStore(),
            telegramClient: TelegramAlertClient(transport: cancelFallthroughTGTransport),
            localService: cancelLocalNoCreds
        )
    }
    let cancelTaskNoCreds = Task { @MainActor in
        await cancelNoCredsService.handleSignal(raceSig, now: t0.addingTimeInterval(7200))
    }
    await cancelGateNoCreds.waitUntilArrived()
    cancelTaskNoCreds.cancel()
    let cancelNoCredsRes = await cancelTaskNoCreds.value
    let cancelNoCredsLastErr = await MainActor.run { cancelNoCredsService.lastTelegramError }
    check("AlertService.handleSignal cancelled during local dispatch leaves lastTelegramError nil when creds missing",
          !cancelNoCredsRes.localSent
          && cancelNoCredsRes.localSkippedReason == "Cancelled"
          && cancelNoCredsRes.telegramMessageId == nil
          && cancelNoCredsRes.telegramError == nil
          && cancelNoCredsLastErr == nil,
          "res=\(cancelNoCredsRes) lastErr=\(cancelNoCredsLastErr ?? "nil")")

    // --- Regression (Iter 3): Direct formatSignalAlert & notificationContent calls with NaN / +/-Infinity never crash ---
    let nonFiniteSignals: [(String, CouncilSignal)] = [
        ("nan", Phase3Fixtures.makeActionableSignal(confidence: .nan, rawScore: .nan)),
        ("+inf", Phase3Fixtures.makeActionableSignal(confidence: .infinity, rawScore: .infinity)),
        ("-inf", Phase3Fixtures.makeActionableSignal(confidence: -.infinity, rawScore: -.infinity))
    ]
    var allNonFiniteSafe = true
    var nonFiniteDiag = ""
    for (label, nfSig) in nonFiniteSignals {
        let tgHTML = TelegramAlertClient.formatSignalAlert(nfSig)
        let notif = LocalAlertService.notificationContent(for: nfSig)
        let ok = tgHTML.contains("<b>0%</b>") && tgHTML.contains("Score: +0") && notif.title.contains("(0% ")
        if !ok {
            allNonFiniteSafe = false
            nonFiniteDiag += "[\(label): tg=\(tgHTML.prefix(120)) notif=\(notif.title)] "
        }
    }
    check("Direct TelegramAlertClient.formatSignalAlert & LocalAlertService.notificationContent guard NaN/±Infinity -> 0%",
          allNonFiniteSafe, nonFiniteDiag)

    // --- Regression (Iter 4 & 5): Multi-byte Unicode whitespace straddling 64KB in TelegramAlertClient HTTP 500 ---
    let tgUniPadCases: [(String, String)] = [
        ("U+3000 x 43687", String(repeating: "\u{3000}", count: 43_687) + "bot\(straddleBotToken) upstream proxy error"),
        ("U+200B x 21842", String(repeating: "\u{200B}", count: 21_842) + "bot\(straddleBotToken) upstream proxy error"),
        ("odd U+00A0 + 65520 spaces", "\u{00A0} " + String(repeating: "\u{00A0}", count: 32_767) + String(repeating: " ", count: 65_520) + "bot\(straddleBotToken) upstream proxy error")
    ]
    for (label, rawBody) in tgUniPadCases {
        let tgUniTransport = MockHTTPTransport { _ in (Data(rawBody.utf8), 500) }
        let tgUniClient = TelegramAlertClient(transport: tgUniTransport)
        do {
            _ = try await tgUniClient.sendTestMessage(botToken: straddleBotToken, chatId: "42")
            check("TelegramAlertClient redacts HTTP 500 bot token after \(label)", false)
        } catch let err as TelegramAlertError {
            let desc = err.localizedDescription
            check("TelegramAlertClient redacts HTTP 500 bot token after \(label)",
                  !desc.contains("123456789") && !desc.contains("AAH_") && desc.contains("bot[REDACTED]"), desc)
        } catch {
            check("TelegramAlertClient Unicode whitespace redaction (\(label))", false, "\(error)")
        }
    }

    let tgAllIdeographicTransport = MockHTTPTransport { _ in
        (Data(String(repeating: "\u{3000}", count: 66_000).utf8), 500)
    }
    let tgAllIdeographicClient = TelegramAlertClient(transport: tgAllIdeographicTransport)
    do {
        _ = try await tgAllIdeographicClient.sendTestMessage(botToken: straddleBotToken, chatId: "42")
        check("TelegramAlertClient 198KB all-U+3000 HTTP 500 returns fallback without U+FFFD", false)
    } catch TelegramAlertError.apiError(let code, let desc) {
        check("TelegramAlertClient 198KB all-U+3000 HTTP 500 returns fallback without U+FFFD",
              code == 500 && desc == "Telegram request failed" && !desc.contains("\u{FFFD}"),
              "code=\(code) desc=\(desc.debugDescription)")
    } catch {
        check("TelegramAlertClient 198KB all-U+3000 HTTP 500", false, "\(error)")
    }

    let tgAllZWSPTransport = MockHTTPTransport { _ in
        (Data(String(repeating: "\u{200B}", count: 66_000).utf8), 500)
    }
    let tgAllZWSPClient = TelegramAlertClient(transport: tgAllZWSPTransport)
    do {
        _ = try await tgAllZWSPClient.sendTestMessage(botToken: straddleBotToken, chatId: "42")
        check("TelegramAlertClient 198KB all-U+200B HTTP 500 returns fallback without U+FFFD", false)
    } catch TelegramAlertError.apiError(let code, let desc) {
        check("TelegramAlertClient 198KB all-U+200B HTTP 500 returns fallback without U+FFFD",
              code == 500 && desc == "Telegram request failed" && !desc.contains("\u{FFFD}"),
              "code=\(code) desc=\(desc.debugDescription)")
    } catch {
        check("TelegramAlertClient 198KB all-U+200B HTTP 500", false, "\(error)")
    }

    // --- Regression (Iter 4): AlertService.sendTelegramTestMessage cancellation does not pollute lastTelegramError/lastTestStatus ---
    let cancelTestTransport = AsyncMockHTTPTransport { _ in
        throw CancellationError()
    }
    let cancelTestAlertService = await MainActor.run {
        AlertService(
            settings: raceSettings,
            secretStore: alertSecrets,
            telegramClient: TelegramAlertClient(transport: cancelTestTransport),
            localService: LocalAlertService { _, _, _ in }
        )
    }
    let cancelTestResult = await cancelTestAlertService.sendTelegramTestMessage()
    let (cancelTestLastErr, cancelTestLastStatus, cancelTestSending) = await MainActor.run {
        (cancelTestAlertService.lastTelegramError, cancelTestAlertService.lastTestStatus, cancelTestAlertService.isSendingTest)
    }
    let cancelTestFailed: Bool = { if case .failure = cancelTestResult { return true }; return false }()
    check("AlertService.sendTelegramTestMessage cancellation leaves lastTelegramError & lastTestStatus nil",
          cancelTestFailed && cancelTestLastErr == nil && cancelTestLastStatus == nil && !cancelTestSending,
          "err=\(cancelTestLastErr ?? "nil") status=\(cancelTestLastStatus ?? "nil")")
}

// MARK: - M1.2 Test Helpers (MockExchangeClient, ConcurrencyProbe, Synthetic Series)

private final class MockExchangeClient: ExchangeClient, @unchecked Sendable {
    typealias CandlesHandler = @Sendable (_ symbol: String, _ timeframe: Timeframe, _ market: MarketType, _ limit: Int, _ endTime: Date?) async throws -> [Candle]
    typealias TickersHandler = @Sendable (_ market: MarketType) async throws -> [Ticker]
    typealias CandleStreamHandler = @Sendable (_ symbol: String, _ timeframe: Timeframe, _ market: MarketType) -> AsyncThrowingStream<Candle, Error>

    let id: ExchangeID
    private let lock = NSLock()
    private let candlesHandler: CandlesHandler
    private let tickersHandler: TickersHandler
    private let candleStreamHandler: CandleStreamHandler?
    private var _candleCalls: [(symbol: String, timeframe: Timeframe, market: MarketType, limit: Int, endTime: Date?)] = []

    init(id: ExchangeID,
         candlesHandler: @escaping CandlesHandler,
         tickersHandler: @escaping TickersHandler = { _ in [] },
         candleStreamHandler: CandleStreamHandler? = nil) {
        self.id = id
        self.candlesHandler = candlesHandler
        self.tickersHandler = tickersHandler
        self.candleStreamHandler = candleStreamHandler
    }

    var candleCallCount: Int {
        lock.lock(); defer { lock.unlock() }
        return _candleCalls.count
    }

    var candleCalls: [(symbol: String, timeframe: Timeframe, market: MarketType, limit: Int, endTime: Date?)] {
        lock.lock(); defer { lock.unlock() }
        return _candleCalls
    }

    private func recordCandleCall(_ symbol: String, _ timeframe: Timeframe, _ market: MarketType, _ limit: Int, _ endTime: Date?) {
        lock.lock()
        _candleCalls.append((symbol, timeframe, market, limit, endTime))
        lock.unlock()
    }

    func candles(symbol: String, timeframe: Timeframe, market: MarketType, limit: Int, endTime: Date?) async throws -> [Candle] {
        recordCandleCall(symbol, timeframe, market, limit, endTime)
        return try await candlesHandler(symbol, timeframe, market, limit, endTime)
    }

    func tickers(market: MarketType) async throws -> [Ticker] {
        try await tickersHandler(market)
    }

    func tickerStream(symbols: [String], market: MarketType) -> AsyncThrowingStream<TickerUpdate, Error> {
        AsyncThrowingStream { $0.finish() }
    }

    func candleStream(symbol: String, timeframe: Timeframe, market: MarketType) -> AsyncThrowingStream<Candle, Error> {
        if let candleStreamHandler {
            return candleStreamHandler(symbol, timeframe, market)
        }
        return AsyncThrowingStream { $0.finish() }
    }

    func orderBook(symbol: String, market: MarketType, limit: Int) async throws -> OrderBookSnapshot {
        throw APIError.unsupported("orderBook")
    }

    func fundingRate(symbol: String) async throws -> FundingSnapshot {
        throw APIError.unsupported("fundingRate")
    }

    func openInterest(symbol: String) async throws -> OpenInterestSnapshot {
        throw APIError.unsupported("openInterest")
    }

    func longShortRatio(symbol: String) async throws -> LongShortSnapshot {
        throw APIError.unsupported("longShortRatio")
    }

    func recentLiquidations(symbol: String) async throws -> LiquidationSummary {
        throw APIError.unsupported("recentLiquidations")
    }
}

private actor ConcurrencyProbe {
    private var active = 0
    private var peak = 0
    private var total = 0
    private let barrierTarget: Int
    private var barrierReleased = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(barrierTarget: Int = 0) {
        self.barrierTarget = barrierTarget
    }

    func enter() async {
        active += 1
        total += 1
        if active > peak { peak = active }

        if barrierTarget > 1 && !barrierReleased {
            if active >= barrierTarget {
                barrierReleased = true
                let toResume = waiters
                waiters.removeAll()
                for w in toResume { w.resume() }
            } else {
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    if barrierReleased {
                        cont.resume()
                    } else {
                        waiters.append(cont)
                    }
                }
            }
        }
    }

    func exit() {
        active = max(0, active - 1)
    }

    func stats() -> (peak: Int, total: Int, active: Int) {
        (peak, total, active)
    }
}

private actor CounterActor {
    private var count = 0
    func increment() -> Int {
        count += 1
        return count
    }
    func value() -> Int { count }
}

private actor ProgressRecorder {
    private var records: [(Int, Int)] = []
    func record(_ fetched: Int, _ target: Int) {
        records.append((fetched, target))
    }
    func snapshot() -> [(Int, Int)] { records }
}

private actor MultiWaiterCancellationGate {
    private var arrivedCount = 0
    private var arrivalWaiter: CheckedContinuation<Void, Never>?
    private var waiters: [CheckedContinuation<Void, Error>] = []
    private var cancelled = false

    func waitForDelivery() async throws {
        arrivedCount += 1
        if let w = arrivalWaiter {
            arrivalWaiter = nil
            w.resume()
        }
        if cancelled {
            throw CancellationError()
        }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            if cancelled {
                cont.resume(throwing: CancellationError())
            } else {
                waiters.append(cont)
            }
        }
    }

    func waitUntilFirstArrived() async {
        if arrivedCount >= 1 { return }
        await withCheckedContinuation { cont in
            arrivalWaiter = cont
        }
    }

    func cancelAll() {
        cancelled = true
        let pending = waiters
        waiters.removeAll()
        for w in pending {
            w.resume(throwing: CancellationError())
        }
    }
}

@MainActor
private final class MainActorProgressBox {
    var records: [(Int, Int)] = []
}

private final class SyncScanProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var records: [(completed: Int, total: Int, failed: Int)] = []

    func record(completed: Int, total: Int, failed: Int) {
        lock.lock()
        records.append((completed, total, failed))
        lock.unlock()
    }

    func snapshot() -> [(completed: Int, total: Int, failed: Int)] {
        lock.lock()
        defer { lock.unlock() }
        return records
    }
}

private func allBacktestFieldsFinite(_ r: BacktestResult) -> Bool {
    guard r.winRatePercent.isFinite,
          r.maxDrawdownPercent.isFinite,
          r.netPnL.isFinite,
          r.netPnLPercent.isFinite,
          r.expectancyR.isFinite,
          r.expectancyUSD.isFinite,
          r.totalFeesUSD.isFinite,
          (r.profitFactor?.isFinite ?? true),
          (r.sharpeLikeRatio?.isFinite ?? true),
          r.equityCurve.allSatisfy({ $0.equity.isFinite }),
          r.perExpertAccuracy.allSatisfy({ $0.winRatePercent.isFinite && $0.averageR.isFinite }) else {
        return false
    }
    return r.trades.allSatisfy { t in
        t.signalConfidence.isFinite
            && t.plannedEntry.isFinite
            && t.entryPrice.isFinite
            && t.exitPrice.isFinite
            && t.finalExitPrice.isFinite
            && t.initialStopLoss.isFinite
            && t.tp1.isFinite && t.tp2.isFinite && t.tp3.isFinite
            && t.quantity.isFinite && t.notionalUSD.isFinite && t.riskUSD.isFinite
            && t.grossPnL.isFinite && t.feesUSD.isFinite && t.netPnL.isFinite && t.rMultiple.isFinite
    }
}

private enum M12Fixtures {
    /// Generates a deterministic smooth uptrend series (with gentle waves) that triggers actionable Long signals.
    static func makeTrendingSeries(count: Int,
                                   startPrice: Double = 100.0,
                                   driftPerBar: Double = 0.35,
                                   spread: Double = 0.65,
                                   startTime: TimeInterval = 1_700_000_000,
                                   step: TimeInterval = 3600) -> [Candle] {
        var out: [Candle] = []
        out.reserveCapacity(count)
        var price = startPrice
        for i in 0..<count {
            let open = price
            let wave = 0.08 * sin(Double(i) / 4.0)
            let delta = driftPerBar + (driftPerBar >= 0 ? wave : -wave)
            let close = max(1.0, open + delta)
            let high = max(open, close) + spread
            let low = max(0.5, min(open, close) - spread * 0.6)
            let vol = 200.0 + Double((i * 19) % 80) + (i % 7 == 0 ? 120.0 : 0.0)
            out.append(Candle(
                time: Date(timeIntervalSince1970: startTime + Double(i) * step),
                open: open, high: high, low: low, close: close,
                volume: vol, isClosed: true
            ))
            price = close
        }
        return out
    }

    /// Generates a multi-regime series (uptrend -> pullback -> reversal downtrend -> recovery) to produce both wins and losses.
    static func makeMixedRegimeSeries(count: Int = 480,
                                      startTime: TimeInterval = 1_700_000_000,
                                      step: TimeInterval = 3600) -> [Candle] {
        var out: [Candle] = []
        out.reserveCapacity(count)
        var price = 200.0
        for i in 0..<count {
            let open = price
            let delta: Double
            switch i {
            case 0..<230:
                delta = 0.40 + 0.05 * sin(Double(i) / 3.0)
            case 230..<260:
                delta = -1.60 // sharp pullback to stop out long entries
            case 260..<340:
                delta = 0.65 // strong rally to hit TPs
            case 340..<400:
                delta = -0.85 // downtrend for short setups
            default:
                delta = 0.90 // reversal to stop out shorts or hit long TPs
            }
            let close = max(10.0, open + delta)
            let high = max(open, close) + 0.8
            let low = max(5.0, min(open, close) - 0.8)
            out.append(Candle(
                time: Date(timeIntervalSince1970: startTime + Double(i) * step),
                open: open, high: high, low: low, close: close,
                volume: 250.0 + Double(i % 40) * 5.0, isClosed: true
            ))
            price = close
        }
        return out
    }

    static func makeTicker(symbol: String,
                           price: Double = 100.0,
                           change: Double = 2.5,
                           high: Double = 105.0,
                           low: Double = 95.0,
                           volume: Double = 10_000_000.0) -> Ticker {
        Ticker(symbol: symbol, lastPrice: price, changePercent: change,
               high24h: high, low24h: low, quoteVolume: volume)
    }

    static func makeBinanceRows(startMs: Int64, count: Int, stepMs: Int64, lastOpen: Bool = false) -> Data {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        var rows: [[Any]] = []
        for i in 0..<count {
            let openMs = startMs + Int64(i) * stepMs
            let closeMs = (lastOpen && i == count - 1) ? (nowMs + stepMs) : (openMs + stepMs - 1)
            let base = 100.0 + Double(i) * 0.5
            rows.append([
                openMs,
                String(format: "%.2f", base),
                String(format: "%.2f", base + 1.0),
                String(format: "%.2f", base - 0.5),
                String(format: "%.2f", base + 0.4),
                "125.5",
                closeMs
            ])
        }
        return (try? JSONSerialization.data(withJSONObject: rows)) ?? Data()
    }

    static func makeBybitPayload(startMs: Int64, count: Int, stepMs: Int64) -> Data {
        // Bybit returns newest first.
        var rows: [[String]] = []
        for i in stride(from: count - 1, through: 0, by: -1) {
            let openMs = startMs + Int64(i) * stepMs
            let base = 100.0 + Double(i) * 0.5
            rows.append([
                String(openMs),
                String(format: "%.2f", base),
                String(format: "%.2f", base + 1.0),
                String(format: "%.2f", base - 0.5),
                String(format: "%.2f", base + 0.4),
                "200.0"
            ])
        }
        let payload: [String: Any] = ["retCode": 0, "retMsg": "OK", "result": ["list": rows]]
        return (try? JSONSerialization.data(withJSONObject: payload)) ?? Data()
    }

    static func makeOKXPayload(startMs: Int64, count: Int, stepMs: Int64, lastUnconfirmed: Bool = false) -> Data {
        // OKX returns newest first; index 8 is confirm ("1" closed, "0" unclosed).
        var rows: [[String]] = []
        for i in stride(from: count - 1, through: 0, by: -1) {
            let openMs = startMs + Int64(i) * stepMs
            let base = 100.0 + Double(i) * 0.5
            let confirm = (lastUnconfirmed && i == count - 1) ? "0" : "1"
            rows.append([
                String(openMs),
                String(format: "%.2f", base),
                String(format: "%.2f", base + 1.0),
                String(format: "%.2f", base - 0.5),
                String(format: "%.2f", base + 0.4),
                "150.0", "0", "0", confirm
            ])
        }
        let payload: [String: Any] = ["code": "0", "msg": "", "data": rows]
        return (try? JSONSerialization.data(withJSONObject: payload)) ?? Data()
    }
}

// MARK: - 6. Feature #6 — Paginated Historical Candle Fetcher

private func runPhase3PaginationTests() async {
    // --- 6.1 Cursor math & overflow safety ---
    let sampleMs: Int64 = 1_700_000_000_000
    check("ExchangePagination.nextEndTimeMs Binance/Bybit = earliest-1, OKX = earliest",
          ExchangePagination.nextEndTimeMs(earliestOpenMs: sampleMs, exchange: .binance) == sampleMs - 1
          && ExchangePagination.nextEndTimeMs(earliestOpenMs: sampleMs, exchange: .bybit) == sampleMs - 1
          && ExchangePagination.nextEndTimeMs(earliestOpenMs: sampleMs, exchange: .okx) == sampleMs)

    check("nextEndTimeMs aliases match across ExchangeClient, ExchangeID, MarketDataService",
          BinanceClient.nextEndTimeMs(earliestOpenMs: sampleMs, exchange: .binance) == sampleMs - 1
          && BybitClient.nextEndTimeMs(earliestOpenMs: sampleMs, exchange: .bybit) == sampleMs - 1
          && OKXClient.nextEndTimeMs(earliestOpenMs: sampleMs, exchange: .okx) == sampleMs
          && ExchangeID.nextEndTimeMs(earliestOpenMs: sampleMs, exchange: .binance) == sampleMs - 1
          && ExchangeID.okx.nextEndTimeMs(earliestOpenMs: sampleMs) == sampleMs
          && MarketDataService.nextEndTimeMs(earliestOpenMs: sampleMs, exchange: .binance) == sampleMs - 1
          && MarketDataService.nextEndTimeMs(earliestOpenMs: sampleMs, exchange: .okx) == sampleMs)

    check("nextEndTimeMs boundary safety (Int64.min, -1, 0, 1, Int64.max)",
          ExchangePagination.nextEndTimeMs(earliestOpenMs: Int64.min, exchange: .binance) == 0
          && ExchangePagination.nextEndTimeMs(earliestOpenMs: Int64.min, exchange: .okx) == 0
          && ExchangePagination.nextEndTimeMs(earliestOpenMs: -1, exchange: .bybit) == 0
          && ExchangePagination.nextEndTimeMs(earliestOpenMs: 0, exchange: .binance) == 0
          && ExchangePagination.nextEndTimeMs(earliestOpenMs: 1, exchange: .binance) == 0
          && ExchangePagination.nextEndTimeMs(earliestOpenMs: 1, exchange: .okx) == 1
          && ExchangePagination.nextEndTimeMs(earliestOpenMs: Int64.max, exchange: .binance) == Int64.max - 1
          && ExchangePagination.nextEndTimeMs(earliestOpenMs: Int64.max, exchange: .okx) == Int64.max)

    check("ExchangePagination.epochMilliseconds guards NaN/±Inf/overflow & preserves exact ms round-trip",
          ExchangePagination.epochMilliseconds(from: Date(timeIntervalSince1970: .nan)) == nil
          && ExchangePagination.epochMilliseconds(from: Date(timeIntervalSince1970: .infinity)) == nil
          && ExchangePagination.epochMilliseconds(from: Date(timeIntervalSince1970: -.infinity)) == nil
          && ExchangePagination.epochMilliseconds(from: Date(timeIntervalSince1970: 1e20)) == nil
          && (ExchangePagination.epochMilliseconds(from: Date.distantPast) ?? 1) < 0
          && (ExchangePagination.epochMilliseconds(from: Date.distantFuture) ?? 0) > 0
          && ExchangePagination.epochMilliseconds(from: Date(timeIntervalSince1970: Double(1_699_999_999_999) / 1000.0)) == 1_699_999_999_999
          && ExchangePagination.epochMilliseconds(from: Date(timeIntervalSince1970: Double(1_700_000_000_001) / 1000.0)) == 1_700_000_000_001)

    // --- 6.2 ExchangeClients URL contracts, limits, mirror fallback & boundary inputs ---
    let binanceTransport = MockHTTPTransport { req in
        let host = req.url?.host ?? ""
        if host == "api.binance.com" {
            return (Data(), 451)
        }
        return (M12Fixtures.makeBinanceRows(startMs: 1_700_000_000_000, count: 3, stepMs: 3_600_000), 200)
    }
    let binanceClient = BinanceClient(transport: binanceTransport)
    do {
        let spotBars1 = try await binanceClient.candles(symbol: "BTCUSDT", timeframe: .h1, market: .spot, limit: 5000, endTime: nil)
        let spotReq1 = binanceTransport.recordedRequests.last?.url?.absoluteString ?? ""
        let spotBars2 = try await binanceClient.candles(
            symbol: "BTCUSDT", timeframe: .h1, market: .spot, limit: 5000,
            endTime: Date(timeIntervalSince1970: 1_699_999_999.999)
        )
        let spotReq2 = binanceTransport.recordedRequests.last?.url?.absoluteString ?? ""
        // Page 1 tried api.binance.com (451) then data-api.binance.vision (200); Page 2 went straight to vision (total 3 calls)!
        check("Binance Spot mirror fallback remembers data-api.binance.vision & attaches endTime",
              spotBars1.count == 3 && spotBars2.count == 3
              && binanceTransport.callCount == 3
              && spotReq1.contains("data-api.binance.vision") && spotReq1.contains("limit=1000") && !spotReq1.contains("endTime=")
              && spotReq2.contains("data-api.binance.vision") && spotReq2.contains("endTime=1699999999999"),
              "calls=\(binanceTransport.callCount) req1=\(spotReq1) req2=\(spotReq2)")

        let futURL = try BinanceClient.candlesURL(base: "https://fapi.binance.com/fapi/v1", symbol: "BTCUSDT", timeframe: .h1, market: .futures, limit: 2500, endTimeMs: 1_700_000_000_000)
        check("Binance Futures caps limit at 1500 & attaches endTime",
              futURL.absoluteString.contains("fapi.binance.com/fapi/v1/klines")
              && futURL.absoluteString.contains("limit=1500")
              && futURL.absoluteString.contains("endTime=1700000000000"),
              futURL.absoluteString)
    } catch {
        check("Binance paginated client", false, "\(error)")
    }

    let bybitTransport = MockHTTPTransport { _ in
        (M12Fixtures.makeBybitPayload(startMs: 1_700_000_000_000, count: 4, stepMs: 3_600_000), 200)
    }
    let bybitClient = BybitClient(transport: bybitTransport)
    do {
        let bybitBars = try await bybitClient.candles(
            symbol: "ETHUSDT", timeframe: .h1, market: .futures, limit: 2500,
            endTime: Date(timeIntervalSince1970: 1_700_010_800.0)
        )
        let bybitURL = bybitTransport.lastRequest?.url?.absoluteString ?? ""
        let ascending = zip(bybitBars, bybitBars.dropFirst()).allSatisfy { $0.time < $1.time }
        check("Bybit uses category=linear, caps limit=1000, attaches end=<ms>, reverses to ascending",
              bybitBars.count == 4 && ascending
              && bybitURL.contains("category=linear")
              && bybitURL.contains("limit=1000")
              && bybitURL.contains("end=1700010800000"),
              bybitURL)
    } catch {
        check("Bybit paginated client", false, "\(error)")
    }

    let okxTransport = MockHTTPTransport { req in
        let isHist = req.url?.path.contains("history-candles") ?? false
        return (M12Fixtures.makeOKXPayload(startMs: 1_700_000_000_000, count: 3, stepMs: 3_600_000, lastUnconfirmed: !isHist), 200)
    }
    let okxClient = OKXClient(transport: okxTransport)
    do {
        let recent = try await okxClient.candles(symbol: "BTCUSDT", timeframe: .h1, market: .futures, limit: 500)
        let recentURL = okxTransport.recordedRequests[0].url?.absoluteString ?? ""
        let hist = try await okxClient.candles(
            symbol: "BTCUSDT", timeframe: .h1, market: .futures, limit: 500,
            endTime: Date(timeIntervalSince1970: 1_700_000_000.0)
        )
        let histURL = okxTransport.recordedRequests[1].url?.absoluteString ?? ""
        let okxAsc = zip(recent, recent.dropFirst()).allSatisfy { $0.time < $1.time }
        check("OKX uses /candles (limit<=300) when endTime=nil and /history-candles (limit<=100, after=<ms>) when endTime!=nil",
              recent.count == 3 && recent.last?.isClosed == false && hist.count == 3 && hist.last?.isClosed == true && okxAsc
              && recentURL.contains("/market/candles?") && recentURL.contains("limit=300") && !recentURL.contains("after=")
              && histURL.contains("/market/history-candles?") && histURL.contains("limit=100") && histURL.contains("after=1700000000000"),
              "recent=\(recentURL) hist=\(histURL)")

        // Backward-compatibility check on existential `any ExchangeClient` 4-arg call
        let existential: any ExchangeClient = okxClient
        let fourArg = try await existential.candles(symbol: "BTCUSDT", timeframe: .h1, market: .spot, limit: 10)
        check("4-arg ExchangeClient.candles backward compatibility works on concrete & existential types",
              fourArg.count == 3)
    } catch {
        check("OKX paginated client", false, "\(error)")
    }

    // Boundary inputs across all 3 clients -> 0 HTTP calls
    let zeroCallTransport = MockHTTPTransport { _ in
        (Data("[]".utf8), 200)
    }
    let boundaryClients: [any ExchangeClient] = [
        BinanceClient(transport: zeroCallTransport),
        BybitClient(transport: zeroCallTransport),
        OKXClient(transport: zeroCallTransport)
    ]
    var boundaryOK = true
    for c in boundaryClients {
        do {
            let r0 = try await c.candles(symbol: "BTCUSDT", timeframe: .h1, market: .spot, limit: 0, endTime: nil)
            let rNeg = try await c.candles(symbol: "BTCUSDT", timeframe: .h1, market: .spot, limit: -5, endTime: nil)
            let rEpoch0 = try await c.candles(symbol: "BTCUSDT", timeframe: .h1, market: .spot, limit: 10, endTime: Date(timeIntervalSince1970: 0))
            let rPast = try await c.candles(symbol: "BTCUSDT", timeframe: .h1, market: .spot, limit: 10, endTime: Date.distantPast)
            if !r0.isEmpty || !rNeg.isEmpty || !rEpoch0.isEmpty || !rPast.isEmpty { boundaryOK = false }
        } catch {
            boundaryOK = false
        }
        do {
            _ = try await c.candles(symbol: "BTCUSDT", timeframe: .h1, market: .spot, limit: 10, endTime: Date(timeIntervalSince1970: .nan))
            boundaryOK = false
        } catch APIError.invalidURL {
            // expected
        } catch {
            boundaryOK = false
        }
    }
    check("All 3 clients guard limit<=0, epoch<=0/distantPast -> [] and NaN endTime -> invalidURL with 0 HTTP calls",
          boundaryOK && zeroCallTransport.callCount == 0,
          "calls=\(zeroCallTransport.callCount)")

    // --- 6.2b Raw parseCandles hardening (real JSONSerialization: numeric 0/1 PASS, booleans/negatives/inverted/extreme DROP) ---
    let binanceHardeningJSON = """
    [
      [1700000000000, 1, 2, 1, 1, 0, 1700003599999],
      [1700003600000, "100", "100", "99", "100.01", "0", 1700007199999],
      [1700007200000, -100, 105, 95, 100, 10, 1700010799999],
      [1700010800000, 0, 105, 95, 100, 10, 1700014399999],
      [1700014400000, 100, 105, 95, 100, -50, 1700017999999],
      [1700018000000, 100, 80, 120, 100, 10, 1700021599999],
      [1700021600000, true, 105, 95, 100, 10, 1700025199999],
      [1700025200000, 100, 105, 95, 100, false, 1700028799999],
      [true, 100, 105, 95, 100, 10, 1700032399999],
      [1700028800000, 100, 105, 95, 100, 10, true],
      [1700032400000, "1e308", "1e308", "1e308", "1e308", "10", 1700035999999],
      [1700036000000, "1e-300", "1e-300", "1e-300", "1e-300", "10", 1700039599999],
      [1700039600000, "100", "105", "95", "100", "1e308", 1700043199999],
      [1700043200000, "NaN", "105", "95", "100", "10", 1700046799999],
      [1700046800000, "Infinity", "105", "95", "100", "10", 1700050399999],
      [-1000, 100, 105, 95, 100, 10, 1700053999999],
      [1e20, 100, 105, 95, 100, 10, 1700057599999]
    ]
    """
    let bybitHardeningJSON = """
    [
      [1e20, 100, 105, 95, 100, 10],
      [-1000, 100, 105, 95, 100, 10],
      [1700046800000, "Infinity", "105", "95", "100", "10"],
      [1700043200000, "NaN", "105", "95", "100", "10"],
      [1700039600000, "100", "105", "95", "100", "1e308"],
      [1700036000000, "1e-300", "1e-300", "1e-300", "1e-300", "10"],
      [1700032400000, "1e308", "1e308", "1e308", "1e308", "10"],
      [true, 100, 105, 95, 100, 10],
      [1700025200000, 100, 105, 95, 100, false],
      [1700021600000, true, 105, 95, 100, 10],
      [1700018000000, 100, 80, 120, 100, 10],
      [1700014400000, 100, 105, 95, 100, -50],
      [1700010800000, 0, 105, 95, 100, 10],
      [1700007200000, -100, 105, 95, 100, 10],
      ["1700003600000", "100", "100", "99", "100.01", "0"],
      [1700000000000, 1, 2, 1, 1, 0]
    ]
    """
    let okxHardeningJSON = """
    [
      [1e20, 100, 105, 95, 100, 10, "0", "0", "1"],
      [-1000, 100, 105, 95, 100, 10, "0", "0", "1"],
      [1700046800000, "Infinity", "105", "95", "100", "10", "0", "0", "1"],
      [1700043200000, "NaN", "105", "95", "100", "10", "0", "0", "1"],
      [1700039600000, "100", "105", "95", "100", "1e308", "0", "0", "1"],
      [1700036000000, "1e-300", "1e-300", "1e-300", "1e-300", "10", "0", "0", "1"],
      [1700032400000, "1e308", "1e308", "1e308", "1e308", "10", "0", "0", "1"],
      [true, 100, 105, 95, 100, 10, "0", "0", "1"],
      [1700025200000, 100, 105, 95, 100, false, "0", "0", "1"],
      [1700021600000, true, 105, 95, 100, 10, "0", "0", "1"],
      [1700018000000, 100, 80, 120, 100, 10, "0", "0", "1"],
      [1700014400000, 100, 105, 95, 100, -50, "0", "0", "1"],
      [1700010800000, 0, 105, 95, 100, 10, "0", "0", "1"],
      [1700007200000, -100, 105, 95, 100, 10, "0", "0", "1"],
      ["1700003600000", "100", "100", "99", "100.01", "0", "0", "0", true],
      [1700000000000, 1, 2, 1, 1, 0, "0", "0", 1]
    ]
    """
    let binHardRows = (try? JSONSerialization.jsonObject(with: Data(binanceHardeningJSON.utf8)) as? [[Any]]) ?? []
    let bybHardRows = (try? JSONSerialization.jsonObject(with: Data(bybitHardeningJSON.utf8)) as? [[Any]]) ?? []
    let okxHardRows = (try? JSONSerialization.jsonObject(with: Data(okxHardeningJSON.utf8)) as? [[Any]]) ?? []
    let binHardParsed = BinanceClient.parseCandles(binHardRows, nowMs: 1_700_100_000_000)
    let bybHardParsed = BybitClient.parseCandles(bybHardRows, timeframe: .h1, now: Date(timeIntervalSince1970: 1_700_100_000))
    let okxHardParsed = OKXClient.parseCandles(okxHardRows)

    func hardeningRowsValid(_ parsed: [Candle]) -> Bool {
        guard parsed.count == 2 else { return false }
        let r0 = parsed[0]
        let r1 = parsed[1]
        return r0.open == 1.0 && r0.high == 2.0 && r0.low == 1.0 && r0.close == 1.0 && r0.volume == 0.0
            && r1.open == 100.0 && r1.high == 100.01 && r1.low == 99.0 && r1.close == 100.01 && r1.volume == 0.0
    }
    check("ExchangeClients.parseCandles (Binance/Bybit/OKX) accepts numeric JSON 0/1 & normalizes envelope, drops bools/neg/zero/inverted/1e308/NaN/bad openMs",
          hardeningRowsValid(binHardParsed)
          && hardeningRowsValid(bybHardParsed)
          && hardeningRowsValid(okxHardParsed)
          && okxHardParsed[0].isClosed == true
          && okxHardParsed[1].isClosed == false,
          "bin=\(binHardParsed.count) byb=\(bybHardParsed.count) okx=\(okxHardParsed.count) okxClosed=\(okxHardParsed.map(\.isClosed))")

    // --- 6.3 Multi-page pagination across Binance, Bybit, OKX + overlap dedup + unclosed tail ---
    let stepMs: Int64 = 3_600_000
    let baseOriginMs: Int64 = 1_700_000_000_000
    let totalUniverseBars = 620
    let fullSeries: [Candle] = (0..<totalUniverseBars).map { i in
        let openMs = baseOriginMs + Int64(i) * stepMs
        let isLast = (i == totalUniverseBars - 1)
        return Candle(
            time: Date(timeIntervalSince1970: Double(openMs) / 1000.0),
            open: 100.0 + Double(i), high: 101.0 + Double(i), low: 99.0 + Double(i), close: 100.5 + Double(i),
            volume: 100.0, isClosed: !isLast
        )
    }

    // OKX multi-page (300 first page, then 100/page with strict `< after`)
    let okxPagedTransport = MockHTTPTransport { req in
        let url = req.url!
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let items = Dictionary(uniqueKeysWithValues: (comps?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        let limit = Int(items["limit"] ?? "100") ?? 100
        let isHist = url.path.contains("history-candles")
        let filtered: [Candle]
        if let afterStr = items["after"], let afterMs = Int64(afterStr) {
            // OKX `after`: strictly older (`< afterMs`)
            filtered = fullSeries.filter { Int64(($0.time.timeIntervalSince1970 * 1000).rounded()) < afterMs }
        } else {
            filtered = fullSeries
        }
        let slice = Array(filtered.suffix(limit))
        let rows: [[String]] = slice.reversed().map { c in
            [
                String(Int64((c.time.timeIntervalSince1970 * 1000).rounded())),
                String(c.open), String(c.high), String(c.low), String(c.close), String(c.volume),
                "0", "0", c.isClosed ? "1" : "0"
            ]
        }
        let data = (try? JSONSerialization.data(withJSONObject: ["code": "0", "msg": "", "data": rows])) ?? Data()
        // Validate endpoint switch invariant on every page
        if isHist && limit > 100 { return (Data(), 400) }
        return (data, 200)
    }
    let okxPagedClient = OKXClient(transport: okxPagedTransport)
    let okxProg = ProgressRecorder()
    do {
        let fetched = try await MarketDataService.fetchPaginatedCandles(
            client: okxPagedClient,
            symbol: "BTCUSDT", timeframe: .h1, market: .futures,
            targetCount: 550, includeUnclosedTail: false,
            interPageDelayNanoseconds: 0,
            onProgress: { f, t in await okxProg.record(f, t) }
        )
        let snaps = await okxProg.snapshot()
        let monotonicProg = zip(snaps, snaps.dropFirst()).allSatisfy { $0.0 <= $1.0 }
        let strictlyAsc = zip(fetched, fetched.dropFirst()).allSatisfy { $0.time < $1.time }
        let allClosed = fetched.allSatisfy(\.isClosed)
        let expectedLatest = fullSeries[totalUniverseBars - 2].time
        check("OKX multi-page pagination stitches 550 closed ascending bars (300 + 3x100) with monotonic progress",
              fetched.count == 550 && strictlyAsc && allClosed && fetched.last?.time == expectedLatest
              && okxPagedTransport.callCount == 4 && monotonicProg && snaps.last?.0 == 550 && snaps.last?.1 == 550,
              "count=\(fetched.count) calls=\(okxPagedTransport.callCount) prog=\(snaps)")
    } catch {
        check("OKX multi-page pagination", false, "\(error)")
    }

    // Overlap dedup preferring isClosed == true + suffix(targetCount) + includeUnclosedTail == true
    let overlapCounter = CounterActor()
    do {
        let overlapRes = try await MarketDataService.fetchPaginatedCandles(
            exchange: .binance, market: .spot, targetCount: 5, includeUnclosedTail: false,
            interPageDelayNanoseconds: 0
        ) { _, _ in
            let n = await overlapCounter.increment()
            if n == 1 {
                // Page 1 returns 2 closed bars (open 10, 11) + 1 unclosed tail bar (open 12); Page 2 overlaps open 10 + 4 older closed bars.
                return [
                    Candle(time: Date(timeIntervalSince1970: 1_700_003_600), open: 10, high: 11, low: 9, close: 10, volume: 1, isClosed: true),
                    Candle(time: Date(timeIntervalSince1970: 1_700_007_200), open: 11, high: 12, low: 10, close: 11, volume: 1, isClosed: true),
                    Candle(time: Date(timeIntervalSince1970: 1_700_010_800), open: 12, high: 13, low: 11, close: 12, volume: 1, isClosed: false)
                ]
            } else {
                // Page 2 overlaps bar at 1_700_003_600 + adds 4 older bars (total 6 closed -> trimmed to suffix(5))
                return [
                    Candle(time: Date(timeIntervalSince1970: 1_699_989_200), open: 6, high: 7, low: 5, close: 6, volume: 1, isClosed: true),
                    Candle(time: Date(timeIntervalSince1970: 1_699_992_800), open: 7, high: 8, low: 6, close: 7, volume: 1, isClosed: true),
                    Candle(time: Date(timeIntervalSince1970: 1_699_996_400), open: 8, high: 9, low: 7, close: 8, volume: 1, isClosed: true),
                    Candle(time: Date(timeIntervalSince1970: 1_700_000_000), open: 9, high: 10, low: 8, close: 9, volume: 1, isClosed: true),
                    Candle(time: Date(timeIntervalSince1970: 1_700_003_600), open: 10, high: 11, low: 9, close: 10, volume: 1, isClosed: true)
                ]
            }
        }
        let strictAsc = zip(overlapRes, overlapRes.dropFirst()).allSatisfy { $0.time < $1.time }
        check("fetchPaginatedCandles deduplicates overlaps, drops unclosed tail, and takes most recent suffix(targetCount)",
              overlapRes.count == 5 && strictAsc && overlapRes.allSatisfy(\.isClosed)
              && overlapRes.first?.open == 7.0 && overlapRes.last?.open == 11.0,
              "opens=\(overlapRes.map(\.open))")

        // Page-1 remaining+1 optimization: 50 closed + 1 unclosed -> 1 call
        let onePageCalls = CounterActor()
        let onePageRes = try await MarketDataService.fetchPaginatedCandles(
            exchange: .binance, market: .spot, targetCount: 50, includeUnclosedTail: false,
            interPageDelayNanoseconds: 0
        ) { limit, _ in
            _ = await onePageCalls.increment()
            return (0..<limit).map { idx in
                Candle(time: Date(timeIntervalSince1970: 1_700_000_000 + Double(idx) * 60),
                       open: 10, high: 11, low: 9, close: 10, volume: 1, isClosed: idx < limit - 1)
            }
        }
        let onePageCount = await onePageCalls.value()
        check("fetchPaginatedCandles Page-1 (remaining+1) buffer satisfies targetCount in 1 HTTP call despite live tail",
              onePageRes.count == 50 && onePageCount == 1,
              "count=\(onePageRes.count) calls=\(onePageCount)")

        // Termination: targetCount <= 0, stuck cursor, empty page, HTTP 429 on page 2 vs page 1
        let zeroTargetCalls = CounterActor()
        let zeroTarget = try await MarketDataService.fetchPaginatedCandles(
            exchange: .binance, market: .spot, targetCount: 0, interPageDelayNanoseconds: 0
        ) { _, _ in
            _ = await zeroTargetCalls.increment()
            return []
        }
        let zeroCallsVal = await zeroTargetCalls.value()
        check("fetchPaginatedCandles targetCount <= 0 returns [] with 0 calls",
              zeroTarget.isEmpty && zeroCallsVal == 0)

        let stuckCalls = CounterActor()
        let stuckRes = try await MarketDataService.fetchPaginatedCandles(
            exchange: .binance, market: .spot, targetCount: 50, maxPages: 10, interPageDelayNanoseconds: 0
        ) { _, _ in
            _ = await stuckCalls.increment()
            return [Candle(time: Date(timeIntervalSince1970: 1_700_000_000), open: 10, high: 11, low: 9, close: 10, volume: 1, isClosed: true)]
        }
        let stuckCount = await stuckCalls.value()
        check("fetchPaginatedCandles stops cleanly on stuck cursor (earliestMs >= prev)",
              stuckRes.count == 1 && stuckCount == 2,
              "count=\(stuckRes.count) calls=\(stuckCount)")

        let rl2Calls = CounterActor()
        let rl2Res = try await MarketDataService.fetchPaginatedCandles(
            exchange: .binance, market: .spot, targetCount: 100, interPageDelayNanoseconds: 0
        ) { _, _ in
            let n = await rl2Calls.increment()
            if n == 1 {
                return (0..<40).map { i in
                    Candle(time: Date(timeIntervalSince1970: 1_700_000_000 + Double(i) * 60),
                           open: 10, high: 11, low: 9, close: 10, volume: 1, isClosed: true)
                }
            }
            throw APIError.badStatus(429, "api.binance.com")
        }
        check("fetchPaginatedCandles returns partial candles gracefully on HTTP 429 on page 2",
              rl2Res.count == 40,
              "count=\(rl2Res.count)")

        var rl1Threw = false
        do {
            _ = try await MarketDataService.fetchPaginatedCandles(
                exchange: .binance, market: .spot, targetCount: 100, interPageDelayNanoseconds: 0
            ) { _, _ in
                throw APIError.badStatus(429, "api.binance.com")
            }
        } catch APIError.badStatus(429, _) {
            rl1Threw = true
        }
        check("fetchPaginatedCandles rethrows HTTP 429 on page 1 (enabling exchange fallback)", rl1Threw)
    } catch {
        check("fetchPaginatedCandles core scenarios", false, "\(error)")
    }

    // Binance & Bybit multi-page pagination exact cursor step (`earliest - 1`) + includeUnclosedTail == true
    let binanceMultiTransport = MockHTTPTransport { req in
        let comps = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)
        let items = Dictionary(uniqueKeysWithValues: (comps?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        let limit = Int(items["limit"] ?? "100") ?? 100
        let filtered: [Candle]
        if let endStr = items["endTime"], let endMs = Int64(endStr) {
            filtered = fullSeries.filter { Int64(($0.time.timeIntervalSince1970 * 1000).rounded()) <= endMs }
        } else {
            filtered = fullSeries
        }
        let slice = Array(filtered.suffix(min(limit, 120)))
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let rows: [[Any]] = slice.map { c in
            let openMs = Int64((c.time.timeIntervalSince1970 * 1000).rounded())
            let closeMs = c.isClosed ? (openMs + stepMs - 1) : (nowMs + stepMs)
            return [openMs, String(c.open), String(c.high), String(c.low), String(c.close), String(c.volume), closeMs]
        }
        let data = (try? JSONSerialization.data(withJSONObject: rows)) ?? Data()
        return (data, 200)
    }
    let bybitMultiTransport = MockHTTPTransport { req in
        let comps = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)
        let items = Dictionary(uniqueKeysWithValues: (comps?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        let limit = Int(items["limit"] ?? "100") ?? 100
        let filtered: [Candle]
        if let endStr = items["end"], let endMs = Int64(endStr) {
            filtered = fullSeries.filter { Int64(($0.time.timeIntervalSince1970 * 1000).rounded()) <= endMs }
        } else {
            filtered = fullSeries
        }
        let slice = Array(filtered.suffix(min(limit, 120)))
        let rows: [[String]] = slice.reversed().map { c in
            let openMs = Int64((c.time.timeIntervalSince1970 * 1000).rounded())
            return [String(openMs), String(c.open), String(c.high), String(c.low), String(c.close), String(c.volume)]
        }
        let data = (try? JSONSerialization.data(withJSONObject: ["retCode": 0, "retMsg": "OK", "result": ["list": rows]])) ?? Data()
        return (data, 200)
    }
    do {
        let binClient = BinanceClient(transport: binanceMultiTransport)
        let binPaged = try await MarketDataService.fetchPaginatedCandles(
            client: binClient, symbol: "BTCUSDT", timeframe: .h1, market: .futures,
            targetCount: 300, includeUnclosedTail: true, interPageDelayNanoseconds: 0
        )
        let binReq2 = binanceMultiTransport.recordedRequests[1].url?.absoluteString ?? ""
        let bybClient = BybitClient(transport: bybitMultiTransport)
        let bybPaged = try await MarketDataService.fetchPaginatedCandles(
            client: bybClient, symbol: "BTCUSDT", timeframe: .h1, market: .futures,
            targetCount: 300, includeUnclosedTail: false, interPageDelayNanoseconds: 0
        )
        let bybReq2 = bybitMultiTransport.recordedRequests[1].url?.absoluteString ?? ""
        let binAsc = zip(binPaged, binPaged.dropFirst()).allSatisfy { $0.time < $1.time }
        let bybAsc = zip(bybPaged, bybPaged.dropFirst()).allSatisfy { $0.time < $1.time }
        let expectedCursorMs = baseOriginMs + Int64(totalUniverseBars - 120) * stepMs - 1
        check("Binance & Bybit multi-page pagination step cursor by earliest-1 & includeUnclosedTail retains live bar",
              binPaged.count == 300 && binAsc && binPaged.last?.isClosed == false
              && binReq2.contains("endTime=\(expectedCursorMs)")
              && bybPaged.count == 300 && bybAsc
              && bybReq2.contains("end=\(expectedCursorMs)"),
              "bin=\(binPaged.count) byb=\(bybPaged.count) expCursor=\(expectedCursorMs) binReq2=\(binReq2) bybReq2=\(bybReq2)")
    } catch {
        check("Binance & Bybit multi-page pagination", false, "\(error)")
    }

    // --- 6.4 MarketDataService.historicalCandles fallback (451/403 -> OKX) + cancellation ---
    let (mdsFallback, fallbackBinance, fallbackBybit, fallbackOKX) = await MainActor.run {
        let fallbackDefaults = UserDefaults(suiteName: "ApexSignals.M12.Pagination.\(UUID().uuidString)")!
        let s = AppSettings(defaults: fallbackDefaults)
        s.primaryExchange = .binance
        s.autoFallback = true
        let b = MockExchangeClient(id: .binance) { _, _, _, _, _ in
            throw APIError.badStatus(451, "fapi.binance.com")
        }
        let y = MockExchangeClient(id: .bybit) { _, _, _, _, _ in
            throw APIError.badStatus(403, "api.bybit.com")
        }
        let o = MockExchangeClient(id: .okx) { _, _, _, limit, endTime in
            let filtered: [Candle]
            if let endTime, let afterMs = ExchangePagination.epochMilliseconds(from: endTime) {
                filtered = fullSeries.filter { Int64(($0.time.timeIntervalSince1970 * 1000).rounded()) < afterMs }
            } else {
                filtered = fullSeries
            }
            return Array(filtered.suffix(limit))
        }
        return (MarketDataService(settings: s, clients: [.binance: b, .bybit: y, .okx: o]), b, y, o)
    }

    let mainActorProgressBox = await MainActor.run { MainActorProgressBox() }
    do {
        let hist = try await mdsFallback.historicalCandles(
            symbol: "BTCUSDT", timeframe: .h1, market: .futures,
            targetCount: 420, includeUnclosedTail: false, interPageDelayNanoseconds: 0
        ) { fetched, target in
            mainActorProgressBox.records.append((fetched, target))
        }
        let (activeSrc, mainActorProgressLog) = await MainActor.run {
            (mdsFallback.activeSource[.futures], mainActorProgressBox.records)
        }
        let orderedProg = zip(mainActorProgressLog, mainActorProgressLog.dropFirst()).allSatisfy { $0.0 <= $1.0 }
        check("MarketDataService.historicalCandles falls back Binance(451)->Bybit(403)->OKX & delivers ordered MainActor progress",
              hist.count == 420 && activeSrc == .okx
              && fallbackBinance.candleCallCount == 1 && fallbackBybit.candleCallCount == 1 && fallbackOKX.candleCallCount == 3
              && orderedProg && mainActorProgressLog.last?.0 == 420,
              "count=\(hist.count) src=\(String(describing: activeSrc)) okxCalls=\(fallbackOKX.candleCallCount) prog=\(mainActorProgressLog)")
    } catch {
        check("MarketDataService.historicalCandles fallback", false, "\(error)")
    }

    // Cancellation during page fetch MUST NOT trigger fallback to Bybit/OKX
    let cancelGate = CancellableDeliveryGate()
    let (mdsCancel, cancelBybit) = await MainActor.run {
        let s = AppSettings(defaults: UserDefaults(suiteName: "ApexSignals.M12.Cancel.\(UUID().uuidString)")!)
        s.primaryExchange = .binance
        s.autoFallback = true
        let b = MockExchangeClient(id: .binance) { _, _, _, _, _ in
            try await cancelGate.waitForDelivery()
            return []
        }
        let y = MockExchangeClient(id: .bybit) { _, _, _, _, _ in
            return fullSeries
        }
        return (MarketDataService(settings: s, clients: [.binance: b, .bybit: y]), y)
    }
    let cancelFetchTask = Task<[Candle], Error> {
        try await mdsCancel.historicalCandles(
            symbol: "BTCUSDT", timeframe: .h1, market: .futures, targetCount: 100, interPageDelayNanoseconds: 0
        )
    }
    await cancelGate.waitUntilArrived()
    cancelFetchTask.cancel()
    await cancelGate.cancelDelivery()
    var caughtCancel = false
    do {
        _ = try await cancelFetchTask.value
    } catch is CancellationError {
        caughtCancel = true
    } catch {
        caughtCancel = false
    }
    check("MarketDataService.historicalCandles cancellation throws CancellationError with 0 fallback calls",
          caughtCancel && cancelBybit.candleCallCount == 0,
          "cancel=\(caughtCancel) bybitCalls=\(cancelBybit.candleCallCount)")

    // Cancellation during inter-page delay throws immediately
    let delayGate = FirstCallGate()
    let delayTask = Task<[Candle], Error> {
        try await MarketDataService.fetchPaginatedCandles(
            exchange: .binance, market: .spot, targetCount: 200,
            interPageDelayNanoseconds: 5_000_000_000
        ) { _, _ in
            _ = await delayGate.onCall()
            return Array(fullSeries.suffix(50))
        }
    }
    await delayGate.waitForFirstCall()
    await delayGate.release()
    // Give loop a moment to enter inter-page sleep, then cancel immediately
    try? await Task.sleep(nanoseconds: 25_000_000)
    let delayCancelStart = Date()
    delayTask.cancel()
    var delayCancelled = false
    do {
        _ = try await delayTask.value
    } catch is CancellationError {
        delayCancelled = true
    } catch {
        delayCancelled = false
    }
    let delayCancelElapsed = Date().timeIntervalSince(delayCancelStart)
    check("fetchPaginatedCandles cancels promptly during inter-page delay",
          delayCancelled && delayCancelElapsed < 2.0,
          "cancelled=\(delayCancelled) elapsed=\(String(format: "%.3fs", delayCancelElapsed))")
}

// MARK: - 7. Feature #7 — Historical Backtester

private func runPhase3BacktestTests() async {
    // --- 7.1 Insufficient candles validation & BacktestLookback ---
    var threw0 = false, threw201 = false, threwCustom51 = false
    do {
        _ = try BacktestEngine.run(candles: [], config: BacktestConfig(symbol: "BTCUSDT"))
    } catch BacktestError.insufficientCandles(let found, let required) {
        threw0 = (found == 0 && required == 202)
    } catch {}

    let bars201 = M12Fixtures.makeTrendingSeries(count: 201)
    do {
        _ = try BacktestEngine.run(candles: bars201, config: BacktestConfig(symbol: "BTCUSDT"))
    } catch BacktestError.insufficientCandles(let found, let required) {
        threw201 = (found == 201 && required == 202)
    } catch {}

    do {
        _ = try BacktestEngine.run(
            candles: Array(bars201.prefix(51)),
            config: BacktestConfig(symbol: "BTCUSDT", warmupBars: 50)
        )
    } catch BacktestError.insufficientCandles(let found, let required) {
        threwCustom51 = (found == 51 && required == 52)
    } catch {}

    let lbCounts = BacktestLookback.allCases.map { $0.targetCandleCount(for: .h1, warmupBars: 200) }
    check("BacktestEngine validates insufficientCandles (0, 201 -> 202; warmup 50 -> 52) & BacktestLookback monotonic",
          threw0 && threw201 && threwCustom51 && zip(lbCounts, lbCounts.dropFirst()).allSatisfy { $0 <= $1 },
          "lb=\(lbCounts)")

    // --- 7.2 Determinism & accounting identities ---
    let mixedBars = M12Fixtures.makeMixedRegimeSeries(count: 480)
    let baseCfg = BacktestConfig(symbol: "BTCUSDT", market: .futures, timeframe: .h1, warmupBars: 60)
    do {
        let r1 = try BacktestEngine.run(candles: mixedBars, config: baseCfg)
        let r2 = try BacktestEngine.run(candles: mixedBars, config: baseCfg)
        let sumNet = r1.trades.reduce(0.0) { $0 + $1.netPnL }
        let sumFees = r1.trades.reduce(0.0) { $0 + $1.feesUSD }
        let eqMatches = abs((r1.config.startingBalance + r1.netPnL) - r1.finalEquity) < 1e-6
        let allFinite = r1.winRatePercent.isFinite && r1.maxDrawdownPercent.isFinite
            && r1.netPnL.isFinite && r1.netPnLPercent.isFinite
            && r1.expectancyR.isFinite && r1.expectancyUSD.isFinite
            && r1.totalFeesUSD.isFinite
            && (r1.profitFactor?.isFinite ?? true)
            && (r1.sharpeLikeRatio?.isFinite ?? true)
        let sumGrossProfit = r1.trades.filter { $0.netPnL > 1e-6 }.reduce(0.0) { $0 + $1.netPnL }
        let sumGrossLoss = r1.trades.filter { $0.netPnL < -1e-6 }.reduce(0.0) { $0 + abs($1.netPnL) }
        let expectedPF = sumGrossLoss > 1e-9 ? (sumGrossProfit / sumGrossLoss) : nil
        let pfMatches = (expectedPF != nil && r1.profitFactor != nil && abs(r1.profitFactor! - expectedPF!) < 1e-6)
        check("BacktestEngine is 100% deterministic (r1 == r2) with exact accounting identities & profitFactor",
              r1 == r2 && r1.totalTrades >= 2
              && r1.totalTrades == r1.wins + r1.losses + r1.breakevens
              && abs(r1.netPnL - sumNet) < 1e-6
              && abs(r1.totalFeesUSD - sumFees) < 1e-6
              && eqMatches && allFinite && pfMatches
              && r1.equityCurve.first?.equity == baseCfg.startingBalance,
              "trades=\(r1.totalTrades) wins=\(r1.wins) losses=\(r1.losses) pf=\(String(describing: r1.profitFactor)) netPnL=\(String(format: "%.2f", r1.netPnL))")

        // Verify 0-trade backtest produces profitFactor == nil and sharpeLikeRatio == nil
        let zeroTradeCfg = BacktestConfig(symbol: "BTCUSDT", market: .futures, timeframe: .h1, minConfidence: 100.0, warmupBars: 60)
        let zeroTradeRes = try BacktestEngine.run(candles: mixedBars, config: zeroTradeCfg)
        check("BacktestEngine 0-trade run returns profitFactor == nil, sharpeLikeRatio == nil, netPnL == 0",
              zeroTradeRes.totalTrades == 0 && zeroTradeRes.profitFactor == nil
              && zeroTradeRes.sharpeLikeRatio == nil && zeroTradeRes.netPnL == 0.0)

        // Verify perExpertAccuracy excludes .risk/.news/.sentiment and matches PaperTradingEngine.scoreExperts parity
        let excludedPresent = r1.perExpertAccuracy.contains { $0.expert == .risk || $0.expert == .news || $0.expert == .sentiment }
        var manualWins: [Expert: Int] = [:]
        var manualSamples: [Expert: Int] = [:]
        for t in r1.trades where abs(t.netPnL) > 1e-6 {
            let tradeWon = t.netPnL > 0
            for v in t.entryVotes where v.isActive && !v.expert.hasVeto && v.bias != .neutral {
                manualSamples[v.expert, default: 0] += 1
                if (v.bias == t.side) == tradeWon {
                    manualWins[v.expert, default: 0] += 1
                }
            }
        }
        let parityOK = !r1.perExpertAccuracy.isEmpty
            && r1.perExpertAccuracy.count == manualSamples.count
            && r1.perExpertAccuracy.allSatisfy { stat in
                manualSamples[stat.expert] == stat.sampleCount
                    && manualWins[stat.expert, default: 0] == stat.wins
                    && stat.losses == stat.sampleCount - stat.wins
            }
        check("BacktestEngine perExpertAccuracy matches PaperTradingEngine.scoreExperts & excludes risk/news/sentiment",
              !excludedPresent && parityOK,
              "experts=\(r1.perExpertAccuracy.map { "\($0.expert.rawValue):\($0.wins)/\($0.sampleCount)" })")
    } catch {
        check("BacktestEngine determinism", false, "\(error)")
    }

    // --- 7.3 Zero-lookahead perturbation invariance (Primary + HTFs) ---
    let seriesA = M12Fixtures.makeTrendingSeries(count: 460, startPrice: 100.0, driftPerBar: 0.35, step: 900)
    var seriesB = seriesA
    let pivot = 310
    for i in pivot..<seriesB.count {
        let c = seriesB[i]
        seriesB[i] = Candle(
            time: c.time,
            open: c.open * 0.25, high: c.high * 0.30, low: c.low * 0.20, close: c.close * 0.25,
            volume: c.volume * 5.0, isClosed: true
        )
    }
    let lookCfg = BacktestConfig(symbol: "BTCUSDT", market: .futures, timeframe: .m15, warmupBars: 60)
    do {
        let resA = try BacktestEngine.run(candles: seriesA, config: lookCfg)
        let resB = try BacktestEngine.run(candles: seriesB, config: lookCfg)
        let closedBeforePivotA = resA.trades.filter { $0.exitBarIndex < pivot }
        let closedBeforePivotB = resB.trades.filter { $0.exitBarIndex < pivot }
        let enteredAtOrBeforeA = resA.trades.filter { $0.entryBarIndex < pivot }
        let enteredAtOrBeforeB = resB.trades.filter { $0.entryBarIndex < pivot }
        let entriesMatch = enteredAtOrBeforeA.count == enteredAtOrBeforeB.count
            && zip(enteredAtOrBeforeA, enteredAtOrBeforeB).allSatisfy { a, b in
                a.side == b.side && a.entryBarIndex == b.entryBarIndex && a.entryPrice == b.entryPrice
                && a.initialStopLoss == b.initialStopLoss && a.tp1 == b.tp1 && a.tp2 == b.tp2 && a.tp3 == b.tp3
                && a.quantity == b.quantity && a.entryVotes == b.entryVotes
            }
        check("BacktestEngine zero-lookahead invariance: future crash at bar \(pivot) leaves earlier trades & entries bit-for-bit identical",
              !enteredAtOrBeforeA.isEmpty && closedBeforePivotA == closedBeforePivotB && entriesMatch,
              "closedBefore=\(closedBeforePivotA.count) enteredBefore=\(enteredAtOrBeforeA.count)")
    } catch {
        check("BacktestEngine zero-lookahead invariance", false, "\(error)")
    }

    // --- 7.4 BacktestEngine.resample(_:to:) exact OHLCV & isClosed ---
    let base15mEpoch: TimeInterval = 1_700_000_400 // divisible by 3600 (1700000400 / 3600 = 472222.333... -> use exact multiple!)
    let alignedHour = floor(base15mEpoch / 3600.0) * 3600.0
    let five15m: [Candle] = [
        Candle(time: Date(timeIntervalSince1970: alignedHour + 0), open: 100, high: 105, low: 98, close: 102, volume: 10, isClosed: true),
        Candle(time: Date(timeIntervalSince1970: alignedHour + 900), open: 102, high: 112, low: 101, close: 108, volume: 20, isClosed: true),
        Candle(time: Date(timeIntervalSince1970: alignedHour + 1800), open: 108, high: 110, low: 95, close: 99, volume: 30, isClosed: true),
        Candle(time: Date(timeIntervalSince1970: alignedHour + 2700), open: 99, high: 106, low: 97, close: 104, volume: 40, isClosed: true),
        Candle(time: Date(timeIntervalSince1970: alignedHour + 3600), open: 104, high: 109, low: 103, close: 107, volume: 15, isClosed: true)
    ]
    let resampled4 = BacktestEngine.resample(Array(five15m.prefix(4)), to: .h1)
    let resampled5 = BacktestEngine.resample(five15m.reversed(), to: .h1) // unsorted input test
    check("BacktestEngine.resample exact OHLCV (O=100, H=112, L=95, C=104, V=100) & closed/incomplete bucket flags",
          resampled4.count == 1
          && resampled4[0].open == 100 && resampled4[0].high == 112 && resampled4[0].low == 95
          && resampled4[0].close == 104 && resampled4[0].volume == 100 && resampled4[0].isClosed == true
          && resampled5.count == 2 && resampled5[0].isClosed == true && resampled5[1].isClosed == false
          && resampled5[1].time == Date(timeIntervalSince1970: alignedHour + 3600),
          "r4=\(resampled4) r5=\(resampled5)")

    // --- 7.5 Deterministic Long Trade Mechanics: SL-first tie-break, Gap-past-SL (open & entry), Partial TPs 40/35/25, BE/TP1 Trail, profitFactor nil ---
    let longSeed = M12Fixtures.makeTrendingSeries(count: 140, startPrice: 100.0, driftPerBar: 0.45, spread: 0.5)
    let longCfg = BacktestConfig(symbol: "BTCUSDT", market: .futures, timeframe: .h1,
                                 feeBps: 10.0, slippageBps: 10.0, minConfidence: 30.0, warmupBars: 50)
    do {
        let baseline = try BacktestEngine.run(candles: longSeed, config: longCfg)
        if let firstLong = baseline.trades.first(where: { $0.side == .long }),
           firstLong.entryBarIndex + 3 < longSeed.count {
            let eIdx = firstLong.entryBarIndex
            let sl = firstLong.initialStopLoss
            let tp1 = firstLong.tp1
            let tp2 = firstLong.tp2
            let tp3 = firstLong.tp3
            let entryFill = firstLong.entryPrice
            let slip = longCfg.slippageBps / 10_000.0

            // 7.5a Conservative SL-first tie-break (bar crosses BOTH sl and tp3 while opening safely in between)
            var tieBars = Array(longSeed.prefix(eIdx + 2))
            let midOpen = (sl + tp1) * 0.5
            tieBars[eIdx + 1] = Candle(time: tieBars[eIdx + 1].time,
                                       open: midOpen, high: tp3 * 1.1, low: sl * 0.95, close: tp3,
                                       volume: 200, isClosed: true)
            // Keep entry bar safe inside [sl, tp1] so trade stays open into eIdx + 1
            tieBars[eIdx] = Candle(time: tieBars[eIdx].time,
                                   open: tieBars[eIdx].open,
                                   high: min(tieBars[eIdx].high, tp1 * 0.999),
                                   low: max(tieBars[eIdx].low, sl * 1.001),
                                   close: tieBars[eIdx].open, volume: 200, isClosed: true)
            let tieRes = try BacktestEngine.run(candles: tieBars, config: longCfg)
            let tieTrade = tieRes.trades.first { $0.entryBarIndex == eIdx }
            let expectedSLFill = sl * (1.0 - slip)
            check("BacktestEngine Long conservative SL-first tie-break ignores TP1-TP3 when SL & TP both hit on same bar",
                  tieTrade?.exitBarIndex == eIdx + 1
                  && tieTrade?.exitReason == .stoppedOut
                  && tieTrade?.tp1Hit == false
                  && abs((tieTrade?.finalExitPrice ?? 0) - expectedSLFill) < 1e-6,
                  "trade=\(String(describing: tieTrade?.exitReason)) exit=\(tieTrade?.finalExitPrice ?? 0) exp=\(expectedSLFill)")

            // 7.5b Gap-past-SL adverse fill on open Long position (bar opens BELOW sl -> fills at bar.open * (1 - slip), NOT sl!)
            var gapOpenBars = tieBars
            let gapOpenPrice = sl * 0.90
            gapOpenBars[eIdx + 1] = Candle(time: gapOpenBars[eIdx + 1].time,
                                           open: gapOpenPrice, high: tp1, low: gapOpenPrice * 0.98, close: gapOpenPrice,
                                           volume: 200, isClosed: true)
            let gapOpenRes = try BacktestEngine.run(candles: gapOpenBars, config: longCfg)
            let gapOpenTrade = gapOpenRes.trades.first { $0.entryBarIndex == eIdx }
            let expectedGapFill = gapOpenPrice * (1.0 - slip)
            check("BacktestEngine Long gap-past-SL on open position fills at bar.open*(1-slip), not optimistic SL",
                  gapOpenTrade?.exitReason == .stoppedOut
                  && abs((gapOpenTrade?.finalExitPrice ?? 0) - expectedGapFill) < 1e-6
                  && (gapOpenTrade?.finalExitPrice ?? .infinity) < sl * 0.95,
                  "exit=\(gapOpenTrade?.finalExitPrice ?? 0) exp=\(expectedGapFill) sl=\(sl)")

            // 7.5c Gap-past-SL entry abort (entry bar itself opens below sl -> aborts entry!)
            var gapEntryBars = Array(longSeed.prefix(eIdx + 2))
            gapEntryBars[eIdx] = Candle(time: gapEntryBars[eIdx].time,
                                        open: sl * 0.95, high: sl * 0.96, low: sl * 0.94, close: sl * 0.95,
                                        volume: 200, isClosed: true)
            let gapEntryRes = try BacktestEngine.run(candles: gapEntryBars, config: longCfg)
            check("BacktestEngine Long gap-past-SL on entry bar aborts trade cleanly",
                  !gapEntryRes.trades.contains { $0.entryBarIndex == eIdx })

            // 7.5d Partial TP1 (40%) -> BE trail stop (tp1ThenStopped)
            var tp1BeBars = Array(longSeed.prefix(eIdx + 3))
            tp1BeBars[eIdx] = tieBars[eIdx]
            tp1BeBars[eIdx + 1] = Candle(time: tp1BeBars[eIdx + 1].time,
                                         open: entryFill, high: (tp1 + tp2) * 0.5, low: entryFill * 0.999, close: tp1,
                                         volume: 200, isClosed: true)
            tp1BeBars[eIdx + 2] = Candle(time: tp1BeBars[eIdx + 2].time,
                                         open: tp1, high: tp1, low: entryFill * 0.99, close: entryFill * 0.995,
                                         volume: 200, isClosed: true)
            let tp1BeRes = try BacktestEngine.run(candles: tp1BeBars, config: longCfg)
            let tp1BeTrade = tp1BeRes.trades.first { $0.entryBarIndex == eIdx }
            let expWeightedTP1BE = 0.40 * tp1 + 0.60 * (entryFill * (1.0 - slip))
            check("BacktestEngine TP1 (40%) + breakeven trail stop (tp1ThenStopped) & exact weighted exit",
                  tp1BeTrade?.tp1Hit == true && tp1BeTrade?.tp2Hit == false && tp1BeTrade?.tp3Hit == false
                  && tp1BeTrade?.exitReason == .tp1ThenStopped
                  && (tp1BeTrade?.netPnL ?? -1) > 0
                  && abs((tp1BeTrade?.exitPrice ?? 0) - expWeightedTP1BE) < 1e-4,
                  "reason=\(String(describing: tp1BeTrade?.exitReason)) exit=\(tp1BeTrade?.exitPrice ?? 0) exp=\(expWeightedTP1BE)")

            // 7.5e Partial TP1 + TP2 (40%+35%) -> TP1 trail stop (tp2ThenStopped)
            var tp2TrailBars = Array(longSeed.prefix(eIdx + 4))
            tp2TrailBars[eIdx] = tieBars[eIdx]
            tp2TrailBars[eIdx + 1] = Candle(time: tp2TrailBars[eIdx + 1].time,
                                            open: entryFill, high: (tp1 + tp2) * 0.5, low: entryFill, close: tp1,
                                            volume: 200, isClosed: true)
            tp2TrailBars[eIdx + 2] = Candle(time: tp2TrailBars[eIdx + 2].time,
                                            open: tp1 * 1.001, high: (tp2 + tp3) * 0.5, low: tp1 * 1.001, close: tp2,
                                            volume: 200, isClosed: true)
            tp2TrailBars[eIdx + 3] = Candle(time: tp2TrailBars[eIdx + 3].time,
                                            open: tp2, high: tp2, low: tp1 * 0.99, close: tp1,
                                            volume: 200, isClosed: true)
            let tp2TrailRes = try BacktestEngine.run(candles: tp2TrailBars, config: longCfg)
            let tp2TrailTrade = tp2TrailRes.trades.first { $0.entryBarIndex == eIdx }
            check("BacktestEngine TP1+TP2 (40%+35%) + TP1 trail stop (tp2ThenStopped)",
                  tp2TrailTrade?.tp1Hit == true && tp2TrailTrade?.tp2Hit == true && tp2TrailTrade?.tp3Hit == false
                  && tp2TrailTrade?.exitReason == .tp2ThenStopped && (tp2TrailTrade?.netPnL ?? 0) > 0,
                  "reason=\(String(describing: tp2TrailTrade?.exitReason))")

            // 7.5f Full TP1+TP2+TP3 (40/35/25) + profitFactor == nil when zero losses (LOCK #1)
            var tp3Bars = Array(longSeed.prefix(eIdx + 2))
            tp3Bars[eIdx] = tieBars[eIdx]
            tp3Bars[eIdx + 1] = Candle(time: tp3Bars[eIdx + 1].time,
                                       open: entryFill, high: tp3 * 1.05, low: sl * 1.01, close: tp3 * 1.02,
                                       volume: 200, isClosed: true)
            let tp3Res = try BacktestEngine.run(candles: tp3Bars, config: longCfg)
            let tp3Trade = tp3Res.trades.first { $0.entryBarIndex == eIdx }
            let expWeightedTP3 = 0.40 * tp1 + 0.35 * tp2 + 0.25 * tp3
            check("BacktestEngine TP3 full sweep (40/35/25), exact weighted exit, & profitFactor == nil on 0 losses",
                  tp3Trade?.tp1Hit == true && tp3Trade?.tp2Hit == true && tp3Trade?.tp3Hit == true
                  && tp3Trade?.exitReason == .tp3Hit
                  && abs((tp3Trade?.exitPrice ?? 0) - expWeightedTP3) < 1e-4
                  && tp3Res.wins == 1 && tp3Res.losses == 0
                  && tp3Res.profitFactor == nil && tp3Res.sharpeLikeRatio == nil,
                  "pf=\(String(describing: tp3Res.profitFactor)) exit=\(tp3Trade?.exitPrice ?? 0) exp=\(expWeightedTP3)")

            // 7.5g End-of-test force close (.closedEndOfTest)
            var eodBars = Array(longSeed.prefix(eIdx + 1))
            eodBars[eIdx] = tieBars[eIdx]
            let eodRes = try BacktestEngine.run(candles: eodBars, config: longCfg)
            let eodTrade = eodRes.trades.first { $0.entryBarIndex == eIdx }
            check("BacktestEngine force-closes open position on final bar (.closedEndOfTest)",
                  eodTrade?.exitReason == .closedEndOfTest && eodTrade?.exitBarIndex == eIdx,
                  "reason=\(String(describing: eodTrade?.exitReason))")
        } else {
            check("BacktestEngine Long seed generated baseline trade", false, "trades=\(baseline.totalTrades)")
        }
    } catch {
        check("BacktestEngine Long trade mechanics", false, "\(error)")
    }

    // --- 7.6 Short SL-first + Gap-past-SL + Spot Short Block ---
    let shortSeed = M12Fixtures.makeTrendingSeries(count: 140, startPrice: 500.0, driftPerBar: -1.2, spread: 0.6)
    let shortFutCfg = BacktestConfig(symbol: "BTCUSDT", market: .futures, timeframe: .h1,
                                     feeBps: 10.0, slippageBps: 10.0, minConfidence: 30.0, warmupBars: 50)
    let shortSpotCfg = BacktestConfig(symbol: "BTCUSDT", market: .spot, timeframe: .h1,
                                      feeBps: 10.0, slippageBps: 10.0, minConfidence: 30.0, warmupBars: 50)
    do {
        let futShortRes = try BacktestEngine.run(candles: shortSeed, config: shortFutCfg)
        let spotShortRes = try BacktestEngine.run(candles: shortSeed, config: shortSpotCfg)
        check("BacktestEngine enforces Spot short block (Futures shorts >= 1, Spot shorts == 0)",
              futShortRes.trades.contains { $0.side == .short }
              && !spotShortRes.trades.contains { $0.side == .short },
              "futShorts=\(futShortRes.trades.filter { $0.side == .short }.count) spotShorts=\(spotShortRes.trades.filter { $0.side == .short }.count)")

        if let firstShort = futShortRes.trades.first(where: { $0.side == .short }),
           firstShort.entryBarIndex + 2 < shortSeed.count {
            let eIdx = firstShort.entryBarIndex
            let sl = firstShort.initialStopLoss
            let tp1 = firstShort.tp1
            let tp3 = firstShort.tp3
            let slip = shortFutCfg.slippageBps / 10_000.0

            // Short SL-first tie-break
            var shortTie = Array(shortSeed.prefix(eIdx + 2))
            shortTie[eIdx] = Candle(time: shortTie[eIdx].time,
                                    open: shortTie[eIdx].open,
                                    high: min(shortTie[eIdx].high, sl * 0.999),
                                    low: max(shortTie[eIdx].low, tp1 * 1.001),
                                    close: shortTie[eIdx].open, volume: 200, isClosed: true)
            shortTie[eIdx + 1] = Candle(time: shortTie[eIdx + 1].time,
                                        open: (sl + tp1) * 0.5, high: sl * 1.05, low: tp3 * 0.90, close: tp3,
                                        volume: 200, isClosed: true)
            let sTieRes = try BacktestEngine.run(candles: shortTie, config: shortFutCfg)
            let sTieTrade = sTieRes.trades.first { $0.entryBarIndex == eIdx }
            check("BacktestEngine Short conservative SL-first tie-break",
                  sTieTrade?.exitReason == .stoppedOut && sTieTrade?.tp1Hit == false
                  && abs((sTieTrade?.finalExitPrice ?? 0) - sl * (1.0 + slip)) < 1e-6)

            // Short gap-past-SL on open position
            var shortGap = shortTie
            let gapUpOpen = sl * 1.12
            shortGap[eIdx + 1] = Candle(time: shortGap[eIdx + 1].time,
                                        open: gapUpOpen, high: gapUpOpen * 1.02, low: tp1, close: gapUpOpen,
                                        volume: 200, isClosed: true)
            let sGapRes = try BacktestEngine.run(candles: shortGap, config: shortFutCfg)
            let sGapTrade = sGapRes.trades.first { $0.entryBarIndex == eIdx }
            check("BacktestEngine Short gap-past-SL on open position fills at bar.open*(1+slip), not SL",
                  sGapTrade?.exitReason == .stoppedOut
                  && abs((sGapTrade?.finalExitPrice ?? 0) - gapUpOpen * (1.0 + slip)) < 1e-6)
        } else {
            check("BacktestEngine Short baseline trade found", false)
        }
    } catch {
        check("BacktestEngine Short mechanics", false, "\(error)")
    }

    // --- 7.7 Fee & slippage impact + Leverage cap ---
    do {
        let zeroCostCfg = BacktestConfig(symbol: "BTCUSDT", market: .futures, timeframe: .h1,
                                         feeBps: 0, slippageBps: 0, minConfidence: 30, warmupBars: 50)
        let highCostCfg = BacktestConfig(symbol: "BTCUSDT", market: .futures, timeframe: .h1,
                                         feeBps: 15, slippageBps: 15, minConfidence: 30, warmupBars: 50)
        let rZero = try BacktestEngine.run(candles: longSeed, config: zeroCostCfg)
        let rHigh = try BacktestEngine.run(candles: longSeed, config: highCostCfg)
        check("BacktestEngine fees & slippage strictly reduce netPnL and worsen Long entry fill",
              rZero.totalTrades >= 1 && rHigh.totalTrades >= 1
              && rZero.totalFeesUSD == 0 && rHigh.totalFeesUSD > 0
              && rHigh.netPnL < rZero.netPnL
              && rHigh.trades[0].entryPrice > rZero.trades[0].entryPrice,
              "zeroNet=\(rZero.netPnL) highNet=\(rHigh.netPnL) fees=\(rHigh.totalFeesUSD)")

        let levCfg = BacktestConfig(symbol: "BTCUSDT", market: .futures, timeframe: .h1,
                                    startingBalance: 10_000, riskPercent: 10.0, maxLeverage: 1.5,
                                    feeBps: 0, slippageBps: 0, minConfidence: 30, warmupBars: 50)
        let rLev = try BacktestEngine.run(candles: longSeed, config: levCfg)
        var levCappedOK = !rLev.trades.isEmpty
        var runningEq = 10_000.0
        for t in rLev.trades {
            if t.notionalUSD > runningEq * 1.5 + 1e-4 { levCappedOK = false }
            runningEq += t.netPnL
        }
        check("BacktestEngine enforces maxLeverage notional cap on every trade", levCappedOK)
    } catch {
        check("BacktestEngine fee/slippage/leverage", false, "\(error)")
    }

    // --- 7.8 Adversarial numeric safety (NaN/Inf/1e308 candles, NaN/Inf config, +Inf weight) ---
    do {
        var dirtyBars = longSeed
        dirtyBars.insert(Candle(time: Date(timeIntervalSince1970: .nan), open: 100, high: 101, low: 99, close: 100, volume: 10, isClosed: true), at: 10)
        dirtyBars.insert(Candle(time: Date(timeIntervalSince1970: 1_700_000_001), open: .nan, high: 101, low: 99, close: 100, volume: 10, isClosed: true), at: 20)
        dirtyBars.insert(Candle(time: Date(timeIntervalSince1970: 1_700_000_002), open: -5, high: 10, low: -10, close: 5, volume: 10, isClosed: true), at: 30)
        let badCfg = BacktestConfig(
            symbol: "BTCUSDT", market: .futures, timeframe: .h1,
            startingBalance: .nan, riskPercent: .infinity, maxLeverage: -2.0,
            feeBps: -10.0, slippageBps: 20_000.0, minConfidence: .nan, warmupBars: 10,
            weights: [.trend: .infinity, .momentum: .nan, .priceAction: -5.0],
            riskConfig: RiskConfig(minRiskReward: .nan, minTrendADX: -.infinity, minScoreThreshold: .infinity, maxSingleBarATRPercent: .nan)
        )
        let safeRes = try BacktestEngine.run(candles: dirtyBars, config: badCfg)
        let allSafe = safeRes.netPnL.isFinite && safeRes.winRatePercent.isFinite
            && safeRes.maxDrawdownPercent.isFinite && safeRes.expectancyR.isFinite
            && safeRes.totalFeesUSD.isFinite
            && safeRes.trades.allSatisfy { $0.entryPrice.isFinite && $0.exitPrice.isFinite && $0.netPnL.isFinite && $0.rMultiple.isFinite }

        // Extreme 1e308 candles + 1e308 startingBalance
        let extremeBars: [Candle] = (0..<80).map { i in
            Candle(time: Date(timeIntervalSince1970: 1_700_000_000 + Double(i) * 3600),
                   open: 1e308, high: 1e308, low: 1e308, close: 1e308, volume: 1e308, isClosed: true)
        }
        let extremeRes = try BacktestEngine.run(
            candles: extremeBars,
            config: BacktestConfig(symbol: "BTCUSDT", startingBalance: 1e308, warmupBars: 50)
        )
        check("BacktestEngine survives NaN/Inf/negative config, +Inf weights, dirty & 1e308 candles with 0 NaN outputs",
              allSafe && extremeRes.netPnL.isFinite && extremeRes.profitFactor == nil && extremeRes.totalTrades == 0)
    } catch {
        check("BacktestEngine adversarial numeric safety", false, "\(error)")
    }

    // --- 7.8b Backtest B1 Overflow Saturation Regressions (1e308 Short Spike: zero-fee, fee-bearing, post-TP1) ---
    do {
        let b1ZeroCfg = BacktestConfig(symbol: "BTCUSDT", market: .futures, timeframe: .h1,
                                       feeBps: 0.0, slippageBps: 0.0, minConfidence: 30.0, warmupBars: 50)
        let b1ZeroBase = try BacktestEngine.run(candles: shortSeed, config: b1ZeroCfg)
        if let firstShort = b1ZeroBase.trades.first(where: { $0.side == .short }),
           firstShort.entryBarIndex + 7 <= shortSeed.count {
            let eIdx = firstShort.entryBarIndex
            let sl = firstShort.initialStopLoss
            let tp1 = firstShort.tp1
            let tp2 = firstShort.tp2
            let entryFill = firstShort.entryPrice
            let safeEntryBar = Candle(
                time: shortSeed[eIdx].time,
                open: shortSeed[eIdx].open,
                high: (shortSeed[eIdx].open + sl) * 0.5,
                low: (shortSeed[eIdx].open + tp1) * 0.5,
                close: shortSeed[eIdx].open,
                volume: 200,
                isClosed: true
            )

            // B1a: feeBps = 0, slippageBps = 0 -> Short hits 1e308 spike on eIdx + 1 (+ 5 normal trailing bars)
            var b1aBars = Array(shortSeed.prefix(eIdx + 7))
            b1aBars[eIdx] = safeEntryBar
            b1aBars[eIdx + 1] = Candle(time: b1aBars[eIdx + 1].time,
                                       open: 1e308, high: 1e308, low: 1e308, close: 1e308,
                                       volume: 200, isClosed: true)
            let b1aRes = try BacktestEngine.run(candles: b1aBars, config: b1ZeroCfg)
            let b1aTrade = b1aRes.trades.first
            check("BacktestEngine B1a: Short hitting 1e308 spike (feeBps=0) saturates catastrophic loss (no breakeven / NaN fee)",
                  b1aRes.totalTrades == 1 && b1aRes.losses == 1 && b1aRes.wins == 0 && b1aRes.breakevens == 0
                  && b1aTrade?.exitReason == .stoppedOut
                  && (b1aTrade?.grossPnL ?? 0) < 0 && (b1aTrade?.feesUSD ?? -1) == 0.0
                  && (b1aTrade?.netPnL ?? 0) < 0
                  && b1aTrade?.netPnL == (b1aTrade?.grossPnL ?? 1) - (b1aTrade?.feesUSD ?? 0)
                  && (b1aTrade?.rMultiple ?? 0) < 0
                  && b1aRes.finalEquity <= 0 && b1aRes.maxDrawdownPercent == 100.0
                  && b1aRes.profitFactor == 0.0 && allBacktestFieldsFinite(b1aRes),
                  "trades=\(b1aRes.totalTrades) L=\(b1aRes.losses) net=\(b1aTrade?.netPnL ?? 0) fees=\(b1aTrade?.feesUSD ?? -1) eq=\(b1aRes.finalEquity) dd=\(b1aRes.maxDrawdownPercent)")

            // B1c: Post-TP1 (40% profit banked) -> remaining 60% Short hits 1e308 spike on eIdx + 2 (no phantom win!)
            var b1cBars = Array(shortSeed.prefix(eIdx + 3))
            b1cBars[eIdx] = safeEntryBar
            b1cBars[eIdx + 1] = Candle(time: b1cBars[eIdx + 1].time,
                                       open: entryFill, high: (entryFill + sl) * 0.5,
                                       low: (tp1 + tp2) * 0.5, close: tp1,
                                       volume: 200, isClosed: true)
            b1cBars[eIdx + 2] = Candle(time: b1cBars[eIdx + 2].time,
                                       open: 1e308, high: 1e308, low: 1e308, close: 1e308,
                                       volume: 200, isClosed: true)
            let b1cRes = try BacktestEngine.run(candles: b1cBars, config: b1ZeroCfg)
            let b1cTrade = b1cRes.trades.first
            check("BacktestEngine B1c: Post-TP1 Short hitting 1e308 spike records finite catastrophic loss (no phantom win)",
                  b1cRes.totalTrades == 1 && b1cRes.losses == 1 && b1cRes.wins == 0 && b1cRes.breakevens == 0
                  && b1cTrade?.tp1Hit == true && b1cTrade?.tp2Hit == false
                  && b1cTrade?.exitReason == .tp1ThenStopped
                  && (b1cTrade?.netPnL ?? 0) < 0
                  && b1cTrade?.netPnL == (b1cTrade?.grossPnL ?? 1) - (b1cTrade?.feesUSD ?? 0)
                  && b1cRes.finalEquity <= 0 && b1cRes.maxDrawdownPercent == 100.0
                  && allBacktestFieldsFinite(b1cRes),
                  "L=\(b1cRes.losses) W=\(b1cRes.wins) reason=\(String(describing: b1cTrade?.exitReason)) net=\(b1cTrade?.netPnL ?? 0) eq=\(b1cRes.finalEquity)")
        } else {
            check("BacktestEngine B1a/B1c baseline Short trade found", false)
        }

        // B1b: feeBps = 10, slippageBps = 5 -> Short hits 1e308 spike on eIdx + 1 (exit fee saturated, exact net = gross - fees)
        let b1FeeCfg = BacktestConfig(symbol: "BTCUSDT", market: .futures, timeframe: .h1,
                                      feeBps: 10.0, slippageBps: 5.0, minConfidence: 30.0, warmupBars: 50)
        let b1FeeBase = try BacktestEngine.run(candles: shortSeed, config: b1FeeCfg)
        if let firstShortFee = b1FeeBase.trades.first(where: { $0.side == .short }),
           firstShortFee.entryBarIndex + 2 < shortSeed.count {
            let eIdx = firstShortFee.entryBarIndex
            let sl = firstShortFee.initialStopLoss
            let tp1 = firstShortFee.tp1
            var b1bBars = Array(shortSeed.prefix(eIdx + 2))
            b1bBars[eIdx] = Candle(
                time: shortSeed[eIdx].time,
                open: shortSeed[eIdx].open,
                high: (shortSeed[eIdx].open + sl) * 0.5,
                low: (shortSeed[eIdx].open + tp1) * 0.5,
                close: shortSeed[eIdx].open,
                volume: 200,
                isClosed: true
            )
            b1bBars[eIdx + 1] = Candle(time: b1bBars[eIdx + 1].time,
                                       open: 1e308, high: 1e308, low: 1e308, close: 1e308,
                                       volume: 200, isClosed: true)
            let b1bRes = try BacktestEngine.run(candles: b1bBars, config: b1FeeCfg)
            let b1bTrade = b1bRes.trades.first
            let entryOnlyFee = (b1bTrade?.notionalUSD ?? 0) * 0.001
            check("BacktestEngine B1b: Short hitting 1e308 spike (feeBps=10, slip=5) saturates exit fee & preserves exact netPnL == grossPnL - feesUSD",
                  b1bRes.totalTrades == 1 && b1bRes.losses == 1 && b1bRes.wins == 0 && b1bRes.breakevens == 0
                  && b1bTrade?.exitReason == .stoppedOut
                  && (b1bTrade?.grossPnL ?? 0) < -1e10
                  && (b1bTrade?.feesUSD ?? 0) > entryOnlyFee + 1e10
                  && b1bTrade?.netPnL == (b1bTrade?.grossPnL ?? 1) - (b1bTrade?.feesUSD ?? 0)
                  && (b1bTrade?.netPnL ?? 0) < -1e10
                  && b1bRes.totalFeesUSD == b1bTrade?.feesUSD
                  && b1bRes.finalEquity <= 0 && b1bRes.maxDrawdownPercent == 100.0
                  && allBacktestFieldsFinite(b1bRes),
                  "gross=\(b1bTrade?.grossPnL ?? 0) fees=\(b1bTrade?.feesUSD ?? 0) net=\(b1bTrade?.netPnL ?? 0) eq=\(b1bRes.finalEquity)")
        } else {
            check("BacktestEngine B1b baseline Short trade found", false)
        }
    } catch {
        check("BacktestEngine B1 overflow saturation regressions", false, "\(error)")
    }

    // --- 7.8c Backtest B2 Sub-1e-12 Exit Floors & Ultra-Micro-Price Lifecycle Regressions ---
    do {
        func makeMicroUptrend(scale: Double, wideRange: Bool = false) -> [Candle] {
            (0..<70).map { i in
                let open = (1.5 + Double(i) * 0.05) * scale
                let close = open + 0.05 * scale
                let high = close + (wideRange ? 1.5 : 0.5) * scale
                let low = wideRange ? max(0.5 * scale, open - 1.5 * scale) : (open - 0.7 * scale)
                return Candle(
                    time: Date(timeIntervalSince1970: 1_700_000_000 + Double(i) * 3600),
                    open: open, high: high, low: low, close: close, volume: 200.0, isClosed: true
                )
            }
        }

        let microCfg = BacktestConfig(symbol: "MICROUSDT", market: .futures, timeframe: .h1,
                                      feeBps: 0.0, slippageBps: 0.0, minConfidence: 20.0, warmupBars: 50,
                                      enabledExperts: [.trend, .volume])

        // B2a: Sub-1e-12 Long gap-down stop-loss -> exact fill 2e-13 (not fabricated 1e-12)
        let b2aSeed = makeMicroUptrend(scale: 1e-12, wideRange: false)
        let b2aBase = try BacktestEngine.run(candles: b2aSeed, config: microCfg)
        if let firstLong = b2aBase.trades.first(where: { $0.side == .long }),
           firstLong.entryBarIndex + 2 <= b2aSeed.count {
            let eIdx = firstLong.entryBarIndex
            var bars = Array(b2aSeed.prefix(eIdx + 2))
            bars[eIdx] = Candle(time: bars[eIdx].time,
                                open: bars[eIdx].open,
                                high: bars[eIdx].open + 0.1e-12,
                                low: bars[eIdx].open - 0.1e-12,
                                close: bars[eIdx].open,
                                volume: 200.0, isClosed: true)
            bars[eIdx + 1] = Candle(time: bars[eIdx + 1].time,
                                    open: 2e-13, high: 2.1e-13, low: 1.9e-13, close: 2e-13,
                                    volume: 200.0, isClosed: true)
            let res = try BacktestEngine.run(candles: bars, config: microCfg)
            let trade = res.trades.first { $0.entryBarIndex == eIdx }
            check("BacktestEngine B2a: Sub-1e-12 Long gap-down SL fills at exact 2e-13 (not fabricated 1e-12)",
                  trade != nil && trade?.exitReason == .stoppedOut
                  && abs((trade?.finalExitPrice ?? 0) - 2e-13) < 1e-22
                  && (trade?.finalExitPrice ?? 1) < 1e-12
                  && allBacktestFieldsFinite(res),
                  "exit=\(String(describing: trade?.finalExitPrice)) reason=\(String(describing: trade?.exitReason))")
        } else {
            check("BacktestEngine B2a baseline micro Long trade found", false, "trades=\(b2aBase.totalTrades)")
        }

        // B2b: Sub-1e-12 Long EOD close -> exact fill 4e-13 (not fabricated 1e-12)
        let b2bSeed = makeMicroUptrend(scale: 1e-12, wideRange: true)
        let b2bBase = try BacktestEngine.run(candles: b2bSeed, config: microCfg)
        if let firstLong = b2bBase.trades.first(where: { $0.side == .long }),
           firstLong.initialStopLoss < 4e-13,
           firstLong.entryBarIndex + 1 <= b2bSeed.count {
            let eIdx = firstLong.entryBarIndex
            var bars = Array(b2bSeed.prefix(eIdx + 1))
            bars[eIdx] = Candle(time: bars[eIdx].time,
                                open: bars[eIdx].open,
                                high: bars[eIdx].open,
                                low: 4e-13,
                                close: 4e-13,
                                volume: 200.0, isClosed: true)
            let res = try BacktestEngine.run(candles: bars, config: microCfg)
            let trade = res.trades.first { $0.entryBarIndex == eIdx }
            check("BacktestEngine B2b: Sub-1e-12 Long EOD close fills at exact 4e-13 (not fabricated 1e-12)",
                  trade != nil && trade?.exitReason == .closedEndOfTest
                  && abs((trade?.finalExitPrice ?? 0) - 4e-13) < 1e-22
                  && (trade?.finalExitPrice ?? 1) < 1e-12
                  && allBacktestFieldsFinite(res),
                  "exit=\(String(describing: trade?.finalExitPrice)) sl=\(firstLong.initialStopLoss) reason=\(String(describing: trade?.exitReason))")
        } else {
            check("BacktestEngine B2b baseline wide-range micro Long trade found", false, "trades=\(b2bBase.totalTrades)")
        }

        // B2c: Ultra-micro-price (1e-15 & 1e-50) lifecycle with relative riskDistance guard & positive USD risk sizing
        let ultraCfg = BacktestConfig(symbol: "ULTRAUSDT", market: .futures, timeframe: .h1,
                                      feeBps: 4.0, slippageBps: 5.0, minConfidence: 20.0, warmupBars: 50,
                                      enabledExperts: [.trend, .volume])
        let res15 = try BacktestEngine.run(candles: makeMicroUptrend(scale: 1e-15), config: ultraCfg)
        let res50 = try BacktestEngine.run(candles: makeMicroUptrend(scale: 1e-50), config: ultraCfg)
        let ok15 = res15.totalTrades >= 1
            && res15.trades.allSatisfy { $0.riskUSD > 1.0 && $0.finalExitPrice < 1e-12 && abs($0.netPnL - ($0.grossPnL - $0.feesUSD)) < 1e-6 }
            && abs((ultraCfg.startingBalance + res15.netPnL) - res15.finalEquity) < 1e-6
            && allBacktestFieldsFinite(res15)
        let ok50 = res50.totalTrades >= 1
            && res50.trades.allSatisfy { $0.riskUSD > 1.0 && $0.finalExitPrice < 1e-48 && abs($0.netPnL - ($0.grossPnL - $0.feesUSD)) < 1e-6 }
            && abs((ultraCfg.startingBalance + res50.netPnL) - res50.finalEquity) < 1e-6
            && allBacktestFieldsFinite(res50)
        check("BacktestEngine B2c: Ultra-micro-price (1e-15 & 1e-50) lifecycle sizes positive USD risk & exact sub-1e-12 exits",
              ok15 && ok50,
              "t15=\(res15.totalTrades) risk15=\(res15.trades.first?.riskUSD ?? 0) t50=\(res50.totalTrades) risk50=\(res50.trades.first?.riskUSD ?? 0)")
    } catch {
        check("BacktestEngine B2 micro-price regressions", false, "\(error)")
    }

    // --- 7.9 Cooperative cancellation & BacktestStore lifecycle ---
    let preCancelledTask = Task<Bool, Never> {
        withUnsafeCurrentTask { $0?.cancel() }
        do {
            _ = try BacktestEngine.run(candles: longSeed, config: longCfg)
            return false
        } catch BacktestError.cancelled {
            return true
        } catch {
            return false
        }
    }
    check("BacktestEngine.run throws BacktestError.cancelled when Task is cancelled", await preCancelledTask.value)

    let btGate = CancellableDeliveryGate()
    let (btStore, btStoreCancel) = await MainActor.run {
        let s = AppSettings(defaults: UserDefaults(suiteName: "ApexSignals.M12.BTStore.\(UUID().uuidString)")!)
        s.primaryExchange = .binance
        let okClient = MockExchangeClient(id: .binance) { _, _, _, _, _ in longSeed }
        let slowClient = MockExchangeClient(id: .binance) { _, _, _, _, _ in
            try await btGate.waitForDelivery()
            return longSeed
        }
        let mOk = MarketDataService(settings: s, clients: [.binance: okClient])
        let mSlow = MarketDataService(settings: s, clients: [.binance: slowClient])
        return (BacktestStore(market: mOk, settings: s), BacktestStore(market: mSlow, settings: s))
    }

    let offlineStoreRes = await btStore.run(candles: longSeed, config: longCfg)
    let (stPhase, stRunning, stProg, stErr, stRes, madeCfg) = await MainActor.run {
        (
            btStore.phase,
            btStore.isRunning,
            btStore.progress,
            btStore.lastError,
            btStore.lastResult,
            btStore.makeConfig(symbol: "ETHUSDT", market: .spot, timeframe: .h4)
        )
    }
    check("BacktestStore.run(candles:config:) completes with phase=.completed, progress=1.0, result!=nil, error=nil & makeConfig pulls settings",
          offlineStoreRes != nil && stRes == offlineStoreRes && stPhase == .completed
          && !stRunning && stProg == 1.0 && stErr == nil
          && madeCfg.symbol == "ETHUSDT" && madeCfg.market == .spot && madeCfg.timeframe == .h4
          && madeCfg.startingBalance == 10_000.0 && madeCfg.riskPercent == 1.0)

    _ = await btStore.run(candles: Array(longSeed.prefix(10)), config: longCfg)
    let (failPhase, failRes, failErr, failRunning) = await MainActor.run {
        (btStore.phase, btStore.lastResult, btStore.lastError, btStore.isRunning)
    }
    check("BacktestStore insufficient candles sets phase=.failed, result=nil, lastError!=nil",
          failPhase == .failed && failRes == nil && failErr != nil && !failRunning)

    let onlineStoreRes = await btStore.run(config: longCfg, targetCandles: 120, interPageDelayNanoseconds: 0)
    let (onPhase, onFetched) = await MainActor.run { (btStore.phase, btStore.fetchedCandleCount) }
    check("BacktestStore.run(config:targetCandles:) fetches & simulates cleanly",
          onlineStoreRes != nil && onPhase == .completed && onFetched == 120)

    let cancelStoreTask = Task {
        _ = await btStoreCancel.run(config: longCfg, targetCandles: 120, interPageDelayNanoseconds: 0)
    }
    await btGate.waitUntilArrived()
    await MainActor.run { btStoreCancel.cancel() }
    await btGate.cancelDelivery()
    await cancelStoreTask.value
    let (cPhase, cRunning, cErr) = await MainActor.run {
        (btStoreCancel.phase, btStoreCancel.isRunning, btStoreCancel.lastError)
    }
    check("BacktestStore.cancel() stops active run cleanly with phase=.cancelled & lastError=nil",
          cPhase == .cancelled && !cRunning && cErr == nil)
}

// MARK: - 8. Feature #9 — Top-50 Setup Scanner

private func runPhase3ScannerTests() async {
    // --- 8.1 selectTopUniverse filtering, dedup, sorting, Top-50 cap ---
    var universeInput: [Ticker] = [
        M12Fixtures.makeTicker(symbol: "ETHBTC", volume: 999_999_999),
        M12Fixtures.makeTicker(symbol: "USDCUSDT", volume: 999_999_999),
        M12Fixtures.makeTicker(symbol: "FDUSDUSDT", volume: 999_999_999),
        M12Fixtures.makeTicker(symbol: "BTCUPUSDT", volume: 999_999_999),
        M12Fixtures.makeTicker(symbol: "ETHDOWNUSDT", volume: 999_999_999),
        M12Fixtures.makeTicker(symbol: "ZEROUSDT", volume: 0),
        M12Fixtures.makeTicker(symbol: "NEGUSDT", volume: -100),
        M12Fixtures.makeTicker(symbol: "NANUSDT", volume: .nan),
        M12Fixtures.makeTicker(symbol: "INFUSDT", volume: .infinity),
        M12Fixtures.makeTicker(symbol: "NINFUSDT", volume: -.infinity),
        M12Fixtures.makeTicker(symbol: "BTCUSDT", volume: 50_000_000),
        M12Fixtures.makeTicker(symbol: "BTCUSDT", volume: 500_000_000), // duplicate -> keep higher
        M12Fixtures.makeTicker(symbol: "ZETAUSDT", volume: 100_000_000),
        M12Fixtures.makeTicker(symbol: "ALFAUSDT", volume: 100_000_000)  // equal vol -> ALFA < ZETA
    ]
    for i in 1...70 {
        universeInput.append(M12Fixtures.makeTicker(symbol: "COIN\(i)USDT", volume: Double(i) * 100_000))
    }
    let top50 = ScannerService.selectTopUniverse(from: universeInput, topN: 50)
    let top0 = ScannerService.selectTopUniverse(from: universeInput, topN: 0)
    check("ScannerService.selectTopUniverse filters non-tradable/NaN/Inf, deduplicates max vol, tie-breaks asc, caps at 50",
          top50.count == 50 && top0.isEmpty
          && top50[0].symbol == "BTCUSDT" && top50[0].quoteVolume == 500_000_000
          && top50[1].symbol == "ALFAUSDT" && top50[2].symbol == "ZETAUSDT"
          && !top50.contains { ["ETHBTC", "USDCUSDT", "FDUSDUSDT", "BTCUPUSDT", "ETHDOWNUSDT", "NANUSDT", "INFUSDT"].contains($0.symbol) },
          "count=\(top50.count) top3=\(top50.prefix(3).map(\.symbol))")

    // --- 8.2 Pure rank(_:) tier separation, non-actionable abs(rawScore) order & NaN/Inf safety ---
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let actHigh = ScanResult(
        id: "BTC|f|1h", ticker: M12Fixtures.makeTicker(symbol: "BTCUSDT", volume: 500),
        signal: Phase3Fixtures.makeActionableSignal(symbol: "BTCUSDT", side: .long, confidence: 82, rawScore: 60),
        rank: 0, scannedAt: now
    )
    let actTieA = ScanResult(
        id: "AAVE|f|1h", ticker: M12Fixtures.makeTicker(symbol: "AAVEUSDT", volume: 300),
        signal: Phase3Fixtures.makeActionableSignal(symbol: "AAVEUSDT", side: .short, confidence: 75, rawScore: -70),
        rank: 0, scannedAt: now
    )
    let actTieB = ScanResult(
        id: "ETH|f|1h", ticker: M12Fixtures.makeTicker(symbol: "ETHUSDT", volume: 400),
        signal: Phase3Fixtures.makeActionableSignal(symbol: "ETHUSDT", side: .long, confidence: 75, rawScore: 65),
        rank: 0, scannedAt: now
    )
    let actNaN = ScanResult(
        id: "NAN|f|1h", ticker: M12Fixtures.makeTicker(symbol: "NANCOINUSDT", volume: 100),
        signal: Phase3Fixtures.makeActionableSignal(symbol: "NANCOINUSDT", side: .long, confidence: .nan, rawScore: .infinity),
        rank: 0, scannedAt: now
    )
    let vetoHighScoreLowConf = ScanResult(
        id: "SOL|f|1h", ticker: M12Fixtures.makeTicker(symbol: "SOLUSDT", volume: 600),
        signal: Phase3Fixtures.makeActionableSignal(symbol: "SOLUSDT", side: .long, confidence: 40, rawScore: 92, isVetoed: true),
        rank: 0, scannedAt: now
    )
    let vetoLowScoreHighConf = ScanResult(
        id: "XRP|f|1h", ticker: M12Fixtures.makeTicker(symbol: "XRPUSDT", volume: 700),
        signal: Phase3Fixtures.makeActionableSignal(symbol: "XRPUSDT", side: .long, confidence: 99, rawScore: 30, isVetoed: true),
        rank: 0, scannedAt: now
    )
    let neutralNaN = ScanResult(
        id: "DOGE|f|1h", ticker: M12Fixtures.makeTicker(symbol: "DOGEUSDT", volume: 800),
        signal: Phase3Fixtures.makeActionableSignal(symbol: "DOGEUSDT", side: .neutral, confidence: .infinity, rawScore: .nan, includePlan: false),
        rank: 0, scannedAt: now
    )

    let ranked = ScannerService.rank([neutralNaN, vetoLowScoreHighConf, actNaN, actTieB, vetoHighScoreLowConf, actTieA, actHigh])
    let rankedAgain = ScannerService.rank(ranked)
    let finiteRanked = ScannerService.rank([vetoLowScoreHighConf, actTieB, vetoHighScoreLowConf, actTieA, actHigh])
    let expectedOrder = ["BTCUSDT", "AAVEUSDT", "ETHUSDT", "NANCOINUSDT", "SOLUSDT", "XRPUSDT", "DOGEUSDT"]
    check("ScannerService.rank separates actionable vs vetoed/neutral, orders non-actionable by abs(rawScore), safe on NaN/Inf, idempotent",
          ranked.map(\.symbol) == expectedOrder
          && ranked.map(\.rank) == [1, 2, 3, 4, 5, 6, 7]
          && ranked.map(\.id) == rankedAgain.map(\.id)
          && ranked.map(\.rank) == rankedAgain.map(\.rank)
          && finiteRanked == ScannerService.rank(finiteRanked),
          "got=\(ranked.map(\.symbol))")

    // --- 8.3 Pure filter(_:by:highConfidenceThreshold:) ---
    let fAll = ScannerService.filter(ranked, by: .all)
    let fLong = ScannerService.filter(ranked, by: .long)
    let fShort = ScannerService.filter(ranked, by: .short)
    let fHigh80 = ScannerService.filter(ranked, by: .highConfidence, highConfidenceThreshold: 80.0)
    let fHighNaNThresh = ScannerService.filter(ranked, by: .highConfidence, highConfidenceThreshold: .nan)
    check("ScannerService.filter handles all/long/short/highConfidence & rejects vetoed/NaN confidence",
          fAll.count == 7
          && fLong.map(\.symbol) == ["BTCUSDT", "ETHUSDT", "NANCOINUSDT"]
          && fShort.map(\.symbol) == ["AAVEUSDT"]
          && fHigh80.map(\.symbol) == ["BTCUSDT"]
          && fHighNaNThresh.map(\.symbol) == ["BTCUSDT", "AAVEUSDT", "ETHUSDT"],
          "high80=\(fHigh80.map(\.symbol)) highNaN=\(fHighNaNThresh.map(\.symbol))")

    // --- 8.4 Pure sort(_:by:) incl. finite-first losers & volatility ---
    let s1 = ScanResult(
        id: "S1", ticker: M12Fixtures.makeTicker(symbol: "AUSDT", change: -15.0, high: 120, low: 100, volume: 100),
        signal: Phase3Fixtures.makeActionableSignal(symbol: "AUSDT"), rank: 1, scannedAt: now
    )
    let s2 = ScanResult(
        id: "S2", ticker: M12Fixtures.makeTicker(symbol: "BUSDT", change: 12.0, high: 100, low: 100, volume: 300),
        signal: Phase3Fixtures.makeActionableSignal(symbol: "BUSDT"), rank: 2, scannedAt: now
    )
    let s3 = ScanResult(
        id: "S3", ticker: M12Fixtures.makeTicker(symbol: "CUSDT", change: -.infinity, high: 90, low: 100, volume: .nan),
        signal: Phase3Fixtures.makeActionableSignal(symbol: "CUSDT"), rank: 3, scannedAt: now
    )
    let s4 = ScanResult(
        id: "S4", ticker: M12Fixtures.makeTicker(symbol: "DUSDT", change: .nan, high: .infinity, low: 0, volume: .infinity),
        signal: Phase3Fixtures.makeActionableSignal(symbol: "DUSDT"), rank: 4, scannedAt: now
    )
    let sortVol = ScannerService.sort([s1, s2, s3, s4], by: .volume)
    let sortGain = ScannerService.sort([s1, s2, s3, s4], by: .gainers)
    let sortLose = ScannerService.sort([s1, s2, s3, s4], by: .losers)
    let sortVolat = ScannerService.sort([s1, s2, s3, s4], by: .volatility)
    check("ScannerService.sort sinks NaN/±Inf/inverted ranges cleanly across volume, gainers, losers, volatility",
          sortVol.prefix(2).map(\.symbol) == ["BUSDT", "AUSDT"]
          && sortGain.prefix(2).map(\.symbol) == ["BUSDT", "AUSDT"]
          && sortLose.prefix(2).map(\.symbol) == ["AUSDT", "BUSDT"] // -15% beats -.infinity!
          && sortVolat.prefix(2).map(\.symbol) == ["AUSDT", "BUSDT"], // 20% and 0% beat inverted/zero-low!
          "lose=\(sortLose.map(\.symbol)) volat=\(sortVolat.map(\.symbol))")

    // --- 8.5 Bounded Concurrency Pool (peak <= cap & >= 2, clamping 0->1 and 20->5) ---
    let validScanBars = M12Fixtures.makeTrendingSeries(count: 80)
    let twentyTickers = (1...20).map { M12Fixtures.makeTicker(symbol: "PAIR\($0)USDT", volume: Double(21 - $0) * 1_000_000) }

    do {
        let probe4 = ConcurrencyProbe(barrierTarget: 2)
        let sum4 = try await ScannerService.scanUniverse(
            tickers: twentyTickers, market: .futures, timeframe: .h1,
            topN: 20, maxConcurrency: 4, now: now,
            fetchCandles: { _, _, _, _ in
                await probe4.enter()
                await Task.yield()
                await probe4.exit()
                return validScanBars
            }
        )
        let st4 = await probe4.stats()

        let probe20 = ConcurrencyProbe(barrierTarget: 5)
        _ = try await ScannerService.scanUniverse(
            tickers: twentyTickers, market: .futures, timeframe: .h1,
            topN: 20, maxConcurrency: 20, now: now,
            fetchCandles: { _, _, _, _ in
                await probe20.enter()
                await Task.yield()
                await probe20.exit()
                return validScanBars
            }
        )
        let st20 = await probe20.stats()

        let probe0 = ConcurrencyProbe(barrierTarget: 0)
        _ = try await ScannerService.scanUniverse(
            tickers: Array(twentyTickers.prefix(8)), market: .futures, timeframe: .h1,
            topN: 8, maxConcurrency: 0, now: now,
            fetchCandles: { _, _, _, _ in
                await probe0.enter()
                await Task.yield()
                await probe0.exit()
                return validScanBars
            }
        )
        let st0 = await probe0.stats()

        check("ScannerService.scanUniverse enforces bounded concurrency (default 4: 2<=peak<=4; 20->clamped==5; 0->clamped==1)",
              sum4.succeededCount == 20 && sum4.failedCount == 0
              && st4.peak >= 2 && st4.peak <= 4 && st4.active == 0
              && st20.peak == 5 && st20.active == 0
              && st0.peak == 1 && st0.active == 0,
              "p4=\(st4) p20=\(st20) p0=\(st0)")

        // Adversarial +Infinity weight in scanUniverse preserves bearish score (never inverts to +100 LONG)
        let bearScanBars = M12Fixtures.makeTrendingSeries(count: 80, startPrice: 500.0, driftPerBar: -1.5, spread: 0.6)
        let infWeightSum = try await ScannerService.scanUniverse(
            tickers: Array(twentyTickers.prefix(2)), market: .futures, timeframe: .h1,
            topN: 2, maxConcurrency: 2,
            weights: [.trend: .infinity, .momentum: .nan],
            now: now,
            fetchCandles: { _, _, _, _ in bearScanBars }
        )
        check("ScannerService.scanUniverse sanitizes +Infinity/NaN weights and preserves bearish consensus",
              infWeightSum.results.count == 2 && infWeightSum.results.allSatisfy { $0.signal.rawScore < 0 && $0.signal.rawScore.isFinite },
              "scores=\(infWeightSum.results.map(\.signal.rawScore))")
    } catch {
        check("ScannerService.scanUniverse concurrency cap", false, "\(error)")
    }

    // --- 8.6 Shared Single Fear & Greed fetch + Non-fatal degradation ---
    let fngCalls = CounterActor()
    let tenTickers = Array(twentyTickers.prefix(10))
    do {
        let fngSummary = try await ScannerService.scanUniverse(
            tickers: tenTickers, market: .futures, timeframe: .h1,
            topN: 10, maxConcurrency: 4, now: now,
            fetchFearGreed: {
                _ = await fngCalls.increment()
                return FearGreedReading(value: 20, classification: "Extreme Fear", previousValue: 25, timestamp: now)
            },
            fetchCandles: { _, _, _, _ in validScanBars }
        )
        let fngCount = await fngCalls.value()
        let sentimentActive = fngSummary.results.allSatisfy { res in
            res.signal.votes.first(where: { $0.expert == .sentiment })?.isActive == true
        }
        check("ScannerService.scanUniverse fetches Fear & Greed exactly once and shares it with all pairs",
              fngCount == 1 && fngSummary.succeededCount == 10 && sentimentActive,
              "fngCalls=\(fngCount) active=\(sentimentActive)")

        let fngFailSummary = try await ScannerService.scanUniverse(
            tickers: tenTickers, market: .futures, timeframe: .h1,
            topN: 10, maxConcurrency: 4, now: now,
            fetchFearGreed: { throw APIError.badStatus(503, "api.alternative.me") },
            fetchCandles: { _, _, _, _ in validScanBars }
        )
        check("ScannerService.scanUniverse degrades gracefully when Fear & Greed fails (0 pair failures)",
              fngFailSummary.succeededCount == 10 && fngFailSummary.failedCount == 0)
    } catch {
        check("ScannerService Fear & Greed sharing", false, "\(error)")
    }

    // --- 8.7 Partial failure absorption & synchronous progress sequence ---
    let syncProg = SyncScanProgressRecorder()
    do {
        let partial = try await ScannerService.scanUniverse(
            tickers: tenTickers, market: .futures, timeframe: .h1,
            topN: 10, maxConcurrency: 4, now: now,
            fetchCandles: { symbol, _, _, _ in
                switch symbol {
                case "PAIR1USDT", "PAIR2USDT", "PAIR3USDT":
                    throw APIError.badStatus(451, "fapi.binance.com")
                case "PAIR4USDT":
                    return Array(validScanBars.prefix(12)) // < 30 bars
                case "PAIR5USDT":
                    return (0..<40).map { i in
                        Candle(time: Date(timeIntervalSince1970: 1_700_000_000 + Double(i) * 3600),
                               open: .nan, high: .nan, low: .nan, close: .nan, volume: 0, isClosed: true)
                    }
                default:
                    return validScanBars
                }
            },
            onProgress: { completed, total, failed, _ in
                syncProg.record(completed: completed, total: total, failed: failed)
            }
        )
        let progSnap = syncProg.snapshot()
        let progOK = progSnap.count == 10
            && progSnap.map(\.completed) == Array(1...10)
            && progSnap.allSatisfy { $0.total == 10 }
            && progSnap.last?.completed == 10
            && progSnap.last?.total == 10
            && progSnap.last?.failed == 5
        check("ScannerService.scanUniverse absorbs per-pair errors & short/dirty histories with exact 1...10 progress sequence",
              partial.totalAttempted == 10 && partial.succeededCount == 5 && partial.failedCount == 5
              && partial.failureDetails.count == 5 && partial.results.count == 5
              && partial.results.map(\.rank) == [1, 2, 3, 4, 5]
              && progOK,
              "ok=\(partial.succeededCount) fail=\(partial.failedCount) progLast=\(String(describing: progSnap.last))")
    } catch {
        check("ScannerService partial failure absorption", false, "\(error)")
    }

    // --- 8.7b Scanner inverted extreme OHLC sanitization (normalize-before-check, .risk disabled) ---
    do {
        let extremeTickers = [
            M12Fixtures.makeTicker(symbol: "EXTREMEHIUSDT", volume: 30_000_000),
            M12Fixtures.makeTicker(symbol: "EXTREMELOUSDT", volume: 20_000_000),
            M12Fixtures.makeTicker(symbol: "MIXEDEXTREMEUSDT", volume: 10_000_000)
        ]
        let extremeHiBars: [Candle] = (0..<40).map { i in
            Candle(time: Date(timeIntervalSince1970: 1_700_000_000 + Double(i) * 3600),
                   open: 1e308, high: 100, low: 100, close: 1e308, volume: 100, isClosed: true)
        }
        let extremeLoBars: [Candle] = (0..<40).map { i in
            Candle(time: Date(timeIntervalSince1970: 1_700_000_000 + Double(i) * 3600),
                   open: 1e-200, high: 100, low: 100, close: 1e-200, volume: 100, isClosed: true)
        }
        let mixedExtremeBars: [Candle] = Array(validScanBars.prefix(50))
            + (0..<10).map { i in
                Candle(time: Date(timeIntervalSince1970: 1_700_500_000 + Double(i) * 3600),
                       open: 1e308, high: 100, low: 100, close: 1e308, volume: 100, isClosed: true)
            }
            + (0..<10).map { i in
                Candle(time: Date(timeIntervalSince1970: 1_700_600_000 + Double(i) * 3600),
                       open: 1e-200, high: 100, low: 100, close: 1e-200, volume: 100, isClosed: true)
            }
        let extSummary = try await ScannerService.scanUniverse(
            tickers: extremeTickers, market: .futures, timeframe: .h1,
            topN: 3, maxConcurrency: 3,
            enabledExperts: Set(Expert.allCases).subtracting([.risk]),
            now: now,
            fetchCandles: { symbol, _, _, _ in
                switch symbol {
                case "EXTREMEHIUSDT": return extremeHiBars
                case "EXTREMELOUSDT": return extremeLoBars
                default: return mixedExtremeBars
                }
            }
        )
        let extSigFinite: Bool
        if let res = extSummary.results.first {
            let sig = res.signal
            let votesOK = sig.votes.allSatisfy { $0.score.isFinite && $0.confidence.isFinite }
            let planOK: Bool
            if let p = sig.tradePlan {
                planOK = p.entry.isFinite && p.stopLoss.isFinite && p.tp1.isFinite && p.tp2.isFinite && p.tp3.isFinite
                    && p.atr.isFinite && p.riskDistancePercent.isFinite
                    && p.riskRewardTP1.isFinite && p.riskRewardTP2.isFinite && p.riskRewardTP3.isFinite
            } else {
                planOK = true
            }
            extSigFinite = sig.rawScore.isFinite && sig.confidence.isFinite && votesOK && planOK
        } else {
            extSigFinite = false
        }
        check("ScannerService.scanUniverse rejects inverted 1e308/1e-200 OHLC (normalize-before-check) with 0 NaN/Inf outputs",
              extSummary.totalAttempted == 3 && extSummary.failedCount == 2 && extSummary.succeededCount == 1
              && extSummary.failureDetails["EXTREMEHIUSDT"] != nil
              && extSummary.failureDetails["EXTREMELOUSDT"] != nil
              && extSummary.results.count == 1 && extSummary.results[0].symbol == "MIXEDEXTREMEUSDT"
              && extSigFinite,
              "ok=\(extSummary.succeededCount) fail=\(extSummary.failedCount) keys=\(Array(extSummary.failureDetails.keys)) finite=\(extSigFinite)")
    } catch {
        check("ScannerService inverted extreme OHLC sanitization", false, "\(error)")
    }

    // --- 8.8 Cooperative cancellation (never swallowed into failedCount!) ---
    let scanGate = MultiWaiterCancellationGate()
    let cancelScanTask = Task<ScanBatchSummary, Error> {
        try await ScannerService.scanUniverse(
            tickers: tenTickers, market: .futures, timeframe: .h1,
            topN: 10, maxConcurrency: 4, now: now,
            fetchCandles: { _, _, _, _ in
                try await scanGate.waitForDelivery()
                return validScanBars
            }
        )
    }
    await scanGate.waitUntilFirstArrived()
    cancelScanTask.cancel()
    await scanGate.cancelAll()
    var scanCancelled = false
    do {
        _ = try await cancelScanTask.value
    } catch is CancellationError {
        scanCancelled = true
    } catch {
        scanCancelled = false
    }
    check("ScannerService.scanUniverse propagates CancellationError instead of absorbing into failedCount", scanCancelled)

    // Cancelling during Fear & Greed makes 0 candle calls
    let fngGate = MultiWaiterCancellationGate()
    let candleCallsDuringFngCancel = CounterActor()
    let fngCancelTask = Task<ScanBatchSummary, Error> {
        try await ScannerService.scanUniverse(
            tickers: tenTickers, market: .futures, timeframe: .h1,
            topN: 10, maxConcurrency: 4, now: now,
            fetchFearGreed: {
                try await fngGate.waitForDelivery()
                return nil
            },
            fetchCandles: { _, _, _, _ in
                _ = await candleCallsDuringFngCancel.increment()
                return validScanBars
            }
        )
    }
    await fngGate.waitUntilFirstArrived()
    fngCancelTask.cancel()
    await fngGate.cancelAll()
    var fngCancelled = false
    do {
        _ = try await fngCancelTask.value
    } catch is CancellationError {
        fngCancelled = true
    } catch {}
    let candleCallsAfterFngCancel = await candleCallsDuringFngCancel.value()
    check("ScannerService.scanUniverse cancellation during Fear & Greed throws CancellationError with 0 candle calls",
          fngCancelled && candleCallsAfterFngCancel == 0)

    // --- 8.9 ScannerService @MainActor @Observable lifecycle, displayedResults & MarketDataService offline isolation ---
    let liveScanGate = MultiWaiterCancellationGate()
    let liveFngCalls = CounterActor()
    let choppyScanBars: [Candle] = (0..<60).map { i in
        let d = Double(i)
        let mid = 100.0 + sin(d * 1.4) * 1.2
        let open = mid - (i % 2 == 0 ? 0.25 : -0.25)
        let close = mid + (i % 2 == 0 ? 0.25 : -0.25)
        return Candle(time: Date(timeIntervalSince1970: 1_700_000_000 + d * 3600),
                      open: open, high: max(open, close) + 0.9, low: min(open, close) - 0.9,
                      close: close, volume: 120, isClosed: true)
    }
    let (scanner, scannerMarket, scannerSettings, scannerSlow, emptyMarket) = await MainActor.run {
        let s = AppSettings(defaults: UserDefaults(suiteName: "ApexSignals.M12.Scanner.\(UUID().uuidString)")!)
        s.primaryExchange = .binance
        s.alertMinConfidence = 30.0
        let okClient = MockExchangeClient(
            id: .binance,
            candlesHandler: { symbol, _, _, _, _ in
                if symbol == "PAIR4USDT" || symbol == "PAIR5USDT" { return choppyScanBars }
                return validScanBars
            },
            tickersHandler: { _ in Array(twentyTickers.prefix(5)) }
        )
        let slowClient = MockExchangeClient(
            id: .binance,
            candlesHandler: { _, _, _, _, _ in
                try await liveScanGate.waitForDelivery()
                return validScanBars
            },
            tickersHandler: { _ in Array(twentyTickers.prefix(5)) }
        )
        let mOk = MarketDataService(
            settings: s,
            clients: [.binance: okClient],
            fearGreedFetcher: {
                _ = await liveFngCalls.increment()
                return FearGreedReading(value: 15, classification: "Extreme Fear", previousValue: 20, timestamp: now)
            }
        )
        let mSlow = MarketDataService(
            settings: s,
            clients: [.binance: slowClient],
            fearGreedFetcher: {
                FearGreedReading(value: 50, classification: "Neutral", previousValue: 50, timestamp: now)
            }
        )
        let mEmpty = MarketDataService(
            settings: s,
            clients: [:],
            fearGreedFetcher: {
                FearGreedReading(value: 42, classification: "Fear", previousValue: 40, timestamp: now)
            }
        )
        return (
            ScannerService(market: mOk, settings: s),
            mOk,
            s,
            ScannerService(market: mSlow, settings: s),
            mEmpty
        )
    }

    await scanner.scan(market: .futures, timeframe: .h1, tickers: Array(twentyTickers.prefix(5)), topN: 5, maxConcurrency: 4)
    let fngScanCount = await liveFngCalls.value()
    let (scCount, scActionableCount, scScanning, scProg, scErr, scCachedFng, scAllSentimentActive,
         scMinActConf, scMaxActConf, scLowThreshCount, scHighThreshCount, scOverrideCount) = await MainActor.run {
        let actionable = scanner.results.filter(\.isActionable)
        let minConf = actionable.map(\.signal.confidence).min() ?? 0
        let maxConf = actionable.map(\.signal.confidence).max() ?? 0
        let allSent = scanner.results.allSatisfy { $0.signal.votes.first(where: { $0.expert == .sentiment })?.isActive == true }

        scannerSettings.alertMinConfidence = 30.0
        let lowCount = scanner.displayedResults(filter: .highConfidence).count

        scannerSettings.alertMinConfidence = 95.0
        let highCount = scanner.displayedResults(filter: .highConfidence).count
        let overrideCount = scanner.displayedResults(filter: .highConfidence, highConfidenceThreshold: 30.0).count

        return (
            scanner.results.count,
            actionable.count,
            scanner.isScanning,
            scanner.progress,
            scanner.errorMessage,
            scannerMarket.cachedFearGreed?.value,
            allSent,
            minConf,
            maxConf,
            lowCount,
            highCount,
            overrideCount
        )
    }
    check("ScannerService.scan runs 100% offline (fngFetchCount==1), ranks mixed setups, & displayedResults honors settings.alertMinConfidence + override",
          fngScanCount == 1 && scCachedFng == 15 && scAllSentimentActive
          && scCount == 5 && scActionableCount == 3 && !scScanning && scProg == 1.0 && scErr == nil
          && scMinActConf > 30.0 && scMaxActConf < 95.0
          && scLowThreshCount == 3 && scHighThreshCount == 0 && scOverrideCount == 3,
          "fng=\(fngScanCount) cached=\(String(describing: scCachedFng)) count=\(scCount) act=\(scActionableCount) conf=[\(scMinActConf),\(scMaxActConf)] low=\(scLowThreshCount) high=\(scHighThreshCount) ovr=\(scOverrideCount)")

    // Verify MarketDataService offline fearGreed cache hit (1), forceRefresh (2), marketContext isolation, & empty-clients streams
    do {
        let cachedReading = try await scannerMarket.fearGreed()
        let countAfterCacheHit = await liveFngCalls.value()
        let forcedReading = try await scannerMarket.fearGreed(forceRefresh: true)
        let countAfterForce = await liveFngCalls.value()
        let ctx = await scannerMarket.marketContext(symbol: "BTCUSDT", market: .futures)
        let countAfterCtx = await liveFngCalls.value()

        let emptyTickStream = await MainActor.run { emptyMarket.tickerStream(symbols: ["BTCUSDT"], market: .futures) }
        var emptyTickCount = 0
        for try await _ in emptyTickStream { emptyTickCount += 1 }
        let emptyCandleStream = await MainActor.run { emptyMarket.candleStream(symbol: "BTCUSDT", timeframe: .h1, market: .futures) }
        var emptyCandleCount = 0
        for try await _ in emptyCandleStream { emptyCandleCount += 1 }

        check("MarketDataService offline isolation: fearGreed caches/force-refreshes, marketContext offline, empty clients streams finish cleanly",
              cachedReading.value == 15 && countAfterCacheHit == 1
              && forcedReading.value == 15 && countAfterForce == 2
              && ctx.fearGreed?.value == 15 && countAfterCtx == 2
              && emptyTickCount == 0 && emptyCandleCount == 0,
              "c1=\(countAfterCacheHit) c2=\(countAfterForce) c3=\(countAfterCtx) ticks=\(emptyTickCount) candles=\(emptyCandleCount)")
    } catch {
        check("MarketDataService offline isolation", false, "\(error)")
    }

    let slowScanTask = Task {
        await scannerSlow.scan(market: .futures, timeframe: .h1, tickers: Array(twentyTickers.prefix(5)), topN: 5, maxConcurrency: 4)
    }
    await liveScanGate.waitUntilFirstArrived()
    await MainActor.run { scannerSlow.cancel() }
    await liveScanGate.cancelAll()
    await slowScanTask.value
    let (slowScanning, slowErr) = await MainActor.run { (scannerSlow.isScanning, scannerSlow.errorMessage) }
    check("ScannerService.cancel() stops active scan cleanly with isScanning=false & errorMessage=nil",
          !slowScanning && slowErr == nil)
}

// MARK: - 9. PortfolioStore 60s Mode-Aware Signal Deduplication

private func makePortfolioDedupSignal(mode: SignalMode,
                                      side: SignalSide = .long,
                                      timestamp: Date) -> CouncilSignal {
    let entry = 100_000.0
    let sl = side == .long ? 98_000.0 : 102_000.0
    let tp1 = side == .long ? 103_000.0 : 97_000.0
    let tp2 = side == .long ? 105_000.0 : 95_000.0
    let tp3 = side == .long ? 108_000.0 : 92_000.0
    let plan = TradePlan(
        side: side,
        entry: entry,
        stopLoss: sl,
        tp1: tp1,
        tp2: tp2,
        tp3: tp3,
        atr: 1_300.0,
        riskDistancePercent: 2.0,
        riskRewardTP1: 1.5,
        riskRewardTP2: 2.5,
        riskRewardTP3: 4.0,
        spotNote: nil
    )
    return CouncilSignal(
        id: UUID(),
        symbol: "BTCUSDT",
        market: .futures,
        timeframe: .h1,
        timestamp: timestamp,
        mode: mode,
        side: side,
        proposedSide: side,
        rawScore: side == .long ? 70.0 : -70.0,
        confidence: 80.0,
        votes: [
            ExpertVote(
                expert: .trend,
                score: side == .long ? 70.0 : -70.0,
                confidence: 0.85,
                weight: 1.0,
                reasons: ["Strong trend"],
                metrics: [:],
                vetoReason: nil,
                isActive: true
            )
        ],
        htfConfirmations: [],
        tradePlan: plan,
        vetoReasons: [],
        isVetoed: false,
        summary: "\(mode.rawValue.uppercased()) \(side.label)"
    )
}

private func runPhase3PortfolioModeDedupTests() async {
    let t0 = Date(timeIntervalSince1970: 1_750_000_000)

    let results = await MainActor.run { () -> (Int, Int, [SignalMode], Int, Int, Int, Int, Int) in
        let suiteName = "ApexSignals.M13.PortfolioDedup.\(UUID().uuidString)"
        let ud = UserDefaults(suiteName: suiteName)!
        ud.removePersistentDomain(forName: suiteName)
        let settings = AppSettings(defaults: ud)
        settings.autoPaperTrade = true
        let store = PortfolioStore(settings: settings)

        // 1. Quant LONG at t0 -> recorded + opens 1 paper position.
        store.recordSignal(makePortfolioDedupSignal(mode: .quant, side: .long, timestamp: t0), allowAutoPaperTrade: true)
        let count1 = store.signalHistory.count
        let open1 = store.openPositions.count

        // 2. AI LONG 5s later -> NOT deduplicated (different mode), still only 1 open position.
        store.recordSignal(makePortfolioDedupSignal(mode: .ai, side: .long, timestamp: t0.addingTimeInterval(5)), allowAutoPaperTrade: true)
        let count2 = store.signalHistory.count
        let open2 = store.openPositions.count
        let modes2 = store.signalHistory.map(\.mode)

        // 3. AI LONG 10s later -> deduplicated against AI at t0+5s.
        store.recordSignal(makePortfolioDedupSignal(mode: .ai, side: .long, timestamp: t0.addingTimeInterval(10)), allowAutoPaperTrade: true)
        let count3 = store.signalHistory.count

        // 4. Quant LONG 15s later -> deduplicated against Quant at t0 even though history.first is AI.
        store.recordSignal(makePortfolioDedupSignal(mode: .quant, side: .long, timestamp: t0.addingTimeInterval(15)), allowAutoPaperTrade: true)
        let count4 = store.signalHistory.count

        // 5. AI LONG 61s after t0+5s (= t0+66s) -> outside 60s window, recorded.
        store.recordSignal(makePortfolioDedupSignal(mode: .ai, side: .long, timestamp: t0.addingTimeInterval(66)), allowAutoPaperTrade: true)
        let count5 = store.signalHistory.count

        // 6. Quant SHORT at t0+20s -> different side, recorded.
        store.recordSignal(makePortfolioDedupSignal(mode: .quant, side: .short, timestamp: t0.addingTimeInterval(20)), allowAutoPaperTrade: true)
        let count6 = store.signalHistory.count

        ud.removePersistentDomain(forName: suiteName)
        return (count1, open1, modes2, count2, open2, count3, count4, count5 * 10 + count6)
    }

    check("PortfolioStore.recordSignal logs initial Quant signal and opens 1 paper position",
          results.0 == 1 && results.1 == 1,
          "count=\(results.0) open=\(results.1)")
    check("PortfolioStore.recordSignal logs AI signal 5s after same-side Quant without stacking duplicate paper positions",
          results.3 == 2 && results.4 == 1 && results.2 == [.ai, .quant],
          "count=\(results.3) open=\(results.4) modes=\(results.2)")
    check("PortfolioStore.recordSignal deduplicates rapid repeat AI and non-first Quant signals within 60s",
          results.5 == 2 && results.6 == 2,
          "afterAIRepeat=\(results.5) afterQuantRepeat=\(results.6)")
    let countAfterWindow = results.7 / 10
    let countAfterShort = results.7 % 10
    check("PortfolioStore.recordSignal accepts signals after 60s window and opposite-side signals immediately",
          countAfterWindow == 3 && countAfterShort == 4,
          "after66s=\(countAfterWindow) afterShort=\(countAfterShort)")

    #if canImport(SwiftData)
    let persistedModes = await MainActor.run { () -> [SignalMode] in
        let suiteName = "ApexSignals.M13.PortfolioDedup.SwiftData.\(UUID().uuidString)"
        let ud = UserDefaults(suiteName: suiteName)!
        ud.removePersistentDomain(forName: suiteName)
        let settings = AppSettings(defaults: ud)
        settings.autoPaperTrade = false
        let container = PersistenceController.makeContainer(inMemory: true)

        let writer = PortfolioStore(settings: settings)
        writer.attach(modelContext: container.mainContext)
        writer.recordSignal(makePortfolioDedupSignal(mode: .quant, side: .long, timestamp: t0), allowAutoPaperTrade: false)
        writer.recordSignal(makePortfolioDedupSignal(mode: .ai, side: .long, timestamp: t0.addingTimeInterval(5)), allowAutoPaperTrade: false)

        let reader = PortfolioStore(settings: settings)
        reader.attach(modelContext: container.mainContext)
        ud.removePersistentDomain(forName: suiteName)
        return reader.signalHistory.map(\.mode)
    }
    check("PortfolioStore SwiftData round-trip preserves both .quant and .ai signals recorded 5s apart",
          persistedModes == [.ai, .quant],
          "modes=\(persistedModes)")
    #endif
}

// MARK: - 10. ChartViewModel Scope Isolation & CouncilRunner Cancellation Safety

private actor ScopeSignalEvent {
    private var signaled = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func signal() {
        signaled = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume()
        }
    }

    func wait() async {
        if signaled { return }
        await withCheckedContinuation { cont in
            if signaled {
                cont.resume()
            } else {
                waiters.append(cont)
            }
        }
    }
}

private actor ArmedStepGate {
    private var armed = false
    private var arrived = false
    private var released = false
    private var arrivalWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func arm() {
        armed = true
        arrived = false
        released = false
    }

    func waitIfArmed() async {
        guard armed else { return }
        arrived = true
        let pendingArrivals = arrivalWaiters
        arrivalWaiters.removeAll()
        for waiter in pendingArrivals {
            waiter.resume()
        }
        if !released {
            await withCheckedContinuation { cont in
                if released {
                    cont.resume()
                } else {
                    releaseWaiters.append(cont)
                }
            }
        }
    }

    func waitUntilArrived() async {
        if arrived { return }
        await withCheckedContinuation { cont in
            if arrived {
                cont.resume()
            } else {
                arrivalWaiters.append(cont)
            }
        }
    }

    func release() {
        released = true
        armed = false
        let pendingReleases = releaseWaiters
        releaseWaiters.removeAll()
        for waiter in pendingReleases {
            waiter.resume()
        }
    }
}

private actor TaskCancelObservingGate {
    private var arrivedCount = 0
    private var cancelledCount = 0
    private var arrivalWaiters: [CheckedContinuation<Void, Never>] = []
    private var cancelWaiters: [CheckedContinuation<Void, Never>] = []
    private var pendingWaiters: [UUID: CheckedContinuation<Void, Error>] = [:]
    private var cancelledIDs: Set<UUID> = []

    func waitUntilCancelledByTask() async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await self.suspendWaiter(id: id)
        } onCancel: {
            Task { await self.cancelWaiter(id: id) }
        }
    }

    private func suspendWaiter(id: UUID) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let alreadyCancelled = cancelledIDs.remove(id) != nil || Task.isCancelled
            if alreadyCancelled {
                cancelledCount += 1
                resumeCancelWaiters()
                cont.resume(throwing: CancellationError())
                return
            }
            arrivedCount += 1
            resumeArrivalWaiters()
            pendingWaiters[id] = cont
        }
    }

    private func cancelWaiter(id: UUID) {
        if let cont = pendingWaiters.removeValue(forKey: id) {
            cancelledCount += 1
            resumeCancelWaiters()
            cont.resume(throwing: CancellationError())
        } else {
            cancelledIDs.insert(id)
        }
    }

    func waitUntilFirstArrived() async {
        if arrivedCount >= 1 { return }
        await withCheckedContinuation { cont in
            if arrivedCount >= 1 {
                cont.resume()
            } else {
                arrivalWaiters.append(cont)
            }
        }
    }

    func waitUntilCancelled() async {
        if cancelledCount >= 1 { return }
        await withCheckedContinuation { cont in
            if cancelledCount >= 1 {
                cont.resume()
            } else {
                cancelWaiters.append(cont)
            }
        }
    }

    func observedCancellationCount() -> Int {
        cancelledCount
    }

    func releaseAllWithCancellation() {
        let pending = Array(pendingWaiters.values)
        pendingWaiters.removeAll()
        for cont in pending {
            cont.resume(throwing: CancellationError())
        }
    }

    private func resumeArrivalWaiters() {
        let pending = arrivalWaiters
        arrivalWaiters.removeAll()
        for waiter in pending {
            waiter.resume()
        }
    }

    private func resumeCancelWaiters() {
        let pending = cancelWaiters
        cancelWaiters.removeAll()
        for waiter in pending {
            waiter.resume()
        }
    }
}

@MainActor
private func waitForMainActorProperty(_ predicate: @escaping @MainActor () -> Bool) async {
    while !predicate() {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            withObservationTracking {
                _ = predicate()
            } onChange: {
                Task { @MainActor in
                    cont.resume()
                }
            }
        }
    }
}

private func makeScaledBullishCandles(count: Int = 250,
                                      basePrice: Double,
                                      stepSeconds: Double,
                                      startTime: TimeInterval = 1_700_000_000) -> [Candle] {
    var closes: [Double] = []
    closes.reserveCapacity(count)
    var price = basePrice
    let driftUnit = basePrice * 0.0012
    for i in 0..<count {
        price += driftUnit * (1.0 + 0.25 * sin(Double(i) / 4.0))
        closes.append(price)
    }
    return TestFixtures.makeCandles(
        closes: closes,
        spread: basePrice * 0.004,
        volume: 250,
        startTime: startTime,
        step: stepSeconds
    )
}

private func runPhase3ChartScopeAndCancellationTests() async {
    let aiJSON = """
    {
      "votes": [
        {"expert": "trend", "score": 78, "confidence": 0.88, "reasons": ["Strong uptrend"]},
        {"expert": "momentum", "score": 70, "confidence": 0.82, "reasons": ["RSI bullish"]},
        {"expert": "priceAction", "score": 66, "confidence": 0.78, "reasons": ["Higher highs"]},
        {"expert": "volume", "score": 60, "confidence": 0.75, "reasons": ["Rising volume"]},
        {"expert": "sentiment", "score": 55, "confidence": 0.72, "reasons": ["Fear contrarian"]},
        {"expert": "volatility", "score": 52, "confidence": 0.70, "reasons": ["Clean expansion"]},
        {"expert": "news", "score": 62, "confidence": 0.74, "reasons": ["Positive ETF inflows"]}
      ],
      "moderator": {
        "synthesis": "Aligned bullish continuation across trend and headlines.",
        "keyRisk": "Loss of EMA20 invalidates setup."
      }
    }
    """
    let rssXML = Data("""
    <rss version="2.0"><channel><item>
      <title><![CDATA[Bitcoin spot ETF flows stay positive]]></title>
      <link>https://coindesk.com/btc-etf</link>
      <pubDate>Tue, 15 Dec 2026 12:00:00 +0000</pubDate>
    </item></channel></rss>
    """.utf8)
    let offlineFearGreed: @Sendable () async throws -> FearGreedReading = {
        FearGreedReading(value: 25, classification: "Fear", previousValue: 28, timestamp: Date(timeIntervalSince1970: 1_750_000_000))
    }

    // 1. A5 regression: mid-flight ChartViewModel.askAICouncil during TF switch (.h1 -> .h4 + attach)
    do {
        let h1Candles = makeScaledBullishCandles(count: 250, basePrice: 100_000, stepSeconds: Timeframe.h1.seconds)
        let h4Candles = makeScaledBullishCandles(count: 250, basePrice: 50_000, stepSeconds: Timeframe.h4.seconds)
        let d1Candles = makeScaledBullishCandles(count: 250, basePrice: 50_000, stepSeconds: Timeframe.d1.seconds)
        let w1Candles = makeScaledBullishCandles(count: 250, basePrice: 50_000, stepSeconds: Timeframe.w1.seconds)

        let h1StreamReady = ScopeSignalEvent()
        let exchange = MockExchangeClient(
            id: .binance,
            candlesHandler: { _, tf, _, _, _ in
                switch tf {
                case .h1: return h1Candles
                case .h4: return h4Candles
                case .d1: return d1Candles
                default: return w1Candles
                }
            },
            candleStreamHandler: { _, tf, _ in
                AsyncThrowingStream { cont in
                    if tf == .h1 {
                        Task { await h1StreamReady.signal() }
                    }
                    cont.onTermination = { _ in }
                }
            }
        )

        let llmGate = FirstCallGate()
        let llmTransport = AsyncMockHTTPTransport { _ in
            _ = await llmGate.onCall()
            return (Phase3Fixtures.openAIWrap(aiJSON), 200)
        }
        let newsTransport = MockHTTPTransport { _ in (rssXML, 200) }
        let aiService = AICouncilService(
            llmClient: LLMClient(transport: llmTransport),
            newsClient: NewsClient(transport: newsTransport)
        )

        let suiteName = "ApexSignals.M13.A5.\(UUID().uuidString)"

        let (market, council, portfolio, alerts, vm) = await MainActor.run {
            let ud = UserDefaults(suiteName: suiteName)!
            ud.removePersistentDomain(forName: suiteName)
            let settings = AppSettings(defaults: ud)
            settings.aiProvider = .openai
            settings.autoPaperTrade = false
            settings.localAlertsEnabled = false
            settings.telegramAlertsEnabled = false
            let secrets = InMemorySecretStore(initial: [AIProvider.openai.keychainAccount: "sk-test-a5"])
            let m = MarketDataService(settings: settings, clients: [.binance: exchange], fearGreedFetcher: offlineFearGreed)
            let c = CouncilRunner(market: m, settings: settings, aiService: aiService, secretStore: secrets)
            let p = PortfolioStore(settings: settings)
            let a = AlertService(settings: settings, secretStore: secrets)
            let v = ChartViewModel(symbol: "BTCUSDT", timeframe: .h1, market: .futures)
            v.attach(m, council: c, portfolio: p, alerts: a)
            return (m, c, p, a, v)
        }

        let loadTask = Task { @MainActor in await vm.run() }
        await h1StreamReady.wait()
        loadTask.cancel()
        await loadTask.value

        // Pre-warm .h1 Quant baseline so askAICouncil suspends immediately on the LLM gate
        await MainActor.run { _ = vm.candles.count }
        await vm.refreshCouncil()

        let askTask = Task { @MainActor in
            await vm.askAICouncil(forceRefresh: false)
        }
        await llmGate.waitForFirstCall()

        let (askingOnH1, askingOnH4WhileH1InFlight) = await MainActor.run { () -> (Bool, Bool) in
            let onH1 = vm.isAskingAI
            vm.timeframe = .h4
            vm.attach(market, council: council, portfolio: portfolio, alerts: alerts)
            let onH4 = vm.isAskingAI
            return (onH1, onH4)
        }

        await llmGate.release()
        let h1Outcome = await askTask.value

        let (h4TF, h4AskingAfter, h4OutcomeNil, h4SignalNil, cachedH1TF, restoredTF, restoredMode, restoredAsking) = await MainActor.run { () -> (Timeframe, Bool, Bool, Bool, Timeframe?, Timeframe?, SignalMode?, Bool) in
            let tf = vm.timeframe
            let askingAfter = vm.isAskingAI
            let outcomeNil = vm.aiOutcome == nil
            let sigNil = vm.signal == nil
            let cachedTF = council.cachedAIOutcome(symbol: "BTCUSDT", market: .futures, timeframe: .h1)?.signal.timeframe

            // Switch back to .h1 and verify cached outcome restores cleanly
            vm.timeframe = .h1
            vm.attach(market, council: council, portfolio: portfolio, alerts: alerts)
            UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
            return (tf, askingAfter, outcomeNil, sigNil, cachedTF, vm.aiOutcome?.signal.timeframe, vm.signal?.mode, vm.isAskingAI)
        }

        check("ChartViewModel A5 regression: mid-flight askAICouncil during TF switch (.h1 -> .h4) isolates isAskingAI/signal and restores cached .h1 on switch back",
              askingOnH1 && !askingOnH4WhileH1InFlight
              && h1Outcome?.signal.timeframe == .h1
              && h4TF == .h4 && !h4AskingAfter && h4OutcomeNil && h4SignalNil
              && cachedH1TF == .h1
              && restoredTF == .h1 && restoredMode == .ai && !restoredAsking,
              "onH1=\(askingOnH1) onH4=\(askingOnH4WhileH1InFlight) h4OutNil=\(h4OutcomeNil) h4SigNil=\(h4SignalNil) cached=\(String(describing: cachedH1TF)) restored=\(String(describing: restoredTF))")
    }

    // 2. A6 regression: TF switch (.m15 -> .h4 + attach) clears stale .m15 candles and askAICouncil uses true .h4 candles
    do {
        let m15Candles = makeScaledBullishCandles(count: 250, basePrice: 170_000, stepSeconds: Timeframe.m15.seconds)
        let h4Candles = makeScaledBullishCandles(count: 250, basePrice: 80_000, stepSeconds: Timeframe.h4.seconds)
        let h1Candles = makeScaledBullishCandles(count: 250, basePrice: 80_000, stepSeconds: Timeframe.h1.seconds)
        let d1Candles = makeScaledBullishCandles(count: 250, basePrice: 80_000, stepSeconds: Timeframe.d1.seconds)
        let w1Candles = makeScaledBullishCandles(count: 250, basePrice: 80_000, stepSeconds: Timeframe.w1.seconds)
        let expectedM15Close = m15Candles.last!.close
        let expectedH4Close = h4Candles.last!.close

        let m15StreamReady = ScopeSignalEvent()
        let exchange = MockExchangeClient(
            id: .binance,
            candlesHandler: { _, tf, _, _, _ in
                switch tf {
                case .m15: return m15Candles
                case .h1: return h1Candles
                case .h4: return h4Candles
                case .d1: return d1Candles
                default: return w1Candles
                }
            },
            candleStreamHandler: { _, tf, _ in
                AsyncThrowingStream { cont in
                    if tf == .m15 {
                        Task { await m15StreamReady.signal() }
                    }
                    cont.onTermination = { _ in }
                }
            }
        )

        let llmTransport = MockHTTPTransport { _ in (Phase3Fixtures.openAIWrap(aiJSON), 200) }
        let newsTransport = MockHTTPTransport { _ in (rssXML, 200) }
        let aiService = AICouncilService(
            llmClient: LLMClient(transport: llmTransport),
            newsClient: NewsClient(transport: newsTransport)
        )

        let suiteName = "ApexSignals.M13.A6.\(UUID().uuidString)"

        let (market, council, portfolio, alerts, vm) = await MainActor.run {
            let ud = UserDefaults(suiteName: suiteName)!
            ud.removePersistentDomain(forName: suiteName)
            let settings = AppSettings(defaults: ud)
            settings.aiProvider = .openai
            settings.autoPaperTrade = false
            settings.localAlertsEnabled = false
            settings.telegramAlertsEnabled = false
            let secrets = InMemorySecretStore(initial: [AIProvider.openai.keychainAccount: "sk-test-a6"])
            let m = MarketDataService(settings: settings, clients: [.binance: exchange], fearGreedFetcher: offlineFearGreed)
            let c = CouncilRunner(market: m, settings: settings, aiService: aiService, secretStore: secrets)
            let p = PortfolioStore(settings: settings)
            let a = AlertService(settings: settings, secretStore: secrets)
            let v = ChartViewModel(symbol: "BTCUSDT", timeframe: .m15, market: .futures)
            v.attach(m, council: c, portfolio: p, alerts: a)
            return (m, c, p, a, v)
        }

        let loadTask = Task { @MainActor in await vm.run() }
        await m15StreamReady.wait()
        loadTask.cancel()
        await loadTask.value

        let (m15Count, m15CloseLoaded, candlesClearedAfterSwitch, indicatorsCleared) = await MainActor.run { () -> (Int, Double, Bool, Bool) in
            let count = vm.candles.count
            let close = vm.candles.last?.close ?? -1
            vm.timeframe = .h4
            vm.attach(market, council: council, portfolio: portfolio, alerts: alerts)
            let cleared = vm.candles.isEmpty
            let indCleared = vm.ema20.isEmpty && vm.ema50.isEmpty && vm.ema200.isEmpty && vm.rsi.isEmpty
            return (count, close, cleared, indCleared)
        }

        let h4Outcome = await vm.askAICouncil(forceRefresh: false)
        let cachedH4Close = await MainActor.run {
            let close = council.cachedResult(symbol: "BTCUSDT", market: .futures, timeframe: .h4)?.bundle.lastClose ?? -1
            UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
            return close
        }

        check("ChartViewModel A6 regression: TF switch (.m15 -> .h4) + attach clears stale candles and askAICouncil uses true .h4 candles",
              m15Count == 250 && abs(m15CloseLoaded - expectedM15Close) < 1e-6
              && candlesClearedAfterSwitch && indicatorsCleared
              && h4Outcome?.signal.timeframe == .h4
              && abs(cachedH4Close - expectedH4Close) < 1e-6
              && abs(cachedH4Close - expectedM15Close) > 50_000,
              "m15Count=\(m15Count) cleared=\(candlesClearedAfterSwitch) h4CloseUsed=\(cachedH4Close) trueH4=\(expectedH4Close) m15=\(expectedM15Close)")
    }

    // 3. A7 regression: mid-flight ChartViewModel.refreshCouncil() during TF switch (.m15 -> .h4 + attach) does not leak .m15 quantSignal onto .h4
    do {
        let m15Candles = makeScaledBullishCandles(count: 250, basePrice: 100_000, stepSeconds: Timeframe.m15.seconds)
        let h1Candles = makeScaledBullishCandles(count: 250, basePrice: 100_000, stepSeconds: Timeframe.h1.seconds)
        let h4Candles = makeScaledBullishCandles(count: 250, basePrice: 100_000, stepSeconds: Timeframe.h4.seconds)
        let d1Candles = makeScaledBullishCandles(count: 250, basePrice: 100_000, stepSeconds: Timeframe.d1.seconds)

        let m15StreamReady = ScopeSignalEvent()
        let htfGate = ArmedStepGate()
        let exchange = MockExchangeClient(
            id: .binance,
            candlesHandler: { _, tf, _, _, _ in
                if tf == .h1 && !Task.isCancelled {
                    await htfGate.waitIfArmed()
                }
                switch tf {
                case .m15: return m15Candles
                case .h1: return h1Candles
                case .h4: return h4Candles
                default: return d1Candles
                }
            },
            candleStreamHandler: { _, tf, _ in
                AsyncThrowingStream { cont in
                    if tf == .m15 {
                        Task { await m15StreamReady.signal() }
                    }
                    cont.onTermination = { _ in }
                }
            }
        )

        let suiteName = "ApexSignals.M13.A7.\(UUID().uuidString)"

        let (market, council, portfolio, alerts, vm) = await MainActor.run {
            let ud = UserDefaults(suiteName: suiteName)!
            ud.removePersistentDomain(forName: suiteName)
            let settings = AppSettings(defaults: ud)
            settings.autoPaperTrade = false
            settings.localAlertsEnabled = false
            settings.telegramAlertsEnabled = false
            let secrets = InMemorySecretStore()
            let m = MarketDataService(settings: settings, clients: [.binance: exchange], fearGreedFetcher: offlineFearGreed)
            let c = CouncilRunner(market: m, settings: settings, secretStore: secrets)
            let p = PortfolioStore(settings: settings)
            let a = AlertService(settings: settings, secretStore: secrets)
            let v = ChartViewModel(symbol: "BTCUSDT", timeframe: .m15, market: .futures)
            v.attach(m, council: c, portfolio: p, alerts: a)
            return (m, c, p, a, v)
        }

        let loadTask = Task { @MainActor in await vm.run() }
        await m15StreamReady.wait()
        loadTask.cancel()
        await loadTask.value

        await htfGate.arm()
        let refreshTask = Task { @MainActor in
            await vm.refreshCouncil()
        }
        await htfGate.waitUntilArrived()

        let (evalOnM15, evalOnH4WhileM15InFlight) = await MainActor.run { () -> (Bool, Bool) in
            let onM15 = vm.isEvaluatingCouncil
            vm.timeframe = .h4
            vm.attach(market, council: council, portfolio: portfolio, alerts: alerts)
            let onH4 = vm.isEvaluatingCouncil
            return (onM15, onH4)
        }

        await htfGate.release()
        await refreshTask.value

        let (h4TF, h4QuantNil, h4SignalNil, h4EvalAfter) = await MainActor.run {
            UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
            return (vm.timeframe, vm.quantSignal == nil, vm.signal == nil, vm.isEvaluatingCouncil)
        }

        check("ChartViewModel A7 regression: mid-flight refreshCouncil during TF switch (.m15 -> .h4) does not leak .m15 quantSignal onto .h4",
              evalOnM15 && !evalOnH4WhileM15InFlight
              && h4TF == .h4 && h4QuantNil && h4SignalNil && !h4EvalAfter,
              "onM15=\(evalOnM15) onH4=\(evalOnH4WhileM15InFlight) quantNil=\(h4QuantNil) sigNil=\(h4SignalNil) evalAfter=\(h4EvalAfter)")
    }

    // 4. Rev1 #2 regression: cancelling CouncilRunner.evaluate while HTF fetches are suspended returns nil and never caches empty-HTF degraded signal
    do {
        let m15Candles = makeScaledBullishCandles(count: 250, basePrice: 100_000, stepSeconds: Timeframe.m15.seconds)
        let htfCancelGate = MultiWaiterCancellationGate()

        let exchange = MockExchangeClient(
            id: .binance,
            candlesHandler: { _, tf, _, _, _ in
                if tf == .h1 || tf == .h4 {
                    try await htfCancelGate.waitForDelivery()
                }
                return m15Candles
            }
        )

        let suiteName = "ApexSignals.M13.Rev1No2.\(UUID().uuidString)"

        let council = await MainActor.run {
            let ud = UserDefaults(suiteName: suiteName)!
            ud.removePersistentDomain(forName: suiteName)
            let settings = AppSettings(defaults: ud)
            let m = MarketDataService(settings: settings, clients: [.binance: exchange], fearGreedFetcher: offlineFearGreed)
            return CouncilRunner(market: m, settings: settings, secretStore: InMemorySecretStore())
        }

        let evalTask = Task { @MainActor in
            await council.evaluate(
                symbol: "BTCUSDT",
                timeframe: .m15,
                market: .futures,
                primaryCandles: m15Candles
            )
        }

        await htfCancelGate.waitUntilFirstArrived()
        evalTask.cancel()
        await htfCancelGate.cancelAll()
        let cancelledResult = await evalTask.value

        let (cachedNil, lastErrNil, evaluatingCleared) = await MainActor.run {
            let key = CouncilRunner.cacheKey(symbol: "BTCUSDT", market: .futures, timeframe: .m15)
            UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
            return (
                council.cachedResult(symbol: "BTCUSDT", market: .futures, timeframe: .m15) == nil,
                council.lastError == nil,
                !council.isEvaluating.contains(key)
            )
        }

        check("CouncilRunner Rev1 #2 regression: cancelling evaluate mid-HTF fetch returns nil and does not cache degraded empty-HTF result",
              cancelledResult == nil && cachedNil && lastErrNil && evaluatingCleared,
              "resNil=\(cancelledResult == nil) cachedNil=\(cachedNil) errNil=\(lastErrNil) evalCleared=\(evaluatingCleared)")
    }

    // 5. A5b-1 regression: rapid ABA bounce (.h1 -> .h4 -> .h1) during in-flight askAICouncil (HTTP 200)
    do {
        let h1Candles = makeScaledBullishCandles(count: 250, basePrice: 100_000, stepSeconds: Timeframe.h1.seconds)
        let h4Candles = makeScaledBullishCandles(count: 250, basePrice: 50_000, stepSeconds: Timeframe.h4.seconds)
        let d1Candles = makeScaledBullishCandles(count: 250, basePrice: 50_000, stepSeconds: Timeframe.d1.seconds)
        let w1Candles = makeScaledBullishCandles(count: 250, basePrice: 50_000, stepSeconds: Timeframe.w1.seconds)

        let h1StreamReady = ScopeSignalEvent()
        let exchange = MockExchangeClient(
            id: .binance,
            candlesHandler: { _, tf, _, _, _ in
                switch tf {
                case .h1: return h1Candles
                case .h4: return h4Candles
                case .d1: return d1Candles
                default: return w1Candles
                }
            },
            candleStreamHandler: { _, tf, _ in
                AsyncThrowingStream { cont in
                    if tf == .h1 {
                        Task { await h1StreamReady.signal() }
                    }
                    cont.onTermination = { _ in }
                }
            }
        )

        let llmGate = FirstCallGate()
        let llmCalls = CounterActor()
        let llmTransport = AsyncMockHTTPTransport { _ in
            _ = await llmCalls.increment()
            _ = await llmGate.onCall()
            return (Phase3Fixtures.openAIWrap(aiJSON), 200)
        }
        let newsTransport = MockHTTPTransport { _ in (rssXML, 200) }
        let aiService = AICouncilService(
            llmClient: LLMClient(transport: llmTransport),
            newsClient: NewsClient(transport: newsTransport)
        )

        let suiteName = "ApexSignals.M13.A5b1.\(UUID().uuidString)"

        let (market, council, portfolio, alerts, vm) = await MainActor.run {
            let ud = UserDefaults(suiteName: suiteName)!
            ud.removePersistentDomain(forName: suiteName)
            let settings = AppSettings(defaults: ud)
            settings.aiProvider = .openai
            settings.autoPaperTrade = false
            settings.localAlertsEnabled = false
            settings.telegramAlertsEnabled = false
            let secrets = InMemorySecretStore(initial: [AIProvider.openai.keychainAccount: "sk-test-a5b1"])
            let m = MarketDataService(settings: settings, clients: [.binance: exchange], fearGreedFetcher: offlineFearGreed)
            let c = CouncilRunner(market: m, settings: settings, aiService: aiService, secretStore: secrets)
            let p = PortfolioStore(settings: settings)
            let a = AlertService(settings: settings, secretStore: secrets)
            let v = ChartViewModel(symbol: "BTCUSDT", timeframe: .h1, market: .futures)
            v.attach(m, council: c, portfolio: p, alerts: a)
            return (m, c, p, a, v)
        }

        let loadTask = Task { @MainActor in await vm.run() }
        await h1StreamReady.wait()
        loadTask.cancel()
        await loadTask.value

        await vm.refreshCouncil()

        let askTask = Task { @MainActor in
            await vm.askAICouncil(forceRefresh: false)
        }
        await llmGate.waitForFirstCall()

        let (onH1Before, onH4, backOnH1Spinner) = await MainActor.run { () -> (Bool, Bool, Bool) in
            let initial = vm.isAskingAI
            vm.timeframe = .h4
            vm.attach(market, council: council, portfolio: portfolio, alerts: alerts)
            let h4Asking = vm.isAskingAI
            vm.timeframe = .h1
            vm.attach(market, council: council, portfolio: portfolio, alerts: alerts)
            let backAsking = vm.isAskingAI
            return (initial, h4Asking, backAsking)
        }

        // Attempt a duplicate ask while in-flight on .h1 to confirm single-request dedup
        let dupOutcome = await vm.askAICouncil(forceRefresh: false)

        await llmGate.release()
        let h1Outcome = await askTask.value
        let totalLLMCalls = await llmCalls.value()

        let (finalTF, askingAfter, vmAITF, vmSigMode, vmErrNil) = await MainActor.run { () -> (Timeframe, Bool, Timeframe?, SignalMode?, Bool) in
            UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
            return (vm.timeframe, vm.isAskingAI, vm.aiOutcome?.signal.timeframe, vm.signal?.mode, vm.aiError == nil)
        }

        check("ChartViewModel A5b-1 regression: rapid ABA bounce (.h1 -> .h4 -> .h1) during in-flight askAICouncil (200 OK) preserves spinner, dedupes LLM call, and updates .h1 UI on completion",
              onH1Before && !onH4 && backOnH1Spinner
              && dupOutcome == nil && totalLLMCalls == 1
              && h1Outcome?.signal.timeframe == .h1
              && finalTF == .h1 && !askingAfter
              && vmAITF == .h1 && vmSigMode == .ai && vmErrNil,
              "onH4=\(onH4) backSpinner=\(backOnH1Spinner) llmCalls=\(totalLLMCalls) askingAfter=\(askingAfter) vmAI=\(String(describing: vmAITF)) vmSigMode=\(String(describing: vmSigMode))")
    }

    // 6. A5b-2 regression: rapid ABA bounce (.h1 -> .h4 -> .h1) during in-flight askAICouncil (HTTP 429 error)
    do {
        let h1Candles = makeScaledBullishCandles(count: 250, basePrice: 100_000, stepSeconds: Timeframe.h1.seconds)
        let h4Candles = makeScaledBullishCandles(count: 250, basePrice: 50_000, stepSeconds: Timeframe.h4.seconds)
        let d1Candles = makeScaledBullishCandles(count: 250, basePrice: 50_000, stepSeconds: Timeframe.d1.seconds)
        let w1Candles = makeScaledBullishCandles(count: 250, basePrice: 50_000, stepSeconds: Timeframe.w1.seconds)

        let h1StreamReady = ScopeSignalEvent()
        let exchange = MockExchangeClient(
            id: .binance,
            candlesHandler: { _, tf, _, _, _ in
                switch tf {
                case .h1: return h1Candles
                case .h4: return h4Candles
                case .d1: return d1Candles
                default: return w1Candles
                }
            },
            candleStreamHandler: { _, tf, _ in
                AsyncThrowingStream { cont in
                    if tf == .h1 {
                        Task { await h1StreamReady.signal() }
                    }
                    cont.onTermination = { _ in }
                }
            }
        )

        let llmGate = FirstCallGate()
        let llmCalls = CounterActor()
        let llmTransport = AsyncMockHTTPTransport { _ in
            _ = await llmCalls.increment()
            _ = await llmGate.onCall()
            return (Data("{\"error\":{\"message\":\"Rate limit exceeded\"}}".utf8), 429)
        }
        let newsTransport = MockHTTPTransport { _ in (rssXML, 200) }
        let aiService = AICouncilService(
            llmClient: LLMClient(transport: llmTransport),
            newsClient: NewsClient(transport: newsTransport)
        )

        let suiteName = "ApexSignals.M13.A5b2.\(UUID().uuidString)"

        let (market, council, portfolio, alerts, vm) = await MainActor.run {
            let ud = UserDefaults(suiteName: suiteName)!
            ud.removePersistentDomain(forName: suiteName)
            let settings = AppSettings(defaults: ud)
            settings.aiProvider = .openai
            settings.autoPaperTrade = false
            settings.localAlertsEnabled = false
            settings.telegramAlertsEnabled = false
            let secrets = InMemorySecretStore(initial: [AIProvider.openai.keychainAccount: "sk-test-a5b2"])
            let m = MarketDataService(settings: settings, clients: [.binance: exchange], fearGreedFetcher: offlineFearGreed)
            let c = CouncilRunner(market: m, settings: settings, aiService: aiService, secretStore: secrets)
            let p = PortfolioStore(settings: settings)
            let a = AlertService(settings: settings, secretStore: secrets)
            let v = ChartViewModel(symbol: "BTCUSDT", timeframe: .h1, market: .futures)
            v.attach(m, council: c, portfolio: p, alerts: a)
            return (m, c, p, a, v)
        }

        let loadTask = Task { @MainActor in await vm.run() }
        await h1StreamReady.wait()
        loadTask.cancel()
        await loadTask.value

        await vm.refreshCouncil()

        let askTask = Task { @MainActor in
            await vm.askAICouncil(forceRefresh: false)
        }
        await llmGate.waitForFirstCall()

        let (onH1Before, onH4, backOnH1Spinner) = await MainActor.run { () -> (Bool, Bool, Bool) in
            let initial = vm.isAskingAI
            vm.timeframe = .h4
            vm.attach(market, council: council, portfolio: portfolio, alerts: alerts)
            let h4Asking = vm.isAskingAI
            vm.timeframe = .h1
            vm.attach(market, council: council, portfolio: portfolio, alerts: alerts)
            let backAsking = vm.isAskingAI
            return (initial, h4Asking, backAsking)
        }

        await llmGate.release()
        let h1Outcome = await askTask.value
        let totalLLMCalls = await llmCalls.value()

        let (finalTF, askingAfter, vmOutcomeNil, vmErr, councilErr) = await MainActor.run { () -> (Timeframe, Bool, Bool, String?, String?) in
            let cErr = council.aiError(symbol: "BTCUSDT", market: .futures, timeframe: .h1)
            UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
            return (vm.timeframe, vm.isAskingAI, vm.aiOutcome == nil, vm.aiError, cErr)
        }

        check("ChartViewModel A5b-2 regression: rapid ABA bounce (.h1 -> .h4 -> .h1) during in-flight askAICouncil (HTTP 429) clears spinner and surfaces aiError on .h1",
              onH1Before && !onH4 && backOnH1Spinner
              && totalLLMCalls == 1 && h1Outcome == nil
              && finalTF == .h1 && !askingAfter && vmOutcomeNil
              && vmErr != nil && vmErr == councilErr,
              "backSpinner=\(backOnH1Spinner) askingAfter=\(askingAfter) vmErr=\(String(describing: vmErr)) councilErr=\(String(describing: councilErr))")
    }

    // 7. ChartViewModel.run() same-scope cancellation clears isLoading (history fetch), clears isLive (live stream), and cancels councilTask cleanly
    do {
        // Part A: cancelling run() while suspended fetching history clears isLoading == false
        let h1Candles = makeScaledBullishCandles(count: 250, basePrice: 100_000, stepSeconds: Timeframe.h1.seconds)
        let historyGate = MultiWaiterCancellationGate()
        let historyExchange = MockExchangeClient(
            id: .binance,
            candlesHandler: { _, _, _, _, _ in
                try await historyGate.waitForDelivery()
                return h1Candles
            }
        )

        let histSuite = "ApexSignals.M13.RunCancelHist.\(UUID().uuidString)"
        let histVM = await MainActor.run { () -> ChartViewModel in
            let ud = UserDefaults(suiteName: histSuite)!
            ud.removePersistentDomain(forName: histSuite)
            let settings = AppSettings(defaults: ud)
            let m = MarketDataService(settings: settings, clients: [.binance: historyExchange], fearGreedFetcher: offlineFearGreed)
            let c = CouncilRunner(market: m, settings: settings, secretStore: InMemorySecretStore())
            let v = ChartViewModel(symbol: "BTCUSDT", timeframe: .h1, market: .futures)
            v.attach(m, council: c)
            return v
        }

        let histTask = Task { @MainActor in await histVM.run() }
        await historyGate.waitUntilFirstArrived()
        let loadingWhileSuspended = await MainActor.run { histVM.isLoading }
        histTask.cancel()
        await historyGate.cancelAll()
        await histTask.value
        let (loadingAfterHistCancel, liveAfterHistCancel) = await MainActor.run { () -> (Bool, Bool) in
            UserDefaults(suiteName: histSuite)?.removePersistentDomain(forName: histSuite)
            return (histVM.isLoading, histVM.isLive)
        }

        // Part B: cancelling run() while streaming live clears isLive == false and cancels councilTask cleanly
        let m15Candles = makeScaledBullishCandles(count: 250, basePrice: 100_000, stepSeconds: Timeframe.m15.seconds)
        let lastM15 = m15Candles.last!
        let liveTickCandle = Candle(
            time: lastM15.time,
            open: lastM15.open,
            high: max(lastM15.high, lastM15.close + 5),
            low: lastM15.low,
            close: lastM15.close + 5,
            volume: lastM15.volume + 10,
            isClosed: false
        )
        let councilHTFGate = TaskCancelObservingGate()
        let liveExchange = MockExchangeClient(
            id: .binance,
            candlesHandler: { _, tf, _, _, _ in
                if tf == .h1 || tf == .h4 {
                    try await councilHTFGate.waitUntilCancelledByTask()
                }
                return m15Candles
            },
            candleStreamHandler: { _, _, _ in
                AsyncThrowingStream { cont in
                    cont.yield(liveTickCandle)
                    cont.onTermination = { _ in }
                }
            }
        )

        let liveSuite = "ApexSignals.M13.RunCancelLive.\(UUID().uuidString)"
        let (liveCouncil, liveVM) = await MainActor.run { () -> (CouncilRunner, ChartViewModel) in
            let ud = UserDefaults(suiteName: liveSuite)!
            ud.removePersistentDomain(forName: liveSuite)
            let settings = AppSettings(defaults: ud)
            let m = MarketDataService(settings: settings, clients: [.binance: liveExchange], fearGreedFetcher: offlineFearGreed)
            let c = CouncilRunner(market: m, settings: settings, secretStore: InMemorySecretStore())
            let v = ChartViewModel(symbol: "BTCUSDT", timeframe: .m15, market: .futures)
            v.attach(m, council: c)
            return (c, v)
        }

        let liveTask = Task { @MainActor in await liveVM.run() }
        await waitForMainActorProperty { liveVM.isLive }
        await councilHTFGate.waitUntilFirstArrived()

        let (liveBeforeCancel, loadingBeforeLiveCancel) = await MainActor.run { (liveVM.isLive, liveVM.isLoading) }
        liveTask.cancel()
        await liveTask.value
        await councilHTFGate.waitUntilCancelled()
        await waitForMainActorProperty { !liveVM.isEvaluatingCouncil }
        await councilHTFGate.releaseAllWithCancellation()

        let councilCancelCount = await councilHTFGate.observedCancellationCount()
        let (liveAfterCancel, loadingAfterLiveCancel, evalAfterCancel, cachedAfterCancelNil) = await MainActor.run { () -> (Bool, Bool, Bool, Bool) in
            UserDefaults(suiteName: liveSuite)?.removePersistentDomain(forName: liveSuite)
            return (
                liveVM.isLive,
                liveVM.isLoading,
                liveVM.isEvaluatingCouncil,
                liveCouncil.cachedResult(symbol: "BTCUSDT", market: .futures, timeframe: .m15) == nil
            )
        }

        check("ChartViewModel run() same-scope cancellation regression: clears isLoading during history fetch, clears isLive during live stream, and cancels councilTask cleanly",
              loadingWhileSuspended && !loadingAfterHistCancel && !liveAfterHistCancel
              && liveBeforeCancel && !loadingBeforeLiveCancel
              && !liveAfterCancel && !loadingAfterLiveCancel
              && councilCancelCount >= 1 && !evalAfterCancel && cachedAfterCancelNil,
              "hist=(\(loadingWhileSuspended)->\(loadingAfterHistCancel)) live=(\(liveBeforeCancel)->\(liveAfterCancel)) councilCancelled=\(councilCancelCount) evalAfter=\(evalAfterCancel) cachedNil=\(cachedAfterCancelNil)")
    }
}
