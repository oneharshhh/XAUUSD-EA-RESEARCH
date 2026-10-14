# XAUUSD EA V2 — Variant B Strong-Candle Rebuild

## Status
This is a new strategy file and branch; the prior diagnostic EA remains unchanged.

- Source: `XAUUSD_EA_V2_VariantB_StrongCandle.mq5`
- Branch: `feature/variant-b-strong-candle`
- Intended use: demo accounts only
- Compilation: must be checked in MetaEditor; this GitHub workflow cannot run the MetaTrader compiler.

## Entry rules
Evaluate only after a new M15 bar begins, using the just-completed M15 candle. A signal requires all of:
- Candle body at least 40 MT5 points
- Body at least 1.20 times the average absolute body of the previous 20 completed M15 candles (signal candle excluded)
- Close in the top/bottom 20% of candle range
- Opposing-side wick under 30% of full candle range
- Close separated from previous candle close by at least 10 MT5 points
- London or New York configured GMT session
- Spread no greater than 0.12 × M15 ATR(14)
- No strong opposing H4 trend, as defined by EMA 50/100, DI direction and ADX >= 25
- Current quote no more than 100 MT5 points from the signal close
- No EA-owned open position, daily lock, trade-count lock, loss-streak lock or cooldown

Entry is a market order. No pending order is left waiting for a stale signal.

## Risk and management
- 0.50% equity risk target per trade; maximum lot 0.02
- Volume is rounded down to broker volume step; if minimum volume exceeds risk budget, skip
- Uses `OrderCalcProfit()` for cash-risk sizing and validates observed fill risk
- Stop beyond signal candle low/high by configurable point buffer (default 20 points)
- Fixed 2R target recalculated from observed fill; if post-fill validation/adjustment fails, requests a close
- ATR trailing begins at +1.5R
- Daily loss guard 5%; this is not a guaranteed hard cap under gaps, slippage, rejected close requests or terminal/network failure
- Runtime logs include symbol point/tick/contract and volume specs, candle checks, filter failures, sizing, order results, management and exits

## Session time note
The default windows are 07:00–11:00 GMT and 13:00–17:00 GMT. These are fixed GMT windows and do **not** automatically adjust for UK/US daylight-saving time. Adjust the inputs seasonally if you want the sessions to track local London/New York clock time.

## Required validation before demo
1. Open the source in MetaEditor and compile. Do not attach it if there are any errors.
2. Attach to the broker's exact XAUUSD symbol on an M15 chart, with Algo Trading enabled.
3. Confirm Experts/Journal shows `VB2_INIT` with expected `digits`, `point`, `tickSize`, `contract`, `volMin`, `volStep`, and stop/freeze levels.
4. Confirm account is demo and `InpDemoOnly=true`.
5. Review signal logs and all order rejection logs. Do not change risk limits to force a trade.
6. First run should be observed closely; no profitability is implied by successful compilation or demo execution.
