"""US-02/US-09: reportes de avarias com as regras de visibilidade do autor (10.2).

US-03 consulta-os, a US-05 permite ao administrador mudar o estado com histórico, a
US-22 marcar um reporte como duplicado de outro e a US-32 ocultá-lo e repô-lo.

O administrador vê sempre o nome e a fração do autor. Os residentes nunca recebem
a fração e só recebem o nome quando o autor escolheu mostrá-lo nesse reporte. Um
reporte oculto não existe para os residentes, incluindo o autor.
"""

import io
import os
import warnings
from datetime import datetime, timezone
from pathlib import Path
from typing import Annotated, Literal
from uuid import uuid4

from fastapi import APIRouter, Depends, Header, HTTPException, Request, Response
from fastapi.concurrency import run_in_threadpool
from fastapi.exceptions import RequestValidationError
from fastapi.responses import FileResponse
from pydantic import AwareDatetime, ValidationError
from sqlalchemy import func
from sqlalchemy.exc import IntegrityError, OperationalError
from sqlalchemy.orm import Session, joinedload, selectinload
from starlette.datastructures import UploadFile
from starlette.formparsers import MultiPartException
from PIL import Image, ImageOps, UnidentifiedImageError

from .. import models, schemas
from ..database import get_db
from ..erros import ErroApi, indisponivel
from ..security import admin_do_pedido, residente_atual, utilizador_atual

router = APIRouter()

MAX_FOTO_BYTES = 5 * 1024 * 1024
MEDIA_ROOT = Path(os.getenv("MEDIA_ROOT", "media"))
FORM_FIELDS = {"descricao", "foto_alt", "mostrar_nome", "foto"}


def _erro_validacao(mensagem: str) -> HTTPException:
    return HTTPException(status_code=422, detail=mensagem)


def _nota_duplicado(original_id: int) -> str:
    return f"Reporte duplicado do #{original_id}"


def _original_escondido(
    reporte: models.Reporte, quem: models.Administrador | models.Identidade
) -> bool:
    """US-32: o residente não fica a saber qual é o original enquanto este está oculto."""
    return (
        not isinstance(quem, models.Administrador)
        and reporte.duplicado_de is not None
        and reporte.duplicado_de.oculto_em is not None
    )


def _vista(
    reporte: models.Reporte, quem: models.Administrador | models.Identidade
) -> schemas.ReporteOut:
    # Uma identidade removida (US-23) deixa de ser mostrada como autora.
    autor = reporte.autor if reporte.autor is not None and reporte.autor.removida_em is None else None
    autor_removido = False
    if isinstance(quem, models.Administrador):
        autor_nome = autor.nome if autor else None
        # A fração mantém-se para o administrador mesmo depois da remoção (ecrã 4 da US-23).
        fracao = reporte.autor.fracao.designacao if reporte.autor is not None else None
        autor_removido = reporte.autor is not None and autor is None
        meu = False
    else:
        autor_nome = autor.nome if autor and reporte.mostrar_nome else None
        fracao = None
        meu = reporte.autor_id == quem.id
    return schemas.ReporteOut(
        id=reporte.id,
        descricao=reporte.descricao,
        foto_url=f"/reportes/{reporte.id}/foto" if reporte.foto_path else reporte.foto_url,
        foto_alt=reporte.foto_alt,
        estado=reporte.estado,
        criado_em=reporte.criado_em,
        atualizado_em=reporte.atualizado_em,
        mostrar_nome=reporte.mostrar_nome,
        autor_nome=autor_nome,
        fracao=fracao,
        meu=meu,
        autor_removido=autor_removido,
        duplicado_de_id=None if _original_escondido(reporte, quem) else reporte.duplicado_de_id,
        oculto=isinstance(quem, models.Administrador) and reporte.oculto_em is not None,
    )


def _por_chave(db: Session, residente: models.Identidade, chave: str) -> models.Reporte | None:
    return (
        db.query(models.Reporte)
        .filter(
            models.Reporte.idempotency_key == chave,
            models.Reporte.autor_id == residente.id,
        )
        .first()
    )


def _procurar(db: Session, residente: models.Identidade, chave: str) -> models.Reporte | None:
    try:
        return _por_chave(db, residente, chave)
    except OperationalError as exc:
        raise indisponivel() from exc


