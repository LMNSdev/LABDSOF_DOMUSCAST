"""US-30: remover um administrador que saiu."""

import threading

import pytest
from fastapi import HTTPException
from sqlalchemy.exc import OperationalError

from app import models, rate_limit
from app.routers import administradores as router
from tests.conftest import TEST_DATABASE_URL, TestingSession
from app import feed_ical
from tests.test_feed_ical import SEGREDO, _caminho, _link
from tests.test_reportes import auth
from tests.test_us19 import _condominio, _convidar, _entrar, _listar, _novo_admin


@pytest.fixture(autouse=True)
def limpar_rate_limit():
    rate_limit.reset()
    yield
    rate_limit.reset()


def _remover(client, administrador_id, credencial):
    return client.delete(f"/administradores/{administrador_id}", headers=auth(credencial))


def _id_de(client, condominio, nome):
    return next(a["id"] for a in _listar(client, condominio).json() if a["nome"] == nome)


def test_remover_outro_administrador_regista_quem_removeu(client, db):
    condominio = _condominio(client)
    rui = _novo_admin(client, condominio)
    ana = condominio["credencial_admin"]
    ana_id = _id_de(client, condominio, "Ana")

    r = _remover(client, rui["id"], ana)
    assert r.status_code == 204
    assert [a["nome"] for a in _listar(client, condominio).json()] == ["Ana"]

    removido = db.get(models.Administrador, rui["id"])
    db.refresh(removido)
    assert removido.removido_em is not None
    assert removido.removido_por == ana_id


def test_credencial_removida_recebe_401_em_qualquer_pedido(client):
    condominio = _condominio(client)
    rui = _novo_admin(client, condominio)
    assert _remover(client, rui["id"], condominio["credencial_admin"]).status_code == 204

    assert client.get("/reportes", headers=auth(rui["credencial"])).status_code == 401
    assert _listar(client, condominio, rui["credencial"]).status_code == 401
    assert client.get(
        f"/condominios/{condominio['id']}/fracoes", headers=auth(rui["credencial"])
    ).status_code == 401


def test_remover_se_a_si_proprio(client, db):
    condominio = _condominio(client)
    rui = _novo_admin(client, condominio)

    assert _remover(client, rui["id"], rui["credencial"]).status_code == 204
    removido = db.get(models.Administrador, rui["id"])
    db.refresh(removido)
    assert removido.removido_por == rui["id"]
    assert client.get("/reportes", headers=auth(rui["credencial"])).status_code == 401


def test_ultimo_administrador_nao_pode_ser_removido(client):
    condominio = _condominio(client)
    ana_id = _id_de(client, condominio, "Ana")

    r = _remover(client, ana_id, condominio["credencial_admin"])
    assert r.status_code == 409
    assert r.json()["codigo"] == "ultimo_administrador"
    assert r.json()["mensagem"] == "Não pode remover o último administrador do condomínio."
    assert len(_listar(client, condominio).json()) == 1


def test_depois_de_remover_o_outro_o_que_fica_e_o_ultimo(client):
    condominio = _condominio(client)
    rui = _novo_admin(client, condominio)
    ana_id = _id_de(client, condominio, "Ana")

    assert _remover(client, ana_id, rui["credencial"]).status_code == 204
    assert _remover(client, rui["id"], rui["credencial"]).status_code == 409


def test_ja_removido_inexistente_e_outro_condominio_dao_404(client):
    condominio = _condominio(client)
    rui = _novo_admin(client, condominio)
    paula = _novo_admin(client, condominio, "Paula")
    ana = condominio["credencial_admin"]
    outro = _condominio(client)
    outro_admin_id = _id_de(client, outro, "Ana")

    assert _remover(client, rui["id"], ana).status_code == 204
    assert _remover(client, rui["id"], paula["credencial"]).status_code == 404
    assert _remover(client, 999999, ana).status_code == 404
    r = _remover(client, outro_admin_id, ana)
    assert r.status_code == 404
    assert len(_listar(client, outro).json()) == 1


def test_residente_recebe_403_e_sem_credencial_401(client):
    condominio = _condominio(client)
    rui = _novo_admin(client, condominio)
    fracao_id = condominio["fracoes"][0]["id"]
    token = client.post(
        f"/fracoes/{fracao_id}/qr", headers=auth(condominio["credencial_admin"])
    ).json()["token"]
    residente = client.post("/identidades", json={"token": token, "nome": "Marta"}).json()

    assert _remover(client, rui["id"], residente["credencial"]).status_code == 403
    assert client.delete(f"/administradores/{rui['id']}").status_code == 401
    assert len(_listar(client, condominio).json()) == 2


def test_remover_liberta_lugar_para_novo_convite(client):
    condominio = _condominio(client)
    novos = [_novo_admin(client, condominio, f"Admin {i}") for i in range(4)]
    assert client.post(
        f"/condominios/{condominio['id']}/convites-admin",
        headers=auth(condominio["credencial_admin"]),
    ).status_code == 409

    assert _remover(client, novos[0]["id"], condominio["credencial_admin"]).status_code == 204
    assert client.post(
        f"/condominios/{condominio['id']}/convites-admin",
        headers=auth(condominio["credencial_admin"]),
    ).status_code == 201


