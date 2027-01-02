"""Ocultar e repor um reporte (US-32)

`reporte.oculto_em` e `reporte.oculto_por` ficam preenchidos enquanto o reporte
está oculto. `reporte_historico.acao` distingue uma mudança de estado de uma
ocultação ou reposição; as linhas existentes ficam com `estado`.

Revision ID: 0012
Revises: 0011
Create Date: 2026-12-26
"""
from typing import Sequence

from alembic import op
import sqlalchemy as sa


revision: str = "0012"
down_revision: str | None = "0011"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None

FK = "fk_reporte_oculto_por"


def upgrade() -> None:
    op.add_column("reporte", sa.Column("oculto_em", sa.DateTime(timezone=True), nullable=True))
    op.add_column(
        "reporte",
        sa.Column("oculto_por", sa.Integer(), sa.ForeignKey("administrador.id", name=FK), nullable=True),
    )
    acao = sa.Enum("estado", "ocultado", "reposto", name="acao_historico")
    acao.create(op.get_bind(), checkfirst=True)
    op.add_column(
        "reporte_historico",
        sa.Column("acao", acao, nullable=False, server_default="estado"),
    )


def downgrade() -> None:
    op.drop_column("reporte_historico", "acao")
    sa.Enum(name="acao_historico").drop(op.get_bind(), checkfirst=True)
    op.drop_constraint(FK, "reporte", type_="foreignkey")
    op.drop_column("reporte", "oculto_por")
    op.drop_column("reporte", "oculto_em")
