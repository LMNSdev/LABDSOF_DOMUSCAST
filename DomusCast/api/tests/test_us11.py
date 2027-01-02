"""US-11: `GET /reportes?atualizado_desde=` para a sincronização em segundo plano da app.

A app guarda o último estado conhecido de cada reporte e pede só o que mudou desde a
última sincronização. Um co-reporter novo (US-22) também avança o `atualizado_em` do
original, para o telemóvel dele o conhecer antes da mudança de estado seguinte.
"""

from datetime import datetime, timedelta, timezone

import pytest
from sqlalchemy.exc import OperationalError
from sqlalchemy.orm import Query

from app import models, rate_limit
from tests.test_reportes import auth, criar_duas_sessoes_na_mesma_fracao, criar_sessao, reportar

ANTES = datetime(2026, 12, 1, 10, 0, tzinfo=timezone.utc)
DEPOIS = datetime(2026, 12, 3, 10, 0, tzinfo=timezone.utc)


@pytest.fixture(autouse=True)
def limpar_rate_limit():
    rate_limit.reset()
    yield
    rate_limit.reset()


def _datar(db, reporte_id, quando):
    db.query(models.Reporte).filter_by(id=reporte_id).update({models.Reporte.atualizado_em: quando})
    db.commit()


def _ids(resposta):
    assert resposta.status_code == 200, resposta.text
    return [r["id"] for r in resposta.json()]


def _listar(client, credencial, **params):
    return client.get("/reportes", headers=auth(credencial), params=params)


def _preparar(client, db):
    """Dois reportes da Marta: um alterado antes e outro depois de 02/12."""
    admin, marta, fracao, token_qr = criar_sessao(client)
    antigo = reportar(client, marta, "Torneira com fuga").json()["id"]
    novo = reportar(client, marta, "Luz da escada fundida").json()["id"]
    _datar(db, antigo, ANTES)
    _datar(db, novo, DEPOIS)
    return admin, marta, antigo, novo


def test_so_devolve_os_alterados_desde_a_data(client, db):
    admin, marta, antigo, novo = _preparar(client, db)

    desde = "2026-12-02T00:00:00Z"
    assert _ids(_listar(client, marta, filtro="meus", atualizado_desde=desde)) == [novo]
    assert _ids(_listar(client, marta, atualizado_desde=desde)) == [novo]
    assert _ids(_listar(client, admin, atualizado_desde=desde)) == [novo]


def test_a_data_exata_conta_como_alterado(client, db):
    # A app envia o maior `atualizado_em` que já recebeu: igual tem de voltar, para não
    # se perder uma mudança no mesmo instante. Repetido não notifica, o estado é o mesmo.
    _, marta, antigo, novo = _preparar(client, db)

    assert _ids(_listar(client, marta, filtro="meus", atualizado_desde=DEPOIS.isoformat())) == [novo]


def test_aceita_outro_fuso(client, db):
    _, marta, antigo, novo = _preparar(client, db)

    # 01/12 às 11:30 em Lisboa no inverno é 11:30 UTC; em +05:00 é 06:30 UTC.
    assert _ids(_listar(client, marta, atualizado_desde="2026-12-01T11:30:00+05:00")) == [novo, antigo]
    assert _ids(_listar(client, marta, atualizado_desde="2026-12-01T11:30:00+00:00")) == [novo]


def test_sem_parametro_devolve_tudo(client, db):
    _, marta, antigo, novo = _preparar(client, db)

    assert _ids(_listar(client, marta, filtro="meus")) == [novo, antigo]


@pytest.mark.parametrize("valor", ["ontem", "2026-12-02", "2026-12-02T00:00:00", "2026-13-02T00:00:00Z"])
def test_data_invalida_ou_sem_fuso_da_422(client, db, valor):
    _, marta, _, _ = _preparar(client, db)

    resposta = _listar(client, marta, filtro="meus", atualizado_desde=valor)

    assert resposta.status_code == 422


def test_uma_mudanca_de_estado_entra_na_sincronizacao(client, db):
    admin, marta, antigo, novo = _preparar(client, db)
    desde = datetime.now(timezone.utc) - timedelta(minutes=1)

    assert client.patch(
        f"/reportes/{antigo}/estado", headers=auth(admin), json={"estado": "em_curso", "nota": "Canalizador chamado"}
    ).status_code == 200

    lista = _listar(client, marta, filtro="meus", atualizado_desde=desde.isoformat()).json()
    assert [(r["id"], r["estado"]) for r in lista] == [(antigo, "em_curso")]


