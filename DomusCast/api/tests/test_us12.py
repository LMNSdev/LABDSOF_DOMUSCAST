"""US-12: relatório de atividade por período, sem dados dos residentes."""

from datetime import datetime, time, timedelta, timezone
from zoneinfo import ZoneInfo

import pytest
from sqlalchemy.exc import OperationalError

from app import models, rate_limit
from app.security import hash_token
from tests.test_reportes import auth, criar_duas_sessoes_na_mesma_fracao, criar_sessao, reportar


@pytest.fixture(autouse=True)
def limpar_rate_limit():
    rate_limit.reset()
    yield
    rate_limit.reset()


def _comissao(client, db, admin, credencial):
    identidade = db.query(models.Identidade).filter_by(
        credencial_hash=hash_token(credencial)
    ).one()
    resposta = client.put(
        f"/identidades/{identidade.id}/papel",
        headers=auth(admin),
        json={"papel": "comissao"},
    )
    assert resposta.status_code == 200


def _mover_historico(db, reporte_id, data):
    historico = db.query(models.ReporteHistorico).filter_by(reporte_id=reporte_id).one()
    historico.criado_em = data
    db.commit()


def test_comissao_admin_e_residente_sem_papel(client, db):
    admin, comissao, residente, _ = criar_duas_sessoes_na_mesma_fracao(client)
    reporte_id = reportar(client, residente, "Elevador parado", mostrar_nome="true").json()["id"]
    _comissao(client, db, admin, comissao)

    assert client.get("/relatorios/reportes").status_code == 401
    assert client.get("/relatorios/reportes", headers=auth(residente)).status_code == 403
    for credencial in (comissao, admin):
        resposta = client.get("/relatorios/reportes", headers=auth(credencial))
        assert resposta.status_code == 200
        dados = resposta.json()
        assert len(dados) == 1 and dados[0]["id"] == reporte_id
        assert set(dados[0]) == {"id", "descricao", "estado", "criado_em", "historico"}
        assert set(dados[0]["historico"][0]) == {"estado_novo", "acao", "nota", "criado_em"}
        assert "Marta" not in resposta.text and "Rui" not in resposta.text
        assert '"fracao"' not in resposta.text and '"autor_' not in resposta.text


def test_periodo_inclusivo_por_atividade_e_historico_completo(client, db):
    admin, comissao, _, _ = criar_duas_sessoes_na_mesma_fracao(client)
    _comissao(client, db, admin, comissao)
    dentro = reportar(client, comissao, "Fuga de água").json()["id"]
    fora = reportar(client, comissao, "Janela partida").json()["id"]
    _mover_historico(db, dentro, datetime(2026, 11, 1, 0, 0, tzinfo=timezone.utc))
    _mover_historico(db, fora, datetime(2026, 10, 31, 23, 59, tzinfo=timezone.utc))
    # Em novembro, Lisboa está em UTC. A mudança no último instante do dia conta.
    novo = models.ReporteHistorico(
        reporte_id=dentro, estado_anterior=models.EstadoReporte.aberto,
        estado_novo=models.EstadoReporte.em_curso, acao=models.AcaoHistorico.estado,
        nota="Técnico chamado", autor_tipo="administrador",
        criado_em=datetime(2026, 11, 30, 23, 59, tzinfo=timezone.utc),
    )
    db.add(novo)
    db.get(models.Reporte, dentro).estado = models.EstadoReporte.em_curso
    db.commit()

    resposta = client.get(
        "/relatorios/reportes?de=2026-11-01&ate=2026-11-30", headers=auth(comissao)
    )
    assert resposta.status_code == 200
    assert [r["id"] for r in resposta.json()] == [dentro]
    assert resposta.json()[0]["estado"] == "em_curso"
    assert [h["estado_novo"] for h in resposta.json()[0]["historico"]] == ["aberto", "em_curso"]
    assert resposta.json()[0]["historico"][1]["nota"] == "Técnico chamado"

    # Só a atividade final está no intervalo, mas o relatório inclui todo o histórico.
    resposta = client.get(
        "/relatorios/reportes?de=2026-11-30&ate=2026-11-30", headers=auth(comissao)
    )
    assert [h["estado_novo"] for h in resposta.json()[0]["historico"]] == ["aberto", "em_curso"]


