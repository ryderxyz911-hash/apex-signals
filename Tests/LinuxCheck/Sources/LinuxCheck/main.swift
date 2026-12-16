import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

let offlineOnly = CommandLine.arguments.contains("--offline")
var passCount = 0
var failCount = 0

func check(_ name: String, _ cond: Bool, _ detail: String = "") {
    if cond { passCount += 1 } else { failCount += 1 }
    print((cond ? "PASS " : "FAIL ") + name + (detail.isEmpty ? "" : " — " + detail))
}

func firstN<T>(_ stream: AsyncThrowingStream<T, Error>, _ n: Int, timeout: Double) async -> [T] {
    await withTaskGroup(of: [T].self) { group in
        group.addTask {
            var out: [T] = []
            do { for try await v in stream { out.append(v); if out.count >= n { break } } } catch { print("   stream error: \(error)") }
            return out
        }
        group.addTask { try? await Task.sleep(nanoseconds: UInt64(timeout * 1e9)); return [] }
        var result: [T] = []
        for await r in group { if !r.isEmpty || result.isEmpty { result = r }; if !r.isEmpty { group.cancelAll(); break } ; }
        group.cancelAll()
        return result
    }
}

// Offline checks
let e = Indicators.ema([1,2,3,4,5,6,7,8,9,10], period: 3)
check("EMA seed", e[2] == 2 && e[1] == nil, "\(e)")
check("EMA last", abs((e[9] ?? 0) - 9) < 1e-9, "\(e[9] ?? -1)")
let r = Indicators.rsi((0..<30).map { Double($0) }, period: 14)
check("RSI uptrend = 100", r.last! == 100)
check("Format price", Format.price(43250.5) == "43,250.50", Format.price(43250.5))
check("Format small", Format.price(0.000012345) == "0.000012345", Format.price(0.000012345))
check("Tradable filter", Symbol.isTradable("BTCUSDT") && !Symbol.isTradable("USDCUSDT") && !Symbol.isTradable("BTCUPUSDT") && !Symbol.isTradable("ETHBTC"))
check("OKX instId", OKXClient.instId("BTCUSDT", .futures) == "BTC-USDT-SWAP" && OKXClient.symbol(fromInstId: "BTC-USDT-SWAP") == "BTCUSDT")
check("Confirm TFs 15m", Timeframe.m15.confirmationTimeframes == [.h1, .h4], "\(Timeframe.m15.confirmationTimeframes)")
check("Confirm TFs 30m", Timeframe.m30.confirmationTimeframes == [.h1, .h4], "\(Timeframe.m30.confirmationTimeframes)")

// Milestone 2, 3, 5: Indicators, SMC, Quant Council, Risk Manager, Paper Trading & Adaptive Weights
runMilestone2IndicatorTests()
runMilestone3CouncilTests()
await runMilestone5PaperAndWeightsTests()
await runPhase3Tests()
await runPhase4Tests()
await runPhase5Tests()

