import Foundation

// MARK: - Weekly AI Review Models

/// Performance summary for one of the 4 fixed 6-hour UTC trading sessions.
struct SessionStat: Identifiable, Codable, Equatable, Sendable {
    var id: String { name }
    let name: String
    let trades: Int
    let wins: Int
    let losses: Int
    let winRatePercent: Double
    let netPnL: Double
}

/// Deterministic 7-day behavioral & execution rollup fed into the Weekly AI Review prompt.
struct WeeklyTradingSummary: Codable, Equatable, Sendable {
    let windowStart: Date
    let windowEnd: Date
    let totalTrades: Int
    let wins: Int
    let losses: Int
    let winRatePercent: Double
    let netPnL: Double
    let maxConsecutiveLosses: Int
    let slViolationsCount: Int
    let checklistAdherencePercent: Double
    let sessions: [SessionStat]
}

/// Identified behavioral trading leak surfaced by the Weekly AI Review.
/// Uses computed `id` so LLM JSON payloads omitting `"id"` decode and round-trip cleanly.
struct BehavioralLeak: Identifiable, Codable, Equatable, Sendable {
    var id: String { title }
    let title: String
    let evidence: String
    let severity: String
}

/// Complete cached Weekly AI Review artifact generated from a 7-day trading & journal window.
struct WeeklyAIReview: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let generatedAt: Date
    let dataFingerprint: String
    let provider: AIProvider
    let model: String
    let disciplineScore: Int
    let executiveSummary: String
    let behavioralInsights: [String]
    let topLeaks: [BehavioralLeak]
    let strengths: [String]
    let actionItems: [String]
    let summary: WeeklyTradingSummary
}

// MARK: - Weekly AI Review Service

struct WeeklyAIReviewService: Sendable {
    let llmClient: LLMClient

    init(llmClient: LLMClient = LLMClient()) {
        self.llmClient = llmClient
    }

    private static let sessionNames: [String] = ["Asia", "London", "NY", "Late UTC"]

