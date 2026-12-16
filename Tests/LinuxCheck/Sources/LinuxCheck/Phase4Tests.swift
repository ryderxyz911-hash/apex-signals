import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(SwiftData)
import SwiftData
#endif

// MARK: - Isolated Offline HTTP Mock (File-Private)

private final class Phase4MockHTTPTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var responses: [Result<(Data, Int), Error>]
    private var recordedRequests: [URLRequest] = []

    init(responses: [Result<(Data, Int), Error>] = []) {
        self.responses = responses
    }

    func enqueue(json: String, statusCode: Int = 200) {
        lock.lock()
        responses.append(.success((Data(json.utf8), statusCode)))
        lock.unlock()
    }

    func enqueue(error: Error) {
        lock.lock()
        responses.append(.failure(error))
        lock.unlock()
    }

    var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return recordedRequests.count
    }

    var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recordedRequests
    }

    private func recordAndDequeue(_ request: URLRequest) -> Result<(Data, Int), Error> {
        lock.lock()
        defer { lock.unlock() }
        recordedRequests.append(request)
        if responses.isEmpty {
            return .failure(AIError.network("Unexpected HTTP call in Phase4MockHTTPTransport"))
        }
        return responses.removeFirst()
    }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        try recordAndDequeue(request).get()
    }
}

private final class Phase4GatedHTTPTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var arrivedContinuations: [Int: CheckedContinuation<Void, Never>] = [:]
    private var arrivedIndices: Set<Int> = []
    private var releaseContinuations: [Int: CheckedContinuation<Result<(Data, Int), Error>, Never>] = [:]
    private var pendingResults: [Int: Result<(Data, Int), Error>] = [:]
    private var nextIndex: Int = 0
    private var _callCount: Int = 0

    var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _callCount
    }

    func waitUntilEntered(callIndex index: Int) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            lock.lock()
            if arrivedIndices.contains(index) {
                lock.unlock()
                cont.resume()
            } else {
                arrivedContinuations[index] = cont
                lock.unlock()
            }
        }
    }

    func release(callIndex index: Int, result: Result<(Data, Int), Error>) {
        lock.lock()
        if let cont = releaseContinuations.removeValue(forKey: index) {
            lock.unlock()
            cont.resume(returning: result)
        } else {
            pendingResults[index] = result
            lock.unlock()
        }
    }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        let index: Int = {
            lock.lock()
            defer { lock.unlock() }
            let idx = nextIndex
            nextIndex += 1
            _callCount += 1
            return idx
        }()

        let outcome: Result<(Data, Int), Error> = await withCheckedContinuation { cont in
            lock.lock()
            arrivedIndices.insert(index)
            let arrivedWaiter = arrivedContinuations.removeValue(forKey: index)
            if let preResult = pendingResults.removeValue(forKey: index) {
                lock.unlock()
                arrivedWaiter?.resume()
                cont.resume(returning: preResult)
            } else {
                releaseContinuations[index] = cont
                lock.unlock()
                arrivedWaiter?.resume()
            }
        }
        return try outcome.get()
    }
}

// MARK: - Deterministic Phase 4 Test Helpers

private enum Phase4Fixtures {
    static var utcCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }

    static func utcDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0, _ second: Int = 0) -> Date {
        var comps = DateComponents()
        comps.calendar = utcCalendar
        comps.timeZone = TimeZone(secondsFromGMT: 0)!
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        comps.second = second
        return utcCalendar.date(from: comps)!
    }

    static func makeTrade(
        id: UUID = UUID(),
        symbol: String = "BTCUSDT",
        side: SignalSide = .long,
        openedAt: Date,
        closedAt: Date? = nil,
        realizedPnL: Double,
        isOpen: Bool = false,
        modeTag: String = "PAPER"
    ) -> TradeOutcomeSummary {
        TradeOutcomeSummary(
            id: id,
            symbol: symbol,
            side: side,
            openedAt: openedAt,
            closedAt: isOpen ? nil : (closedAt ?? openedAt.addingTimeInterval(300)),
            realizedPnL: realizedPnL,
            isOpen: isOpen,
            modeTag: modeTag
        )
    }

    static func makeJournalEntry(
        id: UUID = UUID(),
        createdAt: Date,
        updatedAt: Date? = nil,
        positionID: UUID? = nil,
        signalID: UUID? = nil,
        symbol: String = "BTCUSDT",
        market: MarketType = .futures,
        timeframe: Timeframe = .h1,
        side: SignalSide = .long,
        mood: TradingMood = .calm,
        preTradeThesis: String = "Breakout above range high with volume expansion",
        checklist: [JournalChecklistItem] = JournalChecklistItem.freshDefaults(),
        postTradeReflection: String = "Executed according to plan",
        lessonLearned: String = "Wait for candle close confirmation",
        slDisciplineFollowed: Bool = true,
        outcomePnL: Double? = nil,
        outcomeR: Double? = nil
    ) -> JournalEntry {
        JournalEntry(
            id: id,
            createdAt: createdAt,
            updatedAt: updatedAt ?? createdAt,
            positionID: positionID,
            signalID: signalID,
            symbol: symbol,
            market: market,
            timeframe: timeframe,
            side: side,
            mood: mood,
            preTradeThesis: preTradeThesis,
            checklist: checklist,
            postTradeReflection: postTradeReflection,
            lessonLearned: lessonLearned,
            slDisciplineFollowed: slDisciplineFollowed,
            outcomePnL: outcomePnL,
            outcomeR: outcomeR
        )
    }

    static func makePaperPosition(
        id: UUID = UUID(),
        symbol: String = "ETHUSDT",
        side: SignalSide = .long,
        openedAt: Date,
        closedAt: Date? = nil,
        realizedPnL: Double = 0,
        riskUSD: Double = 100,
        status: PaperPositionStatus = .open
    ) -> PaperPosition {
        PaperPosition(
            id: id,
            signalID: UUID(),
            symbol: symbol,
            market: .futures,
            timeframe: .m15,
            side: side,
            openedAt: openedAt,
            closedAt: closedAt,
            entryPrice: 3000,
            lastPrice: status == .open ? 3050 : 3200,
            initialStopLoss: 2900,
            activeStopLoss: 2900,
            tp1: 3150,
            tp2: 3250,
            tp3: 3400,
            quantity: 1.0,
            initialNotionalUSD: 3000,
            riskUSD: riskUSD,
            remainingFraction: status == .open ? 1.0 : 0.0,
            tp1Hit: status == .tp1Hit || status == .tp2Hit || status == .tp3Hit,
            tp2Hit: status == .tp2Hit || status == .tp3Hit,
            tp3Hit: status == .tp3Hit,
            realizedPnL: realizedPnL,
            exitPrice: status == .open ? nil : 3200,
            status: status,
            entryVotes: []
        )
    }

    static func openAIEnvelope(content: String) -> String {
        let payload: [String: Any] = [
            "id": "chatcmpl-p4",
            "choices": [
                ["message": ["role": "assistant", "content": content]]
            ],
            "usage": ["prompt_tokens": 320, "completion_tokens": 180]
        ]
        let data = try! JSONSerialization.data(withJSONObject: payload)
        return String(data: data, encoding: .utf8)!
    }

    static func geminiEnvelope(content: String) -> String {
        let payload: [String: Any] = [
            "candidates": [
                ["content": ["parts": [["text": content]]]]
            ],
            "usageMetadata": ["promptTokenCount": 310, "candidatesTokenCount": 160]
        ]
        let data = try! JSONSerialization.data(withJSONObject: payload)
        return String(data: data, encoding: .utf8)!
    }

    static func anthropicEnvelope(content: String) -> String {
        let payload: [String: Any] = [
            "id": "msg_p4",
            "content": [
                ["type": "text", "text": content]
            ],
            "usage": ["input_tokens": 300, "output_tokens": 170]
        ]
        let data = try! JSONSerialization.data(withJSONObject: payload)
        return String(data: data, encoding: .utf8)!
    }
}

// MARK: - Phase 4 Test Suite Entrypoint

func runPhase4Tests() async {
    print("\n--- Phase 4 Tests (Discipline Guard, Trade Journal, Weekly AI Review & PsychologyStore) ---")
    runDisciplineGuardTests()
    runJournalModelsTests()
    await runWeeklyAIReviewTests()
    await runPsychologyStoreTests()
    await runPortfolioPsychologyWiringTests()
    #if canImport(SwiftData)
    await runPhase4SwiftDataTests()
    #endif
}

// MARK: - 1. DisciplineGuard Tests