// MARK: - Milestone 1: Offline parsers for Binance / Bybit / OKX derivatives & Fear & Greed
do {
    let fngJSON = Data("""
    {"name":"Fear and Greed Index","data":[{"value":"18","value_classification":"Extreme Fear","timestamp":"1797379200"},{"value":"24","value_classification":"Extreme Fear","timestamp":"1797292800"}]}
    """.utf8)
    let fng = FearGreedClient.parse(fngJSON)
    check("FearGreed parse", fng?.value == 18 && fng?.previousValue == 24 && fng?.delta == -6 && fng?.classification == "Extreme Fear")

    let binanceBook = Data("""
    {"lastUpdateId":1,"bids":[["50000","3.0"],["49990","2.0"]],"asks":[["50010","1.0"],["50020","1.0"]]}
    """.utf8)
    let bob = BinanceClient.parseOrderBook(binanceBook, symbol: "BTCUSDT", market: .futures)
    check("Binance orderbook parse", bob != nil && bob!.bestBid == 50000 && bob!.bestAsk == 50010 && bob!.imbalance() > 0.4, "imb=\(bob?.imbalance() ?? 0)")

    let binanceFunding = Data("""
    {"symbol":"BTCUSDT","markPrice":"50005.1","indexPrice":"50000.0","lastFundingRate":"0.00015","nextFundingTime":1797408000000,"time":1797387000000}
    """.utf8)
    let bfr = BinanceClient.parseFunding(binanceFunding, symbol: "BTCUSDT")
    check("Binance funding parse", bfr != nil && abs(bfr!.rate - 0.00015) < 1e-9 && bfr!.markPrice == 50005.1)

    let binanceOI = Data("""
    [{"symbol":"BTCUSDT","sumOpenInterest":"100000","sumOpenInterestValue":"5000000000","timestamp":1797300000000},{"symbol":"BTCUSDT","sumOpenInterest":"110000","sumOpenInterestValue":"5500000000","timestamp":1797386400000}]
    """.utf8)
    let boi = BinanceClient.parseOpenInterestHist(binanceOI, symbol: "BTCUSDT")
    check("Binance OI hist parse", boi != nil && abs((boi!.change24hPercent ?? 0) - 10.0) < 1e-6 && boi!.openInterestUSD == 5_500_000_000)

    let binanceLS = Data("""
    [{"symbol":"BTCUSDT","longShortRatio":"2.0","longAccount":"0.6667","shortAccount":"0.3333","timestamp":1797386400000}]
    """.utf8)
    let bls = BinanceClient.parseLongShort(binanceLS, symbol: "BTCUSDT")
    check("Binance L/S parse", bls != nil && abs(bls!.ratio - 2.0) < 1e-6 && abs(bls!.longRatio - 0.6667) < 1e-4)

    let bybitBook = Data("""
    {"retCode":0,"result":{"s":"BTCUSDT","b":[["50000","1.0"]],"a":[["50010","4.0"]],"ts":1797387000000}}
    """.utf8)
    let yob = BybitClient.parseOrderBook(bybitBook, symbol: "BTCUSDT", market: .futures)
    check("Bybit orderbook parse", yob != nil && yob!.imbalance() < -0.5, "imb=\(yob?.imbalance() ?? 0)")

    let bybitFunding = Data("""
    {"retCode":0,"result":{"list":[{"symbol":"BTCUSDT","fundingRate":"-0.0002","nextFundingTime":"1797408000000","markPrice":"50000","indexPrice":"49995"}]}}
    """.utf8)
    let yfr = BybitClient.parseFunding(bybitFunding, symbol: "BTCUSDT")
    check("Bybit funding parse", yfr != nil && abs(yfr!.rate - (-0.0002)) < 1e-9)

    let bybitOI = Data("""
    {"retCode":0,"result":{"list":[{"openInterest":"120000","timestamp":"1797386400000"},{"openInterest":"100000","timestamp":"1797300000000"}]}}
    """.utf8)
    let yoi = BybitClient.parseOpenInterest(bybitOI, symbol: "BTCUSDT", markPrice: 50000)
    check("Bybit OI parse", yoi != nil && abs((yoi!.change24hPercent ?? 0) - 20.0) < 1e-6 && yoi!.openInterestUSD == 6_000_000_000)

    let bybitLS = Data("""
    {"retCode":0,"result":{"list":[{"symbol":"BTCUSDT","buyRatio":"0.60","sellRatio":"0.40","timestamp":"1797386400000"}]}}
    """.utf8)
    let yls = BybitClient.parseLongShort(bybitLS, symbol: "BTCUSDT")
    check("Bybit L/S parse", yls != nil && abs(yls!.ratio - 1.5) < 1e-6)

    let okxLiq = Data("""
    {"code":"0","data":[{"details":[{"bkPx":"45000","posSide":"long","side":"sell","sz":"100","ts":"1797386634297"},{"bkPx":"45200","posSide":"short","side":"buy","sz":"200","ts":"1797386634300"}]}]}
    """.utf8)
    let oliq = OKXClient.parseLiquidations(okxLiq, symbol: "BTCUSDT", contractValueInBase: 0.01)
    check("OKX liquidations parse", oliq != nil && oliq!.events.count == 2 && abs(oliq!.longLiquidatedUSD - 45000) < 1e-3 && abs(oliq!.shortLiquidatedUSD - 90400) < 1e-3 && oliq!.netImbalance > 0.3)
}

