"""Métricas e servidor de `/health` e `/metrics` comuns aos dois Workers (8.5, 8.7).

O Worker do calendário (US-28) e o da transcrição (US-10) correm em processos
separados, mas usam as mesmas métricas, com o tipo de job na etiqueta `tipo`, e o
mesmo servidor HTTP interno (o healthcheck do Docker e o Prometheus na rede interna).
"""

import json
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from threading import Thread
from typing import Callable

from prometheus_client import CONTENT_TYPE_LATEST, Counter, Gauge, Histogram, generate_latest
from sqlalchemy.exc import SQLAlchemyError
from sqlalchemy.orm import Session

from ..database import SessionLocal

# `jobs_pendentes` e `job_pendente_mais_antigo_segundos` leem-se da base de dados em
# cada leitura de /health ou /metrics; os contadores são do processo e recomeçam a
# zero quando o Worker reinicia.
JOBS_PENDENTES = Gauge("jobs_pendentes", "Jobs à espera de serem processados.", ["tipo"])
JOB_PENDENTE_MAIS_ANTIGO = Gauge(
    "job_pendente_mais_antigo_segundos", "Idade do job pendente mais antigo.", ["tipo"]
)
JOBS_FALHADOS = Counter("jobs_falhados", "Jobs que esgotaram as tentativas.", ["tipo"])
JOB_DURACAO = Histogram(
    "job_duracao_segundos", "Duração de cada tentativa de um job.", ["tipo"],
    # Do calendário (segundos) à transcrição de uma assembleia de 3 horas (minutos).
    buckets=(0.05, 0.1, 0.25, 0.5, 1.0, 2.5, 5.0, 10.0, 30.0, 60.0, 300.0, 900.0, 1800.0, 3600.0),
)
FALHAS_INTEGRACAO = Counter(
    "integracao_falhas",
    "Falhas ao chamar um serviço externo, por provider e motivo (8.6).",
    ["provider", "motivo"],
)

Saude = Callable[[Session], dict]


def iniciar_series(tipo: str, provider: str | None = None, motivos: tuple[str, ...] = ()) -> None:
    """Cria a zero, no arranque do Worker, as séries do tipo de job (T-05).

    O `increase()` e o `rate()` do Prometheus medem quanto um contador subiu: uma série
    que só nasce na primeira falha, já com 1, nunca subiu, e essa falha não chegava ao
    dashboard. Os Workers reiniciam em cada arranque da VM, por isso a primeira falha
    depois de um reinício (com pouco tráfego, muitas vezes a única) perdia-se. A API
    faz o mesmo para os SLIs de POST /reportes (`app/observabilidade.py`).
    """
    JOBS_FALHADOS.labels(tipo)
    JOB_DURACAO.labels(tipo)
    for motivo in motivos:
        FALHAS_INTEGRACAO.labels(provider, motivo)


def _resposta(saude: Saude, caminho: str) -> tuple[int, str, bytes]:
    try:
        with SessionLocal() as db:
            corpo = saude(db)
    except SQLAlchemyError:
        return 503, "application/json", json.dumps({"status": "erro", "db": "indisponivel"}).encode()
    if caminho == "/metrics":
        return 200, CONTENT_TYPE_LATEST, generate_latest()
    return 200, "application/json", json.dumps(corpo).encode()


def servir(porta: int, saude: Saude) -> ThreadingHTTPServer:  # pragma: no cover (servidor do container)
    """Arranca numa thread o servidor de `/health` (JSON de `saude`) e `/metrics`.

    `saude` verifica a base de dados e atualiza os gauges antes de cada resposta.
    """

    class _Handler(BaseHTTPRequestHandler):
        def do_GET(self):  # noqa: N802 (nome do método do http.server)
            if self.path not in ("/health", "/metrics"):
                self.send_error(404)
                return
            codigo, tipo, dados = _resposta(saude, self.path)
            self.send_response(codigo)
            self.send_header("Content-Type", tipo)
            self.send_header("Content-Length", str(len(dados)))
            self.end_headers()
            self.wfile.write(dados)

        def log_message(self, formato, *args):
            # O healthcheck corre de 10 em 10 s e o Prometheus lê /metrics; não enchem o log.
            return

    # Só o healthcheck do Docker e o Prometheus (rede interna) lhe chegam: não publica portas.
    servidor = ThreadingHTTPServer(("0.0.0.0", porta), _Handler)  # noqa: S104
    Thread(target=servidor.serve_forever, daemon=True).start()
    return servidor
