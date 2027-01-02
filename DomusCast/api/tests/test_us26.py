"""US-26: o residente lê as atas aprovadas.

`GET /reunioes?desde=` traz `ata_aprovada_em` (nulo sem ata aprovada) e
`GET /reunioes/{id}/ata` devolve ao residente só `{reuniao_id, origem,
texto_aprovado, aprovada_em}`. Sem ata aprovada dá `404 ata_nao_publicada`, a
mesma resposta de uma reunião que não existe ou é de outro condomínio.

Critérios de aceitação:
1. Lista de atas aprovadas por reunião, acessível a partir do ecrã principal.
2. Residentes nunca veem o áudio, a transcrição nem rascunhos por aprovar.
"""

from datetime import datetime, timedelta, timezone
from uuid import uuid4

import pytest
from sqlalchemy.exc import OperationalError
from sqlalchemy.orm import Query

from app import models
from app.routers import atas as atas_router
from app.security import hash_token

TRANSCRICAO = "Ana: proponho pintar a fachada. Rui: prefiro em março. Votação: adiado."
RASCUNHO = "Decisão: pintura da fachada adiada para março."
APROVADO = "1. Aprovado o orçamento para 2027.\n\n2. Pintura da fachada adiada para março."
AUDIO = "atas/assembleia.m4a"
CAMPOS_PUBLICOS = {"reuniao_id", "origem", "texto_aprovado", "aprovada_em"}
PRIVADOS = ("transcricao", "rascunho", "audio_path", "audio_guardado", "aprovada_por")
EPOCA = "1970-01-01T00:00:00+00:00"


# --- Dados de teste --------------------------------------------------------


def _auth(token):
    return {"Authorization": f"Bearer {token}"}


class Predio:
    """Condomínio com um administrador e um residente."""

    def __init__(self, db):
        self.db = db
        self.condominio = models.Condominio(nome=f"Condomínio {uuid4().hex}", n_fracoes=1)
        db.add(self.condominio)
        db.flush()
        fracao = models.Fracao(condominio_id=self.condominio.id, designacao="A")
        db.add(fracao)
        db.flush()
        self.token_admin, self.token_residente = uuid4().hex, uuid4().hex
        self.admin = models.Administrador(
            condominio_id=self.condominio.id, nome="Ana", credencial_hash=hash_token(self.token_admin)
        )
        db.add(self.admin)
        db.add(models.Identidade(
            fracao_id=fracao.id, nome="Rui", credencial_hash=hash_token(self.token_residente)
        ))
        db.commit()

    def reuniao(self, dias_atras=1, atualizado_em=None):
        reuniao = models.Reuniao(
            condominio_id=self.condominio.id,
            data_hora=datetime.now(timezone.utc) - timedelta(days=dias_atras),
            local="Sala do condomínio",
        )
        if atualizado_em is not None:
            reuniao.atualizado_em = atualizado_em
        self.db.add(reuniao)
        self.db.commit()
        return reuniao

    def ata(self, reuniao, estado=models.EstadoAta.pendente_revisao, origem=models.OrigemAta.ia):
        """Uma ata no estado pedido; aprovada, fica como `aprovar_ata` a deixaria."""
        aprovada = estado == models.EstadoAta.aprovada
        ata = models.Ata(
            reuniao_id=reuniao.id,
            estado=estado,
            origem=origem,
            transcricao=None if aprovada else TRANSCRICAO,
            rascunho=None if aprovada else RASCUNHO,
            texto_aprovado=APROVADO if aprovada else None,
            audio_path=None if aprovada or origem == models.OrigemAta.manual else AUDIO,
            aprovada_em=datetime.now(timezone.utc) if aprovada else None,
            aprovada_por=self.admin.id if aprovada else None,
        )
        self.db.add(ata)
        self.db.commit()
        return ata


@pytest.fixture
def predio(db):
    return Predio(db)


def _ler_ata(client, reuniao_id, token):
    return client.get(f"/reunioes/{reuniao_id}/ata", headers=_auth(token))


def _lista(client, token, desde=EPOCA):
    resposta = client.get("/reunioes", headers=_auth(token), params={"desde": desde})
    assert resposta.status_code == 200
    return {r["id"]: r for r in resposta.json()}


