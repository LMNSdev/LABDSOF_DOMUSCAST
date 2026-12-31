import os
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker, DeclarativeBase

DATABASE_URL = os.getenv("DATABASE_URL", "postgresql://condoapp:condoapp@localhost:5433/condoapp")

# Os valores por omissão do SQLAlchemy, escritos aqui porque o limite de pedidos da API
# (app/admissao.py, #196) depende deles: no máximo 15 ligações ao mesmo tempo por processo.
POOL_SIZE = 5
MAX_OVERFLOW = 10
POOL_MAX_LIGACOES = POOL_SIZE + MAX_OVERFLOW

# T-03: depois de a base de dados reiniciar, as ligações guardadas na pool já não servem.
# Com pool_pre_ping, cada ligação é testada antes de ser usada e as mortas são trocadas,
# em vez de o primeiro pedido a seguir ao reinício acabar em erro.
engine = create_engine(
    DATABASE_URL, pool_size=POOL_SIZE, max_overflow=MAX_OVERFLOW, pool_pre_ping=True
)
SessionLocal = sessionmaker(autocommit=False, autoflush=False, bind=engine)


class Base(DeclarativeBase):
    pass


def get_db():
    db = SessionLocal()
    try:
        yield db
    finally:
        db.close()