if !offlineOnly {
    let clients: [ExchangeClient] = [BinanceClient(), BybitClient(), OKXClient()]
    for c in clients {
        for m in MarketType.allCases {
            let tag = "\(c.id.displayName) \(m.shortLabel)"
            do {
                let candles = try await c.candles(symbol: "BTCUSDT", timeframe: .m15, market: m, limit: 200)
                let ordered = zip(candles, candles.dropFirst()).allSatisfy { $0.time < $1.time }
                let sane = candles.allSatisfy { $0.high >= $0.low && $0.high >= $0.bodyHigh && $0.low <= $0.bodyLow }
                check("\(tag) candles", candles.count >= 150 && ordered && sane, "n=\(candles.count) last=\(candles.last.map { Format.price($0.close) } ?? "-") closedLast=\(candles.last?.isClosed ?? false) prevClosed=\(candles.dropLast().last?.isClosed ?? false)")
                let gap = zip(candles, candles.dropFirst()).map { $1.time.timeIntervalSince($0.time) }
                check("\(tag) 15m spacing", gap.allSatisfy { $0 == 900 })
            } catch { print("SKIP \(tag) candles — \(error.localizedDescription)") ; continue }
            do {
                let t = try await c.tickers(market: m)
                let top = t.sorted { $0.quoteVolume > $1.quoteVolume }.prefix(5)
                check("\(tag) tickers", t.count > 50, "n=\(t.count) top=\(top.map { "\($0.symbol) \(Format.compact($0.quoteVolume)) \(Format.percent($0.changePercent))" })")
            } catch { check("\(tag) tickers", false, "\(error)") }
            do {
                let ob = try await c.orderBook(symbol: "BTCUSDT", market: m, limit: 20)
                check("\(tag) orderbook", !ob.bids.isEmpty && !ob.asks.isEmpty && (ob.bestAsk ?? 0) >= (ob.bestBid ?? 0),
                      "spread=\(String(format: "%.4f%%", ob.spreadPercent ?? 0)) imb=\(String(format: "%+.2f", ob.imbalance()))")
            } catch { check("\(tag) orderbook", false, "\(error)") }
        }
    }

    // Live Fear & Greed + OKX futures derivatives + live IndicatorBundle
    do {
        let fng = try await FearGreedClient.fetch()
        check("Live Fear & Greed", (0...100).contains(fng.value) && !fng.classification.isEmpty, "\(fng.value) (\(fng.classification))")
    } catch {
        check("Live Fear & Greed", false, "\(error)")
    }

    do {
        let okx = OKXClient()
        let fr = try await okx.fundingRate(symbol: "BTCUSDT")
        check("Live OKX funding", abs(fr.rate) < 0.1, String(format: "%.5f%% (ann %.1f%%)", fr.ratePercent, fr.annualizedPercent))
        let oi = try await okx.openInterest(symbol: "BTCUSDT")
        check("Live OKX open interest", oi.openInterestUSD > 1_000_000, "$\(Format.compact(oi.openInterestUSD)) chg24h=\(oi.change24hPercent.map { Format.percent($0) } ?? "n/a")")
        let ls = try await okx.longShortRatio(symbol: "BTCUSDT")
        check("Live OKX L/S ratio", ls.ratio > 0 && abs((ls.longRatio + ls.shortRatio) - 1.0) < 1e-6, String(format: "ratio=%.2f (L %.1f%% / S %.1f%%)", ls.ratio, ls.longPercent, ls.shortPercent))
        let liq = try await okx.recentLiquidations(symbol: "BTCUSDT")
        check("Live OKX liquidations", !liq.events.isEmpty && liq.totalUSD > 0, "n=\(liq.events.count) long=$\(Format.compact(liq.longLiquidatedUSD)) short=$\(Format.compact(liq.shortLiquidatedUSD))")

        let liveCandles = try await okx.candles(symbol: "BTCUSDT", timeframe: .h1, market: .futures, limit: 250)
        let bundle = IndicatorBundle.compute(from: liveCandles)
        check("Live IndicatorBundle (BTC 1h)",
              bundle.lastEMA200 != nil && bundle.lastRSI != nil && bundle.lastMACD != nil && bundle.lastADX != nil && bundle.lastSupertrend != nil && bundle.lastBollinger != nil && bundle.lastVWAP != nil,
              "RSI=\(String(format: "%.1f", bundle.lastRSI ?? 0)) ADX=\(String(format: "%.1f", bundle.lastADX?.adx ?? 0)) ATR=\(Format.price(bundle.lastATR ?? 0)) swings=\(bundle.swings.count) S/R=\(bundle.srZones.count)")
    } catch {
        check("Live OKX futures feeds", false, "\(error)")
    }
}

