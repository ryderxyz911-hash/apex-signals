import SwiftUI
import WebKit

/// Engine 3: the official TradingView Advanced Chart widget (needs internet; uses TradingView's own data feed).
struct TradingViewWidgetView: UIViewRepresentable {
    let symbol: String
    let exchange: ExchangeID
    let market: MarketType
    let timeframe: Timeframe
    let isDark: Bool

    static func tvSymbol(_ symbol: String, exchange: ExchangeID, market: MarketType) -> String {
        let prefix: String
        switch exchange {
        case .binance: prefix = "BINANCE"
        case .bybit: prefix = "BYBIT"
        case .okx: prefix = "OKX"
        }
        return "\(prefix):\(symbol)\(market == .futures ? ".P" : "")"
    }

    private var key: String {
        "\(Self.tvSymbol(symbol, exchange: exchange, market: market))|\(timeframe.tradingViewInterval)|\(isDark)"
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        let web = WKWebView(frame: .zero, configuration: config)
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        web.scrollView.isScrollEnabled = false
        web.scrollView.bounces = false
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        guard context.coordinator.loadedKey != key else { return }
        context.coordinator.loadedKey = key
        web.loadHTMLString(html, baseURL: URL(string: "https://www.tradingview.com"))
    }

    final class Coordinator {
        var loadedKey: String?
    }

    private var html: String {
        let tvSymbol = Self.tvSymbol(symbol, exchange: exchange, market: market)
        let theme = isDark ? "dark" : "light"
        let bg = isDark ? "#000000" : "#F2F3F7"
        let tz = TimeZone.current.identifier
        return """
        <!DOCTYPE html>
        <html><head>
        <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no">
        <style>html,body,#tv{margin:0;padding:0;height:100%;width:100%;background:\(bg);overflow:hidden}</style>
        </head><body>
        <div id="tv"></div>
        <script src="https://s3.tradingview.com/tv.js"></script>
        <script>
          new TradingView.widget({
            container_id: "tv",
            autosize: true,
            symbol: "\(tvSymbol)",
            interval: "\(timeframe.tradingViewInterval)",
            timezone: "\(tz)",
            theme: "\(theme)",
            style: "1",
            locale: "en",
            backgroundColor: "\(bg)",
            hide_side_toolbar: false,
            allow_symbol_change: false,
            withdateranges: true,
            save_image: false,
            studies: ["MAExp@tv-basicstudies", "Volume@tv-basicstudies"]
          });
        </script>
        </body></html>
        """
    }
}
