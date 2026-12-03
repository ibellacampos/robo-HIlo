//+------------------------------------------------------------------+
//| HFT SAR + BANDS (WIN, M5) - recriacao a partir de video           |
//|                                                                  |
//| Recriado a partir de um video de backtest do robo "HFT TRADE V1  |
//| (SAR + BANDS | M5)". O codigo original e o audio NAO foram       |
//| usados. [VISTO] = lido na tela; [INFERIDO] = deducao, ajustavel. |
//|                                                                  |
//| [VISTO] WIN$ M5, conta hedging, Parabolic SAR(0.56, 0.20) e       |
//|   Bollinger(20) no grafico; ordens de 1 contrato, comentario     |
//|   "HFT TRADE V1", T/P sempre 0.                                  |
//| [VISTO] Entrada por ordem pendente a ~25 pts do preco:           |
//|   SAR abaixo do preco -> SELL STOP 25 pts abaixo do bid;         |
//|   SAR acima do preco  -> BUY STOP 25 pts acima do ask.           |
//|   A ordem e apagada e recolocada conforme o preco anda (tickets  |
//|   sobem ~280 por dia). Muitas vezes 2 ordens iguais -> 2         |
//|   posicoes de 1 contrato no mesmo preco. Ate 3 posicoes juntas.  |
//| [VISTO] Stop colocado na corretora logo apos a execucao, entre   |
//|   120 e 290 pts da entrada, perto da minima (compra) ou maxima   |
//|   (venda) das ultimas velas.                                     |
//| [INFERIDO] Stop = minima/maxima das ultimas N velas + folga.     |
//| [INFERIDO] Saida: stop acompanha o SAR quando o SAR vira a favor |
//|   (as saidas nao aparecem no video).                             |
//| [INFERIDO] Papel das Bandas: nao deu para ver; filtro opcional.  |
//+------------------------------------------------------------------+
#property version     "1.20"
#property description "HFT SAR + BANDS: ordens stop a 25 pts contra o lado do SAR, stop no extremo das velas e saida pelo SAR. Recriacao a partir de video."
#include <Trade/Trade.mqh>

enum ENUM_MODO_STOP   { STOP_EXTREMO_VELAS=0, // Minima/maxima das ultimas velas
                        STOP_SAR=1,           // Valor do SAR
                        STOP_FIXO=2           // Pontos fixos
                      };
enum ENUM_FILTRO_BANDA { BANDA_NENHUM=0,      // Sem filtro (como observado)
                         BANDA_FORA=1,        // So opera com preco fora das bandas
                         BANDA_DENTRO=2       // So opera com preco dentro das bandas
                       };

input group "01 - GERAL"
input string NomeSet = "padrao";                // Nome desta configuracao (aparece no painel e nas ordens)
input long   NumeroMagico = 0;                  // Numero magico (0 = gerado a partir do NomeSet; use um diferente por set)
input string Comentario = "HFT TRADE V1";       // Comentario das ordens
input bool   TotalSoDestaSessao = false;        // Painel: LUCRO TOTAL so desde que o robo foi colocado no grafico
input bool   PermitirNoTestador = true;         // Operar no testador
input bool   PermitirEmDemo = true;             // Operar em conta demo
input bool   PermitirEmContaReal = false;       // Operar em conta real (bloqueado por padrao)

input group "02 - INDICADORES"
input ENUM_TIMEFRAMES TempoGrafico = PERIOD_M5; // Tempo grafico
input double SarPasso = 0.56;                   // SAR: passo (video: 0.56)
input double SarMaximo = 0.20;                  // SAR: maximo (video: 0.20)
input int    BandasPeriodo = 20;                // Bandas: periodo (video: 20)
input double BandasDesvio = 2.0;                // Bandas: desvio [inferido, padrao do MT5]

