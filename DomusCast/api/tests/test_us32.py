"""US-32: o administrador oculta e repõe um reporte com dados de terceiros."""

import pytest
from sqlalchemy import event
from sqlalchemy.exc import OperationalError

from app import models, rate_limit
from app.routers import reportes as router
from app.security import hash_token
from tests.conftest import TEST_DATABASE_URL, engine_test
from tests.test_reportes import (
    _form,
    _headers,
    _imagem,
    auth,
    criar_duas_sessoes_na_mesma_fracao,
    criar_sessao,
    reportar,
)

MOTIVO = "Fotografia identifica um vizinho."


@pytest.fixture(autouse=True)
def limpar_rate_limit():
    # Cada teste cria um condomínio; o limite de pedidos não deve passar de um teste para o outro.
    rate_limit.reset()
    yield
    rate_limit.reset()


def _ocultar(client, credencial, reporte_id, oculto=True, motivo=MOTIVO):
    return client.put(
        f"/reportes/{reporte_id}/oculto",
        headers=auth(credencial),
        json={"oculto": oculto, "motivo": motivo},
    )


def _preparar(client):
    """Reporte da Marta (autora), com o Rui como vizinho."""
    admin, marta, rui, _ = criar_duas_sessoes_na_mesma_fracao(client)
    reporte_id = reportar(client, marta, "Carro mal estacionado").json()["id"]
    return admin, marta, rui, reporte_id


def _estado_bd(db, reporte_id):
    """Tudo o que ocultar pode mudar, para confirmar que um pedido recusado não muda nada."""
    db.expire_all()
    reporte = db.get(models.Reporte, reporte_id)
    historico = [
        (h.acao, h.estado_anterior, h.estado_novo, h.nota, h.autor_tipo, h.autor_id)
        for h in db.query(models.ReporteHistorico)
        .filter_by(reporte_id=reporte_id)
        .order_by(models.ReporteHistorico.id)
    ]
    return reporte.oculto_em, reporte.oculto_por, reporte.estado, historico


def _ids(client, credencial, query=""):
    return [r["id"] for r in client.get(f"/reportes{query}", headers=auth(credencial)).json()]


def test_ocultar_e_repor_ficam_no_historico_com_autor_e_motivo(client, db):
    admin, _, _, reporte_id = _preparar(client)
    administrador = db.query(models.Administrador).filter_by(credencial_hash=hash_token(admin)).one()
    client.patch(
        f"/reportes/{reporte_id}/estado", headers=auth(admin), json={"estado": "em_curso", "nota": "A ver"}
    )

    ocultado = _ocultar(client, admin, reporte_id, motivo=f"  {MOTIVO}  ")

    assert ocultado.status_code == 200
    corpo = ocultado.json()
    assert corpo["oculto"] is True
    assert corpo["estado"] == "em_curso"
    ultima = corpo["historico"][-1]
    assert (ultima["acao"], ultima["nota"], ultima["autor_tipo"]) == ("ocultado", MOTIVO, "administrador")
    oculto_em, oculto_por, _, _ = _estado_bd(db, reporte_id)
    assert oculto_em is not None
    assert oculto_por == administrador.id

    reposto = _ocultar(client, admin, reporte_id, oculto=False, motivo="Fotografia verificada")

    assert reposto.status_code == 200
    assert reposto.json()["oculto"] is False
    assert [h["acao"] for h in reposto.json()["historico"]] == ["estado", "estado", "ocultado", "reposto"]
    oculto_em, oculto_por, estado, historico = _estado_bd(db, reporte_id)
    em_curso = models.EstadoReporte.em_curso
    assert (oculto_em, oculto_por, estado) == (None, None, em_curso)
    assert historico[2:] == [
        (models.AcaoHistorico.ocultado, em_curso, em_curso, MOTIVO, "administrador", administrador.id),
        (models.AcaoHistorico.reposto, em_curso, em_curso, "Fotografia verificada", "administrador", administrador.id),
    ]


def test_residentes_e_autor_deixam_de_ver_e_voltam_a_ver(client, tmp_path, monkeypatch):
    monkeypatch.setattr(router, "MEDIA_ROOT", tmp_path)
    admin, marta, rui, outro = _preparar(client)
    reporte_id = client.post("/reportes", headers=_headers(marta, "com-foto"), files={
        **_form("Matrícula à vista", foto_alt="Carro na garagem"),
        "foto": ("foto.jpg", _imagem(), "image/jpeg"),
    }).json()["id"]
    rotas = (f"/reportes/{reporte_id}", f"/reportes/{reporte_id}/foto")

    assert _ocultar(client, admin, reporte_id).status_code == 200

    for residente in (marta, rui):
        assert _ids(client, residente) == [outro]
        assert reporte_id not in _ids(client, residente, "?estado=aberto")
        inexistente = client.get("/reportes/999999", headers=auth(residente)).json()
        for rota in rotas:
            resposta = client.get(rota, headers=auth(residente))
            assert resposta.status_code == 404
            # A mesma resposta de um reporte que não existe (TM-06).
            assert {**resposta.json(), "request_id": ""} == {**inexistente, "request_id": ""}
    assert _ids(client, marta, "?filtro=meus") == [outro]

    # O administrador continua a ver a lista, o detalhe e a foto.
    lista = {r["id"]: r["oculto"] for r in client.get("/reportes", headers=auth(admin)).json()}
    assert lista == {reporte_id: True, outro: False}
    for rota in rotas:
        assert client.get(rota, headers=auth(admin)).status_code == 200

    assert _ocultar(client, admin, reporte_id, oculto=False).status_code == 200
    for residente in (marta, rui):
        assert reporte_id in _ids(client, residente)
        for rota in rotas:
            assert client.get(rota, headers=auth(residente)).status_code == 200


