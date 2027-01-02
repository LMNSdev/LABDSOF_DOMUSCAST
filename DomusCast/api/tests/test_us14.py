"""US-14: aviso de risco ligado a um reporte, arquivado quando o reporte é resolvido."""

import time
from concurrent.futures import ThreadPoolExecutor

import pytest
from sqlalchemy import text
from sqlalchemy.exc import OperationalError

from app import models, rate_limit
from app.database import get_db
from app.main import app
from tests.conftest import TEST_DATABASE_URL, TestingSession, engine_test
from tests.test_reportes import auth, criar_duas_sessoes_na_mesma_fracao, criar_sessao, reportar

RISCO = {"titulo": "Buraco no chão", "texto": "Cuidado ao passar.", "local": "Porta da garagem, piso -1"}


@pytest.fixture(autouse=True)
def limpar_rate_limit():
    # Cada teste cria um condomínio; o limite de pedidos não deve passar de um teste para o outro.
    rate_limit.reset()
    yield
    rate_limit.reset()


@pytest.fixture
def cenario(client):
    """Administrador, a Marta (autora do reporte), o Rui (vizinho) e o reporte."""
    admin, marta, rui, _ = criar_duas_sessoes_na_mesma_fracao(client)
    reporte_id = reportar(client, marta, "Buraco junto à garagem", mostrar_nome="true").json()["id"]
    return admin, marta, rui, reporte_id


def _avisar(client, credencial, reporte, **campos):
    return client.post(
        "/avisos", headers=auth(credencial), json={**RISCO, "reporte_id": reporte, **campos}
    )


def _listar(client, credencial, arquivados=False):
    resposta = client.get("/avisos", headers=auth(credencial), params={"arquivados": arquivados})
    assert resposta.status_code == 200, resposta.text
    return resposta.json()


def _detalhe(client, credencial, reporte_id):
    resposta = client.get(f"/reportes/{reporte_id}", headers=auth(credencial))
    assert resposta.status_code == 200, resposta.text
    return resposta.json()


def _mudar(client, admin, reporte_id, estado):
    return client.patch(
        f"/reportes/{reporte_id}/estado", headers=auth(admin), json={"estado": estado, "nota": "Nota"}
    )


def _resolver(client, admin, reporte_id):
    assert _mudar(client, admin, reporte_id, "em_curso").status_code == 200
    resposta = _mudar(client, admin, reporte_id, "resolvido")
    assert resposta.status_code == 200, resposta.text
    return resposta.json()


def _duplicar(client, admin, reporte_id, original_id):
    return client.post(
        f"/reportes/{reporte_id}/duplicado", headers=auth(admin), json={"original_id": original_id}
    )


def _ocultar(client, admin, reporte_id, oculto=True):
    resposta = client.put(
        f"/reportes/{reporte_id}/oculto", headers=auth(admin), json={"oculto": oculto, "motivo": "Motivo"}
    )
    assert resposta.status_code == 200, resposta.text
    return resposta.json()


def _confirmar_409(resposta, codigo):
    assert (resposta.status_code, resposta.json()["codigo"]) == (409, codigo)


def test_aviso_ligado_visivel_a_todos_sem_identificar_ninguem(client, cenario):
    admin, marta, rui, reporte_id = cenario
    # O Rui passa a co-reporter: também não pode aparecer no aviso.
    repetido = reportar(client, rui, "Chão partido").json()["id"]
    assert _duplicar(client, admin, repetido, reporte_id).status_code == 200
    antes = _detalhe(client, admin, reporte_id)

    resposta = _avisar(client, admin, reporte_id, local="  Porta da garagem, piso -1 ")

    assert resposta.status_code == 201, resposta.text
    aviso = resposta.json()
    # A lista exata de campos garante que não há autor, co-reporters nem fração.
    assert set(aviso) == {
        "id", "titulo", "texto", "local", "reporte_id", "reporte_resolvido", "publicado_em", "arquivado_em",
    }
    assert {c: aviso[c] for c in RISCO} == RISCO
    assert (aviso["reporte_id"], aviso["reporte_resolvido"], aviso["arquivado_em"]) == (reporte_id, False, None)
    for credencial in (admin, marta, rui):
        resposta = client.get("/avisos", headers=auth(credencial))
        assert resposta.json() == [aviso]
        assert "Marta" not in resposta.text and "Rui" not in resposta.text

    # Só muda a indicação de que há um aviso ativo, e só para o administrador.
    assert antes["aviso_ativo_id"] is None
    assert _detalhe(client, admin, reporte_id) == {**antes, "aviso_ativo_id": aviso["id"]}
    assert _detalhe(client, rui, reporte_id)["aviso_ativo_id"] is None


