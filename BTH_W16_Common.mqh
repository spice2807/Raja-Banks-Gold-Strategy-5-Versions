//+------------------------------------------------------------------+
//| BTH_W16_Common.mqh — Backtest the Hype, week 16 shared engine     |
//| Time (New York), risk sizing, trade book-keeping (R, max R, TP    |
//| level reached, costs), CSV + summary + JSON logs, results panel,  |
//| and an incremental feed of BTH channel swings (BTH_Swing.mqh).    |
//| Rules: _handoff/BTH_MARKET_STRUCTURE_RULES.md (Daniel, 14 Nov).   |
//| Include AFTER the EA's own "TEST VERSION" input.                  |
//+------------------------------------------------------------------+
#property copyright "Backtest the Hype"
#include <Trade/Trade.mqh>
#include "BTH_Swing.mqh"

input group "Account, time & log (optional)"
input double InpRiskUSD       = 1000.0;   // Risk per trade (account currency) = 1R
input int    InpServerMinusNY = 7;        // Server time minus New York time. Fusion = NY-close server (GMT+2/+3 on US DST) -> always 7
input bool   InpDraw          = true;     // Results panel (live / visual tester)
input bool   InpLogCSV        = true;     // Trades CSV + summary CSV + trades JSON (Common\Files)
input ulong  InpMagic         = 26111401; // Magic number

CTrade   W;
string   W_EA = "EA";        // short name used in file names (set in OnInit)
string   W_RULE = "";        // one-line rule shown in the panel
bool     W_draw = false;
datetime W_first = 0;

//--- New York time ------------------------------------------------
datetime NY(const datetime t)   { return t - (datetime)(InpServerMinusNY * 3600); }
int      NYMin(const datetime t){ MqlDateTime d; TimeToStruct(NY(t), d); return d.hour * 60 + d.min; }
int      NYDay(const datetime t){ MqlDateTime d; TimeToStruct(NY(t), d); return d.year * 10000 + d.mon * 100 + d.day; }
string   NYStr(const datetime t){ return TimeToString(NY(t), TIME_DATE | TIME_MINUTES); }
long     LMax(const long a, const long b) { return a > b ? a : b; }
long     LMin(const long a, const long b) { return a < b ? a : b; }
double   TickSz()               { double t = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE); return t > 0 ? t : _Point; }

//--- sizing -------------------------------------------------------
double NormLots(double lots)
  {
   double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP), mn = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN), mx = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   if(step <= 0) step = 0.01;
   lots = MathFloor(lots / step + 1e-9) * step;
   if(lots < mn) return 0;
   if(lots > mx) lots = mx;
   return NormalizeDouble(lots, 8);
  }
double MoneyPerLot(const double dist)
  {
   double tv = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE), ts = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(tv <= 0 || ts <= 0) return 0;
   return dist / ts * tv;
  }

//--- trade book-keeping --------------------------------------------
struct WTrade
  {
   int      id, dir, tpLevel, bars;
   datetime setupT, entT, exT;
   double   entry, stop, target, lots, riskPts, riskMoney, exitP, netProfit, netR, grossR, maxR;
   bool     stopAfterTP1;
  };
WTrade   g_tr[];
string   g_trInfo[], g_trWhy[];

// current position / pending order
int      c_dir = 0, c_legs = 1, c_legDone = 0;
ulong    c_pos = 0, c_order = 0;
double   c_entry = 0, c_stop = 0, c_target = 0, c_rr = 0, c_riskPts = 0, c_lots = 0, c_riskMoney = 0, c_best = 0, c_legVol = 0;
datetime c_entT = 0, c_setupT = 0, c_placedT = 0;
string   c_info = "", c_closeWhy = "";
bool     c_be = false;
// 26 Nov 2026 - ToriT T6 (Tori's variable position sizing). Scales LOTS only;
// c_riskMoney below stays on the InpRiskUSD baseline so 1R keeps one meaning
// across every version and a heavier winner logs as more than 1R. Default 1.0
// leaves every earlier EA bit-for-bit identical.
#define BTH_RISKMULT
double   g_riskMult = 1.0;
int      c_tf = PERIOD_M1;

// stats
int    s_T = 0, s_W = 0, s_consec = 0, s_maxConsec = 0, s_skipped = 0, s_setups = 0, s_cancelled = 0;
double s_sumR = 0, s_sumGross = 0, s_gW = 0, s_gL = 0, s_eq = 0, s_peak = 0, s_dd = 0, s_costR = 0;
int    s_tpHit[6], s_tpThenStop[6];
int    y_T[10]; double y_R[10];

bool HasPos()   { return c_pos != 0; }
bool HasOrder() { return c_order != 0; }
bool Busy()     { return c_pos != 0 || c_order != 0; }

