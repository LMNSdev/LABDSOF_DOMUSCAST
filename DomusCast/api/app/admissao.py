"""Limite de pedidos dentro da API ao mesmo tempo (#196).

Cada pedido usa no máximo uma ligação da pool do SQLAlchemy e segura-a desde a
autenticação até ao fim. Pelo meio, espera por um thread para cada passo síncrono: a
autenticação e o endpoint correm em threads diferentes, e o `POST /reportes` passa por
vários. Sem limite, um pico acima da capacidade enche os 40 threads com pedidos à espera
de uma ligação, enquanto os pedidos que têm as ligações esperam por um thread. A API
bloqueia e não recupera sozinha (T-04, `docs/sprintC/carga.md`).

Com este limite, só entram na API tantos pedidos quantas as ligações da pool, que são
menos do que os threads. Nenhum pedido espera por uma ligação e há sempre um thread
livre. Os outros pedidos esperam pela vez no event loop, sem thread nem ligação, até
`ESPERA_MAX_S`. Depois recebem 503 com `Retry-After`, que a app trata como uma falha
temporária e repete mais tarde (a fila de envios da US-02 usa a mesma chave de
idempotência).

O limite é uma dependência de toda a app, e não um middleware, para o 503 sair no
formato de 8.4 e contar nas métricas com a rota certa (o SLI de `POST /reportes`). O
`/metrics` fica de fora: não usa a base de dados, e o Prometheus tem de o ler mesmo com
a API cheia.
"""

import asyncio

from fastapi import HTTPException, Request

from .database import POOL_MAX_LIGACOES

# O anyio, que corre o código síncrono do FastAPI, tem 40 threads por omissão. As vagas
# têm de ser menos do que isso e não mais do que as ligações da pool.
VAGAS = POOL_MAX_LIGACOES
ESPERA_MAX_S = 2.0
SEM_LIMITE = {"/metrics"}
MENSAGEM = "O serviço está sobrecarregado. Tenta outra vez dentro de alguns segundos."

_vagas = asyncio.Semaphore(VAGAS)


async def vaga_na_api(request: Request):
    """Uma vaga durante todo o pedido; 503 se não houver nenhuma livre em `ESPERA_MAX_S`."""
    if request.scope["path"] in SEM_LIMITE:
        yield
        return
    try:
        async with asyncio.timeout(ESPERA_MAX_S):
            await _vagas.acquire()
    except TimeoutError:
        raise HTTPException(
            status_code=503, detail=MENSAGEM, headers={"Retry-After": "5"}
        ) from None
    try:
        yield
    finally:
        _vagas.release()
