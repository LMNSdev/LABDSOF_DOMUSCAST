"""US-15: o residente entra com o token do QR code da fração e o seu nome.
US-21: o residente corrige o nome, com as mesmas regras.
US-23: o administrador remove a identidade de quem saiu.

O token só é validado aqui, por isso a fração só é revelada depois de criada a
identidade. A credencial devolvida fica no telemóvel; o servidor guarda o hash.
"""

import unicodedata
from datetime import datetime, timezone
from typing import Annotated

from fastapi import APIRouter, Depends, HTTPException, Request, Response
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from .. import feed_ical, models, rate_limit, schemas
from ..database import get_db
from ..erros import ErroApi
from ..security import (
    CREDENCIAL_INVALIDA,
    admin_do_pedido,
    gerar_token,
    hash_token,
    residente_atual,
)

router = APIRouter()

MAX_IDENTIDADES_POR_FRACAO = 10
JANELA_S = 3600
TENTATIVAS_POR_QR = 30
TOKENS_INVALIDOS_POR_IP = 20
MENSAGEM_NOME_DUPLICADO = "Já existe alguém com este nome na sua fração."


@router.get("/me", response_model=schemas.IdentidadeMe)
def identidade_atual(
    identidade: Annotated[models.Identidade, Depends(residente_atual)],
):
    return schemas.IdentidadeMe(
        id=identidade.id,
        nome=identidade.nome,
        fracao=identidade.fracao.designacao,
        papel=identidade.papel,
    )


@router.patch(
    "/me",
    response_model=schemas.IdentidadeMe,
    responses={
        401: {"description": "Sem credencial válida, também com a identidade removida."},
        409: {"description": "`nome_duplicado`: outro residente da fração já tem este nome."},
    },
)
def corrigir_nome(
    dados: schemas.NomeUpdate,
    identidade: Annotated[models.Identidade, Depends(residente_atual)],
    db: Annotated[Session, Depends(get_db)],
):
    """US-21: o residente corrige o nome, com as regras da US-15.

    O nome é único na fração, ignorando maiúsculas, acentos e espaços. Pôr o mesmo
    nome, ou só mudar maiúsculas, é aceite, porque a identidade é a mesma. Os reportes
    leem o nome da identidade em cada pedido, por isso os que têm `mostrar_nome`
    passam a mostrar o novo sem mais nada.

    Um só UPDATE condicional, como em `remover_identidade`: se a identidade for
    removida em simultâneo, o nome não é gravado e a resposta é 401. Dois residentes
    a escolher o mesmo nome ao mesmo tempo esbarram na restrição única: um recebe 409.
    """
    nome_normalizado = normalizar_nome(dados.nome)
    resposta = schemas.IdentidadeMe(
        id=identidade.id,
        nome=dados.nome,
        fracao=identidade.fracao.designacao,
        papel=identidade.papel,
    )
    repetido = (
        db.query(models.Identidade.id)
        .filter(
            models.Identidade.fracao_id == identidade.fracao_id,
            models.Identidade.removida_em.is_(None),
            models.Identidade.nome_normalizado == nome_normalizado,
            models.Identidade.id != identidade.id,
        )
        .first()
    )
    if repetido is not None:
        raise ErroApi(409, "nome_duplicado", MENSAGEM_NOME_DUPLICADO)
    try:
        n = (
            db.query(models.Identidade)
            .filter(
                models.Identidade.id == identidade.id,
                models.Identidade.removida_em.is_(None),
            )
            .update(
                {"nome": dados.nome, "nome_normalizado": nome_normalizado},
                synchronize_session=False,
            )
        )
        if n == 0:
            db.rollback()
            raise HTTPException(status_code=401, detail=CREDENCIAL_INVALIDA)
        db.commit()
    except IntegrityError:
        # Outro residente ficou com o nome entretanto, ou o nome é de uma identidade
        # removida que ainda o guarda (#105).
        db.rollback()
        raise ErroApi(409, "nome_duplicado", MENSAGEM_NOME_DUPLICADO) from None
    return resposta


@router.put("/{identidade_id}/papel", response_model=schemas.IdentidadePapel)
def alterar_papel(
    identidade_id: int,
    dados: schemas.PapelIdentidadeUpdate,
    admin: Annotated[models.Administrador, Depends(admin_do_pedido)],
    db: Annotated[Session, Depends(get_db)],
):
    """Dá ou retira o papel de comissão; 404 se não existir, já foi removida ou é de
    outro condomínio (não revela qual).

    Um só UPDATE condicional, como em `remover_identidade`: se a identidade for
    removida em simultâneo, o papel não é gravado e a resposta é 404.
    """
    do_condominio = db.query(models.Fracao.id).filter(
        models.Fracao.condominio_id == admin.condominio_id
    )
    n = (
        db.query(models.Identidade)
        .filter(
            models.Identidade.id == identidade_id,
            models.Identidade.removida_em.is_(None),
            models.Identidade.fracao_id.in_(do_condominio),
        )
        .update({"papel": dados.papel}, synchronize_session=False)
    )
    if n == 0:
        raise HTTPException(status_code=404, detail="Identidade não encontrada.")
    # Lido antes do commit: a linha ainda está bloqueada e o nome não pode ser apagado.
    nome = db.query(models.Identidade.nome).filter(models.Identidade.id == identidade_id).scalar()
    db.commit()
    return schemas.IdentidadePapel(id=identidade_id, nome=nome, papel=dados.papel)