def test_resolver_arquiva_o_aviso(client, cenario):
    admin, _, rui, reporte_id = cenario
    geral = client.post("/avisos", headers=auth(admin), json={"titulo": "Água", "texto": "Corte"}).json()
    aviso = _avisar(client, admin, reporte_id).json()

    # Em curso, o risco mantém-se e o aviso também.
    assert _mudar(client, admin, reporte_id, "em_curso").json()["aviso_ativo_id"] == aviso["id"]
    assert [a["id"] for a in _listar(client, rui)] == [aviso["id"], geral["id"]]

    assert _mudar(client, admin, reporte_id, "resolvido").json()["aviso_ativo_id"] is None

    assert _listar(client, rui) == [geral]
    [arquivado] = _listar(client, rui, arquivados=True)
    assert arquivado["arquivado_em"] is not None
    assert arquivado == {**aviso, "reporte_resolvido": True, "arquivado_em": arquivado["arquivado_em"]}


def test_fechar_como_duplicado_passa_o_aviso_para_o_original(client, cenario):
    admin, _, rui, original = cenario
    repetido = reportar(client, rui, "Chão partido").json()["id"]
    aviso = _avisar(client, admin, repetido).json()

    assert _duplicar(client, admin, repetido, original).json()["aviso_ativo_id"] is None

    # O risco continua no original, e o aviso não sai do quadro.
    assert _detalhe(client, admin, original)["aviso_ativo_id"] == aviso["id"]
    assert _listar(client, rui) == [{**aviso, "reporte_id": original}]
    assert _listar(client, rui, arquivados=True) == []

    _resolver(client, admin, original)
    assert _listar(client, rui) == []
    [arquivado] = _listar(client, rui, arquivados=True)
    assert (arquivado["reporte_id"], arquivado["reporte_resolvido"]) == (original, True)


def test_fechar_um_duplicado_oculto_arquiva_o_aviso_sem_o_passar(client, cenario):
    """O texto pode identificar alguém: ligado a um original visível, voltava aos residentes."""
    admin, marta, rui, original = cenario
    repetido = reportar(client, rui, "Chão partido").json()["id"]
    aviso = _avisar(client, admin, repetido).json()
    _ocultar(client, admin, repetido)

    assert _duplicar(client, admin, repetido, original).status_code == 200

    assert _detalhe(client, admin, original)["aviso_ativo_id"] is None
    for residente in (marta, rui):
        assert _listar(client, residente) == []
        assert _listar(client, residente, arquivados=True) == []
    [arquivado] = _listar(client, admin, arquivados=True)
    assert (arquivado["id"], arquivado["reporte_id"]) == (aviso["id"], repetido)


def test_fechar_como_duplicado_nao_reativa_um_aviso_arquivado(client, cenario):
    admin, _, rui, original = cenario
    repetido = reportar(client, rui, "Chão partido").json()["id"]
    aviso = _avisar(client, admin, repetido).json()
    arquivado = client.post(f"/avisos/{aviso['id']}/arquivar", headers=auth(admin)).json()

    assert _duplicar(client, admin, repetido, original).status_code == 200

    assert _listar(client, rui) == []
    assert _listar(client, rui, arquivados=True) == [arquivado]


