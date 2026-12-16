import Foundation

// MARK: - Unified LLM Request / Response / Error Models

struct LLMRequest: Sendable {
    let provider: AIProvider
    let model: String
    let apiKey: String
    let systemPrompt: String
    let userPrompt: String
    let expectJSON: Bool
    let maxTokens: Int
    let temperature: Double?

    init(provider: AIProvider,
         model: String,
         apiKey: String,
         systemPrompt: String,
         userPrompt: String,
         expectJSON: Bool = true,
         maxTokens: Int = 2048,
         temperature: Double? = 0.2) {
        self.provider = provider
        self.model = model
        self.apiKey = apiKey
        self.systemPrompt = systemPrompt
        self.userPrompt = userPrompt
        self.expectJSON = expectJSON
        self.maxTokens = maxTokens
        self.temperature = temperature
    }
}

struct LLMResponse: Sendable {
    let text: String
    let provider: AIProvider
    let model: String
    let inputTokens: Int?
    let outputTokens: Int?

    init(text: String,
         provider: AIProvider,
         model: String,
         inputTokens: Int? = nil,
         outputTokens: Int? = nil) {
        self.text = text
        self.provider = provider
        self.model = model
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
    }
}

enum AIError: Error, LocalizedError, Equatable, Sendable {
    case missingAPIKey(AIProvider)
    case unauthorized(String)
    case rateLimited(retryAfter: Int?)
    case modelNotFound(String)
    case badRequest(String)
    case serverError(Int, String)
    case blocked(String)
    case decoding(String)
    case network(String)

    var errorDescription: String? {
        switch self {
        case .missingAPIKey(let provider):
            return "Add your \(provider.title) API key in Settings to use AI Council."
        case .unauthorized(let detail):
            return detail.isEmpty ? "API key was rejected (unauthorized)." : "Unauthorized: \(detail)"
        case .rateLimited(let retryAfter):
            if let retryAfter {
                return "AI provider rate limit reached. Try again in \(retryAfter)s."
            }
            return "AI provider rate limit reached. Try again shortly."
        case .modelNotFound(let detail):
            return detail.isEmpty ? "Selected AI model was not found." : "Model not found: \(detail)"
        case .badRequest(let detail):
            return detail.isEmpty ? "Invalid AI request." : "Bad request: \(detail)"
        case .serverError(let code, let detail):
            return detail.isEmpty ? "AI provider error (HTTP \(code))." : "AI provider error (HTTP \(code)): \(detail)"
        case .blocked(let reason):
            return reason.isEmpty ? "Response was blocked by provider safety filters." : "Blocked: \(reason)"
        case .decoding(let detail):
            return detail.isEmpty ? "Could not decode structured AI response." : "Decode error: \(detail)"
        case .network(let detail):
            return detail.isEmpty ? "Network error while contacting AI provider." : "Network error: \(detail)"
        }
    }
}

// MARK: - Balanced JSON Extractor

enum JSONExtractor {
    private struct FencedBlock {
        let isJSONTagged: Bool
        let content: String
        let sourceRange: Range<String.Index>
    }

    /// Strips markdown code fences if present and extracts the outermost balanced `{...}` JSON object,
    /// properly tracking JSON string literals and backslash escapes so braces inside strings never confuse depth.
    static func extractObject(from raw: String) -> Data? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 1. If the payload begins directly with `{`, try parsing a valid outermost JSON object from index 0
        //    so literal triple-backticks inside JSON string values are never mistaken for markdown fences.
        if trimmed.hasPrefix("{"), let direct = scanBalancedObject(in: trimmed, onlyAtStart: true) {
            return direct
        }

        // 2. Extract ALL fenced code blocks (single-line and multi-line), preferring `json`-tagged blocks first.
        //    Skip any fence whose range starts strictly inside a valid enclosing JSON object
        //    (e.g. prose + unfenced JSON containing literal ```{}``` or ```json inside a string value).
        let blocks = extractFencedBlocks(from: trimmed)
        let outerMatch = blocks.isEmpty ? nil : scanBalancedObjectWithRange(in: trimmed)

