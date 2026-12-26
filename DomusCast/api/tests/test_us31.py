"""US-31: modo degradado visível (calendário externo ou IA em baixo).

Critérios de aceitação:
1. Com a IA em baixo, a ata manual está disponível; com o calendário em baixo, a reunião
   continua no iCal e volta a ser tentada.
2. A API dá à app o que ela precisa para mostrar o modo degradado.
3. Cada indisponibilidade fica nos logs com timestamp e componente.
"""

import json
import logging
from datetime import datetime, timedelta, timezone
from uuid import uuid4

import httpx
import pytest
from fastapi.testclient import TestClient
from sqlalchemy import event

from app import models
from app.security import hash_token
from app.worker import calendario, openai_provider, processor
from app.worker.calendario_provider import FalhaCalendario
from app.worker.openai_provider import FalhaProvider, OpenAIProvider
from simulador.main import TRANSCRICAO_SIMULADA
from simulador.main import app as simulador_app
from simulador.main import estado as estado_simulador
from tests.conftest import TestingSession

AGORA = datetime(2030, 1, 1, 12, 0, tzinfo=timezone.utc)
TEXTO = "Aos dois dias de dezembro, reuniu a assembleia de condóminos."


class Calendario:
    """Serviço de calendário que falha ou publica, e conta os pedidos."""

    def __init__(self, em_baixo=True, retry_after_s=None, motivo="indisponivel: 503"):
        self.em_baixo = em_baixo
        self.motivo = motivo
        self.retry_after_s = retry_after_s
        self.pedidos = 0

    def publicar(self, reuniao):
        self.pedidos += 1
        if self.em_baixo:
            raise FalhaCalendario(self.motivo, self.retry_after_s)
        return f"domuscast{reuniao.id}"


def _utc(data):
    return data if data.tzinfo else data.replace(tzinfo=timezone.utc)


def _reuniao(db, data_hora):
    condominio = models.Condominio(nome=f"Condomínio {uuid4().hex}", n_fracoes=1)
    db.add(condominio)
    db.flush()
    reuniao = models.Reuniao(condominio_id=condominio.id, data_hora=data_hora, local="Garagem")
    db.add(reuniao)
    db.flush()
    return reuniao


@pytest.fixture
def alternativa(db):
    """Cria uma reunião em `alternativo`, com o job que esgotou as 5 tentativas."""
    # A base de dados dos testes é partilhada: outras reuniões não podem voltar à fila.
    db.query(models.Reuniao).update({"estado_sync": models.EstadoSyncReuniao.sincronizada})
    db.query(models.Job).filter_by(estado=models.EstadoJob.pendente).update(
        {"estado": models.EstadoJob.concluido}
    )

    def criar(data_hora=AGORA + timedelta(days=30), proxima=AGORA + timedelta(hours=1)):
        reuniao = _reuniao(db, data_hora)
        reuniao.estado_sync = models.EstadoSyncReuniao.alternativo
        job = models.Job(
            tipo="publicar_calendario", chave_idempotencia=f"publicar_calendario:{reuniao.id}",
            payload=json.dumps({"reuniao_id": reuniao.id}), tentativas=5,
            estado=models.EstadoJob.falhou, erro="indisponivel: 503", proxima_tentativa_em=proxima,
        )
        db.add(job)
        db.commit()
        return reuniao, job

    return criar


def _volta(db, servico, agora):
    """O que `executar_um` faz numa volta do Worker, com a hora do teste."""
    calendario.repor_alternativas(db, agora)
    job = calendario.reservar_job(db, agora)
    if job is None:
        return False
    calendario.processar_job(db, job, servico, agora)
    return True


# --- Calendário: nova tentativa de hora a hora ----------------------------------


