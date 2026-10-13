//+------------------------------------------------------------------+
//| XAUUSD_EA_V2.mq5                                                 |
//| V2 Variant B safety candidate - UNCOMPILED - DEMO ONLY          |
//| H4/H1 context, M30 breakout, M15 retest/confirmation             |
//| IMPORTANT: Review and compile in MetaEditor before any use.       |
//+------------------------------------------------------------------+
#property strict
#property version   "2.00"
#property description "XAUUSD EA V2 - Variant B diagnostic logging build; demo only; compile before use"

#include <Trade/Trade.mqh>
CTrade trade;

enum EXIT_VARIANT { VARIANT_A_FIXED_2R_TRAIL=0, VARIANT_B_TRAIL_ONLY=1 };
enum SETUP_STATE { SETUP_NONE=0, SETUP_WAIT_RETEST_BUY=1, SETUP_WAIT_RETEST_SELL=2, SETUP_WAIT_CONFIRM_BUY=3, SETUP_WAIT_CONFIRM_SELL=4 };

input string          InpTradeSymbol="";                 // Blank = chart symbol
input ulong           InpMagic=26101201;
input bool            InpDemoOnly=true;                   // Block real accounts
input EXIT_VARIANT    InpExitVariant=VARIANT_B_TRAIL_ONLY; // V2 Variant B default: no fixed TP
input double          InpRiskPerTradePct=0.50;            // Maximum planned cash risk
input double          InpDailyLossLimitPct=5.0;
input double          InpDailyProfitLockPct=8.0;
input double          InpMaxOpenRiskPct=1.0;              // EA-owned open risk budget
input double          InpMaxMarginAllocationPct=13.0;
input int             InpMaxTradesPerDay=4;
input int             InpMaxConsecutiveLosses=3;
input int             InpCooldownMinutes=10;
input int             InpDeviationPoints=50;
input double          InpPartialTierLots=0.01;             // M30/M15 valid, HTF not fully aligned
input double          InpFullTierLots=0.02;                // H4/H1/M30/M15 aligned; hard cap
input int             InpATRPeriod=14;
input int             InpADXPeriod=14;
input int             InpEMAFast=50;
input int             InpEMASlow=100;
input double          InpTrendADXMin=25.0;
input int             InpM30BreakoutLookback=20;
input int             InpSetupExpiryM15Bars=6;
input double          InpBreakoutATRBuffer=0.30;
input double          InpRetestATRBuffer=0.40;
input double          InpStopATRBuffer=0.20;
input int             InpSwingLookbackM15=8;
input double          InpMaxSpreadATRRatio=0.12;
input double          InpShockATRRatio=2.5;
input double          InpBreakEvenAtR=1.0;
input double          InpBreakEvenCostBufferPoints=5.0;
input double          InpTrailStartR=1.5;
input double          InpTrailATRMultiplier=1.0;
input double          InpFixedTargetR=2.0;                 // Variant A only
input bool            InpAllowBuy=true;
input bool            InpAllowSell=true;

string g_symbol="";
int g_dayKey=-1, g_tradesToday=0, g_lossStreak=0;
double g_dayStartEquity=0.0;
datetime g_lastM15Open=0, g_lastM30Open=0, g_cooldownUntil=0;
SETUP_STATE g_setup=SETUP_NONE;
datetime g_setupBarTime=0;
double g_setupLevel=0.0;
int g_setupBarsElapsed=0;

//--- Utility / broker properties
int DayKey(datetime when)
{
   MqlDateTime dt; TimeToStruct(when,dt);
   return dt.year*10000+dt.mon*100+dt.day;
}

double PointSize(){ return SymbolInfoDouble(g_symbol,SYMBOL_POINT); }
double TickSize(){ double v=SymbolInfoDouble(g_symbol,SYMBOL_TRADE_TICK_SIZE); return v>0?v:PointSize(); }
int DigitsCount(){ return (int)SymbolInfoInteger(g_symbol,SYMBOL_DIGITS); }

double PriceDown(double price)
{
   double ts=TickSize(); if(ts<=0) return 0;
   return NormalizeDouble(MathFloor(price/ts+1e-9)*ts,DigitsCount());
}
double PriceUp(double price)
{
   double ts=TickSize(); if(ts<=0) return 0;
   return NormalizeDouble(MathCeil(price/ts-1e-9)*ts,DigitsCount());
}

bool IsNewBar(ENUM_TIMEFRAMES tf, datetime &lastSeen)
{
   datetime t=iTime(g_symbol,tf,0);
   if(t<=0) return false;
   if(t!=lastSeen){ lastSeen=t; return true; }
   return false;
}

bool ReadRates(ENUM_TIMEFRAMES tf,int count,MqlRates &rates[])
{
   ArraySetAsSeries(rates,true);
   ResetLastError();
   int copied=CopyRates(g_symbol,tf,0,count,rates);
   if(copied!=count)
   {
      PrintFormat("DATA_NOT_READY tf=%s requested=%d copied=%d err=%d",EnumToString(tf),count,copied,GetLastError());
      return false;
   }
   if(rates[1].time<=0 || rates[1].time>=rates[0].time) return false;
   return true;
}

