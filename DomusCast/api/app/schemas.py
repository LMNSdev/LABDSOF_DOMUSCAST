from datetime import datetime, timezone
from typing import Annotated, Optional
from pydantic import (
    AwareDatetime,
    BaseModel,
    ConfigDict,
    Field,
    StrictBool,
    StringConstraints,
    field_validator,
    model_validator,
)
from .models import (
    AcaoHistorico,
    EstadoAta,
    EstadoReporte,
    EstadoSyncReuniao,
    OrigemAta,
    PapelIdentidade,
)

MAX_FRACOES = 200

NomeObrigatorio = Annotated[
    str, StringConstraints(strip_whitespace=True, min_length=1, max_length=200)
]


# --- US-01: condomínio, frações e QR codes ---


class CondominioCreate(BaseModel):
    nome: NomeObrigatorio
    nome_admin: NomeObrigatorio
    n_fracoes: int = Field(..., ge=1, le=MAX_FRACOES)


class FracaoOut(BaseModel):
    id: int
    designacao: str

    model_config = {"from_attributes": True}


class FracaoResumo(FracaoOut):
    n_residentes: int


class CondominioCriado(BaseModel):
    id: int
    nome: str
    n_fracoes: int
    credencial_admin: str
    fracoes: list[FracaoOut]


class QrGerado(BaseModel):
    id: int  # US-20: o mesmo id da lista dos ativos, para a app saber qual está no ecrã
    token: str
    link: str
    fracao: str
    criado_em: datetime


class QrAtivo(BaseModel):
    """US-20: QR code ainda válido, sem o token (o servidor só guarda o hash)."""

    id: int
    criado_em: datetime
    n_residentes: int


class QrRevogados(BaseModel):
    revogados: int


# --- US-15: identidade do residente ---

class IdentidadeCreate(BaseModel):
    token: str = Field(..., min_length=1, max_length=256)
    nome: NomeObrigatorio

    model_config = {"extra": "forbid"}


class IdentidadeCriada(BaseModel):
    id: int
    nome: str
    fracao: str
    credencial: str


class IdentidadeResumo(BaseModel):
    """US-23: residente ativo da fração, como o administrador o vê."""

    id: int
    nome: str
    criado_em: datetime
    papel: PapelIdentidade


class PapelIdentidadeUpdate(BaseModel):
    model_config = ConfigDict(extra="forbid")

    papel: PapelIdentidade


class IdentidadePapel(BaseModel):
    id: int
    nome: str
    papel: PapelIdentidade


class IdentidadeMe(IdentidadePapel):
    fracao: str


class NomeUpdate(BaseModel):
    """US-21: o residente corrige o nome, com as regras da US-15."""

    nome: NomeObrigatorio

    model_config = {"extra": "forbid"}


# --- US-19: convidar outro administrador ---


class AdministradorResumo(BaseModel):
    id: int
    nome: str
    criado_em: datetime
    # Para a app marcar quem está a usar este telemóvel ("você").
    eu: bool


class ConviteAdminCriado(BaseModel):
    codigo: str
    expira_em: datetime


class ConviteAdminUsar(BaseModel):
    model_config = ConfigDict(extra="forbid")

    codigo: Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=20)]
    nome: NomeObrigatorio


class AdministradorCriado(BaseModel):
    id: int
    nome: str
    condominio_id: int
    # A app guarda o nome do condomínio na sessão, como depois de criar (US-01).
    condominio_nome: str
    credencial: str


class ReporteCreate(BaseModel):
    model_config = ConfigDict(extra="forbid")

    descricao: str = Field(..., min_length=1, max_length=2000)
    foto_alt: Optional[str] = Field(None, max_length=300)
    mostrar_nome: bool = False

    @field_validator("foto_alt")
    @classmethod
    def normalizar_foto_alt(cls, value: str | None) -> str | None:
        if value is None:
            return None
        value = value.strip()
        if not value:
            raise ValueError("A descrição alternativa não pode estar vazia.")
        return value

    @field_validator("descricao")
    @classmethod
    def descricao_nao_pode_ser_vazia(cls, value: str) -> str:
        value = value.strip()
        if not value:
            raise ValueError("A descrição é obrigatória.")
        return value