        func isFalseInnerFence(_ block: FencedBlock) -> Bool {
            guard let outerRange = outerMatch?.1 else { return false }
            return outerRange.lowerBound < block.sourceRange.lowerBound
                && block.sourceRange.lowerBound < outerRange.upperBound
        }

        for block in blocks where block.isJSONTagged && !isFalseInnerFence(block) {
            if let data = scanBalancedObject(in: block.content) {
                return data
            }
        }
        for block in blocks where !block.isJSONTagged && !isFalseInnerFence(block) {
            if let data = scanBalancedObject(in: block.content) {
                return data
            }
        }

        // 3. Fallback: scan the full text for the first valid outermost balanced `{...}` JSON object.
        return outerMatch?.0 ?? scanBalancedObject(in: trimmed)
    }

    private static func extractFencedBlocks(from text: String) -> [FencedBlock] {
        var blocks: [FencedBlock] = []
        var cursor = text.startIndex

        while cursor < text.endIndex,
              let openRange = text.range(of: "```", range: cursor..<text.endIndex) {
            let afterOpen = openRange.upperBound
            guard afterOpen < text.endIndex else { break }

            let newlineIdx = text[afterOpen...].firstIndex(where: \.isNewline)
            let lineEnd = newlineIdx ?? text.endIndex

            // Single-line fence path 1: if the line immediately begins with an optional language tag
            // and a valid balanced JSON object, scan that JSON object directly (tracking string literals
            // so embedded ```x``` inside strings never split the fence, and never swallowing a second
            // inline fence later on the same line).
            let (singleIsJSON, candidateStart) = parseSingleLineCandidate(in: text, range: afterOpen..<lineEnd)
            if candidateStart < lineEnd,
               text[candidateStart] == "{",
               let (_, objRange) = scanBalancedObjectWithRange(in: text, range: candidateStart..<lineEnd, onlyAtStart: true) {
                var afterSpaces = objRange.upperBound
                while afterSpaces < lineEnd && (text[afterSpaces] == " " || text[afterSpaces] == "\t") {
                    afterSpaces = text.index(after: afterSpaces)
                }
                let blockEnd: String.Index
                if text[afterSpaces..<lineEnd].hasPrefix("```") {
                    blockEnd = text.index(afterSpaces, offsetBy: 3)
                } else if let closeRange = text.range(of: "```", range: afterSpaces..<lineEnd) {
                    blockEnd = closeRange.upperBound
                } else {
                    blockEnd = objRange.upperBound
                }
                blocks.append(FencedBlock(
                    isJSONTagged: singleIsJSON,
                    content: String(text[candidateStart..<objRange.upperBound]),
                    sourceRange: openRange.lowerBound..<blockEnd
                ))
                cursor = blockEnd
                continue
            }

            // Single-line fence path 2: forward search for a closing ``` on the same line so short
            // non-JSON inline spans (e.g. ```{```) close immediately and never swallow a later
            // ```json {...}``` fence on the same line.
            if let closeRange = text.range(of: "```", range: afterOpen..<lineEnd) {
                let rawInner = String(text[afterOpen..<closeRange.lowerBound])
                    .trimmingCharacters(in: .whitespaces)
                let (isJSON, content) = parseSingleLineFenceBody(rawInner)
                if !content.isEmpty {
                    blocks.append(FencedBlock(
                        isJSONTagged: isJSON,
                        content: content,
                        sourceRange: openRange.lowerBound..<closeRange.upperBound
                    ))
                }
                cursor = closeRange.upperBound
                continue
            }

            // Unclosed single-line fence at EOF (no newline and no closing ```).
            guard let nl = newlineIdx else {
                let rawInner = String(text[afterOpen..<text.endIndex])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let (isJSON, content) = parseSingleLineFenceBody(rawInner)
                if !content.isEmpty {
                    blocks.append(FencedBlock(
                        isJSONTagged: isJSON,
                        content: content,
                        sourceRange: openRange.lowerBound..<text.endIndex
                    ))
                }
                break
            }

            // Multi-line fence: strip language tag line through the first newline, unless a JSON-tagged
            // fence begins its opening `{` on the tag line itself (e.g. ```json {\n  "real": 8\n}\n```).
            let tagLine = String(text[afterOpen..<nl])
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let firstTagToken = tagLine.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
            let startsJSONOnTagLine = singleIsJSON && candidateStart < lineEnd && text[candidateStart] == "{"
            let isJSON = startsJSONOnTagLine || firstTagToken == "json" || firstTagToken == "jsonc" || firstTagToken == "json5"

            let afterNewline = text.index(after: nl)
            guard afterNewline < text.endIndex else { break }
            let contentStart = startsJSONOnTagLine ? candidateStart : afterNewline

            // Preserve unclosed EOF fences by slicing through text.endIndex (truncated JSON is still rejected by scanBalancedObject).
            let closeRange = findClosingFence(in: text, from: afterNewline)
            let contentEnd = closeRange?.lowerBound ?? text.endIndex
            let blockEnd = closeRange?.upperBound ?? text.endIndex
            let content = String(text[contentStart..<contentEnd])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !content.isEmpty {
                blocks.append(FencedBlock(
                    isJSONTagged: isJSON,
                    content: content,
                    sourceRange: openRange.lowerBound..<blockEnd
                ))
            }
            guard let closeRange else { break }
            cursor = closeRange.upperBound
        }

        return blocks
    }

    private static func parseSingleLineCandidate(
        in text: String,
        range: Range<String.Index>
    ) -> (isJSONTagged: Bool, candidateStart: String.Index) {
        var idx = range.lowerBound
        while idx < range.upperBound && (text[idx] == " " || text[idx] == "\t") {
            idx = text.index(after: idx)
        }
        guard idx < range.upperBound else { return (false, idx) }
        if text[idx] == "{" {
            return (false, idx)
        }

        for tag in ["jsonc", "json5", "json"] {
            if let tagEnd = text.index(idx, offsetBy: tag.count, limitedBy: range.upperBound),
               String(text[idx..<tagEnd]).lowercased() == tag,
               tagEnd < range.upperBound {
                let nextCh = text[tagEnd]
                if nextCh == " " || nextCh == "\t" || nextCh == "{" {
                    var bodyStart = tagEnd
                    while bodyStart < range.upperBound && (text[bodyStart] == " " || text[bodyStart] == "\t") {
                        bodyStart = text.index(after: bodyStart)
                    }
                    return (true, bodyStart)
                }
            }
        }

        var tokenEnd = idx
        while tokenEnd < range.upperBound {
            let ch = text[tokenEnd]
            if ch == " " || ch == "\t" || ch == "{" || ch == "`" {
                break
            }
            tokenEnd = text.index(after: tokenEnd)
        }
        if tokenEnd > idx && tokenEnd < range.upperBound && (text[tokenEnd] == " " || text[tokenEnd] == "\t") {
            var afterSpace = tokenEnd
            while afterSpace < range.upperBound && (text[afterSpace] == " " || text[afterSpace] == "\t") {
                afterSpace = text.index(after: afterSpace)
            }
            if afterSpace < range.upperBound && text[afterSpace] == "{" {
                return (false, afterSpace)
            }
        }

        return (false, idx)
    }

    private static func parseSingleLineFenceBody(_ rawInner: String) -> (isJSONTagged: Bool, content: String) {
        let lower = rawInner.lowercased()
        for tag in ["jsonc", "json5", "json"] {
            if lower.hasPrefix(tag) {
                let afterTag = rawInner.dropFirst(tag.count)
                if let first = afterTag.first, first.isWhitespace || first == "{" {
                    let cleaned = String(afterTag).trimmingCharacters(in: .whitespaces)
                    return (true, cleaned)
                }
            }
        }
        return (false, rawInner)
    }

    private static func findClosingFence(in text: String, from start: String.Index) -> Range<String.Index>? {
        // Prefer a line-anchored closing ``` so literal ``` inside JSON strings does not prematurely close the fence.
        var firstInlineAtEOL: Range<String.Index>?
        var searchStart = start
        while searchStart < text.endIndex,
              let range = text.range(of: "```", range: searchStart..<text.endIndex) {
            let isAtLineStart: Bool
            if range.lowerBound == start {
                isAtLineStart = true
            } else {
                var idx = text.index(before: range.lowerBound)
                var onlyIndent = true
                while true {
                    let ch = text[idx]
                    if ch.isNewline {
                        break
                    }
                    if ch != " " && ch != "\t" {
                        onlyIndent = false
                        break
                    }
                    if idx == start {
                        break
                    }
                    idx = text.index(before: idx)
                }
                isAtLineStart = onlyIndent
            }

            var after = range.upperBound
            var isAtLineEnd = true
            while after < text.endIndex {
                let ch = text[after]
                if ch.isNewline {
                    break
                }
                if ch != " " && ch != "\t" && ch != "\r" {
                    isAtLineEnd = false
                    break
                }
                after = text.index(after: after)
            }

            if isAtLineStart && isAtLineEnd {
                return range
            }
            if isAtLineEnd && firstInlineAtEOL == nil {
                firstInlineAtEOL = range
            }
            searchStart = range.upperBound
        }

        // Fallback when closing ``` appears inline at the end of a line in a multi-line fence,
        // without splitting on literal ``` embedded mid-line inside a JSON string literal.
        return firstInlineAtEOL
    }

    private static func isValidJSONObject(_ data: Data) -> Bool {
        (try? JSONSerialization.jsonObject(with: data)) is [String: Any]
    }

    private static func scanBalancedObject(in text: String, onlyAtStart: Bool = false) -> Data? {
        scanBalancedObjectWithRange(in: text, onlyAtStart: onlyAtStart)?.0
    }

    private static func scanBalancedObjectWithRange(
        in text: String,
        range: Range<String.Index>? = nil,
        onlyAtStart: Bool = false
    ) -> (Data, Range<String.Index>)? {
        // ASCII structural delimiters (< 0x80) never appear inside UTF-8 continuation bytes (>= 0x80).
        let searchRange = range ?? text.startIndex..<text.endIndex
        let bytes = Array(text[searchRange].utf8)
        let openBrace: UInt8 = 0x7B   // '{'
        let closeBrace: UInt8 = 0x7D  // '}'
        let quote: UInt8 = 0x22       // '"'
        let backslash: UInt8 = 0x5C   // '\\'

        var searchIndex = 0

        while searchIndex < bytes.count {
            let start: Int
            if onlyAtStart {
                guard bytes.first == openBrace else { return nil }
                start = 0
            } else {
                guard let found = bytes[searchIndex...].firstIndex(of: openBrace) else {
                    break
                }
                start = found
            }

            var depth = 0
            var inString = false
            var escaped = false
            var endIndex: Int?

            var i = start
            while i < bytes.count {
                let b = bytes[i]
                if inString {
                    if escaped {
                        escaped = false
                    } else if b == backslash {
                        escaped = true
                    } else if b == quote {
                        inString = false
                    }
                } else {
                    if b == quote {
                        inString = true
                    } else if b == openBrace {
                        depth += 1
                    } else if b == closeBrace {
                        depth -= 1
                        if depth == 0 {
                            endIndex = i
                            break
                        }
                    }
                }
                i += 1
            }

            // Unbalanced / truncated outer object: never silently extract a nested inner object.
            guard let end = endIndex else {
                break
            }

            let candidate = Data(bytes[start...end])
            if isValidJSONObject(candidate) {
                let utf8 = text.utf8
                let startIdx = utf8.index(searchRange.lowerBound, offsetBy: start)
                let endIdx = utf8.index(searchRange.lowerBound, offsetBy: end + 1)
                return (candidate, startIdx..<endIdx)
            }
            if onlyAtStart {
                return nil
            }
            searchIndex = end + 1
        }

        return nil
    }
}

