"""Limite do tamanho do corpo de cada pedido, verificado antes de a API o ler.

O FastAPI lê o multipart inteiro para um ficheiro temporário antes de correr a
autenticação e o endpoint. Sem este limite, qualquer cliente, mesmo sem
credencial, podia enviar um corpo de vários GB para o disco do container antes
de receber o 413 do endpoint (US-10). O Caddy tem os mesmos limites em produção;
este cobre o compose de desenvolvimento e qualquer pedido que chegue à API.

- Com `Content-Length` acima do limite: 413 logo, sem ler o corpo.
- Sem `Content-Length` (chunked) ou com um valor falso: o corpo é contado à
  medida que chega e a leitura pára com 413 quando passa o limite.
"""

import re

from starlette.exceptions import HTTPException
from starlette.responses import JSONResponse
from starlette.types import ASGIApp, Message, Receive, Scope, Send

# A foto de um reporte tem no máximo 5 MB (US-02); o resto são pedidos JSON pequenos.
LIMITE_PADRAO = 10 * 1024 * 1024
# O áudio de uma ata tem no máximo 200 MB (US-10); o multipart acrescenta cabeçalhos.
LIMITE_AUDIO = 201_000_000
_ROTA_AUDIO = re.compile(r"/reunioes/[0-9]+/ata/audio")
MENSAGEM = "O pedido é demasiado grande."


def limite_do_pedido(metodo: str, caminho: str) -> int:
    if metodo == "POST" and _ROTA_AUDIO.fullmatch(caminho):
        return LIMITE_AUDIO
    return LIMITE_PADRAO


def _content_length(scope: Scope) -> int | None:
    for nome, valor in scope.get("headers", []):
        if nome == b"content-length":
            try:
                return int(valor)
            except ValueError:
                return None
    return None


class LimiteCorpo:
    def __init__(self, app: ASGIApp):
        self.app = app

    async def __call__(self, scope: Scope, receive: Receive, send: Send) -> None:
        if scope["type"] != "http":
            await self.app(scope, receive, send)
            return
        limite = limite_do_pedido(scope["method"], scope["path"])
        tamanho = _content_length(scope)
        if tamanho is not None and tamanho > limite:
            # Mesmo formato dos outros erros (8.4); o request_id vem do middleware do T-07.
            request_id = scope.get("state", {}).get("request_id")
            resposta = JSONResponse(
                status_code=413,
                content={"codigo": "pedido_demasiado_grande", "mensagem": MENSAGEM, "request_id": request_id},
                headers={"Connection": "close"},
            )
            await resposta(scope, receive, send)
            return

        recebido = 0

        async def receive_limitado() -> Message:
            nonlocal recebido
            mensagem = await receive()
            if mensagem["type"] == "http.request":
                recebido += len(mensagem.get("body", b""))
                if recebido > limite:
                    # O FastAPI volta a lançar o HTTPException da leitura do corpo, por isso
                    # chega ao handler comum e a resposta é o 413 no formato de 8.4.
                    raise HTTPException(status_code=413, detail=MENSAGEM)
            return mensagem

        await self.app(scope, receive_limitado, send)