def test_reuniao_alternativo_e_tentada_uma_vez_por_hora_e_recupera(db, alternativa):
    reuniao, job = alternativa()
    servico = Calendario()

    assert not _volta(db, servico, AGORA + timedelta(minutes=59))
    assert _volta(db, servico, AGORA + timedelta(hours=1))
    # Uma só tentativa por ciclo: sem novo ciclo de 5.
    assert not _volta(db, servico, AGORA + timedelta(hours=1, minutes=59))
    assert servico.pedidos == 1
    db.refresh(job)
    assert job.estado == models.EstadoJob.falhou
    assert _utc(job.proxima_tentativa_em) == AGORA + timedelta(hours=2)
    assert db.get(models.Reuniao, reuniao.id).estado_sync == models.EstadoSyncReuniao.alternativo

    servico.em_baixo = False
    assert _volta(db, servico, AGORA + timedelta(hours=2))
    db.refresh(job)
    db.refresh(reuniao)
    assert reuniao.estado_sync == models.EstadoSyncReuniao.sincronizada
    assert reuniao.calendario_externo_id == f"domuscast{reuniao.id}"
    assert job.estado == models.EstadoJob.concluido
    assert not _volta(db, servico, AGORA + timedelta(hours=5))
    # Sempre o mesmo job.
    assert db.query(models.Job).filter_by(chave_idempotencia=job.chave_idempotencia).count() == 1


def test_publicacao_que_resulta_antecipa_as_outras_alternativas(db, alternativa, caplog):
    caplog.set_level(logging.INFO, logger="domuscast.worker.calendario")
    primeira, _ = alternativa(proxima=AGORA)
    outras = [alternativa(proxima=AGORA + timedelta(minutes=m))[0] for m in (30, 59)]
    servico = Calendario(em_baixo=False)

    # Sem esperar pela hora de cada uma.
    while _volta(db, servico, AGORA):
        pass

    assert servico.pedidos == 3
    for reuniao in (primeira, *outras):
        db.refresh(reuniao)
        assert reuniao.estado_sync == models.EstadoSyncReuniao.sincronizada
    antecipadas = [r for r in map(json.loads, (r.message for r in caplog.records))
                   if r["evento"] == "alternativas_antecipadas"]
    assert [r["reunioes"] for r in antecipadas] == [2]


def test_publicacao_de_uma_reuniao_nova_tambem_antecipa_as_alternativas(db, alternativa):
    antiga, _ = alternativa()
    nova, job = alternativa(proxima=None)
    nova.estado_sync = models.EstadoSyncReuniao.pendente
    job.estado, job.tentativas, job.erro = models.EstadoJob.pendente, 0, None
    db.commit()
    servico = Calendario(em_baixo=False)

    assert _volta(db, servico, AGORA)
    assert _volta(db, servico, AGORA)
    db.refresh(antiga)
    assert antiga.estado_sync == models.EstadoSyncReuniao.sincronizada


def test_429_mantem_a_sua_hora(db, alternativa):
    alternativa(proxima=AGORA)
    _, job = alternativa()
    job.erro = "atrasado: 429"
    db.commit()
    servico = Calendario(em_baixo=False)

    assert _volta(db, servico, AGORA)
    assert not _volta(db, servico, AGORA)
    db.refresh(job)
    assert _utc(job.proxima_tentativa_em) == AGORA + timedelta(hours=1)


RECUSADO = "recusado: 400"
RESPOSTAS_MAS = ["invalido: a resposta não é JSON", "incompleto: sem id"]


def _quinta_tentativa(db, alternativa):
    """Uma reunião `pendente` a que só falta a última tentativa."""
    reuniao, job = alternativa(proxima=None)
    reuniao.estado_sync = models.EstadoSyncReuniao.pendente
    job.estado, job.tentativas = models.EstadoJob.pendente, 4
    db.commit()
    return reuniao, job


