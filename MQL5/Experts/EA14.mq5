//+------------------------------------------------------------------+
//| EA 14 - Preco Reativo com Grade (WIN, M1)  -  versao 2.31         |
//|                                                                  |
//| Logica:                                                          |
//|  1) Gatilho "preco reativo": o preco andou pelo menos X pontos   |
//|     nas ultimas N velas e a ultima vela fechada reagiu na direcao|
//|     contraria (corpo minimo). Entra na reacao (ou continuacao).  |
//|  2) Grade: a cada X pontos contra o ULTIMO preco de entrada,     |
//|     adiciona lote (multiplicado por MultiplicadorGrade).         |
//|  3) Martingale entre ciclos (opcional): apos um ciclo perdedor   |
//|     o lote base e multiplicado por MultiplicadorAposPerda, ate   |
//|     PassosMaximosMartingale passos. Sempre limitado por          |
//|     LimiteContratosTotal.                                        |
//|  4) Saida: alvo em pontos sobre o preco medio; stop em pontos,   |
//|     stop financeiro por ciclo, trailing; SL/TP tambem enviados   |
//|     para a corretora (protege se o terminal cair).               |
//|  5) Dia: perda maxima, meta, protecao de lucro (trava o ganho    |
//|     apos atingir R$ X e devolver R$ Y), perdas seguidas maximas. |
//|                                                                  |
//| v2.00: corrige travamento no testador (timer, varredura de todo  |
//| o historico a cada operacao e redesenho do grafico durante o     |
//| teste), implementa o grupo 05B, martingale, limites diarios      |
//| sobre resultado realizado + aberto e criterio de otimizacao que  |
//| premia a porcentagem de dias positivos.                          |
//| v2.31: sinal de reacao/continuacao so entra se o fundo/topo da   |
//| janela estiver nas ultimas VelasMaximasDesdeExtremo velas (evita |
//| entrar atrasado, quando o preco ja reagiu muito antes).          |
//| v2.32: fluxo funciona sem as flags de agressao (estima o lado    |
//| por last x bid/ask ou pela regra do tick), aceita tick so com    |
//| 'last' (spread/preco) e mostra o fluxo no estado do painel.      |
//+------------------------------------------------------------------+
#property version   "2.32"
#property description "EA14: reacao de preco com grade/martingale, saida pelo preco medio e protecoes diarias."
#include <Trade/Trade.mqh>

enum ENUM_MODO_SINAL { SINAL_REVERSAO=0,     // Reacao do preco (original)
                       SINAL_CONTINUACAO=1,  // Continuacao do movimento
                       SINAL_ROMPIMENTO=2,   // Rompimento da faixa de abertura
                       SINAL_VWAP=3,         // Recuo ate a VWAP a favor da tendencia
                       SINAL_FLUXO=4         // Fluxo: agressao compradora/vendedora (tick a tick)
                     };
enum ENUM_BASE_STOP  { STOP_PRIMEIRA=0, STOP_PRECO_MEDIO=1 };
enum ENUM_MODO_LOTE  { LOTE_MULTIPLICADOR=0,  // Fixo / multiplicador apos perda (grupo 03B)
                       LOTE_RECUPERACAO=1,    // Recuperacao: lote para recuperar a perda do dia
                       LOTE_ANTIMARTINGALE=2  // Anti-martingale: aumenta so com o lucro do dia
                     };

input group "01 - GERAL"
input long   NumeroMagico = 8202514;            // Numero magico
input bool   PermitirNoTestador = true;         // Operar no testador
input bool   PermitirEmDemo = true;             // Operar em conta demo
input bool   PermitirEmContaReal = false;       // Operar em conta real (bloqueado por padrao)
input ENUM_TIMEFRAMES TempoGrafico = PERIOD_M1; // Tempo grafico do sinal
input bool   PermitirCompras = true;            // Operar compras
input bool   PermitirVendas = true;             // Operar vendas

input group "02 - SINAL: PRECO REATIVO"
input ENUM_MODO_SINAL ModoSinal = SINAL_REVERSAO; // Reversao (reacao) ou continuacao
input int    JanelaVelas = 4;                   // Velas para medir o movimento
input int    MovimentoMinimoPontos = 80;        // Movimento minimo na janela (pontos)
input double CorpoMinimoReacao = 0.25;          // Corpo da vela de reacao / amplitude (0-1)
input int    VelasMaximasDesdeExtremo = 2;      // Fundo/topo da janela precisa estar nas ultimas X velas (0 desliga)

input group "02B - ROMPIMENTO DA ABERTURA / VWAP"
input string HoraFimFaixa = "09:30";            // Rompimento: faixa = maxima/minima do pregao ate este horario
input int    FaixaMinimaPontos = 150;           // Rompimento: ignora faixa menor que X pontos
input int    FaixaMaximaPontos = 1500;          // Rompimento: ignora faixa maior que X pontos
input int    EntradasPorLadoDia = 1;            // Rompimento/VWAP: entradas maximas por lado no dia (0 = sem limite)
input int    ToqueVwapPontos = 30;              // VWAP: a vela precisa chegar a X pontos da VWAP

input group "02C - FLUXO (AGRESSAO)"
input int    JanelaFluxoSegundos = 20;          // Janela de negocios analisada (segundos)
input double VolumeMinimoFluxo = 300;           // Contratos agredidos minimos na janela
input double DesequilibrioMinimo = 0.40;        // (compra-venda)/total minimo (0.40 = 70% x 30%)
input int    MovimentoFluxoPontos = 15;         // Preco precisa andar X pts a favor da agressao (senao e absorcao)
input int    EsperaEntreEntradasSegundos = 30;  // Pausa minima entre ciclos
input int    TempoMaximoOperacaoSegundos = 90;  // Fecha se nao bater alvo/stop nesse tempo (0 desliga)
input bool   SairNaInversaoDoFluxo = true;      // Fecha se a agressao virar forte contra a posicao

input group "03 - LOTE E GRADE"
input double Contratos = 1;                     // Contratos da 1a entrada
input int    EspacamentoGradePontos = 70;       // Nova entrada a cada X pontos contra a ultima
input int    NiveisMaximos = 1;                 // Entradas maximas por ciclo (1 = sem grade)
input double MultiplicadorGrade = 1.0;          // Lote do nivel k = lote base x mult^(k-1) (1 = mesmo lote)

input group "03B - MARTINGALE ENTRE CICLOS"
input double MultiplicadorAposPerda = 1.0;      // Multiplica o lote base apos ciclo perdedor (1 = desligado)
input int    PassosMaximosMartingale = 0;       // Passos maximos de martingale (0 = desligado)
input bool   ZerarMartingaleNovoDia = true;     // Volta ao lote inicial a cada dia

input group "03C - GERENCIAMENTO DE LOTE E ORCAMENTO DO DIA"
input ENUM_MODO_LOTE ModoLote = LOTE_MULTIPLICADOR; // Como o lote cresce
input double LoteMaximo = 5;                    // Lote maximo de uma entrada (0 = sem limite)
input double DegrauAntiMartingale = 100;        // Anti-martingale: +1 x Contratos a cada R$ X de lucro no dia
input bool   RespeitarOrcamentoDia = true;      // Reduz o lote para a perda no stop caber no que resta da PerdaMaximaDia
input int    MargemEscorregamentoPontos = 10;   // Folga para escorregamento no calculo do orcamento (pontos)

input group "04 - SAIDA (pontos)"
input int    AlvoPontos = 20;                   // Alvo sobre o preco medio
input int    StopPontos = 50;                   // Stop (0 desliga)
input ENUM_BASE_STOP BaseStop = STOP_PRIMEIRA;  // Stop medido da 1a entrada ou do preco medio
input int    TrailingInicioPontos = 0;          // Trailing sobre o preco medio apos X pontos (0 desliga)
input int    TrailingDistanciaPontos = 60;      // Distancia do trailing
input bool   ProtecaoNaCorretora = true;        // Envia SL/TP para a corretora (protege se o terminal cair)

input group "05 - HORARIO E LIMITES"
input string HoraInicio = "09:05";              // Inicio das entradas (HH:MM)
input string HoraFim = "17:30";                 // Fim das entradas (HH:MM)
input string HoraZeragem = "17:45";             // Zeragem (HH:MM); 0 desliga
input int    CiclosMaximosDia = 0;              // Ciclos por dia (0 = sem limite)
input double PerdaMaximaDia = 100;              // Para no dia ao perder R$ X, realizado + aberto (0 desliga)
input double GanhoMaximoDia = 0;                // Para no dia ao ganhar R$ X, realizado + aberto (0 desliga)
input int    PerdasSeguidasMaximas = 0;         // Para no dia apos N ciclos perdedores seguidos (0 desliga)
input int    EsperaAposCicloVelas = 0;          // Velas de espera depois de um ciclo
input int    DesvioMaximoPontos = 10;           // Desvio maximo na execucao

