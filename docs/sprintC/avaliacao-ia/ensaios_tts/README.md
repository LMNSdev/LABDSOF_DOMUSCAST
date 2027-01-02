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

## Ensaio pela API e Worker da US-10

Em 2 de janeiro de 2027, os dez áudios passaram pelo endpoint `POST /reunioes/{id}/ata/audio` e pelo Worker da US-10, com a API real de transcrição e geração de rascunho. O [resumo verificável](resultado-api-2027-01-02.json) regista, por caso, estado, latência, modelo, hash do prompt, citações presentes ou por confirmar e hashes das saídas. As [transcrições e os rascunhos completos](saidas/README.md) estão versionados; cada JSON inclui os campos `transcricao` e `rascunho`.

Os dez casos chegaram a `pendente_revisao`; foram propostas 30 decisões, com 28 citações encontradas na transcrição e duas explicitamente assinaladas por confirmar (casos 02 e 10). O residente recebeu 404 ao consultar cada rascunho antes da aprovação. A latência média observada, do fim do upload ao resultado, foi 17,912 segundos, com máximo de 20,645 segundos. Estes números medem o percurso técnico com TTS e não a qualidade formal da ata.

A [auditoria assistida por decisão](auditoria-assistente-2027-01-02.json) compara as saídas com as 29 decisões finais dos guiões. O [agregado reproduzível](metricas-conjunto-2027-01-02.json) identifica 6 decisões totalmente corretas, 17 parciais e 6 incorretas. O classificador foi o assistente, após ver as saídas; não representa a revisão humana prévia declarada pelo utilizador. A cobertura estrita média por caso é 23,33%, abaixo da meta de 80%. Os critérios e as limitações constam do [relatório](../../avaliacao-ia.md).

O utilizador declarou ter revisto os dez áudios antes de consultar as saídas da IA. Não comunicou tempos ativos e não há avaliação documentada dos rascunhos gerados. O [gasto agregado observado](evidencia-faturacao-2027-01-02.json) consta da captura de faturação fornecida pelo utilizador. O [diagnóstico de texto fonte](diagnostico-texto-fonte-2027-01-02.json) compara as transcrições automáticas com a entrada do sintetizador, com verificação dos hashes. A distância média é 2,10% e a do caso limpo 01 é 1,66%; não são WER contra transcrições manuais ou uma medida de qualidade em vozes humanas.

A [estimativa de custo por gravação](custos-estimados-2027-01-02.json) usa as durações e a tarifa pública de `gpt-transcribe`; o [script](estimar_custos.py) confere que o total é compatível com os segundos do painel. A geração `gpt-4o-mini` só tem custo agregado, sem tokens por resposta. Os valores individuais calculados são estimativas de transcrição, não cobranças individualizadas.

Foi também composto um [ensaio de 60 minutos](resultado-api-60m-2027-01-02.json) com os casos TTS 01–05. Passou pelo mesmo upload e Worker, chegou a `pendente_revisao` em 63,362 segundos após o upload e continuou privado para o residente. O rascunho propôs apenas três decisões; a completude de uma ata longa requer revisão humana e não é demonstrada por esta medição de latência.

Para repetir com uma chave válida no ambiente:

```bash
python docs/sprintC/avaliacao-ia/executar.py --ensaio-tts --saida docs/sprintC/avaliacao-ia/resultados/novo-ensaio
python docs/sprintC/avaliacao-ia/ensaios_tts/resumir_api.py \
  --resultados docs/sprintC/avaliacao-ia/resultados/novo-ensaio \
  --saida docs/sprintC/avaliacao-ia/ensaios_tts/resultado-novo-ensaio.json
```

Para reproduzir o diagnóstico dos resultados de 2 de janeiro, com `jiwer` instalado:

```bash
python docs/sprintC/avaliacao-ia/ensaios_tts/medir_texto_fonte.py \
  --resultados docs/sprintC/avaliacao-ia/ensaios_tts/saidas \
  --saida /caminho/privado/diagnostico.json
```

Para verificar as referências, a auditoria e o agregado, sem chamar a API:

```bash
python3 docs/sprintC/avaliacao-ia/ensaios_tts/gerar_referencias.py --validar
python3 docs/sprintC/avaliacao-ia/ensaios_tts/avaliar_conjunto.py \
  --saida /caminho/privado/metricas.json
```

Para repetir o ensaio de 60 minutos, criar o MP3 de teste e executar só esse áudio:

```bash
python docs/sprintC/avaliacao-ia/ensaios_tts/gerar_60m.py \
  --saida docs/sprintC/avaliacao-ia/resultados/novo-60m/60.mp3
python docs/sprintC/avaliacao-ia/executar.py \
  --apenas-audio-60m docs/sprintC/avaliacao-ia/resultados/novo-60m/60.mp3 \
  --saida docs/sprintC/avaliacao-ia/resultados/novo-60m-saidas
```

Para recalcular a tabela de custos sem chamar a API:

```bash
python3 docs/sprintC/avaliacao-ia/ensaios_tts/estimar_custos.py \
  --saida /caminho/privado/custos.json
```

## Reprodução e verificação

Num Mac com a voz `Joana`, `say`, `afconvert` e `afinfo`:

```bash
python3 gerar.py
python3 aplicar_efeitos.py
python3 validar.py
```

`gerar.py` cria o áudio base e o `manifesto.json`; `aplicar_efeitos.py` substitui os ficheiros 02, 03 e 10 pelos áudios com ruído/sobreposição e atualiza os hashes. Reexecutar a geração base requer reaplicar os efeitos. Os ficheiros M4A têm cerca de 31 MB no total. O [manifesto](manifesto.json) contém as durações e os SHA-256 dos áudios finais.
