"""Worker do job `publicar_calendario` (US-28): publica a reunião no serviço de
calendário externo e atualiza `reuniao.estado_sync`.

- Sucesso: `sincronizada`, com `calendario_externo_id`.
- Falha (indisponível, atrasado, incompleto, inválido, 400 ou 429): nova tentativa com
  backoff; com `429`, espera pelo menos o `Retry-After`. Cada falha conta como tentativa.
- Ao fim de 5 tentativas falhadas, o job fica `falhou` e a reunião continua no feed iCal
  (US-29): `alternativo` se o serviço está em baixo ou atrasado, `degradado` se respondeu
  mas não a publicou (incompleto, inválido, 400 ou 422).
- Reunião `alternativo` ou `degradado` ainda por acontecer (US-31): o mesmo job volta à
  fila de hora a hora, com uma só tentativa de cada vez, até a publicação resultar. Só
  um pedido recusado (400 ou 422) não volta a ser tentado.

Corre num processo próprio, para uma transcrição longa (US-10) não atrasar a publicação:
`python -m app.worker.calendario` (serviço `worker-calendario` no docker-compose.yml).
`GET /health` na porta `WORKER_HEALTH_PORT` (8082) verifica a base de dados e
`GET /metrics`, na mesma porta, dá as métricas Prometheus (8.7, T-07); o servidor e
as métricas são os mesmos do Worker da transcrição (`estado.py`).
"""

import json
import logging
import os
import time
import traceback
from datetime import datetime, timedelta, timezone

from prometheus_client import generate_latest
from sqlalchemy import String, and_, cast, literal, or_, select, text, update
from sqlalchemy.exc import SQLAlchemyError
from sqlalchemy.orm import Session

from .. import models
from ..database import SessionLocal
from ..routers.reunioes import JOB_PUBLICAR
from .calendario_provider import (
    MOTIVOS,
    CalendarProvider,
    FalhaCalendario,
    ServicoCalendarioProvider,
)
from .estado import (
    FALHAS_INTEGRACAO,
    JOB_DURACAO,
    JOBS_FALHADOS,
    JOBS_PENDENTES,
    iniciar_series,
    servir,
)

MAX_TENTATIVAS = 5
# Espera depois da 1.ª, 2.ª, 3.ª e 4.ª falha (8.5); a 5.ª falha termina o job.
ESPERAS = (1, 2, 4, 8)
# US-31: espera entre tentativas de uma reunião `alternativo`, na mesma unidade (1 hora).
ESPERA_ALTERNATIVO = 60
INTERVALO_S = 2.0
# Categorias de falha em que é o serviço que está em baixo; nas outras, respondeu.
SERVICO_EM_BAIXO = frozenset({"indisponivel", "atrasado"})
# O serviço percebeu o pedido e não o aceita: repetir o mesmo pedido não resolve.
RECUSADO = "recusado"

log = logging.getLogger("domuscast.worker.calendario")


def _registar(nivel: int, evento: str, **campos) -> None:
    log.log(
        nivel,
        json.dumps(
            {
                "timestamp": datetime.now(timezone.utc).isoformat(),
                "componente": "calendario",
                "evento": evento,
                **campos,
            },
            ensure_ascii=False,
        ),
    )


def repor_jobs_interrompidos(db: Session) -> int:
    """Jobs de publicação `em_curso` de um Worker que caiu voltam a `pendente`.

    Só os deste tipo: os de transcrição (US-10) são de outro processo e podem estar a
    correr nesse momento.
    """
    resultado = db.execute(
        update(models.Job)
        .where(
            models.Job.tipo == JOB_PUBLICAR,
            models.Job.estado == models.EstadoJob.em_curso,
        )
        .values(estado=models.EstadoJob.pendente)
    )
    db.commit()
    return resultado.rowcount


def _chaves_por_publicar(agora: datetime, *estados: models.EstadoSyncReuniao):
    """Subconsulta com as chaves dos jobs das reuniões futuras nestes estados."""
    return select(literal(f"{JOB_PUBLICAR}:") + cast(models.Reuniao.id, String)).where(
        models.Reuniao.estado_sync.in_(estados),
        models.Reuniao.data_hora > agora,
    )


def antecipar_alternativas(db: Session, agora: datetime) -> int:
    """US-31: uma publicação resultou, por isso as outras reuniões não esperam pela sua hora.

    Um `429` mantém a hora, para respeitar o `Retry-After`; um pedido recusado não tem
    hora e fica como está. Não faz commit.
    """
    resultado = db.execute(
        update(models.Job)
        .where(
            models.Job.chave_idempotencia.in_(
                _chaves_por_publicar(
                    agora, models.EstadoSyncReuniao.alternativo, models.EstadoSyncReuniao.degradado
                )
            ),
            models.Job.estado == models.EstadoJob.falhou,
            models.Job.proxima_tentativa_em > agora,
            models.Job.erro.not_like("atrasado: 429%"),
        )
        .values(proxima_tentativa_em=agora)
        .execution_options(synchronize_session=False)
    )
    return resultado.rowcount