def test_pedido_recusado_fica_degradado_sem_novas_tentativas(db, client, alternativa, caplog):
    """Não é o serviço que está em baixo, e repetir o mesmo pedido não resolve."""
    caplog.set_level(logging.INFO, logger="domuscast.worker.calendario")
    outra, _ = alternativa(proxima=AGORA + timedelta(minutes=1))
    outra_id = outra.id
    reuniao, job = _quinta_tentativa(db, alternativa)
    db.get(models.Reuniao, outra_id).estado_sync = models.EstadoSyncReuniao.alternativo
    db.commit()
    servico = Calendario(motivo=RECUSADO)

    assert _volta(db, servico, AGORA)

    db.refresh(job)
    db.refresh(reuniao)
    assert reuniao.estado_sync == models.EstadoSyncReuniao.degradado
    assert (job.estado, job.erro) == (models.EstadoJob.falhou, RECUSADO)
    assert job.proxima_tentativa_em is None
    # Nem quando outra publicação resulta, nem de hora a hora.
    assert _volta(db, Calendario(em_baixo=False), AGORA + timedelta(minutes=1))
    assert not _volta(db, servico, AGORA + timedelta(hours=5))
    assert servico.pedidos == 1
    [registo] = [r for r in map(json.loads, (r.message for r in caplog.records))
                 if r["evento"] == "publicacao_falhou"]
    assert (registo["estado_sync"], registo["proxima_em_s"]) == ("degradado", None)
    # A API devolve o estado à app.
    token = uuid4().hex
    db.add(models.Administrador(condominio_id=reuniao.condominio_id, nome="Ana",
                                credencial_hash=hash_token(token)))
    db.commit()
    [dados] = client.get("/reunioes", headers={"Authorization": f"Bearer {token}"}).json()
    assert dados["estado_sync"] == "degradado"


@pytest.mark.parametrize("motivo", RESPOSTAS_MAS)
def test_resposta_ma_fica_degradado_e_recupera_na_hora_seguinte(db, alternativa, motivo):
    """Pode ser um proxy ou o serviço a voltar: sem o aviso geral, mas volta a tentar."""
    reuniao, job = _quinta_tentativa(db, alternativa)

    assert _volta(db, Calendario(motivo=motivo), AGORA)
    db.refresh(job)
    db.refresh(reuniao)
    assert reuniao.estado_sync == models.EstadoSyncReuniao.degradado
    assert _utc(job.proxima_tentativa_em) == AGORA + timedelta(hours=1)

    assert not _volta(db, Calendario(em_baixo=False), AGORA + timedelta(minutes=59))
    assert _volta(db, Calendario(em_baixo=False), AGORA + timedelta(hours=1))
    db.refresh(reuniao)
    assert reuniao.estado_sync == models.EstadoSyncReuniao.sincronizada


def test_uma_resposta_ma_a_recuperar_nao_perde_a_reuniao(db, alternativa):
    """`alternativo` -> resposta estragada -> serviço em baixo -> publicada."""
    reuniao, _ = alternativa(proxima=AGORA)
    estados = []
    for hora, servico in enumerate((
        Calendario(motivo=RESPOSTAS_MAS[0]), Calendario(), Calendario(em_baixo=False),
    )):
        assert _volta(db, servico, AGORA + timedelta(hours=hora))
        db.refresh(reuniao)
        estados.append(reuniao.estado_sync.value)

    assert estados == ["degradado", "alternativo", "sincronizada"]


def test_publicacao_que_resulta_tambem_antecipa_as_degradadas(db, alternativa):
    degradada, job = alternativa()
    degradada.estado_sync = models.EstadoSyncReuniao.degradado
    job.erro = RESPOSTAS_MAS[0]
    db.commit()
    alternativa_id = degradada.id
    alternativa(proxima=AGORA)
    db.get(models.Reuniao, alternativa_id).estado_sync = models.EstadoSyncReuniao.degradado
    db.commit()
    servico = Calendario(em_baixo=False)

    while _volta(db, servico, AGORA):
        pass

    db.refresh(degradada)
    assert degradada.estado_sync == models.EstadoSyncReuniao.sincronizada


