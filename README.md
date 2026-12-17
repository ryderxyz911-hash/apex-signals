# Apex Signals

A native iOS crypto signal app with Liquid Glass design: an expert council of trading strategies, multi-timeframe confirmation, paper trading, historical backtesting, Top-50 setup scanner, alerts, discipline guard, trade journal, weekly AI psychology review, optional AI agents, and signed auto-trading with strict guard rails. Built in **Swift / SwiftUI for iOS 26+** and shipped as an **unsigned IPA** for SideStore.

> **Not financial advice.** No indicator, expert system or AI predicts markets reliably. Apex Signals is built to *measure* every signal (paper trading, per-expert win rates, backtests) so you trust only what the numbers prove.

## Status: All 5 Phases Complete (`v0.6.0` — Build 7)

| Phase | Scope | Status |
|---|---|---|
| 1 (`v0.1.0`) | Live Binance/Bybit data (+ OKX fallback), watchlist, 3 chart engines, Liquid Glass UI, settings, IPA CI | ✅ |
| 2 (`v0.2.0`) | Quant Council (7 experts + Risk veto), multi-timeframe, adaptive weights, paper trading + stats, chart overlays | ✅ |
| 3 (`v0.3.0`) | AI Council (Gemini / OpenAI / Claude / OpenRouter), backtester, setup scanner, notifications + Telegram | ✅ |
| 4 (`v0.4.0`) | Discipline guard, trade journal, weekly AI review | ✅ |
| 5 (`v0.5.1`) | Signed auto-trading + hardened ad-hoc signed IPA packaging & CI verification gate | ✅ |
| UX (`v0.6.0`) | **Simple / Pro experience**, first-launch welcome, plain-language Buy / Sell / Wait verdicts, decluttered Settings | ✅ |

### Simple vs Pro
Apex Signals now opens in **Simple** mode (switch any time in *Settings → Experience*):
- **Simple** — Buy / Sell / Wait verdicts with a confidence bar, a 3-line trade plan (Enter near / Exit if wrong / Take profit), five friendly timeframes, practice (paper) trading, and only the essential settings. Expert votes are one tap away.
- **Pro** — the full terminal: all expert cards and weights, derivatives context, backtester, leaderboard, signal history, chart engines & overlays, market-data and auto-trading settings.

