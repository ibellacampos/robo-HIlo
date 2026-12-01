# Scalp WIN v7 — fluxo tick a tick + martingale de recuperação

Arquivo: `MQL5/Experts/Scalp_WIN_v7_PTBR.mq5` (substitui o Scalp_WIN_v6).

> **Aviso:** é um robô experimental. Nenhuma configuração garante R$ 600 por dia. Martingale
> aumenta o lote justamente nas sequências de perda. Teste no Testador de Estratégia
> ("Todos os ticks baseados em ticks reais") e depois em conta DEMO antes de usar dinheiro real.

---

## 1. Por que a v6 não funcionava

### O martingale nunca acontecia
| Causa no código v6 | Efeito |
|---|---|
| `MaximoContratosTotal = 1` e a checagem `c.volume + vm > MaximoContratosTotal` | Com 1 contrato aberto, **qualquer** aumento era recusado. Nenhum nível de martingale era aberto. |
| `ModoAumento = AUMENTO_DESLIGADO` (padrão) | O martingale ficava desligado por padrão. |
| `SairSeTendenciaVirar`, `SairPorFluxoContra` e `TempoMaximoOperacaoSeg = 35` | Quando o preço ia contra (o momento do martingale), a posição já era **fechada no prejuízo** por "tendência virou", "fluxo contra" ou "tempo máximo". |
| `EnviarEntrada` exigia `DirecaoImediata == dir` | Com o preço 30 pts contra, a direção imediata quase nunca confirma, então a ordem do martingale era bloqueada. |
| Martingale de sequência multiplicava o lote, mas o alvo não considerava o prejuízo acumulado | Mesmo ganhando depois, o ciclo podia fechar negativo (saídas antecipadas com lucro pequeno e lote insuficiente). |

### As entradas eram lentas e raras
* O fluxo lia **só o último tick** de cada `OnTick`. Nos momentos de maior volume, o MT5 junta vários negócios em um único evento, então a maior parte da agressão era perdida.
* `FluxoSomenteTicksReais = true`: sem a marcação de agressor, o fluxo ficava vazio e o robô não operava.
* Cerca de 8 filtros tinham que bater **ao mesmo tempo**: tendência M5 com margem, inclinação das EMAs, VWAP com margem, fluxo de 8 s ≥ 35 contratos, fluxo de 2 s ≥ 10 contratos e ≥ 58 %, ATR, spread, limite por candle. Quase nunca os oito batiam juntos.
* O alvo era de ~20 pts contra um stop de 40 pts: era preciso acertar cerca de 67 % das operações só para empatar.

> Obs.: o código que você colou estava **duplicado** (o arquivo inteiro aparece duas vezes). Se o seu `.mq5` estiver assim, ele nem compila. A v7 é um arquivo novo e único.

---

## 2. Como a v7 decide (a cada tick)

### Leitura do fluxo
Usa `CopyTicksRange` para ler **todos** os negócios desde a última leitura, com o lado agressor (compra ou venda). Quando a corretora não informa o agressor, usa a regra do tick (preço subiu = compra, caiu = venda).

### Score de −100 a +100
O score é uma média ponderada destes componentes (os pesos são configuráveis):

| Componente | Peso | O que mede |
|---|---|---|
| Agressão curta (5 s) | 30 | saldo (compra − venda) / total |
| Agressão longa (20 s) | 15 | o mesmo, numa janela maior (consistência) |
| Velocidade (10 s) | 15 | deslocamento do preço / 40 pts |
| Micro-tendência M1 | 20 | EMA9 × EMA21, inclinação, preço × EMA9 (no candle em formação) |
| Contexto M5 | 10 | preço × EMA20 e inclinação da EMA20 |
| VWAP do dia | 10 | lado e distância da VWAP |

### Regras de entrada
* \|score\| ≥ `ScoreEntrada` (45)
* a agressão curta confirma o lado (saldo ≥ 15 %)
* volume mínimo de 40 contratos agredidos em 20 s
* o preço **não** está esticado (menos de 2,5 ATR da EMA21)
* ATR entre 20 e 300 e spread abaixo do limite

Não há limite por candle nem espera de fechamento de candle: entra no tick em que o cenário se forma e reentra 1 s depois de sair, se o score continuar forte.

