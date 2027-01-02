"""US-33: papel de comissão, limitado à consulta do relatório."""

import time
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone

import pytest
from sqlalchemy import text

from app import models
from app.database import get_db
from app.main import app
from tests.conftest import TEST_DATABASE_URL, TestingSession, engine_test
from tests.test_remover_identidade import entrar, gerar_qr, listar, novo_condominio, remover
from tests.test_reportes import auth, reportar


def alterar(client, identidade_id, credencial, papel):
    return client.put(
        f"/identidades/{identidade_id}/papel",
        headers=auth(credencial),
        json={"papel": papel},
    )


def test_dar_e_retirar_papel(client):
    condominio = novo_condominio(client)
    residente = entrar(client, gerar_qr(client, condominio), "Marta").json()
    admin = condominio["credencial_admin"]

    dado = alterar(client, residente["id"], admin, "comissao")
    assert dado.status_code == 200
    assert dado.json() == {"id": residente["id"], "nome": "Marta", "papel": "comissao"}
    assert listar(client, condominio).json()[0]["papel"] == "comissao"
    assert client.get("/identidades/me", headers=auth(residente["credencial"])).json() == {
        "id": residente["id"], "nome": "Marta", "fracao": "A", "papel": "comissao"
    }

    retirado = alterar(client, residente["id"], admin, "residente")
    assert retirado.status_code == 200
    assert retirado.json()["papel"] == "residente"
    assert client.get("/identidades/me", headers=auth(residente["credencial"])).json()["papel"] == "residente"


def test_comissao_continua_sem_permissoes_de_admin(client):
    condominio = novo_condominio(client)
    residente = entrar(client, gerar_qr(client, condominio), "Marta").json()
    reporte = reportar(client, residente["credencial"], "Luz fundida").json()
    assert alterar(client, residente["id"], condominio["credencial_admin"], "comissao").status_code == 200
    resposta = client.patch(
        f"/reportes/{reporte['id']}/estado",
        headers=auth(residente["credencial"]),
        json={"estado": "em_curso", "nota": "A tratar"},
    )
    assert resposta.status_code == 403
    assert listar(client, condominio, credencial=residente["credencial"]).status_code == 403
    assert alterar(client, residente["id"], residente["credencial"], "residente").status_code == 403


def test_validacao_autorizacao_e_isolamento(client):
    condominio = novo_condominio(client)
    residente = entrar(client, gerar_qr(client, condominio), "Marta").json()
    outro = novo_condominio(client)
    admin = condominio["credencial_admin"]

    assert client.get("/identidades/me").status_code == 401
    assert client.get("/identidades/me", headers=auth(admin)).status_code == 403
    assert client.put(f"/identidades/{residente['id']}/papel", json={"papel": "comissao"}).status_code == 401
    assert alterar(client, residente["id"], outro["credencial_admin"], "comissao").status_code == 404
    assert alterar(client, 999999, admin, "comissao").status_code == 404
    assert alterar(client, residente["id"], admin, "administrador").status_code == 422
    assert alterar(client, residente["id"], admin, "comissao").status_code == 200
    assert remover(client, residente["id"], admin).status_code == 204
    assert alterar(client, residente["id"], admin, "residente").status_code == 404
    assert client.get("/identidades/me", headers=auth(residente["credencial"])).status_code == 401


@pytest.mark.skipif(
    not TEST_DATABASE_URL.startswith("postgresql"),
    reason="O SQLite não bloqueia linhas; o job de PostgreSQL do PR corre este teste.",
)
def test_dar_papel_durante_a_remocao_da_404_e_nao_grava(client):
    condominio = novo_condominio(client)
    residente = entrar(client, gerar_qr(client, condominio), "Marta").json()

    def sessao_por_pedido():
        with TestingSession() as sessao:
            yield sessao

    app.dependency_overrides[get_db] = sessao_por_pedido
    a_espera = text(
        "SELECT count(*) FROM pg_stat_activity"
        " WHERE datname = current_database() AND wait_event_type = 'Lock'"
    )
    with ThreadPoolExecutor(1) as executor, TestingSession() as remocao:
        # A remoção já alterou a linha, mas ainda não fez commit.
        remocao.query(models.Identidade).filter_by(id=residente["id"]).update(
            {"nome": None, "nome_normalizado": None, "removida_em": datetime.now(timezone.utc)}
        )
        try:
            pedido = executor.submit(
                alterar, client, residente["id"], condominio["credencial_admin"], "comissao"
            )
            limite = time.monotonic() + 10
            with engine_test.connect().execution_options(isolation_level="AUTOCOMMIT") as ligacao:
                while ligacao.scalar(a_espera) < 1:
                    assert time.monotonic() < limite, "O pedido não ficou à espera da linha."
                    time.sleep(0.05)
            remocao.commit()
        finally:
            remocao.rollback()
        assert pedido.result(timeout=10).status_code == 404

    with TestingSession() as sessao:
        assert sessao.get(models.Identidade, residente["id"]).papel == models.PapelIdentidade.residente
