"""#196: mais pedidos do que ligações à base de dados não bloqueiam a API (app/admissao.py)."""

import asyncio
from uuid import uuid4

import anyio
import httpx
import pytest
from prometheus_client import REGISTRY
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker
from sqlalchemy.pool import QueuePool

from app import admissao, database, models
from app.database import Base, get_db
from app.main import app
from app.security import hash_token

CREDENCIAL = uuid4().hex


@pytest.fixture
def pool_pequena(tmp_path):
    """A API com uma pool de 1 ligação, como a de 15 do T-04 mas em pequeno."""
    engine = create_engine(
        f"sqlite:///{tmp_path / 'admissao.db'}",
        poolclass=QueuePool,
        pool_size=1,
        max_overflow=0,
        pool_timeout=0.5,
        connect_args={"check_same_thread": False},
    )
    Base.metadata.create_all(bind=engine)
    Sessao = sessionmaker(bind=engine, autoflush=False)
    with Sessao() as db:
        condominio = models.Condominio(nome="Condomínio da admissão", n_fracoes=1)
        db.add(condominio)
        db.flush()
        fracao = models.Fracao(condominio_id=condominio.id, designacao="A")
        db.add(fracao)
        db.flush()
        db.add(models.Identidade(fracao_id=fracao.id, nome="Residente", credencial_hash=hash_token(CREDENCIAL)))
        db.commit()

    def get_db_pequena():
        db = Sessao()
        try:
            yield db
        finally:
            db.close()

    app.dependency_overrides[get_db] = get_db_pequena
    yield
    app.dependency_overrides.clear()
    engine.dispose()


def _vagas(monkeypatch, vagas, espera_s):
    monkeypatch.setattr(admissao, "_vagas", asyncio.Semaphore(vagas))
    monkeypatch.setattr(admissao, "ESPERA_MAX_S", espera_s)


@pytest.mark.anyio
async def test_mais_pedidos_do_que_ligacoes_nao_bloqueiam_a_api(pool_pequena, monkeypatch):
    # Antes da correção: 18 dos 20 pedidos acabavam em 500 com o TimeoutError da pool,
    # porque o pedido que tinha a ligação esperava por um thread ocupado por outro
    # pedido à espera da ligação (o que o T-04 viu, em pequeno).
    _vagas(monkeypatch, vagas=1, espera_s=0.3)
    anyio.to_thread.current_default_thread_limiter().total_tokens = 2
    auth = {"Authorization": f"Bearer {CREDENCIAL}"}
    transporte = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transporte, base_url="http://api") as cliente:
        respostas = await asyncio.gather(*(cliente.get("/reportes", headers=auth) for _ in range(20)))
        saude = await cliente.get("/health")

    codigos = [r.status_code for r in respostas]
    assert 500 not in codigos
    assert set(codigos) <= {200, 503}
    assert 200 in codigos
    for resposta in respostas:
        if resposta.status_code == 503:
            assert resposta.headers["Retry-After"] == "5"
            assert resposta.json()["codigo"] == "servico_indisponivel"
    # Logo a seguir ao pico, a API responde outra vez.
    assert saude.status_code == 200


@pytest.mark.anyio
async def test_vagas_cabem_na_pool_e_nos_threads():
    assert admissao.VAGAS == database.engine.pool.size() + database.MAX_OVERFLOW
    assert database.engine.pool.size() == database.POOL_SIZE
    assert admissao.VAGAS < anyio.to_thread.current_default_thread_limiter().total_tokens


def _contados(metodo, rota, codigo):
    return REGISTRY.get_sample_value(
        "pedidos_total", {"metodo": metodo, "rota": rota, "codigo": codigo}
    ) or 0


def test_sem_vagas_responde_503_no_formato_de_8_4_e_conta_no_sli(client, monkeypatch):
    _vagas(monkeypatch, vagas=0, espera_s=0.05)
    antes = _contados("POST", "/reportes", "503")

    resposta = client.post(
        "/reportes",
        headers={"Authorization": "Bearer qualquer", "Idempotency-Key": "chave"},
        files={"descricao": (None, "Avaria")},
    )

    assert resposta.status_code == 503
    assert resposta.headers["Retry-After"] == "5"
    dados = resposta.json()
    assert dados["codigo"] == "servico_indisponivel"
    assert dados["mensagem"] == admissao.MENSAGEM
    assert dados["request_id"] == resposta.headers["X-Request-ID"]
    # Conta no SLI de POST /reportes (8.7), com a rota e não como "sem_rota".
    assert _contados("POST", "/reportes", "503") == antes + 1


def test_metrics_responde_mesmo_sem_vagas(client, monkeypatch):
    _vagas(monkeypatch, vagas=0, espera_s=0.05)

    assert client.get("/metrics").status_code == 200
    assert client.get("/health").status_code == 503
