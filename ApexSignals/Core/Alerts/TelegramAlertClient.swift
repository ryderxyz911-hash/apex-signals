import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Telegram Alert Errors

enum TelegramAlertError: Error, LocalizedError, Equatable, Sendable {
    case missingCredentials
    case invalidURL
    case apiError(code: Int, description: String)
    case decoding(String)
    case network(String)

    var errorDescription: String? {
        switch self {
        case .missingCredentials:
            return "Add both Telegram Bot Token and Chat ID in Settings."
        case .invalidURL:
            return "Invalid Telegram Bot API URL (check Bot Token format)."
        case .apiError(let code, let description):
            return description.isEmpty
                ? "Telegram API error (\(code))."
                : "Telegram API error (\(code)): \(description)"
        case .decoding(let detail):
            return detail.isEmpty ? "Could not read Telegram response." : detail
        case .network(let detail):
            return detail.isEmpty ? "Network error while sending Telegram alert." : detail
        }
    }
}

// MARK: - Telegram Bot API Client

struct TelegramAlertClient: Sendable {
    static let maxMessageLength = 4096

    let transport: any HTTPTransport

    init(transport: any HTTPTransport = URLSessionTransport.standard) {
        self.transport = transport
    }

    // MARK: - HTML Escaping & Signal Formatting

    static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    static func formatSignalAlert(_ signal: CouncilSignal) -> String {
        let base = Symbol.base(of: signal.symbol)
        let pairLabel = signal.symbol.uppercased().hasSuffix(Symbol.quote) ? "\(base)/\(Symbol.quote)" : signal.symbol
        let modeLabel = signal.mode == .ai ? "AI Council" : "Quant Council"
        let sideTag: String
        switch signal.side {
        case .long: sideTag = "LONG"
        case .short: sideTag = "SHORT"
        case .neutral: sideTag = signal.isVetoed ? "VETOED (\(signal.proposedSide.label))" : "NEUTRAL"
        }

        var lines: [String] = []
        lines.append("<b>\(escapeHTML(sideTag)) \(escapeHTML(pairLabel))</b> (\(escapeHTML(signal.market.shortLabel)) · \(escapeHTML(signal.timeframe.label)) · \(escapeHTML(modeLabel)))")
        let confPct = signal.confidence.isFinite ? Int(max(0.0, min(100.0, signal.confidence)).rounded()) : 0
        let safeRawScore = signal.rawScore.isFinite ? signal.rawScore : 0.0
        lines.append("Confidence: <b>\(confPct)%</b> · Score: \(String(format: "%+.0f", safeRawScore)) · \(signal.agreeingCount)/\(signal.activeDirectionalVotes.count) aligned")

        if let plan = signal.tradePlan {
            lines.append("")
            lines.append("Entry: <code>\(escapeHTML(Format.price(plan.entry)))</code>")
            lines.append("Stop Loss: <code>\(escapeHTML(Format.price(plan.stopLoss)))</code> (-\(String(format: "%.2f", plan.riskDistancePercent))%)")
            lines.append("TP1: <code>\(escapeHTML(Format.price(plan.tp1)))</code> (\(String(format: "%.2fR", plan.riskRewardTP1)))")
            lines.append("TP2: <code>\(escapeHTML(Format.price(plan.tp2)))</code> (\(String(format: "%.2fR", plan.riskRewardTP2)))")
            lines.append("TP3: <code>\(escapeHTML(Format.price(plan.tp3)))</code> (\(String(format: "%.2fR", plan.riskRewardTP3)))")
            if let spotNote = plan.spotNote, !spotNote.isEmpty {
                lines.append("<i>\(escapeHTML(spotNote))</i>")
            }
        } else {
            lines.append("")
            lines.append("<i>No active trade plan</i>")
        }

        if signal.isVetoed && !signal.vetoReasons.isEmpty {
            let vetoes = signal.vetoReasons.joined(separator: "; ")
            lines.append("Veto: \(escapeHTML(vetoes))")
        }

        let cleanSummary = signal.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanSummary.isEmpty {
            lines.append("")
            lines.append("Summary: \(escapeHTML(cleanSummary))")
        }

        let joined = lines.joined(separator: "\n")
        return truncateHTMLSafely(joined, maxLength: Self.maxMessageLength)
    }

