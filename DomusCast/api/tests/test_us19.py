"""US-19: convidar outro administrador para o mesmo condomínio."""

import time
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone

import pytest
from sqlalchemy import text

from app import models, rate_limit
from app.database import get_db
from app.main import app
from app.routers import administradores as router
from app.security import hash_token
from tests.conftest import TEST_DATABASE_URL, TestingSession, engine_test
from tests.test_atas import _aprovar, _ata, _reuniao
from tests.test_reportes import auth, reportar


@pytest.fixture(autouse=True)
def limpar_rate_limit():
    rate_limit.reset()
    yield
    rate_limit.reset()


def _condominio(client):
    return client.post(
        "/condominios", json={"nome": "Prédio", "nome_admin": "Ana", "n_fracoes": 1}
    ).json()


def _convidar(client, condominio, credencial=None):
    return client.post(
        f"/condominios/{condominio['id']}/convites-admin",
        headers=auth(credencial or condominio["credencial_admin"]),
    )


def _entrar(client, codigo, nome="Rui Matos"):
    return client.post("/administradores", json={"codigo": codigo, "nome": nome})


def _listar(client, condominio, credencial=None):
    return client.get(
        f"/condominios/{condominio['id']}/administradores",
        headers=auth(credencial or condominio["credencial_admin"]),
    )


def _novo_admin(client, condominio, nome="Rui Matos"):
    codigo = _convidar(client, condominio).json()["codigo"]
    return _entrar(client, codigo, nome).json()


# --- Convite e entrada ---------------------------------------------------------


def test_convite_tem_8_caracteres_sem_ambiguos_e_validade_de_48_horas(client, db):
    condominio = _condominio(client)
    antes = datetime.now(timezone.utc)
    r = _convidar(client, condominio)
    assert r.status_code == 201
    corpo = r.json()
    assert set(corpo) == {"codigo", "expira_em"}
    codigo = corpo["codigo"]
    assert len(codigo) == 8
    assert not set(codigo) & set("0O1IL")
    assert set(codigo) <= set(router.ALFABETO_CONVITE)
    expira = datetime.fromisoformat(corpo["expira_em"])
    assert timedelta(hours=47, minutes=59) < expira - antes <= timedelta(hours=48, minutes=1)

    # Só o hash fica guardado.
    convite = db.query(models.ConviteAdmin).filter_by(condominio_id=condominio["id"]).one()
    assert convite.codigo_hash == hash_token(codigo)
    assert codigo not in convite.codigo_hash


def test_entrar_com_convite_cria_administrador_do_mesmo_condominio(client, db):
    condominio = _condominio(client)
    codigo = _convidar(client, condominio).json()["codigo"]

    r = _entrar(client, codigo)
    assert r.status_code == 201
    novo = r.json()
    assert set(novo) == {"id", "nome", "condominio_id", "condominio_nome", "credencial"}
    assert novo["nome"] == "Rui Matos"
    assert novo["condominio_id"] == condominio["id"]
    assert novo["condominio_nome"] == "Prédio"

    lista = _listar(client, condominio, novo["credencial"]).json()
    assert [(a["nome"], a["eu"]) for a in lista] == [("Ana", False), ("Rui Matos", True)]
    assert set(lista[0]) == {"id", "nome", "criado_em", "eu"}
    convite = db.query(models.ConviteAdmin).filter_by(condominio_id=condominio["id"]).one()
    db.refresh(convite)
    assert convite.usado_em is not None


def test_codigo_aceite_com_espaco_e_minusculas(client):
    condominio = _condominio(client)
    codigo = _convidar(client, condominio).json()["codigo"]
    assert _entrar(client, f"  {codigo[:4].lower()} {codigo[4:]} ").status_code == 201


def test_mesmas_permissoes_em_rotas_de_administrador(client):
    condominio = _condominio(client)
    novo = _novo_admin(client, condominio)["credencial"]
    fracao_id = condominio["fracoes"][0]["id"]

    assert client.get(f"/condominios/{condominio['id']}/fracoes", headers=auth(novo)).status_code == 200
    qr = client.post(f"/fracoes/{fracao_id}/qr", headers=auth(novo))
    assert qr.status_code == 201
    residente = client.post("/identidades", json={"token": qr.json()["token"], "nome": "Marta"}).json()
    reporte = reportar(client, residente["credencial"], "Luz fundida").json()
    mudanca = client.patch(
        f"/reportes/{reporte['id']}/estado",
        headers=auth(novo),
        json={"estado": "em_curso", "nota": "Eletricista chamado"},
    )
    assert mudanca.status_code == 200
    assert _convidar(client, condominio, novo).status_code == 201
    assert client.delete(f"/identidades/{residente['id']}", headers=auth(novo)).status_code == 204


# --- Uso único, validade e código errado ----------------------------------------


def test_convite_so_pode_ser_usado_uma_vez(client):
    condominio = _condominio(client)
    codigo = _convidar(client, condominio).json()["codigo"]
    assert _entrar(client, codigo).status_code == 201
    r = _entrar(client, codigo, "Outra Pessoa")
    assert r.status_code == 404
    assert r.json()["codigo"] == "convite_invalido"


