"""Tokens aleatórios e autenticação do administrador (ADR-008: credencial mock, autorização real)."""

import hashlib
import secrets
from typing import Annotated

from fastapi import Depends, HTTPException, Request
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from sqlalchemy.orm import Session

from . import models
from .database import get_db

_bearer = HTTPBearer(auto_error=False)
CREDENCIAL_EM_FALTA = "Credencial em falta."
CREDENCIAL_INVALIDA = "Credencial inválida."


def gerar_token() -> str:
    """Token longo e não adivinhável (256 bits), sem relação com a fração ou o condomínio."""
    return secrets.token_urlsafe(32)


def hash_token(token: str) -> str:
    return hashlib.sha256(token.encode()).hexdigest()


def _admin_por_credencial(db: Session, credencial: str) -> models.Administrador | None:
    return (
        db.query(models.Administrador)
        .filter(
            models.Administrador.credencial_hash == hash_token(credencial),
            models.Administrador.removido_em.is_(None),
        )
        .first()
    )


def _identidade_por_credencial(db: Session, credencial: str) -> models.Identidade | None:
    return (
        db.query(models.Identidade)
        .filter(
            models.Identidade.credencial_hash == hash_token(credencial),
            models.Identidade.removida_em.is_(None),
        )
        .first()
    )


def utilizador_atual(
    request: Request,
    cred: Annotated[HTTPAuthorizationCredentials | None, Depends(_bearer)],
    db: Annotated[Session, Depends(get_db)],
) -> models.Administrador | models.Identidade:
    """Administrador ou residente dono da credencial Bearer; 401 se faltar, for inválida ou removida."""
    if cred is None:
        raise HTTPException(status_code=401, detail=CREDENCIAL_EM_FALTA)
    utilizador = _admin_por_credencial(db, cred.credentials) or _identidade_por_credencial(
        db, cred.credentials
    )
    if utilizador is None:
        raise HTTPException(status_code=401, detail=CREDENCIAL_INVALIDA)
    # Só o id entra no log do pedido (8.7), nunca o nome.
    chave = "administrador_id" if isinstance(utilizador, models.Administrador) else "identidade_id"
    request.state.utilizador = {chave: utilizador.id}
    return utilizador


def residente_atual(
    utilizador: Annotated[models.Administrador | models.Identidade, Depends(utilizador_atual)],
) -> models.Identidade:
    """Residente dono da credencial; 403 se for um administrador (10.2)."""
    if isinstance(utilizador, models.Administrador):
        raise HTTPException(status_code=403, detail="Só os residentes podem fazer isto.")
    return utilizador


def admin_do_pedido(
    utilizador: Annotated[models.Administrador | models.Identidade, Depends(utilizador_atual)],
) -> models.Administrador:
    """Administrador dono da credencial; 401 sem credencial válida, 403 se for um residente (10.2)."""
    if not isinstance(utilizador, models.Administrador):
        raise HTTPException(status_code=403, detail="Só o administrador pode fazer isto.")
    return utilizador


def condominio_de(quem: models.Administrador | models.Identidade) -> int:
    """Condomínio de quem fez o pedido, a partir da credencial (nunca do pedido)."""
    if isinstance(quem, models.Administrador):
        return quem.condominio_id
    return quem.fracao.condominio_id


def exigir_admin_do_condominio(admin: models.Administrador, condominio_id: int) -> None:
    if admin.condominio_id != condominio_id:
        raise HTTPException(status_code=403, detail="Sem acesso a este condomínio.")
