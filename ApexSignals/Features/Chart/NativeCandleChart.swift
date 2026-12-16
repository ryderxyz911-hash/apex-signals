import SwiftUI
import Charts

/// Engine 2: 100% native Swift Charts candlesticks with pan, pinch-zoom and a crosshair.
struct NativeCandleChart: View {
    let candles: [Candle]
    let ema20: [Double?]
    let ema50: [Double?]
    let ema200: [Double?]
    let showEMA: Bool
    let showVolume: Bool
    let showSignalOverlay: Bool
    let tradePlan: TradePlan?
    let precision: Int

    private static let maxBars = 300
    @State private var visibleCount: Double = 70
    @State private var pinchBase: Double?
    @State private var scrollX: Int = 0
    @State private var selected: Int?
    @State private var didInitialScroll = false

    private struct Bar: Identifiable {
        let id: Int
        let candle: Candle
        let e20: Double?
        let e50: Double?
        let e200: Double?
    }

    private var bars: [Bar] {
        // Stable ids (index in the full candle array) so scroll/selection don't drift on new candles.
        let start = max(0, candles.count - Self.maxBars)
        return (start..<candles.count).map { src in
            Bar(id: src, candle: candles[src],
                e20: ema20.indices.contains(src) ? ema20[src] : nil,
                e50: ema50.indices.contains(src) ? ema50[src] : nil,
                e200: ema200.indices.contains(src) ? ema200[src] : nil)
        }
    }

    private func computeYDomain(for window: [Bar]) -> ClosedRange<Double> {
        var minLow = window.map(\.candle.low).min() ?? 0
        var maxHigh = window.map(\.candle.high).max() ?? 1
        let baseSpan = max(maxHigh - minLow, maxHigh * 0.002)
        if showSignalOverlay, let plan = tradePlan {
            // Gently include SL and TP1 (plus TP2/TP3 if nearby) without squashing candles.
            let nearBound = baseSpan * 1.6
            for level in [plan.stopLoss, plan.entry, plan.tp1, plan.tp2, plan.tp3] {
                if level >= minLow - nearBound && level <= maxHigh + nearBound {
                    minLow = min(minLow, level)
                    maxHigh = max(maxHigh, level)
                }
            }
        }
        let pad = max((maxHigh - minLow) * 0.08, maxHigh * 0.0005)
        return (minLow - pad)...(maxHigh + pad)
    }

    var body: some View {
        let bars = self.bars
        let count = Int(visibleCount)
        let firstId = bars.first?.id ?? 0
        let lastId = bars.last?.id ?? 0
        let window = bars.filter { $0.id >= scrollX && $0.id <= scrollX + count }
            .nonEmpty ?? Array(bars.suffix(count))
        let yDomain = computeYDomain(for: window)
        let maxVol = window.map(\.candle.volume).max() ?? 1
        // Volume drawn in the bottom 18 % of the price range.
        let volScale = (yDomain.upperBound - yDomain.lowerBound) * 0.18 / max(maxVol, 1e-12)
        let selectedBar = selected.flatMap { s in bars.first { $0.id == s } }

        VStack(alignment: .leading, spacing: 6) {
            legend(selectedBar?.candle ?? bars.last?.candle)
            Chart {
                ForEach(bars) { bar in
                    let c = bar.candle
                    let color = c.isBullish ? Theme.up : Theme.down
                    if showVolume {
                        RectangleMark(x: .value("Index", bar.id),
                                      yStart: .value("V0", yDomain.lowerBound),
                                      yEnd: .value("V1", yDomain.lowerBound + c.volume * volScale),
                                      width: .ratio(0.7))
                            .foregroundStyle(color.opacity(0.25))
                    }
                    RuleMark(x: .value("Index", bar.id),
                             yStart: .value("Low", c.low),
                             yEnd: .value("High", c.high))
                        .lineStyle(StrokeStyle(lineWidth: 1))
                        .foregroundStyle(color)
                    let bodyMin = (c.high - c.low) * 0.002
                    RectangleMark(x: .value("Index", bar.id),
                                  yStart: .value("Open", c.bodyLow),
                                  yEnd: .value("Close", max(c.bodyHigh, c.bodyLow + bodyMin)),
                                  width: .ratio(0.7))
                        .foregroundStyle(color)
                }
                if showEMA {
                    emaLine(bars.compactMap { b in b.e20.map { (b.id, $0) } }, name: "EMA20", color: Theme.amber)
                    emaLine(bars.compactMap { b in b.e50.map { (b.id, $0) } }, name: "EMA50", color: Theme.cyan)
                    emaLine(bars.compactMap { b in b.e200.map { (b.id, $0) } }, name: "EMA200", color: Color(hex: 0xA78BFA))
                }
                if showSignalOverlay, let plan = tradePlan {
                    signalLine(label: "\(plan.side.label)", price: plan.entry, color: Theme.cyan, dashed: true, domain: yDomain)
                    signalLine(label: "SL", price: plan.stopLoss, color: Theme.down, dashed: false, domain: yDomain)
                    signalLine(label: "TP1", price: plan.tp1, color: Theme.up, dashed: true, domain: yDomain)
                    signalLine(label: "TP2", price: plan.tp2, color: Theme.up, dashed: true, domain: yDomain)
                    signalLine(label: "TP3", price: plan.tp3, color: Theme.up, dashed: false, domain: yDomain)
                }
                if let selectedBar {
                    RuleMark(x: .value("Index", selectedBar.id))
                        .foregroundStyle(Color.secondary.opacity(0.6))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    RuleMark(y: .value("Close", selectedBar.candle.close))
                        .foregroundStyle(Color.secondary.opacity(0.4))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
                if let last = bars.last {
                    RuleMark(y: .value("Last", last.candle.close))
                        .foregroundStyle((last.candle.isBullish ? Theme.up : Theme.down).opacity(0.5))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
                        .annotation(position: .trailing, alignment: .center, spacing: 2) {
                            Text(Format.price(last.candle.close))
                                .font(.system(size: 9, weight: .bold)).monospacedDigit()
                                .padding(.horizontal, 4).padding(.vertical, 2)
                                .background(last.candle.isBullish ? Theme.up : Theme.down, in: .rect(cornerRadius: 4))
                                .foregroundStyle(.black)
                        }
                }
            }
            .chartLegend(.hidden)
            .chartYScale(domain: yDomain)
            .chartPlotStyle { $0.clipped() }
            .chartXScale(domain: firstId...(max(lastId, firstId + 1) + 4))
            .chartScrollableAxes(.horizontal)
            .chartXVisibleDomain(length: count)
            .chartScrollPosition(x: $scrollX)
            .chartXSelection(value: $selected)
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { value in
                    AxisGridLine().foregroundStyle(Color.secondary.opacity(0.15))
                    AxisValueLabel {
                        if let i = value.as(Int.self), let bar = bars.first(where: { $0.id == i }) {
                            Text(bar.candle.time, format: .dateTime.hour().minute())
                                .font(.system(size: 9))
                        }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 6)) { value in
                    AxisGridLine().foregroundStyle(Color.secondary.opacity(0.15))
                    AxisValueLabel {
                        if let v = value.as(Double.self) {
                            Text(Format.price(v)).font(.system(size: 9)).monospacedDigit()
                        }
                    }
                }
            }
            .simultaneousGesture(
                MagnifyGesture()
                    .onChanged { value in
                        let base = pinchBase ?? visibleCount
                        if pinchBase == nil { pinchBase = visibleCount }
                        let anchorEnd = scrollX + Int(visibleCount)
                        visibleCount = min(Double(min(Self.maxBars, max(bars.count, 30))),
                                           max(20, base / max(Double(value.magnification), 0.01)))
                        scrollX = max(firstId, anchorEnd - Int(visibleCount))
                    }
                    .onEnded { _ in pinchBase = nil }
            )
        }
        .onAppear { scrollToEnd() }
        .onChange(of: candles.first?.time) { _, _ in
            didInitialScroll = false
            scrollToEnd()
        }
    }

