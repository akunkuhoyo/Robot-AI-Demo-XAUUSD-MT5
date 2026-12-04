//+------------------------------------------------------------------+
//| Robot AI Demo MT5 - experimental online logistic model           |
//| No external services, DLLs, pretrained model or profit guarantee. |
//+------------------------------------------------------------------+
#property strict
#property version "11.00"
#property description "DEMO ONLY. Auto lot using estimated margin; full margin can cause rapid stop-out."
#include <Trade/Trade.mqh>

input ENUM_TIMEFRAMES SignalTimeframe = PERIOD_M1;
input int ATRPeriod = 14;
input double EquityMarginPercent = 100.0; // Margin allocation for both legs; 100 is extremely risky.
input int MaxPositions = 2; // Set to 2; includes all positions on this symbol.
input int ATRBaselineBars = 20; // Past closed ATR observations used for volatility regime.
input int CooldownSeconds = 5; // Minimum delay between attempts, based on tick/server time.
input int MaxPairsPerSession = 20; // Entry attempts, including one-position reentries.
input bool ResetTradeLimitDaily = true; // Use trading server date, not a profit or loss limit.
input bool EnableSLTPReentry = true; // Attempt again after this EA's SL/TP exit.
input int ReentryWindowSeconds = 30; // Discard a pending exit if no eligible tick within window.
input int TrainingBars = 200;
input int ValidationBars = 60; // Newer closed candles held out from model training.
input int MinValidationSignals = 8;
input bool EnableEMAFallback = true; // If model gate fails with enough samples, use EMA instead.
input int FastEMA = 9;
input int SlowEMA = 21;
input bool EnableTrendFilter = true; // Higher-timeframe confirmation; can reduce trading.
input ENUM_TIMEFRAMES TrendTimeframe = PERIOD_M15;
input int TrendEMA = 50;
input bool OneAttemptPerBar = true; // Two order legs still allowed within one attempt.
input double MinDirectionAccuracy = 0.55; // Not a trading win rate or profit guarantee.
input double MinProbability = 0.55; // An uncalibrated model score, not verified confidence.
input double MaxSpreadATR = 0.20;
input ulong MagicNumber = 26031212; // Different from earlier demo EAs.
input int DeviationPoints = 20;

CTrade trade;
int atrHandle = INVALID_HANDLE;
int fastHandle = INVALID_HANDLE;
int slowHandle = INVALID_HANDLE;
int trendHandle = INVALID_HANDLE;
datetime lastBar = 0;
datetime lastAction = 0;
datetime lastAttemptBar = 0; // Resets on restart, chart or input change.
int lastServerDay = -1; // In-memory; restarts also reset the counter.
int pairsAttempted = 0;
double modelScore = 0.5;
double modelATR = 0.0;
double directionAccuracy = 0.0;
int validationSignals = 0;
bool modelReady = false;
bool signalInitialized = false;
bool fallbackActive = false;
int cachedSignal = 0; // 1 buy, -1 sell, 0 no signal.
bool reentryPending = false;
datetime reentryTime = 0;
ulong lastExitDeal = 0;

