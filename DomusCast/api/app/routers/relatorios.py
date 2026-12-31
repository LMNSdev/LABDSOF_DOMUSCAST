"""US-12: relatório de atividade dos reportes para a comissão e o administrador."""

import re
from calendar import monthrange
from datetime import date, datetime, time, timedelta, timezone
from typing import Annotated
from zoneinfo import ZoneInfo

from fastapi import APIRouter, Depends, Query
from sqlalchemy import func
from sqlalchemy.exc import OperationalError
from sqlalchemy.orm import Session, selectinload

from .. import models, schemas
from ..database import get_db
from ..erros import ErroApi, indisponivel
from ..security import condominio_de, utilizador_atual

router = APIRouter()
LISBOA = ZoneInfo("Europe/Lisbon")
DATA = re.compile(r"\d{4}-\d{2}-\d{2}\Z", re.ASCII)
DESCRICAO_OCULTA = "Reporte oculto pelo administrador"


def _data(valor: str | None, padrao: date) -> date:
    if valor is None:
        return padrao
    if not DATA.fullmatch(valor):
        raise ErroApi(422, "periodo_invalido", "Use datas no formato AAAA-MM-DD.")
    try:
        return date.fromisoformat(valor)
    except ValueError as exc:
        raise ErroApi(422, "periodo_invalido", "A data indicada não é válida.") from exc


def _mais_doze_meses(inicio: date) -> date:
    ano = inicio.year + 1
    if ano > 9999:
        return date.max
    return date(ano, inicio.month, min(inicio.day, monthrange(ano, inicio.month)[1]))


@router.get("/reportes", response_model=list[schemas.ReporteRelatorioOut])
def relatorio_reportes(
    quem: Annotated[models.Administrador | models.Identidade, Depends(utilizador_atual)],
    db: Annotated[Session, Depends(get_db)],
    de: Annotated[str | None, Query()] = None,
    ate: Annotated[str | None, Query()] = None,
):
    """Reportes com atividade no período; devolve todo o histórico de cada um."""
    if isinstance(quem, models.Identidade) and quem.papel != models.PapelIdentidade.comissao:
        raise ErroApi(403, "sem_permissao", "Só a comissão ou o administrador podem consultar o relatório.")

    hoje = datetime.now(LISBOA).date()
    fim = _data(ate, hoje)
    inicio = _data(de, date.fromordinal(max(date.min.toordinal(), fim.toordinal() - 29)))
    if inicio > fim:
        raise ErroApi(422, "periodo_invalido", "A data inicial é posterior à final.")
    if fim > _mais_doze_meses(inicio):
        raise ErroApi(422, "periodo_invalido", "O período não pode ter mais de 12 meses.")

    # O intervalo é inclusivo nos dias de Lisboa, mesmo na mudança de hora.
    desde = datetime.combine(inicio, time.min, LISBOA).astimezone(timezone.utc)
    ate_exclusivo = (
        datetime.max.replace(tzinfo=timezone.utc)
        if fim == date.max
        else datetime.combine(fim + timedelta(days=1), time.min, LISBOA).astimezone(timezone.utc)
    )

    try:
        atividade = (
            db.query(
                models.ReporteHistorico.reporte_id.label("reporte_id"),
                func.max(models.ReporteHistorico.criado_em).label("ultima_atividade"),
            )
            .filter(
                models.ReporteHistorico.criado_em >= desde,
                models.ReporteHistorico.criado_em < ate_exclusivo,
            )
            .group_by(models.ReporteHistorico.reporte_id)
            .subquery()
        )
        reportes = (
            db.query(models.Reporte)
            .join(atividade, atividade.c.reporte_id == models.Reporte.id)
            .options(selectinload(models.Reporte.historico))
            .filter(models.Reporte.condominio_id == condominio_de(quem))
            .order_by(atividade.c.ultima_atividade.desc(), models.Reporte.id.desc())
            .all()
        )
    except OperationalError as exc:
        raise indisponivel() from exc

    return [
        schemas.ReporteRelatorioOut(
            id=r.id,
            descricao=DESCRICAO_OCULTA if r.oculto_em is not None else r.descricao,
            estado=r.estado,
            criado_em=r.criado_em,
            historico=[
                schemas.HistoricoRelatorioOut(
                    estado_novo=h.estado_novo,
                    acao=h.acao,
                    nota=h.nota,
                    criado_em=h.criado_em,
                )
                for h in sorted(r.historico, key=lambda h: (h.criado_em, h.id))
            ],
        )
        for r in reportes
    ]