input group "03 - ENTRADA"
input double Contratos = 1;                     // Contratos por ordem (video: 1)
input int    DistanciaOrdemPontos = 25;         // Distancia da ordem stop ao preco (video: ~25)
input int    OrdensPorSinal = 2;                // Ordens pendentes iguais por vez (video: 1 ou 2)
input int    MaxPosicoes = 3;                   // Posicoes abertas maximas (video: ate 3)
input int    ReposicionarPontos = 5;            // Recoloca a ordem quando o preco ideal muda X pts
input int    ReposicionarSegundos = 0;          // Intervalo minimo entre recolocacoes (0 = sempre)
input ENUM_FILTRO_BANDA FiltroBandas = BANDA_NENHUM; // Uso das Bandas na entrada [inferido]

input group "04 - SAIDA"
input ENUM_MODO_STOP ModoStop = STOP_EXTREMO_VELAS; // Como calcular o stop inicial [inferido]
input int    VelasStop = 3;                     // Velas para minima/maxima do stop
input int    FolgaStopPontos = 10;              // Folga alem da minima/maxima
input int    StopMinimoPontos = 100;            // Stop nunca menor que X pts (video: 120-290)
input int    StopMaximoPontos = 300;            // Stop nunca maior que X pts
input int    StopFixoPontos = 200;              // Stop fixo (modo STOP_FIXO)
input bool   TrailingSAR = true;                // Stop acompanha o SAR quando ele vira a favor [inferido]
input int    AlvoPontos = 0;                    // Alvo fixo em pontos (video: 0 = sem alvo)

input group "04B - STOP GAIN EM REAIS"
input double AlvoReaisPosicao = 15;             // Stop gain de cada posicao em R$ (vira T/P na corretora; 0 desliga)
input double AlvoReaisCesta = 20;               // Fecha TODAS as posicoes quando o lucro aberto somado chega a R$ X (0 desliga)
input double ProtegerAPartirReais = 10;         // Apos o lucro aberto chegar a R$ X, ativa a trava (0 desliga)
input double RecuoMaximoReais = 5;              // Com a trava ativa, fecha tudo se o lucro aberto recuar R$ X do pico

input group "05 - HORARIO E LIMITES"
input string HoraInicio = "09:05";              // Inicio das entradas
input string HoraFim = "17:50";                 // Fim das entradas (apaga ordens pendentes)
input string HoraZeragem = "17:55";             // Zeragem (0 desliga)
input double PerdaMaximaDia = 0;                // Para no dia ao perder R$ X (0 desliga)
input double GanhoMaximoDia = 0;                // Para no dia ao ganhar R$ X (0 desliga)
input int    DesvioMaximoPontos = 10;           // Desvio maximo

input group "06 - VISUAL"
input bool   ExibirPainel = true;               // Painel
input int    PainelX = 12;                      // Posicao horizontal
input int    PainelY = 30;                      // Posicao vertical

CTrade negociador;
int hSAR=INVALID_HANDLE, hBB=INVALID_HANDLE;
int minInicio=-1, minFim=-1, minZeragem=-1;
string prefixo;
bool testador=false, visual=false, diaParado=false;
datetime diaAtual=0, ultimaRecolocacao=0, ultimaBarraTrailing=0, ultimaBarraPainel=0;
double lucroDia=0, lucroTotal=0, picoAberto=0;
string estado="Iniciando", comentarioOrdem="";
long magico=0;
datetime inicioSessao=0;