def _aprovar(client, predio, reuniao_id):
    resposta = client.post(
        f"/reunioes/{reuniao_id}/ata/aprovar",
        headers=_auth(predio.token_admin),
        json={"rascunho": RASCUNHO},
    )
    assert resposta.status_code == 200
    return resposta.json()


def _sem_dados_privados(resposta):
    """Nem os campos privados nem a transcrição e o caminho do áudio chegam ao residente."""
    for campo in PRIVADOS:
        assert campo not in resposta.json()
    assert TRANSCRICAO not in resposta.text
    assert AUDIO not in resposta.text


# --- GET /reunioes/{id}/ata (residente) -------------------------------------


@pytest.mark.parametrize("origem", [models.OrigemAta.ia, models.OrigemAta.manual])
def test_residente_le_a_ata_aprovada_com_data_e_origem(client, predio, origem):
    reuniao = predio.reuniao()
    ata = predio.ata(reuniao, estado=models.EstadoAta.aprovada, origem=origem)

    resposta = _ler_ata(client, reuniao.id, predio.token_residente)

    assert resposta.status_code == 200
    dados = resposta.json()
    assert set(dados) == CAMPOS_PUBLICOS
    assert dados["reuniao_id"] == reuniao.id
    assert dados["origem"] == origem.value
    assert dados["texto_aprovado"] == APROVADO
    aprovada_em = datetime.fromisoformat(dados["aprovada_em"])
    assert aprovada_em.tzinfo is not None
    assert abs(aprovada_em - ata.aprovada_em.replace(tzinfo=timezone.utc)) < timedelta(seconds=1)
    assert resposta.headers["Cache-Control"] == "private, no-store"


def test_ata_aprovada_pela_api_chega_ao_residente_sem_transcricao_rascunho_nem_audio(client, predio):
    reuniao = predio.reuniao()
    predio.ata(reuniao)

    antes = _ler_ata(client, reuniao.id, predio.token_residente)
    _aprovar(client, predio, reuniao.id)
    depois = _ler_ata(client, reuniao.id, predio.token_residente)

    assert antes.status_code == 404
    assert RASCUNHO not in antes.text
    _sem_dados_privados(antes)
    assert depois.status_code == 200
    assert set(depois.json()) == CAMPOS_PUBLICOS
    assert depois.json()["texto_aprovado"] == RASCUNHO
    _sem_dados_privados(depois)


@pytest.mark.parametrize("estado", [
    models.EstadoAta.a_transcrever,
    models.EstadoAta.pendente_revisao,
    models.EstadoAta.falhou_transcricao,
])
def test_ata_por_aprovar_da_404_ata_nao_publicada_sem_revelar_o_rascunho(client, predio, estado):
    reuniao = predio.reuniao()
    predio.ata(reuniao, estado=estado)

    resposta = _ler_ata(client, reuniao.id, predio.token_residente)

    assert resposta.status_code == 404
    assert resposta.json()["codigo"] == "ata_nao_publicada"
    assert RASCUNHO not in resposta.text
    _sem_dados_privados(resposta)


def test_sem_ata_inexistente_e_por_aprovar_dao_a_mesma_resposta(client, predio):
    sem_ata = predio.reuniao()
    por_aprovar = predio.reuniao()
    predio.ata(por_aprovar)

    respostas = [
        _ler_ata(client, reuniao_id, predio.token_residente)
        for reuniao_id in (sem_ata.id, por_aprovar.id, 999_999)
    ]

    assert {r.status_code for r in respostas} == {404}
    corpos = [{k: v for k, v in r.json().items() if k != "request_id"} for r in respostas]
    assert corpos[0] == corpos[1] == corpos[2]
    assert corpos[0]["codigo"] == "ata_nao_publicada"


def test_ata_aprovada_de_outro_condominio_da_404(client, db, predio):
    outro = Predio(db)
    reuniao = outro.reuniao()
    outro.ata(reuniao, estado=models.EstadoAta.aprovada)

    resposta = _ler_ata(client, reuniao.id, predio.token_residente)

    assert resposta.status_code == 404
    assert resposta.json()["codigo"] == "ata_nao_publicada"
    assert APROVADO not in resposta.text


