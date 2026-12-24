# T-05: Dashboard operacional

> Item técnico do [Sprint C Backlog](backlog.md) ([#151](https://github.com/LMNSdev/LABDSOF_DOMUSCAST/issues/151), 2 SP, Pedro Soares): a equipa vê o estado do sistema sem adivinhar ([8.7](../sprintA/sprintA.md#87-observabilidade), [ADR-012](../sprintA/sprintA.md#adr-012-observabilidade-com-prometheus-e-grafana-auto-alojados)).

Esta página reúne as evidências do T-05: as decisões, o diagrama de sequência, os painéis, os testes automáticos, a validação com a stack em Docker e as provas da Definition of Done. O `/metrics` da API e dos Workers já existia (T-07, Sprint B); o T-05 acrescenta o Prometheus, o Grafana e o dashboard ([refinamento](refinamento.md#t-05-dashboard-operacional)).

## Decisões tomadas na implementação

- **Também na VM:** o ADR-012 põe o Prometheus e o Grafana "em containers na mesma VM", por isso entram no `docker-compose.yml` e no `deploy/docker-compose.prod.yml`. Na VM, o Prometheus não publica portas e o Grafana só ouve em `127.0.0.1:3000`; abre-se por túnel SSH ([Como abrir](#como-abrir)). O Caddy continua a encaminhar só para a API (TM-08), e o NSG da Azure só deixa entrar as portas 22, 80 e 443 ([VM](../sprintB/VM/README.md)).
- **Verificado depois de cada deploy:** o workflow 5 ganhou o passo "Confirmar que o Grafana e o Prometheus não estão públicos", que falha se as portas 3000 ou 9090 da VM responderem de fora.
- **Uma configuração para os dois composes:** `DomusCast/deploy/observabilidade/` (o `prometheus.yml`, a fonte de dados e o dashboard do Grafana). Os serviços têm o mesmo nome nos dois composes, por isso os alvos são os mesmos. Fica em `deploy/` porque é o que a pipeline copia para a VM (`scp -r`) e porque uma alteração aí já faz deploy (`server-changed.sh`).
- **Login do Grafana:** em desenvolvimento abre sem login, só para ver (papel Viewer). Na VM não há acesso anónimo: o utilizador `admin` usa a `GRAFANA_ADMIN_PASSWORD`, criada pelo `deploy.sh` no `.env` como a do PostgreSQL. O Grafana só a lê no primeiro arranque; depois fica no volume `grafana_data`.
- **Dashboard só por ficheiro:** provisionado no arranque, com `allowUiUpdates: false`. Uma alteração feita na interface não fica guardada; o dashboard muda-se no JSON e entra por PR, como o resto do código.
- **Retenção:** 15 dias, porque a janela do SLI de disponibilidade é de 7. Na VM também no máximo 1 GB, para o disco de 30 GB não encher.
- **Versões fixadas:** `prom/prometheus:v3.17.0` e `grafana/grafana:13.3.3`, as mais recentes no Docker Hub a 2026-12-21, como já acontece com o `caddy:2.11.9`. O Dependabot só segue o Dockerfile da API, por isso estas versões sobem à mão.
- **Sem dados para fora:** as estatísticas de uso, as verificações de versões e as notícias do Grafana estão desligadas.
- **Disponibilidade de `POST /reportes`:** conta as respostas 5xx da própria API no intervalo escolhido. Com o container da API parado não há resposta da API, por isso esse tempo aparece no painel "Alvos" (`up = 0`) e não na percentagem. Um 502 do Caddy também não conta. Para a janela de 7 dias do SLI, escolhe-se "Last 7 days" no dashboard.
- **Séries do SLI a zero desde o arranque:** o `increase()` e o `rate()` do Prometheus medem quanto um contador subiu, e uma série que nasce no primeiro pedido, já com 1, nunca subiu. Na primeira validação, depois de uma só jornada, a disponibilidade e o p95 mostravam "Sem pedidos" com um `POST /reportes` feito. Por isso a API cria a zero, no arranque, as séries de `POST /reportes` com 201, 500 e 503 e o histograma da duração (`app/observabilidade.py`). Sem pedidos, os dois painéis mostram "Sem pedidos" a cinzento, e não a vermelho. Na revisão do PR #190, o Luis Santos encontrou o mesmo problema nos Workers: depois dos testes end-to-end, o painel "Jobs falhados por tipo" mostrava 0 com um job falhado, e duas falhas do calendário não contavam. Os dois Workers passam a chamar `iniciar_series` (`app/worker/estado.py`) no arranque, que cria a zero `jobs_falhados_total` e `job_duracao_segundos` do seu tipo de job e, no do calendário, `integracao_falhas_total` com os cinco motivos de `FalhaCalendario` (`indisponivel`, `atrasado`, `recusado`, `invalido` e `incompleto`). Pesa mais na VM, que é desalocada muitas vezes: os Workers reiniciam em cada arranque, e a primeira falha depois de um reinício, muitas vezes a única, perdia-se.
- **p95 pelos buckets do histograma:** os buckets do T-07 à volta do alvo são 0,75 s e 1 s, por isso o p95 é interpolado entre eles. Chega para dizer se cumpre o alvo de 1 s.
- **CPU e memória por processo:** os painéis da linha "Recursos" usam o `process_cpu_seconds_total` e o `process_resident_memory_bytes` que o `prometheus_client` já expõe, para o T-04 ler o lado do servidor sem mais um container (node-exporter ou cAdvisor).

Diferenças face ao [refinamento](refinamento.md#t-03-t-04-e-t-05-operação):

- **"Jobs por estado e por tipo":** as métricas do T-07 têm os pendentes e os que falharam, por tipo, mas não os concluídos. O dashboard mostra esses dois em painéis separados. Aprovado pelo Luis Santos na revisão do PR #190, a 2026-12-23.
- **"Idade do job pendente mais antigo":** só o Worker da transcrição a mede (8.7). O painel existe, mas não mostra o calendário.
- **"Falhas de integração por provider (calendário e IA)":** o Worker da transcrição não incrementa `integracao_falhas_total`. A `FalhaProvider` junta as falhas da OpenAI e as locais (áudio inválido ou em falta), e separá-las é uma alteração ao T-07. O painel mostra só o calendário; as falhas da transcrição que esgotam as tentativas aparecem em "Jobs falhados por tipo".

Limitações conhecidas, da revisão do PR #190:

- **Portas fechadas:** o passo do workflow 5 só prova que o `nc` não chega às portas 3000 e 9090. Para não dar como fechada uma porta que o `nc` não alcançou por outro motivo (DNS, rede do runner), confirma primeiro que a 443 responde. A proteção real é a regra de rede da VM.
- **Ficheiros removidos:** o `scp -r` copia a pasta `observabilidade`, mas não apaga na VM um ficheiro removido no repositório; fica em `/opt/domuscast/observabilidade`. Hoje não há nenhum, mas uma remoção obriga a apagá-lo à mão na VM.

## Diagrama de sequência

Em UML, gerado com PlantUML a partir do `.puml` ao lado da imagem. Síncrono: um pedido à API atualiza as métricas, e a equipa abre o dashboard. Assíncrono: o Prometheus lê o `/metrics` de cada alvo de 15 em 15 s, no seu próprio ritmo, sem nenhum pedido esperar por ele.

![Diagrama de sequência do T-05](design/sd/t-05-dashboard.png)

Código: [t-05-dashboard.puml](design/sd/t-05-dashboard.puml)

## Painéis

Dashboard "DomusCast: operação" ([`domuscast.json`](../../DomusCast/deploy/observabilidade/grafana/dashboards/domuscast.json)), na pasta DomusCast do Grafana, com atualização de 30 em 30 s e as últimas 6 horas por omissão.

| Linha | Painel | O que mostra |
|---|---|---|
| SLIs de `POST /reportes` | Disponibilidade | Respostas que não são 5xx, no intervalo escolhido; verde a partir de 99% |
| | Latência p95 | Percentil 95 no intervalo escolhido; vermelho a partir de 1 s |
| | Latência p95 ao longo do tempo | A mesma medida, com a linha do alvo de 1 s |
| API | Pedidos por código | Pedidos por segundo, por código de resposta, sem o `/health` nem o `/metrics` |
| | Exceções não tratadas | `erros_total` no intervalo escolhido |
| | Alvos | Se a API, o `worker` e o `worker-calendario` responderam à última leitura |
| Jobs e integrações externas | Jobs pendentes por tipo | `jobs_pendentes` |
| | Idade do job pendente mais antigo | `job_pendente_mais_antigo_segundos` (transcrição) |
| | Jobs falhados por tipo | Jobs que esgotaram as tentativas, no intervalo escolhido |
| | Duração das tentativas dos jobs (p95) | Por tipo de job |
| | Falhas de integração por provider | Calendário externo, por motivo (8.6); a transcrição ainda não as conta |
| Recursos por processo (T-04) | CPU por alvo | 100% é um núcleo inteiro; a VM tem 2 vCPU |
| | Memória por alvo | Memória residente de cada processo |

## Critérios e evidências

Os critérios são os do [Sprint C Backlog](backlog.md) (comportamento definido e validação planeada).

| Critério | Evidência |
|---|---|
| O Prometheus lê o `/metrics` da API e dos Workers pela rede interna do Compose | pytest e2e: `test_prometheus_le_a_api_e_os_dois_workers` e `test_metricas_da_api_chegam_ao_prometheus`. Screenshot 2 |
| O Grafana traz o dashboard pronto com `docker compose up`, com os painéis do refinamento | pytest e2e: `test_grafana_traz_o_dashboard_provisionado` e `test_grafana_consulta_o_prometheus_pela_fonte_de_dados`. Screenshot 1 |
| `docker compose up` arranca os dois containers novos | Job "Docker: arranque, testes end-to-end e Trivy" do workflow 3. Na máquina local, a 2026-12-21, os sete containers arrancaram com `podman compose up --build -d` e os testes end-to-end passaram |
| Prometheus e Grafana inacessíveis pelo URL público (TM-08) | O Caddyfile só encaminha para `api:8000`; no compose de produção o Prometheus não tem portas e o Grafana só tem `127.0.0.1:3000`; passo "Confirmar que o Grafana e o Prometheus não estão públicos" do workflow 5, que passou no deploy da v0.17.3 a 2026-12-24 ([corrida #53 do workflow 4](https://github.com/LMNSdev/LABDSOF_DOMUSCAST/actions/runs/51653061044)) |
| Screenshot do dashboard depois da jornada | Screenshot 1, depois de correr os testes end-to-end da jornada (T-06) |

## Testes automáticos

| Onde | Ficheiro | Testes | Resultado |
|---|---|---|---|
| API (pytest) | [`DomusCast/api/tests/test_observabilidade.py`](../../DomusCast/api/tests/test_observabilidade.py) | 3 novos: `test_series_do_sli_de_post_reportes_existem_desde_o_arranque`, `test_series_dos_workers_existem_desde_o_arranque` e `test_motivos_do_calendario_cobrem_todas_as_falhas` | A 2026-12-21, em SQLite (Python 3.13): 425 passed e 1 skipped; `ruff check .` sem erros. O primeiro teste falha sem a mudança em `app/observabilidade.py`. A 2026-12-23, depois da revisão e sobre a `main` com o #192: 427 passed e 1 skipped |
| End-to-end (pytest) | [`DomusCast/api/tests_e2e/test_observabilidade.py`](../../DomusCast/api/tests_e2e/test_observabilidade.py) | 4 novos (9 na suite) | A 2026-12-21, com a stack em contentores (Podman) na máquina do Pedro Soares: 9 passed em 34 s, os 5 da jornada e os 4 do T-05; `ruff check` sem erros |
| Configuração | `prometheus.yml`, provisionamento e `domuscast.json` | Validação | A 2026-12-21: YAML e JSON válidos, as 13 consultas PromQL aceites por um parser de PromQL, e os nomes das métricas iguais aos que a API e os Workers expõem. Na CI do PR #190, `promtool check config` com a imagem da VM passou, no job "Produção: compose e Caddyfile válidos" (18 de 18 verificações verdes) |

Casos de falha cobertos: um alvo que não responde aparece como "Em baixo" no painel "Alvos"; sem pedidos no intervalo, a disponibilidade e o p95 mostram "Sem pedidos" em vez de um valor falso.

Como correr:

```powershell
cd DomusCast
docker compose up --build -d
cd api
$env:E2E_API_URL = "http://localhost:8000"
$env:E2E_CALENDARIO_URL = "http://localhost:8001"
$env:E2E_PROMETHEUS_URL = "http://localhost:9090"
$env:E2E_GRAFANA_URL = "http://localhost:3000"
pytest tests_e2e/ -v
```

## Como abrir

- **Na máquina local:** com `docker compose up`, o dashboard abre em http://localhost:3000, sem login, e os alvos do Prometheus em http://localhost:9090/targets. Para editar no Grafana, entra-se com `admin`/`admin`; as alterações não ficam guardadas.
- **Na VM:** `ssh -i ~/.ssh/domuscast_azure -L 3000:localhost:3000 azureuser@domuscast.belgiumcentral.cloudapp.azure.com` e http://localhost:3000 no browser, com o utilizador `admin`. A password lê-se na VM com `sudo grep GRAFANA_ADMIN_PASSWORD /opt/domuscast/.env`.

## Screenshots

Capturas reais a 2026-12-21, com a stack em contentores (Podman) na máquina do Pedro Soares, depois dos testes end-to-end.

| | |
|---|---|
| ![Dashboard](screenshots/t-05/01-dashboard.png)<br>**1. Dashboard "DomusCast: operação"** depois da jornada: disponibilidade de `POST /reportes` a 100% e p95 de 95 ms (com um só pedido, interpolado no bucket de 0,1 s); os três alvos a responder. O job `publicar_calendario` falhado é o do teste `test_calendario_indisponivel_passa_a_alternativo`, que esgota as 5 tentativas de propósito | ![Alvos do Prometheus](screenshots/t-05/02-alvos-prometheus.png)<br>**2. Alvos do Prometheus:** `api`, `worker` e `worker-calendario` `up`, lidos pela rede interna (`api:8000`, `worker:8081`, `worker-calendario:8082`) |

## Definition of Done

Preenchida a 2026-12-24, depois do merge e do deploy, num PR de documentação próprio: os prints do PR integrado só existem depois do merge.

| Critério da [DoD](../sprintA/sprintA.md#definition-of-done-dod) | Evidência |
|---|---|
| Percurso completo cumprido | [Diagrama de sequência](#diagrama-de-sequência) e [screenshots](#screenshots) desta página |
| Interface validada | Não se aplica: sem ecrãs da app; painéis definidos no [refinamento](refinamento.md#t-03-t-04-e-t-05-operação), com as diferenças acima |
| Critérios cumpridos | [Critérios e evidências](#critérios-e-evidências) |
| Testes concluídos | [Testes automáticos](#testes-automáticos) e as 18 verificações da CI a passar no merge (print 2) |
| Revisão e integração | [PR #190](https://github.com/LMNSdev/LABDSOF_DOMUSCAST/pull/190), com alterações pedidas e depois aprovado por Luis Santos, integrado a 2026-12-24 (prints 1 e 2) e implantado na VM na v0.17.3 |
| Higiene do repositório | Os 8 commits no formato `[#151] - <descrição>` (print 3); Gitleaks entre as verificações que passaram (print 2) |
| Documentação atualizada | Esta página, [8.7 e 8.8](../sprintA/sprintA.md#87-observabilidade), o [README da app](../../DomusCast/README.md) e o [README da VM](../sprintB/VM/README.md) |

| | |
|---|---|
| ![PR integrado](screenshots/t-05/dod-01-pr.png)<br>**1. PR #190 integrado** ("Merged"), com o Luis Santos como revisor que aprovou | ![Aprovação e merge](screenshots/t-05/dod-02-checks.png)<br>**2. Aprovação e merge:** o Luis Santos aprova depois das correções pedidas e integra com as 18 verificações da CI a passar |
| ![Commits](screenshots/t-05/dod-03-commits.png)<br>**3. Commits do PR:** os 8, no formato `[#151] - <descrição>` | |
