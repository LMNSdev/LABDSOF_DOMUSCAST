"""US-06: o administrador publica e arquiva avisos; todos no condomínio os consultam."""

import time
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone

import pytest
from sqlalchemy import text
from sqlalchemy.exc import OperationalError

from app import models, rate_limit
from app.database import get_db
from app.main import app
from tests.conftest import TEST_DATABASE_URL, TestingSession, engine_test
from tests.test_reportes import auth, criar_sessao

TEXTO = "Quinta-feira, das 9:00 às 13:00."


@pytest.fixture(autouse=True)
def limpar_rate_limit():
    # Cada teste cria um condomínio; o limite de pedidos não deve passar de um teste para o outro.
    rate_limit.reset()
    yield
    rate_limit.reset()


@pytest.fixture
def sessoes(client):
    admin, residente, _, _ = criar_sessao(client)
    return admin, residente


def _publicar(client, credencial, titulo="Corte de água", texto=TEXTO):
    return client.post("/avisos", headers=auth(credencial), json={"titulo": titulo, "texto": texto})


def _arquivar(client, credencial, aviso_id):
    return client.post(f"/avisos/{aviso_id}/arquivar", headers=auth(credencial))


def _listar(client, credencial, **params):
    resposta = client.get("/avisos", headers=auth(credencial), params=params)
    assert resposta.status_code == 200, resposta.text
    return resposta.json()


def _datar(db, aviso_id, publicado_em):
    db.get(models.Aviso, aviso_id).publicado_em = publicado_em
    db.commit()


def test_publicar_e_consultar_nos_dois_papeis(client, sessoes):
    admin, residente = sessoes
    assert _listar(client, admin) == _listar(client, residente) == []

    resposta = _publicar(client, admin, titulo="  Corte de água  ", texto=f"\n{TEXTO} ")

    assert resposta.status_code == 201
    aviso = resposta.json()
    assert set(aviso) == {
        "id", "titulo", "texto", "local", "reporte_id", "reporte_resolvido", "publicado_em", "arquivado_em",
    }
    # Os campos da US-14 só vêm preenchidos num aviso ligado a um reporte.
    assert (aviso["local"], aviso["reporte_id"], aviso["reporte_resolvido"]) == (None, None, False)
    assert (aviso["titulo"], aviso["texto"], aviso["arquivado_em"]) == ("Corte de água", TEXTO, None)
    publicado = datetime.fromisoformat(aviso["publicado_em"])
    assert abs(datetime.now(timezone.utc) - publicado) < timedelta(minutes=1)
    assert _listar(client, admin) == _listar(client, residente) == [aviso]


def test_mais_recentes_primeiro_nos_ativos_e_no_historico(client, db, sessoes):
    admin, residente = sessoes
    base = datetime(2026, 12, 1, 10, tzinfo=timezone.utc)
    ids = [_publicar(client, admin, titulo=t).json()["id"] for t in ("B", "C", "A", "C2")]
    # A ordem é a da data; com a mesma data, o último publicado vem primeiro.
    for aviso_id, dias in zip(ids, (1, 2, 0, 2), strict=True):
        _datar(db, aviso_id, base + timedelta(days=dias))
    esperado = ["C2", "C", "B", "A"]

    assert [a["titulo"] for a in _listar(client, residente)] == esperado
    for aviso_id in ids:
        assert _arquivar(client, admin, aviso_id).status_code == 200
    assert [a["titulo"] for a in _listar(client, residente, arquivados=True)] == esperado


def test_arquivar_passa_o_aviso_para_o_historico_dos_dois_papeis(client, sessoes):
    admin, residente = sessoes
    antigo = _publicar(client, admin, titulo="Assembleia").json()
    atual = _publicar(client, admin).json()

    resposta = _arquivar(client, admin, antigo["id"])

    assert resposta.status_code == 200
    arquivado = resposta.json()
    assert arquivado["arquivado_em"] is not None
    assert {**arquivado, "arquivado_em": None} == antigo
    for credencial in (admin, residente):
        assert _listar(client, credencial) == [atual]
        assert _listar(client, credencial, arquivados=False) == [atual]
        assert _listar(client, credencial, arquivados=True) == [arquivado]


def test_arquivar_duas_vezes_devolve_409_e_mantem_a_data(client, sessoes):
    admin, _ = sessoes
    aviso_id = _publicar(client, admin).json()["id"]
    arquivado = _arquivar(client, admin, aviso_id).json()

    resposta = _arquivar(client, admin, aviso_id)

    assert resposta.status_code == 409
    assert resposta.json()["codigo"] == "aviso_ja_arquivado"
    assert _listar(client, admin, arquivados=True) == [arquivado]


def test_publicado_desde(client, db, sessoes):
    admin, residente = sessoes
    base = datetime(2026, 12, 1, 10, tzinfo=timezone.utc)
    for titulo, dias in (("Antigo", 0), ("Novo", 2)):
        _datar(db, _publicar(client, admin, titulo=titulo).json()["id"], base + timedelta(days=dias))

    def desde(valor):
        return [a["titulo"] for a in _listar(client, residente, publicado_desde=valor)]

    assert desde("2026-12-02T10:00:00Z") == ["Novo"]
    # O fuso conta: 13:00 em +02:00 são 11:00 UTC, já depois do aviso antigo.
    assert desde("2026-12-01T13:00:00+02:00") == ["Novo"]
    assert desde("2026-12-01T11:00:00+02:00") == ["Novo", "Antigo"]
    assert desde("2026-12-04T10:00:00Z") == []


