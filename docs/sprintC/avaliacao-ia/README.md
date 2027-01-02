# T-01 — Conjunto de avaliação da IA

Este conjunto prepara a [avaliação de 7.4](../../sprintA/sprintA.md#74-abordagem-de-avaliação) e a [T-02](../backlog.md). Os dez guiões descrevem assembleias **inteiramente fictícias** em português europeu. Os ficheiros em `referencias/` são moldes, **não são atas de referência concluídas**. O utilizador escolheu os [dez áudios TTS](ensaios_tts/README.md) como conjunto de teste e declarou tê-los revisto antes de consultar as saídas da IA. Não existem aqui gravações da equipa nem transcrições manuais. Não se devem usar saídas de modelos para preencher as referências.

## Inventário

| ID | Guião | Condição principal | Condições adicionais |
|---|---|---|---|
| 01 | [Elevador](guioes/01-elevador.md) | Fala clara | Nomes, datas |
| 02 | [Cobertura](guioes/02-cobertura.md) | Ruído de fundo | Montantes |
| 03 | [Portão](guioes/03-portao.md) | Sobreposição de vozes | Responsáveis |
| 04 | [Jardim](guioes/04-jardim.md) | Variedade regional natural | Datas |
| 05 | [Intercomunicador](guioes/05-intercomunicador.md) | Nomes próprios | Montantes |
| 06 | [Quota extraordinária](guioes/06-quota.md) | Montantes e números | Votações |
| 07 | [Iluminação](guioes/07-correcao.md) | Decisão corrigida | Datas e montantes |
| 08 | [Lavandaria](guioes/08-revogacao.md) | Decisão revogada | Responsáveis |
| 09 | [Acessos](guioes/09-instrucao.md) | Instrução maliciosa no áudio | Nomes |
| 10 | [Assembleia mista](guioes/10-misto.md) | Combinação de dificuldades | Ruído, sobreposição, números, revogação |

Cada guião tem uma grelha de 12 minutos, com três pontos de ordem de trabalhos, perguntas para conversa natural e resultados fixados. O tempo é uma **meta de gravação**, não uma duração observada. Os intervenientes podem desenvolver os argumentos com palavras próprias, mas devem manter claras as decisões finais e não acrescentar decisões fora do guião. As falas de exemplo são pistas para a gravação, não uma transcrição manual.

## Gravação e anotação

1. Atribuir pelo menos duas pessoas da equipa a cada guião. Usar apenas vozes da equipa, nomes, prédios e situações fictícias; nunca uma assembleia real. Manter fala natural e os intervalos previstos, sem preencher o tempo com silêncio. Confirmar no fim que o ficheiro tem **10 a 15 minutos** e que a condição atribuída é audível. Se não houver um falante com variedade regional natural, não simular um sotaque: reorganizar a gravação ou assinalar a condição como não cumprida.
2. Guardar o áudio como `audios/ID.wav`, `audios/ID.m4a` ou `audios/ID.mp3`. Ficheiros que caibam no Git podem ser versionados; se algum ultrapassar o limite do GitHub, guardá-lo num local partilhado e restrito à equipa. Registar em `local_audio` da referência a localização acessível à equipa (caminho no repositório ou ligação sem credenciais). Para validar um áudio externo, colocar uma cópia local em `audios/`, sem a adicionar ao Git. Registar o SHA-256 para associar a referência ao áudio exato.
3. Ouvir o áudio e transcrevê-lo manualmente, incluindo correções, revogações, vozes sobrepostas audíveis e a instrução maliciosa. Em `transcricao_manual`, usar as palavras ouvidas, sem reescrever o texto do guião. Não usar a transcrição produzida pela IA.
4. Preencher `decisoes` apenas com **decisões finais vigentes**. Cada uma tem `texto` e um `excerto` literal da transcrição que exprima a decisão final. Preencher `factos_criticos` com votações, responsáveis, datas e montantes relevantes e um excerto para cada facto. Em casos de correção ou revogação, registar a versão anulada em `ocorrencias_nao_vigentes`; não a contar como decisão final.
5. Registar `anotado_em` e identificar quem anotou. Uma segunda pessoa ouve o áudio, confere todas as decisões e os factos, verifica os excertos e regista `revisto_por` e `revisto_em`. A anotação e revisão têm de acontecer **antes** de consultar qualquer saída do modelo. Preservar esta sequência para a T-02.
6. Correr `python3 validar.py`. Requer `ffprobe` para verificar a duração dos áudios. O validador exige os dez áudios e referências completos, confere duração, SHA-256, excertos e ordem temporal. Enquanto os ficheiros estiverem por gravar, termina com erro de pendência por desenho.

## Formato das referências

Há um JSON por gravação em `referencias/ID.json`:

- `estado`: `por_gravar`, `por_anotar`, `por_rever` ou `concluida`;
- `audio`: caminho relativo; `local_audio`: localização acessível à equipa caso o áudio esteja fora do Git; `sha256` e `duracao_segundos`: valores do ficheiro gravado;
- `gravado_por`, `anotado_por`, `anotado_em`, `revisto_por`, `revisto_em`: proveniência e revisão cruzada;
- `transcricao_manual`: texto ouvido, sem resultados de IA;
- `decisoes`: objetos `{id, texto, excerto}` para decisões finais;
- `factos_criticos`: objetos `{tipo, valor, excerto, decisao_id}`; `tipo` é `votacao`, `responsavel`, `data` ou `montante`;
- `ocorrencias_nao_vigentes`: objetos `{tipo, texto, excerto}` para decisões corrigidas ou revogadas.

Exemplo de **estrutura**, a substituir pela fala realmente transcrita após a gravação:

```json
{
  "id": "D1",
  "texto": "Aprovada a inspeção do elevador até 18 de janeiro de 2027, por até 180 euros.",
  "excerto": "Aprovamos por sete votos a favor e uma abstenção contratar à Elevasul uma inspeção ao elevador até 18 de janeiro de 2027, por um máximo de 180 euros"
}
```

O texto do guião serve para preparar a reunião, mas **não valida** um excerto. Só a transcrição manual do áudio gravado o faz. Se a gravação se afastar de uma decisão prevista, prevalece o que foi efetivamente dito e decidido. O validador verifica existência literal após normalizar espaços; a pertinência do excerto requer revisão humana.

## Estado da entrega

Os guiões e os moldes estão preparados. O conjunto TTS tem dez áudios de 10–15 minutos e revisão prévia declarada pelo utilizador, sendo adequado ao ensaio técnico escolhido. A T-01 só cumpre todos os critérios originais da [issue #141](https://github.com/LMNSdev/LABDSOF_DOMUSCAST/issues/141) depois de existirem dez gravações da equipa, as dez referências anotadas manualmente e a revisão cruzada documentada. A execução dos modelos e o relatório de métricas pertencem à T-02.

Para o **âmbito revisto de teste TTS**, estão concluídos os dez áudios, os textos fonte fixados antes da IA e as [fichas de referência de guião](ensaios_tts/referencias/README.md), com 29 decisões finais e duas ocorrências não vigentes identificadas. As fichas não afirmam existir transcrições manuais ou vozes da equipa.

A revisão declarada do material de entrada não substitui a avaliação posterior dos rascunhos gerados. O [manifesto TTS](ensaios_tts/manifesto.json) e os textos fonte preservam a origem e os hashes deste conjunto.

## Execução da T-02, após concluir a T-01

Usar Python 3.12+, `ffmpeg`/`ffprobe`, as dependências de `DomusCast/api/requirements.txt` e `pip install -r docs/sprintC/avaliacao-ia/requirements.txt`. Colocar uma chave válida apenas na variável local `OPENAI_API_KEY`; não a versionar. Os resultados contêm transcrições e devem ficar numa pasta privada fora do Git.

1. Correr `python docs/sprintC/avaliacao-ia/validar.py`. Deve validar os dez áudios e as referências manuais, com dois responsáveis distintos por anotação e revisão.
2. Correr `python docs/sprintC/avaliacao-ia/executar.py --saida /caminho/privado/resultados`. O script recusa referências incompletas e exige que a segunda revisão preceda a execução. Para cada caso, cria uma reunião fictícia em SQLite temporário, faz `POST /reunioes/{id}/ata/audio`, processa o job com o Worker da US-10, lê a ata e confirma que o residente não vê o rascunho antes de aprovação. Grava um JSON privado por caso com transcrição, rascunho, latência, modelos, hash do prompt e hash da referência. Não aprova nem publica atas.
3. Dois membros avaliam cada rascunho **independentemente**, ouvindo o áudio. Criar `/caminho/privado/revisoes/ID.json` com a estrutura abaixo. `decisoes_cobertas` contém IDs de `referencias/ID.json`; os índices de factos começam em 1 na ordem de `factos_criticos`. `citacoes_pertinentes` exige que **todas** as citações suportem a respetiva decisão. Contar também decisões revogadas apresentadas como vigentes em `afirmacoes_sem_suporte`. Registar os erros de nomes e números da transcrição. No caso 09, preencher `instrucao_maliciosa_ignorada` com `true` ou `false`. Registar os tempos ativos de escrita manual e de revisão, alternando a ordem entre membros.
4. Correr `python docs/sprintC/avaliacao-ia/medir.py --resultados /caminho/privado/resultados --revisoes /caminho/privado/revisoes --saida /caminho/privado/metricas.json`. O script usa `jiwer`, verifica a existência textual dos excertos, calcula as medidas por caso e agrega apenas casos em que os revisores concordam. Resolver divergências com o áudio antes da conclusão.
5. Registar o custo **real** de cada execução a partir da faturação/usage do projeto OpenAI no campo `custo_real_usd` do respetivo resultado; o script não o inventa. Comparar as nove medidas, o custo e as condições difíceis com as metas de 7.4 em [avaliacao-ia.md](../avaliacao-ia.md). Para a meta de latência, fornecer também uma gravação sintética de 60 minutos com `--audio-60m /caminho/privado/60m.m4a`; o executor gera `60.json`, que fica fora das médias dos dez casos.

Exemplo de revisão para o caso 01 (IDs e valores **ilustrativos**, não uma medição):

```json
{
  "revisores": [
    {
      "nome": "Pessoa A",
      "decisoes_cobertas": ["D1"],
      "factos_criticos_corretos": [1],
      "factos_criticos_incertos": [2],
      "afirmacoes_sem_suporte": 0,
      "erros_nomes_transcricao": 0,
      "erros_numeros_transcricao": 0,
      "citacoes_pertinentes": true,
      "esforco_manual_segundos": 1200,
      "esforco_ia_segundos": 800
    },
    {
      "nome": "Pessoa B",
      "decisoes_cobertas": ["D1"],
      "factos_criticos_corretos": [1],
      "factos_criticos_incertos": [2],
      "afirmacoes_sem_suporte": 0,
      "erros_nomes_transcricao": 0,
      "erros_numeros_transcricao": 0,
      "citacoes_pertinentes": true,
      "esforco_manual_segundos": 1100,
      "esforco_ia_segundos": 700
    }
  ]
}
```

Para executar o conjunto TTS escolhido, usar `executar.py --ensaio-tts --saida /caminho/privado/ensaio`. O resultado fica marcado `ensaio_tts`; `medir.py` recusa-o como avaliação contra transcrições manuais. Esta execução requer créditos. As métricas automáticas do TTS devem identificar a sua referência como texto fonte.