def repor_alternativas(db: Session, agora: datetime) -> int:
    """US-31: volta a pôr na fila as reuniões futuras por publicar cuja hora chegou.

    Reutiliza o job da reunião (a mesma chave de idempotência). `tentativas` não volta a
    zero, por isso `processar_job` faz uma só tentativa e agenda a da hora seguinte. A
    hora fica no job e não em memória: reiniciar o Worker não antecipa as tentativas. Um
    job falhado antes da US-31 não tem hora e é tentado logo; numa reunião `degradado`,
    não ter hora quer dizer que o pedido foi recusado.

    Corre em cada volta do Worker: é um só UPDATE, com commit só se houver o que repor.
    """
    resultado = db.execute(
        update(models.Job)
        .where(
            models.Job.chave_idempotencia.in_(
                _chaves_por_publicar(
                    agora, models.EstadoSyncReuniao.alternativo, models.EstadoSyncReuniao.degradado
                )
            ),
            models.Job.estado == models.EstadoJob.falhou,
            or_(
                models.Job.proxima_tentativa_em <= agora,
                and_(
                    models.Job.proxima_tentativa_em.is_(None),
                    models.Job.chave_idempotencia.in_(
                        _chaves_por_publicar(agora, models.EstadoSyncReuniao.alternativo)
                    ),
                ),
            ),
        )
        .values(estado=models.EstadoJob.pendente, proxima_tentativa_em=None)
        .execution_options(synchronize_session=False)
    )
    if resultado.rowcount:
        db.commit()
    return resultado.rowcount


def reservar_job(db: Session, agora: datetime) -> models.Job | None:
    consulta = (
        select(models.Job)
        .where(
            models.Job.tipo == JOB_PUBLICAR,
            models.Job.estado == models.EstadoJob.pendente,
            or_(
                models.Job.proxima_tentativa_em.is_(None),
                models.Job.proxima_tentativa_em <= agora,
            ),
        )
        .order_by(models.Job.id)
        .limit(1)
        .with_for_update(skip_locked=True)
    )
    job = db.scalars(consulta).first()
    if job is not None:
        job.estado = models.EstadoJob.em_curso
        db.commit()
    return job


def processar_job(
    db: Session,
    job: models.Job,
    provider: CalendarProvider,
    agora: datetime,
    unidade_backoff_s: float = 60.0,
) -> None:
    try:
        reuniao_id = int(json.loads(job.payload)["reuniao_id"])
    except (TypeError, ValueError, KeyError):
        # Um job mal formado falha sozinho e não para o Worker.
        job.estado = models.EstadoJob.falhou
        job.erro = "payload inválido"
        db.commit()
        _registar(logging.ERROR, "payload_invalido", job_id=job.id)
        return
    reuniao = db.get(models.Reuniao, reuniao_id)
    if reuniao is None:
        job.estado = models.EstadoJob.falhou
        job.erro = "reunião não existe"
        db.commit()
        return
    if reuniao.estado_sync == models.EstadoSyncReuniao.sincronizada:
        job.estado = models.EstadoJob.concluido
        db.commit()
        return

    estado_anterior = reuniao.estado_sync
    job.tentativas += 1
    inicio = time.perf_counter()
    try:
        evento_id = provider.publicar(reuniao)
    except FalhaCalendario as falha:
        JOB_DURACAO.labels(JOB_PUBLICAR).observe(time.perf_counter() - inicio)
        # Só a categoria ("indisponivel: 503" -> "indisponivel"), para as etiquetas não
        # crescerem sem limite.
        categoria = falha.motivo.split(":", 1)[0]
        FALHAS_INTEGRACAO.labels("calendario", categoria).inc()
        job.erro = falha.motivo
        if job.tentativas >= MAX_TENTATIVAS:
            job.estado = models.EstadoJob.falhou
            reuniao.estado_sync = (
                models.EstadoSyncReuniao.alternativo if categoria in SERVICO_EM_BAIXO
                else models.EstadoSyncReuniao.degradado
            )
            if categoria == RECUSADO:
                espera = None
                job.proxima_tentativa_em = None
            else:
                espera = max(ESPERA_ALTERNATIVO * unidade_backoff_s, falha.retry_after_s or 0.0)
                job.proxima_tentativa_em = agora + timedelta(seconds=espera)
            if estado_anterior == models.EstadoSyncReuniao.pendente:
                JOBS_FALHADOS.labels(JOB_PUBLICAR).inc()
            if reuniao.estado_sync == estado_anterior:
                # US-31: já estava por publicar; é só mais uma tentativa falhada.
                nivel, evento = logging.WARNING, "tentativa_falhou"
            else:
                nivel, evento = logging.ERROR, "publicacao_falhou"
            _registar(
                nivel, evento, reuniao_id=reuniao.id, job_id=job.id,
                tentativa=job.tentativas, motivo=falha.motivo,
                estado_sync=reuniao.estado_sync.value, proxima_em_s=espera,
            )
        else:
            espera = ESPERAS[job.tentativas - 1] * unidade_backoff_s
            espera = max(espera, falha.retry_after_s or 0.0)
            job.estado = models.EstadoJob.pendente
            job.proxima_tentativa_em = agora + timedelta(seconds=espera)
            _registar(
                logging.WARNING, "tentativa_falhou", reuniao_id=reuniao.id, job_id=job.id,
                tentativa=job.tentativas, motivo=falha.motivo, proxima_em_s=espera,
            )
    else:
        JOB_DURACAO.labels(JOB_PUBLICAR).observe(time.perf_counter() - inicio)
        reuniao.calendario_externo_id = evento_id
        reuniao.estado_sync = models.EstadoSyncReuniao.sincronizada
        job.estado = models.EstadoJob.concluido
        job.erro = None
        job.proxima_tentativa_em = None
        _registar(
            logging.INFO, "publicada", reuniao_id=reuniao.id, job_id=job.id,
            tentativa=job.tentativas, evento_id=evento_id,
            estado_anterior=estado_anterior.value,
        )
        antecipadas = antecipar_alternativas(db, agora)
        if antecipadas:
            _registar(logging.INFO, "alternativas_antecipadas", reunioes=antecipadas)
    db.commit()


