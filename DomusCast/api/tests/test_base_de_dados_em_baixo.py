"""T-03: com a base de dados em baixo, a API responde 503 com Retry-After em todas as rotas."""

import pytest
from fastapi.testclient import TestClient
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker

from app.database import get_db
from app.main import app


@pytest.fixture
def api_sem_base_de_dados(tmp_path):
    # Um ficheiro SQLite numa pasta que não existe: cada consulta dá OperationalError,
    # como o PostgreSQL parado (o psycopg dá o mesmo erro do SQLAlchemy).
    engine = create_engine(f"sqlite:///{tmp_path / 'nao-existe' / 'condoapp.db'}")
    Sessao = sessionmaker(bind=engine)

    def get_db_em_baixo():
        db = Sessao()
        try:
            yield db
        finally:
            db.close()

    app.dependency_overrides[get_db] = get_db_em_baixo
    with TestClient(app) as cliente:
        yield cliente
    app.dependency_overrides.clear()
    engine.dispose()


def _indisponivel(resposta):
    assert resposta.status_code == 503, resposta.text
    assert resposta.headers["Retry-After"] == "5"
    dados = resposta.json()
    assert dados["codigo"] == "servico_indisponivel"
    assert dados["request_id"] == resposta.headers["X-Request-ID"]


def test_criar_reporte_com_a_base_de_dados_em_baixo_responde_503(api_sem_base_de_dados):
    # Antes da correção: 500 erro_interno, porque a autenticação não apanhava o erro.
    _indisponivel(
        api_sem_base_de_dados.post(
            "/reportes",
            headers={"Authorization": "Bearer qualquer", "Idempotency-Key": "chave"},
            files={"descricao": (None, "Infiltração na garagem")},
        )
    )


def test_listar_reportes_com_a_base_de_dados_em_baixo_responde_503(api_sem_base_de_dados):
    _indisponivel(api_sem_base_de_dados.get("/reportes", headers={"Authorization": "Bearer qualquer"}))


def test_health_com_a_base_de_dados_em_baixo_responde_503(api_sem_base_de_dados):
    _indisponivel(api_sem_base_de_dados.get("/health"))