//+------------------------------------------------------------------+
int ConverterHorario(string t)
{
   StringTrimLeft(t); StringTrimRight(t);
   if(t=="" || t=="0") return -1;
   string p[]; if(StringSplit(t,StringGetCharacter(":",0),p)!=2) return -2;
   int h=(int)StringToInteger(p[0]), m=(int)StringToInteger(p[1]);
   if(h<0 || h>23 || m<0 || m>59) return -2;
   return h*60+m;
}
int MinutoAtual() { MqlDateTime d; TimeToStruct(TimeCurrent(),d); return d.hour*60+d.min; }
datetime InicioDia(const datetime t) { MqlDateTime d; TimeToStruct(t,d); d.hour=0; d.min=0; d.sec=0; return StructToTime(d); }
double TamanhoTick() { double s=SymbolInfoDouble(_Symbol,SYMBOL_TRADE_TICK_SIZE); return (s>0?s:_Point); }
double Ajustar(const double p) { double s=TamanhoTick(); return NormalizeDouble(MathRound(p/s)*s,_Digits); }
bool AmbientePermitido()
{
   if(testador) return PermitirNoTestador;
   if((ENUM_ACCOUNT_TRADE_MODE)AccountInfoInteger(ACCOUNT_TRADE_MODE)==ACCOUNT_TRADE_MODE_REAL) return PermitirEmContaReal;
   return PermitirEmDemo;
}
// R$ por ponto para 1 contrato (WIN: 0,20).
double ValorPonto()
{
   double tv=SymbolInfoDouble(_Symbol,SYMBOL_TRADE_TICK_VALUE), ts=TamanhoTick();
   return (tv>0 && ts>0?tv/ts*_Point:0);
}
double Indicador(const int h, const int buffer, const int shift)
{
   double b[1];
   if(h==INVALID_HANDLE || CopyBuffer(h,buffer,shift,1,b)!=1) return 0;
   return b[0];
}

//+------------------------------------------------------------------+
// Resultado realizado: lido do historico no inicio e somado a cada negocio fechado.
double ResultadoDeal(const ulong d)
{
   if(HistoryDealGetString(d,DEAL_SYMBOL)!=_Symbol || HistoryDealGetInteger(d,DEAL_MAGIC)!=magico) return 0;
   long tp=HistoryDealGetInteger(d,DEAL_TYPE);
   if(tp!=DEAL_TYPE_BUY && tp!=DEAL_TYPE_SELL) return 0;
   return HistoryDealGetDouble(d,DEAL_PROFIT)+HistoryDealGetDouble(d,DEAL_COMMISSION)+HistoryDealGetDouble(d,DEAL_SWAP)+HistoryDealGetDouble(d,DEAL_FEE);
}
void LerHistoricoInicial()
{
   lucroDia=0; lucroTotal=0;
   datetime hoje=InicioDia(TimeCurrent());
   if(!HistorySelect(0,TimeCurrent()+86400)) return;
   int n=HistoryDealsTotal();
   for(int i=0;i<n;i++)
   {
      ulong d=HistoryDealGetTicket(i); if(d==0) continue;
      double r=ResultadoDeal(d); if(r==0) continue;
      datetime t=(datetime)HistoryDealGetInteger(d,DEAL_TIME);
      if(!TotalSoDestaSessao || t>=inicioSessao) lucroTotal+=r;
      if(t>=hoje) lucroDia+=r;
   }
}
void OnTradeTransaction(const MqlTradeTransaction &tr,const MqlTradeRequest &rq,const MqlTradeResult &rs)
{
   if(tr.type!=TRADE_TRANSACTION_DEAL_ADD || tr.deal==0) return;
   if(!HistoryDealSelect(tr.deal)) return;
   double r=ResultadoDeal(tr.deal);
   lucroDia+=r; lucroTotal+=r;
}

//+------------------------------------------------------------------+
bool MinhaPosicao() { return PositionGetString(POSITION_SYMBOL)==_Symbol && PositionGetInteger(POSITION_MAGIC)==magico; }
bool MinhaOrdem()   { return OrderGetString(ORDER_SYMBOL)==_Symbol && OrderGetInteger(ORDER_MAGIC)==magico; }

int ContarPosicoes(double &lucroAberto)
{
   int n=0; lucroAberto=0;
   for(int i=PositionsTotal()-1;i>=0;i--)
   {
      ulong tk=PositionGetTicket(i);
      if(tk==0 || !PositionSelectByTicket(tk) || !MinhaPosicao()) continue;
      n++; lucroAberto+=PositionGetDouble(POSITION_PROFIT)+PositionGetDouble(POSITION_SWAP);
   }
   return n;
}

