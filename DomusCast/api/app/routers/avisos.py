"""US-06: o administrador publica avisos gerais; todos no condomínio os consultam.

Um aviso não se edita nem se apaga: o administrador arquiva-o e ele passa para o
histórico, que continua visível a todos.
"""

from datetime import datetime, timezone
from typing import Annotated

from fastapi import APIRouter, Depends, HTTPException
from pydantic import AwareDatetime
from sqlalchemy.exc import OperationalError
from sqlalchemy.orm import Session

from .. import models, schemas
from ..database import get_db
from ..erros import ErroApi, indisponivel
from ..security import admin_do_pedido, condominio_de, utilizador_atual

router = APIRouter()


@router.post("", response_model=schemas.AvisoOut, status_code=201)
def publicar_aviso(
    dados: schemas.AvisoCreate,
    admin: Annotated[models.Administrador, Depends(admin_do_pedido)],
    db: Annotated[Session, Depends(get_db)],
):
    """US-06: publica um aviso no quadro do condomínio do administrador."""
    aviso = models.Aviso(condominio_id=admin.condominio_id, titulo=dados.titulo, texto=dados.texto)
    try:
        db.add(aviso)
        db.commit()
        db.refresh(aviso)
    except OperationalError as exc:
        db.rollback()
        raise indisponivel() from exc
    return aviso


@router.get("", response_model=list[schemas.AvisoOut])
def listar_avisos(
    quem: Annotated[models.Administrador | models.Identidade, Depends(utilizador_atual)],
    db: Annotated[Session, Depends(get_db)],
    arquivados: bool = False,
    publicado_desde: AwareDatetime | None = None,
):
    """US-06: avisos do condomínio de quem pede, do mais recente para o mais antigo.

    Por omissão os ativos; com `arquivados=true`, os do histórico. `publicado_desde`
    serve a sincronização em segundo plano (US-34).
    """
    arquivado_em = models.Aviso.arquivado_em
    consulta = db.query(models.Aviso).filter(
        models.Aviso.condominio_id == condominio_de(quem),
        arquivado_em.is_not(None) if arquivados else arquivado_em.is_(None),
    )
    if publicado_desde is not None:
        consulta = consulta.filter(models.Aviso.publicado_em >= publicado_desde.astimezone(timezone.utc))
    try:
        return consulta.order_by(models.Aviso.publicado_em.desc(), models.Aviso.id.desc()).all()
    except OperationalError as exc:
        raise indisponivel() from exc


@router.post(
    "/{aviso_id}/arquivar",
    response_model=schemas.AvisoOut,
    responses={
        404: {"description": "O aviso não existe ou é de outro condomínio."},
        409: {"description": "`aviso_ja_arquivado`."},
    },
)
def arquivar_aviso(
    aviso_id: int,
    admin: Annotated[models.Administrador, Depends(admin_do_pedido)],
    db: Annotated[Session, Depends(get_db)],
):
    """US-06: passa o aviso ao histórico; a data do primeiro arquivo nunca muda."""
    try:
        # O bloqueio faz o segundo de dois pedidos simultâneos ver o aviso já arquivado.
        aviso = (
            db.query(models.Aviso)
            .filter(models.Aviso.id == aviso_id, models.Aviso.condominio_id == admin.condominio_id)
            .with_for_update()
            .populate_existing()
            .first()
        )
        if aviso is None:
            raise HTTPException(status_code=404, detail="Aviso não encontrado.")
        if aviso.arquivado_em is not None:
            raise ErroApi(409, "aviso_ja_arquivado", "Este aviso já foi arquivado.")
        aviso.arquivado_em = datetime.now(timezone.utc)
        db.commit()
        db.refresh(aviso)
    except OperationalError as exc:
        db.rollback()
        raise indisponivel() from exc
    return aviso
