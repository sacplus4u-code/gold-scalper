#property strict
#property version "4.00"
#include <Trade/Trade.mqh>
input double StartLot      = 0.01;
input double Multiplier    = 1.5;   // lot x this after a loss (1.0 = off)
input int    MaxSteps      = 3;     // then go back to StartLot
input double SL_ATR        = 1.5;   // stop loss in M5 ATRs
input double RR            = 1.3;   // take profit = RR x stop
input double BreakEvenR    = 0.8;   // move stop to entry at this x risk
input double MinADX        = 20;    // skip flat markets
input double MaxSpreadPct  = 15;    // max spread as % of stop distance
input int    StartHour     = 9;     // broker server time
input int    EndHour       = 20;
input int    MaxTradesDay  = 10;
input double DailyLossPct  = 3.0;   // stop for the day after this closed loss
input int    CooldownBars  = 3;     // M5 bars to wait after a loss
input long   Magic         = 55004;

CTrade trade;
int hE20,hE50,hE200,hADX,hATR;

double NormLot(int streak, double step, double mn, double mx)
{
   double l=MathRound(StartLot*MathPow(Multiplier,streak)/step+0.000001)*step;
   return NormalizeDouble(MathMax(mn,MathMin(mx,l)),2);
}

int OnInit()
{
   trade.SetExpertMagicNumber(Magic);
   trade.SetTypeFillingBySymbol(_Symbol);
   hE20 =iMA(_Symbol,PERIOD_M5,20,0,MODE_EMA,PRICE_CLOSE);
   hE50 =iMA(_Symbol,PERIOD_M15,50,0,MODE_EMA,PRICE_CLOSE);
   hE200=iMA(_Symbol,PERIOD_M15,200,0,MODE_EMA,PRICE_CLOSE);
   hADX =iADX(_Symbol,PERIOD_M5,14);
   hATR =iATR(_Symbol,PERIOD_M5,14);
   if(hE20==INVALID_HANDLE||hE50==INVALID_HANDLE||hE200==INVALID_HANDLE||
      hADX==INVALID_HANDLE||hATR==INVALID_HANDLE) return INIT_FAILED;
   return INIT_SUCCEEDED;
}
void OnDeinit(const int reason) { Comment(""); }

double Val(int h){ double b[1]; return CopyBuffer(h,0,1,1,b)==1 ? b[0] : 0; }

bool ManageOpen()
{
   bool found=false;
   for(int i=PositionsTotal()-1;i>=0;i--)
   {
      ulong t=PositionGetTicket(i);
      if(t==0 || PositionGetString(POSITION_SYMBOL)!=_Symbol || PositionGetInteger(POSITION_MAGIC)!=Magic) continue;
      found=true;
      double open=PositionGetDouble(POSITION_PRICE_OPEN), sl=PositionGetDouble(POSITION_SL);
      double tp=PositionGetDouble(POSITION_TP), risk=MathAbs(tp-open)/RR;
      bool isBuy=PositionGetInteger(POSITION_TYPE)==POSITION_TYPE_BUY;
      double px=SymbolInfoDouble(_Symbol,isBuy?SYMBOL_BID:SYMBOL_ASK);
      double be=NormalizeDouble(isBuy?open+0.1*risk:open-0.1*risk,_Digits);
      if(isBuy  && px-open>=BreakEvenR*risk && sl<open) trade.PositionModify(t,be,tp);
      if(!isBuy && open-px>=BreakEvenR*risk && sl>open) trade.PositionModify(t,be,tp);
   }
   return found;
}

void OnTick()
{
   if(ManageOpen()) return;
   static datetime bar=0;
   datetime now=iTime(_Symbol,PERIOD_M5,0);
   if(now==bar) return;
   bar=now;

   // history: losing streak, today's result
   datetime day=iTime(_Symbol,PERIOD_D1,0), lastLoss=0;
   int streak=0, trades=0; double today=0; bool counting=true;
   if(!HistorySelect(0,TimeCurrent())) return;
   for(int i=HistoryDealsTotal()-1;i>=0;i--)
   {
      ulong d=HistoryDealGetTicket(i);
      if(HistoryDealGetString(d,DEAL_SYMBOL)!=_Symbol || HistoryDealGetInteger(d,DEAL_MAGIC)!=Magic) continue;
      if(HistoryDealGetInteger(d,DEAL_ENTRY)!=DEAL_ENTRY_OUT) continue;
      datetime t=(datetime)HistoryDealGetInteger(d,DEAL_TIME);
      double p=HistoryDealGetDouble(d,DEAL_PROFIT)+HistoryDealGetDouble(d,DEAL_SWAP)+HistoryDealGetDouble(d,DEAL_COMMISSION);
      if(t>=day){ today+=p; trades++; }
      if(counting && p<0){ streak++; if(lastLoss==0) lastLoss=t; }
      else counting=false;
      if(!counting && t<day) break;
   }
   int step=streak%(MaxSteps+1);
   Comment("aggressive4\nToday: ",DoubleToString(today,2),"  Trades: ",trades,"  Loss streak: ",streak);

   MqlDateTime tm; TimeToStruct(TimeCurrent(),tm);
   if(tm.hour<StartHour || tm.hour>=EndHour) return;
   if(trades>=MaxTradesDay || -today>=AccountInfoDouble(ACCOUNT_BALANCE)*DailyLossPct/100) return;
   if(lastLoss>0 && TimeCurrent()-lastLoss<CooldownBars*300) return;

   double e20=Val(hE20), e50=Val(hE50), e200=Val(hE200), adx=Val(hADX), atr=Val(hATR);
   if(e200<=0 || atr<=0 || adx<MinADX) return;
   double o1=iOpen(_Symbol,PERIOD_M5,1), c1=iClose(_Symbol,PERIOD_M5,1);
   double h1=iHigh(_Symbol,PERIOD_M5,1), l1=iLow(_Symbol,PERIOD_M5,1);
   double c15=iClose(_Symbol,PERIOD_M15,1);
   bool up   = e50>e200 && c15>e50;
   bool down = e50<e200 && c15<e50;
   bool buy  = up   && l1<=e20 && c1>e20 && c1>o1;
   bool sell = down && h1>=e20 && c1<e20 && c1<o1;

   double ask=SymbolInfoDouble(_Symbol,SYMBOL_ASK), bid=SymbolInfoDouble(_Symbol,SYMBOL_BID);
   double sd=atr*SL_ATR;
   if(ask-bid>sd*MaxSpreadPct/100) return;
   double lot=NormLot(step,SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_STEP),
      SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_MIN),SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_MAX));
   if(buy)  trade.Buy(lot,_Symbol,ask,NormalizeDouble(ask-sd,_Digits),NormalizeDouble(ask+sd*RR,_Digits),"aggressive4");
   if(sell) trade.Sell(lot,_Symbol,bid,NormalizeDouble(bid+sd,_Digits),NormalizeDouble(bid-sd*RR,_Digits),"aggressive4");
}
