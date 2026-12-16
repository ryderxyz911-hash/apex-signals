# Apex Signals

A native iOS crypto signal app with Liquid Glass design: an expert council of trading strategies, multi-timeframe confirmation, paper trading and optional AI agents. Built in **Swift / SwiftUI for iOS 26+** and shipped as an **unsigned IPA** for SideStore.

> **Not financial advice.** No indicator, expert system or AI predicts markets reliably. Apex Signals is built to *measure* every signal (paper trading, per-expert win rates, backtests) so you trust only what the numbers prove.

## Status: Phase 1 (Core)

| Phase | Scope | Status |
|---|---|---|
| 1 | Live Binance/Bybit data (+ OKX fallback), watchlist, 3 chart engines, Liquid Glass UI, settings, IPA CI | ✅ |
| 2 | Quant Council (7 experts + Risk veto), multi-timeframe, adaptive weights, paper trading + stats | ⏳ |
| 3 | AI Council (Gemini / OpenAI / Claude / OpenRouter), backtester, setup scanner, notifications + Telegram | ⏳ |
| 4 | Discipline guard, trade journal, weekly AI review | ⏳ |
| 5 | Auto-trading: testnet → semi-auto (Face ID) → guarded full-auto | ⏳ |

### Phase 1 features
- **Markets**: live watchlist over WebSockets, 24h sparklines, market breadth, Spot/Perp switch, add/search/reorder coins
- **Chart**: switchable engines:
  - **Pro**: TradingView Lightweight Charts v5, bundled in the app so it works offline. Pinch zoom, pan, crosshair, OHLC legend, volume, EMA 20/50/200
  - **Native**: Swift Charts candlesticks with an auto-fitting Y axis, pinch zoom and selection
  - **TradingView**: the official TradingView widget (needs internet)
- 11 timeframes (1m to 1W), live candle streaming with automatic gap re-sync, landscape full screen
- **Scanner**: top-50 USDT pairs by volume, gainers, losers or volatility
- **Council**: Quant/AI mode switch and per-expert toggles (the engine arrives in Phase 2)
- **Settings**: exchange plus automatic fallback, chart engine, theme, haptics, AI provider keys (Keychain)

### Data sources & fallback
Primary exchange (Binance or Bybit) → the other one → OKX. For Binance spot, the app also tries Binance's public mirror `data-api.binance.vision`. Binance blocks US IPs and Bybit blocks some regions; the fallback handles this automatically.

## Build the IPA (no Mac needed)
Every push to `main` runs `.github/workflows/build-ipa.yml` on GitHub's newest Apple runner (`xcode-27`: macOS 27 + Xcode 27, iOS 27 SDK):
1. `xcodegen generate` creates `ApexSignals.xcodeproj` from `project.yml`
2. `xcodebuild` builds a Release version for `iphoneos` with code signing disabled
3. `Payload/ApexSignals.app` is zipped into **`ApexSignals.ipa`**

Download it from **Actions → latest run → Artifacts → `ApexSignals-unsigned-ipa`**. Pushing a tag such as `v0.1.0` also attaches the IPA to a GitHub Release.

### Build locally on a Mac (optional)
```bash
brew install xcodegen
xcodegen generate
open ApexSignals.xcodeproj   # Xcode 26+
```

## Install with SideStore
1. Download `ApexSignals.ipa` to your iPhone (Files app).
2. Open **SideStore → My Apps → +** and pick the IPA. SideStore signs it with your Apple ID.
3. Refresh in SideStore at least every **7 days** (free Apple ID limit; at most 3 sideloaded apps at once).

## Project layout
```
ApexSignals/
  App/                 entry point + tab bar
  Core/
    Models/            candles, tickers, timeframes, experts, settings enums
    Networking/        HTTP/WebSocket + Binance, Bybit, OKX clients
    Services/          settings, market data with fallback, watchlist, Keychain
    Indicators/        EMA / SMA / RSI (more in Phase 2)
    Util/              formatting
  DesignSystem/        Liquid Glass theme + components
  Features/            Markets, Chart, Council, Scanner, Portfolio, Settings
  Resources/           assets, bundled Lightweight Charts page
Tests/LinuxCheck/      compiles the core on Linux and tests it against live exchanges
```

### Running the core tests (Linux or macOS)
```bash
cd Tests/LinuxCheck && swift run
```
The tests check indicator math, formatting and settings persistence. They also run every exchange client against live REST endpoints, and run the WebSocket parsers against captured live frames.

## Third-party
- [TradingView Lightweight Charts](https://github.com/tradingview/lightweight-charts) v5.4.0, Apache-2.0 (bundled)