// WebSocket parsers against real captured frames (Linux Foundation has no WebSocket support).
func fixture(_ name: String) -> Data { FileManager.default.contents(atPath: "Fixtures/\(name)") ?? Data() }
func showT(_ u: [TickerUpdate]) -> String { u.map { "\($0.symbol) last=\($0.lastPrice ?? -1) chg=\($0.changePercent ?? -99) qv=\(Format.compact($0.quoteVolume ?? 0))" }.joined() }
func showC(_ c: [Candle]) -> String { c.map { "t=\($0.time) o=\($0.open) h=\($0.high) l=\($0.low) c=\($0.close) v=\($0.volume) closed=\($0.isClosed)" }.joined() }
let bt = BinanceClient.parseTicker(fixture("binance_ticker.json"))
check("Binance WS ticker parse", bt.count == 1 && bt[0].symbol == "BTCUSDT" && (bt[0].lastPrice ?? 0) > 1000 && bt[0].changePercent != nil, showT(bt))
let bk = BinanceClient.parseKline(fixture("binance_kline.json"))
check("Binance WS kline parse", bk.count == 1 && bk[0].close > 1000 && bk[0].high >= bk[0].low, showC(bk))
let yt = BybitClient.parseTicker(fixture("bybit_ticker.json"))
check("Bybit WS ticker parse", yt.count == 1 && (yt[0].lastPrice ?? 0) > 1000 && abs(yt[0].changePercent ?? 99) < 50, showT(yt))
let yk = BybitClient.parseKline(fixture("bybit_kline.json"), topic: "kline.1.BTCUSDT")
check("Bybit WS kline parse", yk.count >= 1 && yk[0].close > 1000, showC(yk))
let ots = OKXClient.parseTicker(fixture("okx_ticker_spot.json"), market: .spot)
check("OKX WS spot ticker parse", ots.count == 1 && ots[0].symbol == "BTCUSDT" && (ots[0].quoteVolume ?? 0) > 1e6, showT(ots))
let otw = OKXClient.parseTicker(fixture("okx_ticker_swap.json"), market: .futures)
check("OKX WS swap ticker parse", otw.count == 1 && otw[0].symbol == "BTCUSDT" && (otw[0].quoteVolume ?? 0) > 1e6, showT(otw))
check("OKX WS spot msg ignored for futures", OKXClient.parseTicker(fixture("okx_ticker_spot.json"), market: .futures).isEmpty)
let ok = OKXClient.parseKline(fixture("okx_candle.json"))
check("OKX WS candle parse", ok.count == 1 && ok[0].close > 1000, showC(ok))
check("Pong ignored", OKXClient.parseKline(Data("pong".utf8)).isEmpty && BybitClient.parseTicker(Data("{\"op\":\"pong\"}".utf8)).isEmpty)

