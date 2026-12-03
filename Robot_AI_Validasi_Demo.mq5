//+------------------------------------------------------------------+
//| Robot AI Demo MT5 - experimental online logistic model           |
//| No external services, DLLs, pretrained model or profit guarantee. |
//+------------------------------------------------------------------+
#property strict
#property version "3.00"
#property description "Demo-only ML with chronological signal validation and floating-profit exits."
#include <Trade/Trade.mqh>

input ENUM_TIMEFRAMES SignalTimeframe = PERIOD_M1;
input int ATRPeriod = 14;
input double StopATR = 2.0;
input double RewardRisk = 1.5;
input double RiskPercent = 0.5;
input int MaxPositions = 2; // Set to 2; includes all positions on this symbol.
input double TargetFloatingIDR = 5000; // Per position, price P/L plus swap, excluding commission.
input double EstimatedCostsIDR = 0; // Optional estimate; actual commission/slippage can differ.
input int CooldownSeconds = 5; // Minimum delay between attempts, based on tick/server time.
input int MaxPairsPerSession = 20; // First-order requests, resets if EA is restarted.
input int TrainingBars = 200;
input int ValidationBars = 60; // Newer closed candles held out from model training.
input int MinValidationSignals = 8;
input double MinDirectionAccuracy = 0.55; // Not a trading win rate or profit guarantee.
input double MinProbability = 0.55; // An uncalibrated model score, not verified confidence.
input double MaxSpreadATR = 0.20;
input ulong MagicNumber = 26031203; // Different from the earlier demo EA.
input int DeviationPoints = 20;

CTrade trade;
int atrHandle = INVALID_HANDLE;
datetime lastBar = 0;
datetime lastAction = 0;
datetime lastCloseAttempt = 0;
int pairsAttempted = 0;
double modelScore = 0.5;
double modelATR = 0.0;
double directionAccuracy = 0.0;
int validationSignals = 0;
bool modelReady = false;

int OnInit()
{
   if(ATRPeriod < 2 || TrainingBars < 50 || TrainingBars > 500 ||
      ValidationBars < 20 || ValidationBars > 200 || MinValidationSignals < 1 ||
      MinValidationSignals > ValidationBars || MinDirectionAccuracy < 0.5 || MinDirectionAccuracy > 1.0 ||
      StopATR <= 0 || RewardRisk <= 0 || RiskPercent <= 0 || RiskPercent > 1 ||
      MaxSpreadATR <= 0 || DeviationPoints < 0 || MaxPositions != 2 ||
      TargetFloatingIDR <= 0 || EstimatedCostsIDR < 0 || CooldownSeconds < 5 || MaxPairsPerSession < 1 || MaxPairsPerSession > 100 ||
      MinProbability <= 0.5 || MinProbability >= 1.0)
   {
      Print("Invalid input parameters. Check risk, model, cooldown and position limits.");
      return INIT_PARAMETERS_INCORRECT;
   }
   atrHandle = iATR(_Symbol, SignalTimeframe, ATRPeriod);
   if(atrHandle == INVALID_HANDLE)
   {
      Print("Indicator initialization failed: ", GetLastError());
      return INIT_FAILED;
   }
   trade.SetExpertMagicNumber(MagicNumber);
   trade.SetDeviationInPoints((ulong)DeviationPoints);
   trade.SetTypeFillingBySymbol(_Symbol);
   // Do not trade immediately after startup on an old signal.
   lastBar = iTime(_Symbol, SignalTimeframe, 0);
   Print("Experimental ML demo started for ", _Symbol, ". No live trading permitted.");
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   if(atrHandle != INVALID_HANDLE) IndicatorRelease(atrHandle);
   Comment("");
}

int PositionsOnSymbol()
{
   int count = 0;
   for(int i = PositionsTotal()-1; i >= 0; --i)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket != 0 && PositionGetString(POSITION_SYMBOL) == _Symbol) count++;
   }
   return count;
}

bool ReadValue(int handle, int shift, double &value)
{
   double buffer[1];
   if(CopyBuffer(handle, 0, shift, 1, buffer) != 1) return false;
   value = buffer[0];
   return MathIsValidNumber(value) && value != EMPTY_VALUE;
}