async def _ler_formulario(
    request: Request,
) -> tuple[schemas.ReporteCreate, UploadFile | None]:
    content_type = (
        request.headers.get("content-type", "").split(";", maxsplit=1)[0].strip()
    )
    if content_type.lower() != "multipart/form-data":
        raise _erro_validacao("O pedido tem de usar multipart/form-data.")
    try:
        form = await request.form()
    except MultiPartException as exc:
        raise _erro_validacao("O formulário multipart é inválido.") from exc

    campos_extra = set(form.keys()) - FORM_FIELDS
    if campos_extra:
        raise _erro_validacao("O formulário contém campos não permitidos.")
    if any(len(form.getlist(campo)) != 1 for campo in form.keys()):
        raise _erro_validacao("Cada campo só pode ser enviado uma vez.")

    foto = form.get("foto")
    if foto is not None and not isinstance(foto, UploadFile):
        raise _erro_validacao("O campo foto tem de ser um ficheiro.")

    dados = {
        campo: form.get(campo)
        for campo in ("descricao", "foto_alt", "mostrar_nome")
        if campo in form
    }
    try:
        payload = schemas.ReporteCreate.model_validate(dados)
    except ValidationError as exc:
        raise RequestValidationError(exc.errors()) from exc

    if foto is not None and not payload.foto_alt:
        raise _erro_validacao("A descrição alternativa é obrigatória com uma foto.")

    return payload, foto


def _normalizar_foto(conteudo: bytes) -> tuple[bytes, str]:
    try:
        with warnings.catch_warnings():
            warnings.simplefilter("error", Image.DecompressionBombWarning)
            with Image.open(io.BytesIO(conteudo)) as imagem:
                formato = imagem.format
                if formato not in {"JPEG", "PNG"}:
                    raise _erro_validacao("A foto tem de estar no formato JPEG ou PNG.")
                imagem.verify()

            with Image.open(io.BytesIO(conteudo)) as imagem:
                imagem = ImageOps.exif_transpose(imagem)
                saida = io.BytesIO()
                if formato == "JPEG":
                    if imagem.mode not in {"RGB", "L"}:
                        imagem = imagem.convert("RGB")
                    imagem.save(saida, format="JPEG", quality=95, optimize=True)
                    extensao = "jpg"
                else:
                    imagem.save(saida, format="PNG", optimize=True)
                    extensao = "png"
                return saida.getvalue(), extensao
    except (
        UnidentifiedImageError,
        OSError,
        ValueError,
        Image.DecompressionBombError,
        Image.DecompressionBombWarning,
    ) as exc:
        raise _erro_validacao("A foto não é uma imagem válida.") from exc


async def _ler_foto(foto: UploadFile | None) -> bytes | None:
    if foto is None:
        return None
    try:
        conteudo = await foto.read(MAX_FOTO_BYTES + 1)
    finally:
        await foto.close()
    if len(conteudo) > MAX_FOTO_BYTES:
        raise _erro_validacao("A foto não pode exceder 5 MB.")
    return conteudo


def _guardar_foto(conteudo: bytes) -> tuple[str, Path]:
    conteudo_normalizado, extensao = _normalizar_foto(conteudo)

    nome = f"{uuid4().hex}.{extensao}"
    caminho_relativo = Path("reportes") / nome
    caminho = MEDIA_ROOT / caminho_relativo
    caminho.parent.mkdir(parents=True, exist_ok=True)
    temporario = caminho.with_suffix(f".{uuid4().hex}.tmp")
    try:
        temporario.write_bytes(conteudo_normalizado)
        temporario.replace(caminho)
    finally:
        temporario.unlink(missing_ok=True)
    return caminho_relativo.as_posix(), caminho


def _apagar(caminho: Path | None) -> None:
    if caminho is not None:
        caminho.unlink(missing_ok=True)


