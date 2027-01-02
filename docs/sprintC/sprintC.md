# Sprint C

[Sprint Backlog](backlog.md) - [Refinamento](refinamento.md)

## Sprint B retrospective

Feita pela equipa no fim do Sprint B e apresentada aos docentes na review (slides 12 e 14 da [apresentação](../sprintB/presentation/Apresentacao-SprintB.pptx)). O feedback dos docentes nessa review juntou quatro ações às da equipa.

### Feedback dos docentes na review do Sprint B

- A apresentação de cada user story deve ter diagramas de sequência, síncronos e assíncronos.
- A Definition of Done deve ser provada com evidências, como prints dos PRs e da CI, e não só declarada.
- O vídeo da demonstração era difícil de seguir: não tinha um fio condutor e não se percebia quando a app estava a ser usada pelo administrador ou por um residente.
- A apresentação foi pouco fluida.

Nenhum destes pontos muda o âmbito do produto nem o [Sprint Backlog](backlog.md). Os dois primeiros mudam o que cada item mostra na página de evidências e no slide; os outros dois mudam a forma como a review é preparada. As ações correspondentes são as quatro últimas de [Ações para o Sprint C](#ações-para-o-sprint-c).

### As ações do Sprint A resultaram?

| Ação do Sprint A | Resultado | Facto do Sprint B |
|---|---|---|
| Uma pessoa por história, de ponta a ponta | Cumprida | Cumprida em todas as tarefas |
| Daily registada, com uma linha por pessoa | Parcial | 8 dailies em 3 semanas, 3 registadas depois; nenhuma de 22 a 25/11 nem de 27 a 30/11 |
| Nenhuma história acima de 3 SP | Cumprida | Todas as histórias do sprint têm 3 SP ou menos |

### O que correu bem

- **Jornada principal:** os 16 SP Must estão na `main` e a jornada do reporte funciona de ponta a ponta.
- **Refinamento:** cada história teve um dono e foi refinada até cumprir a DoR antes de ser feita.
- **Qualidade:** nenhum PR entrou sem revisão e CI verde; juntaram-se os testes end-to-end, os logs e as métricas (T-06 a T-08).

### O que correu mal

- **Entrega em blocos:** a 04/12 ainda havia 10 SP por fechar.
- **Dependências entre pessoas:** a US-24 e a US-25 ficaram à espera da US-10, que teve 6 rondas de revisão.
- **Itens técnicos tardios:** os itens técnicos do enunciado (T-06 a T-08) só entraram no sprint a 27/11.
- **IA real:** a IA nunca correu com a OpenAI real, por falta de créditos.

### Ações para o Sprint C

| Ação | Porquê (facto do Sprint B) | Como se verifica |
|---|---|---|
| Rever PRs em 48 horas e manter os PRs pequenos | O PR da US-10 teve 6 rondas de revisão, e a US-24 e a US-25 ficaram à espera dele | Tempo entre abrir e integrar cada PR |
| Registar a daily no próprio dia | 3 de 8 dailies registadas depois; duas semanas com falhas | Data do commit igual à data da daily |
| Todos os itens com responsável desde o planeamento | Algumas tarefas só foram atribuídas mais tarde, durante o sprint | Nenhum item sem pessoa no quadro do Project (já cumprido no [Sprint Backlog](backlog.md)) |
| Garantir créditos na OpenAI antes da T-02 | A US-10 nunca correu com a API real | Uma transcrição real registada antes de começar a avaliação |
| Diagramas de sequência em UML (PlantUML) em cada item: síncrono para o pedido da app à API, assíncrono quando há Worker, job ou fila local. O slide da review mostra os mesmos diagramas | Feedback dos docentes: a apresentação técnica não tinha diagramas de sequência | Secção "Diagramas de sequência" em cada página de evidências, com o `.puml` e o `.png` em `design/sd/` |
| Provar a DoD com prints do PR integrado: aprovação, checks da CI verdes e commits. O slide mostra os mesmos prints | Feedback dos docentes: no Sprint B, a DoD aparecia só como "Cumprida" e uma lista de critérios | Secção "Definition of Done" em cada página de evidências, com um print por critério |
| Gravar a demonstração a partir de um guião: uma jornada contada por ordem, um título no início de cada história e o papel (Administrador ou Residente) sempre visível no ecrã | Feedback dos docentes: o vídeo não tinha fio condutor e não se percebia quem estava a usar a app | Guião em `presentation/` antes da gravação; etiqueta do papel em todas as cenas do vídeo |
| A mesma estrutura em todas as apresentações técnicas (valor, diagrama de sequência, demonstração e DoD), com uma frase de passagem para a pessoa seguinte, e um ensaio cronometrado com toda a equipa antes da review | Feedback dos docentes: a apresentação foi pouco fluida | Ensaio registado na daily desse dia, com a duração |

As páginas de evidências partem do [template das evidências](../templates/evidencias.md), com as secções "Diagramas de sequência" e "Definition of Done". O [exemplo de diagrama de sequência](../templates/diagrama-sequencia.puml) (US-28) tem as duas partes, síncrona e assíncrona, e o comando para gerar a imagem.

### Revisão da DoR e da DoD

Sem alterações aos critérios. Os diagramas de sequência e as provas da DoD mudam o que a página de evidências mostra, não o que conta como feito, por isso ficam no template das evidências.

## Develop user stories from sprint backlog (ensuring Definition of Done)

Um item só conta como feito quando cumpre a [Definition of Done](../sprintA/sprintA.md#definition-of-done-dod): está na `main` por um PR revisto, com a CI verde, e a página de evidências mostra os critérios, os diagramas de sequência, os testes e as provas da DoD. A tabela cresce à medida que os itens do [Sprint Backlog](backlog.md) entram na `main`.

### Itens feitos

| ID | Resumo | SP | Prioridade | Responsável | PR (merge) | Evidências | DoD |
|---|---|---|---|---|---|---|---|
| T-03 | Testes de resiliência e degradação | 2 | Should | Pedro Soares | [#210](https://github.com/LMNSdev/LABDSOF_DOMUSCAST/pull/210) (31/12) | [resiliencia.md](resiliencia.md) | Cumprida |
| T-04 | Testes de carga e SLI | 2 | Should | Pedro Soares | [#197](https://github.com/LMNSdev/LABDSOF_DOMUSCAST/pull/197) (24/12) | [carga.md](carga.md) | Cumprida |
| T-05 | Dashboard operacional | 2 | Should | Pedro Soares | [#190](https://github.com/LMNSdev/LABDSOF_DOMUSCAST/pull/190) (24/12) | [dashboard.md](dashboard.md) | Cumprida |
| US-16 | Indicador de progresso do prédio | 1 | Could | Pedro Soares | [#211](https://github.com/LMNSdev/LABDSOF_DOMUSCAST/pull/211) (01/01) | [us-16.md](us/us-16.md) | Cumprida |

### T-01 — Conjunto de avaliação da IA

Os [dez guiões e moldes de referência](avaliacao-ia/README.md) estão preparados. A gravação pela equipa, as transcrições manuais e a revisão cruzada ficam por realizar; o estado verificável consta do próprio conjunto.

## Create Sprint D backlog