def test_fechar_como_duplicado_com_aviso_no_original_arquiva_o_do_duplicado(client, cenario):
    admin, _, rui, original = cenario
    repetido = reportar(client, rui, "Chão partido").json()["id"]
    do_original = _avisar(client, admin, original).json()
    do_repetido = _avisar(client, admin, repetido).json()

    resposta = _duplicar(client, admin, repetido, original)

    assert resposta.json()["aviso_ativo_id"] is None
    assert _listar(client, rui) == [do_original]
    [arquivado] = _listar(client, rui, arquivados=True)
    # O risco continua no original.
    assert (arquivado["id"], arquivado["reporte_resolvido"]) == (do_repetido["id"], False)


def test_resolver_nao_muda_a_data_de_um_aviso_arquivado_a_mao(client, cenario):
    admin, _, _, reporte_id = cenario
    aviso = _avisar(client, admin, reporte_id).json()
    arquivado = client.post(f"/avisos/{aviso['id']}/arquivar", headers=auth(admin)).json()
    assert (arquivado["reporte_id"], arquivado["reporte_resolvido"]) == (reporte_id, False)

    _resolver(client, admin, reporte_id)

    [depois] = _listar(client, admin, arquivados=True)
    assert depois == {**arquivado, "reporte_resolvido": True}


def test_um_aviso_ativo_por_reporte(client, cenario):
    admin, marta, _, reporte_id = cenario
    primeiro = _avisar(client, admin, reporte_id).json()

    _confirmar_409(_avisar(client, admin, reporte_id, titulo="Outro"), "aviso_ja_existe")
    assert _listar(client, admin) == [primeiro]

    # Outro reporte pode ter o seu, e este também depois de arquivar o primeiro.
    outro = reportar(client, marta, "Vidro partido").json()["id"]
    assert _avisar(client, admin, outro).status_code == 201
    assert client.post(f"/avisos/{primeiro['id']}/arquivar", headers=auth(admin)).status_code == 200
    assert _avisar(client, admin, reporte_id).status_code == 201


def test_reporte_resolvido_nao_aceita_aviso(client, cenario):
    admin, _, _, reporte_id = cenario
    _resolver(client, admin, reporte_id)

    _confirmar_409(_avisar(client, admin, reporte_id), "reporte_resolvido")
    assert _listar(client, admin) == _listar(client, admin, arquivados=True) == []


def test_reporte_oculto_nao_aceita_aviso(client, cenario):
    admin, _, _, reporte_id = cenario
    _ocultar(client, admin, reporte_id)

    _confirmar_409(_avisar(client, admin, reporte_id), "reporte_oculto")
    assert _listar(client, admin) == []

    _ocultar(client, admin, reporte_id, oculto=False)
    assert _avisar(client, admin, reporte_id).status_code == 201


def test_ocultar_mantem_o_aviso_sem_revelar_o_reporte_aos_residentes(client, cenario):
    admin, marta, rui, reporte_id = cenario
    aviso = _avisar(client, admin, reporte_id).json()

    assert _ocultar(client, admin, reporte_id)["aviso_ativo_id"] == aviso["id"]

    assert _listar(client, admin) == [aviso]
    for residente in (marta, rui):
        assert _listar(client, residente) == [{**aviso, "reporte_id": None}]

    _ocultar(client, admin, reporte_id, oculto=False)
    assert _listar(client, rui) == [aviso]


