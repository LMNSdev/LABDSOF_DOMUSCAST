# T-04: Testes de carga e SLI

> Item técnico do [Sprint C Backlog](backlog.md) ([#153](https://github.com/LMNSdev/LABDSOF_DOMUSCAST/issues/153), 2 SP, Pedro Soares): mede os SLIs de [8.7](../sprintA/sprintA.md#87-observabilidade) e confirma se a VM chega ([8.10](../sprintA/sprintA.md#810-estimativa-de-custos-operacionais)).

Esta página reúne as evidências do T-04: o modelo de carga, o diagrama de sequência, os resultados por escalão, a capacidade e a decisão sobre a VM, e um defeito da API que o teste encontrou. O teste corre com um só comando e lê o lado do servidor no dashboard do [T-05](dashboard.md).

## Resumo

- **Capacidade:** com a API limitada a 1 vCPU, os alvos de 8.7 (p95 abaixo de 1 s e 99% de disponibilidade) cumprem-se até **50 pedidos por segundo**, já perto do limite (p95 de 853 ms no `POST /reportes`). A 100 pedidos por segundo a API colapsa.
- **VM:** chega para o MVP e para o cenário de 100 prédios de 8.10, que neste modelo pede cerca de 33 pedidos por segundo. Mais vCPU não sobe o limite, porque a API corre num só processo.
- **Defeito:** passado o limite, a API **bloqueia e não recupera sozinha**. Duas horas depois do teste ainda não respondia, nem ao `/health`. Fica registado na issue [#196](https://github.com/LMNSdev/LABDSOF_DOMUSCAST/issues/196) e tem de ser corrigido antes de qualquer uso real ([detalhe](#defeito-a-api-não-recupera-de-uma-sobrecarga)).

## Decisões tomadas na implementação

- **Onde corre:** na máquina do Pedro Soares, com a stack em contentores (Podman) e o k6 1.8.3 num contentor na rede interna do Compose. O k6 fala com a API diretamente, como o Caddy na VM; o Caddy e o TLS ficam fora da medição. Correr na VM gastaria crédito da Azure e passaria pelos limites por IP do Caddy.
- **Recursos da VM:** a VM tem 2 vCPU para toda a stack ([8.8](../sprintA/sprintA.md#88-vista-de-deployment)). A API corre num só processo `uvicorn` (`api/entrypoint.sh`) e nunca usa mais do que um núcleo, por isso o `docker-compose.carga.yml` dá 1 vCPU à API e 1 ao PostgreSQL, os dois que fazem o trabalho da carga. O `podman inspect` confirma o limite nos dois contentores (`NanoCpus=1000000000`, ou seja, 1 vCPU). O processador da máquina não é o da VM (AMD EPYC), por isso os números absolutos são indicativos.
- **Modelo de tráfego:** a app de cada residente pede a lista de reportes de 30 em 30 s enquanto o ecrã está visível (US-03) e cria reportes muito menos vezes. Por isso 90% dos pedidos são `GET /reportes` e 10% são `POST /reportes` (multipart, sem foto, com `Idempotency-Key`).
- **Dados sintéticos:** o k6 cria dois condomínios de 20 frações, com um residente por fração. O de leitura recebe 150 reportes antes de medir (um ano de um prédio grande) e o de escrita recebe os `POST` do teste. Assim, a lista que o `GET` devolve tem sempre o mesmo tamanho. O `GET /reportes` não tem paginação: num prédio com muitos mais reportes, a latência seria maior.
- **Escalões:** 1 minuto a ritmo fixo de 10, 25, 50, 100 e 200 pedidos por segundo (executor `constant-arrival-rate`), com 15 s entre escalões e timeout de 10 s por pedido. Um escalão que não cumpre os alvos faz o k6 terminar com o código 99: é o limite que o teste procura.

## Diagrama de sequência

Em UML, gerado com PlantUML a partir do `.puml` ao lado da imagem. Síncrono: o k6 faz a preparação e cada pedido de cada escalão, e espera pela resposta da API. Assíncrono: o Prometheus lê o `/metrics` da API de 15 em 15 s durante o teste, sem os pedidos esperarem por ele.

![Diagrama de sequência do T-04](design/sd/t-04-carga.png)

Código: [t-04-carga.puml](design/sd/t-04-carga.puml)

## Resultados por escalão

Execução de 2026-12-24, das 19:53 às 19:59 (UTC). Lado do cliente: [resumo do k6](carga/resumo.json). Lado do servidor: Prometheus, com o dashboard do T-05.

| Ritmo pedido | Ritmo obtido | p95 `POST` | p95 `GET` | Erros | Iterações perdidas | CPU da API (de 1 vCPU) | p95 na API | Memória da API | Cumpre |
|---|---|---|---|---|---|---|---|---|---|
| 10/s | 10/s | 48,5 ms | 28,6 ms | 0% | 0 | 20% | 40 ms | 98 MB | Sim |
| 25/s | 25/s | 85,5 ms | 44,1 ms | 0% | 0 | 43% | 43 a 59 ms | 99 MB | Sim |
| 50/s | 50/s | 853 ms | 665 ms | 0% | 0 | 85 a 87% | 0,6 a 0,73 s | 109 a 113 MB | Sim, no limite |
| 100/s | 31/s | 10 s (timeout) | 10 s (timeout) | 96,9% | 4143 | sem dados | sem dados | 159 MB | Não |
| 200/s | 30/s | 10 s (timeout) | 10 s (timeout) | 100% | 10201 | sem dados | sem dados | sem dados | Não |

"Sem dados": a partir das 19:57:30, no início do escalão de 100 pedidos por segundo, a API deixou de responder ao `/metrics` do Prometheus (`up = 0`). "Iterações perdidas" são pedidos que o k6 não chegou a enviar, porque os 300 utilizadores virtuais estavam todos à espera de respostas.

![Dashboard durante o teste de carga](screenshots/t-04/01-dashboard-carga.png)

O print mostra a janela do teste: a latência sobe a 50 pedidos por segundo e chega aos 10 s no escalão seguinte, a CPU da API sobe até cerca de 85% e a API fica "Em baixo" nos alvos, com 41 exceções. Mostra também uma limitação do painel de disponibilidade do T-05: diz 99,40% na janela em que o k6 viu 97% de falhas. A disponibilidade conta as respostas que a própria API dá e reporta, por isso uma API bloqueada, que nem responde nem reporta, fica fora da conta. Medir a disponibilidade de fora (pelo Caddy, ou com uma sonda a `GET /health`) fica como melhoria para o dashboard.

## Capacidade e decisão sobre a VM

- **Limite da API com 1 vCPU:** cerca de 50 pedidos por segundo com esta mistura. A 50, a CPU da API já está a 85 a 87% de um núcleo e o p95 do `POST /reportes` a 853 ms, perto do alvo de 1 s. O gargalo é a CPU do processo da API.
- **Em prédios:** com um pressuposto da equipa de 10 residentes com a app aberta ao mesmo tempo num prédio, cada um a pedir a lista de 30 em 30 s, cada prédio gera cerca de 0,33 pedidos por segundo na hora de ponta. Os 50 pedidos por segundo correspondem a cerca de 150 prédios. O cenário de 100 prédios de 8.10 fica nos 33 pedidos por segundo, abaixo do limite, com pouca folga.
- **Decisão:** a VM atual (`Standard_D2as_v4`, 2 vCPU e 8 GB) chega para o MVP e para o cenário de 100 prédios. A memória não é problema: a API não passou dos 160 MB, por isso os 4 GB previstos em 8.10 também chegavam. Mais vCPU não aumenta o limite enquanto a API correr num só processo; a forma de o subir é correr vários processos da API, o que obriga a juntar as métricas desses processos (modo multiprocesso do `prometheus_client`). Fica para quando o volume o pedir.
- **Condição:** a decisão só vale com o defeito abaixo corrigido. Sem a correção, qualquer pico acima do limite deixa a API em baixo até alguém a reiniciar.

## Defeito: a API não recupera de uma sobrecarga

Registado na issue [#196](https://github.com/LMNSdev/LABDSOF_DOMUSCAST/issues/196) como defeito, com gravidade crítica.

**O que se viu:**

- A API deixou de responder às 19:57:30 e, às 22:05, ainda não respondia: um `/health` pedido de dentro do próprio contentor dava timeout ao fim de 5 s. A ligação abre, mas a resposta nunca chega; o processo não morreu.
- No PostgreSQL, a pool inteira da API (5 ligações, mais 10 extra) estava presa há mais de duas horas em transações abertas:

```
        state        | wait_event_type | count
---------------------+-----------------+-------
 idle in transaction | Client          |    15
 idle                | Client          |     3
 active              |                 |     1
```

- Nos logs da API, os pedidos acabavam com 500 depois de 750 s: `sqlalchemy.exc.TimeoutError: QueuePool limit of size 5 overflow 10 reached, connection timed out, timeout 30.00`, dentro de `utilizador_atual` (`app/security.py`), a dependência de autenticação.

**Causa:** uma espera circular entre os threads e as ligações à base de dados.

1. A autenticação (`utilizador_atual`, `residente_atual`) corre num thread e faz uma consulta. A sessão fica com a transação aberta e a ligação presa até ao fim do pedido.
2. Depois, o pedido precisa de outro thread: para o endpoint (`GET /reportes`), ou para as chamadas `run_in_threadpool` do `POST /reportes`, que é `async`. Espera por ele **com a ligação presa** (`idle in transaction`).
3. Os 40 threads estão todos ocupados por pedidos novos, cada um à espera de uma ligação. Ao fim de 30 s (o timeout da pool) desistem com 500, e o thread passa ao pedido seguinte da fila, que fica outros 30 s à espera.
4. As 15 ligações nunca voltam à pool, porque os pedidos que as têm estão no fim da fila dos threads. A API continua a processar os milhares de pedidos aceites durante o pico, mesmo os que o k6 já tinha abandonado, a cerca de um por segundo.

**Consequência em produção:** depois de um pico, o Caddy dá timeouts ou 502 até alguém reiniciar a API à mão. O `restart: unless-stopped` só reinicia contentores que terminam, e o healthcheck marca a API como `unhealthy` sem a reiniciar.

**Correção proposta (na issue):** nenhum pedido pode segurar uma ligação enquanto espera por um thread. Por exemplo, terminar a transação logo depois da autenticação, para a ligação voltar à pool. Juntar a isso um limite de pedidos em simultâneo que responda 503 com `Retry-After` quando a API está cheia, em vez de os pôr numa fila sem fim, e um timeout curto da pool. O critério é repetir este teste: a 100 e a 200 pedidos por segundo a API pode recusar pedidos, mas tem de voltar a responder ao `/health` segundos depois de a carga parar.

## Critérios e evidências

Os critérios são os do [Sprint C Backlog](backlog.md) (comportamento definido e validação planeada).

| Critério | Evidência |
|---|---|
| Cenário de carga em `POST /reportes` e `GET /reportes` com dados sintéticos | [`DomusCast/carga/carga.js`](../../DomusCast/carga/carga.js): dois condomínios, 40 residentes e 150 reportes criados pelo próprio teste |
| Execução repetível com um comando | `docker compose --profile carga -f docker-compose.yml -f docker-compose.carga.yml run --rm k6` ([README](../../DomusCast/README.md#carga-t-04-com-a-stack-em-docker)) |
| p95, taxa de erro e utilização de CPU e memória | [Resultados por escalão](#resultados-por-escalão): k6 do lado do cliente, Prometheus do lado do servidor |
| Regista o limite em que deixa de cumprir | Entre 50 e 100 pedidos por segundo, com 1 vCPU para a API |
| Comparação com os alvos (p95 < 1 s, disponibilidade de 99%) e decisão sobre a dimensão da VM | [Capacidade e decisão sobre a VM](#capacidade-e-decisão-sobre-a-vm) |

## Como correr

```powershell
cd DomusCast
docker compose -f docker-compose.yml -f docker-compose.carga.yml up --build -d --force-recreate
docker compose --profile carga -f docker-compose.yml -f docker-compose.carga.yml run --rm k6
```

Com Podman, os mesmos comandos com `podman compose`. Outros escalões com `$env:ESCALOES = "30,40,50"` antes do `run`. Depois de um escalão acima do limite, a API fica bloqueada (ver o defeito) e tem de ser reiniciada: `docker compose restart api`.

## Definition of Done

Preenchida a 2026-12-24, depois do merge, num PR de documentação próprio: os prints do PR integrado só existem depois do merge.

| Critério da [DoD](../sprintA/sprintA.md#definition-of-done-dod) | Evidência |
|---|---|
| Percurso completo cumprido | [Diagrama de sequência](#diagrama-de-sequência) e [resultados](#resultados-por-escalão) desta página |
| Interface validada | Não se aplica: sem ecrãs da app |
| Critérios cumpridos | [Critérios e evidências](#critérios-e-evidências) |
| Testes concluídos | O próprio teste de carga ([resultados](#resultados-por-escalão)) e as 18 verificações da CI a passar no merge (prints 2 e 3) |
| Revisão e integração | [PR #197](https://github.com/LMNSdev/LABDSOF_DOMUSCAST/pull/197), aprovado por Pedro Costa e integrado a 2026-12-24 (prints 1 e 2) |
| Higiene do repositório | Os 3 commits no formato `[#153] - <descrição>` (print 3); Gitleaks entre as verificações que passaram (print 2) |
| Documentação atualizada | Esta página, o [README da app](../../DomusCast/README.md#carga-t-04-com-a-stack-em-docker) e [8.8 e 8.10](../sprintA/sprintA.md#88-vista-de-deployment) |

| | |
|---|---|
| ![PR integrado](screenshots/t-04/dod-01-pr.png)<br>**1. PR #197 integrado** ("Merged"), com o Pedro Costa como revisor que aprovou | ![Aprovação e merge](screenshots/t-04/dod-02-checks.png)<br>**2. Aprovação e merge:** o Pedro Costa aprova e o PR é integrado com as 18 verificações da CI a passar |
| ![Commits](screenshots/t-04/dod-03-commits.png)<br>**3. Commits do PR:** os 3, no formato `[#153] - <descrição>`; a CI corre no último de cada push, com 18 de 18 | |
