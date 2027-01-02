"""US-16: indicador de progresso do prédio (`GET /progresso?periodo=mes`)."""

from datetime import datetime, timezone
from uuid import uuid4

import pytest
from fastapi.testclient import TestClient
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker

from app import models
from app.database import get_db
from app.main import app
from app.routers import progresso
from app.security import hash_token

ABERTO = models.EstadoReporte.aberto
EM_CURSO = models.EstadoReporte.em_curso
RESOLVIDO = models.EstadoReporte.resolvido


def _utc(*partes) -> datetime:
    return datetime(*partes, tzinfo=timezone.utc)


AGOSTO = _utc(2026, 8, 15, 12, 0)


@pytest.fixture
def em_agosto(monkeypatch):
    """O pedido é feito a 15 de agosto de 2026."""
    monkeypatch.setattr(progresso, "_agora", lambda: AGOSTO)


def _predio(db):
    """Condomínio com um residente e um administrador; devolve as credenciais."""
    condominio = models.Condominio(nome=f"Prédio {uuid4().hex[:6]}", n_fracoes=1)
    db.add(condominio)
    db.flush()
    fracao = models.Fracao(condominio_id=condominio.id, designacao="1.º Esq.")
    db.add(fracao)
    db.flush()
    residente, admin = uuid4().hex, uuid4().hex
    identidade = models.Identidade(fracao_id=fracao.id, nome="Rita", credencial_hash=hash_token(residente))
    db.add(identidade)
    db.add(models.Administrador(condominio_id=condominio.id, nome="Ana", credencial_hash=hash_token(admin)))
    db.commit()
    return {"condominio": condominio, "autor": identidade, "residente": residente, "admin": admin}


def _reporte(db, predio, criado_em, estado=ABERTO, resolvido_em=None, **extra):
    """Um reporte com o histórico que a API teria gravado."""
    reporte = models.Reporte(
        condominio_id=predio["condominio"].id,
        autor_id=predio["autor"].id,
        descricao=f"Avaria {uuid4().hex[:6]}",
        estado=estado,
        idempotency_key=uuid4().hex,
        criado_em=criado_em,
        atualizado_em=resolvido_em or criado_em,
        **extra,
    )
    db.add(reporte)
    db.flush()
    db.add(models.ReporteHistorico(
        reporte_id=reporte.id, estado_anterior=None, estado_novo=ABERTO,
        autor_tipo="sistema", criado_em=criado_em,
    ))
    if resolvido_em is not None:
        db.add(models.ReporteHistorico(
            reporte_id=reporte.id, estado_anterior=EM_CURSO, estado_novo=RESOLVIDO,
            autor_tipo="administrador", criado_em=resolvido_em,
        ))
    db.commit()
    return reporte


def _progresso(client, credencial, periodo="mes"):
    return client.get(
        "/progresso", params={"periodo": periodo}, headers={"Authorization": f"Bearer {credencial}"}
    )


def test_conta_os_resolvidos_no_mes_e_os_abertos_criados_no_mes(client, db, em_agosto):
    predio = _predio(db)
    _reporte(db, predio, _utc(2026, 8, 3))  # aberto deste mês
    _reporte(db, predio, _utc(2026, 8, 5), estado=EM_CURSO)  # em curso também está por resolver
    _reporte(db, predio, _utc(2026, 7, 20))  # aberto de julho: não conta
    _reporte(db, predio, _utc(2026, 7, 10), RESOLVIDO, resolvido_em=_utc(2026, 8, 2))  # de julho, resolvido agora
    _reporte(db, predio, _utc(2026, 8, 4), RESOLVIDO, resolvido_em=_utc(2026, 8, 6))  # deste mês, já resolvido
    _reporte(db, predio, _utc(2026, 7, 1), RESOLVIDO, resolvido_em=_utc(2026, 7, 25))  # resolvido em julho

    resposta = _progresso(client, predio["residente"])

    assert resposta.status_code == 200, resposta.text
    assert resposta.json() == {"periodo": "2026-08", "resolvidos": 2, "abertos": 2}


def test_o_mes_e_o_de_portugal_com_a_hora_de_verao(client, db, em_agosto):
    # Em agosto, Portugal está em UTC+1: o mês vai de 31/07 às 23:00 a 31/08 às 23:00 UTC.
    predio = _predio(db)
    _reporte(db, predio, _utc(2026, 7, 31, 23, 30))  # 1 de agosto, 00:30 em Lisboa: conta
    _reporte(db, predio, _utc(2026, 7, 31, 22, 30))  # 31 de julho, 23:30 em Lisboa: não conta
    _reporte(db, predio, _utc(2026, 8, 10), RESOLVIDO, resolvido_em=_utc(2026, 8, 31, 23, 30))  # já setembro

    assert _progresso(client, predio["residente"]).json() == {
        "periodo": "2026-08", "resolvidos": 0, "abertos": 1,
    }


