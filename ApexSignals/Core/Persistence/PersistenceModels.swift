import Foundation
#if canImport(SwiftData)
import SwiftData

// MARK: - SwiftData Persistent Models (iOS 26+)

@Model
final class SignalRecord {
    @Attribute(.unique) var signalID: UUID
    var symbol: String
    var marketRaw: String
    var timeframeRaw: String
    var timestamp: Date
    var modeRaw: String
    var sideRaw: String
    var proposedSideRaw: String
    var rawScore: Double
    var confidence: Double
    var isVetoed: Bool
    var vetoSummary: String
    var entryPrice: Double?
    var stopLoss: Double?
    var tp1: Double?
    var tp2: Double?
    var tp3: Double?
    var summary: String
    var votesData: Data
    var htfData: Data

    init(from signal: CouncilSignal) {
        self.signalID = signal.id
        self.symbol = signal.symbol
        self.marketRaw = signal.market.rawValue
        self.timeframeRaw = signal.timeframe.rawValue
        self.timestamp = signal.timestamp
        self.modeRaw = signal.mode.rawValue
        self.sideRaw = signal.side.rawValue
        self.proposedSideRaw = signal.proposedSide.rawValue
        self.rawScore = signal.rawScore
        self.confidence = signal.confidence
        self.isVetoed = signal.isVetoed
        self.vetoSummary = signal.vetoReasons.joined(separator: " | ")
        self.entryPrice = signal.tradePlan?.entry
        self.stopLoss = signal.tradePlan?.stopLoss
        self.tp1 = signal.tradePlan?.tp1
        self.tp2 = signal.tradePlan?.tp2
        self.tp3 = signal.tradePlan?.tp3
        self.summary = signal.summary
        self.votesData = (try? JSONEncoder().encode(signal.votes)) ?? Data()
        self.htfData = (try? JSONEncoder().encode(signal.htfConfirmations)) ?? Data()
    }

    func toCouncilSignal() -> CouncilSignal? {
        guard let market = MarketType(rawValue: marketRaw),
              let timeframe = Timeframe(rawValue: timeframeRaw),
              let mode = SignalMode(rawValue: modeRaw),
              let side = SignalSide(rawValue: sideRaw),
              let proposed = SignalSide(rawValue: proposedSideRaw) else { return nil }

        let votes = (try? JSONDecoder().decode([ExpertVote].self, from: votesData)) ?? []
        let htf = (try? JSONDecoder().decode([HTFAlignment].self, from: htfData)) ?? []
        let vetoes = vetoSummary.isEmpty ? [] : vetoSummary.components(separatedBy: " | ")

        var plan: TradePlan? = nil
        if let entry = entryPrice, let sl = stopLoss, let t1 = tp1, let t2 = tp2, let t3 = tp3 {
            let risk = max(abs(entry - sl), entry * 0.0001)
            plan = TradePlan(
                side: proposed,
                entry: entry,
                stopLoss: sl,
                tp1: t1,
                tp2: t2,
                tp3: t3,
                atr: risk / 1.5,
                riskDistancePercent: risk / max(entry, 1e-9) * 100,
                riskRewardTP1: abs(t1 - entry) / risk,
                riskRewardTP2: abs(t2 - entry) / risk,
                riskRewardTP3: abs(t3 - entry) / risk,
                spotNote: nil
            )
        }

        return CouncilSignal(
            id: signalID,
            symbol: symbol,
            market: market,
            timeframe: timeframe,
            timestamp: timestamp,
            mode: mode,
            side: side,
            proposedSide: proposed,
            rawScore: rawScore,
            confidence: confidence,
            votes: votes,
            htfConfirmations: htf,
            tradePlan: plan,
            vetoReasons: vetoes,
            isVetoed: isVetoed,
            summary: summary
        )
    }
}