class ReporteOut(BaseModel):
    id: int
    descricao: str
    foto_url: Optional[str] = None
    foto_alt: Optional[str] = None
    estado: EstadoReporte
    criado_em: datetime
    atualizado_em: datetime
    mostrar_nome: bool = False
    autor_nome: Optional[str] = None
    fracao: Optional[str] = None
    meu: bool = False
    # US-23: só na vista do administrador, para mostrar "Residente removido, fração A".
    autor_removido: bool = False
    duplicado_de_id: Optional[int] = None
    # US-32: só o administrador recebe reportes ocultos.
    oculto: bool = False


class ReporteHistoricoOut(BaseModel):
    acao: AcaoHistorico = AcaoHistorico.estado
    estado_anterior: Optional[EstadoReporte] = None
    estado_novo: EstadoReporte
    nota: Optional[str] = None
    autor_tipo: str
    # US-19: nome do administrador que fez a mudança, só na resposta a administradores.
    autor_nome: Optional[str] = None
    criado_em: datetime


class CoReporterOut(BaseModel):
    """US-22: quem também reportou o problema (só na resposta ao administrador)."""

    nome: Optional[str] = None  # None se a identidade foi removida (US-23)
    fracao: str
    removido: bool = False


class ReporteDetalheOut(ReporteOut):
    historico: list[ReporteHistoricoOut]
    # US-22: só o administrador recebe a lista; o residente recebe sempre None.
    co_reporters: Optional[list[CoReporterOut]] = None
    # US-14: só para o administrador, que com um aviso ativo não pode criar outro.
    aviso_ativo_id: Optional[int] = None


# --- US-22: marcar como duplicado ---


class MarcarDuplicadoIn(BaseModel):
    model_config = ConfigDict(extra="forbid")

    original_id: int


# --- US-05: mudar estado ---

NotaHistorico = Annotated[
    str, StringConstraints(strip_whitespace=True, min_length=1, max_length=500)
]


class MudarEstadoIn(BaseModel):
    model_config = ConfigDict(extra="forbid")

    estado: EstadoReporte
    nota: NotaHistorico


# --- US-32: ocultar e repor ---


class OcultarReporteIn(BaseModel):
    model_config = ConfigDict(extra="forbid")

    oculto: StrictBool
    motivo: NotaHistorico


def _em_utc(value: datetime | None) -> datetime | None:
    # O SQLite devolve datas sem fuso; os valores gravados estão em UTC.
    if value is None or value.tzinfo:
        return value
    return value.replace(tzinfo=timezone.utc)


# --- US-16: indicador de progresso do prédio ---


class ProgressoOut(BaseModel):
    """Só os dois totais do mês (`periodo` em `AAAA-MM`), sem ids, nomes nem frações."""

    periodo: str
    resolvidos: int
    abertos: int


# --- US-13: reuniões ---

LocalReuniao = Annotated[
    str, StringConstraints(strip_whitespace=True, min_length=1, max_length=200)
]


class ReuniaoCreate(BaseModel):
    model_config = ConfigDict(extra="forbid")

    # AwareDatetime recusa datas sem fuso (a app envia a hora de Portugal com o offset).
    data_hora: AwareDatetime
    local: LocalReuniao

    @field_validator("data_hora")
    @classmethod
    def data_no_futuro(cls, value: datetime) -> datetime:
        # Guardada em UTC: o SQLite dos testes ignora o offset ao gravar.
        value = value.astimezone(timezone.utc)
        if value <= datetime.now(timezone.utc):
            raise ValueError("A reunião tem de ser agendada para o futuro.")
        return value


class ReuniaoOut(BaseModel):
    id: int
    data_hora: datetime
    local: str
    estado_sync: EstadoSyncReuniao
    criado_em: datetime
    atualizado_em: datetime

    model_config = {"from_attributes": True}

    @field_validator("data_hora", "criado_em", "atualizado_em")
    @classmethod
    def com_fuso(cls, value: datetime) -> datetime:
        return _em_utc(value)


# --- US-06: quadro de avisos ---


class AvisoCreate(BaseModel):
    model_config = ConfigDict(extra="forbid")

    titulo: Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=120)]
    texto: Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=2000)]
    # US-14: só num aviso de risco, os dois juntos. O máximo é o de um INTEGER do PostgreSQL.
    reporte_id: Annotated[int, Field(ge=1, le=2_147_483_647)] | None = None
    local: Annotated[
        str, StringConstraints(strip_whitespace=True, min_length=1, max_length=200)
    ] | None = None

    @model_validator(mode="after")
    def reporte_e_local_juntos(self):
        if (self.reporte_id is None) != (self.local is None):
            raise ValueError("Um aviso ligado a um reporte tem de ter reporte_id e local.")
        return self


