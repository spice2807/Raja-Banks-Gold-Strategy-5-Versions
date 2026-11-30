//+------------------------------------------------------------------+
//|                       BTH_W16_RajaBanks_EA.mq5                    |
//|                                              Backtest the Hype   |
//|  Raja Banks - "1H confirmation + 15m entry" on gold.              |
//|  REBUILT 14 Nov 18:30 from Daniel's re-read of the video + live   |
//|  streams (raja_banks/spec_final.md "DANIEL 14 Nov 18:13/18:25",   |
//|  screenshots raja_banks/frames/daniel_1..4).                      |
//|  RULES (long; sells = mirror):                                    |
//|   1. The bullish 1H candle body-closes above the 1H structure     |
//|      (body of the last 1H swing high) = BOS or CHoCH ("closed     |
//|      above the zone" [8:30]).                                     |
//|   2. A bearish 1H candle, then a bullish 1H candle = "support".   |
//|   3. Candle 3 (next 1H) dips at least 5% of the bullish candle's  |
//|      body below its open (OUR CALL) but never trades below the    |
//|      bullish candle's low (that kills the setup).                 |
//|   4. Inside candle 3 on the 15-min: a red candle, then a bullish  |
//|      candle that CLOSES above the red candle's low. When it        |
//|      closes: buy stop 1 tick above its high, valid for the next   |
//|      15-min candle. Stop = 1 tick below that bullish candle's low.|
//|   5. V1 manage: 90% off at the nearest 15-min swing high (wick)   |
//|      at least 1R above entry (none -> 2R); stop trails to the low of the previous 15-min candle  |
//|      (a candle breaking the previous low = out).                  |
//|  OUR CALLS: gold · 5% dip · order lives one 15-min candle ·       |
//|   London + New York hours (07-17 UTC) · max 2 trades a day ·      |
//|   1R/2R/3R targets (he gives no fixed target) · sells mirror.     |
//|  TEST VERSION (change only InpVersion):                           |
//|   V1 his process: 90% at 15m swing high + trail previous low      |
//|   V2 fixed 1R   V3 fixed 2R   V4 fixed 3R   (no trail)            |
//|   V5 trail only (previous 15-min low), no target                  |
//|  Tester: XAUUSD M15, "Every tick based on real ticks".            |
//+------------------------------------------------------------------+
#property copyright "Backtest the Hype"
#property version   "2.00"
#property description "Raja Banks 1H confirmation + 15m entry (gold). Coded by Backtest the Hype."

input group "TEST VERSION - change only this"
input int InpVersion = 1;            // Test version 1-5 (see header)

#include "BTH_W16_Common.mqh"

input group "Strategy (optional)"
input double InpPartial  = 0.90;     // V1: share closed at the 15m swing high
input double InpDipPct   = 0.05;     // Candle 3 dip, share of the bullish 1H body
input int    InpStartUTC = 7;        // Entries from (UTC hour, candle 3 start)
input int    InpEndUTC   = 17;       // Entries until (UTC hour)
input bool   InpDebug    = false;    // Print setups + 15m swing candidates
input int    InpMaxDay   = 2;        // Max trades a day (Daniel 15 Nov: 2, each needs a full new setup)
input int    InpHoldMode = 1;        // bullish 15m vs red low: 0 = wick stays above, 1 = close stays above

CSwingFeed FH, FM;
BthStruct  SH;
int    g_day = 0; bool g_traded = false; int g_nDay = 0;
// setup (candle 3)
int      s_dir = 0;
double   s_bullLow = 0, s_body = 0, s_c3Open = 0, s_ordLvl = 0, s_ordStop = 0;
datetime s_c3Start = 0, s_c3End = 0, s_ordEnd = 0, s_sigT = 0;
bool     s_dipped = false;
// position
double p_tgt = 0; bool p_half = false;

bool USDST(const datetime ny)
  {
   MqlDateTime d; TimeToStruct(ny, d);
   if(d.mon < 3 || d.mon > 11) return false;
   if(d.mon > 3 && d.mon < 11) return true;
   MqlDateTime f = d; f.day = 1; f.hour = 0; f.min = 0; f.sec = 0;
   MqlDateTime w; TimeToStruct(StructToTime(f), w);
   int firstSun = 1 + (7 - w.day_of_week) % 7;
   if(d.mon == 3) { int s = firstSun + 7; return d.day > s || (d.day == s && d.hour >= 2); }
   return d.day < firstSun || (d.day == firstSun && d.hour < 2);
  }
datetime UTC(const datetime srv) { datetime ny = NY(srv); return ny + (USDST(ny) ? 4 : 5) * 3600; }
int UTCHour(const datetime srv) { MqlDateTime u; TimeToStruct(UTC(srv), u); return u.hour; }
string UTCStr(const datetime srv) { return TimeToString(UTC(srv), TIME_DATE | TIME_MINUTES); }

