//+------------------------------------------------------------------+
//| Scalp_WIN_v8_PTBR.mq5                                            |
//| v8.10 - score de fluxo tick a tick + martingale 1-2-4-8 com alvo |
//|         + PROTECAO MENSAL (o mes nao devolve mais que 50% do pico)|
//|         ajustado para fechar o ciclo no lucro + diario CSV de    |
//|         cada operacao.                                           |
//|                                                                  |
//| Correcoes da v7:                                                 |
//|  - operacoes abertas e fechadas entre dois ticks nao eram        |
//|    contabilizadas: o martingale nao subia de nivel (bug critico) |
//|  - lote nao conferia a margem livre                              |
//|  - backtest em "OHLC de M1" gerava sinais falsos: agora o robo   |
//|    detecta e bloqueia                                            |
//|                                                                  |
//| EXPERIMENTAL. Testar no Testador ("todos os ticks baseados em    |
//| ticks reais") e em conta DEMO. Nao ha garantia de resultado.     |
//+------------------------------------------------------------------+
#property version     "8.10"
#property description "Scalp WIN v8: score de fluxo tick a tick + micro-tendencia M1/M5 + VWAP"
#property description "Martingale 1-2-4-8 com alvo ajustado para fechar o ciclo no lucro, com travas de risco"
#property description "Diario CSV detalhado de cada operacao (pasta Common\\Files)"
#include <Trade/Trade.mqh>

//+------------------------------------------------------------------+
enum ENUM_MODO_MG
{
   MG_DESLIGADO=0,     // Desligado (lote fixo)
   MG_RECUPERACAO=1,   // Recuperacao: lote calculado para cobrir o prejuizo do ciclo
   MG_DOBRO=2,         // Sequencia 1-2-4-8: dobra o lote apos perda e ajusta o alvo para fechar o ciclo no lucro
   MG_POSICAO=3        // Dentro da operacao: adiciona 2, 4, 8 contra e fecha a cesta no lucro
};

input group "01 | VOLUME E CUSTOS"
input double Lotes                    = 1;      // Contratos da entrada base
input ulong  NumeroMagico             = 77001;
input double ValorPontoManual         = 0.0;    // R$ por ponto por contrato (0 = automatico; WIN = 0.20)
input double CustoPorContratoReais    = 0.50;   // Custo ida+volta por contrato (R$) - confira na nota de corretagem
input bool   DescontarCustoEstimado   = true;   // true = a corretora NAO lanca o custo no historico do MT5

input group "02 | ALVO, STOP E SAIDAS (em pontos)"
input double AlvoPontos               = 30;
input double StopPontos               = 30;
input bool   AlvoStopPorATR           = false;  // Adapta alvo/stop a volatilidade do M1
input double AlvoATRMult              = 0.50;
input double StopATRMult              = 0.60;
input double AlvoMinPontos            = 20;
input double AlvoMaxPontos            = 60;
input double StopMinPontos            = 20;
input double StopMaxPontos            = 70;
input double BreakEvenPontos          = 0;      // Stop no zero (+custo) apos X pts a favor (0 = desliga)
input double TrailingInicioPontos     = 0;      // Liga o trailing apos X pts a favor (0 = desliga)
input double TrailingDistanciaPontos  = 15;
input bool   SairPorScoreContra       = true;   // Sai antes do stop se o score virar forte contra
input double ScoreSaida               = 40;     // Score contra (0-100) que forca a saida
input int    SaidaMinSeg              = 3;      // Nao sai por score nos primeiros X seg
input int    TempoMaximoSeg           = 90;     // Fecha a operacao apos X seg (0 = desliga)

input group "03 | MARTINGALE / AUMENTO DE POSICAO"
input ENUM_MODO_MG ModoMartingale     = MG_DOBRO;
input int    MGNiveisMax              = 4;      // Niveis apos a entrada base (4 -> 1,2,4,8,16 contratos)
input double MGMultiplicador          = 2.0;    // [Dobro/Posicao] fator do lote (2 = dobra)
input double MGLoteMaximo             = 40;     // Teto de contratos em UMA ordem
input double MGContratosMaxTotal      = 60;     // [Posicao] teto de contratos somados na cesta
input double MGPerdaMaximaCicloReais  = 250;    // Prejuizo maximo aceito em um ciclo (OBRIGATORIO > 0)
input bool   MGRecuperarComLucro      = true;   // Alem de zerar o prejuizo, busca o lucro da entrada base
input double MGPerdaMinimaNivelPct    = 50;     // Perda menor que X% do stop planejado nao sobe nivel (so vai para o alvo)
input double MGAlvoMaxPontos          = 80;     // Teto do alvo ajustado de recuperacao (pts)
input bool   MGSaidaAntecipadaNiveis  = false;  // Permite sair por score/tempo nas operacoes de martingale
input int    MGPausaCicloPerdidoMin   = 3;      // Pausa apos um ciclo encerrado no prejuizo
input int    MaximoCiclosPerdidosDia  = 2;      // Para o dia apos X ciclos perdidos (0 = desliga)
input double MGDistanciaPontos        = 30;     // [Posicao] pts contra a ULTIMA entrada para adicionar
input int    MGIntervaloSeg           = 3;      // [Posicao] intervalo minimo entre adicoes
input bool   MGExigirFluxoAFavor      = true;   // [Posicao] so adiciona quando a agressao parou de ir contra
input double MGAlvoCestaReais         = 0;      // [Posicao] lucro liquido da cesta (0 = mesmo lucro da entrada base)
input double MGStopFinalPontos        = 30;     // [Posicao] stop apos o ultimo nivel, contado da ultima entrada

input group "04 | MOTOR DE SINAL (SCORE -100 a +100)"
input double ScoreEntrada             = 40;     // |score| minimo para entrar (menor = mais entradas)
input int    FluxoRapidoSeg           = 5;      // Janela curta de agressao (seg)
input int    FluxoLentoSeg            = 20;     // Janela longa de agressao (seg)
input double FluxoVolumeMinimo        = 30;     // Contratos agredidos minimos na janela longa
input double FluxoDesequilibrioMin    = 0.12;   // Saldo minimo da agressao curta a favor (0.12 = 56% x 44%)
input bool   ExigirFluxoLentoAFavor   = true;   // A agressao de 20s tambem precisa estar a favor
input bool   VetarAbsorcao            = true;   // Agressao forte SEM o preco andar = absorcao (provavel virada)
input double AbsorcaoAgressaoMin      = 0.40;   // Saldo de agressao considerado forte para a absorcao
input double RecuoPontos              = 0;      // Espera recuo de X pts apos o sinal para entrar melhor (0 = entra direto)
input int    RecuoValidadeSeg         = 8;      // Validade do sinal aguardando recuo
input int    VelocidadeSeg            = 10;     // Janela da velocidade do preco (seg)
input double VelocidadeRefPontos      = 40;     // Deslocamento que vale nota maxima
input int    EMARapidaM1              = 9;
input int    EMALentaM1               = 21;
input int    EMAM5                    = 20;
input double VWAPRefPontos            = 150;    // Distancia da VWAP que vale nota maxima
input double PesoFluxoRapido          = 30;
input double PesoFluxoLento           = 15;
input double PesoVelocidade           = 15;
input double PesoM1                   = 20;
input double PesoM5                   = 10;
input double PesoVWAP                 = 10;
input int    PeriodoATR               = 14;
input double ATRMinimoPontos          = 20;     // Mercado parado demais (0 = desliga)
input double ATRMaximoPontos          = 300;    // Mercado violento demais (0 = desliga)
input double EsticadoATRMult          = 2.5;    // Nao persegue preco a mais de X ATR da EMA lenta (0 = desliga)
input double SpreadMaximoPontos       = 15;     // 0 = desliga
input int    IntervaloEntradasSeg     = 1;      // Intervalo minimo entre entradas

input group "05 | LIMITES DIARIOS (R$)"
input double MetaDiariaReais          = 600;
input double PerdaMaximaDiaReais      = 300;
input double ProtegerLucroAPartirDe   = 300;    // Ativa protecao do lucro do dia (0 = desliga)
input double DevolucaoMaximaPercent   = 40;     // Para se devolver X% do pico do dia
input int    MaximoEntradasDia        = 0;      // 0 = sem limite
input bool   ProtecaoMensal           = true;   // Protege o lucro acumulado do mes
input double ProtecaoMensalAtivaReais = 800;    // Liga quando o lucro do mes chega a R$ X
input double ProtecaoMensalPisoPct    = 50;     // O mes nunca fecha abaixo de X% do seu melhor resultado
input double ProtecaoMensalMinDiaReais= 40;     // Se a folga ate o piso for menor que isso, para ate o proximo mes

input group "06 | HORARIO DO SERVIDOR (HH:MM)"
input string HorarioInicio            = "09:05";
input string HorarioFimEntradas       = "17:30";
input string HorarioEncerramento      = "17:50";
input bool   FecharNoEncerramento     = true;
input string Bloqueio1                = "";     // Ex.: "09:58-10:05" (vazio = desliga)
input string Bloqueio2                = "";
input string Bloqueio3                = "";

input group "07 | DIARIO DE OPERACOES"
input bool   GravarDiario             = true;   // Grava cada operacao em CSV (Terminal\Common\Files)
input string ArquivoDiario            = "SWV8_diario.csv";

input group "08 | TESTADOR"
input bool   BloquearSemTicksReais    = true;   // No Testador, nao opera se a modelagem nao for tick a tick

input group "09 | PAINEL"
input bool   ExibirPainel             = true;
input int    PainelCanto              = 0;      // 0 sup.esq | 1 sup.dir | 2 inf.esq | 3 inf.dir
input int    PainelDistanciaX         = 15;
input int    PainelDistanciaY         = 25;
input int    PainelFonte              = 9;

//+------------------------------------------------------------------+
//| Estado                                                            |
//+------------------------------------------------------------------+
CTrade trade;
int hEmaR=INVALID_HANDLE, hEmaL=INVALID_HANDLE, hEma5=INVALID_HANDLE, hAtr=INVALID_HANDLE;
string prefixoPainel="SWV8_";

int minInicio=0, minFimEntradas=0, minEncerramento=0;
int bloqA[3], bloqB[3];

// Fluxo (buffer proprio de negocios)
long   fbT[];
double fbC[];
double fbV[];
double fbP[];
int    fbIni=0, fbFim=0;
long   ultimoMscLido=0;
int    qtdNoUltimoMsc=0;
double fbUltPx=0.0;
int    fbUltLado=0;
bool   temAgressor=false;
bool   fluxoFallback=false;
long   totalCopiados=0;
long   chamadasOnTick=0;
long   agoraMsc=0;

// Leitura do mercado
bool   leituraOk=false;
double scoreAtual=0, cDRap=0, cDLen=0, cVel=0, cM1=0, cM5=0, cVW=0;
double volJanela=0, volRapido=0, atrPts=0, emaLentaAtual=0;
double compraRap=0, vendaRap=0, compraLen=0, vendaLen=0;

