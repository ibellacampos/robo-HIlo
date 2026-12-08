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
//|                                                                  |
//| v1.10: painel de operacoes (lucro aberto/dia/semana/mes/total,   |
//| acertos, posicao, ordem pendente, estado) e botoes Zerar/Pausar. |
//| v1.11: spread calculado mesmo quando o tick vem sem bid/ask      |
//| (usa last, spread do simbolo ou da vela); Max_Spread=0 desliga.  |
//| v1.12: detecta modelagem irreal no testador (aviso no painel e   |
//| no log) e esconde as setas de operacoes que cobriam o painel.    |
//+------------------------------------------------------------------+
#property version   "1.12"
#property description "Recriacao para estudo do HFT TRADE V1: ordens stop perto do preco, renovadas a cada X s, saida no primeiro lucro."
#include <Trade/Trade.mqh>

enum ENUM_DIRECAO { DIR_AMBOS=0,       // Buy stop e sell stop juntos (o que executar cancela o outro)
                    DIR_SAR=1,         // So a favor do Parabolic SAR
                    DIR_SAR_BANDAS=2   // SAR + lado da media das Bandas
                  };

input group "01 - GERAL"
input double Lots = 1;                         // Contratos
input int    Max_Spread = 20;                  // Spread maximo (pontos, 0 desliga)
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

input group "05 - PAINEL"
input bool   ExibirPainel = true;              // Exibir painel de operacoes
input int    PainelX = 10;                     // Posicao horizontal
input int    PainelY = 25;                     // Posicao vertical

struct Estat { int ops; int acertos; double lucro; };

CTrade trade;
int hSAR=INVALID_HANDLE, hBB=INVALID_HANDLE;
int minIni, minFim, minZer;
datetime diaAtual=0, ultimoPainel=0;
bool diaBloqueado=false, pausado=false, visual=false, testador=false, histSujo=true;
// Deteccao da modelagem do testador: ticks reais do WIN tem centenas de ticks por minuto;
// "OHLC de 1 minuto" gera so ~4 (a cada ~20 s) e produz lucro irreal com ordens stop.
long ticksContados=0; long minutoTick=0; int minutosContados=0; int modelagem=0; // 0 = ainda medindo, 1 = ok, -1 = irreal
string prefixo, estado="Iniciando";
Estat eDia, eSemana, eMes, eTotal;

int Min(string t){ string p[]; if(StringSplit(t,':',p)!=2) return -1; return (int)StringToInteger(p[0])*60+(int)StringToInteger(p[1]); }
int Agora(){ MqlDateTime d; TimeToStruct(TimeCurrent(),d); return d.hour*60+d.min; }
double Tick(){ double s=SymbolInfoDouble(_Symbol,SYMBOL_TRADE_TICK_SIZE); return s>0?s:_Point; }
double Ajustar(double p){ double s=Tick(); return NormalizeDouble(MathRound(p/s)*s,_Digits); }
datetime InicioDia(datetime t){ MqlDateTime d; TimeToStruct(t,d); d.hour=0; d.min=0; d.sec=0; return StructToTime(d); }
datetime InicioMes(datetime t){ MqlDateTime d; TimeToStruct(t,d); d.day=1; d.hour=0; d.min=0; d.sec=0; return StructToTime(d); }
datetime InicioSemana(datetime t){ MqlDateTime d; TimeToStruct(t,d); return InicioDia(t)-(datetime)(d.day_of_week*86400); }

