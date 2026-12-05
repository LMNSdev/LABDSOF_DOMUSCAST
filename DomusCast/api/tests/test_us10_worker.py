"""Worker da US-10: ordem, retries, deduplicação e resposta tardia."""

import json
from datetime import datetime, timedelta, timezone
from pathlib import Path

import pytest
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker

from sqlalchemy.exc import OperationalError

from app import models
from app.database import Base
from app.worker import estado, main as worker_main, processor
from app.worker.openai_provider import FalhaProvider, _formatar_rascunho
from app.worker.processor import ciclo, limpar_audios_aprovados, processar_job, recuperar_jobs, reservar_job


@pytest.fixture(autouse=True)
def limpar_adiamentos():
    processor._limpeza_adiada.clear()
    yield
    processor._limpeza_adiada.clear()


@pytest.fixture
def trabalho(tmp_path):
    engine = create_engine(f"sqlite:///{tmp_path / 'worker.db'}")
    Base.metadata.create_all(engine)
    sessoes = sessionmaker(bind=engine)
    audio = tmp_path / "ata.wav"
    audio.write_bytes(b"audio-de-teste")
    with sessoes() as db:
        condominio = models.Condominio(nome="Prédio", n_fracoes=1)
        db.add(condominio)
        db.flush()
        reuniao = models.Reuniao(
            condominio_id=condominio.id,
            data_hora=datetime.now(timezone.utc),
            local="Sala",
        )
        db.add(reuniao)
        db.flush()
        ata = models.Ata(
            reuniao_id=reuniao.id,
            audio_path="ata.wav",
            origem=models.OrigemAta.ia,
            estado=models.EstadoAta.a_transcrever,
        )
        db.add(ata)
        db.flush()
        db.add(models.Job(
            tipo="publicar_calendario", chave_idempotencia=f"publicar_calendario:{reuniao.id}",
            payload=json.dumps({"reuniao_id": reuniao.id}),
        ))
        job = models.Job(
            tipo="transcrever", chave_idempotencia=f"transcrever:{ata.id}",
            payload=json.dumps({"ata_id": ata.id}), request_id="pedido-123",
        )
        db.add(job)
        db.commit()
        return sessoes, job.id, ata.id, tmp_path


class ProviderFalso:
    def __init__(self, falhar_transcricao=False, falhar_rascunho=False):
        self.falhar_transcricao = falhar_transcricao
        self.falhar_rascunho = falhar_rascunho
        self.chamadas_transcricao = 0
        self.chamadas_rascunho = 0

    def transcrever(self, caminho):
        self.chamadas_transcricao += 1
        assert caminho.read_bytes() == b"audio-de-teste"
        if self.falhar_transcricao:
            raise FalhaProvider("ia_indisponivel")
        return "Decidiram reparar a entrada."

    def gerar_rascunho(self, transcricao):
        self.chamadas_rascunho += 1
        assert transcricao == "Decidiram reparar a entrada."
        if self.falhar_rascunho:
            raise FalhaProvider("ia_indisponivel")
        return "Gerado por IA. Pendente de revisão. Reparar a entrada."


def test_worker_conclui_ata_sem_consumir_job_do_calendario(trabalho):
    sessoes, job_id, ata_id, raiz = trabalho
    provider = ProviderFalso()
    assert reservar_job(sessoes) == job_id
    processar_job(job_id, provider, sessoes, raiz)
    with sessoes() as db:
        ata = db.get(models.Ata, ata_id)
        assert ata.estado == models.EstadoAta.pendente_revisao
        assert ata.transcricao == "Decidiram reparar a entrada."
        assert ata.rascunho.startswith("Gerado por IA. Pendente de revisão.")
        assert (raiz / ata.audio_path).exists()
        assert db.get(models.Job, job_id).estado == models.EstadoJob.concluido
        assert db.query(models.Job).filter_by(tipo="publicar_calendario").one().estado == models.EstadoJob.pendente
    assert provider.chamadas_transcricao == 1
    assert provider.chamadas_rascunho == 1


def test_worker_falha_apos_cinco_tentativas_sem_apagar_audio(trabalho):
    sessoes, job_id, ata_id, raiz = trabalho
    provider = ProviderFalso(falhar_transcricao=True)
    for tentativa in range(1, 6):
        assert reservar_job(sessoes) == job_id
        processar_job(job_id, provider, sessoes, raiz)
        with sessoes() as db:
            job = db.get(models.Job, job_id)
            assert job.tentativas == tentativa
            assert job.erro == "ia_indisponivel"
            if tentativa < 5:
                assert job.estado == models.EstadoJob.pendente
                job.proxima_tentativa_em = datetime.now(timezone.utc) - timedelta(seconds=1)
                db.commit()
            else:
                assert job.estado == models.EstadoJob.falhou
                assert db.get(models.Ata, ata_id).estado == models.EstadoAta.falhou_transcricao
    assert provider.chamadas_transcricao == 5
    assert (raiz / "ata.wav").exists()