class AvisoOut(BaseModel):
    """US-06 e US-14. Nunca inclui o autor, os co-reporters nem a fração do reporte.

    `local` só vem preenchido num aviso de risco. `reporte_id` é nulo para os residentes
    enquanto o reporte está oculto (US-32). `reporte_resolvido` é falso num reporte
    fechado como duplicado, porque o risco continua no original.
    """

    id: int
    titulo: str
    texto: str
    local: str | None
    reporte_id: int | None
    reporte_resolvido: bool
    publicado_em: datetime
    arquivado_em: datetime | None

    @field_validator("publicado_em", "arquivado_em")
    @classmethod
    def com_fuso(cls, value: datetime | None) -> datetime | None:
        return _em_utc(value)


# --- US-10 e US-24: ata da reunião ---

# Limite do texto da ata (US-24)
MAX_TEXTO_ATA = 20_000

TextoAta = Annotated[
    str, StringConstraints(strip_whitespace=True, min_length=1, max_length=MAX_TEXTO_ATA)
]



class AtaOut(BaseModel):
    """Vista do administrador (US-10): estado, transcrição e rascunho privados.

    A US-24 acrescenta `aprovada_em` e `aprovada_por` (quem aprovou). A US-31 acrescenta
    `tentativas` e `proxima_tentativa_em` (nulo com uma tentativa a correr) e dá
    `erro_transcricao` também em `a_transcrever`, depois de uma tentativa falhada.
    """

    id: int
    reuniao_id: int
    estado: EstadoAta
    origem: OrigemAta
    audio_guardado: bool
    erro_transcricao: str | None = None
    tentativas: int | None = None
    proxima_tentativa_em: datetime | None = None
    transcricao: str | None = None
    rascunho: str | None = None
    texto_aprovado: str | None = None
    aprovada_em: datetime | None = None
    aprovada_por: int | None = None
    # US-19: com vários administradores, o nome de quem aprovou.
    aprovada_por_nome: str | None = None

    @field_validator("aprovada_em", "proxima_tentativa_em")
    @classmethod
    def com_fuso(cls, value: datetime | None) -> datetime | None:
        return _em_utc(value)


# O rascunho que o administrador reviu, tal como a API o devolveu: comparado com o
# guardado sem strip, porque o da IA pode ter espaços ou quebras de linha no fim.
# Sem `max_length`: só serve para comparar, e um rascunho guardado acima do limite
# (gerado antes de o Worker o aplicar) tem de poder ser encurtado. O tamanho fica
# limitado pelo limite do corpo do pedido (10 MiB, `limite_corpo.py`).
RascunhoRevisto = str


class AtaRascunhoIn(BaseModel):
    """Corpo de `PUT /reunioes/{id}/ata` (US-24): o texto editado e o texto em que se baseou.

    `rascunho_anterior` é o rascunho que a app recebeu no último GET ou PUT: se outro
    administrador tiver guardado entretanto, não coincide e a API devolve 409.
    """

    model_config = ConfigDict(extra="forbid")

    rascunho: TextoAta
    rascunho_anterior: RascunhoRevisto


class AtaAprovarIn(BaseModel):
    """Corpo de `POST /reunioes/{id}/ata/aprovar` (US-24): o rascunho que o administrador reviu.

    Só é publicado se for o que está guardado; nunca substitui o texto guardado.
    """

    model_config = ConfigDict(extra="forbid")

    rascunho: RascunhoRevisto


class AtaPublicaOut(BaseModel):
    """Vista do residente (US-24): só a ata aprovada, sem transcrição, rascunho nem quem aprovou.

    Inclui a origem, para a app indicar que uma ata é manual e não gerada por IA (US-25).
    """

    reuniao_id: int
    origem: OrigemAta
    texto_aprovado: str
    aprovada_em: datetime

    model_config = {"from_attributes": True}

    @field_validator("aprovada_em")
    @classmethod
    def com_fuso(cls, value: datetime | None) -> datetime | None:
        return _em_utc(value)


# --- US-29: feed iCal do condomínio ---


class CalendarioLink(BaseModel):
    """Link de subscrição do feed iCal, com o token; mostrado sempre (refinamento da US-29)."""

    url: str