@pytest.mark.parametrize("motivo", ["indisponivel: 503", "atrasado: 429", "atrasado: sem resposta em 10 s"])
def test_servico_em_baixo_ou_atrasado_deixa_a_reuniao_alternativo(db, alternativa, motivo):
    reuniao, job = alternativa(proxima=None)
    reuniao.estado_sync = models.EstadoSyncReuniao.pendente
    job.estado, job.tentativas = models.EstadoJob.pendente, 4
    db.commit()

    assert _volta(db, Calendario(motivo=motivo), AGORA)

    db.refresh(job)
    db.refresh(reuniao)
    assert reuniao.estado_sync == models.EstadoSyncReuniao.alternativo
    assert _utc(job.proxima_tentativa_em) == AGORA + timedelta(hours=1)


def test_repor_alternativas_faz_um_so_pedido_a_base_de_dados(db, alternativa):
    """Corre em cada volta do Worker (2 s): sem nada para repor, não faz commit."""
    alternativa()
    comandos, commits = [], []

    def ao_executar(_con, _cursor, comando, *_):
        comandos.append(comando)

    def ao_gravar(_con):
        commits.append(1)

    ligacao = db.get_bind()
    event.listen(ligacao, "before_cursor_execute", ao_executar)
    event.listen(ligacao, "commit", ao_gravar)
    try:
        assert calendario.repor_alternativas(db, AGORA) == 0
    finally:
        event.remove(ligacao, "before_cursor_execute", ao_executar)
        event.remove(ligacao, "commit", ao_gravar)
    assert [c.split()[0] for c in comandos] == ["UPDATE"]
    assert commits == []


def test_tentativa_falhada_nao_antecipa_as_outras(db, alternativa):
    alternativa(proxima=AGORA)
    alternativa()
    servico = Calendario()

    assert _volta(db, servico, AGORA)
    assert not _volta(db, servico, AGORA)
    assert servico.pedidos == 1


def test_reuniao_que_ja_passou_nao_e_tentada(db, alternativa):
    alternativa(data_hora=AGORA + timedelta(minutes=30))
    servico = Calendario(em_baixo=False)

    assert not _volta(db, servico, AGORA + timedelta(hours=1))
    assert servico.pedidos == 0


def test_job_falhado_antes_da_us31_e_tentado_logo(db, alternativa):
    reuniao, _ = alternativa(proxima=None)

    assert _volta(db, Calendario(em_baixo=False), AGORA)
    db.refresh(reuniao)
    assert reuniao.estado_sync == models.EstadoSyncReuniao.sincronizada


def test_retry_after_maior_do_que_uma_hora_e_respeitado(db, alternativa):
    _, job = alternativa(proxima=None)

    assert _volta(db, Calendario(retry_after_s=7200.0), AGORA)
    db.refresh(job)
    assert _utc(job.proxima_tentativa_em) == AGORA + timedelta(hours=2)


def test_executar_um_repoe_as_alternativas(db, alternativa):
    agora = datetime.now(timezone.utc)
    reuniao, _ = alternativa(data_hora=agora + timedelta(days=1), proxima=agora)

    assert calendario.executar_um(db, Calendario(em_baixo=False))
    db.refresh(reuniao)
    assert reuniao.estado_sync == models.EstadoSyncReuniao.sincronizada


def test_logs_do_calendario_distinguem_falha_e_recuperacao(db, alternativa, caplog):
    caplog.set_level(logging.INFO, logger="domuscast.worker.calendario")
    alternativa(proxima=None)
    falhados = calendario.JOBS_FALHADOS.labels("publicar_calendario")._value
    antes = falhados.get()

    _volta(db, Calendario(), AGORA)
    _volta(db, Calendario(em_baixo=False), AGORA + timedelta(hours=1))

    falha, recuperacao = [json.loads(r.message) for r in caplog.records]
    assert falha["evento"] == "tentativa_falhou"
    assert falha["estado_sync"] == "alternativo"
    assert recuperacao["evento"] == "publicada"
    assert recuperacao["estado_anterior"] == "alternativo"
    for registo in (falha, recuperacao):
        assert registo["componente"] == "calendario"
        assert datetime.fromisoformat(registo["timestamp"]).tzinfo is not None
    # O job já contava como falhado: as tentativas de hora a hora não o contam outra vez.
    assert falhados.get() == antes


