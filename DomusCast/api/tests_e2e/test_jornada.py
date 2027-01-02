"""T-06: testes end-to-end da jornada principal, contra a stack a correr (docker compose).

Falam só por HTTP com os containers reais: a API, o worker-calendario, o simulador do
calendário e o PostgreSQL. Não importam nada de `app`, ao contrário dos testes de `tests/`.

Variáveis de ambiente (sem `E2E_API_URL`, os testes são ignorados):
- `E2E_API_URL`: ex. http://localhost:8000
- `E2E_CALENDARIO_URL`: ex. http://localhost:8001 (simulador; testes da reunião)

O worker-calendario deve correr com `WORKER_BACKOFF_UNIDADE_S=1`, para as novas
tentativas demorarem segundos e não minutos.
"""

import os
import time
from datetime import datetime, timedelta, timezone
from uuid import uuid4

import httpx
import pytest

API_URL = os.getenv("E2E_API_URL")
CALENDARIO_URL = os.getenv("E2E_CALENDARIO_URL")

pytestmark = pytest.mark.skipif(
    not API_URL, reason="E2E_API_URL não definida: a stack não está a correr"
)

# O worker-calendario procura jobs de 2 em 2 s; com WORKER_BACKOFF_UNIDADE_S=1, as 5
# tentativas esgotam-se em cerca de 15 s (esperas de 1, 2, 4 e 8 s).
ESPERA_MAXIMA_S = 60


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


@pytest.fixture(scope="module")
def api():
    with httpx.Client(base_url=API_URL, timeout=15) as cliente:
        yield cliente


@pytest.fixture(scope="module")
def calendario():
    if not CALENDARIO_URL:
        pytest.skip("E2E_CALENDARIO_URL não definida")
    with httpx.Client(base_url=CALENDARIO_URL, timeout=15) as cliente:
        yield cliente
        # Deixa o simulador como estava, mesmo que um teste falhe a meio.
        cliente.post("/_chaos", json={"modo": "ok"})


@pytest.fixture(scope="module")
def condominio(api):
    """Um condomínio por execução (POST /condominios tem limite de 5 por hora por IP)."""
    r = api.post(
        "/condominios",
        json={"nome": f"E2E {uuid4().hex[:8]}", "nome_admin": "Ana Admin", "n_fracoes": 2},
    )
    assert r.status_code == 201, r.text
    dados = r.json()
    return {"id": dados["id"], "admin": dados["credencial_admin"]}


@pytest.fixture(scope="module")
def residente(api, condominio):
    """US-01 e US-15: o administrador gera o QR code da fração e o residente entra com o nome."""
    admin = _auth(condominio["admin"])
    r = api.get(f"/condominios/{condominio['id']}/fracoes", headers=admin)
    assert r.status_code == 200, r.text
    fracao = r.json()[0]

    r = api.post(f"/fracoes/{fracao['id']}/qr", headers=admin)
    assert r.status_code == 201, r.text
    token = r.json()["token"]

    r = api.post("/identidades", json={"token": token, "nome": "Rui Residente"})
    assert r.status_code == 201, r.text
    dados = r.json()
    assert dados["fracao"] == fracao["designacao"]
    return {"credencial": dados["credencial"], "fracao": fracao["designacao"]}


def _reportar(api, credencial: str, descricao: str, chave: str) -> httpx.Response:
    # multipart sem ficheiro: o par (None, valor) força o multipart/form-data que a API exige.
    return api.post(
        "/reportes",
        headers={**_auth(credencial), "Idempotency-Key": chave},
        files={"descricao": (None, descricao)},
    )


