import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Signed Binance REST trading client supporting Spot & USDT-M Futures across Testnet and Live.
struct BinanceTradingClient: Sendable {
    static let defaultRecvWindow: Int64 = 5_000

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

    static func baseURL(environment: TradingEnvironment, market: MarketType) -> String {
        switch (environment, market) {
        case (.testnet, .spot), (.paper, .spot):
            return "https://testnet.binance.vision"
        case (.testnet, .futures), (.paper, .futures):
            return "https://testnet.binancefuture.com"
        case (.live, .spot):
            return "https://api.binance.com"
        case (.live, .futures):
            return "https://fapi.binance.com"
        }
    }

    /// Builds a Binance signed query string preserving parameter order, appending `recvWindow`
    /// and `timestamp` (if absent), and placing `&signature=<64-hex>` strictly last.
    static func signedQueryString(
        params: [(String, String)],
        timestampMs: Int64,
        recvWindow: Int64 = defaultRecvWindow,
        apiSecret: String
    ) -> String {
        var ordered = params
        if !ordered.contains(where: { $0.0 == "recvWindow" }) {
            ordered.append(("recvWindow", String(recvWindow)))
        }
        if !ordered.contains(where: { $0.0 == "timestamp" }) {
            ordered.append(("timestamp", String(timestampMs)))
        }
        let payload = ordered
            .map { key, value in
                "\(TradingFormatting.rfc3986QueryValue(key))=\(TradingFormatting.rfc3986QueryValue(value))"
            }
            .joined(separator: "&")
        let signature = HMACSigner.hmacSHA256Hex(key: apiSecret, message: payload)
        return "\(payload)&signature=\(signature)"
    }