    private static var utcCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }

    /// Returns journal entries whose `createdAt` falls strictly inside `[now - 7d, now]`, newest first.
    static func windowEntries(from entries: [JournalEntry], now: Date) -> [JournalEntry] {
        let windowStart = now.addingTimeInterval(-7.0 * 86_400.0)
        return entries
            .filter { $0.createdAt >= windowStart && $0.createdAt <= now }
            .sorted { lhs, rhs in
                if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
                return lhs.id.uuidString < rhs.id.uuidString
            }
    }

    /// Aggregates closed trades and journal entries from `[now - 7*86400, now]` into a deterministic weekly summary.
    static func aggregate(
        trades: [TradeOutcomeSummary],
        entries: [JournalEntry],
        now: Date = .now
    ) -> WeeklyTradingSummary {
        let windowEnd = now
        let windowStart = now.addingTimeInterval(-7.0 * 86_400.0)

        let windowTrades = trades
            .filter { trade in
                guard !trade.isOpen else { return false }
                let effectiveClose = trade.closedAt ?? trade.openedAt
                return effectiveClose >= windowStart && effectiveClose <= windowEnd
            }
            .sorted { lhs, rhs in
                let lhsClose = lhs.closedAt ?? lhs.openedAt
                let rhsClose = rhs.closedAt ?? rhs.openedAt
                if lhsClose != rhsClose { return lhsClose < rhsClose }
                if lhs.openedAt != rhs.openedAt { return lhs.openedAt < rhs.openedAt }
                return lhs.id.uuidString < rhs.id.uuidString
            }

        let inWindowEntries = windowEntries(from: entries, now: now)

        let totalTrades = windowTrades.count
        var wins = 0
        var losses = 0
        var rawNetPnL = 0.0
        var currentLossStreak = 0
        var maxConsecutiveLosses = 0

        // 4 fixed 6-hour UTC session buckets:
        // 0: 00:00-05:59 ("Asia"), 1: 06:00-11:59 ("London"), 2: 12:00-17:59 ("NY"), 3: 18:00-23:59 ("Late UTC")
        var bucketTrades = [0, 0, 0, 0]
        var bucketWins = [0, 0, 0, 0]
        var bucketLosses = [0, 0, 0, 0]
        var bucketPnL = [0.0, 0.0, 0.0, 0.0]

        let cal = utcCalendar
        for trade in windowTrades {
            let pnl = trade.realizedPnL.isFinite ? trade.realizedPnL : 0.0
            rawNetPnL += pnl

            let hour = cal.component(.hour, from: trade.openedAt)
            let bucket = min(3, max(0, hour / 6))
            bucketTrades[bucket] += 1
            bucketPnL[bucket] += pnl

            if pnl > 0 {
                wins += 1
                bucketWins[bucket] += 1
                currentLossStreak = 0
            } else if pnl < 0 {
                losses += 1
                bucketLosses[bucket] += 1
                currentLossStreak += 1
                if currentLossStreak > maxConsecutiveLosses {
                    maxConsecutiveLosses = currentLossStreak
                }
            } else {
                currentLossStreak = 0
            }
        }

        let decided = wins + losses
        let winRatePercent = decided > 0 ? (Double(wins) / Double(decided)) * 100.0 : 0.0
        let netPnL = rawNetPnL.isFinite ? rawNetPnL : 0.0

        let slViolationsCount = inWindowEntries.filter { !$0.slDisciplineFollowed }.count
        let totalChecklistItems = inWindowEntries.reduce(0) { $0 + $1.checklist.count }
        let checkedChecklistItems = inWindowEntries.reduce(0) { $0 + $1.checklist.filter(\.isChecked).count }
        let checklistAdherencePercent = totalChecklistItems > 0
            ? (Double(checkedChecklistItems) / Double(totalChecklistItems)) * 100.0
            : 0.0

        let sessions: [SessionStat] = (0..<4).map { idx in
            let sWins = bucketWins[idx]
            let sLosses = bucketLosses[idx]
            let sDecided = sWins + sLosses
            let sWinRate = sDecided > 0 ? (Double(sWins) / Double(sDecided)) * 100.0 : 0.0
            let sPnL = bucketPnL[idx].isFinite ? bucketPnL[idx] : 0.0
            return SessionStat(
                name: sessionNames[idx],
                trades: bucketTrades[idx],
                wins: sWins,
                losses: sLosses,
                winRatePercent: sWinRate.isFinite ? sWinRate : 0.0,
                netPnL: sPnL
            )
        }

        return WeeklyTradingSummary(
            windowStart: windowStart,
            windowEnd: windowEnd,
            totalTrades: totalTrades,
            wins: wins,
            losses: losses,
            winRatePercent: winRatePercent.isFinite ? winRatePercent : 0.0,
            netPnL: netPnL,
            maxConsecutiveLosses: maxConsecutiveLosses,
            slViolationsCount: slViolationsCount,
            checklistAdherencePercent: checklistAdherencePercent.isFinite ? checklistAdherencePercent : 0.0,
            sessions: sessions
        )
    }

    /// Produces a 100% process-deterministic FNV-1a 64-bit hex fingerprint of the weekly summary and journal entry count.
    static func fingerprint(summary: WeeklyTradingSummary, entryCount: Int) -> String {
        func fmt(_ value: Double) -> String {
            let finite = value.isFinite ? value : 0.0
            let safe = abs(finite) < 0.00005 ? 0.0 : finite
            let formatted = String(format: "%.4f", safe)
            return formatted == "-0.0000" ? "0.0000" : formatted
        }

        var parts: [String] = [
            "t=\(summary.totalTrades)",
            "w=\(summary.wins)",
            "l=\(summary.losses)",
            "wr=\(fmt(summary.winRatePercent))",
            "pnl=\(fmt(summary.netPnL))",
            "mcl=\(summary.maxConsecutiveLosses)",
            "slv=\(summary.slViolationsCount)",
            "chk=\(fmt(summary.checklistAdherencePercent))",
            "ec=\(entryCount)"
        ]
        for session in summary.sessions {
            parts.append(
                "\(session.name):\(session.trades):\(session.wins):\(session.losses):"
                + "\(fmt(session.winRatePercent)):\(fmt(session.netPnL))"
            )
        }
        let canonical = parts.joined(separator: "|")

        // Deterministic FNV-1a 64-bit hash (never uses randomized Swift Hasher).
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in canonical.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x00000100000001b3
        }
        return String(format: "%016llx", hash)
    }

    /// Manually generates a structured Weekly AI Review via the configured LLM provider.
    /// Pre-network guards reject empty API keys (`AIError.missingAPIKey`) and empty 7-day data (`AIError.badRequest`) with 0 HTTP calls.
    func generateReview(
        trades: [TradeOutcomeSummary],
        entries: [JournalEntry],
        provider: AIProvider,
        model: String,
        apiKey: String,
        now: Date = .now
    ) async throws -> WeeklyAIReview {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw AIError.missingAPIKey(provider)
        }

        let summary = Self.aggregate(trades: trades, entries: entries, now: now)
        let inWindowEntries = Self.windowEntries(from: entries, now: now)

        guard !trades.isEmpty || !entries.isEmpty else {
            throw AIError.badRequest("No trades or journal entries available for a weekly review.")
        }
        guard summary.totalTrades > 0 || !inWindowEntries.isEmpty else {
            throw AIError.badRequest("No closed trades or journal entries recorded in the past 7 days.")
        }

        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedModel = trimmedModel.isEmpty ? provider.defaultModel : trimmedModel

        let (systemPrompt, userPrompt) = Self.buildPrompts(summary: summary, entries: inWindowEntries)
        let request = LLMRequest(
            provider: provider,
            model: resolvedModel,
            apiKey: trimmedKey,
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            expectJSON: true,
            maxTokens: 2048,
            temperature: 0.2
        )

        let response = try await llmClient.complete(request)
        guard let jsonData = JSONExtractor.extractObject(from: response.text) else {
            throw AIError.decoding("Weekly AI review response did not contain a valid JSON object.")
        }

        let dto: WeeklyAIReviewDTO
        do {
            dto = try JSONDecoder().decode(WeeklyAIReviewDTO.self, from: jsonData)
        } catch let aiError as AIError {
            throw aiError
        } catch {
            throw AIError.decoding("Failed to decode Weekly AI Review JSON: \(error.localizedDescription)")
        }

        let clampedScore = min(100, max(0, dto.disciplineScore))
        let fingerprint = Self.fingerprint(summary: summary, entryCount: inWindowEntries.count)

        return WeeklyAIReview(
            id: UUID(),
            generatedAt: now,
            dataFingerprint: fingerprint,
            provider: provider,
            model: resolvedModel,
            disciplineScore: clampedScore,
            executiveSummary: dto.executiveSummary,
            behavioralInsights: dto.behavioralInsights,
            topLeaks: dto.topLeaks,
            strengths: dto.strengths,
            actionItems: dto.actionItems,
            summary: summary
        )
    }

    // MARK: - Prompt Construction

    private static func buildPrompts(
        summary: WeeklyTradingSummary,
        entries: [JournalEntry]
    ) -> (system: String, user: String) {
        let systemPrompt = """
        You are a disciplined crypto trading psychology coach reviewing a trader's past 7 days of execution and trade journal data.
        Rules:
        1. Respond with a SINGLE valid JSON object ONLY. No prose outside JSON.
        2. Ground every leak, insight, strength, and action item in the supplied numbers and journal excerpts.
        3. Required JSON schema:
        {
          "disciplineScore": <integer 0..100>,
          "executiveSummary": "<concise 2-3 sentence summary>",
          "behavioralInsights": ["<insight 1>", "..."],
          "topLeaks": [
            {"title": "<leak name>", "evidence": "<concrete data evidence>", "severity": "high|medium|low"}
          ],
          "strengths": ["<strength 1>", "..."],
          "actionItems": ["<specific concrete habit for next week>", "..."]
        }
        """

        var lines: [String] = []
        lines.append(
            String(
                format: "WEEKLY_STATS: closedTrades=%d wins=%d losses=%d winRate=%.1f%% netPnL=$%.2f maxConsecutiveLosses=%d slViolations=%d checklistAdherence=%.1f%% journalEntries=%d",
                summary.totalTrades,
                summary.wins,
                summary.losses,
                summary.winRatePercent,
                summary.netPnL,
                summary.maxConsecutiveLosses,
                summary.slViolationsCount,
                summary.checklistAdherencePercent,
                entries.count
            )
        )

        let sessionText = summary.sessions.map { s in
            String(format: "%@(trades=%d,W=%d,L=%d,WR=%.1f%%,PnL=$%.2f)", s.name, s.trades, s.wins, s.losses, s.winRatePercent, s.netPnL)
        }.joined(separator: "; ")
        lines.append("UTC_SESSIONS: \(sessionText)")

        let moodStats = JournalAnalytics.moodBreakdown(entries: entries)
        if !moodStats.isEmpty {
            let moodText = moodStats.map { m in
                String(
                    format: "%@(entries=%d,closed=%d,WR=%.1f%%,avgPnL=$%.2f,totalPnL=$%.2f)",
                    m.mood.rawValue,
                    m.totalEntries,
                    m.closedCount,
                    m.winRatePercent,
                    m.averagePnL,
                    m.totalPnL
                )
            }.joined(separator: "; ")
            lines.append("MOOD_BREAKDOWN: \(moodText)")
        }

        if !entries.isEmpty {
            lines.append("JOURNAL_EXCERPTS (up to 15 most recent):")
            for entry in entries.prefix(15) {
                let pnlStr = entry.outcomePnL.map { String(format: "$%.2f", $0) } ?? "open/unlinked"
                let thesis = truncate(entry.preTradeThesis, limit: 120)
                let reflection = truncate(entry.postTradeReflection, limit: 120)
                let lesson = truncate(entry.lessonLearned, limit: 100)
                let checked = entry.checklist.filter(\.isChecked).count
                let totalChk = entry.checklist.count
                lines.append(
                    "- \(entry.symbol) \(entry.side.label) [\(entry.timeframe.rawValue)] mood=\(entry.mood.rawValue) slOK=\(entry.slDisciplineFollowed) chk=\(checked)/\(totalChk) pnl=\(pnlStr) | thesis: \(thesis) | reflection: \(reflection) | lesson: \(lesson)"
                )
            }
        }

        lines.append("Return valid JSON matching the schema.")
        return (systemPrompt, lines.joined(separator: "\n"))
    }

    private static func truncate(_ text: String, limit: Int) -> String {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " ")
        guard !cleaned.isEmpty else { return "-" }
        if cleaned.count <= limit { return cleaned }
        return String(cleaned.prefix(limit)) + "…"
    }
}