input group "05B - PROTECAO FINANCEIRA E FILTROS"
input double StopFinanceiroCiclo = 10;          // Fecha o ciclo ao perder R$ X em aberto (0 desliga)
input double LimiteContratosTotal = 1;          // Maximo de contratos abertos no ciclo (0 = sem limite)
input double AtivarProtecaoDia = 100;           // Ativa a protecao de lucro do dia ao atingir R$ X (0 desliga)
input double RecuoMaximoDia = 40;               // Com protecao ativa, para no dia se devolver R$ X do pico
input bool   ConfirmarGrade = true;             // Novo nivel so apos vela fechada a favor da posicao
input bool   FiltrarTendencia = false;          // Compra so acima da EMA, venda so abaixo
input int    PeriodoEMA = 50;                   // Periodo da EMA do filtro
input int    SpreadMaximoPontos = 10;           // Nao entra com spread acima de X pontos (0 desliga)

input group "06 - VISUAL"
input bool   ExibirPainel = true;               // Painel
input bool   DesenharNiveis = true;             // Linhas de grade, alvo e stop
input int    PainelX = 10;                      // Posicao horizontal
input int    PainelY = 25;                      // Posicao vertical

struct Cesta { int lado; int n; double vol; double precoMedio; double lucro; double precoPrimeira; double precoUltima; };
struct Estat { int ciclos; int acertos; double lucro; };

CTrade negociador;
string prefixo, estado="Iniciando", motivoBloqueio="";
bool visual=false, testador=false, contaNetting=false, diaBloqueado=false, historicoSujo=true;
int minInicio=-1, minFim=-1, minZeragem=-1;
datetime ultimaBarra=0, fimUltimoCiclo=0, inicioCiclo=0, diaAtual=0, ultimaBarraPainel=0;
int minFimFaixa=-1, comprasDia=0, vendasDia=0;
long ultimoSegundoFluxo=0; double fluxoDeseq=0, fluxoVol=0, fluxoMov=0;
Estat eDia, eSemana, eMes, eTotal;
int niveisCiclo=0, passoMartingale=0, perdasSeguidas=0, hEMA=INVALID_HANDLE;
double precoUltimaEntrada=0, precoPrimeiraEntrada=0, melhorSL=0, picoDia=0, loteBaseCiclo=0, debitoDia=0;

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
datetime InicioMes(const datetime t) { MqlDateTime d; TimeToStruct(t,d); d.day=1; d.hour=0; d.min=0; d.sec=0; return StructToTime(d); }
datetime InicioSemana(const datetime t) { MqlDateTime d; TimeToStruct(t,d); return InicioDia(t)-(datetime)(d.day_of_week*86400); }
bool AmbientePermitido()
{
   if(testador) return PermitirNoTestador;
   if((ENUM_ACCOUNT_TRADE_MODE)AccountInfoInteger(ACCOUNT_TRADE_MODE)==ACCOUNT_TRADE_MODE_REAL) return PermitirEmContaReal;
   return PermitirEmDemo;
}
double TamanhoTick() { double s=SymbolInfoDouble(_Symbol,SYMBOL_TRADE_TICK_SIZE); return (s>0?s:_Point); }
// Arredonda para o tick; dir>0 arredonda para cima, dir<0 para baixo, 0 para o mais proximo.
double AjustarPreco(const double p, const int dir=0)
{
   double s=TamanhoTick(), q=p/s;
   q=(dir>0?MathCeil(q-1e-9):(dir<0?MathFloor(q+1e-9):MathRound(q)));
   return NormalizeDouble(q*s,_Digits);
}
// R$ por ponto para 1 contrato (WIN: 0,20).
double ValorPonto()
{
   double tv=SymbolInfoDouble(_Symbol,SYMBOL_TRADE_TICK_VALUE), ts=TamanhoTick();
   if(tv<=0 || ts<=0) return 0;
   return tv/ts*_Point;
}
// Volume desejado limitado pelo LimiteContratosTotal e pelas regras do ativo (0 = nao cabe).
double LotePermitido(const double desejado, const double volAtual)
{
   double mn=SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_MIN), mx=SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_MAX), st=SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_STEP);
   if(st<=0) st=(mn>0?mn:1);
   double v=desejado;
   if(LimiteContratosTotal>0) v=MathMin(v,LimiteContratosTotal-volAtual);
   if(mx>0) v=MathMin(v,mx);
   v=NormalizeDouble(MathFloor(v/st+1e-9)*st,8);
   if(v<mn-1e-9 || v<=0) return 0;
   return v;
}
double LoteBase()
{
   double v=Contratos, vp=ValorPonto();
   if(ModoLote==LOTE_RECUPERACAO)
   {  // lote que recupera a perda acumulada do dia + o ganho normal de 1 alvo
      double ganhoContrato=(AlvoPontos-MargemEscorregamentoPontos/2.0)*vp;
      if(debitoDia>0 && ganhoContrato>0) v=Contratos+Contratos*MathCeil(debitoDia/(ganhoContrato*Contratos));
   }
   else if(ModoLote==LOTE_ANTIMARTINGALE)
   {  // so arrisca mais com dinheiro ja ganho no dia
      if(DegrauAntiMartingale>0 && eDia.lucro>0) v=Contratos*(1+MathFloor(eDia.lucro/DegrauAntiMartingale));
   }
   else v=Contratos*MathPow(MathMax(1.0,MultiplicadorAposPerda),passoMartingale);
   if(LoteMaximo>0) v=MathMin(v,LoteMaximo);
   return v;
}

// Perda do ciclo (R$) se o stop for atingido, com folga de escorregamento; -1 = sem stop definido.
double RiscoCiclo(const int lado, const double vol, const double medio, const double primeira)
{
   double vp=ValorPonto(); if(vp<=0 || vol<=0) return -1;
   double perda=DBL_MAX;
   if(StopPontos>0)
   {
      double base=(BaseStop==STOP_PRIMEIRA && primeira>0?primeira:medio);
      double dist=(medio-(base-lado*StopPontos*_Point))*lado/_Point;
      perda=MathMax(0.0,dist)*vp*vol;
   }
   if(StopFinanceiroCiclo>0) perda=MathMin(perda,StopFinanceiroCiclo);
   if(perda==DBL_MAX) return -1;
   return perda+MargemEscorregamentoPontos*vp*vol;
}
double OrcamentoRestante() { return (PerdaMaximaDia>0?PerdaMaximaDia+eDia.lucro:DBL_MAX); }

// Maior lote <= desejado que respeita limites e orcamento do dia (0 = nao cabe).
double LoteNoOrcamento(const int lado, const double desejado, const Cesta &c, const double preco)
{
   double v=LotePermitido(desejado,c.vol);
   if(!RespeitarOrcamentoDia || PerdaMaximaDia<=0 || v<=0) return v;
   double st=SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_STEP), mn=SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_MIN);
   if(st<=0) st=(mn>0?mn:1);
   double orc=OrcamentoRestante();
   while(v>=mn-1e-9 && v>0)
   {
      double nv=c.vol+v, nm=(c.precoMedio*c.vol+preco*v)/nv;
      double r=RiscoCiclo(lado,nv,nm,c.n>0 && precoPrimeiraEntrada>0?precoPrimeiraEntrada:preco);
      if(r<0 || r<=orc) return v;
      v=NormalizeDouble(v-st,8);
   }
   return 0;
}
double LoteNivel(const int k) { double b=(loteBaseCiclo>0?loteBaseCiclo:LoteBase()); return b*MathPow(MultiplicadorGrade,k-1); }

//+------------------------------------------------------------------+
bool MinhaPosicao() { return PositionGetString(POSITION_SYMBOL)==_Symbol && PositionGetInteger(POSITION_MAGIC)==NumeroMagico; }

void LerCesta(Cesta &c)
{
   c.lado=0; c.n=0; c.vol=0; c.precoMedio=0; c.lucro=0; c.precoPrimeira=0; c.precoUltima=0;
   double soma=0; long primeiro=LONG_MAX, ultimo=-1;
   for(int i=PositionsTotal()-1;i>=0;i--)
   {
      ulong tk=PositionGetTicket(i);
      if(tk==0 || !PositionSelectByTicket(tk) || !MinhaPosicao()) continue;
      double v=PositionGetDouble(POSITION_VOLUME), p=PositionGetDouble(POSITION_PRICE_OPEN);
      c.lado=(PositionGetInteger(POSITION_TYPE)==POSITION_TYPE_BUY?1:-1);
      c.n++; c.vol+=v; soma+=v*p; c.lucro+=PositionGetDouble(POSITION_PROFIT)+PositionGetDouble(POSITION_SWAP);
      long t=PositionGetInteger(POSITION_TIME_MSC);
      if(t<primeiro) { primeiro=t; c.precoPrimeira=p; }
      if(t>ultimo) { ultimo=t; c.precoUltima=p; }
   }
   if(c.vol>0) c.precoMedio=soma/c.vol;
}