@pytest.mark.parametrize("ao_resolver", [True, False], ids=["arquivado_ao_resolver", "arquivado_a_mao"])
def test_reporte_oculto_esconde_o_aviso_arquivado_aos_residentes(client, cenario, ao_resolver):
    """O texto do aviso pode identificar alguém, e um aviso não se edita nem se apaga."""
    admin, marta, rui, reporte_id = cenario
    geral = client.post("/avisos", headers=auth(admin), json={"titulo": "Água", "texto": "Corte"}).json()
    aviso = _avisar(client, admin, reporte_id).json()
    client.post(f"/avisos/{geral['id']}/arquivar", headers=auth(admin))
    if ao_resolver:
        _resolver(client, admin, reporte_id)
        _ocultar(client, admin, reporte_id)
    else:
        _ocultar(client, admin, reporte_id)
        resposta = client.post(f"/avisos/{aviso['id']}/arquivar", headers=auth(admin))
        assert resposta.status_code == 200, resposta.text

    # Os avisos gerais e os dos outros reportes não são afetados.
    for residente in (marta, rui):
        assert _listar(client, residente) == []
        assert [a["id"] for a in _listar(client, residente, arquivados=True)] == [geral["id"]]
    assert [a["id"] for a in _listar(client, admin, arquivados=True)] == [aviso["id"], geral["id"]]

    _ocultar(client, admin, reporte_id, oculto=False)
    assert [a["id"] for a in _listar(client, rui, arquivados=True)] == [aviso["id"], geral["id"]]


@pytest.mark.parametrize(
    "campos",
    [
        {"local": None},
        {"local": ""},
        {"local": "   "},
        {"local": "x" * 201},
        {"reporte_id": None},
        {"reporte_id": 0},
        {"reporte_id": 2**31},
        {"reporte_id": "abc"},
        {"titulo": ""},
        {"autor": "Marta"},
    ],
)
def test_campos_invalidos_devolvem_422_sem_publicar(client, cenario, campos):
    admin, _, _, reporte_id = cenario
    resposta = _avisar(client, admin, reporte_id, **campos)
    assert (resposta.status_code, resposta.json()["codigo"]) == (422, "dados_invalidos")
    assert _listar(client, admin) == []


def test_sem_local_ou_sem_reporte_devolve_422(client, cenario):
    admin, _, _, reporte_id = cenario
    for falta in ("local", "reporte_id"):
        corpo = {**RISCO, "reporte_id": reporte_id}
        del corpo[falta]
        assert client.post("/avisos", headers=auth(admin), json=corpo).status_code == 422
    assert _listar(client, admin) == []


def test_local_com_200_caracteres_e_aceite(client, cenario):
    admin, _, _, reporte_id = cenario
    assert _avisar(client, admin, reporte_id, local="x" * 200).status_code == 201


def test_autorizacao_e_isolamento_do_condominio(client, cenario):
    admin, marta, _, reporte_id = cenario
    outro_admin, outro_residente, _, _ = criar_sessao(client)

    assert client.post("/avisos", json={**RISCO, "reporte_id": reporte_id}).status_code == 401
    assert _avisar(client, marta, reporte_id).status_code == 403
    assert _avisar(client, outro_admin, reporte_id).status_code == 404
    assert _avisar(client, admin, 999999).status_code == 404
    assert _listar(client, admin) == _listar(client, outro_admin) == []

    assert _avisar(client, admin, reporte_id).status_code == 201
    assert _listar(client, outro_residente) == []


def _falhar(*_args, **_kwargs):
    raise OperationalError("SQL", {}, Exception("ligação perdida"))


def test_falha_ao_gravar_nao_publica_nem_resolve_nem_arquiva(client, db, cenario, monkeypatch):
    admin, _, _, reporte_id = cenario
    with monkeypatch.context() as m:
        m.setattr(db, "commit", _falhar)
        assert _avisar(client, admin, reporte_id).status_code == 503
    assert _listar(client, admin) == []

    aviso = _avisar(client, admin, reporte_id).json()
    assert _mudar(client, admin, reporte_id, "em_curso").status_code == 200
    with monkeypatch.context() as m:
        m.setattr(db, "commit", _falhar)
        assert _mudar(client, admin, reporte_id, "resolvido").status_code == 503

    # O estado e o arquivo estão na mesma transação: ou mudam os dois ou nenhum.
    detalhe = _detalhe(client, admin, reporte_id)
    assert (detalhe["estado"], detalhe["aviso_ativo_id"]) == ("em_curso", aviso["id"])
    assert _listar(client, admin) == [aviso]


