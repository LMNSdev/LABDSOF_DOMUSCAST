# T-03: Testes de resiliência e degradação

> Item técnico do [Sprint C Backlog](backlog.md) ([#152](https://github.com/LMNSdev/LABDSOF_DOMUSCAST/issues/152), 2 SP, Pedro Soares): prova que o produto continua útil quando algo falha ([5.4](../sprintA/sprintA.md#54-critérios-de-sucesso), [8.6](../sprintA/sprintA.md#86-integração-externa)).

Esta página reúne as evidências do T-03: como se provoca cada falha, os diagramas de sequência, o resultado esperado e o obtido em cada cenário, com os logs, os testes automáticos e os screenshots da app. Também descreve um defeito que os testes encontraram e que ficou corrigido neste item.

## Resumo

Executado a 2026-12-31 na máquina do Pedro Soares: a stack com Podman (o mesmo `docker-compose.yml` da CI) e a app num emulador Android. Os cinco cenários deram o resultado esperado:

| Cenário | Como se provoca | Resultado | Evidência |
|---|---|---|---|
| IA em baixo | Simulador da IA em `indisponivel` | Áudio guardado; ata manual aceite depois da 1.ª falha e aprovada; a IA não grava por cima quando volta | [Cenário 1](#1-ia-em-baixo) |
| Sem rede na app | Modo de avião no emulador | 3 reportes guardados na fila e enviados pela ordem quando a rede voltou: 0 perdidos e 0 duplicados | [Cenário 2](#2-sem-rede-na-app), screenshots 1 a 3 |
| Worker parado | `stop` do `worker-calendario` | 3 reuniões ficaram pendentes e foram publicadas uma vez cada quando o Worker voltou | [Cenário 3](#3-worker-do-calendário-parado) |
| Base de dados em baixo | `stop` do `postgres` | 503 com `Retry-After: 5`; a app manteve o reporte na fila e enviou-o quando a base de dados voltou, uma só vez | [Cenário 4](#4-base-de-dados-em-baixo), screenshots 4 e 5 |
| Calendário em baixo | Simulador do calendário em `indisponivel` | A reunião passou a `alternativo` e continuou no feed iCal | [Cenário 5](#5-calendário-em-baixo-a-reunião-alternativo-no-feed-ical) |

O cenário da base de dados em baixo encontrou um defeito, corrigido neste item: as rotas com credencial respondiam 500 em vez de 503 ([detalhe](#defeito-500-em-vez-de-503-com-a-base-de-dados-em-baixo)).

## Decisões tomadas na implementação

- **Como se provoca cada falha:** sem mexer no código. A IA e o calendário em baixo com o `/_chaos` do simulador. O Worker e a base de dados em baixo parando o container (`podman compose stop`). A falta de rede com o modo de avião do emulador.
- **O que se automatiza:** os cenários da API, em [`tests_e2e/test_resiliencia.py`](../../DomusCast/api/tests_e2e/test_resiliencia.py), que corre na CI no job `docker` do `pr-producao.yml`. Os testes que param containers usam `docker compose` ou `podman compose`, conforme `E2E_COMPOSE` (`docker` na CI, `podman` na máquina do Pedro), e são ignorados sem ele. A variável só escolhe um dos dois motores: o comando não leva texto vindo do ambiente, que o Semgrep da CI recusa. A falta de rede é da app: fica com os testes da fila da US-18 e com o percurso no emulador.
- **A IA usa o simulador na CI:** a stack arranca com `OPENAI_BASE_URL=http://calendario:8001/ia`, para o teste da IA em baixo não depender da OpenAI nem gastar crédito. Na VM a variável não existe ([US-31](us/us-31.md)).
- **Reunião que já aconteceu:** o áudio só é aceite numa reunião passada, e a API só agenda no futuro. O teste da IA muda a data da reunião no PostgreSQL (`psql` com o id como variável), como se fez nas evidências da US-31.
- **Calendário em baixo:** a passagem a `alternativo` e a recuperação já estavam automatizadas pelo T-06 no Sprint B. Aqui só se confirma que a reunião `alternativo` continua no feed iCal (US-29), como pedia o refinamento.
- **O defeito ficou neste item:** com a base de dados em baixo, as rotas com credencial davam 500 e não 503. O 503 com `Retry-After` é critério do T-03, por isso a correção ficou neste item, com o teste ([detalhe](#defeito-500-em-vez-de-503-com-a-base-de-dados-em-baixo)).

## Diagramas de sequência

Em UML, gerados com PlantUML a partir do `.puml` ao lado de cada imagem. Síncrono: quem chama espera pela resposta (a app pela API, a API pela base de dados). Assíncrono: o que acontece sem ninguém à espera (a fila local da app, os jobs e o Worker).

### Sem rede: a fila local envia tudo uma vez

![Sem rede](design/sd/t-03-sem-rede.png)

Código: [t-03-sem-rede.puml](design/sd/t-03-sem-rede.puml)

### Base de dados em baixo

![Base de dados em baixo](design/sd/t-03-base-de-dados-em-baixo.png)

Código: [t-03-base-de-dados-em-baixo.puml](design/sd/t-03-base-de-dados-em-baixo.puml)

### Worker do calendário parado

![Worker parado](design/sd/t-03-worker-parado.png)

Código: [t-03-worker-parado.puml](design/sd/t-03-worker-parado.puml)

### IA e calendário em baixo

São os diagramas da US-31, que este item testa sem os mudar: [IA em baixo e ata manual](design/sd/us-31-ata-manual.png) e [calendário em baixo](design/sd/us-31-calendario.png).

## Cenários

Os logs são excertos dos logs dos containers dessa execução (`podman compose logs api worker worker-calendario`), uma linha JSON por evento, com `timestamp` (UTC) e `componente`. Para caberem, sem `request_id`, `nivel`, `mensagem` e `duracao_ms`, e só com as linhas do cenário.

### 1. IA em baixo

- **Falha provocada:** o simulador, que faz de OpenAI (`OPENAI_BASE_URL=http://calendario:8001/ia`), passa ao modo `indisponivel` (`POST /_chaos`).
- **Passos:** agendar uma reunião e pô-la no passado; carregar o áudio (`POST /reunioes/{id}/ata/audio`); esperar pela primeira falha da IA; escrever a ata manual (`PUT /reunioes/{id}/ata`) e aprová-la; repor o simulador em `ok` e ler a ata como residente.
- **Esperado:** o áudio fica guardado; depois da primeira falha, a ata manual é aceite e fecha a transcrição (US-31); quando a IA volta, não grava por cima da ata manual.
- **Obtido:** como esperado. O áudio foi aceite (202) e a primeira tentativa falhou 1,3 s depois. A ata manual foi aceite 0,8 s depois da falha, com `origem = manual` e o áudio guardado, e foi aprovada. Com a IA de volta, o residente leu a ata manual. O áudio só foi apagado depois da aprovação, como numa ata da IA (US-10).
- **Teste:** `test_ia_em_baixo_guarda_o_audio_e_deixa_escrever_a_ata_manual`.

```
{"timestamp": "2026-12-31T15:25:30.619133+00:00", "componente": "api", "metodo": "POST", "rota": "/reunioes/{reuniao_id}/ata/audio", "status": 202, "administrador_id": 9}
{"timestamp": "2026-12-31T15:25:31.907639+00:00", "componente": "ia", "evento": "tentativa_falhou", "job_id": 16, "ata_id": 1, "codigo": "falha_transcricao", "tentativas": 1, "proxima_em_s": 1.0}
{"timestamp": "2026-12-31T15:25:32.694571+00:00", "componente": "api", "metodo": "PUT", "rota": "/reunioes/{reuniao_id}/ata", "status": 200, "administrador_id": 9}
{"timestamp": "2026-12-31T15:25:32.751873+00:00", "componente": "api", "metodo": "POST", "rota": "/reunioes/{reuniao_id}/ata/aprovar", "status": 200, "administrador_id": 9}
{"timestamp": "2026-12-31T15:25:33.928577+00:00", "componente": "ia", "evento": "audio_aprovado_eliminado", "job_id": null, "ata_id": 1}
{"timestamp": "2026-12-31T15:25:39.890604+00:00", "componente": "api", "metodo": "GET", "rota": "/reunioes/{reuniao_id}/ata", "status": 200, "identidade_id": 85}
```

### 2. Sem rede na app

- **Falha provocada:** modo de avião no emulador (`SemRede`), com a app ligada à API em Podman.
- **Passos:** como residente, criar 3 reportes ("Sem rede 1", "Sem rede 2" e "Sem rede 3"); abrir "Por enviar"; desligar o modo de avião e esperar; contar os reportes na API como administrador.
- **Esperado:** os 3 reportes ficam na fila local, pela ordem; quando a rede volta, chegam todos à API uma só vez, pela mesma ordem (US-18).
- **Obtido:** como esperado. Os 3 ficaram em "Por enviar (3)", "A aguardar ligação" (screenshots 1 e 2). Com a rede de volta, a app enviou-os pela ordem em 0,16 s e a faixa desapareceu (screenshot 3). Na API, cada descrição aparece uma vez: **0 perdidos e 0 duplicados**.
- **Teste:** o percurso é no emulador. A fila tem os testes da US-18 (`mobile/test/us18_fila_test.dart`): envio por ordem, falha transitória sem perder a vez e um só envio de cada vez.

```
{"timestamp": "2026-12-31T15:43:53.586354+00:00", "componente": "api", "metodo": "POST", "rota": "/reportes", "status": 201, "identidade_id": 87}
{"timestamp": "2026-12-31T15:43:53.666466+00:00", "componente": "api", "metodo": "POST", "rota": "/reportes", "status": 201, "identidade_id": 87}
{"timestamp": "2026-12-31T15:43:53.748085+00:00", "componente": "api", "metodo": "POST", "rota": "/reportes", "status": 201, "identidade_id": 87}
```

### 3. Worker do calendário parado

- **Falha provocada:** `compose stop worker-calendario`.
- **Passos:** com o Worker parado, agendar 3 reuniões; confirmar que ficam `pendente`; arrancar o Worker (`compose start worker-calendario`) e esperar; contar os eventos no simulador.
- **Esperado:** agendar continua a funcionar; os jobs ficam na tabela à espera, sem se perderem; quando o Worker volta, cada reunião é publicada uma vez.
- **Obtido:** como esperado. As 3 reuniões foram criadas (201) e continuavam `pendente` 6 s depois. Quando o Worker arrancou, publicou as 3 à primeira tentativa, 11 s depois de serem criadas, e o simulador tem um evento por reunião.
- **Teste:** `test_worker_parado_os_jobs_esperam_e_sao_processados_depois`.

```
{"timestamp": "2026-12-31T15:25:56.147758+00:00", "componente": "api", "metodo": "POST", "rota": "/reunioes", "status": 201, "administrador_id": 9}
{"timestamp": "2026-12-31T15:25:56.204052+00:00", "componente": "api", "metodo": "POST", "rota": "/reunioes", "status": 201, "administrador_id": 9}
{"timestamp": "2026-12-31T15:25:56.266252+00:00", "componente": "api", "metodo": "POST", "rota": "/reunioes", "status": 201, "administrador_id": 9}
{"timestamp": "2026-12-31T15:26:07.236175+00:00", "componente": "calendario", "evento": "publicada", "reuniao_id": 16, "job_id": 17, "tentativa": 1, "evento_id": "domuscast16", "estado_anterior": "pendente"}
{"timestamp": "2026-12-31T15:26:07.256338+00:00", "componente": "calendario", "evento": "publicada", "reuniao_id": 17, "job_id": 18, "tentativa": 1, "evento_id": "domuscast17", "estado_anterior": "pendente"}
{"timestamp": "2026-12-31T15:26:07.269154+00:00", "componente": "calendario", "evento": "publicada", "reuniao_id": 18, "job_id": 19, "tentativa": 1, "evento_id": "domuscast18", "estado_anterior": "pendente"}
```

### 4. Base de dados em baixo

- **Falha provocada:** `compose stop postgres`.
- **Passos (API, automático):** com o PostgreSQL parado, `POST /reportes`, `GET /reportes` e `GET /health`; arrancar o PostgreSQL e esperar pelo `/health`; reenviar o reporte com a mesma `Idempotency-Key`, duas vezes.
- **Passos (app, no emulador):** com o PostgreSQL parado, criar o reporte "BD em baixo"; arrancar o PostgreSQL e esperar.
- **Esperado:** 503 `servico_indisponivel` com `Retry-After` em todas as rotas; os Workers continuam vivos; quando a base de dados volta, o reenvio cria o reporte uma vez e a repetição devolve o mesmo (200); a app mantém o reporte na fila e envia-o sozinha.
- **Obtido:** como esperado, depois da correção do [defeito](#defeito-500-em-vez-de-503-com-a-base-de-dados-em-baixo). As três rotas responderam 503 com `Retry-After: 5`, e os dois Workers registaram `bd_indisponivel` sem parar. Com o PostgreSQL de volta, 3,2 s depois do primeiro 503, o reenvio deu 201 e a repetição 200, com o mesmo reporte. Na app, as duas tentativas do reporte (a do formulário e a da fila) receberam 503, o reporte ficou em "Por enviar (1)" (screenshot 4) e a fila enviou-o na tentativa seguinte, 30 s depois da anterior (screenshot 5). Na API, "BD em baixo" aparece uma vez.
- **Teste:** `test_base_de_dados_em_baixo_responde_503_e_recupera_sem_duplicar` e `test_ligacoes_cortadas_sao_trocadas_sem_o_pedido_falhar`, e os de `tests/test_base_de_dados_em_baixo.py`.

API (teste automático):

```
{"timestamp": "2026-12-31T15:26:11.712503+00:00", "componente": "api", "metodo": "POST", "rota": "/reportes", "status": 503}
{"timestamp": "2026-12-31T15:26:11.813410+00:00", "componente": "api", "metodo": "GET", "rota": "/reportes", "status": 503}
{"timestamp": "2026-12-31T15:26:11.908859+00:00", "componente": "api", "metodo": "GET", "rota": "/health", "status": 503}
{"timestamp": "2026-12-31T15:26:12.105172+00:00", "componente": "ia", "evento": "bd_indisponivel"}
{"timestamp": "2026-12-31T15:26:13.413376+00:00", "componente": "calendario", "evento": "bd_indisponivel", "erro": "OperationalError"}
{"timestamp": "2026-12-31T15:26:14.924121+00:00", "componente": "api", "metodo": "POST", "rota": "/reportes", "status": 201, "identidade_id": 85}
{"timestamp": "2026-12-31T15:26:14.928971+00:00", "componente": "api", "metodo": "POST", "rota": "/reportes", "status": 200, "identidade_id": 85}
{"timestamp": "2026-12-31T15:26:17.116050+00:00", "componente": "ia", "evento": "jobs_recuperados", "job_id": null, "jobs_recuperados": 0}
```

App (emulador):

```
{"timestamp": "2026-12-31T15:45:04.877828+00:00", "componente": "calendario", "evento": "bd_indisponivel", "erro": "OperationalError"}
{"timestamp": "2026-12-31T15:45:22.101033+00:00", "componente": "api", "metodo": "POST", "rota": "/reportes", "status": 503}
{"timestamp": "2026-12-31T15:45:22.674507+00:00", "componente": "api", "metodo": "POST", "rota": "/reportes", "status": 503}
{"timestamp": "2026-12-31T15:45:34.943797+00:00", "componente": "api", "metodo": "GET", "rota": "/health", "status": 503}
{"timestamp": "2026-12-31T15:45:52.819523+00:00", "componente": "api", "metodo": "POST", "rota": "/reportes", "status": 201, "identidade_id": 87}
```

### 5. Calendário em baixo: a reunião `alternativo` no feed iCal

- **Falha provocada:** o simulador do calendário passa ao modo `indisponivel`.
- **Passos:** agendar uma reunião; esperar que passe a `alternativo` (5 tentativas falhadas); pedir o link do feed como residente (`GET /calendario`) e abrir o feed.
- **Esperado:** a reunião continua no feed iCal (US-29), que lê a tabela `reuniao` sem depender de `estado_sync`.
- **Obtido:** como esperado. A 5.ª falha, 16,5 s depois de agendar, passou a reunião a `alternativo`, e o feed tem o evento `UID:reuniao-19@domuscast`. A passagem a `alternativo` e a recuperação já eram testadas pelo T-06.
- **Teste:** `test_reuniao_em_alternativo_continua_no_feed_ical`.

```
{"timestamp": "2026-12-31T15:26:17.062544+00:00", "componente": "api", "metodo": "POST", "rota": "/reunioes", "status": 201, "administrador_id": 9}
{"timestamp": "2026-12-31T15:26:33.574083+00:00", "componente": "calendario", "evento": "publicacao_falhou", "reuniao_id": 19, "job_id": 20, "tentativa": 5, "motivo": "indisponivel: 503", "estado_sync": "alternativo", "proxima_em_s": 60.0}
{"timestamp": "2026-12-31T15:26:34.201421+00:00", "componente": "api", "metodo": "GET", "rota": "/calendario", "status": 200, "identidade_id": 85}
{"timestamp": "2026-12-31T15:26:36.293799+00:00", "componente": "api", "metodo": "GET", "rota": "/condominios/{condominio_id}/calendario.ics", "status": 200}
```

### Limitações

- **Worker da IA parado:** só se parou o Worker do calendário. O da IA usa a mesma tabela de jobs e, ao arrancar, recupera os jobs que ficaram a meio (`jobs_recuperados`), mas não foi parado neste teste.
- **IA simulada:** a IA em baixo é o simulador, não a OpenAI. O pedido e as respostas de erro são os mesmos que o Worker trata ([US-31](us/us-31.md)).
- **Sem Caddy:** os testes falam com a API diretamente. Na VM, o Caddy está à frente e devolve 502 se a própria API estiver em baixo.
- **Base de dados bloqueada, mas não parada:** com o PostgreSQL congelado, um pedido ficou 30 s sem resposta até o cliente desistir (visto na revisão do PR #210). A API não tem limites de tempo para abrir a ligação nem para cada consulta. Já era assim antes deste item e fica para uma issue própria.

## Defeito: 500 em vez de 503 com a base de dados em baixo

- **O que se viu:** com o PostgreSQL parado, `POST /reportes` e `GET /reportes` respondiam `500 erro_interno`, sem `Retry-After`. Só o `/health` dava 503. A autenticação (`app/security.py`) faz a primeira consulta de cada pedido e não apanhava o erro de ligação. Depois de a base de dados reiniciar, o primeiro pedido também dava 500, porque usava uma ligação da pool que já não servia.
- **Consequência:** a app não perdia nada, porque trata qualquer 5xx como falha temporária e repete com a mesma chave. Mas o contrato de 8.4 é 503 com `Retry-After`, e o dashboard do T-05 contava estes pedidos como exceções não tratadas.
- **Correção:** um handler em `app/main.py` responde 503 `servico_indisponivel` com `Retry-After: 5` a qualquer erro de ligação à base de dados, em qualquer rota, com a mesma resposta de `erros.indisponivel()` (as rotas das atas passaram a usá-la, em vez de uma cópia). Com `pool_pre_ping` (`app/database.py`), cada ligação é testada antes de ser usada e as que morreram são trocadas.
- **A causa fica no log:** o mesmo erro do SQLAlchemy cobre a base de dados parada, uma password errada, o disco cheio ou um deadlock. O handler escreve uma linha `bd_indisponivel` com o tipo e a primeira linha do erro do driver (`exc.orig`), sem a consulta nem os parâmetros, que o texto do SQLAlchemy inclui. Sem isto, uma configuração errada em produção parecia uma falha temporária (revisão do PR #210).
- **Testes:** [`tests/test_base_de_dados_em_baixo.py`](../../DomusCast/api/tests/test_base_de_dados_em_baixo.py), com uma base de dados que não abre: o 503 em `POST /reportes`, `GET /reportes` e `/health` (sem a correção, os dois primeiros falham) e a linha do log com a causa. O cenário 4 confirma o 503 com o PostgreSQL parado, e `test_ligacoes_cortadas_sao_trocadas_sem_o_pedido_falhar` o `pool_pre_ping`: corta as ligações com `pg_terminate_backend` e faz logo um pedido. Sem o `pool_pre_ping`, esse pedido dá 503.

## Critérios e evidências

Os critérios são os do [Sprint C Backlog](backlog.md) (comportamento definido e validação planeada).

| Critério | Evidência |
|---|---|
| IA em baixo: áudio guardado, ata manual | [Cenário 1](#1-ia-em-baixo): `test_ia_em_baixo_guarda_o_audio_e_deixa_escrever_a_ata_manual` |
| Sem rede: fila local da US-18, 0 perdidos e 0 duplicados | [Cenário 2](#2-sem-rede-na-app): emulador, screenshots 1 a 3 e a contagem na API |
| Worker parado: os jobs acumulam e são processados depois | [Cenário 3](#3-worker-do-calendário-parado): `test_worker_parado_os_jobs_esperam_e_sao_processados_depois` |
| Base de dados em baixo: 503 com `Retry-After`, a app mantém a fila | [Cenário 4](#4-base-de-dados-em-baixo): `test_base_de_dados_em_baixo_responde_503_e_recupera_sem_duplicar`, `test_ligacoes_cortadas_sao_trocadas_sem_o_pedido_falhar`, `tests/test_base_de_dados_em_baixo.py`, screenshots 4 e 5 |
| A reunião `alternativo` aparece no feed iCal (US-29) | [Cenário 5](#5-calendário-em-baixo-a-reunião-alternativo-no-feed-ical): `test_reuniao_em_alternativo_continua_no_feed_ical` |
| Cada cenário com passos, resultado esperado e obtido, logs com timestamp e componente | [Cenários](#cenários) |
| Os automatizáveis entram em `tests_e2e/`, na CI | [`tests_e2e/test_resiliencia.py`](../../DomusCast/api/tests_e2e/test_resiliencia.py), no job `docker` do `pr-producao.yml` |
| Screenshots da app | [Screenshots](#screenshots) |

## Testes automáticos

| Onde | Ficheiro | Testes | Resultado |
|---|---|---|---|
| API (pytest) | [`tests/test_base_de_dados_em_baixo.py`](../../DomusCast/api/tests/test_base_de_dados_em_baixo.py) | 4 novos; sem a correção, 2 falham | Suite completa: 522 passed em SQLite e 525 em PostgreSQL 16; `ruff check .` sem erros |
| End-to-end (pytest, stack com Podman) | [`tests_e2e/test_resiliencia.py`](../../DomusCast/api/tests_e2e/test_resiliencia.py) | 4 novos (16 na pasta); o do `pool_pre_ping` entrou depois da revisão | 16 passed em 191,58 s, a 2026-12-31 |
| End-to-end na CI (job `docker` do `pr-producao.yml`) | O mesmo | 16 | 16 passados, 0 falhados e 0 ignorados em 147,9 s, no commit `eca63a1` do PR #210, antes da revisão (screenshot 6) |
| App (flutter test) | `mobile/test/us18_*.dart` | Sem alterações (US-18) | Correm na CI |

## Screenshots

App em modo debug no emulador Android, ligada à API em Podman com PostgreSQL, como residente.

| | |
|---|---|
| ![Sem rede: por enviar](screenshots/t-03/01-sem-rede-por-enviar.png)<br>**1. Sem rede:** os 3 reportes na faixa "Por enviar (3)" e a lista guardada | ![Sem rede: pendentes](screenshots/t-03/02-sem-rede-pendentes.png)<br>**2. Por enviar:** os 3 pela ordem de criação, "A aguardar ligação" |
| ![Sem rede: enviados](screenshots/t-03/03-sem-rede-enviados.png)<br>**3. Rede de volta:** os 3 reportes na API, a faixa desapareceu | ![Base de dados em baixo](screenshots/t-03/04-bd-em-baixo-por-enviar.png)<br>**4. Base de dados em baixo:** com rede, a API respondeu 503 e o reporte ficou em "Por enviar (1)" |
| ![Base de dados de volta](screenshots/t-03/05-bd-de-volta-enviado.png)<br>**5. Base de dados de volta:** a fila enviou "BD em baixo" sozinha | ![Testes end-to-end na CI](screenshots/t-03/06-ci-testes-end-to-end.png)<br>**6. CI:** o resumo do job `docker` no PR #210, com os 16 testes end-to-end, os 4 do T-03 incluídos, e nenhum ignorado |

No screenshot 4, a app diz "Sem ligação" também com a base de dados em baixo: trata um 503 como uma falha de rede, porque o que o residente pode fazer é o mesmo (esperar).

## Como correr

```powershell
cd DomusCast
$env:WORKER_BACKOFF_UNIDADE_S = "1"
$env:OPENAI_BASE_URL = "http://calendario:8001/ia"; $env:OPENAI_API_KEY = "demo"
docker compose up --build -d --force-recreate
cd api
$env:E2E_API_URL = "http://localhost:8000"
$env:E2E_CALENDARIO_URL = "http://localhost:8001"
$env:E2E_COMPOSE = "docker"
pytest tests_e2e/test_resiliencia.py -v
```

Com Podman, `podman compose` e `$env:E2E_COMPOSE = "podman"`.

## Definition of Done

Preenchida no próprio PR, depois da aprovação e com as verificações da CI verdes, e não num PR de documentação à parte. Por isso os prints são do PR #210 ainda aberto: o merge fica visível no próprio PR.

| Critério da [DoD](../sprintA/sprintA.md#definition-of-done-dod) | Evidência |
|---|---|
| Percurso completo cumprido | [Diagramas de sequência](#diagramas-de-sequência) e [cenários](#cenários) desta página |
| Interface validada | Não se aplica: sem ecrãs novos. Os ecrãs do cenário 2 e do cenário 4 são os da US-18 |
| Critérios cumpridos | [Critérios e evidências](#critérios-e-evidências) |
| Testes concluídos | [Testes automáticos](#testes-automáticos) e as 18 verificações da CI verdes no commit `a058255`, o último antes desta DoD (print 3) |
| Revisão e integração | [PR #210](https://github.com/LMNSdev/LABDSOF_DOMUSCAST/pull/210), aprovado por Pedro Costa a 2026-12-31 (prints 1 e 2). Na revisão, testou a correção do 503 contra um PostgreSQL 16 e pediu que o log guardasse a causa do erro; essa e as outras sugestões entraram nos três commits seguintes, respondidos no PR (print 2) |
| Higiene do repositório | Os 9 commits no formato `[#152] - <descrição>` (print 3); Gitleaks e Semgrep entre as verificações que passaram. O commit `d745623` ficou com 16 de 18: o Semgrep recusou o comando do `E2E_COMPOSE` lido do ambiente, corrigido no `4990de9` |
| Documentação atualizada | Esta página, o [README da app](../../DomusCast/README.md), [5.4](../sprintA/sprintA.md#54-critérios-de-sucesso) e [8.6](../sprintA/sprintA.md#86-integração-externa) do Technical Design e o T-03 em [Itens feitos](sprintC.md#itens-feitos) |

| | |
|---|---|
| ![PR aprovado](screenshots/t-03/dod-01-pr.png)<br>**1. PR #210**, com o Pedro Costa como revisor que aprovou | ![Aprovação e revisão](screenshots/t-03/dod-02-aprovacao.png)<br>**2. Aprovação e revisão:** o Pedro Costa aprova e as correções que pediu entram nos três commits seguintes, o último com as verificações verdes |
| ![Commits](screenshots/t-03/dod-03-commits.png)<br>**3. Commits do PR:** os 9, no formato `[#152] - <descrição>`, com 18 de 18 verificações no último | |