@pytest.mark.parametrize("query", [
    "de=2026-12-01&ate=2026-11-30",
    "de=2025-01-01&ate=2026-01-02",
    "de=2026-02-30&ate=2026-03-01",
    "de=01-11-2026&ate=2026-11-30",
    "de=&ate=2026-11-30",
])
def test_periodo_invalido(client, db, query):
    admin, comissao, _, _ = criar_duas_sessoes_na_mesma_fracao(client)
    _comissao(client, db, admin, comissao)
    resposta = client.get(f"/relatorios/reportes?{query}", headers=auth(comissao))
    assert resposta.status_code == 422
    assert resposta.json()["codigo"] == "periodo_invalido"


def test_doze_meses_exatos_e_isolamento(client, db):
    admin, comissao, _, _ = criar_duas_sessoes_na_mesma_fracao(client)
    _comissao(client, db, admin, comissao)
    visivel = reportar(client, comissao, "No meu prédio").json()["id"]
    _mover_historico(db, visivel, datetime(2025, 1, 1, tzinfo=timezone.utc))
    _, outro, _, _ = criar_sessao(client)
    outro_id = reportar(client, outro, "Noutro prédio").json()["id"]
    _mover_historico(db, outro_id, datetime(2025, 1, 1, tzinfo=timezone.utc))

    resposta = client.get(
        "/relatorios/reportes?de=2025-01-01&ate=2026-01-01", headers=auth(comissao)
    )
    assert resposta.status_code == 200
    assert [r["id"] for r in resposta.json()] == [visivel]


def test_oculto_aparece_mas_descricao_e_mascarada(client, db):
    admin, comissao, _, _ = criar_duas_sessoes_na_mesma_fracao(client)
    _comissao(client, db, admin, comissao)
    reporte_id = reportar(client, comissao, "Nome e fração sensíveis").json()["id"]
    resposta = client.put(
        f"/reportes/{reporte_id}/oculto", headers=auth(admin),
        json={"oculto": True, "motivo": "Contém dados de terceiros"},
    )
    assert resposta.status_code == 200

    relatorio = client.get("/relatorios/reportes", headers=auth(comissao)).json()
    assert relatorio[0]["descricao"] == "Reporte oculto pelo administrador"
    assert "Nome e fração sensíveis" not in str(relatorio)
    assert [h["acao"] for h in relatorio[0]["historico"]] == ["estado", "ocultado"]


def test_omissao_usa_ultimos_30_dias_de_lisboa(client, db):
    admin, comissao, _, _ = criar_duas_sessoes_na_mesma_fracao(client)
    _comissao(client, db, admin, comissao)
    hoje = datetime.now(ZoneInfo("Europe/Lisbon")).date()
    ids = [reportar(client, comissao, nome).json()["id"] for nome in ("Dentro", "Fora")]
    for reporte_id, dias in zip(ids, (29, 30), strict=True):
        instante = datetime.combine(hoje - timedelta(days=dias), time(12), ZoneInfo("Europe/Lisbon"))
        _mover_historico(db, reporte_id, instante.astimezone(timezone.utc))
    resposta = client.get("/relatorios/reportes", headers=auth(comissao))
    assert resposta.status_code == 200
    assert [r["id"] for r in resposta.json()] == ids[:1]


def test_dia_da_mudanca_de_hora_em_lisboa(client, db):
    admin, comissao, _, _ = criar_duas_sessoes_na_mesma_fracao(client)
    _comissao(client, db, admin, comissao)
    ids = [reportar(client, comissao, nome).json()["id"] for nome in ("Dentro", "Fora")]
    _mover_historico(db, ids[0], datetime(2026, 3, 29, 22, 59, tzinfo=timezone.utc))
    _mover_historico(db, ids[1], datetime(2026, 3, 29, 23, 0, tzinfo=timezone.utc))
    resposta = client.get(
        "/relatorios/reportes?de=2026-03-29&ate=2026-03-29", headers=auth(comissao)
    )
    assert resposta.status_code == 200
    assert [r["id"] for r in resposta.json()] == ids[:1]


def test_base_de_dados_indisponivel_devolve_503(client, db, monkeypatch):
    admin, comissao, _, _ = criar_duas_sessoes_na_mesma_fracao(client)
    _comissao(client, db, admin, comissao)
    original = db.query

    def falhar_atividade(*entidades):
        if entidades and getattr(entidades[0], "name", None) == "reporte_id":
            raise OperationalError("SELECT", {}, Exception("ligação perdida"))
        return original(*entidades)

    monkeypatch.setattr(db, "query", falhar_atividade)
    resposta = client.get("/relatorios/reportes", headers=auth(comissao))
    assert resposta.status_code == 503
    assert resposta.json()["codigo"] == "servico_indisponivel"
