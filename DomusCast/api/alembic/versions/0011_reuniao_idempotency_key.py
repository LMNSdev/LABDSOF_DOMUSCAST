"""Adiciona idempotency_key à reunião, única por condomínio (US-18)

A fila local da app reenvia POST /reunioes com a mesma Idempotency-Key depois de
uma falha de ligação; um reenvio devolve a reunião já criada, sem outra reunião
nem outro job publicar_calendario. Nula nas reuniões criadas antes desta versão:
o PostgreSQL não compara NULLs numa restrição única.

Revision ID: 0011
Revises: 0010
Create Date: 2026-12-05
"""
from typing import Sequence

from alembic import op
import sqlalchemy as sa


revision: str = "0011"
down_revision: str | None = "0010"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None

TABELA = "reuniao"
UNIQUE = "uq_reuniao_condominio_idempotency_key"


def upgrade() -> None:
    op.add_column(TABELA, sa.Column("idempotency_key", sa.String(64), nullable=True))
    op.create_unique_constraint(UNIQUE, TABELA, ["condominio_id", "idempotency_key"])


def downgrade() -> None:
    op.drop_constraint(UNIQUE, TABELA, type_="unique")
    op.drop_column(TABELA, "idempotency_key")