@Model
final class PaperPositionRecord {
    @Attribute(.unique) var positionID: UUID
    var signalID: UUID
    var symbol: String
    var marketRaw: String
    var timeframeRaw: String
    var sideRaw: String
    var openedAt: Date
    var closedAt: Date?
    var entryPrice: Double
    var lastPrice: Double
    var initialStopLoss: Double
    var activeStopLoss: Double
    var tp1: Double
    var tp2: Double
    var tp3: Double
    var quantity: Double
    var initialNotionalUSD: Double
    var riskUSD: Double
    var remainingFraction: Double
    var tp1Hit: Bool
    var tp2Hit: Bool
    var tp3Hit: Bool
    var realizedPnL: Double
    var exitPrice: Double?
    var statusRaw: String
    var votesData: Data

    init(from position: PaperPosition) {
        self.positionID = position.id
        self.signalID = position.signalID
        self.symbol = position.symbol
        self.marketRaw = position.market.rawValue
        self.timeframeRaw = position.timeframe.rawValue
        self.sideRaw = position.side.rawValue
        self.openedAt = position.openedAt
        self.closedAt = position.closedAt
        self.entryPrice = position.entryPrice
        self.lastPrice = position.lastPrice
        self.initialStopLoss = position.initialStopLoss
        self.activeStopLoss = position.activeStopLoss
        self.tp1 = position.tp1
        self.tp2 = position.tp2
        self.tp3 = position.tp3
        self.quantity = position.quantity
        self.initialNotionalUSD = position.initialNotionalUSD
        self.riskUSD = position.riskUSD
        self.remainingFraction = position.remainingFraction
        self.tp1Hit = position.tp1Hit
        self.tp2Hit = position.tp2Hit
        self.tp3Hit = position.tp3Hit
        self.realizedPnL = position.realizedPnL
        self.exitPrice = position.exitPrice
        self.statusRaw = position.status.rawValue
        self.votesData = (try? JSONEncoder().encode(position.entryVotes)) ?? Data()
    }

    func apply(_ position: PaperPosition) {
        self.closedAt = position.closedAt
        self.lastPrice = position.lastPrice
        self.activeStopLoss = position.activeStopLoss
        self.remainingFraction = position.remainingFraction
        self.tp1Hit = position.tp1Hit
        self.tp2Hit = position.tp2Hit
        self.tp3Hit = position.tp3Hit
        self.realizedPnL = position.realizedPnL
        self.exitPrice = position.exitPrice
        self.statusRaw = position.status.rawValue
    }

    func toPaperPosition() -> PaperPosition? {
        guard let market = MarketType(rawValue: marketRaw),
              let timeframe = Timeframe(rawValue: timeframeRaw),
              let side = SignalSide(rawValue: sideRaw),
              let status = PaperPositionStatus(rawValue: statusRaw) else { return nil }
        let votes = (try? JSONDecoder().decode([ExpertVote].self, from: votesData)) ?? []
        return PaperPosition(
            id: positionID,
            signalID: signalID,
            symbol: symbol,
            market: market,
            timeframe: timeframe,
            side: side,
            openedAt: openedAt,
            closedAt: closedAt,
            entryPrice: entryPrice,
            lastPrice: lastPrice,
            initialStopLoss: initialStopLoss,
            activeStopLoss: activeStopLoss,
            tp1: tp1,
            tp2: tp2,
            tp3: tp3,
            quantity: quantity,
            initialNotionalUSD: initialNotionalUSD,
            riskUSD: riskUSD,
            remainingFraction: remainingFraction,
            tp1Hit: tp1Hit,
            tp2Hit: tp2Hit,
            tp3Hit: tp3Hit,
            realizedPnL: realizedPnL,
            exitPrice: exitPrice,
            status: status,
            entryVotes: votes
        )
    }
}

@Model
final class ExpertPerformanceRecord {
    @Attribute(.unique) var recordID: UUID
    var expertRaw: String
    var symbol: String
    var timeframeRaw: String
    var timestamp: Date
    var won: Bool
    var voteScore: Double
    var rMultiple: Double
    var positionID: UUID

    init(from sample: ExpertOutcomeSample) {
        self.recordID = sample.id
        self.expertRaw = sample.expert.rawValue
        self.symbol = sample.symbol
        self.timeframeRaw = sample.timeframe.rawValue
        self.timestamp = sample.timestamp
        self.won = sample.won
        self.voteScore = sample.voteScore
        self.rMultiple = sample.rMultiple
        self.positionID = sample.positionID
    }