void ApagarPendentes()
{
   for(int i=OrdersTotal()-1;i>=0;i--)
   {
      ulong tk=OrderGetTicket(i);
      if(tk>0 && OrderSelect(tk) && MinhaOrdem()) negociador.OrderDelete(tk);
   }
}
void FecharPosicoes()
{
   for(int i=PositionsTotal()-1;i>=0;i--)
   {
      ulong tk=PositionGetTicket(i);
      if(tk>0 && PositionSelectByTicket(tk) && MinhaPosicao()) negociador.PositionClose(tk);
   }
}

//+------------------------------------------------------------------+
// Stop inicial de uma posicao (lado 1 compra, -1 venda).
double StopInicial(const int lado, const double entrada)
{
   double sl=0;
   if(ModoStop==STOP_FIXO) sl=entrada-lado*StopFixoPontos*_Point;
   else if(ModoStop==STOP_SAR)
   {
      double s=Indicador(hSAR,0,0);
      if(s>0 && (lado>0?s<entrada:s>entrada)) sl=s;
   }
   if(sl==0)   // STOP_EXTREMO_VELAS, ou SAR do lado errado
   {
      int n=MathMax(1,VelasStop);
      double ext=(lado>0?DBL_MAX:-DBL_MAX);
      for(int i=0;i<n;i++)
      {
         double v=(lado>0?iLow(_Symbol,TempoGrafico,i):iHigh(_Symbol,TempoGrafico,i));
         if(v<=0) continue;
         ext=(lado>0?MathMin(ext,v):MathMax(ext,v));
      }
      if(ext==DBL_MAX || ext==-DBL_MAX) ext=entrada-lado*StopFixoPontos*_Point;
      sl=ext-lado*FolgaStopPontos*_Point;
   }
   double dist=(entrada-sl)*lado/_Point;
   if(StopMinimoPontos>0 && dist<StopMinimoPontos) dist=StopMinimoPontos;
   if(StopMaximoPontos>0 && dist>StopMaximoPontos) dist=StopMaximoPontos;
   return Ajustar(entrada-lado*dist*_Point);
}

// Poe stop nas posicoes novas (SL=0) e faz o trailing pelo SAR a cada vela.
void GerenciarPosicoes()
{
   datetime barra=iTime(_Symbol,TempoGrafico,0);
   bool novaBarra=(barra!=ultimaBarraTrailing);
   double sar=(TrailingSAR && novaBarra?Indicador(hSAR,0,1):0);
   MqlTick t; if(!SymbolInfoTick(_Symbol,t)) return;
   double nivel=(double)SymbolInfoInteger(_Symbol,SYMBOL_TRADE_STOPS_LEVEL)*_Point;
   for(int i=PositionsTotal()-1;i>=0;i--)
   {
      ulong tk=PositionGetTicket(i);
      if(tk==0 || !PositionSelectByTicket(tk) || !MinhaPosicao()) continue;
      int lado=(PositionGetInteger(POSITION_TYPE)==POSITION_TYPE_BUY?1:-1);
      double entrada=PositionGetDouble(POSITION_PRICE_OPEN), sl=PositionGetDouble(POSITION_SL), tp=PositionGetDouble(POSITION_TP);
      double novoSL=sl, novoTP=tp;
      if(sl==0) novoSL=StopInicial(lado,entrada);
      double vol=PositionGetDouble(POSITION_VOLUME), vp=ValorPonto();
      if(tp==0)
      {
         int pts=AlvoPontos;
         if(AlvoReaisPosicao>0 && vp>0 && vol>0) pts=(int)MathCeil(AlvoReaisPosicao/(vp*vol));
         if(pts>0)
         {  // arredonda para longe da entrada, para o ganho nao ficar abaixo do pedido
            double s0=TamanhoTick(), alvoTP=entrada+lado*pts*_Point;
            novoTP=NormalizeDouble((lado>0?MathCeil(alvoTP/s0-1e-9):MathFloor(alvoTP/s0+1e-9))*s0,_Digits);
         }
      }
      double lucroPos=PositionGetDouble(POSITION_PROFIT)+PositionGetDouble(POSITION_SWAP);
      if(AlvoReaisPosicao>0 && lucroPos>=AlvoReaisPosicao) { negociador.PositionClose(tk); continue; }
      if(sar>0)
      {  // SAR do lado a favor e melhor que o stop atual
         if(lado>0 && sar<t.bid-nivel && sar>novoSL) novoSL=Ajustar(sar);
         if(lado<0 && sar>t.ask+nivel && (novoSL==0 || sar<novoSL)) novoSL=Ajustar(sar);
      }
      // stop ja ultrapassado pelo preco: fecha a mercado
      if(novoSL>0 && (lado>0?t.bid<=novoSL+nivel:t.ask>=novoSL-nivel)) { negociador.PositionClose(tk); continue; }
      if(MathAbs(novoSL-sl)>=_Point/2 || MathAbs(novoTP-tp)>=_Point/2)
         if(!negociador.PositionModify(tk,novoSL,novoTP))
            PrintFormat("HFT: falha ao ajustar stop de %I64u: %s",tk,negociador.ResultRetcodeDescription());
   }
   if(novaBarra) ultimaBarraTrailing=barra;
}

