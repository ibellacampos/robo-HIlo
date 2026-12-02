# Scalp WIN v8 — fluxo tick a tick + martingale 1-2-4-8 + diário de operações

Arquivos:
- `MQL5/Experts/Scalp_WIN_v8_PTBR.mq5`: o robô.
- `MQL5/Presets/Scalp_WIN_v8_dobro_sequencia.set`: martingale 1→2→4→8→16 em sequência.
- `MQL5/Presets/Scalp_WIN_v8_dobro_posicao.set`: martingale dentro da operação (1, depois +2, +4, +8).

> **Aviso:** é um robô experimental. Martingale não impede prejuízo: ele troca muitas perdas
> pequenas por poucas perdas grandes. O que define se o robô ganha dinheiro é a **taxa de
> acerto do sinal** (seção 4). Teste com ticks reais e em conta DEMO.

---

## 1. O que o backtest da v7 mostrou (01/09 a 26/11/2026)

| Dado do relatório | Leitura |
|---|---|
| 130.676 ticks em 3 meses; entradas sempre nos segundos :00, :20, :40, :59 | O teste rodou em **"OHLC de M1"**: são só 4 preços por minuto (abertura, máxima, mínima e fechamento). |
| Salto médio de **122 pts** entre um tick e o seguinte; alvo e stop de 30 pts | Cada operação era decidida pelo próximo ponto do candle. O robô comprava depois de "ver" o preço ir da mínima até a máxima, e o ponto seguinte era a mínima ou o fechamento. |
| Acerto de 16,7% com alvo = stop | Resultado de comprar no topo e vender no fundo de cada candle por causa dessa modelagem. **O teste não mede a estratégia**, que lê o fluxo tick a tick. |
| Operações nível 1 de **7 contratos repetidas 6 vezes seguidas**, sem passar para 15 | **Bug real da v7:** quando a operação abria e o stop era atingido antes do tick seguinte, o robô nunca via a posição. A perda não entrava no ciclo, então o martingale não subia de nível nem encerrava o ciclo. |
| Todos os dias pararam perto de −R$ 270, e de 21/10 em diante quase não operou | O saldo caiu de R$ 10.000 para R$ 461 e não sobrou margem para abrir ordens. |

**Correções na v8:**
1. A operação é marcada como aberta **no envio da ordem**, não no tick seguinte. Toda perda entra no ciclo.
2. O motivo da saída (alvo ou stop) vem do próprio negócio na corretora.
3. O lote é limitado à margem livre. Se não houver margem para o próximo nível, o ciclo é encerrado de forma controlada.
4. No Testador, o robô mede quantos ticks chegam por minuto. Se forem menos de 20, ele **não opera** e avisa no log `ERRO DE MODELAGEM` (pode ser desligado em `BloquearSemTicksReais`).

---

## 2. Martingale 1 → 2 → 4 → 8

### Modo `MG_DOBRO` (padrão): em sequência
Cada operação tem seu próprio stop. Depois de uma perda, o lote seguinte **dobra** e o **alvo é recalculado** para que, se bater, devolva todo o prejuízo do ciclo + o lucro da entrada base, já descontado o custo. Sem esse ajuste, dobrar com alvo igual ao stop **fecha o ciclo no prejuízo a partir do nível 3**, porque o custo cresce junto com o lote.

| Nível | Contratos | Alvo | Perda acumulada se der stop |
|---|---|---|---|
| 0 | 1 | 30 pts | R$ 6,50 |
| 1 | 2 | 35 pts | R$ 19,50 |
| 2 | 4 | 35 pts | R$ 45,50 |
| 3 | 8 | 35 pts | R$ 97,50 |
| 4 | 16 | 35 pts | **R$ 201,50 (ciclo perdido)** |

* Nos níveis de martingale, o robô **não** sai antes da hora por score ou tempo: a operação vai até o alvo ajustado ou o stop.
* Uma perda pequena (menos de 50% do stop planejado, como uma saída antecipada) não sobe o nível. Ela só aumenta o alvo da próxima operação.

### Modo `MG_POSICAO`: dentro da operação
Entra com 1 contrato. A cada 30 pts contra, e só quando a agressão parou de ir contra, adiciona 2, depois 4, depois 8. A cesta inteira fecha no preço médio + o lucro base. Antes de cada adição, o robô projeta a perda e trava se ela passar de R$ 250.

---

## 3. Diário de cada operação (CSV)

Arquivo: `<pasta de dados>\..\Common\Files\SWV8_diario.csv`. Abre direto no Excel (separador `;`, decimal com vírgula). No MT5, use **Arquivo → Abrir pasta de dados**, volte uma pasta e entre em `Common\Files`.