# --- IA: tentativas visíveis e ata manual ---------------------------------------


class IA:
    """Serviço de IA que falha; `durante` corre a meio do pedido."""

    def __init__(self, falha="falha_transcricao", durante=None):
        self.falha = falha
        self.durante = durante

    def _responder(self, texto):
        if self.durante:
            self.durante()
        if self.falha:
            raise FalhaProvider(self.falha)
        return texto

    def transcrever(self, _caminho):
        return self._responder("Decidiram reparar a entrada.")

    def gerar_rascunho(self, _transcricao):
        return "Rascunho da IA"


@pytest.fixture
def ata(db, tmp_path):
    """Uma ata `a_transcrever`, acabada de enviar, e a credencial do administrador."""
    db.query(models.Job).filter_by(estado=models.EstadoJob.pendente).update(
        {"estado": models.EstadoJob.concluido}
    )
    reuniao = _reuniao(db, datetime.now(timezone.utc) - timedelta(days=1))
    token = uuid4().hex
    db.add(models.Administrador(condominio_id=reuniao.condominio_id, nome="Ana",
                                credencial_hash=hash_token(token)))
    (tmp_path / "ata.wav").write_bytes(b"audio")
    ata = models.Ata(reuniao_id=reuniao.id, audio_path="ata.wav", origem=models.OrigemAta.ia,
                     estado=models.EstadoAta.a_transcrever)
    db.add(ata)
    db.flush()
    db.add(models.Job(tipo="transcrever", chave_idempotencia=f"transcrever:{ata.id}",
                      payload=json.dumps({"ata_id": ata.id})))
    db.commit()
    ata.auth = {"Authorization": f"Bearer {token}"}
    ata.url = f"/reunioes/{reuniao.id}/ata"
    return ata


def _job(db, ata):
    db.expire_all()
    return db.query(models.Job).filter_by(chave_idempotencia=f"transcrever:{ata.id}").one()


def _tentar(raiz, ia):
    job_id = processor.reservar_job(TestingSession)
    assert job_id is not None
    processor.processar_job(job_id, ia, TestingSession, raiz)


def _escrever(client, ata, texto=TEXTO, anterior=""):
    return client.put(ata.url, headers=ata.auth,
                      json={"rascunho": texto, "rascunho_anterior": anterior})


def test_ata_mostra_as_tentativas_enquanto_transcreve(db, client, ata, tmp_path):
    dados = client.get(ata.url, headers=ata.auth).json()
    assert (dados["tentativas"], dados["proxima_tentativa_em"], dados["erro_transcricao"]) == (0, None, None)

    antes = datetime.now(timezone.utc)
    _tentar(tmp_path, IA())

    dados = client.get(ata.url, headers=ata.auth).json()
    assert dados["estado"] == "a_transcrever"
    assert dados["tentativas"] == 1
    assert dados["erro_transcricao"] == "falha_transcricao"
    proxima = datetime.fromisoformat(dados["proxima_tentativa_em"])
    assert timedelta(seconds=59) < proxima - antes < timedelta(seconds=70)

    # Com a 2.ª tentativa a correr, a hora (que já passou) não é devolvida.
    job = _job(db, ata)
    job.proxima_tentativa_em = antes
    db.commit()
    assert processor.reservar_job(TestingSession) == job.id
    db.expire_all()
    dados = client.get(ata.url, headers=ata.auth).json()
    assert (dados["tentativas"], dados["proxima_tentativa_em"]) == (2, None)