    /// Truncates a Telegram HTML message to `<= maxLength` UTF-16 code units (which also guarantees
    /// `<= maxLength` Swift Characters) without slicing inside an HTML tag (`<...>`) or HTML entity (`&...;`),
    /// and cleanly closes any open formatting tags.
    static func truncateHTMLSafely(_ html: String, maxLength: Int) -> String {
        guard html.utf16.count > maxLength else { return html }
        guard maxLength > 3 else {
            guard maxLength > 0 else { return "" }
            var prefix = ""
            var used = 0
            for ch in html {
                let len = ch.utf16.count
                if used + len > maxLength { break }
                prefix.append(ch)
                used += len
            }
            return prefix
        }

        let chars = Array(html)
        let n = chars.count
        var result = ""
        var resultUTF16Count = 0
        var openTags: [String] = []
        let ellipsis = "..."
        let ellipsisUTF16Count = ellipsis.utf16.count

        func closingSuffix(for stack: [String]) -> String {
            stack.reversed().map { "</\($0)>" }.joined()
        }

        var i = 0
        while i < n {
            let ch = chars[i]

            // Handle HTML tag atomically
            if ch == "<", let closeIdx = chars[i...].firstIndex(of: ">") {
                let tagToken = String(chars[i...closeIdx])
                let inner = String(chars[(i + 1)..<closeIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
                var nextStack = openTags
                if inner.hasPrefix("/") {
                    let tagName = String(inner.dropFirst()).lowercased()
                    if let lastIdx = nextStack.lastIndex(of: tagName) {
                        nextStack.remove(at: lastIdx)
                    }
                } else if !inner.hasSuffix("/") {
                    let tagName = inner.split(whereSeparator: \.isWhitespace).first.map(String.init)?.lowercased() ?? ""
                    if !tagName.isEmpty {
                        nextStack.append(tagName)
                    }
                }
                let tagUTF16Len = tagToken.utf16.count
                let projectedLen = resultUTF16Count + tagUTF16Len + ellipsisUTF16Count + closingSuffix(for: nextStack).utf16.count
                if projectedLen > maxLength {
                    break
                }
                result.append(tagToken)
                resultUTF16Count += tagUTF16Len
                openTags = nextStack
                i = closeIdx + 1
                continue
            }

            // Handle HTML entity atomically (e.g. &amp;, &lt;, &gt;, &#39;)
            if ch == "&", let semiIdx = chars[i..<min(n, i + 12)].firstIndex(of: ";") {
                let entityToken = String(chars[i...semiIdx])
                let entityUTF16Len = entityToken.utf16.count
                let projectedLen = resultUTF16Count + entityUTF16Len + ellipsisUTF16Count + closingSuffix(for: openTags).utf16.count
                if projectedLen > maxLength {
                    break
                }
                result.append(entityToken)
                resultUTF16Count += entityUTF16Len
                i = semiIdx + 1
                continue
            }

            let chUTF16Len = ch.utf16.count
            let projectedLen = resultUTF16Count + chUTF16Len + ellipsisUTF16Count + closingSuffix(for: openTags).utf16.count
            if projectedLen > maxLength {
                break
            }
            result.append(ch)
            resultUTF16Count += chUTF16Len
            i += 1
        }

        let suffix = ellipsis + closingSuffix(for: openTags)
        let suffixUTF16Count = suffix.utf16.count
        if resultUTF16Count + suffixUTF16Count <= maxLength {
            return result + suffix
        }
        let budget = max(0, maxLength - suffixUTF16Count)
        var trimmed = ""
        var used = 0
        for ch in result {
            let len = ch.utf16.count
            if used + len > budget { break }
            trimmed.append(ch)
            used += len
        }
        return trimmed + suffix
    }

    // MARK: - Bot API Requests

    func sendMessage(botToken: String, chatId: String, htmlText: String) async throws -> Int {
        let token = botToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let chat = chatId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, !chat.isEmpty else {
            throw TelegramAlertError.missingCredentials
        }
        guard !token.contains(where: { $0.isWhitespace || $0 == "/" || $0 == "?" || $0 == "#" }),
              let url = URL(string: "https://api.telegram.org/bot\(token)/sendMessage") else {
            throw TelegramAlertError.invalidURL
        }

        let safeText = Self.truncateHTMLSafely(htmlText, maxLength: Self.maxMessageLength)
        let payload: [String: Any] = [
            "chat_id": chat,
            "text": safeText,
            "parse_mode": "HTML",
            "link_preview_options": ["is_disabled": true]
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [])
        } catch {
            throw TelegramAlertError.decoding("Failed to encode Telegram message payload.")
        }

        let data: Data
        let statusCode: Int
        do {
            (data, statusCode) = try await transport.send(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw TelegramAlertError.network(Self.redact(error.localizedDescription, token: token))
        }

        let root = jsonObject(data)
        let isOK = (root?["ok"] as? Bool) ?? false

        if !(200..<300).contains(statusCode) || !isOK {
            let errCode = Self.optInt(root?["error_code"]) ?? statusCode
            let fullDesc: String
            if let jsonDesc = root?["description"] as? String {
                fullDesc = jsonDesc
            } else if !data.isEmpty {
                let slice = LLMClient.leadingNonWhitespaceSlice(of: data, maxBytes: 65_536)
                fullDesc = slice.isEmpty
                    ? "Telegram request failed"
                    : (String(data: slice, encoding: .utf8) ?? String(decoding: slice, as: UTF8.self))
            } else {
                fullDesc = "Telegram request failed"
            }
            // ALWAYS redact bot token BEFORE truncating to 300 chars so tokens straddling the boundary cannot leak!
            var safeDesc = Self.redact(fullDesc, token: token)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if safeDesc.isEmpty {
                safeDesc = "Telegram request failed"
            }
            if safeDesc.count > 300 {
                safeDesc = String(safeDesc.prefix(300)) + "..."
            }
            throw TelegramAlertError.apiError(code: errCode, description: safeDesc)
        }

        guard let result = root?["result"] as? [String: Any],
              let messageId = Self.optInt(result["message_id"]) else {
            throw TelegramAlertError.decoding("Telegram response missing message_id.")
        }
        return messageId
    }

    func sendSignal(_ signal: CouncilSignal, botToken: String, chatId: String) async throws -> Int {
        let html = Self.formatSignalAlert(signal)
        return try await sendMessage(botToken: botToken, chatId: chatId, htmlText: html)
    }

    func sendTestMessage(botToken: String, chatId: String) async throws -> Int {
        let html = "<b>Apex Signals</b>\nTelegram signal alerts are connected and ready."
        return try await sendMessage(botToken: botToken, chatId: chatId, htmlText: html)
    }

    // MARK: - Helpers

    private static let rfc3986Unreserved: CharacterSet = {
        var cs = CharacterSet.alphanumerics
        cs.insert(charactersIn: "-._~")
        return cs
    }()

    static func redact(_ text: String, token: String) -> String {
        guard !token.isEmpty else { return text }

        var tokenVariants: [(value: String, matchPercentCaseInsensitively: Bool)] = [(token, false)]
        func appendUnique(_ value: String?, isEncoded: Bool) {
            guard let value, !value.isEmpty else { return }
            let usePercentRegex = isEncoded && value.contains("%")
            if let existingIdx = tokenVariants.firstIndex(where: { $0.value == value }) {
                if usePercentRegex && !tokenVariants[existingIdx].matchPercentCaseInsensitively {
                    tokenVariants[existingIdx] = (value, true)
                }
                return
            }
            tokenVariants.append((value, usePercentRegex))
        }

        appendUnique(token.addingPercentEncoding(withAllowedCharacters: Self.rfc3986Unreserved), isEncoded: true)
        appendUnique(token.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed), isEncoded: true)
        appendUnique(token.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed), isEncoded: true)

        var comps = URLComponents()
        comps.queryItems = [URLQueryItem(name: "k", value: token)]
        if let encodedQuery = comps.percentEncodedQuery, encodedQuery.hasPrefix("k=") {
            appendUnique(String(encodedQuery.dropFirst(2)), isEncoded: true)
        }

        tokenVariants.sort { $0.value.count > $1.value.count }

        var out = text
        for variant in tokenVariants {
            if variant.matchPercentCaseInsensitively {
                let pattern = "bot" + LLMClient.percentCaseInsensitivePattern(for: variant.value)
                out = out.replacingOccurrences(of: pattern, with: "bot[REDACTED]", options: .regularExpression)
            } else {
                out = out.replacingOccurrences(of: "bot\(variant.value)", with: "bot[REDACTED]")
            }
        }
        for variant in tokenVariants {
            if variant.matchPercentCaseInsensitively {
                let pattern = LLMClient.percentCaseInsensitivePattern(for: variant.value)
                out = out.replacingOccurrences(of: pattern, with: "[REDACTED]", options: .regularExpression)
            } else {
                out = out.replacingOccurrences(of: variant.value, with: "[REDACTED]")
            }
        }
        return out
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
