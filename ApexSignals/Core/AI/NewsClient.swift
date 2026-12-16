import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(FoundationXML)
import FoundationXML
#endif

// MARK: - Crypto News Models

struct NewsHeadline: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let title: String
    let source: String
    let url: String?
    let publishedAt: Date?
    let currencies: [String]
    let sentimentHint: String?
}

struct NewsFeedResult: Sendable {
    let headlines: [NewsHeadline]
    let sourceName: String
    let warning: String?
}

// MARK: - Crypto News Headlines Client

struct NewsClient: Sendable {
    let transport: any HTTPTransport

    static let coinDeskRSSURL = URL(string: "https://www.coindesk.com/arc/outboundfeeds/rss/?outputType=xml")!
    static let coinTelegraphRSSURL = URL(string: "https://cointelegraph.com/rss")!

    private static let rssAcceptHeader = "application/rss+xml, application/xml, text/xml;q=0.9, */*;q=0.8"

    init(transport: any HTTPTransport = URLSessionTransport.standard) {
        self.transport = transport
    }

    /// Fetches crypto news headlines using CryptoPanic when a token is provided,
    /// falling back automatically to CoinDesk + Cointelegraph RSS feeds.
    /// Never throws; degrades gracefully with a warning when all sources are unavailable.
    func fetchHeadlines(symbol: String, cryptoPanicToken: String? = nil, maxItems: Int = 10) async -> NewsFeedResult {
        guard maxItems > 0 else {
            return NewsFeedResult(headlines: [], sourceName: "None", warning: nil)
        }

        let baseSymbol = Self.normalizedBase(symbol)
        let queryCurrency = Self.stripMultiplierPrefix(baseSymbol)
        let limit = maxItems
        let trimmedToken = cryptoPanicToken?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        var cryptoPanicWarning: String?

        // 1. Primary: CryptoPanic keyed API (when token is configured)
        if !trimmedToken.isEmpty {
            if let url = try? HTTP.url("https://cryptopanic.com/api/v1/posts/", [
                "auth_token": trimmedToken,
                "currencies": queryCurrency,
                "kind": "news",
                "public": "true"
            ]) {
                var req = URLRequest(url: url)
                req.httpMethod = "GET"
                req.setValue("application/json", forHTTPHeaderField: "Accept")

                do {
                    let (data, status) = try await transport.send(req)
                    if (200..<300).contains(status) {
                        let parsed = try Self.parseCryptoPanic(data: data, baseSymbol: baseSymbol)
                        let ranked = Self.deduplicateAndRank(parsed, baseSymbol: baseSymbol, maxItems: limit)
                        if !ranked.isEmpty {
                            return NewsFeedResult(headlines: ranked, sourceName: "CryptoPanic", warning: nil)
                        }
                        cryptoPanicWarning = "CryptoPanic returned no headlines for \(queryCurrency); fell back to RSS."
                    } else {
                        cryptoPanicWarning = "CryptoPanic returned HTTP \(status); fell back to RSS."
                    }
                } catch {
                    let safeErr = Self.redactToken(error.localizedDescription, token: trimmedToken)
                    cryptoPanicWarning = "CryptoPanic failed (\(safeErr)); fell back to RSS."
                }
            }
        }

        // 2. Fallback: CoinDesk + Cointelegraph RSS XML feeds
        let feeds: [(name: String, url: URL)] = [
            ("CoinDesk", Self.coinDeskRSSURL),
            ("Cointelegraph", Self.coinTelegraphRSSURL)
        ]

        var collected: [NewsHeadline] = []
        var succeededSources: [String] = []
        var errors: [String] = []

        for feed in feeds {
            var req = URLRequest(url: feed.url)
            req.httpMethod = "GET"
            req.setValue(Self.rssAcceptHeader, forHTTPHeaderField: "Accept")
            do {
                let (data, status) = try await transport.send(req)
                guard (200..<300).contains(status) else {
                    errors.append("\(feed.name) HTTP \(status)")
                    continue
                }
                let parsed = Self.parseRSS(data: data, sourceName: feed.name, baseSymbol: baseSymbol)
                if !parsed.isEmpty {
                    collected.append(contentsOf: parsed)
                    succeededSources.append(feed.name)
                } else {
                    errors.append("\(feed.name) empty feed")
                }
            } catch {
                let safeErr = Self.redactToken(error.localizedDescription, token: trimmedToken)
                errors.append("\(feed.name) error: \(safeErr)")
            }
        }

        let ranked = Self.deduplicateAndRank(collected, baseSymbol: baseSymbol, maxItems: limit)
        if !ranked.isEmpty {
            let sourceName = succeededSources.joined(separator: " & ") + " RSS"
            let safeWarning = cryptoPanicWarning.map { Self.redactToken($0, token: trimmedToken) }
            return NewsFeedResult(headlines: ranked, sourceName: sourceName, warning: safeWarning)
        }

        var parts: [String] = []
        if let cryptoPanicWarning { parts.append(cryptoPanicWarning) }
        if !errors.isEmpty { parts.append(errors.joined(separator: "; ")) }
        let finalWarning = parts.isEmpty
            ? "No crypto news headlines available."
            : Self.redactToken(parts.joined(separator: " | "), token: trimmedToken)
        return NewsFeedResult(headlines: [], sourceName: "Unavailable", warning: finalWarning)
    }