def _criar(
    db: Session,
    residente: models.Identidade,
    payload: schemas.ReporteCreate,
    foto: bytes | None,
    chave: str,
) -> tuple[models.Reporte, bool]:
    """Grava o reporte e devolve `(reporte, criado)`.

    Corre fora do event loop, porque o Pillow e o SQLAlchemy são síncronos.
    """
    foto_path, caminho_foto = _guardar_foto(foto) if foto is not None else (None, None)
    reporte = models.Reporte(
        condominio_id=residente.fracao.condominio_id,
        autor_id=residente.id,
        descricao=payload.descricao,
        foto_path=foto_path,
        foto_alt=payload.foto_alt,
        mostrar_nome=payload.mostrar_nome,
        estado=models.EstadoReporte.aberto,
        idempotency_key=chave,
    )
    db.add(reporte)
    try:
        db.flush()
        db.add(models.ReporteHistorico(
            reporte_id=reporte.id,
            estado_anterior=None,
            estado_novo=models.EstadoReporte.aberto,
            autor_tipo="sistema",
            criado_em=reporte.criado_em,
        ))
        db.commit()
    except IntegrityError:
        # Dois pedidos simultâneos do mesmo autor com a mesma chave: devolve o que ficou gravado.
        db.rollback()
        _apagar(caminho_foto)
        existente = _procurar(db, residente, chave)
        if existente is None:
            raise
        return existente, False
    except OperationalError as exc:
        db.rollback()
        _apagar(caminho_foto)
        raise indisponivel() from exc
    db.refresh(reporte)
    return reporte, True


@router.post(
    "",
    response_model=schemas.ReporteOut,
    status_code=201,
    openapi_extra={
        "requestBody": {
            "required": True,
            "content": {
                "multipart/form-data": {
                    "schema": {
                        "type": "object",
                        "additionalProperties": False,
                        "required": ["descricao"],
                        "properties": {
                            "descricao": {
                                "type": "string",
                                "minLength": 1,
                                "maxLength": 2000,
                            },
                            "foto": {"type": "string", "format": "binary"},
                            "foto_alt": {"type": "string", "maxLength": 300},
                            "mostrar_nome": {"type": "boolean", "default": False},
                        },
                    }
                }
            },
        }
    },
)
async def criar_reporte(
    request: Request,
    response: Response,
    idempotency_key: Annotated[
        str, Header(alias="Idempotency-Key", min_length=1, max_length=64)
    ],
    residente: Annotated[models.Identidade, Depends(residente_atual)],
    db: Annotated[Session, Depends(get_db)],
):
    """US-02/US-09: o residente cria um reporte e escolhe se mostra o nome (falso por omissão).

    201 com o reporte novo; 200 com o mesmo reporte num reenvio com a mesma chave.
    """
    reporte = await run_in_threadpool(_procurar, db, residente, idempotency_key)
    criado = False
    if reporte is None:
        payload, foto = await _ler_formulario(request)
        conteudo = await _ler_foto(foto)
        reporte, criado = await run_in_threadpool(
            _criar, db, residente, payload, conteudo, idempotency_key
        )
    if not criado:
        response.status_code = 200
    return await run_in_threadpool(_vista, reporte, residente)


@router.get("", response_model=list[schemas.ReporteOut])
def listar_reportes(
    quem: Annotated[
        models.Administrador | models.Identidade, Depends(utilizador_atual)
    ],
    db: Annotated[Session, Depends(get_db)],
    filtro: Literal["todos", "meus"] = "todos",
    estado: models.EstadoReporte | None = None,
    atualizado_desde: AwareDatetime | None = None,
):
    """US-03: reportes do condomínio, filtrados e ordenados pela última alteração.

    US-11: `atualizado_desde` (ISO 8601 com fuso; sem fuso dá 422) devolve só os
    reportes com `atualizado_em` igual ou posterior, para a sincronização em segundo
    plano da app. Com `filtro=meus`, inclui os reportes de que o residente é co-reporter.
    """
    condominio_id = (
        quem.condominio_id if isinstance(quem, models.Administrador) else quem.fracao.condominio_id
    )
    if filtro == "meus" and isinstance(quem, models.Administrador):
        raise HTTPException(status_code=422, detail="O filtro 'meus' é só para residentes.")
    try:
        query = db.query(models.Reporte).options(
            joinedload(models.Reporte.autor).joinedload(models.Identidade.fracao),
            joinedload(models.Reporte.duplicado_de),
        )
        query = query.filter(models.Reporte.condominio_id == condominio_id)
        if not isinstance(quem, models.Administrador):
            query = query.filter(models.Reporte.oculto_em.is_(None))
        if filtro == "meus":
            query = query.filter(
                (models.Reporte.autor_id == quem.id)
                | models.Reporte.seguidores.any(
                    (models.ReporteSeguidor.identidade_id == quem.id)
                    & (models.ReporteSeguidor.tipo == models.TipoSeguidor.co_reporter)
                )
            )
        if estado is not None:
            query = query.filter(models.Reporte.estado == estado)
        if atualizado_desde is not None:
            query = query.filter(
                models.Reporte.atualizado_em >= atualizado_desde.astimezone(timezone.utc)
            )
        reportes = query.order_by(models.Reporte.atualizado_em.desc(), models.Reporte.id.desc()).all()
    except OperationalError as exc:
        raise indisponivel() from exc
    return [_vista(r, quem) for r in reportes]


