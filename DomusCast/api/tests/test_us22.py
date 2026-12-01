"""US-22: o administrador marca um reporte como duplicado de outro sem perder quem o fez."""

from datetime import datetime, timezone

import pytest
from sqlalchemy import event
from sqlalchemy.exc import OperationalError

from app import models, rate_limit
from app.security import hash_token
from tests.conftest import TEST_DATABASE_URL, engine_test
from tests.test_reportes import auth, criar_duas_sessoes_na_mesma_fracao, criar_sessao, reportar


@pytest.fixture(autouse=True)
def limpar_rate_limit():
    # Cada teste cria um condomínio; o limite de pedidos não deve passar de um teste para o outro.
    rate_limit.reset()
    yield
    rate_limit.reset()


def _marcar(client, credencial, reporte_id, original_id):
    return client.post(
        f"/reportes/{reporte_id}/duplicado", headers=auth(credencial), json={"original_id": original_id}
    )


def _preparar(client):
    """Original da Marta e repetido do Rui, na mesma fração e condomínio."""
    admin, marta, rui, _ = criar_duas_sessoes_na_mesma_fracao(client)
    original = reportar(client, marta, "Luz da entrada fundida", mostrar_nome="true").json()["id"]
    repetido = reportar(client, rui, "Luz fundida na entrada", mostrar_nome="true").json()["id"]
    return admin, marta, rui, original, repetido


def _identidade(db, nome):
    return db.query(models.Identidade).filter_by(nome=nome).order_by(models.Identidade.id.desc()).first()


def _estado_bd(db, *ids):
    """Tudo o que a marcação pode mudar, para confirmar que um pedido recusado não muda nada."""
    db.expire_all()
    reportes = [(r.id, r.estado, r.duplicado_de_id) for r in db.query(models.Reporte).filter(models.Reporte.id.in_(ids))]
    historico = db.query(models.ReporteHistorico).filter(models.ReporteHistorico.reporte_id.in_(ids)).count()
    seguidores = [(s.reporte_id, s.identidade_id, s.tipo) for s in db.query(models.ReporteSeguidor)
                  .filter(models.ReporteSeguidor.reporte_id.in_(ids))]
    return sorted(reportes), historico, sorted(seguidores)


def test_marca_duplicado_fecha_liga_e_junta_co_reporter(client, db):
    admin, marta, rui, original, repetido = _preparar(client)
    administrador = db.query(models.Administrador).filter_by(credencial_hash=hash_token(admin)).one()

    resposta = _marcar(client, admin, repetido, original)

    assert resposta.status_code == 200
    corpo = resposta.json()
    assert corpo["estado"] == "resolvido"
    assert corpo["duplicado_de_id"] == original
    assert corpo["historico"][-1]["nota"] == f"Reporte duplicado do #{original}"
    assert corpo["historico"][-1]["estado_anterior"] == "aberto"
    assert corpo["historico"][-1]["autor_tipo"] == "administrador"
    entrada = db.query(models.ReporteHistorico).filter_by(reporte_id=repetido).order_by(models.ReporteHistorico.id.desc()).first()
    assert entrada.autor_id == administrador.id

    # O autor do repetido passa a co-reporter do original e vê-o em «Os meus reportes».
    assert original in [r["id"] for r in client.get("/reportes?filtro=meus", headers=auth(rui)).json()]
    # O estado do original não muda e o seu histórico não ganha entradas.
    detalhe_admin = client.get(f"/reportes/{original}", headers=auth(admin)).json()
    assert detalhe_admin["estado"] == "aberto"
    assert len(detalhe_admin["historico"]) == 1
    # Só o administrador vê os reporters do original.
    assert detalhe_admin["co_reporters"] == [{"nome": "Rui Costa", "fracao": "A", "removido": False}]
    assert client.get(f"/reportes/{original}", headers=auth(marta)).json()["co_reporters"] is None
    assert client.get(f"/reportes/{original}", headers=auth(rui)).json()["co_reporters"] is None
    # Os residentes veem a ligação no repetido.
    lista = client.get("/reportes", headers=auth(marta)).json()
    assert next(r for r in lista if r["id"] == repetido)["duplicado_de_id"] == original