ulong FindMyPosition()
  {
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t > 0 && PositionGetString(POSITION_SYMBOL) == _Symbol && (ulong)PositionGetInteger(POSITION_MAGIC) == InpMagic) return t;
     }
   return 0;
  }

void W_AfterFill(const ulong pos)
  {
   c_pos = pos; PositionSelectByTicket(pos);
   c_entry = PositionGetDouble(POSITION_PRICE_OPEN); c_lots = PositionGetDouble(POSITION_VOLUME);
   c_entT = (datetime)PositionGetInteger(POSITION_TIME);
   c_riskPts = MathAbs(c_entry - c_stop);
   if(c_rr > 0) c_target = NormalizeDouble(c_entry + c_dir * c_rr * c_riskPts, _Digits); else c_target = 0;
   if(!W.PositionModify(c_pos, c_stop, c_target) || W.ResultRetcode() != TRADE_RETCODE_DONE)
     {
      c_closeWhy = "stop too close for the broker - closed at once"; W.PositionClose(c_pos);
     }
   c_riskMoney = c_lots * MoneyPerLot(c_riskPts) / (g_riskMult > 0 ? g_riskMult : 1.0);
   c_best = c_entry; c_legDone = 0; c_be = false; c_closeWhy = "";
   double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP); if(step <= 0) step = 0.01;
   c_legVol = c_legs > 1 ? MathFloor(c_lots / c_legs / step + 1e-9) * step : c_lots;
  }

// Market entry. stopPrice = absolute stop level, or 0 with fixedPts > 0. rr = target in R (0 = no fixed target). legs = 5 for the TP ladder.
bool W_Market(const int dir, double stopPrice, const double fixedPts, const double rr, const int legs, const string info, const datetime setupT)
  {
   MqlTick tk; if(!SymbolInfoTick(_Symbol, tk)) { s_skipped++; return false; }
   double px = dir > 0 ? tk.ask : tk.bid;
   if(fixedPts > 0) stopPrice = px - dir * fixedPts;
   double rp = dir * (px - stopPrice);
   if(rp <= TickSz()) { s_skipped++; return false; }
   double mpl = MoneyPerLot(rp); if(mpl <= 0) { s_skipped++; return false; }
   double lots = NormLots(InpRiskUSD * g_riskMult / mpl);
   if(legs > 1) { double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP); if(step <= 0) step = 0.01; lots = NormLots(MathFloor(lots / (legs * step) + 1e-9) * legs * step); }
   if(lots <= 0) { s_skipped++; return false; }
   bool ok = dir > 0 ? W.Buy(lots, _Symbol, 0, 0, 0, W_EA) : W.Sell(lots, _Symbol, 0, 0, 0, W_EA);
   if(!ok || (W.ResultRetcode() != TRADE_RETCODE_DONE && W.ResultRetcode() != TRADE_RETCODE_PLACED)) { s_skipped++; return false; }
   ulong pos = FindMyPosition(); if(pos == 0) { s_skipped++; return false; }
   c_dir = dir; c_rr = rr; c_legs = legs; c_info = info; c_setupT = setupT;
   if(fixedPts > 0) { PositionSelectByTicket(pos); double f = PositionGetDouble(POSITION_PRICE_OPEN); stopPrice = f - dir * fixedPts; }
   c_stop = NormalizeDouble(stopPrice, _Digits);
   W_AfterFill(pos);
   return true;
  }

// Limit entry at price (placed on the next tick; caller checks price has not already traded through).
bool W_Limit(const int dir, const double price, const double stopPrice, const double rr, const string info, const datetime setupT)
  {
   double rp = dir * (price - stopPrice);
   if(rp <= TickSz()) { s_skipped++; return false; }
   double mpl = MoneyPerLot(rp); if(mpl <= 0) { s_skipped++; return false; }
   double lots = NormLots(InpRiskUSD / mpl); if(lots <= 0) { s_skipped++; return false; }
   double p = NormalizeDouble(price, _Digits), sl = NormalizeDouble(stopPrice, _Digits);
   double tp = NormalizeDouble(p + dir * rr * rp, _Digits);
   bool ok = dir > 0 ? W.BuyLimit(lots, p, _Symbol, sl, tp, ORDER_TIME_GTC, 0, W_EA) : W.SellLimit(lots, p, _Symbol, sl, tp, ORDER_TIME_GTC, 0, W_EA);
   if(!ok || W.ResultOrder() == 0) { s_skipped++; return false; }
   c_order = W.ResultOrder(); c_dir = dir; c_rr = rr; c_legs = 1; c_stop = sl; c_info = info; c_setupT = setupT; c_placedT = TimeCurrent();
   return true;
  }

