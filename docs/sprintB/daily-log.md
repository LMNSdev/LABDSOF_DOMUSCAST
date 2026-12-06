# Daily Log - Sprint B

Registo da daily do Scrum (o que cada pessoa fez, o que vai fazer e bloqueios), uma entrada por dia de trabalho. Complementa o [Sprint Backlog](backlog.md) e serve de evidência do processo.

## Equipa

Luis Santos, Pedro Soares, Pedro Costa, Marco Garcia e Leonardo Costa.

Não há papéis fixos por pessoa: todos fazem de tudo (frontend, backend, testes, pipeline e documentação). Os [papéis do Sprint A](../sprintA/sprintA.md#papéis-da-equipa) descrevem responsabilidades que a equipa partilha, não pessoas. A facilitação da daily (Scrum Master) também roda, e cada entrada diz quem facilitou nesse dia.

## 2026-11-16

Facilitada por Pedro Soares.

| Pessoa | Ontem | Hoje | Bloqueios |
|---|---|---|---|
| Luis Santos | N/A (primeira daily do sprint) | Fechar a capacidade da equipa no Sprint Backlog (16 pontos Must; Should como esforço adicional, sem velocidade histórica) e escolher as histórias a refinar primeiro, pela ordem das dependências; implementar a US-01 e integrá-la | Nenhum |
| Pedro Soares | N/A (primeira daily do sprint) | Facilitar a [retrospetiva do Sprint A](sprintB.md#sprint-a-retrospective) e a sessão de refinamento; criar este registo diário; abrir a issue e o PR do planeamento | O hook `commit-msg` não estava ativo no clone; resolvido com `git config core.hooksPath .githooks` |
| Pedro Costa | N/A (primeira daily do sprint) | Preparar os wireframes das histórias a refinar (US-15, US-02, US-09, US-03, US-20), em falta na DoR | Nenhum |
| Marco Garcia | N/A (primeira daily do sprint) | Rever o contrato técnico das mesmas histórias (endpoints, validações e códigos de erro), a partir de 8.4 e 10.5 | Nenhum |
| Leonardo Costa | N/A (primeira daily do sprint) | Definir, a partir dos critérios de aceitação, que situações de sucesso e de falha cada história tem de provar (ex.: nome repetido na fração dá 409), para fechar a coluna "Validação planeada"; os testes automáticos são escritos depois, na implementação | Nenhum |

**Próximo passo da equipa:** sessão de [refinamento](refinamento.md) a seguir à daily, para fechar a DoR das primeiras histórias.

## 2026-11-17

Facilitada por Luis Santos. Entrada registada a 2026-11-21.

| Pessoa | Ontem | Hoje | Bloqueios |
|---|---|---|---|
| Luis Santos | Integrou a US-01 (PR #96) e o PostgreSQL na porta 5433 (PR #97); atualizou o README e o Sprint Backlog; atribuiu a US-15 e a US-20 a si e a US-02 e a US-03 ao Pedro Soares | Tornar obrigatória a revisão do code owner em todos os PRs; criar as tags de versão automáticas; preparar a VM de produção na Azure e a pipeline de deploy; rever o planeamento (PR #99) | Nenhum reportado |
| Pedro Soares | Sem progresso desde a daily de 16/11 | Fechar no PR #99 a retrospetiva do Sprint A, a capacidade, o refinamento, a DoR e a distribuição das histórias; implementar a US-15 (#79) | Nenhum reportado |
| Pedro Costa | Sem progresso desde a daily de 16/11 | Rever o planeamento (PR #99) | Nenhum reportado |
| Marco Garcia | Sem progresso desde a daily de 16/11 | Sem trabalho atribuído | Nenhum reportado |
| Leonardo Costa | Sem progresso desde a daily de 16/11 | Sem trabalho atribuído | Nenhum reportado |

**Por atribuir:** US-09 (#84) e US-23 (#86).

## 2026-11-18

Facilitada por Luis Santos.

"Ontem" resume a atividade de cada pessoa no GitHub (commits, PRs, revisões e issues) de 17/11 até ao início desta daily; "Hoje" indica o que cada pessoa tem atribuído no GitHub. Horas de Lisboa.

| Pessoa | Ontem | Hoje | Bloqueios |
|---|---|---|---|
| Luis Santos | 17/11: PR #100 (revisão obrigatória do code owner em todos os PRs), integrado às 02:30; revisão do PR #99 (comentários às 02:38 e 02:43, aprovado às 18:25); PR #101 (tags de versão automáticas), aberto às 18:53 e integrado às 20:34, criou a v0.2.4; VM de produção criada na Azure; PR #103 (pipeline de deploy), aberto às 21:47. 18/11: revisão do PR #102 (00:37); defect #105, PR #104 (template de defects), issue #106 e PR #107 (esta daily) | Atribuído: US-20 (#85). PRs abertos: #103, #104 e #107 | Nenhum reportado |
| Pedro Soares | 17/11: issue #98 e PR #99 (retrospetiva do Sprint A, capacidade, daily log, refinamento e DoR das US-02, US-03, US-09, US-15, US-20 e US-23, distribuição das US), integrado às 17:36; aprovou o PR #101 às 20:34; PR #102 (US-15), aberto às 20:39. 18/11: PR #102 integrado às 00:31 e issue #79 fechada; comentário no PR #103 às 00:30 (deploy só em versões principais) | Atribuído: defect #105 | Nenhum reportado |
| Pedro Costa | 17/11: aprovou o PR #99 às 09:44. 18/11: aprovou o PR #102 às 00:29. Sem commits | Atribuído: US-02 (#80) | Nenhum reportado |
| Marco Garcia | Sem atividade no GitHub desde a daily de 16/11 | Atribuído: US-23 (#86) | Nenhum reportado |
| Leonardo Costa | Sem atividade no GitHub desde a daily de 16/11 | Nada atribuído no GitHub | Nenhum reportado. A conta não consta dos colaboradores do repositório |

**Por atribuir:** US-03 (#81) e US-09 (#84).

**Dependência:** o defect #105 (atribuído ao Pedro Soares) depende de uma decisão da US-23 (atribuída ao Marco Garcia): ao remover uma identidade, limpar o `nome_normalizado` ou tornar a restrição única só para identidades ativas.

## 2026-11-19

Facilitada por Luis Santos. Entrada registada a 2026-11-21.

| Pessoa | Ontem | Hoje | Bloqueios |
|---|---|---|---|
| Luis Santos | Integrou a daily de 18/11 (PR #107), o template de defects (PR #104) e a imagem privada do GHCR (PR #110); reviu os PRs #108 e #109; abriu o PR #111 (credencial OIDC); atribuiu a US-03 ao Leonardo Costa | Rever o PR #108 (US-09) até poder ser integrado; continuar a US-20 (#85) | Nenhum reportado |
| Pedro Soares | Integrou a pipeline de deploy (PR #103) e as verificações antes de produção (PR #109); abriu o PR #108 (US-09) e respondeu à revisão; reviu os PRs #104, #107 e #110 | Fechar a revisão do PR #108; rever o PR #111; registar o refinamento de 19/11 e distribuir as histórias seguintes; ignorar as verificações de produção em PRs só de `docs/` (#115) | Nenhum reportado |
| Pedro Costa | Avançou a US-02 (#80) no branch da história | Abrir o PR da US-02 (#80); rever o refinamento de 19/11 | Nenhum reportado |
| Marco Garcia | Sem progresso desde a daily de 18/11 | Trabalhar na US-23 (#86) | Nenhum reportado |
| Leonardo Costa | Sem progresso desde a daily de 18/11 | Trabalhar na US-03 (#81) | Nenhum reportado |

## 2026-11-20

Facilitada por Luis Santos. Entrada registada a 2026-11-21.

| Pessoa | Ontem | Hoje | Bloqueios |
|---|---|---|---|
| Luis Santos | Reviu e integrou o PR #108, o que fechou a US-09 (#84) | Implementar a US-20 (#85) e a US-23 (#86), que troca com o Marco Garcia pela US-25 (#90), e abrir os PRs; rever os PRs #116, #119 e #120 | Nenhum reportado |
| Pedro Soares | Respondeu à revisão do PR #108; integrou a credencial OIDC (PR #111) e o refinamento de 19/11 (PR #114); atribuiu a US-05 e a US-22 ao Pedro Costa e a US-13 e a US-28 a si; abriu o PR #116 (#115) | Rever e integrar o PR #112 (US-02); corrigir o defect #105 | Nenhum reportado |
| Pedro Costa | Abriu o PR #112 (US-02); aprovou o PR #114; atribuiu a US-10 ao Leonardo Costa, a US-24 ao Marco Garcia e a US-25 ao Luis Santos | Acertar as versões do Alembic da US-02 (#80) para o PR #112 poder ser integrado | Nenhum reportado |
| Marco Garcia | Sem progresso desde a daily de 19/11 | Trabalhar na US-23 (#86) e na US-24 (#89) | Nenhum reportado |
| Leonardo Costa | Sem progresso desde a daily de 19/11 | Trabalhar na US-03 (#81) e na US-10 (#88) | Nenhum reportado |

## 2026-11-21

Facilitada por Luis Santos.

| Pessoa | Ontem | Hoje | Bloqueios |
|---|---|---|---|
| Luis Santos | Abriu os PRs da US-20 (#121) e da US-23 (#122); reviu os PRs #116 e #119; integrou o PR #120, o que fechou o defect #105 | Responder à revisão dos PRs #121 e #122 e integrá-los; rever e integrar os PRs #119, #123 e #124; corrigir as respostas sem permissão de administrador na US-01 (#125); registar as dailies em falta | Nenhum reportado |
| Pedro Soares | Integrou a US-02 (PR #112), o que fechou a #80; corrigiu o defect #105 (PR #120) | Abrir os PRs da #115 (substitui o #116) e da US-13 (#87); rever os PRs #121, #122 e #126 | Nenhum reportado |
| Pedro Costa | Acertou as versões do Alembic da US-02 (#80) | Trabalhar na US-05 (#82) e na US-22 (#83) | Nenhum reportado |
| Marco Garcia | Sem progresso desde a daily de 20/11 | Trabalhar na US-24 (#89) e na US-25 (#90) | Nenhum reportado |
| Leonardo Costa | Sem progresso desde a daily de 20/11 | Trabalhar na US-03 (#81) e na US-10 (#88) | Nenhum reportado |

## 2026-11-26

Facilitada por Pedro Soares.

"Ontem" resume a atividade de cada pessoa no GitHub (commits, PRs integrados e issues) desde a daily de 21/11.

| Pessoa | Ontem | Hoje | Bloqueios |
|---|---|---|---|
| Luis Santos | Integrou os PRs #121 (US-20), #122 (US-23), #124 (US-13) e #126 (#125) a 21/11 e o #128 (US-03) a 23/11 | Rever os PRs abertos; trabalhar na US-27 (#93) | Nenhum reportado |
| Pedro Soares | US-28 (#91): implementação, evidências e refinamento de 24/11; PR #129 integrado. Integrou o PR #131 (US-05). Sprint C Backlog (#133): refinamento de 26/11 e issues #135 a #153 | Abrir o PR do #133; registar esta daily | Nenhum reportado |
| Pedro Costa | Implementou a US-05 (#82) com evidências e a proposta de DoR; PR #131 integrado, o que fechou a #82 | Trabalhar na US-22 (#83) | Nenhum reportado |
| Marco Garcia | US-24 (#89) e US-25 (#90): API, app e testes; refinamento e wireframe da US-29 (#92), atualizado com o feedback do PR | Integrar a US-24 (#89), a US-25 (#90) e a US-29 (#92) | Nenhum reportado |
| Leonardo Costa | US-03 (#81) integrada no PR #128; US-10 (#88): API, Worker, app, evidências e registo da DoR, já com a `main` atual | Abrir o PR da US-10 (#88) | Nenhum reportado |

## 2026-12-01

Facilitada por Luis Santos.

"Ontem" resume a atividade de cada pessoa no GitHub (commits, PRs integrados, revisões e issues) desde a daily de 26/11.

| Pessoa | Ontem | Hoje | Bloqueios |
|---|---|---|---|
| Luis Santos | Reviu os PRs #130 (US-10), #132 (#134), #158 (T-06), #161 (T-08), #162 (T-07) e #166 (US-29); integrou o #158 a 27/11. Proposta de refinamento da US-27 (#93), PR #167 | Levar a proposta da US-27 à equipa para aprovar a DoR e implementá-la depois do merge do #166; rever o #166 depois das correções | Nenhum reportado |
| Pedro Soares | T-06 (#157), T-07 (#159) e T-08 (#160), com o refinamento de 27/11: PRs #158, #161 e #162 integrados. Technical Design e diagramas atualizados com o Sprint B (#164), PR #165 integrado; Sprint C Backlog (#133), PR #154 integrado; a US-16 passa para si. Integrou os PRs #156 (dependências da API) e #163 (US-22) | Rever o #166 (US-29) e o #167 (refinamento da US-27) | Nenhum reportado |
| Pedro Costa | Implementou a US-22 (#83) com a DoR e a documentação; PR #163 integrado, o que fechou a #83. Aprovou os PRs #132, #161, #162 e #165 | Pegar na US-18 (#94) ou na US-31 (#95), que ainda não têm responsável | Nenhum reportado |
| Marco Garcia | Refinamento do Sprint B de 26/11 (#134): propostas da US-29, da US-18 e da US-31, PR #132 integrado a 01/12. US-29 (#92): implementação, testes e evidências, PR #166 aberto | Corrigir os dois pontos da revisão do #166 e integrá-lo; abrir os PRs da US-24 (#89) e da US-25 (#90) | A US-24 e a US-25 dependem da US-10 (#130), ainda por integrar |
| Leonardo Costa | US-10 (#88): integrou a `main` e separou a proposta da aprovação da DoR (29/11); 6.ª revisão do PR #130 a 30/11 | Resolver os conflitos do #130 com a `main` e os três pontos da 6.ª revisão | Nenhum reportado |

## 2026-12-05

Registada por Luis Santos, só com dados do GitHub.

"Ontem" resume a atividade de cada pessoa no GitHub (commits, PRs, revisões e issues) desde a daily de 01/12; "Hoje" indica o que cada pessoa tem atribuído no GitHub. Horas de Lisboa.

| Pessoa | Ontem | Hoje | Bloqueios |
|---|---|---|---|
| Luis Santos | 02/12: PR #169 (US-27, #93), aberto às 02:09; revisões dos PRs #130 (US-10) e #166 (US-29) e commits com as correções dessas revisões. 03/12: aprovou e integrou o #130 (02:08), o que fechou a #88, e o #166 (02:20), o que fechou a #92. 04/12: aprovou e integrou o #173 (dependências da API); integrou o #167 (refinamento da US-27) e o #168 (daily de 01/12); revisão do #170 (US-24) com alterações pedidas. 05/12: correções das duas revisões do #169, com a `main` integrada; PR #174 (CI da `main`), aberto às 16:30 | Atribuído: US-27 (#93), US-18 (#94) e este registo (#106); Sprint C: US-19 (#146) e US-30 (#147). PRs abertos: #169 e #174 | Desde 04/12 às 18:52, o job "API: lint, dependências e testes" falha na `main`: a 1.46.0 do `opentelemetry-api`, dependência sem versão fixa do FastAPI, partia os testes. O #174 fixa a versão e precisa de uma aprovação. A DoR da US-27 e as diferenças face ao wireframe esperam a aprovação da equipa. A US-18 ainda não começou e a DoR não está aprovada |
| Pedro Soares | 03/12: issue #171 e PR #172 (Sprint C redistribuído para reduzir dependências entre pessoas), integrado às 19:49 | Sprint C: T-03 (#152), T-04 (#153) e T-05 (#151) | Nenhum reportado |
| Pedro Costa | 03/12: aprovou e integrou o PR #172 (19:45 e 19:49). 05/12: revisão do #169 (US-27) com alterações pedidas (11:19); commit no #170 (US-24) com a DoR aprovada e as correções da revisão (17:04); aprovou e integrou o #170 (17:22 e 17:26), o que fechou a #89 | Sprint C: US-32 (#135), US-06 (#138) e US-14 (#139). Rever as correções do #169 | Nenhum reportado |
| Marco Garcia | 03/12: US-24 (#89), documentação e TalkBack, PR #170 aberto às 18:31; US-25 (#90) atualizada com a `main`. 05/12: correções da revisão do #170 (16:18), integrado às 17:26; US-25 atualizada e PR #175 aberto às 17:43 | Atribuído: US-25 (#90), PR #175; Sprint C: US-11 (#136), US-17 (#137), US-26 (#140), US-34 (#143), US-16 (#144), US-21 (#149) e US-08 (#150) | Nenhum reportado |
| Leonardo Costa | Sem atividade no GitHub desde a daily de 01/12. O PR #130 (US-10) foi integrado a 03/12, o que fechou a #88 | Sprint C: T-01 (#141), T-02 (#142), US-12 (#145) e US-33 (#148) | Nenhum reportado |

**Transportada para o Sprint C:** US-31 (#95), indicada pelo Pedro Costa na revisão do PR #176. No Sprint C, o responsável é o Pedro Costa ([refinamento do Sprint C de 2026-12-05](../sprintC/refinamento.md#2026-12-05)).

**Fim do Sprint B:** a equipa comprometeu-se a fechar o Sprint B Backlog até 2026-12-06 ([Sprint C Backlog](../sprintC/backlog.md)). Faltam a US-27 (#169 em revisão), a US-25 (#175 em revisão) e a US-18 (#177 em revisão). O que não cumprir a DoD nessa data fica registado na retrospetiva e entra no topo do Sprint C.
