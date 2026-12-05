# Use of AI - Sprint B

Como a equipa usou IA no Sprint B: ferramentas, skills e prompts, criação e revisão de conteúdo, e como contestámos os resultados. O documento segue a estrutura do [Use of AI do Sprint A](../sprintA/use-of-ai.md).

Este documento trata da IA usada como ferramenta **no processo de trabalho** da equipa. A IA que faz parte do **produto** (transcrição de atas com a OpenAI, US-10) está descrita em [us-10.md](us/us-10.md).

## Resumo

- A IA foi uma **ferramenta auxiliar** no desenvolvimento das user stories. Foi usada para escrever e auxiliar na escrita de código e desenhar interfaces, **sempre guiada pela pessoa responsável pela US e sempre com a revisão dessa pessoa**.
- Os **testes ad hoc** (experimentar a app no emulador, percorrer os ecrãs do wireframe, confirmar os casos de sucesso e de falha) são da **responsabilidade do desenvolvedor** da US.
- Continuámos a usar IA para **rever texto**, **pesquisar informação** e **rever código**, como no Sprint A.
- As ferramentas usadas foram **assistentes de IA integrados no editor**: o GitHub Copilot no VS Code, como no Sprint A, e o Claude Code.
- Quer o commit final tenha sido feito pela IA ou pelo desenvolvedor, **o PR foi sempre revisto e aceite por um membro real da equipa**, ainda que com apoio de IA na revisão. Só entra na `main` o que passa nesse PR, com a CI verde, como manda a [Definition of Done](../sprintA/sprintA.md#definition-of-done-dod).

## Ferramentas, skills e prompts

### As ferramentas

| Ferramenta | Para que a usámos |
|---|---|
| GitHub Copilot (VS Code) | Código da API e da app durante a implementação das US, e scripts de configuração (por exemplo, correr o Flutter com a versão da CI em Docker) |
| Claude Code | Código e interfaces das US, documentação das decisões da equipa (sprint e backlog) e preparação da apresentação da review |

Em todos os casos, a pessoa responsável:

- diz o que é para fazer e dá o contexto da US (linha do Sprint Backlog, critérios de aceitação, refinamento e wireframe);
- revê o que a IA produz e decide o que fica;
- faz as suas próprias alterações, se necessário, a IA revê essas alterações e sugere melhorias;
- faz os testes ad hoc e confirma que os testes automáticos passam.

### Prompts

Como no Sprint A, fizemos pedidos em linguagem natural e fomos corrigindo o resultado com novos pedidos.
Continuámos a usar os padrões do Sprint A ("Garante que...", "Revê se...", "Porque fizeste...?", "Isto já não está feito algures?"). No desenvolvimento das US, juntou-se um: **dar o contexto da US** (linha do Sprint Backlog, critérios, refinamento e wireframe) antes de pedir código, para que o resultado respeite o que foi aprovado.

## Criação de conteúdo

- **Desenvolvimento das user stories:** a IA foi usada para ajudar e escrever código da API e da app, testes automáticos e interfaces, guiada pelo responsável de cada US e com a sua revisão. As decisões de implementação estão registadas na página de evidências de cada US (pasta [us](us/)).
- **Scripts de apoio:** scripts de configuração, por exemplo para correr o Flutter com a mesma versão da CI em Docker.
- **Documentação do sprint:** as decisões foram tomadas em equipa e só depois passadas como indicações aos agentes, para as documentarem: registos de refinamento, secção "Develop user stories" do [sprintB.md](sprintB.md) e ordenação dos backlogs. Os factos (datas, PRs, estados, aprovações) vêm do histórico do git e dos documentos existentes, e o texto foi revisto antes de entrar no repositório.
- **Apresentação da review:** preparação dos slides a partir das indicações da equipa, que decidiu o conteúdo, escolheu as US apresentadas e também editou o ficheiro diretamente.

## Revisão de conteúdo

- **Revisão pelo responsável:** o que a IA produz é revisto por quem a guiou, antes de seguir para o PR.
- **Testes ad hoc:** o desenvolvedor experimenta a US na app, no emulador, ligada à API, e percorre os ecrãs do wireframe nos casos de sucesso e de falha.
- **Testes automáticos e CI:** o código passa pelos testes (pytest e testes de widget), pelo `ruff` e pelo `flutter analyze`, e pela CI do PR (Semgrep, OSV, Gitleaks).
- **Revisão no PR:** cada PR foi revisto e aceite por um membro real da equipa, ainda que com apoio de IA na revisão.
- **Comparação com o wireframe:** os ecrãs foram comparados com o wireframe aprovado; as diferenças foram corrigidas ou aprovadas pela equipa e registadas no refinamento.

## Como contestámos os resultados da IA

Nenhum resultado da IA foi aceite sem a revisão de uma pessoa. Na revisão da US-15 apareceram problemas no código produzido com IA, e as correções ficaram escritas na skill como regras:

- **Fora da especificação:** um ecrã que o wireframe não tinha e uma alteração a um texto aprovado. Seguimos o wireframe e o refinamento.
- **Complexidade desnecessária:** construtores, relações e campos que nada usava. Ficou só o que tem uso.
- **Testes que não compilavam ou não podiam passar**, e testes dados como passados sem terem sido corridos. A regra passou a ser: se uma verificação não corre, isso fica escrito, e o resultado não é inventado.
- **Contrato inventado:** um cabeçalho `X-Codigo` para o código de erro, que não constava do contrato da US e foi rejeitado na revisão. Os códigos de erro seguem o refinamento.

Na documentação e na apresentação contestámos da mesma forma:

- **Critérios mais estritos:** uma US só conta como "feita" se estiver na `main`, como manda a DoD, e não apenas implementada num branch.
- **Enquadramento:** a retrospetiva é uma autorreflexão da equipa, sem antecipar o feedback dos docentes; o resultado do sprint é contado em itens, como no burndown do GitHub.
- **Exigir a fonte:** números, datas e PRs da documentação do sprint foram confirmados no histórico do git e nos documentos das US.

## Limites e riscos que reconhecemos

- A IA pode produzir código que parece correto mas não cumpre o refinamento ou nem compila. Por isso a revisão da pessoa, os testes ad hoc, a CI e a revisão do PR são obrigatórios.
- A IA tende a fazer mais do que foi pedido (ecrãs, campos, abstrações). O wireframe e o refinamento são a especificação.
- O uso de IA não muda a responsabilidade: o responsável de cada US responde pelo código, pelos testes e pelas evidências, e o revisor do PR pela revisão.
- Os dados usados nas capturas são de demonstração, e o áudio da equipa foi transcrito localmente.