void W_Cancel(const string why)
  {
   if(c_order == 0) return;
   if(OrderSelect(c_order)) W.OrderDelete(c_order);
   c_order = 0; s_cancelled++;
  }

void W_Close(const string why)
  {
   if(c_pos != 0 && PositionSelectByTicket(c_pos)) { c_closeWhy = why; W.PositionClose(c_pos); }
   W_Cancel(why);
  }

void W_MoveStop(const double sl)
  {
   if(c_pos == 0 || !PositionSelectByTicket(c_pos)) return;
   c_be = true;
   W.PositionModify(c_pos, NormalizeDouble(sl, _Digits), PositionGetDouble(POSITION_TP));
  }

//--- logs ----------------------------------------------------------
string FBase() { return "BTH_W16_" + W_EA + "_V" + IntegerToString(InpVersion) + "_" + _Symbol; }
void CsvInit()
  {
   if(!InpLogCSV) return;
   int h = FileOpen(FBase() + "_trades.csv", FILE_WRITE | FILE_CSV | FILE_ANSI | FILE_COMMON, ',');
   if(h == INVALID_HANDLE) return;
   FileWrite(h, "trade", "dir", "setup_ny", "entry_ny", "entry", "stop", "target", "lots", "risk_pts", "exit_ny", "exit", "reason",
             "net_profit", "net_R", "gross_R", "max_R", "tp_level_reached", "stop_after_tp1", "bars_held", "info");
   FileClose(h);
  }
void CsvRow(const int k)
  {
   if(!InpLogCSV) return;
   int h = FileOpen(FBase() + "_trades.csv", FILE_READ | FILE_WRITE | FILE_CSV | FILE_ANSI | FILE_COMMON, ',');
   if(h == INVALID_HANDLE) return;
   FileSeek(h, 0, SEEK_END);
   string info = g_trInfo[k]; StringReplace(info, ",", ";");
   FileWrite(h, g_tr[k].id, g_tr[k].dir > 0 ? "LONG" : "SHORT", NYStr(g_tr[k].setupT), NYStr(g_tr[k].entT), DoubleToString(g_tr[k].entry, _Digits),
             DoubleToString(g_tr[k].stop, _Digits), DoubleToString(g_tr[k].target, _Digits), DoubleToString(g_tr[k].lots, 2),
             DoubleToString(g_tr[k].riskPts, _Digits), NYStr(g_tr[k].exT), DoubleToString(g_tr[k].exitP, _Digits), g_trWhy[k],
             DoubleToString(g_tr[k].netProfit, 2), DoubleToString(g_tr[k].netR, 3), DoubleToString(g_tr[k].grossR, 3),
             DoubleToString(g_tr[k].maxR, 2), g_tr[k].tpLevel, g_tr[k].stopAfterTP1 ? 1 : 0, g_tr[k].bars, info);
   FileClose(h);
  }

