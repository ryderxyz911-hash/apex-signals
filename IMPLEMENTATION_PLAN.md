# Apex Signals — Implementation Plan & Handoff

## Current Status
- **Phase 1 (`v0.1.0`)**: Published on GitHub Releases (`ApexSignals.ipa`, compiled on `xcode-27` / Xcode 27.2 / iOS 27.2 SDK).
- **Phase 2 (`v0.2.0`)**: Published on GitHub Releases (`ApexSignals.ipa`) — futures & sentiment feeds, pure-Swift indicator & SMC engine, 7 Quant experts + Risk Manager veto, multi-timeframe confirmation, SwiftData persistence, paper trading + adaptive rolling-50 weights, chart Entry/SL/TP overlays, live Council/Portfolio/Settings UI.
- **Phase 3 (`v0.3.0`)**: Published on GitHub Releases (`ApexSignals.ipa`) — unified 4-provider AI Council (`Gemini`, `OpenAI`, `Anthropic Claude`, `OpenRouter`) with live crypto headlines (`CryptoPanic` + CoinDesk/Cointelegraph RSS fallback), manual-only `"Ask the Council"` trigger cached per candle close, mandatory `RiskManager` pass-through, paginated historical candle fetcher & pure-Swift bar-by-bar Backtester inside `PortfolioView`, Per-Expert Stats Detail screen, live Top-50 Quant Setup Scanner with cross-tab `AppRouter` navigation, and Local Notifications + Telegram Bot alerts.
- **Phase 4 (`v0.4.0`)**: Published on GitHub Releases (`ApexSignals.ipa`) — Discipline Guard (`DisciplineGuard.swift`, `DisciplineBanner`, `DisciplineSettingsView`) with configurable daily loss limit (% or $), 3-loss consecutive tilt lock + cooldown timer, max trades/day cap, overtrade & SL widening warnings, and live countdown lock banners blocking new paper/auto entries across `CouncilView`, `ChartScreen`, and `PortfolioView`; SwiftData-persisted Trade Journal (`JournalModels.swift`, `JournalEntryRecord`, `JournalView`, `JournalEntrySheet`) with 7 mood tags, interactive 5-item checklist, filterable feed, quick-journal & SL-edit actions, and mood-vs-win-rate analytics; manual-only fingerprint-cached Weekly AI Review (`WeeklyAIReviewService.swift`, `WeeklyAIReviewSheet`) wired through `PsychologyStore` & `PortfolioStore`.
- **Phase 5 (`v0.5.0`, Build `5`)**: **Complete (All 5 Phases Complete)** — Signed Auto-Trading with Strict Guard Rails (`ApexSignals/Core/Trading/*`, `ApexSignals/Features/Trading/*`, `LiveExecutionSection`, `ExecutionModeBadge`, `AutoTradingSettingsView`, `ExchangeKeysView`): HMAC-SHA256 request signing via Apple `CryptoKit` + pure-Swift SHA-256/HMAC fallback for Linux (`CryptoKit == PureSwift` parity verified on macOS CI), Binance & Bybit Testnet/Live signed REST clients with Keychain-only credentials, startup withdrawal-permission hard-rejection (`GET /sapi/v1/account/apiRestrictions` & `GET /v5/user/query-api`), Paper cold-start default (`ExecutionMode.paper`), Testnet-before-Live validation + Face ID (`LocalAuthentication`) gate, Semi-Auto Face ID confirmation sheet (`OrderConfirmationSheet`), Guarded Full-Auto with Discipline Guard kill-switch & instant emergency Pause (`AutoTradingControls`), and unambiguous `PAPER` / `TESTNET` / `LIVE` badges.
- **Verification Summary**:
  - `Tests/LinuxCheck --offline`: **498** offline unit tests on Linux (`496` common + `2` Linux Keychain) and **501** offline unit tests on macOS CI (`496` common + `4` SwiftData round-trip + `1` `CryptoKit == PureSwift` HMAC-SHA256 parity), `0` warnings, `0` outbound sockets.
  - Full offline E2E suite: **344** deterministic offline E2E tests across all 27 features (Tier 1 = 138, Tier 2 = 164, Tier 3 = 27, Tier 4 = 15, `0` outbound sockets) + strict iOS 27 Liquid Glass static audit (`0` failures, `0` advisories).

---