def executar_um(
    db: Session, provider: CalendarProvider, unidade_backoff_s: float = 60.0
) -> bool:
    """Processa um job, se houver algum pronto. Devolve se processou."""
    agora = datetime.now(timezone.utc)
    repor_alternativas(db, agora)
    job = reservar_job(db, agora)
    if job is None:
        return False
    processar_job(db, job, provider, agora, unidade_backoff_s)
    return True


def estado_saude(db: Session) -> dict:
    """Corpo de `GET /health`: a base de dados responde e quantos jobs esperam."""
    db.execute(text("SELECT 1"))
    pendentes = (
        db.query(models.Job)
        .filter_by(tipo=JOB_PUBLICAR, estado=models.EstadoJob.pendente)
        .count()
    )
    JOBS_PENDENTES.labels(JOB_PUBLICAR).set(pendentes)
    return {"status": "ok", "db": "ok", "jobs_pendentes": pendentes}


def metricas(db: Session) -> bytes:
    """Corpo de `GET /metrics`: atualiza `jobs_pendentes` e devolve o texto Prometheus."""
    estado_saude(db)
    return generate_latest()


def main() -> None:  # pragma: no cover (ciclo do container)
    logging.basicConfig(level=logging.INFO, format="%(message)s")
    logging.getLogger("httpx").setLevel(logging.WARNING)
    iniciar_series(JOB_PUBLICAR, "calendario", MOTIVOS)
    servir(int(os.getenv("WORKER_HEALTH_PORT", "8082")), estado_saude)
    provider = ServicoCalendarioProvider(os.environ["CALENDARIO_URL"])
    # Só para demonstrações: 1 faz as esperas de 1, 2, 4 e 8 segundos em vez de minutos.
    unidade = float(os.getenv("WORKER_BACKOFF_UNIDADE_S", "60"))
    reposto = False
    while True:
        try:
            with SessionLocal() as db:
                if not reposto:
                    repor_jobs_interrompidos(db)
                    reposto = True
                trabalhou = executar_um(db, provider, unidade)
        except SQLAlchemyError as exc:
            # Base de dados em baixo ou migrações ainda por correr: os jobs esperam.
            _registar(logging.WARNING, "bd_indisponivel", erro=type(exc).__name__)
            trabalhou = False
        except Exception as exc:
            # Um erro inesperado num job não pode parar a publicação dos outros.
            _registar(logging.ERROR, "erro_inesperado", erro=type(exc).__name__,
                      detalhe=traceback.format_exc())
            trabalhou = False
        if not trabalhou:
            time.sleep(INTERVALO_S)


if __name__ == "__main__":  # pragma: no cover
    main()
