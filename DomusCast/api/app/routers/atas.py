"""Ata da reunião.

US-10: áudio, transcrição e rascunho, privados aos administradores.
US-24: o administrador edita o rascunho (`PUT /reunioes/{id}/ata`) e aprova-o
(`POST /reunioes/{id}/ata/aprovar`); o residente só lê a ata aprovada.
US-25: sem ata, ou com a transcrição falhada, o mesmo `PUT` cria ou converte a ata
em manual (`origem=manual`), que segue a mesma aprovação.
US-31: depois de uma tentativa falhada da IA, o `PUT` também aceita a ata manual e
fecha o job da transcrição, sem esperar pelas tentativas que faltam.

Só uma ata `pendente_revisao` pode ser editada ou aprovada. As escritas da US-24
são UPDATEs condicionais ao estado: dois pedidos em simultâneo (ex.: guardar e
aprovar) nunca deixam a ata num estado misto, e o Worker não escreve numa ata que
já não está `a_transcrever` (ver `worker/processor.py`). São também condicionais
ao rascunho que o administrador reviu: com dois administradores (US-19), nenhum
publica nem apaga um texto do outro que não viu (`409 ata_alterada`).
"""

import hashlib
import json
import logging
import os
from datetime import datetime, timezone
from pathlib import Path
from typing import Annotated
from uuid import uuid4

from fastapi import APIRouter, Depends, File, HTTPException, Request, Response, UploadFile
from fastapi.responses import FileResponse
from sqlalchemy import case, cast, func
from sqlalchemy.exc import IntegrityError, OperationalError
from sqlalchemy.orm import Session

from .. import models, schemas
from ..database import get_db
from ..erros import ErroApi
from ..security import admin_do_pedido, condominio_de, utilizador_atual

router = APIRouter()
MEDIA_ROOT = Path(os.getenv("MEDIA_ROOT", "media"))
MAX_AUDIO_BYTES = 200_000_000
EXTENSOES = {".mp3", ".m4a", ".wav"}
BLOCO = 1024 * 1024
JOB_TRANSCRICAO = "transcrever"
# `job.erro` de uma transcrição que o administrador trocou por uma ata manual (US-31).
ERRO_SUBSTITUIDA = "substituida_por_ata_manual"
logger = logging.getLogger("domuscast.atas")


def chave_job(ata_id: int) -> str:
    """Chave de idempotência do job de transcrição de uma ata (8.5)."""
    return f"{JOB_TRANSCRICAO}:{ata_id}"


def caminho_audio(audio_path: str | None, raiz: Path) -> Path | None:
    """Caminho do áudio dentro de `raiz` (já resolvida), ou None se faltar ou sair dela.

    Usado pela API e pelo Worker, para a verificação do caminho estar num só sítio.
    Não verifica se o ficheiro existe: quem chama decide o que fazer nesse caso.
    """
    if not audio_path:
        return None
    caminho = (raiz / audio_path).resolve()
    return caminho if caminho.is_relative_to(raiz) else None


def _no_futuro(data_hora: datetime) -> bool:
    # O SQLite dos testes devolve datas sem fuso; a API guarda-as sempre em UTC.
    if data_hora.tzinfo is None:
        data_hora = data_hora.replace(tzinfo=timezone.utc)
    return data_hora > datetime.now(timezone.utc)


def _indisponivel() -> HTTPException:
    return HTTPException(
        status_code=503,
        detail="A base de dados está temporariamente indisponível.",
        headers={"Retry-After": "5"},
    )


def _validar_formato(nome: str, cabecalho: bytes) -> str:
    extensao = Path(nome).suffix.lower()
    if extensao not in EXTENSOES:
        raise ErroApi(415, "formato_audio_nao_suportado", "Use MP3, M4A ou WAV.")
    valido = {
        ".mp3": cabecalho.startswith(b"ID3") or (len(cabecalho) > 1 and cabecalho[0] == 0xFF and cabecalho[1] & 0xE0 == 0xE0),
        ".m4a": cabecalho[4:8] == b"ftyp",
        ".wav": cabecalho.startswith(b"RIFF") and cabecalho[8:12] == b"WAVE",
    }[extensao]
    if not valido:
        raise ErroApi(415, "formato_audio_nao_suportado", "O conteúdo não corresponde ao formato do ficheiro.")
    return extensao