// VWAP
datetime vwapBarra=0;
double   vwapPV=0, vwapVol=0, vwapDia=0;

// Sinal aguardando recuo
int      pendDir=0;
double   pendExtremo=0;
datetime pendTempo=0;

// Operacao em andamento
bool     cestaAberta=false, opPreparada=false, finalizarPendente=false, saidaRecebida=false;
datetime momentoFlat=0;
double   realizadoInicioCesta=0;
double   alvoPtsCesta=0, stopPtsCesta=0, slMelhor=0, perdaPlanejadaCesta=0;
int      nivelPosicao=0;
bool     mgTravado=false;
double   precoUltimaEntrada=0;
datetime ultimaEntrada=0, ultimaAdicao=0, ultimaFalhaModif=0;

// Dados da operacao para o diario
int      opDir=0, opNivel=0;
double   opLote=0, opPrecoEnt=0, opPrecoSaida=0, opMFE=0, opMAE=0;
datetime opHoraEnt=0, opHoraSaida=0;
double   opScore=0, opDRap=0, opDLen=0, opVel=0, opM1=0, opM5=0, opVW=0, opVol=0, opATR=0, opSpread=0;
string   opMotivoRobo="", opMotivoDeal="";
long     contadorOps=0;

// Ciclo de martingale
double cicloSaldo=0;
int    cicloNivel=0;

// Dia
int      diaAtual=-1;
bool     paradoDia=false;
string   motivoParada="";
double   picoDia=0;
datetime pausaAte=0;
int      opsDia=0, ganhosDia=0, perdasDia=0, ciclosPerdidosDia=0, ciclosRecuperadosDia=0;
string   statusTexto="Iniciando", ultimaSaida="-", ultimoSinal="-";
datetime ultimoDiag=0, ultimoPainelTester=0;

// Protecao mensal
double   mesAntesHoje=0, picoMes=0, pisoMes=0, perdaDiaEfetiva=0;
bool     mesTravado=false;

// Verificacao da modelagem do testador
bool     emTestador=false, modelagemChecada=false, modelagemRuim=false;
int      ticksChecagem=0;
datetime inicioChecagem=0;

struct Cesta
{
   int      qtd;
   double   volume;
   double   precoMedio;
   int      direcao;     // 1 compra, -1 venda
   double   flutuante;
   datetime maisAntiga;
   bool     mista;
};

//+------------------------------------------------------------------+
//| Utilitarios                                                       |
//+------------------------------------------------------------------+
double Sgn(const double x)   { return (x>0.0)?1.0:((x<0.0)?-1.0:0.0); }
double Clamp(const double x,const double a,const double b) { return (x<a)?a:((x>b)?b:x); }
double TickSize()
{
   double v=SymbolInfoDouble(_Symbol,SYMBOL_TRADE_TICK_SIZE);
   return (v>0.0)?v:_Point;
}
double TickPts() { return TickSize()/_Point; }
double ArredCima(const double x)  { double t=TickSize(); return NormalizeDouble(MathCeil(x/t-1e-9)*t,_Digits); }
double ArredBaixo(const double x) { double t=TickSize(); return NormalizeDouble(MathFloor(x/t+1e-9)*t,_Digits); }
double PtsCima(const double pts)  { double t=TickPts(); return (t>0)?MathCeil(pts/t-1e-9)*t:pts; }
double NormalizeVolume(double v)
{
   double mn=SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_MIN);
   double mx=SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_MAX);
   double st=SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_STEP);
   if(st<=0.0 || v<mn) return 0.0;
   if(mx>0.0 && v>mx) v=mx;
   v=mn+MathFloor((v-mn)/st+1e-9)*st;
   return NormalizeDouble(v,8);
}
// R$ por 1 PONTO por contrato (WIN: 0,20)
double VPP()
{
   if(ValorPontoManual>0.0) return ValorPontoManual;
   double tv=SymbolInfoDouble(_Symbol,SYMBOL_TRADE_TICK_VALUE);
   double ts=TickSize();
   if(tv<=0.0 || ts<=0.0) return 0.0;
   return tv/ts*_Point;
}
double CustoCt() { return CustoPorContratoReais; }
int MinutoDoDia(const datetime t) { MqlDateTime d; TimeToStruct(t,d); return d.hour*60+d.min; }
string Aparar(string s) { StringTrimLeft(s); StringTrimRight(s); return s; }
int ParseHHMM(const string texto)
{
   string p[];
   if(StringSplit(Aparar(texto),':',p)!=2) return -1;
   int h=(int)StringToInteger(Aparar(p[0])), m=(int)StringToInteger(Aparar(p[1]));
   if(h<0 || h>23 || m<0 || m>59) return -1;
   return h*60+m;
}
bool ParseJanela(const string texto,int &a,int &b)
{
   a=-1; b=-1;
   string t=Aparar(texto);
   if(t=="") return true;
   string p[];
   if(StringSplit(t,'-',p)!=2) return false;
   a=ParseHHMM(p[0]); b=ParseHHMM(p[1]);
   return (a>=0 && b>=0);
}
bool EmJanela(const int m,const int a,const int b)
{
   if(a<0 || b<0) return false;
   if(a<=b) return (m>=a && m<b);
   return (m>=a || m<b);
}
bool LerBuffer(const int h,const int buf,const int shift,double &v)
{
   double x[1];
   if(h==INVALID_HANDLE || CopyBuffer(h,buf,shift,1,x)!=1) return false;
   v=x[0];
   return (v!=EMPTY_VALUE);
}
datetime InicioDoDia()
{
   MqlDateTime d; TimeToStruct(TimeCurrent(),d);
   d.hour=0; d.min=0; d.sec=0;
   return StructToTime(d);
}
// Numero com virgula decimal (abre direto no Excel em portugues)
string N(const double x,const int dig)
{
   string s=DoubleToString(x,dig);
   StringReplace(s,".",",");
   return s;
}
string NomeModoMG()
{
   if(ModoMartingale==MG_RECUPERACAO) return "recuperacao";
   if(ModoMartingale==MG_DOBRO)       return "dobro";
   if(ModoMartingale==MG_POSICAO)     return "posicao";
   return "desligado";
}

//+------------------------------------------------------------------+
//| Posicoes e historico                                              |
//+------------------------------------------------------------------+
bool IsOurPosition(const ulong ticket)
{
   if(!PositionSelectByTicket(ticket)) return false;
   return (PositionGetString(POSITION_SYMBOL)==_Symbol && (ulong)PositionGetInteger(POSITION_MAGIC)==NumeroMagico);
}
bool LerCesta(Cesta &c)
{
   c.qtd=0; c.volume=0; c.precoMedio=0; c.direcao=0; c.flutuante=0; c.maisAntiga=0; c.mista=false;
   double soma=0;
   for(int i=PositionsTotal()-1;i>=0;--i)
   {
      ulong tk=PositionGetTicket(i);
      if(!IsOurPosition(tk)) continue;
      int d=(PositionGetInteger(POSITION_TYPE)==POSITION_TYPE_BUY)?1:-1;
      if(c.direcao==0) c.direcao=d; else if(c.direcao!=d) c.mista=true;
      double v=PositionGetDouble(POSITION_VOLUME);
      c.volume+=v;
      soma+=v*PositionGetDouble(POSITION_PRICE_OPEN);
      c.flutuante+=PositionGetDouble(POSITION_PROFIT)+PositionGetDouble(POSITION_SWAP);
      datetime t=(datetime)PositionGetInteger(POSITION_TIME);
      if(c.maisAntiga==0 || t<c.maisAntiga) c.maisAntiga=t;
      c.qtd++;
   }
   if(c.volume>0) c.precoMedio=soma/c.volume;
   return (c.qtd>0);
}
void FecharTudo(const string motivo)
{
   ultimaSaida=motivo+" ("+TimeToString(TimeCurrent(),TIME_SECONDS)+")";
   if(opMotivoRobo=="") opMotivoRobo=motivo;
   for(int i=PositionsTotal()-1;i>=0;--i)
   {
      ulong tk=PositionGetTicket(i);
      if(IsOurPosition(tk))
         if(!trade.PositionClose(tk)) Print("Erro ao fechar ",tk,": ",trade.ResultRetcodeDescription());
   }
}
// Resultado realizado do dia (liquido de custos)
datetime cacheRealSeg=0; double cacheReal=0;
double RealizedTodayCalc()
{
   if(!HistorySelect(InicioDoDia(),TimeCurrent()+60)) return 0.0;
   double total=0;
   int n=HistoryDealsTotal();
   for(int i=0;i<n;i++)
   {
      ulong tk=HistoryDealGetTicket(i);
      if(HistoryDealGetString(tk,DEAL_SYMBOL)!=_Symbol) continue;
      if((ulong)HistoryDealGetInteger(tk,DEAL_MAGIC)!=NumeroMagico) continue;
      ENUM_DEAL_TYPE ty=(ENUM_DEAL_TYPE)HistoryDealGetInteger(tk,DEAL_TYPE);
      if(ty!=DEAL_TYPE_BUY && ty!=DEAL_TYPE_SELL) continue;
      total+=HistoryDealGetDouble(tk,DEAL_PROFIT)+HistoryDealGetDouble(tk,DEAL_SWAP)
            +HistoryDealGetDouble(tk,DEAL_COMMISSION)+HistoryDealGetDouble(tk,DEAL_FEE);
      ENUM_DEAL_ENTRY e=(ENUM_DEAL_ENTRY)HistoryDealGetInteger(tk,DEAL_ENTRY);
      if(DescontarCustoEstimado && e!=DEAL_ENTRY_IN)
         total-=CustoCt()*HistoryDealGetDouble(tk,DEAL_VOLUME);
   }
   return total;
}
double RealizedToday()
{
   datetime s=TimeCurrent();
   if(s==cacheRealSeg) return cacheReal;
   cacheRealSeg=s;
   cacheReal=RealizedTodayCalc();
   return cacheReal;
}
int EntradasHoje()
{
   if(!HistorySelect(InicioDoDia(),TimeCurrent()+60)) return 0;
   int n=0, t=HistoryDealsTotal();
   for(int i=0;i<t;i++)
   {
      ulong tk=HistoryDealGetTicket(i);
      if(HistoryDealGetString(tk,DEAL_SYMBOL)!=_Symbol) continue;
      if((ulong)HistoryDealGetInteger(tk,DEAL_MAGIC)!=NumeroMagico) continue;
      if((ENUM_DEAL_ENTRY)HistoryDealGetInteger(tk,DEAL_ENTRY)==DEAL_ENTRY_IN) n++;
   }
   return n;
}
double FlutuanteLiquido(const Cesta &c)
{
   return c.flutuante-(DescontarCustoEstimado?CustoCt()*c.volume:0.0);
}