// Le o tick e corrige bid/ask: na B3 (e no testador) o tick pode vir so com o "last",
// com bid/ask zerados ou iguais. Nesse caso usa o last como base.
bool LerTick(MqlTick &t)
{
   if(!SymbolInfoTick(_Symbol,t)) return false;
   double last=(t.last>0?t.last:SymbolInfoDouble(_Symbol,SYMBOL_LAST));
   if(t.bid<=0 && t.ask<=0) { if(last<=0) return false; t.bid=last; t.ask=last; }
   else if(t.bid<=0) t.bid=t.ask;
   else if(t.ask<=0) t.ask=t.bid;
   if(t.ask<t.bid) { double x=t.ask; t.ask=t.bid; t.bid=x; }
   return true;
}
// Spread em pontos. Se o tick nao traz bid/ask diferentes, usa o spread informado pela
// corretora (SYMBOL_SPREAD) e, no testador, o spread gravado na vela de M1.
// fonte: "book", "simbolo", "vela" ou "sem dado".
double SpreadPontos(const MqlTick &t, string &fonte)
{
   double sp=(t.ask-t.bid)/_Point;
   if(sp>0) { fonte="book"; return sp; }
   long s=SymbolInfoInteger(_Symbol,SYMBOL_SPREAD);
   if(s>0) { fonte="simbolo"; return (double)s; }
   int v=iSpread(_Symbol,PERIOD_M1,0); if(v<=0) v=iSpread(_Symbol,PERIOD_M1,1);
   if(v>0) { fonte="vela"; return (double)v; }
   fonte="sem dado"; return 0;
}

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

// Le a ordem pendente do robo (para o painel). false = nenhuma.
bool OrdemPendente(string &tipo, double &preco, int &segundos)
{
   for(int i=OrdersTotal()-1;i>=0;i--)
   {
      ulong t=OrderGetTicket(i);
      if(t==0 || OrderGetString(ORDER_SYMBOL)!=_Symbol || OrderGetInteger(ORDER_MAGIC)!=Magic) continue;
      ENUM_ORDER_TYPE ot=(ENUM_ORDER_TYPE)OrderGetInteger(ORDER_TYPE);
      tipo=(ot==ORDER_TYPE_BUY_STOP?"Buy stop":(ot==ORDER_TYPE_SELL_STOP?"Sell stop":EnumToString(ot)));
      preco=OrderGetDouble(ORDER_PRICE_OPEN);
      segundos=(int)MathMax(0,ValidadeOrdemSegundos-(TimeCurrent()-(datetime)OrderGetInteger(ORDER_TIME_SETUP)));
      return true;
   }
   return false;
}

//+------------------------------------------------------------------+
// Estatisticas (dia/semana/mes/total). So relidas quando ha negocio novo.
void Somar(Estat &e, double r){ e.ops++; if(r>0) e.acertos++; e.lucro+=r; }
void AtualizarEstat()
{
   if(!histSujo) return;
   histSujo=false;
   ZeroMemory(eDia); ZeroMemory(eSemana); ZeroMemory(eMes); ZeroMemory(eTotal);
   datetime agora=TimeCurrent(), hoje=InicioDia(agora), sem=InicioSemana(agora), mes=InicioMes(agora);
   // No testador sem visualizacao so o dia interessa (para a perda maxima): evita varrer todo o historico.
   datetime desde=(testador && !visual?hoje:0);
   if(!HistorySelect(desde,agora+60)) return;
   int n=HistoryDealsTotal();
   for(int i=0;i<n;i++)
   {
      ulong d=HistoryDealGetTicket(i);
      if(d==0 || HistoryDealGetString(d,DEAL_SYMBOL)!=_Symbol || HistoryDealGetInteger(d,DEAL_MAGIC)!=Magic) continue;
      long tp=HistoryDealGetInteger(d,DEAL_TYPE);
      if(tp!=DEAL_TYPE_BUY && tp!=DEAL_TYPE_SELL) continue;
      double r=HistoryDealGetDouble(d,DEAL_PROFIT)+HistoryDealGetDouble(d,DEAL_COMMISSION)+HistoryDealGetDouble(d,DEAL_FEE)+HistoryDealGetDouble(d,DEAL_SWAP);
      datetime t=(datetime)HistoryDealGetInteger(d,DEAL_TIME);
      bool saida=(HistoryDealGetInteger(d,DEAL_ENTRY)!=DEAL_ENTRY_IN);
      if(!saida) { eTotal.lucro+=r; if(t>=mes) eMes.lucro+=r; if(t>=sem) eSemana.lucro+=r; if(t>=hoje) eDia.lucro+=r; continue; } // custos da entrada
      Somar(eTotal,r); if(t>=mes) Somar(eMes,r); if(t>=sem) Somar(eSemana,r); if(t>=hoje) Somar(eDia,r);
   }
}

