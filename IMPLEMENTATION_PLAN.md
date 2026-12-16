# Apex Signals — Implementation Plan & Handoff

## Current Status
- **Phase 1 (Core)** is complete, committed on `main`, and ready to push to GitHub (`ryderxyz911-hash/apex-signals`, public).
- **Verified so far:**
  - Foundation-only Core (`Tests/LinuxCheck`) compiles and passes **35/35 checks** against live Binance/OKX REST endpoints and captured live WebSocket frames (Binance, Bybit, OKX).
  - Bundled TradingView Lightweight Charts v5.4.0 (`ApexSignals/Resources/Chart/chart.html`) verified in a real browser with 500 live BTC candles, volume, EMA 20/50/200, OHLC legend, crosshair, and live updates.
  - Full SwiftUI/iOS 26 code reviewed line-by-line for Xcode 26 / Liquid Glass / Swift Charts API correctness.
- **Not yet done:** First real macOS Xcode 26 compilation via GitHub Actions (`build-ipa.yml`). Push to GitHub, watch Actions, fix any Xcode 26 SDK compiler quirks if they appear, and verify `ApexSignals.ipa` is produced.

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
   - **Risk Manager** (veto power: R:R < 1.5, choppy market / low ADX, HTF conflict; sets ATR-based SL & TP1–TP3)
9. **Weighting:** Adaptive weights based on each expert's rolling last-50-signal win rate per coin/timeframe, plus manual override sliders in Settings.
10. **Validation:** Built-in historical backtester (replaying Binance/fallback candles) + live forward tracking via paper trading.
11. **Alerts:** In-app scanner + local notifications + optional Telegram Bot alerts (user pastes bot token + chat ID).
12. **Universe:** Custom watchlist (default BTC, ETH, SOL, BNB, XRP) + Top-50 USDT volume Market Scanner.
13. **Charts:** All 3 switchable engines — Lightweight Charts v5 (bundled offline), Native Swift Charts, TradingView Widget.
14. **Visual Style:** True-black OLED "pro terminal", **iOS 26+ Liquid Glass** (`glassEffect`, `GlassEffectContainer`, `.buttonStyle(.glass)`), neon green `#00E59B` / red `#FF3B5C`, haptics, confidence gauge, Expert Council breakdown, plus Light/System theme toggle.
15. **Psychology:** Market sentiment expert + personal Discipline Guard (daily loss limit, tilt lock after 3 consecutive losses, cooldown timer, overtrade/SL warnings) + Trade Journal with mood/reason logging and weekly AI review.
16. **Auto-Trade Safety:** Both **Semi-auto** (Face ID confirm per trade) and **Guarded full-auto** (Testnet first, trade-only API key verification with withdrawal disabled, leverage cap default 5x, fixed % risk sizing default 1%, SL+TP attached on every order, Discipline Guard kill-switch), switchable in Settings.
17. **Build & Sideload:** Public GitHub repo + GitHub Actions `xcode-27` runner (macOS 27 + Xcode 27) producing unsigned `ApexSignals.ipa` for **SideStore** on **iOS 27.0.1** (deployment target `iOS 26.0`).
18. **App Name & ID:** **Apex Signals** (`com.apexsignals.app`).

---

## Immediate Next Step (Finish Phase 1 Release)
1. Create/connect public GitHub repo `apex-signals` in the Project.
2. Push `main` to GitHub.
3. Monitor `.github/workflows/build-ipa.yml` on `xcode-27` via `gh run watch` / `gh run view --log-failed`.
4. Fix any Xcode 26 / iOS 26 SDK compile issues until `ApexSignals-unsigned-ipa` artifact succeeds.
5. Tag `v0.1.0` so the unsigned IPA is published on GitHub Releases for SideStore download.

---

## Detailed Roadmap (Phases 2–5)

### Phase 2 — Quant Council, Multi-Timeframe, Adaptive Weights & Paper Trading (`v0.2.0`)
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
- **Verification:** Add unit tests in `Tests/LinuxCheck` for every indicator, expert vote, risk veto, adaptive weight update, and paper trade resolution. Build & verify `v0.2.0` IPA on CI.

### Phase 3 — AI Council, Backtester, Setup Scanner & Alerts (`v0.3.0`)
- **AI Council (`Core/AI`):**
  - Unified LLM client supporting **Gemini**, **OpenAI**, **Anthropic Claude**, and **OpenRouter** using keys from `Keychain`.
  - Structured JSON prompts: feeds full quant summary + futures psychology + optional crypto news headlines (CryptoPanic / RSS) to expert personas + moderator, producing JSON votes that still pass through `RiskManager`.
  - **Manual trigger only** ("Ask the Council" button on Chart & Council screens), cached per candle close.
- **Historical Backtester (`Core/Backtest`):**
  - Fetches paginated historical candles (weeks/months) from exchange REST APIs.
  - Replays the Quant Council bar-by-bar with realistic SL/TP/fee/slippage simulation.
  - Outputs win rate, profit factor, max drawdown, Sharpe-like expectancy, per-expert accuracy breakdown, and trade list inside `PortfolioView`.
- **Setup Scanner (`Features/Scanner`):**
  - Runs the Quant Council across the top-50 USDT pairs (rate-limited concurrency) and ranks strongest Long/Short setups with confidence badges.
- **Alerts (`Core/Alerts`):**
  - `UNUserNotificationCenter` local notifications when new high-confidence signals trigger while app is active/background-refreshed.
  - Optional **Telegram Bot** sender (Keychain-stored bot token + chat ID, test button in Settings).

### Phase 4 — Trader Psychology Guard & Trade Journal (`v0.4.0`)
- **Discipline Guard (`Core/Psychology`):**
  - Configurable rules in Settings: daily loss limit (% or $), consecutive loss tilt lock (default 3 losses), cooldown timer, max trades/day, warning on moving/removing SL.
  - Visual lock banner/overlay blocking new orders (and warning on manual entries) during cooldown.
- **Trade Journal (`SwiftData` + UI):**
  - Attach mood tag, pre-trade thesis, checklist, and post-trade reflection to paper or real trades.
  - Weekly AI Review (manual trigger using configured AI provider): analyzes journal entries + trade outcomes and highlights behavioral leaks (e.g., time-of-day tilt, revenge trading).

### Phase 5 — Auto-Trading with Strict Guard Rails (`v0.5.0`)
- **Exchange Trading Clients (Signed REST):**
  - Binance Testnet (`testnet.binancefuture.com` / `testnet.binance.vision`) & Bybit Testnet first; live endpoints gated behind explicit confirmation.
  - HMAC-SHA256 signing using CryptoKit; API keys & secrets stored strictly in Keychain.
  - Startup permission check: verifies withdrawal permission is **disabled** before allowing activation.
- **Execution Modes (Switchable in Settings):**
  - **Semi-auto:** pre-fills position size (fixed % risk from SL distance), leverage (capped, default ≤ 5x), Entry, SL, TP; requires **Face ID (`LocalAuthentication`)** tap to execute.
  - **Guarded full-auto:** auto-executes qualifying council signals while app is foregrounded, enforcing risk %, leverage cap, mandatory SL+TP orders, and Discipline Guard halt rules.
- **Safety:** Always defaults to Paper mode; Testnet required before unlocking live toggle; Face ID required to flip from Paper/Testnet to Live.
