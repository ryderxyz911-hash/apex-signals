import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

func check(_ name: String, _ cond: Bool, _ detail: String = "") {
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
        } catch { print("FAIL \(tag) tickers — \(error)") }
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

// View-model logic on the main actor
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
exit(0)
