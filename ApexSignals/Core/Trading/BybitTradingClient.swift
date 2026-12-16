import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Signed Bybit v5 REST trading client supporting Spot & Linear Perpetuals across Testnet and Live.
struct BybitTradingClient: Sendable {
    static let defaultRecvWindow = "5000"

    let transport: any HTTPTransport
    let nowMs: @Sendable () -> Int64

    init(
        transport: any HTTPTransport = URLSessionTransport(),
        nowMs: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    ) {
        self.transport = transport
        self.nowMs = nowMs
    }

    // MARK: - Endpoints & Pure Signing Helpers

    static func baseURL(environment: TradingEnvironment) -> String {
        switch environment {
        case .testnet, .paper:
            return "https://api-testnet.bybit.com"
        case .live:
            return "https://api.bybit.com"
        }
    }

    /// Computes Bybit v5 HMAC-SHA256 signature over `timestamp + apiKey + recvWindow + payload`.
    static func signPayload(
        timestampMs: Int64,
        apiKey: String,
        recvWindow: String = defaultRecvWindow,
        payload: String,
        apiSecret: String
    ) -> String {
        let prehash = "\(timestampMs)\(apiKey)\(recvWindow)\(payload)"
        return HMACSigner.hmacSHA256Hex(key: apiSecret, message: prehash)
    }