//+------------------------------------------------------------------+
//| Persistencia do ciclo (sobrevive a reinicio do terminal)          |
//+------------------------------------------------------------------+
string GV(const string s) { return "SWV8_"+IntegerToString((long)NumeroMagico)+"_"+_Symbol+"_"+s; }
void SalvarEstado()
{
   if(emTestador) return;
   GlobalVariableSet(GV("dia"),diaAtual);
   GlobalVariableSet(GV("saldo"),cicloSaldo);
   GlobalVariableSet(GV("nivel"),cicloNivel);
   GlobalVariableSet(GV("ciclosPerd"),ciclosPerdidosDia);
}
void CarregarEstado()
{
   if(emTestador) return;
   if(!GlobalVariableCheck(GV("dia"))) return;
   if((int)GlobalVariableGet(GV("dia"))!=diaAtual) return;
   cicloSaldo=GlobalVariableGet(GV("saldo"));
   cicloNivel=(int)GlobalVariableGet(GV("nivel"));
   ciclosPerdidosDia=(int)GlobalVariableGet(GV("ciclosPerd"));
   Print("Ciclo de martingale restaurado: saldo R$ ",DoubleToString(cicloSaldo,2)," nivel ",cicloNivel);
}

//+------------------------------------------------------------------+
//| FLUXO: le TODOS os negocios (CopyTicksRange), nao so o ultimo tick|
//+------------------------------------------------------------------+
int JanelaMaxSeg()
{
   int j=FluxoLentoSeg;
   if(FluxoRapidoSeg>j) j=FluxoRapidoSeg;
   if(VelocidadeSeg>j) j=VelocidadeSeg;
   return j+5;
}
void FbAdd(const long t,const double c,const double v,const double p)
{
   int cap=ArraySize(fbT);
   if(fbFim>=cap)
   {
      if(fbIni>0 && fbIni>=cap/2)
      {
         int n=fbFim-fbIni;
         for(int i=0;i<n;i++) { fbT[i]=fbT[fbIni+i]; fbC[i]=fbC[fbIni+i]; fbV[i]=fbV[fbIni+i]; fbP[i]=fbP[fbIni+i]; }
         fbIni=0; fbFim=n;
      }
      else
      {
         int nc=cap+8192;
         ArrayResize(fbT,nc); ArrayResize(fbC,nc); ArrayResize(fbV,nc); ArrayResize(fbP,nc);
      }
   }
   fbT[fbFim]=t; fbC[fbFim]=c; fbV[fbFim]=v; fbP[fbFim]=p; fbFim++;
}
void FbPodar(const long limite)
{
   while(fbIni<fbFim && fbT[fbIni]<limite) fbIni++;
   if(fbIni>=fbFim) { fbIni=0; fbFim=0; }
}
void FbSomar(const int seg,double &compra,double &venda)
{
   compra=0; venda=0;
   long lim=agoraMsc-(long)seg*1000;
   for(int i=fbFim-1;i>=fbIni && fbT[i]>=lim;i--) { compra+=fbC[i]; venda+=fbV[i]; }
}
double FbPrecoHa(const int seg)
{
   long lim=agoraMsc-(long)seg*1000;
   double p=0;
   for(int i=fbFim-1;i>=fbIni && fbT[i]>=lim;i--) p=fbP[i];
   return p;
}
void RegistrarNegocio(const MqlTick &t)
{
   double px=(t.last>0.0)?t.last:(t.bid+t.ask)/2.0;
   if(px<=0.0) return;
   double vol=(t.volume_real>0.0)?t.volume_real:(double)t.volume;
   if(vol<=0.0) vol=1.0;
   bool c=((t.flags&TICK_FLAG_BUY)!=0);
   bool v=((t.flags&TICK_FLAG_SELL)!=0);
   if(c!=v) temAgressor=true;
   else
   {
      // Sem agressor informado: regra do tick (sobe = compra, cai = venda, igual = repete o lado)
      c=false; v=false;
      if(fbUltPx>0.0 && px>fbUltPx) c=true;
      else if(fbUltPx>0.0 && px<fbUltPx) v=true;
      else if(fbUltLado>0) c=true;
      else if(fbUltLado<0) v=true;
   }
   fbUltPx=px;
   if(c) fbUltLado=1; else if(v) fbUltLado=-1;
   FbAdd(t.time_msc,c?vol:0.0,v?vol:0.0,px);
}
void ColetarTicks(const MqlTick &atual)
{
   chamadasOnTick++;
   if(!fluxoFallback)
   {
      MqlTick tk[];
      long desde=(ultimoMscLido>0)?ultimoMscLido:(atual.time_msc-(long)JanelaMaxSeg()*1000);
      if(desde<0) desde=0;
      int n=CopyTicksRange(_Symbol,tk,COPY_TICKS_TRADE,(ulong)desde,(ulong)atual.time_msc);
      if(n>0)
      {
         int pular=(ultimoMscLido>0)?qtdNoUltimoMsc:0;
         for(int i=0;i<n;i++)
         {
            if(pular>0 && tk[i].time_msc==ultimoMscLido) { pular--; continue; }
            RegistrarNegocio(tk[i]);
            totalCopiados++;
         }
         long ultimo=tk[n-1].time_msc;
         int q=0;
         for(int i=n-1;i>=0 && tk[i].time_msc==ultimo;i--) q++;
         ultimoMscLido=ultimo;
         qtdNoUltimoMsc=q;
      }
      if(totalCopiados==0 && chamadasOnTick>500)
      {
         fluxoFallback=true;
         Print("AVISO: historico de negocios indisponivel. Fluxo passa a ser aproximado pelo tick atual.");
      }
      if(!fluxoFallback) return;
   }
   if(atual.time_msc<=ultimoMscLido) return;
   ultimoMscLido=atual.time_msc;
   MqlTick t=atual;
   if((t.flags&(TICK_FLAG_LAST|TICK_FLAG_VOLUME|TICK_FLAG_BUY|TICK_FLAG_SELL))==0)
   { t.volume=0; t.volume_real=0; t.last=0; }   // so cotacao: conta 1 tick pela regra do tick
   RegistrarNegocio(t);
}

//+------------------------------------------------------------------+
//| Testador: detecta modelagem inadequada (OHLC de M1 / pontos de    |
//| controle). Nessas modelagens o fluxo e a velocidade sao falsos e  |
//| o robo entra sempre no topo/fundo do candle.                      |
//+------------------------------------------------------------------+
void ChecarModelagem()
{
   if(!emTestador || modelagemChecada) return;
   datetime agora=TimeCurrent();
   int m=MinutoDoDia(agora);
   if(m<minInicio || m>=minFimEntradas) return;
   if(inicioChecagem==0) inicioChecagem=agora;
   ticksChecagem++;
   if(ticksChecagem<120) return;
   long seg=(long)(agora-inicioChecagem);
   modelagemChecada=true;
   // ticks reais do WIN: centenas por minuto. OHLC de M1: 4 por minuto.
   if(seg>120 && ticksChecagem/(seg/60.0)<20.0)
   {
      modelagemRuim=true;
      Print("ERRO DE MODELAGEM: ",ticksChecagem," ticks em ",seg," s (",DoubleToString(ticksChecagem/(seg/60.0),1),
            " por minuto). Este robo le o fluxo tick a tick. Use 'Todos os ticks baseados em ticks reais'.");
   }
   else Print("Modelagem do testador ok: ",DoubleToString(ticksChecagem/MathMax(seg/60.0,0.01),0)," ticks por minuto.");
}

//+------------------------------------------------------------------+
//| VWAP do dia (M1 fechados + candle corrente)                       |
//+------------------------------------------------------------------+
void AtualizarVWAP()
{
   datetime barra=iTime(_Symbol,PERIOD_M1,0);
   if(barra<=0) return;
   if(barra!=vwapBarra)
   {
      MqlDateTime d; TimeToStruct(barra,d); d.hour=0; d.min=0; d.sec=0;
      datetime ini=StructToTime(d);
      vwapPV=0; vwapVol=0;
      if(barra>ini)
      {
         MqlRates r[];
         int n=CopyRates(_Symbol,PERIOD_M1,ini,barra-1,r);
         for(int i=0;i<n;i++)
         {
            double v=(r[i].real_volume>0)?(double)r[i].real_volume:(double)r[i].tick_volume;
            vwapPV+=(r[i].high+r[i].low+r[i].close)/3.0*v;
            vwapVol+=v;
         }
      }
      vwapBarra=barra;
   }
   double pv=vwapPV, vo=vwapVol;
   MqlRates cur[];
   if(CopyRates(_Symbol,PERIOD_M1,0,1,cur)==1)
   {
      double v=(cur[0].real_volume>0)?(double)cur[0].real_volume:(double)cur[0].tick_volume;
      pv+=(cur[0].high+cur[0].low+cur[0].close)/3.0*v;
      vo+=v;
   }
   vwapDia=(vo>0)?pv/vo:0.0;
}

