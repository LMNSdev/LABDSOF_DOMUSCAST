"""US-21: o residente corrige o nome, com as regras da US-15."""

import time
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone

import pytest
from fastapi.testclient import TestClient
from sqlalchemy import text

from app import models, rate_limit
from app.database import get_db
from app.main import app
from tests.conftest import TEST_DATABASE_URL, TestingSession, engine_test
from tests.test_remover_identidade import entrar, gerar_qr, novo_condominio, remover
from tests.test_reportes import auth, reportar


@pytest.fixture(autouse=True)
def limpar_rate_limit():
    rate_limit.reset()
    yield
    rate_limit.reset()


def corrigir(client, credencial, nome, **extra):
    return client.patch(
        "/identidades/me", headers=auth(credencial) if credencial else {}, json={"nome": nome, **extra}
    )


@pytest.fixture
def fracao(client):
    """Fração A com a Marta e o Rui; devolve (condominio, token, marta, rui)."""
    condominio = novo_condominio(client)
    token = gerar_qr(client, condominio)
    marta = entrar(client, token, "Marta Silva").json()
    rui = entrar(client, token, "Rui").json()
    return condominio, token, marta, rui


def test_corrige_o_nome_e_devolve_o_formato_de_me(client, fracao):
    _, _, _, rui = fracao

    resposta = corrigir(client, rui["credencial"], "  Rui Matos  ")

    assert resposta.status_code == 200
    esperado = {"id": rui["id"], "nome": "Rui Matos", "fracao": "A", "papel": "residente"}
    assert resposta.json() == esperado
    assert client.get("/identidades/me", headers=auth(rui["credencial"])).json() == esperado


def test_o_papel_de_comissao_mantem_se(client, fracao):
    condominio, _, _, rui = fracao
    client.put(
        f"/identidades/{rui['id']}/papel",
        headers=auth(condominio["credencial_admin"]),
        json={"papel": "comissao"},
    )

    assert corrigir(client, rui["credencial"], "Rui Matos").json()["papel"] == "comissao"


@pytest.mark.parametrize("repetido", ["Marta Silva", "MARTA SILVA", "Márta  Sílva", " martasilva "])
def test_nome_de_outro_residente_da_fracao_devolve_409(client, fracao, repetido):
    _, _, _, rui = fracao

    resposta = corrigir(client, rui["credencial"], repetido)

    assert resposta.status_code == 409
    assert resposta.json()["codigo"] == "nome_duplicado"
    assert client.get("/identidades/me", headers=auth(rui["credencial"])).json()["nome"] == "Rui"


@pytest.mark.parametrize("mesmo", ["Rui", "RUI", "rúi"])
def test_o_proprio_nome_com_outras_maiusculas_e_aceite(client, fracao, mesmo):
    _, _, _, rui = fracao

    resposta = corrigir(client, rui["credencial"], mesmo)

    assert resposta.status_code == 200
    assert resposta.json()["nome"] == mesmo


def test_o_nome_antigo_fica_livre_e_outra_fracao_pode_ter_o_mesmo(client):
    condominio = novo_condominio(client, n_fracoes=2)
    token_a = gerar_qr(client, condominio, 0)
    rui = entrar(client, token_a, "Rui").json()
    entrar(client, gerar_qr(client, condominio, 1), "Rui Matos")

    assert corrigir(client, rui["credencial"], "Rui Matos").status_code == 200
    assert entrar(client, token_a, "Rui").status_code == 201


def test_os_reportes_mostram_o_novo_nome_so_onde_o_autor_o_mostrava(client, fracao):
    _, _, marta, rui = fracao
    com_nome = reportar(client, rui["credencial"], "Luz fundida", mostrar_nome="true").json()
    sem_nome = reportar(client, rui["credencial"], "Porta presa").json()

    assert corrigir(client, rui["credencial"], "Rui Matos").status_code == 200

    vistos = {r["id"]: r["autor_nome"] for r in client.get("/reportes", headers=auth(marta["credencial"])).json()}
    assert vistos[com_nome["id"]] == "Rui Matos"
    assert vistos[sem_nome["id"]] is None
    detalhe = client.get(f"/reportes/{com_nome['id']}", headers=auth(marta["credencial"])).json()
    assert detalhe["autor_nome"] == "Rui Matos"