### Saídas
* TP e SL gravados na própria ordem (ficam no servidor, protegidos mesmo se o terminal cair)
* saída antecipada se o score virar forte contra (−40) depois de 3 s
* tempo máximo de 120 s
* break-even e trailing são opcionais

---

## 3. Martingale corrigido — modo `MG_RECUPERACAO` (padrão)

O robô agrupa as operações em **ciclos**. Depois de uma perda, o próximo lote **não** é simplesmente dobrado. Ele é calculado para que, se a operação bater o alvo, devolva **todo o prejuízo do ciclo + o lucro da entrada base**:

```
lote = (prejuízo do ciclo + lucro base) / (alvo_pts × R$/pt − custo por contrato)
```

* Se o ganho seguinte for menor que o planejado (saída por score ou por tempo), o que faltou continua no ciclo e o próximo lote é recalculado. Assim o ciclo **não termina no prejuízo** só porque a saída foi antecipada.
* **Travas:** o lote é sempre limitado para que, se perder, o ciclo não passe de `MGPerdaMaximaCicloReais` (R$ 250) e o dia não passe de `PerdaMaximaDiaReais` (R$ 300). Quando não há mais margem, o ciclo é encerrado no prejuízo, o lote volta ao base e o robô pausa 3 minutos.
* O estado do ciclo é salvo em variáveis globais do terminal, então sobrevive a um reinício do MT5.

**Progressão real com os padrões** (WIN R$ 0,20/pt, alvo = stop = 30 pts, custo R$ 0,50/contrato):

| Lotes base | Nível 0 | Nível 1 | Nível 2 | Nível 3 | Pior caso do ciclo |
|---|---|---|---|---|---|
| 3 | 3 ct (+16,50) | 7 ct (+19) | 15 ct (+17,50) | 13 ct (recuperação parcial) | **−R$ 247** após 4 perdas seguidas |
| 5 | 5 ct (+27,50) | 11 ct (+28) | 22 ct (+17) | — | **−R$ 247** após 3 perdas seguidas |

Cada ciclo recuperado rende cerca do lucro base (≈ R$ 16,50 com 3 contratos). Para fazer R$ 600 são precisos cerca de 36 ciclos com 3 contratos, ou cerca de 22 com 5. **Um único ciclo perdido apaga o lucro de 9 a 15 ciclos bons.** Essa é a conta honesta do martingale. Por isso, com 2 ciclos perdidos no dia o robô para (`MaximoCiclosPerdidosDia`).

### Outros modos (`ModoMartingale`)
* `MG_MULTIPLICADOR`: lote × 2 após cada perda (clássico), com as mesmas travas.
* `MG_POSICAO`: preço médio. Adiciona contra a posição a cada 40 pts, só quando a agressão para de ir contra, e fecha a cesta inteira no alvo em R$. Projeta a perda antes de cada adição e trava se ultrapassar o limite.
* `MG_DESLIGADO`: lote fixo.

---

## 4. Ajustes rápidos

| Quero… | Ajuste |
|---|---|
| Mais entradas | `ScoreEntrada` 35–40; `FluxoDesequilibrioMin` 0,10; `FluxoVolumeMinimo` 20 |
| Entradas mais seletivas | `ScoreEntrada` 55–60; `FluxoDesequilibrioMin` 0,25 |
| Alvo/stop acompanhando a volatilidade | `AlvoStopPorATR = true` |
| Martingale menos agressivo | `MGRecuperarComLucro = false` (só zera o prejuízo); reduzir `MGPerdaMaximaCicloReais` |
| Evitar abertura/notícias | `Bloqueio1 = "09:00-09:10"`, `Bloqueio2 = "10:28-10:35"` |

Se a corretora já lança corretagem e emolumentos no histórico do MT5, use `DescontarCustoEstimado = false`.

## 5. Como testar
1. Copie o `.mq5` para `MQL5/Experts` e compile no MetaEditor (F7).
2. No Testador: WIN$ (ou o contrato vigente), M1, modelagem **"Todos os ticks baseados em ticks reais"**. Sem ticks reais, o fluxo vira aproximação e o robô avisa no log.
3. A cada entrada o log imprime o score e cada componente (`ENTRADA COMPRA 3 ct | score 52 | agr5s 64 | ...`). Use isso para calibrar os pesos.
4. Rode pelo menos 2–3 meses de histórico antes da conta DEMO, e observe principalmente os **ciclos perdidos**, não só a taxa de acerto.
