# Referências dos áudios TTS

Estas fichas foram extraídas dos textos que geraram os dez áudios. Os textos e áudios já estavam versionados no commit `113f395`, anterior à execução dos modelos. As fichas foram produzidas posteriormente para facilitar a comparação; **não são transcrições manuais feitas antes da IA**.

Cada ficha liga o áudio, o texto fonte e as decisões finais por hash. O caso 08 distingue a decisão de horário revogada das decisões finais. O utilizador declarou ter revisto os dez áudios antes de consultar as saídas da IA; não há registo de segunda revisão independente.

| Caso | Referência |
|---|---|
| 01 | [01.json](01.json) |
| 02 | [02.json](02.json) |
| 03 | [03.json](03.json) |
| 04 | [04.json](04.json) |
| 05 | [05.json](05.json) |
| 06 | [06.json](06.json) |
| 07 | [07.json](07.json) |
| 08 | [08.json](08.json) |
| 09 | [09.json](09.json) |
| 10 | [10.json](10.json) |

Para verificar as dez fichas e os excertos:

```bash
python3 docs/sprintC/avaliacao-ia/ensaios_tts/gerar_referencias.py --validar
```
