//+------------------------------------------------------------------+
//| HFT_Recriado.mq5 - recriacao, para estudo, da logica observada   |
//| no relatorio e no video do robo "HFT TRADE V1" (WIN$, M5).       |
//|                                                                  |
//| O que o relatorio mostra:                                        |
//|  - ordens STOP (buy stop / sell stop) colocadas ~25 pts do preco |
//|  - cada ordem vive ~20 s; se nao executar e cancelada e refeita  |
//|  - executou -> fecha no primeiro tick com lucro                  |
//|  - stop de perda de ~120 a ~250 pts                              |
//|  - grafico com Parabolic SAR e Bandas de Bollinger(20)           |
//|                                                                  |
//| ATENCAO: no testador em "OHLC de 1 minuto" (ou "Somente preco de |
//| abertura") o preco pula do open para a maxima/minima da vela. A  |
//| ordem stop e preenchida NO PRECO DA ORDEM mesmo com o mercado    |
//| bem alem dela, e o robo fecha no mesmo tick com o "lucro" do     |
//| salto. No mercado real (ou em "Cada tick baseado em ticks reais")|
//| esse lucro nao existe. Teste SEMPRE com ticks reais.             |
//+------------------------------------------------------------------+
#property version   "1.00"
#property description "Recriacao para estudo do HFT TRADE V1: ordens stop perto do preco, renovadas a cada X s, saida no primeiro lucro."
#include <Trade/Trade.mqh>

enum ENUM_DIRECAO { DIR_AMBOS=0,       // Buy stop e sell stop juntos (o que executar cancela o outro)
                    DIR_SAR=1,         // So a favor do Parabolic SAR
                    DIR_SAR_BANDAS=2   // SAR + lado da media das Bandas
                  };

input group "01 - GERAL"
input double Lots = 1;                         // Contratos
input int    Max_Spread = 20;                  // Spread maximo (pontos)
input long   Magic = 66523;                    // Numero magico
input bool   PermitirEmContaReal = false;      // Operar em conta real (bloqueado por padrao)

input group "02 - ENTRADA"
input ENUM_DIRECAO Direcao = DIR_SAR;          // Lado das ordens
input int    DistanciaOrdemPontos = 25;        // Ordem stop a X pontos do preco
input int    ValidadeOrdemSegundos = 20;       // Cancela e refaz a ordem apos X segundos
input ENUM_TIMEFRAMES TempoIndicadores = PERIOD_M5; // Tempo grafico do SAR e das Bandas
input double SarPasso = 0.02;                  // SAR: passo
input double SarMaximo = 0.20;                 // SAR: maximo
input int    BandasPeriodo = 20;               // Bandas: periodo
input double BandasDesvio = 2.0;               // Bandas: desvio

input group "03 - SAIDA"
input int    LucroMinimoPontos = 5;            // Fecha ao ter pelo menos X pontos de lucro
input int    StopPontos = 200;                 // Stop de perda (pontos, enviado com a ordem)

input group "04 - HORARIO"
input string HoraInicio = "09:00";             // Inicio
input string HoraFim = "17:30";                // Fim das entradas
input string HoraZeragem = "18:00";            // Zeragem
input double PerdaMaximaDia = 200;             // Para no dia ao perder R$ X (0 desliga)

CTrade trade;
int hSAR=INVALID_HANDLE, hBB=INVALID_HANDLE;
int minIni, minFim, minZer;
datetime diaAtual=0; bool diaBloqueado=false;

int Min(string t){ string p[]; if(StringSplit(t,':',p)!=2) return -1; return (int)StringToInteger(p[0])*60+(int)StringToInteger(p[1]); }
int Agora(){ MqlDateTime d; TimeToStruct(TimeCurrent(),d); return d.hour*60+d.min; }
double Tick(){ double s=SymbolInfoDouble(_Symbol,SYMBOL_TRADE_TICK_SIZE); return s>0?s:_Point; }
double Ajustar(double p){ double s=Tick(); return NormalizeDouble(MathRound(p/s)*s,_Digits); }

bool MinhaPos(ulong &tk)
{
   for(int i=PositionsTotal()-1;i>=0;i--)
   {
      ulong t=PositionGetTicket(i);
      if(t>0 && PositionSelectByTicket(t) && PositionGetString(POSITION_SYMBOL)==_Symbol && PositionGetInteger(POSITION_MAGIC)==Magic) { tk=t; return true; }
   }
   return false;
}

// Cancela ordens pendentes do robo; somenteVencidas=true cancela so as que passaram da validade. Retorna quantas restaram.
int LimparPendentes(bool somenteVencidas)
{
   int restam=0;
   for(int i=OrdersTotal()-1;i>=0;i--)
   {
      ulong t=OrderGetTicket(i);
      if(t==0 || OrderGetString(ORDER_SYMBOL)!=_Symbol || OrderGetInteger(ORDER_MAGIC)!=Magic) continue;
      datetime setup=(datetime)OrderGetInteger(ORDER_TIME_SETUP);
      if(!somenteVencidas || TimeCurrent()-setup>=ValidadeOrdemSegundos) { if(!trade.OrderDelete(t)) restam++; }
      else restam++;
   }
   return restam;
}

