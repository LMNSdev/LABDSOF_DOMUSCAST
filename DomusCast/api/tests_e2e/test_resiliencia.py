"""T-03: resiliência e degradação, contra a stack a correr (docker compose).

As falhas de 5.4 e 8.6 que se provocam sem mexer no código: a IA em baixo (o simulador
no modo `indisponivel`), o Worker do calendário parado, a base de dados em baixo e o
calendário em baixo até `alternativo`, com a reunião no feed iCal (US-29). A falta de rede
na app (US-18) prova-se no emulador e nos testes da fila (`mobile/test/us18_*`).

Variáveis de ambiente, além das de `test_jornada.py`:
- `E2E_COMPOSE`: `docker` ou `podman`, o motor da stack, para parar e arrancar containers
  com `<motor> compose -f DomusCast/docker-compose.yml`. Sem ele, os testes que param
  containers são ignorados.

A stack arranca com `WORKER_BACKOFF_UNIDADE_S=1` e, para a IA usar o simulador,
`OPENAI_BASE_URL=http://calendario:8001/ia` e `OPENAI_API_KEY=demo` (README).
"""

import io
import os
import subprocess
import time
import wave
from datetime import datetime, timedelta, timezone
from pathlib import Path
from uuid import uuid4

import httpx
import pytest

API_URL = os.getenv("E2E_API_URL")
CALENDARIO_URL = os.getenv("E2E_CALENDARIO_URL")
# Só os dois motores conhecidos: o comando nunca leva texto vindo do ambiente.
_MOTOR = os.getenv("E2E_COMPOSE", "")
MOTOR = "docker" if _MOTOR == "docker" else "podman" if _MOTOR == "podman" else None
COMPOSE_YML = Path(__file__).resolve().parents[2] / "docker-compose.yml"

pytestmark = pytest.mark.skipif(
    not (API_URL and CALENDARIO_URL),
    reason="E2E_API_URL ou E2E_CALENDARIO_URL não definida: a stack não está a correr",
)
precisa_compose = pytest.mark.skipif(
    MOTOR is None, reason="E2E_COMPOSE não é docker nem podman: não há como parar containers"
)

ESPERA_MAXIMA_S = 60
# O id entra como variável do psql (-v), pelo stdin, e não no texto do SQL.
SQL_REUNIAO_PASSADA = "UPDATE reuniao SET data_hora = now() - interval '1 day' WHERE id = :reuniao;"
# Corta as ligações abertas à base de dados, como um reinício do PostgreSQL ou da rede.
SQL_CORTAR_LIGACOES = (
    "SELECT count(pg_terminate_backend(pid)) FROM pg_stat_activity"
    " WHERE datname = current_database() AND pid <> pg_backend_pid();"
)


def _auth(credencial: str) -> dict[str, str]:
    return {"Authorization": f"Bearer {credencial}"}


def _esperar(condicao, descricao: str, limite_s: float = ESPERA_MAXIMA_S):
    """Repete `condicao()` até devolver um valor verdadeiro ou passar o limite."""
    fim = time.monotonic() + limite_s
    while time.monotonic() < fim:
        valor = condicao()
        if valor:
            return valor
        time.sleep(1)
    pytest.fail(f"Passaram {limite_s} s sem {descricao}.")


def _compose(*argumentos: str, entrada: str | None = None) -> str:
    resultado = subprocess.run(  # noqa: S603 (motor fixo, docker ou podman, e argumentos do teste)
        [MOTOR, "compose", "-f", str(COMPOSE_YML), *argumentos],
        input=entrada, capture_output=True, text=True, timeout=180,
    )
    assert resultado.returncode == 0, resultado.stderr[-2000:]
    return resultado.stdout


@pytest.fixture(scope="module")
def api():
    with httpx.Client(base_url=API_URL, timeout=15) as cliente:
        yield cliente


@pytest.fixture(scope="module")
def calendario():
    with httpx.Client(base_url=CALENDARIO_URL, timeout=15) as cliente:
        yield cliente
        # Deixa o simulador como estava, mesmo que um teste falhe a meio.
        cliente.post("/_chaos", json={"modo": "ok"})


@pytest.fixture(scope="module")
def condominio(api):
    r = api.post(
        "/condominios",
        json={"nome": f"T-03 {uuid4().hex[:8]}", "nome_admin": "Ana Admin", "n_fracoes": 2},
    )
    assert r.status_code == 201, r.text
    dados = r.json()
    return {"id": dados["id"], "admin": dados["credencial_admin"]}