@pytest.mark.parametrize("nome", ["", "   ", "x" * 201])
def test_nome_vazio_ou_longo_devolve_422_sem_gravar(client, fracao, nome):
    _, _, _, rui = fracao

    assert corrigir(client, rui["credencial"], nome).status_code == 422
    assert client.get("/identidades/me", headers=auth(rui["credencial"])).json()["nome"] == "Rui"


def test_nao_aceita_outros_campos(client, fracao):
    _, _, _, rui = fracao

    assert corrigir(client, rui["credencial"], "Rui Matos", telefone="912345678").status_code == 422


def test_sem_credencial_removido_ou_administrador(client, fracao):
    condominio, _, _, rui = fracao
    admin = condominio["credencial_admin"]

    assert corrigir(client, None, "Rui Matos").status_code == 401
    assert corrigir(client, "credencial-inventada", "Rui Matos").status_code == 401
    assert corrigir(client, admin, "Rui Matos").status_code == 403
    assert remover(client, rui["id"], admin).status_code == 204
    assert corrigir(client, rui["credencial"], "Rui Matos").status_code == 401


def test_nome_guardado_por_uma_identidade_removida_devolve_409_e_nao_500(client, db, fracao):
    """Como no defect #105: a restrição única também abrange identidades removidas."""
    _, _, marta, rui = fracao
    db.query(models.Identidade).filter_by(id=marta["id"]).update(
        {"removida_em": datetime.now(timezone.utc)}
    )
    db.commit()

    resposta = corrigir(TestClient(app, raise_server_exceptions=False), rui["credencial"], "Marta Silva")

    assert resposta.status_code == 409
    assert resposta.json()["codigo"] == "nome_duplicado"


so_postgresql = pytest.mark.skipif(
    not TEST_DATABASE_URL.startswith("postgresql"),
    reason="O SQLite não bloqueia linhas; o job de PostgreSQL do PR corre este teste.",
)

A_ESPERA = text(
    "SELECT count(*) FROM pg_stat_activity"
    " WHERE datname = current_database() AND wait_event_type = 'Lock'"
)


def _com_transacao_aberta(client, alterar_linha, pedido):
    """Corre `pedido` enquanto outra transação alterou uma linha sem fazer commit.

    Espera que o pedido fique bloqueado nessa linha, faz commit e devolve a resposta.
    """

    def sessao_por_pedido():
        with TestingSession() as sessao:
            yield sessao

    app.dependency_overrides[get_db] = sessao_por_pedido
    with ThreadPoolExecutor(1) as executor, TestingSession() as outra:
        alterar_linha(outra)
        try:
            futuro = executor.submit(pedido)
            limite = time.monotonic() + 10
            with engine_test.connect().execution_options(isolation_level="AUTOCOMMIT") as ligacao:
                while ligacao.scalar(A_ESPERA) < 1:
                    assert time.monotonic() < limite, "O pedido não ficou à espera da linha."
                    time.sleep(0.05)
            outra.commit()
        finally:
            outra.rollback()
        return futuro.result(timeout=10)


@so_postgresql
def test_corrigir_durante_a_remocao_da_401_e_nao_grava(client, fracao):
    _, _, _, rui = fracao

    def remover_sem_commit(sessao):
        sessao.query(models.Identidade).filter_by(id=rui["id"]).update(
            {"nome": None, "nome_normalizado": None, "removida_em": datetime.now(timezone.utc)}
        )

    resposta = _com_transacao_aberta(
        client, remover_sem_commit, lambda: corrigir(client, rui["credencial"], "Rui Matos")
    )

    assert resposta.status_code == 401
    with TestingSession() as sessao:
        assert sessao.get(models.Identidade, rui["id"]).nome is None


@so_postgresql
def test_dois_residentes_com_o_mesmo_nome_ao_mesmo_tempo_um_recebe_409(client, fracao):
    _, _, marta, rui = fracao

    def marta_muda_sem_commit(sessao):
        sessao.query(models.Identidade).filter_by(id=marta["id"]).update(
            {"nome": "Ana", "nome_normalizado": "ana"}
        )

    resposta = _com_transacao_aberta(
        client, marta_muda_sem_commit, lambda: corrigir(client, rui["credencial"], "Ana")
    )

    assert resposta.status_code == 409
    assert resposta.json()["codigo"] == "nome_duplicado"
    with TestingSession() as sessao:
        assert sessao.get(models.Identidade, rui["id"]).nome == "Rui"