### Phase 1–5 features
- **Markets**: live watchlist over WebSockets, 24h sparklines, live Quant Council signal badges, market breadth, Spot/Perp switch, add/search/reorder coins
- **Chart**: switchable engines (**Pro** bundled Lightweight Charts v5, **Native** Swift Charts, **TradingView** widget), 11 timeframes (1m–1W), EMA 20/50/200, volume, live **Entry / SL / TP1–TP3** signal overlays, interactive Council breakdown sheet, Discipline Guard banner, and manual-only **"Ask AI"** trigger
- **Quant Council**: full pure-Swift indicator & SMC engine (EMA/SMA/RMA, RSI, MACD, Stoch RSI, ATR, ADX, Supertrend, Bollinger/Keltner Squeeze, VWAP, OBV, CVD, S/R, BOS/CHoCH, Order Blocks, FVGs, liquidity sweeps, candlestick patterns, RSI divergences), 7 Quant experts + **Risk Manager veto** (R:R ≥ 1.5, ADX chop filter, HTF conflict check), multi-timeframe confirmation across the next 2 higher timeframes, and live futures sentiment feeds (order book imbalance, funding rate, open interest, L/S ratio, liquidations, Fear & Greed)
- **AI Council**: unified async LLM client supporting **Google Gemini**, **OpenAI**, **Anthropic Claude**, and **OpenRouter** with Keychain-stored API keys; live crypto news headlines (**CryptoPanic** keyed API + automatic **CoinDesk / Cointelegraph** RSS fallback) powering the **News** expert in AI mode; structured JSON debate + moderator synthesis & key risk; **manual-only** `"Ask the Council"` trigger cached per candle close; mandatory `RiskManager` pass-through (never bypasses veto or 1.5R)
- **Portfolio, Per-Expert Detail, Backtester, Trade Journal & Live Execution**: SwiftData-persisted paper trading (fixed % risk sizing, 40%/35%/25% partial TPs with breakeven/trailing SL, editable SL with widening confirmation), live equity curve, win rate, profit factor, max drawdown, rolling 50-signal per-expert leaderboard tapping into **Per-Expert Stats Detail**, a built-in **Historical Backtester** (paginated exchange klines, bar-by-bar zero-lookahead replay, conservative SL-first intrabar tie-break, configurable fee/slippage bps, equity curve, expert accuracy, and trade log), a dedicated **Journal** tab with quick-journal actions on positions and automatic closed-trade P&L/R sync, and a **Live / Testnet Execution** section displaying exchange positions & execution logs with unambiguous **`PAPER` / `TESTNET` / `LIVE`** badges
- **Discipline Guard, Trade Journal & Weekly AI Review**: configurable daily loss limit (% of equity or fixed USD), 3-loss consecutive tilt lock + cooldown timer, max trades/day cap, overtrade velocity warnings, and stop-loss widening/removal warnings; live countdown lock banners across Council, Chart, and Portfolio blocking new paper/auto entries during active locks; SwiftData-persisted Trade Journal (`JournalEntryRecord`) with 7 mood tags (`Calm`, `Confident`, `FOMO`, `Fearful`, `Tilted`, `Revenge`, `Patient`), pre-trade thesis, interactive 5-item checklist, post-trade reflection/lesson, filterable feed + mood-vs-win-rate analytics; and manual-trigger locally cached **Weekly AI Review** (reusing all 4 AI providers) surfacing 0–100 discipline score, 4 UTC session stats, behavioral leaks, strengths, and action items
- **Signed Auto-Trading & Safety Rails**: HMAC-SHA256 request signing using Apple `CryptoKit` with a pure-Swift SHA-256/HMAC fallback for Linux (`CryptoKit == PureSwift` parity verified on macOS CI); signed REST clients for **Binance** (Spot Testnet `testnet.binance.vision`, Futures Testnet `testnet.binancefuture.com`, Live `api.binance.com` / `fapi.binance.com`) and **Bybit** (Testnet `api-testnet.bybit.com`, Live `api.bybit.com`) with API keys & secrets stored strictly in Keychain (`SecretStore`); startup API permission audit (`GET /sapi/v1/account/apiRestrictions` / `GET /v5/user/query-api`) that **hard-rejects** keys with withdrawals enabled; always cold-starts in **Paper** mode (`ExecutionMode.paper`); requires verified **Testnet** validation plus **Face ID (`LocalAuthentication`)** to unlock Live mode; switchable **Semi-Auto** (pre-filled fixed % risk size from Entry→SL distance, default 1%; capped leverage, default ≤ 5x; Entry + mandatory SL + TP1–TP3 in a Face ID confirmation sheet) and **Guarded Full-Auto** (foreground auto-execution enforcing risk %, leverage cap, Spot short block, mandatory SL+TP attachment on every order, max open positions, **Discipline Guard kill-switch**, and an instant visible emergency **"Pause Auto-Trading"** control)
- **Scanner**: live **Top-50 USDT Quant Setup Scanner** running the on-device Quant Council across top volume pairs with bounded concurrency (4 concurrent tasks), progress/cancel, Spot/Perp & timeframe selectors, All / Long / Short / High Confidence filters, setup-strength ranking, and one-tap navigation into Chart or Expert Council
- **Alerts & Settings**: `UNUserNotificationCenter` local notifications (permission status + recovery + shared 30%–95% confidence threshold + 15-minute cooldown), optional **Telegram Bot** alerts (Keychain bot token & chat ID + `"Send Test Message"` button), **Discipline Guard** rules (`DisciplineSettingsView`), **Auto-Trading & Exchange Keys** (`AutoTradingSettingsView`, `ExchangeKeysView`), optional CryptoPanic news token, exchange fallback, chart engine & overlays, theme, haptics, expert toggles & manual weight sliders

### Data sources & fallback
Primary exchange (Binance or Bybit) → the other one → OKX. For Binance spot, the app also tries Binance's public mirror `data-api.binance.vision`. Binance blocks US IPs and Bybit blocks some regions; the fallback handles this automatically.