def test_convite_usado_em_simultaneo_cria_um_so_administrador(client, db, monkeypatch):
    """Corrida: outro pedido usa o mesmo código depois de este o ler e antes do UPDATE."""
    condominio = _condominio(client)
    codigo = _convidar(client, condominio).json()["codigo"]
    original = router.n_ativos

    def outro_pedido_usa_primeiro(sessao, condominio_id, bloquear=False):
        if bloquear:
            sessao.query(models.ConviteAdmin).filter_by(codigo_hash=hash_token(codigo)).update(
                {"usado_em": datetime.now(timezone.utc)}
            )
        return original(sessao, condominio_id, bloquear)

    monkeypatch.setattr(router, "n_ativos", outro_pedido_usa_primeiro)
    r = _entrar(client, codigo)
    assert r.status_code == 404
    assert r.json()["codigo"] == "convite_invalido"
    monkeypatch.undo()
    assert len(_listar(client, condominio).json()) == 1


def test_convite_expirado_da_o_mesmo_404(client, db):
    condominio = _condominio(client)
    codigo = _convidar(client, condominio).json()["codigo"]
    db.query(models.ConviteAdmin).filter_by(codigo_hash=hash_token(codigo)).update(
        {"expira_em": datetime.now(timezone.utc) - timedelta(minutes=1)}
    )
    db.commit()
    errado = _entrar(client, "ABCDEFGH")
    expirado = _entrar(client, codigo)
    assert expirado.status_code == errado.status_code == 404
    assert expirado.json()["mensagem"] == errado.json()["mensagem"]
    assert expirado.json()["codigo"] == errado.json()["codigo"] == "convite_invalido"


def test_21_tentativa_falhada_da_429_e_codigo_certo_nao_conta(client):
    condominio = _condominio(client)
    for _ in range(router.CONVITES_INVALIDOS_POR_IP - 1):
        assert _entrar(client, "ZZZZZZZZ").status_code == 404
    # Uma entrada com sucesso pelo meio não conta para o limite.
    codigo = _convidar(client, condominio).json()["codigo"]
    assert _entrar(client, codigo).status_code == 201
    assert _entrar(client, "ZZZZZZZZ").status_code == 404  # 20.ª falhada
    r = _entrar(client, "ZZZZZZZZ")  # 21.ª falhada
    assert r.status_code == 429


def test_ip_bloqueado_recebe_429_mesmo_com_o_codigo_certo(client, db):
    """O limite trava a adivinha: depois de 20 falhas, nem um código certo é procurado."""
    condominio = _condominio(client)
    codigo = _convidar(client, condominio).json()["codigo"]
    for _ in range(router.CONVITES_INVALIDOS_POR_IP):
        assert _entrar(client, "ZZZZZZZZ").status_code == 404

    r = _entrar(client, codigo)
    assert r.status_code == 429
    convite = db.query(models.ConviteAdmin).filter_by(codigo_hash=hash_token(codigo)).one()
    db.refresh(convite)
    assert convite.usado_em is None
    assert len(_listar(client, condominio).json()) == 1


@pytest.mark.parametrize(
    "corpo",
    [
        {"codigo": "ABCDEFGH"},
        {"nome": "Rui"},
        {"codigo": "ABCDEFGH", "nome": "   "},
        {"codigo": "ABCDEFGH", "nome": "Rui", "extra": 1},
    ],
)
def test_pedido_invalido_da_422(client, corpo):
    assert client.post("/administradores", json=corpo).status_code == 422


# --- Limite de 5 ----------------------------------------------------------------


def test_limite_de_5_administradores(client):
    condominio = _condominio(client)
    for i in range(4):
        _novo_admin(client, condominio, f"Admin {i}")
    assert len(_listar(client, condominio).json()) == 5

    r = _convidar(client, condominio)
    assert r.status_code == 409
    assert r.json()["codigo"] == "limite_administradores"


def test_convite_gerado_antes_do_limite_da_409_ao_usar(client, db):
    condominio = _condominio(client)
    guardado = _convidar(client, condominio).json()["codigo"]
    for i in range(4):
        _novo_admin(client, condominio, f"Admin {i}")

    r = _entrar(client, guardado, "Sexto")
    assert r.status_code == 409
    assert r.json()["codigo"] == "limite_administradores"
    # O convite não fica gasto: serve se alguém sair (US-30).
    convite = db.query(models.ConviteAdmin).filter_by(codigo_hash=hash_token(guardado)).one()
    db.refresh(convite)
    assert convite.usado_em is None