int OnInit()
{
   if(ATRPeriod < 2 || FastEMA < 2 || SlowEMA <= FastEMA || TrendEMA < 2 || TrainingBars < 50 || TrainingBars > 500 ||
      ValidationBars < 20 || ValidationBars > 200 || MinValidationSignals < 1 ||
      MinValidationSignals > ValidationBars || MinDirectionAccuracy < 0.5 || MinDirectionAccuracy > 1.0 ||
      ATRBaselineBars < 5 || ATRBaselineBars > 100 || !MathIsValidNumber(EquityMarginPercent) ||
      EquityMarginPercent <= 0 || EquityMarginPercent > 100 ||
      MaxSpreadATR <= 0 || DeviationPoints < 0 || MaxPositions != 2 ||
      CooldownSeconds < 5 || MaxPairsPerSession < 1 || MaxPairsPerSession > 100 ||
      ReentryWindowSeconds < 1 || ReentryWindowSeconds > 600 ||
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
   if(EnableEMAFallback)
   {
      fastHandle=iMA(_Symbol,SignalTimeframe,FastEMA,0,MODE_EMA,PRICE_CLOSE);
      slowHandle=iMA(_Symbol,SignalTimeframe,SlowEMA,0,MODE_EMA,PRICE_CLOSE);
      if(fastHandle==INVALID_HANDLE || slowHandle==INVALID_HANDLE)
      {
         Print("EMA initialization failed: ",GetLastError());
         if(fastHandle!=INVALID_HANDLE) IndicatorRelease(fastHandle);
         if(slowHandle!=INVALID_HANDLE) IndicatorRelease(slowHandle);
         IndicatorRelease(atrHandle);
         return INIT_FAILED;
      }
   }
   if(EnableTrendFilter)
   {
      trendHandle=iMA(_Symbol,TrendTimeframe,TrendEMA,0,MODE_EMA,PRICE_CLOSE);
      if(trendHandle==INVALID_HANDLE)
      {
         Print("Trend EMA initialization failed: ",GetLastError());
         if(fastHandle!=INVALID_HANDLE) IndicatorRelease(fastHandle);
         if(slowHandle!=INVALID_HANDLE) IndicatorRelease(slowHandle);
         IndicatorRelease(atrHandle);
         return INIT_FAILED;
      }
   }
   trade.SetExpertMagicNumber(MagicNumber);
   trade.SetDeviationInPoints((ulong)DeviationPoints);
   trade.SetTypeFillingBySymbol(_Symbol);
   // Do not trade immediately after startup on an old signal.
   lastBar = iTime(_Symbol, SignalTimeframe, 0);
   Print("Experimental FULL-MARGIN demo started for ", _Symbol,
         ". Margin sizing is not risk sizing. Rapid stop-out possible; no live trading permitted.");
   if(AccountInfoInteger(ACCOUNT_LEVERAGE)!=2000)
      Print("Account leverage=1:",AccountInfoInteger(ACCOUNT_LEVERAGE),". EA will not enter until it is 1:2000.");
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   if(atrHandle != INVALID_HANDLE) IndicatorRelease(atrHandle);
   if(fastHandle != INVALID_HANDLE) IndicatorRelease(fastHandle);
   if(slowHandle != INVALID_HANDLE) IndicatorRelease(slowHandle);
   if(trendHandle != INVALID_HANDLE) IndicatorRelease(trendHandle);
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

// Identify the original entry by position ID, because a broker-triggered exit
// deal may not carry the EA's magic number. Only this EA's own SL/TP qualifies.
bool WasOpenedByThisEA(ulong positionId)
{
   if(positionId==0 || !HistorySelectByPosition(positionId)) return false;
   for(int i=HistoryDealsTotal()-1; i>=0; --i)
   {
      ulong ticket=HistoryDealGetTicket(i);
      if(ticket!=0 && HistoryDealGetString(ticket,DEAL_SYMBOL)==_Symbol &&
         (ENUM_DEAL_ENTRY)HistoryDealGetInteger(ticket,DEAL_ENTRY)==DEAL_ENTRY_IN &&
         (ulong)HistoryDealGetInteger(ticket,DEAL_MAGIC)==MagicNumber) return true;
   }
   return false;
}

void OnTradeTransaction(const MqlTradeTransaction &trans,
                        const MqlTradeRequest &request,
                        const MqlTradeResult &result)
{
   if(!EnableSLTPReentry || trans.type!=TRADE_TRANSACTION_DEAL_ADD ||
      trans.deal==0 || trans.deal==lastExitDeal || !HistoryDealSelect(trans.deal)) return;
   if(HistoryDealGetString(trans.deal,DEAL_SYMBOL)!=_Symbol ||
      (ENUM_DEAL_ENTRY)HistoryDealGetInteger(trans.deal,DEAL_ENTRY)!=DEAL_ENTRY_OUT) return;
   ENUM_DEAL_REASON reason=(ENUM_DEAL_REASON)HistoryDealGetInteger(trans.deal,DEAL_REASON);
   if(reason!=DEAL_REASON_SL && reason!=DEAL_REASON_TP) return;
   ulong positionId=(ulong)HistoryDealGetInteger(trans.deal,DEAL_POSITION_ID);
   datetime exitTime=(datetime)HistoryDealGetInteger(trans.deal,DEAL_TIME);
   if(!WasOpenedByThisEA(positionId)) return;
   lastExitDeal=trans.deal;
   reentryTime=exitTime;
   reentryPending=true;
   Print("SL/TP terdeteksi. Reentry akan diperiksa pada tick berikutnya; deal=",trans.deal);
}

// Never add to a manual/other EA position or to an opposite/unprotected leg.
bool RemainingPositionsMatch(bool buy)
{
   for(int i=PositionsTotal()-1; i>=0; --i)
   {
      ulong ticket=PositionGetTicket(i);
      if(ticket==0 || PositionGetString(POSITION_SYMBOL)!=_Symbol) continue;
      if((ulong)PositionGetInteger(POSITION_MAGIC)!=MagicNumber ||
         PositionGetDouble(POSITION_SL)<=0 || PositionGetDouble(POSITION_TP)<=0 ||
         (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE)!=(buy ? POSITION_TYPE_BUY : POSITION_TYPE_SELL))
         return false;
   }
   return true;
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
      Print("AI gate rejected: samples=",validationSignals,", direction accuracy=",directionAccuracy,
            ". EMA fallback may be used if enabled and enough samples; not a trade win rate.");
      return false;
   }
   Features(r,1,atr,x);
   score=Logistic(weights,x);
   return MathIsValidNumber(score);
}

// EMA fallback mirrors Robot_Demo_M1: a rising fast EMA above the slow EMA
// signals buy; a falling fast EMA below the slow EMA signals sell.
bool ComputeEMASignal(int &direction)
{
   direction=0;
   if(fastHandle==INVALID_HANDLE || slowHandle==INVALID_HANDLE ||
      BarsCalculated(fastHandle)<SlowEMA+3 || BarsCalculated(slowHandle)<SlowEMA+3)
      return false;
   double f1,f2,s1;
   if(!ReadValue(fastHandle,1,f1) || !ReadValue(fastHandle,2,f2) || !ReadValue(slowHandle,1,s1))
      return false;
   if(f1>s1 && f1>f2) direction=1;
   else if(f1<s1 && f1<f2) direction=-1;
   return true;
}

void UpdateSignalOnNewBar()
{
   cachedSignal=0;
   fallbackActive=false;
   signalInitialized=true;
   modelReady=TrainAndScore(modelScore,modelATR);
   if(modelReady)
   {
      if(modelScore>=MinProbability) cachedSignal=1;
      else if(modelScore<=1.0-MinProbability) cachedSignal=-1;
      Print("Signal source=AI; score=",modelScore,", signal=",cachedSignal,
            ", validation direction=",directionAccuracy,", samples=",validationSignals,
            ". Model score is not calibrated or a trading win rate.");
      return;
   }
   // Fallback on a failed model gate with enough observations only.
   // Missing history/ATR is not a reason to trade.
   if(!EnableEMAFallback || validationSignals<MinValidationSignals) return;
   if(!ReadValue(atrHandle,1,modelATR) || modelATR<=0 || !ComputeEMASignal(cachedSignal))
   { Print("EMA fallback data unavailable; no signal."); cachedSignal=0; return; }
   fallbackActive=true;
   Print("Signal source=EMA fallback; signal=",cachedSignal,
         ", ATR=",modelATR,". No model edge or trading win rate is implied.");
}

// Uses completed higher-timeframe candles only. This is a rule-based filter,
// not proof that the trade will be profitable.
bool TrendAllows(bool buy)
{
   if(!EnableTrendFilter) return true;
   if(trendHandle==INVALID_HANDLE || BarsCalculated(trendHandle)<TrendEMA+3)
   { Print("Trend filter data not ready; entry skipped."); return false; }
   double ema1,ema2;
   double close1=iClose(_Symbol,TrendTimeframe,1);
   if(close1<=0 || !MathIsValidNumber(close1) ||
      !ReadValue(trendHandle,1,ema1) || !ReadValue(trendHandle,2,ema2))
   { Print("Trend filter price/EMA unavailable; entry skipped."); return false; }
   bool allowed=buy ? (close1>ema1 && ema1>ema2) : (close1<ema1 && ema1<ema2);
   if(!allowed)
      Print("Trend filter did not confirm direction; entry skipped. close=",close1,", EMA=",ema1,", previous EMA=",ema2);
   return allowed;
}

// Trading-day reset uses the broker server date carried by ticks. This is an
// in-memory attempt limit, not a daily P/L limit or a persistent safety stop.
bool RefreshTradingDay()
{
   if(!ResetTradeLimitDaily) return true;
   datetime now=TimeCurrent();
   MqlDateTime tm;
   if(now<=0 || !TimeToStruct(now,tm))
   { Print("Server date unavailable; entry blocked."); return false; }
   int dayKey=tm.year*1000+tm.day_of_year;
   if(dayKey!=lastServerDay)
   {
      pairsAttempted=0;
      lastServerDay=dayKey;
      Print("Server trading date changed; pair-attempt counter reset. This is not a daily loss limit.");
   }
   return true;
}

void OnTick()
{
   if(!MQLInfoInteger(MQL_TESTER) && AccountInfoInteger(ACCOUNT_TRADE_MODE)!=ACCOUNT_TRADE_MODE_DEMO)
   { Comment("DEMO ONLY: use demo account."); return; }
   if(AccountInfoString(ACCOUNT_CURRENCY)!="IDR")
   { Comment("DEMO ONLY: account currency must be IDR; floating target is in IDR."); return; }
   if(AccountInfoInteger(ACCOUNT_MARGIN_MODE)!=ACCOUNT_MARGIN_MODE_RETAIL_HEDGING)
   { Comment("Two separate positions require a hedging account."); return; }
   Comment("Hybrid trend demo | ",_Symbol," | mode: ", (fallbackActive ? "EMA fallback" : (modelReady ? "AI" : "menunggu")),
           " | signal: ",cachedSignal,
           "\nSL/TP adaptif ATR | auto-lot | margin budget: ",DoubleToString(EquityMarginPercent,1),"% equity / 2 posisi",
           "\nFULL MARGIN BERISIKO: tanpa batas rugi nominal; stop-out dapat mendahului SL.",
           "\nTrend filter: ",EnableTrendFilter," ",EnumToString(TrendTimeframe)," EMA ",TrendEMA,
           "\nAccount leverage: 1:",AccountInfoInteger(ACCOUNT_LEVERAGE)," (EA butuh 1:2000)",
           "\nDirection gate: ",DoubleToString(directionAccuracy*100.0,1),"% / ",validationSignals," signals (not trade win rate)",
           "\nEntry attempts: ",pairsAttempted,"/",MaxPairsPerSession," | reset each server day: ",ResetTradeLimitDaily,
           "\nSL/TP reentry: ",EnableSLTPReentry," | pending: ",reentryPending,
           " | Demo only. No guarantee.");
   if(!TerminalInfoInteger(TERMINAL_CONNECTED) && !MQLInfoInteger(MQL_TESTER)) return;
   if(!MQLInfoInteger(MQL_TRADE_ALLOWED) || !TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) ||
      !AccountInfoInteger(ACCOUNT_TRADE_ALLOWED) || !AccountInfoInteger(ACCOUNT_TRADE_EXPERT))
   { return; }
   // This only checks the account setting; broker can apply different margin per symbol.
   if(AccountInfoInteger(ACCOUNT_LEVERAGE)!=2000)
   { Comment("DEMO: account leverage bukan 1:2000; entry diblokir. Periksa pengaturan akun."); return; }
   if(!RefreshTradingDay()) return;
   // Broker-side SL and TP accompany each submitted order.

   datetime bar=iTime(_Symbol,SignalTimeframe,0);
   if(bar<=0) return;
   if(bar!=lastBar)
   {
      lastBar=bar;
      UpdateSignalOnNewBar();
   }
   if(reentryPending)
   {
      if(reentryTime<=0 || TimeCurrent()-reentryTime>ReentryWindowSeconds)
      { Print("Reentry dibatalkan: jendela tick berakhir."); reentryPending=false; }
      else if(pairsAttempted>=MaxPairsPerSession)
      { Print("Reentry dibatalkan: batas percobaan tercapai."); reentryPending=false; }
      else if(signalInitialized && cachedSignal!=0 && PositionsOnSymbol()<MaxPositions)
      {
         bool rebuy=(cachedSignal>0);
         if(!RemainingPositionsMatch(rebuy))
         { Print("Reentry dilewati: posisi lain, arah berbeda, atau SL/TP belum ada."); reentryPending=false; }
         else if(TrendAllows(rebuy))
         {
            // One attempt per exit, without the initial-entry bar/cooldown delay.
            // A single remaining leg is replenished; with zero legs, open a pair.
            reentryPending=false;
            int existing=PositionsOnSymbol();
            lastAttemptBar=bar;
            lastAction=TimeCurrent();
            Print("Mencoba reentry setelah SL/TP; posisi saat ini=",existing);
            if(!OpenPosition(rebuy,modelATR,true)) return;
            if(existing==0)
            {
               if(PositionsOnSymbol()!=1 || !PairFirstPositionProtected())
               { Print("Reentry pertama tidak terkonfirmasi dengan SL/TP; posisi kedua dilewati."); return; }
               if(!OpenPosition(rebuy,modelATR,false))
                  Print("Reentry kedua gagal; periksa posisi pertama di tab Trade.");
            }
            if(PositionsOnSymbol()!=2 || !PairPositionsProtected())
               Print("Dua posisi terlindungi belum terkonfirmasi; periksa tab Trade.");
            return;
         }
      }
      // Do not let the ordinary entry path bypass a pending exit check.
      if(reentryPending) return;
   }
   if(!signalInitialized || cachedSignal==0 || (lastAction!=0 && TimeCurrent()-lastAction<CooldownSeconds)) return;
   if(pairsAttempted>=MaxPairsPerSession || PositionsOnSymbol()!=0) return;
   bool buy=(cachedSignal>0);
   // Avoid repeated entries on the same candle, even if a request was rejected.
   if(OneAttemptPerBar && lastAttemptBar==bar) return;
   lastAttemptBar=bar;
   if(!TrendAllows(buy)) return;
   lastAction=TimeCurrent();
   if(!OpenPosition(buy,modelATR,true)) return;
   if(PositionsOnSymbol()!=1 || !PairFirstPositionProtected())
   { Print("First position not confirmed with SL/TP; second order skipped."); return; }
   if(!OpenPosition(buy,modelATR,false))
      Print("Second order not confirmed; first position may remain open. Check Trade tab.");
   else if(PositionsOnSymbol()!=2 || !PairPositionsProtected())
      Print("Two protected positions not confirmed; check Trade tab immediately.");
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

bool PairPositionsProtected()
{
   int protectedCount=0;
   for(int i=PositionsTotal()-1; i>=0; --i)
   {
      ulong ticket=PositionGetTicket(i);
      if(ticket!=0 && PositionGetString(POSITION_SYMBOL)==_Symbol &&
         (ulong)PositionGetInteger(POSITION_MAGIC)==MagicNumber &&
         PositionGetDouble(POSITION_SL)>0 && PositionGetDouble(POSITION_TP)>0)
         protectedCount++;
   }
   return protectedCount==2;
}

// Returns bounded, rule-based distance multipliers using only closed ATR data
// and the ML score. The score is uncalibrated; these rules are not optimized.
bool AdaptiveParameters(double atr, double &stopFactor, double &rewardRisk)
{
   double history[];
   if(CopyBuffer(atrHandle,0,2,ATRBaselineBars,history)!=ATRBaselineBars)
   { Print("ATR baseline unavailable; order skipped."); return false; }
   double sum=0.0;
   for(int i=0;i<ATRBaselineBars;i++)
   {
      if(!MathIsValidNumber(history[i]) || history[i]<=0 || history[i]==EMPTY_VALUE)
      { Print("Invalid ATR baseline; order skipped."); return false; }
      sum+=history[i];
   }
   double average=sum/ATRBaselineBars;
   if(average<=0 || !MathIsValidNumber(atr) || atr<=0) return false;
   double regime=Bound(atr/average,0.75,1.5);
   // An unavailable/failed AI score must not influence EMA fallback exits.
   double scoreStrength=fallbackActive ? 0.0 : Bound(2.0*MathAbs(modelScore-0.5),0.0,1.0);
   stopFactor=Bound(1.6+0.4*(regime-1.0),1.5,1.8);
   rewardRisk=Bound(1.3+2.0*scoreStrength,1.3,1.8);
   return true;
}

// The broker's margin estimate ignores existing positions. We separately limit
// each leg by the current free margin; the server is the final authority.
// This is not a loss-risk calculation and does not reserve margin for slippage.
bool CalculateAutoLot(ENUM_ORDER_TYPE orderType, double entry, double &lot, double &margin)
{
   double equity=AccountInfoDouble(ACCOUNT_EQUITY);
   double free=AccountInfoDouble(ACCOUNT_MARGIN_FREE);
   double minLot=SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_MIN);
   double maxLot=SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_MAX);
   double step=SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_STEP);
   if(equity<=0 || free<=0 || minLot<=0 || maxLot<minLot || step<=0 ||
      !MathIsValidNumber(equity) || !MathIsValidNumber(free) ||
      !MathIsValidNumber(minLot) || !MathIsValidNumber(maxLot) || !MathIsValidNumber(step))
   { Print("Auto-lot: data equity, free margin, atau lot broker tidak valid."); return false; }
   double budget=MathMin(equity*EquityMarginPercent/100.0/(double)MaxPositions,free);
   // Find the largest permitted volume within this leg's margin budget.
   // The search assumes the broker's estimated margin is non-decreasing in lot.
   long low=(long)MathCeil(minLot/step-1e-9);
   long high=(long)MathFloor(maxLot/step+1e-9);
   long best=0;
   double bestMargin=0.0;
   if(low<1 || high<low || high>1000000000)
   { Print("Auto-lot: rentang volume broker tidak didukung."); return false; }
   while(low<=high)
   {
      long mid=low+(high-low)/2;
      double candidate=NormalizeDouble((double)mid*step,8);
      double needed=0;
      if(!OrderCalcMargin(orderType,_Symbol,candidate,entry,needed) ||
         !MathIsValidNumber(needed) || needed<=0)
      { Print("Auto-lot: estimasi margin tidak tersedia; order dilewati."); return false; }
      if(needed<=budget)
      { best=mid; bestMargin=needed; low=mid+1; }
      else high=mid-1;
   }
   if(best==0)
   { Print("Auto-lot: margin budget ",budget," tidak cukup untuk lot minimum ",minLot,"."); return false; }
   lot=NormalizeDouble((double)best*step,8);
   margin=bestMargin;
   Print("Auto-lot: equity=",equity,", free margin=",free,", budget posisi=",budget,
         ", lot=",lot,", margin estimasi=",margin,
         ". Estimasi bisa berubah; eksekusi ditentukan broker.");
   return true;
}