## Build the IPA (no Mac needed)
Every push to `main` runs `.github/workflows/build-ipa.yml` on GitHub's macOS 26 runner (`macos-26-intel`: macOS 26 + Xcode 26.6, iOS 26.5 SDK):
1. `xcodegen generate` creates `ApexSignals.xcodeproj` from `project.yml`
2. `xcodebuild` builds a Release version for `iphoneos` (failing immediately on any compile error)
3. `Payload/ApexSignals.app` is stripped of extended attributes, ad-hoc signed (`codesign --force --sign - --timestamp=none`), packaged with uncompressed `Info.plist` into **`ApexSignals.ipa`**, and validated by a strict Mach-O + ZIP verification gate
4. Uploaded directly as **`ApexSignals.ipa`** (no `.zip` wrapper) in Actions Artifacts, and attached to GitHub Releases on version tags (`v*`)

### Build locally on a Mac (optional)
```bash
brew install xcodegen
xcodegen generate
open ApexSignals.xcodeproj   # Xcode 26+
```

## Install with SideStore or LiveContainer
1. Download **`ApexSignals.ipa`** directly from **[GitHub Releases](https://github.com/ryderxyz911-hash/apex-signals/releases/latest)** (no `.zip` extraction needed — **do not** unzip `ApexSignals.ipa`).
2. Confirm the downloaded `ApexSignals.ipa` is **`~4.6 MB`** in the iOS Files app (remove any older smaller copies from `Downloads`).
3. Import `ApexSignals.ipa` directly into **SideStore** (`My Apps → +`) or **LiveContainer** (`Apps → + → Import IPA`). SideStore/LiveContainer re-signs it with your Apple ID.
4. Refresh in SideStore at least every **7 days** (free Apple ID limit; at most 3 sideloaded apps at once, or unlimited via LiveContainer).

## Project layout
```
ApexSignals/
  App/                 entry point, tab bar, cross-tab AppRouter
  Core/
    AI/                unified LLM client (4 providers), NewsClient, AICouncilService
    Alerts/            LocalAlertService, TelegramAlertClient, AlertService
    Backtest/          BacktestModels, pure-Swift BacktestEngine, BacktestStore
    Council/           Quant experts, RiskManager veto, adaptive weights, paper trading engine
    Indicators/        EMA/SMA/RMA, RSI, MACD, ADX, ATR, Supertrend, Squeeze, VWAP, OBV/CVD, SMC
    Models/            candles, tickers, timeframes, experts, settings enums
    Networking/        HTTP/WebSocket + Binance, Bybit, OKX clients with historical pagination
    Persistence/       SwiftData models (incl. JournalEntryRecord) & PersistenceController
    Psychology/        DisciplineGuard, JournalModels, PsychologyStore, WeeklyAIReviewService
    Services/          settings, market data fallback, watchlist, CouncilRunner, PortfolioStore, ScannerService, Keychain
    Trading/           HMACSigner (CryptoKit + pure-Swift), Binance/Bybit signed clients, BiometricAuth, TradingSafety, OrderExecutor, TradingCoordinator
    Util/              formatting
  DesignSystem/        Liquid Glass theme, Content-Layer SurfaceCard & shared controls
  Features/            Markets, Chart, Council, Scanner, Psychology (DisciplineBanner), Trading (OrderConfirmationSheet, AutoTradingControls), Portfolio (+ Backtest, Journal, Weekly AI Review, LiveExecutionSection, ExecutionModeBadge & Expert Detail), Settings (+ Alerts, Discipline, AutoTrading & ExchangeKeys)
  Resources/           assets, bundled Lightweight Charts page
Tests/LinuxCheck/      compiles the core on Linux and macOS (deterministic offline suite + optional live exchange checks)
```

### Verification & running the core tests (Linux or macOS)
```bash
# Deterministic offline unit suite — zero network calls (0 outbound sockets):
#   Linux:  498 offline unit tests (496 common + 2 Linux Keychain fallback)
#   macOS:  501 offline unit tests (496 common + 4 SwiftData round-trip + 1 CryptoKit == PureSwift HMAC-SHA256 parity)
cd Tests/LinuxCheck && swift run LinuxCheck --offline

# Full suite including live exchange REST checks:
cd Tests/LinuxCheck && swift run
```

- **Full offline E2E verification**: **344** deterministic offline E2E tests across all 27 features (Tier 1 = 138, Tier 2 = 164, Tier 3 = 27, Tier 4 = 15, `0` outbound sockets) + strict iOS 27 Liquid Glass static audit (`0` failures, `0` advisories).

## Third-party
- [TradingView Lightweight Charts](https://github.com/tradingview/lightweight-charts) v5.4.0, Apache-2.0 (bundled)