//+------------------------------------------------------------------+
//| ANALISE: score de -100 (venda forte) a +100 (compra forte)        |
//+------------------------------------------------------------------+
void Analisar(const MqlTick &tick)
{
   leituraOk=false;
   agoraMsc=(tick.time_msc>ultimoMscLido)?tick.time_msc:ultimoMscLido;
   FbPodar(agoraMsc-(long)JanelaMaxSeg()*1000);

   FbSomar(FluxoRapidoSeg,compraRap,vendaRap);
   FbSomar(FluxoLentoSeg,compraLen,vendaLen);
   volRapido=compraRap+vendaRap;
   volJanela=compraLen+vendaLen;
   cDRap=(volRapido>0)?(compraRap-vendaRap)/volRapido:0.0;
   cDLen=(volJanela>0)?(compraLen-vendaLen)/volJanela:0.0;

   double mid=(tick.bid+tick.ask)/2.0;
   double pxNeg=(fbUltPx>0)?fbUltPx:mid;
   double p0=FbPrecoHa(VelocidadeSeg);
   cVel=(p0>0 && VelocidadeRefPontos>0)?Clamp((pxNeg-p0)/_Point/VelocidadeRefPontos,-1,1):0.0;

   double er0,er1,el0,e50,e51,atr;
   if(!LerBuffer(hEmaR,0,0,er0) || !LerBuffer(hEmaR,0,1,er1) || !LerBuffer(hEmaL,0,0,el0) ||
      !LerBuffer(hEma5,0,0,e50) || !LerBuffer(hEma5,0,1,e51) || !LerBuffer(hAtr,0,1,atr)) return;
   atrPts=atr/_Point;
   emaLentaAtual=el0;
   cM1=(Sgn(er0-el0)+Sgn(er0-er1)+Sgn(mid-er0))/3.0;
   cM5=(Sgn(mid-e50)+Sgn(e50-e51))/2.0;
   cVW=(vwapDia>0 && VWAPRefPontos>0)?Clamp((mid-vwapDia)/_Point/VWAPRefPontos,-1,1):0.0;

   double pesoVW=(vwapDia>0)?PesoVWAP:0.0;
   double sw=PesoFluxoRapido+PesoFluxoLento+PesoVelocidade+PesoM1+PesoM5+pesoVW;
   if(sw<=0) return;
   scoreAtual=100.0*(PesoFluxoRapido*cDRap+PesoFluxoLento*cDLen+PesoVelocidade*cVel+
                     PesoM1*cM1+PesoM5*cM5+pesoVW*cVW)/sw;
   leituraOk=true;
}
string ResumoLeitura()
{
   return "score "+DoubleToString(scoreAtual,0)+
          " | agr"+IntegerToString(FluxoRapidoSeg)+"s "+DoubleToString(cDRap*100,0)+
          " | agr"+IntegerToString(FluxoLentoSeg)+"s "+DoubleToString(cDLen*100,0)+
          " | vel "+DoubleToString(cVel*100,0)+
          " | M1 "+DoubleToString(cM1*100,0)+" | M5 "+DoubleToString(cM5*100,0)+
          " | VWAP "+DoubleToString(cVW*100,0)+
          " | vol "+DoubleToString(volJanela,0)+" ct | ATR "+DoubleToString(atrPts,0);
}
int SinalEntrada(const MqlTick &tick,string &motivo)
{
   if(!leituraOk) { motivo="Aguardando indicadores"; return 0; }
   if(volJanela<FluxoVolumeMinimo) { motivo="Fluxo fraco ("+DoubleToString(volJanela,0)+" ct em "+IntegerToString(FluxoLentoSeg)+"s)"; return 0; }
   if(MathAbs(scoreAtual)<ScoreEntrada) { motivo="Lendo mercado: score "+DoubleToString(scoreAtual,0); return 0; }
   int dir=(scoreAtual>0)?1:-1;
   if(cDRap*dir<FluxoDesequilibrioMin) { motivo="Score "+DoubleToString(scoreAtual,0)+", aguardando agressao confirmar"; return 0; }
   if(ExigirFluxoLentoAFavor && cDLen*dir<=0) { motivo="Agressao de "+IntegerToString(FluxoLentoSeg)+"s ainda contra"; return 0; }
   if(VetarAbsorcao && cDRap*dir>=AbsorcaoAgressaoMin && cVel*dir<=0)
   { motivo="Absorcao: agressao forte sem o preco andar"; return 0; }
   double mid=(tick.bid+tick.ask)/2.0;
   if(EsticadoATRMult>0 && atrPts>0 && dir*(mid-emaLentaAtual)/_Point>EsticadoATRMult*atrPts)
   { motivo="Preco esticado, nao persegue"; return 0; }
   return dir;
}
bool FiltroVolatilidade()
{
   if(atrPts<=0) { statusTexto="Aguardando ATR"; return false; }
   if(ATRMinimoPontos>0 && atrPts<ATRMinimoPontos) { statusTexto="Mercado parado (ATR "+DoubleToString(atrPts,0)+")"; return false; }
   if(ATRMaximoPontos>0 && atrPts>ATRMaximoPontos) { statusTexto="Volatilidade extrema (ATR "+DoubleToString(atrPts,0)+")"; return false; }
   return true;
}

//+------------------------------------------------------------------+
//| Alvo, stop e LOTE (martingale)                                    |
//+------------------------------------------------------------------+
void CalcAlvoStop(double &alvo,double &stop)
{
   alvo=AlvoPontos; stop=StopPontos;
   if(AlvoStopPorATR && atrPts>0)
   {
      alvo=Clamp(atrPts*AlvoATRMult,AlvoMinPontos,AlvoMaxPontos);
      stop=Clamp(atrPts*StopATRMult,StopMinPontos,StopMaxPontos);
   }
   alvo=PtsCima(alvo); stop=PtsCima(stop);
}
bool MGSequencia() { return (ModoMartingale==MG_RECUPERACAO || ModoMartingale==MG_DOBRO); }
double Deficit()   { return MathMax(0.0,-cicloSaldo); }
// Quanto ainda se pode perder sem estourar o ciclo nem o dia
double FolgaRisco()
{
   double f=1e12;
   if(perdaDiaEfetiva>0) f=perdaDiaEfetiva+RealizedToday();
   if(ModoMartingale!=MG_DESLIGADO && MGPerdaMaximaCicloReais>0) f=MathMin(f,MGPerdaMaximaCicloReais-Deficit());
   return f;
}
double LoteDesejado(const double alvo)
{
   double vpp=VPP();
   double v=Lotes;
   if(ModoMartingale==MG_DOBRO && cicloNivel>0)
      v=Lotes*MathPow(MGMultiplicador,cicloNivel);
   if(ModoMartingale==MG_RECUPERACAO && Deficit()>0.01)
   {
      double ganhoCt=alvo*vpp-CustoCt();
      if(ganhoCt<=0) return 0;
      double metaR=Deficit()+(MGRecuperarComLucro?Lotes*ganhoCt:0.0);
      v=MathMax(Lotes,MathCeil(metaR/ganhoCt-1e-9));
   }
   if(ModoMartingale!=MG_DESLIGADO) v=MathMin(v,MGLoteMaximo);
   return NormalizeVolume(v);
}
// Alvo (pts) que, com este lote, devolve o prejuizo do ciclo + o lucro base, ja descontado o custo
double AlvoRecuperacao(const double alvoBase,const double vol)
{
   if(!MGSequencia() || Deficit()<=0.01 || vol<=0) return alvoBase;
   double vpp=VPP();
   if(vpp<=0) return alvoBase;
   double lucroBase=MGRecuperarComLucro?Lotes*(alvoBase*vpp-CustoCt()):0.0;
   double pts=PtsCima((Deficit()+lucroBase+CustoCt()*vol)/(vol*vpp));
   if(pts<2*TickPts()) pts=2*TickPts();
   if(MGAlvoMaxPontos>0 && pts>MGAlvoMaxPontos) pts=PtsCima(MGAlvoMaxPontos);
   return pts;
}
double LoteLimitadoRisco(double v,const double stop)
{
   double perdaCt=stop*VPP()+CustoCt();
   if(perdaCt>0)
   {
      double vmax=MathFloor(FolgaRisco()/perdaCt+1e-9);
      if(v>vmax) v=vmax;
   }
   return NormalizeVolume(v);
}
// Limita o lote a margem livre (evita ordens recusadas como no backtest)
double LoteLimitadoMargem(double v,const int dir,const double preco)
{
   double m=0;
   if(!OrderCalcMargin((dir>0)?ORDER_TYPE_BUY:ORDER_TYPE_SELL,_Symbol,1.0,preco,m) || m<=0) return v;
   double livre=AccountInfoDouble(ACCOUNT_MARGIN_FREE)*0.95;
   double vmax=MathFloor(livre/m+1e-9);
   if(v>vmax) v=vmax;
   return NormalizeVolume(v);
}
void Pausar(const int minutos)
{
   if(minutos<=0) return;
   datetime ate=TimeCurrent()+minutos*60;
   if(ate>pausaAte) pausaAte=ate;
}
void AbandonarCiclo(const string motivo)
{
   ciclosPerdidosDia++;
   Print("CICLO PERDIDO (R$ ",DoubleToString(cicloSaldo,2),", nivel ",cicloNivel,"): ",motivo);
   cicloSaldo=0; cicloNivel=0;
   SalvarEstado();
   Pausar(MGPausaCicloPerdidoMin);
}

//+------------------------------------------------------------------+
//| Diario de operacoes                                               |
//+------------------------------------------------------------------+
void GravarLinhaDiario(const double r,const string motivo,const double ptsRes,const long dur)
{
   if(!GravarDiario) return;
   int h=FileOpen(ArquivoDiario,FILE_READ|FILE_WRITE|FILE_CSV|FILE_ANSI|FILE_COMMON|FILE_SHARE_READ,';');
   if(h==INVALID_HANDLE) { Print("Nao foi possivel abrir o diario ",ArquivoDiario,": ",GetLastError()); return; }
   if(FileSize(h)==0)
      FileWrite(h,"op","data","hora_entrada","hora_saida","duracao_s","direcao","contratos","modo_mg","nivel",
                "preco_entrada","preco_saida","alvo_pts","stop_pts","resultado_pts","resultado_rs","motivo_saida",
                "mfe_pts","mae_pts","score","agressao_5s_pct","agressao_20s_pct","velocidade_pct","m1_pct","m5_pct","vwap_pct",
                "volume_20s","atr_pts","spread_pts","ciclo_rs_apos","nivel_ciclo_apos","dia_rs_apos");
   FileSeek(h,0,SEEK_END);
   FileWrite(h,IntegerToString(contadorOps),TimeToString(opHoraEnt,TIME_DATE),TimeToString(opHoraEnt,TIME_SECONDS),
             TimeToString(opHoraSaida,TIME_SECONDS),IntegerToString(dur),(opDir>0)?"COMPRA":"VENDA",N(opLote,0),NomeModoMG(),
             IntegerToString(opNivel),N(opPrecoEnt,_Digits),N(opPrecoSaida,_Digits),N(alvoPtsCesta,0),N(stopPtsCesta,0),
             N(ptsRes,0),N(r,2),motivo,N(opMFE,0),N(opMAE,0),N(opScore,0),N(opDRap*100,0),N(opDLen*100,0),N(opVel*100,0),
             N(opM1*100,0),N(opM5*100,0),N(opVW*100,0),N(opVol,0),N(opATR,0),N(opSpread,0),
             N(cicloSaldo,2),IntegerToString(cicloNivel),N(RealizedTodayCalc(),2));
   FileClose(h);
}
string MotivoSaidaFinal(const double ptsRes)
{
   if(opMotivoRobo!="") return opMotivoRobo;
   if(opMotivoDeal!="") return opMotivoDeal;
   if(ptsRes>=alvoPtsCesta-TickPts()) return "alvo";
   if(ptsRes<=-stopPtsCesta+TickPts()) return "stop";
   return "servidor";
}
void FinalizarCesta(const double r)
{
   opsDia++;
   contadorOps++;
   if(r>0.005) ganhosDia++; else if(r<-0.005) perdasDia++;
   if(opHoraSaida==0) opHoraSaida=TimeCurrent();
   if(opPrecoSaida<=0) opPrecoSaida=(opDir>0)?SymbolInfoDouble(_Symbol,SYMBOL_BID):SymbolInfoDouble(_Symbol,SYMBOL_ASK);
   double ptsRes=(opPrecoEnt>0)?opDir*(opPrecoSaida-opPrecoEnt)/_Point:0.0;
   string motivo=MotivoSaidaFinal(ptsRes);
   long dur=(long)(opHoraSaida-opHoraEnt);

   string evento="";
   if(MGSequencia())
   {
      cicloSaldo+=r;
      bool perdaRelevante=(r<0 && -r>=perdaPlanejadaCesta*MGPerdaMinimaNivelPct/100.0);
      if(perdaRelevante) cicloNivel++;
      if(cicloSaldo>=-0.005)
      {
         if(cicloNivel>0 || opNivel>0) { ciclosRecuperadosDia++; evento=" | CICLO RECUPERADO"; }
         cicloSaldo=0; cicloNivel=0;
      }
      else if(cicloNivel>MGNiveisMax) { evento=" | niveis esgotados"; AbandonarCiclo("niveis esgotados"); }
      SalvarEstado();
   }
   else if(ModoMartingale==MG_POSICAO && nivelPosicao>0)
   {
      if(r<-0.005)
      {
         ciclosPerdidosDia++;
         evento=" | CESTA MARTINGALE PERDIDA";
         Pausar(MGPausaCicloPerdidoMin);
      }
      else { ciclosRecuperadosDia++; evento=" | CESTA MARTINGALE RECUPERADA"; }
   }
   double dia=RealizedTodayCalc();
   Print("OP #",contadorOps," ",(opDir>0)?"COMPRA ":"VENDA ",DoubleToString(opLote,0),"ct nivel ",opNivel,
         " | ",dur,"s | ",DoubleToString(ptsRes,0)," pts | R$ ",DoubleToString(r,2)," | ",motivo,
         " | MFE ",DoubleToString(opMFE,0)," MAE ",DoubleToString(opMAE,0),
         " | entrada: score ",DoubleToString(opScore,0)," agr5s ",DoubleToString(opDRap*100,0)," agr20s ",DoubleToString(opDLen*100,0),
         " vel ",DoubleToString(opVel*100,0),
         " | ciclo R$ ",DoubleToString(cicloSaldo,2)," nivel ",cicloNivel," | dia R$ ",DoubleToString(dia,2),evento);
   GravarLinhaDiario(r,motivo,ptsRes,dur);
   opPreparada=false;
}