    // MARK: - CryptoPanic JSON Parser

    static func parseCryptoPanic(data: Data, baseSymbol: String) throws -> [NewsHeadline] {
        guard let root = jsonObject(data),
              let results = root["results"] as? [[String: Any]] else {
            throw APIError.decoding("CryptoPanic")
        }

        let normalizedBase = Self.normalizedBase(baseSymbol)
        var out: [NewsHeadline] = []
        out.reserveCapacity(results.count)

        for item in results {
            guard let rawTitle = item["title"] as? String else { continue }
            let title = cleanWhitespace(decodeHTMLEntities(rawTitle))
            guard !title.isEmpty else { continue }

            let sourceObj = item["source"] as? [String: Any]
            let source = (sourceObj?["title"] as? String)
                ?? (item["domain"] as? String)
                ?? "CryptoPanic"

            let url = item["url"] as? String
            let publishedStr = (item["published_at"] as? String) ?? (item["created_at"] as? String)
            let publishedAt = publishedStr.flatMap(parseISO8601Date)

            var currencies: [String] = []
            if let curList = item["currencies"] as? [[String: Any]] {
                for cur in curList {
                    if let code = cur["code"] as? String, !code.isEmpty {
                        let upper = code.uppercased()
                        if !currencies.contains(upper) {
                            currencies.append(upper)
                        }
                    }
                }
            }
            if currencies.isEmpty && matchesSymbol(title: title, baseSymbol: normalizedBase) {
                currencies.append(normalizedBase)
            }

            let sentimentHint = deriveCryptoPanicSentiment(item["votes"] as? [String: Any])
            let id: String
            if let numId = item["id"] as? Int {
                id = "cp-\(numId)"
            } else if let strId = item["id"] as? String, !strId.isEmpty {
                id = "cp-\(strId)"
            } else {
                id = "cp-\(normalizedTitleKey(title))"
            }

            out.append(NewsHeadline(
                id: id,
                title: title,
                source: source,
                url: url,
                publishedAt: publishedAt,
                currencies: currencies,
                sentimentHint: sentimentHint
            ))
        }

        return out
    }

    // MARK: - RSS / Atom XML Parser (CDATA + Plain Characters)

    static func parseRSS(data: Data, sourceName: String, baseSymbol: String) -> [NewsHeadline] {
        guard !data.isEmpty else { return [] }
        let normalizedBase = Self.normalizedBase(baseSymbol)
        let delegate = RSSXMLDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false
        _ = parser.parse()

        return delegate.items.compactMap { raw in
            let title = cleanWhitespace(decodeHTMLEntities(raw.title))
            guard !title.isEmpty else { return nil }
            let link = cleanWhitespace(raw.link)
            let pubDate = parseRSSDate(cleanWhitespace(raw.pubDate))
            let combinedText = title + " " + raw.categories.joined(separator: " ")
            let currencies = detectCurrencies(in: combinedText, targetBase: normalizedBase)
            let idBase = !raw.guid.isEmpty ? cleanWhitespace(raw.guid) : (!link.isEmpty ? link : normalizedTitleKey(title))

            return NewsHeadline(
                id: "\(sourceName.lowercased())-\(idBase)",
                title: title,
                source: sourceName,
                url: link.isEmpty ? nil : link,
                publishedAt: pubDate,
                currencies: currencies,
                sentimentHint: nil
            )
        }
    }

    // MARK: - Ranking, Deduplication & Matching Helpers

    static func normalizedBase(_ symbol: String) -> String {
        let cleaned = symbol.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return Symbol.base(of: cleaned)
    }

