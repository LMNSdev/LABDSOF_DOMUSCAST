"""US-19 e US-30: vários administradores no mesmo condomínio, por convite, e remover quem sai.

Um administrador gera um código de convite (8 caracteres, 48 h, uso único) e quem o
recebe entra como administrador do mesmo condomínio, com as mesmas permissões. Só o
hash do código fica guardado (como o token do QR code, 10.5), por isso o código só se
vê na resposta que o gera.

Código errado, expirado ou já usado dá sempre o mesmo `404 convite_invalido` (TM-01).
Só as tentativas falhadas contam para o limite por IP, porque os vizinhos partilham o
IP do prédio (a mesma razão da US-15).

US-30: qualquer administrador remove outro ou a si próprio, exceto o último. A credencial
removida deixa de ser aceite em qualquer pedido (401), porque `utilizador_atual` só
procura administradores com `removido_em` nulo.
"""

import secrets
from datetime import datetime, timedelta, timezone
from typing import Annotated

from fastapi import APIRouter, Depends, HTTPException, Request, Response
from sqlalchemy import update
from sqlalchemy.exc import OperationalError
from sqlalchemy.orm import Session

from .. import feed_ical, models, rate_limit, schemas
from ..database import get_db
from ..erros import ErroApi, indisponivel
from ..security import CREDENCIAL_INVALIDA, admin_do_pedido, gerar_token, hash_token

router = APIRouter()

# Sem 0/O nem 1/I/L, para o código poder ser ditado ou escrito à mão.
ALFABETO_CONVITE = "ABCDEFGHJKMNPQRSTUVWXYZ23456789"
TAMANHO_CONVITE = 8
VALIDADE_CONVITE = timedelta(hours=48)
MAX_ADMINISTRADORES = 5
CONVITES_INVALIDOS_POR_IP = 20
JANELA_S = 3600
MENSAGEM_LIMITE = "O condomínio já tem 5 administradores."
MENSAGEM_CONVITE_INVALIDO = "Código inválido ou expirado. Peça um novo ao administrador."
MENSAGEM_ULTIMO = "Não pode remover o último administrador do condomínio."


def gerar_codigo() -> str:
    return "".join(secrets.choice(ALFABETO_CONVITE) for _ in range(TAMANHO_CONVITE))


def normalizar_codigo(codigo: str) -> str:
    """Aceita o código como foi mostrado ("K7QM 2XPA"), com hífen ou em minúsculas."""
    return "".join(c for c in codigo.upper() if c.isalnum())


def _ativos(db: Session, condominio_id: int):
    return db.query(models.Administrador).filter(
        models.Administrador.condominio_id == condominio_id,
        models.Administrador.removido_em.is_(None),
    )


def n_ativos(db: Session, condominio_id: int, bloquear: bool = False) -> int:
    """Administradores ativos do condomínio.

    Com `bloquear`, bloqueia primeiro a linha do condomínio (`SELECT ... FOR UPDATE`) e
    só depois conta, numa segunda query: dois pedidos em simultâneo esperam um pelo
    outro e não passam os dois o limite. Bloquear só as linhas dos administradores não
    chegava: em READ COMMITTED, o segundo pedido não vê a linha que o primeiro inseriu e
    volta a contar o mesmo. A contagem, feita depois do bloqueio, já a vê. No SQLite dos
    testes o FOR UPDATE é ignorado.
    """
    if bloquear:
        db.query(models.Condominio.id).filter(
            models.Condominio.id == condominio_id
        ).with_for_update().one()
    return _ativos(db, condominio_id).count()


def _do_proprio_condominio(admin: models.Administrador, condominio_id: int) -> None:
    if admin.condominio_id != condominio_id:
        raise ErroApi(404, "nao_encontrado", "Condomínio não encontrado.")


@router.get(
    "/condominios/{condominio_id}/administradores",
    response_model=list[schemas.AdministradorResumo],
)
def listar_administradores(
    condominio_id: int,
    admin: Annotated[models.Administrador, Depends(admin_do_pedido)],
    db: Annotated[Session, Depends(get_db)],
):
    _do_proprio_condominio(admin, condominio_id)
    ativos = _ativos(db, condominio_id).order_by(
        models.Administrador.criado_em, models.Administrador.id
    )
    return [
        schemas.AdministradorResumo(id=a.id, nome=a.nome, criado_em=a.criado_em, eu=a.id == admin.id)
        for a in ativos
    ]


@router.post(
    "/condominios/{condominio_id}/convites-admin",
    response_model=schemas.ConviteAdminCriado,
    status_code=201,
)
def criar_convite(
    condominio_id: int,
    admin: Annotated[models.Administrador, Depends(admin_do_pedido)],
    db: Annotated[Session, Depends(get_db)],
):
    _do_proprio_condominio(admin, condominio_id)
    if n_ativos(db, condominio_id) >= MAX_ADMINISTRADORES:
        raise ErroApi(409, "limite_administradores", MENSAGEM_LIMITE)
    codigo = gerar_codigo()
    expira_em = datetime.now(timezone.utc) + VALIDADE_CONVITE
    db.add(models.ConviteAdmin(
        condominio_id=condominio_id,
        codigo_hash=hash_token(codigo),
        criado_por=admin.id,
        expira_em=expira_em,
    ))
    db.commit()
    return schemas.ConviteAdminCriado(codigo=codigo, expira_em=expira_em)


