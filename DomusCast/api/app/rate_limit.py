"""Limite de pedidos, em memória (suficiente para uma instância da API).

Por IP na criação de condomínios (US-01, TM-09); por QR code na criação de
identidades (US-15); por IP nos tokens inválidos do feed iCal (US-29). Um
reinício da API limpa os contadores; com várias instâncias seria preciso
guardá-los num sítio partilhado.

O feed iCal é público, por isso cada IP diferente cria uma chave. Para a memória
não crescer sem limite, as chaves sem pedidos dentro da sua janela são apagadas
de minuto a minuto.
"""

import time
from collections import defaultdict, deque
from threading import Lock

from fastapi import HTTPException, Request

_pedidos: dict[str, deque[float]] = defaultdict(deque)
# Janela de cada chave, para a limpeza saber quando uma chave já não conta.
_janelas: dict[str, int] = {}
_ultima_limpeza = 0.0
_lock = Lock()
INTERVALO_LIMPEZA_S = 60


def reset() -> None:
    global _ultima_limpeza
    with _lock:
        _pedidos.clear()
        _janelas.clear()
        _ultima_limpeza = 0.0


def _limpar(agora: float) -> None:
    """Apaga as chaves cujo último pedido já saiu da janela (chamado com o lock)."""
    global _ultima_limpeza
    if agora - _ultima_limpeza < INTERVALO_LIMPEZA_S:
        return
    _ultima_limpeza = agora
    expiradas = [c for c, fila in _pedidos.items() if not fila or agora - fila[-1] > _janelas.get(c, 0)]
    for chave in expiradas:
        del _pedidos[chave]
        _janelas.pop(chave, None)


def verificar(
    request: Request, chave: str, maximo: int, janela_s: int, por_ip: bool = True, contar: bool = True
) -> None:
    """Levanta 429 se já houve `maximo` pedidos nos últimos `janela_s` segundos.

    Com `por_ip`, a contagem é separada por IP; sem ele, a `chave` conta para todos.
    Sem `contar`, só verifica: o pedido não conta para o limite (US-19, para recusar
    um IP já bloqueado antes de saber se o pedido falha).
    """
    if por_ip:
        ip = request.client.host if request.client else "desconhecido"
        chave = f"{chave}:{ip}"
    agora = time.monotonic()
    with _lock:
        _limpar(agora)
        _janelas[chave] = janela_s
        fila = _pedidos[chave]
        while fila and agora - fila[0] > janela_s:
            fila.popleft()
        if len(fila) >= maximo:
            raise HTTPException(status_code=429, detail="Demasiados pedidos. Tente mais tarde.")
        if contar:
            fila.append(agora)