// MARK: - Structured AI Council Response DTOs

struct AIExpertVoteDTO: Codable, Sendable {
    let expert: String
    let score: Double
    let confidence: Double
    let reasons: [String]
    let metrics: [String: String]

    private enum CodingKeys: String, CodingKey {
        case expert, score, confidence, reasons, metrics
    }

    init(expert: String,
         score: Double,
         confidence: Double,
         reasons: [String] = [],
         metrics: [String: String] = [:]) {
        self.expert = expert
        self.score = score
        self.confidence = confidence
        self.reasons = reasons
        self.metrics = metrics
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        expert = try c.decode(String.self, forKey: .expert)
        if let d = try? c.decode(Double.self, forKey: .score) {
            score = d
        } else if let s = try? c.decode(String.self, forKey: .score), let d = Double(s) {
            score = d
        } else {
            throw DecodingError.dataCorruptedError(forKey: .score, in: c, debugDescription: "Invalid numeric score")
        }
        if let d = try? c.decode(Double.self, forKey: .confidence) {
            confidence = d
        } else if let s = try? c.decode(String.self, forKey: .confidence), let d = Double(s) {
            confidence = d
        } else {
            confidence = 0.5
        }
        reasons = (try? c.decode([String].self, forKey: .reasons)) ?? []
        if let dict = try? c.decode([String: String].self, forKey: .metrics) {
            metrics = dict
        } else if let rawMetrics = try? c.decode([String: FlexibleMetricValue].self, forKey: .metrics) {
            metrics = rawMetrics.mapValues(\.stringValue)
        } else {
            metrics = [:]
        }
    }
}

