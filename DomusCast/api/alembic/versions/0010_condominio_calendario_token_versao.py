"""Adiciona calendario_token_versao ao condomínio (US-29)

O token do feed iCal é derivado por HMAC de "{condominio_id}:{versao}" com o
SEGREDO_CALENDARIO, por isso não fica guardado; regenerar o link incrementa a
versão. Substitui o calendario_token_hash previsto em 8.3, que nunca foi criado.

Revision ID: 0010
Revises: 0008
Create Date: 2026-11-25
"""
from typing import Sequence

from alembic import op
import sqlalchemy as sa


# 0010 como no refinamento de 2026-11-26, que pede down_revision = "0009". A 0009 é
# da US-10 (PR #130), que ainda não está na main, por isso, por agora, esta migração
# segue a 0008 (US-28). TODO: mudar down_revision para "0009" quando a US-10 entrar.
revision: str = "0010"
down_revision: str | None = "0008"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    op.add_column(
        "condominio",
        sa.Column(
            "calendario_token_versao",
            sa.Integer(),
            server_default="1",
            nullable=False,
        ),
    )


def downgrade() -> None:
    op.drop_column("condominio", "calendario_token_versao")
