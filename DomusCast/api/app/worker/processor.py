"""Outbox PostgreSQL para transcrição de atas (US-10, ADR-005)."""

import json
import logging
import os
from datetime import datetime, timedelta, timezone
from pathlib import Path
from time import monotonic
from typing import Callable, Protocol

from sqlalchemy import or_
from sqlalchemy.orm import Session

from .. import models
from ..database import SessionLocal
from ..routers.atas import ERRO_SUBSTITUIDA, JOB_TRANSCRICAO, caminho_audio
from ..schemas import MAX_TEXTO_ATA
from .estado import JOB_DURACAO, JOBS_FALHADOS
from .openai_provider import FalhaProvider, OpenAIProvider


MAX_TENTATIVAS = 5
# Cinco tentativas totais dão quatro intervalos. O quinto valor (16 min) do
# refinamento só seria usado se a equipa aprovasse uma sexta tentativa.
# Em unidades de `WORKER_BACKOFF_UNIDADE_S` (60 = minutos), como no calendário (US-28).
ESPERAS = (1, 2, 4, 8)
FALHAS_DEFINITIVAS = {
    "chave_ia_ausente", "chave_ia_invalida", "pedido_ia_recusado", "credito_ia_esgotado",
    "ferramenta_audio_indisponivel", "audio_invalido", "duracao_audio_invalida", "audio_em_falta",
    # Não se repete sozinho: cada tentativa gasta créditos e o resultado tende a ser
    # parecido. O administrador pode pedir outra tentativa na app.
    "rascunho_demasiado_longo",
}
# Um áudio que não se consegue apagar (ex.: permissões no volume) volta a ser
# tentado só passado este tempo, sem bloquear a limpeza dos outros nem encher o log.
ESPERA_LIMPEZA_S = 600.0
_limpeza_adiada: dict[int, float] = {}
logger = logging.getLogger("domuscast.worker")


class Provider(Protocol):
    def transcrever(self, caminho: Path) -> str: ...
    def gerar_rascunho(self, transcricao: str) -> str: ...


SessionFactory = Callable[[], Session]


def _unidade_backoff_s() -> float:
    """Só para demonstrações: 1 faz as esperas em segundos em vez de minutos."""
    return float(os.getenv("WORKER_BACKOFF_UNIDADE_S") or "60")


def _raiz(media_root: Path | None) -> Path:
    return (media_root or Path(os.getenv("MEDIA_ROOT", "media"))).resolve()


def limpar_audios_aprovados(
    sessoes: SessionFactory = SessionLocal, media_root: Path | None = None,
) -> int:
    """Conclui a limpeza após aprovação, incluindo depois de um crash.

    A US-24 deve guardar o estado `aprovada` e conservar `audio_path` até
    esta limpeza. Assim, uma interrupção entre o commit e o unlink é retomada.
    Um ficheiro que não se consegue apagar fica para mais tarde
    (`ESPERA_LIMPEZA_S`) e não impede a limpeza das outras atas.
    """
    raiz = _raiz(media_root)
    agora = monotonic()
    adiadas = {ata_id for ata_id, quando in _limpeza_adiada.items() if quando > agora}
    removidos = 0
    while True:
        with sessoes() as db:
            consulta = db.query(models.Ata).filter(
                models.Ata.estado == models.EstadoAta.aprovada,
                models.Ata.audio_path.isnot(None),
            )
            if adiadas:
                consulta = consulta.filter(models.Ata.id.notin_(adiadas))
            ata = consulta.order_by(models.Ata.id).with_for_update(skip_locked=True).first()
            if ata is None:
                return removidos
            caminho = caminho_audio(ata.audio_path, raiz)
            if caminho is not None:
                try:
                    caminho.unlink(missing_ok=True)
                except OSError:
                    # Um erro no volume não deve impedir os outros jobs do Worker.
                    _limpeza_adiada[ata.id] = agora + ESPERA_LIMPEZA_S
                    adiadas.add(ata.id)
                    _log("audio_aprovado_pendente", ata_id=ata.id)
                    continue
            ata.audio_path = None
            ata.audio_sha256 = None
            ata.transcricao = None
            ata.rascunho = None
            db.commit()
            _limpeza_adiada.pop(ata.id, None)
            removidos += 1
            _log("audio_aprovado_eliminado", ata_id=ata.id)