//+------------------------------------------------------------------+
// Painel
void Texto(string id, int x, int y, string s, color cor, int tam=8)
{
   string nome=prefixo+id;
   if(ObjectFind(0,nome)<0)
   {
      ObjectCreate(0,nome,OBJ_LABEL,0,0,0);
      ObjectSetInteger(0,nome,OBJPROP_CORNER,CORNER_LEFT_UPPER);
      ObjectSetString(0,nome,OBJPROP_FONT,"Consolas");
      ObjectSetInteger(0,nome,OBJPROP_SELECTABLE,false);
      ObjectSetInteger(0,nome,OBJPROP_HIDDEN,true);
   }
   ObjectSetInteger(0,nome,OBJPROP_XDISTANCE,PainelX+x); ObjectSetInteger(0,nome,OBJPROP_YDISTANCE,PainelY+y);
   ObjectSetInteger(0,nome,OBJPROP_FONTSIZE,tam); ObjectSetInteger(0,nome,OBJPROP_COLOR,cor);
   ObjectSetString(0,nome,OBJPROP_TEXT,s);
}

void Botao(string id, int x, int y, int w, string s, color fundo, color cor)
{
   string nome=prefixo+id;
   if(ObjectFind(0,nome)<0)
   {
      ObjectCreate(0,nome,OBJ_BUTTON,0,0,0);
      ObjectSetInteger(0,nome,OBJPROP_CORNER,CORNER_LEFT_UPPER);
      ObjectSetInteger(0,nome,OBJPROP_HIDDEN,true);
      ObjectSetInteger(0,nome,OBJPROP_FONTSIZE,8);
   }
   ObjectSetInteger(0,nome,OBJPROP_XDISTANCE,PainelX+x); ObjectSetInteger(0,nome,OBJPROP_YDISTANCE,PainelY+y);
   ObjectSetInteger(0,nome,OBJPROP_XSIZE,w); ObjectSetInteger(0,nome,OBJPROP_YSIZE,20);
   ObjectSetString(0,nome,OBJPROP_TEXT,s);
   ObjectSetInteger(0,nome,OBJPROP_BGCOLOR,fundo); ObjectSetInteger(0,nome,OBJPROP_COLOR,cor);
}

string Ef(const Estat &e){ return StringFormat("%d/%d (%s)",e.acertos,e.ops,e.ops>0?IntegerToString((int)MathRound(100.0*e.acertos/e.ops))+"%":"-"); }
string Rs(double v){ return (v>=0?"+":"")+DoubleToString(v,2); }