def test_administrador_continua_a_ver_a_ata_por_aprovar(client, predio):
    reuniao = predio.reuniao()
    predio.ata(reuniao)

    resposta = _ler_ata(client, reuniao.id, predio.token_admin)

    assert resposta.status_code == 200
    assert resposta.json()["rascunho"] == RASCUNHO


def test_ler_ata_sem_credencial_401(client, predio):
    reuniao = predio.reuniao()
    predio.ata(reuniao, estado=models.EstadoAta.aprovada)

    assert client.get(f"/reunioes/{reuniao.id}/ata").status_code == 401


def test_ler_ata_com_a_base_de_dados_indisponivel_devolve_503(client, predio, monkeypatch):
    reuniao = predio.reuniao()
    predio.ata(reuniao, estado=models.EstadoAta.aprovada)

    def falhar(*_):
        raise OperationalError("SELECT", {}, Exception("ligação perdida"))

    monkeypatch.setattr(atas_router, "_ata_da_reuniao", falhar)
    resposta = _ler_ata(client, reuniao.id, predio.token_residente)

    assert resposta.status_code == 503
    assert resposta.json()["codigo"] == "servico_indisponivel"


# --- GET /reunioes?desde= com ata_aprovada_em --------------------------------


def test_lista_traz_ata_aprovada_em_so_para_a_ata_aprovada(client, predio):
    sem_ata = predio.reuniao(dias_atras=30)
    por_aprovar = predio.reuniao(dias_atras=20)
    aprovada = predio.reuniao(dias_atras=10)
    predio.ata(por_aprovar)
    ata = predio.ata(aprovada, estado=models.EstadoAta.aprovada)

    for token in (predio.token_residente, predio.token_admin):
        lista = _lista(client, token)
        assert lista[sem_ata.id]["ata_aprovada_em"] is None
        assert lista[por_aprovar.id]["ata_aprovada_em"] is None
        aprovada_em = datetime.fromisoformat(lista[aprovada.id]["ata_aprovada_em"])
        assert aprovada_em.tzinfo is not None
        assert abs(aprovada_em - ata.aprovada_em.replace(tzinfo=timezone.utc)) < timedelta(seconds=1)


def test_lista_sem_desde_tambem_traz_o_campo(client, predio):
    futura = predio.reuniao(dias_atras=-7)

    resposta = client.get("/reunioes", headers=_auth(predio.token_residente))

    assert resposta.status_code == 200
    [reuniao] = [r for r in resposta.json() if r["id"] == futura.id]
    assert reuniao["ata_aprovada_em"] is None


def test_aprovar_faz_a_reuniao_aparecer_em_desde_com_a_data_da_aprovacao(client, predio):
    ontem = datetime.now(timezone.utc) - timedelta(days=1)
    reuniao = predio.reuniao(atualizado_em=ontem)
    predio.ata(reuniao)
    desde = (datetime.now(timezone.utc) - timedelta(hours=1)).isoformat()

    antes = _lista(client, predio.token_residente, desde)
    ata = _aprovar(client, predio, reuniao.id)
    depois = _lista(client, predio.token_residente, desde)

    assert reuniao.id not in antes
    assert depois[reuniao.id]["ata_aprovada_em"] is not None
    assert datetime.fromisoformat(depois[reuniao.id]["ata_aprovada_em"]) == datetime.fromisoformat(
        ata["aprovada_em"]
    )


def test_lista_nao_traz_reunioes_nem_atas_de_outro_condominio(client, db, predio):
    outro = Predio(db)
    reuniao = outro.reuniao()
    outro.ata(reuniao, estado=models.EstadoAta.aprovada)

    assert reuniao.id not in _lista(client, predio.token_residente)


def test_lista_com_a_base_de_dados_indisponivel_devolve_503(client, predio, monkeypatch):
    def falhar(*_):
        raise OperationalError("SELECT", {}, Exception("ligação perdida"))

    monkeypatch.setattr(Query, "all", falhar)
    resposta = client.get("/reunioes", headers=_auth(predio.token_residente), params={"desde": EPOCA})

    assert resposta.status_code == 503
    assert resposta.json()["codigo"] == "servico_indisponivel"