//+------------------------------------------------------------------+
//| Envio de ordens e SL/TP                                           |
//+------------------------------------------------------------------+
bool RetcodeOk(const uint rc) { return (rc==TRADE_RETCODE_DONE || rc==TRADE_RETCODE_DONE_PARTIAL || rc==TRADE_RETCODE_PLACED); }
bool EnviarMercado(const int dir,const double vol,const double sl,const double tp,const string cmt)
{
   bool ok=(dir>0)?trade.Buy(vol,_Symbol,0.0,sl,tp,cmt):trade.Sell(vol,_Symbol,0.0,sl,tp,cmt);
   uint rc=trade.ResultRetcode();
   if((!ok || !RetcodeOk(rc)) && rc==TRADE_RETCODE_INVALID_STOPS)
   {
      // Alguns servidores recusam SL/TP na ordem a mercado: envia sem e grava logo depois
      ok=(dir>0)?trade.Buy(vol,_Symbol,0.0,0.0,0.0,cmt):trade.Sell(vol,_Symbol,0.0,0.0,0.0,cmt);
      rc=trade.ResultRetcode();
   }
   ok=ok && RetcodeOk(rc);
   if(!ok) Print("Falha no envio (",rc,"): ",trade.ResultRetcodeDescription());
   return ok;
}
void AplicarSLTP(const Cesta &c,const double sl,const double tp,const MqlTick &tick)
{
   if(TimeCurrent()-ultimaFalhaModif<2) return;
   double nivel=(double)SymbolInfoInteger(_Symbol,SYMBOL_TRADE_STOPS_LEVEL)*_Point;
   double s=sl, t=tp;
   if(c.direcao>0) { if(s>=tick.bid-nivel) s=0; if(t<=tick.bid+nivel) t=0; }
   else            { if(s<=tick.ask+nivel) s=0; if(t>=tick.ask-nivel) t=0; }
   double meio=TickSize()/2.0;
   for(int i=PositionsTotal()-1;i>=0;--i)
   {
      ulong tk=PositionGetTicket(i);
      if(!IsOurPosition(tk)) continue;
      double csl=PositionGetDouble(POSITION_SL), ctp=PositionGetDouble(POSITION_TP);
      double ns=(s>0)?s:csl, nt=(t>0)?t:ctp;
      if(MathAbs(csl-ns)<meio && MathAbs(ctp-nt)<meio) continue;
      if(!trade.PositionModify(tk,ns,nt))
      {
         Print("Falha ao gravar SL/TP ",tk,": ",trade.ResultRetcodeDescription());
         ultimaFalhaModif=TimeCurrent();
         return;
      }
   }
}
// [Posicao] distancia do stop de emergencia a partir da ultima entrada
double DistStopPosicao(const int nivel)
{
   int restantes=MGNiveisMax-nivel;
   if(mgTravado || restantes<0) restantes=0;
   return restantes*MGDistanciaPontos+MGStopFinalPontos;
}
double LucroBaseReais(const double alvoBase) { return Lotes*(alvoBase*VPP()-CustoCt()); }
double AlvoPtsPosicao(const double volume)
{
   double vpp=VPP();
   if(vpp<=0 || volume<=0) return alvoPtsCesta;
   double alvoR=(MGAlvoCestaReais>0)?MGAlvoCestaReais:LucroBaseReais(AlvoPontos);
   double pts=PtsCima((alvoR+CustoCt()*volume)/(vpp*volume));
   if(pts<2*TickPts()) pts=2*TickPts();
   return pts;
}

//+------------------------------------------------------------------+
//| Gestao da operacao aberta                                         |
//+------------------------------------------------------------------+
void Gerenciar(const Cesta &c,const MqlTick &tick)
{
   int d=c.direcao;
   datetime agora=TimeCurrent();
   double px=(d>0)?tick.bid:tick.ask;
   double favorPts=d*(px-c.precoMedio)/_Point;
   double flutLiq=FlutuanteLiquido(c);
   long idade=(long)(agora-c.maisAntiga);
   bool emAumento=(ModoMartingale==MG_POSICAO);

   // 1) trava em R$ do ciclo
   if(ModoMartingale!=MG_DESLIGADO && MGPerdaMaximaCicloReais>0 && flutLiq-Deficit()<=-MGPerdaMaximaCicloReais)
   { FecharTudo("perda maxima do ciclo"); return; }

   // 2) niveis de saida
   double tp,sl;
   if(emAumento)
   {
      double ptsAlvo=(nivelPosicao>0)?AlvoPtsPosicao(c.volume):alvoPtsCesta;
      double ref=(precoUltimaEntrada>0)?precoUltimaEntrada:c.precoMedio;
      tp=(d>0)?ArredCima(c.precoMedio+ptsAlvo*_Point):ArredBaixo(c.precoMedio-ptsAlvo*_Point);
      sl=(d>0)?ArredBaixo(ref-DistStopPosicao(nivelPosicao)*_Point):ArredCima(ref+DistStopPosicao(nivelPosicao)*_Point);
   }
   else
   {
      tp=(d>0)?ArredCima(c.precoMedio+alvoPtsCesta*_Point):ArredBaixo(c.precoMedio-alvoPtsCesta*_Point);
      sl=(d>0)?ArredBaixo(c.precoMedio-stopPtsCesta*_Point):ArredCima(c.precoMedio+stopPtsCesta*_Point);
      double vpp=VPP();
      if(BreakEvenPontos>0 && favorPts>=BreakEvenPontos && vpp>0)
      {
         double custoPts=CustoCt()/vpp+TickPts();
         double be=(d>0)?ArredCima(c.precoMedio+custoPts*_Point):ArredBaixo(c.precoMedio-custoPts*_Point);
         if(slMelhor==0 || (d>0 && be>slMelhor) || (d<0 && be<slMelhor)) slMelhor=be;
      }
      if(TrailingInicioPontos>0 && favorPts>=TrailingInicioPontos)
      {
         double tr=(d>0)?ArredBaixo(px-TrailingDistanciaPontos*_Point):ArredCima(px+TrailingDistanciaPontos*_Point);
         if(slMelhor==0 || (d>0 && tr>slMelhor) || (d<0 && tr<slMelhor)) slMelhor=tr;
      }
      if(slMelhor>0) sl=(d>0)?MathMax(sl,slMelhor):MathMin(sl,slMelhor);
   }
   if((d>0 && px>=tp) || (d<0 && px<=tp)) { FecharTudo("alvo"); return; }
   if((d>0 && px<=sl) || (d<0 && px>=sl)) { FecharTudo("stop"); return; }
   AplicarSLTP(c,sl,tp,tick);

   // 3) saidas antecipadas
   //    - modo posicao: so com lucro (no prejuizo quem decide e o martingale)
   //    - modos de sequencia: nos niveis de martingale a operacao vai ate o alvo ajustado ou o stop
   bool podeSairCedo=true;
   if(emAumento && flutLiq<0) podeSairCedo=false;
   if(MGSequencia() && opNivel>0 && !MGSaidaAntecipadaNiveis) podeSairCedo=false;
   if(SairPorScoreContra && podeSairCedo && leituraOk && idade>=SaidaMinSeg && scoreAtual*d<=-ScoreSaida)
   { FecharTudo("score virou contra ("+DoubleToString(scoreAtual,0)+")"); return; }
   if(TempoMaximoSeg>0 && podeSairCedo && idade>=TempoMaximoSeg)
   { FecharTudo("tempo maximo"); return; }

   statusTexto=((d>0)?"COMPRADO ":"VENDIDO ")+DoubleToString(c.volume,0)+" ct | "+DoubleToString(favorPts,0)+" pts | R$ "+DoubleToString(flutLiq,2);

   // 4) martingale dentro da operacao: adiciona contra (1 -> +2 -> +4 -> +8)
   if(!emAumento || mgTravado || nivelPosicao>=MGNiveisMax) return;
   double contra=(d>0)?(precoUltimaEntrada-tick.ask)/_Point:(tick.bid-precoUltimaEntrada)/_Point;
   if(precoUltimaEntrada<=0 || contra<MGDistanciaPontos) return;
   if(agora-ultimaAdicao<MGIntervaloSeg) return;
   if(MGExigirFluxoAFavor && cDRap*d<0) { statusTexto="Martingale: aguardando agressao parar de ir contra"; return; }
   double preco=(d>0)?tick.ask:tick.bid;
   double vm=Lotes*MathPow(MGMultiplicador,nivelPosicao+1);
   vm=MathMin(vm,MGLoteMaximo);
   vm=MathMin(vm,MGContratosMaxTotal-c.volume);
   vm=LoteLimitadoMargem(NormalizeVolume(vm),d,preco);
   if(vm<=0) { mgTravado=true; Print("Martingale posicao travado: sem contratos/margem para o proximo nivel"); return; }
   double nv=c.volume+vm;
   double novoMedio=(c.precoMedio*c.volume+preco*vm)/nv;
   double slProj=preco-d*DistStopPosicao(nivelPosicao+1)*_Point;
   double perdaProj=nv*MathAbs(novoMedio-slProj)/_Point*VPP()+CustoCt()*nv;
   double limite=MathMin((MGPerdaMaximaCicloReais>0)?MGPerdaMaximaCicloReais:1e12,FolgaRisco());
   if(perdaProj>limite)
   {
      mgTravado=true;
      Print("Martingale posicao travado: perda projetada R$ ",DoubleToString(perdaProj,2)," > limite R$ ",DoubleToString(limite,2));
      return;
   }
   double ptsAlvoNovo=AlvoPtsPosicao(nv);
   double tpN=(d>0)?ArredCima(novoMedio+ptsAlvoNovo*_Point):ArredBaixo(novoMedio-ptsAlvoNovo*_Point);
   double slN=(d>0)?ArredBaixo(slProj):ArredCima(slProj);
   if(EnviarMercado(d,vm,slN,tpN,(d>0)?"SWV8_MG_C":"SWV8_MG_V"))
   {
      nivelPosicao++;
      opNivel=nivelPosicao;
      opLote=nv;
      precoUltimaEntrada=(trade.ResultPrice()>0)?trade.ResultPrice():preco;
      ultimaAdicao=agora;
      Print("Martingale posicao nivel ",nivelPosicao,": +",DoubleToString(vm,0)," ct a ",DoubleToString(precoUltimaEntrada,_Digits),
            " | total ",DoubleToString(nv,0)," ct | medio ",DoubleToString(novoMedio,_Digits),
            " | alvo ",DoubleToString(ptsAlvoNovo,0)," pts do medio | ",ResumoLeitura());
   }
}

