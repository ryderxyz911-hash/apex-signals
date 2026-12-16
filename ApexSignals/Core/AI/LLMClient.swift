import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Unified async LLM client supporting Google Gemini, OpenAI, Anthropic Claude, and OpenRouter.
struct LLMClient: Sendable {
    let transport: any HTTPTransport

    init(transport: any HTTPTransport = URLSessionTransport.ai) {
        self.transport = transport
    }

    // MARK: - Public API

    func buildURLRequest(for req: LLMRequest) throws -> URLRequest {
        let apiKey = req.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiKey.isEmpty else {
            throw AIError.missingAPIKey(req.provider)
        }

        let rawModel = req.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawModel.isEmpty else {
            throw AIError.badRequest("Model name cannot be empty.")
        }

        let maxTokens = max(1, req.maxTokens)
        let trimmedSystem = req.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let validTemp: Double? = req.temperature.flatMap { $0.isFinite ? $0 : nil }

        switch req.provider {
        case .gemini:
            let cleanModel = Self.stripGeminiModelPrefix(rawModel)
            guard !cleanModel.isEmpty else {
                throw AIError.badRequest("Gemini model name cannot be empty.")
            }
            var allowed = CharacterSet.urlPathAllowed
            allowed.remove(charactersIn: "/?#&")
            guard let encodedModel = cleanModel.addingPercentEncoding(withAllowedCharacters: allowed),
                  let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(encodedModel):generateContent") else {
                throw AIError.badRequest("Invalid Gemini model identifier.")
            }

            var generationConfig: [String: Any] = [
                "maxOutputTokens": maxTokens
            ]
            if req.expectJSON {
                generationConfig["responseMimeType"] = "application/json"
            }
            if let temp = validTemp {
                generationConfig["temperature"] = temp
            }

            var body: [String: Any] = [
                "contents": [
                    [
                        "role": "user",
                        "parts": [["text": req.userPrompt]]
                    ]
                ],
                "generationConfig": generationConfig
            ]
            if !trimmedSystem.isEmpty {
                body["systemInstruction"] = [
                    "parts": [["text": trimmedSystem]]
                ]
            }

            var urlReq = URLRequest(url: url)
            urlReq.httpMethod = "POST"
            urlReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            urlReq.setValue("application/json", forHTTPHeaderField: "Accept")
            urlReq.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
            urlReq.httpBody = try encodeJSON(body)
            return urlReq

        case .openai:
            guard let url = URL(string: "https://api.openai.com/v1/chat/completions") else {
                throw AIError.badRequest("Invalid OpenAI endpoint URL.")
            }

            var messages: [[String: Any]] = []
            if !trimmedSystem.isEmpty {
                messages.append(["role": "system", "content": trimmedSystem])
            }
            messages.append(["role": "user", "content": req.userPrompt])

            var body: [String: Any] = [
                "model": rawModel,
                "messages": messages,
                "max_completion_tokens": maxTokens
            ]
            if req.expectJSON {
                body["response_format"] = ["type": "json_object"]
            }
            if !Self.isOpenAIReasoningModel(rawModel), let temp = validTemp {
                body["temperature"] = temp
            }

            var urlReq = URLRequest(url: url)
            urlReq.httpMethod = "POST"
            urlReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            urlReq.setValue("application/json", forHTTPHeaderField: "Accept")
            urlReq.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            urlReq.httpBody = try encodeJSON(body)
            return urlReq

        case .anthropic:
            guard let url = URL(string: "https://api.anthropic.com/v1/messages") else {
                throw AIError.badRequest("Invalid Anthropic endpoint URL.")
            }

            var body: [String: Any] = [
                "model": rawModel,
                "max_tokens": maxTokens,
                "messages": [
                    ["role": "user", "content": req.userPrompt]
                ]
            ]
            if !trimmedSystem.isEmpty {
                body["system"] = trimmedSystem
            }
            if let temp = validTemp {
                body["temperature"] = temp
            }

            var urlReq = URLRequest(url: url)
            urlReq.httpMethod = "POST"
            urlReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            urlReq.setValue("application/json", forHTTPHeaderField: "Accept")
            urlReq.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            urlReq.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            urlReq.httpBody = try encodeJSON(body)
            return urlReq

        case .openrouter:
            guard let url = URL(string: "https://openrouter.ai/api/v1/chat/completions") else {
                throw AIError.badRequest("Invalid OpenRouter endpoint URL.")
            }

            var messages: [[String: Any]] = []
            if !trimmedSystem.isEmpty {
                messages.append(["role": "system", "content": trimmedSystem])
            }
            messages.append(["role": "user", "content": req.userPrompt])

            var body: [String: Any] = [
                "model": rawModel,
                "messages": messages,
                "max_tokens": maxTokens
            ]
            if let temp = validTemp {
                body["temperature"] = temp
            }

            var urlReq = URLRequest(url: url)
            urlReq.httpMethod = "POST"
            urlReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            urlReq.setValue("application/json", forHTTPHeaderField: "Accept")
            urlReq.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            urlReq.setValue("https://github.com/ryderxyz911-hash/apex-signals", forHTTPHeaderField: "HTTP-Referer")
            urlReq.setValue("Apex Signals", forHTTPHeaderField: "X-Title")
            urlReq.httpBody = try encodeJSON(body)
            return urlReq
        }
    }

    func parseResponse(data: Data, statusCode: Int, provider: AIProvider, model: String) throws -> LLMResponse {
        try parseResponse(data: data, statusCode: statusCode, provider: provider, model: model, secretToRedact: "")
    }

    func parseResponse(data: Data, statusCode: Int, provider: AIProvider, model: String, secretToRedact: String) throws -> LLMResponse {
        let root = jsonObject(data)

        if !(200..<300).contains(statusCode) {
            throw Self.mapHTTPError(statusCode: statusCode, root: root, data: data, provider: provider, secretToRedact: secretToRedact)
        }

        guard let root else {
            throw AIError.decoding("Invalid JSON response from \(provider.title).")
        }

        switch provider {
        case .gemini:
            return try parseGemini(root: root, model: model)
        case .openai:
            return try parseOpenAI(root: root, model: model)
        case .anthropic:
            return try parseAnthropic(root: root, model: model)
        case .openrouter:
            return try parseOpenRouter(root: root, statusCode: statusCode, model: model)
        }
    }

    func complete(_ req: LLMRequest) async throws -> LLMResponse {
        let trimmedKey = req.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let urlRequest = try buildURLRequest(for: req)

        let data: Data
        let statusCode: Int
        do {
            (data, statusCode) = try await transport.send(urlRequest)
        } catch is CancellationError {
            throw CancellationError()
        } catch let aiErr as AIError {
            throw Self.redact(aiErr, secret: trimmedKey)
        } catch {
            throw AIError.network(Self.redact(error.localizedDescription, secret: trimmedKey))
        }

        do {
            return try parseResponse(data: data, statusCode: statusCode, provider: req.provider, model: req.model, secretToRedact: trimmedKey)
        } catch let aiErr as AIError {
            throw Self.redact(aiErr, secret: trimmedKey)
        } catch {
            throw AIError.decoding(Self.redact(error.localizedDescription, secret: trimmedKey))
        }
    }

    // MARK: - Provider Parsers

    private func parseGemini(root: [String: Any], model: String) throws -> LLMResponse {
        if let errorObj = root["error"], !(errorObj is NSNull) {
            let (code, message) = Self.extractErrorDetails(from: errorObj, fallbackCode: 500)
            throw Self.mapStatusOrCode(code: code, message: message, root: root)
        }

        if let feedback = root["promptFeedback"] as? [String: Any],
           let blockReason = feedback["blockReason"] as? String,
           !blockReason.isEmpty,
           blockReason != "BLOCK_REASON_UNSPECIFIED" {
            throw AIError.blocked("Gemini blocked prompt: \(blockReason)")
        }

        guard let candidates = root["candidates"] as? [[String: Any]], let first = candidates.first else {
            throw AIError.decoding("Gemini returned no candidates.")
        }

        if let finishReason = first["finishReason"] as? String {
            let blockedReasons: Set<String> = ["SAFETY", "RECITATION", "PROHIBITED_CONTENT", "BLOCKLIST", "SPII"]
            if blockedReasons.contains(finishReason.uppercased()) {
                throw AIError.blocked("Gemini blocked response: \(finishReason)")
            }
        }

        guard let content = first["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]] else {
            throw AIError.decoding("Gemini candidate contained no content parts.")
        }

        var textChunks: [String] = []
        for part in parts {
            if let isThought = part["thought"] as? Bool, isThought {
                continue
            }
            if let isThoughtNum = part["thought"] as? NSNumber, isThoughtNum.boolValue {
                continue
            }
            if let text = part["text"] as? String {
                textChunks.append(text)
            }
        }

        let combined = textChunks.joined()
        guard !combined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIError.decoding("Gemini returned empty response text.")
        }

        let usage = root["usageMetadata"] as? [String: Any]
        let inputTokens = Self.optInt(usage?["promptTokenCount"])
        let outputTokens = Self.optInt(usage?["candidatesTokenCount"])

        return LLMResponse(
            text: combined,
            provider: .gemini,
            model: Self.stripGeminiModelPrefix(model.trimmingCharacters(in: .whitespacesAndNewlines)),
            inputTokens: inputTokens,
            outputTokens: outputTokens
        )
    }

    private func parseOpenAI(root: [String: Any], model: String) throws -> LLMResponse {
        if let errorObj = root["error"], !(errorObj is NSNull) {
            let (code, message) = Self.extractErrorDetails(from: errorObj, fallbackCode: 500)
            throw Self.mapStatusOrCode(code: code, message: message, root: root)
        }

        guard let choices = root["choices"] as? [[String: Any]], let first = choices.first else {
            throw AIError.decoding("OpenAI returned no choices.")
        }

        if let finishReason = first["finish_reason"] as? String,
           finishReason.lowercased() == "content_filter" {
            throw AIError.blocked("OpenAI content filter blocked response.")
        }

        guard let message = first["message"] as? [String: Any] else {
            throw AIError.decoding("OpenAI choice missing message object.")
        }

        if let refusal = message["refusal"] as? String,
           !refusal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw AIError.blocked(refusal)
        }

        let text = Self.extractChatMessageText(message["content"])
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIError.decoding("OpenAI returned empty content.")
        }

        let usage = root["usage"] as? [String: Any]
        let inputTokens = Self.optInt(usage?["prompt_tokens"])
        let outputTokens = Self.optInt(usage?["completion_tokens"])

        return LLMResponse(
            text: text,
            provider: .openai,
            model: (root["model"] as? String) ?? model,
            inputTokens: inputTokens,
            outputTokens: outputTokens
        )
    }

    private func parseAnthropic(root: [String: Any], model: String) throws -> LLMResponse {
        let hasError = root["error"].map { !($0 is NSNull) } ?? false
        if (root["type"] as? String) == "error" || hasError {
            let errorDict = root["error"] as? [String: Any]
            let errType = (errorDict?["type"] as? String) ?? ""
            let msg = (errorDict?["message"] as? String) ?? "Anthropic error"
            if errType == "overloaded_error" {
                throw AIError.serverError(529, msg)
            }
            if errType == "authentication_error" || errType == "permission_error" {
                throw AIError.unauthorized(msg)
            }
            if errType == "rate_limit_error" {
                throw AIError.rateLimited(retryAfter: Self.extractRetryAfter(from: msg, root: root))
            }
            if errType == "not_found_error" {
                throw AIError.modelNotFound(msg)
            }
            if errType == "invalid_request_error" {
                throw AIError.badRequest(msg)
            }
            throw AIError.serverError(500, msg)
        }

        if let stopReason = root["stop_reason"] as? String,
           stopReason.lowercased() == "refusal" {
            throw AIError.blocked("Anthropic refused the request.")
        }

        guard let blocks = root["content"] as? [[String: Any]] else {
            throw AIError.decoding("Anthropic response missing content blocks.")
        }

        let combined = blocks.compactMap { block -> String? in
            guard (block["type"] as? String) == "text" else { return nil }
            return block["text"] as? String
        }.joined()

        guard !combined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIError.decoding("Anthropic returned no text content blocks.")
        }

        let usage = root["usage"] as? [String: Any]
        let inputTokens = Self.optInt(usage?["input_tokens"])
        let outputTokens = Self.optInt(usage?["output_tokens"])

        return LLMResponse(
            text: combined,
            provider: .anthropic,
            model: (root["model"] as? String) ?? model,
            inputTokens: inputTokens,
            outputTokens: outputTokens
        )
    }

    private func parseOpenRouter(root: [String: Any], statusCode: Int, model: String) throws -> LLMResponse {
        // OpenRouter can return HTTP 200 with a root `"error"` object when an upstream provider fails.
        if let errorObj = root["error"], !(errorObj is NSNull) {
            let (code, message) = Self.extractErrorDetails(from: errorObj, fallbackCode: statusCode == 200 ? 502 : statusCode)
            throw Self.mapStatusOrCode(code: code, message: message, root: root)
        }

        guard let choices = root["choices"] as? [[String: Any]], let first = choices.first else {
            throw AIError.decoding("OpenRouter returned no choices.")
        }

        if let finishReason = first["finish_reason"] as? String,
           finishReason.lowercased() == "content_filter" {
            throw AIError.blocked("OpenRouter upstream content filter blocked response.")
        }

        guard let message = first["message"] as? [String: Any] else {
            throw AIError.decoding("OpenRouter choice missing message object.")
        }

        if let refusal = message["refusal"] as? String,
           !refusal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw AIError.blocked(refusal)
        }

        let text = Self.extractChatMessageText(message["content"])
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIError.decoding("OpenRouter returned empty content.")
        }

        let usage = root["usage"] as? [String: Any]
        let inputTokens = Self.optInt(usage?["prompt_tokens"])
        let outputTokens = Self.optInt(usage?["completion_tokens"])

        return LLMResponse(
            text: text,
            provider: .openrouter,
            model: (root["model"] as? String) ?? model,
            inputTokens: inputTokens,
            outputTokens: outputTokens
        )
    }

    // MARK: - Helpers

    static func stripGeminiModelPrefix(_ model: String) -> String {
        if model.lowercased().hasPrefix("models/") {
            return String(model.dropFirst("models/".count))
        }
        return model
    }

    static func isOpenAIReasoningModel(_ model: String) -> Bool {
        let lower = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.hasPrefix("o1")
            || lower.hasPrefix("o3")
            || lower.hasPrefix("o4")
            || lower.hasPrefix("gpt-5")
    }

    private static let rfc3986Unreserved: CharacterSet = {
        var cs = CharacterSet.alphanumerics
        cs.insert(charactersIn: "-._~")
        return cs
    }()

    private static func isHexScalar(_ s: UnicodeScalar) -> Bool {
        let v = s.value
        return (v >= 48 && v <= 57) || (v >= 65 && v <= 70) || (v >= 97 && v <= 102)
    }

    /// Builds a regex pattern matching `candidate` literally (case-sensitive), except that
    /// percent-encoded hex escapes (`%XX`) match case-insensitively (e.g. `%3D` matches `%3d`).
    static func percentCaseInsensitivePattern(for candidate: String) -> String {
        let scalars = Array(candidate.unicodeScalars)
        var pattern = ""
        pattern.reserveCapacity(candidate.count * 2)
        var i = 0
        while i < scalars.count {
            if i + 2 < scalars.count,
               scalars[i] == "%",
               isHexScalar(scalars[i + 1]),
               isHexScalar(scalars[i + 2]) {
                pattern.append("%")
                pattern.append(hexCharClass(scalars[i + 1]))
                pattern.append(hexCharClass(scalars[i + 2]))
                i += 3
            } else {
                pattern.append(NSRegularExpression.escapedPattern(for: String(scalars[i])))
                i += 1
            }
        }
        return pattern
    }

    private static func hexCharClass(_ s: UnicodeScalar) -> String {
        let v = s.value
        if v >= 65 && v <= 70, let lower = UnicodeScalar(v + 32) {
            return "[\(s)\(lower)]"
        }
        if v >= 97 && v <= 102, let upper = UnicodeScalar(v - 32) {
            return "[\(upper)\(s)]"
        }
        return String(s)
    }

    /// Drops leading whitespace bytes before taking a bounded prefix so leading-whitespace padding
    /// cannot push a secret across the 64KB decode boundary before redaction and trimming.
    static func leadingNonWhitespaceSlice(of data: Data, maxBytes: Int = 65_536) -> Data {
        guard maxBytes > 0, !data.isEmpty else { return Data() }
        let wsSet = CharacterSet.whitespacesAndNewlines
        var remaining = data[...]
        while !remaining.isEmpty {
            remaining = remaining.drop(while: { $0 == 0x20 || $0 == 0x09 || $0 == 0x0A || $0 == 0x0D || $0 == 0x0B || $0 == 0x0C })
            guard !remaining.isEmpty else { return Data() }
            let slice = remaining.prefix(maxBytes)
            let decoded = String(data: slice, encoding: .utf8) ?? String(decoding: slice, as: UTF8.self)
            guard let firstNonWS = decoded.unicodeScalars.firstIndex(where: { !wsSet.contains($0) }) else {
                if remaining.count <= maxBytes { return Data() }
                remaining = remaining.dropFirst(maxBytes)
                continue
            }
            let leadingWSBytes = decoded.utf8.distance(from: decoded.startIndex, to: firstNonWS)
            if leadingWSBytes > 0 {
                remaining = remaining.dropFirst(leadingWSBytes)
                continue
            }
            return Data(slice)
        }
        return Data()
    }

    static func redact(_ text: String, secret: String) -> String {
        guard !secret.isEmpty else { return text }

        var candidates: [(value: String, matchPercentCaseInsensitively: Bool)] = [(secret, false)]
        func appendUnique(_ value: String?, isEncoded: Bool) {
            guard let value, !value.isEmpty else { return }
            let usePercentRegex = isEncoded && value.contains("%")
            if let existingIdx = candidates.firstIndex(where: { $0.value == value }) {
                if usePercentRegex && !candidates[existingIdx].matchPercentCaseInsensitively {
                    candidates[existingIdx] = (value, true)
                }
                return
            }
            candidates.append((value, usePercentRegex))
        }

        appendUnique(secret.addingPercentEncoding(withAllowedCharacters: Self.rfc3986Unreserved), isEncoded: true)
        appendUnique(secret.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed), isEncoded: true)

        var comps = URLComponents()
        comps.queryItems = [URLQueryItem(name: "k", value: secret)]
        if let encodedQuery = comps.percentEncodedQuery, encodedQuery.hasPrefix("k=") {
            appendUnique(String(encodedQuery.dropFirst(2)), isEncoded: true)
        }

        // Replace longer encoded variants first so partial matches cannot leave fragments behind.
        candidates.sort { $0.value.count > $1.value.count }

        var out = text
        for candidate in candidates {
            if candidate.matchPercentCaseInsensitively {
                let pattern = percentCaseInsensitivePattern(for: candidate.value)
                out = out.replacingOccurrences(of: pattern, with: "[REDACTED]", options: .regularExpression)
            } else {
                out = out.replacingOccurrences(of: candidate.value, with: "[REDACTED]")
            }
        }
        return out
    }

    private static func redact(_ error: AIError, secret: String) -> AIError {
        guard !secret.isEmpty else { return error }
        switch error {
        case .missingAPIKey(let p): return .missingAPIKey(p)
        case .unauthorized(let m): return .unauthorized(redact(m, secret: secret))
        case .rateLimited(let r): return .rateLimited(retryAfter: r)
        case .modelNotFound(let m): return .modelNotFound(redact(m, secret: secret))
        case .badRequest(let m): return .badRequest(redact(m, secret: secret))
        case .serverError(let c, let m): return .serverError(c, redact(m, secret: secret))
        case .blocked(let m): return .blocked(redact(m, secret: secret))
        case .decoding(let m): return .decoding(redact(m, secret: secret))
        case .network(let m): return .network(redact(m, secret: secret))
        }
    }

    private func encodeJSON(_ object: [String: Any]) throws -> Data {
        do {
            return try JSONSerialization.data(withJSONObject: object, options: [])
        } catch {
            throw AIError.badRequest("Failed to encode request payload.")
        }
    }

    private static func extractChatMessageText(_ content: Any?) -> String {
        if let str = content as? String {
            return str
        }
        if let parts = content as? [[String: Any]] {
            return parts.compactMap { part in
                part["text"] as? String
            }.joined()
        }
        return ""
    }

    private static func extractErrorDetails(from errorObj: Any, fallbackCode: Int) -> (Int, String) {
        if let dict = errorObj as? [String: Any] {
            let code = optInt(dict["code"]) ?? fallbackCode
            let message = (dict["message"] as? String)
                ?? (dict["status"] as? String)
                ?? (dict["type"] as? String)
                ?? ""
            return (code, message)
        }
        if let str = errorObj as? String {
            return (fallbackCode, str)
        }
        return (fallbackCode, "")
    }

    private static func mapHTTPError(statusCode: Int, root: [String: Any]?, data: Data, provider: AIProvider, secretToRedact: String = "") -> AIError {
        var message = ""
        if let root {
            if let errorObj = root["error"], !(errorObj is NSNull) {
                let (_, extracted) = extractErrorDetails(from: errorObj, fallbackCode: statusCode)
                message = extracted
            }
            if message.isEmpty, let m = root["message"] as? String {
                message = m
            }
        }
        if message.isEmpty, !data.isEmpty {
            let slice = leadingNonWhitespaceSlice(of: data, maxBytes: 65_536)
            if !slice.isEmpty {
                let raw = String(data: slice, encoding: .utf8) ?? String(decoding: slice, as: UTF8.self)
                message = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        // ALWAYS redact secrets BEFORE truncating to 300 chars so secrets straddling the boundary cannot leak!
        if !secretToRedact.isEmpty {
            message = redact(message, secret: secretToRedact)
        }
        if message.count > 300 {
            message = String(message.prefix(300)) + "..."
        }
        return mapStatusOrCode(code: statusCode, message: message, root: root)
    }

    private static func mapStatusOrCode(code: Int, message: String, root: [String: Any]?) -> AIError {
        if let errDict = root?["error"] as? [String: Any],
           (errDict["type"] as? String) == "overloaded_error" {
            return .serverError(529, message.isEmpty ? "Provider overloaded" : message)
        }

        switch code {
        case 401, 403:
            return .unauthorized(message)
        case 404:
            return .modelNotFound(message)
        case 429:
            return .rateLimited(retryAfter: extractRetryAfter(from: message, root: root))
        case 400, 422:
            return .badRequest(message)
        case 500...599:
            return .serverError(code, message)
        default:
            return .serverError(code, message)
        }
    }

    private static func extractRetryAfter(from message: String, root: [String: Any]?) -> Int? {
        if let errDict = root?["error"] as? [String: Any] {
            if let v = optInt(errDict["retry_after"]) ?? optInt(errDict["retryAfter"]) {
                return v
            }
            if let metadata = errDict["metadata"] as? [String: Any],
               let v = optInt(metadata["retry_after"]) {
                return v
            }
        }
        if let v = optInt(root?["retry_after"]) {
            return v
        }
        // Best-effort match for "retry in 20s" / "try again in 15 seconds"
        let lower = message.lowercased()
        if let range = lower.range(of: #"in\s+(\d+)\s*(?:s|sec|seconds?)\b"#, options: .regularExpression) {
            let digits = lower[range].filter(\.isNumber)
            if let secs = Int(digits), secs > 0 {
                return secs
            }
        }
        return nil
    }

    private static func optInt(_ any: Any?) -> Int? {
        switch any {
        case let i as Int: return i
        case let n as NSNumber: return n.intValue
        case let s as String: return Int(s)
        default: return nil
        }
    }
}
