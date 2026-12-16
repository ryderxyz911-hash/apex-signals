# Apex Signals: Product & Technical Spec

Native iOS crypto signal app. **Swift 6 + SwiftUI, iOS 26+ (Liquid Glass)**, shipped as an **unsigned IPA** built by GitHub Actions and sideloaded with **SideStore** onto iOS 27.0.1.

> [!WARNING]
> No signal engine can guarantee accuracy. Apex Signals is built to **measure** its own accuracy: paper trading, per-expert win rates and backtests. You then trust only what the numbers prove.

## Decisions (from the interview)

| # | Topic | Decision |
|---|---|---|
| 1 | Markets | Crypto |
| 2 | Signal engine | **Two modes, switchable in Settings:** Quant Council (on-device, rule-based experts) and AI Council (quant numbers + AI agents debate and vote) |
| 3 | AI provider | Selectable in Settings: Gemini, OpenAI, Claude, OpenRouter. You add your own key (stored in Keychain) |
| 4 | Execution | Default: signals + paper trading. Real auto-trading is an opt-in toggle |
| 5 | Timeframes | Pick any from 1m to 1D; each signal is confirmed on the next two higher timeframes |
| 6 | Market type | Spot + Futures/Perpetuals (long & short) |
| 7 | Exchanges | Binance main, Bybit fallback |
| 8 | Experts | All 8, each can be switched on/off and has its own stats screen |
| 9 | Weighting | Adaptive (rolling 50-signal win rate per coin/TF) + manual override sliders |
| 10 | Validation | Built-in backtester + live forward tracking |
| 11 | Alerts | Local notifications + optional Telegram bot |
| 12 | Coverage | Watchlist (BTC, ETH, SOL, BNB, XRP + custom) + top-50 USDT scanner |
| 13 | Charts | All 3 engines, switchable: Lightweight Charts (bundled), native Swift Charts, TradingView widget |
| 14 | Style | Dark OLED "pro terminal", Liquid Glass, neon candles, haptics, confidence gauge, Expert Council screen; light theme toggle |
| 15 | Psychology | Market sentiment expert + personal discipline guard + trade journal with weekly AI review |
| 16 | Auto-trade safety | Both modes, switchable: **Semi-auto** (confirm each order with Face ID) and **Guarded full-auto** (testnet first, trade-only keys, leverage cap, % risk sizing, SL+TP always attached) |
| 17 | Build | Public GitHub repo (free unlimited macOS CI) + GitHub Actions `xcode-27` runner (macOS 27, Xcode 27), which outputs an unsigned `.ipa` |
| 18 | Target | iOS 26+ deployment, SideStore on iOS 27.0.1 |
| 19 | AI calls | **Manual only**: you tap "Ask the Council" (keeps API costs low) |
| 20 | Delivery | 5 phases, each producing a working IPA |
| 21 | Name | **Apex Signals** |

## Architecture

```mermaid
flowchart TD
    WS["Binance / Bybit WebSocket + REST"] --> MD["MarketDataService (candles, order book, funding, OI, L/S ratio, liquidations)"]
    FG["Fear & Greed API"] --> MD
    MD --> IND["Indicator Engine (pure Swift, SIMD)"]
    IND --> QC["Quant Council: 7 experts score -100..+100"]
    QC --> RISK["Risk Manager (veto, ATR-based SL/TP, min 1.5R)"]
    QC -. "Ask the Council (manual)" .-> AIC["AI Council: one LLM agent per expert + a moderator, JSON votes"]
    AIC --> RISK
    RISK --> SIG["Signal (side, entry, SL, TP1-3, confidence, reasons)"]
    SIG --> PAPER["Paper Trader + Stats (SwiftData)"]
    PAPER --> W["Adaptive Weights"] --> QC
    SIG --> ALERT["Local notification / Telegram"]
    SIG --> GUARD["Discipline Guard"] --> EXEC["Order Executor (testnet / semi / full)"]
```

### The Expert Council
| Expert | Inputs |
|---|---|
| Trend | EMA 20/50/200, Supertrend, ADX, higher-timeframe alignment |
| Momentum | RSI, MACD, Stoch RSI, divergences |
| Price Action / SMC | S/R, BOS/CHoCH, order blocks, FVGs, liquidity sweeps, candle patterns |
| Volume / Order flow | Volume spikes, VWAP, OBV, CVD, order-book imbalance |
| Psychology / Sentiment | Fear & Greed, funding, OI, long/short ratio, liquidations (fades crowd extremes) |
| Volatility | Bollinger Bands, ATR, squeeze breakouts |
| News (AI mode only) | Crypto headlines read by the AI |
| **Risk Manager** | Veto power: R:R, chop filter, timeframe conflict, sets SL/TP |

### App tabs
1. **Markets**: watchlist, live prices, mini-sparklines, consensus badges
2. **Chart**: candles plus indicator overlays and signal lines (entry, SL, TP)
3. **Council**: confidence gauge, each expert's vote and reasoning, "Ask the Council" (AI)
4. **Scanner**: top-50 pairs ranked by setup strength
5. **Portfolio**: paper/real positions, stats, per-expert leaderboard, backtester, journal
6. **Settings**: modes, experts, weights, AI provider and keys, chart engine, alerts, guard rules, auto-trading

### Tech stack
- SwiftUI + Observation, SwiftData, Swift Concurrency (`URLSessionWebSocketTask`), Swift Charts, `WKWebView` for Lightweight Charts / TradingView
- Keychain for secrets, LocalAuthentication (Face ID), UserNotifications, BackgroundTasks (best effort)
- XcodeGen `project.yml` (so the project can be generated on CI with no `.xcodeproj` merge pain)
- GitHub Actions: `xcode-27` runner (macOS 27 + Xcode 27, iOS 27 SDK) → `xcodebuild` with signing disabled → package `Payload/` → `ApexSignals.ipa` uploaded as an artifact/release

## Delivery phases
1. **Core**: data layer (Binance + Bybit fallback), watchlist, all 3 chart engines, Liquid Glass UI, settings, CI that produces an IPA
2. **Quant Council**: 7 experts + Risk veto, multi-timeframe confirmation, adaptive weights, paper trading + stats
3. **AI Council + tools**: multi-provider AI, backtester, scanner, local notifications + Telegram
4. **Psychology**: discipline guard, journal, weekly AI review
5. **Auto-trading**: testnet → semi-auto → guarded full-auto

## Known platform limits
- SideStore (free Apple ID): the app must be refreshed every 7 days, and at most 3 sideloaded apps at once.
- No Apple push notifications for sideloaded apps, and iOS limits background work. Scanning and auto-trading run reliably only while the app is open; Telegram covers alerts.
- Binance blocks US IPs; Bybit fallback covers part of that.