@router.post("/administradores", response_model=schemas.AdministradorCriado, status_code=201)
def entrar_com_convite(
    dados: schemas.ConviteAdminUsar,
    request: Request,
    db: Annotated[Session, Depends(get_db)],
):
    # Um IP que já esgotou as tentativas falhadas recebe 429 antes de se procurar o
    # convite. Senão, um código certo continuava a passar e o limite não travava a
    # adivinha. Esta verificação não conta como tentativa.
    rate_limit.verificar(
        request, "convite_admin_invalido", CONVITES_INVALIDOS_POR_IP, JANELA_S, contar=False
    )
    agora = datetime.now(timezone.utc)
    codigo_hash = hash_token(normalizar_codigo(dados.codigo))
    convite = (
        db.query(models.ConviteAdmin)
        .filter(
            models.ConviteAdmin.codigo_hash == codigo_hash,
            models.ConviteAdmin.usado_em.is_(None),
            models.ConviteAdmin.expira_em > agora,
        )
        .first()
    )
    if convite is None:
        rate_limit.verificar(request, "convite_admin_invalido", CONVITES_INVALIDOS_POR_IP, JANELA_S)
        raise ErroApi(404, "convite_invalido", MENSAGEM_CONVITE_INVALIDO)

    if n_ativos(db, convite.condominio_id, bloquear=True) >= MAX_ADMINISTRADORES:
        db.rollback()
        raise ErroApi(409, "limite_administradores", MENSAGEM_LIMITE)

    # UPDATE condicional: com dois pedidos em simultâneo com o mesmo código, só um
    # encontra `usado_em` nulo; o outro recebe o mesmo 404 de um código já usado.
    usado = db.execute(
        update(models.ConviteAdmin)
        .where(
            models.ConviteAdmin.id == convite.id,
            models.ConviteAdmin.usado_em.is_(None),
            models.ConviteAdmin.expira_em > agora,
        )
        .values(usado_em=agora)
        .execution_options(synchronize_session=False)
    )
    if usado.rowcount == 0:
        db.rollback()
        rate_limit.verificar(request, "convite_admin_invalido", CONVITES_INVALIDOS_POR_IP, JANELA_S)
        raise ErroApi(404, "convite_invalido", MENSAGEM_CONVITE_INVALIDO)

    credencial = gerar_token()
    novo = models.Administrador(
        condominio_id=convite.condominio_id,
        nome=dados.nome,
        credencial_hash=hash_token(credencial),
    )
    db.add(novo)
    db.commit()
    return schemas.AdministradorCriado(
        id=novo.id,
        nome=novo.nome,
        condominio_id=novo.condominio_id,
        condominio_nome=novo.condominio.nome,
        credencial=credencial,
    )


@router.delete("/administradores/{administrador_id}", status_code=204)
def remover_administrador(
    administrador_id: int,
    admin: Annotated[models.Administrador, Depends(admin_do_pedido)],
    db: Annotated[Session, Depends(get_db)],
):
    """US-30: remove um administrador do mesmo condomínio, também o próprio.

    A linha do condomínio fica bloqueada antes de contar os ativos: com dois
    administradores a removerem-se um ao outro ao mesmo tempo, o segundo pedido espera
    pelo primeiro. Quando continua, já foi removido e recebe 401, como qualquer
    credencial removida; com dois, o condomínio nunca fica sem nenhum (409 ao último).
    404 se não existir, já foi removido ou é de outro condomínio (não revela qual).

    Na mesma transação, os convites por usar de quem sai deixam de servir (senão podia
    voltar a entrar com um deles) e o link do calendário muda, como ao remover um
    residente (US-23).
    """
    try:
        ativos = n_ativos(db, admin.condominio_id, bloquear=True)
        # A credencial foi validada antes do bloqueio: quem pede pode ter sido removido
        # entretanto por um pedido que terminou enquanto este esperava.
        if _ativos(db, admin.condominio_id).filter(models.Administrador.id == admin.id).count() == 0:
            db.rollback()
            raise HTTPException(status_code=401, detail=CREDENCIAL_INVALIDA)
        alvo = (
            _ativos(db, admin.condominio_id)
            .filter(models.Administrador.id == administrador_id)
            .first()
        )
        if alvo is None:
            db.rollback()
            raise ErroApi(404, "nao_encontrado", "Administrador não encontrado.")
        if ativos <= 1:
            db.rollback()
            raise ErroApi(409, "ultimo_administrador", MENSAGEM_ULTIMO)
        agora = datetime.now(timezone.utc)
        alvo.removido_em = agora
        alvo.removido_por = admin.id
        db.query(models.ConviteAdmin).filter(
            models.ConviteAdmin.criado_por == alvo.id,
            models.ConviteAdmin.usado_em.is_(None),
            models.ConviteAdmin.expira_em > agora,
        ).update({models.ConviteAdmin.expira_em: agora}, synchronize_session=False)
        feed_ical.invalidar_link(db, admin.condominio_id)
        db.commit()
    except OperationalError as exc:
        db.rollback()
        raise indisponivel() from exc
    return Response(status_code=204)