def _reporte_do_condominio(db: Session, reporte_id: int, quem: models.Administrador | models.Identidade) -> models.Reporte:
    condominio_id = quem.condominio_id if isinstance(quem, models.Administrador) else quem.fracao.condominio_id
    try:
        reporte = (db.query(models.Reporte)
            .options(
                joinedload(models.Reporte.autor).joinedload(models.Identidade.fracao),
                joinedload(models.Reporte.duplicado_de),
                joinedload(models.Reporte.historico),
                selectinload(models.Reporte.avisos),
                selectinload(models.Reporte.seguidores)
                .joinedload(models.ReporteSeguidor.identidade)
                .joinedload(models.Identidade.fracao),
            )
            .filter(models.Reporte.id == reporte_id, models.Reporte.condominio_id == condominio_id)
            .first())
    except OperationalError as exc:
        raise indisponivel() from exc
    # US-32: para um residente, um reporte oculto dá a mesma resposta de um que não existe.
    if reporte is None or (
        reporte.oculto_em is not None and not isinstance(quem, models.Administrador)
    ):
        raise HTTPException(status_code=404, detail="Reporte não encontrado.")
    return reporte


@router.get("/{reporte_id}", response_model=schemas.ReporteDetalheOut)
def obter_reporte(
    reporte_id: int,
    quem: Annotated[models.Administrador | models.Identidade, Depends(utilizador_atual)],
    db: Annotated[Session, Depends(get_db)],
):
    return _detalhe(_reporte_do_condominio(db, reporte_id, quem), quem)


# US-05: só se avança um passo de cada vez, sem regressões nem repetir o estado.
PROXIMO_ESTADO = {
    models.EstadoReporte.aberto: models.EstadoReporte.em_curso,
    models.EstadoReporte.em_curso: models.EstadoReporte.resolvido,
}
NOMES_ESTADO = {
    models.EstadoReporte.aberto: "Aberto",
    models.EstadoReporte.em_curso: "Em curso",
    models.EstadoReporte.resolvido: "Resolvido",
}


def registar_mudanca_estado(
    db: Session,
    reporte_id: int,
    estado_anterior: models.EstadoReporte,
    estado_novo: models.EstadoReporte,
    nota: str,
    admin: models.Administrador,
) -> bool:
    """Muda o estado só se ainda for `estado_anterior` e acrescenta a entrada ao histórico.

    O update condicional impede que dois administradores (US-19) gravem a mesma
    mudança duas vezes. Devolve `False` se outro pedido mudou o estado entretanto.
    Não faz commit, para a US-22 a poder usar na sua própria transação. O histórico
    é só de inserção: nunca se altera nem apaga uma entrada.

    US-14: ao passar a Resolvido, o aviso ativo do reporte é arquivado na mesma
    transação. Um aviso já arquivado à mão mantém a sua data.
    """
    alterados = (
        db.query(models.Reporte)
        .filter(models.Reporte.id == reporte_id, models.Reporte.estado == estado_anterior)
        .update(
            {models.Reporte.estado: estado_novo, models.Reporte.atualizado_em: func.now()},
            synchronize_session=False,
        )
    )
    if alterados == 0:
        return False
    db.add(models.ReporteHistorico(
        reporte_id=reporte_id,
        estado_anterior=estado_anterior,
        estado_novo=estado_novo,
        nota=nota,
        autor_tipo="administrador",
        autor_id=admin.id,
    ))
    if estado_novo == models.EstadoReporte.resolvido:
        db.query(models.Aviso).filter(
            models.Aviso.reporte_id == reporte_id, models.Aviso.arquivado_em.is_(None)
        ).update(
            {models.Aviso.arquivado_em: datetime.now(timezone.utc)}, synchronize_session=False
        )
    return True