def _guardar_audio(audio: UploadFile) -> tuple[str, Path, str]:
    """Copia o ficheiro em blocos, com limite, nome aleatório e hash para reenvios."""
    caminho_relativo = Path("atas") / f"{uuid4().hex}{Path(audio.filename or '').suffix.lower()}"
    caminho = MEDIA_ROOT / caminho_relativo
    caminho.parent.mkdir(parents=True, exist_ok=True)
    temporario = caminho.with_suffix(caminho.suffix + ".part")
    tamanho = 0
    digest = hashlib.sha256()
    cabecalho = b""
    try:
        with temporario.open("xb") as destino:
            while bloco := audio.file.read(BLOCO):
                tamanho += len(bloco)
                if tamanho > MAX_AUDIO_BYTES:
                    raise ErroApi(413, "audio_demasiado_grande", "O áudio não pode exceder 200 MB.")
                if len(cabecalho) < 12:
                    cabecalho = (cabecalho + bloco)[:12]
                digest.update(bloco)
                destino.write(bloco)
        if tamanho == 0:
            raise ErroApi(422, "audio_vazio", "Selecione um ficheiro de áudio não vazio.")
        _validar_formato(audio.filename or "", cabecalho)
        temporario.replace(caminho)
        return caminho_relativo.as_posix(), caminho, digest.hexdigest()
    finally:
        temporario.unlink(missing_ok=True)
        audio.file.close()


def _resposta(ata: models.Ata, db: Session) -> dict:
    job = (db.query(models.Job).filter_by(chave_idempotencia=chave_job(ata.id)).first()
           if ata.estado in (models.EstadoAta.a_transcrever, models.EstadoAta.falhou_transcricao)
           else None)
    # Com uma tentativa a correr, a hora guardada é a dela e já passou.
    proxima = (job.proxima_tentativa_em
               if job and job.estado == models.EstadoJob.pendente else None)
    return {
        "id": ata.id,
        "reuniao_id": ata.reuniao_id,
        "estado": ata.estado,
        "origem": ata.origem,
        "audio_guardado": ata.audio_path is not None,
        "erro_transcricao": job.erro if job else None,
        "tentativas": job.tentativas if job else None,
        "proxima_tentativa_em": proxima,
        "transcricao": ata.transcricao,
        "rascunho": ata.rascunho,
        "texto_aprovado": ata.texto_aprovado,
        "aprovada_em": ata.aprovada_em,
        "aprovada_por": ata.aprovada_por,
        "aprovada_por_nome": db.get(models.Administrador, ata.aprovada_por).nome
        if ata.aprovada_por else None,
    }


def _repor_job(db: Session, ata: models.Ata, request_id: str) -> None:
    job = db.query(models.Job).filter_by(chave_idempotencia=chave_job(ata.id)).one()
    job.estado = models.EstadoJob.pendente
    job.tentativas = 0
    job.proxima_tentativa_em = None
    job.erro = None
    job.request_id = request_id
    ata.estado = models.EstadoAta.a_transcrever
    ata.rascunho = None