// Stop gain da cesta e trava de lucro (sobre o lucro aberto somado). true = fechou tudo.
bool GerenciarCesta(const double aberto, const int nPos)
{
   static int nAnterior=0;
   if(nPos!=nAnterior) { picoAberto=MathMax(0.0,aberto); nAnterior=nPos; }   // mudou a cesta: recomeca o pico
   if(nPos==0) { picoAberto=0; return false; }
   if(aberto>picoAberto) picoAberto=aberto;
   string m="";
   if(AlvoReaisCesta>0 && aberto>=AlvoReaisCesta) m=StringFormat("stop gain R$ %.2f",aberto);
   else if(ProtegerAPartirReais>0 && RecuoMaximoReais>0 && picoAberto>=ProtegerAPartirReais && aberto<=picoAberto-RecuoMaximoReais)
      m=StringFormat("trava de lucro (pico R$ %.2f, saiu com R$ %.2f)",picoAberto,aberto);
   if(m=="") return false;
   FecharPosicoes(); picoAberto=0;
   Print("HFT: ",m); estado=m;
   return true;
}

//+------------------------------------------------------------------+
// Lado da ordem: SAR abaixo do preco -> sell stop; SAR acima -> buy stop (como no video).
int LadoOrdem(const MqlTick &t)
{
   double sar=Indicador(hSAR,0,0);
   if(sar<=0) return 0;
   int lado=(sar<t.bid?-1:(sar>t.ask?1:0));
   if(lado==0 || FiltroBandas==BANDA_NENHUM) return lado;
   double sup=Indicador(hBB,1,0), inf=Indicador(hBB,2,0);
   if(sup<=0 || inf<=0) return 0;
   bool fora=(t.bid>sup || t.bid<inf);
   if(FiltroBandas==BANDA_FORA && !fora) return 0;
   if(FiltroBandas==BANDA_DENTRO && fora) return 0;
   return lado;
}