private enum FlexibleMetricValue: Decodable {
    case string(String)
    case number(Double)
    case bool(Bool)

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) {
            self = .string(s)
        } else if let b = try? c.decode(Bool.self) {
            self = .bool(b)
        } else if let d = try? c.decode(Double.self) {
            self = .number(d)
        } else {
            self = .string("")
        }
    }

    var stringValue: String {
        switch self {
        case .string(let s): return s
        case .bool(let b): return b ? "true" : "false"
        case .number(let d):
            if d.isFinite && d.rounded() == d && abs(d) < 1e12 {
                return String(Int64(d))
            }
            return String(format: "%.2f", d)
        }
    }
}

struct AIModeratorDTO: Codable, Sendable {
    let synthesis: String
    let keyRisk: String

    private enum CodingKeys: String, CodingKey {
        case synthesis
        case keyRisk
        case keyRiskSnake = "key_risk"
    }

    init(synthesis: String, keyRisk: String) {
        self.synthesis = synthesis
        self.keyRisk = keyRisk
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        synthesis = (try? c.decode(String.self, forKey: .synthesis)) ?? ""
        keyRisk = (try? c.decode(String.self, forKey: .keyRisk))
            ?? (try? c.decode(String.self, forKey: .keyRiskSnake))
            ?? ""
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(synthesis, forKey: .synthesis)
        try c.encode(keyRisk, forKey: .keyRisk)
    }
}