@pytest.fixture(scope="module")
def residente(api, condominio):
    admin = _auth(condominio["admin"])
    r = api.get(f"/condominios/{condominio['id']}/fracoes", headers=admin)
    assert r.status_code == 200, r.text
    r = api.post(f"/fracoes/{r.json()[0]['id']}/qr", headers=admin)
    assert r.status_code == 201, r.text
    r = api.post("/identidades", json={"token": r.json()["token"], "nome": "Rui Residente"})
    assert r.status_code == 201, r.text
    return r.json()["credencial"]


def _agendar(api, condominio) -> dict:
    data_hora = (datetime.now(timezone.utc) + timedelta(days=7)).replace(microsecond=0)
    r = api.post(
        "/reunioes",
        headers={**_auth(condominio["admin"]), "Idempotency-Key": uuid4().hex},
        json={"data_hora": data_hora.isoformat(), "local": f"Sala T-03 {uuid4().hex[:6]}"},
    )
    assert r.status_code == 201, r.text
    return r.json()


def _estado_sync(api, condominio, reuniao_id: int) -> str | None:
    r = api.get("/reunioes", headers=_auth(condominio["admin"]))
    assert r.status_code == 200, r.text
    return next((x["estado_sync"] for x in r.json() if x["id"] == reuniao_id), None)


def _eventos(calendario, condominio) -> list[str]:
    r = calendario.get(f"/calendars/condominio{condominio['id']}/events")
    assert r.status_code == 200, r.text
    return [e["id"] for e in r.json()["items"]]


def _wav() -> bytes:
    """Um segundo de silêncio em WAV: o upload valida o cabeçalho e o Worker usa o FFmpeg."""
    ficheiro = io.BytesIO()
    with wave.open(ficheiro, "wb") as audio:
        audio.setnchannels(1)
        audio.setsampwidth(2)
        audio.setframerate(8000)
        audio.writeframes(b"\x00\x00" * 8000)
    return ficheiro.getvalue()


def _reportar(api, credencial: str, descricao: str, chave: str) -> httpx.Response:
    return api.post(
        "/reportes",
        headers={**_auth(credencial), "Idempotency-Key": chave},
        files={"descricao": (None, descricao)},
    )


@precisa_compose
def test_ia_em_baixo_guarda_o_audio_e_deixa_escrever_a_ata_manual(api, calendario, condominio, residente):
    """IA em baixo: o áudio fica guardado e o administrador escreve a ata à mão (US-25, US-31)."""
    admin = _auth(condominio["admin"])
    assert calendario.post("/_chaos", json={"modo": "indisponivel"}).status_code == 200
    reuniao = _agendar(api, condominio)
    # O áudio só é aceite numa reunião que já aconteceu, e a API só agenda no futuro.
    _compose(
        "exec", "-T", "postgres", "psql", "-U", "condoapp", "-d", "condoapp",
        "-v", "ON_ERROR_STOP=1", "-v", f"reuniao={int(reuniao['id'])}",
        entrada=SQL_REUNIAO_PASSADA,
    )
    rota = f"/reunioes/{reuniao['id']}/ata"
    r = api.post(f"{rota}/audio", headers=admin, files={"audio": ("assembleia.wav", _wav(), "audio/wav")})
    assert r.status_code == 202, r.text

    def falhou_uma_vez():
        r = api.get(rota, headers=admin)
        assert r.status_code == 200, r.text
        return r.json() if r.json()["erro_transcricao"] else None

    ata = _esperar(falhou_uma_vez, "a primeira tentativa da IA falhar")
    assert (ata["origem"], ata["audio_guardado"]) == ("ia", True)

    texto = "Ata escrita pelo administrador: aprovadas as contas de 2026."
    r = api.put(rota, headers=admin, json={"rascunho": texto, "rascunho_anterior": ata["rascunho"] or ""})
    assert r.status_code == 200, r.text
    assert (r.json()["origem"], r.json()["estado"], r.json()["audio_guardado"]) == ("manual", "pendente_revisao", True)
    r = api.post(f"{rota}/aprovar", headers=admin, json={"rascunho": texto})
    assert r.status_code == 200, r.text

    # A IA volta: o Worker não grava por cima da ata manual, e o residente lê-a.
    assert calendario.post("/_chaos", json={"modo": "ok"}).status_code == 200
    time.sleep(5)
    r = api.get(rota, headers=_auth(residente))
    assert r.status_code == 200, r.text
    assert (r.json()["origem"], r.json()["texto_aprovado"]) == ("manual", texto)