def test_jornada_do_reporte(api, condominio, residente):
    """US-02, US-03, US-05 e US-09: reportar, acompanhar e resolver uma avaria."""
    admin = _auth(condominio["admin"])
    morador = _auth(residente["credencial"])
    descricao = f"Luz da escada fundida no 2.º andar ({uuid4().hex[:6]})"
    chave = str(uuid4())

    # Reportar; reenviar com a mesma chave devolve o mesmo reporte sem o duplicar.
    r = _reportar(api, residente["credencial"], descricao, chave)
    assert r.status_code == 201, r.text
    reporte = r.json()
    assert reporte["estado"] == "aberto"
    r = _reportar(api, residente["credencial"], descricao, chave)
    assert r.status_code == 200, r.text
    assert r.json()["id"] == reporte["id"]

    # O residente vê o reporte como seu, sem fração nem nome; o administrador vê os dois.
    r = api.get("/reportes", headers=morador)
    assert r.status_code == 200, r.text
    meus = [x for x in r.json() if x["id"] == reporte["id"]]
    assert len(meus) == 1
    assert meus[0]["meu"] is True
    assert meus[0]["fracao"] is None
    assert meus[0]["autor_nome"] is None

    r = api.get("/reportes", headers=admin)
    assert r.status_code == 200, r.text
    vista_admin = next(x for x in r.json() if x["id"] == reporte["id"])
    assert vista_admin["fracao"] == residente["fracao"]
    assert vista_admin["autor_nome"] == "Rui Residente"

    # Permissões: sem credencial 401; o residente não muda o estado (403).
    assert api.get("/reportes").status_code == 401
    r = api.patch(
        f"/reportes/{reporte['id']}/estado",
        headers=morador,
        json={"estado": "em_curso", "nota": "Tentativa do residente"},
    )
    assert r.status_code == 403, r.text

    # O administrador avança Aberto -> Em curso -> Resolvido.
    for estado, nota in (("em_curso", "Eletricista chamado"), ("resolvido", "Lâmpada trocada")):
        r = api.patch(
            f"/reportes/{reporte['id']}/estado",
            headers=admin,
            json={"estado": estado, "nota": nota},
        )
        assert r.status_code == 200, r.text
        assert r.json()["estado"] == estado

    # O residente vê-o resolvido, com o histórico completo.
    r = api.get(f"/reportes/{reporte['id']}", headers=morador)
    assert r.status_code == 200, r.text
    detalhe = r.json()
    assert detalhe["estado"] == "resolvido"
    estados = [h["estado_novo"] for h in detalhe["historico"]]
    assert sorted(estados) == ["aberto", "em_curso", "resolvido"]


def test_ocultar_e_repor_um_reporte(api, condominio, residente):
    """US-32: o reporte oculto desaparece para o autor e volta quando é reposto."""
    admin = _auth(condominio["admin"])
    morador = _auth(residente["credencial"])
    r = _reportar(api, residente["credencial"], f"Matrícula à vista ({uuid4().hex[:6]})", str(uuid4()))
    assert r.status_code == 201, r.text
    rota = f"/reportes/{r.json()['id']}"

    def visivel_na_lista(credencial) -> bool:
        lista = api.get("/reportes", headers=credencial)
        assert lista.status_code == 200, lista.text
        return rota in [f"/reportes/{x['id']}" for x in lista.json()]

    r = api.put(f"{rota}/oculto", headers=admin, json={"oculto": True, "motivo": "Identifica um vizinho"})
    assert r.status_code == 200, r.text
    assert r.json()["oculto"] is True
    assert api.get(rota, headers=morador).status_code == 404
    assert not visivel_na_lista(morador)
    assert visivel_na_lista(admin)

    r = api.put(f"{rota}/oculto", headers=admin, json={"oculto": False, "motivo": "Foi verificado"})
    assert r.status_code == 200, r.text
    assert visivel_na_lista(morador)
    r = api.get(rota, headers=morador)
    assert r.status_code == 200, r.text
    # O residente vê as ações, mas não os motivos.
    acoes = [(h["acao"], h["nota"]) for h in r.json()["historico"]]
    assert acoes == [("estado", None), ("ocultado", None), ("reposto", None)]


def test_publicar_e_arquivar_um_aviso(api, condominio, residente):
    """US-06: o aviso do administrador chega ao residente e, arquivado, fica no histórico."""
    admin = _auth(condominio["admin"])
    morador = _auth(residente["credencial"])

    def ids(arquivados: bool) -> list[int]:
        r = api.get("/avisos", headers=morador, params={"arquivados": arquivados})
        assert r.status_code == 200, r.text
        return [a["id"] for a in r.json()]

    r = api.post("/avisos", headers=admin, json={"titulo": "Corte de água", "texto": "Quinta, das 9 às 13."})
    assert r.status_code == 201, r.text
    aviso = r.json()["id"]
    assert ids(False)[0] == aviso
    assert aviso not in ids(True)

    r = api.post(f"/avisos/{aviso}/arquivar", headers=admin)
    assert r.status_code == 200, r.text
    assert aviso not in ids(False)
    assert aviso in ids(True)
    r = api.post(f"/avisos/{aviso}/arquivar", headers=admin)
    assert (r.status_code, r.json()["codigo"]) == (409, "aviso_ja_arquivado")