struct AICouncilResponsePayload: Codable, Sendable {
    let votes: [AIExpertVoteDTO]
    let moderator: AIModeratorDTO?

    private enum CodingKeys: String, CodingKey {
        case votes
        case moderator
        case moderatorSynthesis
        case moderatorSynthesisSnake = "moderator_synthesis"
        case synthesis
        case keyRisk
        case keyRiskSnake = "key_risk"
    }

    init(votes: [AIExpertVoteDTO], moderator: AIModeratorDTO?) {
        self.votes = votes
        self.moderator = moderator
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        votes = try c.decode([AIExpertVoteDTO].self, forKey: .votes)
        if let mod = try? c.decode(AIModeratorDTO.self, forKey: .moderator) {
            moderator = mod
        } else {
            let synth = (try? c.decode(String.self, forKey: .moderatorSynthesis))
                ?? (try? c.decode(String.self, forKey: .moderatorSynthesisSnake))
                ?? (try? c.decode(String.self, forKey: .synthesis))
                ?? ""
            let risk = (try? c.decode(String.self, forKey: .keyRisk))
                ?? (try? c.decode(String.self, forKey: .keyRiskSnake))
                ?? ""
            moderator = (!synth.isEmpty || !risk.isEmpty) ? AIModeratorDTO(synthesis: synth, keyRisk: risk) : nil
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(votes, forKey: .votes)
        try c.encodeIfPresent(moderator, forKey: .moderator)
    }
}