double DownToTick(double price, double tickSize)
{
   return NormalizeDouble(MathFloor(price / tickSize + 1e-9) * tickSize, _Digits);
}
double UpToTick(double price, double tickSize)
{
   return NormalizeDouble(MathCeil(price / tickSize - 1e-9) * tickSize, _Digits);
}

double Bound(double x, double lo, double hi)
{
   return MathMax(lo,MathMin(hi,x));
}

void Features(const MqlRates &r[], int i, double atr, double &v[])
{
   v[0] = 1.0;
   v[1] = Bound((r[i].close-r[i+1].close)/atr,-4.0,4.0);
   v[2] = Bound((r[i].close-r[i+3].close)/atr,-4.0,4.0);
   v[3] = Bound((r[i].close-r[i].open)/atr,-4.0,4.0);
   v[4] = Bound((r[i].high-r[i].low)/atr,0.0,4.0);
}

double Logistic(const double &w[], const double &v[])
{
   double z=0;
   for(int j=0;j<5;j++) z+=w[j]*v[j];
   z=Bound(z,-15.0,15.0);
   return 1.0/(1.0+MathExp(-z));
}

// Chronological holdout: series indices increase into the past. Training uses
// older bars; validation uses newer, fully closed bars excluded from training.
// Each feature is normalized using the ATR available on its own candle. The
// held-out metric is next-candle direction, not actual trades or profit.
bool TrainAndScore(double &score, double &atr)
{
   directionAccuracy=0.0;
   validationSignals=0;
   MqlRates r[];
   double atrs[];
   ArraySetAsSeries(r,true);
   ArraySetAsSeries(atrs,true);
   int wanted=TrainingBars+ValidationBars+5;
   if(BarsCalculated(atrHandle)<wanted ||
      CopyRates(_Symbol,SignalTimeframe,0,wanted,r)!=wanted ||
      CopyBuffer(atrHandle,0,0,wanted,atrs)!=wanted)
   { Print("History/ATR not ready; model skipped."); return false; }
   atr=atrs[1];
   if(!MathIsValidNumber(atr) || atr<=0 || atr==EMPTY_VALUE)
   { Print("Current ATR not ready; model skipped."); return false; }
   double weights[5]={0,0,0,0,0};
   double x[5];
   // Samples i=ValidationBars+2..ValidationBars+TrainingBars+1 use
   // candle i-1 as the label; i=2..ValidationBars+1 are held out.
   for(int epoch=0;epoch<60;epoch++)
   {
      double grad[5]={0,0,0,0,0};
      int n=0;
      for(int i=ValidationBars+2;i<ValidationBars+TrainingBars+2;i++)
      {
         if(!MathIsValidNumber(atrs[i]) || atrs[i]<=0 || atrs[i]==EMPTY_VALUE || r[i-1].close==r[i].close) continue;
         Features(r,i,atrs[i],x);
         double y=(r[i-1].close>r[i].close) ? 1.0 : 0.0;
         double err=Logistic(weights,x)-y;
         for(int j=0;j<5;j++) grad[j]+=err*x[j];
         n++;
      }
      if(n<50) { Print("Too few valid training samples."); return false; }
      for(int j=0;j<5;j++) weights[j]-=0.08*(grad[j]/n+(j==0 ? 0.0 : 0.01*weights[j]));
   }
   int hits=0;
   for(int i=2;i<ValidationBars+2;i++)
   {
      if(!MathIsValidNumber(atrs[i]) || atrs[i]<=0 || atrs[i]==EMPTY_VALUE || r[i-1].close==r[i].close) continue;
      Features(r,i,atrs[i],x);
      double p=Logistic(weights,x);
      bool up=(p>=MinProbability);
      bool down=(p<=1.0-MinProbability);
      if(!up && !down) continue;
      validationSignals++;
      if((up && r[i-1].close>r[i].close) || (down && r[i-1].close<r[i].close)) hits++;
   }
   if(validationSignals>0) directionAccuracy=(double)hits/(double)validationSignals;
   if(validationSignals<MinValidationSignals || directionAccuracy<MinDirectionAccuracy)
   {
      Print("Model gate: signal samples=",validationSignals,", direction accuracy=",directionAccuracy,
            ". Entry disabled; this is not a trade win rate.");
      return false;
   }
   Features(r,1,atr,x);
   score=Logistic(weights,x);
   return MathIsValidNumber(score);
}

