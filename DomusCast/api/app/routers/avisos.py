"""US-06: o administrador publica avisos gerais; todos no condomínio os consultam.

Um aviso não se edita nem se apaga: o administrador arquiva-o e ele passa para o
histórico, que continua visível a todos. A exceção é um aviso ligado a um reporte
oculto (US-32): arquivado, só o administrador o vê.

US-14: um aviso de risco está ligado a um reporte por resolver e tem um local. É
arquivado quando o reporte passa a Resolvido (`registar_mudanca_estado`) e nunca
identifica quem reportou.
"""

from datetime import datetime, timezone
from typing import Annotated

from fastapi import APIRouter, Depends, HTTPException
from pydantic import AwareDatetime
from sqlalchemy.exc import OperationalError
from sqlalchemy.orm import Session, joinedload

from .. import models, schemas
from ..database import get_db
from ..erros import ErroApi, indisponivel
from ..security import admin_do_pedido, condominio_de, utilizador_atual

router = APIRouter()


def _vista(
    aviso: models.Aviso, quem: models.Administrador | models.Identidade
) -> schemas.AvisoOut:
    reporte = aviso.reporte
    # US-32: o aviso continua no quadro, porque o risco se mantém, mas os residentes
    # não ficam a saber de que reporte oculto se trata.
    escondido = (
        reporte is not None
        and reporte.oculto_em is not None
        and not isinstance(quem, models.Administrador)
    )
    return schemas.AvisoOut(
        id=aviso.id,
        titulo=aviso.titulo,
        texto=aviso.texto,
        local=aviso.local,
        reporte_id=None if escondido else aviso.reporte_id,
        reporte_resolvido=reporte is not None
        and reporte.estado == models.EstadoReporte.resolvido
        and reporte.duplicado_de_id is None,
        publicado_em=aviso.publicado_em,
        arquivado_em=aviso.arquivado_em,
    )


def _validar_reporte(db: Session, reporte_id: int, condominio_id: int) -> None:
    """US-14: o reporte tem de estar por resolver, visível e sem outro aviso ativo.

    O bloqueio da linha dura até ao commit do aviso: de dois avisos simultâneos só um
    fica ativo, e um reporte que esteja a ser resolvido não fica com um aviso ativo.
    """
    reporte = (
        db.query(models.Reporte)
        .filter(models.Reporte.id == reporte_id, models.Reporte.condominio_id == condominio_id)
        .with_for_update()
        .populate_existing()
        .first()
    )
    if reporte is None:
        raise HTTPException(status_code=404, detail="Reporte não encontrado.")
    if reporte.estado == models.EstadoReporte.resolvido:
        raise ErroApi(409, "reporte_resolvido", "O reporte já está resolvido.")
    if reporte.oculto_em is not None:
        raise ErroApi(409, "reporte_oculto", "O reporte está oculto aos residentes.")
    ativo = (
        db.query(models.Aviso.id)
        .filter(models.Aviso.reporte_id == reporte_id, models.Aviso.arquivado_em.is_(None))
        .first()
    )
    if ativo is not None:
        raise ErroApi(409, "aviso_ja_existe", "Este reporte já tem um aviso ativo.")


@router.post(
    "",
    response_model=schemas.AvisoOut,
    status_code=201,
    responses={
        404: {"description": "O reporte não existe ou é de outro condomínio."},
        409: {"description": "`aviso_ja_existe`, `reporte_resolvido` ou `reporte_oculto`."},
    },
)
def publicar_aviso(
    dados: schemas.AvisoCreate,
    admin: Annotated[models.Administrador, Depends(admin_do_pedido)],
    db: Annotated[Session, Depends(get_db)],
):
    """US-06: publica um aviso no quadro do condomínio do administrador.

    US-14: com `reporte_id` e `local`, é um aviso de risco ligado a esse reporte.
    """
    aviso = models.Aviso(condominio_id=admin.condominio_id, **dados.model_dump())
    try:
        if dados.reporte_id is not None:
            _validar_reporte(db, dados.reporte_id, admin.condominio_id)
        db.add(aviso)
        db.commit()
        db.refresh(aviso)
        return _vista(aviso, admin)
    except OperationalError as exc:
        db.rollback()
        raise indisponivel() from exc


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

    US-32: depois de arquivado, o aviso de um reporte oculto só é visível ao
    administrador. O texto pode identificar alguém, e um aviso não se edita nem se apaga.
    """
    arquivado_em = models.Aviso.arquivado_em
    consulta = db.query(models.Aviso).options(joinedload(models.Aviso.reporte)).filter(
        models.Aviso.condominio_id == condominio_de(quem),
        arquivado_em.is_not(None) if arquivados else arquivado_em.is_(None),
    )
    if arquivados and not isinstance(quem, models.Administrador):
        consulta = consulta.filter(~models.Aviso.reporte.has(models.Reporte.oculto_em.is_not(None)))
    if publicado_desde is not None:
        consulta = consulta.filter(models.Aviso.publicado_em >= publicado_desde.astimezone(timezone.utc))
    try:
        avisos = consulta.order_by(models.Aviso.publicado_em.desc(), models.Aviso.id.desc()).all()
    except OperationalError as exc:
        raise indisponivel() from exc
    return [_vista(a, quem) for a in avisos]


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
        return _vista(aviso, admin)
    except OperationalError as exc:
        db.rollback()
        raise indisponivel() from exc