double ResultadoDia()
{
   double r=0;
   if(HistorySelect(diaAtual,TimeCurrent()+60))
      for(int i=HistoryDealsTotal()-1;i>=0;i--)
      {
         ulong d=HistoryDealGetTicket(i);
         if(HistoryDealGetString(d,DEAL_SYMBOL)!=_Symbol || HistoryDealGetInteger(d,DEAL_MAGIC)!=Magic) continue;
         r+=HistoryDealGetDouble(d,DEAL_PROFIT)+HistoryDealGetDouble(d,DEAL_COMMISSION)+HistoryDealGetDouble(d,DEAL_FEE);
      }
   return r;
}

// 1 = so compra, -1 = so venda, 2 = os dois lados, 0 = nada
int LadoPermitido(const MqlTick &t)
{
   if(Direcao==DIR_AMBOS) return 2;
   double sar[1]; if(CopyBuffer(hSAR,0,0,1,sar)!=1) return 0;
   int lado=(sar[0]<t.bid?1:-1);
   if(Direcao==DIR_SAR_BANDAS)
   {
      double mid[1]; if(CopyBuffer(hBB,0,0,1,mid)!=1) return 0;
      if(lado>0 && t.bid<mid[0]) return 0;
      if(lado<0 && t.bid>mid[0]) return 0;
   }
   return lado;
}

int OnInit()
{
   minIni=Min(HoraInicio); minFim=Min(HoraFim); minZer=Min(HoraZeragem);
   if(minIni<0 || minFim<0 || minZer<0 || DistanciaOrdemPontos<=0 || ValidadeOrdemSegundos<1 || Lots<=0) return INIT_PARAMETERS_INCORRECT;
   hSAR=iSAR(_Symbol,TempoIndicadores,SarPasso,SarMaximo);
   hBB=iBands(_Symbol,TempoIndicadores,BandasPeriodo,0,BandasDesvio,PRICE_CLOSE);
   if(hSAR==INVALID_HANDLE || hBB==INVALID_HANDLE) return INIT_FAILED;
   trade.SetExpertMagicNumber((ulong)Magic);
   trade.SetTypeFillingBySymbol(_Symbol);
   trade.LogLevel(LOG_LEVEL_ERRORS);
   if(MQLInfoInteger(MQL_TESTER))
      Print("HFT_Recriado: confira a Modelagem. Com 'OHLC de 1 minuto' o resultado e irreal; use 'Cada tick baseado em ticks reais'.");
   return INIT_SUCCEEDED;
}
void OnDeinit(const int r){ IndicatorRelease(hSAR); IndicatorRelease(hBB); }

void OnTick()
{
   if(!MQLInfoInteger(MQL_TESTER) && AccountInfoInteger(ACCOUNT_TRADE_MODE)==ACCOUNT_TRADE_MODE_REAL && !PermitirEmContaReal) return;
   MqlDateTime dt; TimeToStruct(TimeCurrent(),dt); dt.hour=0; dt.min=0; dt.sec=0;
   datetime hoje=StructToTime(dt);
   if(hoje!=diaAtual) { diaAtual=hoje; diaBloqueado=false; }

   MqlTick t; if(!SymbolInfoTick(_Symbol,t)) return;
   ulong pos=0; bool temPos=MinhaPos(pos);

   if(Agora()>=minZer) { if(temPos) trade.PositionClose(pos); LimparPendentes(false); return; }

   if(temPos)
   {
      LimparPendentes(false);   // posicao aberta: cancela a ordem do outro lado (OCO)
      PositionSelectByTicket(pos);
      bool compra=(PositionGetInteger(POSITION_TYPE)==POSITION_TYPE_BUY);
      double abertura=PositionGetDouble(POSITION_PRICE_OPEN);
      double pts=(compra?t.bid-abertura:abertura-t.ask)/_Point;
      if(pts>=LucroMinimoPontos) trade.PositionClose(pos);
      return;
   }

   if(PerdaMaximaDia>0 && !diaBloqueado && ResultadoDia()<=-PerdaMaximaDia) { diaBloqueado=true; Print("HFT_Recriado: perda maxima do dia"); }
   if(diaBloqueado || Agora()<minIni || Agora()>=minFim) { LimparPendentes(false); return; }

   if(LimparPendentes(true)>0) return;               // ainda ha ordem valida aguardando
   if((t.ask-t.bid)/_Point>Max_Spread) return;

   int lado=LadoPermitido(t);
   if(lado==0) return;
   double d=DistanciaOrdemPontos*_Point, s=StopPontos*_Point;
   if(lado==1 || lado==2)
   {
      double p=Ajustar(t.ask+d);
      trade.BuyStop(Lots,p,_Symbol,StopPontos>0?Ajustar(p-s):0,0,ORDER_TIME_GTC,0,"HFT recriado");
   }
   if(lado==-1 || lado==2)
   {
      double p=Ajustar(t.bid-d);
      trade.SellStop(Lots,p,_Symbol,StopPontos>0?Ajustar(p+s):0,0,ORDER_TIME_GTC,0,"HFT recriado");
   }
}
//+------------------------------------------------------------------+