## Locked User Decisions (All 21)
1. **Markets:** Crypto (Spot + Futures/Perpetuals).
2. **Signal Engine:** Two switchable modes in Settings — **Quant Council** (on-device, rule-based) and **AI Council** (quant metrics + LLM agents debate & vote).
3. **AI Providers:** Selectable in Settings — Gemini, OpenAI, Anthropic Claude, OpenRouter. User brings own API key (stored in iOS Keychain).
4. **AI Call Policy:** **Manual only** ("Ask the Council" button) to keep API costs minimal.
5. **Execution:** Signals + paper trading by default; real auto-trading opt-in toggle in Settings.
6. **Timeframes:** Multi-timeframe (1m–1W selectable; signals confirmed on next 2 higher timeframes).
7. **Exchanges:** Binance primary, Bybit backup, plus silent fallback to OKX and `data-api.binance.vision` for region blocks.
8. **Experts (All 8, individually toggleable):**
   - Trend (EMA 20/50/200, Supertrend, ADX, HTF alignment)
   - Momentum (RSI, MACD, Stoch RSI, divergences)
   - Price Action / SMC (S/R, BOS/CHoCH, order blocks, FVGs, liquidity sweeps, candle patterns)
   - Volume & Order Flow (volume spikes, VWAP, OBV, CVD, order-book imbalance)
   - Psychology & Sentiment (Fear & Greed index, funding rate, open interest, L/S ratio, liquidations — contrarian fade at extremes)
   - Volatility (Bollinger Bands, ATR, squeeze breakouts)
   - News (AI mode only — crypto headlines)
   - **Risk Manager** (veto power: R:R ≥ 1.5, choppy market / low ADX, HTF conflict; sets ATR-based SL & TP1–TP3)
9. **Weighting:** Adaptive weights based on each expert's rolling last-50-signal win rate per coin/timeframe, plus manual override sliders in Settings.
10. **Validation:** Built-in historical backtester (replaying Binance/fallback candles) + live forward tracking via paper trading.
11. **Alerts:** In-app scanner + local notifications + optional Telegram Bot alerts (user pastes bot token + chat ID).
12. **Universe:** Custom watchlist (default BTC, ETH, SOL, BNB, XRP) + Top-50 USDT volume Market Scanner.
13. **Charts:** All 3 switchable engines — Lightweight Charts v5 (bundled offline), Native Swift Charts, TradingView Widget.
14. **Visual Style:** True-black OLED "pro terminal", **iOS 26+ Liquid Glass** (`glassEffect`, `GlassEffectContainer`, `.buttonStyle(.glass)`), neon green `#00E59B` / red `#FF3B5C`, haptics, confidence gauge, Expert Council breakdown, plus Light/System theme toggle.
15. **Psychology:** Market sentiment expert + personal Discipline Guard (daily loss limit, tilt lock after 3 consecutive losses, cooldown timer, overtrade/SL warnings) + Trade Journal with mood/reason logging and weekly AI review.
16. **Auto-Trade Safety:** Both **Semi-auto** (Face ID confirm per trade) and **Guarded full-auto** (Testnet first, trade-only API key verification with withdrawal disabled, leverage cap default 5x, fixed % risk sizing default 1%, SL+TP attached on every order, Discipline Guard kill-switch), switchable in Settings.
17. **Build & Sideload:** Public GitHub repo + GitHub Actions `macos-26-intel` runner (macOS 26 + Xcode 26.6, iOS 26.5 SDK) producing unsigned arm64 `ApexSignals.ipa` for **SideStore** on **iOS 26+** (deployment target `iOS 26.0`).
18. **App Name & ID:** **Apex Signals** (`com.apexsignals.app`).

---

## Completion Summary — All 5 Phases Delivered (`v0.1.0` → `v0.5.0`)
1. **Phase 1 (`v0.1.0`) ✅:** Live Binance/Bybit (+ OKX / `data-api.binance.vision`) feeds, watchlist, 3 chart engines, Liquid Glass UI, unsigned IPA CI.
2. **Phase 2 (`v0.2.0`) ✅:** Pure-Swift indicator & SMC engine, 7 Quant experts + Risk Manager veto, MTF confirmation, adaptive weights, SwiftData paper trading & chart overlays.
3. **Phase 3 (`v0.3.0`) ✅:** 4-provider AI Council + crypto news, paginated historical Backtester, Top-50 Setup Scanner, Local Notifications + Telegram Bot alerts.
4. **Phase 4 (`v0.4.0`) ✅:** Discipline Guard (loss cap, tilt lock, cooldown, SL/overtrade warnings), SwiftData Trade Journal, locally cached Weekly AI Review.
5. **Phase 5 (`v0.5.0`, Build `5`) ✅:** Signed Binance & Bybit Testnet/Live REST trading clients (`CryptoKit` + pure-Swift HMAC-SHA256), startup withdrawal-permission hard-reject, Paper cold-start default, Testnet-before-Live + Face ID gate, Semi-Auto Face ID confirmation sheet, Guarded Full-Auto with Discipline Guard kill-switch & emergency Pause, `PAPER`/`TESTNET`/`LIVE` badges, 498 Linux / 501 macOS offline unit tests, and 344/344 offline E2E + strict Liquid Glass audit pass.