void FecharTudo(const string motivo)
{
   for(int i=PositionsTotal()-1;i>=0;i--)
   {
      ulong tk=PositionGetTicket(i);
      if(tk>0 && PositionSelectByTicket(tk) && MinhaPosicao())
         if(!negociador.PositionClose(tk)) PrintFormat("EA14: falha ao fechar %I64u: %s",tk,negociador.ResultRetcodeDescription());
   }
   historicoSujo=true;
   Print("EA14: fechando ciclo (",motivo,")");
}

//+------------------------------------------------------------------+
// Precos de alvo e stop do ciclo.
double PrecoAlvo(const Cesta &c)
{
   if(c.n==0 || AlvoPontos<=0) return 0;
   return AjustarPreco(c.precoMedio+c.lado*AlvoPontos*_Point,c.lado);
}
// O stop mais protetor entre: stop em pontos, stop financeiro e trailing.
double PrecoStopEfetivo(const Cesta &c)
{
   if(c.n==0) return 0;
   double sl=0;
   if(StopPontos>0)
   {
      double base=(BaseStop==STOP_PRIMEIRA && precoPrimeiraEntrada>0?precoPrimeiraEntrada:c.precoMedio);
      sl=base-c.lado*StopPontos*_Point;
   }
   double vp=ValorPonto();
   if(StopFinanceiroCiclo>0 && vp>0 && c.vol>0)
   {
      double slF=c.precoMedio-c.lado*(StopFinanceiroCiclo/(vp*c.vol))*_Point;
      if(sl==0 || (c.lado>0?slF>sl:slF<sl)) sl=slF;
   }
   if(melhorSL!=0 && (sl==0 || (c.lado>0?melhorSL>sl:melhorSL<sl))) sl=melhorSL;
   if(sl==0) return 0;
   return AjustarPreco(sl,c.lado);   // compra: arredonda para cima (mais perto); venda: para baixo
}

// Copia SL/TP do ciclo para as posicoes na corretora (protecao se o terminal cair).
void AtualizarProtecaoServidor(const Cesta &c)
{
   if(!ProtecaoNaCorretora || c.n==0) return;
   MqlTick t; if(!SymbolInfoTick(_Symbol,t)) return;
   double sl=PrecoStopEfetivo(c), tp=PrecoAlvo(c);
   double dist=(double)SymbolInfoInteger(_Symbol,SYMBOL_TRADE_STOPS_LEVEL)*_Point;
   if(c.lado>0) { if(sl>0 && sl>=t.bid-dist) sl=0; if(tp>0 && tp<=t.bid+dist) tp=0; }
   else         { if(sl>0 && sl<=t.ask+dist) sl=0; if(tp>0 && tp>=t.ask-dist) tp=0; }
   for(int i=PositionsTotal()-1;i>=0;i--)
   {
      ulong tk=PositionGetTicket(i);
      if(tk==0 || !PositionSelectByTicket(tk) || !MinhaPosicao()) continue;
      double sa=PositionGetDouble(POSITION_SL), ta=PositionGetDouble(POSITION_TP);
      double ns=(sl>0?sl:sa), nt=(tp>0?tp:ta);
      if(MathAbs(ns-sa)<_Point/2 && MathAbs(nt-ta)<_Point/2) continue;
      if(!negociador.PositionModify(tk,ns,nt))
         PrintFormat("EA14: corretora recusou SL/TP em %I64u: %s",tk,negociador.ResultRetcodeDescription());
   }
}

//+------------------------------------------------------------------+
// Estatisticas por ciclo (saidas no mesmo segundo = 1 ciclo).
void Somar(Estat &e, const double r) { e.ciclos++; if(r>0) e.acertos++; e.lucro+=r; }
void AtualizarHistorico()
{
   if(!historicoSujo) return;
   datetime agora=TimeCurrent(), hoje=InicioDia(agora), sem=InicioSemana(agora), mes=InicioMes(agora);
   ZeroMemory(eDia); ZeroMemory(eSemana); ZeroMemory(eMes); ZeroMemory(eTotal);
   // No testador sem visualizacao so o dia importa: ler o historico inteiro a cada
   // operacao deixava o teste cada vez mais lento.
   datetime desde=(testador && !visual?hoje:0);
   if(HistorySelect(desde,agora+86400))
   {
      datetime tC=0; double rC=0;
      int total=HistoryDealsTotal();
      for(int i=0;i<=total;i++)
      {
         bool fim=(i==total); bool saida=false; datetime t=0; double r=0;
         if(!fim)
         {
            ulong d=HistoryDealGetTicket(i);
            if(d>0 && HistoryDealGetString(d,DEAL_SYMBOL)==_Symbol && HistoryDealGetInteger(d,DEAL_MAGIC)==NumeroMagico)
            {
               long tp=HistoryDealGetInteger(d,DEAL_TYPE);
               if(tp==DEAL_TYPE_BUY || tp==DEAL_TYPE_SELL)
               {
                  r=HistoryDealGetDouble(d,DEAL_PROFIT)+HistoryDealGetDouble(d,DEAL_COMMISSION)+HistoryDealGetDouble(d,DEAL_SWAP)+HistoryDealGetDouble(d,DEAL_FEE);
                  t=(datetime)HistoryDealGetInteger(d,DEAL_TIME);
                  saida=(HistoryDealGetInteger(d,DEAL_ENTRY)!=DEAL_ENTRY_IN);
               }
            }
         }
         if((fim || (saida && MathAbs((long)(t-tC))>2)) && tC>0)
         {
            Somar(eTotal,rC); if(tC>=mes) Somar(eMes,rC); if(tC>=sem) Somar(eSemana,rC); if(tC>=hoje) Somar(eDia,rC);
            tC=0; rC=0;
         }
         if(saida) { tC=t; rC+=r; }
      }
   }
   historicoSujo=false;
}

// Resultado (R$) de todos os negocios do EA desde t0 (entradas + saidas, com custos).
double ResultadoDesde(const datetime t0)
{
   double r=0;
   if(HistorySelect(t0,TimeCurrent()+86400))
   {
      int n=HistoryDealsTotal();
      for(int i=0;i<n;i++)
      {
         ulong d=HistoryDealGetTicket(i);
         if(d==0 || HistoryDealGetString(d,DEAL_SYMBOL)!=_Symbol || HistoryDealGetInteger(d,DEAL_MAGIC)!=NumeroMagico) continue;
         long tp=HistoryDealGetInteger(d,DEAL_TYPE);
         if(tp!=DEAL_TYPE_BUY && tp!=DEAL_TYPE_SELL) continue;
         r+=HistoryDealGetDouble(d,DEAL_PROFIT)+HistoryDealGetDouble(d,DEAL_COMMISSION)+HistoryDealGetDouble(d,DEAL_SWAP)+HistoryDealGetDouble(d,DEAL_FEE);
      }
   }
   historicoSujo=true;
   return r;
}

//+------------------------------------------------------------------+
// Estado persistente (retomada apos reinicio do terminal).
void SalvarEstado()
{
   if(testador) return;
   GlobalVariableSet(prefixo+"P1",precoPrimeiraEntrada); GlobalVariableSet(prefixo+"PU",precoUltimaEntrada);
   GlobalVariableSet(prefixo+"N",niveisCiclo); GlobalVariableSet(prefixo+"IC",(double)inicioCiclo); GlobalVariableSet(prefixo+"LB",loteBaseCiclo);
}
void SalvarDia()
{
   if(testador) return;
   GlobalVariableSet(prefixo+"DIA",(double)diaAtual); GlobalVariableSet(prefixo+"PICO",picoDia);
   GlobalVariableSet(prefixo+"PERDAS",perdasSeguidas); GlobalVariableSet(prefixo+"BLOQ",diaBloqueado?1:0);
   GlobalVariableSet(prefixo+"PASSO",passoMartingale); GlobalVariableSet(prefixo+"DEB",debitoDia);
}
double LerGV(const string n, const double padrao) { return GlobalVariableCheck(prefixo+n)?GlobalVariableGet(prefixo+n):padrao; }

void BloquearDia(const string motivo)
{
   if(diaBloqueado) return;
   diaBloqueado=true; motivoBloqueio=motivo; SalvarDia();
   Print("EA14: sem novas entradas hoje - ",motivo);
}

