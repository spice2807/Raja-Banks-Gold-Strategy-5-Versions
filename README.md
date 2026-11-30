# Raja Banks' 1H Confirmation + 15m Entry (Gold) — Coded & Backtested

**Free MT5 Expert Advisor by [Backtest the Hype](https://www.youtube.com/@backtestthehype)**

I coded Raja Banks' "1-hour confirmation, 15-minute entry" gold strategy and backtested it on XAUUSD from January 2021 to November 2026 in MetaTrader 5, with spreads and commission included.

▶️ **Watch the video:** https://youtu.be/mnnMhuQWxwk
🔬 **Test your own strategy:** https://backtestthehype.com
💬 **Telegram:** https://t.me/morbillzcapitalfx

> The strategy idea belongs to Raja Banks. The code, the exact definitions and the backtests are by Backtest the Hype. This is our mechanical reading of his method, not his official rules. For education and entertainment, not financial advice.

---

## What's in this repo

| File | What it is |
|---|---|
| `BTH_W16_RajaBanks_EA.mq5` | The MetaTrader 5 Expert Advisor (v2.00) used in the video. All 5 test versions. |
| `BTH_W16_Common.mqh`, `BTH_Swing.mqh` | Shared code the EA needs. Keep them in the same folder as the EA. |

## The rules (buys; sells are the mirror)

1. A bullish 1-hour candle body-closes above the last 1-hour swing high (break of structure).
2. A bearish 1-hour candle, then a bullish 1-hour candle = "support".
3. The next 1-hour candle dips at least 5% of the bullish candle's body below its open, but never below its low (that kills the setup).
4. Inside that candle, on the 15-minute chart: a red candle, then a bullish candle that closes above the red candle's low. Buy stop 1 tick above its high, valid for the next 15-minute candle. Stop = 1 tick below that bullish candle's low.

**Our calls** (things the video doesn't pin down): gold only, the 5% dip, London + New York hours (07–17 UTC), max 2 trades a day, and the fixed 1R/2R/3R targets (he gives no fixed target).

## The 5 versions — change only `InpVersion`

| Version | Exit | Trades | Win rate | Net R (after costs) | Profit factor | Max drawdown | Worst losing streak |
|---|---|---|---|---|---|---|---|
| **V1** | His process: 90% off at the nearest 15m swing high, trail the rest | 832 | 35.1% | **+4.4R** | 1.01 | 27.4R | 14 |
| V2 | Fixed 1R | 830 | 49.6% | **−20.6R** | 0.95 | 41.4R | 11 |
| V3 | Fixed 2R | 814 | 35.6% | **+39.1R** | 1.07 | 36.4R | 19 |
| V4 | Fixed 3R | 796 | 26.5% | **+25.8R** | 1.04 | 53.9R | 19 |
| V5 | Trail the previous 15m low, no target | 832 | 33.5% | **+38.5R** | 1.12 | 20.6R | 14 |

XAUUSD, M15, 2021-01-01 → 2026-11-01, MT5 "Every tick based on real ticks", 1R = fixed risk per trade.

## How to run it

1. In MetaTrader 5: **File → Open Data Folder → MQL5 → Experts**. Put all three files in the same folder there.
2. Open **MetaEditor**, open `BTH_W16_RajaBanks_EA.mq5`, press **Compile**.
3. In the **Strategy Tester**: pick the EA, symbol **XAUUSD**, timeframe **M15**, model **Every tick based on real ticks**.
4. Change only **TEST VERSION** (1–5) and run.

Want to change a rule without coding? Paste the video link at **[backtestthehype.com](https://backtestthehype.com)** and twist it your way.

---

*Past results do not guarantee future returns. Test on a demo account first.*