def test_falha_definitiva_nao_gasta_cinco_tentativas(trabalho):
    sessoes, job_id, ata_id, raiz = trabalho

    class AudioLongo(ProviderFalso):
        def transcrever(self, _caminho):
            raise FalhaProvider("duracao_audio_invalida")

    assert reservar_job(sessoes) == job_id
    processar_job(job_id, AudioLongo(), sessoes, raiz)
    with sessoes() as db:
        job = db.get(models.Job, job_id)
        assert job.estado == models.EstadoJob.falhou
        assert job.tentativas == 1
        assert job.erro == "duracao_audio_invalida"
        assert db.get(models.Ata, ata_id).estado == models.EstadoAta.falhou_transcricao
    assert reservar_job(sessoes) is None


@pytest.mark.parametrize(("excesso", "estado_final"), [(0, "pendente_revisao"), (1, "falhou_transcricao")])
def test_rascunho_acima_do_limite_da_api_nao_fica_para_revisao(trabalho, excesso, estado_final):
    """US-24: um rascunho que a API não aceitaria guardar nem aprovar não chega ao editor."""
    from app.schemas import MAX_TEXTO_ATA

    sessoes, job_id, ata_id, raiz = trabalho

    class RascunhoLongo(ProviderFalso):
        def gerar_rascunho(self, transcricao):
            super().gerar_rascunho(transcricao)
            return "á" * (MAX_TEXTO_ATA + excesso)  # caracteres, não bytes

    provider = RascunhoLongo()
    assert reservar_job(sessoes) == job_id
    processar_job(job_id, provider, sessoes, raiz)
    with sessoes() as db:
        ata = db.get(models.Ata, ata_id)
        assert ata.estado == models.EstadoAta(estado_final)
        if excesso:
            assert ata.rascunho is None
            assert ata.transcricao == "Decidiram reparar a entrada."  # fica para a nova tentativa
            job = db.get(models.Job, job_id)
            assert job.erro == "rascunho_demasiado_longo"
            assert job.tentativas == 1  # não gasta créditos em tentativas automáticas
            assert (raiz / "ata.wav").exists()
    assert provider.chamadas_rascunho == 1


def test_retry_reutiliza_transcricao_ja_guardada(trabalho):
    sessoes, job_id, ata_id, raiz = trabalho
    provider = ProviderFalso(falhar_rascunho=True)
    assert reservar_job(sessoes) == job_id
    processar_job(job_id, provider, sessoes, raiz)
    with sessoes() as db:
        assert db.get(models.Ata, ata_id).transcricao is not None
        job = db.get(models.Job, job_id)
        job.proxima_tentativa_em = datetime.now(timezone.utc) - timedelta(seconds=1)
        db.commit()
    provider.falhar_rascunho = False
    assert reservar_job(sessoes) == job_id
    processar_job(job_id, provider, sessoes, raiz)
    assert provider.chamadas_transcricao == 1
    assert provider.chamadas_rascunho == 2


def test_resposta_tardia_nao_substitui_ata_aprovada(trabalho):
    sessoes, job_id, ata_id, raiz = trabalho

    class AprovacaoDuranteIA(ProviderFalso):
        def gerar_rascunho(self, transcricao):
            with sessoes() as db:
                ata = db.get(models.Ata, ata_id)
                ata.estado = models.EstadoAta.aprovada
                ata.texto_aprovado = "Texto confirmado pelo administrador"
                db.commit()
            return super().gerar_rascunho(transcricao)

    assert reservar_job(sessoes) == job_id
    processar_job(job_id, AprovacaoDuranteIA(), sessoes, raiz)
    with sessoes() as db:
        ata = db.get(models.Ata, ata_id)
        assert ata.texto_aprovado == "Texto confirmado pelo administrador"
        assert ata.rascunho is None
        # A transcrição pode ter sido guardada antes da aprovação, mas a
        # resposta tardia não acrescenta um rascunho nem muda o texto publicado.
        assert db.get(models.Job, job_id).estado == models.EstadoJob.concluido
    assert limpar_audios_aprovados(sessoes, raiz) == 1
    assert limpar_audios_aprovados(sessoes, raiz) == 0
    with sessoes() as db:
        ata = db.get(models.Ata, ata_id)
        assert ata.audio_path is None
        assert ata.transcricao is None
        assert ata.rascunho is None
        assert ata.texto_aprovado == "Texto confirmado pelo administrador"
    assert not (raiz / "ata.wav").exists()


