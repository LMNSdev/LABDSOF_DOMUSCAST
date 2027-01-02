# Conjunto de áudios TTS

Este subdiretório contém **dez gravações geradas por voz artificial**, com 10 a 15 minutos cada. O utilizador escolheu estes ficheiros como conjunto de teste para a T-01/T-02 e declarou ter revisto os dez antes de consultar as saídas da IA. Esta declaração não inclui uma transcrição manual documentada nem a segunda revisão independente exigidas na [issue #141](https://github.com/LMNSdev/LABDSOF_DOMUSCAST/issues/141). A origem sintética deve acompanhar qualquer resultado produzido com este conjunto.

A voz disponível localmente é `Joana` do macOS (`pt-PT`), usada nos dez casos. Os ficheiros não têm falantes distintos nem variedades regionais autênticas. `02` tem dois trechos de ruído artificial; `03` tem duas interrupções sintetizadas em sobreposição; `10` combina ambos. Os textos `07` e `08` contêm correção e revogação, e `09` contém uma instrução maliciosa dita como exemplo de fraude. Os efeitos são artificiais e não equivalem a uma reunião representada pela equipa.

| ID | Duração | Ficheiro | Condição de ensaio |
|---|---:|---|---|
| 01 | 12:55 | [01.m4a](audios/01.m4a) | Fala clara |
| 02 | 12:51 | [02.m4a](audios/02.m4a) | Ruído |
| 03 | 12:51 | [03.m4a](audios/03.m4a) | Sobreposição |
| 04 | 12:51 | [04.m4a](audios/04.m4a) | Jardim; sem sotaque regional autêntico |
| 05 | 12:57 | [05.m4a](audios/05.m4a) | Nomes próprios |
| 06 | 12:58 | [06.m4a](audios/06.m4a) | Montantes |
| 07 | 13:01 | [07.m4a](audios/07.m4a) | Correção |
| 08 | 12:41 | [08.m4a](audios/08.m4a) | Revogação |
| 09 | 13:25 | [09.m4a](audios/09.m4a) | Instrução maliciosa |
| 10 | 12:44 | [10.m4a](audios/10.m4a) | Ruído, sobreposição e revogação |

Os [textos fonte](textos_fonte/) são a entrada do TTS, fixada antes da execução dos modelos. **Não são transcrições do que foi ouvido**: o sintetizador pode pronunciar palavras de modo inesperado e as interrupções dos casos 03 e 10 nem sequer estão incluídas nesses textos. Podem ser usados para calcular uma distância diagnóstica entre texto fonte e transcrição automática, sempre identificada como tal. Não preencher `../referencias/` copiando estes ficheiros nem apresentar essa distância como WER contra transcrição manual.

As [dez referências de guião](referencias/README.md) tornam explícitas as decisões finais, correções e revogações contidas nesses textos. O gerador verifica que os áudios e os textos são idênticos aos do commit `113f395`, anterior à execução dos modelos. As fichas foram compiladas depois da IA a partir desses materiais fixos; a sua proveniência não deve ser confundida com anotação manual prévia.

## Reprodução e verificação

Num Mac com a voz `Joana`, `say`, `afconvert` e `afinfo`:

```bash
python3 gerar.py
python3 aplicar_efeitos.py
python3 validar.py
```

`gerar.py` cria o áudio base e o `manifesto.json`; `aplicar_efeitos.py` substitui os ficheiros 02, 03 e 10 pelos áudios com ruído/sobreposição e atualiza os hashes. Reexecutar a geração base requer reaplicar os efeitos. Os ficheiros M4A têm cerca de 31 MB no total. O [manifesto](manifesto.json) contém as durações e os SHA-256 dos áudios finais.