@router.post("/{reuniao_id}/ata/audio", response_model=schemas.AtaOut, status_code=202)
def carregar_audio(
    reuniao_id: int,
    request: Request,
    response: Response,
    audio: Annotated[UploadFile, File()],
    admin: Annotated[models.Administrador, Depends(admin_do_pedido)],
    db: Annotated[Session, Depends(get_db)],
):
    response.headers["Cache-Control"] = "private, no-store"
    try:
        reuniao = db.query(models.Reuniao).filter(
            models.Reuniao.id == reuniao_id,
            models.Reuniao.condominio_id == admin.condominio_id,
        ).first()
        if reuniao is None:
            raise HTTPException(status_code=404, detail="Reunião não encontrada.")
        if _no_futuro(reuniao.data_hora):
            # A gravação só existe depois da assembleia; um áudio enviado antes ficava
            # ligado à reunião e a gravação real seria recusada com `audio_diferente`.
            raise ErroApi(409, "reuniao_futura", "A reunião ainda não aconteceu.")
        ata_existente = db.query(models.Ata).filter_by(reuniao_id=reuniao_id).first()
        if ata_existente is not None and ata_existente.estado == models.EstadoAta.aprovada:
            raise ErroApi(409, "ata_ja_aprovada", "A ata já foi aprovada.")
        db.rollback()  # não manter a transação aberta durante a leitura do upload
    except OperationalError as exc:
        db.rollback()
        raise _indisponivel() from exc

    caminho_relativo, caminho, digest = _guardar_audio(audio)
    manter_ficheiro = False
    try:
        # O lock da reunião serializa dois uploads simultâneos no PostgreSQL.
        reuniao = db.query(models.Reuniao).filter(
            models.Reuniao.id == reuniao_id,
            models.Reuniao.condominio_id == admin.condominio_id,
        ).with_for_update().first()
        if reuniao is None:
            raise HTTPException(status_code=404, detail="Reunião não encontrada.")
        ata = db.query(models.Ata).filter_by(reuniao_id=reuniao_id).first()
        if ata is not None:
            if ata.estado == models.EstadoAta.aprovada:
                raise ErroApi(409, "ata_ja_aprovada", "A ata já foi aprovada.")
            if ata.estado == models.EstadoAta.falhou_transcricao and ata.origem == models.OrigemAta.ia:
                anterior = caminho_audio(ata.audio_path, MEDIA_ROOT.resolve())
                if ata.audio_sha256 != digest or anterior is None or not anterior.is_file():
                    ata.audio_path = caminho_relativo
                    ata.audio_sha256 = digest
                    ata.transcricao = None
                    _repor_job(db, ata, request.state.request_id)
                    db.commit()
                    manter_ficheiro = True
                    if anterior is not None:
                        try:
                            anterior.unlink(missing_ok=True)
                        except OSError:
                            logger.warning("audio_substituido_pendente_de_limpeza ata_id=%s", ata.id)
                    return _resposta(ata, db)
                _repor_job(db, ata, request.state.request_id)
                db.commit()
                return _resposta(ata, db)
            if ata.audio_sha256 != digest:
                raise ErroApi(409, "audio_diferente", "Esta reunião já tem outro áudio.")
            return _resposta(ata, db)

        ata = models.Ata(
            reuniao_id=reuniao_id,
            audio_path=caminho_relativo,
            audio_sha256=digest,
            origem=models.OrigemAta.ia,
            estado=models.EstadoAta.a_transcrever,
        )
        db.add(ata)
        db.flush()
        db.add(models.Job(
            tipo=JOB_TRANSCRICAO,
            chave_idempotencia=chave_job(ata.id),
            payload=json.dumps({"ata_id": ata.id}),
            request_id=request.state.request_id,
        ))
        db.commit()
        manter_ficheiro = True
        return _resposta(ata, db)
    except OperationalError as exc:
        db.rollback()
        raise _indisponivel() from exc
    finally:
        if not manter_ficheiro:
            caminho.unlink(missing_ok=True)


@router.post("/{reuniao_id}/ata/repetir", response_model=schemas.AtaOut, status_code=202)
def repetir_transcricao(
    reuniao_id: int,
    request: Request,
    response: Response,
    admin: Annotated[models.Administrador, Depends(admin_do_pedido)],
    db: Annotated[Session, Depends(get_db)],
):
    """Reutiliza o áudio e o job guardados sem pedir o ficheiro ao telemóvel."""
    response.headers["Cache-Control"] = "private, no-store"
    try:
        reuniao = db.query(models.Reuniao).filter(
            models.Reuniao.id == reuniao_id,
            models.Reuniao.condominio_id == admin.condominio_id,
        ).with_for_update().first()
        if reuniao is None:
            raise HTTPException(status_code=404, detail="Reunião não encontrada.")
        ata = db.query(models.Ata).filter_by(reuniao_id=reuniao_id).first()
        if ata is None:
            raise HTTPException(status_code=404, detail="Ata não encontrada.")
        if ata.estado == models.EstadoAta.aprovada:
            raise ErroApi(409, "ata_ja_aprovada", "A ata já foi aprovada.")
        if ata.estado == models.EstadoAta.a_transcrever:
            return _resposta(ata, db)
        if ata.estado != models.EstadoAta.falhou_transcricao or ata.origem != models.OrigemAta.ia:
            raise ErroApi(409, "ata_nao_falhou", "Esta ata não está em falha de transcrição.")
        caminho = caminho_audio(ata.audio_path, MEDIA_ROOT.resolve())
        if caminho is None or not caminho.is_file():
            raise ErroApi(409, "audio_em_falta", "O áudio original não está disponível.")
        _repor_job(db, ata, request.state.request_id)
        db.commit()
        return _resposta(ata, db)
    except OperationalError as exc:
        db.rollback()
        raise _indisponivel() from exc


def _ata_da_reuniao(db: Session, condominio_id: int, reuniao_id: int) -> models.Ata | None:
    """A ata da reunião, se a reunião for deste condomínio; senão None."""
    return db.query(models.Ata).join(models.Reuniao).filter(
        models.Ata.reuniao_id == reuniao_id,
        models.Reuniao.condominio_id == condominio_id,
    ).first()