    private static func stripMultiplierPrefix(_ base: String) -> String {
        for prefix in ["1000000", "10000", "1000"] {
            if base.hasPrefix(prefix), base.count > prefix.count {
                let nextIdx = base.index(base.startIndex, offsetBy: prefix.count)
                if !base[nextIdx].isNumber {
                    return String(base[nextIdx...])
                }
            }
        }
        return base
    }

    private static func redactToken(_ text: String, token: String) -> String {
        var out = LLMClient.redact(text, secret: token)
        out = out.replacingOccurrences(
            of: #"auth_token=[^&\s"']+"#,
            with: "auth_token=[REDACTED]",
            options: .regularExpression
        )
        return out
    }

    private static func deduplicateAndRank(_ items: [NewsHeadline], baseSymbol: String, maxItems: Int) -> [NewsHeadline] {
        var seen: Set<String> = []
        var unique: [NewsHeadline] = []
        for item in items {
            let key = normalizedTitleKey(item.title)
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            unique.append(item)
        }

        let target = normalizedBase(baseSymbol)
        let strippedTarget = stripMultiplierPrefix(target)

        func isRelevant(_ h: NewsHeadline) -> Bool {
            if h.currencies.contains(where: { $0.uppercased() == target || $0.uppercased() == strippedTarget }) {
                return true
            }
            return matchesSymbol(title: h.title, baseSymbol: target)
        }

        let sorted = unique.sorted { lhs, rhs in
            let relL = isRelevant(lhs)
            let relR = isRelevant(rhs)
            if relL != relR { return relL && !relR }
            let dateL = lhs.publishedAt ?? .distantPast
            let dateR = rhs.publishedAt ?? .distantPast
            if dateL != dateR { return dateL > dateR }
            return lhs.title < rhs.title
        }

        return Array(sorted.prefix(maxItems))
    }

    private static let coinAliases: [String: [String]] = [
        "BTC": ["bitcoin", "btc"],
        "ETH": ["ethereum", "ether", "eth"],
        "SOL": ["solana", "sol"],
        "BNB": ["binance coin", "bnb"],
        "XRP": ["ripple", "xrp"],
        "ADA": ["cardano", "ada"],
        "DOGE": ["dogecoin", "doge"],
        "AVAX": ["avalanche", "avax"],
        "LINK": ["chainlink", "link"],
        "DOT": ["polkadot", "dot"],
        "TON": ["toncoin", "ton"],
        "SUI": ["sui"],
        "ARB": ["arbitrum", "arb"],
        "OP": ["optimism"],
        "PEPE": ["pepe"],
        "SHIB": ["shiba inu", "shib"],
        "LTC": ["litecoin", "ltc"],
        "BCH": ["bitcoin cash", "bch"],
        "NEAR": ["near protocol", "near"],
        "UNI": ["uniswap", "uni"],
        "APT": ["aptos", "apt"],
        "ATOM": ["cosmos", "atom"],
        "POL": ["polygon", "matic", "pol"],
        "MATIC": ["polygon", "matic"]
    ]

    private static func matchesSymbol(title: String, baseSymbol: String) -> Bool {
        let base = baseSymbol.uppercased()
        let stripped = stripMultiplierPrefix(base)
        let terms = coinAliases[stripped] ?? coinAliases[base] ?? [stripped.lowercased()]
        let lower = title.lowercased()
        for term in terms where !term.isEmpty {
            if containsWord(lower, word: term) {
                return true
            }
        }
        return false
    }

    private static func detectCurrencies(in text: String, targetBase: String) -> [String] {
        var found: [String] = []
        if !targetBase.isEmpty && matchesSymbol(title: text, baseSymbol: targetBase) {
            found.append(targetBase)
        }
        let lower = text.lowercased()
        for (ticker, aliases) in coinAliases.sorted(by: { $0.key < $1.key }) {
            guard !found.contains(ticker) else { continue }
            if aliases.contains(where: { containsWord(lower, word: $0) }) {
                found.append(ticker)
            }
        }
        return found
    }

    private static func containsWord(_ haystack: String, word: String) -> Bool {
        let escaped = NSRegularExpression.escapedPattern(for: word)
        let pattern = "(?<![a-z0-9])\(escaped)(?![a-z0-9])"
        return haystack.range(of: pattern, options: .regularExpression) != nil
    }

    private static func safeVoteCount(_ any: Any?) -> Int {
        let value = num(any)
        guard value.isFinite, value > 0 else { return 0 }
        return Int(min(value, 1_000_000_000).rounded(.towardZero))
    }