def test_transcricao_tardia_nao_escreve_sobre_ata_aprovada(trabalho):
    sessoes, job_id, ata_id, raiz = trabalho

    class AprovacaoDuranteTranscricao(ProviderFalso):
        def transcrever(self, caminho):
            with sessoes() as db:
                ata = db.get(models.Ata, ata_id)
                ata.estado = models.EstadoAta.aprovada
                ata.texto_aprovado = "Texto confirmado"
                db.commit()
            return super().transcrever(caminho)

    assert reservar_job(sessoes) == job_id
    provider = AprovacaoDuranteTranscricao()
    processar_job(job_id, provider, sessoes, raiz)
    with sessoes() as db:
        ata = db.get(models.Ata, ata_id)
        assert ata.estado == models.EstadoAta.aprovada
        assert ata.texto_aprovado == "Texto confirmado"
        assert ata.transcricao is None
        assert ata.rascunho is None
        assert db.get(models.Job, job_id).estado == models.EstadoJob.concluido
    assert provider.chamadas_rascunho == 0


def test_job_com_payload_invalido_nao_derruba_worker(trabalho):
    sessoes, job_id, _, raiz = trabalho
    with sessoes() as db:
        db.get(models.Job, job_id).payload = "{invalido"
        db.commit()
    assert reservar_job(sessoes) == job_id
    processar_job(job_id, ProviderFalso(), sessoes, raiz)
    with sessoes() as db:
        job = db.get(models.Job, job_id)
        assert job.estado == models.EstadoJob.falhou
        assert job.erro == "job_invalido"


def test_falha_ao_apagar_audio_nao_perde_referencia(trabalho, monkeypatch):
    sessoes, _, ata_id, raiz = trabalho
    with sessoes() as db:
        ata = db.get(models.Ata, ata_id)
        ata.estado = models.EstadoAta.aprovada
        ata.texto_aprovado = "Texto aprovado"
        db.commit()

    def falhar_unlink(_caminho, **_kwargs):
        raise OSError("volume indisponível")

    with monkeypatch.context() as patch:
        patch.setattr(Path, "unlink", falhar_unlink)
        assert limpar_audios_aprovados(sessoes, raiz) == 0

    with sessoes() as db:
        assert db.get(models.Ata, ata_id).audio_path == "ata.wav"
    assert (raiz / "ata.wav").exists()
    # Fica adiado ESPERA_LIMPEZA_S; passado esse tempo, volta a ser tentado.
    assert limpar_audios_aprovados(sessoes, raiz) == 0
    monkeypatch.setattr(processor, "monotonic", lambda: 10**9)
    assert limpar_audios_aprovados(sessoes, raiz) == 1


def test_arranque_recupera_job_interrompido(trabalho):
    sessoes, job_id, _, _ = trabalho
    assert reservar_job(sessoes) == job_id
    assert recuperar_jobs(sessoes) == 1
    assert reservar_job(sessoes) == job_id
    with sessoes() as db:
        assert db.get(models.Job, job_id).tentativas == 2


def test_decisoes_sem_excerto_confirmado_ficam_para_revisao():
    dados = {"resumo": "Reparação", "decisoes": [
        {"texto": "Reparar a entrada", "excerto": "Decidiram reparar a entrada",
         "por_confirmar": True},
    ], "pontos_por_confirmar": ["Montante"]}
    texto = _formatar_rascunho(dados, "Decidiram reparar a entrada hoje.")
    assert "por confirmar" in texto
    assert "Excerto: «Decidiram reparar a entrada»" in texto
    dados["decisoes"][0]["por_confirmar"] = False
    dados["decisoes"][0]["excerto"] = "Decidiram reparar, a entrada"
    texto = _formatar_rascunho(dados, "Decidiram reparar a entrada hoje.")
    assert "Excerto: «Decidiram reparar, a entrada»" in texto
    dados["decisoes"][0]["excerto"] = "Decidiram aprovar 5000 euros"
    texto = _formatar_rascunho(dados, "Decidiram reparar a entrada hoje.")
    assert "Reparar a entrada: por confirmar" in texto
    assert "Excerto não encontrado na transcrição" in texto
    assert "5000" not in texto