---

## Detailed Roadmap (Phases 2–5)

### Phase 2 — Quant Council, Multi-Timeframe, Adaptive Weights & Paper Trading (`v0.2.0`) ✅
- **Expanded Market Data (`Core/Networking`):**
  - Order book depth snapshot (`depth`), futures funding rate, open interest, top trader long/short ratio, recent liquidations (Binance Futures + Bybit + OKX fallbacks), and Fear & Greed API (`api.alternative.me/fng/`).
- **Full Indicator Engine (`Core/Indicators`):**
  - Pure Swift: EMA/SMA, RSI, MACD, Stochastic RSI, ADX/DI, ATR, Supertrend, Bollinger Bands + Keltner squeeze, VWAP, OBV, CVD approximation, pivot S/R, swing structure (BOS/CHoCH), order blocks, FVGs, liquidity sweeps, candlestick patterns, RSI/price divergences.
- **Quant Expert Council (`Core/Council`):**
  - `ExpertVote` model (`expert`, `score: -100...100`, `confidence`, `reasons: [String]`, `vetoReason: String?`).
  - All 7 quant experts + `RiskManager` (veto logic + ATR SL + TP1/TP2/TP3 + min 1.5R check).
  - Multi-timeframe runner: analyzes chosen TF + `timeframe.confirmationTimeframes` (next 2 higher TFs).
  - Weighted consensus engine combining enabled experts + adaptive weights + manual overrides.
- **Persistence & Paper Trading (`SwiftData`):**
  - Models: `SignalRecord`, `PaperPosition`, `ExpertPerformance` (rolling 50 signals per expert/symbol/TF).
  - Automatic paper trade tracking: monitors live prices/candles to resolve TP1/TP2/TP3 or SL hits, updates P&L, win rate, profit factor, max drawdown, and recalculates adaptive expert weights.
- **UI Upgrades:**
  - Draw signal lines (Entry, SL, TP1–TP3) on Lightweight Charts and Native Swift Charts.
  - Real `CouncilView` with live animated confidence gauge, consensus badge, expandable expert vote cards with reasons, and manual weight override sliders in Settings.
  - Real `PortfolioView` with paper account balance, open/closed paper trades, equity curve, and per-expert leaderboard (filterable by coin/TF).
- **Verification:** Unit tests in `Tests/LinuxCheck` for every indicator, expert vote, risk veto, adaptive weight update, and paper trade resolution; `v0.2.0` IPA verified and published.

### Phase 3 — AI Council, Backtester, Setup Scanner & Alerts (`v0.3.0`) ✅
- **AI Council (`Core/AI`):**
  - Unified LLM client supporting **Gemini**, **OpenAI**, **Anthropic Claude**, and **OpenRouter** using keys from `Keychain`.
  - Structured JSON prompts: feeds full quant summary + futures psychology + optional crypto news headlines (CryptoPanic / CoinDesk & Cointelegraph RSS fallback) to expert personas + moderator, producing JSON votes that still pass through `RiskManager`.
  - **Manual trigger only** ("Ask the Council" button on Chart & Council screens), cached per candle close.
- **Historical Backtester (`Core/Backtest`):**
  - Fetches paginated historical candles (weeks/months) from exchange REST APIs.
  - Replays the Quant Council bar-by-bar with realistic SL-first intrabar tie-break, partial TP1–TP3, and fee/slippage simulation.
  - Outputs win rate, profit factor, max drawdown, Sharpe-like expectancy, equity curve, per-expert accuracy breakdown, and trade list inside `PortfolioView`, plus tappable `ExpertDetailStatsView` from the leaderboard.
- **Setup Scanner (`Core/Services/ScannerService.swift` + `Features/Scanner`):**
  - Runs the Quant Council across the top-50 USDT pairs (rate-limited bounded concurrency) and ranks strongest Long/Short setups with confidence badges, filters, and Chart/Council cross-tab routing.