// Close only positions belonging to this EA. This threshold excludes commission,
// and a close request can fill below the displayed profit or be rejected.
bool CloseTargetPositions()
{
   bool attempted=false;
   for(int i=PositionsTotal()-1;i>=0;--i)
   {
      ulong ticket=PositionGetTicket(i);
      if(ticket==0 || PositionGetString(POSITION_SYMBOL)!=_Symbol ||
         (ulong)PositionGetInteger(POSITION_MAGIC)!=MagicNumber) continue;
      double floating=PositionGetDouble(POSITION_PROFIT)+PositionGetDouble(POSITION_SWAP);
      if(floating<TargetFloatingIDR+EstimatedCostsIDR) continue;
      attempted=true;
      bool sent=trade.PositionClose(ticket,(ulong)DeviationPoints);
      uint code=trade.ResultRetcode();
      Print("Close target requested: ticket=",ticket,", floating price P/L + swap=",floating,
            " IDR; retcode=",code," ",trade.ResultRetcodeDescription(),
            ". Verify actual fill and fees in History.");
      if(!sent || (code!=TRADE_RETCODE_DONE && code!=TRADE_RETCODE_DONE_PARTIAL))
         Print("Close not confirmed; position may remain open.");
   }
   return attempted;
}

void OnTick()
{
   if(!MQLInfoInteger(MQL_TESTER) && AccountInfoInteger(ACCOUNT_TRADE_MODE)!=ACCOUNT_TRADE_MODE_DEMO)
   { Comment("DEMO ONLY: use demo account."); return; }
   if(AccountInfoString(ACCOUNT_CURRENCY)!="IDR")
   { Comment("DEMO ONLY: account currency must be IDR; floating target is in IDR."); return; }
   if(AccountInfoInteger(ACCOUNT_MARGIN_MODE)!=ACCOUNT_MARGIN_MODE_RETAIL_HEDGING)
   { Comment("Two separate positions require a hedging account."); return; }
   Comment("AI demo M1 | ",_Symbol," | score buy=",DoubleToString(modelScore,3),
           "\nClose threshold floating + swap: ",DoubleToString(TargetFloatingIDR+EstimatedCostsIDR,0)," IDR / posisi (actual costs may differ)",
           "\nDirection gate: ",DoubleToString(directionAccuracy*100.0,1),"% / ",validationSignals," signals (not trade win rate)",
           "\nPairs attempted session: ",pairsAttempted,"/",MaxPairsPerSession,
           " | Demo only. No guarantee.");
   if(!TerminalInfoInteger(TERMINAL_CONNECTED) && !MQLInfoInteger(MQL_TESTER)) return;
   if(!MQLInfoInteger(MQL_TRADE_ALLOWED) || !TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) ||
      !AccountInfoInteger(ACCOUNT_TRADE_ALLOWED) || !AccountInfoInteger(ACCOUNT_TRADE_EXPERT))
   { return; }
   // Target exits have priority even when model/signal checks fail.
   if(lastCloseAttempt==0 || TimeCurrent()-lastCloseAttempt>=CooldownSeconds)
   {
      if(CloseTargetPositions()) { lastCloseAttempt=TimeCurrent(); lastAction=TimeCurrent(); return; }
   }

   datetime bar=iTime(_Symbol,SignalTimeframe,0);
   if(bar<=0) return;
   if(bar!=lastBar)
   {
      lastBar=bar;
      modelReady=TrainAndScore(modelScore,modelATR);
      if(modelReady) Print("ML score buy=",modelScore,"; ATR=",modelATR,"; held-out direction hits=",directionAccuracy," from ",validationSignals," signals; score is not calibrated.");
   }
   if(!modelReady || (lastAction!=0 && TimeCurrent()-lastAction<CooldownSeconds)) return;
   if(pairsAttempted>=MaxPairsPerSession || PositionsOnSymbol()!=0) return;
   bool buy=modelScore>=MinProbability;
   bool sell=modelScore<=1.0-MinProbability;
   if(!buy && !sell) return;
   // Reuses the current candle score after an exit; this can overtrade and lose money.
   lastAction=TimeCurrent();
   if(!OpenPosition(buy,modelATR)) return;
   if(PositionsOnSymbol()!=1 || !PairFirstPositionProtected())
   { Print("First position not confirmed with SL/TP; second order skipped."); return; }
   if(!OpenPosition(buy,modelATR))
      Print("Second order not confirmed; first position may remain open. Check Trade tab.");
}