@pytest.mark.skipif(
    not TEST_DATABASE_URL.startswith("postgresql"),
    reason="O SQLite não tem SELECT ... FOR UPDATE; o job de PostgreSQL do PR corre este teste.",
)
def test_dois_convites_usados_em_simultaneo_nao_passam_o_limite(client):
    """Com 4 administradores, dois convites diferentes em simultâneo criam só um.

    Em READ COMMITTED, bloquear as linhas dos administradores não chega: o segundo
    pedido não vê a linha que o primeiro inseriu. Por isso bloqueia-se a linha do
    condomínio e só depois se conta.
    """
    condominio = _condominio(client)
    for i in range(3):
        _novo_admin(client, condominio, f"Admin {i}")
    codigos = [_convidar(client, condominio).json()["codigo"] for _ in range(2)]

    def sessao_por_pedido():
        with TestingSession() as sessao:
            yield sessao

    app.dependency_overrides[get_db] = sessao_por_pedido
    a_espera = text(
        "SELECT count(*) FROM pg_stat_activity"
        " WHERE datname = current_database() AND wait_event_type = 'Lock'"
    )
    with ThreadPoolExecutor(2) as executor, TestingSession() as bloqueio:
        # Com a linha do condomínio bloqueada, os dois pedidos ficam à espera já com o
        # convite lido, como se chegassem no mesmo instante.
        bloqueio.query(models.Condominio).filter_by(id=condominio["id"]).with_for_update().one()
        pedidos = [
            executor.submit(_entrar, client, codigo, f"Novo {i}") for i, codigo in enumerate(codigos)
        ]
        try:
            limite = time.monotonic() + 10
            with engine_test.connect().execution_options(isolation_level="AUTOCOMMIT") as ligacao:
                while ligacao.scalar(a_espera) < 2:
                    assert time.monotonic() < limite, "Os dois pedidos não ficaram à espera da linha."
                    time.sleep(0.05)
        finally:
            bloqueio.rollback()
        respostas = [p.result(timeout=10) for p in pedidos]

    assert sorted(r.status_code for r in respostas) == [201, 409]
    assert len(_listar(client, condominio).json()) == 5


def test_administrador_removido_nao_conta_para_o_limite(client, db):
    condominio = _condominio(client)
    for i in range(4):
        _novo_admin(client, condominio, f"Admin {i}")
    db.query(models.Administrador).filter_by(nome="Admin 0").update(
        {"removido_em": datetime.now(timezone.utc)}
    )
    db.commit()
    assert _convidar(client, condominio).status_code == 201
    assert "Admin 0" not in [a["nome"] for a in _listar(client, condominio).json()]


# --- Autorização e isolamento ---------------------------------------------------


def test_residente_nao_lista_nem_convida(client):
    condominio = _condominio(client)
    fracao_id = condominio["fracoes"][0]["id"]
    token = client.post(
        f"/fracoes/{fracao_id}/qr", headers=auth(condominio["credencial_admin"])
    ).json()["token"]
    residente = client.post("/identidades", json={"token": token, "nome": "Marta"}).json()
    assert _listar(client, condominio, residente["credencial"]).status_code == 403
    assert _convidar(client, condominio, residente["credencial"]).status_code == 403


def test_sem_credencial_da_401(client):
    condominio = _condominio(client)
    assert client.get(f"/condominios/{condominio['id']}/administradores").status_code == 401
    assert client.post(f"/condominios/{condominio['id']}/convites-admin").status_code == 401


def test_outro_condominio_da_404(client):
    condominio = _condominio(client)
    outro = _condominio(client)
    assert _listar(client, outro, condominio["credencial_admin"]).status_code == 404
    assert _convidar(client, outro, condominio["credencial_admin"]).status_code == 404


# --- Quem fez cada ação ---------------------------------------------------------


def test_historico_mostra_o_nome_do_administrador_so_a_administradores(client):
    condominio = _condominio(client)
    rui = _novo_admin(client, condominio)
    fracao_id = condominio["fracoes"][0]["id"]
    token = client.post(f"/fracoes/{fracao_id}/qr", headers=auth(rui["credencial"])).json()["token"]
    residente = client.post("/identidades", json={"token": token, "nome": "Marta"}).json()
    reporte = reportar(client, residente["credencial"], "Fuga de água").json()
    client.patch(
        f"/reportes/{reporte['id']}/estado",
        headers=auth(rui["credencial"]),
        json={"estado": "em_curso", "nota": "Canalizador chamado"},
    )

    visto_por_ana = client.get(
        f"/reportes/{reporte['id']}", headers=auth(condominio["credencial_admin"])
    ).json()["historico"]
    assert [(h["autor_tipo"], h["autor_nome"]) for h in visto_por_ana] == [
        ("sistema", None),
        ("administrador", "Rui Matos"),
    ]

    visto_pelo_residente = client.get(
        f"/reportes/{reporte['id']}", headers=auth(residente["credencial"])
    ).json()["historico"]
    assert all(h["autor_nome"] is None for h in visto_pelo_residente)
    assert visto_pelo_residente[1]["autor_tipo"] == "administrador"


def test_ata_regista_o_nome_de_quem_aprovou(client, db):
    condominio = _condominio(client)
    rui = _novo_admin(client, condominio)
    cond = db.get(models.Condominio, condominio["id"])
    reuniao = _reuniao(db, cond)
    _ata(db, reuniao)

    r = _aprovar(client, reuniao.id, rui["credencial"])
    assert r.status_code == 200
    assert r.json()["aprovada_por"] == rui["id"]
    assert r.json()["aprovada_por_nome"] == "Rui Matos"