def test_limites_do_mes_civil():
    assert progresso.mes_civil(AGOSTO) == ("2026-08", _utc(2026, 7, 31, 23), _utc(2026, 8, 31, 23))
    # No inverno, Portugal está em UTC+0; dezembro passa para o ano seguinte.
    assert progresso.mes_civil(_utc(2026, 12, 31, 23, 30)) == ("2026-12", _utc(2026, 12, 1), _utc(2027, 1, 1))
    # Março muda para a hora de verão a meio: o mês acaba às 23:00 UTC de 31/03.
    assert progresso.mes_civil(_utc(2026, 3, 15)) == ("2026-03", _utc(2026, 3, 1), _utc(2026, 3, 31, 23))


def test_duplicados_e_ocultos_nao_contam(client, db, em_agosto):
    predio = _predio(db)
    original = _reporte(db, predio, _utc(2026, 8, 3))
    # US-22: o duplicado é fechado como Resolvido; contá-lo inflacionava os resolvidos.
    _reporte(db, predio, _utc(2026, 8, 4), RESOLVIDO, resolvido_em=_utc(2026, 8, 4, 10), duplicado_de_id=original.id)
    # US-32: os ocultos saíram da vista dos residentes, abertos ou resolvidos.
    _reporte(db, predio, _utc(2026, 8, 5), oculto_em=_utc(2026, 8, 6))
    _reporte(db, predio, _utc(2026, 8, 5), RESOLVIDO, resolvido_em=_utc(2026, 8, 7), oculto_em=_utc(2026, 8, 8))

    assert _progresso(client, predio["residente"]).json() == {
        "periodo": "2026-08", "resolvidos": 0, "abertos": 1,
    }


def test_ocultar_e_repor_nao_conta_como_resolver(client, db, em_agosto):
    # Ocultar e repor deixam no histórico o estado atual (US-32); não são uma resolução.
    predio = _predio(db)
    reporte = _reporte(db, predio, _utc(2026, 7, 1), RESOLVIDO, resolvido_em=_utc(2026, 7, 20))
    for acao, dia in ((models.AcaoHistorico.ocultado, 3), (models.AcaoHistorico.reposto, 4)):
        db.add(models.ReporteHistorico(
            reporte_id=reporte.id, acao=acao, estado_anterior=RESOLVIDO, estado_novo=RESOLVIDO,
            autor_tipo="administrador", criado_em=_utc(2026, 8, dia),
        ))
    db.commit()

    assert _progresso(client, predio["residente"]).json()["resolvidos"] == 0


def test_so_conta_o_condominio_de_quem_pede(client, db, em_agosto):
    predio, vizinho = _predio(db), _predio(db)
    _reporte(db, predio, _utc(2026, 8, 3))
    _reporte(db, vizinho, _utc(2026, 8, 3))
    _reporte(db, vizinho, _utc(2026, 8, 3), RESOLVIDO, resolvido_em=_utc(2026, 8, 4))

    assert _progresso(client, predio["residente"]).json() == {
        "periodo": "2026-08", "resolvidos": 0, "abertos": 1,
    }


def test_resposta_so_com_os_totais_e_igual_para_o_administrador(client, db, em_agosto):
    predio = _predio(db)
    _reporte(db, predio, _utc(2026, 8, 3))

    residente = _progresso(client, predio["residente"]).json()
    admin = _progresso(client, predio["admin"]).json()

    # Sem ids, nomes nem frações (5.5).
    assert set(residente) == {"periodo", "resolvidos", "abertos"}
    assert admin == residente


def test_mes_sem_reportes_devolve_zeros(client, db, em_agosto):
    predio = _predio(db)
    _reporte(db, predio, _utc(2026, 7, 3))

    assert _progresso(client, predio["residente"]).json() == {
        "periodo": "2026-08", "resolvidos": 0, "abertos": 0,
    }


def test_sem_credencial_devolve_401(client):
    resposta = client.get("/progresso", params={"periodo": "mes"})
    assert resposta.status_code == 401
    assert resposta.json()["codigo"] == "nao_autenticado"


@pytest.mark.parametrize("params", [{"periodo": "ano"}, {"periodo": "MES"}, {}])
def test_outro_periodo_devolve_422(client, db, params):
    predio = _predio(db)
    resposta = client.get(
        "/progresso", params=params, headers={"Authorization": f"Bearer {predio['residente']}"}
    )
    assert resposta.status_code == 422
    assert resposta.json()["codigo"] == "dados_invalidos"


def test_base_de_dados_em_baixo_devolve_503(tmp_path):
    # Uma base de dados que não abre, como o PostgreSQL parado (T-03).
    engine = create_engine(f"sqlite:///{tmp_path / 'nao-existe' / 'condoapp.db'}")
    Sessao = sessionmaker(bind=engine)

    def get_db_em_baixo():
        sessao = Sessao()
        try:
            yield sessao
        finally:
            sessao.close()

    app.dependency_overrides[get_db] = get_db_em_baixo
    try:
        with TestClient(app) as cliente:
            resposta = _progresso(cliente, "qualquer")
    finally:
        app.dependency_overrides.clear()
        engine.dispose()

    assert resposta.status_code == 503
    assert resposta.headers["Retry-After"] == "5"
    assert resposta.json()["codigo"] == "servico_indisponivel"