def test_co_reporter_tambem_deixa_de_ver(client):
    admin, _, rui, original = _preparar(client)
    repetido = reportar(client, rui, "Carro a tapar a saída").json()["id"]
    assert client.post(
        f"/reportes/{repetido}/duplicado", headers=auth(admin), json={"original_id": original}
    ).status_code == 200
    assert original in _ids(client, rui, "?filtro=meus")

    assert _ocultar(client, admin, original).status_code == 200

    assert _ids(client, rui, "?filtro=meus") == [repetido]


def test_reenvio_da_fila_nao_diz_ao_autor_que_esta_oculto(client):
    admin, marta, _, _ = _preparar(client)
    pedido = {"headers": _headers(marta, "fila"), "files": _form("Da fila local")}
    reporte_id = client.post("/reportes", **pedido).json()["id"]
    assert _ocultar(client, admin, reporte_id).status_code == 200

    reenvio = client.post("/reportes", **pedido)

    # O 200 deixa a app tirar o reporte da fila (US-18), sem criar outro.
    assert reenvio.status_code == 200
    assert (reenvio.json()["id"], reenvio.json()["oculto"]) == (reporte_id, False)


def test_reporte_resolvido_pode_ser_ocultado(client):
    admin, _, _, reporte_id = _preparar(client)
    for estado in ("em_curso", "resolvido"):
        assert client.patch(
            f"/reportes/{reporte_id}/estado", headers=auth(admin), json={"estado": estado, "nota": "x"}
        ).status_code == 200

    resposta = _ocultar(client, admin, reporte_id)

    assert resposta.status_code == 200
    assert resposta.json()["estado"] == "resolvido"


@pytest.mark.parametrize(("oculto", "codigo"), [(True, "ja_oculto"), (False, "nao_oculto")])
def test_repetir_a_acao_devolve_409_sem_mudar_nada(client, db, oculto, codigo):
    admin, _, _, reporte_id = _preparar(client)
    if oculto:
        assert _ocultar(client, admin, reporte_id).status_code == 200
    antes = _estado_bd(db, reporte_id)

    resposta = _ocultar(client, admin, reporte_id, oculto=oculto, motivo="Outra vez")

    assert resposta.status_code == 409
    assert resposta.json()["codigo"] == codigo
    assert _estado_bd(db, reporte_id) == antes


@pytest.mark.parametrize(
    "corpo",
    [
        {"oculto": True, "motivo": ""},
        {"oculto": True, "motivo": "   "},
        {"oculto": True, "motivo": "x" * 501},
        {"oculto": True},
        {"motivo": MOTIVO},
        {"oculto": "sim", "motivo": MOTIVO},
        {"oculto": True, "motivo": MOTIVO, "oculto_por": 1},
    ],
)
def test_campos_invalidos_devolvem_422(client, db, corpo):
    admin, _, _, reporte_id = _preparar(client)
    antes = _estado_bd(db, reporte_id)
    resposta = client.put(f"/reportes/{reporte_id}/oculto", headers=auth(admin), json=corpo)
    assert resposta.status_code == 422
    assert resposta.json()["codigo"] == "dados_invalidos"
    assert _estado_bd(db, reporte_id) == antes


def test_motivo_com_500_caracteres_e_aceite(client):
    admin, _, _, reporte_id = _preparar(client)
    assert _ocultar(client, admin, reporte_id, motivo="x" * 500).status_code == 200


def test_autorizacao_e_isolamento_do_condominio(client, db):
    admin, marta, _, reporte_id = _preparar(client)
    outro_admin, _, _, _ = criar_sessao(client)
    antes = _estado_bd(db, reporte_id)

    sem_credencial = client.put(f"/reportes/{reporte_id}/oculto", json={"oculto": True, "motivo": MOTIVO})
    assert sem_credencial.status_code == 401
    assert _ocultar(client, marta, reporte_id).status_code == 403
    assert _ocultar(client, outro_admin, reporte_id).status_code == 404
    assert _ocultar(client, admin, 999999).status_code == 404
    assert _estado_bd(db, reporte_id) == antes


def test_falha_da_base_de_dados_devolve_503_sem_ocultar(client, db, monkeypatch):
    admin, _, _, reporte_id = _preparar(client)
    antes = _estado_bd(db, reporte_id)

    def falhar():
        raise OperationalError("COMMIT", {}, Exception("ligação perdida"))

    monkeypatch.setattr(db, "commit", falhar)
    resposta = _ocultar(client, admin, reporte_id)
    monkeypatch.undo()

    assert resposta.status_code == 503
    assert resposta.json()["codigo"] == "servico_indisponivel"
    assert resposta.headers["retry-after"] == "5"
    assert _estado_bd(db, reporte_id) == antes


@pytest.mark.skipif(
    not TEST_DATABASE_URL.startswith("postgresql"),
    reason="O SQLite não tem SELECT ... FOR UPDATE; o job de PostgreSQL do PR corre este teste.",
)
def test_bloqueia_o_reporte_antes_de_ocultar(client):
    admin, _, _, reporte_id = _preparar(client)
    instrucoes = []

    def guardar(_conn, _cursor, sql, _params, _context, _many):
        instrucoes.append(sql)

    event.listen(engine_test, "before_cursor_execute", guardar)
    try:
        assert _ocultar(client, admin, reporte_id).status_code == 200
    finally:
        event.remove(engine_test, "before_cursor_execute", guardar)

    assert len([s for s in instrucoes if "FOR UPDATE" in s]) == 1