@router.get("/{reuniao_id}/ata", response_model=schemas.AtaOut | schemas.AtaPublicaOut)
def consultar_ata(
    reuniao_id: int,
    response: Response,
    quem: Annotated[models.Administrador | models.Identidade, Depends(utilizador_atual)],
    db: Annotated[Session, Depends(get_db)],
):
    """Administrador: a ata em qualquer estado. Residente: só a ata aprovada (US-24)."""
    try:
        ata = _ata_da_reuniao(db, condominio_de(quem), reuniao_id)
    except OperationalError as exc:
        raise _indisponivel() from exc
    response.headers["Cache-Control"] = "private, no-store"
    if isinstance(quem, models.Administrador):
        if ata is None:
            raise HTTPException(status_code=404, detail="Ata não encontrada.")
        return _resposta(ata, db)
    # Ao residente, uma ata por aprovar é igual a não haver ata: não revela que existe.
    if ata is None or ata.estado != models.EstadoAta.aprovada:
        raise HTTPException(status_code=404, detail="Ata não encontrada.")
    return schemas.AtaPublicaOut.model_validate(ata)


def _ata_do_admin(db: Session, admin: models.Administrador, reuniao_id: int) -> models.Ata:
    """404 se a reunião não existir, for de outro condomínio ou ainda não tiver ata."""
    ata = _ata_da_reuniao(db, admin.condominio_id, reuniao_id)
    if ata is None:
        raise HTTPException(status_code=404, detail="Ata não encontrada.")
    return ata


def _rascunho_e(revisto: str):
    """Condição do UPDATE: o rascunho guardado é o que o administrador reviu (US-24).

    Comparação exata, sem strip; uma ata sem rascunho conta como texto vazio.
    """
    return func.coalesce(models.Ata.rascunho, "") == revisto


def _conflito(ata: models.Ata) -> ErroApi:
    """409 para uma ata que não pode ser editada nem aprovada (US-24), lida depois do UPDATE.

    Uma ata pendente com texto só falha se o rascunho não for o revisto: `ata_alterada`
    (outro administrador guardou depois de este o ler). Aprovar uma ata
    `falhou_transcricao`, ou pendente sem texto, dá `ata_sem_rascunho` (guardar
    converte a falhada em manual: US-25).
    """
    if ata.estado == models.EstadoAta.aprovada:
        return ErroApi(409, "ata_ja_aprovada", "A ata já foi aprovada.")
    if ata.estado == models.EstadoAta.a_transcrever:
        return ErroApi(409, "ata_em_processamento", "A transcrição ainda está em curso. Tente mais tarde.")
    if ata.estado == models.EstadoAta.pendente_revisao and (ata.rascunho or "").strip():
        return _alterada()
    return ErroApi(409, "ata_sem_rascunho", "Esta ata não tem rascunho para rever.")


def _alterada() -> ErroApi:
    return ErroApi(
        409, "ata_alterada", "O rascunho foi alterado por outro administrador. Reveja o texto atual."
    )


def _criar_ata_manual(db: Session, reuniao_id: int, rascunho: str) -> models.Ata | None:
    """US-25: cria a ata manual. Devolve `None` se outro pedido criou uma ata entretanto.

    No PostgreSQL, o lock da reunião (ver `guardar_rascunho`) já serializa este INSERT
    com o upload da US-10; a unicidade `uq_ata_reuniao` cobre o resto.
    """
    ata = models.Ata(
        reuniao_id=reuniao_id,
        estado=models.EstadoAta.pendente_revisao,
        origem=models.OrigemAta.manual,
        rascunho=rascunho,
    )
    db.add(ata)
    try:
        db.commit()
    except IntegrityError:
        db.rollback()
        return None
    return ata


