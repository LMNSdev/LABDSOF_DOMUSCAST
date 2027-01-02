from contextlib import asynccontextmanager
from typing import Annotated

from fastapi import Depends, FastAPI, HTTPException, Request
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse, Response
from prometheus_client import CONTENT_TYPE_LATEST, generate_latest
from starlette.exceptions import HTTPException as StarletteHTTPException
from sqlalchemy.orm import Session
from sqlalchemy import text
from sqlalchemy.exc import OperationalError
from .admissao import vaga_na_api
from .database import get_db
from .erros import ErroApi, indisponivel, tratar_erro_api
from .limite_corpo import LimiteCorpo
from .observabilidade import configurar_logs, log, middleware_observabilidade
from .routers import (
    administradores,
    atas,
    avisos,
    condominios,
    feed_ical,
    fracoes,
    identidades,
    progresso,
    qr,
    reportes,
    reunioes,
)


@asynccontextmanager
async def lifespan(app: FastAPI):
    yield


configurar_logs()

# #196: só entram na API tantos pedidos quantas as ligações à base de dados; os outros
# esperam pela vez sem ocupar um thread e, ao fim de 2 s, recebem 503 (app/admissao.py).
app = FastAPI(
    title="DomusCast API",
    version="0.1.0",
    lifespan=lifespan,
    dependencies=[Depends(vaga_na_api)],
)

# Limite do corpo antes de o ler (US-10). Registado antes do T-07 para ficar por dentro:
# o 413 também tem request_id e entra no log e nas métricas.
app.add_middleware(LimiteCorpo)
# T-07: request_id (do cabeçalho X-Request-ID, se válido), log JSON e métricas por pedido.
app.middleware("http")(middleware_observabilidade)


def _erro(request: Request, codigo: str, mensagem: str, status_code: int, headers=None):
    return JSONResponse(
        status_code=status_code,
        headers=headers,
        content={
            "codigo": codigo,
            "mensagem": mensagem,
            "request_id": request.state.request_id,
        },
    )


@app.exception_handler(StarletteHTTPException)
async def http_exception_handler(request: Request, exc: StarletteHTTPException):
    codigos = {
        401: "nao_autenticado",
        403: "sem_permissao",
        404: "nao_encontrado",
        409: "conflito",
        413: "pedido_demasiado_grande",
        415: "formato_nao_suportado",
        422: "dados_invalidos",
        429: "limite_pedidos",
        503: "servico_indisponivel",
    }
    mensagem = (
        exc.detail
        if isinstance(exc.detail, str)
        else "O pedido não pode ser processado."
    )
    return _erro(
        request,
        codigos.get(exc.status_code, "erro"),
        mensagem,
        exc.status_code,
        exc.headers,
    )


@app.exception_handler(RequestValidationError)
async def request_validation_exception_handler(
    request: Request, _exc: RequestValidationError
):
    return _erro(request, "dados_invalidos", "Dados inválidos.", 422)


@app.exception_handler(OperationalError)
async def base_de_dados_indisponivel(request: Request, exc: OperationalError):
    # T-03: com a base de dados em baixo, todas as rotas respondem 503 com Retry-After,
    # como o /health. Antes, o erro da autenticação (security.py) não era apanhado e a
    # resposta era 500; a app repetia na mesma, mas o contrato de 8.4 é 503.
    #
    # A causa fica no log: o mesmo OperationalError cobre a base de dados parada, uma
    # password errada, o disco cheio ou um deadlock, e só a causa os distingue. Usa-se o
    # erro do driver (exc.orig) e só a primeira linha: o texto do SQLAlchemy inclui a
    # consulta e os parâmetros (nomes, descrições).
    causa = exc.orig if exc.orig is not None else exc
    linhas = str(causa).strip().splitlines()
    log.error("bd_indisponivel", extra={"campos": {
        "request_id": getattr(request.state, "request_id", None),
        "erro": type(causa).__name__,
        "detalhe": linhas[0] if linhas else "",
    }})
    return await http_exception_handler(request, indisponivel())


app.add_exception_handler(ErroApi, tratar_erro_api)

app.include_router(reportes.router, prefix="/reportes", tags=["reportes"])
app.include_router(administradores.router, tags=["administradores"])
app.include_router(condominios.router, prefix="/condominios", tags=["condominios"])
app.include_router(feed_ical.router, tags=["calendario"])
app.include_router(fracoes.router, prefix="/fracoes", tags=["fracoes"])
app.include_router(identidades.router, prefix="/identidades", tags=["identidades"])
app.include_router(qr.router, prefix="/qr", tags=["qr"])
app.include_router(reunioes.router, prefix="/reunioes", tags=["reunioes"])
app.include_router(atas.router, prefix="/reunioes", tags=["atas"])
app.include_router(avisos.router, prefix="/avisos", tags=["avisos"])
app.include_router(progresso.router, prefix="/progresso", tags=["progresso"])


@app.get("/health", tags=["infra"])
def health(db: Annotated[Session, Depends(get_db)]):
    try:
        db.execute(text("SELECT 1"))
        return {"status": "ok", "db": "ok"}
    except OperationalError as exc:
        raise HTTPException(
            status_code=503,
            detail="A base de dados está temporariamente indisponível.",
            headers={"Retry-After": "5"},
        ) from exc


@app.get("/metrics", tags=["infra"], include_in_schema=False)
def metrics():
    """Métricas Prometheus (8.7). Só na rede interna: o Caddy responde 404 a /metrics."""
    return Response(generate_latest(), media_type=CONTENT_TYPE_LATEST)