void W_Record()
  {
   double profit = 0, gross = 0, outVol = 0, exP = 0; datetime exT = TimeCurrent(); long reason = -1;
   if(HistorySelectByPosition(c_pos))
      for(int i = 0; i < HistoryDealsTotal(); i++)
        {
         ulong d = HistoryDealGetTicket(i);
         profit += HistoryDealGetDouble(d, DEAL_PROFIT) + HistoryDealGetDouble(d, DEAL_COMMISSION) + HistoryDealGetDouble(d, DEAL_SWAP);
         long e = HistoryDealGetInteger(d, DEAL_ENTRY);
         if(e == DEAL_ENTRY_OUT || e == DEAL_ENTRY_OUT_BY)
           {
            double px = HistoryDealGetDouble(d, DEAL_PRICE), v = HistoryDealGetDouble(d, DEAL_VOLUME);
            gross += c_dir * (px - c_entry) * v; outVol += v;
            exP = px; exT = (datetime)HistoryDealGetInteger(d, DEAL_TIME); reason = HistoryDealGetInteger(d, DEAL_REASON);
           }
        }
   string why = c_closeWhy;
   if(reason == DEAL_REASON_SL) why = c_be ? "breakeven" : (c_legDone > 0 ? "stop after TP" + IntegerToString(c_legDone) : "stop");
   else if(reason == DEAL_REASON_TP) why = "target";
   else if(why == "") why = c_legDone >= c_legs && c_legs > 1 ? "TP5 (ladder done)" : "closed";
   double grossR = (c_riskPts > 0 && c_lots > 0) ? gross / (c_riskPts * c_lots) : 0;
   double r = c_riskMoney > 0 ? profit / c_riskMoney : 0;
   double maxR = c_riskPts > 0 ? c_dir * (c_best - c_entry) / c_riskPts : 0;
   int lvl = (int)MathFloor(maxR + 0.02); if(lvl < 0) lvl = 0; if(lvl > 5) lvl = 5;   // +0.02: a target fill a few ticks short still counts
   bool stopAfter = (lvl >= 1 && reason == DEAL_REASON_SL && !c_be);
   int k = ArraySize(g_tr); ArrayResize(g_tr, k + 1); ArrayResize(g_trInfo, k + 1); ArrayResize(g_trWhy, k + 1);
   g_tr[k].id = k + 1; g_tr[k].dir = c_dir; g_tr[k].tpLevel = lvl; g_tr[k].setupT = c_setupT; g_tr[k].entT = c_entT; g_tr[k].exT = exT;
   g_tr[k].bars = (int)((exT - c_entT) / PeriodSeconds((ENUM_TIMEFRAMES)c_tf));
   g_tr[k].entry = c_entry; g_tr[k].stop = c_stop; g_tr[k].target = c_target; g_tr[k].lots = c_lots; g_tr[k].riskPts = c_riskPts;
   g_tr[k].riskMoney = c_riskMoney; g_tr[k].exitP = exP; g_tr[k].netProfit = profit; g_tr[k].netR = r; g_tr[k].grossR = grossR;
   g_tr[k].maxR = maxR; g_tr[k].stopAfterTP1 = stopAfter;
   g_trInfo[k] = c_info; g_trWhy[k] = why;
   // stats
   s_T++; s_sumR += r; s_sumGross += grossR; s_costR += grossR - r;
   s_eq += r; s_peak = MathMax(s_peak, s_eq); s_dd = MathMax(s_dd, s_peak - s_eq);
   if(r > 0) { s_W++; s_gW += r; s_consec = 0; } else { s_gL += -r; s_consec++; s_maxConsec = MathMax(s_maxConsec, s_consec); }
   for(int j = 1; j <= lvl; j++) { s_tpHit[j]++; if(stopAfter) s_tpThenStop[j]++; }
   MqlDateTime yd; TimeToStruct(NY(c_entT), yd); int yi = MathMax(0, MathMin(9, yd.year - 2020)); y_T[yi]++; y_R[yi] += r;
   CsvRow(k);
   c_pos = 0; c_dir = 0; c_info = "";
  }

// call first in OnTick: fills, max R, TP ladder, closed positions
void W_OnTick()
  {
   if(W_first == 0) W_first = TimeCurrent();
   if(c_order != 0)
     {
      ulong pos = FindMyPosition();
      if(pos != 0) { c_order = 0; W_AfterFill(pos); }
      else if(!OrderSelect(c_order)) c_order = 0;     // gone without a fill
     }
   if(c_pos == 0) return;
   if(!PositionSelectByTicket(c_pos)) { W_Record(); return; }
   MqlTick tk; if(!SymbolInfoTick(_Symbol, tk)) return;
   double px = c_dir > 0 ? tk.bid : tk.ask;
   if(c_dir * (px - c_best) > 0) c_best = px;
   if(c_legs > 1 && c_riskPts > 0)
      while(c_legDone < c_legs)
        {
         double lvl = c_entry + c_dir * (c_legDone + 1) * c_riskPts;
         if(c_dir * (px - lvl) < 0) break;
         c_legDone++;
         if(c_legDone >= c_legs || c_legVol >= PositionGetDouble(POSITION_VOLUME) - 1e-9) { c_closeWhy = "TP" + IntegerToString(c_legDone) + " (last leg)"; W.PositionClose(c_pos); break; }
         W.PositionClosePartial(c_pos, c_legVol);
         if(!PositionSelectByTicket(c_pos)) break;
        }
   if(!PositionSelectByTicket(c_pos)) W_Record();
  }

//--- panel ---------------------------------------------------------
#define WPFX "BTH_W16_"
void WLabel(const string n, int x, int y, const string t, color c, ENUM_ANCHOR_POINT a)
  {
   if(ObjectFind(0, n) < 0) ObjectCreate(0, n, OBJ_LABEL, 0, 0, 0);
   ObjectSetInteger(0, n, OBJPROP_XDISTANCE, x); ObjectSetInteger(0, n, OBJPROP_YDISTANCE, y);
   ObjectSetInteger(0, n, OBJPROP_ANCHOR, a); ObjectSetString(0, n, OBJPROP_TEXT, t);
   ObjectSetString(0, n, OBJPROP_FONT, "Arial"); ObjectSetInteger(0, n, OBJPROP_FONTSIZE, 9);
   ObjectSetInteger(0, n, OBJPROP_COLOR, c); ObjectSetInteger(0, n, OBJPROP_SELECTABLE, false);
  }
