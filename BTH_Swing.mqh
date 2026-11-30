//+------------------------------------------------------------------+
//| BTH_Swing.mqh — Backtest the Hype channel-standard swing (v2)     |
//| Daniel 13 Nov 2026 21:33. Drawing: _work/week16/SWING_DEFINITION  |
//| Python twin (same logic, self-tested): _work/week16/code/bth_swing.py
//|                                                                   |
//| A swing = a PUSH IN of 2+ candles, then a PUSH OUT of 2+ candles. |
//| One candle is never a swing.                                      |
//| PUSH (dir d) from candle s to candle e: s and e have colour d;    |
//|  nothing in between CLOSES past open(s) against the push; e CLOSES|
//|  beyond the bodies of every candle s..e-1 in direction d.         |
//|  Simple case = 2 same-colour candles in a row. Exception = pause  |
//|  candles in between that don't close past open(s).                |
//| SWING HIGH at P: P bullish and ENDS an up-push (push in);          |
//|  P+1 bearish and STARTS a down-push that completes at D (push out)|
//|  Level = highest high P..D-1. Usable from the close of D only.    |
//| SWING LOW = exact mirror.                                         |
//| STRUCTURE (14 Nov): HH/LH/LL/HL and breaks use .body (bodies);    |
//|  sweeps use .level (wicks). Break = BODY CLOSE beyond .body.       |
//| RULE 2b (swing = structure only once the low/high is TAKEN):      |
//|  class BthStruct in BTH_W16_Common.mqh (port of the Craig Pine).  |
//|  Python twin: structure_2b() in bth_swing.py.                     |
//+------------------------------------------------------------------+
#property copyright "Backtest the Hype"

#define BTH_MAX_PUSH 200  // 2-in/2-out is the MINIMUM; a push can be any length (cap only for speed)

struct BthSwing
  {
   int    kind;     // +1 swing high, -1 swing low
   int    peak;     // index of the extreme bar (array oldest -> newest)
   double level;    // swing price
   int    confirm;  // index of the bar whose CLOSE confirms it
   int    p;        // P = last candle of the push in
   double body;     // BODY level: highest body (high) / lowest body (low) of the turn P..confirm-1
  };

int    BthCol(const MqlRates &b)    { return b.close > b.open ? 1 : (b.close < b.open ? -1 : 0); }
double BthBodyHi(const MqlRates &b) { return MathMax(b.open, b.close); }
double BthBodyLo(const MqlRates &b) { return MathMin(b.open, b.close); }

// Push starting at s in direction d -> index of the candle that completes it, or -1.
int BthPushEnd(const MqlRates &r[], int s, int d)
  {
   int n = ArraySize(r);
   if(BthCol(r[s]) != d) return -1;
   double lim = r[s].open;
   double ext = (d > 0) ? BthBodyHi(r[s]) : BthBodyLo(r[s]);
   for(int j = s + 1; j < n && j < s + BTH_MAX_PUSH; j++)
     {
      double c = r[j].close;
      if((d > 0 && c < lim) || (d < 0 && c > lim)) return -1;             // cancelled
      if(BthCol(r[j]) == d && ((d > 0 && c > ext) || (d < 0 && c < ext))) return j;
      ext = (d > 0) ? MathMax(ext, BthBodyHi(r[j])) : MathMin(ext, BthBodyLo(r[j]));
     }
   return -1;
  }

// True if candle p ENDS a push of direction d that started earlier.
bool BthPushInto(const MqlRates &r[], int p, int d)
  {
   for(int s = p - 1; s >= 0 && s > p - BTH_MAX_PUSH; s--)
      if(BthCol(r[s]) == d && BthPushEnd(r, s, d) == p) return true;
   return false;
  }

// r[] oldest -> newest (ArraySetAsSeries(r,false)), closed bars only.
// Fills out[] sorted by confirm index; returns the count.
int BthFindSwings(const MqlRates &r[], BthSwing &out[])
  {
   ArrayResize(out, 0);
   int n = ArraySize(r);
   for(int p = 1; p < n - 2; p++)
      for(int d = 1; d >= -1; d -= 2)
        {
         if(BthCol(r[p]) != d || BthCol(r[p + 1]) != -d) continue;
         if(!BthPushInto(r, p, d)) continue;
         int e = BthPushEnd(r, p + 1, -d);
         if(e < 0) continue;
         int pk = p;
         double body = (d > 0) ? BthBodyHi(r[p]) : BthBodyLo(r[p]);
         for(int k = p; k < e; k++)
           {
            if((d > 0 && r[k].high > r[pk].high) || (d < 0 && r[k].low < r[pk].low)) pk = k;
            body = (d > 0) ? MathMax(body, BthBodyHi(r[k])) : MathMin(body, BthBodyLo(r[k]));
           }
         int m = ArraySize(out); ArrayResize(out, m + 1);
         out[m].kind = d; out[m].peak = pk; out[m].confirm = e;
         out[m].level = (d > 0) ? r[pk].high : r[pk].low;
         out[m].p = p; out[m].body = body;
        }
   int cnt = ArraySize(out);                       // sort by confirm, then peak
   for(int a = 1; a < cnt; a++)
     {
      BthSwing x = out[a]; int b = a - 1;
      while(b >= 0 && (out[b].confirm > x.confirm || (out[b].confirm == x.confirm && out[b].peak > x.peak)))
        { out[b + 1] = out[b]; b--; }
      out[b + 1] = x;
     }
   return cnt;
  }

// Latest swing of `kind` confirmed at or before bar `asOf`; position in s[] or -1.
int BthLastSwing(const BthSwing &s[], int kind, int asOf)
  {
   for(int k = ArraySize(s) - 1; k >= 0; k--)
      if(s[k].kind == kind && s[k].confirm <= asOf) return k;
   return -1;
  }
//+------------------------------------------------------------------+

// Break of structure: bar k BODY-closes beyond swing s's BODY level (SPEC_COMMON 1c).
bool BthBodyBreak(const MqlRates &r[], const BthSwing &s, int k)
  {
   if(k <= s.confirm) return false;
   return (s.kind > 0) ? r[k].close > s.body : r[k].close < s.body;
  }

// Sweep (SPEC_COMMON 1d): only after a STRUCTURE (confirmed swing s). Bar k WICKS past s's wick
// extreme and its body closes back inside — NOT beyond s's body (that would be a BOS instead).
bool BthSweep(const MqlRates &r[], const BthSwing &s, int k)
  {
   if(k <= s.confirm) return false;
   if(s.kind > 0) return r[k].high > s.level && r[k].close <= s.body;
   return r[k].low < s.level && r[k].close >= s.body;
  }
//+------------------------------------------------------------------+
