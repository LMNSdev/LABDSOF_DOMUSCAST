"""US-29: link de subscrição e feed iCal do condomínio.

- `GET /calendario`: o link do condomínio de quem pede (administrador ou residente).
- `POST /calendario/regenerar`: novo link (só o administrador); o anterior deixa de funcionar.
- `GET /condominios/{id}/calendario.ics?token=`: o feed, sem credencial Bearer, porque
  as apps de calendário não a enviam. Token em falta, inválido, antigo ou de outro
  condomínio têm o mesmo 404, para não revelar que o condomínio existe (TM-01).

O condomínio das duas primeiras rotas vem da credencial, como em `GET /reunioes`:
a app não precisa de o saber, e as sessões de residente criadas antes da US-29
(sem `condominio_id`) também obtêm o link.

As apps de calendário vão buscar os feeds a partir de poucos IPs partilhados (os
servidores do Google e da Microsoft). Por isso o token é verificado primeiro e só
os pedidos com token inválido contam para o limite por IP: um token válido nunca
recebe 429, mesmo que do mesmo IP cheguem pedidos com links já regenerados.
"""

import logging
import re
from datetime import datetime, timezone
from typing import Annotated

from fastapi import APIRouter, Depends, HTTPException, Request, Response
from sqlalchemy.exc import OperationalError
from sqlalchemy.orm import Session

from .. import feed_ical, models, rate_limit, schemas
from ..database import get_db
from ..erros import indisponivel
from ..security import admin_do_pedido, condominio_de, utilizador_atual

router = APIRouter()
log = logging.getLogger(__name__)

TOKENS_INVALIDOS_POR_IP = 20
JANELA_S = 3600
MENSAGEM_NAO_ENCONTRADO = "Calendário não encontrado."
# Só dígitos ASCII e no máximo 9: `str.isdigit()` aceita "²" ou "٣", que o `int()`
# recusa ou converte, e um número enorme não cabe na coluna INTEGER do PostgreSQL.
_ID_VALIDO = re.compile(r"[0-9]{1,9}")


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


def _link(request: Request, chave: bytes, condominio: models.Condominio) -> schemas.CalendarioLink:
    token = feed_ical.calcular_token(chave, condominio.id, condominio.calendario_token_versao)
    # Atrás do Caddy, o esquema (https) e o host vêm do X-Forwarded-Proto e do Host.
    base = request.url_for("feed_ical", condominio_id=str(condominio.id))
    return schemas.CalendarioLink(url=str(base.include_query_params(token=token)))


@router.get("/calendario", response_model=schemas.CalendarioLink)
def obter_link(
    request: Request,
    quem: Annotated[models.Administrador | models.Identidade, Depends(utilizador_atual)],
    db: Annotated[Session, Depends(get_db)],
):
    """Link de subscrição do condomínio de quem pede; 401 sem credencial válida."""
    chave = _segredo()
    try:
        condominio = db.get(models.Condominio, condominio_de(quem))
    except OperationalError as exc:
        raise indisponivel() from exc
    return _link(request, chave, condominio)


@router.post("/calendario/regenerar", response_model=schemas.CalendarioLink)
def regenerar_link(
    request: Request,
    admin: Annotated[models.Administrador, Depends(admin_do_pedido)],
    db: Annotated[Session, Depends(get_db)],
):
    """Novo link do condomínio do administrador; 403 para residentes (em `admin_do_pedido`)."""
    chave = _segredo()
    condominio_id = admin.condominio_id
    try:
        feed_ical.invalidar_link(db, condominio_id)
        db.commit()
        # O commit expira os objetos da sessão, por isso o get volta a ler a versão
        # nova; um refresh a seguir repetiria o mesmo SELECT.
        condominio = db.get(models.Condominio, condominio_id)
    except OperationalError as exc:
        db.rollback()
        raise indisponivel() from exc
    log.info("Link do calendário regenerado (condominio_id=%s)", condominio_id)
    return _link(request, chave, condominio)


@router.get(
    "/condominios/{condominio_id}/calendario.ics",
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

    Só um token inválido conta para o limite por IP, por isso o limite só se
    verifica depois da consulta: um IP já limitado que traga um token válido
    (ex.: os servidores do Google) tem de continuar a receber o feed.
    """
    chave = _segredo()
    try:
        condominio = (
            db.get(models.Condominio, int(condominio_id))
            if _ID_VALIDO.fullmatch(condominio_id)
            else None
        )
    except OperationalError as exc:
        raise indisponivel() from exc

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
        raise indisponivel() from exc

    return Response(
        content=feed_ical.gerar_ics(reunioes),
        media_type="text/calendar; charset=utf-8",
        headers={
            "Content-Disposition": 'inline; filename="calendario.ics"',
            # O link dá acesso ao calendário: não guardar em caches partilhadas.
            "Cache-Control": "private, max-age=300",
        },
    )
