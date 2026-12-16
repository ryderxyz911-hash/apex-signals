import SwiftUI
import WebKit

/// Engine 1: TradingView Lightweight Charts, bundled in the app (works offline).
struct LightweightChartView: UIViewRepresentable {
    let vm: ChartViewModel
    /// Passed explicitly so SwiftUI re-runs `updateUIView` on every change.
    let revision: Int
    let liveTick: Int
    let signalRevision: Int
    let showEMA: Bool
    let showVolume: Bool
    let showSignalOverlay: Bool
    let isDark: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.userContentController.add(WeakScriptHandler(context.coordinator), name: "apex")
        config.suppressesIncrementalRendering = true

        let web = WKWebView(frame: .zero, configuration: config)
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        web.scrollView.isScrollEnabled = false
        web.scrollView.bounces = false
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.navigationDelegate = context.coordinator
        context.coordinator.webView = web

        if let url = Bundle.main.url(forResource: "chart", withExtension: "html") {
            web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        let c = context.coordinator
        c.vm = vm
        c.wanted = .init(revision: revision,
                         liveTick: liveTick,
                         signalRevision: signalRevision,
                         showEMA: showEMA,
                         showVolume: showVolume,
                         showSignalOverlay: showSignalOverlay,
                         isDark: isDark)
        c.render()
    }

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        web.configuration.userContentController.removeScriptMessageHandler(forName: "apex")
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        struct State: Equatable {
            var revision: Int
            var liveTick: Int
            var signalRevision: Int
            var showEMA: Bool
            var showVolume: Bool
            var showSignalOverlay: Bool
            var isDark: Bool
        }

        weak var webView: WKWebView?
        weak var vm: ChartViewModel?
        var wanted: State?
        private var drawn: State?
        private var ready = false

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
            switch type {
            case "ready":
                ready = true
                drawn = nil
                render()
            case "needsReload":
                drawn = nil
                render()
            default:
                break
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {}

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            ready = false
            drawn = nil
            webView.reload()
        }

        private func themeJSON(_ dark: Bool) -> String {
            let t: [String: Any] = dark ? [
                "text": "rgba(235,235,245,0.75)", "grid": "rgba(255,255,255,0.05)",
                "crosshair": "rgba(255,255,255,0.35)", "labelBg": "#2A2A35",
                "up": Theme.upHex, "down": Theme.downHex,
                "ema": ["#FFB020", "#22D3EE", "#A78BFA"]
            ] : [
                "text": "rgba(20,20,30,0.75)", "grid": "rgba(0,0,0,0.06)",
                "crosshair": "rgba(0,0,0,0.35)", "labelBg": "#3A3A48",
                "up": "#00B377", "down": Theme.downHex,
                "ema": ["#E08E00", "#0891B2", "#7C3AED"]
            ]
            return ChartPayload.encode(t)
        }

        func render() {
            guard ready, let web = webView, let vm, let wanted else { return }
            var script = ""
            if drawn == nil || drawn?.isDark != wanted.isDark {
                script += "apex.applyTheme(\(themeJSON(wanted.isDark)));"
            }
            let needsFull = drawn == nil
                || drawn?.revision != wanted.revision
                || drawn?.showEMA != wanted.showEMA
                || drawn?.showVolume != wanted.showVolume
            if needsFull {
                guard !vm.candles.isEmpty else {
                    if !script.isEmpty { web.evaluateJavaScript(script, completionHandler: nil) }
                    return
                }
                let payload = ChartPayload.full(
                    candles: vm.candles, ema20: vm.ema20, ema50: vm.ema50, ema200: vm.ema200,
                    showEMA: wanted.showEMA, showVolume: wanted.showVolume, precision: vm.pricePrecision,
                    symbol: vm.symbol, upVolume: Theme.upVolumeHex, downVolume: Theme.downVolumeHex)
                script += "apex.setData(\(payload));"
            } else if drawn?.liveTick != wanted.liveTick, let last = vm.last {
                let payload = ChartPayload.update(
                    candle: last, ema20: vm.ema20.last ?? nil, ema50: vm.ema50.last ?? nil,
                    ema200: vm.ema200.last ?? nil, precision: vm.pricePrecision,
                    upVolume: Theme.upVolumeHex, downVolume: Theme.downVolumeHex)
                script += "apex.update(\(payload));"
            }
            if needsFull || drawn?.signalRevision != wanted.signalRevision || drawn?.showSignalOverlay != wanted.showSignalOverlay {
                let sigPayload = ChartPayload.signalLevels(vm.displayedPlan,
                                                           precision: vm.pricePrecision,
                                                           visible: wanted.showSignalOverlay)
                script += "apex.setSignalLevels(\(sigPayload));"
            }
            drawn = wanted
            if !script.isEmpty { web.evaluateJavaScript(script, completionHandler: nil) }
        }
    }
}

/// Breaks the WKUserContentController → handler retain cycle.
final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?

    init(_ target: WKScriptMessageHandler) { self.target = target }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}