def test_reporte_em_curso_tambem_pode_ser_marcado(client, db):
    admin, _, _, original, repetido = _preparar(client)
    assert client.patch(
        f"/reportes/{repetido}/estado", headers=auth(admin), json={"estado": "em_curso", "nota": "A ver"}
    ).status_code == 200

    resposta = _marcar(client, admin, repetido, original)

    assert resposta.status_code == 200
    assert resposta.json()["historico"][-1]["estado_anterior"] == "em_curso"


def test_autor_do_original_nao_passa_a_co_reporter(client, db):
    admin, marta, _, original, _ = _preparar(client)
    repetido = reportar(client, marta, "Luz outra vez").json()["id"]

    assert _marcar(client, admin, repetido, original).status_code == 200

    assert db.query(models.ReporteSeguidor).filter_by(reporte_id=original).count() == 0


def test_seguidor_do_original_passa_a_co_reporter(client, db):
    admin, _, _, original, repetido = _preparar(client)
    rui = _identidade(db, "Rui Costa")
    db.add(models.ReporteSeguidor(reporte_id=original, identidade_id=rui.id, tipo=models.TipoSeguidor.seguidor))
    db.commit()

    assert _marcar(client, admin, repetido, original).status_code == 200

    db.expire_all()
    relacoes = db.query(models.ReporteSeguidor).filter_by(reporte_id=original).all()
    assert [(r.identidade_id, r.tipo) for r in relacoes] == [(rui.id, models.TipoSeguidor.co_reporter)]


def test_segundo_duplicado_do_mesmo_autor_nao_repete_a_relacao(client, db):
    admin, _, rui, original, repetido = _preparar(client)
    outro = reportar(client, rui, "Entrada sem luz").json()["id"]

    assert _marcar(client, admin, repetido, original).status_code == 200
    assert _marcar(client, admin, outro, original).status_code == 200

    assert db.query(models.ReporteSeguidor).filter_by(reporte_id=original).count() == 1


def test_autor_removido_nao_passa_a_co_reporter(client, db):
    admin, _, _, original, repetido = _preparar(client)
    rui = _identidade(db, "Rui Costa")
    rui.removida_em = datetime.now(timezone.utc)
    db.commit()

    assert _marcar(client, admin, repetido, original).status_code == 200

    assert db.query(models.ReporteSeguidor).filter_by(reporte_id=original).count() == 0


def test_co_reporter_removido_aparece_ao_administrador_sem_nome(client, db):
    admin, _, _, original, repetido = _preparar(client)
    assert _marcar(client, admin, repetido, original).status_code == 200
    rui = _identidade(db, "Rui Costa")
    rui.removida_em = datetime.now(timezone.utc)
    db.commit()

    # A credencial do Rui deixa de valer; o administrador continua a ver a fração.
    detalhe = client.get(f"/reportes/{original}", headers=auth(admin)).json()
    assert detalhe["co_reporters"] == [{"nome": None, "fracao": "A", "removido": True}]


