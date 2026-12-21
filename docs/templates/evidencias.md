# US-nn: <título>

> Como **<papel>**, quero <objetivo>, para <benefício>. ([Product Backlog](../../backlog.md#1-product-backlog))

Esta página reúne as evidências da US-nn no Sprint <X>: o desenho da interface, os diagramas de sequência, os testes automáticos, os screenshots da app a correr no emulador Android contra a API em Docker (PostgreSQL) e as provas da Definition of Done.

## Decisões tomadas na implementação

- **<Decisão>:** <o quê> e <porquê>.

## Desenho da interface

Wireframe acordado antes da implementação: [design/us-nn.html](../design/us-nn.html).

![Wireframe da US-nn](../design/us-nn.png)

Diferenças na implementação: <nenhuma, ou cada diferença e quem a aprovou>.

## Diagramas de sequência

<!-- Copiar o exemplo docs/templates/diagrama-sequencia.puml para docs/sprint<X>/design/sd/us-nn-<cenario>.puml e gerar o PNG ao lado, na raiz do repositório:
docker run --rm -v "${PWD}:/data" plantuml/plantuml -charset UTF-8 -tpng "/data/docs/sprint<X>/design/sd/*.puml" -->

Em UML, gerados com PlantUML a partir do `.puml` ao lado de cada imagem. Síncrono: quem chama espera pela resposta (a app pela API, a API pela base de dados). Assíncrono: o que acontece depois da resposta, sem ninguém à espera (job, Worker, fila local).

### Síncrono: <cenário>

![<Cenário>](../design/sd/us-nn-<cenario>.png)

Código: [us-nn-<cenario>.puml](../design/sd/us-nn-<cenario>.puml)

### Assíncrono: <cenário>

<Só se a história tiver uma parte assíncrona; senão, apagar esta subsecção.>

![<Cenário>](../design/sd/us-nn-<cenario>.png)

Código: [us-nn-<cenario>.puml](../design/sd/us-nn-<cenario>.puml)

## Critérios de aceitação e evidências

| Critério | Evidência |
|---|---|
| <critério copiado do Product Backlog> | API: `test_...`. App: "...". Screenshots 01 a 03 |

## Testes automáticos

| Onde | Ficheiro | Testes | Resultado |
|---|---|---|---|
| API (pytest) | [`DomusCast/api/tests/test_<dominio>.py`](../../../DomusCast/api/tests/test_<dominio>.py) | <n> novos (<total> na suite) | <total> passed; `ruff check .` sem erros |
| App (flutter test) | [`DomusCast/mobile/test/<us>_test.dart`](../../../DomusCast/mobile/test/<us>_test.dart) | <n> (<total> na suite) | <total> passed; `flutter analyze` sem problemas |

Casos de falha cobertos: <lista com os códigos de resposta>.

Como correr:

```powershell
cd DomusCast\api; pip install -r requirements-dev.txt; pytest tests/ -v
cd DomusCast\mobile; flutter test
```

## Screenshots

App em modo debug no emulador Android, ligada à API em Docker com PostgreSQL.

| | |
|---|---|
| ![<Ecrã>](../screenshots/us-nn/01-<ecra>.png)<br>**1. <Ecrã>** | ![<Ecrã>](../screenshots/us-nn/02-<ecra>.png)<br>**2. <Ecrã>** |

## Definition of Done

Preenchida depois do merge, num PR de documentação próprio, com a atualização do Sprint Backlog: os prints do PR integrado só existem depois do merge.

| Critério da [DoD](../../sprintA/sprintA.md#definition-of-done-dod) | Evidência |
|---|---|
| Percurso completo cumprido | [Diagramas de sequência](#diagramas-de-sequência) e [screenshots](#screenshots) desta página |
| Interface validada | [Desenho da interface](#desenho-da-interface): <sem diferenças, ou diferenças aprovadas a AAAA-MM-DD> |
| Critérios cumpridos | [Critérios de aceitação e evidências](#critérios-de-aceitação-e-evidências) |
| Testes concluídos | [Testes automáticos](#testes-automáticos) e checks da CI verdes (print 2) |
| Revisão e integração | [PR #<n>](https://github.com/LMNSdev/LABDSOF_DOMUSCAST/pull/<n>), aprovado por <nome> e integrado a AAAA-MM-DD (print 1) |
| Higiene do repositório | Commits no formato `[#<issue>] - <descrição>` (print 3) e Gitleaks verde (print 2) |
| Documentação atualizada | <ficheiros de documentação alterados> |

| | |
|---|---|
| ![PR integrado](../screenshots/us-nn/dod-01-pr.png)<br>**1. PR integrado:** aprovação do revisor e "Merged" | ![Checks da CI](../screenshots/us-nn/dod-02-checks.png)<br>**2. Checks da CI**, todos verdes |
| ![Commits](../screenshots/us-nn/dod-03-commits.png)<br>**3. Commits** do PR | |