def test_ata_manual_recusada_durante_a_primeira_tentativa(db, client, ata):
    assert _escrever(client, ata).json()["codigo"] == "ata_em_processamento"

    assert processor.reservar_job(TestingSession) is not None
    db.expire_all()
    resposta = _escrever(client, ata)

    assert resposta.status_code == 409
    assert resposta.json()["codigo"] == "ata_em_processamento"
    assert _job(db, ata).estado == models.EstadoJob.em_curso


def test_ata_manual_depois_de_uma_falha_fecha_o_job(db, client, ata, tmp_path):
    _tentar(tmp_path, IA())
    db.expire_all()

    resposta = _escrever(client, ata)

    assert resposta.status_code == 200
    dados = resposta.json()
    assert (dados["estado"], dados["origem"], dados["rascunho"]) == ("pendente_revisao", "manual", TEXTO)
    assert dados["audio_guardado"] is True
    job = _job(db, ata)
    assert job.estado == models.EstadoJob.falhou
    assert job.erro == "substituida_por_ata_manual"
    assert job.proxima_tentativa_em is None
    assert processor.reservar_job(TestingSession) is None
    # Segue a aprovação da US-24, sem diferenças.
    aprovada = client.post(f"{ata.url}/aprovar", headers=ata.auth, json={"rascunho": TEXTO})
    assert aprovada.json()["estado"] == "aprovada"


def test_tentativa_interrompida_por_um_crash_nao_aparece_em_curso(db, client, ata, tmp_path):
    _tentar(tmp_path, IA())
    _job(db, ata).proxima_tentativa_em = None
    db.commit()
    assert processor.reservar_job(TestingSession) is not None

    antes = datetime.now(timezone.utc)
    assert processor.recuperar_jobs(TestingSession) >= 1
    db.expire_all()

    # A 2.ª tentativa já conta; com hora, a app mostra a 3.ª "em breve".
    dados = client.get(ata.url, headers=ata.auth).json()
    assert dados["tentativas"] == 2
    proxima = _utc(datetime.fromisoformat(dados["proxima_tentativa_em"]))
    assert antes <= proxima <= datetime.now(timezone.utc)
    assert processor.reservar_job(TestingSession) is not None


@pytest.mark.parametrize("falha", [None, "falha_transcricao"])
def test_resposta_tardia_nao_substitui_a_ata_manual(db, client, ata, tmp_path, falha):
    """A 2.ª tentativa está a correr quando o administrador guarda a ata manual."""
    _tentar(tmp_path, IA())
    _job(db, ata).proxima_tentativa_em = None
    db.commit()

    def guardar():
        db.expire_all()
        assert _escrever(client, ata).status_code == 200

    _tentar(tmp_path, IA(falha=falha, durante=guardar))

    job = _job(db, ata)
    assert job.estado == models.EstadoJob.falhou
    assert job.erro == "substituida_por_ata_manual"
    gravada = db.get(models.Ata, ata.id)
    assert (gravada.origem, gravada.estado) == (models.OrigemAta.manual, models.EstadoAta.pendente_revisao)
    assert gravada.rascunho == TEXTO
    assert gravada.transcricao is None


def test_ia_que_terminou_primeiro_nao_e_apagada_pela_ata_manual(db, client, ata, tmp_path):
    """O editor abriu com a IA em baixo, mas a tentativa seguinte resultou antes de guardar."""
    _tentar(tmp_path, IA())
    _job(db, ata).proxima_tentativa_em = None
    db.commit()
    _tentar(tmp_path, IA(falha=None))
    db.expire_all()

    resposta = _escrever(client, ata)

    assert resposta.status_code == 409
    assert resposta.json()["codigo"] == "ata_alterada"
    db.expire_all()
    assert db.get(models.Ata, ata.id).rascunho == "Rascunho da IA"