def _substituir_transcricao(db: Session, ata: models.Ata, dados: schemas.AtaRascunhoIn) -> bool:
    """US-31: troca por uma ata manual uma transcrição que já falhou pelo menos uma vez.

    Devolve `False`, sem alterar nada, se a ata já não estiver `a_transcrever` ou se a
    primeira tentativa ainda não tiver falhado (`job.erro` vazio): essa transcrição pode
    estar a correr bem. Bloqueia a ata e depois o job, pela ordem do Worker, que
    volta a ler a ata bloqueada antes de gravar e descarta uma resposta tardia.
    """
    db.refresh(ata, with_for_update=True)
    if ata.estado != models.EstadoAta.a_transcrever or ata.origem != models.OrigemAta.ia:
        return False
    job = (db.query(models.Job).filter_by(chave_idempotencia=chave_job(ata.id))
           .populate_existing().with_for_update().first())
    if job is None or job.erro is None:
        return False
    if (ata.rascunho or "") != dados.rascunho_anterior:
        raise _alterada()
    job.estado = models.EstadoJob.falhou
    job.erro = ERRO_SUBSTITUIDA
    job.proxima_tentativa_em = None
    ata.origem = models.OrigemAta.manual
    ata.estado = models.EstadoAta.pendente_revisao
    ata.transcricao = None
    ata.rascunho = dados.rascunho
    db.commit()
    logger.info(json.dumps({
        "timestamp": datetime.now(timezone.utc).isoformat(), "componente": "ia",
        "evento": ERRO_SUBSTITUIDA, "ata_id": ata.id, "job_id": job.id,
        "tentativas": job.tentativas,
    }))
    return True


@router.put("/{reuniao_id}/ata", response_model=schemas.AtaOut)
def guardar_rascunho(
    reuniao_id: int,
    dados: schemas.AtaRascunhoIn,
    response: Response,
    admin: Annotated[models.Administrador, Depends(admin_do_pedido)],
    db: Annotated[Session, Depends(get_db)],
):
    """Guarda o rascunho, sem o publicar; a ata fica `pendente_revisao`.

    - `pendente_revisao`: guarda o texto e mantém a origem (US-24).
    - Sem ata: cria uma ata manual (US-25). Numa reunião futura dá `409 reuniao_futura`,
      como o upload do áudio.
    - `falhou_transcricao`: passa a manual (US-25). O áudio fica até à aprovação; depois
      o Worker apaga-o, como numa ata da IA (US-10).
    - `a_transcrever`: depois de uma tentativa falhada passa a manual e fecha o job
      (US-31); durante a primeira tentativa, 409.
    - `aprovada`: 409.

    Numa ata que já existe, só grava se o rascunho guardado ainda for
    `rascunho_anterior` (US-24): senão, outro administrador gravou entretanto e o texto
    dele não é apagado (`409 ata_alterada`). Criar a ata manual não o compara, porque
    não há texto a apagar; se outro pedido a criar primeiro, segue como edição e a
    comparação protege o texto desse pedido.
    """
    response.headers["Cache-Control"] = "private, no-store"
    try:
        # O lock da reunião serializa a criação da ata manual com o upload da US-10.
        reuniao = db.query(models.Reuniao).filter(
            models.Reuniao.id == reuniao_id,
            models.Reuniao.condominio_id == admin.condominio_id,
        ).with_for_update().first()
        if reuniao is None:
            raise HTTPException(status_code=404, detail="Reunião não encontrada.")
        ata = _ata_da_reuniao(db, admin.condominio_id, reuniao_id)
        if ata is None:
            if _no_futuro(reuniao.data_hora):
                raise ErroApi(409, "reuniao_futura", "A reunião ainda não aconteceu.")
            criada = _criar_ata_manual(db, reuniao_id, dados.rascunho)
            if criada is not None:
                db.refresh(criada)
                return _resposta(criada, db)
            # Outro pedido criou a ata primeiro: segue como edição dessa ata.
            ata = _ata_da_reuniao(db, admin.condominio_id, reuniao_id)
            if ata is None:
                raise HTTPException(status_code=404, detail="Ata não encontrada.")
        if _substituir_transcricao(db, ata, dados):
            db.refresh(ata)
            return _resposta(ata, db)
        falhada = models.Ata.estado == models.EstadoAta.falhou_transcricao
        alteradas = db.query(models.Ata).filter(
            models.Ata.id == ata.id,
            models.Ata.estado.in_(
                [models.EstadoAta.pendente_revisao, models.EstadoAta.falhou_transcricao]
            ),
            _rascunho_e(dados.rascunho_anterior),
        ).update(
            {
                # O lado direito usa os valores antes do UPDATE (PostgreSQL e SQLite).
                # O CAST dá ao literal o tipo `origem_ata`: o PostgreSQL não junta um
                # enum e um texto no mesmo CASE.
                "origem": case(
                    (falhada, cast(models.OrigemAta.manual.value, models.Ata.origem.type)),
                    else_=models.Ata.origem,
                ),
                "transcricao": case((falhada, None), else_=models.Ata.transcricao),
                "estado": models.EstadoAta.pendente_revisao,
                "rascunho": dados.rascunho,
            },
            synchronize_session=False,
        )
        if alteradas == 0:
            db.rollback()
            db.refresh(ata)
            if ata.estado == models.EstadoAta.falhou_transcricao:
                # Ainda falhada, mas com outro rascunho guardado: a app recarrega.
                raise _alterada()
            raise _conflito(ata)
        db.commit()
        db.refresh(ata)
        return _resposta(ata, db)
    except OperationalError as exc:
        db.rollback()
        raise _indisponivel() from exc