private func runDisciplineGuardTests() {
    let cal = Phase4Fixtures.utcCalendar
    let now = Phase4Fixtures.utcDate(2026, 6, 15, 14, 0, 0)
    let nextMidnight = Phase4Fixtures.utcDate(2026, 6, 16, 0, 0, 0)

    // Default config contract verification
    let defaultCfg = DisciplineConfig()
    check(
        "P4 DisciplineConfig zero-arg defaults",
        defaultCfg.isEnabled == true
            && defaultCfg.dailyLossLimitPercent == 3.0
            && defaultCfg.dailyLossLimitUSD == 0.0
            && defaultCfg.maxConsecutiveLosses == 3
            && defaultCfg.cooldownMinutes == 60
            && defaultCfg.maxTradesPerDay == 6
            && defaultCfg.overtradeWindowMinutes == 60
            && defaultCfg.overtradeMaxInWindow == 3
            && defaultCfg.warnOnStopLossWidenOrRemove == true
    )

    // Empty trades -> clear
    let emptySnap = DisciplineGuard.evaluate(trades: [], accountEquity: 10_000, config: defaultCfg, now: now, calendar: cal)
    check(
        "P4 DisciplineGuard empty trades -> clear",
        emptySnap.status == .clear
            && !emptySnap.status.isLocked
            && !emptySnap.status.isWarning
            && emptySnap.dailyRealizedPnL == 0
            && emptySnap.dailyLossPercent == 0
            && emptySnap.consecutiveLosses == 0
            && emptySnap.tradesToday == 0
            && emptySnap.tradesInOvertradeWindow == 0
    )

    // Sub-threshold boundary inputs -> strictly clear (no spurious sub-threshold warnings)
    let subThresholdTrades = [
        Phase4Fixtures.makeTrade(openedAt: Phase4Fixtures.utcDate(2026, 6, 15, 8, 0), closedAt: Phase4Fixtures.utcDate(2026, 6, 15, 8, 30), realizedPnL: 50),
        Phase4Fixtures.makeTrade(openedAt: Phase4Fixtures.utcDate(2026, 6, 15, 9, 30), closedAt: Phase4Fixtures.utcDate(2026, 6, 15, 10, 0), realizedPnL: 50),
        Phase4Fixtures.makeTrade(openedAt: Phase4Fixtures.utcDate(2026, 6, 15, 11, 0), closedAt: Phase4Fixtures.utcDate(2026, 6, 15, 11, 30), realizedPnL: 1),
        Phase4Fixtures.makeTrade(openedAt: Phase4Fixtures.utcDate(2026, 6, 15, 13, 10), closedAt: Phase4Fixtures.utcDate(2026, 6, 15, 13, 20), realizedPnL: -200),
        Phase4Fixtures.makeTrade(openedAt: Phase4Fixtures.utcDate(2026, 6, 15, 13, 30), closedAt: Phase4Fixtures.utcDate(2026, 6, 15, 13, 45), realizedPnL: -200)
    ]
    // Net today = +50 +50 +1 -200 -200 = -299 (2.99% of 10,000), 2 consecutive losses, 5 trades today, 2 in 60m window
    let subSnap = DisciplineGuard.evaluate(trades: subThresholdTrades, accountEquity: 10_000, config: defaultCfg, now: now, calendar: cal)
    check(
        "P4 DisciplineGuard sub-threshold boundaries stay clear",
        subSnap.status == .clear
            && abs(subSnap.dailyRealizedPnL - (-299.0)) < 1e-9
            && abs(subSnap.dailyLossPercent - 2.99) < 1e-9
            && subSnap.consecutiveLosses == 2
            && subSnap.tradesToday == 5
            && subSnap.tradesInOvertradeWindow == 2,
        "status=\(subSnap.status) loss%=\(subSnap.dailyLossPercent)"
    )

    // Daily loss % exact boundary (3.00%) locks until next midnight
    let lossPctTrades = [
        Phase4Fixtures.makeTrade(openedAt: Phase4Fixtures.utcDate(2026, 6, 15, 9, 0), closedAt: Phase4Fixtures.utcDate(2026, 6, 15, 9, 15), realizedPnL: -150),
        Phase4Fixtures.makeTrade(openedAt: Phase4Fixtures.utcDate(2026, 6, 15, 11, 0), closedAt: Phase4Fixtures.utcDate(2026, 6, 15, 11, 15), realizedPnL: -150)
    ]
    let lossPctSnap = DisciplineGuard.evaluate(trades: lossPctTrades, accountEquity: 10_000, config: defaultCfg, now: now, calendar: cal)
    var lossPctUnlockOK = false
    if case .locked(let reason, let unlocksAt) = lossPctSnap.status {
        lossPctUnlockOK = !reason.isEmpty && unlocksAt == nextMidnight
    }
    check(
        "P4 DisciplineGuard daily loss % exact boundary locks until midnight",
        lossPctSnap.status.isLocked && lossPctUnlockOK && abs(lossPctSnap.dailyLossPercent - 3.0) < 1e-9,
        "status=\(lossPctSnap.status)"
    )

    // Independent USD daily loss limit (with % disabled = 0.0)
    var usdOnlyCfg = DisciplineConfig()
    usdOnlyCfg.dailyLossLimitPercent = 0.0
    usdOnlyCfg.dailyLossLimitUSD = 250.0
    let usdLossTrades = [
        Phase4Fixtures.makeTrade(openedAt: Phase4Fixtures.utcDate(2026, 6, 15, 10, 0), closedAt: Phase4Fixtures.utcDate(2026, 6, 15, 10, 30), realizedPnL: -250.0)
    ]
    let usdLockSnap = DisciplineGuard.evaluate(trades: usdLossTrades, accountEquity: 100_000, config: usdOnlyCfg, now: now, calendar: cal)
    var usdUnlockOK = false
    if case .locked(_, let unlocksAt) = usdLockSnap.status {
        usdUnlockOK = (unlocksAt == nextMidnight)
    }
    check(
        "P4 DisciplineGuard USD limit works when % limit disabled",
        usdLockSnap.status.isLocked && usdUnlockOK,
        "status=\(usdLockSnap.status)"
    )

    // Disabling USD limit (0.0) while % limit also 0.0 does NOT trigger loss lock
    var noLossLimitCfg = DisciplineConfig()
    noLossLimitCfg.dailyLossLimitPercent = 0.0
    noLossLimitCfg.dailyLossLimitUSD = 0.0
    let noLossLockSnap = DisciplineGuard.evaluate(trades: usdLossTrades, accountEquity: 1_000, config: noLossLimitCfg, now: now, calendar: cal)
    check("P4 DisciplineGuard 0.0 disables both % and USD loss limits", noLossLockSnap.status == .clear)

    // Consecutive-loss tilt lock & exact cooldown expiry
    let t1 = Phase4Fixtures.utcDate(2026, 6, 15, 10, 0)
    let t2 = Phase4Fixtures.utcDate(2026, 6, 15, 11, 30)
    let t3Open = Phase4Fixtures.utcDate(2026, 6, 15, 13, 0)
    let t3Close = Phase4Fixtures.utcDate(2026, 6, 15, 13, 15)
    let expectedTiltUnlock = t3Close.addingTimeInterval(60 * 60) // 14:15 UTC
    // Intentionally supply unsorted trades to verify chronological sorting
    let tiltTrades = [
        Phase4Fixtures.makeTrade(openedAt: t3Open, closedAt: t3Close, realizedPnL: -20),
        Phase4Fixtures.makeTrade(openedAt: t1, closedAt: t1.addingTimeInterval(600), realizedPnL: -20),
        Phase4Fixtures.makeTrade(openedAt: t2, closedAt: t2.addingTimeInterval(600), realizedPnL: -20)
    ]
    let tiltActiveSnap = DisciplineGuard.evaluate(
        trades: tiltTrades,
        accountEquity: 10_000,
        config: defaultCfg,
        now: expectedTiltUnlock.addingTimeInterval(-1),
        calendar: cal
    )
    var tiltUnlockMatches = false
    if case .locked(_, let unlocksAt) = tiltActiveSnap.status {
        tiltUnlockMatches = (unlocksAt == expectedTiltUnlock)
    }
    let tiltExpiredSnap = DisciplineGuard.evaluate(
        trades: tiltTrades,
        accountEquity: 10_000,
        config: defaultCfg,
        now: expectedTiltUnlock,
        calendar: cal
    )
    check(
        "P4 DisciplineGuard 3-loss tilt lock active before unlocksAt and expires at exact unlocksAt",
        tiltActiveSnap.status.isLocked
            && tiltUnlockMatches
            && tiltActiveSnap.consecutiveLosses == 3
            && tiltExpiredSnap.status == .clear,
        "active=\(tiltActiveSnap.status) expired=\(tiltExpiredSnap.status)"
    )

    // Win or breakeven resets consecutive loss streak; open trade does NOT break streak
    let openAfterTilt = tiltTrades + [
        Phase4Fixtures.makeTrade(openedAt: Phase4Fixtures.utcDate(2026, 6, 15, 13, 30), realizedPnL: 0, isOpen: true)
    ]
    let openStillTilted = DisciplineGuard.evaluate(trades: openAfterTilt, accountEquity: 10_000, config: defaultCfg, now: Phase4Fixtures.utcDate(2026, 6, 15, 13, 45), calendar: cal)
    let winAfterTilt = tiltTrades + [
        Phase4Fixtures.makeTrade(openedAt: Phase4Fixtures.utcDate(2026, 6, 15, 13, 20), closedAt: Phase4Fixtures.utcDate(2026, 6, 15, 13, 30), realizedPnL: 15)
    ]
    let resetByWin = DisciplineGuard.evaluate(trades: winAfterTilt, accountEquity: 10_000, config: defaultCfg, now: Phase4Fixtures.utcDate(2026, 6, 15, 13, 45), calendar: cal)
    let breakevenAfterTilt = tiltTrades + [
        Phase4Fixtures.makeTrade(openedAt: Phase4Fixtures.utcDate(2026, 6, 15, 13, 20), closedAt: Phase4Fixtures.utcDate(2026, 6, 15, 13, 30), realizedPnL: 0.0)
    ]
    let resetByBE = DisciplineGuard.evaluate(trades: breakevenAfterTilt, accountEquity: 10_000, config: defaultCfg, now: Phase4Fixtures.utcDate(2026, 6, 15, 13, 45), calendar: cal)
    check(
        "P4 DisciplineGuard streak persists across open trade and resets on win or breakeven",
        openStillTilted.consecutiveLosses == 3
            && openStillTilted.status.isLocked
            && resetByWin.consecutiveLosses == 0
            && resetByWin.status == .clear
            && resetByBE.consecutiveLosses == 0
            && resetByBE.status == .clear
    )

    // Simultaneous daily loss + tilt breach stays locked until midnight even after tilt cooldown expires
    let dualBreachTrades = [
        Phase4Fixtures.makeTrade(openedAt: Phase4Fixtures.utcDate(2026, 6, 15, 9, 0), closedAt: Phase4Fixtures.utcDate(2026, 6, 15, 9, 10), realizedPnL: -120),
        Phase4Fixtures.makeTrade(openedAt: Phase4Fixtures.utcDate(2026, 6, 15, 10, 30), closedAt: Phase4Fixtures.utcDate(2026, 6, 15, 10, 40), realizedPnL: -120),
        Phase4Fixtures.makeTrade(openedAt: Phase4Fixtures.utcDate(2026, 6, 15, 12, 0), closedAt: Phase4Fixtures.utcDate(2026, 6, 15, 12, 10), realizedPnL: -120)
    ]
    let dualDuringTilt = DisciplineGuard.evaluate(trades: dualBreachTrades, accountEquity: 10_000, config: defaultCfg, now: Phase4Fixtures.utcDate(2026, 6, 15, 12, 30), calendar: cal)
    let dualAfterTilt = DisciplineGuard.evaluate(trades: dualBreachTrades, accountEquity: 10_000, config: defaultCfg, now: Phase4Fixtures.utcDate(2026, 6, 15, 15, 0), calendar: cal)
    let dualNextDay = DisciplineGuard.evaluate(trades: dualBreachTrades, accountEquity: 10_000, config: defaultCfg, now: nextMidnight, calendar: cal)
    var dualDuringUnlockOK = false
    var dualAfterUnlockOK = false
    if case .locked(_, let u1) = dualDuringTilt.status { dualDuringUnlockOK = (u1 == nextMidnight) }
    if case .locked(_, let u2) = dualAfterTilt.status { dualAfterUnlockOK = (u2 == nextMidnight) }
    check(
        "P4 DisciplineGuard simultaneous daily-loss + tilt stays locked until midnight after cooldown",
        dualDuringTilt.status.isLocked
            && dualDuringUnlockOK
            && dualAfterTilt.status.isLocked
            && dualAfterUnlockOK
            && dualNextDay.status == .clear,
        "during=\(dualDuringTilt.status) after=\(dualAfterTilt.status) nextDay=\(dualNextDay.status)"
    )

    // Max trades per day lock
    let sixSpacedTrades = (0..<6).map { idx in
        let open = Phase4Fixtures.utcDate(2026, 6, 15, 1 + idx * 2, 0)
        return Phase4Fixtures.makeTrade(openedAt: open, closedAt: open.addingTimeInterval(600), realizedPnL: 25)
    }
    let maxTradesSnap = DisciplineGuard.evaluate(trades: sixSpacedTrades, accountEquity: 10_000, config: defaultCfg, now: Phase4Fixtures.utcDate(2026, 6, 15, 14, 0), calendar: cal)
    var maxTradesUnlockOK = false
    if case .locked(_, let u) = maxTradesSnap.status { maxTradesUnlockOK = (u == nextMidnight) }
    check(
        "P4 DisciplineGuard max trades per day locks until midnight",
        maxTradesSnap.status.isLocked && maxTradesUnlockOK && maxTradesSnap.tradesToday == 6
    )

    // Overtrade velocity warning & window expiry
    let overtradeTrades = [
        Phase4Fixtures.makeTrade(openedAt: Phase4Fixtures.utcDate(2026, 6, 15, 13, 10), closedAt: Phase4Fixtures.utcDate(2026, 6, 15, 13, 15), realizedPnL: 10),
        Phase4Fixtures.makeTrade(openedAt: Phase4Fixtures.utcDate(2026, 6, 15, 13, 30), closedAt: Phase4Fixtures.utcDate(2026, 6, 15, 13, 35), realizedPnL: 10),
        Phase4Fixtures.makeTrade(openedAt: Phase4Fixtures.utcDate(2026, 6, 15, 13, 50), closedAt: Phase4Fixtures.utcDate(2026, 6, 15, 13, 55), realizedPnL: 10)
    ]
    let warnSnap = DisciplineGuard.evaluate(trades: overtradeTrades, accountEquity: 10_000, config: defaultCfg, now: Phase4Fixtures.utcDate(2026, 6, 15, 14, 0), calendar: cal)
    let warnExpiredSnap = DisciplineGuard.evaluate(trades: overtradeTrades, accountEquity: 10_000, config: defaultCfg, now: Phase4Fixtures.utcDate(2026, 6, 15, 14, 11), calendar: cal)
    var warnHasReasons = false
    if case .warning(let reasons) = warnSnap.status { warnHasReasons = !reasons.isEmpty }
    check(
        "P4 DisciplineGuard overtrade velocity emits warning and clears when window expires",
        warnSnap.status.isWarning
            && !warnSnap.status.isLocked
            && warnHasReasons
            && warnSnap.tradesInOvertradeWindow == 3
            && warnExpiredSnap.status == .clear
            && warnExpiredSnap.tradesInOvertradeWindow == 2
    )

    // Disabled config returns clear with safe metrics
    var disabledCfg = defaultCfg
    disabledCfg.isEnabled = false
    let disabledSnap = DisciplineGuard.evaluate(trades: dualBreachTrades, accountEquity: 10_000, config: disabledCfg, now: Phase4Fixtures.utcDate(2026, 6, 15, 12, 30), calendar: cal)
    check(
        "P4 DisciplineGuard disabled config returns clear while preserving metrics",
        disabledSnap.status == .clear && disabledSnap.consecutiveLosses == 3 && abs(disabledSnap.dailyLossPercent - 3.6) < 1e-9
    )

    // Non-positive & non-finite equity never produces NaN/Inf; USD limit still enforces
    let zeroEqSnap = DisciplineGuard.evaluate(trades: usdLossTrades, accountEquity: 0, config: usdOnlyCfg, now: now, calendar: cal)
    let negEqSnap = DisciplineGuard.evaluate(trades: lossPctTrades, accountEquity: -500, config: defaultCfg, now: now, calendar: cal)
    let nanEqSnap = DisciplineGuard.evaluate(trades: lossPctTrades, accountEquity: .nan, config: defaultCfg, now: now, calendar: cal)
    let infEqSnap = DisciplineGuard.evaluate(trades: lossPctTrades, accountEquity: .infinity, config: defaultCfg, now: now, calendar: cal)
    check(
        "P4 DisciplineGuard non-positive/non-finite equity never produces NaN/Inf",
        zeroEqSnap.dailyLossPercent == 0 && zeroEqSnap.status.isLocked
            && negEqSnap.dailyLossPercent == 0 && negEqSnap.dailyLossPercent.isFinite
            && nanEqSnap.dailyLossPercent == 0 && nanEqSnap.dailyLossPercent.isFinite
            && infEqSnap.dailyLossPercent == 0 && infEqSnap.dailyLossPercent.isFinite
    )

    // Yesterday's trade closed today counts in dailyRealizedPnL, not tradesToday; future trades ignored
    let overnightAndFuture = [
        Phase4Fixtures.makeTrade(openedAt: Phase4Fixtures.utcDate(2026, 6, 14, 22, 0), closedAt: Phase4Fixtures.utcDate(2026, 6, 15, 2, 0), realizedPnL: -100),
        Phase4Fixtures.makeTrade(openedAt: Phase4Fixtures.utcDate(2026, 6, 15, 15, 0), closedAt: Phase4Fixtures.utcDate(2026, 6, 15, 15, 30), realizedPnL: -999),
        Phase4Fixtures.makeTrade(openedAt: Phase4Fixtures.utcDate(2026, 6, 15, 10, 0), closedAt: Phase4Fixtures.utcDate(2026, 6, 15, 10, 10), realizedPnL: .nan)
    ]
    let overnightSnap = DisciplineGuard.evaluate(trades: overnightAndFuture, accountEquity: 10_000, config: defaultCfg, now: now, calendar: cal)
    check(
        "P4 DisciplineGuard overnight close counted in P&L, future & NaN safely excluded",
        abs(overnightSnap.dailyRealizedPnL - (-100.0)) < 1e-9
            && overnightSnap.tradesToday == 1
            && overnightSnap.dailyLossPercent.isFinite
    )

    // TradeOutcomeSummary PaperPosition adapter & Codable (.secondsSince1970) + GuardStatus/DisciplineConfig Codable
    let pos = Phase4Fixtures.makePaperPosition(
        openedAt: Phase4Fixtures.utcDate(2026, 6, 15, 11, 0),
        closedAt: Phase4Fixtures.utcDate(2026, 6, 15, 11, 30),
        realizedPnL: 185.5,
        status: .tp2Hit
    )
    let adapted = TradeOutcomeSummary(from: pos)
    let enc = JSONEncoder()
    enc.dateEncodingStrategy = .secondsSince1970
    let dec = JSONDecoder()
    dec.dateDecodingStrategy = .secondsSince1970
    let roundTrippedSummary = (try? enc.encode(adapted)).flatMap { try? dec.decode(TradeOutcomeSummary.self, from: $0) }
    let roundTrippedCfg = (try? enc.encode(usdOnlyCfg)).flatMap { try? dec.decode(DisciplineConfig.self, from: $0) }
    let statuses: [GuardStatus] = [
        .clear,
        .warning(reasons: ["Overtrading"]),
        .locked(reason: "Daily loss", unlocksAt: nextMidnight),
        .locked(reason: "Manual lock", unlocksAt: nil)
    ]
    let roundTrippedStatuses = (try? enc.encode(statuses)).flatMap { try? dec.decode([GuardStatus].self, from: $0) }
    check(
        "P4 TradeOutcomeSummary adapter + Codable round-trips (Summary, Config, GuardStatus)",
        adapted.id == pos.id
            && adapted.modeTag == "PAPER"
            && adapted.isOpen == false
            && roundTrippedSummary == adapted
            && roundTrippedCfg == usdOnlyCfg
            && roundTrippedStatuses == statuses
    )

    // validateStopLossChange matrix
    let slNil = DisciplineGuard.validateStopLossChange(side: .long, entry: 100, currentSL: 95, proposedSL: nil)
    let slZero = DisciplineGuard.validateStopLossChange(side: .long, entry: 100, currentSL: 95, proposedSL: 0)
    let slNan = DisciplineGuard.validateStopLossChange(side: .short, entry: 100, currentSL: 105, proposedSL: .nan)
    let longWiden = DisciplineGuard.validateStopLossChange(side: .long, entry: 100, currentSL: 95, proposedSL: 92)
    let longSame = DisciplineGuard.validateStopLossChange(side: .long, entry: 100, currentSL: 95, proposedSL: 95)
    let longTighten = DisciplineGuard.validateStopLossChange(side: .long, entry: 100, currentSL: 95, proposedSL: 98)
    let longBE = DisciplineGuard.validateStopLossChange(side: .long, entry: 100, currentSL: 95, proposedSL: 100)
    let shortWiden = DisciplineGuard.validateStopLossChange(side: .short, entry: 100, currentSL: 105, proposedSL: 108)
    let shortSame = DisciplineGuard.validateStopLossChange(side: .short, entry: 100, currentSL: 105, proposedSL: 105)
    let shortTighten = DisciplineGuard.validateStopLossChange(side: .short, entry: 100, currentSL: 105, proposedSL: 102)
    let shortBE = DisciplineGuard.validateStopLossChange(side: .short, entry: 100, currentSL: 105, proposedSL: 100)
    let neutralValid = DisciplineGuard.validateStopLossChange(side: .neutral, entry: 100, currentSL: 95, proposedSL: 90)
    check(
        "P4 DisciplineGuard.validateStopLossChange warns on nil/invalid/widen and allows unchanged/tighten/BE",
        slNil != nil && slZero != nil && slNan != nil
            && longWiden != nil && longSame == nil && longTighten == nil && longBE == nil
            && shortWiden != nil && shortSame == nil && shortTighten == nil && shortBE == nil
            && neutralValid == nil
    )

    // Regression 1: tiny positive % / USD limits never falsely lock on zero/profitable/sub-limit days; IEEE-754 boundary still locks
    var tinyPctCfg = DisciplineConfig()
    tinyPctCfg.dailyLossLimitPercent = 1e-13
    tinyPctCfg.dailyLossLimitUSD = 0.0
    let tinyPctEmptySnap = DisciplineGuard.evaluate(trades: [], accountEquity: 10_000, config: tinyPctCfg, now: now, calendar: cal)
    let profitableTrades = [
        Phase4Fixtures.makeTrade(openedAt: Phase4Fixtures.utcDate(2026, 6, 15, 10, 0), closedAt: Phase4Fixtures.utcDate(2026, 6, 15, 11, 0), realizedPnL: 5_000.0)
    ]
    let tinyPctProfitSnap = DisciplineGuard.evaluate(trades: profitableTrades, accountEquity: 10_000, config: tinyPctCfg, now: now, calendar: cal)

    var tinyUSDCfg = DisciplineConfig()
    tinyUSDCfg.dailyLossLimitPercent = 0.0
    tinyUSDCfg.dailyLossLimitUSD = 1e-13
    let microscopicLossTrades = [
        Phase4Fixtures.makeTrade(openedAt: Phase4Fixtures.utcDate(2026, 6, 15, 10, 0), closedAt: Phase4Fixtures.utcDate(2026, 6, 15, 11, 0), realizedPnL: -1e-16)
    ]
    let tinyUSDSnap = DisciplineGuard.evaluate(trades: microscopicLossTrades, accountEquity: 10_000, config: tinyUSDCfg, now: now, calendar: cal)

    // IEEE-754 boundary: 29.0 / 1000.0 * 100.0 == 2.8999999999999995 vs 2.9% must still lock; 2.9999% vs 3.0% must stay clear
    var ieeeCfg = DisciplineConfig()
    ieeeCfg.dailyLossLimitPercent = 2.9
    let ieeeBoundaryTrades = [
        Phase4Fixtures.makeTrade(openedAt: Phase4Fixtures.utcDate(2026, 6, 15, 10, 0), closedAt: Phase4Fixtures.utcDate(2026, 6, 15, 11, 0), realizedPnL: -29.0)
    ]
    let ieeeLockSnap = DisciplineGuard.evaluate(trades: ieeeBoundaryTrades, accountEquity: 1_000.0, config: ieeeCfg, now: now, calendar: cal)
    let subThreeTrades = [
        Phase4Fixtures.makeTrade(openedAt: Phase4Fixtures.utcDate(2026, 6, 15, 10, 0), closedAt: Phase4Fixtures.utcDate(2026, 6, 15, 11, 0), realizedPnL: -299.99)
    ]
    let subThreeSnap = DisciplineGuard.evaluate(trades: subThreeTrades, accountEquity: 10_000.0, config: defaultCfg, now: now, calendar: cal)
    check(
        "P4 DisciplineGuard relative tolerance: tiny %/$ limits stay clear & IEEE-754 2.9% boundary locks",
        tinyPctEmptySnap.status == .clear
            && tinyPctProfitSnap.status == .clear
            && tinyUSDSnap.status == .clear
            && ieeeLockSnap.status.isLocked
            && subThreeSnap.status == .clear,
        "empty=\(tinyPctEmptySnap.status) profit=\(tinyPctProfitSnap.status) tinyUSD=\(tinyUSDSnap.status) ieee=\(ieeeLockSnap.status) sub3=\(subThreeSnap.status)"
    )

    // Regression 2: non-finite closed trades (.nan / .infinity / -.infinity) do NOT break active consecutive-loss tilt lock
    var tiltOnlyCfg = defaultCfg
    tiltOnlyCfg.maxTradesPerDay = 20
    let tiltWithCorruptedClosed = tiltTrades + [
        Phase4Fixtures.makeTrade(openedAt: Phase4Fixtures.utcDate(2026, 6, 15, 13, 20), closedAt: Phase4Fixtures.utcDate(2026, 6, 15, 13, 25), realizedPnL: .nan),
        Phase4Fixtures.makeTrade(openedAt: Phase4Fixtures.utcDate(2026, 6, 15, 13, 26), closedAt: Phase4Fixtures.utcDate(2026, 6, 15, 13, 30), realizedPnL: .infinity),
        Phase4Fixtures.makeTrade(openedAt: Phase4Fixtures.utcDate(2026, 6, 15, 13, 31), closedAt: Phase4Fixtures.utcDate(2026, 6, 15, 13, 35), realizedPnL: -.infinity)
    ]
    let corruptedTiltSnap = DisciplineGuard.evaluate(
        trades: tiltWithCorruptedClosed,
        accountEquity: 10_000,
        config: tiltOnlyCfg,
        now: Phase4Fixtures.utcDate(2026, 6, 15, 13, 45),
        calendar: cal
    )
    var corruptedTiltUnlockMatches = false
    if case .locked(_, let unlocksAt) = corruptedTiltSnap.status {
        corruptedTiltUnlockMatches = (unlocksAt == expectedTiltUnlock)
    }
    check(
        "P4 DisciplineGuard non-finite closed trades cannot break active 3-loss tilt lock",
        corruptedTiltSnap.consecutiveLosses == 3
            && corruptedTiltSnap.status.isLocked
            && corruptedTiltUnlockMatches,
        "losses=\(corruptedTiltSnap.consecutiveLosses) status=\(corruptedTiltSnap.status)"
    )
}