void Painel()
{
   if(!visual || !ExibirPainel) return;
   AtualizarEstat();
   const int L=290, A=318;
   string bg=prefixo+"BG";
   if(ObjectFind(0,bg)<0)
   {
      ObjectCreate(0,bg,OBJ_RECTANGLE_LABEL,0,0,0);
      ObjectSetInteger(0,bg,OBJPROP_CORNER,CORNER_LEFT_UPPER);
      ObjectSetInteger(0,bg,OBJPROP_BGCOLOR,C'30,32,36');
      ObjectSetInteger(0,bg,OBJPROP_BORDER_TYPE,BORDER_FLAT);
      ObjectSetInteger(0,bg,OBJPROP_COLOR,C'70,75,85');
      ObjectSetInteger(0,bg,OBJPROP_SELECTABLE,false);
      ObjectSetInteger(0,bg,OBJPROP_HIDDEN,true);
   }
   ObjectSetInteger(0,bg,OBJPROP_XDISTANCE,PainelX); ObjectSetInteger(0,bg,OBJPROP_YDISTANCE,PainelY);
   ObjectSetInteger(0,bg,OBJPROP_XSIZE,L); ObjectSetInteger(0,bg,OBJPROP_YSIZE,A);

   color tit=C'90,200,255', rot=C'150,155,165', br=C'235,235,235', verde=C'80,220,120', verm=C'240,90,90', amar=C'235,200,90';
   MqlTick t; LerTick(t);
   string fonteSp=""; double sp=SpreadPontos(t,fonteSp);

   // Cabecalho
   string dir=(Direcao==DIR_AMBOS?"AMBOS":(Direcao==DIR_SAR?"SAR":"SAR + BANDS"));
   Texto("T0",10,8,"HFT RECRIADO",tit,11);
   Texto("T1",10,28,StringFormat("%s | %s | %s",dir,StringSubstr(EnumToString(TempoIndicadores),7),_Symbol),rot,8);
   Texto("T2",160,8,TimeToString(TimeCurrent(),TIME_SECONDS),br,9);
   Texto("T3",160,28,fonteSp=="sem dado"?"Spread: sem dado":StringFormat("Spread %.0f pts (%s)",sp,fonteSp),
         (Max_Spread>0 && sp>Max_Spread)?verm:rot,8);

   // Posicao
   ulong pos=0; double lucroAberto=0, pts=0, vol=0, abertura=0; string lado="-";
   if(MinhaPos(pos) && PositionSelectByTicket(pos))
   {
      bool compra=(PositionGetInteger(POSITION_TYPE)==POSITION_TYPE_BUY);
      lado=(compra?"Comprado":"Vendido"); vol=PositionGetDouble(POSITION_VOLUME);
      abertura=PositionGetDouble(POSITION_PRICE_OPEN);
      lucroAberto=PositionGetDouble(POSITION_PROFIT);
      pts=(compra?t.bid-abertura:abertura-t.ask)/_Point;
   }
   Texto("P0",10,52,"Operacao atual",rot);
   Texto("P1",150,52,lado=="-"?"sem posicao":StringFormat("%s (%+.0f pts)",Rs(lucroAberto),pts),lucroAberto>=0?verde:verm,9);
   double dia=eDia.lucro+lucroAberto;
   Texto("P2",10,68,"Dia (com aberta)",rot);  Texto("P3",150,68,Rs(dia),dia>=0?verde:verm,9);
   Texto("P4",10,84,"Lucro total",rot);       Texto("P5",150,84,Rs(eTotal.lucro),eTotal.lucro>=0?verde:verm,9);

   // Resultados
   Texto("R0",10,108,"Periodo",rot); Texto("R1",80,108,"Acertos",rot); Texto("R2",190,108,"Resultado",rot);
   string nomes[4]={"Dia","Semana","Mes","Total"};
   Estat es[4]; es[0]=eDia; es[1]=eSemana; es[2]=eMes; es[3]=eTotal;
   for(int i=0;i<4;i++)
   {
      int y=124+i*15;
      Texto("N"+IntegerToString(i),10,y,nomes[i],br,8);
      Texto("E"+IntegerToString(i),80,y,Ef(es[i]),br,8);
      Texto("F"+IntegerToString(i),190,y,Rs(es[i].lucro),es[i].lucro>=0?verde:verm,8);
   }

   // Posicao e ordem
   Texto("S0",10,190,"Posicao",rot);
   Texto("S1",80,190,lado=="-"?"0 abertas":StringFormat("%s %.0f @ %s (%+.0f pts)",lado,vol,DoubleToString(abertura,_Digits),pts),
         lado=="-"?br:(pts>=0?verde:verm),8);
   string ot=""; double op=0; int seg=0;
   Texto("S2",10,206,"Ordem",rot);
   Texto("S3",80,206,OrdemPendente(ot,op,seg)?StringFormat("%s @ %s (%ds)",ot,DoubleToString(op,_Digits),seg):"nenhuma",br,8);
   Texto("S4",10,222,"Conta",rot);
   bool real=(AccountInfoInteger(ACCOUNT_TRADE_MODE)==ACCOUNT_TRADE_MODE_REAL);
   Texto("S5",80,222,(testador?"TESTADOR":(real?"REAL":"DEMO"))+StringFormat(" | saldo %.2f",AccountInfoDouble(ACCOUNT_BALANCE)),real?amar:br,8);

   // Estado e botoes
   Texto("S6",10,242,"Estado: "+(pausado?"PAUSADO pelo botao":estado),pausado?amar:C'230,210,120',8);
   Botao("ZERAR",10,266,130,"Zerar tudo",C'200,70,70',clrWhite);
   Botao("PAUSAR",150,266,130,pausado?"Retomar":"Pausar",pausado?C'80,170,90':C'90,100,120',clrWhite);
   if(testador && modelagem<0)
      Texto("S7",10,294,StringFormat("MODELAGEM IRREAL (%.1f ticks/min): use ticks reais",(double)ticksContados/MathMax(1,minutosContados)),verm,7);
   else if(testador && modelagem>0)
      Texto("S7",10,294,StringFormat("Modelagem ok (%.0f ticks/min)",(double)ticksContados/MathMax(1,minutosContados)),verde,7);
   else
      Texto("S7",10,294,"Teste so vale com ticks reais",rot,7);
   ChartRedraw(0);
}