void W_Panel()
  {
   if(!W_draw) return;
   color cG = C'0,229,97', cR = C'255,77,94', cW = C'238,244,240', cA = C'245,185,66', cP = C'11,20,16';
   const int Wd = 400, rowH = 18, rows = 12;
   int x0 = MathMax(10, (int)ChartGetInteger(0, CHART_WIDTH_IN_PIXELS) - Wd - 70), y0 = 24;
   string bg = WPFX + "bg";
   if(ObjectFind(0, bg) < 0) ObjectCreate(0, bg, OBJ_RECTANGLE_LABEL, 0, 0, 0);
   ObjectSetInteger(0, bg, OBJPROP_XDISTANCE, x0); ObjectSetInteger(0, bg, OBJPROP_YDISTANCE, y0);
   ObjectSetInteger(0, bg, OBJPROP_XSIZE, Wd); ObjectSetInteger(0, bg, OBJPROP_YSIZE, rows * rowH + 12);
   ObjectSetInteger(0, bg, OBJPROP_BGCOLOR, cP); ObjectSetInteger(0, bg, OBJPROP_BORDER_TYPE, BORDER_FLAT);
   double wr = s_T > 0 ? 100.0 * s_W / s_T : 0;
   string L[12] = {"BTH | " + W_EA + " V" + IntegerToString(InpVersion), "Settings", "Loaded history from", "Setups / trades", "Win rate",
                   "Total (net R)", "Total (gross R, before costs)", "Profit factor", "Max drawdown (R)", "Worst losing streak", "Costs (R)", "Risk per trade (1R)"};
   string V[12] = {_Symbol, W_RULE, TimeToString(W_first, TIME_DATE), IntegerToString(s_setups) + " / " + IntegerToString(s_T),
                   DoubleToString(wr, 1) + "%", DoubleToString(s_sumR, 2) + "R", DoubleToString(s_sumGross, 2) + "R",
                   s_gL > 0 ? DoubleToString(s_gW / s_gL, 2) : "-", DoubleToString(s_dd, 2) + "R", IntegerToString(s_maxConsec),
                   DoubleToString(s_costR, 2) + "R", DoubleToString(InpRiskUSD, 0) + " " + AccountInfoString(ACCOUNT_CURRENCY)};
   for(int i = 0; i < rows; i++)
     {
      WLabel(WPFX + "l" + IntegerToString(i), x0 + 10, y0 + 7 + i * rowH, L[i], i == 0 ? cG : cW, ANCHOR_LEFT_UPPER);
      color vc = i == 5 ? (s_sumR >= 0 ? cG : cR) : (i == 1 ? cA : cW);
      WLabel(WPFX + "v" + IntegerToString(i), x0 + Wd - 10, y0 + 7 + i * rowH, V[i], vc, ANCHOR_RIGHT_UPPER);
     }
   ChartRedraw(0);
  }

void W_Init(const string ea, const string rule, const int tf)
  {
   W_EA = ea; W_RULE = rule; c_tf = tf;
   ArrayInitialize(s_tpHit, 0); ArrayInitialize(s_tpThenStop, 0); ArrayInitialize(y_T, 0); ArrayInitialize(y_R, 0);
   W.SetExpertMagicNumber(InpMagic); W.SetDeviationInPoints(100); W.SetTypeFillingBySymbol(_Symbol);
   bool tester = (bool)MQLInfoInteger(MQL_TESTER);
   W_draw = InpDraw && (!tester || (bool)MQLInfoInteger(MQL_VISUAL_MODE));
   CsvInit(); W_Panel();
  }