// nearest 15-min swing (wick) beyond px on the trade side, among recent swings
double M15Target(const int d, const double px, const double minDist)
  {
   long L = FM.Last(); double best = 0; bool got = false;
   for(int i = ArraySize(FM.sw) - 1; i >= 0; i--)
     {
      if(L - FM.sw[i].peakIdx > 400) break;
      if(FM.sw[i].kind != d) continue;
      double x = FM.sw[i].level; if(d * (x - px) < minDist) continue;   // Daniel 15 Nov: partial swing must be >= 1R away
      if(InpDebug) PrintFormat("RAJA swing cand %s peak %s level %.2f body %.2f label %d", d > 0 ? "high" : "low", UTCStr(FM.sw[i].peakT), x, FM.sw[i].body, FM.sw[i].label);
      if(!got || d * (x - best) < 0) { best = x; got = true; }
     }
   return got ? best : 0;
  }

void Kill(const string why) { if(InpDebug && s_dir != 0) PrintFormat("RAJA setup %s dropped: %s", UTCStr(s_sigT), why); s_dir = 0; s_ordLvl = 0; }

void OnH1(const MqlRates &b)
  {
   FH.Add(b);
   long k = FH.Last();
   WSwing brk; int ch = SH.Update(FH, k, b.close, brk);
   if(InpDebug) PrintFormat("RAJA H1 %s UTC O %.2f H %.2f L %.2f C %.2f trend %d choch %d bos %d sHi %.2f strongHi %.2f sLo %.2f strongLo %.2f", UTCStr(b.time), b.open, b.high, b.low, b.close, SH.trend, ch, SH.bos,
                            SH.hasSHi ? SH.sHi.body : 0, SH.hasStrongHi ? SH.strongHi.body : 0, SH.hasSLo ? SH.sLo.body : 0, SH.hasStrongLo ? SH.strongLo.body : 0);
   if(k - FH.base < 2) return;
   MqlRates pv = FH.r[FH.P(k - 1)];
   int day = NYDay(b.time + 3600);
   if(day != g_day) { g_day = day; g_traded = false; g_nDay = 0; }
   if(HasPos() || g_nDay >= InpMaxDay || s_dir != 0) return;
   int uh = UTCHour(b.time + 3600);
   if(uh < InpStartUTC || uh >= InpEndUTC) return;
   for(int d = 1; d >= -1; d -= 2)
     {
      bool turn = d > 0 ? (pv.close < pv.open && b.close > b.open) : (pv.close > pv.open && b.close < b.open);
      if(!turn) continue;
      // the bullish candle closes above the 1H structure (body of the last 1H swing high) = BOS or CHoCH
      int h = FH.LastSwing(d, k);
      if(InpDebug) PrintFormat("RAJA turn %s UTC dir %d close %.2f zone(body) %.2f wick %.2f", UTCStr(b.time), d, b.close, h >= 0 ? FH.sw[h].body : 0, h >= 0 ? FH.sw[h].level : 0);
      if(h < 0 || d * (b.close - FH.sw[h].body) <= 0) continue;
      s_dir = d; s_bullLow = d > 0 ? b.low : b.high; s_body = MathAbs(b.close - b.open);
      s_c3Start = b.time + 3600; s_c3End = b.time + 7200; s_c3Open = 0; s_dipped = false; s_ordLvl = 0; s_sigT = b.time;
      if(InpDebug) PrintFormat("RAJA setup %s UTC dir %d bullLow %.2f body %.2f", UTCStr(b.time), d, s_bullLow, s_body);
      return;
     }
  }

void OnM15(const MqlRates &b)
  {
   FM.Add(b);
   long k = FM.Last();
   if(InpDebug) PrintFormat("RAJA M15 %s UTC O %.2f H %.2f L %.2f C %.2f", UTCStr(b.time), b.open, b.high, b.low, b.close);
   // V1 + V5: trail to the low of the 15-min candle that just closed
   if(HasPos() && (InpVersion == 1 || InpVersion == 5) && PositionSelectByTicket(c_pos))
     {
      double sl = PositionGetDouble(POSITION_SL), ns = c_dir > 0 ? b.low - TickSz() : b.high + TickSz();
      if(sl == 0 || c_dir * (ns - sl) > 0) W_Trail(ns);
     }
   if(s_dir == 0 || HasPos() || k - FM.base < 2) return;
   if(b.time < s_c3Start || b.time >= s_c3End) return;
   int d = s_dir; MqlRates p1 = FM.r[FM.P(k - 1)];
   bool red = d > 0 ? p1.close < p1.open : p1.close > p1.open;
   bool bull = d > 0 ? b.close > b.open : b.close < b.open;
   bool holds = InpHoldMode == 1 ? (d > 0 ? b.close > p1.low : b.close < p1.high) : (d > 0 ? b.low > p1.low : b.high < p1.high);
   if(s_dipped && red && bull && holds)
     {
      s_ordLvl = d > 0 ? b.high + TickSz() : b.low - TickSz();
      s_ordStop = d > 0 ? b.low - TickSz() : b.high + TickSz();
      s_ordEnd = b.time + 1800; s_setups++;
      if(InpDebug) PrintFormat("RAJA order %s UTC stop-entry %.2f stop %.2f", UTCStr(b.time), s_ordLvl, s_ordStop);
     }
  }