def normalizar_nome(nome: str) -> str:
    """Ignora maiúsculas, acentos e espaços: "João  Dias" e "joao dias" são o mesmo nome."""
    sem_acentos = "".join(
        c for c in unicodedata.normalize("NFD", nome) if unicodedata.category(c) != "Mn"
    )
    return "".join(sem_acentos.casefold().split())


@router.post("", response_model=schemas.IdentidadeCriada, status_code=201)
def criar_identidade(
    dados: schemas.IdentidadeCreate,
    request: Request,
    db: Annotated[Session, Depends(get_db)],
):
    qr = (
        db.query(models.QrToken)
        .filter(
            models.QrToken.token_hash == hash_token(dados.token),
            models.QrToken.revogado_em.is_(None),
        )
        .first()
    )
    if qr is None:
        # Inválido e revogado têm a mesma resposta (TM-01). Só estas tentativas contam por IP.
        rate_limit.verificar(request, "identidade_token_invalido", TOKENS_INVALIDOS_POR_IP, JANELA_S)
        raise ErroApi(404, "qr_invalido", "Este QR code não é válido ou foi revogado.")

    # Por QR code e não por IP: os vizinhos partilham o IP público do prédio.
    rate_limit.verificar(
        request, f"identidade_qr:{qr.id}", TENTATIVAS_POR_QR, JANELA_S, por_ip=False
    )

    ativas = db.query(models.Identidade).filter(
        models.Identidade.fracao_id == qr.fracao_id,
        models.Identidade.removida_em.is_(None),
    )
    if ativas.count() >= MAX_IDENTIDADES_POR_FRACAO:
        raise ErroApi(409, "fracao_cheia", "Esta fração já tem 10 residentes.")

    nome_normalizado = normalizar_nome(dados.nome)
    if ativas.filter(models.Identidade.nome_normalizado == nome_normalizado).first():
        raise ErroApi(409, "nome_duplicado", MENSAGEM_NOME_DUPLICADO)

    credencial = gerar_token()
    identidade = models.Identidade(
        fracao_id=qr.fracao_id,
        qr_token_id=qr.id,
        nome=dados.nome,
        nome_normalizado=nome_normalizado,
        credencial_hash=hash_token(credencial),
    )
    db.add(identidade)
    try:
        db.commit()
    except IntegrityError:
        # Pedidos simultâneos com o mesmo nome, ou nome de uma identidade removida (#105).
        db.rollback()
        raise ErroApi(409, "nome_duplicado", MENSAGEM_NOME_DUPLICADO) from None

    return schemas.IdentidadeCriada(
        id=identidade.id,
        nome=identidade.nome,
        fracao=qr.fracao.designacao,
        credencial=credencial,
    )


@router.delete("/{identidade_id}", status_code=204)
def remover_identidade(
    identidade_id: int,
    admin: Annotated[models.Administrador, Depends(admin_do_pedido)],
    db: Annotated[Session, Depends(get_db)],
):
    """Apaga o nome e regista quem removeu; a credencial deixa de ser aceite (401).

    Os reportes ficam, sem autor visível ("Residente removido"). Como o nome
    normalizado fica vazio, o mesmo nome volta a ser aceite na fração.
    404 se não existir, já foi removida ou é de outro condomínio (não revela qual).

    Um só UPDATE condicional: numa remoção em simultâneo, a segunda recebe 404 e
    não sobrescreve quem removeu primeiro.

    Na mesma transação, o link do calendário do condomínio (US-29) é regenerado:
    o residente removido podia tê-lo guardado e continuaria a ver as reuniões.
    Quem subscreveu tem de subscrever o novo link.
    """
    do_condominio = db.query(models.Fracao.id).filter(
        models.Fracao.condominio_id == admin.condominio_id
    )
    n = (
        db.query(models.Identidade)
        .filter(
            models.Identidade.id == identidade_id,
            models.Identidade.removida_em.is_(None),
            models.Identidade.fracao_id.in_(do_condominio),
        )
        .update(
            {
                "nome": None,
                "nome_normalizado": None,
                "removida_em": datetime.now(timezone.utc),
                "removida_por": admin.id,
            },
            synchronize_session=False,
        )
    )
    if n == 0:
        raise HTTPException(status_code=404, detail="Identidade não encontrada.")
    feed_ical.invalidar_link(db, admin.condominio_id)
    db.commit()
    return Response(status_code=204)
