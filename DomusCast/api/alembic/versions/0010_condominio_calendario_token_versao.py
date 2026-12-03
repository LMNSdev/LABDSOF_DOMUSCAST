"""Adiciona calendario_token_versao ao condomínio (US-29)

O token do feed iCal é derivado por HMAC de "{condominio_id}:{versao}" com o
SEGREDO_CALENDARIO, por isso não fica guardado; regenerar o link incrementa a
versão. Substitui o calendario_token_hash previsto em 8.3, que nunca foi criado.

Revision ID: 0010
Revises: 0009
Create Date: 2026-11-25
"""
from typing import Sequence

from alembic import op
import sqlalchemy as sa


# Segue a 0009 da US-10 (PR #130), como no refinamento de 2026-11-26. O PR #130
# entra primeiro na main: até lá, o `alembic upgrade head` deste PR falha (falta a
# 0009), o que impede o merge pela ordem errada. Com as duas a seguir à 0008 havia
# duas heads e o `entrypoint.sh` não arrancava.
revision: str = "0010"
down_revision: str | None = "0009"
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