def _em_simultaneo(reporte_id, *pedidos):
    """Faz os pedidos com o reporte bloqueado, para ficarem todos à espera da mesma linha."""

    def sessao_por_pedido():
        with TestingSession() as sessao:
            yield sessao

    app.dependency_overrides[get_db] = sessao_por_pedido
    a_espera = text(
        "SELECT count(*) FROM pg_stat_activity"
        " WHERE datname = current_database() AND wait_event_type = 'Lock'"
    )
    with ThreadPoolExecutor(len(pedidos)) as executor, TestingSession() as bloqueio:
        bloqueio.query(models.Reporte).filter_by(id=reporte_id).with_for_update().one()
        futuros = []
        try:
            limite = time.monotonic() + 10
            with engine_test.connect().execution_options(isolation_level="AUTOCOMMIT") as ligacao:
                # Um de cada vez, para a ordem na fila do bloqueio ser a dos argumentos.
                for pedido in pedidos:
                    futuros.append(executor.submit(pedido))
                    while ligacao.scalar(a_espera) < len(futuros):
                        assert time.monotonic() < limite, "O pedido não ficou à espera da linha."
                        time.sleep(0.05)
        finally:
            bloqueio.rollback()
        return [f.result(timeout=10) for f in futuros]


so_postgresql = pytest.mark.skipif(
    not TEST_DATABASE_URL.startswith("postgresql"),
    reason="O SQLite não tem SELECT ... FOR UPDATE; o job de PostgreSQL do PR corre este teste.",
)


@so_postgresql
def test_dois_avisos_em_simultaneo_publicam_um_so(client, cenario):
    admin, _, _, reporte_id = cenario

    respostas = _em_simultaneo(reporte_id, *[lambda: _avisar(client, admin, reporte_id)] * 2)

    assert sorted(r.status_code for r in respostas) == [201, 409]
    _confirmar_409(next(r for r in respostas if r.status_code == 409), "aviso_ja_existe")
    assert len(_listar(client, admin)) == 1


@so_postgresql
@pytest.mark.parametrize("aviso_primeiro", [True, False])
def test_avisar_e_resolver_em_simultaneo_nao_deixa_um_aviso_ativo(client, cenario, aviso_primeiro):
    admin, _, _, reporte_id = cenario
    assert _mudar(client, admin, reporte_id, "em_curso").status_code == 200
    pedidos = [
        lambda: _avisar(client, admin, reporte_id),
        lambda: _mudar(client, admin, reporte_id, "resolvido"),
    ]

    respostas = _em_simultaneo(reporte_id, *(pedidos if aviso_primeiro else pedidos[::-1]))

    avisar, resolver = respostas if aviso_primeiro else respostas[::-1]
    assert resolver.status_code == 200
    assert _listar(client, admin) == []
    if avisar.status_code == 201:
        assert len(_listar(client, admin, arquivados=True)) == 1
    else:
        _confirmar_409(avisar, "reporte_resolvido")


@so_postgresql
@pytest.mark.parametrize("aviso_primeiro", [True, False])
def test_avisar_no_original_e_duplicar_em_simultaneo_deixa_um_so_aviso_ativo(client, cenario, aviso_primeiro):
    admin, _, rui, original = cenario
    repetido = reportar(client, rui, "Chão partido").json()["id"]
    do_repetido = _avisar(client, admin, repetido).json()
    pedidos = [
        lambda: _avisar(client, admin, original),
        lambda: _duplicar(client, admin, repetido, original),
    ]

    respostas = _em_simultaneo(original, *(pedidos if aviso_primeiro else pedidos[::-1]))

    avisar, duplicar = respostas if aviso_primeiro else respostas[::-1]
    assert duplicar.status_code == 200
    [ativo] = _listar(client, admin)
    assert ativo["reporte_id"] == original
    if aviso_primeiro:
        assert ativo["id"] == avisar.json()["id"]
    else:
        _confirmar_409(avisar, "aviso_ja_existe")
        assert ativo["id"] == do_repetido["id"]