def test_aviso_de_risco_arquivado_ao_resolver_o_reporte(api, condominio, residente):
    """US-14: o aviso ligado a um reporte sai do quadro quando o reporte é resolvido."""
    admin = _auth(condominio["admin"])
    morador = _auth(residente["credencial"])
    r = api.post(
        "/reportes",
        headers={**morador, "Idempotency-Key": uuid4().hex},
        files={"descricao": (None, "Buraco junto à garagem")},
    )
    assert r.status_code == 201, r.text
    reporte = r.json()["id"]
    corpo = {"titulo": "Buraco no chão", "texto": "Cuidado.", "local": "Garagem", "reporte_id": reporte}

    def avisos(arquivados: bool) -> list[dict]:
        r = api.get("/avisos", headers=morador, params={"arquivados": arquivados})
        assert r.status_code == 200, r.text
        return [a for a in r.json() if a["reporte_id"] == reporte]

    r = api.post("/avisos", headers=admin, json=corpo)
    assert r.status_code == 201, r.text
    assert avisos(False) == [r.json()]
    r = api.post("/avisos", headers=admin, json=corpo)
    assert (r.status_code, r.json()["codigo"]) == (409, "aviso_ja_existe")

    for estado in ("em_curso", "resolvido"):
        r = api.patch(f"/reportes/{reporte}/estado", headers=admin, json={"estado": estado, "nota": "Nota"})
        assert r.status_code == 200, r.text
    assert avisos(False) == []
    assert [a["reporte_resolvido"] for a in avisos(True)] == [True]
    r = api.post("/avisos", headers=admin, json=corpo)
    assert (r.status_code, r.json()["codigo"]) == (409, "reporte_resolvido")


def _agendar(api, condominio) -> dict:
    data_hora = (datetime.now(timezone.utc) + timedelta(days=7)).replace(microsecond=0)
    r = api.post(
        "/reunioes",
        headers={**_auth(condominio["admin"]), "Idempotency-Key": uuid4().hex},
        json={"data_hora": data_hora.isoformat(), "local": f"Sala E2E {uuid4().hex[:6]}"},
    )
    assert r.status_code == 201, r.text
    reuniao = r.json()
    assert reuniao["estado_sync"] == "pendente"
    return reuniao


def _estado_sync(api, condominio, reuniao_id: int) -> str | None:
    r = api.get("/reunioes", headers=_auth(condominio["admin"]))
    assert r.status_code == 200, r.text
    return next((x["estado_sync"] for x in r.json() if x["id"] == reuniao_id), None)


def _eventos(calendario, condominio) -> list[dict]:
    r = calendario.get(f"/calendars/condominio{condominio['id']}/events")
    assert r.status_code == 200, r.text
    return r.json()["items"]


def _pedidos(calendario, condominio) -> int:
    """Pedidos de criação que o simulador recebeu para o calendário do condomínio."""
    r = calendario.get("/_chaos")
    assert r.status_code == 200, r.text
    return r.json()["pedidos"].get(f"condominio{condominio['id']}", 0)


def test_reuniao_publicada_no_calendario(api, calendario, condominio, residente):
    """US-13 e US-28: workflow assíncrono e integração externa, com o simulador a responder."""
    assert calendario.post("/_chaos", json={"modo": "ok"}).status_code == 200
    reuniao = _agendar(api, condominio)

    _esperar(
        lambda: _estado_sync(api, condominio, reuniao["id"]) == "sincronizada",
        "a reunião ficar sincronizada",
    )
    assert any(e["id"] == f"domuscast{reuniao['id']}" for e in _eventos(calendario, condominio))

    # O residente também vê a reunião agendada.
    r = api.get("/reunioes", headers=_auth(residente["credencial"]))
    assert r.status_code == 200, r.text
    assert any(x["id"] == reuniao["id"] for x in r.json())