def _log(evento: str, job: models.Job | None = None, **campos: object) -> None:
    logger.info(json.dumps({
        "timestamp": datetime.now(timezone.utc).isoformat(),
        "componente": "ia",
        "evento": evento,
        "job_id": job.id if job else None,
        "request_id": job.request_id if job else None,
        **campos,
    }))


def recuperar_jobs(sessoes: SessionFactory = SessionLocal) -> int:
    """Repõe como `pendente` os jobs de transcrição que ficaram `em_curso`.

    Há um só processo de transcrição e cada job corre do princípio ao fim
    dentro do ciclo, por isso, entre jobs, um `em_curso` é sempre de um job
    interrompido: por um crash (ao arrancar) ou por uma falha da base de dados
    que impediu gravar o resultado ou a falha (ver `ciclo`). Ficam com hora, para
    a app não mostrar como "em curso" a tentativa que foi interrompida (US-31).
    """
    agora = datetime.now(timezone.utc)
    with sessoes() as db:
        jobs = db.query(models.Job).filter(
            models.Job.tipo == JOB_TRANSCRICAO,
            models.Job.estado == models.EstadoJob.em_curso,
        ).all()
        for job in jobs:
            job.estado = models.EstadoJob.pendente
            job.proxima_tentativa_em = agora
        db.commit()
        return len(jobs)


def reservar_job(sessoes: SessionFactory = SessionLocal) -> int | None:
    with sessoes() as db:
        agora = datetime.now(timezone.utc)
        job = db.query(models.Job).filter(
            models.Job.tipo == JOB_TRANSCRICAO,
            models.Job.estado == models.EstadoJob.pendente,
            or_(models.Job.proxima_tentativa_em.is_(None), models.Job.proxima_tentativa_em <= agora),
        ).order_by(models.Job.id).with_for_update(skip_locked=True).first()
        if job is None:
            return None
        job.estado = models.EstadoJob.em_curso
        job.tentativas += 1
        db.commit()
        return job.id


def _ata_e_job(db: Session, job_id: int) -> tuple[models.Ata, models.Job]:
    job = db.get(models.Job, job_id)
    if job is None or job.tipo != JOB_TRANSCRICAO:
        raise FalhaProvider("job_invalido")
    try:
        ata_id = int(json.loads(job.payload or "{}")["ata_id"])
    except (ValueError, KeyError, TypeError) as exc:
        raise FalhaProvider("job_invalido") from exc
    ata = db.get(models.Ata, ata_id)
    if ata is None:
        raise FalhaProvider("ata_nao_encontrada")
    return ata, job


def _concluido_sem_alterar(ata: models.Ata) -> bool:
    return ata.estado != models.EstadoAta.a_transcrever or ata.origem != models.OrigemAta.ia


def _descartar(db: Session, job: models.Job) -> None:
    """A ata já não espera pela IA (aprovada, ou manual: US-31): nada se grava nela.

    Um job fechado por uma ata manual fica `falhou` com `substituida_por_ata_manual`. O
    job é relido porque a API pode tê-lo fechado depois de o Worker o ter lido.
    """
    db.refresh(job, with_for_update=True)
    if job.erro != ERRO_SUBSTITUIDA:
        job.estado = models.EstadoJob.concluido
    db.commit()
    _log("resultado_descartado", job)


def _gravar_transcricao(job_id: int, texto: str, sessoes: SessionFactory) -> bool:
    with sessoes() as db:
        ata, job = _ata_e_job(db, job_id)
        # Recarregar depois de adquirir o lock: a aprovação pode ter sido
        # gravada por outra transação depois da primeira leitura da ata.
        db.refresh(ata, with_for_update=True)
        if _concluido_sem_alterar(ata):
            _descartar(db, job)
            return False
        ata.transcricao = texto
        db.commit()
        return True


def _gravar_rascunho(job_id: int, texto: str, sessoes: SessionFactory) -> None:
    with sessoes() as db:
        ata, job = _ata_e_job(db, job_id)
        db.refresh(ata, with_for_update=True)
        if _concluido_sem_alterar(ata):
            _descartar(db, job)
            return
        ata.rascunho = texto
        ata.estado = models.EstadoAta.pendente_revisao
        job.estado = models.EstadoJob.concluido
        job.erro = None
        db.commit()
        _log("transcricao_concluida", job)