void VerificarNovoDia()
{
   datetime d=InicioDia(TimeCurrent());
   if(d==diaAtual) return;
   bool primeiro=(diaAtual==0);
   diaAtual=d; diaBloqueado=false; motivoBloqueio=""; picoDia=0; perdasSeguidas=0; historicoSujo=true; comprasDia=0; vendasDia=0;
   if(!primeiro && ZerarMartingaleNovoDia) passoMartingale=0;
   if(!primeiro) debitoDia=0;
   SalvarDia();
}

// Limites do dia sobre resultado realizado + aberto. true = sem novas entradas.
bool ChecarLimitesDia(const Cesta &c)
{
   if(diaBloqueado) { if(c.n>0) FecharTudo(motivoBloqueio); return true; }
   double dia=eDia.lucro+c.lucro;
   if(dia>picoDia) picoDia=dia;
   string m="";
   if(PerdaMaximaDia>0 && dia<=-PerdaMaximaDia) m=StringFormat("perda maxima do dia (R$ %.2f)",dia);
   else if(GanhoMaximoDia>0 && dia>=GanhoMaximoDia) m=StringFormat("meta do dia (R$ %.2f)",dia);
   else if(AtivarProtecaoDia>0 && RecuoMaximoDia>0 && picoDia>=AtivarProtecaoDia && dia<=picoDia-RecuoMaximoDia)
      m=StringFormat("protecao de lucro do dia (pico R$ %.2f, agora R$ %.2f)",picoDia,dia);
   if(m=="") return false;
   if(c.n>0) FecharTudo(m);
   BloquearDia(m);
   return true;
}

void FinalizarCiclo()
{
   double r=ResultadoDesde(inicioCiclo>0?inicioCiclo-1:diaAtual);
   if(r<0) debitoDia+=-r; else debitoDia=MathMax(0.0,debitoDia-r);
   if(r<0)
   {
      perdasSeguidas++;
      if(MultiplicadorAposPerda>1 && passoMartingale<PassosMaximosMartingale) passoMartingale++; else passoMartingale=0;
   }
   else { perdasSeguidas=0; passoMartingale=0; }
   PrintFormat("EA14: ciclo encerrado, resultado R$ %.2f | perdas seguidas %d | passo martingale %d (proximo lote %.0f)",
               r,perdasSeguidas,passoMartingale,LotePermitido(LoteBase(),0));
   niveisCiclo=0; melhorSL=0; precoPrimeiraEntrada=precoUltimaEntrada=0; inicioCiclo=0; loteBaseCiclo=0; fimUltimoCiclo=TimeCurrent();
   if(!testador) { GlobalVariableDel(prefixo+"P1"); GlobalVariableDel(prefixo+"PU"); GlobalVariableDel(prefixo+"N"); GlobalVariableDel(prefixo+"IC"); GlobalVariableDel(prefixo+"LB"); }
   historicoSujo=true;
   SalvarDia();
   if(PerdasSeguidasMaximas>0 && perdasSeguidas>=PerdasSeguidasMaximas)
      BloquearDia(StringFormat("%d ciclos perdedores seguidos",perdasSeguidas));
}

//+------------------------------------------------------------------+
// 1 compra, -1 venda, 0 nada (avalia velas fechadas).
// Rompimento: faixa do pregao (velas que comecam antes de HoraFimFaixa); entra no fechamento fora dela.
int SinalRompimento()
{
   if(minFimFaixa<0 || MinutoAtual()<minFimFaixa) return 0;
   datetime fimFaixa=diaAtual+minFimFaixa*60;
   MqlRates r[];
   int n=CopyRates(_Symbol,TempoGrafico,diaAtual,TimeCurrent(),r);
   if(n<3) return 0;
   double hi=-DBL_MAX, lo=DBL_MAX; int nf=0;
   for(int i=0;i<n-1;i++) if(r[i].time<fimFaixa) { hi=MathMax(hi,r[i].high); lo=MathMin(lo,r[i].low); nf++; }
   if(nf==0) return 0;
   double larg=(hi-lo)/_Point;
   if(larg<FaixaMinimaPontos || (FaixaMaximaPontos>0 && larg>FaixaMaximaPontos)) return 0;
   MqlRates u=r[n-2];                       // ultima vela fechada
   if(u.time<fimFaixa) return 0;
   if(u.close>hi) return 1;
   if(u.close<lo) return -1;
   return 0;
}

// VWAP do dia (volume real; sem volume real usa o de ticks).
bool CalcularVwap(double &vwap)
{
   MqlRates r[];
   int n=CopyRates(_Symbol,TempoGrafico,diaAtual,TimeCurrent(),r);
   if(n<3) return false;
   double pv=0, v=0;
   for(int i=0;i<n-1;i++)
   {
      double vol=(r[i].real_volume>0?(double)r[i].real_volume:(double)r[i].tick_volume);
      pv+=(r[i].high+r[i].low+r[i].close)/3.0*vol; v+=vol;
   }
   if(v<=0) return false;
   vwap=pv/v; return true;
}

// VWAP: tendencia pela EMA (inclinacao) e preco do lado certo da VWAP; entra quando a vela recua ate a VWAP e fecha a favor.
int SinalVwap()
{
   double vw=0; if(!CalcularVwap(vw)) return 0;
   double e[2]; if(hEMA==INVALID_HANDLE || CopyBuffer(hEMA,0,1,2,e)!=2) return 0;   // e[0]=vela 2, e[1]=vela 1
   MqlRates r[]; if(CopyRates(_Symbol,TempoGrafico,1,1,r)!=1) return 0;
   MqlRates u=r[0];
   double toque=ToqueVwapPontos*_Point;
   if(e[1]>e[0] && u.close>vw && u.close>e[1] && u.low<=vw+toque && u.close>u.open) return 1;
   if(e[1]<e[0] && u.close<vw && u.close<e[1] && u.high>=vw-toque && u.close<u.open) return -1;
   return 0;
}

// Agressao dos ultimos JanelaFluxoSegundos: TICK_FLAG_BUY = comprador agrediu, TICK_FLAG_SELL = vendedor.
// Lado da agressao de um negocio: 1 comprador, -1 vendedor, 0 indefinido.
// Usa as flags da bolsa; sem flags (comum no testador e em alguns historicos) usa
// last x bid/ask e, por ultimo, a regra do tick (subiu = compra, caiu = venda).
int LadoAgressao(const MqlTick &k, const double lastAnterior, const int ladoAnterior)
{
   if((k.flags&TICK_FLAG_BUY)!=0 && (k.flags&TICK_FLAG_SELL)==0) return 1;
   if((k.flags&TICK_FLAG_SELL)!=0 && (k.flags&TICK_FLAG_BUY)==0) return -1;
   if(k.last>0 && k.ask>0 && k.bid>0 && k.ask>k.bid)
   {
      if(k.last>=k.ask) return 1;
      if(k.last<=k.bid) return -1;
   }
   if(lastAnterior>0 && k.last>lastAnterior) return 1;
   if(lastAnterior>0 && k.last<lastAnterior) return -1;
   return ladoAnterior;
}

int fluxoTicks=0, fluxoComFlag=0; bool avisoFluxo=false;
bool LerFluxo()
{
   MqlTick ult; if(!SymbolInfoTick(_Symbol,ult)) return false;
   long agora=ult.time_msc>0?ult.time_msc:(long)TimeCurrent()*1000;
   if(agora/1000==ultimoSegundoFluxo) return (fluxoVol>0);   // recalcula no maximo 1x por segundo
   ultimoSegundoFluxo=agora/1000;
   MqlTick tk[];
   int n=CopyTicksRange(_Symbol,tk,COPY_TICKS_TRADE,(ulong)(agora-JanelaFluxoSegundos*1000),(ulong)agora);
   if(n<=0) n=CopyTicksRange(_Symbol,tk,COPY_TICKS_ALL,(ulong)(agora-JanelaFluxoSegundos*1000),(ulong)agora);
   fluxoDeseq=0; fluxoVol=0; fluxoMov=0; fluxoTicks=(n>0?n:0); fluxoComFlag=0;
   if(n<2)
   {
      if(testador && !avisoFluxo && TimeCurrent()-diaAtual>2*3600)
      { avisoFluxo=true; Print("EA14 FLUXO: o testador nao entrega negocios (ticks). Use a modelagem 'Cada tick baseado em ticks reais'."); }
      return false;
   }
   double c=0, v=0, lastAnt=0; int ladoAnt=0, primeiro=-1, ultimo=-1;
   for(int i=0;i<n;i++)
   {
      if(tk[i].last<=0) continue;
      if(primeiro<0) primeiro=i;
      ultimo=i;
      double vol=(tk[i].volume_real>0?tk[i].volume_real:(double)tk[i].volume);
      if(vol<=0) vol=1;
      if((tk[i].flags&(TICK_FLAG_BUY|TICK_FLAG_SELL))!=0) fluxoComFlag++;
      int l=LadoAgressao(tk[i],lastAnt,ladoAnt);
      if(l>0) c+=vol; else if(l<0) v+=vol;
      lastAnt=tk[i].last; ladoAnt=l;
   }
   fluxoVol=c+v;
   if(fluxoVol<=0 || primeiro<0) return false;
   fluxoDeseq=(c-v)/fluxoVol;
   fluxoMov=(tk[ultimo].last-tk[primeiro].last)/_Point;
   return true;
}