def test_inclui_os_reportes_de_que_e_co_reporter(client, db):
    admin, marta, rui, _ = criar_duas_sessoes_na_mesma_fracao(client)
    original = reportar(client, marta, "Elevador parado").json()["id"]
    repetido = reportar(client, rui, "Elevador avariado").json()["id"]
    _datar(db, original, ANTES)
    _datar(db, repetido, ANTES)
    desde = datetime.now(timezone.utc) - timedelta(minutes=1)

    assert client.post(
        f"/reportes/{repetido}/duplicado", headers=auth(admin), json={"original_id": original}
    ).status_code == 200

    # O Rui passa a co-reporter: o original chega-lhe já nesta sincronização, com o estado
    # atual, e a mudança seguinte é notificada. O repetido chega como resolvido.
    lista = _listar(client, rui, filtro="meus", atualizado_desde=desde.isoformat()).json()
    assert {(r["id"], r["estado"]) for r in lista} == {(original, "aberto"), (repetido, "resolvido")}
    # O original não muda de estado nem ganha histórico.
    assert len(client.get(f"/reportes/{original}", headers=auth(admin)).json()["historico"]) == 1


def test_co_reporter_que_ja_era_nao_avanca_o_original(client, db):
    admin, marta, rui, _ = criar_duas_sessoes_na_mesma_fracao(client)
    original = reportar(client, marta, "Elevador parado").json()["id"]
    primeiro = reportar(client, rui, "Elevador avariado").json()["id"]
    segundo = reportar(client, rui, "Elevador outra vez").json()["id"]
    assert client.post(
        f"/reportes/{primeiro}/duplicado", headers=auth(admin), json={"original_id": original}
    ).status_code == 200
    _datar(db, original, ANTES)

    assert client.post(
        f"/reportes/{segundo}/duplicado", headers=auth(admin), json={"original_id": original}
    ).status_code == 200

    db.expire_all()
    guardado = db.get(models.Reporte, original).atualizado_em
    assert guardado.replace(tzinfo=guardado.tzinfo or timezone.utc) == ANTES


def test_autor_do_original_marcado_como_duplicado_nao_avanca_o_original(client, db):
    admin, marta, _, _ = criar_duas_sessoes_na_mesma_fracao(client)
    original = reportar(client, marta, "Elevador parado").json()["id"]
    repetido = reportar(client, marta, "Elevador outra vez").json()["id"]
    _datar(db, original, ANTES)

    assert client.post(
        f"/reportes/{repetido}/duplicado", headers=auth(admin), json={"original_id": original}
    ).status_code == 200

    db.expire_all()
    guardado = db.get(models.Reporte, original).atualizado_em
    assert guardado.replace(tzinfo=guardado.tzinfo or timezone.utc) == ANTES


def test_reporte_oculto_nao_chega_ao_residente(client, db):
    admin, marta, antigo, novo = _preparar(client, db)
    assert client.put(
        f"/reportes/{novo}/oculto", headers=auth(admin), json={"oculto": True, "motivo": "Contém dados pessoais"}
    ).status_code == 200

    desde = "2026-12-02T00:00:00Z"
    assert _ids(_listar(client, marta, filtro="meus", atualizado_desde=desde)) == []
    assert _ids(_listar(client, admin, atualizado_desde=desde)) == [novo]


def test_nao_devolve_reportes_de_outro_condominio(client, db):
    _, marta, _, novo = _preparar(client, db)
    _, outra, _, _ = criar_sessao(client, "Rita Lopes")

    assert _ids(_listar(client, outra, atualizado_desde="2026-12-02T00:00:00Z")) == []
    assert novo in _ids(_listar(client, marta, atualizado_desde="2026-12-02T00:00:00Z"))


def test_sem_credencial_da_401(client, db):
    resposta = client.get("/reportes", params={"filtro": "meus", "atualizado_desde": "2026-12-02T00:00:00Z"})

    assert resposta.status_code == 401


def test_base_de_dados_em_baixo_da_503(client, db, monkeypatch):
    _, marta, _, _ = _preparar(client, db)

    def falhar(self):
        raise OperationalError("SELECT", {}, Exception("sem ligação"))

    monkeypatch.setattr(Query, "all", falhar)
    resposta = _listar(client, marta, filtro="meus", atualizado_desde="2026-12-02T00:00:00Z")

    assert resposta.status_code == 503
    assert "Retry-After" in resposta.headers