def _conflito(estado_atual: models.EstadoReporte) -> ErroApi:
    if estado_atual == models.EstadoReporte.resolvido:
        return ErroApi(409, "reporte_resolvido", "O reporte já está resolvido e não pode mudar de estado.")
    proximo = NOMES_ESTADO[PROXIMO_ESTADO[estado_atual]]
    return ErroApi(
        409,
        "transicao_invalida",
        f"O reporte está {NOMES_ESTADO[estado_atual]}; só pode passar para {proximo}.",
    )


@router.patch("/{reporte_id}/estado", response_model=schemas.ReporteDetalheOut)
def mudar_estado(
    reporte_id: int,
    dados: schemas.MudarEstadoIn,
    admin: Annotated[models.Administrador, Depends(admin_do_pedido)],
    db: Annotated[Session, Depends(get_db)],
):
    """US-05: o administrador avança o estado e regista uma nota no histórico."""
    reporte = _reporte_do_condominio(db, reporte_id, admin)
    atual = reporte.estado
    if PROXIMO_ESTADO.get(atual) != dados.estado:
        raise _conflito(atual)
    try:
        if not registar_mudanca_estado(db, reporte.id, atual, dados.estado, dados.nota, admin):
            # Outro administrador mudou o estado entre a leitura e o update.
            db.rollback()
            db.refresh(reporte)
            raise _conflito(reporte.estado)
        db.commit()
    except OperationalError as exc:
        db.rollback()
        raise indisponivel() from exc
    db.expire(reporte)
    return _detalhe(_reporte_do_condominio(db, reporte_id, admin), admin)


def _bloquear(db: Session, ids: list[int], condominio_id: int) -> dict[int, models.Reporte]:
    """Lê os reportes com `SELECT ... FOR UPDATE`, sempre por ordem de id.

    Dois administradores a marcar «#A duplicado de #B» e «#B duplicado de #A» ao
    mesmo tempo esperam um pelo outro, em vez de criarem um ciclo; a mesma ordem
    evita bloqueios mútuos. `populate_existing` relê o estado depois do bloqueio.
    """
    linhas = (
        db.query(models.Reporte)
        .filter(models.Reporte.id.in_(ids), models.Reporte.condominio_id == condominio_id)
        .order_by(models.Reporte.id)
        .with_for_update()
        .populate_existing()
        .all()
    )
    return {r.id: r for r in linhas}


def _validar_duplicado(reporte: models.Reporte, original: models.Reporte) -> None:
    if reporte.duplicado_de_id is not None:
        raise ErroApi(
            409, "reporte_ja_duplicado",
            f"O reporte #{reporte.id} já está marcado como duplicado do #{reporte.duplicado_de_id}.",
        )
    if original.duplicado_de_id is not None:
        raise ErroApi(
            409, "original_ja_duplicado",
            f"O reporte #{original.id} é um duplicado do #{original.duplicado_de_id}; escolha esse como original.",
        )
    if original.oculto_em is not None:
        # US-32: o autor passaria a co-reporter de um reporte que não pode ver.
        raise ErroApi(
            409, "original_oculto",
            f"O reporte #{original.id} está oculto aos residentes; reponha-o ou escolha outro original.",
        )
    if reporte.estado == models.EstadoReporte.resolvido:
        raise ErroApi(409, "reporte_resolvido", f"O reporte #{reporte.id} já está resolvido.")
    if original.estado == models.EstadoReporte.resolvido:
        raise ErroApi(
            409, "original_resolvido",
            f"O reporte #{original.id} já está resolvido; escolha um reporte aberto ou em curso.",
        )