void Ticks()
  {
   MqlTick tk; if(!SymbolInfoTick(_Symbol, tk)) return;
   datetime now = TimeCurrent();
   if(HasPos())
     {
      if(InpVersion == 1 && !p_half && p_tgt != 0 && c_dir * ((c_dir > 0 ? tk.bid : tk.ask) - p_tgt) >= 0 && PositionSelectByTicket(c_pos))
        {
         double vol = PositionGetDouble(POSITION_VOLUME), step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP); if(step <= 0) step = 0.01;
         double cl = MathFloor(vol * InpPartial / step + 1e-9) * step;
         if(cl >= step && cl < vol) W.PositionClosePartial(c_pos, cl);
         p_half = true; c_legDone = 1;
        }
      return;
     }
   if(s_dir == 0) return;
   int d = s_dir;
   double px = d > 0 ? tk.bid : tk.ask;              // chart price
   if(now >= s_c3Start && s_c3Open == 0) s_c3Open = iOpen(_Symbol, PERIOD_H1, 0);
   if(now < s_c3Start) return;
   if(d * (px - s_bullLow) < 0) { Kill("candle 3 broke the bullish candle's low"); return; }
   if(now < s_c3End && s_c3Open != 0 && d * (s_c3Open - px) >= InpDipPct * s_body) s_dipped = true;
   if(s_ordLvl != 0)
     {
      if(now >= s_ordEnd) s_ordLvl = 0;
      else if(d * (px - s_ordLvl) >= 0)
        {
         double stop = s_ordStop; datetime sig = s_sigT; s_dir = 0; s_ordLvl = 0;
         double rr = InpVersion == 2 ? 1.0 : InpVersion == 3 ? 2.0 : InpVersion == 4 ? 3.0 : 0.0;
         double e = d > 0 ? tk.ask : tk.bid;
         double t = InpVersion == 1 ? M15Target(d, e, MathAbs(e - stop)) : 0;
         if(InpVersion == 1 && t == 0) t = e + d * 2.0 * MathAbs(e - stop);
         string info = StringFormat("\"signal_h1_utc\":\"%s\",\"order\":%s,\"partial_at\":%s", UTCStr(sig), DoubleToString(e, _Digits), DoubleToString(t, _Digits));
         if(InpDebug) PrintFormat("RAJA ENTRY %s UTC %s %.2f stop %.2f partial %.2f", UTCStr(now), d > 0 ? "BUY" : "SELL", e, stop, t);
         if(W_Market(d, stop, 0, rr, 1, info, sig)) { g_traded = true; g_nDay++; p_tgt = t; p_half = false; }
         return;
        }
     }
   if(now >= s_c3End && s_ordLvl == 0) Kill("candle 3 ended");
  }

int OnInit()
  {
   if(InpVersion < 1 || InpVersion > 5) { Print("RajaBanks: version 1-5"); return INIT_PARAMETERS_INCORRECT; }
   string rule = InpVersion == 1 ? "90% at 15m swing high + trail previous 15m low" : InpVersion == 2 ? "fixed 1R" : InpVersion == 3 ? "fixed 2R" : InpVersion == 4 ? "fixed 3R" : "trail previous 15m low, no target";
   W_Init("RajaBanks", rule, PERIOD_M15);
   FH.Init(PERIOD_H1); FM.Init(PERIOD_M15); SH.Reset();
   return INIT_SUCCEEDED;
  }
void OnDeinit(const int reason) { W_Deinit(); }
double OnTester() { return s_sumR; }

void OnTick()
  {
   static bool warm = false;
   if(!warm)
     {
      warm = true;
      MqlRates a[]; ArraySetAsSeries(a, false);
      int got = CopyRates(_Symbol, PERIOD_H1, 1, 800, a);
      WSwing brk;
      for(int i = 0; i < got; i++) { FH.Add(a[i]); SH.Update(FH, FH.Last(), a[i].close, brk); }
      FH.lastBar = iTime(_Symbol, PERIOD_H1, 0);
      FM.Warm(1500);
     }
   W_OnTick();
   MqlRates b;
   if(FH.Poll(b)) OnH1(b);
   if(FM.Poll(b)) { OnM15(b); W_Panel(); }
   Ticks();
  }
//+------------------------------------------------------------------+