bool ReadIndicator(int handle,int buffer,int shift,double &value)
{
   if(handle==INVALID_HANDLE) return false;
   double vals[]; ArraySetAsSeries(vals,true);
   int copied=CopyBuffer(handle,buffer,shift,1,vals);
   if(copied!=1 || !MathIsValidNumber(vals[0])) return false;
   value=vals[0]; return true;
}

bool GetATR(ENUM_TIMEFRAMES tf,int shift,double &atr)
{
   int h=iATR(g_symbol,tf,InpATRPeriod); if(h==INVALID_HANDLE) return false;
   bool ok=ReadIndicator(h,0,shift,atr); IndicatorRelease(h);
   return ok && atr>0;
}

bool GetEMA(ENUM_TIMEFRAMES tf,int period,int shift,double &ema)
{
   int h=iMA(g_symbol,tf,period,0,MODE_EMA,PRICE_CLOSE); if(h==INVALID_HANDLE) return false;
   bool ok=ReadIndicator(h,0,shift,ema); IndicatorRelease(h);
   return ok;
}

bool GetADX(ENUM_TIMEFRAMES tf,int shift,double &adx,double &plusDI,double &minusDI)
{
   int h=iADX(g_symbol,tf,InpADXPeriod); if(h==INVALID_HANDLE) return false;
   bool ok=ReadIndicator(h,0,shift,adx) && ReadIndicator(h,1,shift,plusDI) && ReadIndicator(h,2,shift,minusDI);
   IndicatorRelease(h); return ok;
}

bool GetTick( MqlTick &tick ) { return SymbolInfoTick(g_symbol,tick) && tick.bid>0 && tick.ask>=tick.bid; }


bool DemoAccountAllowed()
{
   if(!InpDemoOnly)
   {
      Print("SAFETY_VETO: InpDemoOnly must remain true.");
      return false;
   }

   ENUM_ACCOUNT_TRADE_MODE mode =
      (ENUM_ACCOUNT_TRADE_MODE)AccountInfoInteger(ACCOUNT_TRADE_MODE);

   if(mode != ACCOUNT_TRADE_MODE_DEMO)
   {
      Print("SAFETY_VETO: EA permits demo accounts only.");
      return false;
   }

   return true;
}


string StateKey(string suffix)
{
   long login=AccountInfoInteger(ACCOUNT_LOGIN);
   return StringFormat("X2_%I64d_%s_%I64u_%s",login,g_symbol,InpMagic,suffix);
}

void SaveState()
{
   GlobalVariableSet(StateKey("DAY"),(double)g_dayKey);
   GlobalVariableSet(StateKey("EQUITY"),g_dayStartEquity);
   GlobalVariableSet(StateKey("TRADES"),(double)g_tradesToday);
   GlobalVariableSet(StateKey("STREAK"),(double)g_lossStreak);
   GlobalVariableSet(StateKey("COOLDOWN"),(double)g_cooldownUntil);
   GlobalVariablesFlush();
}

void LoadOrResetDay()
{
   int today=DayKey(TimeCurrent());
   string kDay=StateKey("DAY"), kEq=StateKey("EQUITY"), kTr=StateKey("TRADES"), kLs=StateKey("STREAK"), kCd=StateKey("COOLDOWN");
   if(GlobalVariableCheck(kDay) && (int)GlobalVariableGet(kDay)==today && GlobalVariableCheck(kEq))
   {
      g_dayKey=today; g_dayStartEquity=GlobalVariableGet(kEq);
      g_tradesToday=GlobalVariableCheck(kTr)?(int)GlobalVariableGet(kTr):0;
      g_lossStreak=GlobalVariableCheck(kLs)?(int)GlobalVariableGet(kLs):0;
      g_cooldownUntil=GlobalVariableCheck(kCd)?(datetime)GlobalVariableGet(kCd):0;
      if(g_dayStartEquity<=0) { g_dayStartEquity=AccountInfoDouble(ACCOUNT_EQUITY); g_tradesToday=0; g_lossStreak=0; }
   }
   else
   {
      g_dayKey=today; g_dayStartEquity=AccountInfoDouble(ACCOUNT_EQUITY); g_tradesToday=0; g_lossStreak=0; g_cooldownUntil=0;
      SaveState();
   }
}

// Rebuild today's completed lifecycle count/P&L from history where possible.
double TodayClosedPnL()
{
   datetime from=StringToTime(TimeToString(TimeCurrent(),TIME_DATE));
   if(!HistorySelect(from,TimeCurrent())) return 0.0;
   double total=0.0;
   int n=HistoryDealsTotal();
   for(int i=0;i<n;i++)
   {
      ulong d=HistoryDealGetTicket(i); if(!d) continue;
      if(HistoryDealGetString(d,DEAL_SYMBOL)!=g_symbol) continue;
      if((ulong)HistoryDealGetInteger(d,DEAL_MAGIC)!=InpMagic) continue;
      long type=HistoryDealGetInteger(d,DEAL_TYPE);
      if(type==DEAL_TYPE_BUY || type==DEAL_TYPE_SELL)
         total+=HistoryDealGetDouble(d,DEAL_PROFIT)+HistoryDealGetDouble(d,DEAL_SWAP)+HistoryDealGetDouble(d,DEAL_COMMISSION)+HistoryDealGetDouble(d,DEAL_FEE);
   }
   return total;
}