@precisa_compose
def test_worker_parado_os_jobs_esperam_e_sao_processados_depois(api, calendario, condominio):
    """Worker parado: as reuniões ficam pendentes e são publicadas uma vez quando ele volta."""
    assert calendario.post("/_chaos", json={"modo": "ok"}).status_code == 200
    try:
        _compose("stop", "worker-calendario")
        reunioes = [_agendar(api, condominio) for _ in range(3)]
        time.sleep(6)  # três ciclos do Worker, se estivesse a correr
        assert [_estado_sync(api, condominio, r["id"]) for r in reunioes] == ["pendente"] * 3
    finally:
        _compose("start", "worker-calendario")

    for reuniao in reunioes:
        _esperar(
            lambda r=reuniao: _estado_sync(api, condominio, r["id"]) == "sincronizada",
            "a reunião ser publicada depois de o Worker voltar",
        )
    eventos = _eventos(calendario, condominio)
    assert [eventos.count(f"domuscast{r['id']}") for r in reunioes] == [1, 1, 1]


@precisa_compose
def test_base_de_dados_em_baixo_responde_503_e_recupera_sem_duplicar(api, residente):
    """Base de dados em baixo: 503 com Retry-After; quando volta, o reenvio cria o reporte uma vez."""
    chave = str(uuid4())
    descricao = f"Infiltração na garagem ({uuid4().hex[:6]})"
    try:
        _compose("stop", "postgres")
        for r in (
            _reportar(api, residente, descricao, chave),
            api.get("/reportes", headers=_auth(residente)),
            api.get("/health"),
        ):
            assert r.status_code == 503, r.text
            assert r.headers["Retry-After"] == "5"
            assert r.json()["codigo"] == "servico_indisponivel"
    finally:
        _compose("start", "postgres")

    _esperar(lambda: api.get("/health").status_code == 200, "a API voltar a ter base de dados", limite_s=90)
    # A app reenvia com a mesma chave (US-18): cria uma vez e, se repetir, recebe o mesmo.
    r = _reportar(api, residente, descricao, chave)
    assert r.status_code == 201, r.text
    repetido = _reportar(api, residente, descricao, chave)
    assert (repetido.status_code, repetido.json()["id"]) == (200, r.json()["id"])
    r = api.get("/reportes", headers=_auth(residente))
    assert [x["descricao"] for x in r.json()].count(descricao) == 1


@precisa_compose
def test_ligacoes_cortadas_sao_trocadas_sem_o_pedido_falhar(api, residente):
    """`pool_pre_ping`: uma ligação da pool cortada pelo PostgreSQL é trocada antes de ser usada.

    Sem ele, o pedido a seguir ao corte usava a ligação morta e respondia 503 (revisão do
    PR #210). O pedido antes do corte deixa pelo menos uma ligação parada na pool.
    """
    assert api.get("/reportes", headers=_auth(residente)).status_code == 200
    _compose(
        "exec", "-T", "postgres", "psql", "-U", "condoapp", "-d", "condoapp",
        "-v", "ON_ERROR_STOP=1", entrada=SQL_CORTAR_LIGACOES,
    )
    r = api.get("/reportes", headers=_auth(residente))
    assert r.status_code == 200, r.text


def test_reuniao_em_alternativo_continua_no_feed_ical(api, calendario, condominio, residente):
    """Calendário em baixo até `alternativo`: a reunião continua no feed iCal (US-29, US-31)."""
    assert calendario.post("/_chaos", json={"modo": "indisponivel"}).status_code == 200
    reuniao = _agendar(api, condominio)
    _esperar(
        lambda: _estado_sync(api, condominio, reuniao["id"]) == "alternativo",
        "a reunião passar a alternativo",
    )
    r = api.get("/calendario", headers=_auth(residente))
    assert r.status_code == 200, r.text
    feed = httpx.get(r.json()["url"], timeout=15)
    assert feed.status_code == 200, feed.text
    assert f"UID:reuniao-{reuniao['id']}@domuscast" in feed.text
