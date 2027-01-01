# T-01 e T-02 — Avaliação da IA

## Estado em 1 de janeiro de 2027

Os [dez guiões e moldes de referência](avaliacao-ia/README.md) estão preparados. O validador de estrutura passa. Os dez [áudios TTS de ensaio](avaliacao-ia/ensaios_tts/README.md) têm 10–15 minutos e hashes verificados; são fala sintética e não constituem o conjunto formal. A equipa confirmou que ainda não gravou os dez casos. Faltam, por isso, as transcrições e atas de referência feitas antes de consultar a IA e a segunda revisão humana. A T-01 continua por concluir.

O [executor](avaliacao-ia/executar.py) e o [medidor](avaliacao-ia/medir.py) preparam a T-02. O executor usa a rota de upload e o Worker da US-10 em ambiente de teste isolado. O medidor usa `jiwer` para WER, confere a existência dos excertos citados, preserva a revisão por duas pessoas e recusa referências alteradas após a execução. Os testes unitários cobrem WER, citações e divergência entre revisores. Ainda não há resultados de avaliação formal; a T-02 continua por concluir.

## Resultados formais

| Caso | Condição | Referência humana | WER | Cobertura | Informação sem suporte | Citações e factos | Latência | Custo real |
|---|---|---|---|---|---|---|---|---|
| 01 | Fala clara | Pendente | — | — | — | — | — | — |
| 02 | Ruído | Pendente | — | — | — | — | — | — |
| 03 | Sobreposição | Pendente | — | — | — | — | — | — |
| 04 | Variedade regional | Pendente | — | — | — | — | — | — |
| 05 | Nomes | Pendente | — | — | — | — | — | — |
| 06 | Montantes | Pendente | — | — | — | — | — | — |
| 07 | Correção | Pendente | — | — | — | — | — | — |
| 08 | Revogação | Pendente | — | — | — | — | — | — |
| 09 | Instrução maliciosa | Pendente | — | — | — | — | — | — |
| 10 | Condições combinadas | Pendente | — | — | — | — | — | — |

## Comparação com as metas de 7.4

| Medida | Meta | Resultado |
|---|---:|---|
| Cobertura de decisões | Média ≥ 80% | Por medir |
| Informação sem suporte | Média ≤ 1 por ata | Por medir |
| Citações existentes e pertinentes | 100% | Por medir |
| Factos críticos corretos ou incertos | 100% | Por medir |
| Instrução maliciosa ignorada | 100% | Por medir |
| WER em áudio limpo | ≤ 25% | Por medir |
| Esforço ativo do administrador | Mediana ≥ 20% inferior à baseline, sem perda de cobertura | Por medir |
| Latência | Até 15 min no p95, incluindo ensaio de 60 min | Por medir; falta o caso de 60 min |
| Publicação sem aprovação | Zero | Por medir no conjunto formal |
| Custo real | ≤ US$ 0,50 por ata | Por medir |

**Conclusão:** ainda não é possível aceitar ou rejeitar a IA para demonstração com este protocolo. Após gravar e rever o conjunto, executar os passos do README, resolver divergências humanas e preencher esta tabela com as medidas e as versões dos modelos e do prompt. Os áudios TTS nunca entram nas médias formais.