void GerenciarPendentes(const int nPos)
{
   MqlTick t; if(!SymbolInfoTick(_Symbol,t)) return;
   int lado=(nPos>=MaxPosicoes?0:LadoOrdem(t));
   double alvo=0;
   if(lado>0) alvo=Ajustar(t.ask+DistanciaOrdemPontos*_Point);
   if(lado<0) alvo=Ajustar(t.bid-DistanciaOrdemPontos*_Point);
   bool podeRecolocar=(ReposicionarSegundos<=0 || TimeCurrent()-ultimaRecolocacao>=ReposicionarSegundos);
   int restantes=0;
   for(int i=OrdersTotal()-1;i>=0;i--)
   {
      ulong tk=OrderGetTicket(i);
      if(tk==0 || !OrderSelect(tk) || !MinhaOrdem()) continue;
      ENUM_ORDER_TYPE tp=(ENUM_ORDER_TYPE)OrderGetInteger(ORDER_TYPE);
      int ladoOrdem=(tp==ORDER_TYPE_BUY_STOP?1:(tp==ORDER_TYPE_SELL_STOP?-1:0));
      double p=OrderGetDouble(ORDER_PRICE_OPEN);
      bool apagar=(lado==0 || ladoOrdem!=lado || restantes>=OrdensPorSinal ||
                   (podeRecolocar && MathAbs(p-alvo)>=ReposicionarPontos*_Point));
      if(apagar) negociador.OrderDelete(tk); else restantes++;
   }
   if(lado==0) return;
   int faltam=MathMin(OrdensPorSinal,MaxPosicoes-nPos)-restantes;
   if(faltam<=0) return;
   double v=Contratos;
   for(int k=0;k<faltam;k++)
   {
      bool ok=(lado>0?negociador.BuyStop(v,alvo,_Symbol,0,0,ORDER_TIME_GTC,0,comentarioOrdem)
                     :negociador.SellStop(v,alvo,_Symbol,0,0,ORDER_TIME_GTC,0,comentarioOrdem));
      if(!ok) { estado="Ordem recusada: "+negociador.ResultRetcodeDescription(); break; }
   }
   ultimaRecolocacao=TimeCurrent();
}

//+------------------------------------------------------------------+
// Painel no estilo do video.
void Texto(const string id,const int x,const int y,const string s,const color c,const int tam=9,const string fonte="Consolas")
{
   string n=prefixo+id;
   if(ObjectFind(0,n)<0)
   {
      ObjectCreate(0,n,OBJ_LABEL,0,0,0);
      ObjectSetInteger(0,n,OBJPROP_CORNER,CORNER_LEFT_UPPER);
      ObjectSetInteger(0,n,OBJPROP_SELECTABLE,false);
      ObjectSetInteger(0,n,OBJPROP_HIDDEN,true);
   }
   ObjectSetString(0,n,OBJPROP_FONT,fonte);
   ObjectSetInteger(0,n,OBJPROP_XDISTANCE,PainelX+x); ObjectSetInteger(0,n,OBJPROP_YDISTANCE,PainelY+y);
   ObjectSetInteger(0,n,OBJPROP_FONTSIZE,tam); ObjectSetInteger(0,n,OBJPROP_COLOR,c);
   ObjectSetString(0,n,OBJPROP_TEXT,s);
}
string Moeda(const double v) { return (v>=0?"+":"")+DoubleToString(v,2)+" $"; }
void Painel()
{
   if(!visual || !ExibirPainel) return;
   string bg=prefixo+"BG";
   if(ObjectFind(0,bg)<0)
   {
      ObjectCreate(0,bg,OBJ_RECTANGLE_LABEL,0,0,0);
      ObjectSetInteger(0,bg,OBJPROP_CORNER,CORNER_LEFT_UPPER);
      ObjectSetInteger(0,bg,OBJPROP_BGCOLOR,C'40,36,32');
      ObjectSetInteger(0,bg,OBJPROP_BORDER_TYPE,BORDER_FLAT);
      ObjectSetInteger(0,bg,OBJPROP_COLOR,C'60,56,50');
      ObjectSetInteger(0,bg,OBJPROP_SELECTABLE,false);
      ObjectSetInteger(0,bg,OBJPROP_HIDDEN,true);
      ObjectSetInteger(0,bg,OBJPROP_XSIZE,232); ObjectSetInteger(0,bg,OBJPROP_YSIZE,196);
   }
   ObjectSetInteger(0,bg,OBJPROP_XDISTANCE,PainelX); ObjectSetInteger(0,bg,OBJPROP_YDISTANCE,PainelY);
   double aberto=0; int n=ContarPosicoes(aberto);
   color azul=C'70,170,230', rot=C'150,150,150', verde=C'90,200,90', verm=C'110,110,230';
   Texto("T0",10,12,"+ HFT TRADE V1",azul,10);
   Texto("T1",10,28,"SAR + BANDS | "+StringSubstr(EnumToString(TempoGrafico),7)+" | SET: "+NomeSet,rot,7);
   Texto("A0",14,52,"LUCRO ABERTO",rot,8);  Texto("A1",140,52,Moeda(aberto),aberto>=0?verde:verm,9);
   Texto("B0",14,74,"LUCRO DO DIA",rot,8);  Texto("B1",140,74,Moeda(lucroDia),lucroDia>=0?verde:verm,9);
   Texto("C0",14,96,TotalSoDestaSessao?"LUCRO SESSAO":"LUCRO TOTAL",rot,8);   Texto("C1",140,96,Moeda(lucroTotal),lucroTotal>=0?verde:verm,9);
   Texto("D0",14,118,"POSICOES",rot,8);     Texto("D1",140,118,IntegerToString(n)+(n==1?" aberta":" abertas"),n>0?azul:rot,9);
   bool demo=((ENUM_ACCOUNT_TRADE_MODE)AccountInfoInteger(ACCOUNT_TRADE_MODE)!=ACCOUNT_TRADE_MODE_REAL);
   Texto("G0",14,140,"STOP GAIN",rot,8);
   Texto("G1",140,140,StringFormat("R$ %.0f / %.0f",AlvoReaisPosicao,AlvoReaisCesta),azul,8);
   Texto("E0",14,160,"CONTA",rot,8);        Texto("E1",140,160,demo?"DEMO":"REAL",azul,8);
   Texto("F0",14,178,"#"+IntegerToString(magico)+" | "+estado,C'200,180,110',7);
   ChartRedraw(0);
}
void LimparObjetos() { for(int i=ObjectsTotal(0,0,-1)-1;i>=0;i--) { string n=ObjectName(0,i,0,-1); if(StringFind(n,prefixo)==0) ObjectDelete(0,n); } }