def _juntar_co_reporter(db: Session, reporte: models.Reporte, original: models.Reporte) -> None:
    """O autor do duplicado passa a co-reporter do original, sem relações repetidas.

    US-11: um co-reporter novo avança `original.atualizado_em`. Sem isto, o original só
    chegava ao telemóvel do co-reporter (`atualizado_desde`) na mudança de estado
    seguinte, sem estado anterior conhecido, e essa mudança não era notificada.
    """
    autor = reporte.autor
    if autor is None or autor.removida_em is not None or autor.id == original.autor_id:
        return
    relacao = db.get(models.ReporteSeguidor, (original.id, autor.id))
    if relacao is None:
        db.add(models.ReporteSeguidor(
            reporte_id=original.id, identidade_id=autor.id, tipo=models.TipoSeguidor.co_reporter,
        ))
    elif relacao.tipo == models.TipoSeguidor.seguidor:
        # Quem já seguia o original (US-17) passa a co-reporter.
        relacao.tipo = models.TipoSeguidor.co_reporter
    else:
        return
    # Relógio da base de dados, como em `registar_mudanca_estado`.
    original.atualizado_em = func.now()


def _passar_aviso_para_o_original(
    db: Session, reporte: models.Reporte, original: models.Reporte
) -> None:
    """US-14: o risco continua no original, por isso o aviso ativo passa para ele.

    Se o original já tem um aviso ativo, ou se o duplicado está oculto (US-32), o aviso
    fica no duplicado e `registar_mudanca_estado` arquiva-o: o texto pode identificar
    alguém e, ligado a um original visível, voltava a estar à vista dos residentes.
    """
    if reporte.oculto_em is not None:
        return
    com_aviso = (
        db.query(models.Aviso.id)
        .filter(models.Aviso.reporte_id == original.id, models.Aviso.arquivado_em.is_(None))
        .first()
    )
    if com_aviso is None:
        db.query(models.Aviso).filter(
            models.Aviso.reporte_id == reporte.id, models.Aviso.arquivado_em.is_(None)
        ).update({models.Aviso.reporte_id: original.id}, synchronize_session=False)


@router.post("/{reporte_id}/duplicado", response_model=schemas.ReporteDetalheOut)
def marcar_duplicado(
    reporte_id: int,
    dados: schemas.MarcarDuplicadoIn,
    admin: Annotated[models.Administrador, Depends(admin_do_pedido)],
    db: Annotated[Session, Depends(get_db)],
):
    """US-22: fecha o reporte como duplicado de outro e o autor passa a co-reporter do original.

    US-14: o aviso de risco ativo também passa para o original.
    """
    _reporte_do_condominio(db, reporte_id, admin)
    if dados.original_id == reporte_id:
        raise ErroApi(409, "reporte_igual", "Um reporte não pode ser duplicado de si próprio.")
    _reporte_do_condominio(db, dados.original_id, admin)
    try:
        bloqueados = _bloquear(db, [reporte_id, dados.original_id], admin.condominio_id)
        reporte, original = bloqueados[reporte_id], bloqueados[dados.original_id]
        _validar_duplicado(reporte, original)
        estado_anterior = reporte.estado
        reporte.duplicado_de_id = original.id
        db.flush()
        _passar_aviso_para_o_original(db, reporte, original)
        if not registar_mudanca_estado(
            db, reporte.id, estado_anterior, models.EstadoReporte.resolvido,
            _nota_duplicado(original.id), admin,
        ):
            # Só acontece sem bloqueio de linhas (SQLite): o estado mudou entretanto.
            db.rollback()
            raise ErroApi(409, "reporte_resolvido", f"O reporte #{reporte_id} mudou de estado entretanto.")
        _juntar_co_reporter(db, reporte, original)
        db.commit()
    except OperationalError as exc:
        db.rollback()
        raise indisponivel() from exc
    db.expire_all()
    return _detalhe(_reporte_do_condominio(db, reporte_id, admin), admin)