// Payload JSON
let sample = (0..<3).map { i in Candle(time: Date(timeIntervalSince1970: 1_700_000_000 + Double(i) * 60), open: 1, high: 2, low: 0.5, close: 1.5, volume: 10, isClosed: true) }
let payload = ChartPayload.full(candles: sample, ema20: [nil, 1.2, 1.3], ema50: [nil, nil, nil], ema200: [nil, nil, nil], showEMA: true, showVolume: true, precision: 4, symbol: "BTCUSDT", upVolume: "#0f0", downVolume: "#f00")
let parsed = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any]
check("Payload JSON", (parsed?["bars"] as? [Any])?.count == 3 && (parsed?["ema20"] as? [Any])?.count == 2, String(payload.prefix(160)))

// View-model & MarketDataService logic on the main actor
await MainActor.run {
    let defaults = UserDefaults(suiteName: "apex-test-\(UUID().uuidString)")!
    let settings = AppSettings(defaults: defaults)
    check("Settings defaults", settings.watchlist == Symbol.defaultWatchlist && settings.marketType == .futures && settings.enabledExperts.count == Expert.allCases.count)
    settings.chartEngine = .tradingView
    settings.setExpert(.news, enabled: false)
    let reloaded = AppSettings(defaults: defaults)
    check("Settings persist", reloaded.chartEngine == .tradingView && !reloaded.isEnabled(.news))
    check("Source order", settings.dataSourceOrder == [.binance, .bybit, .okx])
    settings.autoFallback = false
    check("Source order no fallback", settings.dataSourceOrder == [.binance])
    settings.autoFallback = true

    let market = MarketDataService(settings: settings)
    let store = WatchlistStore(market: market, settings: settings)
    store.add("DOGEUSDT"); store.move(fromOffsets: IndexSet(integer: 5), toOffset: 0)
    check("Watchlist add/move", settings.watchlist.first == "DOGEUSDT" && settings.watchlist.count == 6, "\(settings.watchlist)")
    store.remove("DOGEUSDT")
    check("Watchlist remove", settings.watchlist == Symbol.defaultWatchlist)

    let vm = ChartViewModel(symbol: "BTCUSDT", timeframe: .m1, market: .spot)
    check("VM apply without history is no-op", vm.apply(sample[0]))
}

// Async MarketContext fallback integration test
if !offlineOnly {
    let defaults = UserDefaults(suiteName: "apex-ctx-\(UUID().uuidString)")!
    let settings = await MainActor.run { AppSettings(defaults: defaults) }
    let market = await MainActor.run { MarketDataService(settings: settings) }
    let ctx = await market.marketContext(symbol: "BTCUSDT", market: .futures)
    check("MarketContext full fallback",
          ctx.orderBook != nil && ctx.funding != nil && ctx.openInterest != nil && ctx.longShort != nil && ctx.liquidations != nil && ctx.fearGreed != nil,
          "ob=\(ctx.orderBook != nil) fr=\(ctx.funding != nil) oi=\(ctx.openInterest != nil) ls=\(ctx.longShort != nil) liq=\(ctx.liquidations != nil) fng=\(ctx.fearGreed?.value ?? -1)")

    let runner = await MainActor.run { CouncilRunner(market: market, settings: settings) }
    let evalResult = await runner.evaluate(symbol: "BTCUSDT", timeframe: .m15, market: .futures)
    check("Live MTF CouncilRunner (BTC 15m -> 1h & 4h)",
          evalResult != nil && evalResult!.signal.htfConfirmations.count == 2 && evalResult!.signal.votes.count == Expert.allCases.count,
          evalResult.map { "\($0.signal.summary) · HTF=\($0.signal.htfConfirmations.map { "\($0.timeframe.label):\($0.bias.label)" })" } ?? "nil")
}

print("\nSUMMARY: \(passCount) passed, \(failCount) failed")
exit(failCount == 0 ? 0 : 1)