//+------------------------------------------------------------------+
int OnInit()
{
   testador=(bool)MQLInfoInteger(MQL_TESTER);
   minInicio=ConverterHorario(HoraInicio); minFim=ConverterHorario(HoraFim); minZeragem=ConverterHorario(HoraZeragem);
   if(minInicio==-2 || minFim==-2 || minZeragem==-2) { Print("HFT: horario invalido (HH:MM ou 0)."); return INIT_PARAMETERS_INCORRECT; }
   if(SarPasso<=0 || SarMaximo<=0 || BandasPeriodo<2 || BandasDesvio<=0 || Contratos<=0 || DistanciaOrdemPontos<=0 ||
      OrdensPorSinal<1 || MaxPosicoes<1 || ReposicionarPontos<0 || ReposicionarSegundos<0 || VelasStop<1 || FolgaStopPontos<0 ||
      StopMinimoPontos<0 || StopMaximoPontos<0 || StopFixoPontos<=0 || AlvoPontos<0 || AlvoReaisPosicao<0 || AlvoReaisCesta<0 || ProtegerAPartirReais<0 || RecuoMaximoReais<0 || PerdaMaximaDia<0 || GanhoMaximoDia<0)
   { Print("HFT: parametros invalidos."); return INIT_PARAMETERS_INCORRECT; }
   hSAR=iSAR(_Symbol,TempoGrafico,SarPasso,SarMaximo);
   hBB=iBands(_Symbol,TempoGrafico,BandasPeriodo,0,BandasDesvio,PRICE_CLOSE);
   if(hSAR==INVALID_HANDLE || hBB==INVALID_HANDLE) { Print("HFT: falha ao criar indicadores."); return INIT_FAILED; }
   magico=NumeroMagico;
   if(magico<=0)
   {  // numero estavel derivado do nome do set (mesmo nome = mesmo numero)
      ulong h=5381; string nome=NomeSet+"|"+_Symbol;
      for(int i=0;i<StringLen(nome);i++) h=(h*33+(ulong)StringGetCharacter(nome,i))%2147483647;
      magico=(long)(100000+h%900000000);
   }
   comentarioOrdem=StringSubstr(Comentario+" "+NomeSet,0,31);
   inicioSessao=TimeCurrent();
   negociador.SetExpertMagicNumber((ulong)magico);
   negociador.SetDeviationInPoints((ulong)DesvioMaximoPontos);
   negociador.SetTypeFillingBySymbol(_Symbol);
   negociador.LogLevel(LOG_LEVEL_ERRORS);
   prefixo="HFT_"+IntegerToString(magico)+"_";
   PrintFormat("HFT: set '%s', numero magico %I64d",NomeSet,magico);
   if((ENUM_ACCOUNT_MARGIN_MODE)AccountInfoInteger(ACCOUNT_MARGIN_MODE)!=ACCOUNT_MARGIN_MODE_RETAIL_HEDGING)
      Print("ATENCAO: conta NETTING. No video a conta e HEDGING (cada ordem vira uma posicao separada).");
   visual=(!testador || MQLInfoInteger(MQL_VISUAL_MODE));
   if(visual)
   {
      ChartIndicatorAdd(0,0,hSAR); ChartIndicatorAdd(0,0,hBB);
      if(!testador) EventSetTimer(1);
   }
   diaAtual=InicioDia(TimeCurrent());
   LerHistoricoInicial();
   estado=(AmbientePermitido()?"Aguardando":"Bloqueado neste ambiente");
   Painel();
   return INIT_SUCCEEDED;
}
void OnDeinit(const int r)
{
   if(hSAR!=INVALID_HANDLE) IndicatorRelease(hSAR);
   if(hBB!=INVALID_HANDLE) IndicatorRelease(hBB);
   if(visual) { if(!testador) EventKillTimer(); LimparObjetos(); ChartRedraw(0); }
}
void OnTimer() { Painel(); }