@router.post("/{reuniao_id}/ata/aprovar", response_model=schemas.AtaOut)
def aprovar_ata(
    reuniao_id: int,
    dados: schemas.AtaAprovarIn,
    response: Response,
    admin: Annotated[models.Administrador, Depends(admin_do_pedido)],
    db: Annotated[Session, Depends(get_db)],
):
    """US-24: publica o rascunho guardado e regista quem aprovou.

    Só publica se o rascunho guardado for o que o administrador reviu (`dados.rascunho`):
    se outro administrador o alterou entretanto, devolve `409 ata_alterada`.

    No mesmo UPDATE, `texto_aprovado` recebe o rascunho e são limpos o rascunho e
    a transcrição. O `audio_path` fica: o Worker apaga o ficheiro e só depois limpa
    a coluna (`limpar_audios_aprovados`), o que retoma a limpeza depois de um crash.
    Na mesma transação, `reuniao.atualizado_em` avança (relógio da base de dados,
    como nas outras escritas), para a app ver a mudança com `GET /reunioes?desde=`
    (8.4). Também muda o DTSTAMP do evento no feed iCal (decisão no `us-24.md`).
    """
    response.headers["Cache-Control"] = "private, no-store"
    try:
        ata = _ata_do_admin(db, admin, reuniao_id)
        agora = datetime.now(timezone.utc)
        alteradas = db.query(models.Ata).filter(
            models.Ata.id == ata.id,
            models.Ata.estado == models.EstadoAta.pendente_revisao,
            models.Ata.rascunho.is_not(None),
            func.trim(models.Ata.rascunho) != "",
            _rascunho_e(dados.rascunho),
        ).update(
            {
                # O lado direito usa o valor antes do UPDATE (PostgreSQL e SQLite).
                "texto_aprovado": models.Ata.rascunho,
                "rascunho": None,
                "transcricao": None,
                "estado": models.EstadoAta.aprovada,
                "aprovada_em": agora,
                "aprovada_por": admin.id,
            },
            synchronize_session=False,
        )
        if alteradas == 0:
            db.rollback()
            db.refresh(ata)
            # Pendente mas sem rascunho (ou só espaços) também dá `ata_sem_rascunho`.
            raise _conflito(ata)
        db.query(models.Reuniao).filter(models.Reuniao.id == ata.reuniao_id).update(
            {"atualizado_em": func.now()}, synchronize_session=False
        )
        db.commit()
        db.refresh(ata)
        return _resposta(ata, db)
    except OperationalError as exc:
        db.rollback()
        raise _indisponivel() from exc


@router.get("/{reuniao_id}/ata/audio")
def consultar_audio(
    reuniao_id: int,
    admin: Annotated[models.Administrador, Depends(admin_do_pedido)],
    db: Annotated[Session, Depends(get_db)],
):
    """Áudio original para o administrador confirmar passagens da transcrição."""
    try:
        ata = _ata_da_reuniao(db, admin.condominio_id, reuniao_id)
    except OperationalError as exc:
        raise _indisponivel() from exc
    if ata is None or ata.audio_path is None or ata.estado == models.EstadoAta.aprovada:
        raise HTTPException(status_code=404, detail="Áudio não encontrado.")
    caminho = caminho_audio(ata.audio_path, MEDIA_ROOT.resolve())
    if caminho is None or not caminho.is_file():
        raise HTTPException(status_code=404, detail="Áudio não encontrado.")
    tipo = {
        ".mp3": "audio/mpeg", ".m4a": "audio/mp4", ".wav": "audio/wav",
    }.get(caminho.suffix, "application/octet-stream")
    return FileResponse(
        caminho,
        media_type=tipo,
        filename=f"ata-reuniao-{reuniao_id}{caminho.suffix}",
        content_disposition_type="inline",
        headers={"Cache-Control": "private, no-store"},
    )