string JNum(const double v, const int dg) { return DoubleToString(v, dg); }
void W_Deinit()
  {
   double wr = s_T > 0 ? 100.0 * s_W / s_T : 0;
   string pf = s_gL > 0 ? DoubleToString(s_gW / s_gL, 2) : "-";
   PrintFormat("BTH W16 %s V%d %s | setups %d | trades %d | win %.1f%% | net %.2fR | gross %.2fR | costs %.2fR | PF %s | maxDD %.2fR | streak %d | cancelled %d | skipped %d | from %s",
               W_EA, InpVersion, _Symbol, s_setups, s_T, wr, s_sumR, s_sumGross, s_costR, pf, s_dd, s_maxConsec, s_cancelled, s_skipped, TimeToString(W_first, TIME_DATE));
   if(!InpLogCSV) return;
   int h = FileOpen(FBase() + "_summary.csv", FILE_WRITE | FILE_CSV | FILE_ANSI | FILE_COMMON, ',');
   if(h != INVALID_HANDLE)
     {
      FileWrite(h, "key", "value");
      FileWrite(h, "ea", W_EA); FileWrite(h, "version", InpVersion); FileWrite(h, "symbol", _Symbol); FileWrite(h, "rule", W_RULE);
      FileWrite(h, "first_tick", TimeToString(W_first)); FileWrite(h, "setups", s_setups); FileWrite(h, "trades", s_T);
      FileWrite(h, "wins", s_W); FileWrite(h, "win_rate_pct", DoubleToString(wr, 2)); FileWrite(h, "net_R", DoubleToString(s_sumR, 3));
      FileWrite(h, "gross_R", DoubleToString(s_sumGross, 3)); FileWrite(h, "costs_R", DoubleToString(s_costR, 3)); FileWrite(h, "profit_factor", pf);
      FileWrite(h, "max_dd_R", DoubleToString(s_dd, 3)); FileWrite(h, "worst_losing_streak", s_maxConsec);
      FileWrite(h, "orders_cancelled", s_cancelled); FileWrite(h, "skipped", s_skipped);
      for(int j = 1; j <= 5; j++) { FileWrite(h, "reached_" + IntegerToString(j) + "R", s_tpHit[j]); FileWrite(h, "reached_" + IntegerToString(j) + "R_then_stop", s_tpThenStop[j]); }
      for(int i = 0; i < 10; i++) if(y_T[i] > 0) { FileWrite(h, "year_" + IntegerToString(2020 + i) + "_trades", y_T[i]); FileWrite(h, "year_" + IntegerToString(2020 + i) + "_R", DoubleToString(y_R[i], 3)); }
      FileClose(h);
     }
   h = FileOpen(FBase() + "_trades.json", FILE_WRITE | FILE_TXT | FILE_ANSI | FILE_COMMON);
   if(h != INVALID_HANDLE)
     {
      FileWriteString(h, "[\n");
      int n = ArraySize(g_tr);
      for(int k = 0; k < n; k++)
        {
         string s = StringFormat("{\"id\":%d,\"dir\":%d,\"setup_ny\":\"%s\",\"entry_ny\":\"%s\",\"exit_ny\":\"%s\",\"entry\":%s,\"stop\":%s,\"target\":%s,\"exit\":%s,\"reason\":\"%s\",\"net_r\":%s,\"gross_r\":%s,\"max_r\":%s,\"tp_level\":%d,\"bars_held\":%d,\"levels\":{%s}}",
                                 g_tr[k].id, g_tr[k].dir, NYStr(g_tr[k].setupT), NYStr(g_tr[k].entT), NYStr(g_tr[k].exT), JNum(g_tr[k].entry, _Digits), JNum(g_tr[k].stop, _Digits),
                                 JNum(g_tr[k].target, _Digits), JNum(g_tr[k].exitP, _Digits), g_trWhy[k], JNum(g_tr[k].netR, 3), JNum(g_tr[k].grossR, 3), JNum(g_tr[k].maxR, 2),
                                 g_tr[k].tpLevel, g_tr[k].bars, g_trInfo[k]);
         FileWriteString(h, s + (k < n - 1 ? ",\n" : "\n"));
        }
      FileWriteString(h, "]\n");
      FileClose(h);
     }
  }

//+------------------------------------------------------------------+
//| Incremental BTH swing feed (same rules as BthFindSwings, run bar  |
//| by bar: each new closed bar is checked as the CONFIRM bar).       |
//+------------------------------------------------------------------+
struct WSwing
  {
   int      kind;      // +1 high, -1 low
   int      label;     // high: +2 HH, +1 LH ; low: -2 LL, -1 HL ; 0 = first
   long     peakIdx, confIdx;
   datetime peakT, confT;
   double   level, body;
   bool     used;
  };

class CSwingFeed
  {
public:
   MqlRates r[];
   WSwing   sw[];
   long     base;
   int      tf;
   datetime lastBar;
   void     Init(const int timeframe) { ArrayResize(r, 0); ArrayResize(sw, 0); base = 0; tf = timeframe; lastBar = 0; }
   long     Last() { return base + ArraySize(r) - 1; }
   int      P(const long idx) { return (int)(idx - base); }
   bool     Has(const long idx) { return idx >= base && idx <= Last(); }
   void     Add(const MqlRates &b);
   int      LastSwing(const int kind, const long before);   // latest swing of kind with confIdx < before
   int      Trend(const long before);                      // +1 HH+HL, -1 LH+LL, 0
   bool     Poll(MqlRates &bar);                           // true when a new closed bar of tf is available
   void     Warm(const int count);
  };

void CSwingFeed::Warm(const int count)
  {
   MqlRates a[]; ArraySetAsSeries(a, false);
   int got = CopyRates(_Symbol, (ENUM_TIMEFRAMES)tf, 1, count, a);
   for(int i = 0; i < got; i++) Add(a[i]);
   lastBar = iTime(_Symbol, (ENUM_TIMEFRAMES)tf, 0);
  }