// MARK: - 2. JournalModels & JournalAnalytics Tests

private func runJournalModelsTests() {
    // TradingMood cases & isEmotionalLeak contract
    let rawValues = TradingMood.allCases.map(\.rawValue)
    let expectedRawValues = ["calm", "confident", "fomo", "fearful", "tilted", "revenge", "patient"]
    let leaks = TradingMood.allCases.filter(\.isEmotionalLeak)
    let constructive = TradingMood.allCases.filter { !$0.isEmotionalLeak }
    check(
        "P4 TradingMood exact 7 cases, rawValues, id, isEmotionalLeak & UI metadata",
        rawValues == expectedRawValues
            && Set(leaks) == Set([.fomo, .fearful, .tilted, .revenge])
            && Set(constructive) == Set([.calm, .confident, .patient])
            && TradingMood.allCases.allSatisfy { $0.id == $0.rawValue && !$0.displayName.isEmpty && !$0.sfSymbol.isEmpty }
    )

    // Checklist defaults
    let defs = JournalChecklistItem.defaults
    let fresh = JournalChecklistItem.freshDefaults()
    check(
        "P4 JournalChecklistItem.defaults has 5 unique unchecked items and freshDefaults generates new UUIDs",
        defs.count == 5
            && Set(defs.map(\.id)).count == 5
            && defs.allSatisfy { !$0.title.isEmpty && !$0.isChecked }
            && fresh.count == 5
            && Set(defs.map(\.id)).isDisjoint(with: Set(fresh.map(\.id)))
    )

    // JournalEntry value mutability & Codable round-trip
    let t0 = Phase4Fixtures.utcDate(2026, 6, 15, 10, 0)
    var entry = Phase4Fixtures.makeJournalEntry(
        createdAt: t0,
        positionID: UUID(),
        signalID: UUID(),
        symbol: "SOLUSDT",
        mood: .calm,
        outcomePnL: 120.0,
        outcomeR: 1.8
    )
    entry.updatedAt = t0.addingTimeInterval(600)
    entry.mood = .patient
    entry.preTradeThesis = "Updated thesis"
    entry.checklist[0].isChecked = true
    entry.postTradeReflection = "Held to TP2"
    entry.lessonLearned = "Patience pays"
    entry.slDisciplineFollowed = false
    entry.outcomePnL = 240.0
    entry.outcomeR = 2.4

    let enc = JSONEncoder()
    enc.dateEncodingStrategy = .secondsSince1970
    let dec = JSONDecoder()
    dec.dateDecodingStrategy = .secondsSince1970
    let decodedEntry = (try? enc.encode(entry)).flatMap { try? dec.decode(JournalEntry.self, from: $0) }
    check(
        "P4 JournalEntry 17-field value mutation & Codable round-trip",
        decodedEntry == entry && abs(entry.checklistCompletionRatio - 0.2) < 1e-9
    )

    // Empty moodBreakdown
    check("P4 JournalAnalytics.moodBreakdown empty -> []", JournalAnalytics.moodBreakdown(entries: []).isEmpty)

    // Mood breakdown excludes nil & exact 0.0 breakevens from win-rate denominator without NaN
    let entries: [JournalEntry] = [
        Phase4Fixtures.makeJournalEntry(createdAt: t0, positionID: UUID(), symbol: "BTCUSDT", mood: .calm, preTradeThesis: "Liquidity sweep", outcomePnL: 200.0, outcomeR: 2.0),
        Phase4Fixtures.makeJournalEntry(createdAt: t0.addingTimeInterval(60), positionID: UUID(), symbol: "ETHUSDT", mood: .calm, preTradeThesis: "VWAP reclaim", outcomePnL: -100.0, outcomeR: -1.0),
        Phase4Fixtures.makeJournalEntry(createdAt: t0.addingTimeInterval(120), positionID: UUID(), symbol: "SOLUSDT", mood: .calm, preTradeThesis: "Breakeven scratch", outcomePnL: 0.0, outcomeR: 0.0),
        Phase4Fixtures.makeJournalEntry(createdAt: t0.addingTimeInterval(180), positionID: nil, symbol: "AVAXUSDT", mood: .calm, preTradeThesis: "Watchlist note", outcomePnL: nil, outcomeR: nil),
        Phase4Fixtures.makeJournalEntry(createdAt: t0.addingTimeInterval(240), positionID: UUID(), symbol: "DOGEUSDT", mood: .fomo, preTradeThesis: "Chased green candle", postTradeReflection: "Bad FOMO chase", outcomePnL: -150.0, outcomeR: -1.5),
        Phase4Fixtures.makeJournalEntry(createdAt: t0.addingTimeInterval(300), positionID: nil, symbol: "LINKUSDT", mood: .tilted, lessonLearned: "Step away after stopout", outcomePnL: nil, outcomeR: nil),
        Phase4Fixtures.makeJournalEntry(createdAt: t0.addingTimeInterval(360), positionID: UUID(), symbol: "ADAUSDT", mood: .confident, outcomePnL: 0.0, outcomeR: 0.0)
    ]

    let breakdown = JournalAnalytics.moodBreakdown(entries: entries)
    let calmStat = breakdown.first { $0.mood == .calm }
    let tiltedStat = breakdown.first { $0.mood == .tilted }
    let confidentStat = breakdown.first { $0.mood == .confident }
    // Ties with 1 entry each (confident, fomo, tilted) must sort alphabetically by mood.rawValue
    let singleEntryOrder = breakdown.filter { $0.totalEntries == 1 }.map { $0.mood.rawValue }
    check(
        "P4 JournalAnalytics.moodBreakdown accuracy, breakeven/nil exclusion & deterministic sort",
        breakdown.first?.mood == .calm
            && calmStat?.totalEntries == 4
            && calmStat?.closedCount == 3
            && calmStat?.wins == 1
            && calmStat?.losses == 1
            && abs((calmStat?.winRatePercent ?? -1) - 50.0) < 1e-9
            && abs((calmStat?.totalPnL ?? -1) - 100.0) < 1e-9
            && abs((calmStat?.averagePnL ?? -1) - (100.0 / 3.0)) < 1e-9
            && tiltedStat?.winRatePercent == 0.0 && tiltedStat?.averagePnL == 0.0
            && confidentStat?.closedCount == 1 && confidentStat?.winRatePercent == 0.0
            && singleEntryOrder == ["confident", "fomo", "tilted"],
        "breakdown=\(breakdown)"
    )

    // Filter checks: outcome categories, breakeven exclusion, unlinked, mood + case-insensitive query across 4 fields
    let wins = JournalAnalytics.filter(entries: entries, mood: nil, outcomeFilter: .wins, query: "")
    let losses = JournalAnalytics.filter(entries: entries, mood: nil, outcomeFilter: .losses, query: "")
    let unlinked = JournalAnalytics.filter(entries: entries, mood: nil, outcomeFilter: .unlinked, query: "")
    let whitespaceAll = JournalAnalytics.filter(entries: entries, mood: nil, outcomeFilter: .all, query: "   \n\t ")
    let bySymbol = JournalAnalytics.filter(entries: entries, mood: nil, outcomeFilter: .all, query: "solusdt")
    let byThesis = JournalAnalytics.filter(entries: entries, mood: .calm, outcomeFilter: .all, query: "VWAP")
    let byReflection = JournalAnalytics.filter(entries: entries, mood: nil, outcomeFilter: .losses, query: "fomo chase")
    let byLesson = JournalAnalytics.filter(entries: entries, mood: nil, outcomeFilter: .unlinked, query: "STOPOUT")

    check(
        "P4 JournalAnalytics.filter outcome buckets, breakeven exclusion, whitespace query & 4-field search",
        wins.count == 1 && wins.first?.symbol == "BTCUSDT"
            && losses.count == 2 && Set(losses.map(\.symbol)) == Set(["ETHUSDT", "DOGEUSDT"])
            && unlinked.count == 2 && Set(unlinked.map(\.symbol)) == Set(["AVAXUSDT", "LINKUSDT"])
            && whitespaceAll.count == entries.count
            && bySymbol.count == 1 && bySymbol.first?.symbol == "SOLUSDT"
            && byThesis.count == 1 && byThesis.first?.symbol == "ETHUSDT"
            && byReflection.count == 1 && byReflection.first?.symbol == "DOGEUSDT"
            && byLesson.count == 1 && byLesson.first?.symbol == "LINKUSDT"
    )
}