def test_calendario_indisponivel_passa_a_alternativo_e_recupera(api, calendario, condominio):
    """Condição de falha (8.6): com o serviço sempre em baixo, esgota as 5 tentativas.

    US-31: quando o serviço volta, a tentativa seguinte (1 hora; 60 s com
    WORKER_BACKOFF_UNIDADE_S=1) publica a reunião sem ação do administrador.
    """
    assert calendario.post("/_chaos", json={"modo": "indisponivel"}).status_code == 200
    reuniao = _agendar(api, condominio)

    _esperar(
        lambda: _estado_sync(api, condominio, reuniao["id"]) == "alternativo",
        "a reunião passar a alternativo",
    )
    assert not any(e["id"] == f"domuscast{reuniao['id']}" for e in _eventos(calendario, condominio))

    assert calendario.post("/_chaos", json={"modo": "ok"}).status_code == 200
    _esperar(
        lambda: _estado_sync(api, condominio, reuniao["id"]) == "sincronizada",
        "a reunião em alternativo ser publicada depois de o serviço voltar",
        limite_s=90,
    )
    assert [e["id"] for e in _eventos(calendario, condominio)].count(f"domuscast{reuniao['id']}") == 1


def test_resposta_invalida_fica_degradado_e_recupera(api, calendario, condominio):
    """US-31: o serviço responde, mas mal. Não é `alternativo`, e recupera com as outras."""
    assert calendario.post("/_chaos", json={"modo": "invalido"}).status_code == 200
    reuniao = _agendar(api, condominio)
    _esperar(
        lambda: _estado_sync(api, condominio, reuniao["id"]) == "degradado",
        "a reunião passar a degradado",
    )

    # Uma publicação que resulta antecipa a nova tentativa desta.
    assert calendario.post("/_chaos", json={"modo": "ok"}).status_code == 200
    outra = _agendar(api, condominio)
    for r in (outra, reuniao):
        _esperar(
            lambda r=r: _estado_sync(api, condominio, r["id"]) == "sincronizada",
            "a reunião ser publicada",
            limite_s=30,
        )


def test_calendario_recupera_depois_de_falhar(api, calendario, condominio):
    """Condição de falha e recuperação: a primeira tentativa falha e uma seguinte publica."""
    assert calendario.post("/_chaos", json={"modo": "indisponivel"}).status_code == 200
    antes = _pedidos(calendario, condominio)
    reuniao = _agendar(api, condominio)

    # Espera que o Worker tente e falhe pelo menos uma vez (o simulador conta os pedidos
    # por calendário, também os que falham); a 5.ª tentativa só acontece cerca de 15 s
    # depois da 1.ª, por isso ainda há tentativas pela frente quando o serviço volta.
    _esperar(
        lambda: _pedidos(calendario, condominio) > antes,
        "uma tentativa do Worker com o serviço em baixo",
        limite_s=10,
    )
    assert _estado_sync(api, condominio, reuniao["id"]) == "pendente"

    assert calendario.post("/_chaos", json={"modo": "ok"}).status_code == 200
    _esperar(
        lambda: _estado_sync(api, condominio, reuniao["id"]) == "sincronizada",
        "a reunião ficar sincronizada depois de o serviço voltar",
    )
    assert any(e["id"] == f"domuscast{reuniao['id']}" for e in _eventos(calendario, condominio))


def _contador(api, etiquetas: str) -> float:
    """Valor de `pedidos_total{...}` no /metrics da API (0 se a série ainda não existe)."""
    r = api.get("/metrics")
    assert r.status_code == 200, r.text
    for linha in r.text.splitlines():
        if linha.startswith(f"pedidos_total{{{etiquetas}}} "):
            return float(linha.split()[-1])
    return 0.0


def test_metrics_conta_os_pedidos_da_api(api, condominio):
    """T-07: o /metrics da API responde e conta os pedidos pelo modelo da rota."""
    sem_credencial = 'codigo="401",metodo="GET",rota="/reportes"'
    admin = 'codigo="200",metodo="GET",rota="/condominios/{condominio_id}/fracoes"'
    antes = (_contador(api, sem_credencial), _contador(api, admin))

    assert api.get("/reportes").status_code == 401
    r = api.get(
        f"/condominios/{condominio['id']}/fracoes", headers=_auth(condominio["admin"])
    )
    assert r.status_code == 200, r.text

    assert _contador(api, sem_credencial) == antes[0] + 1
    # O id do condomínio não aparece nas etiquetas: conta no modelo da rota.
    assert _contador(api, admin) == antes[1] + 1