int SinalFluxo()
{
   if(!LerFluxo() || fluxoVol<VolumeMinimoFluxo) return 0;
   if(fluxoDeseq>=DesequilibrioMinimo && fluxoMov>=MovimentoFluxoPontos) return 1;
   if(fluxoDeseq<=-DesequilibrioMinimo && fluxoMov<=-MovimentoFluxoPontos) return -1;
   return 0;
}

int SinalReacao();

int Sinal()
{
   int lado=0;
   if(ModoSinal==SINAL_FLUXO) return SinalFluxo();
   if(ModoSinal==SINAL_ROMPIMENTO) lado=SinalRompimento();
   else if(ModoSinal==SINAL_VWAP) lado=SinalVwap();
   else lado=SinalReacao();
   if(EntradasPorLadoDia>0 && (ModoSinal==SINAL_ROMPIMENTO || ModoSinal==SINAL_VWAP))
   {
      if(lado>0 && comprasDia>=EntradasPorLadoDia) return 0;
      if(lado<0 && vendasDia>=EntradasPorLadoDia) return 0;
   }
   return lado;
}

// true se o extremo (indice idx na janela de n velas) esta nas ultimas VelasMaximasDesdeExtremo velas.
// Idade 0 = a ultima vela fechada.
bool ExtremoRecente(const int idx, const int n)
{
   if(VelasMaximasDesdeExtremo<=0) return true;
   return (n-1-idx)<VelasMaximasDesdeExtremo;
}

int SinalReacao()
{
   int n=MathMax(2,JanelaVelas);
   MqlRates r[];
   if(CopyRates(_Symbol,TempoGrafico,1,n,r)!=n) return 0;
   double maxJ=-DBL_MAX, minJ=DBL_MAX; int iMax=0, iMin=0;
   for(int i=0;i<n;i++) { if(r[i].high>maxJ) { maxJ=r[i].high; iMax=i; } if(r[i].low<minJ) { minJ=r[i].low; iMin=i; } }
   if((maxJ-minJ)/_Point<MovimentoMinimoPontos) return 0;
   MqlRates u=r[n-1];
   double amp=u.high-u.low; if(amp<=0) return 0;
   double corpo=(u.close-u.open)/amp;
   bool quedaAntes=(iMax<iMin);   // topo antes do fundo = movimento de queda
   int lado=0;
   if(ModoSinal==SINAL_REVERSAO)
   {
      // caiu e reagiu para cima: o fundo tem de ser recente (senao a reacao ja passou)
      if(quedaAntes && corpo>=CorpoMinimoReacao && ExtremoRecente(iMin,n)) lado=1;
      // subiu e reagiu para baixo: o topo tem de ser recente
      else if(!quedaAntes && -corpo>=CorpoMinimoReacao && ExtremoRecente(iMax,n)) lado=-1;
   }
   else
   {
      // continuacao: compra so com topo novo recente, venda so com fundo novo recente
      if(!quedaAntes && corpo>=CorpoMinimoReacao && ExtremoRecente(iMax,n)) lado=1;
      else if(quedaAntes && -corpo>=CorpoMinimoReacao && ExtremoRecente(iMin,n)) lado=-1;
   }
   return lado;
}

bool SpreadOk(string &txt)
{
   if(SpreadMaximoPontos<=0) return true;
   MqlTick t; if(!SymbolInfoTick(_Symbol,t)) return false;
   if(t.ask<=0 || t.bid<=0) return true;                 // tick so com "last": sem como medir
   double sp=(t.ask-t.bid)/_Point;
   if(sp>SpreadMaximoPontos) { txt=StringFormat("Spread alto (%.0f pts)",sp); return false; }
   return true;
}

bool TendenciaOk(const int lado)
{
   if(!FiltrarTendencia) return true;
   double b[1];
   if(hEMA==INVALID_HANDLE || CopyBuffer(hEMA,0,1,1,b)!=1) return false;
   double f=iClose(_Symbol,TempoGrafico,1);
   return (lado>0?f>b[0]:f<b[0]);
}

bool ConfirmacaoGrade(const int lado)
{
   if(!ConfirmarGrade) return true;
   double o=iOpen(_Symbol,TempoGrafico,1), f=iClose(_Symbol,TempoGrafico,1);
   return (lado>0?f>o:f<o);
}

bool Abrir(const int lado, const double v, const string comentario)
{
   MqlTick t; if(!SymbolInfoTick(_Symbol,t)) return false;
   double preco=(lado>0?t.ask:t.bid), margem=0;
   if(preco<=0) preco=(t.last>0?t.last:SymbolInfoDouble(_Symbol,SYMBOL_LAST));
   if(!OrderCalcMargin(lado>0?ORDER_TYPE_BUY:ORDER_TYPE_SELL,_Symbol,v,preco,margem) || margem>AccountInfoDouble(ACCOUNT_MARGIN_FREE)) { estado="Margem insuficiente"; return false; }
   bool ok=(lado>0?negociador.Buy(v,_Symbol,0,0,0,comentario):negociador.Sell(v,_Symbol,0,0,0,comentario));
   uint rc=negociador.ResultRetcode();
   if(!ok || (rc!=TRADE_RETCODE_DONE && rc!=TRADE_RETCODE_DONE_PARTIAL)) { estado="Ordem recusada: "+negociador.ResultRetcodeDescription(); Print(estado); return false; }
   precoUltimaEntrada=(negociador.ResultPrice()>0?negociador.ResultPrice():preco);
   historicoSujo=true;
   return true;
}

// Alvo / stops / trailing controlados pelo EA (a corretora tem copia do SL/TP).
bool GerenciarSaida(const Cesta &c)
{
   MqlTick t; if(!SymbolInfoTick(_Symbol,t)) return false;
   double preco=(c.lado>0?t.bid:t.ask);
   double pts=(c.lado>0?preco-c.precoMedio:c.precoMedio-preco)/_Point;
   if(AlvoPontos>0 && pts>=AlvoPontos) { FecharTudo(StringFormat("alvo +%.0f pts",pts)); return true; }
   if(TempoMaximoOperacaoSegundos>0 && inicioCiclo>0 && TimeCurrent()-inicioCiclo>=TempoMaximoOperacaoSegundos)
   { FecharTudo(StringFormat("tempo maximo %.0f pts",pts)); return true; }
   if(ModoSinal==SINAL_FLUXO && SairNaInversaoDoFluxo && LerFluxo() && fluxoVol>=VolumeMinimoFluxo &&
      fluxoDeseq*c.lado<=-DesequilibrioMinimo && fluxoMov*c.lado<=-MovimentoFluxoPontos)
   { FecharTudo(StringFormat("fluxo virou %.0f pts",pts)); return true; }
   if(StopFinanceiroCiclo>0 && c.lucro<=-StopFinanceiroCiclo) { FecharTudo(StringFormat("stop financeiro R$ %.2f",c.lucro)); return true; }
   if(TrailingInicioPontos>0 && pts>=TrailingInicioPontos)
   {
      double tr=preco-c.lado*TrailingDistanciaPontos*_Point;
      if(melhorSL==0 || (c.lado>0?tr>melhorSL+TamanhoTick()/2:tr<melhorSL-TamanhoTick()/2)) { melhorSL=tr; AtualizarProtecaoServidor(c); }
   }
   double sl=PrecoStopEfetivo(c);
   if(sl>0 && (c.lado>0?preco<=sl:preco>=sl)) { FecharTudo(StringFormat("stop %.0f pts",pts)); return true; }
   return false;
}

//+------------------------------------------------------------------+
// Visual
void Texto(const string id, const int x, const int y, const string s, const color cor, const int tam=8)
{
   string nome=prefixo+id;
   if(ObjectFind(0,nome)<0)
   {
      ObjectCreate(0,nome,OBJ_LABEL,0,0,0);
      ObjectSetInteger(0,nome,OBJPROP_CORNER,CORNER_LEFT_UPPER);
      ObjectSetString(0,nome,OBJPROP_FONT,"Tahoma");
      ObjectSetInteger(0,nome,OBJPROP_SELECTABLE,false);
      ObjectSetInteger(0,nome,OBJPROP_HIDDEN,true);
   }
   ObjectSetInteger(0,nome,OBJPROP_XDISTANCE,PainelX+x); ObjectSetInteger(0,nome,OBJPROP_YDISTANCE,PainelY+y);
   ObjectSetInteger(0,nome,OBJPROP_FONTSIZE,tam); ObjectSetInteger(0,nome,OBJPROP_COLOR,cor);
   ObjectSetString(0,nome,OBJPROP_TEXT,s);
}

