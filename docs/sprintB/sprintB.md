# Sprint B

[Sprint Backlog](backlog.md) - [Refinamento](refinamento.md) - [Registo diário](daily-log.md) - [US-02](us/us-02.md)

## Sprint A retrospective

Realizada pela equipa a 16/11/2026, no início do Sprint B, depois da sprint review com os docentes e antes do planeamento do sprint.

### Feedback dos docentes na review do Sprint A

- Algumas user stories eram grandes e podiam ser divididas.
- Não concordavam com a prioridade Must de algumas histórias nem com alguns story points.

O backlog foi revisto em resposta (versão v0.7 do [Product Backlog](../backlog.md#histórico-de-versões)): as histórias grandes foram divididas (US-20 a US-34), os story points foram refeitos numa escala até 3 (acima disso divide-se) e a prioridade foi reordenada, com justificação MoSCoW por história.

### O que correu bem

- **Comunicação da equipa:** a informação circulou e as decisões foram tomadas em conjunto.
- **Eficácia:** os entregáveis do Sprint A foram concluídos.

### O que correu mal

- **Divisão do trabalho:** as tarefas eram atribuídas em blocos grandes, o que dificultava saber quem fazia o quê e equilibrar a carga entre as 5 pessoas.

### Ações para o Sprint B

| Ação | Responsável | Como se verifica |
|---|---|---|
| Atribuir cada user story a uma só pessoa, que a implementa de ponta a ponta (frontend, API e persistência, como exige a DoR), com a issue atribuída no GitHub Projects | Pedro Soares (Scrum Master) | Cada US do Sprint B tem um responsável no quadro do Project |
| Registar na daily o que cada pessoa fez e vai fazer, para tornar a divisão visível e detetar desequilíbrios cedo | Pedro Soares (Scrum Master) | [Registo diário](daily-log.md) com uma linha por pessoa em cada daily |
| Manter as histórias pequenas: nenhuma entra no sprint acima de 3 story points | Luis Santos (Product Owner) | Coluna SP do [Sprint Backlog](backlog.md) |

Na retrospetiva do Sprint B a equipa avalia se estas ações resolveram o problema da divisão do trabalho.

### Revisão da DoR e da DoD

Sem alterações. O problema identificado foi de organização do trabalho e não de critérios em falta; o feedback sobre o tamanho das histórias já está coberto pelo critério "Valor e âmbito claros" da [DoR](../sprintA/sprintA.md#definition-of-ready-dor) (dimensão estimável para ser concluída num sprint) e pelo limite de 3 story points.

## Develop user stories from sprint backlog (ensuring Definition of Done)

Estado a 2026-12-05, um dia antes do fim do sprint. Um item só conta como feito quando cumpre a [Definition of Done](../sprintA/sprintA.md#definition-of-done-dod): está na `main` por um PR revisto, com a CI verde, e a página de evidências mostra os critérios de aceitação, os testes automáticos e as capturas da app. A ordem é a do [Sprint Backlog](backlog.md), por prioridade MoSCoW: primeiro os Must, depois os Should; dentro de cada prioridade, as histórias e depois os itens técnicos, por número.

### Itens feitos

| ID | Resumo | SP | Prioridade | Responsável | PR (merge) | Evidências | DoD |
|---|---|---|---|---|---|---|---|
| US-01 | Criar condomínio + QR code | 2 | Must | Luis Santos | [#96](https://github.com/LMNSdev/LABDSOF_DOMUSCAST/pull/96) (16/11) | [us-01.md](us/us-01.md) | Cumprida |
| US-02 | Reportar avaria | 2 | Must | Pedro Costa | [#112](https://github.com/LMNSdev/LABDSOF_DOMUSCAST/pull/112) (20/11) | [us-02.md](us/us-02.md) | Cumprida |
| US-03 | Consultar reportes (residente e administrador) | 2 | Must | Leonardo Costa | [#128](https://github.com/LMNSdev/LABDSOF_DOMUSCAST/pull/128) (23/11) | [us-03.md](us/us-03.md) | Cumprida |
| US-05 | Mudar estado + histórico | 2 | Must | Pedro Costa | [#131](https://github.com/LMNSdev/LABDSOF_DOMUSCAST/pull/131) (26/11) | [us-05.md](us/us-05.md) | Cumprida |
| US-09 | Privacidade do autor e dos contactos | 1 | Must | Pedro Soares | [#108](https://github.com/LMNSdev/LABDSOF_DOMUSCAST/pull/108) (19/11) | [us-09.md](us/us-09.md) | Cumprida |
| US-15 | Identificar residente pelo nome (QR code partilhado) | 2 | Must | Pedro Soares | [#102](https://github.com/LMNSdev/LABDSOF_DOMUSCAST/pull/102) (18/11) | [us-15.md](us/us-15.md) | Cumprida |
| US-20 | Revogar QR codes | 1 | Must | Luis Santos | [#121](https://github.com/LMNSdev/LABDSOF_DOMUSCAST/pull/121) (21/11) | [us-20.md](us/us-20.md) | Cumprida |
| US-22 | Marcar reporte como duplicado | 2 | Must | Pedro Costa | [#163](https://github.com/LMNSdev/LABDSOF_DOMUSCAST/pull/163) (30/11) | [us-22.md](us/us-22.md) | Cumprida |
| US-23 | Remover identidade | 2 | Must | Luis Santos | [#122](https://github.com/LMNSdev/LABDSOF_DOMUSCAST/pull/122) (21/11) | [us-23.md](us/us-23.md) | Cumprida |
| T-06 | Testes end-to-end da jornada principal | 2 | Must | Pedro Soares | [#158](https://github.com/LMNSdev/LABDSOF_DOMUSCAST/pull/158) (27/11) | [Refinamento](refinamento.md#t-06-testes-end-to-end-da-jornada-principal) | Cumprida |
| T-07 | Logs estruturados e métricas iniciais na API e no Worker | 2 | Must | Pedro Soares | [#162](https://github.com/LMNSdev/LABDSOF_DOMUSCAST/pull/162) (30/11) | [Refinamento](refinamento.md#t-07-logs-estruturados-e-métricas-iniciais-na-api-e-no-worker) | Cumprida |
| US-10 | Transcrição de ata por IA | 3 | Should | Leonardo Costa | [#130](https://github.com/LMNSdev/LABDSOF_DOMUSCAST/pull/130) (03/12) | [us-10.md](us/us-10.md) | Com reservas |
| US-13 | Agendar reunião | 1 | Should | Pedro Soares | [#124](https://github.com/LMNSdev/LABDSOF_DOMUSCAST/pull/124) (21/11) | [us-13.md](us/us-13.md) | Cumprida |
| US-24 | Rever e aprovar a ata | 2 | Should | Marco Garcia | [#170](https://github.com/LMNSdev/LABDSOF_DOMUSCAST/pull/170) (05/12) | [us-24.md](us/us-24.md) | Cumprida |
| US-27 | Ver reuniões e lembrete local | 2 | Should | Luis Santos | [#169](https://github.com/LMNSdev/LABDSOF_DOMUSCAST/pull/169) (05/12) | [us-27.md](us/us-27.md) | Cumprida |
| US-28 | Publicar reunião no calendário externo | 3 | Should | Pedro Soares | [#129](https://github.com/LMNSdev/LABDSOF_DOMUSCAST/pull/129) (26/11) | [us-28.md](us/us-28.md) | Cumprida |
| US-29 | Feed iCal do condomínio | 2 | Should | Marco Garcia | [#166](https://github.com/LMNSdev/LABDSOF_DOMUSCAST/pull/166) (03/12) | [us-29.md](us/us-29.md) | Cumprida |
| T-08 | Relatórios dos testes e cobertura nos resultados da pipeline | 1 | Should | Pedro Soares | [#161](https://github.com/LMNSdev/LABDSOF_DOMUSCAST/pull/161) (30/11) | [Refinamento](refinamento.md#t-08-relatórios-dos-testes-e-cobertura-nos-resultados-da-pipeline) | Cumprida |

**Total:** 34 dos 38 SP do [Sprint Backlog](backlog.md). Os 16 SP Must estão todos feitos, a que se juntam 13 dos 17 SP Should e os 5 SP dos itens técnicos (T-06 a T-08, acrescentados a 2026-11-27). São 15 das 17 user stories e os 3 itens técnicos. A US-31 passou para o Sprint C a 2026-12-05 ([refinamento](refinamento.md#2026-12-05)).

### Reservas à DoD

- **US-10, critério "Critérios cumpridos":** o processamento só foi testado com respostas simuladas, porque a chamada real à OpenAI devolveu `credit_balance_exhausted` ([evidências](us/us-10.md#critérios-de-aceitação-e-evidências)). Apagar o áudio depois da aprovação está implementado e testado em pytest com a US-24, que entrou a 05/12 ([#170](https://github.com/LMNSdev/LABDSOF_DOMUSCAST/pull/170)); a validação de ponta a ponta, com a stack em Docker, ainda não foi registada.

As diferenças face ao wireframe da US-03, da US-22 e da US-10, e os valores implementados na US-10, que estavam por aprovar, foram aprovados por toda a equipa no [refinamento de 2026-12-05](refinamento.md#2026-12-05).

### Itens por fazer

| ID | Resumo | SP | Prioridade | Responsável | Estado a 2026-12-05 |
|---|---|---|---|---|---|
| US-18 | Fila local sem internet | 3 | Should | Luis Santos | Em revisão no [#177](https://github.com/LMNSdev/LABDSOF_DOMUSCAST/pull/177) ([daily de 05/12](daily-log.md#2026-12-05)) |
| US-25 | Ata manual (fallback não-IA) | 1 | Should | Marco Garcia | Em revisão no [#175](https://github.com/LMNSdev/LABDSOF_DOMUSCAST/pull/175), com a DoR aprovada a 05/12; a US-24, de que dependia, já está na `main` |

Faltam 4 SP, todos Should. O que não cumprir a DoD a 2026-12-06 entra no topo do Sprint C, antes das Could, como está no [ponto de partida do Sprint C Backlog](../sprintC/backlog.md#ponto-de-partida).

## Create Sprint C backlog (ensuring Definition of Ready)

O [Sprint C Backlog](../sprintC/backlog.md) foi criado na [sessão de refinamento de 2026-11-26](../sprintC/refinamento.md#2026-11-26), com toda a equipa. Todos os itens cumprem a [Definition of Ready](../sprintA/sprintA.md#definition-of-ready-dor), com wireframe, contrato técnico e validação planeada.

- **Datas:** o Sprint C decorre de 2026-12-07 a 2027-01-03. O Sprint B acaba a 2026-12-06 e a review com os docentes é a 2026-12-10.
- **Seleção:** a equipa compromete-se a fechar todo o Sprint B Backlog, por isso nenhuma história transita. A exceção é a US-31, que passou para o Sprint C a 2026-12-05, com 3 SP e a DoR aprovada ([refinamento](refinamento.md#2026-12-05)). Entram as histórias que o [plano de release](../backlog.md#2-plano-de-release-inicial-visão-multi-sprint) atribui ao Sprint C: 7 Should (11 SP) e 7 Could (7 SP). Juntam-se 5 itens técnicos (11 SP, depois de o `/metrics` passar do T-05 para o T-07 do Sprint B) para os [objetivos do Sprint C](../sprintA/sprintA.md#61-objetivos-dos-sprints): avaliação formal da IA, resiliência, carga e dashboard.
- **Compromisso:** 25 SP (Should e itens técnicos, já com os 3 SP da US-31); as Could entram por prioridade, como esforço adicional.
- **Responsáveis:** um por item, de ponta a ponta, com 5 a 8 SP por pessoa e pelo menos uma user story cada ([distribuição](../sprintC/refinamento.md#2026-11-26)).