    /// Builds a signed Binance REST `URLRequest` with `X-MBX-APIKEY` header only and trailing `&signature=`.
    static func buildSignedRequest(
        baseURL: String,
        path: String,
        method: String,
        params: [(String, String)],
        apiKey: String,
        apiSecret: String,
        timestampMs: Int64,
        recvWindow: Int64 = defaultRecvWindow
    ) throws -> URLRequest {
        let query = signedQueryString(
            params: params,
            timestampMs: timestampMs,
            recvWindow: recvWindow,
            apiSecret: apiSecret
        )
        let urlString = "\(baseURL)\(path)?\(query)"
        guard let url = URL(string: urlString) else {
            throw TradingSafetyError.exchangeError(code: -1, message: "Invalid Binance request URL.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(apiKey, forHTTPHeaderField: "X-MBX-APIKEY")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    // MARK: - API Key Permission Audit

    func checkPermissions(
        apiKey: String,
        apiSecret: String,
        environment: TradingEnvironment,
        market: MarketType = .futures
    ) async throws -> APIKeyPermissionReport {
        guard environment != .paper else {
            throw TradingSafetyError.exchangeError(
                code: -1,
                message: "Paper environment does not query live or testnet exchange APIs."
            )
        }
        let creds = try TradingValidation.validateCredentials(apiKey: apiKey, apiSecret: apiSecret)

        switch environment {
        case .live:
            let request = try Self.buildSignedRequest(
                baseURL: "https://api.binance.com",
                path: "/sapi/v1/account/apiRestrictions",
                method: "GET",
                params: [],
                apiKey: creds.key,
                apiSecret: creds.secret,
                timestampMs: nowMs()
            )
            let json = try await sendSignedObject(request, apiSecret: creds.secret)

            let withdrawalsEnabled = TradingJSON.bool(json["enableWithdrawals"]) ?? false
            let canTradeSpot = TradingJSON.bool(json["enableSpotAndMarginTrading"]) ?? false
            let canTradeFutures = TradingJSON.bool(json["enableFutures"]) ?? false
            let ipRestricted = TradingJSON.bool(json["ipRestrict"]) ?? false

            if withdrawalsEnabled {
                throw TradingSafetyError.withdrawalsEnabledRejected
            }
            if !canTradeSpot && !canTradeFutures {
                throw TradingSafetyError.readOnlyKeyRejected
            }
            if market == .futures && !canTradeFutures {
                throw TradingSafetyError.missingTradingPermission(.futures)
            }
            if market == .spot && !canTradeSpot {
                throw TradingSafetyError.missingTradingPermission(.spot)
            }

            let scopes = [canTradeSpot ? "Spot" : nil, canTradeFutures ? "Futures" : nil]
                .compactMap { $0 }
                .joined(separator: " + ")
            return APIKeyPermissionReport(
                exchange: .binance,
                environment: .live,
                canTradeSpot: canTradeSpot,
                canTradeFutures: canTradeFutures,
                withdrawalsEnabled: false,
                isReadOnly: false,
                ipRestricted: ipRestricted,
                note: "Binance Live trade-only key verified (\(scopes); withdrawals disabled)."
            )

        case .testnet:
            // Binance Testnet does not expose /sapi/. Query native Spot/Futures account endpoints
            // and never treat Testnet `canWithdraw: true` as a real withdrawal capability.
            let base = Self.baseURL(environment: .testnet, market: market)
            let path = market == .spot ? "/api/v3/account" : "/fapi/v2/account"
            let request = try Self.buildSignedRequest(
                baseURL: base,
                path: path,
                method: "GET",
                params: [],
                apiKey: creds.key,
                apiSecret: creds.secret,
                timestampMs: nowMs()
            )
            let json = try await sendSignedObject(request, apiSecret: creds.secret)

            let canTrade = TradingJSON.bool(json["canTrade"]) ?? false
            if !canTrade {
                throw TradingSafetyError.readOnlyKeyRejected
            }

            return APIKeyPermissionReport(
                exchange: .binance,
                environment: .testnet,
                canTradeSpot: market == .spot,
                canTradeFutures: market == .futures,
                withdrawalsEnabled: false,
                isReadOnly: false,
                ipRestricted: false,
                note: "Binance \(market.label) Testnet trading enabled (withdrawals N/A on testnet)."
            )

        case .paper:
            throw TradingSafetyError.exchangeError(
                code: -1,
                message: "Paper environment does not query live or testnet exchange APIs."
            )
        }
    }

    // MARK: - Order Placement (Mandatory SL + TP Bracket + Emergency Close Fail-Safe)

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

        let symbol = intent.symbol.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        switch intent.market {
        case .futures:
            return try await placeFuturesOrder(
                intent: intent,
                symbol: symbol,
                apiKey: creds.key,
                apiSecret: creds.secret,
                environment: environment
            )
        case .spot:
            return try await placeSpotOrder(
                intent: intent,
                symbol: symbol,
                apiKey: creds.key,
                apiSecret: creds.secret,
                environment: environment
            )
        }
    }

    private func placeFuturesOrder(
        intent: OrderIntent,
        symbol: String,
        apiKey: String,
        apiSecret: String,
        environment: TradingEnvironment
    ) async throws -> LiveOrderReceipt {
        let base = Self.baseURL(environment: environment, market: .futures)
        let entrySide = intent.side == .long ? "BUY" : "SELL"
        let exitSide = intent.side == .long ? "SELL" : "BUY"
        let boundedLeverage = min(Double(Int.max / 2), max(1.0, ceil(intent.leverage)))
        let apiLeverage = Int(boundedLeverage)

        // Step 1: Set Futures leverage
        let leverageReq = try Self.buildSignedRequest(
            baseURL: base,
            path: "/fapi/v1/leverage",
            method: "POST",
            params: [
                ("symbol", symbol),
                ("leverage", String(apiLeverage))
            ],
            apiKey: apiKey,
            apiSecret: apiSecret,
            timestampMs: nowMs()
        )
        _ = try await sendSignedObject(leverageReq, apiSecret: apiSecret)

        // Step 2: Submit MARKET entry order
        let entryReq = try Self.buildSignedRequest(
            baseURL: base,
            path: "/fapi/v1/order",
            method: "POST",
            params: [
                ("symbol", symbol),
                ("side", entrySide),
                ("type", "MARKET"),
                ("quantity", TradingFormatting.decimal(intent.quantity))
            ],
            apiKey: apiKey,
            apiSecret: apiSecret,
            timestampMs: nowMs()
        )
        let entryJSON = try await sendSignedObject(entryReq, apiSecret: apiSecret)
        let entryOrderId = TradingJSON.idString(entryJSON["orderId"])
            ?? TradingJSON.idString(entryJSON["clientOrderId"])
            ?? UUID().uuidString
        let executedQty = TradingJSON.double(entryJSON["executedQty"])
            ?? TradingJSON.double(entryJSON["origQty"])
            ?? intent.quantity
        let filledQty = executedQty > 0 ? executedQty : intent.quantity
        let parsedAvg = TradingJSON.double(entryJSON["avgPrice"])
            ?? TradingJSON.double(entryJSON["price"])
            ?? intent.entryPrice
        let avgEntryPrice = parsedAvg > 0 ? parsedAvg : intent.entryPrice

        // Step 3: Attach Stop-Loss FIRST via /fapi/v1/algoOrder (Binance Futures migrated conditional orders away from /fapi/v1/order)
        let slOrderId: String
        do {
            let slReq = try Self.buildSignedRequest(
                baseURL: base,
                path: "/fapi/v1/algoOrder",
                method: "POST",
                params: [
                    ("algoType", "CONDITIONAL"),
                    ("symbol", symbol),
                    ("side", exitSide),
                    ("type", "STOP_MARKET"),
                    ("triggerPrice", TradingFormatting.decimal(intent.stopLoss)),
                    ("closePosition", "true"),
                    ("workingType", "MARK_PRICE")
                ],
                apiKey: apiKey,
                apiSecret: apiSecret,
                timestampMs: nowMs()
            )
            let slJSON = try await sendSignedObject(slReq, apiSecret: apiSecret)
            slOrderId = TradingJSON.idString(slJSON["algoId"])
                ?? TradingJSON.idString(slJSON["clientAlgoId"])
                ?? TradingJSON.idString(slJSON["orderId"])
                ?? "\(entryOrderId)-sl"
        } catch let slError {
            // Emergency market reduce-only close so no unprotected position remains open.
            let closeStatus = await emergencyCloseFutures(
                base: base,
                symbol: symbol,
                exitSide: exitSide,
                quantity: filledQty,
                apiKey: apiKey,
                apiSecret: apiSecret
            )
            let detail = TradingFormatting.sanitizeErrorMessage(
                "SL algoOrder failed (\(slError.localizedDescription)). \(closeStatus)",
                secrets: [apiSecret]
            )
            throw TradingSafetyError.slAttachFailedEmergencyClosed(detail)
        }

        // Step 4: Attach Take-Profit algo order(s) via /fapi/v1/algoOrder (deduplicated; 40/35/25 split for 3 distinct TPs)
        let distinctTPs = Self.deduplicatedTakeProfits(tp1: intent.tp1, tp2: intent.tp2, tp3: intent.tp3)
        let tpQuantities = Self.splitQuantities(total: filledQty, count: distinctTPs.count)
        var takeProfitOrderIds: [String] = []

        for (index, tpPrice) in distinctTPs.enumerated() {
            var tpParams: [(String, String)] = [
                ("algoType", "CONDITIONAL"),
                ("symbol", symbol),
                ("side", exitSide),
                ("type", "TAKE_PROFIT_MARKET"),
                ("triggerPrice", TradingFormatting.decimal(tpPrice)),
                ("workingType", "MARK_PRICE")
            ]
            if distinctTPs.count == 1 {
                tpParams.append(("closePosition", "true"))
            } else {
                let qty = tpQuantities[index]
                tpParams.append(("quantity", TradingFormatting.decimal(qty)))
                tpParams.append(("reduceOnly", "true"))
            }

            do {
                let tpReq = try Self.buildSignedRequest(
                    baseURL: base,
                    path: "/fapi/v1/algoOrder",
                    method: "POST",
                    params: tpParams,
                    apiKey: apiKey,
                    apiSecret: apiSecret,
                    timestampMs: nowMs()
                )
                let tpJSON = try await sendSignedObject(tpReq, apiSecret: apiSecret)
                let tpId = TradingJSON.idString(tpJSON["algoId"])
                    ?? TradingJSON.idString(tpJSON["clientAlgoId"])
                    ?? TradingJSON.idString(tpJSON["orderId"])
                    ?? "\(entryOrderId)-tp\(index + 1)"
                takeProfitOrderIds.append(tpId)
            } catch {
                if Self.isCancellation(error) {
                    throw error
                }
                if index == 0 {
                    throw error
                }
                // Optional TP2/TP3 failed after SL + TP1 are already attached: absorb non-cancellation error cleanly.
                break
            }
        }

        return LiveOrderReceipt(
            id: UUID(),
            exchange: .binance,
            environment: environment,
            symbol: symbol,
            market: .futures,
            side: intent.side,
            entryOrderId: entryOrderId,
            stopLossOrderId: slOrderId,
            takeProfitOrderIds: takeProfitOrderIds,
            filledQuantity: filledQty,
            averageEntryPrice: avgEntryPrice,
            createdAt: Date(timeIntervalSince1970: Double(nowMs()) / 1000.0)
        )
    }

    private func placeSpotOrder(
        intent: OrderIntent,
        symbol: String,
        apiKey: String,
        apiSecret: String,
        environment: TradingEnvironment
    ) async throws -> LiveOrderReceipt {
        let base = Self.baseURL(environment: environment, market: .spot)

        // Step 1: Submit MARKET BUY entry order
        let entryReq = try Self.buildSignedRequest(
            baseURL: base,
            path: "/api/v3/order",
            method: "POST",
            params: [
                ("symbol", symbol),
                ("side", "BUY"),
                ("type", "MARKET"),
                ("quantity", TradingFormatting.decimal(intent.quantity))
            ],
            apiKey: apiKey,
            apiSecret: apiSecret,
            timestampMs: nowMs()
        )
        let entryJSON = try await sendSignedObject(entryReq, apiSecret: apiSecret)
        let entryOrderId = TradingJSON.idString(entryJSON["orderId"])
            ?? TradingJSON.idString(entryJSON["clientOrderId"])
            ?? UUID().uuidString
        let executedQty = TradingJSON.double(entryJSON["executedQty"])
            ?? TradingJSON.double(entryJSON["origQty"])
            ?? intent.quantity
        let filledQty = executedQty > 0 ? executedQty : intent.quantity

        let avgEntryPrice: Double = {
            if let cumQuote = TradingJSON.double(entryJSON["cummulativeQuoteQty"]),
               cumQuote > 0, filledQty > 0 {
                return cumQuote / filledQty
            }
            if let fills = entryJSON["fills"] as? [[String: Any]], !fills.isEmpty {
                var weightedSum = 0.0
                var qtySum = 0.0
                for fill in fills {
                    if let p = TradingJSON.double(fill["price"]),
                       let q = TradingJSON.double(fill["qty"]),
                       p > 0, q > 0 {
                        weightedSum += p * q
                        qtySum += q
                    }
                }
                if qtySum > 0 {
                    return weightedSum / qtySum
                }
            }
            if let price = TradingJSON.double(entryJSON["price"]), price > 0 {
                return price
            }
            return intent.entryPrice
        }()

        // Step 2: Attach Spot OCO bracket (TP limit + SL stop-limit) via /api/v3/orderList/oco
        let stopLimitPrice = intent.stopLoss * 0.998
        let slOrderId: String
        let tpOrderId: String
        do {
            let ocoReq = try Self.buildSignedRequest(
                baseURL: base,
                path: "/api/v3/orderList/oco",
                method: "POST",
                params: [
                    ("symbol", symbol),
                    ("side", "SELL"),
                    ("quantity", TradingFormatting.decimal(filledQty)),
                    ("aboveType", "LIMIT_MAKER"),
                    ("abovePrice", TradingFormatting.decimal(intent.tp1)),
                    ("belowType", "STOP_LOSS_LIMIT"),
                    ("belowStopPrice", TradingFormatting.decimal(intent.stopLoss)),
                    ("belowPrice", TradingFormatting.decimal(stopLimitPrice)),
                    ("belowTimeInForce", "GTC")
                ],
                apiKey: apiKey,
                apiSecret: apiSecret,
                timestampMs: nowMs()
            )
            let ocoJSON = try await sendSignedObject(ocoReq, apiSecret: apiSecret)
            let listId = TradingJSON.idString(ocoJSON["orderListId"]) ?? "\(entryOrderId)-oco"
            var resolvedSL: String?
            var resolvedTP: String?

            if let reports = ocoJSON["orderReports"] as? [[String: Any]] {
                for report in reports {
                    let orderType = (report["type"] as? String ?? "").uppercased()
                    let orderId = TradingJSON.idString(report["orderId"])
                    if orderType.contains("STOP") {
                        resolvedSL = orderId
                    } else if orderType.contains("LIMIT") {
                        resolvedTP = orderId
                    }
                }
            } else if let orders = ocoJSON["orders"] as? [[String: Any]], !orders.isEmpty {
                resolvedSL = TradingJSON.idString(orders.first?["orderId"])
                resolvedTP = TradingJSON.idString(orders.last?["orderId"])
            }

            slOrderId = resolvedSL ?? "\(listId)-sl"
            tpOrderId = resolvedTP ?? "\(listId)-tp1"
        } catch let ocoError {
            let closeStatus = await emergencyCloseSpot(
                base: base,
                symbol: symbol,
                quantity: filledQty,
                apiKey: apiKey,
                apiSecret: apiSecret
            )
            let detail = TradingFormatting.sanitizeErrorMessage(
                "Spot OCO bracket failed (\(ocoError.localizedDescription)). \(closeStatus)",
                secrets: [apiSecret]
            )
            throw TradingSafetyError.slAttachFailedEmergencyClosed(detail)
        }

        return LiveOrderReceipt(
            id: UUID(),
            exchange: .binance,
            environment: environment,
            symbol: symbol,
            market: .spot,
            side: intent.side,
            entryOrderId: entryOrderId,
            stopLossOrderId: slOrderId,
            takeProfitOrderIds: [tpOrderId],
            filledQuantity: filledQty,
            averageEntryPrice: avgEntryPrice,
            createdAt: Date(timeIntervalSince1970: Double(nowMs()) / 1000.0)
        )
    }

    private func emergencyCloseFutures(
        base: String,
        symbol: String,
        exitSide: String,
        quantity: Double,
        apiKey: String,
        apiSecret: String
    ) async -> String {
        do {
            let closeReq = try Self.buildSignedRequest(
                baseURL: base,
                path: "/fapi/v1/order",
                method: "POST",
                params: [
                    ("symbol", symbol),
                    ("side", exitSide),
                    ("type", "MARKET"),
                    ("quantity", TradingFormatting.decimal(quantity)),
                    ("reduceOnly", "true")
                ],
                apiKey: apiKey,
                apiSecret: apiSecret,
                timestampMs: nowMs()
            )
            let closeJSON = try await sendSignedObject(closeReq, apiSecret: apiSecret)
            let closeId = TradingJSON.idString(closeJSON["orderId"]) ?? "submitted"
            return "Emergency market close executed (orderId=\(closeId))."
        } catch {
            return "Emergency market close attempt failed (\(error.localizedDescription))."
        }
    }

    private func emergencyCloseSpot(
        base: String,
        symbol: String,
        quantity: Double,
        apiKey: String,
        apiSecret: String
    ) async -> String {
        do {
            let closeReq = try Self.buildSignedRequest(
                baseURL: base,
                path: "/api/v3/order",
                method: "POST",
                params: [
                    ("symbol", symbol),
                    ("side", "SELL"),
                    ("type", "MARKET"),
                    ("quantity", TradingFormatting.decimal(quantity))
                ],
                apiKey: apiKey,
                apiSecret: apiSecret,
                timestampMs: nowMs()
            )
            let closeJSON = try await sendSignedObject(closeReq, apiSecret: apiSecret)
            let closeId = TradingJSON.idString(closeJSON["orderId"]) ?? "submitted"
            return "Emergency spot market sell executed (orderId=\(closeId))."
        } catch {
            return "Emergency spot market sell attempt failed (\(error.localizedDescription))."
        }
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
        let base = Self.baseURL(environment: environment, market: .futures)
        let request = try Self.buildSignedRequest(
            baseURL: base,
            path: "/fapi/v2/positionRisk",
            method: "GET",
            params: [],
            apiKey: creds.key,
            apiSecret: creds.secret,
            timestampMs: nowMs()
        )
        let array = try await sendSignedArray(request, apiSecret: creds.secret)

        var positions: [ExchangePosition] = []
        for item in array {
            guard let rawAmt = TradingJSON.double(item["positionAmt"]),
                  abs(rawAmt) > 1e-12 else {
                continue
            }
            let symbol = (item["symbol"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            guard !symbol.isEmpty else { continue }

            let side: SignalSide = rawAmt > 0 ? .long : .short
            let quantity = abs(rawAmt)
            let entryPrice = TradingJSON.double(item["entryPrice"]) ?? 0
            let markPrice = TradingJSON.double(item["markPrice"]) ?? entryPrice
            let unrealizedPnL = TradingJSON.double(item["unRealizedProfit"])
                ?? TradingJSON.double(item["unrealizedProfit"])
                ?? 0
            let leverage = max(1.0, TradingJSON.double(item["leverage"]) ?? 1.0)

            let rawSL = TradingJSON.double(item["stopLoss"])
            let stopLoss = (rawSL != nil && rawSL! > 0) ? rawSL : nil
            let rawTP = TradingJSON.double(item["takeProfit"])
            let takeProfit = (rawTP != nil && rawTP! > 0) ? rawTP : nil
            let rawLiq = TradingJSON.double(item["liquidationPrice"])
            let liquidationPrice = (rawLiq != nil && rawLiq! > 0) ? rawLiq : nil

            let posSideTag = (item["positionSide"] as? String)?.uppercased() ?? side.label
            let positionId = "binance-\(environment.rawValue)-\(symbol)-\(posSideTag)"

            positions.append(
                ExchangePosition(
                    id: positionId,
                    exchange: .binance,
                    environment: environment,
                    symbol: symbol,
                    market: .futures,
                    side: side,
                    quantity: quantity,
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

    private func sendSignedObject(_ request: URLRequest, apiSecret: String) async throws -> [String: Any] {
        let (data, statusCode) = try await performTransport(request, apiSecret: apiSecret)
        let parsed = try? JSONSerialization.jsonObject(with: data)
        if let dict = parsed as? [String: Any] {
            if let apiCode = TradingJSON.int(dict["code"]), apiCode < 0 {
                let rawMsg = (dict["msg"] as? String) ?? TradingFormatting.utf8Snippet(from: data)
                let safeMsg = TradingFormatting.sanitizeErrorMessage(rawMsg, secrets: [apiSecret])
                throw TradingSafetyError.exchangeError(code: apiCode, message: safeMsg)
            }
            guard (200..<300).contains(statusCode) else {
                let apiCode = TradingJSON.int(dict["code"]) ?? statusCode
                let rawMsg = (dict["msg"] as? String) ?? TradingFormatting.utf8Snippet(from: data)
                let safeMsg = TradingFormatting.sanitizeErrorMessage(rawMsg, secrets: [apiSecret])
                throw TradingSafetyError.exchangeError(code: apiCode, message: safeMsg)
            }
            return dict
        }

        let rawSnippet = TradingFormatting.utf8Snippet(from: data)
        let safeMsg = TradingFormatting.sanitizeErrorMessage(
            rawSnippet.isEmpty ? "Unexpected Binance response (HTTP \(statusCode))." : rawSnippet,
            secrets: [apiSecret]
        )
        throw TradingSafetyError.exchangeError(code: statusCode, message: safeMsg)
    }

    private func sendSignedArray(_ request: URLRequest, apiSecret: String) async throws -> [[String: Any]] {
        let (data, statusCode) = try await performTransport(request, apiSecret: apiSecret)
        let parsed = try? JSONSerialization.jsonObject(with: data)
        if let dict = parsed as? [String: Any] {
            let apiCode = TradingJSON.int(dict["code"]) ?? statusCode
            let rawMsg = (dict["msg"] as? String) ?? TradingFormatting.utf8Snippet(from: data)
            let safeMsg = TradingFormatting.sanitizeErrorMessage(rawMsg, secrets: [apiSecret])
            throw TradingSafetyError.exchangeError(code: apiCode, message: safeMsg)
        }
        guard (200..<300).contains(statusCode), let array = parsed as? [[String: Any]] else {
            let rawSnippet = TradingFormatting.utf8Snippet(from: data)
            let safeMsg = TradingFormatting.sanitizeErrorMessage(
                rawSnippet.isEmpty ? "Unexpected Binance list response (HTTP \(statusCode))." : rawSnippet,
                secrets: [apiSecret]
            )
            throw TradingSafetyError.exchangeError(code: statusCode, message: safeMsg)
        }
        return array
    }

    private func performTransport(_ request: URLRequest, apiSecret: String) async throws -> (Data, Int) {
        do {
            return try await transport.send(request)
        } catch {
            if Self.isCancellation(error) {
                throw error
            }
            if let safety = error as? TradingSafetyError {
                throw Self.redactSafetyError(safety, secret: apiSecret)
            }
            let safeMsg = TradingFormatting.sanitizeErrorMessage(error.localizedDescription, secrets: [apiSecret])
            throw TradingSafetyError.exchangeError(code: -1, message: safeMsg)
        }
    }

    private static func redactSafetyError(_ error: TradingSafetyError, secret: String) -> TradingSafetyError {
        switch error {
        case .exchangeError(let code, let message):
            return .exchangeError(code: code, message: TradingFormatting.sanitizeErrorMessage(message, secrets: [secret]))
        case .slAttachFailedEmergencyClosed(let detail):
            return .slAttachFailedEmergencyClosed(TradingFormatting.sanitizeErrorMessage(detail, secrets: [secret]))
        default:
            return error
        }
    }

    private static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    private static func deduplicatedTakeProfits(tp1: Double, tp2: Double?, tp3: Double?) -> [Double] {
        var result: [Double] = [tp1]
        for candidate in [tp2, tp3].compactMap({ $0 }) {
            if candidate.isFinite, candidate > 0,
               !result.contains(where: { abs($0 - candidate) <= 1e-12 }) {
                result.append(candidate)
            }
        }
        return result
    }

    private static func splitQuantities(total: Double, count: Int) -> [Double] {
        switch count {
        case ...1:
            return [total]
        case 2:
            let q1 = total * 0.50
            return [q1, max(0, total - q1)]
        default:
            let q1 = total * 0.40
            let q2 = total * 0.35
            let q3 = max(0, total - q1 - q2)
            return [q1, q2, q3]
        }
    }
}
