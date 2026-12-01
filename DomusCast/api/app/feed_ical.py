"""US-29: token e conteúdo do feed iCal do condomínio.

O token não fica guardado: é HMAC-SHA256(SEGREDO_CALENDARIO, "{condominio_id}:{versao}"),
por isso o link pode ser mostrado sempre e regenerar é só incrementar a versão
(refinamento da US-29). Mudar o SEGREDO_CALENDARIO invalida os links de todos os
condomínios.

O feed segue o TM-08 (10.6): cada evento só tem data, hora e local, com um título
fixo; não leva nomes, frações nem texto da ata.
"""

import base64
import hashlib
import hmac
import os
from datetime import datetime, timedelta, timezone

from icalendar import Calendar, Event

from . import models

VARIAVEL_SEGREDO = "SEGREDO_CALENDARIO"
TAMANHO_MINIMO_SEGREDO = 32

TITULO_EVENTO = "Assembleia de condóminos"
NOME_CALENDARIO = "Assembleias do condomínio (DomusCast)"
# A reunião não tem hora de fim (US-13).
DURACAO_REUNIAO = timedelta(hours=2)
# Reuniões dos últimos 12 meses e as futuras.
JANELA_PASSADO = timedelta(days=365)
# Sugestão às apps de calendário; o Google Calendar ignora-a e atualiza quando quer.
INTERVALO_ATUALIZACAO = timedelta(hours=1)


def segredo() -> bytes | None:
    """O segredo do HMAC, ou None se faltar ou for curto (as rotas devolvem 503).

    Nunca tem valor por omissão: um valor fixo no código tornaria os tokens previsíveis.
    """
    valor = os.environ.get(VARIAVEL_SEGREDO, "")
    if len(valor) < TAMANHO_MINIMO_SEGREDO:
        return None
    return valor.encode()


def calcular_token(chave: bytes, condominio_id: int, versao: int) -> str:
    """43 caracteres URL-safe (256 bits), iguais para o mesmo condomínio e versão."""
    digest = hmac.new(chave, f"{condominio_id}:{versao}".encode(), hashlib.sha256).digest()
    return base64.urlsafe_b64encode(digest).rstrip(b"=").decode()


def token_valido(chave: bytes, condominio: models.Condominio | None, token: str | None) -> bool:
    """Compara em tempo constante; token em falta ou condomínio inexistente dão False."""
    if condominio is None or not token:
        return False
    esperado = calcular_token(chave, condominio.id, condominio.calendario_token_versao)
    return hmac.compare_digest(token.encode(), esperado.encode())


def _utc(valor: datetime) -> datetime:
    # O SQLite dos testes devolve datas sem fuso; a API guarda-as sempre em UTC.
    if valor.tzinfo is None:
        return valor.replace(tzinfo=timezone.utc)
    return valor.astimezone(timezone.utc)


def inicio_da_janela(agora: datetime | None = None) -> datetime:
    return (agora or datetime.now(timezone.utc)) - JANELA_PASSADO


def gerar_ics(reunioes: list[models.Reuniao]) -> bytes:
    """Calendário RFC 5545 com um VEVENT por reunião, com as horas em UTC (sufixo Z).

    O UID é estável (`reuniao-{id}@domuscast`), para as apps atualizarem o evento
    em vez de o duplicarem. LAST-MODIFIED é `atualizado_em` (US-28), que muda
    quando a reunião é alterada. As reuniões ainda não se editam (US-13), por isso
    DTSTAMP é a data de criação e SEQUENCE é 0.
    """
    cal = Calendar()
    cal.add("prodid", "-//DomusCast//Feed iCal do condomínio//PT")
    cal.add("version", "2.0")
    cal.add("calscale", "GREGORIAN")
    cal.add("x-wr-calname", NOME_CALENDARIO)
    cal.add("refresh-interval", INTERVALO_ATUALIZACAO, parameters={"VALUE": "DURATION"})
    # Propriedade X- (Outlook): o valor vai como texto, já no formato de duração.
    cal.add("x-published-ttl", "PT1H")

    for reuniao in reunioes:
        inicio = _utc(reuniao.data_hora)
        criado = _utc(reuniao.criado_em)
        evento = Event()
        evento.add("uid", f"reuniao-{reuniao.id}@domuscast")
        evento.add("dtstamp", criado)
        evento.add("last-modified", _utc(reuniao.atualizado_em))
        evento.add("sequence", 0)
        evento.add("dtstart", inicio)
        evento.add("dtend", inicio + DURACAO_REUNIAO)
        evento.add("summary", TITULO_EVENTO)
        if reuniao.local:
            evento.add("location", reuniao.local)
        cal.add_component(evento)

    return cal.to_ical()