- **Alerts (`Core/Alerts` + `Features/Settings/AlertsSettingsView.swift`):**
  - `UNUserNotificationCenter` local notifications when new high-confidence signals trigger (permission recovery + 15-minute cooldown).
  - Optional **Telegram Bot** sender (Keychain-stored bot token + chat ID, "Send Test Message" button in Settings).

### Phase 4 — Trader Psychology Guard & Trade Journal (`v0.4.0`) ✅
- **Discipline Guard (`Core/Psychology` + `DisciplineBanner` + `DisciplineSettingsView`):**
  - Configurable rules in Settings: daily loss limit (% or $), consecutive loss tilt lock (default 3 losses), cooldown timer, max trades/day, overtrade velocity threshold, and warning on widening/removing SL.
  - Visual lock banner with live countdown across `CouncilView`, `ChartScreen`, and `PortfolioView` blocking new paper/auto orders (and warning on manual entries) during cooldown or daily loss breach.
- **Trade Journal (`SwiftData` `JournalEntryRecord` + `PsychologyStore` + `JournalView` + `JournalEntrySheet` + `WeeklyAIReviewSheet`):**
  - Attach mood tag (`Calm`, `Confident`, `FOMO`, `Fearful`, `Tilted`, `Revenge`, `Patient`), pre-trade thesis, 5-item checklist, and post-trade reflection/lesson to paper or standalone trades with mood-vs-win-rate analytics.
  - Weekly AI Review (manual trigger using configured AI provider, locally fingerprint-cached): analyzes 7-day journal entries + trade outcomes across 4 UTC sessions and highlights behavioral leaks, strengths, and action items.

### Phase 5 — Signed Auto-Trading with Strict Guard Rails (`v0.5.0`) ✅
- **Exchange Trading Clients (Signed REST — `Core/Trading`):**
  - **Binance** (Spot Testnet `testnet.binance.vision`, Futures Testnet `testnet.binancefuture.com`, Live `api.binance.com` / `fapi.binance.com`) and **Bybit** (Testnet `api-testnet.bybit.com`, Live `api.bybit.com`).
  - HMAC-SHA256 signing via Apple `CryptoKit` (`#if canImport(CryptoKit)`) with pure-Swift SHA-256/HMAC fallback for Linux (`CryptoKit == PureSwift` parity verified on macOS CI); API keys & secrets stored strictly in Keychain (`SecretStore`).
  - Startup permission check (`GET /sapi/v1/account/apiRestrictions` on Binance / `GET /v5/user/query-api` on Bybit): hard-rejects keys with withdrawals enabled before allowing activation.
- **Execution Modes (Switchable in Settings — `AutoTradingSettingsView`, `ExchangeKeysView`, `OrderConfirmationSheet`, `AutoTradingControls`):**
  - **Semi-auto:** pre-fills position size (fixed % risk from Entry→SL distance, default 1%), leverage (hard-capped, default ≤ 5x), Entry, mandatory SL + TP1–TP3 in a Liquid Glass confirmation sheet requiring **Face ID (`LocalAuthentication`)** tap per trade.
  - **Guarded full-auto:** auto-executes qualifying council signals while the app is foregrounded, strictly enforcing risk %, leverage cap, Spot short block, mandatory SL+TP attachment on every order, max open positions, **Discipline Guard kill-switch** (immediately halts auto-trading when locked), and a visible emergency **"Pause Auto-Trading"** toggle.
- **Safety & Visibility:** Always cold-starts in **Paper** mode (`ExecutionMode.paper`); verified **Testnet** validation required before unlocking the Live switch; **Face ID** (`NSFaceIDUsageDescription` configured in `project.yml`) required to unlock Live mode; real/testnet positions & execution logs displayed in `PortfolioView` (`LiveExecutionSection`) with unambiguous `PAPER` / `TESTNET` / `LIVE` badges (`ExecutionModeBadge`).
- **Verification:** `Tests/LinuxCheck --offline` passes **498/498** on Linux (`496` common + `2` Linux Keychain) and **501/501** on macOS CI (`496` common + `4` SwiftData round-trip + `1` `CryptoKit == PureSwift` HMAC-SHA256 parity); full offline E2E suite passes **344/344** across all 27 features (Tier 1 = 138, Tier 2 = 164, Tier 3 = 27, Tier 4 = 15, `0` outbound sockets) with strict iOS 27 Liquid Glass static audit (`0` failures, `0` advisories).
