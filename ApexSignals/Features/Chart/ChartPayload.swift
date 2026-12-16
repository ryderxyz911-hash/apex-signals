import Foundation

/// Builds the JSON passed into the bundled Lightweight Charts page.
enum ChartPayload {
    /// Lightweight Charts renders timestamps as UTC; shift so the axis shows the user's local time.
    static func chartTime(_ date: Date, timeZone: TimeZone = .current) -> Int {
        Int(date.timeIntervalSince1970) + timeZone.secondsFromGMT(for: date)
    }

    private static func round(_ v: Double, _ precision: Int) -> Double {
        let p = pow(10.0, Double(min(precision + 2, 12)))
        return (v * p).rounded() / p
    }

    static func bar(_ c: Candle, precision: Int, up: String, down: String) -> [String: Any] {
        [
            "time": chartTime(c.time),
            "open": round(c.open, precision), "high": round(c.high, precision),
            "low": round(c.low, precision), "close": round(c.close, precision),
            "volume": c.volume,
            "volColor": c.isBullish ? up : down
        ]
    }

    private static func line(_ candles: [Candle], _ values: [Double?], precision: Int) -> [[String: Any]] {
        zip(candles, values).compactMap { c, v in
            v.map { ["time": chartTime(c.time), "value": round($0, precision)] }
        }
    }

    static func full(candles: [Candle], ema20: [Double?], ema50: [Double?], ema200: [Double?],
                     showEMA: Bool, showVolume: Bool, precision: Int, symbol: String,
                     upVolume: String, downVolume: String) -> String {
        let obj: [String: Any] = [
            "symbol": symbol,
            "precision": precision,
            "showEMA": showEMA,
            "showVolume": showVolume,
            "bars": candles.map { bar($0, precision: precision, up: upVolume, down: downVolume) },
            "ema20": showEMA ? line(candles, ema20, precision: precision) : [],
            "ema50": showEMA ? line(candles, ema50, precision: precision) : [],
            "ema200": showEMA ? line(candles, ema200, precision: precision) : []
        ]
        return encode(obj)
    }

    static func update(candle: Candle, ema20: Double?, ema50: Double?, ema200: Double?,
                       precision: Int, upVolume: String, downVolume: String) -> String {
        var obj: [String: Any] = ["bar": bar(candle, precision: precision, up: upVolume, down: downVolume)]
        let t = chartTime(candle.time)
        if let ema20 { obj["ema20"] = ["time": t, "value": round(ema20, precision)] }
        if let ema50 { obj["ema50"] = ["time": t, "value": round(ema50, precision)] }
        if let ema200 { obj["ema200"] = ["time": t, "value": round(ema200, precision)] }
        return encode(obj)
    }

    static func encode(_ obj: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: obj),
              let s = String(data: data, encoding: .utf8) else { return "{}" }
        return s
    }
}