bool OpenPosition(bool buy, double atr, bool countAttempt)
{
   if(PositionsOnSymbol() >= MaxPositions) { Print("Position limit reached."); return false; }
   MqlTick tick;
   if(!SymbolInfoTick(_Symbol,tick) || tick.ask<=0 || tick.bid<=0 || tick.ask<tick.bid) return false;
   double spread=tick.ask-tick.bid;
   if(spread>atr*MaxSpreadATR) { Print("Spread too high; order skipped."); return false; }
   double tickSize=SymbolInfoDouble(_Symbol,SYMBOL_TRADE_TICK_SIZE);
   double point=SymbolInfoDouble(_Symbol,SYMBOL_POINT);
   if(tickSize<=0 || point<=0) return false;
   double stopFactor=0.0, rewardRisk=0.0;
   if(!AdaptiveParameters(atr,stopFactor,rewardRisk)) return false;
   double minDistance=(double)SymbolInfoInteger(_Symbol,SYMBOL_TRADE_STOPS_LEVEL)*point+tickSize;
   double entry=buy ? tick.ask : tick.bid;
   double distance=MathMax(stopFactor*atr,minDistance+spread);
   double sl=buy ? DownToTick(entry-distance,tickSize) : UpToTick(entry+distance,tickSize);
   double tp=buy ? UpToTick(entry+distance*rewardRisk,tickSize) : DownToTick(entry-distance*rewardRisk,tickSize);
   if(sl<=0 || tp<=0 || (buy && (tick.bid-sl<minDistance || tp-tick.bid<minDistance)) ||
      (!buy && (sl-tick.ask<minDistance || tick.ask-tp<minDistance)))
   { Print("Adaptive SL/TP invalid for broker; order skipped."); return false; }
   ENUM_ORDER_TYPE orderType=buy ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
   double lot=0.0, margin=0.0;
   if(!CalculateAutoLot(orderType,entry,lot,margin)) return false;
   double lossEstimate=0.0, gainEstimate=0.0;
   if(!OrderCalcProfit(orderType,_Symbol,lot,entry,sl,lossEstimate) || lossEstimate>=0 ||
      !OrderCalcProfit(orderType,_Symbol,lot,entry,tp,gainEstimate) || gainEstimate<=0 ||
      !MathIsValidNumber(lossEstimate) || !MathIsValidNumber(gainEstimate))
   { Print("Unable to estimate SL/TP P/L; order skipped."); return false; }
   if(margin>AccountInfoDouble(ACCOUNT_MARGIN_FREE))
   { Print("Insufficient or uncalculable margin; order skipped."); return false; }
   Print("Before order: adaptive stop factor=",stopFactor,", RR=",rewardRisk,", volume=",lot,
         ", estimated SL loss=",MathAbs(lossEstimate),", estimated TP profit=",gainEstimate,
         " IDR before actual costs, slippage and gaps.");
   if(countAttempt) pairsAttempted++;
   bool sent=buy ? trade.Buy(lot,_Symbol,0,sl,tp,"Demo ML Adaptive") : trade.Sell(lot,_Symbol,0,sl,tp,"Demo ML Adaptive");
   uint result=trade.ResultRetcode();
   if(!sent || result!=TRADE_RETCODE_DONE)
   {
      Print("Order not fully confirmed; retcode=",result," ",trade.ResultRetcodeDescription(),
            ". Check Trade tab for partial or pending execution.");
      return false;
   }
   Print("Order completed; lot=",lot,", requested SL=",sl,", TP=",tp,
         ". Check actual fill and SL/TP in Trade tab.");
   return true;
}