bool CSwingFeed::Poll(MqlRates &bar)
  {
   datetime t = iTime(_Symbol, (ENUM_TIMEFRAMES)tf, 0);
   if(t == 0 || t == lastBar) return false;
   lastBar = t;
   MqlRates a[];
   if(CopyRates(_Symbol, (ENUM_TIMEFRAMES)tf, 1, 1, a) < 1) return false;
   if(ArraySize(r) > 0 && a[0].time <= r[ArraySize(r) - 1].time) return false;
   bar = a[0];
   return true;
  }

void CSwingFeed::Add(const MqlRates &b)
  {
   int n = ArraySize(r);
   if(n >= 6000)
     {
      MqlRates tmp[]; ArrayResize(tmp, n - 3000);
      ArrayCopy(tmp, r, 0, 3000, n - 3000);
      ArrayFree(r); ArrayCopy(r, tmp);
      base += 3000; n = ArraySize(r);
     }
   ArrayResize(r, n + 1); r[n] = b; n++;
   int e = n - 1;
   WSwing found[]; int nf = 0;
   for(int p = e - 2; p >= 1 && p >= e - BTH_MAX_PUSH; p--)
      for(int d = 1; d >= -1; d -= 2)
        {
         if(BthCol(r[e]) != -d) continue;                       // the confirm bar closes the push OUT
         if(BthCol(r[p]) != d || BthCol(r[p + 1]) != -d) continue;
         if(BthPushEnd(r, p + 1, -d) != e) continue;
         if(!BthPushInto(r, p, d)) continue;
         int pk = p; double body = (d > 0) ? BthBodyHi(r[p]) : BthBodyLo(r[p]);
         for(int k = p; k < e; k++)
           {
            if((d > 0 && r[k].high > r[pk].high) || (d < 0 && r[k].low < r[pk].low)) pk = k;
            body = (d > 0) ? MathMax(body, BthBodyHi(r[k])) : MathMin(body, BthBodyLo(r[k]));
           }
         ArrayResize(found, nf + 1);
         found[nf].kind = d; found[nf].peakIdx = base + pk; found[nf].confIdx = base + e; found[nf].peakT = r[pk].time; found[nf].confT = r[e].time;
         found[nf].level = (d > 0) ? r[pk].high : r[pk].low; found[nf].body = body; found[nf].used = false; found[nf].label = 0;
         nf++;
        }
   // same confirm bar: order by peak (as the Python twin)
   for(int a = 1; a < nf; a++)
     {
      WSwing x = found[a]; int c = a - 1;
      while(c >= 0 && found[c].peakIdx > x.peakIdx) { found[c + 1] = found[c]; c--; }
      found[c + 1] = x;
     }
   for(int i = 0; i < nf; i++)
     {
      int prev = -1;
      for(int k = ArraySize(sw) - 1; k >= 0; k--) if(sw[k].kind == found[i].kind) { prev = k; break; }
      if(prev >= 0)
        {
         if(found[i].kind > 0) found[i].label = found[i].body > sw[prev].body ? 2 : 1;
         else                  found[i].label = found[i].body < sw[prev].body ? -2 : -1;
        }
      int m = ArraySize(sw); ArrayResize(sw, m + 1); sw[m] = found[i];
     }
   if(ArraySize(sw) > 3000)
     {
      WSwing t2[]; int keep = ArraySize(sw) - 1500; ArrayResize(t2, keep);
      for(int i = 0; i < keep; i++) t2[i] = sw[i + 1500];
      ArrayFree(sw); ArrayResize(sw, keep);
      for(int i = 0; i < keep; i++) sw[i] = t2[i];
     }
  }

int CSwingFeed::LastSwing(const int kind, const long before)
  {
   for(int k = ArraySize(sw) - 1; k >= 0; k--) if(sw[k].kind == kind && sw[k].confIdx < before) return k;
   return -1;
  }

int CSwingFeed::Trend(const long before)
  {
   int h = LastSwing(1, before), l = LastSwing(-1, before);
   if(h < 0 || l < 0) return 0;
   if(sw[h].label == 2 && sw[l].label == -1) return 1;
   if(sw[h].label == 1 && sw[l].label == -2) return -1;
   return 0;
  }
//+------------------------------------------------------------------+