    private func scrollToEnd() {
        guard !didInitialScroll, !candles.isEmpty else { return }
        let start = max(0, candles.count - Self.maxBars)
        scrollX = max(start, candles.count - Int(visibleCount) + 3)
        didInitialScroll = true
    }

    @ChartContentBuilder
    private func emaLine(_ points: [(Int, Double)], name: String, color: Color) -> some ChartContent {
        ForEach(points, id: \.0) { p in
            LineMark(x: .value("Index", p.0), y: .value(name, p.1), series: .value("Series", name))
                .foregroundStyle(color)
                .lineStyle(StrokeStyle(lineWidth: name == "EMA200" ? 2 : 1.2))
                .interpolationMethod(.monotone)
        }
    }

    @ChartContentBuilder
    private func signalLine(label: String, price: Double, color: Color, dashed: Bool, domain: ClosedRange<Double>) -> some ChartContent {
        if domain.contains(price) {
            RuleMark(y: .value(label, price))
                .foregroundStyle(color.opacity(0.85))
                .lineStyle(StrokeStyle(lineWidth: dashed ? 1.2 : 1.6, dash: dashed ? [5, 4] : []))
                .annotation(position: .leading, alignment: .center, spacing: 2) {
                    Text("\(label) \(Format.price(price))")
                        .font(.system(size: 8.5, weight: .bold))
                        .monospacedDigit()
                        .padding(.horizontal, 4).padding(.vertical, 1.5)
                        .background(color.opacity(0.92), in: .capsule)
                        .foregroundStyle(.black)
                }
        }
    }

    @ViewBuilder
    private func legend(_ c: Candle?) -> some View {
        if let c {
            let color = c.isBullish ? Theme.up : Theme.down
            HStack(spacing: 8) {
                legendItem("O", c.open, color)
                legendItem("H", c.high, color)
                legendItem("L", c.low, color)
                legendItem("C", c.close, color)
                Text("V \(Format.compact(c.volume))").foregroundStyle(.secondary)
            }
            .font(.system(size: 11, weight: .semibold))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.7)
        }
    }

    private func legendItem(_ k: String, _ v: Double, _ color: Color) -> some View {
        HStack(spacing: 2) {
            Text(k).foregroundStyle(.secondary)
            Text(Format.price(v)).foregroundStyle(color)
        }
    }
}

private extension Array {
    var nonEmpty: [Element]? { isEmpty ? nil : self }
}