@router.put("/{reporte_id}/oculto", response_model=schemas.ReporteDetalheOut)
def ocultar_reporte(
    reporte_id: int,
    dados: schemas.OcultarReporteIn,
    admin: Annotated[models.Administrador, Depends(admin_do_pedido)],
    db: Annotated[Session, Depends(get_db)],
):
    """US-32: oculta o reporte aos residentes, ou repõe-no, e regista o motivo no histórico."""
    _reporte_do_condominio(db, reporte_id, admin)
    try:
        # O bloqueio impede duas ocultações em simultâneo e garante que o histórico
        # fica com o estado atual do reporte.
        reporte = _bloquear(db, [reporte_id], admin.condominio_id)[reporte_id]
        if dados.oculto == (reporte.oculto_em is not None):
            db.rollback()
            if dados.oculto:
                raise ErroApi(409, "ja_oculto", "O reporte já está oculto.")
            raise ErroApi(409, "nao_oculto", "O reporte não está oculto.")
        reporte.oculto_em = func.now() if dados.oculto else None
        reporte.oculto_por = admin.id if dados.oculto else None
        db.add(models.ReporteHistorico(
            reporte_id=reporte.id,
            acao=models.AcaoHistorico.ocultado if dados.oculto else models.AcaoHistorico.reposto,
            estado_anterior=reporte.estado,
            estado_novo=reporte.estado,
            nota=dados.motivo,
            autor_tipo="administrador",
            autor_id=admin.id,
        ))
        db.commit()
    except OperationalError as exc:
        db.rollback()
        raise indisponivel() from exc
    db.expire_all()
    return _detalhe(_reporte_do_condominio(db, reporte_id, admin), admin)


def _detalhe(
    reporte: models.Reporte, quem: models.Administrador | models.Identidade
) -> schemas.ReporteDetalheOut:
    ve_motivos = isinstance(quem, models.Administrador)
    nota_escondida = _nota_duplicado(reporte.duplicado_de_id) if _original_escondido(reporte, quem) else None

    def nota(h: models.ReporteHistorico) -> str | None:
        # US-32: o motivo pode identificar o terceiro que a ocultação protege. Depois
        # de repor, os residentes veem a ação, mas não o motivo.
        if not ve_motivos and h.acao != models.AcaoHistorico.estado:
            return None
        if nota_escondida is not None and h.nota == nota_escondida:
            return "Reporte duplicado de outro reporte"
        return h.nota

    historico = [schemas.ReporteHistoricoOut.model_validate({
        "acao": h.acao, "estado_anterior": h.estado_anterior, "estado_novo": h.estado_novo,
        "nota": nota(h), "autor_tipo": h.autor_tipo, "criado_em": h.criado_em,
    }) for h in sorted(reporte.historico, key=lambda h: (h.criado_em, h.id))]
    if not any(h.estado_anterior is None for h in historico):
        historico.insert(0, schemas.ReporteHistoricoOut(
            estado_anterior=None, estado_novo=models.EstadoReporte.aberto,
            nota=None, autor_tipo="sistema", criado_em=reporte.criado_em,
        ))
    co_reporters = None
    aviso_ativo_id = None
    if isinstance(quem, models.Administrador):
        # US-22: só o administrador vê quem mais reportou o problema.
        co_reporters = [
            schemas.CoReporterOut(
                nome=None if s.identidade.removida_em else s.identidade.nome,
                fracao=s.identidade.fracao.designacao,
                removido=s.identidade.removida_em is not None,
            )
            for s in sorted(reporte.seguidores, key=lambda s: s.identidade_id)
            if s.tipo == models.TipoSeguidor.co_reporter
        ]
        aviso_ativo_id = next((a.id for a in reporte.avisos if a.arquivado_em is None), None)
    return schemas.ReporteDetalheOut(
        **_vista(reporte, quem).model_dump(),
        historico=historico,
        co_reporters=co_reporters,
        aviso_ativo_id=aviso_ativo_id,
    )


@router.get("/{reporte_id}/foto")
def obter_foto(
    reporte_id: int,
    quem: Annotated[models.Administrador | models.Identidade, Depends(utilizador_atual)],
    db: Annotated[Session, Depends(get_db)],
):
    reporte = _reporte_do_condominio(db, reporte_id, quem)
    if not reporte.foto_path:
        raise HTTPException(status_code=404, detail="Foto não encontrada.")
    caminho = MEDIA_ROOT / reporte.foto_path
    if not caminho.is_file():
        raise HTTPException(status_code=404, detail="Foto não encontrada.")
    return FileResponse(caminho, headers={"Cache-Control": "private, no-store"})