// MARK: - 3. WeeklyAIReviewService Tests

private func runWeeklyAIReviewTests() async {
    let now = Phase4Fixtures.utcDate(2026, 6, 15, 23, 59, 0)
    let exactWindowStart = now.addingTimeInterval(-7.0 * 86_400.0)

    // Build trades spanning all 4 UTC 6-hour buckets + out-of-window & open trades
    let trades: [TradeOutcomeSummary] = [
        // Stale (1s before windowStart) -> excluded
        Phase4Fixtures.makeTrade(openedAt: exactWindowStart.addingTimeInterval(-60), closedAt: exactWindowStart.addingTimeInterval(-1), realizedPnL: -999),
        // Open trade inside window -> excluded
        Phase4Fixtures.makeTrade(openedAt: Phase4Fixtures.utcDate(2026, 6, 15, 2, 0), realizedPnL: 500, isOpen: true),
        // Asia (00:00-05:59 UTC): win +200
        Phase4Fixtures.makeTrade(openedAt: Phase4Fixtures.utcDate(2026, 6, 10, 3, 30), closedAt: Phase4Fixtures.utcDate(2026, 6, 10, 4, 0), realizedPnL: 200),
        // London (06:00-11:59 UTC): loss -80
        Phase4Fixtures.makeTrade(openedAt: Phase4Fixtures.utcDate(2026, 6, 11, 6, 0), closedAt: Phase4Fixtures.utcDate(2026, 6, 11, 7, 0), realizedPnL: -80),
        // NY (12:00-17:59 UTC): loss -70 (streak=2)
        Phase4Fixtures.makeTrade(openedAt: Phase4Fixtures.utcDate(2026, 6, 12, 12, 0), closedAt: Phase4Fixtures.utcDate(2026, 6, 12, 13, 0), realizedPnL: -70),
        // NY (12:00-17:59 UTC): loss -50 (streak=3 -> maxConsecutiveLosses=3)
        Phase4Fixtures.makeTrade(openedAt: Phase4Fixtures.utcDate(2026, 6, 13, 17, 59), closedAt: Phase4Fixtures.utcDate(2026, 6, 13, 18, 10), realizedPnL: -50),
        // Late UTC (18:00-23:59 UTC): win +300
        Phase4Fixtures.makeTrade(openedAt: Phase4Fixtures.utcDate(2026, 6, 14, 18, 0), closedAt: Phase4Fixtures.utcDate(2026, 6, 14, 19, 0), realizedPnL: 300),
        // Future (1s after now) -> excluded
        Phase4Fixtures.makeTrade(openedAt: now, closedAt: now.addingTimeInterval(1), realizedPnL: 777)
    ]

    var chk1 = JournalChecklistItem.freshDefaults()
    chk1[0].isChecked = true
    chk1[1].isChecked = true
    chk1[2].isChecked = true // 3/5 checked
    var chk2 = JournalChecklistItem.freshDefaults()
    chk2[0].isChecked = true // 1/5 checked -> combined 4/10 = 40%

    let entries: [JournalEntry] = [
        // Stale entry -> excluded
        Phase4Fixtures.makeJournalEntry(createdAt: exactWindowStart.addingTimeInterval(-10), slDisciplineFollowed: false),
        Phase4Fixtures.makeJournalEntry(createdAt: Phase4Fixtures.utcDate(2026, 6, 11, 7, 30), mood: .fomo, checklist: chk1, slDisciplineFollowed: false, outcomePnL: -80),
        Phase4Fixtures.makeJournalEntry(createdAt: Phase4Fixtures.utcDate(2026, 6, 14, 19, 30), mood: .calm, checklist: chk2, slDisciplineFollowed: true, outcomePnL: 300)
    ]

    let summary = WeeklyAIReviewService.aggregate(trades: trades, entries: entries, now: now)
    let sessionNames = summary.sessions.map(\.name)
    let asia = summary.sessions[0]
    let london = summary.sessions[1]
    let ny = summary.sessions[2]
    let late = summary.sessions[3]

    check(
        "P4 WeeklyAIReviewService.aggregate 7-day window, 4 UTC sessions, streaks, SL & checklist metrics",
        summary.totalTrades == 5
            && summary.wins == 2
            && summary.losses == 3
            && abs(summary.winRatePercent - 40.0) < 1e-9
            && abs(summary.netPnL - 300.0) < 1e-9
            && summary.maxConsecutiveLosses == 3
            && summary.slViolationsCount == 1
            && abs(summary.checklistAdherencePercent - 40.0) < 1e-9
            && sessionNames == ["Asia", "London", "NY", "Late UTC"]
            && asia.trades == 1 && asia.wins == 1 && abs(asia.netPnL - 200.0) < 1e-9
            && london.trades == 1 && london.losses == 1 && abs(london.netPnL - (-80.0)) < 1e-9
            && ny.trades == 2 && ny.losses == 2 && abs(ny.netPnL - (-120.0)) < 1e-9
            && late.trades == 1 && late.wins == 1 && abs(late.netPnL - 300.0) < 1e-9,
        "summary=\(summary)"
    )

    // Empty summary has no NaN
    let emptySummary = WeeklyAIReviewService.aggregate(trades: [], entries: [], now: now)
    check(
        "P4 WeeklyAIReviewService.aggregate empty week has 0 metrics & 4 empty sessions (no NaN)",
        emptySummary.totalTrades == 0
            && emptySummary.winRatePercent == 0
            && emptySummary.checklistAdherencePercent == 0
            && emptySummary.sessions.count == 4
            && emptySummary.sessions.allSatisfy { $0.trades == 0 && $0.winRatePercent == 0 && $0.netPnL == 0 }
    )

    // Deterministic FNV-1a fingerprint stability & sensitivity
    let fp1 = WeeklyAIReviewService.fingerprint(summary: summary, entryCount: 2)
    let fp2 = WeeklyAIReviewService.fingerprint(summary: summary, entryCount: 2)
    let fpDiffCount = WeeklyAIReviewService.fingerprint(summary: summary, entryCount: 3)
    let fpEmpty = WeeklyAIReviewService.fingerprint(summary: emptySummary, entryCount: 0)
    let negZeroSummary = WeeklyTradingSummary(
        windowStart: emptySummary.windowStart,
        windowEnd: emptySummary.windowEnd,
        totalTrades: 0,
        wins: 0,
        losses: 0,
        winRatePercent: -0.0,
        netPnL: -0.0,
        maxConsecutiveLosses: 0,
        slViolationsCount: 0,
        checklistAdherencePercent: -0.0,
        sessions: emptySummary.sessions
    )
    let fpNegZero = WeeklyAIReviewService.fingerprint(summary: negZeroSummary, entryCount: 0)
    check(
        "P4 WeeklyAIReviewService.fingerprint deterministic 16-hex, sensitive to changes & -0.0 normalized",
        fp1.count == 16 && fp1 == fp2 && fp1 != fpDiffCount && fp1 != fpEmpty && fpEmpty == fpNegZero,
        "fp1=\(fp1) fpDiff=\(fpDiffCount)"
    )

    // Pre-network guard 1: empty / whitespace API key -> AIError.missingAPIKey with 0 HTTP calls
    let guardTransport = Phase4MockHTTPTransport()
    let guardService = WeeklyAIReviewService(llmClient: LLMClient(transport: guardTransport))
    var missingKeyMatched = false
    do {
        _ = try await guardService.generateReview(trades: trades, entries: entries, provider: .openai, model: "", apiKey: "   ", now: now)
    } catch let err as AIError {
        missingKeyMatched = (err == .missingAPIKey(.openai))
    } catch {}
    check(
        "P4 WeeklyAIReviewService whitespace API key throws missingAPIKey with 0 HTTP calls",
        missingKeyMatched && guardTransport.callCount == 0
    )

    // Pre-network guard 2: empty trades & entries -> AIError.badRequest with 0 HTTP calls
    var emptyWeekMatched = false
    do {
        _ = try await guardService.generateReview(trades: [], entries: [], provider: .gemini, model: "", apiKey: "AIza-test", now: now)
    } catch let err as AIError {
        if case .badRequest = err { emptyWeekMatched = true }
    } catch {}
    check(
        "P4 WeeklyAIReviewService empty trades & entries throws badRequest with 0 HTTP calls",
        emptyWeekMatched && guardTransport.callCount == 0
    )

    // Pre-network guard 3: only stale trades (>7d) and no entries -> AIError.badRequest with 0 HTTP calls
    let staleOnly = [Phase4Fixtures.makeTrade(openedAt: exactWindowStart.addingTimeInterval(-3600), closedAt: exactWindowStart.addingTimeInterval(-60), realizedPnL: 50)]
    var staleOnlyMatched = false
    do {
        _ = try await guardService.generateReview(trades: staleOnly, entries: [], provider: .anthropic, model: "", apiKey: "sk-ant-test", now: now)
    } catch let err as AIError {
        if case .badRequest = err { staleOnlyMatched = true }
    } catch {}
    check(
        "P4 WeeklyAIReviewService stale-only trades throws badRequest with 0 HTTP calls",
        staleOnlyMatched && guardTransport.callCount == 0
    )

    // Happy path 1: OpenAI raw JSON without leak "id", default model fallback, Codable round-trip
    let openAITransport = Phase4MockHTTPTransport()
    let rawReviewJSON = """
    {
      "disciplineScore": 74,
      "executiveSummary": "Strong Late UTC execution offset mid-week NY drawdown.",
      "behavioralInsights": ["Win rate drops sharply when trading in FOMO state."],
      "topLeaks": [
        {"title": "NY Session Over-Aggression", "evidence": "2/2 losses during NY window (-$120)", "severity": "high"}
      ],
      "strengths": ["Strong Late UTC patience (+$300)"],
      "actionItems": ["Require 4/5 checklist items before entering NY session setups."]
    }
    """
    openAITransport.enqueue(json: Phase4Fixtures.openAIEnvelope(content: rawReviewJSON))
    let openAIService = WeeklyAIReviewService(llmClient: LLMClient(transport: openAITransport))
    do {
        let review = try await openAIService.generateReview(
            trades: trades,
            entries: entries,
            provider: .openai,
            model: "   ",
            apiKey: "sk-test-openai-secret",
            now: now
        )
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .secondsSince1970
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .secondsSince1970
        let roundTripped = (try? enc.encode(review)).flatMap { try? dec.decode(WeeklyAIReview.self, from: $0) }
        let bodyString = openAITransport.requests.first?.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        check(
            "P4 WeeklyAIReviewService OpenAI happy path, omitted leak id, default model & Codable round-trip",
            openAITransport.callCount == 1
                && review.provider == .openai
                && review.model == AIProvider.openai.defaultModel
                && review.disciplineScore == 74
                && review.topLeaks.count == 1
                && review.topLeaks[0].id == "NY Session Over-Aggression"
                && review.dataFingerprint == fp1
                && bodyString.contains("UTC_SESSIONS:")
                && bodyString.contains("MOOD_BREAKDOWN:")
                && roundTripped == review,
            "model=\(review.model) score=\(review.disciplineScore)"
        )
    } catch {
        check("P4 WeeklyAIReviewService OpenAI happy path", false, "unexpected error: \(error)")
    }

    // Happy path 2: Gemini markdown-fenced snake_case JSON + upper score clamping (>100 -> 100)
    let geminiTransport = Phase4MockHTTPTransport()
    let fencedReview = """
    Here is your weekly review:
    ```json
    {
      "discipline_score": 142,
      "executive_summary": "Disciplined execution all week.",
      "behavioral_insights": ["Consistent checklist habits."],
      "top_leaks": [],
      "strengths": ["Zero tilt trades"],
      "action_items": ["Maintain 1% risk cap"]
    }
    ```
    """
    geminiTransport.enqueue(json: Phase4Fixtures.geminiEnvelope(content: fencedReview))
    let geminiService = WeeklyAIReviewService(llmClient: LLMClient(transport: geminiTransport))
    do {
        let review = try await geminiService.generateReview(
            trades: trades,
            entries: entries,
            provider: .gemini,
            model: "gemini-2.5-flash",
            apiKey: "AIza-test-secret",
            now: now
        )
        check(
            "P4 WeeklyAIReviewService Gemini markdown-fenced snake_case & score clamp to 100",
            review.disciplineScore == 100
                && review.executiveSummary == "Disciplined execution all week."
                && review.behavioralInsights == ["Consistent checklist habits."]
                && review.actionItems == ["Maintain 1% risk cap"]
        )
    } catch {
        check("P4 WeeklyAIReviewService Gemini fenced JSON", false, "unexpected error: \(error)")
    }

    // Happy path 3: Anthropic negative score clamped to 0
    let anthropicTransport = Phase4MockHTTPTransport()
    let negativeScoreJSON = """
    {"disciplineScore": -15, "executiveSummary": "Severe SL violations detected.", "topLeaks": []}
    """
    anthropicTransport.enqueue(json: Phase4Fixtures.anthropicEnvelope(content: negativeScoreJSON))
    let anthropicService = WeeklyAIReviewService(llmClient: LLMClient(transport: anthropicTransport))
    do {
        let review = try await anthropicService.generateReview(
            trades: trades,
            entries: entries,
            provider: .anthropic,
            model: "claude-sonnet-4-5",
            apiKey: "sk-ant-test-secret",
            now: now
        )
        check("P4 WeeklyAIReviewService Anthropic negative score clamped to 0", review.disciplineScore == 0)
    } catch {
        check("P4 WeeklyAIReviewService Anthropic negative score", false, "unexpected error: \(error)")
    }

    // Negative paths: non-JSON prose, missing required fields, and HTTP 401 redaction
    let errTransport = Phase4MockHTTPTransport()
    errTransport.enqueue(json: Phase4Fixtures.openAIEnvelope(content: "Sorry, I cannot provide JSON right now."))
    errTransport.enqueue(json: Phase4Fixtures.openAIEnvelope(content: #"{"disciplineScore": 80, "executiveSummary": "   "}"#))
    errTransport.enqueue(json: #"{"error":{"message":"Invalid key sk-secret-999"}}"#, statusCode: 401)
    let errService = WeeklyAIReviewService(llmClient: LLMClient(transport: errTransport))

    var nonJSONDecodedError = false
    do {
        _ = try await errService.generateReview(trades: trades, entries: entries, provider: .openai, model: "gpt-4.1-mini", apiKey: "sk-secret-999", now: now)
    } catch let err as AIError {
        if case .decoding = err { nonJSONDecodedError = true }
    } catch {}

    var emptySummaryError = false
    do {
        _ = try await errService.generateReview(trades: trades, entries: entries, provider: .openai, model: "gpt-4.1-mini", apiKey: "sk-secret-999", now: now)
    } catch let err as AIError {
        if case .decoding = err { emptySummaryError = true }
    } catch {}

    var authErrorRedacted = false
    do {
        _ = try await errService.generateReview(trades: trades, entries: entries, provider: .openai, model: "gpt-4.1-mini", apiKey: "sk-secret-999", now: now)
    } catch let err as AIError {
        if case .unauthorized(let msg) = err {
            authErrorRedacted = !msg.contains("sk-secret-999")
        }
    } catch {}

    check(
        "P4 WeeklyAIReviewService rejects non-JSON, empty summary & redacts HTTP 401 secret",
        nonJSONDecodedError && emptySummaryError && authErrorRedacted
    )

    // Regression 3: huge finite floating-point disciplineScore (camelCase & snake_case) clamps cleanly to 0...100 without trapping
    let overflowTransport = Phase4MockHTTPTransport()
    let overflowPayloads: [(String, Int)] = [
        (#"{"disciplineScore": 1e30, "executiveSummary": "Huge positive camelCase."}"#, 100),
        (#"{"disciplineScore": -1e30, "executiveSummary": "Huge negative camelCase."}"#, 0),
        (#"{"disciplineScore": 999999999999999999999, "executiveSummary": "21-digit camelCase."}"#, 100),
        (#"{"discipline_score": 1e30, "executive_summary": "Huge positive snake_case."}"#, 100),
        (#"{"discipline_score": -1e30, "executive_summary": "Huge negative snake_case."}"#, 0),
        (#"{"discipline_score": 999999999999999999999, "executive_summary": "21-digit snake_case."}"#, 100)
    ]
    for (payload, _) in overflowPayloads {
        overflowTransport.enqueue(json: Phase4Fixtures.openAIEnvelope(content: payload))
    }
    let overflowService = WeeklyAIReviewService(llmClient: LLMClient(transport: overflowTransport))
    var overflowScores: [Int] = []
    var overflowAllSucceeded = true
    for (_, expected) in overflowPayloads {
        do {
            let rev = try await overflowService.generateReview(
                trades: trades,
                entries: entries,
                provider: .openai,
                model: "gpt-4.1-mini",
                apiKey: "sk-overflow-test",
                now: now
            )
            overflowScores.append(rev.disciplineScore)
            if rev.disciplineScore != expected { overflowAllSucceeded = false }
        } catch {
            overflowAllSucceeded = false
        }
    }
    check(
        "P4 WeeklyAIReviewService clamps out-of-range finite Double disciplineScore (1e30/-1e30/21-digit) without trapping",
        overflowAllSucceeded && overflowScores == overflowPayloads.map(\.1),
        "scores=\(overflowScores)"
    )

    // Regression 4: lenient/lossy topLeaks decoding preserves valid leaks alongside blank-title or malformed items
    let partialLeakTransport = Phase4MockHTTPTransport()
    let partialLeakCamelJSON = """
    {
      "disciplineScore": 68,
      "executiveSummary": "Mixed leak array test.",
      "topLeaks": [
        {"title": "Valid Overtrading Leak", "evidence": "4 entries in 30m", "severity": "high"},
        {"title": "   ", "evidence": "Blank title should be filtered", "severity": "low"},
        {"evidence": "Missing title object"},
        {"title": 12345, "evidence": "Wrong type title"},
        null,
        "unexpected string element",
        {"title": "Second Valid Leak", "evidence": "Moved SL wider twice", "severity": ""}
      ]
    }
    """
    let partialLeakSnakeJSON = """
    {
      "discipline_score": 71,
      "executive_summary": "Snake case mixed leak array test.",
      "top_leaks": [
        {"title": "", "evidence": "Empty title", "severity": "low"},
        {"title": "Valid Snake Leak", "evidence": "Revenge entry", "severity": "medium"}
      ]
    }
    """
    partialLeakTransport.enqueue(json: Phase4Fixtures.openAIEnvelope(content: partialLeakCamelJSON))
    partialLeakTransport.enqueue(json: Phase4Fixtures.geminiEnvelope(content: partialLeakSnakeJSON))
    let partialLeakService = WeeklyAIReviewService(llmClient: LLMClient(transport: partialLeakTransport))
    var partialLeakOK = false
    do {
        let revCamel = try await partialLeakService.generateReview(
            trades: trades,
            entries: entries,
            provider: .openai,
            model: "gpt-4.1-mini",
            apiKey: "sk-leak-test",
            now: now
        )
        let revSnake = try await partialLeakService.generateReview(
            trades: trades,
            entries: entries,
            provider: .gemini,
            model: "gemini-2.5-flash",
            apiKey: "AIza-leak-test",
            now: now
        )
        partialLeakOK = revCamel.topLeaks.count == 2
            && revCamel.topLeaks[0].title == "Valid Overtrading Leak"
            && revCamel.topLeaks[0].severity == "high"
            && revCamel.topLeaks[1].title == "Second Valid Leak"
            && revCamel.topLeaks[1].severity == "medium"
            && revSnake.topLeaks.count == 1
            && revSnake.topLeaks[0].title == "Valid Snake Leak"
    } catch {
        partialLeakOK = false
    }
    check(
        "P4 WeeklyAIReviewService topLeaks lossy decoding preserves valid leaks alongside blank/malformed items",
        partialLeakOK
    )

    // Regression 5: fingerprint clamps near-zero values (-0.00001 vs +0.00001, -0.000049 vs +0.000049) cleanly without "-0.0000" artifact
    func makeSummaryWithPnL(_ pnl: Double) -> WeeklyTradingSummary {
        WeeklyTradingSummary(
            windowStart: emptySummary.windowStart,
            windowEnd: emptySummary.windowEnd,
            totalTrades: 1,
            wins: 0,
            losses: 0,
            winRatePercent: pnl,
            netPnL: pnl,
            maxConsecutiveLosses: 0,
            slViolationsCount: 0,
            checklistAdherencePercent: pnl,
            sessions: [
                SessionStat(name: "Asia", trades: 1, wins: 0, losses: 0, winRatePercent: pnl, netPnL: pnl),
                SessionStat(name: "London", trades: 0, wins: 0, losses: 0, winRatePercent: 0, netPnL: 0),
                SessionStat(name: "NY", trades: 0, wins: 0, losses: 0, winRatePercent: 0, netPnL: 0),
                SessionStat(name: "Late UTC", trades: 0, wins: 0, losses: 0, winRatePercent: 0, netPnL: 0)
            ]
        )
    }
    let fpNegTiny = WeeklyAIReviewService.fingerprint(summary: makeSummaryWithPnL(-0.00001), entryCount: 1)
    let fpPosTiny = WeeklyAIReviewService.fingerprint(summary: makeSummaryWithPnL(0.00001), entryCount: 1)
    let fpZeroVal = WeeklyAIReviewService.fingerprint(summary: makeSummaryWithPnL(0.0), entryCount: 1)
    let fpNegBoundary = WeeklyAIReviewService.fingerprint(summary: makeSummaryWithPnL(-0.000049), entryCount: 1)
    let fpPosBoundary = WeeklyAIReviewService.fingerprint(summary: makeSummaryWithPnL(0.000049), entryCount: 1)
    let fpNegTenth = WeeklyAIReviewService.fingerprint(summary: makeSummaryWithPnL(-0.0001), entryCount: 1)
    let fpPosTenth = WeeklyAIReviewService.fingerprint(summary: makeSummaryWithPnL(0.0001), entryCount: 1)
    check(
        "P4 WeeklyAIReviewService.fingerprint normalizes -0.00001/+0.00001 identically without -0.0000 artifact",
        fpNegTiny == fpPosTiny
            && fpNegTiny == fpZeroVal
            && fpNegBoundary == fpPosBoundary
            && fpNegBoundary == fpZeroVal
            && fpNegTenth != fpPosTenth,
        "negTiny=\(fpNegTiny) posTiny=\(fpPosTiny) zero=\(fpZeroVal)"
    )
}

// MARK: - 4. PsychologyStore Tests

@MainActor
private func runPsychologyStoreTests() async {
    let suiteName = "ApexSignals.Phase4.PsychologyStore.\(UUID().uuidString)"
    let ud = UserDefaults(suiteName: suiteName)!
    ud.removePersistentDomain(forName: suiteName)
    defer { ud.removePersistentDomain(forName: suiteName) }

    let now = Phase4Fixtures.utcDate(2026, 6, 15, 16, 0, 0)
    let cal = Phase4Fixtures.utcCalendar

    let transport = Phase4MockHTTPTransport()
    let reviewBody1 = """
    {"disciplineScore": 82, "executiveSummary": "First cached review.", "behavioralInsights": ["Insight A"], "topLeaks": [], "strengths": ["Calm"], "actionItems": ["Keep journaling"]}
    """
    let reviewBody2 = """
    {"disciplineScore": 88, "executiveSummary": "Refreshed after new entry.", "behavioralInsights": ["Insight B"], "topLeaks": [], "strengths": ["Patient"], "actionItems": ["Stay selective"]}
    """
    let reviewBody3 = """
    {"disciplineScore": 91, "executiveSummary": "Force-refreshed review.", "behavioralInsights": ["Insight C"], "topLeaks": [], "strengths": ["Disciplined"], "actionItems": ["Scale slowly"]}
    """
    transport.enqueue(json: Phase4Fixtures.openAIEnvelope(content: reviewBody1))
    transport.enqueue(json: Phase4Fixtures.openAIEnvelope(content: reviewBody2))
    transport.enqueue(json: Phase4Fixtures.openAIEnvelope(content: reviewBody3))

    let settings = AppSettings(defaults: ud)
    settings.aiProvider = .openai
    let secrets = InMemorySecretStore()
    secrets.set("sk-store-test-key", for: AIProvider.openai.keychainAccount)

    let store = PsychologyStore(
        settings: settings,
        secretStore: secrets,
        reviewService: WeeklyAIReviewService(llmClient: LLMClient(transport: transport)),
        defaults: ud
    )

    // Config persistence via UserDefaults
    store.config.dailyLossLimitPercent = 4.5
    store.config.dailyLossLimitUSD = 400.0
    store.config.cooldownMinutes = 90
    store.config.warnOnStopLossWidenOrRemove = true

    let reloadedConfigStore = PsychologyStore(settings: settings, secretStore: secrets, defaults: ud)
    check(
        "P4 PsychologyStore persists DisciplineConfig across reload",
        reloadedConfigStore.config == store.config
            && reloadedConfigStore.config.dailyLossLimitPercent == 4.5
            && reloadedConfigStore.config.cooldownMinutes == 90
    )

    // validateStopLossChange respects warnOnStopLossWidenOrRemove flag
    let warnOn = store.validateStopLossChange(side: .long, entry: 100, currentSL: 95, proposedSL: 90)
    store.config.warnOnStopLossWidenOrRemove = false
    let warnOff = store.validateStopLossChange(side: .long, entry: 100, currentSL: 95, proposedSL: 90)
    store.config.warnOnStopLossWidenOrRemove = true
    check(
        "P4 PsychologyStore.validateStopLossChange honors config toggle",
        warnOn != nil && warnOff == nil
    )

    // refreshDiscipline from PaperPosition array
    let losingPos = Phase4Fixtures.makePaperPosition(
        openedAt: Phase4Fixtures.utcDate(2026, 6, 15, 12, 0),
        closedAt: Phase4Fixtures.utcDate(2026, 6, 15, 13, 0),
        realizedPnL: -500.0,
        status: .stoppedOut
    )
    let snap = store.refreshDiscipline(positions: [losingPos], accountEquity: 10_000, now: now, calendar: cal)
    check(
        "P4 PsychologyStore.refreshDiscipline(positions:) locks on breach",
        snap.status.isLocked && store.disciplineSnapshot == snap
    )

    // Journal CRUD + syncOutcome
    var openPos = Phase4Fixtures.makePaperPosition(
        openedAt: Phase4Fixtures.utcDate(2026, 6, 15, 14, 0),
        closedAt: nil,
        realizedPnL: 0,
        riskUSD: 100,
        status: .open
    )
    var linkedEntry = JournalEntry(from: openPos, mood: .calm, preTradeThesis: "Breakout retest", now: Phase4Fixtures.utcDate(2026, 6, 15, 14, 5))
    store.saveEntry(linkedEntry)
    linkedEntry.lessonLearned = "Updated lesson"
    store.saveEntry(linkedEntry) // upsert in place

    // Close position and sync outcome
    openPos.status = .tp2Hit
    openPos.closedAt = Phase4Fixtures.utcDate(2026, 6, 15, 15, 0)
    openPos.realizedPnL = 220.0
    openPos.remainingFraction = 0.0
    store.syncOutcome(for: openPos, now: Phase4Fixtures.utcDate(2026, 6, 15, 15, 1))

    let synced = store.entry(forPositionID: openPos.id)
    let unlinkedEntry = Phase4Fixtures.makeJournalEntry(createdAt: Phase4Fixtures.utcDate(2026, 6, 15, 15, 30), symbol: "BTCUSDT", mood: .fomo)
    store.saveEntry(unlinkedEntry)
    let countBeforeDelete = store.entries.count
    store.deleteEntry(id: unlinkedEntry.id)
    check(
        "P4 PsychologyStore Journal CRUD, upsert dedup, syncOutcome & delete",
        synced?.lessonLearned == "Updated lesson"
            && synced?.outcomePnL == 220.0
            && abs((synced?.outcomeR ?? 0) - 2.2) < 1e-9
            && countBeforeDelete == 2
            && store.entries.count == 1
            && store.moodBreakdown.count == 1
    )

    // Async Weekly AI Review cache hit, invalidation, forceRefresh, reload & missing-key handling
    let trades = [
        Phase4Fixtures.makeTrade(openedAt: Phase4Fixtures.utcDate(2026, 6, 14, 14, 0), closedAt: Phase4Fixtures.utcDate(2026, 6, 14, 15, 0), realizedPnL: 180)
    ]

    let reviewStore = PsychologyStore(
        settings: settings,
        secretStore: secrets,
        reviewService: WeeklyAIReviewService(llmClient: LLMClient(transport: transport)),
        defaults: ud
    )

    let first = await reviewStore.generateWeeklyReview(trades: trades, now: now, forceRefresh: false)
    let callsAfterFirst = transport.callCount
    let validAfterFirst = reviewStore.hasValidCachedReview(trades: trades, now: now)

    // Cache hit with forceRefresh: false must make 0 additional HTTP calls
    let second = await reviewStore.generateWeeklyReview(trades: trades, now: now, forceRefresh: false)
    let callsAfterCacheHit = transport.callCount

    // Reloading a brand-new PsychologyStore on the same defaults restores cachedReview and hits cache
    let reloadedStore = PsychologyStore(
        settings: settings,
        secretStore: InMemorySecretStore(),
        reviewService: WeeklyAIReviewService(llmClient: LLMClient(transport: transport)),
        defaults: ud
    )
    let reloadedHasCache = reloadedStore.cachedReview?.id == first?.id
        && reloadedStore.hasValidCachedReview(trades: trades, now: now)

    // Adding a new journal entry changes fingerprint -> cache invalidated -> new HTTP call
    reviewStore.saveEntry(Phase4Fixtures.makeJournalEntry(createdAt: Phase4Fixtures.utcDate(2026, 6, 15, 12, 0), symbol: "ETHUSDT", mood: .patient))
    let validAfterNewEntry = reviewStore.hasValidCachedReview(trades: trades, now: now)
    let third = await reviewStore.generateWeeklyReview(trades: trades, now: now, forceRefresh: false)
    let callsAfterInvalidation = transport.callCount

    // forceRefresh: true bypasses cache even when fingerprint is valid
    let fourth = await reviewStore.generateWeeklyReview(trades: trades, now: now, forceRefresh: true)
    let callsAfterForce = transport.callCount
    let notGeneratingAfter = !reviewStore.isGeneratingReview && reviewStore.reviewError == nil

    check(
        "P4 PsychologyStore WeeklyAIReview caching, UserDefaults restore, invalidation & forceRefresh",
        first?.disciplineScore == 82
            && callsAfterFirst == 1
            && validAfterFirst
            && second?.id == first?.id
            && callsAfterCacheHit == 1
            && reloadedHasCache
            && !validAfterNewEntry
            && third?.disciplineScore == 88
            && callsAfterInvalidation == 2
            && fourth?.disciplineScore == 91
            && callsAfterForce == 3
            && notGeneratingAfter,
        "calls=(\(callsAfterFirst),\(callsAfterCacheHit),\(callsAfterInvalidation),\(callsAfterForce))"
    )

    // Missing key surfaces reviewError cleanly with 0 HTTP calls & resets isGeneratingReview
    let noKeyTransport = Phase4MockHTTPTransport()
    settings.aiProvider = .anthropic
    let noKeyStore = PsychologyStore(
        settings: settings,
        secretStore: InMemorySecretStore(),
        reviewService: WeeklyAIReviewService(llmClient: LLMClient(transport: noKeyTransport)),
        defaults: ud
    )
    noKeyStore.clearCachedReview()
    let failedReview = await noKeyStore.generateWeeklyReview(trades: trades, now: now, forceRefresh: true)
    let errStateOK = failedReview == nil
        && noKeyStore.reviewError != nil
        && !noKeyStore.isGeneratingReview
        && noKeyTransport.callCount == 0
    check("P4 PsychologyStore missing API key sets reviewError, resets loading & makes 0 HTTP calls", errStateOK)

    // Regression 6: validateStopLossChange returns nil when Discipline Guard is globally disabled (config.isEnabled == false)
    store.config.isEnabled = false
    store.config.warnOnStopLossWidenOrRemove = true
    let disabledWiden = store.validateStopLossChange(side: .long, entry: 100, currentSL: 95, proposedSL: 90)
    let disabledRemove = store.validateStopLossChange(side: .long, entry: 100, currentSL: 95, proposedSL: nil)
    let disabledShortWiden = store.validateStopLossChange(side: .short, entry: 100, currentSL: 105, proposedSL: 110)
    store.config.isEnabled = true
    let reenabledWiden = store.validateStopLossChange(side: .long, entry: 100, currentSL: 95, proposedSL: 90)
    let reenabledRemove = store.validateStopLossChange(side: .long, entry: 100, currentSL: 95, proposedSL: nil)
    check(
        "P4 PsychologyStore.validateStopLossChange returns nil when config.isEnabled == false (widen & remove)",
        disabledWiden == nil
            && disabledRemove == nil
            && disabledShortWiden == nil
            && reenabledWiden != nil
            && reenabledRemove != nil
    )

    // Regression 7: lastReviewWasCacheHit lifecycle (fresh -> cache hit -> forceRefresh -> error -> clearCachedReview)
    let hitSuiteName = "ApexSignals.Phase4.CacheHit.\(UUID().uuidString)"
    let hitUD = UserDefaults(suiteName: hitSuiteName)!
    hitUD.removePersistentDomain(forName: hitSuiteName)
    defer { hitUD.removePersistentDomain(forName: hitSuiteName) }

    let hitSettings = AppSettings(defaults: hitUD)
    hitSettings.aiProvider = .openai
    let hitSecrets = InMemorySecretStore()
    hitSecrets.set("sk-hit-test-key", for: AIProvider.openai.keychainAccount)
    let hitTransport = Phase4MockHTTPTransport()
    hitTransport.enqueue(json: Phase4Fixtures.openAIEnvelope(content: reviewBody1))
    hitTransport.enqueue(json: Phase4Fixtures.openAIEnvelope(content: reviewBody2))
    hitTransport.enqueue(json: #"{"error":{"message":"Upstream failure"}}"#, statusCode: 500)

    let hitStore = PsychologyStore(
        settings: hitSettings,
        secretStore: hitSecrets,
        reviewService: WeeklyAIReviewService(llmClient: LLMClient(transport: hitTransport)),
        defaults: hitUD
    )
    let hitInitialFalse = !hitStore.lastReviewWasCacheHit
    _ = await hitStore.generateWeeklyReview(trades: trades, now: now, forceRefresh: false)
    let hitAfterFreshFalse = !hitStore.lastReviewWasCacheHit && hitTransport.callCount == 1
    _ = await hitStore.generateWeeklyReview(trades: trades, now: now, forceRefresh: false)
    let hitAfterCacheTrue = hitStore.lastReviewWasCacheHit && hitTransport.callCount == 1
    _ = await hitStore.generateWeeklyReview(trades: trades, now: now, forceRefresh: true)
    let hitAfterForceFalse = !hitStore.lastReviewWasCacheHit && hitTransport.callCount == 2
    // Trigger another cache hit, then force an HTTP 500 error -> lastReviewWasCacheHit must reset to false
    _ = await hitStore.generateWeeklyReview(trades: trades, now: now, forceRefresh: false)
    let hitBeforeErrorTrue = hitStore.lastReviewWasCacheHit && hitTransport.callCount == 2
    let errResult = await hitStore.generateWeeklyReview(trades: trades, now: now, forceRefresh: true)
    let hitAfterErrorFalse = errResult == nil && !hitStore.lastReviewWasCacheHit && hitStore.reviewError != nil && hitTransport.callCount == 3
    // Trigger another cache hit, then clearCachedReview -> lastReviewWasCacheHit must reset to false
    _ = await hitStore.generateWeeklyReview(trades: trades, now: now, forceRefresh: false)
    let hitBeforeClearTrue = hitStore.lastReviewWasCacheHit
    hitStore.clearCachedReview()
    let hitAfterClearFalse = !hitStore.lastReviewWasCacheHit && hitStore.cachedReview == nil
    check(
        "P4 PsychologyStore.lastReviewWasCacheHit tracks fresh, cache hit, forceRefresh, error & clear",
        hitInitialFalse
            && hitAfterFreshFalse
            && hitAfterCacheTrue
            && hitAfterForceFalse
            && hitBeforeErrorTrue
            && hitAfterErrorFalse
            && hitBeforeClearTrue
            && hitAfterClearFalse
    )

    // Regression 8: clearCachedReview() mid-flight race prevents stale resurrection, stale error & stuck loading
    let raceSuiteName = "ApexSignals.Phase4.ClearRace.\(UUID().uuidString)"
    let raceUD = UserDefaults(suiteName: raceSuiteName)!
    raceUD.removePersistentDomain(forName: raceSuiteName)
    defer { raceUD.removePersistentDomain(forName: raceSuiteName) }

    let raceSettings = AppSettings(defaults: raceUD)
    raceSettings.aiProvider = .openai
    let raceSecrets = InMemorySecretStore()
    raceSecrets.set("sk-race-key", for: AIProvider.openai.keychainAccount)
    let gatedClear = Phase4GatedHTTPTransport()
    let raceStore = PsychologyStore(
        settings: raceSettings,
        secretStore: raceSecrets,
        reviewService: WeeklyAIReviewService(llmClient: LLMClient(transport: gatedClear)),
        defaults: raceUD
    )

    let req1Task = Task { @MainActor in
        await raceStore.generateWeeklyReview(trades: trades, now: now, forceRefresh: true)
    }
    await gatedClear.waitUntilEntered(callIndex: 0)
    let generatingBeforeClear = raceStore.isGeneratingReview

    // Clear while req1 is suspended in flight
    raceStore.clearCachedReview()
    let clearedImmediately = !raceStore.isGeneratingReview
        && !raceStore.lastReviewWasCacheHit
        && raceStore.cachedReview == nil
        && raceStore.reviewError == nil
        && raceUD.data(forKey: "psychology.cachedWeeklyReview") == nil

    // Immediately launch req2 while req1 is still suspended — must NOT be blocked
    let req2Task = Task { @MainActor in
        await raceStore.generateWeeklyReview(trades: trades, now: now, forceRefresh: true)
    }
    await gatedClear.waitUntilEntered(callIndex: 1)
    let req2Started = raceStore.isGeneratingReview && gatedClear.callCount == 2

    // Resolve earlier cleared req1 with HTTP 200 — must NOT resurrect cache or clear req2's isGeneratingReview
    let staleReviewJSON = #"{"disciplineScore": 41, "executiveSummary": "Stale cleared review."}"#
    gatedClear.release(
        callIndex: 0,
        result: .success((Data(Phase4Fixtures.openAIEnvelope(content: staleReviewJSON).utf8), 200))
    )
    let req1Result = await req1Task.value
    let noResurrectionWhileReq2Active = req1Result == nil
        && raceStore.cachedReview == nil
        && raceStore.isGeneratingReview
        && raceUD.data(forKey: "psychology.cachedWeeklyReview") == nil

    // Resolve req2 with HTTP 200 — must succeed cleanly
    let freshReviewJSON = #"{"disciplineScore": 94, "executiveSummary": "Fresh review after clear."}"#
    gatedClear.release(
        callIndex: 1,
        result: .success((Data(Phase4Fixtures.openAIEnvelope(content: freshReviewJSON).utf8), 200))
    )
    let req2Result = await req2Task.value
    let req2Succeeded = req2Result?.disciplineScore == 94
        && raceStore.cachedReview?.disciplineScore == 94
        && !raceStore.isGeneratingReview
        && !raceStore.lastReviewWasCacheHit
        && raceStore.reviewError == nil
        && raceUD.data(forKey: "psychology.cachedWeeklyReview") != nil

    // Also verify clearCachedReview() suppresses stale error from an earlier cleared failing request
    let req3Task = Task { @MainActor in
        await raceStore.generateWeeklyReview(trades: trades, now: now, forceRefresh: true)
    }
    await gatedClear.waitUntilEntered(callIndex: 2)
    raceStore.clearCachedReview()
    gatedClear.release(callIndex: 2, result: .failure(AIError.network("Stale network failure")))
    let req3Result = await req3Task.value
    let staleErrorSuppressed = req3Result == nil
        && raceStore.reviewError == nil
        && raceStore.cachedReview == nil
        && !raceStore.isGeneratingReview
        && !raceStore.lastReviewWasCacheHit
        && raceUD.data(forKey: "psychology.cachedWeeklyReview") == nil

    check(
        "P4 PsychologyStore clearCachedReview() mid-flight blocks stale resurrection/error & unblocks immediate retry",
        generatingBeforeClear
            && clearedImmediately
            && req2Started
            && noResurrectionWhileReq2Active
            && req2Succeeded
            && staleErrorSuppressed
    )

    // Regression 9: Cancellation safety — URLError(.cancelled) AND post-await HTTP 200 cancellation race
    let cancelSuiteName = "ApexSignals.Phase4.Cancel.\(UUID().uuidString)"
    let cancelUD = UserDefaults(suiteName: cancelSuiteName)!
    cancelUD.removePersistentDomain(forName: cancelSuiteName)
    defer { cancelUD.removePersistentDomain(forName: cancelSuiteName) }

    let cancelSettings = AppSettings(defaults: cancelUD)
    cancelSettings.aiProvider = .openai
    let cancelSecrets = InMemorySecretStore()
    cancelSecrets.set("sk-cancel-key", for: AIProvider.openai.keychainAccount)
    let gatedCancel = Phase4GatedHTTPTransport()
    let cancelStore = PsychologyStore(
        settings: cancelSettings,
        secretStore: cancelSecrets,
        reviewService: WeeklyAIReviewService(llmClient: LLMClient(transport: gatedCancel)),
        defaults: cancelUD
    )

    // Case 9a: Task cancelled while transport throws URLError(.cancelled) (wrapped by LLMClient as AIError.network)
    let urlCancelTask = Task { @MainActor in
        await cancelStore.generateWeeklyReview(trades: trades, now: now, forceRefresh: true)
    }
    await gatedCancel.waitUntilEntered(callIndex: 0)
    urlCancelTask.cancel()
    gatedCancel.release(callIndex: 0, result: .failure(URLError(.cancelled)))
    let urlCancelResult = await urlCancelTask.value
    let urlCancelClean = urlCancelResult == nil
        && cancelStore.reviewError == nil
        && cancelStore.cachedReview == nil
        && !cancelStore.isGeneratingReview
        && !cancelStore.lastReviewWasCacheHit
        && cancelUD.data(forKey: "psychology.cachedWeeklyReview") == nil

    // Case 9b: Task cancelled right before transport returns HTTP 200 (post-await cancellation race)
    let raceCancelTask = Task { @MainActor in
        await cancelStore.generateWeeklyReview(trades: trades, now: now, forceRefresh: true)
    }
    await gatedCancel.waitUntilEntered(callIndex: 1)
    raceCancelTask.cancel()
    gatedCancel.release(
        callIndex: 1,
        result: .success((Data(Phase4Fixtures.openAIEnvelope(content: reviewBody1).utf8), 200))
    )
    let raceCancelResult = await raceCancelTask.value
    let raceCancelClean = raceCancelResult == nil
        && cancelStore.reviewError == nil
        && cancelStore.cachedReview == nil
        && !cancelStore.isGeneratingReview
        && !cancelStore.lastReviewWasCacheHit
        && cancelUD.data(forKey: "psychology.cachedWeeklyReview") == nil

    check(
        "P4 PsychologyStore cancellation safety suppresses URLError(.cancelled) & post-await HTTP 200 race",
        urlCancelClean && raceCancelClean
    )

    // Regression 10: syncOutcome(for:now:) safely ignores non-finite realizedPnL and non-finite rMultiple
    let originalUpdatedAt = Phase4Fixtures.utcDate(2026, 6, 15, 15, 1)
    var nanPnLPos = openPos
    nanPnLPos.realizedPnL = .nan
    store.syncOutcome(for: nanPnLPos, now: Phase4Fixtures.utcDate(2026, 6, 15, 16, 10))
    var infPnLPos = openPos
    infPnLPos.realizedPnL = .infinity
    store.syncOutcome(for: infPnLPos, now: Phase4Fixtures.utcDate(2026, 6, 15, 16, 11))
    // Finite realizedPnL with tiny riskUSD overflows rMultiple to .infinity
    let infRPos = Phase4Fixtures.makePaperPosition(
        id: openPos.id,
        openedAt: openPos.openedAt,
        closedAt: openPos.closedAt,
        realizedPnL: Double.greatestFiniteMagnitude,
        riskUSD: 0.5,
        status: .tp2Hit
    )
    store.syncOutcome(for: infRPos, now: Phase4Fixtures.utcDate(2026, 6, 15, 16, 12))
    let afterNonFiniteSync = store.entry(forPositionID: openPos.id)
    check(
        "P4 PsychologyStore.syncOutcome ignores non-finite realizedPnL & rMultiple without mutating entry",
        !infRPos.rMultiple.isFinite
            && afterNonFiniteSync?.outcomePnL == 220.0
            && abs((afterNonFiniteSync?.outcomeR ?? 0) - 2.2) < 1e-9
            && afterNonFiniteSync?.updatedAt == originalUpdatedAt
    )

    // Regression 11: saveEntry, deleteEntry, and syncOutcome reset lastReviewWasCacheHit after a cache hit
    let mutSuiteName = "ApexSignals.Phase4.CacheMutation.\(UUID().uuidString)"
    let mutUD = UserDefaults(suiteName: mutSuiteName)!
    mutUD.removePersistentDomain(forName: mutSuiteName)
    defer { mutUD.removePersistentDomain(forName: mutSuiteName) }

    let mutSettings = AppSettings(defaults: mutUD)
    mutSettings.aiProvider = .openai
    let mutSecrets = InMemorySecretStore()
    mutSecrets.set("sk-mut-key", for: AIProvider.openai.keychainAccount)
    let mutTransport = Phase4MockHTTPTransport()
    mutTransport.enqueue(json: Phase4Fixtures.openAIEnvelope(content: reviewBody1))
    mutTransport.enqueue(json: Phase4Fixtures.openAIEnvelope(content: reviewBody2))
    mutTransport.enqueue(json: Phase4Fixtures.openAIEnvelope(content: reviewBody3))
    mutTransport.enqueue(json: Phase4Fixtures.openAIEnvelope(content: reviewBody1))

    let mutStore = PsychologyStore(
        settings: mutSettings,
        secretStore: mutSecrets,
        reviewService: WeeklyAIReviewService(llmClient: LLMClient(transport: mutTransport)),
        defaults: mutUD
    )

    // 11a. Generate -> cache hit -> saveEntry resets lastReviewWasCacheHit & invalidates cache
    _ = await mutStore.generateWeeklyReview(trades: trades, now: now, forceRefresh: false)
    _ = await mutStore.generateWeeklyReview(trades: trades, now: now, forceRefresh: false)
    let hitBeforeSave = mutStore.lastReviewWasCacheHit && mutStore.hasValidCachedReview(trades: trades, now: now)
    let addedEntry = Phase4Fixtures.makeJournalEntry(
        createdAt: Phase4Fixtures.utcDate(2026, 6, 15, 11, 0),
        symbol: "SOLUSDT",
        mood: .calm
    )
    mutStore.saveEntry(addedEntry)
    let clearedAfterSave = !mutStore.lastReviewWasCacheHit && !mutStore.hasValidCachedReview(trades: trades, now: now)

    // 11b. Re-generate -> cache hit -> deleteEntry(unknown) no-op -> deleteEntry(existing) resets lastReviewWasCacheHit & invalidates cache
    _ = await mutStore.generateWeeklyReview(trades: trades, now: now, forceRefresh: false)
    _ = await mutStore.generateWeeklyReview(trades: trades, now: now, forceRefresh: false)
    let hitBeforeDelete = mutStore.lastReviewWasCacheHit && mutStore.hasValidCachedReview(trades: trades, now: now)
    mutStore.deleteEntry(id: UUID())
    let unknownDeleteNoOp = mutStore.lastReviewWasCacheHit
    mutStore.deleteEntry(id: addedEntry.id)
    let clearedAfterDelete = !mutStore.lastReviewWasCacheHit && !mutStore.hasValidCachedReview(trades: trades, now: now)

    // 11c. Linked open entry -> generate -> cache hit -> syncOutcome on closed position resets lastReviewWasCacheHit
    var linkedPos = Phase4Fixtures.makePaperPosition(
        openedAt: Phase4Fixtures.utcDate(2026, 6, 15, 12, 0),
        closedAt: nil,
        realizedPnL: 0,
        riskUSD: 100,
        status: .open
    )
    let linkedJournal = JournalEntry(from: linkedPos, mood: .patient, preTradeThesis: "Sync test", now: Phase4Fixtures.utcDate(2026, 6, 15, 12, 5))
    mutStore.saveEntry(linkedJournal)
    _ = await mutStore.generateWeeklyReview(trades: trades, now: now, forceRefresh: false)
    _ = await mutStore.generateWeeklyReview(trades: trades, now: now, forceRefresh: false)
    let hitBeforeSync = mutStore.lastReviewWasCacheHit
    linkedPos.status = .tp1Hit
    linkedPos.closedAt = Phase4Fixtures.utcDate(2026, 6, 15, 13, 0)
    linkedPos.realizedPnL = 160.0
    linkedPos.remainingFraction = 0.0
    mutStore.syncOutcome(for: linkedPos, now: Phase4Fixtures.utcDate(2026, 6, 15, 13, 1))
    let clearedAfterSync = !mutStore.lastReviewWasCacheHit && mutStore.entry(forPositionID: linkedPos.id)?.outcomePnL == 160.0
    // Re-hit cache and verify duplicate syncOutcome with identical values is a no-op
    _ = await mutStore.generateWeeklyReview(trades: trades, now: now, forceRefresh: false)
    let hitBeforeIdempotentSync = mutStore.lastReviewWasCacheHit
    mutStore.syncOutcome(for: linkedPos, now: Phase4Fixtures.utcDate(2026, 6, 15, 13, 2))
    let idempotentSyncPreservesHit = mutStore.lastReviewWasCacheHit

    check(
        "P4 PsychologyStore saveEntry, deleteEntry & syncOutcome reset lastReviewWasCacheHit on actual mutations",
        hitBeforeSave
            && clearedAfterSave
            && hitBeforeDelete
            && unknownDeleteNoOp
            && clearedAfterDelete
            && hitBeforeSync
            && clearedAfterSync
            && hitBeforeIdempotentSync
            && idempotentSyncPreservesHit
    )

    // Regression 12: Format.parseDecimal handles US/POSIX/EU decimals, space/comma/dot grouping & strictly rejects malformed strings
    let enUS = Locale(identifier: "en_US")
    let posix = Locale(identifier: "en_US_POSIX")
    let deDE = Locale(identifier: "de_DE")
    let frFR = Locale(identifier: "fr_FR")
    let esES = Locale(identifier: "es_ES")

    let dotLocales = [enUS, posix]
    let commaLocales = [deDE, frFR, esES]
    let allLocales = dotLocales + commaLocales

    let universalValidCases: [(String, Double)] = [
        ("66,400.50", 66_400.5),
        ("66.400,50", 66_400.5),
        ("66 400,50", 66_400.5),
        ("66\u{00A0}400,50", 66_400.5),
        ("66\u{202F}400,50", 66_400.5),
        ("1 000 000", 1_000_000.0),
        ("1,000,000", 1_000_000.0),
        ("1.000.000", 1_000_000.0),
        ("66400,50", 66_400.5),
        ("0,0045", 0.0045),
        ("0,004", 0.004),
        ("0.004", 0.004),
        ("0.0000123", 0.0000123),
        ("$1,500.25", 1_500.25),
        ("-$1,000.25", -1_000.25),
        ("$-500", -500.0),
        ("+100", 100.0),
        ("-50", -50.0),
        ("0", 0.0),
        ("  42,5  ", 42.5),
        ("-0,5", -0.5),
        ("-0.5", -0.5)
    ]

    let universalValidOK = allLocales.allSatisfy { loc in
        universalValidCases.allSatisfy { raw, expected in
            guard let actual = Format.parseDecimal(raw, locale: loc) else { return false }
            return abs(actual - expected) < 1e-12
        }
    }
    let localeDisambiguationOK = dotLocales.allSatisfy { Format.parseDecimal("1,000", locale: $0) == 1_000.0 }
        && commaLocales.allSatisfy { Format.parseDecimal("1,000", locale: $0) == 1.0 }

    let invalidInputs = [
        "",
        "   ",
        "$",
        "abc",
        "1,2,3",
        "1.2.3",
        "1,23.45",
        "1.23,45",
        "66,40.50",
        "66.40,50",
        "1,2,3.45",
        "1.2.3,45",
        "1,,000.50",
        "1..000,50",
        "0,100.50",
        ",100.50",
        ".100,50",
        "1,",
        "1.",
        "1,000.",
        "1.000,",
        ",5",
        ",500",
        ".5",
        "12$34",
        "$$500",
        "500$",
        "1$,000",
        "١٢٣.٤٥",
        "12 34",
        "0 400,50",
        "66  400,50",
        "1,234.56.78",
        "1.234,56,78",
        "1 000,50.25",
        "nan",
        "NaN",
        "inf",
        "-inf",
        "1e5",
        "1e400",
        String(repeating: "9", count: 400),
        ",",
        ".",
        "-",
        "+",
        "--1",
        "++1"
    ]
    let invalidCheckLocales = [enUS, deDE, posix]
    let leakedInvalids = invalidInputs.filter { raw in
        invalidCheckLocales.contains { Format.parseDecimal(raw, locale: $0) != nil }
    }
    check(
        "P4 Format.parseDecimal handles US/EU decimals & thousands grouping while rejecting malformed input",
        universalValidOK && localeDisambiguationOK && leakedInvalids.isEmpty,
        "universalValidOK=\(universalValidOK) localeDisambiguationOK=\(localeDisambiguationOK) leaked=\(leakedInvalids)"
    )
}

// MARK: - 4b. PortfolioStore <-> PsychologyStore Wiring & Stop-Loss Edit Tests

private func makeWiringSignal(
    symbol: String = "BTCUSDT",
    market: MarketType = .futures,
    timeframe: Timeframe = .m15,
    side: SignalSide = .long,
    entry: Double = 60_000,
    stopLoss: Double = 59_000,
    tp1: Double = 61_500,
    tp2: Double = 63_000,
    tp3: Double = 64_500,
    timestamp: Date = Date()
) -> CouncilSignal {
    let plan = TradePlan(
        side: side,
        entry: entry,
        stopLoss: stopLoss,
        tp1: tp1,
        tp2: tp2,
        tp3: tp3,
        atr: 500,
        riskDistancePercent: abs(entry - stopLoss) / entry * 100.0,
        riskRewardTP1: 1.5,
        riskRewardTP2: 3.0,
        riskRewardTP3: 4.5,
        spotNote: nil
    )
    return CouncilSignal(
        id: UUID(),
        symbol: symbol,
        market: market,
        timeframe: timeframe,
        timestamp: timestamp,
        mode: .quant,
        side: side,
        proposedSide: side,
        rawScore: side == .long ? 68.0 : -68.0,
        confidence: 78.0,
        votes: [],
        htfConfirmations: [],
        tradePlan: plan,
        vetoReasons: [],
        isVetoed: false,
        summary: "Phase 4 wiring test signal"
    )
}

@MainActor
private func runPortfolioPsychologyWiringTests() async {
    let suiteName = "ApexSignals.Phase4.PortfolioWiring.\(UUID().uuidString)"
    let ud = UserDefaults(suiteName: suiteName)!
    ud.removePersistentDomain(forName: suiteName)
    defer { ud.removePersistentDomain(forName: suiteName) }

    let settings = AppSettings(defaults: ud)
    settings.autoPaperTrade = true
    settings.paperStartingBalance = 10_000
    settings.paperRiskPercent = 1.0

    let portfolio = PortfolioStore(settings: settings)
    let psychology = PsychologyStore(settings: settings, secretStore: InMemorySecretStore(), defaults: ud)

    var lockedFlag = true
    var changedCount = 0
    var lastObservedEquity: Double = 0
    var closedEvents: [PaperPosition] = []

    portfolio.isEntryLocked = { lockedFlag }
    portfolio.onPortfolioChanged = { [weak psychology] positions, equity in
        changedCount += 1
        lastObservedEquity = equity
        psychology?.refreshDiscipline(positions: positions, accountEquity: equity)
    }
    portfolio.onPositionClosed = { [weak psychology] closed in
        closedEvents.append(closed)
        psychology?.syncOutcome(for: closed)
    }

    // 1. isEntryLocked blocks BOTH recordSignal(allowAutoPaperTrade: true) and openPaperTrade(from:),
    //    while recordSignal still logs to signalHistory; unlocking restores both paths.
    let sigLocked = makeWiringSignal(symbol: "BTCUSDT", timestamp: Date().addingTimeInterval(-300))
    let autoBlocked = portfolio.recordSignal(sigLocked, allowAutoPaperTrade: true)
    let manualBlocked = portfolio.openPaperTrade(from: sigLocked)
    let historyLoggedWhileLocked = portfolio.signalHistory.contains { $0.id == sigLocked.id }

    lockedFlag = false
    let sigAuto = makeWiringSignal(symbol: "ETHUSDT", entry: 3_000, stopLoss: 2_900, tp1: 3_150, tp2: 3_300, tp3: 3_450)
    let autoOpened = portfolio.recordSignal(sigAuto, allowAutoPaperTrade: true)
    let sigManual = makeWiringSignal(symbol: "SOLUSDT", entry: 150, stopLoss: 140, tp1: 165, tp2: 180, tp3: 195)
    let manualOpened = portfolio.openPaperTrade(from: sigManual)
    check(
        "P4 PortfolioStore.isEntryLocked blocks auto & manual entries while still logging signalHistory, and allows entries when unlocked",
        autoBlocked == nil
            && manualBlocked == nil
            && historyLoggedWhileLocked
            && autoOpened != nil
            && manualOpened != nil
            && portfolio.openPositions.count == 2
    )

    // 2. onPositionClosed fires on manual closePosition(id:at:) and syncs outcome into linked JournalEntry.
    let manualPos = manualOpened!
    let manualJournal = JournalEntry(from: manualPos, mood: .calm, preTradeThesis: "Clean breakout retest")
    psychology.saveEntry(manualJournal)
    let openPnLBeforeClose = psychology.entry(forPositionID: manualPos.id)?.outcomePnL
    portfolio.closePosition(id: manualPos.id, at: 160.0)
    let syncedManual = psychology.entry(forPositionID: manualPos.id)
    let closedManualPos = portfolio.positions.first { $0.id == manualPos.id }
    check(
        "P4 PortfolioStore.onPositionClosed fires on manual closePosition and syncs outcome into linked JournalEntry",
        openPnLBeforeClose == nil
            && closedEvents.contains { $0.id == manualPos.id }
            && closedManualPos?.isOpen == false
            && syncedManual?.outcomePnL != nil
            && abs((syncedManual?.outcomePnL ?? 0) - (closedManualPos?.realizedPnL ?? -999)) < 1e-6
            && abs((syncedManual?.outcomeR ?? 0) - (closedManualPos?.rMultiple ?? -999)) < 1e-6
    )

    // 3. onPositionClosed fires on live ticker stop-out (updatePrices) and candle TP3 close (updateWithCandle).
    let ethPos = autoOpened!
    let ethJournal = JournalEntry(from: ethPos, mood: .patient, preTradeThesis: "ETH trend pullback")
    psychology.saveEntry(ethJournal)
    let stopTicker = Ticker(
        symbol: "ETHUSDT",
        lastPrice: 2_850,
        changePercent: -5.0,
        high24h: 3_050,
        low24h: 2_840,
        quoteVolume: 500_000_000
    )
    portfolio.updatePrices(from: ["ETHUSDT": stopTicker])
    let syncedETH = psychology.entry(forPositionID: ethPos.id)

    let sigCandle = makeWiringSignal(symbol: "AVAXUSDT", entry: 40, stopLoss: 38, tp1: 43, tp2: 46, tp3: 49)
    let candlePos = portfolio.openPaperTrade(from: sigCandle)!
    let candleJournal = JournalEntry(from: candlePos, mood: .confident, preTradeThesis: "AVAX momentum breakout")
    psychology.saveEntry(candleJournal)
    let tpCandle = Candle(
        time: candlePos.openedAt.addingTimeInterval(60),
        open: 40.5,
        high: 50.0,
        low: 40.0,
        close: 49.5,
        volume: 100_000,
        isClosed: true
    )
    portfolio.updateWithCandle(tpCandle, symbol: "AVAXUSDT", market: .futures)
    let syncedAVAX = psychology.entry(forPositionID: candlePos.id)
    check(
        "P4 PortfolioStore.onPositionClosed fires on ticker stop-out and candle TP3 close and syncs JournalEntry outcomes",
        closedEvents.contains { $0.id == ethPos.id }
            && (syncedETH?.outcomePnL ?? 0) < 0
            && closedEvents.contains { $0.id == candlePos.id }
            && (syncedAVAX?.outcomePnL ?? 0) > 0
            && (syncedAVAX?.outcomeR ?? 0) > 1.0
    )

    // 4. onPortfolioChanged fires on open/close/reset/recompute and keeps PsychologyStore.disciplineSnapshot live.
    portfolio.resetPaperAccount()
    let countAfterReset = changedCount
    var cfg = DisciplineConfig()
    cfg.maxConsecutiveLosses = 3
    cfg.cooldownMinutes = 60
    cfg.maxTradesPerDay = 10
    cfg.dailyLossLimitPercent = 50.0
    psychology.config = cfg

    // Wire real live discipline lock closure (mirrors ApexSignalsApp wiring)
    portfolio.isEntryLocked = { [weak psychology, weak portfolio] in
        guard let psychology, let portfolio else { return false }
        return psychology.refreshDiscipline(
            positions: portfolio.positions,
            accountEquity: portfolio.stats.equity
        ).status.isLocked
    }

    for i in 0..<3 {
        let s = makeWiringSignal(
            symbol: "LOSS\(i)USDT",
            entry: 100,
            stopLoss: 95,
            tp1: 108,
            tp2: 115,
            tp3: 122,
            timestamp: Date().addingTimeInterval(Double(-60 * (3 - i)))
        )
        if let p = portfolio.openPaperTrade(from: s) {
            portfolio.closePosition(id: p.id, at: 95.0)
        }
    }
    let lockedAfter3Losses = psychology.disciplineSnapshot.status.isLocked
    let streakAfter3Losses = psychology.disciplineSnapshot.consecutiveLosses
    let fourthBlocked = portfolio.openPaperTrade(from: makeWiringSignal(symbol: "BLOCKEDUSDT")) == nil

    portfolio.resetPaperAccount()
    let clearedAfterReset = psychology.disciplineSnapshot.status == .clear
    let countBeforeRecompute = changedCount
    portfolio.recomputeStats()
    check(
        "P4 PortfolioStore.onPortfolioChanged keeps PsychologyStore.disciplineSnapshot live across open/close/reset/recompute",
        countAfterReset > 0
            && lockedAfter3Losses
            && streakAfter3Losses == 3
            && fourthBlocked
            && clearedAfterReset
            && changedCount == countBeforeRecompute + 1
            && abs(lastObservedEquity - settings.paperStartingBalance) < 1e-6
    )

    // 5. updateStopLoss updates activeStopLoss on open positions.
    let slSig = makeWiringSignal(symbol: "BTCUSDT", entry: 60_000, stopLoss: 59_000, tp1: 61_500, tp2: 63_000, tp3: 64_500)
    let slPos = portfolio.openPaperTrade(from: slSig)!
    let tightenedOK = portfolio.updateStopLoss(positionID: slPos.id, newStopLoss: 59_800)
    let updatedSL = portfolio.positions.first { $0.id == slPos.id }?.activeStopLoss
    check(
        "P4 PortfolioStore.updateStopLoss updates open position activeStopLoss",
        tightenedOK && updatedSL == 59_800
    )

    // 6. updateStopLoss rejects non-positive, NaN, infinity, closed positions, and unknown IDs.
    let rejectZero = portfolio.updateStopLoss(positionID: slPos.id, newStopLoss: 0)
    let rejectNeg = portfolio.updateStopLoss(positionID: slPos.id, newStopLoss: -500)
    let rejectNaN = portfolio.updateStopLoss(positionID: slPos.id, newStopLoss: .nan)
    let rejectInf = portfolio.updateStopLoss(positionID: slPos.id, newStopLoss: .infinity)
    let rejectUnknown = portfolio.updateStopLoss(positionID: UUID(), newStopLoss: 59_500)
    portfolio.closePosition(id: slPos.id, at: 60_500)
    let rejectClosed = portfolio.updateStopLoss(positionID: slPos.id, newStopLoss: 59_900)
    let finalSL = portfolio.positions.first { $0.id == slPos.id }?.activeStopLoss
    check(
        "P4 PortfolioStore.updateStopLoss rejects <=0, NaN, infinity, unknown IDs, and closed positions",
        !rejectZero && !rejectNeg && !rejectNaN && !rejectInf && !rejectUnknown && !rejectClosed && finalSL == 59_800
    )
}

// MARK: - 5. SwiftData Round-Trip Persistence Tests (macOS CI)

#if canImport(SwiftData)
private func runPhase4SwiftDataTests() async {
    let t0 = Date(timeIntervalSince1970: 1_780_000_000)
    let t1 = Date(timeIntervalSince1970: 1_780_003_600)

    // Test A: Direct JournalEntryRecord create, fetch by #Predicate { $0.entryID == targetID }, apply(_:), delete
    let directOK = await MainActor.run { () -> Bool in
        let container = PersistenceController.makeContainer(inMemory: true)
        let ctx = container.mainContext

        var checklist = JournalChecklistItem.freshDefaults()
        checklist[0].isChecked = true
        checklist[2].isChecked = true

        let original = JournalEntry(
            id: UUID(),
            createdAt: t0,
            updatedAt: t0,
            positionID: UUID(),
            signalID: UUID(),
            symbol: "BTCUSDT",
            market: .futures,
            timeframe: .h4,
            side: .long,
            mood: .calm,
            preTradeThesis: "HTF reclaim with bullish orderblock",
            checklist: checklist,
            postTradeReflection: "Initial entry clean",
            lessonLearned: "Trust the HTF bias",
            slDisciplineFollowed: true,
            outcomePnL: nil,
            outcomeR: nil
        )

        let record = JournalEntryRecord(from: original)
        ctx.insert(record)
        guard (try? ctx.save()) != nil else { return false }

        let targetID = original.id
        let descriptor = FetchDescriptor<JournalEntryRecord>(
            predicate: #Predicate { $0.entryID == targetID }
        )
        guard let fetched = (try? ctx.fetch(descriptor))?.first,
              fetched.toJournalEntry() == original else {
            return false
        }

        // Update via apply(_:) — entryID must stay unchanged
        var updated = original
        updated.updatedAt = t1
        updated.mood = .tilted
        updated.postTradeReflection = "Moved stop wider before target"
        updated.lessonLearned = "Never widen SL once entered"
        updated.slDisciplineFollowed = false
        updated.outcomePnL = -145.5
        updated.outcomeR = -1.455
        updated.checklist[1].isChecked = true

        fetched.apply(updated)
        guard (try? ctx.save()) != nil else { return false }

        guard let refetched = (try? ctx.fetch(descriptor))?.first,
              refetched.entryID == original.id,
              refetched.toJournalEntry() == updated else {
            return false
        }

        // Delete & verify empty
        ctx.delete(refetched)
        guard (try? ctx.save()) != nil else { return false }
        let afterDelete = (try? ctx.fetch(descriptor)) ?? []
        return afterDelete.isEmpty
    }
    check("P4 SwiftData direct JournalEntryRecord create/predicate-fetch/apply/delete round-trip", directOK)

    // Test B: PsychologyStore SwiftData full lifecycle round-trip
    let storeRoundTripOK = await MainActor.run { () -> Bool in
        let suiteName = "ApexSignals.Phase4.SwiftData.\(UUID().uuidString)"
        let ud = UserDefaults(suiteName: suiteName)!
        ud.removePersistentDomain(forName: suiteName)
        defer { ud.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: ud)
        let secrets = InMemorySecretStore()
        let container = PersistenceController.makeContainer(inMemory: true)

        let writer = PsychologyStore(settings: settings, secretStore: secrets, defaults: ud)
        writer.attach(modelContext: container.mainContext)

        var e1 = Phase4Fixtures.makeJournalEntry(
            createdAt: t0,
            updatedAt: t0,
            positionID: UUID(),
            symbol: "ETHUSDT",
            mood: .patient,
            outcomePnL: 310.0,
            outcomeR: 2.5
        )
        let e2 = Phase4Fixtures.makeJournalEntry(
            createdAt: t1,
            updatedAt: t1,
            symbol: "SOLUSDT",
            mood: .fomo,
            slDisciplineFollowed: false,
            outcomePnL: -95.0,
            outcomeR: -0.95
        )

        writer.saveEntry(e1)
        writer.saveEntry(e2)

        e1.updatedAt = t1
        e1.postTradeReflection = "Scaled out smoothly at TP2"
        writer.saveEntry(e1)
        writer.deleteEntry(id: e2.id)

        let reader = PsychologyStore(settings: settings, secretStore: secrets, defaults: ud)
        reader.attach(modelContext: container.mainContext)
        return reader.entries == [e1]
    }
    check("P4 SwiftData PsychologyStore write/update/delete/reload round-trip", storeRoundTripOK)
}
#endif