def _outra_ata_aprovada(sessoes, raiz, nome):
    (raiz / nome).write_bytes(b"outro-audio")
    with sessoes() as db:
        reuniao = models.Reuniao(
            condominio_id=db.query(models.Condominio).first().id,
            data_hora=datetime.now(timezone.utc), local="Sala",
        )
        db.add(reuniao)
        db.flush()
        ata = models.Ata(
            reuniao_id=reuniao.id, audio_path=nome, origem=models.OrigemAta.ia,
            estado=models.EstadoAta.aprovada, texto_aprovado="Aprovada",
        )
        db.add(ata)
        db.commit()
        return ata.id


def test_um_audio_que_nao_se_apaga_nao_bloqueia_os_outros(trabalho, monkeypatch):
    """O primeiro ficheiro falha; os seguintes são apagados na mesma volta."""
    sessoes, _, ata_id, raiz = trabalho
    with sessoes() as db:
        ata = db.get(models.Ata, ata_id)
        ata.estado = models.EstadoAta.aprovada
        ata.texto_aprovado = "Texto aprovado"
        db.commit()
    outra_id = _outra_ata_aprovada(sessoes, raiz, "outra.wav")
    unlink_original = Path.unlink

    def falhar_so_no_primeiro(caminho, **kwargs):
        if caminho.name == "ata.wav":
            raise OSError("permissão negada")
        return unlink_original(caminho, **kwargs)

    monkeypatch.setattr(Path, "unlink", falhar_so_no_primeiro)
    assert limpar_audios_aprovados(sessoes, raiz) == 1

    with sessoes() as db:
        assert db.get(models.Ata, ata_id).audio_path == "ata.wav"
        assert db.get(models.Ata, outra_id).audio_path is None
    assert not (raiz / "outra.wav").exists()
    # Na volta seguinte (2 s depois), o ficheiro com erro não é tentado outra vez.
    assert limpar_audios_aprovados(sessoes, raiz) == 0


def test_falha_da_base_de_dados_a_meio_nao_deixa_o_job_em_curso(trabalho, monkeypatch):
    """A BD cai ao gravar o rascunho e ao registar a falha: o ciclo seguinte repõe o job."""
    sessoes, job_id, ata_id, raiz = trabalho
    monkeypatch.setenv("MEDIA_ROOT", str(raiz))

    def bd_em_baixo(*_args, **_kwargs):
        raise OperationalError("UPDATE", {}, Exception("ligação perdida"))

    with monkeypatch.context() as patch:
        patch.setattr(processor, "_gravar_rascunho", bd_em_baixo)
        patch.setattr(processor, "_registar_falha", bd_em_baixo)
        with pytest.raises(OperationalError):
            ciclo(ProviderFalso(), recuperar=False, sessoes=sessoes)
    with sessoes() as db:
        assert db.get(models.Job, job_id).estado == models.EstadoJob.em_curso

    # O main volta a chamar o ciclo com recuperar=True depois de uma falha da BD.
    assert ciclo(ProviderFalso(), recuperar=True, sessoes=sessoes) is True
    with sessoes() as db:
        assert db.get(models.Job, job_id).estado == models.EstadoJob.concluido
        assert db.get(models.Ata, ata_id).estado == models.EstadoAta.pendente_revisao


def test_ciclo_sem_jobs_nao_faz_nada(trabalho):
    sessoes, job_id, _, raiz = trabalho
    with sessoes() as db:
        db.get(models.Job, job_id).estado = models.EstadoJob.concluido
        db.commit()
    assert ciclo(ProviderFalso(), recuperar=True, sessoes=sessoes) is False


def test_metricas_da_transcricao_com_o_prometheus_client(trabalho, monkeypatch):
    """Os mesmos nomes do Worker do calendário (T-07), com tipo="transcrever"."""
    sessoes, job_id, _, raiz = trabalho

    def valor(nome):
        return estado.generate_latest().decode().count(nome)

    falhados_antes = estado.JOBS_FALHADOS.labels("transcrever")._value.get()

    class AudioLongo(ProviderFalso):
        def transcrever(self, _caminho):
            raise FalhaProvider("duracao_audio_invalida")

    assert reservar_job(sessoes) == job_id
    processar_job(job_id, AudioLongo(), sessoes, raiz)
    assert estado.JOBS_FALHADOS.labels("transcrever")._value.get() == falhados_antes + 1

    with sessoes() as db:
        texto = worker_main.metricas(db).decode()
        assert worker_main.estado_saude(db)["jobs_pendentes"] == 0
    assert 'jobs_pendentes{tipo="transcrever"} 0.0' in texto
    assert 'jobs_falhados_total{tipo="transcrever"}' in texto
    assert 'job_duracao_segundos_count{tipo="transcrever"}' in texto
    assert 'job_pendente_mais_antigo_segundos{tipo="transcrever"}' in texto
    assert valor("job_duracao_segundos_bucket") > 0