void Linha(const string id, const double preco, const color cor, const ENUM_LINE_STYLE estilo)
{
   string nome=prefixo+id;
   if(preco<=0) { ObjectDelete(0,nome); return; }
   if(ObjectFind(0,nome)<0)
   {
      ObjectCreate(0,nome,OBJ_HLINE,0,0,preco);
      ObjectSetInteger(0,nome,OBJPROP_SELECTABLE,false);
      ObjectSetInteger(0,nome,OBJPROP_HIDDEN,true);
   }
   ObjectSetDouble(0,nome,OBJPROP_PRICE,preco);
   ObjectSetInteger(0,nome,OBJPROP_COLOR,cor);
   ObjectSetInteger(0,nome,OBJPROP_STYLE,estilo);
}

string Ef(const Estat &e) { return StringFormat("%d/%d(%s)",e.acertos,e.ciclos,e.ciclos>0?IntegerToString((int)MathRound(100.0*e.acertos/e.ciclos))+"%":"-"); }

void Painel()
{
   if(!visual) return;
   Cesta c; LerCesta(c);
   if(DesenharNiveis)
   {
      for(int k=1;k<=10;k++)
      {
         double p=0;
         if(c.n>0 && k<=NiveisMaximos-niveisCiclo) p=precoUltimaEntrada-c.lado*k*EspacamentoGradePontos*_Point;
         Linha("G"+IntegerToString(k),p,C'60,170,90',STYLE_DASH);
      }
      Linha("TP",PrecoAlvo(c),C'0,220,120',STYLE_SOLID);
      Linha("SL",PrecoStopEfetivo(c),C'220,50,50',STYLE_DASHDOT);
   }
   if(!ExibirPainel) { ChartRedraw(0); return; }
   string bg=prefixo+"BG";
   if(ObjectFind(0,bg)<0)
   {
      ObjectCreate(0,bg,OBJ_RECTANGLE_LABEL,0,0,0);
      ObjectSetInteger(0,bg,OBJPROP_CORNER,CORNER_LEFT_UPPER);
      ObjectSetInteger(0,bg,OBJPROP_BGCOLOR,C'14,32,62');
      ObjectSetInteger(0,bg,OBJPROP_BORDER_TYPE,BORDER_FLAT);
      ObjectSetInteger(0,bg,OBJPROP_COLOR,C'70,110,170');
      ObjectSetInteger(0,bg,OBJPROP_SELECTABLE,false);
      ObjectSetInteger(0,bg,OBJPROP_HIDDEN,true);
   }
   ObjectSetInteger(0,bg,OBJPROP_XDISTANCE,PainelX); ObjectSetInteger(0,bg,OBJPROP_YDISTANCE,PainelY);
   ObjectSetInteger(0,bg,OBJPROP_XSIZE,300); ObjectSetInteger(0,bg,OBJPROP_YSIZE,300);
   color rot=C'110,150,200', br=clrWhite, verde=C'80,230,120', verm=C'240,80,80';
   MqlTick t; SymbolInfoTick(_Symbol,t);
   Texto("T0",8,6,"EA14 PRECO REATIVO v2",C'120,230,120',10);
   Texto("A0",8,26,"Hora servidor",rot); Texto("A1",110,26,"Ativo",rot); Texto("A2",200,26,"Preco",rot);
   Texto("B0",8,40,TimeToString(TimeCurrent(),TIME_SECONDS),br,9); Texto("B1",110,40,_Symbol,br,9); Texto("B2",200,40,DoubleToString(t.bid,_Digits),br,9);
   Texto("C0",8,58,"Spread: "+DoubleToString((t.ask-t.bid)/_Point,0),rot);
   Texto("C1",110,58,"Eficiencia",rot); Texto("C2",200,58,"Resultado",rot);
   string nomes[4]={"Dia","Semana","Mes","Total"};
   Estat es[4]; es[0]=eDia; es[1]=eSemana; es[2]=eMes; es[3]=eTotal;
   for(int i=0;i<4;i++)
   {
      Texto("D"+IntegerToString(i),8,72+i*14,nomes[i],rot,9);
      Texto("E"+IntegerToString(i),110,72+i*14,Ef(es[i]),es[i].lucro>=0?verde:verm,9);
      Texto("F"+IntegerToString(i),200,72+i*14,DoubleToString(es[i].lucro,2),es[i].lucro>=0?verde:verm,9);
   }
   Texto("G0",8,134,"Conta",rot); Texto("G1",110,134,"Lucro aberto",rot); Texto("G2",200,134,"Niveis",rot);
   Texto("H0",8,148,contaNetting?"Netting":"Hedging",br,9);
   Texto("H1",110,148,DoubleToString(c.lucro,2),c.lucro>=0?verde:verm,9);
   Texto("H2",200,148,StringFormat("%d/%d",c.n>0?niveisCiclo:0,NiveisMaximos),br,9);
   Texto("L0",8,166,"Dia+aberto",rot); Texto("L1",110,166,"Pico do dia",rot); Texto("L2",200,166,ModoLote==LOTE_RECUPERACAO?"Debito/Perdas":"Mart./Perdas",rot);
   double dia=eDia.lucro+c.lucro;
   Texto("M0",8,180,DoubleToString(dia,2),dia>=0?verde:verm,9);
   Texto("M1",110,180,DoubleToString(picoDia,2)+(AtivarProtecaoDia>0 && picoDia>=AtivarProtecaoDia?" (trav.)":""),br,9);
   Texto("M2",200,180,ModoLote==LOTE_RECUPERACAO?StringFormat("%.0f / %d",debitoDia,perdasSeguidas):StringFormat("%d / %d",passoMartingale,perdasSeguidas),br,9);
   Texto("I0",8,200,"Lado",rot); Texto("I1",60,200,"Volume",rot); Texto("I2",120,200,"Preco medio",rot); Texto("I3",200,200,"Pontos",rot);
   double pts=0; if(c.n>0) pts=(c.lado>0?t.bid-c.precoMedio:c.precoMedio-t.ask)/_Point;
   Texto("J0",8,214,"Buy",C'80,160,255',9);  Texto("J1",60,214,DoubleToString(c.lado>0?c.vol:0,2),br,9);
   Texto("J2",120,214,c.lado>0?DoubleToString(c.precoMedio,0):"0",br,9); Texto("J3",200,214,c.lado>0?DoubleToString(pts,0):"0",pts>=0?verde:verm,9);
   Texto("K0",8,228,"Sell",C'240,120,80',9); Texto("K1",60,228,DoubleToString(c.lado<0?c.vol:0,2),br,9);
   Texto("K2",120,228,c.lado<0?DoubleToString(c.precoMedio,0):"0",br,9); Texto("K3",200,228,c.lado<0?DoubleToString(pts,0):"0",pts>=0?verde:verm,9);
   string bt=prefixo+"ZERAR";
   if(ObjectFind(0,bt)<0)
   {
      ObjectCreate(0,bt,OBJ_BUTTON,0,0,0);
      ObjectSetInteger(0,bt,OBJPROP_CORNER,CORNER_LEFT_UPPER);
      ObjectSetString(0,bt,OBJPROP_TEXT,"Zerar");
      ObjectSetInteger(0,bt,OBJPROP_BGCOLOR,C'140,230,140');
      ObjectSetInteger(0,bt,OBJPROP_COLOR,C'20,60,20');
      ObjectSetInteger(0,bt,OBJPROP_HIDDEN,true);
   }
   ObjectSetInteger(0,bt,OBJPROP_XDISTANCE,PainelX+20); ObjectSetInteger(0,bt,OBJPROP_YDISTANCE,PainelY+248);
   ObjectSetInteger(0,bt,OBJPROP_XSIZE,260); ObjectSetInteger(0,bt,OBJPROP_YSIZE,20);
   Texto("S0",8,278,"Estado: "+estado,C'230,210,120');
   ChartRedraw(0);
}

void LimparObjetos() { for(int i=ObjectsTotal(0,0,-1)-1;i>=0;i--) { string n=ObjectName(0,i,0,-1); if(StringFind(n,prefixo)==0) ObjectDelete(0,n); } }