void LimparObjetos(){ for(int i=ObjectsTotal(0,0,-1)-1;i>=0;i--){ string n=ObjectName(0,i,0,-1); if(StringFind(n,prefixo)==0) ObjectDelete(0,n); } }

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

//+------------------------------------------------------------------+
int OnInit()
{
   testador=(bool)MQLInfoInteger(MQL_TESTER);
   visual=(!testador || MQLInfoInteger(MQL_VISUAL_MODE));
   prefixo="HFTR_"+IntegerToString(Magic)+"_";
   minIni=Min(HoraInicio); minFim=Min(HoraFim); minZer=Min(HoraZeragem);
   if(minIni<0 || minFim<0 || minZer<0 || DistanciaOrdemPontos<=0 || ValidadeOrdemSegundos<1 || Lots<=0) return INIT_PARAMETERS_INCORRECT;
   hSAR=iSAR(_Symbol,TempoIndicadores,SarPasso,SarMaximo);
   hBB=iBands(_Symbol,TempoIndicadores,BandasPeriodo,0,BandasDesvio,PRICE_CLOSE);
   if(hSAR==INVALID_HANDLE || hBB==INVALID_HANDLE) return INIT_FAILED;
   trade.SetExpertMagicNumber((ulong)Magic);
   trade.SetTypeFillingBySymbol(_Symbol);
   trade.LogLevel(LOG_LEVEL_ERRORS);
   if(testador)
      Print("HFT_Recriado: confira a Modelagem. Com 'OHLC de 1 minuto' o resultado e irreal; use 'Cada tick baseado em ticks reais'.");
   if(visual)
   {
      ChartSetInteger(0,CHART_FOREGROUND,false);           // painel por cima das velas
      ChartSetInteger(0,CHART_SHOW_TRADE_HISTORY,false);   // setas das operacoes nao cobrem o painel
      if(!testador) EventSetTimer(1);   // fora do testador o painel atualiza a cada segundo
      estado="Aguardando";
      Painel();
   }
   return INIT_SUCCEEDED;
}
void OnDeinit(const int r)
{
   IndicatorRelease(hSAR); IndicatorRelease(hBB);
   if(visual) { if(!testador) EventKillTimer(); LimparObjetos(); ChartRedraw(0); }
}
void OnTimer(){ Painel(); }
void OnTradeTransaction(const MqlTradeTransaction &tr,const MqlTradeRequest &rq,const MqlTradeResult &rs){ if(tr.type==TRADE_TRANSACTION_DEAL_ADD) histSujo=true; }
void OnChartEvent(const int id,const long &l,const double &d,const string &s)
{
   if(id!=CHARTEVENT_OBJECT_CLICK) return;
   if(s==prefixo+"ZERAR")
   {
      ObjectSetInteger(0,s,OBJPROP_STATE,false);
      ulong pos=0; if(MinhaPos(pos)) trade.PositionClose(pos);
      LimparPendentes(false);
      estado="Zerado pelo botao"; Print("HFT_Recriado: zerado pelo botao");
   }
   else if(s==prefixo+"PAUSAR")
   {
      ObjectSetInteger(0,s,OBJPROP_STATE,false);
      pausado=!pausado;
      if(pausado) LimparPendentes(false);   // pausa: cancela ordens, mantem a posicao (saida continua funcionando)
      Print("HFT_Recriado: ",pausado?"pausado":"retomado");
   }
   Painel();
}

