//+------------------------------------------------------------------+
//| XAUUSD_EA_V2_VariantB_StrongCandle.mq5                            |
//| Variant B rebuild: closed M15 strong-candle market entries       |
//| DEMO ONLY. Compile and validate in MetaEditor before attaching.   |
//+------------------------------------------------------------------+
#property strict
#property version   "2.20"
#property description "XAUUSD V2 Variant B strong-candle engine; demo only"

#include <Trade/Trade.mqh>
CTrade trade;

input string InpTradeSymbol = "";             // Blank uses chart symbol
input ulong  InpMagic = 26101520;
input bool   InpDemoOnly = true;              // Must remain true
input double InpRiskPercent = 0.50;           // Equity risk per trade
input double InpMaxLot = 0.02;                 // Hard lot cap
input double InpDailyLossLimitPercent = 5.0;  // Includes closed and floating EA P/L
input int    InpMaxTradesPerDay = 4;
input int    InpMaxConsecutiveLosses = 3;
input int    InpCooldownMinutes = 10;
input int    InpDeviationPoints = 30;
input double InpStopBufferPoints = 20.0;      // Points beyond signal candle extreme
input double InpMinBodyPoints = 40.0;         // MT5 points, not pips
input int    InpAverageBodyBars = 20;         // Prior completed candles only
input double InpBodyVsAverage = 1.20;
input double InpCloseExtremePercent = 20.0;   // Close in top/bottom 20% of range
input double InpMaxOppositeWickPercent = 30.0;
input double InpMinCloseSeparationPoints = 10.0;
input double InpMaxSpreadATRRatio = 0.12;
input double InpMaxEntryDisplacementPoints = 100.0;
input int    InpATRPeriod = 14;
input int    InpEMAFast = 50;
input int    InpEMASlow = 100;
input int    InpADXPeriod = 14;
input double InpStrongOpposingADX = 25.0;
input bool   InpUseHTFFilter = true;
input bool   InpUseSessionFilter = true;
input int    InpLondonStartGMT = 7;
input int    InpLondonEndGMT = 11;
input int    InpNewYorkStartGMT = 13;
input int    InpNewYorkEndGMT = 17;
input double InpTakeProfitR = 2.0;
input double InpTrailStartR = 1.5;
input double InpTrailATRMultiplier = 1.0;
input double InpMaxMarginPercent = 13.0;

string g_symbol = "";
datetime g_lastM15Bar = 0;
int g_dayKey = -1;
double g_dayStartEquity = 0.0;
int g_tradesToday = 0;
int g_lossStreak = 0;
datetime g_cooldownUntil = 0;
bool g_dailyLockLogged = false;