//+------------------------------------------------------------------+
//| Dia                                                               |
//+------------------------------------------------------------------+
void Parar(const string motivo)
{
   paradoDia=true; motivoParada=motivo;
   Print("Robo parado ate o proximo dia: ",motivo," | operacoes ",opsDia," ganhos ",ganhosDia," perdas ",perdasDia,
         " | ciclos recuperados ",ciclosRecuperadosDia," perdidos ",ciclosPerdidosDia);
}
// Resultado do mes ate ontem e o melhor fechamento diario do mes.
// A perda permitida hoje e limitada para que o mes nao caia abaixo do piso.
void AtualizarMes()
{
   perdaDiaEfetiva=PerdaMaximaDiaReais;
   mesAntesHoje=0; picoMes=0; pisoMes=0; mesTravado=false;
   MqlDateTime d; TimeToStruct(TimeCurrent(),d);
   d.day=1; d.hour=0; d.min=0; d.sec=0;
   datetime iniMes=StructToTime(d);
   datetime iniHoje=InicioDoDia();
   if(iniHoje>iniMes && HistorySelect(iniMes,iniHoje-1))
   {
      double acc=0;
      int diaAnt=-1;
      int n=HistoryDealsTotal();
      for(int i=0;i<n;i++)
      {
         ulong tk=HistoryDealGetTicket(i);
         if(HistoryDealGetString(tk,DEAL_SYMBOL)!=_Symbol) continue;
         if((ulong)HistoryDealGetInteger(tk,DEAL_MAGIC)!=NumeroMagico) continue;
         ENUM_DEAL_TYPE ty=(ENUM_DEAL_TYPE)HistoryDealGetInteger(tk,DEAL_TYPE);
         if(ty!=DEAL_TYPE_BUY && ty!=DEAL_TYPE_SELL) continue;
         MqlDateTime dd; TimeToStruct((datetime)HistoryDealGetInteger(tk,DEAL_TIME),dd);
         if(diaAnt!=-1 && dd.day_of_year!=diaAnt && acc>picoMes) picoMes=acc;   // fechamento do dia anterior
         diaAnt=dd.day_of_year;
         acc+=HistoryDealGetDouble(tk,DEAL_PROFIT)+HistoryDealGetDouble(tk,DEAL_SWAP)
             +HistoryDealGetDouble(tk,DEAL_COMMISSION)+HistoryDealGetDouble(tk,DEAL_FEE);
         if(DescontarCustoEstimado && (ENUM_DEAL_ENTRY)HistoryDealGetInteger(tk,DEAL_ENTRY)!=DEAL_ENTRY_IN)
            acc-=CustoCt()*HistoryDealGetDouble(tk,DEAL_VOLUME);
      }
      if(acc>picoMes) picoMes=acc;
      mesAntesHoje=acc;
   }
   if(!ProtecaoMensal || picoMes<ProtecaoMensalAtivaReais) return;
   pisoMes=picoMes*ProtecaoMensalPisoPct/100.0;
   double folga=mesAntesHoje-pisoMes;
   if(folga<ProtecaoMensalMinDiaReais) { mesTravado=true; return; }
   if(perdaDiaEfetiva<=0 || folga<perdaDiaEfetiva) perdaDiaEfetiva=folga;
}
void VerificarNovoDia()
{
   MqlDateTime dt; TimeToStruct(TimeCurrent(),dt);
   int chave=dt.year*1000+dt.day_of_year;
   if(chave==diaAtual) return;
   diaAtual=chave;
   paradoDia=false; motivoParada=""; picoDia=0; pausaAte=0;
   opsDia=0; ganhosDia=0; perdasDia=0; ciclosPerdidosDia=0; ciclosRecuperadosDia=0;
   cicloSaldo=0; cicloNivel=0; pendDir=0;
   ultimaSaida="-";
   cacheRealSeg=0;
   AtualizarMes();
   if(mesTravado)
      Print("PROTECAO MENSAL: mes em R$ ",DoubleToString(mesAntesHoje,2)," (melhor R$ ",DoubleToString(picoMes,2),
            ", piso R$ ",DoubleToString(pisoMes,2),"). Sem operacoes ate o proximo mes.");
   else if(perdaDiaEfetiva<PerdaMaximaDiaReais)
      Print("Protecao mensal: perda maxima de hoje reduzida para R$ ",DoubleToString(perdaDiaEfetiva,2),
            " (mes R$ ",DoubleToString(mesAntesHoje,2),", piso R$ ",DoubleToString(pisoMes,2),")");
}

//+------------------------------------------------------------------+
//| Painel                                                            |
//+------------------------------------------------------------------+
void Rotulo(const string id,const string texto,const int y,const color cor,const int fonte=0)
{
   string nome=prefixoPainel+id;
   if(ObjectFind(0,nome)<0)
   {
      if(!ObjectCreate(0,nome,OBJ_LABEL,0,0,0)) return;
      ObjectSetInteger(0,nome,OBJPROP_CORNER,(ENUM_BASE_CORNER)PainelCanto);
      ObjectSetInteger(0,nome,OBJPROP_ANCHOR,(PainelCanto==1 || PainelCanto==3)?ANCHOR_RIGHT_UPPER:ANCHOR_LEFT_UPPER);
      ObjectSetInteger(0,nome,OBJPROP_XDISTANCE,PainelDistanciaX+12);
      ObjectSetInteger(0,nome,OBJPROP_SELECTABLE,false);
      ObjectSetInteger(0,nome,OBJPROP_HIDDEN,true);
      ObjectSetString(0,nome,OBJPROP_FONT,"Consolas");
   }
   ObjectSetInteger(0,nome,OBJPROP_YDISTANCE,PainelDistanciaY+y);
   ObjectSetInteger(0,nome,OBJPROP_FONTSIZE,(fonte>0)?fonte:PainelFonte);
   ObjectSetInteger(0,nome,OBJPROP_COLOR,cor);
   ObjectSetString(0,nome,OBJPROP_TEXT,texto);
}
void DesenharPainel()
{
   if(!ExibirPainel) return;
   if(emTestador && !MQLInfoInteger(MQL_VISUAL_MODE)) return;
   string fundo=prefixoPainel+"FUNDO";
   if(ObjectFind(0,fundo)<0)
   {
      if(!ObjectCreate(0,fundo,OBJ_RECTANGLE_LABEL,0,0,0)) return;
      ObjectSetInteger(0,fundo,OBJPROP_CORNER,(ENUM_BASE_CORNER)PainelCanto);
      ObjectSetInteger(0,fundo,OBJPROP_XDISTANCE,PainelDistanciaX);
      ObjectSetInteger(0,fundo,OBJPROP_YDISTANCE,PainelDistanciaY);
      ObjectSetInteger(0,fundo,OBJPROP_XSIZE,450);
      ObjectSetInteger(0,fundo,OBJPROP_YSIZE,350);
      ObjectSetInteger(0,fundo,OBJPROP_BGCOLOR,C'20,24,32');
      ObjectSetInteger(0,fundo,OBJPROP_COLOR,C'60,70,90');
      ObjectSetInteger(0,fundo,OBJPROP_BORDER_TYPE,BORDER_FLAT);
      ObjectSetInteger(0,fundo,OBJPROP_SELECTABLE,false);
      ObjectSetInteger(0,fundo,OBJPROP_HIDDEN,true);
   }
   Cesta c; LerCesta(c);
   double realizado=RealizedToday();
   double flut=FlutuanteLiquido(c);
   double total=realizado+(c.qtd>0?flut:0.0);
   double acerto=(opsDia>0)?100.0*ganhosDia/opsDia:0.0;

   string estado; color cor=clrLimeGreen;
   if(modelagemRuim) { estado="MODELAGEM DO TESTADOR INADEQUADA (use ticks reais)"; cor=clrTomato; }
   else if(paradoDia) { estado="PARADO: "+motivoParada; cor=clrTomato; }
   else if(TimeCurrent()<pausaAte) { estado="PAUSA ate "+TimeToString(pausaAte,TIME_MINUTES); cor=clrOrange; }
   else estado=statusTexto;

   string lado=(scoreAtual>=ScoreEntrada)?"COMPRA":((scoreAtual<=-ScoreEntrada)?"VENDA":"neutro");
   double pc=(volRapido>0)?100.0*compraRap/volRapido:50.0;
   double pl=(volJanela>0)?100.0*compraLen/volJanela:50.0;

   double alvo,stop; CalcAlvoStop(alvo,stop);
   double prox=LoteDesejado(alvo);
   double alvoProx=AlvoRecuperacao(alvo,prox);

   int y=8;
   Rotulo("T","SCALP WIN v8.1 | FLUXO + MARTINGALE "+NomeModoMG(),y,clrWhite,PainelFonte+2); y+=24;
   Rotulo("S","Status: "+estado,y,cor); y+=20;
   Rotulo("SC","Score: "+DoubleToString(scoreAtual,0)+"  ("+lado+", gatilho "+DoubleToString(ScoreEntrada,0)+")",y,
          scoreAtual>0?clrDeepSkyBlue:(scoreAtual<0?clrTomato:clrSilver),PainelFonte+1); y+=20;
   Rotulo("FX","Agressao compra: "+IntegerToString(FluxoRapidoSeg)+"s "+DoubleToString(pc,0)+"%  |  "+
          IntegerToString(FluxoLentoSeg)+"s "+DoubleToString(pl,0)+"%  ("+DoubleToString(volJanela,0)+" ct)",y,clrSilver); y+=18;
   Rotulo("CP","Vel "+DoubleToString(cVel*100,0)+" | M1 "+DoubleToString(cM1*100,0)+" | M5 "+DoubleToString(cM5*100,0)+
          " | VWAP "+DoubleToString(cVW*100,0)+" | ATR "+DoubleToString(atrPts,0),y,clrSilver); y+=18;
   Rotulo("FO","Fonte do fluxo: "+(fluxoFallback?"aproximado (tick atual)":(temAgressor?"agressao real (todos os negocios)":"regra do tick")),y,clrGray); y+=22;
   Rotulo("R","Realizado: R$ "+DoubleToString(realizado,2)+"   Aberto: R$ "+DoubleToString(c.qtd>0?flut:0.0,2),y,realizado>=0?clrLimeGreen:clrTomato); y+=18;
   Rotulo("TT","Total do dia: R$ "+DoubleToString(total,2)+"   (pico R$ "+DoubleToString(picoDia,2)+")",y,total>=0?clrLimeGreen:clrTomato,PainelFonte+1); y+=20;
   double falta=MetaDiariaReais-total;
   Rotulo("M",(MetaDiariaReais<=0)?"Meta desligada":(falta<=0?"META ATINGIDA":"Meta R$ "+DoubleToString(MetaDiariaReais,0)+": faltam R$ "+DoubleToString(falta,2)+
          "  | Perda max hoje R$ "+DoubleToString(perdaDiaEfetiva,0)),y,clrGold); y+=18;
   double mesTotal=mesAntesHoje+total;
   Rotulo("MES","Mes: R$ "+DoubleToString(mesTotal,2)+"  (melhor R$ "+DoubleToString(MathMax(picoMes,mesTotal),2)+")"+
          ((pisoMes>0)?"  | piso R$ "+DoubleToString(pisoMes,2):"")+(mesTravado?"  TRAVADO":""),y,mesTotal>=0?clrLimeGreen:clrTomato); y+=18;
   Rotulo("OP","Operacoes: "+IntegerToString(opsDia)+"  Ganhos: "+IntegerToString(ganhosDia)+"  Perdas: "+IntegerToString(perdasDia)+
          "  Acerto: "+DoubleToString(acerto,1)+"%",y,clrWhite); y+=18;
   Rotulo("AS","Proxima: "+DoubleToString(prox,0)+" ct | alvo "+DoubleToString(alvoProx,0)+" pts | stop "+DoubleToString(stop,0)+" pts",y,clrWhite); y+=20;
   string mg="Martingale: desligado";
   if(MGSequencia())
      mg="Ciclo: R$ "+DoubleToString(cicloSaldo,2)+" | nivel "+IntegerToString(cicloNivel)+"/"+IntegerToString(MGNiveisMax)+
         " | recuperados "+IntegerToString(ciclosRecuperadosDia)+" | perdidos "+IntegerToString(ciclosPerdidosDia);
   else if(ModoMartingale==MG_POSICAO)
      mg="Martingale posicao: nivel "+IntegerToString(c.qtd>0?nivelPosicao:0)+"/"+IntegerToString(MGNiveisMax)+(mgTravado?" (travado)":"")+
         " | recuperadas "+IntegerToString(ciclosRecuperadosDia)+" | perdidas "+IntegerToString(ciclosPerdidosDia);
   Rotulo("MG",mg,y,clrOrange); y+=18;
   Rotulo("US","Ultima saida: "+ultimaSaida,y,clrSilver); y+=18;
   Rotulo("SI","Ultimo sinal: "+ultimoSinal,y,clrGray,PainelFonte-1);
   ChartRedraw(0);
}