def test_repetir_a_transcricao_volta_a_proteger_a_primeira_tentativa(db, client, ata, tmp_path, monkeypatch):
    monkeypatch.setattr("app.routers.atas.MEDIA_ROOT", tmp_path)
    _tentar(tmp_path, IA(falha="chave_ia_invalida"))
    db.expire_all()
    assert client.post(f"{ata.url}/repetir", headers=ata.auth).status_code == 202

    assert _escrever(client, ata).json()["codigo"] == "ata_em_processamento"


def test_backoff_da_ia_na_unidade_configurada(db, ata, tmp_path, monkeypatch):
    monkeypatch.setenv("WORKER_BACKOFF_UNIDADE_S", "1")
    antes = datetime.now(timezone.utc)

    _tentar(tmp_path, IA())

    assert _utc(_job(db, ata).proxima_tentativa_em) - antes < timedelta(seconds=10)


def test_logs_da_ia_distinguem_falha_intermedia_da_final(db, ata, tmp_path, caplog):
    caplog.set_level(logging.INFO, logger="domuscast.worker")
    for _ in range(5):
        _tentar(tmp_path, IA())
        _job(db, ata).proxima_tentativa_em = None
        db.commit()

    registos = [json.loads(r.message) for r in caplog.records]
    falhas = [r for r in registos if r["evento"].endswith("_falhou")]
    assert [r["evento"] for r in falhas] == ["tentativa_falhou"] * 4 + ["transcricao_falhou"]
    assert [r["tentativas"] for r in falhas] == [1, 2, 3, 4, 5]
    assert {r["ata_id"] for r in falhas} == {ata.id}
    for registo in registos:
        assert registo["componente"] == "ia"
        assert datetime.fromisoformat(registo["timestamp"]).tzinfo is not None


# --- Simulador da IA ------------------------------------------------------------


@pytest.fixture
def ia_simulada(monkeypatch):
    estado_simulador.limpar()
    # O áudio não passa pelo ffmpeg: aqui só interessa o pedido HTTP.
    monkeypatch.setattr(openai_provider, "_partes", lambda caminho, _pasta: [caminho])
    with TestClient(simulador_app, base_url="http://simulador/ia/") as cliente:
        yield OpenAIProvider(chave="demo", cliente=cliente), cliente
    estado_simulador.limpar()


def test_simulador_da_ia_responde_como_a_openai(ia_simulada, tmp_path):
    provider, _ = ia_simulada
    audio = tmp_path / "a.mp3"
    audio.write_bytes(b"audio")

    transcricao = provider.transcrever(audio)

    assert transcricao == TRANSCRICAO_SIMULADA
    assert "Reparar a porta da entrada." in provider.gerar_rascunho(transcricao)


@pytest.mark.parametrize("modo", ["indisponivel", "limite", "incompleto", "invalido"])
def test_simulador_da_ia_em_baixo_conta_como_falha_repetivel(ia_simulada, tmp_path, modo):
    provider, cliente = ia_simulada
    audio = tmp_path / "a.mp3"
    audio.write_bytes(b"audio")
    cliente.post("http://simulador/_chaos", json={"modo": modo})

    for pedido in (lambda: provider.transcrever(audio), lambda: provider.gerar_rascunho("texto")):
        with pytest.raises(FalhaProvider) as falha:
            pedido()
        assert str(falha.value) not in processor.FALHAS_DEFINITIVAS


@pytest.mark.parametrize(
    ("valor", "esperado"),
    [(None, "https://api.openai.com/v1/"), ("", "https://api.openai.com/v1/"),
     ("http://calendario:8001/ia", "http://calendario:8001/ia/")],
)
def test_endereco_da_ia_vem_do_ambiente(monkeypatch, valor, esperado):
    monkeypatch.delenv("OPENAI_BASE_URL", raising=False)
    if valor is not None:
        monkeypatch.setenv("OPENAI_BASE_URL", valor)
    provider = OpenAIProvider(chave="demo")
    try:
        assert provider.cliente.base_url == httpx.URL(esperado)
    finally:
        provider.close()