    /// Builds a signed Bybit v5 GET `URLRequest` with `X-BAPI-*` headers.
    static func buildSignedGETRequest(
        baseURL: String,
        path: String,
        queryParams: [(String, String)],
        apiKey: String,
        apiSecret: String,
        timestampMs: Int64,
        recvWindow: String = defaultRecvWindow
    ) throws -> URLRequest {
        let queryString = queryParams
            .map { key, value in
                "\(TradingFormatting.rfc3986QueryValue(key))=\(TradingFormatting.rfc3986QueryValue(value))"
            }
            .joined(separator: "&")
        let signature = signPayload(
            timestampMs: timestampMs,
            apiKey: apiKey,
            recvWindow: recvWindow,
            payload: queryString,
            apiSecret: apiSecret
        )
        let fullURL = queryString.isEmpty ? "\(baseURL)\(path)" : "\(baseURL)\(path)?\(queryString)"
        guard let url = URL(string: fullURL) else {
            throw TradingSafetyError.exchangeError(code: -1, message: "Invalid Bybit GET request URL.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(apiKey, forHTTPHeaderField: "X-BAPI-API-KEY")
        request.setValue(String(timestampMs), forHTTPHeaderField: "X-BAPI-TIMESTAMP")
        request.setValue(recvWindow, forHTTPHeaderField: "X-BAPI-RECV-WINDOW")
        request.setValue(signature, forHTTPHeaderField: "X-BAPI-SIGN")
        request.setValue("2", forHTTPHeaderField: "X-BAPI-SIGN-TYPE")
        return request
    }

    /// Builds a signed Bybit v5 POST `URLRequest`, serializing the JSON body ONCE with `.sortedKeys`
    /// so the exact transmitted wire bytes are identical to the signed payload string.
    static func buildSignedPOSTRequest(
        baseURL: String,
        path: String,
        body: [String: Any],
        apiKey: String,
        apiSecret: String,
        timestampMs: Int64,
        recvWindow: String = defaultRecvWindow
    ) throws -> URLRequest {
        guard let url = URL(string: "\(baseURL)\(path)") else {
            throw TradingSafetyError.exchangeError(code: -1, message: "Invalid Bybit POST request URL.")
        }
        let bodyData: Data
        do {
            bodyData = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        } catch {
            throw TradingSafetyError.exchangeError(code: -1, message: "Failed to serialize Bybit request payload.")
        }
        let rawJSONBody = String(data: bodyData, encoding: .utf8) ?? ""
        let signature = signPayload(
            timestampMs: timestampMs,
            apiKey: apiKey,
            recvWindow: recvWindow,
            payload: rawJSONBody,
            apiSecret: apiSecret
        )

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = bodyData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(apiKey, forHTTPHeaderField: "X-BAPI-API-KEY")
        request.setValue(String(timestampMs), forHTTPHeaderField: "X-BAPI-TIMESTAMP")
        request.setValue(recvWindow, forHTTPHeaderField: "X-BAPI-RECV-WINDOW")
        request.setValue(signature, forHTTPHeaderField: "X-BAPI-SIGN")
        request.setValue("2", forHTTPHeaderField: "X-BAPI-SIGN-TYPE")
        return request
    }

    // MARK: - API Key Permission Audit

    func checkPermissions(
        apiKey: String,
        apiSecret: String,
        environment: TradingEnvironment
    ) async throws -> APIKeyPermissionReport {
        guard environment != .paper else {
            throw TradingSafetyError.exchangeError(
                code: -1,
                message: "Paper environment does not query live or testnet exchange APIs."
            )
        }
        let creds = try TradingValidation.validateCredentials(apiKey: apiKey, apiSecret: apiSecret)
        let base = Self.baseURL(environment: environment)
        let request = try Self.buildSignedGETRequest(
            baseURL: base,
            path: "/v5/user/query-api",
            queryParams: [],
            apiKey: creds.key,
            apiSecret: creds.secret,
            timestampMs: nowMs()
        )
        let root = try await sendSignedJSON(request, apiSecret: creds.secret, acceptedRetCodes: [0])
        guard let result = root["result"] as? [String: Any] else {
            throw TradingSafetyError.exchangeError(code: -1, message: "Bybit permission payload missing result object.")
        }

        let permissions = result["permissions"] as? [String: Any] ?? [:]

        // Scan EVERY permission bucket recursively for any case-insensitive "withdraw" capability.
        if Self.containsWithdrawPermission(permissions) {
            throw TradingSafetyError.withdrawalsEnabledRejected
        }

        let isReadOnly = (TradingJSON.int(result["readOnly"]) == 1)
            || (TradingJSON.bool(result["readOnly"]) == true)
        if isReadOnly {
            throw TradingSafetyError.readOnlyKeyRejected
        }

        let spotPerms = Self.permissionStrings(in: permissions["Spot"])
        let contractPerms = Self.permissionStrings(in: permissions["ContractTrade"])
            + Self.permissionStrings(in: permissions["Derivatives"])

        let canTradeSpot = spotPerms.contains { perm in
            let lower = perm.lowercased()
            return lower.contains("spottrade") || lower.contains("trade") || lower.contains("order")
        }
        let canTradeFutures = contractPerms.contains { perm in
            let lower = perm.lowercased()
            return lower.contains("order") || lower.contains("position") || lower.contains("trade")
        }

        if !canTradeSpot && !canTradeFutures {
            throw TradingSafetyError.readOnlyKeyRejected
        }

        let ips = result["ips"] as? [String] ?? []
        let ipRestricted = !ips.isEmpty && !(ips.count == 1 && ips[0] == "*")

        let scopes = [canTradeSpot ? "Spot" : nil, canTradeFutures ? "Futures" : nil]
            .compactMap { $0 }
            .joined(separator: " + ")
        return APIKeyPermissionReport(
            exchange: .bybit,
            environment: environment,
            canTradeSpot: canTradeSpot,
            canTradeFutures: canTradeFutures,
            withdrawalsEnabled: false,
            isReadOnly: false,
            ipRestricted: ipRestricted,
            note: "Bybit \(environment.displayName) trade-only key verified (\(scopes); withdrawals disabled)."
        )
    }

    // MARK: - Order Placement (Atomic SL + TP on /v5/order/create)

    func placeOrder(
        _ intent: OrderIntent,
        apiKey: String,
        apiSecret: String,
        environment: TradingEnvironment,
        maxLeverage: Double = TradingSafetyConfig().maxLeverage
    ) async throws -> LiveOrderReceipt {
        guard environment != .paper else {
            throw TradingSafetyError.exchangeError(
                code: -1,
                message: "Paper environment cannot submit exchange orders."
            )
        }
        let creds = try TradingValidation.validateCredentials(apiKey: apiKey, apiSecret: apiSecret)
        try TradingValidation.validatePreFlight(intent, market: intent.market, maxLeverage: maxLeverage)

        let base = Self.baseURL(environment: environment)
        let symbol = intent.symbol.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let category = intent.market == .spot ? "spot" : "linear"
        let side = intent.side == .long ? "Buy" : "Sell"

        // Step 1 (Futures only): Set leverage; accept retCode 0 and 110043 ("leverage not modified").
        if intent.market == .futures {
            let boundedLeverage = min(Double(Int.max / 2), max(1.0, ceil(intent.leverage)))
            let apiLeverage = String(Int(boundedLeverage))
            let leverageBody: [String: Any] = [
                "category": "linear",
                "symbol": symbol,
                "buyLeverage": apiLeverage,
                "sellLeverage": apiLeverage
            ]
            let leverageReq = try Self.buildSignedPOSTRequest(
                baseURL: base,
                path: "/v5/position/set-leverage",
                body: leverageBody,
                apiKey: creds.key,
                apiSecret: creds.secret,
                timestampMs: nowMs()
            )
            _ = try await sendSignedJSON(leverageReq, apiSecret: creds.secret, acceptedRetCodes: [0, 110043])
        }

        // Step 2: Create Market order with atomic stopLoss & takeProfit attached on the entry request.
        var orderBody: [String: Any] = [
            "category": category,
            "symbol": symbol,
            "side": side,
            "orderType": "Market",
            "qty": TradingFormatting.decimal(intent.quantity),
            "takeProfit": TradingFormatting.decimal(intent.tp1),
            "stopLoss": TradingFormatting.decimal(intent.stopLoss),
            "tpOrderType": "Market",
            "slOrderType": "Market"
        ]
        if intent.market == .futures {
            orderBody["tpslMode"] = "Full"
        }

        let orderReq = try Self.buildSignedPOSTRequest(
            baseURL: base,
            path: "/v5/order/create",
            body: orderBody,
            apiKey: creds.key,
            apiSecret: creds.secret,
            timestampMs: nowMs()
        )
        let orderRoot = try await sendSignedJSON(orderReq, apiSecret: creds.secret, acceptedRetCodes: [0])
        let result = orderRoot["result"] as? [String: Any] ?? [:]

        let entryOrderId = TradingJSON.idString(result["orderId"])
            ?? TradingJSON.idString(result["orderLinkId"])
            ?? UUID().uuidString
        let parsedQty = TradingJSON.double(result["cumExecQty"])
            ?? TradingJSON.double(result["qty"])
            ?? intent.quantity
        let filledQty = parsedQty > 0 ? parsedQty : intent.quantity
        let parsedAvg = TradingJSON.double(result["avgPrice"]) ?? intent.entryPrice
        let avgEntryPrice = parsedAvg > 0 ? parsedAvg : intent.entryPrice

        return LiveOrderReceipt(
            id: UUID(),
            exchange: .bybit,
            environment: environment,
            symbol: symbol,
            market: intent.market,
            side: intent.side,
            entryOrderId: entryOrderId,
            stopLossOrderId: "\(entryOrderId)-sl",
            takeProfitOrderIds: ["\(entryOrderId)-tp1"],
            filledQuantity: filledQty,
            averageEntryPrice: avgEntryPrice,
            createdAt: Date(timeIntervalSince1970: Double(nowMs()) / 1000.0)
        )
    }

    // MARK: - Open Positions

    func fetchPositions(
        apiKey: String,
        apiSecret: String,
        environment: TradingEnvironment
    ) async throws -> [ExchangePosition] {
        guard environment != .paper else {
            throw TradingSafetyError.exchangeError(
                code: -1,
                message: "Paper environment does not query exchange positions."
            )
        }
        let creds = try TradingValidation.validateCredentials(apiKey: apiKey, apiSecret: apiSecret)
        let base = Self.baseURL(environment: environment)
        let request = try Self.buildSignedGETRequest(
            baseURL: base,
            path: "/v5/position/list",
            queryParams: [
                ("category", "linear"),
                ("settleCoin", "USDT")
            ],
            apiKey: creds.key,
            apiSecret: creds.secret,
            timestampMs: nowMs()
        )
        let root = try await sendSignedJSON(request, apiSecret: creds.secret, acceptedRetCodes: [0])
        let result = root["result"] as? [String: Any] ?? [:]
        let items = result["list"] as? [[String: Any]] ?? []

        var positions: [ExchangePosition] = []
        for item in items {
            guard let rawSize = TradingJSON.double(item["size"]),
                  abs(rawSize) > 1e-12 else {
                continue
            }
            let sideRaw = (item["side"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let side: SignalSide
            switch sideRaw {
            case "buy": side = .long
            case "sell": side = .short
            default: continue
            }

            let symbol = (item["symbol"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            guard !symbol.isEmpty else { continue }

            let entryPrice = TradingJSON.double(item["avgPrice"])
                ?? TradingJSON.double(item["entryPrice"])
                ?? 0
            let markPrice = TradingJSON.double(item["markPrice"]) ?? entryPrice
            let unrealizedPnL = TradingJSON.double(item["unrealisedPnl"])
                ?? TradingJSON.double(item["unrealizedPnl"])
                ?? 0
            let leverage = max(1.0, TradingJSON.double(item["leverage"]) ?? 1.0)

            let rawSL = TradingJSON.double(item["stopLoss"])
            let stopLoss = (rawSL != nil && rawSL! > 0) ? rawSL : nil
            let rawTP = TradingJSON.double(item["takeProfit"])
            let takeProfit = (rawTP != nil && rawTP! > 0) ? rawTP : nil
            let rawLiq = TradingJSON.double(item["liqPrice"])
            let liquidationPrice = (rawLiq != nil && rawLiq! > 0) ? rawLiq : nil

            let posIdx = TradingJSON.idString(item["positionIdx"]) ?? side.rawValue
            let positionId = "bybit-\(environment.rawValue)-\(symbol)-\(side.rawValue)-\(posIdx)"

            positions.append(
                ExchangePosition(
                    id: positionId,
                    exchange: .bybit,
                    environment: environment,
                    symbol: symbol,
                    market: .futures,
                    side: side,
                    quantity: abs(rawSize),
                    entryPrice: entryPrice,
                    markPrice: markPrice,
                    unrealizedPnL: unrealizedPnL,
                    leverage: leverage,
                    stopLoss: stopLoss,
                    takeProfit: takeProfit,
                    liquidationPrice: liquidationPrice
                )
            )
        }
        return positions
    }

    // MARK: - Transport & Response Decoding

    private func sendSignedJSON(
        _ request: URLRequest,
        apiSecret: String,
        acceptedRetCodes: Set<Int>
    ) async throws -> [String: Any] {
        let (data, statusCode): (Data, Int)
        do {
            (data, statusCode) = try await transport.send(request)
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled {
                throw error
            }
            let safeMsg = TradingFormatting.sanitizeErrorMessage(error.localizedDescription, secrets: [apiSecret])
            throw TradingSafetyError.exchangeError(code: -1, message: safeMsg)
        }

        let parsed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard (200..<300).contains(statusCode) else {
            let code = TradingJSON.int(parsed?["retCode"]) ?? statusCode
            let rawMsg = (parsed?["retMsg"] as? String) ?? TradingFormatting.utf8Snippet(from: data)
            let safeMsg = TradingFormatting.sanitizeErrorMessage(
                rawMsg.isEmpty ? "Bybit HTTP error \(statusCode)." : rawMsg,
                secrets: [apiSecret]
            )
            throw TradingSafetyError.exchangeError(code: code, message: safeMsg)
        }

        guard let root = parsed, let retCode = TradingJSON.int(root["retCode"]) else {
            let rawSnippet = TradingFormatting.utf8Snippet(from: data)
            let safeMsg = TradingFormatting.sanitizeErrorMessage(
                rawSnippet.isEmpty ? "Malformed Bybit JSON response." : rawSnippet,
                secrets: [apiSecret]
            )
            throw TradingSafetyError.exchangeError(code: statusCode, message: safeMsg)
        }

        guard acceptedRetCodes.contains(retCode) else {
            let rawMsg = (root["retMsg"] as? String) ?? "Bybit API error"
            let safeMsg = TradingFormatting.sanitizeErrorMessage(rawMsg, secrets: [apiSecret])
            throw TradingSafetyError.exchangeError(code: retCode, message: safeMsg)
        }

        return root
    }

    private static func containsWithdrawPermission(_ value: Any) -> Bool {
        if let text = value as? String {
            return text.lowercased().contains("withdraw")
        }
        if let list = value as? [Any] {
            return list.contains { containsWithdrawPermission($0) }
        }
        if let dict = value as? [String: Any] {
            for (key, nested) in dict {
                if key.lowercased().contains("withdraw") && containsTruthyPermissionValue(nested) {
                    return true
                }
                if containsWithdrawPermission(nested) {
                    return true
                }
            }
        }
        return false
    }

    private static func containsTruthyPermissionValue(_ value: Any) -> Bool {
        if value is NSNull {
            return false
        }
        if let flag = TradingJSON.bool(value) {
            return flag
        }
        if let num = TradingJSON.double(value) {
            return num != 0
        }
        if let list = value as? [Any] {
            return !list.isEmpty
        }
        if let text = value as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return !trimmed.isEmpty && trimmed.lowercased() != "false" && trimmed != "0"
        }
        if let subDict = value as? [String: Any] {
            return subDict.values.contains(where: containsTruthyPermissionValue)
        }
        return false
    }

    private static func permissionStrings(in bucket: Any?) -> [String] {
        guard let list = bucket as? [Any] else { return [] }
        return list.compactMap { $0 as? String }
    }
}