bool PairFirstPositionProtected()
{
   for(int i=PositionsTotal()-1; i>=0; --i)
   {
      ulong ticket=PositionGetTicket(i);
      if(ticket != 0 && PositionGetString(POSITION_SYMBOL)==_Symbol &&
         (ulong)PositionGetInteger(POSITION_MAGIC)==MagicNumber &&
         PositionGetDouble(POSITION_SL)>0 && PositionGetDouble(POSITION_TP)>0)
         return true;
   }
   return false;
}

bool OpenPosition(bool buy, double atr)
{
   if(PositionsOnSymbol() >= MaxPositions) { Print("Position limit reached."); return false; }
   MqlTick tick;
   if(!SymbolInfoTick(_Symbol,tick) || tick.ask <= 0 || tick.bid <= 0 || tick.ask < tick.bid) return false;
   double spread = tick.ask - tick.bid;
   if(spread > atr * MaxSpreadATR) { Print("Spread too high; order skipped."); return false; }
   double tickSize = SymbolInfoDouble(_Symbol,SYMBOL_TRADE_TICK_SIZE);
   double point = SymbolInfoDouble(_Symbol,SYMBOL_POINT);
   if(tickSize <= 0 || point <= 0) return false;
   double minDistance = (double)SymbolInfoInteger(_Symbol,SYMBOL_TRADE_STOPS_LEVEL) * point + tickSize;
   double entry = buy ? tick.ask : tick.bid;
   double distance = MathMax(StopATR * atr, minDistance + spread);
   double sl = buy ? DownToTick(entry-distance,tickSize) : UpToTick(entry+distance,tickSize);
   double tp = buy ? UpToTick(entry+distance*RewardRisk,tickSize) : DownToTick(entry-distance*RewardRisk,tickSize);
   if(sl <= 0 || tp <= 0 || (buy && (tick.bid-sl < minDistance || tp-tick.bid < minDistance)) ||
      (!buy && (sl-tick.ask < minDistance || tick.ask-tp < minDistance)))
   { Print("Stops invalid for broker; order skipped."); return false; }

   ENUM_ORDER_TYPE orderType = buy ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
   double lossOneLot = 0;
   if(!OrderCalcProfit(orderType,_Symbol,1.0,entry,sl,lossOneLot) || lossOneLot >= 0)
   { Print("Cannot calculate risk; order skipped."); return false; }
   double equity = AccountInfoDouble(ACCOUNT_EQUITY);
   double riskMoney = equity * RiskPercent / 100.0;
   double minLot = SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_MIN);
   double maxLot = SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_MAX);
   double step = SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_STEP);
   if(equity <= 0 || minLot <= 0 || maxLot < minLot || step <= 0) return false;
   double rawLot = MathMin(riskMoney / MathAbs(lossOneLot), maxLot);
   double lot = NormalizeDouble(MathFloor(rawLot / step + 1e-9) * step,8);
   if(lot < minLot) { Print("Risk size below broker minimum; order skipped. risk=",riskMoney,
      ", estimated minimum-lot loss=",MathAbs(lossOneLot)*minLot,", currency=",AccountInfoString(ACCOUNT_CURRENCY),
      ", raw lot=",rawLot,", minimum lot=",minLot,", SL distance=",MathAbs(entry-sl)); return false; }
   double margin = 0;
   if(!OrderCalcMargin(orderType,_Symbol,lot,entry,margin) || margin > AccountInfoDouble(ACCOUNT_MARGIN_FREE))
   { Print("Insufficient or uncalculable margin; order skipped."); return false; }

   // Only count a new pair when its first order is actually submitted.
   if(PositionsOnSymbol()==0) pairsAttempted++;
   bool sent = buy ? trade.Buy(lot,_Symbol,0,sl,tp,"Demo ML ATR") : trade.Sell(lot,_Symbol,0,sl,tp,"Demo ML ATR");
   uint result = trade.ResultRetcode();
   if(!sent || result != TRADE_RETCODE_DONE)
   {
      Print("Order not fully confirmed; retcode=",result," ",trade.ResultRetcodeDescription(),
            ". Check Trade tab for partial or pending execution.");
      return false;
   }
   Print("Order completed; volume=",lot,", requested SL=",sl,", TP=",tp,
         ". Check actual position and protection in Trade tab.");
   return true;
}
