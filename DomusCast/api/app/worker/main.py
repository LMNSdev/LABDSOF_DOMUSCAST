"""Entrypoint do Worker da transcrição (US-10): `python -m app.worker.main`.

`GET /health` na porta `WORKER_HEALTH_PORT` (8081) verifica a base de dados e
`GET /metrics`, na mesma porta, dá as métricas Prometheus (8.7), com o mesmo
servidor e as mesmas métricas do Worker do calendário (`estado.py`).
"""

import json
import logging
import os
from datetime import datetime, timezone
from time import sleep

from prometheus_client import generate_latest
from sqlalchemy import func, text
from sqlalchemy.exc import SQLAlchemyError
from sqlalchemy.orm import Session

from .. import models
from ..routers.atas import JOB_TRANSCRICAO
from .estado import JOB_PENDENTE_MAIS_ANTIGO, JOBS_PENDENTES, iniciar_series, servir
from .openai_provider import OpenAIProvider
from .processor import ciclo


logger = logging.getLogger("domuscast.worker")


def estado_saude(db: Session) -> dict:
    """Corpo de `GET /health`: a base de dados responde, jobs pendentes e o mais antigo."""
    db.execute(text("SELECT 1"))
    pendentes = db.query(models.Job).filter_by(
        tipo=JOB_TRANSCRICAO, estado=models.EstadoJob.pendente,
    ).count()
    mais_antigo = db.query(func.min(models.Job.criado_em)).filter(
        models.Job.tipo == JOB_TRANSCRICAO,
        models.Job.estado == models.EstadoJob.pendente,
    ).scalar()
    idade = 0
    if mais_antigo is not None:
        if mais_antigo.tzinfo is None:
            mais_antigo = mais_antigo.replace(tzinfo=timezone.utc)
        idade = max(0, int((datetime.now(timezone.utc) - mais_antigo).total_seconds()))
    JOBS_PENDENTES.labels(JOB_TRANSCRICAO).set(pendentes)
    JOB_PENDENTE_MAIS_ANTIGO.labels(JOB_TRANSCRICAO).set(idade)
    return {"status": "ok", "db": "ok", "jobs_pendentes": pendentes, "job_pendente_mais_antigo_s": idade}


def metricas(db: Session) -> bytes:
    """Corpo de `GET /metrics`: atualiza os gauges e devolve o texto Prometheus."""
    estado_saude(db)
    return generate_latest()


def main() -> None:  # pragma: no cover (ciclo do container)
    logging.basicConfig(level=logging.INFO, format="%(message)s")
    logging.getLogger("httpx").setLevel(logging.WARNING)
    # Sem provider: a transcrição ainda não conta as falhas da OpenAI em
    # integracao_falhas_total (ver docs/sprintC/dashboard.md).
    iniciar_series(JOB_TRANSCRICAO)
    servir(int(os.getenv("WORKER_HEALTH_PORT", "8081")), estado_saude)
    provider = OpenAIProvider()
    # Ao arrancar e depois de cada falha da base de dados, repõe os jobs `em_curso`.
    recuperar = True
    try:
        while True:
            try:
                processou = ciclo(provider, recuperar)
                recuperar = False
            except SQLAlchemyError:
                logger.warning(json.dumps({
                    "timestamp": datetime.now(timezone.utc).isoformat(),
                    "componente": "worker", "evento": "bd_indisponivel",
                }))
                recuperar = True
                sleep(5)
                continue
            if not processou:
                sleep(2)
    finally:
        provider.close()


if __name__ == "__main__":  # pragma: no cover
    main()