@pytest.mark.parametrize(
    ("caso", "codigo"),
    [
        ("igual", "reporte_igual"),
        ("reporte_ja_duplicado", "reporte_ja_duplicado"),
        ("original_ja_duplicado", "original_ja_duplicado"),
        ("ciclo", "original_ja_duplicado"),
        ("reporte_resolvido", "reporte_resolvido"),
        ("original_resolvido", "original_resolvido"),
    ],
)
def test_marcacoes_recusadas_nao_mudam_nada(client, db, caso, codigo):
    admin, marta, _, original, repetido = _preparar(client)
    terceiro = reportar(client, marta, "Terceiro").json()["id"]

    def resolver(reporte_id):
        for estado in ("em_curso", "resolvido"):
            assert client.patch(
                f"/reportes/{reporte_id}/estado", headers=auth(admin), json={"estado": estado, "nota": "x"}
            ).status_code == 200

    alvo, destino = repetido, original
    if caso == "igual":
        destino = repetido
    elif caso == "reporte_ja_duplicado":
        assert _marcar(client, admin, repetido, terceiro).status_code == 200
    elif caso == "original_ja_duplicado":
        assert _marcar(client, admin, original, terceiro).status_code == 200
    elif caso == "ciclo":
        # #original já é duplicado do #repetido; marcar o inverso formaria um ciclo.
        assert _marcar(client, admin, original, repetido).status_code == 200
        alvo, destino = repetido, original
    elif caso == "reporte_resolvido":
        resolver(repetido)
    elif caso == "original_resolvido":
        resolver(original)
    antes = _estado_bd(db, original, repetido, terceiro)

    resposta = _marcar(client, admin, alvo, destino)

    assert resposta.status_code == 409
    assert resposta.json()["codigo"] == codigo
    assert resposta.json()["request_id"]
    assert _estado_bd(db, original, repetido, terceiro) == antes


def test_autorizacao_e_isolamento_do_condominio(client, db):
    admin, marta, _, original, repetido = _preparar(client)
    outro_admin, outro_residente, _, _ = criar_sessao(client, "Ana Silva")
    alheio = reportar(client, outro_residente, "Noutro prédio").json()["id"]
    antes = _estado_bd(db, original, repetido, alheio)

    sem_credencial = client.post(f"/reportes/{repetido}/duplicado", json={"original_id": original})
    assert sem_credencial.status_code == 401
    assert _marcar(client, marta, repetido, original).status_code == 403
    assert _marcar(client, outro_admin, repetido, original).status_code == 404
    assert _marcar(client, admin, repetido, alheio).status_code == 404
    assert _marcar(client, admin, alheio, original).status_code == 404
    assert _marcar(client, admin, 999999, original).status_code == 404
    assert _marcar(client, admin, repetido, 999999).status_code == 404
    assert _estado_bd(db, original, repetido, alheio) == antes


@pytest.mark.parametrize("corpo", [{}, {"original_id": "abc"}, {"original_id": 1, "nota": "x"}])
def test_pedido_invalido_devolve_422(client, db, corpo):
    admin, _, _, _, repetido = _preparar(client)
    resposta = client.post(f"/reportes/{repetido}/duplicado", headers=auth(admin), json=corpo)
    assert resposta.status_code == 422
    assert resposta.json()["codigo"] == "dados_invalidos"


def test_falha_da_base_de_dados_devolve_503_sem_mudar_nada(client, db, monkeypatch):
    admin, _, _, original, repetido = _preparar(client)
    antes = _estado_bd(db, original, repetido)

    def falhar():
        raise OperationalError("COMMIT", {}, Exception("ligação perdida"))

    monkeypatch.setattr(db, "commit", falhar)
    resposta = _marcar(client, admin, repetido, original)
    monkeypatch.undo()

    assert resposta.status_code == 503
    assert resposta.json()["codigo"] == "servico_indisponivel"
    assert _estado_bd(db, original, repetido) == antes


@pytest.mark.skipif(
    not TEST_DATABASE_URL.startswith("postgresql"),
    reason="O SQLite não tem SELECT ... FOR UPDATE; o job de PostgreSQL do PR corre este teste.",
)
def test_bloqueia_os_dois_reportes_por_ordem_de_id(client, db):
    admin, _, _, original, repetido = _preparar(client)
    instrucoes = []

    def guardar(_conn, _cursor, sql, _params, _context, _many):
        instrucoes.append(sql)

    event.listen(engine_test, "before_cursor_execute", guardar)
    try:
        assert _marcar(client, admin, repetido, original).status_code == 200
    finally:
        event.remove(engine_test, "before_cursor_execute", guardar)

    bloqueio = [s for s in instrucoes if "FOR UPDATE" in s]
    assert len(bloqueio) == 1
    assert "ORDER BY reporte.id" in bloqueio[0]