int DayKey(datetime t)
{
   MqlDateTime d; TimeToStruct(t,d);
   return d.year*10000+d.mon*100+d.day;
}
string StateKey(string suffix)
{
   return StringFormat("VB2_%I64d_%s_%I64u_%s",
      AccountInfoInteger(ACCOUNT_LOGIN),g_symbol,InpMagic,suffix);
}
double PointValue(){ return SymbolInfoDouble(g_symbol,SYMBOL_POINT); }
double TickSizeValue()
{
   double x=SymbolInfoDouble(g_symbol,SYMBOL_TRADE_TICK_SIZE);
   return x>0 ? x : PointValue();
}
int DigitsValue(){ return (int)SymbolInfoInteger(g_symbol,SYMBOL_DIGITS); }
double PriceDown(double p)
{
   double t=TickSizeValue(); if(t<=0) return 0;
   return NormalizeDouble(MathFloor(p/t+1e-9)*t,DigitsValue());
}
double PriceUp(double p)
{
   double t=TickSizeValue(); if(t<=0) return 0;
   return NormalizeDouble(MathCeil(p/t-1e-9)*t,DigitsValue());
}
bool IsDemoAllowed()
{
   if(!InpDemoOnly)
   {
      Print("SAFETY_VETO demo-only input must remain enabled");
      return false;
   }
   if((ENUM_ACCOUNT_TRADE_MODE)AccountInfoInteger(ACCOUNT_TRADE_MODE)!=ACCOUNT_TRADE_MODE_DEMO)
   {
      Print("SAFETY_VETO account is not a demo account");
      return false;
   }
   return true;
}
void SaveState()
{
   GlobalVariableSet(StateKey("DAY"),g_dayKey);
   GlobalVariableSet(StateKey("EQUITY"),g_dayStartEquity);
   GlobalVariableSet(StateKey("TRADES"),g_tradesToday);
   GlobalVariableSet(StateKey("STREAK"),g_lossStreak);
   GlobalVariableSet(StateKey("COOLDOWN"),(double)g_cooldownUntil);
   GlobalVariablesFlush();
}
void LoadDayState()
{
   int today=DayKey(TimeCurrent());
   if(GlobalVariableCheck(StateKey("DAY")) &&
      (int)GlobalVariableGet(StateKey("DAY"))==today &&
      GlobalVariableCheck(StateKey("EQUITY")))
   {
      g_dayKey=today;
      g_dayStartEquity=GlobalVariableGet(StateKey("EQUITY"));
      g_tradesToday=GlobalVariableCheck(StateKey("TRADES"))?(int)GlobalVariableGet(StateKey("TRADES")):0;
      g_lossStreak=GlobalVariableCheck(StateKey("STREAK"))?(int)GlobalVariableGet(StateKey("STREAK")):0;
      g_cooldownUntil=GlobalVariableCheck(StateKey("COOLDOWN"))?(datetime)GlobalVariableGet(StateKey("COOLDOWN")):0;
   }
   else
   {
      g_dayKey=today; g_dayStartEquity=AccountInfoDouble(ACCOUNT_EQUITY);
      g_tradesToday=0; g_lossStreak=0; g_cooldownUntil=0; g_dailyLockLogged=false;
      SaveState();
   }
   if(g_dayStartEquity<=0) g_dayStartEquity=AccountInfoDouble(ACCOUNT_EQUITY);
}
bool GetTick(MqlTick &t){ return SymbolInfoTick(g_symbol,t) && t.bid>0 && t.ask>=t.bid; }
bool NewM15Bar()
{
   datetime t=iTime(g_symbol,PERIOD_M15,0);
   if(t<=0) return false;
   if(t!=g_lastM15Bar){ g_lastM15Bar=t; return true; }
   return false;
}
bool GetATR(double &atr)
{
   int h=iATR(g_symbol,PERIOD_M15,InpATRPeriod);
   if(h==INVALID_HANDLE) return false;
   double b[]; ArraySetAsSeries(b,true);
   bool ok=CopyBuffer(h,0,1,1,b)==1 && b[0]>0;
   if(ok) atr=b[0];
   IndicatorRelease(h);
   return ok;
}
bool GetEMA(ENUM_TIMEFRAMES tf,int period,double &value)
{
   int h=iMA(g_symbol,tf,period,0,MODE_EMA,PRICE_CLOSE);
   if(h==INVALID_HANDLE) return false;
   double b[]; ArraySetAsSeries(b,true);
   bool ok=CopyBuffer(h,0,1,1,b)==1;
   if(ok) value=b[0];
   IndicatorRelease(h);
   return ok;
}
bool GetADX(double &adx,double &plusDI,double &minusDI)
{
   int h=iADX(g_symbol,PERIOD_H4,InpADXPeriod);
   if(h==INVALID_HANDLE) return false;
   double a[],p[],m[]; ArraySetAsSeries(a,true); ArraySetAsSeries(p,true); ArraySetAsSeries(m,true);
   bool ok=CopyBuffer(h,0,1,1,a)==1 && CopyBuffer(h,1,1,1,p)==1 && CopyBuffer(h,2,1,1,m)==1;
   if(ok){ adx=a[0]; plusDI=p[0]; minusDI=m[0]; }
   IndicatorRelease(h);
   return ok;
}
bool HasOurPosition()
{
   for(int i=PositionsTotal()-1;i>=0;i--)
   {
      ulong ticket=PositionGetTicket(i);
      if(ticket==0) continue;
      if(PositionGetString(POSITION_SYMBOL)==g_symbol &&
         (ulong)PositionGetInteger(POSITION_MAGIC)==InpMagic) return true;
   }
   return false;
}
double ClosedTodayPnL()
{
   datetime from=StringToTime(TimeToString(TimeCurrent(),TIME_DATE));
   if(!HistorySelect(from,TimeCurrent())) return 0;
   double total=0;
   for(int i=0;i<HistoryDealsTotal();i++)
   {
      ulong d=HistoryDealGetTicket(i); if(!d) continue;
      if(HistoryDealGetString(d,DEAL_SYMBOL)!=g_symbol ||
         (ulong)HistoryDealGetInteger(d,DEAL_MAGIC)!=InpMagic) continue;
      long typ=HistoryDealGetInteger(d,DEAL_TYPE);
      if(typ==DEAL_TYPE_BUY || typ==DEAL_TYPE_SELL)
         total+=HistoryDealGetDouble(d,DEAL_PROFIT)+HistoryDealGetDouble(d,DEAL_SWAP)+
                HistoryDealGetDouble(d,DEAL_COMMISSION)+HistoryDealGetDouble(d,DEAL_FEE);
   }
   return total;
}
double FloatingTodayPnL()
{
   double total=0;
   for(int i=PositionsTotal()-1;i>=0;i--)
   {
      ulong ticket=PositionGetTicket(i); if(!ticket) continue;
      if(PositionGetString(POSITION_SYMBOL)==g_symbol &&
         (ulong)PositionGetInteger(POSITION_MAGIC)==InpMagic)
         total+=PositionGetDouble(POSITION_PROFIT)+PositionGetDouble(POSITION_SWAP);
   }
   return total;
}
double TodayPnL(){ return ClosedTodayPnL()+FloatingTodayPnL(); }
void EnforceDailyLoss()
{
   double limit=g_dayStartEquity*InpDailyLossLimitPercent/100.0;
   if(g_dayStartEquity<=0 || TodayPnL()>-limit) return;
   if(!g_dailyLockLogged)
   {
      PrintFormat("DAILY_LOCK pnl=%.2f limit=-%.2f; entries blocked; requesting EA-position closure",
                  TodayPnL(),limit);
      g_dailyLockLogged=true;
   }
   for(int i=PositionsTotal()-1;i>=0;i--)
   {
      ulong ticket=PositionGetTicket(i); if(!ticket) continue;
      if(PositionGetString(POSITION_SYMBOL)!=g_symbol ||
         (ulong)PositionGetInteger(POSITION_MAGIC)!=InpMagic) continue;
      bool ok=trade.PositionClose(ticket);
      uint rc=trade.ResultRetcode();
      if(!ok || (rc!=TRADE_RETCODE_DONE && rc!=TRADE_RETCODE_DONE_PARTIAL))
         PrintFormat("DAILY_LOCK_CLOSE_FAILED ticket=%I64u ret=%u %s",ticket,rc,trade.ResultRetcodeDescription());
   }
}
bool RiskLocked()
{
   if(g_dayStartEquity<=0 || TodayPnL()<=-g_dayStartEquity*InpDailyLossLimitPercent/100.0) return true;
   if(HasOurPosition()) return true;
   if(g_tradesToday>=InpMaxTradesPerDay || g_lossStreak>=InpMaxConsecutiveLosses) return true;
   if(TimeCurrent()<g_cooldownUntil) return true;
   return false;
}
bool SessionAllowed()
{
   if(!InpUseSessionFilter) return true;
   MqlDateTime dt; TimeToStruct(TimeGMT(),dt);
   bool london=(dt.hour>=InpLondonStartGMT && dt.hour<InpLondonEndGMT);
   bool ny=(dt.hour>=InpNewYorkStartGMT && dt.hour<InpNewYorkEndGMT);
   if(!london && !ny)
   {
      PrintFormat("FILTER_SESSION_FAIL utc_hour=%d; configured London=%02d-%02d GMT NewYork=%02d-%02d GMT",
         dt.hour,InpLondonStartGMT,InpLondonEndGMT,InpNewYorkStartGMT,InpNewYorkEndGMT);
      return false;
   }
   return true;
}
bool SpreadAllowed(double atr,MqlTick &tick)
{
   double spread=tick.ask-tick.bid;
   if(atr<=0 || spread>atr*InpMaxSpreadATRRatio)
   {
      PrintFormat("FILTER_SPREAD_FAIL spread=%.*f atr=%.*f max_ratio=%.3f",
         DigitsValue(),spread,DigitsValue(),atr,InpMaxSpreadATRRatio);
      return false;
   }
   return true;
}
// Reject only when H4 shows a strong opposing trend. Neutral or aligned conditions pass.
bool HTFAllowed(int direction)
{
   if(!InpUseHTFFilter) return true;
   double f4=0,s4=0,f1=0,s1=0,adx=0,pdi=0,mdi=0;
   if(!GetEMA(PERIOD_H4,InpEMAFast,f4) || !GetEMA(PERIOD_H4,InpEMASlow,s4) ||
      !GetEMA(PERIOD_H1,InpEMAFast,f1) || !GetEMA(PERIOD_H1,InpEMASlow,s1) ||
      !GetADX(adx,pdi,mdi))
   {
      Print("FILTER_HTF_FAIL indicator data unavailable; fail closed");
      return false;
   }
   double c4=iClose(g_symbol,PERIOD_H4,1),c1=iClose(g_symbol,PERIOD_H1,1);
   if(c4<=0 || c1<=0) return false;
   bool strongBull=(c4>f4 && f4>s4 && pdi>mdi && adx>=InpStrongOpposingADX);
   bool strongBear=(c4<f4 && f4<s4 && mdi>pdi && adx>=InpStrongOpposingADX);
   bool opposing=(direction>0 && strongBear) || (direction<0 && strongBull);
   PrintFormat("HTF_CONTEXT dir=%s H4close=%.*f EMA50=%.*f EMA100=%.*f H1close=%.*f H1EMA50=%.*f H1EMA100=%.*f ADX=%.2f strongBull=%s strongBear=%s opposing=%s",
      direction>0?"BUY":"SELL",DigitsValue(),c4,DigitsValue(),f4,DigitsValue(),s4,
      DigitsValue(),c1,DigitsValue(),f1,DigitsValue(),s1,adx,
      strongBull?"true":"false",strongBear?"true":"false",opposing?"true":"false");
   if(opposing) Print("FILTER_HTF_FAIL strong opposing H4 trend");
   return !opposing;
}
bool GetStrongSignal(int &direction,MqlRates &signal,double &avgBody,double &atr)
{
   direction=0; avgBody=0;
   MqlRates r[]; ArraySetAsSeries(r,true);
   int need=InpAverageBodyBars+3;
   int copied=CopyRates(g_symbol,PERIOD_M15,0,need,r);
   if(copied<need)
   {
      PrintFormat("SIGNAL_DATA_FAIL requested=%d copied=%d",need,copied);
      return false;
   }
   signal=r[1];
   double range=signal.high-signal.low;
   if(range<=0 || signal.high<signal.low) { Print("SIGNAL_REJECT invalid candle range"); return false; }
   double body=MathAbs(signal.close-signal.open);
   double upper=signal.high-MathMax(signal.open,signal.close);
   double lower=MathMin(signal.open,signal.close)-signal.low;
   for(int i=2;i<2+InpAverageBodyBars;i++) avgBody+=MathAbs(r[i].close-r[i].open);
   avgBody/=InpAverageBodyBars;
   double point=PointValue();
   if(point<=0 || !GetATR(atr)) { Print("SIGNAL_REJECT point/ATR unavailable"); return false; }
   bool bullish=signal.close>signal.open;
   bool bearish=signal.close<signal.open;
   double closeLocation=(signal.close-signal.low)/range;
   double oppWick=bullish?upper:lower;
   bool minBody=(body/point)>=InpMinBodyPoints;
   bool relative=(avgBody>0 && body>=avgBody*InpBodyVsAverage);
   bool extreme=bullish?(closeLocation>=1.0-InpCloseExtremePercent/100.0):
                          (closeLocation<=InpCloseExtremePercent/100.0);
   bool wick=(oppWick/range)<InpMaxOppositeWickPercent/100.0;
   double prevClose=r[2].close;
   bool separation=bullish?(signal.close-prevClose)>=InpMinCloseSeparationPoints*point:
                            (prevClose-signal.close)>=InpMinCloseSeparationPoints*point;
   PrintFormat("CANDLE_CHECK time=%s O=%.*f H=%.*f L=%.*f C=%.*f body=%.1fpts avgBody=%.1fpts bodyMin=%s relative=%s closeLoc=%.3f extreme=%s oppositeWick=%.3f wickOK=%s prevClose=%.*f separationOK=%s",
      TimeToString(signal.time,TIME_DATE|TIME_MINUTES),DigitsValue(),signal.open,
      DigitsValue(),signal.high,DigitsValue(),signal.low,DigitsValue(),signal.close,
      body/point,avgBody/point,minBody?"true":"false",relative?"true":"false",
      closeLocation,extreme?"true":"false",oppWick/range,wick?"true":"false",
      DigitsValue(),prevClose,separation?"true":"false");
   if(!bullish && !bearish) { Print("SIGNAL_REJECT doji"); return false; }
   if(!minBody || !relative || !extreme || !wick || !separation)
   {
      Print("SIGNAL_REJECT strong-candle conditions not all satisfied");
      return false;
   }
   direction=bullish?1:-1;
   return true;
}
bool GetRiskLots(ENUM_ORDER_TYPE type,double entry,double sl,double &lots,double &riskMoney)
{
   lots=0; riskMoney=0;
   double equity=AccountInfoDouble(ACCOUNT_EQUITY);
   double budget=equity*InpRiskPercent/100.0;
   double minVol=SymbolInfoDouble(g_symbol,SYMBOL_VOLUME_MIN);
   double maxVol=SymbolInfoDouble(g_symbol,SYMBOL_VOLUME_MAX);
   double step=SymbolInfoDouble(g_symbol,SYMBOL_VOLUME_STEP);
   if(equity<=0 || budget<=0 || minVol<=0 || step<=0) return false;
   double oneLotPnl=0;
   if(!OrderCalcProfit(type,g_symbol,1.0,entry,sl,oneLotPnl))
   {
      PrintFormat("RISK_CALC_FAIL OrderCalcProfit err=%d",GetLastError());
      return false;
   }
   double perLot=MathAbs(oneLotPnl);
   if(perLot<=0) return false;
   double allowed=MathMin(MathMin(budget/perLot,InpMaxLot),maxVol);
   lots=NormalizeDouble(MathFloor((allowed+1e-10)/step)*step,8);
   if(lots<minVol || lots<=0)
   {
      PrintFormat("RISK_REJECT minLot=%.4f would exceed budget=%.2f perLotRisk=%.2f",
         minVol,budget,perLot*minVol);
      lots=0; return false;
   }
   double pnl=0;
   if(!OrderCalcProfit(type,g_symbol,lots,entry,sl,pnl)) { lots=0; return false; }
   riskMoney=MathAbs(pnl);
   if(riskMoney>budget+0.01 || lots>InpMaxLot+1e-9) { lots=0; return false; }
   double margin=0;
   if(!OrderCalcMargin(type,g_symbol,lots,entry,margin)) { lots=0; return false; }
   if(margin>equity*InpMaxMarginPercent/100.0)
   {
      PrintFormat("RISK_REJECT margin=%.2f equityCap=%.2f",margin,equity*InpMaxMarginPercent/100.0);
      lots=0; return false;
   }
   PrintFormat("RISK_APPROVED lots=%.4f estimatedRisk=%.2f budget=%.2f margin=%.2f",
      lots,riskMoney,budget,margin);
   return true;
}
bool StopDistanceOK(ENUM_ORDER_TYPE type,double entry,double sl,double tp)
{
   double point=PointValue(); if(point<=0) return false;
   double minDist=MathMax((double)SymbolInfoInteger(g_symbol,SYMBOL_TRADE_STOPS_LEVEL),
                          (double)SymbolInfoInteger(g_symbol,SYMBOL_TRADE_FREEZE_LEVEL))*point;
   if(type==ORDER_TYPE_BUY)
      return sl>0 && sl<entry && entry-sl>=minDist && tp>entry && tp-entry>=minDist;
   return sl>entry && entry>0 && sl-entry>=minDist && tp<entry && entry-tp>=minDist;
}
bool MarketEntry(int direction,const MqlRates &signal,double atr)
{
   if(!IsDemoAllowed() || RiskLocked()) { Print("ENTRY_BLOCK risk/account guard"); return false; }
   if(!SessionAllowed()) return false;
   MqlTick tick; if(!GetTick(tick)) return false;
   if(!SpreadAllowed(atr,tick)) return false;
   if(!HTFAllowed(direction)) return false;
   double point=PointValue(); if(point<=0) return false;
   double entry=direction>0?tick.ask:tick.bid;
   double displacement=MathAbs(entry-signal.close)/point;
   if(displacement>InpMaxEntryDisplacementPoints)
   {
      PrintFormat("ENTRY_REJECT stale/moved signal displacement=%.1f points max=%.1f current=%.*f signalClose=%.*f",
         displacement,InpMaxEntryDisplacementPoints,DigitsValue(),entry,DigitsValue(),signal.close);
      return false;
   }
   double buffer=InpStopBufferPoints*point;
   double sl=direction>0?PriceDown(signal.low-buffer):PriceUp(signal.high+buffer);
   double initialRisk=MathAbs(entry-sl);
   if(initialRisk<=0) return false;
   double tp=direction>0?PriceUp(entry+InpTakeProfitR*initialRisk):PriceDown(entry-InpTakeProfitR*initialRisk);
   ENUM_ORDER_TYPE type=direction>0?ORDER_TYPE_BUY:ORDER_TYPE_SELL;
   if(!StopDistanceOK(type,entry,sl,tp))
   {
      PrintFormat("ENTRY_REJECT invalid broker stop distance entry=%.*f sl=%.*f tp=%.*f",
         DigitsValue(),entry,DigitsValue(),sl,DigitsValue(),tp);
      return false;
   }
   double lots=0,riskMoney=0;
   if(!GetRiskLots(type,entry,sl,lots,riskMoney)) return false;
   trade.SetExpertMagicNumber(InpMagic);
   trade.SetDeviationInPoints(InpDeviationPoints);
   trade.SetTypeFillingBySymbol(g_symbol);
   string comment="VB2_STRONG";
   PrintFormat("ENTRY_ATTEMPT side=%s signal=%s entryQuote=%.*f sl=%.*f tp=%.*f R=%.2f lots=%.4f risk=%.2f",
      direction>0?"BUY":"SELL",TimeToString(signal.time,TIME_DATE|TIME_MINUTES),
      DigitsValue(),entry,DigitsValue(),sl,DigitsValue(),tp,InpTakeProfitR,lots,riskMoney);
   bool sent=direction>0?trade.Buy(lots,g_symbol,0,sl,tp,comment):
                         trade.Sell(lots,g_symbol,0,sl,tp,comment);
   uint rc=trade.ResultRetcode();
   if(!sent || (rc!=TRADE_RETCODE_DONE && rc!=TRADE_RETCODE_DONE_PARTIAL && rc!=TRADE_RETCODE_PLACED))
   {
      PrintFormat("ENTRY_FAILED sent=%s ret=%u desc=%s",sent?"true":"false",rc,trade.ResultRetcodeDescription());
      return false;
   }
   double fill=trade.ResultPrice();
   if(fill<=0) fill=entry;
   // Store initial R using the actual fill estimate and submitted initial stop.
   ulong positionId=0;
   for(int i=PositionsTotal()-1;i>=0;i--)
   {
      ulong t=PositionGetTicket(i); if(!t) continue;
      if(PositionGetString(POSITION_SYMBOL)==g_symbol &&
         (ulong)PositionGetInteger(POSITION_MAGIC)==InpMagic)
      { positionId=(ulong)PositionGetInteger(POSITION_IDENTIFIER); fill=PositionGetDouble(POSITION_PRICE_OPEN); break; }
   }
   if(positionId>0)
   {
      // Recalculate risk from the observed fill. If slippage pushes risk above budget,
      // request closure instead of silently accepting excess risk.
      double actualRiskCash=0.0;
      if(!OrderCalcProfit(type,g_symbol,lots,fill,sl,actualRiskCash))
      {
         Print("CRITICAL_POST_FILL_RISK_CALC_FAIL; requesting position close");
         trade.PositionClose(g_symbol);
         return false;
      }
      actualRiskCash=MathAbs(actualRiskCash);
      double actualBudget=AccountInfoDouble(ACCOUNT_EQUITY)*InpRiskPercent/100.0;
      if(actualRiskCash>actualBudget+0.01)
      {
         PrintFormat("POST_FILL_RISK_VETO actualRisk=%.2f budget=%.2f; requesting close",actualRiskCash,actualBudget);
         bool closeOK=trade.PositionClose(g_symbol);
         PrintFormat("POST_FILL_RISK_CLOSE requested=%s ret=%u %s",closeOK?"true":"false",trade.ResultRetcode(),trade.ResultRetcodeDescription());
         return false;
      }
      // Re-anchor the fixed 2R target to the actual fill and original stop.
      double actualR=MathAbs(fill-sl);
      double actualTP=direction>0?PriceUp(fill+InpTakeProfitR*actualR):PriceDown(fill-InpTakeProfitR*actualR);
      if(!StopDistanceOK(type,fill,sl,actualTP))
      {
         Print("POST_FILL_TP_INVALID; requesting close rather than leave a non-2R target");
         bool closeOK=trade.PositionClose(g_symbol);
         PrintFormat("POST_FILL_TP_CLOSE requested=%s ret=%u %s",closeOK?"true":"false",trade.ResultRetcode(),trade.ResultRetcodeDescription());
         return false;
      }
      bool tpModified=trade.PositionModify(g_symbol,sl,actualTP);
      uint tpRet=trade.ResultRetcode();
      if(!tpModified || (tpRet!=TRADE_RETCODE_DONE && tpRet!=TRADE_RETCODE_NO_CHANGES))
      {
         PrintFormat("POST_FILL_TP_MODIFY_FAILED ret=%u %s; requesting close",tpRet,trade.ResultRetcodeDescription());
         bool closeOK=trade.PositionClose(g_symbol);
         PrintFormat("POST_FILL_TP_FAILSAFE_CLOSE requested=%s ret=%u %s",closeOK?"true":"false",trade.ResultRetcode(),trade.ResultRetcodeDescription());
         return false;
      }
      GlobalVariableSet(StateKey(StringFormat("R_%I64u",positionId)),actualR);
      GlobalVariableSet(StateKey(StringFormat("SL_%I64u",positionId)),sl);
      GlobalVariablesFlush();
      PrintFormat("POST_FILL_VALIDATED fill=%.*f actualRisk=%.2f budget=%.2f TP=%.*f",
         DigitsValue(),fill,actualRiskCash,actualBudget,DigitsValue(),actualTP);
   }
   else Print("CRITICAL_MANAGEMENT_STATE position not visible after accepted entry; no entry counted; inspect journal immediately");
   g_tradesToday++; g_cooldownUntil=TimeCurrent()+InpCooldownMinutes*60; SaveState();
   PrintFormat("ENTRY_CONFIRMED ret=%u fill=%.*f lots=%.4f riskEstimate=%.2f sl=%.*f tp=%.*f",
      rc,DigitsValue(),fill,lots,riskMoney,DigitsValue(),sl,DigitsValue(),tp);
   return true;
}
void ManagePositions()
{
   MqlTick tick; if(!GetTick(tick)) return;
   for(int i=PositionsTotal()-1;i>=0;i--)
   {
      ulong ticket=PositionGetTicket(i); if(!ticket) continue;
      if(PositionGetString(POSITION_SYMBOL)!=g_symbol ||
         (ulong)PositionGetInteger(POSITION_MAGIC)!=InpMagic) continue;
      ENUM_POSITION_TYPE side=(ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
      double open=PositionGetDouble(POSITION_PRICE_OPEN);
      double sl=PositionGetDouble(POSITION_SL),tp=PositionGetDouble(POSITION_TP);
      ulong id=(ulong)PositionGetInteger(POSITION_IDENTIFIER);
      if(sl<=0)
      {
         PrintFormat("CRITICAL_NO_SL ticket=%I64u; requesting close",ticket);
         trade.PositionClose(ticket); continue;
      }
      string rk=StateKey(StringFormat("R_%I64u",id));
      string sk=StateKey(StringFormat("SL_%I64u",id));
      double initialRisk=GlobalVariableCheck(rk)?GlobalVariableGet(rk):0;
      double initialSL=GlobalVariableCheck(sk)?GlobalVariableGet(sk):0;
      if(initialRisk<=0 || initialSL<=0)
      {
         PrintFormat("CRITICAL_MISSING_INITIAL_R ticket=%I64u; requesting close rather than manage with guessed R",ticket);
         bool ok=trade.PositionClose(ticket);
         PrintFormat("MISSING_R_CLOSE requested=%s ret=%u %s",ok?"true":"false",trade.ResultRetcode(),trade.ResultRetcodeDescription());
         continue;
      }
      double current=side==POSITION_TYPE_BUY?tick.bid:tick.ask;
      double r=side==POSITION_TYPE_BUY?(current-open)/initialRisk:(open-current)/initialRisk;
      double atr=0; if(!GetATR(atr)) continue;
      if(r<InpTrailStartR) continue;
      double candidate=side==POSITION_TYPE_BUY?PriceDown(current-atr*InpTrailATRMultiplier):
                                                PriceUp(current+atr*InpTrailATRMultiplier);
      bool tighter=side==POSITION_TYPE_BUY?(candidate>sl+TickSizeValue()*0.5 && candidate<current):
                                           (candidate<sl-TickSizeValue()*0.5 && candidate>current);
      if(tighter)
      {
         bool ok=trade.PositionModify(ticket,candidate,tp);
         uint rc=trade.ResultRetcode();
         if(!ok || (rc!=TRADE_RETCODE_DONE && rc!=TRADE_RETCODE_NO_CHANGES))
            PrintFormat("TRAIL_MODIFY_FAIL ticket=%I64u newSL=%.*f ret=%u %s",
               ticket,DigitsValue(),candidate,rc,trade.ResultRetcodeDescription());
         else PrintFormat("TRAIL_MODIFIED ticket=%I64u R=%.2f oldSL=%.*f newSL=%.*f",
               ticket,r,DigitsValue(),sl,DigitsValue(),candidate);
      }
   }
}
void OnTradeTransaction(const MqlTradeTransaction &trans,const MqlTradeRequest &request,const MqlTradeResult &result)
{
   if(trans.type!=TRADE_TRANSACTION_DEAL_ADD || trans.deal==0) return;
   if(!HistoryDealSelect(trans.deal)) return;
   if(HistoryDealGetString(trans.deal,DEAL_SYMBOL)!=g_symbol ||
      (ulong)HistoryDealGetInteger(trans.deal,DEAL_MAGIC)!=InpMagic) return;
   long entry=HistoryDealGetInteger(trans.deal,DEAL_ENTRY);
   if(entry!=DEAL_ENTRY_OUT && entry!=DEAL_ENTRY_OUT_BY && entry!=DEAL_ENTRY_INOUT) return;
   double pnl=HistoryDealGetDouble(trans.deal,DEAL_PROFIT)+HistoryDealGetDouble(trans.deal,DEAL_SWAP)+
              HistoryDealGetDouble(trans.deal,DEAL_COMMISSION)+HistoryDealGetDouble(trans.deal,DEAL_FEE);
   if(pnl<0) g_lossStreak++; else if(pnl>0) g_lossStreak=0;
   SaveState();
   PrintFormat("EXIT_DEAL pnl=%.2f lossStreak=%d deal=%I64u",pnl,g_lossStreak,trans.deal);
}
void OnTick()
{
   if(!IsDemoAllowed()) return;
   LoadDayState();
   ManagePositions();
   EnforceDailyLoss();
   if(NewM15Bar())
   {
      PrintFormat("M15_BAR_CLOSED lastClosed=%s",TimeToString(iTime(g_symbol,PERIOD_M15,1),TIME_DATE|TIME_MINUTES));
      int direction=0; MqlRates signal; double avgBody=0,atr=0;
      if(GetStrongSignal(direction,signal,avgBody,atr))
      {
         PrintFormat("STRONG_SIGNAL side=%s candle=%s",direction>0?"BUY":"SELL",TimeToString(signal.time,TIME_DATE|TIME_MINUTES));
         MarketEntry(direction,signal,atr);
      }
   }
   Comment("XAUUSD EA V2 Variant B - DEMO ONLY\n",
      g_symbol," | Strategy: closed M15 strong candle\n",
      "Today P/L: ",DoubleToString(TodayPnL(),2)," | Trades: ",g_tradesToday,"/",InpMaxTradesPerDay,
      " | Loss streak: ",g_lossStreak,"/",InpMaxConsecutiveLosses,
      "\nDaily start equity: ",DoubleToString(g_dayStartEquity,2),
      " | Daily lock: ",(TodayPnL()<=-g_dayStartEquity*InpDailyLossLimitPercent/100.0?"ON":"OFF"));
}
int OnInit()
{
   g_symbol=(InpTradeSymbol=="")?_Symbol:InpTradeSymbol;
   if(!SymbolSelect(g_symbol,true)) return INIT_FAILED;
   if(InpDemoOnly!=true || InpRiskPercent<=0 || InpRiskPercent>0.50 ||
      InpMaxLot<=0 || InpMaxLot>0.02 || InpDailyLossLimitPercent<=0 ||
      InpDailyLossLimitPercent>5.0 || InpAverageBodyBars<5 ||
      InpBodyVsAverage<1.0 || InpMinBodyPoints<=0 ||
      InpCloseExtremePercent<=0 || InpCloseExtremePercent>=50 ||
      InpMaxOppositeWickPercent<=0 || InpMaxOppositeWickPercent>=100 ||
      InpTakeProfitR<=0 || InpTrailStartR<=0 || InpMaxMarginPercent<=0 ||
      InpLondonStartGMT<0 || InpLondonStartGMT>23 || InpLondonEndGMT<1 || InpLondonEndGMT>24 ||
      InpNewYorkStartGMT<0 || InpNewYorkStartGMT>23 || InpNewYorkEndGMT<1 || InpNewYorkEndGMT>24)
   {
      Print("INIT_FAILED invalid or unsafe inputs");
      return INIT_PARAMETERS_INCORRECT;
   }
   if(!IsDemoAllowed()) return INIT_FAILED;
   double point=PointValue(),tickSize=TickSizeValue();
   if(point<=0 || tickSize<=0 || SymbolInfoDouble(g_symbol,SYMBOL_TRADE_CONTRACT_SIZE)<=0)
   { Print("INIT_FAILED invalid symbol specification"); return INIT_FAILED; }
   trade.SetExpertMagicNumber(InpMagic);
   trade.SetDeviationInPoints(InpDeviationPoints);
   trade.SetTypeFillingBySymbol(g_symbol);
   LoadDayState();
   g_lastM15Bar=iTime(g_symbol,PERIOD_M15,0);
   PrintFormat("VB2_INIT symbol=%s digits=%d point=%g tickSize=%g contract=%g volMin=%g volStep=%g volMax=%g stopsLevel=%d freezeLevel=%d demoOnly=true riskPct=%.2f maxLot=%.2f",
      g_symbol,DigitsValue(),point,tickSize,SymbolInfoDouble(g_symbol,SYMBOL_TRADE_CONTRACT_SIZE),
      SymbolInfoDouble(g_symbol,SYMBOL_VOLUME_MIN),SymbolInfoDouble(g_symbol,SYMBOL_VOLUME_STEP),
      SymbolInfoDouble(g_symbol,SYMBOL_VOLUME_MAX),(int)SymbolInfoInteger(g_symbol,SYMBOL_TRADE_STOPS_LEVEL),
      (int)SymbolInfoInteger(g_symbol,SYMBOL_TRADE_FREEZE_LEVEL),InpRiskPercent,InpMaxLot);
   Print("VB2_RULES body>=40 points AND >=1.2x prior-20 average; close in extreme 20%; opposite wick <30%; previous-close separation >=10 points; market entry after completed M15 close; TP=2R; trail starts +1.5R.");
   Print("SESSION_NOTE session windows are fixed GMT inputs and do not automatically adjust for UK/US daylight-saving changes.");
   return INIT_SUCCEEDED;
}
void OnDeinit(const int reason){ SaveState(); Comment(""); }
