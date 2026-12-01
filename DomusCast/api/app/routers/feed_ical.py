"""US-29: link de subscrição e feed iCal do condomínio.

- `GET /condominios/{id}/calendario`: o link, para o administrador e os residentes do condomínio.
- `POST /condominios/{id}/calendario/regenerar`: novo link; o anterior deixa de funcionar.
- `GET /condominios/{id}/calendario.ics?token=`: o feed, sem credencial Bearer, porque
  as apps de calendário não a enviam. Token em falta, inválido, antigo ou de outro
  condomínio têm o mesmo 404, para não revelar que o condomínio existe (TM-01).

As apps de calendário vão buscar os feeds a partir de poucos IPs partilhados (os
servidores do Google e da Microsoft). Por isso o token é verificado primeiro e só
os pedidos com token inválido contam para o limite por IP: um token válido nunca
recebe 429, mesmo que do mesmo IP cheguem pedidos com links já regenerados.
"""

import logging
from datetime import datetime, timezone
from typing import Annotated

from fastapi import APIRouter, Depends, HTTPException, Request, Response
from sqlalchemy.exc import OperationalError
from sqlalchemy.orm import Session

from .. import feed_ical, models, rate_limit, schemas
from ..database import get_db
from ..security import admin_do_pedido, utilizador_atual

router = APIRouter()
log = logging.getLogger(__name__)

TOKENS_INVALIDOS_POR_IP = 20
JANELA_S = 3600
MENSAGEM_NAO_ENCONTRADO = "Calendário não encontrado."
MENSAGEM_CONDOMINIO_NAO_ENCONTRADO = "Condomínio não encontrado."


def _indisponivel() -> HTTPException:
    return HTTPException(
        status_code=503,
        detail="A base de dados está temporariamente indisponível.",
        headers={"Retry-After": "5"},
    )


def _segredo() -> bytes:
    chave = feed_ical.segredo()
    if chave is None:
        log.error(
            "%s não está definido (ou tem menos de %d caracteres): o calendário está desligado.",
            feed_ical.VARIAVEL_SEGREDO,
            feed_ical.TAMANHO_MINIMO_SEGREDO,
        )
        raise HTTPException(
            status_code=503, detail="O calendário do condomínio está temporariamente indisponível."
        )
    return chave


def _condominio_de(quem: models.Administrador | models.Identidade) -> int:
    if isinstance(quem, models.Administrador):
        return quem.condominio_id
    return quem.fracao.condominio_id


def _link(request: Request, chave: bytes, condominio: models.Condominio) -> schemas.CalendarioLink:
    token = feed_ical.calcular_token(chave, condominio.id, condominio.calendario_token_versao)
    # Atrás do Caddy, o esquema (https) e o host vêm do X-Forwarded-Proto e do Host.
    base = request.url_for("feed_ical", condominio_id=str(condominio.id))
    return schemas.CalendarioLink(url=str(base.include_query_params(token=token)))


@router.get("/{condominio_id}/calendario", response_model=schemas.CalendarioLink)
def obter_link(
    condominio_id: int,
    request: Request,
    quem: Annotated[models.Administrador | models.Identidade, Depends(utilizador_atual)],
    db: Annotated[Session, Depends(get_db)],
):
    """Link de subscrição; 404 para quem é de outro condomínio, sem revelar que existe."""
    if _condominio_de(quem) != condominio_id:
        raise HTTPException(status_code=404, detail=MENSAGEM_CONDOMINIO_NAO_ENCONTRADO)
    chave = _segredo()
    try:
        condominio = db.get(models.Condominio, condominio_id)
    except OperationalError as exc:
        raise _indisponivel() from exc
    return _link(request, chave, condominio)


@router.post("/{condominio_id}/calendario/regenerar", response_model=schemas.CalendarioLink)
def regenerar_link(
    condominio_id: int,
    request: Request,
    admin: Annotated[models.Administrador, Depends(admin_do_pedido)],
    db: Annotated[Session, Depends(get_db)],
):
    """Incrementa a versão num só UPDATE e devolve o novo link.

    403 para residentes (em `admin_do_pedido`); 404 para o administrador de outro
    condomínio, sem revelar que existe.
    """
    if admin.condominio_id != condominio_id:
        raise HTTPException(status_code=404, detail=MENSAGEM_CONDOMINIO_NAO_ENCONTRADO)
    chave = _segredo()
    try:
        db.query(models.Condominio).filter(models.Condominio.id == condominio_id).update(
            {models.Condominio.calendario_token_versao: models.Condominio.calendario_token_versao + 1},
            synchronize_session=False,
        )
        db.commit()
        condominio = db.get(models.Condominio, condominio_id)
        db.refresh(condominio)
    except OperationalError as exc:
        db.rollback()
        raise _indisponivel() from exc
    log.info("Link do calendário regenerado (condominio_id=%s)", condominio_id)
    return _link(request, chave, condominio)


@router.get(
    "/{condominio_id}/calendario.ics",
    name="feed_ical",
    response_class=Response,
    responses={200: {"content": {"text/calendar": {}}, "description": "Feed iCal (RFC 5545)"}},
)
def feed(
    condominio_id: str,
    request: Request,
    db: Annotated[Session, Depends(get_db)],
    token: str | None = None,
):
    """Feed iCal com as reuniões dos últimos 12 meses e as futuras, qualquer que seja o `estado_sync`.

    `condominio_id` e `token` são opcionais/texto de propósito: um id que não é
    número ou um token em falta dão 404 e não 422.
    """
    chave = _segredo()
    try:
        condominio = db.get(models.Condominio, int(condominio_id)) if condominio_id.isdigit() else None
    except OperationalError as exc:
        raise _indisponivel() from exc

    if not feed_ical.token_valido(chave, condominio, token):
        rate_limit.verificar(request, "calendario_token_invalido", TOKENS_INVALIDOS_POR_IP, JANELA_S)
        raise HTTPException(status_code=404, detail=MENSAGEM_NAO_ENCONTRADO)

    try:
        reunioes = (
            db.query(models.Reuniao)
            .filter(
                models.Reuniao.condominio_id == condominio.id,
                models.Reuniao.data_hora >= feed_ical.inicio_da_janela(datetime.now(timezone.utc)),
            )
            .order_by(models.Reuniao.data_hora, models.Reuniao.id)
            .all()
        )
    except OperationalError as exc:
        raise _indisponivel() from exc

    return Response(
        content=feed_ical.gerar_ics(reunioes),
        media_type="text/calendar; charset=utf-8",
        headers={
            "Content-Disposition": 'inline; filename="calendario.ics"',
            # O link dá acesso ao calendário: não guardar em caches partilhadas.
            "Cache-Control": "private, max-age=300",
        },
    )