void OnTick()
{
   datetime d=InicioDia(TimeCurrent());
   if(d!=diaAtual) { diaAtual=d; lucroDia=0; diaParado=false; }
   if(visual && testador)
   {
      datetime b=iTime(_Symbol,PERIOD_M1,0);
      if(b!=ultimaBarraPainel) { ultimaBarraPainel=b; Painel(); }
   }
   if(!AmbientePermitido()) { estado="Bloqueado neste ambiente"; return; }
   if(!TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) || !MQLInfoInteger(MQL_TRADE_ALLOWED)) { estado="Algotrading desligado"; return; }

   int agora=MinutoAtual();
   if(minZeragem>=0 && agora>=minZeragem) { ApagarPendentes(); FecharPosicoes(); estado="Zeragem"; return; }

   double aberto=0; int nPos=ContarPosicoes(aberto);
   if(!diaParado)
   {
      double dia=lucroDia+aberto;
      if(PerdaMaximaDia>0 && dia<=-PerdaMaximaDia) { diaParado=true; estado="Perda maxima do dia"; }
      if(GanhoMaximoDia>0 && dia>=GanhoMaximoDia) { diaParado=true; estado="Meta do dia"; }
      if(diaParado) { ApagarPendentes(); FecharPosicoes(); return; }
   }
   if(GerenciarCesta(aberto,nPos)) return;
   GerenciarPosicoes();

   int ini=(minInicio<0?0:minInicio), fim=(minFim<0?24*60:minFim);
   bool noHorario=(ini<=fim?(agora>=ini && agora<fim):(agora>=ini || agora<fim));
   if(diaParado || !noHorario) { ApagarPendentes(); if(!diaParado) estado="Fora do horario"; return; }
   GerenciarPendentes(nPos);
   estado=StringFormat("Operando | %d posicoes",nPos);
}
//+------------------------------------------------------------------+
