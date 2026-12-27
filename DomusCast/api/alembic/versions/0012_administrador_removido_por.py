"""Adiciona coluna removido_por ao administrador (US-30)

Regista o administrador que removeu outro (ou a si próprio), pela mesma razão de
identidade.removida_por (US-23).

Revision ID: 0012
Revises: 0011
Create Date: 2026-12-27
"""
from typing import Sequence

from alembic import op
import sqlalchemy as sa


revision: str = "0012"
down_revision: str | None = "0011"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    op.add_column(
        "administrador",
        sa.Column(
            "removido_por",
            sa.Integer(),
            sa.ForeignKey("administrador.id", name="fk_administrador_removido_por"),
            nullable=True,
        ),
    )


def downgrade() -> None:
    op.drop_constraint("fk_administrador_removido_por", "administrador", type_="foreignkey")
    op.drop_column("administrador", "removido_por")