// MARK: - Defensive LLM JSON DTO

private struct WeeklyAIReviewDTO: Decodable {
    let disciplineScore: Int
    let executiveSummary: String
    let behavioralInsights: [String]
    let topLeaks: [BehavioralLeak]
    let strengths: [String]
    let actionItems: [String]

    private struct LossyLeakDTO: Decodable {
        let leak: BehavioralLeak?

        private enum CodingKeys: String, CodingKey {
            case title, evidence, severity
        }

        init(from decoder: Decoder) throws {
            guard let container = try? decoder.container(keyedBy: CodingKeys.self) else {
                self.leak = nil
                return
            }
            let rawTitle = ((try? container.decode(String.self, forKey: .title)) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawTitle.isEmpty else {
                self.leak = nil
                return
            }
            let evidence = ((try? container.decode(String.self, forKey: .evidence)) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let rawSeverity = ((try? container.decode(String.self, forKey: .severity)) ?? "medium")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let severity = rawSeverity.isEmpty ? "medium" : rawSeverity
            self.leak = BehavioralLeak(title: rawTitle, evidence: evidence, severity: severity)
        }
    }

    enum CodingKeys: String, CodingKey {
        case disciplineScore
        case disciplineScoreSnake = "discipline_score"
        case executiveSummary
        case executiveSummarySnake = "executive_summary"
        case behavioralInsights
        case behavioralInsightsSnake = "behavioral_insights"
        case topLeaks
        case topLeaksSnake = "top_leaks"
        case strengths
        case actionItems
        case actionItemsSnake = "action_items"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)

        if let scoreInt = try? c.decode(Int.self, forKey: .disciplineScore) {
            self.disciplineScore = scoreInt
        } else if let scoreDouble = try? c.decode(Double.self, forKey: .disciplineScore), scoreDouble.isFinite {
            self.disciplineScore = Int(min(100.0, max(0.0, scoreDouble)).rounded())
        } else if let scoreInt = try? c.decode(Int.self, forKey: .disciplineScoreSnake) {
            self.disciplineScore = scoreInt
        } else if let scoreDouble = try? c.decode(Double.self, forKey: .disciplineScoreSnake), scoreDouble.isFinite {
            self.disciplineScore = Int(min(100.0, max(0.0, scoreDouble)).rounded())
        } else {
            throw AIError.decoding("Missing required 'disciplineScore' field in Weekly AI Review response.")
        }

        let rawSummary = (try? c.decode(String.self, forKey: .executiveSummary))
            ?? (try? c.decode(String.self, forKey: .executiveSummarySnake))
            ?? ""
        let trimmedSummary = rawSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSummary.isEmpty else {
            throw AIError.decoding("Missing or empty 'executiveSummary' field in Weekly AI Review response.")
        }
        self.executiveSummary = trimmedSummary

        let rawInsights = (try? c.decode([String].self, forKey: .behavioralInsights))
            ?? (try? c.decode([String].self, forKey: .behavioralInsightsSnake))
            ?? []
        self.behavioralInsights = rawInsights
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let rawLeaks = (try? c.decode([LossyLeakDTO].self, forKey: .topLeaks))
            ?? (try? c.decode([LossyLeakDTO].self, forKey: .topLeaksSnake))
            ?? []
        self.topLeaks = rawLeaks.compactMap(\.leak)

        let rawStrengths = (try? c.decode([String].self, forKey: .strengths)) ?? []
        self.strengths = rawStrengths
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let rawActions = (try? c.decode([String].self, forKey: .actionItems))
            ?? (try? c.decode([String].self, forKey: .actionItemsSnake))
            ?? []
        self.actionItems = rawActions
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}