//+------------------------------------------------------------------+
//| Eventos                                                           |
//+------------------------------------------------------------------+
int OnInit()
{
   emTestador=(MQLInfoInteger(MQL_TESTER)!=0);
   if(Lotes<=0 || AlvoPontos<=0 || StopPontos<=0 || ScoreEntrada<=0 || ScoreEntrada>100 ||
      FluxoRapidoSeg<1 || FluxoLentoSeg<FluxoRapidoSeg || VelocidadeSeg<1 ||
      EMARapidaM1<1 || EMALentaM1<=EMARapidaM1 || EMAM5<2 || PeriodoATR<2 ||
      AlvoMinPontos<=0 || AlvoMaxPontos<AlvoMinPontos || StopMinPontos<=0 || StopMaxPontos<StopMinPontos ||
      DevolucaoMaximaPercent<=0 || DevolucaoMaximaPercent>100 || IntervaloEntradasSeg<0 || RecuoPontos<0 ||
      MGPerdaMinimaNivelPct<0 || MGPerdaMinimaNivelPct>100 ||
      ProtecaoMensalPisoPct<0 || ProtecaoMensalPisoPct>=100 || ProtecaoMensalAtivaReais<0)
   {
      Print("Parametros invalidos.");
      return INIT_PARAMETERS_INCORRECT;
   }
   if(ModoMartingale!=MG_DESLIGADO &&
      (MGPerdaMaximaCicloReais<=0 || MGNiveisMax<1 || MGNiveisMax>10 || MGLoteMaximo<Lotes ||
       MGMultiplicador<1.0 || (ModoMartingale==MG_POSICAO && (MGDistanciaPontos<=0 || MGStopFinalPontos<=0 || MGContratosMaxTotal<Lotes))))
   {
      Print("Martingale: perda maxima do ciclo deve ser > 0, niveis 1 a 10, lote maximo >= Lotes, multiplicador >= 1, distancias > 0.");
      return INIT_PARAMETERS_INCORRECT;
   }
   if(ModoMartingale!=MG_DESLIGADO && PerdaMaximaDiaReais<=0)
   {
      Print("Com martingale ligado, PerdaMaximaDiaReais e obrigatoria.");
      return INIT_PARAMETERS_INCORRECT;
   }
   minInicio=ParseHHMM(HorarioInicio);
   minFimEntradas=ParseHHMM(HorarioFimEntradas);
   minEncerramento=ParseHHMM(HorarioEncerramento);
   if(minInicio<0 || minFimEntradas<0 || minEncerramento<0 || minInicio>=minFimEntradas || minFimEntradas>minEncerramento)
   {
      Print("Horarios invalidos. Use HH:MM e Inicio < FimEntradas <= Encerramento.");
      return INIT_PARAMETERS_INCORRECT;
   }
   string bl[3]; bl[0]=Bloqueio1; bl[1]=Bloqueio2; bl[2]=Bloqueio3;
   for(int i=0;i<3;i++)
      if(!ParseJanela(bl[i],bloqA[i],bloqB[i]))
      {
         Print("Janela de bloqueio invalida: '",bl[i],"'. Use HH:MM-HH:MM.");
         return INIT_PARAMETERS_INCORRECT;
      }

   hEmaR=iMA(_Symbol,PERIOD_M1,EMARapidaM1,0,MODE_EMA,PRICE_CLOSE);
   hEmaL=iMA(_Symbol,PERIOD_M1,EMALentaM1,0,MODE_EMA,PRICE_CLOSE);
   hEma5=iMA(_Symbol,PERIOD_M5,EMAM5,0,MODE_EMA,PRICE_CLOSE);
   hAtr =iATR(_Symbol,PERIOD_M1,PeriodoATR);
   if(hEmaR==INVALID_HANDLE || hEmaL==INVALID_HANDLE || hEma5==INVALID_HANDLE || hAtr==INVALID_HANDLE)
      return INIT_FAILED;

   trade.SetExpertMagicNumber(NumeroMagico);
   trade.SetTypeFillingBySymbol(_Symbol);
   trade.SetDeviationInPoints(20);

   ArrayResize(fbT,8192); ArrayResize(fbC,8192); ArrayResize(fbV,8192); ArrayResize(fbP,8192);

   VerificarNovoDia();
   CarregarEstado();

   ENUM_ACCOUNT_MARGIN_MODE mm=(ENUM_ACCOUNT_MARGIN_MODE)AccountInfoInteger(ACCOUNT_MARGIN_MODE);
   double alvo,stop; CalcAlvoStop(alvo,stop);
   double vpp=VPP();
   Print("=== Scalp WIN v8 | Conta ",(mm==ACCOUNT_MARGIN_MODE_RETAIL_HEDGING?"HEDGE":"NETTING"),
         " | R$/ponto/contrato=",DoubleToString(vpp,4),
         " | Lotes=",DoubleToString(Lotes,0)," | alvo ",DoubleToString(alvo,0)," pts (R$ ",DoubleToString(Lotes*(alvo*vpp-CustoCt()),2)," liq.)",
         " | stop ",DoubleToString(stop,0)," pts (R$ ",DoubleToString(Lotes*(stop*vpp+CustoCt()),2),")",
         " | martingale ",NomeModoMG(),
         " | meta +",DoubleToString(MetaDiariaReais,0)," / perda -",DoubleToString(PerdaMaximaDiaReais,0)," ===");
   if(vpp<=0) Print("ATENCAO: valor do ponto indisponivel. Preencha ValorPontoManual (WIN = 0.20).");
   if(GravarDiario) Print("Diario de operacoes: <Terminal>\\Common\\Files\\",ArquivoDiario);

   if(ExibirPainel && !emTestador) EventSetTimer(1);
   DesenharPainel();
   return INIT_SUCCEEDED;
}
void OnDeinit(const int reason)
{
   EventKillTimer();
   SalvarEstado();
   ObjectsDeleteAll(0,prefixoPainel);
   ChartRedraw(0);
   if(hEmaR!=INVALID_HANDLE) IndicatorRelease(hEmaR);
   if(hEmaL!=INVALID_HANDLE) IndicatorRelease(hEmaL);
   if(hEma5!=INVALID_HANDLE) IndicatorRelease(hEma5);
   if(hAtr!=INVALID_HANDLE)  IndicatorRelease(hAtr);
}
void OnTimer() { DesenharPainel(); }

void OnTradeTransaction(const MqlTradeTransaction &trans,const MqlTradeRequest &request,const MqlTradeResult &result)
{
   if(trans.type!=TRADE_TRANSACTION_DEAL_ADD || trans.symbol!=_Symbol) return;
   if(!HistoryDealSelect(trans.deal)) return;
   if((ulong)HistoryDealGetInteger(trans.deal,DEAL_MAGIC)!=NumeroMagico) return;
   cacheRealSeg=0;   // forca recalculo do realizado
   ENUM_DEAL_ENTRY e=(ENUM_DEAL_ENTRY)HistoryDealGetInteger(trans.deal,DEAL_ENTRY);
   double preco=HistoryDealGetDouble(trans.deal,DEAL_PRICE);
   if(e==DEAL_ENTRY_IN)
   {
      if(opPrecoEnt<=0) opPrecoEnt=preco;
      return;
   }
   saidaRecebida=true;
   opPrecoSaida=preco;
   opHoraSaida=(datetime)HistoryDealGetInteger(trans.deal,DEAL_TIME);
   ENUM_DEAL_REASON rs=(ENUM_DEAL_REASON)HistoryDealGetInteger(trans.deal,DEAL_REASON);
   if(rs==DEAL_REASON_TP) opMotivoDeal="alvo";
   else if(rs==DEAL_REASON_SL) opMotivoDeal="stop";
   else if(rs==DEAL_REASON_SO) opMotivoDeal="stop out (margem)";
}