def _registar_falha(job_id: int, codigo: str, sessoes: SessionFactory) -> None:
    with sessoes() as db:
        job = db.get(models.Job, job_id)
        if job is None:
            return
        try:
            ata, _ = _ata_e_job(db, job_id)
        except FalhaProvider:
            # Um payload inválido não deve derrubar o processo nem bloquear a fila.
            job.estado = models.EstadoJob.falhou
            job.erro = codigo
            db.commit()
            JOBS_FALHADOS.labels(JOB_TRANSCRICAO).inc()
            _log("transcricao_falhou", job, codigo=codigo, tentativas=job.tentativas)
            return
        db.refresh(ata, with_for_update=True)
        if _concluido_sem_alterar(ata):
            _descartar(db, job)
            return
        falhou = False
        proxima_em_s = None
        if codigo in FALHAS_DEFINITIVAS or job.tentativas >= MAX_TENTATIVAS:
            job.estado = models.EstadoJob.falhou
            ata.estado = models.EstadoAta.falhou_transcricao
            job.proxima_tentativa_em = None
            falhou = True
        else:
            job.estado = models.EstadoJob.pendente
            proxima_em_s = ESPERAS[job.tentativas - 1] * _unidade_backoff_s()
            job.proxima_tentativa_em = datetime.now(timezone.utc) + timedelta(seconds=proxima_em_s)
        job.erro = codigo  # nunca guardar a resposta da IA, áudio ou transcrição
        db.commit()
        if falhou:
            JOBS_FALHADOS.labels(JOB_TRANSCRICAO).inc()
        # US-31: uma falha intermédia não é o mesmo que a transcrição ter falhado de vez.
        _log("transcricao_falhou" if falhou else "tentativa_falhou", job, ata_id=ata.id,
             codigo=codigo, tentativas=job.tentativas, proxima_em_s=proxima_em_s)


def processar_job(
    job_id: int,
    provider: Provider | None = None,
    sessoes: SessionFactory = SessionLocal,
    media_root: Path | None = None,
) -> None:
    provider_proprio = provider is None
    if provider is None:
        provider = OpenAIProvider()
    raiz = _raiz(media_root)
    inicio = monotonic()
    try:
        with sessoes() as db:
            ata, job = _ata_e_job(db, job_id)
            if _concluido_sem_alterar(ata):
                _descartar(db, job)
                return
            caminho = caminho_audio(ata.audio_path, raiz)
            if caminho is None or not caminho.is_file():
                raise FalhaProvider("audio_em_falta")
            transcricao = ata.transcricao

        if not transcricao:
            transcricao = provider.transcrever(caminho)
            if not transcricao.strip():
                raise FalhaProvider("transcricao_vazia")
            if not _gravar_transcricao(job_id, transcricao, sessoes):
                return
        rascunho = provider.gerar_rascunho(transcricao)
        if not rascunho.strip():
            raise FalhaProvider("rascunho_vazio")
        # O mesmo limite que a API aceita (US-24): acima dele, o administrador não o
        # conseguiria guardar nem aprovar. Não se corta, para não perder parte da ata.
        if len(rascunho) > MAX_TEXTO_ATA:
            raise FalhaProvider("rascunho_demasiado_longo")
        _gravar_rascunho(job_id, rascunho, sessoes)
    except FalhaProvider as exc:
        _registar_falha(job_id, str(exc), sessoes)
    except Exception:
        logger.exception("falha_interna_no_job_sem_conteudo_pessoal")
        _registar_falha(job_id, "falha_interna", sessoes)
    finally:
        if provider_proprio:
            provider.close()
        duracao = monotonic() - inicio
        JOB_DURACAO.labels(JOB_TRANSCRICAO).observe(duracao)
        _log("job_duracao", job_id=job_id, duracao_segundos=round(duracao, 3))


def ciclo(provider: Provider, recuperar: bool, sessoes: SessionFactory = SessionLocal) -> bool:
    """Uma volta do Worker; devolve True se processou um job.

    Com `recuperar`, repõe primeiro os jobs `em_curso`: o `main` pede-o ao
    arrancar e depois de uma falha da base de dados, que pode ter impedido o
    job de gravar o resultado ou a falha. Sem isto, o job ficava `em_curso`
    (o `reservar_job` só pega em `pendente`) e a app à espera até reiniciar o Worker.
    """
    if recuperar:
        recuperados = recuperar_jobs(sessoes)
        _log("jobs_recuperados", jobs_recuperados=recuperados)
    limpar_audios_aprovados(sessoes)
    job_id = reservar_job(sessoes)
    if job_id is None:
        return False
    processar_job(job_id, provider=provider, sessoes=sessoes)
    return True