Cada linha tem:
- **Operação:** horário de entrada e de saída, duração, direção, contratos, nível do martingale.
- **Preços:** preço de entrada e de saída, alvo e stop.
- **Resultado:** em pontos e em R$, e o motivo da saída (alvo, stop, score contra, tempo, limite do dia).
- **MFE / MAE:** quanto a operação chegou a ficar a favor e contra.
- **Leitura do mercado na entrada:** score, agressão de 5 s e de 20 s, velocidade, M1, M5, VWAP, volume, ATR e spread.
- **Situação depois da saída:** saldo do ciclo e resultado do dia.

O mesmo resumo sai no log (aba Experts) como `OP #n ...`.

Com esse diário dá para descobrir **onde** o robô perde. Por exemplo: acerto por faixa de score, por horário, compras contra o M5, operações em que o MAE chegou ao stop mas o MFE passou de 20 pts (stop curto demais). Me envie o CSV do Testador ou da conta demo para eu calibrar.

---

## 4. A conta honesta: por que a meta depende da taxa de acerto

Simulação com o modo `MG_DOBRO`, 1 contrato base, alvo = stop = 30 pts, custo de R$ 0,50 por contrato:

| Acerto real | Ciclo perdido (−R$ 201) | Resultado médio por operação | 500 operações/dia |
|---|---|---|---|
| 45% | 1 a cada 20 ciclos | −R$ 2,33 | **−R$ 1.165** |
| 50% | 1 a cada 32 | −R$ 0,50 | −R$ 250 |
| 55% | 1 a cada 54 | +R$ 0,94 | +R$ 470 |
| 60% | 1 a cada 98 | +R$ 2,05 | +R$ 1.025 |

Com 2 contratos de base, os valores dobram, e o ciclo perdido chega a −R$ 195 já no nível 3.

**Conclusão:** o martingale não cria lucro. Com acerto de 50% ou menos, ele perde dinheiro mais rápido. A meta de R$ 600/dia com 500 operações exige acerto sustentado acima de ~55%, e só o diário com ticks reais vai mostrar se o sinal tem esse acerto.

**Custo:** 500 operações com média de ~2 contratos a R$ 0,50 dão cerca de **R$ 500 por dia em custos**. Confira o valor real na nota de corretagem e ajuste `CustoPorContratoReais`. Esse número decide se a operação frenética é viável.

---

## 4b. Proteção mensal (v8.1)

Criada a partir da análise de novembro de 2026 no backtest. Setembro e outubro tiveram 2,3% de ciclos perdidos; novembro teve 5,3%. O ponto de equilíbrio é 5,5%. Novembro chegou a +R$ 1.008 em 11/11 e devolveu tudo, fechando em −R$ 272.

**Como funciona:** quando o lucro do mês chega a R$ 800 (`ProtecaoMensalAtivaReais`), o robô passa a guardar o melhor fechamento do mês. A perda permitida em cada dia vira o **menor valor** entre os R$ 300 normais e a distância até o piso (50% do melhor resultado, `ProtecaoMensalPisoPct`). Se essa distância for menor que R$ 40, o robô não opera até o mês seguinte. O lote do martingale também respeita esse limite.

**Efeito simulado** sobre as 3.925 operações do backtest (líquido estimado):

| | Setembro | Outubro | Novembro |
|---|---|---|---|
| v8 | +5.433 | +5.816 | **−272** |
| v8.1 | +5.433 | +5.816 | **+466** |

Em setembro e outubro nada muda, porque eles nunca devolveram metade do pico.

**Limite dessa proteção:** ela só atua depois que o mês já lucrou R$ 800. Um mês que começa com vários dias de perda seguidos, antes de formar esse colchão, ainda pode fechar negativo. Nenhuma configuração garante 100% dos meses positivos.

## 5. Como testar
1. Compile no MetaEditor (F7).
2. No Testador: WIN$, M1, modelagem **"Todos os ticks baseados em ticks reais"**. Se o log mostrar `ERRO DE MODELAGEM`, a corretora não tem ticks reais para o período; teste um período mais curto e recente.
3. Carregue um dos `.set` na aba Parâmetros.
4. Ao final, abra o `SWV8_diario.csv` e me envie junto com o relatório.

## 6. Ajustes de frequência
| Quero… | Ajuste |
|---|---|
| Mais entradas | `ScoreEntrada` 30–35, `FluxoDesequilibrioMin` 0,08, `FluxoVolumeMinimo` 15, `ExigirFluxoLentoAFavor=false` |
| Mais acerto (menos entradas) | `ScoreEntrada` 50–60, `RecuoPontos` 10 (entra no recuo, não no topo) |
| Martingale mais curto | `MGNiveisMax` 3 (1-2-4-8, perda máxima do ciclo R$ 97,50) |