def test_convites_por_usar_de_quem_foi_removido_deixam_de_servir(client):
    """O Rui gera um código, é removido e não pode usá-lo para voltar a entrar."""
    condominio = _condominio(client)
    rui = _novo_admin(client, condominio)
    codigo_do_rui = _convidar(client, condominio, rui["credencial"]).json()["codigo"]
    codigo_da_ana = _convidar(client, condominio).json()["codigo"]

    assert _remover(client, rui["id"], condominio["credencial_admin"]).status_code == 204

    r = _entrar(client, codigo_do_rui, "Rui Matos")
    assert r.status_code == 404
    assert r.json()["codigo"] == "convite_invalido"
    # Os convites de quem continua administrador não mudam.
    assert _entrar(client, codigo_da_ana, "Paula").status_code == 201


def test_remover_administrador_muda_o_link_do_calendario(client, monkeypatch):
    """Como ao remover um residente (US-23): quem saiu deixa de receber as reuniões."""
    monkeypatch.setenv(feed_ical.VARIAVEL_SEGREDO, SEGREDO)
    condominio = _condominio(client)
    rui = _novo_admin(client, condominio)
    ana = condominio["credencial_admin"]
    antigo = _link(client, ana)

    assert _remover(client, rui["id"], ana).status_code == 204

    assert _link(client, ana) != antigo
    assert client.get(_caminho(antigo)).status_code == 404


def test_base_de_dados_em_baixo_da_503(client, monkeypatch):
    condominio = _condominio(client)
    rui = _novo_admin(client, condominio)

    def falha(*_args, **_kwargs):
        raise OperationalError("SELECT", {}, Exception("ligação perdida"))

    monkeypatch.setattr(router, "n_ativos", falha)
    r = _remover(client, rui["id"], condominio["credencial_admin"])
    assert r.status_code == 503
    monkeypatch.undo()
    assert len(_listar(client, condominio).json()) == 2


@pytest.mark.skipif(
    TEST_DATABASE_URL.startswith("sqlite"),
    reason="O SQLite ignora o FOR UPDATE; o CI corre este teste em PostgreSQL.",
)
def test_dois_pedidos_cruzados_em_simultaneo_deixam_um_administrador(client):
    """Ana remove o Rui e o Rui remove a Ana, ao mesmo tempo, em ligações diferentes.

    O segundo pedido espera pelo primeiro e, quando continua, quem o fez já foi
    removido: recebe 401, como qualquer credencial removida. Fica um administrador.
    """
    condominio = _condominio(client)
    rui = _novo_admin(client, condominio)
    ana_id = _id_de(client, condominio, "Ana")
    inicio = threading.Barrier(2)
    resultados = {}

    def remover(quem_id, alvo_id):
        sessao = TestingSession()
        try:
            quem = sessao.get(models.Administrador, quem_id)
            inicio.wait()
            router.remover_administrador(alvo_id, quem, sessao)
            resultados[quem_id] = 204
        except router.ErroApi as erro:
            resultados[quem_id] = erro.status
        except HTTPException as erro:
            resultados[quem_id] = erro.status_code
        finally:
            sessao.close()

    threads = [
        threading.Thread(target=remover, args=(ana_id, rui["id"])),
        threading.Thread(target=remover, args=(rui["id"], ana_id)),
    ]
    for t in threads:
        t.start()
    for t in threads:
        t.join(timeout=10)

    assert sorted(resultados.values()) == [204, 401]
    sessao = TestingSession()
    try:
        ativos = sessao.query(models.Administrador).filter(
            models.Administrador.condominio_id == condominio["id"],
            models.Administrador.removido_em.is_(None),
        ).count()
    finally:
        sessao.close()
    assert ativos == 1


@pytest.mark.skipif(
    TEST_DATABASE_URL.startswith("sqlite"),
    reason="O SQLite ignora o FOR UPDATE; o CI corre este teste em PostgreSQL.",
)
def test_removido_enquanto_esperava_nao_remove_ninguem(client):
    """Com três, a Ana remove o Rui enquanto o Rui remove a Ana: só um dos dois conta.

    O pedido que espera pelo bloqueio já foi removido quando continua, por isso recebe
    401 e a Ana fica. Antes, contava 2 ativos e removia-a na mesma.
    """
    condominio = _condominio(client)
    rui = _novo_admin(client, condominio)
    _novo_admin(client, condominio, "Paula")
    ana_id = _id_de(client, condominio, "Ana")
    inicio = threading.Barrier(2)
    resultados = {}

    def remover(quem_id, alvo_id):
        sessao = TestingSession()
        try:
            quem = sessao.get(models.Administrador, quem_id)
            inicio.wait()
            router.remover_administrador(alvo_id, quem, sessao)
            resultados[quem_id] = 204
        except router.ErroApi as erro:
            resultados[quem_id] = erro.status
        except HTTPException as erro:
            resultados[quem_id] = erro.status_code
        finally:
            sessao.close()

    threads = [
        threading.Thread(target=remover, args=(ana_id, rui["id"])),
        threading.Thread(target=remover, args=(rui["id"], ana_id)),
    ]
    for t in threads:
        t.start()
    for t in threads:
        t.join(timeout=10)

    assert sorted(resultados.values()) == [204, 401]
    sessao = TestingSession()
    try:
        ativos = sessao.query(models.Administrador).filter(
            models.Administrador.condominio_id == condominio["id"],
            models.Administrador.removido_em.is_(None),
        ).count()
    finally:
        sessao.close()
    assert ativos == 2