void Diagnostico()
{
   datetime agora=TimeCurrent();
   if(agora-ultimoDiag<300) return;
   ultimoDiag=agora;
   Print("[Diag] ",(paradoDia?"PARADO: "+motivoParada:statusTexto)," | ",ResumoLeitura(),
         " | ciclo R$ ",DoubleToString(cicloSaldo,2)," nivel ",cicloNivel);
}

// Registra os dados de uma operacao nova (chamado logo apos o envio)
void PrepararOperacao(const int dir,const double vol,const double alvo,const double stop,const double spread)
{
   opDir=dir; opLote=vol; opNivel=MGSequencia()?cicloNivel:0;
   opPrecoEnt=(trade.ResultPrice()>0)?trade.ResultPrice():0.0;
   opPrecoSaida=0; opMFE=0; opMAE=0;
   opHoraEnt=TimeCurrent(); opHoraSaida=0;
   opScore=scoreAtual; opDRap=cDRap; opDLen=cDLen; opVel=cVel; opM1=cM1; opM5=cM5; opVW=cVW;
   opVol=volJanela; opATR=atrPts; opSpread=spread;
   opMotivoRobo=""; opMotivoDeal="";
   alvoPtsCesta=alvo; stopPtsCesta=stop;
   perdaPlanejadaCesta=vol*(stop*VPP()+CustoCt());
   opPreparada=true;
}

void OnTick()
{
   MqlTick tick;
   if(!SymbolInfoTick(_Symbol,tick) || tick.ask<=0 || tick.bid<=0) return;
   datetime agora=TimeCurrent();
   VerificarNovoDia();
   ChecarModelagem();
   ColetarTicks(tick);
   AtualizarVWAP();
   Analisar(tick);
   Diagnostico();
   if(emTestador && MQLInfoInteger(MQL_VISUAL_MODE) && agora!=ultimoPainelTester)
   { ultimoPainelTester=agora; DesenharPainel(); }

   Cesta c;
   bool temCesta=LerCesta(c);

   // 1) abertura / encerramento da operacao
   if(temCesta && !cestaAberta)
   {
      // posicao que o robo nao viu abrir (reinicio do terminal ou ordem aceita depois)
      cestaAberta=true;
      saidaRecebida=false;
      slMelhor=0;
      if(!opPreparada)
      {
         realizadoInicioCesta=RealizedTodayCalc();
         double a,s; CalcAlvoStop(a,s);
         nivelPosicao=0; mgTravado=false;
         precoUltimaEntrada=c.precoMedio;
         PrepararOperacao(c.direcao,c.volume,a,s,(tick.ask-tick.bid)/_Point);
         opPrecoEnt=c.precoMedio;
      }
   }
   else if(!temCesta && cestaAberta)
   {
      cestaAberta=false;
      finalizarPendente=true;
      momentoFlat=agora;
   }
   if(temCesta && opPrecoEnt>0)
   {
      double px=(c.direcao>0)?tick.bid:tick.ask;
      double f=c.direcao*(px-opPrecoEnt)/_Point;
      if(f>opMFE) opMFE=f;
      if(f<opMAE) opMAE=f;
   }
   if(finalizarPendente && (saidaRecebida || agora-momentoFlat>=3))
   {
      finalizarPendente=false;
      saidaRecebida=false;
      cacheRealSeg=0;
      FinalizarCesta(RealizedTodayCalc()-realizadoInicioCesta);
   }

   // 2) limites do dia (realizado + aberto)
   double realizado=RealizedToday();
   double total=realizado+(temCesta?FlutuanteLiquido(c):0.0);
   if(total>picoDia) picoDia=total;
   if(!paradoDia)
   {
      if(mesTravado) Parar("protecao mensal: mes travado em R$ "+DoubleToString(mesAntesHoje,2));
      else if(perdaDiaEfetiva>0 && total<=-perdaDiaEfetiva) Parar("perda maxima do dia (R$ "+DoubleToString(total,2)+")");
      else if(MetaDiariaReais>0 && total>=MetaDiariaReais) Parar("META DO DIA ATINGIDA (R$ "+DoubleToString(total,2)+")");
      else if(ProtegerLucroAPartirDe>0 && picoDia>=ProtegerLucroAPartirDe && total<=picoDia*(1.0-DevolucaoMaximaPercent/100.0))
         Parar("protecao do lucro (pico R$ "+DoubleToString(picoDia,2)+")");
      else if(MaximoCiclosPerdidosDia>0 && ciclosPerdidosDia>=MaximoCiclosPerdidosDia)
         Parar(IntegerToString(ciclosPerdidosDia)+" ciclos perdidos");
   }
   if(paradoDia)
   {
      if(temCesta) FecharTudo("limite do dia");
      return;
   }

   // 3) horario
   int m=MinutoDoDia(agora);
   if(FecharNoEncerramento && (m>=minEncerramento || m<minInicio))
   {
      if(temCesta) FecharTudo("fim do horario");
      statusTexto="FORA DO HORARIO";
      return;
   }

   // 4) operacao aberta
   if(temCesta)
   {
      if(c.mista) { FecharTudo("posicao mista"); return; }
      Gerenciar(c,tick);
      return;
   }

   // 5) novas entradas
   if(finalizarPendente || cestaAberta) return;
   if(emTestador && BloquearSemTicksReais && (modelagemRuim || !modelagemChecada))
   { statusTexto=modelagemRuim?"Modelagem do testador inadequada":"Verificando modelagem do testador"; return; }
   if(m<minInicio || m>=minFimEntradas) { statusTexto="Fora da janela de entradas"; return; }
   for(int b=0;b<3;b++)
      if(EmJanela(m,bloqA[b],bloqB[b])) { statusTexto="Horario bloqueado"; return; }
   if(agora<pausaAte) { statusTexto="Pausa"; return; }
   if(agora-ultimaEntrada<IntervaloEntradasSeg) return;
   if(MaximoEntradasDia>0 && EntradasHoje()>=MaximoEntradasDia) { statusTexto="Limite de entradas do dia"; return; }
   double spread=(tick.ask-tick.bid)/_Point;
   if(SpreadMaximoPontos>0 && spread>SpreadMaximoPontos) { statusTexto="Spread alto"; return; }
   if(VPP()<=0) { statusTexto="Valor do ponto indisponivel"; return; }
   if(!FiltroVolatilidade()) return;

   // 5a) sinal (com espera opcional de recuo para nao comprar no topo / vender no fundo)
   double mid=(tick.bid+tick.ask)/2.0;
   int dir=0;
   if(RecuoPontos>0 && pendDir!=0)
   {
      if(agora-pendTempo>RecuoValidadeSeg || scoreAtual*pendDir<ScoreEntrada*0.5 || cDLen*pendDir<0)
         pendDir=0;
      else
      {
         if((pendDir>0 && mid>pendExtremo) || (pendDir<0 && mid<pendExtremo)) pendExtremo=mid;
         if(pendDir*(pendExtremo-mid)/_Point>=RecuoPontos && cDRap*pendDir>=0) { dir=pendDir; pendDir=0; }
         else { statusTexto="Sinal de "+((pendDir>0)?"COMPRA":"VENDA")+": aguardando recuo"; return; }
      }
   }
   if(dir==0)
   {
      string motivo="";
      dir=SinalEntrada(tick,motivo);
      if(dir==0) { statusTexto=motivo; return; }
      if(RecuoPontos>0)
      {
         pendDir=dir; pendExtremo=mid; pendTempo=agora;
         statusTexto="Sinal de "+((dir>0)?"COMPRA":"VENDA")+": aguardando recuo";
         return;
      }
   }

   // 5b) lote e alvo
   double alvo,stop; CalcAlvoStop(alvo,stop);
   double stopEnvio=(ModoMartingale==MG_POSICAO)?(MGNiveisMax*MGDistanciaPontos+MGStopFinalPontos):stop;
   double preco=(dir>0)?tick.ask:tick.bid;
   double desejado=LoteDesejado(alvo);
   double vol=LoteLimitadoRisco(desejado,stopEnvio);
   vol=LoteLimitadoMargem(vol,dir,preco);
   if(MGSequencia() && Deficit()>0.01)
   {
      bool insuficiente=(ModoMartingale==MG_DOBRO)?(vol<desejado):(vol<Lotes);
      if(insuficiente)
      {
         AbandonarCiclo("sem margem de risco/garantia para "+DoubleToString(desejado,0)+" ct (disponivel "+DoubleToString(vol,0)+")");
         return;
      }
   }
   if(vol<=0) { statusTexto="Sem margem de risco/garantia"; return; }
   double alvoEnt=AlvoRecuperacao(alvo,vol);

   double sl=(dir>0)?ArredBaixo(preco-stopEnvio*_Point):ArredCima(preco+stopEnvio*_Point);
   double tp=(dir>0)?ArredCima(preco+alvoEnt*_Point):ArredBaixo(preco-alvoEnt*_Point);

   realizadoInicioCesta=RealizedTodayCalc();
   nivelPosicao=0; mgTravado=false; slMelhor=0;
   saidaRecebida=false;

   string cmt=(dir>0)?"SWV8_C":"SWV8_V";
   if(MGSequencia() && cicloNivel>0) cmt=cmt+"_N"+IntegerToString(cicloNivel);
   if(EnviarMercado(dir,vol,sl,tp,cmt))
   {
      ultimaEntrada=agora;
      ultimaAdicao=agora;
      precoUltimaEntrada=(trade.ResultPrice()>0)?trade.ResultPrice():preco;
      PrepararOperacao(dir,vol,alvoEnt,stop,spread);
      // CORRECAO v8: marca a operacao como aberta JA AQUI. Antes, se o alvo/stop fosse atingido
      // antes do proximo tick, o robo nunca via a posicao e o martingale nao subia de nivel.
      uint rc=trade.ResultRetcode();
      if(rc==TRADE_RETCODE_DONE || rc==TRADE_RETCODE_DONE_PARTIAL) cestaAberta=true;
      ultimoSinal=((dir>0)?"C ":"V ")+DoubleToString(vol,0)+"ct "+TimeToString(agora,TIME_SECONDS)+" | "+ResumoLeitura();
      Print("ENTRADA ",(dir>0)?"COMPRA ":"VENDA ",DoubleToString(vol,0)," ct | alvo ",DoubleToString(alvoEnt,0),
            " stop ",DoubleToString(stopEnvio,0)," | ciclo R$ ",DoubleToString(cicloSaldo,2)," nivel ",cicloNivel," | ",ResumoLeitura());
      statusTexto="Entrada "+((dir>0)?"COMPRA ":"VENDA ")+DoubleToString(vol,0)+" ct";
   }
   else
      ultimaEntrada=agora;   // evita metralhar ordens recusadas
}
//+------------------------------------------------------------------+