//+------------------------------------------------------------------+
//| BTH rule 2b structure tracker (Daniel 14 Nov 04:00) — port of the |
//| Craig Pine he signed off (pickSwing / trend / sLo / sHi /         |
//| strongHi / strongLo / lastBreak). A swing is only STRUCTURE once  |
//| the low/high is taken. Call Update() once per closed bar, after   |
//| F.Add(bar). Returns +1 CHoCH up / -1 CHoCH down / 0, brk = the    |
//| protected swing that was broken. bos = +1/-1 on a break of        |
//| structure with the trend (Update sets it).                         |
//+------------------------------------------------------------------+
class BthStruct
  {
public:
   int    trend;          // +1 up, -1 down, 0 unknown
   bool   hasSLo, hasSHi, hasStrongHi, hasStrongLo;
   WSwing sLo, sHi, strongHi, strongLo;
   long   lastBreak;
   int    bos;            // set by Update: +1 BOS up, -1 BOS down, 0
   void   Reset() { trend = 0; hasSLo = hasSHi = hasStrongHi = hasStrongLo = false; lastBreak = 0; bos = 0; }
   // swing of `kind` with peak at/after fromIdx, confirmed by cur, most extreme BODY
   bool   Pick(CSwingFeed &F, const int kind, const long fromIdx, const long cur, WSwing &out)
     {
      bool got = false;
      for(int i = ArraySize(F.sw) - 1; i >= 0; i--)
        {
         if(F.sw[i].confIdx < fromIdx - 2 * BTH_MAX_PUSH) break;
         if(F.sw[i].kind != kind || F.sw[i].peakIdx < fromIdx || F.sw[i].confIdx > cur) continue;
         if(!got || (kind > 0 ? F.sw[i].body > out.body : F.sw[i].body < out.body)) { out = F.sw[i]; got = true; }
        }
      return got;
     }
   int    Update(CSwingFeed &F, const long k, const double close, WSwing &brk)
     {
      int newDir = 0; bos = 0;
      WSwing c;
      if(trend == 0)
        {
         int h0 = F.LastSwing(1, k + 1), l0 = F.LastSwing(-1, k + 1);
         if(h0 >= 0 && l0 >= 0)
           {
            if(close < F.sw[l0].body)      { trend = -1; strongHi = F.sw[h0]; hasStrongHi = true; hasSLo = false; lastBreak = k; }
            else if(close > F.sw[h0].body) { trend = 1;  strongLo = F.sw[l0]; hasStrongLo = true; hasSHi = false; lastBreak = k; }
           }
        }
      else if(trend < 0)
        {
         if(Pick(F, -1, lastBreak, k, c)) { sLo = c; hasSLo = true; }
         if(hasStrongHi && close > strongHi.body)
           {
            newDir = 1; brk = strongHi; trend = 1;
            hasStrongLo = Pick(F, -1, strongHi.peakIdx, k, strongLo);
            hasSHi = false; lastBreak = k;
           }
         else if(hasSLo && close < sLo.body)
           {
            if(Pick(F, 1, sLo.peakIdx, k, c)) { strongHi = c; hasStrongHi = true; }
            hasSLo = false; lastBreak = k; bos = -1;
           }
        }
      else
        {
         if(Pick(F, 1, lastBreak, k, c)) { sHi = c; hasSHi = true; }
         if(hasStrongLo && close < strongLo.body)
           {
            newDir = -1; brk = strongLo; trend = -1;
            hasStrongHi = Pick(F, 1, strongLo.peakIdx, k, strongHi);
            hasSLo = false; lastBreak = k;
           }
         else if(hasSHi && close > sHi.body)
           {
            if(Pick(F, -1, sHi.peakIdx, k, c)) { strongLo = c; hasStrongLo = true; }
            hasSHi = false; lastBreak = k; bos = 1;
           }
        }
      return newDir;
     }
  };
//+------------------------------------------------------------------+

//--- added 14 Nov (Tuesday EAs) ------------------------------------
// set an absolute take-profit on the open position (fixed targets like IB mid, 1-hour swing)
void W_SetTarget(const double tg)
  {
   if(c_pos == 0 || !PositionSelectByTicket(c_pos)) return;
   c_target = NormalizeDouble(tg, _Digits);
   W.PositionModify(c_pos, c_stop, c_target);
  }
// remove the take-profit (trend-line exits, trailing)
void W_ClearTarget()
  {
   if(c_pos == 0 || !PositionSelectByTicket(c_pos)) return;
   c_target = 0; W.PositionModify(c_pos, PositionGetDouble(POSITION_SL), 0);
  }
// move the stop without flagging break-even (trailing)
void W_Trail(const double sl)
  {
   if(c_pos == 0 || !PositionSelectByTicket(c_pos)) return;
   W.PositionModify(c_pos, NormalizeDouble(sl, _Digits), PositionGetDouble(POSITION_TP));
  }
string NYDate(const datetime t) { return TimeToString(NY(t), TIME_DATE); }   // "yyyy.mm.dd"