//+------------------------------------------------------------------+
int OnInit()
{
   testador=(bool)MQLInfoInteger(MQL_TESTER);
   minInicio=ConverterHorario(HoraInicio); minFim=ConverterHorario(HoraFim); minZeragem=ConverterHorario(HoraZeragem);
   if(minInicio==-2 || minFim==-2 || minZeragem==-2) { Print("EA14: horario invalido (use HH:MM ou 0)."); return INIT_PARAMETERS_INCORRECT; }
   if(JanelaVelas<2 || MovimentoMinimoPontos<0 || CorpoMinimoReacao<0 || CorpoMinimoReacao>1 || VelasMaximasDesdeExtremo<0 || Contratos<=0 ||
      EspacamentoGradePontos<=0 || NiveisMaximos<1 || NiveisMaximos>10 || MultiplicadorGrade<=0 || MultiplicadorAposPerda<1 ||
      PassosMaximosMartingale<0 || AlvoPontos<=0 || StopPontos<0 || TrailingInicioPontos<0 || TrailingDistanciaPontos<0 ||
      PerdaMaximaDia<0 || GanhoMaximoDia<0 || CiclosMaximosDia<0 || PerdasSeguidasMaximas<0 || EsperaAposCicloVelas<0 || DesvioMaximoPontos<0 ||
      StopFinanceiroCiclo<0 || LimiteContratosTotal<0 || AtivarProtecaoDia<0 || RecuoMaximoDia<0 || PeriodoEMA<1 || SpreadMaximoPontos<0 ||
      LoteMaximo<0 || DegrauAntiMartingale<0 || MargemEscorregamentoPontos<0)
   { Print("EA14: parametros invalidos (niveis 1..10, corpo 0..1, multiplicadores >= 1, valores nao negativos)."); return INIT_PARAMETERS_INCORRECT; }
   if(StopPontos>0 && BaseStop==STOP_PRIMEIRA && NiveisMaximos>1 && StopPontos<=(NiveisMaximos-1)*EspacamentoGradePontos)
      Print("ATENCAO: o stop fica antes do ultimo nivel da grade; os niveis alem do stop nunca serao usados.");
   if(LimiteContratosTotal>0 && LimiteContratosTotal<Contratos)
      Print("ATENCAO: LimiteContratosTotal menor que Contratos; a entrada sera reduzida ao limite.");
   if(LimiteContratosTotal>0 && LimiteContratosTotal<=Contratos && (NiveisMaximos>1 || PassosMaximosMartingale>0))
      Print("ATENCAO: com LimiteContratosTotal = Contratos, grade e martingale nao conseguem aumentar a posicao.");
   if(TrailingInicioPontos>0 && TrailingDistanciaPontos>=TrailingInicioPontos)
      Print("ATENCAO: TrailingDistanciaPontos >= TrailingInicioPontos; o trailing nao trava lucro ao ser ativado.");

   if(RespeitarOrcamentoDia && PerdaMaximaDia>0 && StopPontos<=0 && StopFinanceiroCiclo<=0)
      Print("ATENCAO: sem StopPontos nem StopFinanceiroCiclo o orcamento do dia nao consegue limitar o lote; so a PerdaMaximaDia fecha a posicao.");
   if(ModoLote==LOTE_RECUPERACAO && StopFinanceiroCiclo>0)
      Print("ATENCAO: no modo recuperacao use StopFinanceiroCiclo=0; um stop em R$ fixo encolhe o stop em pontos quando o lote aumenta.");
   contaNetting=((ENUM_ACCOUNT_MARGIN_MODE)AccountInfoInteger(ACCOUNT_MARGIN_MODE)!=ACCOUNT_MARGIN_MODE_RETAIL_HEDGING);
   negociador.SetExpertMagicNumber((ulong)NumeroMagico);
   negociador.SetDeviationInPoints((ulong)DesvioMaximoPontos);
   negociador.SetTypeFillingBySymbol(_Symbol);
   negociador.LogLevel(LOG_LEVEL_ERRORS);
   prefixo="EA14_"+IntegerToString(NumeroMagico)+"_";

   minFimFaixa=ConverterHorario(HoraFimFaixa);
   if(ModoSinal==SINAL_ROMPIMENTO && minFimFaixa<0) { Print("EA14: HoraFimFaixa invalida (HH:MM)."); return INIT_PARAMETERS_INCORRECT; }
   if(JanelaFluxoSegundos<1 || VolumeMinimoFluxo<0 || DesequilibrioMinimo<0 || DesequilibrioMinimo>1 || EsperaEntreEntradasSegundos<0 || TempoMaximoOperacaoSegundos<0)
   { Print("EA14: parametros do grupo 02C invalidos."); return INIT_PARAMETERS_INCORRECT; }
   if(FaixaMinimaPontos<0 || FaixaMaximaPontos<0 || EntradasPorLadoDia<0 || ToqueVwapPontos<0) { Print("EA14: parametros do grupo 02B invalidos."); return INIT_PARAMETERS_INCORRECT; }
   if(FiltrarTendencia || ModoSinal==SINAL_VWAP)
   {
      hEMA=iMA(_Symbol,TempoGrafico,PeriodoEMA,0,MODE_EMA,PRICE_CLOSE);
      if(hEMA==INVALID_HANDLE) { Print("EA14: falha ao criar a EMA"); return INIT_FAILED; }
   }

   // Retoma estado do dia e um ciclo aberto (ex.: reinicio do terminal).
   if(!testador)
   {
      datetime hoje=InicioDia(TimeCurrent());
      if((datetime)LerGV("DIA",0)==hoje)
      {
         diaAtual=hoje; picoDia=LerGV("PICO",0); perdasSeguidas=(int)LerGV("PERDAS",0);
         diaBloqueado=(LerGV("BLOQ",0)>0); if(diaBloqueado) motivoBloqueio="Dia encerrado (retomado apos reinicio)";
         passoMartingale=(int)LerGV("PASSO",0); debitoDia=LerGV("DEB",0);
      }
      else if(!ZerarMartingaleNovoDia) passoMartingale=(int)LerGV("PASSO",0);
   }
   Cesta c; LerCesta(c);
   if(c.n>0)
   {
      precoPrimeiraEntrada=LerGV("P1",c.precoPrimeira);
      precoUltimaEntrada=LerGV("PU",c.precoUltima);
      niveisCiclo=(int)LerGV("N",MathMax(1,c.n));
      inicioCiclo=(datetime)LerGV("IC",0);
      loteBaseCiclo=LerGV("LB",LoteBase());
   }

   visual=(!testador || MQLInfoInteger(MQL_VISUAL_MODE));
   if(visual)
   {
      ChartSetInteger(0,CHART_FOREGROUND,false);
      // Timer so fora do testador: no teste visual o painel e atualizado a cada vela (OnTick).
      if(!testador) EventSetTimer(1);
      estado=(AmbientePermitido()?"Aguardando":"Bloqueado neste ambiente (grupo 01)");
      AtualizarHistorico(); Painel();
   }

   double vp=ValorPonto();
   PrintFormat("EA14 v2.31 iniciado (%s): %s, janela %d velas, movimento %d pts, extremo nas ultimas %d velas, %.0f contratos, grade %d pts x %d niveis (mult %.2f), martingale %.2f x %d passos, alvo %d, stop %d",
               contaNetting?"NETTING":"HEDGING",EnumToString(ModoSinal),JanelaVelas,MovimentoMinimoPontos,VelasMaximasDesdeExtremo,
               Contratos,EspacamentoGradePontos,NiveisMaximos,MultiplicadorGrade,MultiplicadorAposPerda,PassosMaximosMartingale,AlvoPontos,StopPontos);
   if(vp>0 && StopPontos>0)
   {
      double ganho=AlvoPontos*vp*Contratos, perda=StopPontos*vp*Contratos;
      if(StopFinanceiroCiclo>0) perda=MathMin(perda,StopFinanceiroCiclo);
      PrintFormat("EA14: 1a entrada ganha ~R$ %.2f no alvo e perde ~R$ %.2f no stop; precisa acertar mais de %.0f%% dos ciclos so para empatar (sem custos).",
                  ganho,perda,100.0*perda/(ganho+perda));
   }
   return INIT_SUCCEEDED;
}

void OnDeinit(const int r)
{
   if(hEMA!=INVALID_HANDLE) IndicatorRelease(hEMA);
   if(visual) { if(!testador) EventKillTimer(); LimparObjetos(); ChartRedraw(0); }
}
void OnTimer() { AtualizarHistorico(); Painel(); }
void OnTradeTransaction(const MqlTradeTransaction &tr,const MqlTradeRequest &rq,const MqlTradeResult &rs) { if(tr.type==TRADE_TRANSACTION_DEAL_ADD) historicoSujo=true; }
void OnChartEvent(const int id,const long &l,const double &d,const string &s)
{
   if(id==CHARTEVENT_OBJECT_CLICK && s==prefixo+"ZERAR")
   {
      ObjectSetInteger(0,s,OBJPROP_STATE,false);
      FecharTudo("botao Zerar"); estado="Zerado pelo botao"; Painel();
   }
}