//+------------------------------------------------------------------+
void MedirModelagem()
{
   if(!testador || modelagem!=0) return;
   ticksContados++;
   long m=(long)TimeCurrent()/60;
   if(m!=minutoTick) { minutoTick=m; minutosContados++; }
   if(minutosContados<120) return;                       // mede nas primeiras 2 horas de pregao
   double media=(double)ticksContados/minutosContados;
   modelagem=(media<10?-1:1);
   if(modelagem<0)
      PrintFormat("HFT_Recriado: ATENCAO - so %.1f ticks por minuto. Isso e 'OHLC de 1 minuto' ou 'Preco de abertura': as ordens stop sao preenchidas em precos que o mercado pulou e o lucro do teste e IRREAL. Use 'Cada tick baseado em ticks reais'.",media);
   else
      PrintFormat("HFT_Recriado: modelagem com %.0f ticks por minuto (ticks reais).",media);
}

void OnTick()
{
   MedirModelagem();
   if(visual && testador && TimeCurrent()!=ultimoPainel) { ultimoPainel=TimeCurrent(); Painel(); }
   if(!testador && AccountInfoInteger(ACCOUNT_TRADE_MODE)==ACCOUNT_TRADE_MODE_REAL && !PermitirEmContaReal) { estado="Bloqueado em conta real"; return; }
   datetime hoje=InicioDia(TimeCurrent());
   if(hoje!=diaAtual) { diaAtual=hoje; diaBloqueado=false; histSujo=true; }

   MqlTick t; if(!LerTick(t)) { estado="Sem preco"; return; }
   ulong pos=0; bool temPos=MinhaPos(pos);

   if(Agora()>=minZer) { if(temPos) trade.PositionClose(pos); LimparPendentes(false); estado="Horario de zeragem"; return; }

   if(temPos)
   {
      LimparPendentes(false);   // posicao aberta: cancela a ordem do outro lado (OCO)
      PositionSelectByTicket(pos);
      bool compra=(PositionGetInteger(POSITION_TYPE)==POSITION_TYPE_BUY);
      double abertura=PositionGetDouble(POSITION_PRICE_OPEN);
      double pts=(compra?t.bid-abertura:abertura-t.ask)/_Point;
      estado=StringFormat("%s, aguardando +%d pts",compra?"Comprado":"Vendido",LucroMinimoPontos);
      if(pts>=LucroMinimoPontos) trade.PositionClose(pos);
      return;
   }

   AtualizarEstat();
   if(PerdaMaximaDia>0 && !diaBloqueado && eDia.lucro<=-PerdaMaximaDia) { diaBloqueado=true; Print("HFT_Recriado: perda maxima do dia"); }
   if(diaBloqueado) { LimparPendentes(false); estado=StringFormat("Dia encerrado (perda R$ %.2f)",eDia.lucro); return; }
   if(pausado) { estado="Pausado"; return; }
   if(Agora()<minIni || Agora()>=minFim) { LimparPendentes(false); estado="Fora do horario"; return; }

   if(LimparPendentes(true)>0) { estado="Ordem aguardando execucao"; return; }
   string fonteSp=""; double sp=SpreadPontos(t,fonteSp);
   if(Max_Spread>0 && sp>Max_Spread) { estado=StringFormat("Spread alto (%.0f pts)",sp); return; }

   int lado=LadoPermitido(t);
   if(lado==0) { estado="Sem direcao (SAR/Bandas)"; return; }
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
   estado="Ordem enviada";
}
//+------------------------------------------------------------------+
