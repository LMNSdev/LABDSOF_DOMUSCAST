"""US-16: indicador de progresso do prédio, o mecanismo de participação ética de 5.5.

Só dois totais do mês civil, no fuso de Portugal, sem ids, nomes nem frações:
- `resolvidos`: reportes que passaram a Resolvido nesse mês;
- `abertos`: reportes criados nesse mês que ainda não estão resolvidos.

Por período e não acumulado, para os abertos antigos não desencorajarem (5.5). Os
duplicados (US-22) não contam, porque são fechados como Resolvido e inflacionariam o
número; os ocultos (US-32) também não, porque foram retirados da vista dos residentes.
"""

from datetime import datetime, timezone
from typing import Annotated, Literal
from zoneinfo import ZoneInfo

from fastapi import APIRouter, Depends
from sqlalchemy import exists
from sqlalchemy.orm import Session

from .. import models, schemas
from ..database import get_db
from ..security import condominio_de, utilizador_atual

router = APIRouter()

FUSO = ZoneInfo("Europe/Lisbon")


def _agora() -> datetime:
    return datetime.now(timezone.utc)


def mes_civil(instante: datetime) -> tuple[str, datetime, datetime]:
    """O mês de `instante` em Portugal: `AAAA-MM` e os limites em UTC, [início, fim).

    Os limites contam a hora de verão: em agosto, o mês começa às 23:00 UTC de 31 de julho.
    """
    local = instante.astimezone(FUSO)
    inicio = local.replace(day=1, hour=0, minute=0, second=0, microsecond=0)
    if inicio.month == 12:
        fim = inicio.replace(year=inicio.year + 1, month=1)
    else:
        fim = inicio.replace(month=inicio.month + 1)
    return f"{inicio:%Y-%m}", inicio.astimezone(timezone.utc), fim.astimezone(timezone.utc)


@router.get("", response_model=schemas.ProgressoOut)
def obter_progresso(
    periodo: Literal["mes"],
    quem: Annotated[models.Administrador | models.Identidade, Depends(utilizador_atual)],
    db: Annotated[Session, Depends(get_db)],
):
    """Totais do mês atual no condomínio de quem pede; 422 noutro `periodo`.

    Com a base de dados em baixo, o handler de `main.py` responde 503 com `Retry-After`.
    """
    nome, inicio, fim = mes_civil(_agora())
    reportes = db.query(models.Reporte).filter(
        models.Reporte.condominio_id == condominio_de(quem),
        models.Reporte.duplicado_de_id.is_(None),
        models.Reporte.oculto_em.is_(None),
    )
    historico = models.ReporteHistorico
    resolvido_no_mes = exists().where(
        historico.reporte_id == models.Reporte.id,
        historico.acao == models.AcaoHistorico.estado,
        historico.estado_novo == models.EstadoReporte.resolvido,
        historico.criado_em >= inicio,
        historico.criado_em < fim,
    )
    resolvidos = reportes.filter(
        models.Reporte.estado == models.EstadoReporte.resolvido, resolvido_no_mes
    ).count()
    abertos = reportes.filter(
        models.Reporte.estado != models.EstadoReporte.resolvido,
        models.Reporte.criado_em >= inicio,
        models.Reporte.criado_em < fim,
    ).count()
    return schemas.ProgressoOut(periodo=nome, resolvidos=resolvidos, abertos=abertos)