@pytest.mark.parametrize(
    "params", [{"publicado_desde": "ontem"}, {"publicado_desde": "2026-12-01T10:00:00"}, {"arquivados": "talvez"}]
)
def test_filtros_invalidos_devolvem_422(client, sessoes, params):
    resposta = client.get("/avisos", headers=auth(sessoes[1]), params=params)
    assert resposta.status_code == 422
    assert resposta.json()["codigo"] == "dados_invalidos"


def test_limites_maximos_sao_aceites(client, sessoes):
    assert _publicar(client, sessoes[0], titulo="t" * 120, texto="x" * 2000).status_code == 201


@pytest.mark.parametrize(
    "corpo",
    [
        {"titulo": "", "texto": TEXTO},
        {"titulo": "   ", "texto": TEXTO},
        {"titulo": "t" * 121, "texto": TEXTO},
        {"titulo": "Título", "texto": ""},
        {"titulo": "Título", "texto": " \n "},
        {"titulo": "Título", "texto": "x" * 2001},
        {"titulo": "Título"},
        {"texto": TEXTO},
        {"titulo": "Título", "texto": TEXTO, "condominio_id": 1},
    ],
)
def test_campos_invalidos_devolvem_422_sem_publicar(client, sessoes, corpo):
    admin, _ = sessoes
    resposta = client.post("/avisos", headers=auth(admin), json=corpo)
    assert resposta.status_code == 422
    assert resposta.json()["codigo"] == "dados_invalidos"
    assert _listar(client, admin) == []


def test_sem_credencial_devolve_401(client):
    assert client.get("/avisos").status_code == 401
    assert client.post("/avisos", json={"titulo": "T", "texto": TEXTO}).status_code == 401
    assert client.post("/avisos/1/arquivar").status_code == 401


def test_residente_nao_publica_nem_arquiva(client, sessoes):
    admin, residente = sessoes
    aviso = _publicar(client, admin).json()

    assert _publicar(client, residente).status_code == 403
    assert _arquivar(client, residente, aviso["id"]).status_code == 403

    assert _listar(client, residente) == [aviso]


def test_isolamento_entre_condominios(client, sessoes):
    admin, _ = sessoes
    outro_admin, outro_residente, _, _ = criar_sessao(client)
    ativo = _publicar(client, admin).json()
    arquivado = _publicar(client, admin).json()
    _arquivar(client, admin, arquivado["id"])

    for credencial in (outro_admin, outro_residente):
        assert _listar(client, credencial) == _listar(client, credencial, arquivados=True) == []
    assert _arquivar(client, outro_admin, ativo["id"]).status_code == 404
    assert _arquivar(client, admin, 999999).status_code == 404
    assert _listar(client, admin) == [ativo]


def _falhar(*_args, **_kwargs):
    raise OperationalError("SQL", {}, Exception("ligação perdida"))


def _confirmar_503(resposta):
    assert resposta.status_code == 503
    assert resposta.json()["codigo"] == "servico_indisponivel"
    assert resposta.headers["retry-after"] == "5"


def test_falha_ao_gravar_devolve_503_sem_mudar_nada(client, db, sessoes, monkeypatch):
    admin, _ = sessoes
    aviso = _publicar(client, admin).json()

    with monkeypatch.context() as m:
        m.setattr(db, "commit", _falhar)
        _confirmar_503(_publicar(client, admin, titulo="Outro"))
        _confirmar_503(_arquivar(client, admin, aviso["id"]))

    assert _listar(client, admin) == [aviso]


def test_falha_ao_listar_devolve_503(client, sessoes, monkeypatch):
    from sqlalchemy.orm import Query

    with monkeypatch.context() as m:
        m.setattr(Query, "all", _falhar)
        _confirmar_503(client.get("/avisos", headers=auth(sessoes[1])))


@pytest.mark.skipif(
    not TEST_DATABASE_URL.startswith("postgresql"),
    reason="O SQLite não tem SELECT ... FOR UPDATE; o job de PostgreSQL do PR corre este teste.",
)
def test_dois_pedidos_em_simultaneo_arquivam_uma_so_vez(client, sessoes):
    admin, _ = sessoes
    aviso_id = _publicar(client, admin).json()["id"]

    def sessao_por_pedido():
        with TestingSession() as sessao:
            yield sessao

    app.dependency_overrides[get_db] = sessao_por_pedido
    a_espera = text(
        "SELECT count(*) FROM pg_stat_activity"
        " WHERE datname = current_database() AND wait_event_type = 'Lock'"
    )
    with ThreadPoolExecutor(2) as executor, TestingSession() as bloqueio:
        # Com a linha bloqueada, os dois pedidos ficam à espera com o aviso ainda ativo.
        bloqueio.query(models.Aviso).filter_by(id=aviso_id).with_for_update().one()
        pedidos = [executor.submit(_arquivar, client, admin, aviso_id) for _ in range(2)]
        try:
            limite = time.monotonic() + 10
            with engine_test.connect().execution_options(isolation_level="AUTOCOMMIT") as ligacao:
                while ligacao.scalar(a_espera) < 2:
                    assert time.monotonic() < limite, "Os dois pedidos não ficaram à espera da linha."
                    time.sleep(0.05)
        finally:
            bloqueio.rollback()
        respostas = [p.result(timeout=10) for p in pedidos]

    assert sorted(r.status_code for r in respostas) == [200, 409]