    func toSample() -> ExpertOutcomeSample? {
        guard let expert = Expert(rawValue: expertRaw),
              let tf = Timeframe(rawValue: timeframeRaw) else { return nil }
        return ExpertOutcomeSample(
            id: recordID,
            expert: expert,
            symbol: symbol,
            timeframe: tf,
            timestamp: timestamp,
            won: won,
            voteScore: voteScore,
            rMultiple: rMultiple,
            positionID: positionID
        )
    }
}

@Model
final class JournalEntryRecord {
    @Attribute(.unique) var entryID: UUID
    var createdAt: Date
    var updatedAt: Date
    var positionID: UUID?
    var signalID: UUID?
    var symbol: String
    var marketRaw: String
    var timeframeRaw: String
    var sideRaw: String
    var moodRaw: String
    var preTradeThesis: String
    var checklistData: Data
    var postTradeReflection: String
    var lessonLearned: String
    var slDisciplineFollowed: Bool
    var outcomePnL: Double?
    var outcomeR: Double?

    init(from entry: JournalEntry) {
        self.entryID = entry.id
        self.createdAt = entry.createdAt
        self.updatedAt = entry.updatedAt
        self.positionID = entry.positionID
        self.signalID = entry.signalID
        self.symbol = entry.symbol
        self.marketRaw = entry.market.rawValue
        self.timeframeRaw = entry.timeframe.rawValue
        self.sideRaw = entry.side.rawValue
        self.moodRaw = entry.mood.rawValue
        self.preTradeThesis = entry.preTradeThesis
        self.checklistData = (try? JSONEncoder().encode(entry.checklist)) ?? Data()
        self.postTradeReflection = entry.postTradeReflection
        self.lessonLearned = entry.lessonLearned
        self.slDisciplineFollowed = entry.slDisciplineFollowed
        self.outcomePnL = entry.outcomePnL
        self.outcomeR = entry.outcomeR
    }

    func apply(_ entry: JournalEntry) {
        self.createdAt = entry.createdAt
        self.updatedAt = entry.updatedAt
        self.positionID = entry.positionID
        self.signalID = entry.signalID
        self.symbol = entry.symbol
        self.marketRaw = entry.market.rawValue
        self.timeframeRaw = entry.timeframe.rawValue
        self.sideRaw = entry.side.rawValue
        self.moodRaw = entry.mood.rawValue
        self.preTradeThesis = entry.preTradeThesis
        self.checklistData = (try? JSONEncoder().encode(entry.checklist)) ?? Data()
        self.postTradeReflection = entry.postTradeReflection
        self.lessonLearned = entry.lessonLearned
        self.slDisciplineFollowed = entry.slDisciplineFollowed
        self.outcomePnL = entry.outcomePnL
        self.outcomeR = entry.outcomeR
    }

    func toJournalEntry() -> JournalEntry {
        let market = MarketType(rawValue: marketRaw) ?? .futures
        let timeframe = Timeframe(rawValue: timeframeRaw) ?? .m15
        let side = SignalSide(rawValue: sideRaw) ?? .neutral
        let mood = TradingMood(rawValue: moodRaw) ?? .calm
        let checklist = (try? JSONDecoder().decode([JournalChecklistItem].self, from: checklistData)) ?? []
        return JournalEntry(
            id: entryID,
            createdAt: createdAt,
            updatedAt: updatedAt,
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
}

// MARK: - Persistence Container Factory

enum PersistenceController {
    @MainActor
    static func makeContainer(inMemory: Bool = false) -> ModelContainer {
        let schema = Schema([
            SignalRecord.self,
            PaperPositionRecord.self,
            ExpertPerformanceRecord.self,
            JournalEntryRecord.self
        ])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: inMemory)
        if let container = try? ModelContainer(for: schema, configurations: [config]) {
            return container
        }
        // Safe fallback to in-memory store if on-disk SQLite store fails to initialize.
        let fallback = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        return try! ModelContainer(for: schema, configurations: [fallback])
    }
}
#endif