// Criterio de otimizacao: lucro / drawdown x fator de lucro x (fracao de dias positivos)^2.
double OnTester()
{
   double ops=TesterStatistics(STAT_TRADES), lucro=TesterStatistics(STAT_PROFIT), dd=TesterStatistics(STAT_EQUITY_DD), pf=TesterStatistics(STAT_PROFIT_FACTOR);
   int dias=0, positivos=0;
   double piorDia=0;
   if(HistorySelect(0,TimeCurrent()+86400))
   {
      datetime dAtual=0; double rDia=0;
      int n=HistoryDealsTotal();
      for(int i=0;i<=n;i++)
      {
         bool ok=false; datetime d=0; double r=0;
         if(i<n)
         {
            ulong tk=HistoryDealGetTicket(i);
            if(tk>0 && HistoryDealGetString(tk,DEAL_SYMBOL)==_Symbol && HistoryDealGetInteger(tk,DEAL_MAGIC)==NumeroMagico)
            {
               long tp=HistoryDealGetInteger(tk,DEAL_TYPE);
               if(tp==DEAL_TYPE_BUY || tp==DEAL_TYPE_SELL)
               {
                  ok=true; d=InicioDia((datetime)HistoryDealGetInteger(tk,DEAL_TIME));
                  r=HistoryDealGetDouble(tk,DEAL_PROFIT)+HistoryDealGetDouble(tk,DEAL_COMMISSION)+HistoryDealGetDouble(tk,DEAL_SWAP)+HistoryDealGetDouble(tk,DEAL_FEE);
               }
            }
         }
         if((i==n || (ok && d!=dAtual)) && dAtual>0)
         {
            dias++; if(rDia>0) positivos++; if(rDia<piorDia) piorDia=rDia;
            rDia=0; dAtual=0;
         }
         if(ok) { if(dAtual==0) dAtual=d; rDia+=r; }
      }
   }
   double frac=(dias>0?(double)positivos/dias:0);
   PrintFormat("EA14 teste: %d dias operados, %d positivos (%.0f%%), pior dia R$ %.2f",dias,positivos,100.0*frac,piorDia);
   if(ops<30 || lucro<=0) return 0;
   if(dd<=0) dd=1;
   return lucro/dd*MathMin(pf,5.0)*frac*frac;
}

//+------------------------------------------------------------------+
void OnTick()
{
   VerificarNovoDia();
   AtualizarHistorico();
   if(visual && testador)
   {
      datetime b=iTime(_Symbol,PERIOD_M1,0);
      if(b!=ultimaBarraPainel) { ultimaBarraPainel=b; Painel(); }
   }
   if(!AmbientePermitido()) { estado="Bloqueado neste ambiente (grupo 01)"; return; }
   if(!TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) || !MQLInfoInteger(MQL_TRADE_ALLOWED)) { estado="Algotrading desligado"; return; }

   Cesta c; LerCesta(c);
   if(c.n==0 && niveisCiclo>0) { FinalizarCiclo(); AtualizarHistorico(); }

   if(minZeragem>=0 && MinutoAtual()>=minZeragem) { if(c.n>0) FecharTudo("zeragem"); estado="Horario de zeragem"; return; }

   if(ChecarLimitesDia(c)) { estado="Dia encerrado: "+motivoBloqueio; return; }

   if(c.n>0)
   {
      if(precoPrimeiraEntrada<=0) precoPrimeiraEntrada=c.precoPrimeira;
      if(precoUltimaEntrada<=0) precoUltimaEntrada=c.precoUltima;
      if(niveisCiclo<=0) { niveisCiclo=1; AtualizarProtecaoServidor(c); }
      if(loteBaseCiclo<=0) loteBaseCiclo=LoteBase();
      if(GerenciarSaida(c)) return;
      estado=StringFormat("%s %.0f contr. | medio %s | nivel %d/%d",c.lado>0?"Comprado":"Vendido",c.vol,DoubleToString(c.precoMedio,_Digits),niveisCiclo,NiveisMaximos);
      // Grade: novo nivel quando o preco anda X pontos contra a ultima entrada.
      if(niveisCiclo<NiveisMaximos)
      {
         MqlTick t; if(!SymbolInfoTick(_Symbol,t)) return;
         double precoContra=(c.lado>0?t.ask:t.bid);
         bool contra=(c.lado>0?precoContra<=precoUltimaEntrada-EspacamentoGradePontos*_Point:precoContra>=precoUltimaEntrada+EspacamentoGradePontos*_Point);
         string sp="";
         if(contra && SpreadOk(sp) && ConfirmacaoGrade(c.lado))
         {
            double v=LoteNoOrcamento(c.lado,LoteNivel(niveisCiclo+1),c,precoContra);
            if(v<=0) estado+=" | limite de contratos/orcamento";
            else if(Abrir(c.lado,v,"EA14 nivel "+IntegerToString(niveisCiclo+1)))
            {
               niveisCiclo++; SalvarEstado();
               Cesta c2; LerCesta(c2); AtualizarProtecaoServidor(c2);
               PrintFormat("EA14: nivel %d, %.0f contratos em %s (total %.0f, medio %s)",niveisCiclo,v,DoubleToString(precoUltimaEntrada,_Digits),c2.vol,DoubleToString(c2.precoMedio,_Digits));
            }
         }
      }
      return;
   }

   // Sem posicao: novo ciclo (uma vez por vela).
   if(ModoSinal==SINAL_FLUXO)
   {  // fluxo: avalia a cada segundo, com pausa entre ciclos
      if(fimUltimoCiclo>0 && TimeCurrent()-fimUltimoCiclo<EsperaEntreEntradasSegundos) { estado="Pausa entre entradas"; return; }
   }
   else
   {
      datetime barra=iTime(_Symbol,TempoGrafico,0);
      if(barra==0 || barra==ultimaBarra) return;
      ultimaBarra=barra;
   }
   int agora=MinutoAtual(), ini=(minInicio<0?0:minInicio), fim=(minFim<0?24*60:minFim);
   if(!(ini<=fim?(agora>=ini && agora<fim):(agora>=ini || agora<fim))) { estado="Fora do horario"; return; }
   if(CiclosMaximosDia>0 && eDia.ciclos>=CiclosMaximosDia) { estado="Limite de ciclos do dia"; return; }
   if(fimUltimoCiclo>0 && TimeCurrent()-fimUltimoCiclo<EsperaAposCicloVelas*PeriodSeconds(TempoGrafico)) { estado="Espera apos ciclo"; return; }
   string sp="";
   if(!SpreadOk(sp)) { estado=sp; return; }
   int s=Sinal();
   if(s==0)
   {
      if(ModoSinal==SINAL_FLUXO)
         estado=StringFormat("Fluxo: %.0f contr., deseq %+.2f, %+.0f pts (%d negocios%s)",fluxoVol,fluxoDeseq,fluxoMov,fluxoTicks,
                             fluxoTicks>0 && fluxoComFlag==0?", sem flag: lado estimado":"");
      else estado="Aguardando reacao do preco";
      return;
   }
   if((s>0 && !PermitirCompras) || (s<0 && !PermitirVendas)) return;
   if(!TendenciaOk(s)) { estado="Sinal contra a EMA"; return; }
   for(int i=PositionsTotal()-1;i>=0;i--) { ulong tk=PositionGetTicket(i); if(tk>0 && PositionSelectByTicket(tk) && PositionGetString(POSITION_SYMBOL)==_Symbol) { estado="Outra posicao no ativo"; return; } }
   loteBaseCiclo=LoteBase();
   Cesta vazia; LerCesta(vazia);
   MqlTick tk; if(!SymbolInfoTick(_Symbol,tk)) return;
   double v=LoteNoOrcamento(s,loteBaseCiclo,vazia,s>0?tk.ask:tk.bid);
   if(v<=0)
   {
      if(RespeitarOrcamentoDia && PerdaMaximaDia>0) BloquearDia(StringFormat("orcamento do dia esgotado (resta R$ %.2f)",OrcamentoRestante()));
      estado="Lote fora do limite/orcamento"; return;
   }
   if(Abrir(s,v,"EA14 nivel 1"))
   {
      niveisCiclo=1; melhorSL=0; precoPrimeiraEntrada=precoUltimaEntrada; inicioCiclo=TimeCurrent(); SalvarEstado();
      if(s>0) comprasDia++; else vendasDia++;
      Cesta c2; LerCesta(c2); AtualizarProtecaoServidor(c2);
      PrintFormat("EA14: %s %.0f contratos em %s (reacao, passo %d, debito R$ %.2f, resta no dia R$ %.2f)",s>0?"compra":"venda",v,DoubleToString(precoPrimeiraEntrada,_Digits),passoMartingale,debitoDia,OrcamentoRestante());
   }
}
//+------------------------------------------------------------------+