    private static func deriveCryptoPanicSentiment(_ votes: [String: Any]?) -> String? {
        guard let votes else { return nil }
        let pos = safeVoteCount(votes["positive"]) + safeVoteCount(votes["liked"]) + safeVoteCount(votes["bullish"])
        let neg = safeVoteCount(votes["negative"]) + safeVoteCount(votes["disliked"]) + safeVoteCount(votes["bearish"])
        if pos == 0 && neg == 0 { return nil }
        if pos > neg * 2 || (pos > neg && neg == 0) { return "bullish" }
        if neg > pos * 2 || (neg > pos && pos == 0) { return "bearish" }
        return "mixed"
    }

    private static func normalizedTitleKey(_ title: String) -> String {
        title.lowercased()
            .unicodeScalars
            .filter { CharacterSet.alphanumerics.contains($0) || $0 == " " }
            .map(String.init)
            .joined()
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static func cleanWhitespace(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func decodeHTMLEntities(_ text: String) -> String {
        var s = text
        let replacements: [(String, String)] = [
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&quot;", "\""),
            ("&apos;", "'"),
            ("&#39;", "'"),
            ("&#x27;", "'"),
            ("&#8217;", "'"),
            ("&#8216;", "'"),
            ("&#8220;", "\""),
            ("&#8221;", "\""),
            ("&#8211;", "-"),
            ("&#8212;", "—"),
            ("&nbsp;", " "),
            ("&amp;", "&")
        ]
        for (entity, value) in replacements {
            s = s.replacingOccurrences(of: entity, with: value)
        }
        return s
    }

    private static func parseISO8601Date(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let withFrac = ISO8601DateFormatter()
        withFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withFrac.date(from: trimmed) { return d }

        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return standard.date(from: trimmed)
    }

    private static func parseRSSDate(_ raw: String) -> Date? {
        guard !raw.isEmpty else { return nil }
        if let iso = parseISO8601Date(raw) { return iso }

        let formats = [
            "EEE, dd MMM yyyy HH:mm:ss Z",
            "EEE, d MMM yyyy HH:mm:ss Z",
            "EEE, dd MMM yyyy HH:mm:ss zzz",
            "EEE, d MMM yyyy HH:mm:ss zzz",
            "dd MMM yyyy HH:mm:ss Z",
            "yyyy-MM-dd'T'HH:mm:ssZ"
        ]
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for fmt in formats {
            formatter.dateFormat = fmt
            if let d = formatter.date(from: raw) {
                return d
            }
        }
        return nil
    }
}

// MARK: - XMLParserDelegate (Handles BOTH foundCharacters and foundCDATA)

private final class RSSXMLDelegate: NSObject, XMLParserDelegate {
    struct RawItem {
        var title: String = ""
        var link: String = ""
        var pubDate: String = ""
        var guid: String = ""
        var categories: [String] = []
    }

    var items: [RawItem] = []

    private var currentItem: RawItem?
    private var currentElement: String = ""
    private var buffer: String = ""

    func parser(_ parser: XMLParser,
                didStartElement elementName: String,
                namespaceURI: String?,
                qualifiedName qName: String?,
                attributes attributeDict: [String: String]) {
        let name = elementName.lowercased()
        currentElement = name
        buffer = ""

        if name == "item" || name == "entry" {
            currentItem = RawItem()
        } else if name == "link", var item = currentItem {
            if let href = attributeDict["href"], !href.isEmpty, item.link.isEmpty {
                item.link = href
                currentItem = item
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard currentItem != nil else { return }
        buffer.append(string)
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        guard currentItem != nil else { return }
        if let str = String(data: CDATABlock, encoding: .utf8) {
            buffer.append(str)
        }
    }

    func parser(_ parser: XMLParser,
                didEndElement elementName: String,
                namespaceURI: String?,
                qualifiedName qName: String?) {
        let name = elementName.lowercased()
        guard var item = currentItem else {
            currentElement = ""
            buffer = ""
            return
        }

        switch name {
        case "title":
            if item.title.isEmpty { item.title = buffer }
        case "link":
            let trimmed = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { item.link = trimmed }
        case "pubdate", "published", "updated", "dc:date":
            if item.pubDate.isEmpty { item.pubDate = buffer }
        case "guid", "id":
            if item.guid.isEmpty { item.guid = buffer }
        case "category":
            let cat = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cat.isEmpty { item.categories.append(cat) }
        case "item", "entry":
            items.append(item)
            currentItem = nil
            currentElement = ""
            buffer = ""
            return
        default:
            break
        }

        currentItem = item
        currentElement = ""
        buffer = ""
    }
}
