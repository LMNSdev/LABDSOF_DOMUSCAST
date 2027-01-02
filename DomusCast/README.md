# DomusCast

Aplicação de gestão de condomínio para prédios autogeridos.  
Stack: Flutter (Android) - FastAPI - PostgreSQL - Docker

---

## Pré-requisitos

| Ferramenta | Versão mínima | Para quê |
|---|---|---|
| [Docker Desktop](https://www.docker.com/products/docker-desktop/) | 24+ | Correr API + base de dados |
| [Flutter SDK](https://docs.flutter.dev/get-started/install/windows/mobile) | 3.47+ | Compilar e correr a app Android |
| [Android Studio](https://developer.android.com/studio) | Qualquer | Emulador Android (AVD) |
| Python 3.11+ | -- | Só para correr os testes da API localmente (opcional) |

> **Nota:** o Docker Desktop tem de estar a correr antes de qualquer comando `docker compose`.

---

## Setup inicial (fazer uma vez)



### 1 - Scaffolding Android (só quem ainda não o fez)

```powershell
cd DomusCast\mobile
flutter create . --platforms android --org com.condoapp
flutter pub get
```

> Este comando gera os ficheiros nativos Android (`android/`) sem sobrescrever o código Dart existente.

### 2 - Criar o emulador Android (Android Studio)

1. Abre o Android Studio
2. **More Actions -> Virtual Device Manager -> +**
3. Escolher um telemóvel 
4. Clica ▶ para iniciar o emulador

---

## Correr o projeto

### Backend (API + Worker + base de dados)

```powershell
cd DomusCast
docker compose up --build
```

Para processar atas com a OpenAI, cria `DomusCast/.env` com `OPENAI_API_KEY=<chave>` antes de arrancar. A chave só entra no Worker. Sem a chave, a API continua disponível e cada job de transcrição falha logo à primeira tentativa (`chave_ia_ausente`, uma falha definitiva): a ata fica em `falhou_transcricao` com o áudio guardado, e a app mostra o motivo.

Aguarda a mensagem `Uvicorn running on http://0.0.0.0:8000`.  
A base de dados é criada e as migrações correm automaticamente.

O compose arranca sete containers; `api`, `worker`, `worker-calendario` e `calendario` usam a mesma imagem:

| Container | Para quê |
|---|---|
| `postgres` | Base de dados (porta 5433 no PC) |
| `api` | API em http://localhost:8000; corre as migrações ao arrancar |
| `worker` | US-10: transcrição das atas por IA; healthcheck e `/metrics` na porta 8081 interna |
| `worker-calendario` | US-28: publica as reuniões no calendário externo (job `publicar_calendario`); healthcheck em `/health`, porta 8082 interna |
| `calendario` | Simulador do serviço de calendário externo ([8.6](../docs/sprintA/sprintA.md#86-integração-externa)), em http://localhost:8001 |
| `prometheus` | T-05: lê o `/metrics` da API e dos dois Workers de 15 em 15 s; alvos em http://localhost:9090/targets |
| `grafana` | T-05: dashboard "DomusCast: operação" em http://localhost:3000, sem login (ver [abaixo](#dashboard-operacional-t-05)) |

#### Calendário externo: provocar falhas (US-28)

O simulador começa no modo `ok`. Cada modo é uma das condições de falha de 8.6:

```powershell
# indisponivel (503), lento (responde depois de atraso_ms; o Worker desiste aos 10 s),
# incompleto (200 sem id), invalido (200 com datas mal formadas), limite (429 com Retry-After: 30), ok
Invoke-RestMethod -Method Post http://localhost:8001/_chaos -ContentType 'application/json' -Body '{"modo":"indisponivel"}'
Invoke-RestMethod http://localhost:8001/_chaos                                   # modo atual
Invoke-RestMethod http://localhost:8001/calendars/condominio<id>/events          # eventos publicados
docker logs domuscast-worker-calendario-1                                        # tentativas e falhas (JSON)
```

Cada falha conta como uma tentativa. O Worker volta a tentar ao fim de 1, 2, 4 e 8 minutos (com `429`, espera pelo menos o `Retry-After`); à 5.ª falha, se o serviço está em baixo ou atrasado, a reunião fica `alternativo` e, enquanto não acontecer, volta a ser tentada de hora a hora (US-31). Se o serviço respondeu mas não a publicou, fica `degradado`, sem o aviso geral na app: com `incompleto` ou `invalido` também volta a ser tentada de hora a hora; com um pedido recusado (`400` ou `422`) não. Um `401`, `403` ou `404` conta como serviço em baixo. Assim que uma publicação resulta, as outras por publicar são tentadas logo, exceto as que receberam `429` ou um pedido recusado. Para uma demonstração em segundos, arranca com `$env:WORKER_BACKOFF_UNIDADE_S = "1"; docker compose up --build`. Na VM, o simulador não tem porta publicada: `docker compose -f docker-compose.prod.yml exec calendario python -c "import httpx; print(httpx.post('http://localhost:8001/_chaos', json={'modo': 'indisponivel'}).json())"`.

#### IA: provocar falhas (US-31)

O simulador também imita os pedidos à OpenAI em `/ia`, com o mesmo `/_chaos`. Para demonstrar a IA em baixo sem usar a OpenAI, com as esperas em segundos:

```powershell
$env:OPENAI_BASE_URL = "http://calendario:8001/ia"; $env:OPENAI_API_KEY = "demo"; $env:WORKER_BACKOFF_UNIDADE_S = "1"
docker compose up --build
Invoke-RestMethod -Method Post http://localhost:8001/_chaos -ContentType 'application/json' -Body '{"modo":"indisponivel"}'
docker logs domuscast-worker-1     # tentativa_falhou e transcricao_falhou, com "componente": "ia"
```

No modo `ok`, o simulador devolve sempre a mesma transcrição e o mesmo rascunho, identificados como simulados. Com a unidade a 1 segundo, a nova tentativa de hora a hora do calendário passa a 60 segundos. Para voltar à OpenAI, remove as três variáveis e volta a arrancar.

#### Dashboard operacional (T-05)

Com a stack a correr, o dashboard abre em http://localhost:3000, sem login e só para ver: SLIs de `POST /reportes` (disponibilidade e p95), pedidos por código, jobs, falhas de integração e CPU e memória de cada processo. A configuração (`prometheus.yml`, fonte de dados e `domuscast.json`) está em `deploy/observabilidade/` e é a mesma da VM; uma alteração ao dashboard faz-se no JSON, porque as alterações feitas na interface não ficam guardadas. Na VM, o Grafana só ouve em `127.0.0.1:3000` e abre-se por túnel SSH, com password ([docs/sprintC/dashboard.md](../docs/sprintC/dashboard.md#como-abrir)).

| Endpoint | Descrição |
|---|---|
| `GET  /health` | Estado da API e da base de dados |
| `POST /reportes` | Criar reporte com `mostrar_nome` (falso por omissão); requer credencial de residente |
| `GET  /reportes` | Listar reportes conforme o papel; residentes nunca recebem fração e só recebem nome se `mostrar_nome=true`; `meu` indica os reportes do próprio |
| `POST /condominios` | Criar condomínio e frações (devolve a credencial do administrador) |
| `GET  /condominios/{id}/fracoes` | Listar frações (administrador) |
| `POST /fracoes/{id}/qr` | Gerar QR code de uma fração (administrador) |
| `GET  /fracoes/{id}/qr` | Listar os QR codes ativos de uma fração, sem o token (administrador) |
| `POST /fracoes/{id}/qr/revogar` | Revogar todos os QR codes ativos de uma fração (administrador) |
| `POST /qr/{id}/revogar` | Revogar um QR code (administrador) |
| `POST /identidades` | Residente entra com o token do QR code e o nome (devolve a credencial do dispositivo) |
| `GET  /fracoes/{id}/identidades` | Listar os residentes ativos de uma fração (administrador) |
| `DELETE /identidades/{id}` | Remover a identidade de um residente (administrador) |
| `GET  /condominios/{id}/administradores` | Listar os administradores do condomínio (administrador, US-19) |
| `POST /condominios/{id}/convites-admin` | Gerar um código de convite para outro administrador (US-19) |
| `POST /administradores` | Entrar como administrador com o código de convite (US-19) |
| `DELETE /administradores/{id}` | Remover um administrador, também o próprio, exceto o último (US-30) |
| `POST /reunioes/{id}/ata/audio` | Enviar áudio para transcrição assíncrona (administrador; MP3, M4A ou WAV até 200 MB) |
| `POST /reunioes/{id}/ata/repetir` | Repetir uma transcrição falhada com o áudio já guardado, sem novo upload |
| `GET /reunioes/{id}/ata` | Consultar a ata: o administrador vê o estado, a transcrição e o rascunho; o residente só recebe a ata aprovada (US-24) |
| `PUT /reunioes/{id}/ata` | Guardar o rascunho sem o publicar (administrador, US-24); sem ata, ou com a transcrição falhada, cria ou converte a ata em manual (US-25), também entre tentativas da IA depois da primeira falha (US-31) |
| `POST /reunioes/{id}/ata/aprovar` | Publicar o rascunho guardado e registar quem aprovou (administrador, US-24 e US-25) |
| `GET /reunioes/{id}/ata/audio` | Consultar o áudio original antes da aprovação (administrador) |
| `GET  /docs` | Documentação interativa (Swagger UI) |
| `GET  /metrics` | Métricas Prometheus da API (o worker do calendário tem as suas em `:8082/metrics`, só dentro do Compose) |

### App Flutter

Com o emulador aberto e o backend a correr:

```powershell
cd DomusCast\mobile
flutter run
```

> A app aponta para `http://10.0.2.2:8000` (endereço especial do emulador que aponta para `localhost` do PC).

Também podes correr a app pelo Android Studio: abre a pasta `DomusCast\mobile`, seleciona o emulador na barra de dispositivos e clica em **Run** (▶). A primeira configuração precisa de confirmar o Flutter SDK em **Settings > Languages & Frameworks > Flutter**.

---

## Testar no emulador

### 1. Arrancar tudo

1. Backend: `cd DomusCast; docker compose up --build` (deixa esta janela aberta).
2. Emulador: Android Studio > **Device Manager** > ▶ no telemóvel criado no setup.
3. App: noutra janela, `cd DomusCast\mobile; flutter run`.

### 2. Criar dados de teste (Swagger)

Abre http://localhost:8000/docs no browser. Em cada pedido: **Try it out**, preencher, **Execute**.

1. `POST /condominios`: cria o condomínio. Copia o `credencial_admin` da resposta.
2. Botão **Authorize** (no topo): cola a credencial e confirma. A partir daqui, os pedidos vão como administrador.
3. `POST /fracoes/{fracao_id}/qr`: usa um `id` das frações da resposta do passo 1. Devolve o `token` e o `link` do QR code.
4. `POST /identidades` com `{"token": "...", "nome": "..."}`: cria um residente nessa fração. A `credencial` da resposta serve para testar pedidos como residente (no **Authorize**).

Limite: 5 condomínios novos por hora no mesmo PC. Para mais QR codes, repete só o passo 3.

### 3. Comandos úteis

Corre no PowerShell, com o emulador ligado.

**O que é o `adb`:** Android Debug Bridge (`adb`) é o comando que liga o terminal ao emulador. Permite abrir links, limpar a sessão da app, simular internet em baixo e tirar screenshots. A pasta do SDK já está no Android Studio:
`%LOCALAPPDATA%\Android\Sdk\platform-tools\adb.exe`.

O comando é longo no PowerShell; define uma variável uma vez em cada terminal:

```powershell
$adb = "$env:LOCALAPPDATA\Android\Sdk\platform-tools\adb.exe"
& $adb devices
```

`& $adb devices` deve mostrar `emulator-5554 device`. A variável `$adb` só vale nessa janela do PowerShell.

| Para quê | Comando |
|---|---|
| Abrir um link da app (ex.: o `link` do QR code) | `& $adb shell am start -a android.intent.action.VIEW -d "domuscast://entrar?t=<token>"` |
| Voltar ao primeiro acesso (apaga as sessões da app) | `& $adb shell pm clear com.condoapp.condoapp` |
| Simular "sem internet" (para voltar, `disable`) | `& $adb shell cmd connectivity airplane-mode enable` |
| Tirar uma screenshot para as evidências | `& $adb shell screencap -p /sdcard/ecra.png` e depois `& $adb pull /sdcard/ecra.png <ficheiro>.png` |
| Ver a base de dados | `docker exec -it domuscast-postgres-1 psql -U condoapp -d condoapp` |

As screenshots vão para `docs/sprintB/screenshots/us-nn/`, com os nomes `01-<ecra>.png`, `02-<ecra>.png` pela ordem do wireframe. Não uses `adb exec-out screencap ... > ficheiro`, porque no PowerShell a imagem fica corrompida.

### 4. Câmara e leitor de ecrã

- **Ler um QR code real:** a câmara do emulador mostra uma sala virtual. Para usar a webcam do PC, arranca o emulador por comando: `emulator -list-avds` mostra o nome, e depois `emulator -avd <nome> -camera-back webcam0` (os dois estão em `%LOCALAPPDATA%\Android\Sdk\emulator`). Mostra o QR code à webcam, inteiro e a 20 a 30 cm (por exemplo, uma fotografia no telemóvel).
- **TalkBack** (leitor de ecrã do Android, já vem no emulador):
  1. Para ouvi-lo em português, muda primeiro a língua do emulador:
     `& $adb shell am start -a android.settings.LOCALE_SETTINGS`
     Em **Settings > System > Languages**, escolhe **Add a language > Português (Portugal)** e arrasta-o para o topo.
  2. Ligar pelo comando:
     `& $adb shell settings put secure enabled_accessibility_services com.google.android.marvin.talkback/com.google.android.marvin.talkback.TalkBackService`
     Ou: em Settings > Accessibility > TalkBack, ativa o interruptor.
  3. Desligar:
     `& $adb shell settings delete secure enabled_accessibility_services`
     Ou: em Settings > Accessibility > TalkBack, desliga o interruptor.
  4. Com o TalkBack ligado, usa o rato na janela do emulador: arrastar para a direita passa ao elemento seguinte e duplo clique ativa. No Android Studio, o terminal não precisa de ser usado.

---
## Testes

### API (sem Docker, usa SQLite)

```powershell
cd DomusCast\api
pip install -r requirements-dev.txt
pytest tests/ -v
# com cobertura (como na CI): pytest tests/ --cov=app --cov-report=term
```

### End-to-end (T-06, com a stack em Docker)

Testes da jornada principal contra os containers a correr, só por HTTP: criar o condomínio, gerar o QR code, entrar com o nome, reportar, acompanhar e resolver; agendar uma reunião e vê-la publicada no simulador; e a condição de falha do calendário (`indisponivel` até `alternativo`, e a recuperação quando o serviço volta); que o `/metrics` da API conta os pedidos (T-07); que o Prometheus lê a API e os dois Workers e o Grafana traz o dashboard (T-05); e a resiliência (T-03): IA em baixo com a ata manual, Worker parado, base de dados em baixo e reunião `alternativo` no feed iCal. Ficam em `api/tests_e2e/` e são ignorados sem `E2E_API_URL` (os do T-05 sem `E2E_PROMETHEUS_URL`), por isso `pytest tests/` não os corre.

```powershell
cd DomusCast
$env:WORKER_BACKOFF_UNIDADE_S = "1"   # novas tentativas em segundos e não em minutos
$env:OPENAI_BASE_URL = "http://calendario:8001/ia"; $env:OPENAI_API_KEY = "demo"   # T-03: IA no simulador
docker compose up --build -d
cd api
$env:E2E_API_URL = "http://localhost:8000"
$env:E2E_CALENDARIO_URL = "http://localhost:8001"
$env:E2E_PROMETHEUS_URL = "http://localhost:9090"
$env:E2E_GRAFANA_URL = "http://localhost:3000"
$env:E2E_COMPOSE = "docker"   # T-03: parar e arrancar containers (docker ou podman)
pytest tests_e2e/ -v
```

Os testes do T-03 que param containers (Worker, base de dados) ou mudam a data de uma reunião usam `docker compose` ou `podman compose`, conforme `E2E_COMPOSE`, e são ignorados sem ele. Com Podman: `$env:E2E_COMPOSE = "podman"`.

Cada execução cria um condomínio novo; `POST /condominios` aceita 5 por hora por IP, por isso, ao repetir muitas vezes, reinicia a API (`docker compose restart api`).

### Carga (T-04, com a stack em Docker)

Teste de carga de `POST /reportes` e `GET /reportes` com o k6, num contentor na rede interna do Compose: 90% de leituras e 10% de escritas, em escalões de 1 minuto a 10, 25, 50, 100 e 200 pedidos por segundo. O `docker-compose.carga.yml` limita a API e o PostgreSQL a 1 vCPU cada (os 2 vCPU da VM) e acrescenta o k6, que só corre com `--profile carga run`. No fim, o k6 mede quanto tempo a API demora a voltar a responder ao `/health` (#196). O resumo por escalão sai no terminal e em `docs/sprintC/carga/resumo.json`; os resultados e a decisão sobre a VM estão em [docs/sprintC/carga.md](../docs/sprintC/carga.md).

```powershell
cd DomusCast
docker compose -f docker-compose.yml -f docker-compose.carga.yml up --build -d --force-recreate
docker compose --profile carga -f docker-compose.yml -f docker-compose.carga.yml run --rm k6
```

Com Podman, os mesmos comandos com `podman compose`. O `--force-recreate` aplica os limites de CPU a contentores que já existiam; o `--profile carga` é preciso no `podman-compose`, que não corre um serviço com perfil sem ele.

Outros escalões com `$env:ESCALOES = "50,100,150"` antes do `run`. Um escalão que não cumpre o p95 < 1 s ou os 99% de disponibilidade faz o k6 terminar com o código 99: é o limite que o teste procura. Cada execução cria dois condomínios (`POST /condominios` aceita 5 por hora por IP; o `up --build` reinicia a API e o limite).

### Flutter

```powershell
cd DomusCast\mobile
flutter test
flutter analyze
```

---

## CI/CD

Seis workflows em `.github/workflows/`, numerados pela ordem em que entram em jogo. No separador *Actions* aparecem por esta ordem:

| Workflow | Ficheiro | Quando corre | O que faz |
|---|---|---|---|
| **1. Testes e segurança (cada push)** | `ci.yml` | Cada push e cada PR | Testes e análise da API e da app, segurança (código, dependências e segredos) e testes dos scripts da pipeline |
| **2. PR: convenções do repositório** | `pr-regras.yml` | PR para a `main` | Nome do branch, título do PR e mensagens dos commits |
| **3. PR: pronto para produção** | `pr-producao.yml` | PR para a `main` | O que só falharia depois do merge: PostgreSQL, a stack em Docker com os testes end-to-end, a imagem, o compose de produção e o APK |
| **4. Main: versão, imagem, APK e deploy** | `release.yml` | Depois do 1, na `main` | Tag e GitHub Release, imagem no GHCR, APK e deploy na VM |
| **5. Deploy na VM (manual ou rollback)** | `deploy.yml` | Chamado pelo 4, ou à mão | Implanta uma versão na VM; à mão serve para rollback |
| **6. VM: ligar e desligar** | `vm.yml` | À mão e todas as noites | Liga ou desliga a VM de produção |

Jobs do workflow 1:

| Job | O que faz |
|---|---|
| `API: lint, dependências e testes` | `ruff check` (lint e regras de segurança, ver `api/ruff.toml`), `pip-audit` (vulnerabilidades nas dependências) e `pytest tests/` com cobertura |
| `App: análise e testes` | `flutter analyze` e `flutter test` |
| `Segurança: análise do código (Semgrep)` | `semgrep` (regras `p/python` e `p/dockerfile`) |
| `Segurança: dependências da app (OSV)` | `osv-scanner` sobre o `pubspec.lock` |
| `Segurança: segredos no histórico (gitleaks)` | `gitleaks` (credenciais nos commits) |
| `Pipeline: testes dos scripts` | `.github/scripts/tests.sh` (versão, deploy, regras dos PRs e resumo dos testes) |

**Relatórios dos testes (T-08):** cada run mostra no separador **Summary** um resumo por conjunto de testes (total, passados, falhados, ignorados, duração e, na API, a cobertura de linhas), e guarda os relatórios como artefactos (`api-testes`, `api-testes-postgres`, `api-testes-e2e`, `mobile-testes`), para descarregar no fundo da página do run. São publicados também quando os testes falham, com a lista do que falhou. O resumo é feito por `.github/scripts/resumo-testes.py`, testado em `tests.sh`.

A pipeline usa permissões mínimas (`contents: read`), actions fixadas ao SHA do commit e o Dependabot (`.github/dependabot.yml`) propõe atualizações semanais. A imagem da API corre como utilizador não-root, sem o `pip` (só é preciso no build), e o PostgreSQL só escuta em `127.0.0.1`.

### Verificações nos PRs para a `main`

Cada merge na `main` cria uma versão e faz o deploy, por isso os PRs para a `main` passam ainda pelos workflows 2 e 3. Devem estar marcados como obrigatórios nas regras de proteção da `main` (Settings > Branches). Essa lista guarda o **nome do job** (coluna do meio), por isso mudar um nome obriga a atualizá-la.

| Workflow | Job | O que faz |
|---|---|---|
| 2 | `Convenções: branch, título e commits` | Branch `feature/`, `feat/`, `bugfix/`, `fix/`, `docs/`, `chore/`, `ci/` ou `release/`; título do PR e commits no formato `[#<issue>] - <descrição>` ou `<Área>: <descrição>` (GitHub, Docker, Deploy, CI, Docs, Mobile, API). Regras em `.github/scripts/pr-rules.sh`, testadas em `tests.sh` e usadas também pelo hook `.githooks/commit-msg`. Não corre nos PRs do Dependabot |
| 3 | `API: migrações e testes em PostgreSQL` | Migrações em PostgreSQL (`upgrade`, `downgrade` e `upgrade`) e `pytest` contra PostgreSQL (`TEST_DATABASE_URL`) |
| | `Docker: arranque, testes end-to-end e Trivy` | `docker compose up --build` (com `WORKER_BACKOFF_UNIDADE_S=1`), `/health` com a base de dados ligada, testes end-to-end (`pytest tests_e2e/`, também do Prometheus e do Grafana e da resiliência do T-03, que param o Worker e a base de dados, com o relatório no Summary e no artefacto `api-testes-e2e`, e os logs dos containers se falharem) e Trivy na imagem da API (falha em HIGH ou CRITICAL com correção) |
| | `Produção: compose e Caddyfile válidos` | `docker compose config` do `deploy/docker-compose.prod.yml`, `caddy validate` do `Caddyfile` e `promtool check config` do `deploy/observabilidade/prometheus.yml`, com as versões do Caddy e do Prometheus da VM |
| | `App: build do APK` | `flutter build apk --release`, o mesmo comando do release |

Num PR que só muda `docs/` (ex.: a daily), o job `Triagem: o PR só muda docs/?` usa `.github/scripts/docs-only.sh` e os outros jobs do workflow 3 são ignorados, porque esse merge não cria versão nem deploy. Um job ignorado conta como aprovado nas verificações obrigatórias.

Para correr os testes da API contra PostgreSQL localmente (com a base de dados `ci_testes` criada):

```powershell
$env:TEST_DATABASE_URL = "postgresql://condoapp:condoapp@localhost:5433/ci_testes"
pytest tests/ -v
```

---

## Estrutura do projeto

```
DomusCast/
  api/
    app/
      main.py           ← FastAPI + /health
      models.py         ← Reporte (SQLAlchemy ORM)
      schemas.py        ← ReporteCreate / ReporteOut (Pydantic)
      routers/
        reportes.py     ← POST e GET /reportes
    alembic/            ← Migrações de base de dados
    tests/              ← 4 testes automatizados
    tests_e2e/          ← Testes end-to-end contra a stack em Docker (T-06)
    Dockerfile
    .dockerignore        ← Exclui .env, testes e ficheiros de desenvolvimento da imagem
    requirements.txt    ← Dependências de produção (imagem Docker)
    requirements-dev.txt ← + pytest, ruff, pip-audit (testes, lint e segurança)
    ruff.toml            ← Regras de lint e segurança (bandit)
  mobile/
    lib/
      main.dart                    ← Entrada da app
      theme.dart                   ← Tema centralizado (azul #0F3478)
      screens/
        landing_screen.dart        ← Ecrã inicial com animação
        reportes_list_screen.dart  ← Lista de reportes
        novo_reporte_screen.dart   ← Formulário de criação
      services/
        api_service.dart           ← Chamadas HTTP à API
      local/
        queue_db.dart              ← Fila offline (SQLite)
    test/
      widget_test.dart             ← Smoke test
    assets/icon/icon.png           ← Ícone da app
  landing/
    index.html                     ← Landing page web
  docker-compose.yml
docs/                              ← Documentação do projeto (Sprint A, backlog, etc.)
```

---

## Funcionalidades implementadas

### App móvel

| Funcionalidade | Detalhe |
|---|---|
| **Landing screen** | Ecrã inicial com gradiente azul, animação fade+slide, 3 features e botão "Entrar" |
| **Lista de reportes** | Cards com badge de estado colorido (Aberto / Em curso / Resolvido), data de criação e pull-to-refresh |
| **Criar reporte** | Formulário com validação, contador de caracteres e aviso de privacidade |
| **Modo offline** | Sem internet, o reporte é guardado localmente (SQLite) e enviado automaticamente quando a ligação voltar |
| **Idempotência** | Cada reporte tem uma chave aleatória única, reenvios não criam duplicados |
| **Estado de erro** | Ecrã de "Sem ligação" com botão de retry |
| **Estado vazio** | Mensagem de empty state quando não há reportes |

### API

| Funcionalidade | Detalhe |
|---|---|
| `POST /reportes` | US-02/US-09: cria reporte; campo `mostrar_nome` controla a visibilidade do nome; idempotente via `idempotency_key`; campos de contacto são recusados |
| `GET /reportes` | US-09: lista os reportes do condomínio conforme o papel; residente não recebe fração, recebe o nome só se o autor o mostrar e `meu` nos seus reportes; requer credencial (401) |
| `POST /condominios` | US-01: cria condomínio, frações (A, B, C…) e primeiro administrador; 1 a 200 frações, 5 criações por hora por IP (429) |
| `GET /condominios/{id}/fracoes` | US-01: frações e nº de residentes; requer `Authorization: Bearer <credencial>` do administrador; 401 sem credencial, 403 residente ou condomínio de outro administrador |
| `POST /fracoes/{id}/qr` | US-01: gera um token novo (só o hash fica guardado) e devolve-o uma vez com o link `domuscast://entrar?t=`; os anteriores continuam válidos; 401 sem credencial, 403 residente, 404 fração inexistente ou de outro condomínio |
| `GET /fracoes/{id}/qr` | US-20: QR codes ativos com `{id, criado_em, n_residentes}` (residentes que entraram com cada um e ainda têm acesso); 401 sem credencial, 403 residente, 404 fração inexistente ou de outro condomínio |
| `POST /fracoes/{id}/qr/revogar` | US-20: revoga todos os QR codes ativos da fração e devolve `{revogados}` (0 se não havia); as identidades já criadas não são afetadas |
| `POST /qr/{id}/revogar` | US-20: revoga um QR code e devolve `{revogados: 1}`; 404 se já foi revogado, não existe ou é de outro condomínio. Os dois `revogar` guardam o administrador em `qr_token.revogado_por` (migração `0006`) |
| `POST /identidades` | US-15: `{token, nome}` cria a identidade do residente e devolve `{id, nome, fracao, credencial, condominio_id}`; nome único por fração (ignora maiúsculas, acentos e espaços), máximo de 10 por fração, 30 tentativas por hora por QR code; erros 404 e 409 no formato `{codigo, mensagem, request_id}` |
| `GET /fracoes/{id}/identidades` | US-23/US-33: residentes ativos `{id, nome, criado_em, papel}`; 401 sem credencial, 403 residente, 404 fração inexistente ou de outro condomínio |
| `DELETE /identidades/{id}` | US-23: apaga o nome, preenche `removida_em` e `removida_por` (migração `0007`) e devolve 204; a credencial removida recebe 401 e os reportes ficam como "Residente removido" (o administrador recebe `autor_removido` e a fração); 404 se já foi removida ou é de outro condomínio |
| `GET /condominios/{id}/administradores` | US-19: administradores ativos `{id, nome, criado_em, eu}`; `eu` marca quem fez o pedido; 401 sem credencial, 403 residente, 404 outro condomínio |
| `POST /condominios/{id}/convites-admin` | US-19: gera um código de convite de 8 caracteres (sem 0/O nem 1/I/L), válido 48 h e de uso único; devolve `{codigo, expira_em}` uma só vez (só o hash fica em `convite_admin`); 401, 403 residente, 404 outro condomínio, 409 `limite_administradores` com 5 administradores |
| `POST /administradores` | US-19: `{codigo, nome}` cria o administrador do condomínio do convite e devolve `{id, nome, condominio_id, condominio_nome, credencial}`; 404 `convite_invalido` igual para código errado, expirado ou usado; 409 `limite_administradores`; 422; 429 à 21.ª tentativa falhada por hora por IP. O convite é gasto num `UPDATE` condicional |
| `DELETE /administradores/{id}` | US-30: remove um administrador do mesmo condomínio, também o próprio; preenche `removido_em` e `removido_por` (migração `0013`) e devolve 204; a credencial removida recebe 401 em qualquer pedido; 401, 403 residente, 404 já removido ou de outro condomínio, 409 `ultimo_administrador` (bloqueia a linha do condomínio antes de contar), 503 |
| `PUT /identidades/{id}/papel` | US-33: administrador atribui ou retira comissão com `{papel: "comissao"\|"residente"}`; devolve `{id, nome, papel}`; 401 sem credencial, 403 residente, 404 identidade removida ou de outro condomínio, 422 papel inválido |
| `GET /identidades/me` | US-33: residente autenticado obtém `{id, nome, fracao, papel}`; 401 sem credencial válida |
| `GET /condominios/{id}/calendario` | US-29: `{url}`, o link do feed iCal com o token, para o administrador e os residentes do condomínio; 401 sem credencial, 404 outro condomínio |
| `POST /condominios/{id}/calendario/regenerar` | US-29: incrementa `condominio.calendario_token_versao` (migração `0010`) e devolve o novo `{url}`; o link anterior passa a 404; 403 residente, 404 outro condomínio |
| `GET /condominios/{id}/calendario.ics?token=` | US-29: feed iCal (RFC 5545) com as reuniões dos últimos 12 meses e as futuras, sem Bearer; 404 igual para token em falta, inválido ou antigo; 429 só para tokens inválidos (20 por hora por IP). O token é `HMAC-SHA256(SEGREDO_CALENDARIO, "{id}:{versao}")` e nunca aparece nos logs (a linha de cada pedido só tem o modelo da rota, T-07). Sem `SEGREDO_CALENDARIO` (mínimo 32 caracteres) as três rotas dão 503; o `docker-compose.yml` traz um valor só para desenvolvimento |
| `GET /health` | Verifica ligação à BD; devolve `{"status":"ok","db":"ok"}` ou 503 em modo degradado |
| `GET /metrics` | T-07: métricas Prometheus (`pedidos_total{metodo, rota, codigo}`, `pedido_duracao_segundos{metodo, rota}`, `erros_total`). Os workers têm o seu na porta do `/health`, com as mesmas métricas e o tipo de job em `tipo`: o do calendário em `:8082/metrics` (`jobs_pendentes`, `jobs_falhados_total`, `job_duracao_segundos`, `integracao_falhas_total{provider, motivo}`) e o da transcrição em `:8081/metrics` (`jobs_pendentes`, `jobs_falhados_total`, `job_duracao_segundos`, `job_pendente_mais_antigo_segundos`). Só na rede interna: o Caddy responde 404 a `/metrics` |
| Logs | T-07: uma linha JSON por pedido em stdout (`timestamp`, `nivel`, `componente`, `request_id`, `metodo`, `rota` com o modelo e não o caminho, `status`, `duracao_ms`, `identidade_id` ou `administrador_id`), sem nomes, tokens nem query string; exceções não tratadas com stack trace. O `X-Request-ID` da app é reutilizado se for válido. Ver com `docker compose logs -f api` |
| Worker do calendário (`python -m app.worker.calendario`) | US-28: consome o job `publicar_calendario` criado por `POST /reunioes` e publica a reunião no simulador com o id `domuscast<reuniao_id>` (repetir não duplica o evento: `409` conta como já publicado); timeout de 10 s, 5 tentativas com esperas de 1, 2, 4 e 8 min, `Retry-After` respeitado; `estado_sync` passa a `sincronizada` ou, à 5.ª falha, a `alternativo` (serviço em baixo) ou `degradado` (o serviço respondeu mas não a publicou) |
| `GET /reunioes?desde=` | US-28: devolve as reuniões criadas ou alteradas desde essa data (`reuniao.atualizado_em`, migração `0008`), para a app ver a mudança de `estado_sync` |
| Migrações Alembic | `0001_initial` - cria tabela `reporte` + enum `estado_reporte` no PostgreSQL |
| Swagger UI | Documentação interativa automática em `/docs` |

---

## Transcrição de atas por IA (US-10)

A IA faz uma só coisa: transformar a gravação de uma assembleia num **rascunho de ata** que o administrador revê e aprova. São dois passos de IA diferentes, porque resolvem problemas diferentes, ambos feitos pelo Worker com a **API da OpenAI** (uma só chave):

| Passo | Modelo | O que faz |
|---|---|---|
| 1. Transcrever o áudio | `gpt-transcribe` | Converte a fala em texto corrido, palavra a palavra: longo, com hesitações e conversas laterais. Ainda não é uma ata |
| 2. Redigir o rascunho | `gpt-4o-mini` | Lê esse texto e escreve uma ata curta e formal: presentes, decisões e tarefas |

- Custo estimado: cerca de US$ 0,27 por ata de 1 hora de áudio (preços consultados a 2026-10-23; detalhe em [docs/sprintA/sprintA.md, secção 7.4](../docs/sprintA/sprintA.md#74-abordagem-de-avaliação)).
- O áudio da assembleia é enviado à OpenAI; por isso usamos gravações sintéticas nos testes e avisamos os presentes antes de gravar.
- A IA não publica nem decide nada: o rascunho fica "gerado por IA, pendente de revisão" até o administrador o aprovar. Sem IA, o administrador escreve a ata à mão.
- Na app, o administrador abre **Reuniões**, ativa **Mostrar reuniões passadas**, escolhe a assembleia e envia o áudio. O ecrã mostra o estado e atualiza-o periodicamente; uma falha permite repetir a partir do áudio guardado, sem selecionar o ficheiro outra vez nem criar outra ata ou job.
- A aprovação e publicação pertencem à US-24; quando essa história marcar a ata como aprovada, o Worker elimina o original e os dados intermédios, mesmo após reinício. O fallback manual pertence à US-25. As escolhas de 200 MB e MP3/M4A/WAV ainda aguardam confirmação da equipa. Ver [implementação e validação da US-10](../docs/sprintB/us/us-10.md).
- Detalhe e justificação: [docs/sprintA/sprintA.md, secção 7](../docs/sprintA/sprintA.md#7-responsible-ai-opportunity-assessment).

---

## O que vem a seguir (Sprint B)

- Autenticação real por QR code por fração (US-01, US-15)
- Gestão de estado dos reportes pelo administrador (US-03, US-05, US-22)
- Rever e aprovar rascunhos e permitir atas manuais (US-24, US-25)
- Integração com calendário de assembleias (US-13, US-28, US-29)
- Workflow assíncrono com Worker + PostgreSQL queue (SKIP LOCKED)
- Testes de integração com PostgreSQL real na CI