double TodayFloatingPnL()
{
   double p=0;
   for(int i=PositionsTotal()-1;i>=0;i--)
   {
      ulong ticket=PositionGetTicket(i); if(!ticket) continue;
      if(PositionGetString(POSITION_SYMBOL)!=g_symbol || (ulong)PositionGetInteger(POSITION_MAGIC)!=InpMagic) continue;
      p+=PositionGetDouble(POSITION_PROFIT)+PositionGetDouble(POSITION_SWAP);
   }
   return p;
}

double TodayPnL(){ return TodayClosedPnL()+TodayFloatingPnL(); }

bool HasOurPosition()
{
   for(int i=PositionsTotal()-1;i>=0;i--)
   {
      ulong ticket=PositionGetTicket(i); if(!ticket) continue;
      if(PositionGetString(POSITION_SYMBOL)==g_symbol && (ulong)PositionGetInteger(POSITION_MAGIC)==InpMagic) return true;
   }
   return false;
}

// Cash risk from current open positions, estimated using current SL.
double OpenRiskMoney()
{
   double sum=0;
   for(int i=PositionsTotal()-1;i>=0;i--)
   {
      ulong ticket=PositionGetTicket(i); if(!ticket) continue;
      if(PositionGetString(POSITION_SYMBOL)!=g_symbol || (ulong)PositionGetInteger(POSITION_MAGIC)!=InpMagic) continue;
      double sl=PositionGetDouble(POSITION_SL), vol=PositionGetDouble(POSITION_VOLUME), open=PositionGetDouble(POSITION_PRICE_OPEN);
      if(sl<=0 || vol<=0) return DBL_MAX; // unknown protection => veto additional risk
      ENUM_POSITION_TYPE pt=(ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
      ENUM_ORDER_TYPE ot=pt==POSITION_TYPE_BUY?ORDER_TYPE_BUY:ORDER_TYPE_SELL;
      double pnl=0;
      if(!OrderCalcProfit(ot,g_symbol,vol,open,sl,pnl)) return DBL_MAX;
      sum+=MathAbs(pnl);
   }
   return sum;
}

bool DailyLossLimitBreached()
{
   if(g_dayStartEquity<=0 || InpDailyLossLimitPct<=0) return true;
   return TodayPnL()<=-g_dayStartEquity*InpDailyLossLimitPct/100.0;
}

// Requests closure of EA-owned positions after the daily loss threshold is breached.
// This is a risk response, not a guaranteed maximum loss: execution may be rejected or slipped.
void EnforceDailyLossLimit()
{
   if(!DailyLossLimitBreached()) return;
   PrintFormat("DAILY_LOSS_LIMIT_BREACHED pnl=%.2f threshold=%.2f; entries locked; close requested",
               TodayPnL(),-g_dayStartEquity*InpDailyLossLimitPct/100.0);
   for(int i=PositionsTotal()-1;i>=0;i--)
   {
      ulong ticket=PositionGetTicket(i);
      if(ticket==0) continue;
      if(PositionGetString(POSITION_SYMBOL)!=g_symbol ||
         (ulong)PositionGetInteger(POSITION_MAGIC)!=InpMagic) continue;
      bool requested=trade.PositionClose(ticket);
      uint rc=trade.ResultRetcode();
      if(!requested || (rc!=TRADE_RETCODE_DONE && rc!=TRADE_RETCODE_DONE_PARTIAL))
         PrintFormat("EMERGENCY_CLOSE_NOT_CONFIRMED ticket=%I64u requested=%s ret=%u %s; retry on next tick",
                     ticket,requested?"true":"false",rc,trade.ResultRetcodeDescription());
      else
         PrintFormat("EMERGENCY_CLOSE_RESULT ticket=%I64u ret=%u %s",
                     ticket,rc,trade.ResultRetcodeDescription());
   }
}

bool RiskLocked()
{
   if(g_dayStartEquity<=0) return true;
   if(DailyLossLimitBreached()) return true;
   if(HasOurPosition()) return true;
   double pnl=TodayPnL();
   if(pnl>=g_dayStartEquity*InpDailyProfitLockPct/100.0) return true;
   if(g_tradesToday>=InpMaxTradesPerDay || g_lossStreak>=InpMaxConsecutiveLosses) return true;
   if(TimeCurrent()<g_cooldownUntil) return true;
   if(OpenRiskMoney()>=AccountInfoDouble(ACCOUNT_EQUITY)*InpMaxOpenRiskPct/100.0) return true;
   return false;
}

bool SpreadAndShockOK()
{
   MqlTick tick; double atr15=0,atrSlow=0;
   if(!GetTick(tick) || !GetATR(PERIOD_M15,1,atr15) || !GetATR(PERIOD_M15,6,atrSlow)) return false;
   if(tick.ask-tick.bid>atr15*InpMaxSpreadATRRatio) return false;
   if(atr15>atrSlow*InpShockATRRatio) return false;
   return true;
}

// H4/H1 directional agreement is required for the full-size tier.
bool HigherTimeframeDirection(int direction,bool &fullAlignment)
{
   fullAlignment=false;
   double h4fast=0,h4slow=0,h1fast=0,h1slow=0,adx=0,pdi=0,mdi=0;
   if(!GetEMA(PERIOD_H4,InpEMAFast,1,h4fast) || !GetEMA(PERIOD_H4,InpEMASlow,1,h4slow) ||
      !GetEMA(PERIOD_H1,InpEMAFast,1,h1fast) || !GetEMA(PERIOD_H1,InpEMASlow,1,h1slow) ||
      !GetADX(PERIOD_H4,1,adx,pdi,mdi)) return false;
   double c4=iClose(g_symbol,PERIOD_H4,1),c1=iClose(g_symbol,PERIOD_H1,1);
   if(c4<=0 || c1<=0) return false;
   bool h4dir=direction>0?(c4>h4fast && h4fast>h4slow && pdi>mdi):(c4<h4fast && h4fast<h4slow && mdi>pdi);
   bool h1dir=direction>0?(c1>h1fast && h1fast>h1slow):(c1<h1fast && h1fast<h1slow);
   fullAlignment=h4dir && h1dir && adx>=InpTrendADXMin;
   return true;
}

bool M15Confirmation(int direction)
{
   MqlRates r[]; if(!ReadRates(PERIOD_M15,3,r)) return false;
   double range=r[1].high-r[1].low; if(range<=0) return false;
   double body=MathAbs(r[1].close-r[1].open)/range;
   double closeLoc=(r[1].close-r[1].low)/range;
   // Confirm candle must be closed and in breakout direction.
   if(direction>0) return r[1].close>r[1].open && body>=0.50 && closeLoc>=0.65;
   return r[1].close<r[1].open && body>=0.50 && closeLoc<=0.35;
}

bool RetestTouched(int direction,double level)
{
   MqlRates r[]; double atr=0;
   if(!ReadRates(PERIOD_M15,3,r) || !GetATR(PERIOD_M15,1,atr)) return false;
   double tol=atr*InpRetestATRBuffer;
   if(direction>0) return r[1].low<=level+tol && r[1].low>=level-2.0*tol && r[1].close>level;
   return r[1].high>=level-tol && r[1].high<=level+2.0*tol && r[1].close<level;
}

bool GetVolumeForRisk(ENUM_ORDER_TYPE type,double entry,double sl,double requestedLots,double &lots,double &riskMoney)
{
   lots=0; riskMoney=0;
   double equity=AccountInfoDouble(ACCOUNT_EQUITY), budget=equity*InpRiskPerTradePct/100.0;
   double minVol=SymbolInfoDouble(g_symbol,SYMBOL_VOLUME_MIN), maxVol=SymbolInfoDouble(g_symbol,SYMBOL_VOLUME_MAX), step=SymbolInfoDouble(g_symbol,SYMBOL_VOLUME_STEP);
   if(equity<=0 || budget<=0 || minVol<=0 || step<=0 || requestedLots<=0) return false;
   // This strategy has a hard 0.02-lot cap, even if broker permits more.
   requestedLots=MathMin(requestedLots,0.02);
   requestedLots=MathMin(requestedLots,maxVol);
   double oneLotPnl=0;
   if(!OrderCalcProfit(type,g_symbol,1.0,entry,sl,oneLotPnl)) return false;
   double perLotRisk=MathAbs(oneLotPnl);
   if(perLotRisk<=0) return false;
   double riskLots=budget/perLotRisk;
   double allowed=MathMin(requestedLots,riskLots);
   // Round DOWN to broker volume step; never clamp upward to minimum.
   lots=MathFloor((allowed+1e-10)/step)*step;
   lots=NormalizeDouble(lots,8);
   if(lots<minVol || lots<=0) { lots=0; return false; }
   if(lots>0.02+1e-9) { lots=0; return false; }
   double p=0;
   if(!OrderCalcProfit(type,g_symbol,lots,entry,sl,p)) { lots=0; return false; }
   riskMoney=MathAbs(p);
   if(riskMoney>budget+0.01) { lots=0; return false; }
   double margin=0;
   if(!OrderCalcMargin(type,g_symbol,lots,entry,margin)) { lots=0; return false; }
   if(margin>equity*InpMaxMarginAllocationPct/100.0) { lots=0; return false; }
   return true;
}

bool StopsDistanceOK(ENUM_ORDER_TYPE type,double entry,double sl,double tp)
{
   double point=PointSize(); if(point<=0) return false;
   double minDist=MathMax((double)SymbolInfoInteger(g_symbol,SYMBOL_TRADE_STOPS_LEVEL),(double)SymbolInfoInteger(g_symbol,SYMBOL_TRADE_FREEZE_LEVEL))*point;
   if(type==ORDER_TYPE_BUY)
   {
      if(sl<=0 || sl>=entry || entry-sl<minDist) return false;
      if(tp>0 && (tp<=entry || tp-entry<minDist)) return false;
   }
   else
   {
      if(sl<=entry || sl<=0 || sl-entry<minDist) return false;
      if(tp>0 && (tp>=entry || entry-tp<minDist)) return false;
   }
   return true;
}

bool TradeModeAllows(ENUM_ORDER_TYPE type)
{
   long mode=SymbolInfoInteger(g_symbol,SYMBOL_TRADE_MODE);
   if(mode==SYMBOL_TRADE_MODE_DISABLED || mode==SYMBOL_TRADE_MODE_CLOSEONLY) return false;
   if(type==ORDER_TYPE_BUY && mode==SYMBOL_TRADE_MODE_SHORTONLY) return false;
   if(type==ORDER_TYPE_SELL && mode==SYMBOL_TRADE_MODE_LONGONLY) return false;
   long orderMode=SymbolInfoInteger(g_symbol,SYMBOL_ORDER_MODE);
   if((orderMode & SYMBOL_ORDER_MARKET)==0) return false;
   return true;
}

bool SubmitEntry(int direction,bool fullAlignment)
{
   if(!DemoAccountAllowed() || !SpreadAndShockOK() || RiskLocked()) return false;
   ENUM_ORDER_TYPE type=direction>0?ORDER_TYPE_BUY:ORDER_TYPE_SELL;
   if(!TradeModeAllows(type)) { Print("SAFETY_VETO: symbol trade mode/order mode"); return false; }
   MqlTick tick; double atr=0;
   if(!GetTick(tick) || !GetATR(PERIOD_M15,1,atr)) return false;
   double entry=direction>0?tick.ask:tick.bid;
   MqlRates r[]; if(!ReadRates(PERIOD_M15,InpSwingLookbackM15+3,r)) return false;
   double swingLow=DBL_MAX,swingHigh=-DBL_MAX;
   for(int i=1;i<=InpSwingLookbackM15;i++){ swingLow=MathMin(swingLow,r[i].low); swingHigh=MathMax(swingHigh,r[i].high); }
   double sl=direction>0?PriceDown(MathMin(swingLow,entry-atr*1.5)-atr*InpStopATRBuffer):PriceUp(MathMax(swingHigh,entry+atr*1.5)+atr*InpStopATRBuffer);
   double riskDistance=MathAbs(entry-sl); if(riskDistance<=0) return false;
   double tp=0;
   if(InpExitVariant==VARIANT_A_FIXED_2R_TRAIL)
      tp=direction>0?PriceUp(entry+riskDistance*InpFixedTargetR):PriceDown(entry-riskDistance*InpFixedTargetR);
   else tp=0; // Variant B intentionally has NO fixed take-profit.
   if(!StopsDistanceOK(type,entry,sl,tp)) { Print("SAFETY_VETO: invalid stop/target distance"); return false; }
   double requested=fullAlignment?InpFullTierLots:InpPartialTierLots;
   double lots=0,riskMoney=0;
   if(!GetVolumeForRisk(type,entry,sl,requested,lots,riskMoney))
   {
      PrintFormat("SAFETY_VETO: requested lots %.3f exceed risk/broker limits; no upward min-lot clamp",requested);
      return false;
   }
   trade.SetExpertMagicNumber(InpMagic); trade.SetDeviationInPoints(InpDeviationPoints); trade.SetTypeFillingBySymbol(g_symbol);
   MqlTradeRequest req; MqlTradeCheckResult check; ZeroMemory(req); ZeroMemory(check);
   req.action=TRADE_ACTION_DEAL; req.symbol=g_symbol; req.magic=InpMagic; req.volume=lots; req.type=type;
   req.price=entry; req.sl=sl; req.tp=tp; req.deviation=InpDeviationPoints;
   // CTrade is configured with SetTypeFillingBySymbol below; choose a valid request mode for preflight.
   long fillFlags=SymbolInfoInteger(g_symbol,SYMBOL_FILLING_MODE);
   if((fillFlags & SYMBOL_FILLING_FOK)!=0) req.type_filling=ORDER_FILLING_FOK;
   else if((fillFlags & SYMBOL_FILLING_IOC)!=0) req.type_filling=ORDER_FILLING_IOC;
   else req.type_filling=ORDER_FILLING_RETURN;
   req.type_time=ORDER_TIME_GTC; req.comment=InpExitVariant==VARIANT_A_FIXED_2R_TRAIL?"V2_A":"V2_B";
   if(!OrderCheck(req,check)) { PrintFormat("ORDERCHECK_FAIL err=%d ret=%u comment=%s",GetLastError(),check.retcode,check.comment); return false; }
   if(check.retcode!=TRADE_RETCODE_DONE && check.retcode!=TRADE_RETCODE_PLACED)
   { PrintFormat("ORDERCHECK_VETO ret=%u comment=%s",check.retcode,check.comment); return false; }
   bool sent=direction>0?trade.Buy(lots,g_symbol,0,sl,tp,req.comment):trade.Sell(lots,g_symbol,0,sl,tp,req.comment);
   uint rc=trade.ResultRetcode();
   PrintFormat("ENTRY_RESULT sent=%s ret=%u desc=%s lots=%.3f risk=%.2f sl=%.*f tp=%.*f tier=%s",
               sent?"true":"false",rc,trade.ResultRetcodeDescription(),lots,riskMoney,DigitsCount(),sl,DigitsCount(),tp,fullAlignment?"FULL":"PARTIAL");
   if(!sent || (rc!=TRADE_RETCODE_DONE && rc!=TRADE_RETCODE_DONE_PARTIAL && rc!=TRADE_RETCODE_PLACED)) return false;
   // Persist initial R from the actual filled position price and its initial SL, not the requested quote.
   bool riskSaved=false;
   for(int pi=PositionsTotal()-1;pi>=0;pi--)
   {
      ulong positionTicket=PositionGetTicket(pi);
      if(positionTicket==0) continue;
      if(PositionGetString(POSITION_SYMBOL)!=g_symbol ||
         (ulong)PositionGetInteger(POSITION_MAGIC)!=InpMagic) continue;
      long posId=PositionGetInteger(POSITION_IDENTIFIER);
      double filledOpen=PositionGetDouble(POSITION_PRICE_OPEN);
      double filledSL=PositionGetDouble(POSITION_SL);
      if(posId>0 && filledOpen>0 && filledSL>0)
      {
         string riskKey=StateKey(StringFormat("R_%I64d",posId));
         if(GlobalVariableSet(riskKey,MathAbs(filledOpen-filledSL))!=0)
         {
            GlobalVariablesFlush();
            riskSaved=true;
         }
      }
      break;
   }
   if(!riskSaved)
      Print("CRITICAL_MANAGEMENT_STATE: accepted entry but initial R could not be persisted; management will invoke fail-safe if position is found.");
   g_tradesToday++; g_cooldownUntil=TimeCurrent()+InpCooldownMinutes*60; g_setup=SETUP_NONE; SaveState();
   return true;
}

void DetectM30Breakout()
{
   MqlRates m30[];
   if(!ReadRates(PERIOD_M30,InpM30BreakoutLookback+3,m30))
   {
      PrintFormat("DIAG_M30 history_unavailable lookback=%d",InpM30BreakoutLookback+3);
      return;
   }
   double atr=0;
   if(!GetATR(PERIOD_M30,1,atr))
   {
      Print("DIAG_M30 ATR_unavailable");
      return;
   }
   double priorHigh=-DBL_MAX,priorLow=DBL_MAX;
   for(int i=2;i<InpM30BreakoutLookback+2;i++){ priorHigh=MathMax(priorHigh,m30[i].high); priorLow=MathMin(priorLow,m30[i].low); }
   double buffer=atr*InpBreakoutATRBuffer;
   bool full=false;
   if(InpAllowBuy && m30[1].close>priorHigh+buffer)
   {
      if(!HigherTimeframeDirection(1,full)) { Print("Snapshot unavailable: no setup"); return; }
      g_setup=SETUP_WAIT_RETEST_BUY; g_setupLevel=priorHigh; g_setupBarTime=m30[1].time; g_setupBarsElapsed=0;
      PrintFormat("SETUP_BUY breakout close=%.*f level=%.*f fullHTF=%s",DigitsCount(),m30[1].close,DigitsCount(),priorHigh,full?"yes":"no");
   }
   else if(InpAllowSell && m30[1].close<priorLow-buffer)
   {
      if(!HigherTimeframeDirection(-1,full)) { Print("Snapshot unavailable: no setup"); return; }
      g_setup=SETUP_WAIT_RETEST_SELL; g_setupLevel=priorLow; g_setupBarTime=m30[1].time; g_setupBarsElapsed=0;
      PrintFormat("SETUP_SELL breakout close=%.*f level=%.*f fullHTF=%s",DigitsCount(),m30[1].close,DigitsCount(),priorLow,full?"yes":"no");
   }
   else
   {
      PrintFormat("DIAG_M30 no_breakout close=%.*f priorHigh=%.*f priorLow=%.*f atr=%.*f buffer=%.*f",
         DigitsCount(),m30[1].close,DigitsCount(),priorHigh,DigitsCount(),priorLow,
         DigitsCount(),atr,DigitsCount(),buffer);
   }
}

void ProcessM15Close()
{
   if(g_setup==SETUP_NONE)
   {
      Print("DIAG_M15 candle_processed setup=NONE; waiting_for_M30_breakout");
      return;
   }
   g_setupBarsElapsed++;
   if(g_setupBarsElapsed>InpSetupExpiryM15Bars){ Print("SETUP_EXPIRED"); g_setup=SETUP_NONE; return; }
   int dir=(g_setup==SETUP_WAIT_RETEST_BUY || g_setup==SETUP_WAIT_CONFIRM_BUY)?1:-1;
   MqlRates sequenceRates[];
   if(!ReadRates(PERIOD_M15,2,sequenceRates)) { g_setup=SETUP_NONE; return; }
   datetime breakoutCloseTime=g_setupBarTime+PeriodSeconds(PERIOD_M30);
   // Do not treat an M15 candle that closed at/before the M30 breakout close as its retest.
   if(sequenceRates[1].time+PeriodSeconds(PERIOD_M15)<=breakoutCloseTime) return;
   if(g_setup==SETUP_WAIT_RETEST_BUY || g_setup==SETUP_WAIT_RETEST_SELL)
   {
      if(RetestTouched(dir,g_setupLevel))
      {
         g_setup=dir>0?SETUP_WAIT_CONFIRM_BUY:SETUP_WAIT_CONFIRM_SELL;
         Print("RETEST_CONFIRMED: wait for a subsequent closed M15 confirmation candle");
      }
      else
      {
         MqlRates r[]; if(!ReadRates(PERIOD_M15,2,r)) { g_setup=SETUP_NONE; return; }
         if((dir>0 && r[1].close<g_setupLevel-2.0*PointSize()) || (dir<0 && r[1].close>g_setupLevel+2.0*PointSize()))
         { Print("SETUP_INVALIDATED"); g_setup=SETUP_NONE; }
      }
      return;
   }
   if(!M15Confirmation(dir)) return;
   bool full=false;
   if(!HigherTimeframeDirection(dir,full)) { Print("Snapshot unavailable at confirmation"); g_setup=SETUP_NONE; return; }
   SubmitEntry(dir,full);
}

void ManagePositions()
{
   MqlTick tick; if(!GetTick(tick)) return;
   for(int i=PositionsTotal()-1;i>=0;i--)
   {
      ulong ticket=PositionGetTicket(i); if(!ticket) continue;
      if(PositionGetString(POSITION_SYMBOL)!=g_symbol || (ulong)PositionGetInteger(POSITION_MAGIC)!=InpMagic) continue;
      ENUM_POSITION_TYPE pt=(ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
      double open=PositionGetDouble(POSITION_PRICE_OPEN),sl=PositionGetDouble(POSITION_SL),tp=PositionGetDouble(POSITION_TP);
      if(sl<=0)
      {
         PrintFormat("CRITICAL_SAFETY_ALERT: position ticket=%I64u has no stop loss; requesting emergency close",ticket);
         bool closeRequested=trade.PositionClose(ticket);
         uint closeRetcode=trade.ResultRetcode();
         if(!closeRequested || (closeRetcode!=TRADE_RETCODE_DONE && closeRetcode!=TRADE_RETCODE_DONE_PARTIAL))
            PrintFormat("UNPROTECTED_POSITION_CLOSE_NOT_CONFIRMED ticket=%I64u requested=%s ret=%u %s",
                        ticket,closeRequested?"true":"false",closeRetcode,trade.ResultRetcodeDescription());
         continue;
      }
      double current=pt==POSITION_TYPE_BUY?tick.bid:tick.ask;
      long posId=PositionGetInteger(POSITION_IDENTIFIER);
      string riskKey=StateKey(StringFormat("R_%I64d",posId));
      double initialRisk=GlobalVariableCheck(riskKey)?GlobalVariableGet(riskKey):0.0;
      if(initialRisk<=0)
      {
         // Without original R, BE/trailing cannot be computed reliably. Fail safe rather than leave
         // the position unmanaged; closure may still be rejected and is never guaranteed.
         PrintFormat("CRITICAL_MANAGEMENT_STATE: original R missing for position %I64d; requesting close",posId);
         bool closeRequested=trade.PositionClose(ticket);
         uint closeRetcode=trade.ResultRetcode();
         if(!closeRequested || (closeRetcode!=TRADE_RETCODE_DONE && closeRetcode!=TRADE_RETCODE_DONE_PARTIAL))
            PrintFormat("MISSING_R_CLOSE_NOT_CONFIRMED ticket=%I64u requested=%s ret=%u %s",
                        ticket,closeRequested?"true":"false",closeRetcode,trade.ResultRetcodeDescription());
         continue;
      }
      double r=pt==POSITION_TYPE_BUY?(current-open)/initialRisk:(open-current)/initialRisk;
      double atr=0; if(!GetATR(PERIOD_M15,1,atr)) continue;
      double newSL=sl;
      if(r>=InpBreakEvenAtR)
      {
         double buffer=InpBreakEvenCostBufferPoints*PointSize();
         double be=pt==POSITION_TYPE_BUY?PriceUp(open+buffer):PriceDown(open-buffer);
         if(pt==POSITION_TYPE_BUY && be>newSL && be<current) newSL=be;
         if(pt==POSITION_TYPE_SELL && be<newSL && be>current) newSL=be;
      }
      if(r>=InpTrailStartR)
      {
         double candidate=pt==POSITION_TYPE_BUY?PriceDown(current-atr*InpTrailATRMultiplier):PriceUp(current+atr*InpTrailATRMultiplier);
         if(pt==POSITION_TYPE_BUY && candidate>newSL && candidate<current) newSL=candidate;
         if(pt==POSITION_TYPE_SELL && candidate<newSL && candidate>current) newSL=candidate;
      }
      bool tighter=(pt==POSITION_TYPE_BUY?newSL>sl+TickSize()*0.5:newSL<sl-TickSize()*0.5);
      if(tighter)
      {
         bool modifyRequested=trade.PositionModify(ticket,newSL,tp);
         uint modifyRetcode=trade.ResultRetcode();
         if(!modifyRequested || (modifyRetcode!=TRADE_RETCODE_DONE && modifyRetcode!=TRADE_RETCODE_NO_CHANGES))
            PrintFormat("TRAIL_MODIFY_NOT_CONFIRMED ticket=%I64u requested=%s ret=%u %s",
                        ticket,modifyRequested?"true":"false",modifyRetcode,trade.ResultRetcodeDescription());
         else
            PrintFormat("STOP_TIGHTEN_CONFIRMED ticket=%I64u old=%.*f new=%.*f R=%.2f ret=%u",
                        ticket,DigitsCount(),sl,DigitsCount(),newSL,r,modifyRetcode);
      }
   }
}

void Dashboard()
{
   string exitName=InpExitVariant==VARIANT_A_FIXED_2R_TRAIL?"A: 2R+trail":"B: trail-only";
   Comment("XAUUSD EA V2 - DEMO ONLY\n",g_symbol," | ",exitName,
           "\nDay P/L: ",DoubleToString(TodayPnL(),2)," | Trades: ",g_tradesToday,"/",InpMaxTradesPerDay,
           " | Loss streak: ",g_lossStreak,"/",InpMaxConsecutiveLosses,
           "\nDay start equity: ",DoubleToString(g_dayStartEquity,2),
           " | Open risk: ",DoubleToString(OpenRiskMoney(),2),
           "\nSetup state: ",(int)g_setup," | Setup level: ",DoubleToString(g_setupLevel,DigitsCount()),
           "\nState is diagnostic only; compile and verify before use.");
}

int OnInit()
{
   g_symbol=InpTradeSymbol==""?_Symbol:InpTradeSymbol;
   if(!SymbolSelect(g_symbol,true)) return INIT_FAILED;
   if(InpRiskPerTradePct<=0 || InpRiskPerTradePct>1.0 || InpDailyLossLimitPct<=0 || InpDailyLossLimitPct>5.0 ||
      InpPartialTierLots<=0 || InpFullTierLots<=0 || InpPartialTierLots>0.02 || InpFullTierLots>0.02 ||
      InpSetupExpiryM15Bars<2 || InpFixedTargetR<=0 || InpMaxOpenRiskPct<=0) return INIT_PARAMETERS_INCORRECT;
   if(!DemoAccountAllowed()) return INIT_FAILED;
   trade.SetExpertMagicNumber(InpMagic); trade.SetDeviationInPoints(InpDeviationPoints); trade.SetTypeFillingBySymbol(g_symbol);
   LoadOrResetDay();
   EventSetTimer(30);
   // Force indicator/history warm-up before any entry; first decisions are fail-closed.
   MqlRates a[],b[],c[],d[];
   if(!ReadRates(PERIOD_H4,InpEMASlow+10,a) || !ReadRates(PERIOD_H1,InpEMASlow+10,b) ||
      !ReadRates(PERIOD_M30,InpM30BreakoutLookback+5,c) || !ReadRates(PERIOD_M15,InpSwingLookbackM15+5,d))
      Print("INIT_WARNING: history not fully ready; entries remain fail-closed until data becomes available");
   g_lastM15Open=iTime(g_symbol,PERIOD_M15,0); g_lastM30Open=iTime(g_symbol,PERIOD_M30,0);
   PrintFormat("XAUUSD_EA_V2 initialized symbol=%s variant=%d demoOnly=%s tickSize=%g volumeMin=%g volumeStep=%g",
      g_symbol,(int)InpExitVariant,InpDemoOnly?"true":"false",TickSize(),SymbolInfoDouble(g_symbol,SYMBOL_VOLUME_MIN),SymbolInfoDouble(g_symbol,SYMBOL_VOLUME_STEP));
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason){ EventKillTimer(); SaveState(); Comment(""); }

void OnTick()
{
   if(!DemoAccountAllowed()) return;
   LoadOrResetDay();
   ManagePositions();
   EnforceDailyLossLimit();
   bool newM30=IsNewBar(PERIOD_M30,g_lastM30Open);
   bool newM15=IsNewBar(PERIOD_M15,g_lastM15Open);
   if(newM30)
   {
      PrintFormat("DIAG_BAR timeframe=M30 bar_open=%s",TimeToString(g_lastM30Open,TIME_DATE|TIME_MINUTES));
      DetectM30Breakout();
   }
   if(newM15)
   {
      PrintFormat("DIAG_BAR timeframe=M15 bar_open=%s setup_state=%d",TimeToString(g_lastM15Open,TIME_DATE|TIME_MINUTES),(int)g_setup);
      ProcessM15Close();
   }
   Dashboard();
}

void OnTimer()
{
   // Periodic reconciliation hook; keep callbacks lightweight.
   LoadOrResetDay(); SaveState();
}

void OnTradeTransaction(const MqlTradeTransaction &trans,const MqlTradeRequest &request,const MqlTradeResult &result)
{
   // Keep callback small; periodic history reconciliation remains authoritative.
   if(trans.type!=TRADE_TRANSACTION_DEAL_ADD || trans.deal==0) return;
   if(!HistoryDealSelect(trans.deal)) return;
   if(HistoryDealGetString(trans.deal,DEAL_SYMBOL)!=g_symbol || (ulong)HistoryDealGetInteger(trans.deal,DEAL_MAGIC)!=InpMagic) return;
   long entry=HistoryDealGetInteger(trans.deal,DEAL_ENTRY);
   if(entry==DEAL_ENTRY_OUT || entry==DEAL_ENTRY_OUT_BY || entry==DEAL_ENTRY_INOUT)
   {
      // Provisional deal-level signal only; final lifecycle/streak reconciliation must be verified.
      double p=HistoryDealGetDouble(trans.deal,DEAL_PROFIT)+HistoryDealGetDouble(trans.deal,DEAL_SWAP)+HistoryDealGetDouble(trans.deal,DEAL_COMMISSION)+HistoryDealGetDouble(trans.deal,DEAL_FEE);
      if(p<0) g_lossStreak++; else if(p>0) g_lossStreak=0;
      SaveState();
   }
}
