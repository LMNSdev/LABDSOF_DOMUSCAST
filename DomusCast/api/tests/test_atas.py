"""US-24: rever, editar e aprovar a ata.

A ata nasce na US-10. Estes testes criam-na diretamente na base de dados, no
estado em que o Worker a deixaria; a resposta tardia e a limpeza do áudio passam
pelo Worker da US-10 (`app/worker/processor.py`).

Critérios de aceitação:
1. Editar o texto do rascunho e consultar a transcrição.
2. A ata só é publicada depois de aprovada; uma resposta tardia da IA nunca a substitui.
3. A ata regista qual o administrador que a aprovou.
4. Após a aprovação apagam-se áudio, transcrição e rascunho.
"""

import json
from datetime import datetime, timedelta, timezone
from uuid import uuid4

import pytest
from sqlalchemy.exc import OperationalError

from app import models
from app.routers import atas as atas_router
from app.security import hash_token
from app.worker.processor import limpar_audios_aprovados, processar_job
from tests.conftest import TestingSession

TRANSCRICAO = "Ana: proponho reparar a entrada. Rui: concordo. Votação: aprovado por todos."
RASCUNHO = "Decisão: reparar a entrada. Prazo: por confirmar."
EDITADO = "Decisão: reparar a entrada até 31 de dezembro."

CAMPOS_ADMIN = {
    "id",
    "reuniao_id",
    "estado",
    "origem",
    "audio_guardado",
    "erro_transcricao",
    "tentativas",
    "proxima_tentativa_em",
    "transcricao",
    "rascunho",
    "texto_aprovado",
    "aprovada_em",
    "aprovada_por",
    "aprovada_por_nome",
}
CAMPOS_PUBLICOS = {"reuniao_id", "origem", "texto_aprovado", "aprovada_em"}
# Limite do texto da ata. Escrito à mão de propósito:
# mudar o limite em `schemas.py` tem de obrigar a mudar também este teste.
LIMITE_TEXTO = 20_000


# --- Dados de teste --------------------------------------------------------


def _condominio(db):
    condominio = models.Condominio(nome=f"Condomínio {uuid4().hex}", n_fracoes=1)
    db.add(condominio)
    db.flush()
    return condominio


def _admin(db, condominio, nome="Ana"):
    token = uuid4().hex
    admin = models.Administrador(
        condominio_id=condominio.id, nome=nome, credencial_hash=hash_token(token)
    )
    db.add(admin)
    db.commit()
    return admin, token


def _residente(db, condominio):
    fracao = models.Fracao(condominio_id=condominio.id, designacao="A")
    db.add(fracao)
    db.flush()
    token = uuid4().hex
    db.add(models.Identidade(fracao_id=fracao.id, nome="Rui", credencial_hash=hash_token(token)))
    db.commit()
    return token


def _reuniao(db, condominio):
    reuniao = models.Reuniao(
        condominio_id=condominio.id,
        data_hora=datetime.now(timezone.utc) - timedelta(days=1),
        local="Sala do condomínio",
    )
    db.add(reuniao)
    db.commit()
    return reuniao


def _ata(
    db,
    reuniao,
    estado=models.EstadoAta.pendente_revisao,
    transcricao=TRANSCRICAO,
    rascunho=RASCUNHO,
    audio_path="atas/assembleia.m4a",
    origem=models.OrigemAta.ia,
    **extra,
):
    """Uma ata tal como a US-10 a deixaria (por omissão, pronta para revisão)."""
    ata = models.Ata(
        reuniao_id=reuniao.id,
        estado=estado,
        origem=origem,
        transcricao=transcricao,
        rascunho=rascunho,
        audio_path=audio_path,
        **extra,
    )
    db.add(ata)
    db.commit()
    return ata


@pytest.fixture
def cenario(db):
    """Condomínio com administrador, residente e uma reunião ainda sem ata."""
    condominio = _condominio(db)
    admin, token_admin = _admin(db, condominio)
    token_residente = _residente(db, condominio)
    reuniao = _reuniao(db, condominio)

    class Cenario:
        pass

    c = Cenario()
    c.condominio, c.admin, c.reuniao = condominio, admin, reuniao
    c.token_admin, c.token_residente = token_admin, token_residente
    return c


@pytest.fixture
def media(tmp_path):
    """MEDIA_ROOT temporário, com o ficheiro de áudio que a US-10 teria guardado."""
    raiz = tmp_path / "media"
    (raiz / "atas").mkdir(parents=True)
    (raiz / "atas" / "assembleia.m4a").write_bytes(b"audio")
    return raiz


def _auth(token):
    return {"Authorization": f"Bearer {token}"}


def _get(client, reuniao_id, token):
    return client.get(f"/reunioes/{reuniao_id}/ata", headers=_auth(token))


def _put(client, reuniao_id, token, rascunho=EDITADO, anterior=RASCUNHO):
    """`anterior`: o rascunho que a app leu antes de editar (por omissão, o da IA)."""
    return client.put(
        f"/reunioes/{reuniao_id}/ata",
        headers=_auth(token),
        json={"rascunho": rascunho, "rascunho_anterior": anterior},
    )


def _aprovar(client, reuniao_id, token, rascunho=RASCUNHO):
    """`rascunho`: o texto que o administrador reviu (por omissão, o da IA)."""
    return client.post(
        f"/reunioes/{reuniao_id}/ata/aprovar", headers=_auth(token), json={"rascunho": rascunho}
    )


def _reuniao_alterada_ontem(db, reuniao):
    """Recua o `atualizado_em` da reunião, para os testes de `desde` não dependerem do relógio."""
    db.query(models.Reuniao).filter_by(id=reuniao.id).update(
        {"atualizado_em": datetime.now(timezone.utc) - timedelta(days=1)},
        synchronize_session=False,
    )
    db.commit()


def _lida(db, ata):
    """A ata como está gravada (sem valores em cache na sessão)."""
    db.expire_all()
    return db.get(models.Ata, ata.id)


def _ata_da(db, reuniao):
    return db.query(models.Ata).filter_by(reuniao_id=reuniao.id).one()


def _falhar_commit(db, monkeypatch):
    def falhar():
        raise OperationalError("COMMIT", {}, Exception("ligação perdida"))

    monkeypatch.setattr(db, "commit", falhar)


# --- GET /reunioes/{id}/ata (o que a US-24 acrescenta; o resto é da US-10) ----


def test_admin_consulta_transcricao_e_rascunho(client, db, cenario):
    _ata(db, cenario.reuniao)

    resposta = _get(client, cenario.reuniao.id, cenario.token_admin)

    assert resposta.status_code == 200
    dados = resposta.json()
    assert set(dados) == CAMPOS_ADMIN
    assert dados["reuniao_id"] == cenario.reuniao.id
    assert dados["estado"] == "pendente_revisao"
    assert dados["origem"] == "ia"
    assert dados["transcricao"] == TRANSCRICAO
    assert dados["rascunho"] == RASCUNHO
    assert dados["texto_aprovado"] is None
    assert dados["aprovada_em"] is None
    assert dados["aprovada_por"] is None


def test_residente_nao_ve_o_rascunho_por_aprovar(client, db, cenario):
    _ata(db, cenario.reuniao)

    resposta = _get(client, cenario.reuniao.id, cenario.token_residente)

    assert resposta.status_code == 404
    assert resposta.json()["codigo"] == "nao_encontrado"
    # Nem o rascunho nem a transcrição aparecem em lado nenhum da resposta.
    assert RASCUNHO not in resposta.text
    assert TRANSCRICAO not in resposta.text


# --- Autenticação ----------------------------------------------------------

@pytest.mark.parametrize(
    ("metodo", "sufixo", "corpo"),
    [
        ("put", "", {"rascunho": EDITADO, "rascunho_anterior": RASCUNHO}),
        ("post", "/aprovar", {"rascunho": RASCUNHO}),
    ],
)
@pytest.mark.parametrize("cabecalho", [None, "Bearer credencial-que-nao-existe"])
def test_sem_credencial_valida_devolve_401(client, db, cenario, metodo, sufixo, corpo, cabecalho):
    ata = _ata(db, cenario.reuniao)
    headers = {"Authorization": cabecalho} if cabecalho else {}

    resposta = client.request(
        metodo, f"/reunioes/{cenario.reuniao.id}/ata{sufixo}", headers=headers, json=corpo
    )

    assert resposta.status_code == 401
    assert resposta.json()["codigo"] == "nao_autenticado"
    assert _lida(db, ata).estado == models.EstadoAta.pendente_revisao


def test_administrador_removido_recebe_401(client, db, cenario):
    _ata(db, cenario.reuniao)
    cenario.admin.removido_em = datetime.now(timezone.utc)
    db.commit()

    assert _put(client, cenario.reuniao.id, cenario.token_admin).status_code == 401
    assert _aprovar(client, cenario.reuniao.id, cenario.token_admin).status_code == 401


# --- PUT /reunioes/{id}/ata ------------------------------------------------


def test_admin_edita_o_rascunho_sem_o_publicar(client, db, cenario):
    ata = _ata(db, cenario.reuniao)

    resposta = _put(client, cenario.reuniao.id, cenario.token_admin)

    assert resposta.status_code == 200
    dados = resposta.json()
    assert set(dados) == CAMPOS_ADMIN
    assert dados["rascunho"] == EDITADO
    assert dados["estado"] == "pendente_revisao"
    assert dados["texto_aprovado"] is None
    gravada = _lida(db, ata)
    assert gravada.rascunho == EDITADO
    assert gravada.transcricao == TRANSCRICAO  # continua disponível para consulta
    assert gravada.audio_path == "atas/assembleia.m4a"
    assert gravada.texto_aprovado is None


def test_rascunho_editado_continua_invisivel_ao_residente(client, db, cenario):
    _ata(db, cenario.reuniao)
    _put(client, cenario.reuniao.id, cenario.token_admin)

    resposta = _get(client, cenario.reuniao.id, cenario.token_residente)

    assert resposta.status_code == 404
    assert EDITADO not in resposta.text


def test_editar_varias_vezes_guarda_a_ultima_versao(client, db, cenario):
    ata = _ata(db, cenario.reuniao)

    _put(client, cenario.reuniao.id, cenario.token_admin, "Versão 1")
    _put(client, cenario.reuniao.id, cenario.token_admin, "Versão 2", anterior="Versão 1")

    assert _lida(db, ata).rascunho == "Versão 2"


def test_rascunho_e_guardado_sem_espacos_nas_pontas_e_com_quebras_de_linha(client, db, cenario):
    ata = _ata(db, cenario.reuniao)

    _put(client, cenario.reuniao.id, cenario.token_admin, "  \nLinha 1\n\nLinha 2\n  ")

    assert _lida(db, ata).rascunho == "Linha 1\n\nLinha 2"


def test_rascunho_com_o_limite_exato_e_aceite(client, db, cenario):
    ata = _ata(db, cenario.reuniao)
    texto = "á" * LIMITE_TEXTO  # caracteres, não bytes

    resposta = _put(client, cenario.reuniao.id, cenario.token_admin, texto)

    assert resposta.status_code == 200
    assert _lida(db, ata).rascunho == texto


@pytest.mark.parametrize(
    "corpo",
    [
        {"rascunho": "", "rascunho_anterior": RASCUNHO},
        {"rascunho": "   \n  ", "rascunho_anterior": RASCUNHO},
        {"rascunho": "x" * (LIMITE_TEXTO + 1), "rascunho_anterior": RASCUNHO},
        {"rascunho": None, "rascunho_anterior": RASCUNHO},
        {"rascunho": 123, "rascunho_anterior": RASCUNHO},
        {},
        # Sem o texto em que se baseou, a API não sabe se apagaria o de outro administrador.
        {"rascunho": EDITADO},
        {"rascunho": EDITADO, "rascunho_anterior": None},
        # campos extra são recusados
        {"rascunho": EDITADO, "rascunho_anterior": RASCUNHO, "estado": "aprovada"},
        {"rascunho": EDITADO, "rascunho_anterior": RASCUNHO, "texto_aprovado": "publicar já"},
    ],
)
def test_rascunho_invalido_devolve_422_e_nao_altera_a_ata(client, db, cenario, corpo):
    ata = _ata(db, cenario.reuniao)

    resposta = client.put(
        f"/reunioes/{cenario.reuniao.id}/ata", headers=_auth(cenario.token_admin), json=corpo
    )

    assert resposta.status_code == 422
    assert resposta.json()["codigo"] == "dados_invalidos"
    gravada = _lida(db, ata)
    assert gravada.rascunho == RASCUNHO
    assert gravada.estado == models.EstadoAta.pendente_revisao


def test_residente_nao_pode_editar(client, db, cenario):
    ata = _ata(db, cenario.reuniao)

    resposta = _put(client, cenario.reuniao.id, cenario.token_residente)

    assert resposta.status_code == 403
    assert resposta.json()["codigo"] == "sem_permissao"
    assert _lida(db, ata).rascunho == RASCUNHO


def test_editar_ata_de_outro_condominio_devolve_404(client, db, cenario):
    reuniao_alheia = _reuniao(db, _condominio(db))
    ata_alheia = _ata(db, reuniao_alheia)

    resposta = _put(client, reuniao_alheia.id, cenario.token_admin)

    assert resposta.status_code == 404
    assert resposta.json()["codigo"] == "nao_encontrado"
    assert _lida(db, ata_alheia).rascunho == RASCUNHO


@pytest.mark.parametrize(
    ("estado", "codigo"),
    [
        (models.EstadoAta.aprovada, "ata_ja_aprovada"),
        (models.EstadoAta.a_transcrever, "ata_em_processamento"),
    ],
)
def test_editar_fora_de_revisao_devolve_409(client, db, cenario, estado, codigo):
    ata = _ata(db, cenario.reuniao, estado=estado, rascunho=None, texto_aprovado=None)

    resposta = _put(client, cenario.reuniao.id, cenario.token_admin)

    assert resposta.status_code == 409
    assert resposta.json()["codigo"] == codigo
    gravada = _lida(db, ata)
    assert gravada.estado == estado
    assert gravada.rascunho is None


def test_editar_depois_de_aprovar_nao_altera_o_texto_publicado(client, db, cenario):
    ata = _ata(db, cenario.reuniao)
    _aprovar(client, cenario.reuniao.id, cenario.token_admin)

    resposta = _put(client, cenario.reuniao.id, cenario.token_admin, "Outra versão")

    assert resposta.status_code == 409
    assert resposta.json()["codigo"] == "ata_ja_aprovada"
    gravada = _lida(db, ata)
    assert gravada.texto_aprovado == RASCUNHO
    assert gravada.rascunho is None


def test_ata_aprovada_entre_a_leitura_e_a_escrita_nao_volta_a_ter_rascunho(
    client, db, cenario, monkeypatch
):
    """Corrida: outro pedido aprova a ata depois de o PUT a ler e antes de escrever."""
    ata = _ata(db, cenario.reuniao)
    ler = atas_router._ata_da_reuniao

    def ler_e_aprovar_noutro_pedido(*args):
        lida = ler(*args)
        db.query(models.Ata).filter_by(id=lida.id).update(
            {"estado": models.EstadoAta.aprovada, "texto_aprovado": RASCUNHO, "rascunho": None},
            synchronize_session=False,
        )
        db.commit()
        return lida

    monkeypatch.setattr(atas_router, "_ata_da_reuniao", ler_e_aprovar_noutro_pedido)

    resposta = _put(client, cenario.reuniao.id, cenario.token_admin)

    assert resposta.status_code == 409
    assert resposta.json()["codigo"] == "ata_ja_aprovada"
    gravada = _lida(db, ata)
    assert gravada.rascunho is None
    assert gravada.texto_aprovado == RASCUNHO


# --- Dois administradores (US-19): ninguém apaga nem publica o que não viu ---


def test_guardar_sobre_o_texto_de_outro_administrador_devolve_409_e_nao_o_apaga(
    client, db, cenario
):
    _, token_segundo = _admin(db, cenario.condominio, nome="Rita")
    ata = _ata(db, cenario.reuniao)
    # Os dois leram o rascunho da IA; a Rita guarda primeiro.
    assert _put(client, cenario.reuniao.id, token_segundo, EDITADO).status_code == 200

    resposta = _put(client, cenario.reuniao.id, cenario.token_admin, "Texto da Ana")

    assert resposta.status_code == 409
    assert resposta.json()["codigo"] == "ata_alterada"
    assert _lida(db, ata).rascunho == EDITADO


def test_guardar_depois_de_reler_o_texto_do_outro_administrador_funciona(client, db, cenario):
    _, token_segundo = _admin(db, cenario.condominio, nome="Rita")
    ata = _ata(db, cenario.reuniao)
    _put(client, cenario.reuniao.id, token_segundo, EDITADO)

    resposta = _put(client, cenario.reuniao.id, cenario.token_admin, "Texto da Ana", anterior=EDITADO)

    assert resposta.status_code == 200
    assert _lida(db, ata).rascunho == "Texto da Ana"


def test_guardar_compara_o_texto_anterior_sem_strip(client, db, cenario):
    """O rascunho da IA pode ter espaços ou quebras de linha no fim, e conta tal como está."""
    com_espacos = RASCUNHO + "\n\n"
    ata = _ata(db, cenario.reuniao, rascunho=com_espacos)

    sem_espacos = _put(client, cenario.reuniao.id, cenario.token_admin, anterior=RASCUNHO)
    exato = _put(client, cenario.reuniao.id, cenario.token_admin, anterior=com_espacos)

    assert sem_espacos.status_code == 409
    assert sem_espacos.json()["codigo"] == "ata_alterada"
    assert exato.status_code == 200
    assert _lida(db, ata).rascunho == EDITADO


def test_guardar_ata_pendente_sem_rascunho_com_anterior_vazio(client, db, cenario):
    ata = _ata(db, cenario.reuniao, rascunho=None)

    resposta = _put(client, cenario.reuniao.id, cenario.token_admin, anterior="")

    assert resposta.status_code == 200
    assert _lida(db, ata).rascunho == EDITADO


def test_rascunho_guardado_acima_do_limite_pode_ser_encurtado(client, db, cenario):
    """Revisão do PR: um rascunho gerado antes de o Worker aplicar o limite não pode
    ficar bloqueado. O texto anterior só serve para comparar e não tem limite."""
    longo = "x" * (LIMITE_TEXTO + 1)
    ata = _ata(db, cenario.reuniao, rascunho=longo)

    resposta = _put(client, cenario.reuniao.id, cenario.token_admin, EDITADO, anterior=longo)

    assert resposta.status_code == 200
    assert _lida(db, ata).rascunho == EDITADO


def test_aprovar_texto_alterado_por_outro_administrador_devolve_409_e_nao_publica(
    client, db, cenario, media
):
    """Cenário da revisão: a Ana aprova sem alterações o texto que leu; entretanto a Rita
    guardou outro. Publicar o da Rita em nome da Ana seria publicar um texto que ela não viu."""
    _, token_segundo = _admin(db, cenario.condominio, nome="Rita")
    ata = _ata(db, cenario.reuniao)
    _put(client, cenario.reuniao.id, token_segundo, EDITADO)
    _reuniao_alterada_ontem(db, cenario.reuniao)
    desde = datetime.now(timezone.utc) - timedelta(hours=1)

    resposta = _aprovar(client, cenario.reuniao.id, cenario.token_admin, rascunho=RASCUNHO)

    assert resposta.status_code == 409
    assert resposta.json()["codigo"] == "ata_alterada"
    gravada = _lida(db, ata)
    assert gravada.estado == models.EstadoAta.pendente_revisao
    assert gravada.rascunho == EDITADO
    assert gravada.texto_aprovado is None
    assert gravada.aprovada_por is None
    assert gravada.transcricao == TRANSCRICAO
    assert (media / "atas" / "assembleia.m4a").exists()
    alteradas = client.get(
        "/reunioes", params={"desde": desde.isoformat()}, headers=_auth(cenario.token_admin)
    )
    assert alteradas.json() == []


def test_aprovar_o_texto_do_outro_administrador_depois_de_o_rever(client, db, cenario, media):
    _, token_segundo = _admin(db, cenario.condominio, nome="Rita")
    ata = _ata(db, cenario.reuniao)
    _put(client, cenario.reuniao.id, token_segundo, EDITADO)

    resposta = _aprovar(client, cenario.reuniao.id, cenario.token_admin, rascunho=EDITADO)

    assert resposta.status_code == 200
    gravada = _lida(db, ata)
    assert gravada.texto_aprovado == EDITADO
    assert gravada.aprovada_por == cenario.admin.id


def test_aprovar_rascunho_da_ia_com_espacos_no_fim(client, db, cenario, media):
    com_quebra = RASCUNHO + "\n"
    ata = _ata(db, cenario.reuniao, rascunho=com_quebra)

    resposta = _aprovar(client, cenario.reuniao.id, cenario.token_admin, rascunho=com_quebra)

    assert resposta.status_code == 200
    assert _lida(db, ata).estado == models.EstadoAta.aprovada


def test_put_base_de_dados_indisponivel_devolve_503_e_nao_altera(client, db, cenario, monkeypatch):
    ata = _ata(db, cenario.reuniao)
    _falhar_commit(db, monkeypatch)

    resposta = _put(client, cenario.reuniao.id, cenario.token_admin)

    assert resposta.status_code == 503
    assert resposta.json()["codigo"] == "servico_indisponivel"
    monkeypatch.undo()
    assert _lida(db, ata).rascunho == RASCUNHO


# --- US-25: ata manual (PUT sem ata ou com a transcrição falhada) ----------


def _ata_falhada(db, reuniao):
    """Uma ata cuja transcrição falhou (US-10): o áudio continua guardado."""
    return _ata(
        db,
        reuniao,
        estado=models.EstadoAta.falhou_transcricao,
        transcricao=None,
        rascunho=None,
    )


def test_sem_ata_o_admin_cria_uma_ata_manual_por_publicar(client, db, cenario):
    resposta = _put(client, cenario.reuniao.id, cenario.token_admin)

    assert resposta.status_code == 200
    dados = resposta.json()
    assert set(dados) == CAMPOS_ADMIN
    assert dados["origem"] == "manual"
    assert dados["estado"] == "pendente_revisao"
    assert dados["rascunho"] == EDITADO
    assert dados["transcricao"] is None
    assert dados["texto_aprovado"] is None
    assert dados["audio_guardado"] is False
    gravada = _ata_da(db, cenario.reuniao)
    assert gravada.origem == models.OrigemAta.manual
    assert gravada.audio_path is None
    # Guardar não publica: o residente continua sem ata.
    assert _get(client, cenario.reuniao.id, cenario.token_residente).status_code == 404


def test_ata_manual_segue_o_fluxo_de_aprovacao_sem_rascunho_de_ia(client, db, cenario, media):
    """Critérios 1 e 2: escrever, editar e aprovar, como na US-24."""
    _put(client, cenario.reuniao.id, cenario.token_admin, "Primeira versão", anterior="")
    assert _put(client, cenario.reuniao.id, cenario.token_admin, anterior="Primeira versão").status_code == 200

    resposta = _aprovar(client, cenario.reuniao.id, cenario.token_admin, EDITADO)

    assert resposta.status_code == 200
    assert resposta.json()["origem"] == "manual"
    assert resposta.json()["texto_aprovado"] == EDITADO
    assert resposta.json()["aprovada_por"] == cenario.admin.id
    publica = _get(client, cenario.reuniao.id, cenario.token_residente)
    assert publica.status_code == 200
    assert publica.json()["texto_aprovado"] == EDITADO
    assert publica.json()["origem"] == "manual"
    assert db.query(models.Ata).filter_by(reuniao_id=cenario.reuniao.id).count() == 1


def test_ata_manual_em_reuniao_futura_devolve_409(client, db, cenario):
    """Como o upload do áudio (US-10): a ata só existe depois da assembleia."""
    cenario.reuniao.data_hora = datetime.now(timezone.utc) + timedelta(days=1)
    db.commit()

    resposta = _put(client, cenario.reuniao.id, cenario.token_admin)

    assert resposta.status_code == 409
    assert resposta.json()["codigo"] == "reuniao_futura"
    assert db.query(models.Ata).filter_by(reuniao_id=cenario.reuniao.id).count() == 0


def test_transcricao_falhada_passa_a_ata_manual_e_guarda_o_audio(client, db, cenario, media):
    ata = _ata_falhada(db, cenario.reuniao)

    resposta = _put(client, cenario.reuniao.id, cenario.token_admin, anterior="")

    assert resposta.status_code == 200
    assert resposta.json()["origem"] == "manual"
    assert resposta.json()["estado"] == "pendente_revisao"
    assert resposta.json()["transcricao"] is None
    assert resposta.json()["audio_guardado"] is True
    gravada = _lida(db, ata)
    assert gravada.rascunho == EDITADO
    assert gravada.audio_path == "atas/assembleia.m4a"
    assert (media / "atas" / "assembleia.m4a").exists()


def test_ata_manual_de_transcricao_falhada_ja_nao_volta_a_transcrever(client, db, cenario, media):
    """Depois de passar a manual, "Tentar transcrição novamente" (US-10) é recusado."""
    _ata_falhada(db, cenario.reuniao)
    _put(client, cenario.reuniao.id, cenario.token_admin, anterior="")

    resposta = client.post(
        f"/reunioes/{cenario.reuniao.id}/ata/repetir", headers=_auth(cenario.token_admin)
    )

    assert resposta.status_code == 409
    assert resposta.json()["codigo"] == "ata_nao_falhou"
    assert _ata_da(db, cenario.reuniao).origem == models.OrigemAta.manual


def test_aprovar_ata_manual_de_transcricao_falhada_e_o_worker_apaga_o_audio(
    client, db, cenario, media
):
    """US-10: o áudio é apagado depois da aprovação, também quando a ata é manual."""
    ata = _ata_falhada(db, cenario.reuniao)
    _put(client, cenario.reuniao.id, cenario.token_admin, anterior="")

    resposta = _aprovar(client, cenario.reuniao.id, cenario.token_admin, EDITADO)
    limpar_audios_aprovados(TestingSession, media)

    assert resposta.status_code == 200
    assert resposta.json()["origem"] == "manual"
    assert _lida(db, ata).audio_path is None
    assert not (media / "atas" / "assembleia.m4a").exists()


def test_editar_rascunho_de_ia_mantem_a_origem_ia(client, db, cenario):
    """Um rascunho de IA editado continua a ser uma ata assistida por IA (US-24)."""
    ata = _ata(db, cenario.reuniao)

    resposta = _put(client, cenario.reuniao.id, cenario.token_admin, "Texto reescrito")

    assert resposta.status_code == 200
    assert resposta.json()["origem"] == "ia"
    gravada = _lida(db, ata)
    assert gravada.origem == models.OrigemAta.ia
    assert gravada.transcricao == TRANSCRICAO


def test_residente_nao_cria_ata_manual(client, db, cenario):
    resposta = _put(client, cenario.reuniao.id, cenario.token_residente)

    assert resposta.status_code == 403
    assert resposta.json()["codigo"] == "sem_permissao"
    assert db.query(models.Ata).filter_by(reuniao_id=cenario.reuniao.id).count() == 0


def test_criar_ata_manual_noutro_condominio_devolve_404(client, db, cenario):
    reuniao_alheia = _reuniao(db, _condominio(db))

    resposta = _put(client, reuniao_alheia.id, cenario.token_admin)

    assert resposta.status_code == 404
    assert resposta.json()["codigo"] == "nao_encontrado"
    assert db.query(models.Ata).filter_by(reuniao_id=reuniao_alheia.id).count() == 0


@pytest.mark.parametrize(
    "corpo",
    [
        {"rascunho": "   ", "rascunho_anterior": ""},
        {"rascunho": "x" * (LIMITE_TEXTO + 1), "rascunho_anterior": ""},
    ],
)
def test_ata_manual_invalida_devolve_422_e_nao_cria_ata(client, db, cenario, corpo):
    resposta = client.put(
        f"/reunioes/{cenario.reuniao.id}/ata", headers=_auth(cenario.token_admin), json=corpo
    )

    assert resposta.status_code == 422
    assert db.query(models.Ata).filter_by(reuniao_id=cenario.reuniao.id).count() == 0


def test_criar_ata_manual_com_base_de_dados_indisponivel_devolve_503(
    client, db, cenario, monkeypatch
):
    """Ecrã 4 do wireframe: o erro não cria nada; o texto fica no editor da app."""
    _falhar_commit(db, monkeypatch)

    resposta = _put(client, cenario.reuniao.id, cenario.token_admin)

    assert resposta.status_code == 503
    assert resposta.json()["codigo"] == "servico_indisponivel"
    monkeypatch.undo()
    db.rollback()
    assert db.query(models.Ata).filter_by(reuniao_id=cenario.reuniao.id).count() == 0


@pytest.mark.parametrize(
    ("estado", "origem", "rascunho", "codigo"),
    [
        # O upload da US-10 chegou primeiro: a transcrição está em curso.
        (models.EstadoAta.a_transcrever, models.OrigemAta.ia, None, "ata_em_processamento"),
        # Outro administrador criou a ata manual primeiro: o texto dele não é apagado
        # (US-24, `ata_alterada`); a app recarrega e mostra-o.
        (models.EstadoAta.pendente_revisao, models.OrigemAta.manual, "Texto da Rita", "ata_alterada"),
    ],
)
def test_ata_criada_por_outro_pedido_antes_do_insert(
    client, db, cenario, monkeypatch, estado, origem, rascunho, codigo
):
    """Corrida: o PUT leu a reunião sem ata, mas outro pedido criou-a antes do INSERT."""
    existente = _ata(db, cenario.reuniao, estado=estado, origem=origem, rascunho=rascunho)
    ler = atas_router._ata_da_reuniao
    leituras = []

    def primeira_leitura_sem_ata(*args):
        # A primeira leitura é anterior ao outro pedido; as seguintes já veem a ata.
        leituras.append(args)
        return None if len(leituras) == 1 else ler(*args)

    monkeypatch.setattr(atas_router, "_ata_da_reuniao", primeira_leitura_sem_ata)

    # A app não tinha ata: o texto anterior é vazio.
    resposta = _put(client, cenario.reuniao.id, cenario.token_admin, anterior="")

    assert resposta.status_code == 409
    assert resposta.json()["codigo"] == codigo
    assert db.query(models.Ata).filter_by(reuniao_id=cenario.reuniao.id).count() == 1
    gravada = _lida(db, existente)
    assert gravada.origem == origem
    assert gravada.rascunho == rascunho


def test_dois_administradores_a_passar_a_mesma_ata_falhada_a_manual(client, db, cenario, media):
    """A Rita converte primeiro; a Ana, que também leu a ata falhada, não apaga o texto dela."""
    _, token_segundo = _admin(db, cenario.condominio, nome="Rita")
    ata = _ata_falhada(db, cenario.reuniao)
    assert _put(client, cenario.reuniao.id, token_segundo, "Texto da Rita", anterior="").status_code == 200

    resposta = _put(client, cenario.reuniao.id, cenario.token_admin, "Texto da Ana", anterior="")

    assert resposta.status_code == 409
    assert resposta.json()["codigo"] == "ata_alterada"
    gravada = _lida(db, ata)
    assert gravada.rascunho == "Texto da Rita"
    assert gravada.origem == models.OrigemAta.manual


def test_ata_falhada_com_rascunho_antigo_compara_o_texto_anterior(client, db, cenario, media):
    """Uma ata falhada pode ainda ter o rascunho de uma tentativa anterior (áudio reenviado):
    a app envia-o como anterior, tal como o recebeu."""
    ata = _ata(
        db, cenario.reuniao, estado=models.EstadoAta.falhou_transcricao, transcricao=None
    )

    desatualizado = _put(client, cenario.reuniao.id, cenario.token_admin, anterior="")
    certo = _put(client, cenario.reuniao.id, cenario.token_admin, anterior=RASCUNHO)

    assert desatualizado.status_code == 409
    assert desatualizado.json()["codigo"] == "ata_alterada"
    assert certo.status_code == 200
    gravada = _lida(db, ata)
    assert gravada.rascunho == EDITADO
    assert gravada.origem == models.OrigemAta.manual


def test_audio_reenviado_entre_a_leitura_e_a_escrita_nao_passa_a_manual(
    client, db, cenario, monkeypatch
):
    """Corrida: a ata falhada volta a `a_transcrever` (reenvio do áudio, US-10) antes do UPDATE."""
    ata = _ata_falhada(db, cenario.reuniao)
    ler = atas_router._ata_da_reuniao

    def ler_e_reenviar_o_audio(*args):
        lida = ler(*args)
        db.query(models.Ata).filter_by(id=lida.id).update(
            {"estado": models.EstadoAta.a_transcrever}, synchronize_session=False
        )
        db.commit()
        return lida

    monkeypatch.setattr(atas_router, "_ata_da_reuniao", ler_e_reenviar_o_audio)

    resposta = _put(client, cenario.reuniao.id, cenario.token_admin)

    assert resposta.status_code == 409
    assert resposta.json()["codigo"] == "ata_em_processamento"
    gravada = _lida(db, ata)
    assert gravada.estado == models.EstadoAta.a_transcrever
    assert gravada.origem == models.OrigemAta.ia
    assert gravada.rascunho is None


# --- POST /reunioes/{id}/ata/aprovar ---------------------------------------


def test_aprovar_publica_o_rascunho_e_regista_quem_aprovou(client, db, cenario, media):
    ata = _ata(db, cenario.reuniao)
    antes = datetime.now(timezone.utc)

    resposta = _aprovar(client, cenario.reuniao.id, cenario.token_admin)

    assert resposta.status_code == 200
    dados = resposta.json()
    assert set(dados) == CAMPOS_ADMIN
    assert dados["estado"] == "aprovada"
    assert dados["texto_aprovado"] == RASCUNHO
    assert dados["aprovada_por"] == cenario.admin.id
    aprovada_em = datetime.fromisoformat(dados["aprovada_em"])
    assert antes - timedelta(seconds=1) <= aprovada_em <= datetime.now(timezone.utc)
    gravada = _lida(db, ata)
    assert gravada.estado == models.EstadoAta.aprovada
    assert gravada.texto_aprovado == RASCUNHO
    assert gravada.aprovada_por == cenario.admin.id
    assert gravada.aprovada_em is not None


def test_aprovar_avanca_o_atualizado_em_da_reuniao(client, db, cenario, media):
    """8.4: a app só vê a aprovação com `GET /reunioes?desde=` se a reunião mudar."""
    _ata(db, cenario.reuniao)
    _reuniao_alterada_ontem(db, cenario.reuniao)
    # Uma hora de folga: o `atualizado_em` vem do relógio da base de dados.
    desde = datetime.now(timezone.utc) - timedelta(hours=1)

    assert _aprovar(client, cenario.reuniao.id, cenario.token_admin).status_code == 200

    alteradas = client.get(
        "/reunioes", params={"desde": desde.isoformat()}, headers=_auth(cenario.token_admin)
    )
    assert alteradas.status_code == 200
    assert [r["id"] for r in alteradas.json()] == [cenario.reuniao.id]


def test_aprovar_sem_sucesso_nao_altera_a_reuniao(client, db, cenario, media):
    _ata(db, cenario.reuniao, estado=models.EstadoAta.aprovada)
    _reuniao_alterada_ontem(db, cenario.reuniao)
    desde = datetime.now(timezone.utc) - timedelta(hours=1)

    assert _aprovar(client, cenario.reuniao.id, cenario.token_admin).status_code == 409

    alteradas = client.get(
        "/reunioes", params={"desde": desde.isoformat()}, headers=_auth(cenario.token_admin)
    )
    assert alteradas.json() == []


def test_aprovar_apaga_transcricao_e_rascunho_e_o_worker_apaga_o_audio(
    client, db, cenario, media
):
    """A transcrição e o rascunho saem logo; o áudio sai na volta seguinte do Worker.

    O Worker apaga o ficheiro e só depois limpa `audio_path`, para retomar a limpeza
    depois de um crash (US-10).
    """
    ata = _ata(db, cenario.reuniao)
    ficheiro = media / "atas" / "assembleia.m4a"
    assert ficheiro.exists()

    resposta = _aprovar(client, cenario.reuniao.id, cenario.token_admin)

    assert resposta.status_code == 200
    assert resposta.json()["transcricao"] is None
    assert resposta.json()["rascunho"] is None
    assert resposta.json()["audio_guardado"] is True
    gravada = _lida(db, ata)
    assert gravada.transcricao is None
    assert gravada.rascunho is None
    assert gravada.audio_path == "atas/assembleia.m4a"

    limpar_audios_aprovados(TestingSession, media)

    gravada = _lida(db, ata)
    assert gravada.audio_path is None
    assert gravada.audio_sha256 is None
    assert gravada.texto_aprovado == RASCUNHO
    assert not ficheiro.exists()
    assert _get(client, cenario.reuniao.id, cenario.token_admin).json()["audio_guardado"] is False


def test_editar_e_aprovar_publica_o_texto_editado_ao_residente(client, db, cenario, media):
    _ata(db, cenario.reuniao)

    assert _put(client, cenario.reuniao.id, cenario.token_admin).status_code == 200
    assert _aprovar(client, cenario.reuniao.id, cenario.token_admin, EDITADO).status_code == 200
    resposta = _get(client, cenario.reuniao.id, cenario.token_residente)

    assert resposta.status_code == 200
    assert set(resposta.json()) == CAMPOS_PUBLICOS  # sem transcrição, rascunho nem quem aprovou
    assert resposta.json()["texto_aprovado"] == EDITADO
    assert resposta.json()["origem"] == "ia"
    assert RASCUNHO not in resposta.text


@pytest.mark.parametrize("token", ["token_admin", "token_residente"])
def test_ata_manual_publicada_indica_a_origem(client, db, cenario, token):
    """US-25, critério 3: a origem chega à app nas duas vistas, também depois de publicada."""
    _ata(
        db,
        cenario.reuniao,
        estado=models.EstadoAta.aprovada,
        origem=models.OrigemAta.manual,
        transcricao=None,
        rascunho=None,
        audio_path=None,
        texto_aprovado=EDITADO,
        aprovada_em=datetime.now(timezone.utc),
    )

    resposta = _get(client, cenario.reuniao.id, getattr(cenario, token))

    assert resposta.status_code == 200
    assert resposta.json()["origem"] == "manual"


def test_aprovacao_regista_o_administrador_que_aprovou_e_nao_outro(client, db, cenario, media):
    """Com dois administradores (US-19), fica registado o que fez o pedido."""
    segundo, token_segundo = _admin(db, cenario.condominio, nome="Rita")
    ata = _ata(db, cenario.reuniao)

    _aprovar(client, cenario.reuniao.id, token_segundo)

    assert _lida(db, ata).aprovada_por == segundo.id


def test_aprovar_duas_vezes_devolve_409_e_mantem_a_primeira(client, db, cenario, media):
    segundo, token_segundo = _admin(db, cenario.condominio, nome="Rita")
    ata = _ata(db, cenario.reuniao)
    primeira = _aprovar(client, cenario.reuniao.id, cenario.token_admin).json()

    resposta = _aprovar(client, cenario.reuniao.id, token_segundo)

    assert resposta.status_code == 409
    assert resposta.json()["codigo"] == "ata_ja_aprovada"
    gravada = _lida(db, ata)
    assert gravada.aprovada_por == cenario.admin.id
    assert gravada.texto_aprovado == primeira["texto_aprovado"]


def test_aprovacao_em_simultaneo_so_a_primeira_conta(client, db, cenario, media, monkeypatch):
    """Corrida: outro administrador aprova depois de este pedido ler a ata."""
    segundo, _ = _admin(db, cenario.condominio, nome="Rita")
    ata = _ata(db, cenario.reuniao)
    ler = atas_router._ata_do_admin

    def ler_e_aprovar_noutro_pedido(*args):
        lida = ler(*args)
        db.query(models.Ata).filter_by(id=lida.id).update(
            {
                "estado": models.EstadoAta.aprovada,
                "texto_aprovado": "Texto do outro administrador",
                "rascunho": None,
                "aprovada_por": segundo.id,
            },
            synchronize_session=False,
        )
        db.commit()
        return lida

    monkeypatch.setattr(atas_router, "_ata_do_admin", ler_e_aprovar_noutro_pedido)

    resposta = _aprovar(client, cenario.reuniao.id, cenario.token_admin)

    assert resposta.status_code == 409
    assert resposta.json()["codigo"] == "ata_ja_aprovada"
    gravada = _lida(db, ata)
    assert gravada.aprovada_por == segundo.id
    assert gravada.texto_aprovado == "Texto do outro administrador"


@pytest.mark.parametrize(
    ("estado", "rascunho", "codigo"),
    [
        (models.EstadoAta.a_transcrever, None, "ata_em_processamento"),
        (models.EstadoAta.falhou_transcricao, None, "ata_sem_rascunho"),
        (models.EstadoAta.pendente_revisao, None, "ata_sem_rascunho"),
        (models.EstadoAta.pendente_revisao, "", "ata_sem_rascunho"),
        (models.EstadoAta.pendente_revisao, "   ", "ata_sem_rascunho"),
        # Com um rascunho antigo ainda gravado (ex.: áudio reenviado), o estado decide.
        (models.EstadoAta.a_transcrever, RASCUNHO, "ata_em_processamento"),
        (models.EstadoAta.falhou_transcricao, RASCUNHO, "ata_sem_rascunho"),
    ],
)
def test_aprovar_sem_rascunho_pronto_devolve_409_e_preserva_o_audio(
    client, db, cenario, media, estado, rascunho, codigo
):
    ata = _ata(db, cenario.reuniao, estado=estado, rascunho=rascunho)

    resposta = _aprovar(client, cenario.reuniao.id, cenario.token_admin)

    assert resposta.status_code == 409
    assert resposta.json()["codigo"] == codigo
    gravada = _lida(db, ata)
    assert gravada.estado == estado
    assert gravada.texto_aprovado is None
    assert gravada.aprovada_por is None
    assert gravada.audio_path == "atas/assembleia.m4a"
    assert (media / "atas" / "assembleia.m4a").exists()


def test_ata_aprovada_com_rascunho_residual_nao_e_reaprovada(client, db, cenario, media):
    ata = _ata(
        db,
        cenario.reuniao,
        estado=models.EstadoAta.aprovada,
        texto_aprovado=EDITADO,
        aprovada_por=cenario.admin.id,
    )
    segundo, token_segundo = _admin(db, cenario.condominio, nome="Rita")

    resposta = _aprovar(client, cenario.reuniao.id, token_segundo)

    assert resposta.status_code == 409
    assert resposta.json()["codigo"] == "ata_ja_aprovada"
    gravada = _lida(db, ata)
    assert gravada.texto_aprovado == EDITADO
    assert gravada.aprovada_por == cenario.admin.id


def test_residente_nao_pode_aprovar(client, db, cenario, media):
    ata = _ata(db, cenario.reuniao)

    resposta = _aprovar(client, cenario.reuniao.id, cenario.token_residente)

    assert resposta.status_code == 403
    assert resposta.json()["codigo"] == "sem_permissao"
    assert _lida(db, ata).estado == models.EstadoAta.pendente_revisao
    assert (media / "atas" / "assembleia.m4a").exists()


def test_aprovar_ata_de_outro_condominio_devolve_404(client, db, cenario, media):
    reuniao_alheia = _reuniao(db, _condominio(db))
    ata_alheia = _ata(db, reuniao_alheia)

    resposta = _aprovar(client, reuniao_alheia.id, cenario.token_admin)

    assert resposta.status_code == 404
    assert resposta.json()["codigo"] == "nao_encontrado"
    assert _lida(db, ata_alheia).estado == models.EstadoAta.pendente_revisao
    assert (media / "atas" / "assembleia.m4a").exists()


def test_aprovar_reuniao_sem_ata_devolve_404(client, cenario):
    resposta = _aprovar(client, cenario.reuniao.id, cenario.token_admin)

    assert resposta.status_code == 404
    assert resposta.json()["codigo"] == "nao_encontrado"


@pytest.mark.parametrize(
    "corpo",
    [
        None,
        {},
        {"rascunho": None},
        {"rascunho": RASCUNHO, "texto_aprovado": "Texto nunca revisto"},
        {"texto_aprovado": "Texto nunca revisto"},
    ],
)
def test_aprovar_sem_o_texto_revisto_ou_com_campos_extra_devolve_422(
    client, db, cenario, media, corpo
):
    ata = _ata(db, cenario.reuniao)

    resposta = client.post(
        f"/reunioes/{cenario.reuniao.id}/ata/aprovar", headers=_auth(cenario.token_admin), json=corpo
    )

    assert resposta.status_code == 422
    gravada = _lida(db, ata)
    assert gravada.estado == models.EstadoAta.pendente_revisao
    assert gravada.texto_aprovado is None


def test_aprovar_publica_o_rascunho_guardado_e_nao_um_texto_enviado(client, db, cenario, media):
    """O corpo só confirma o que foi revisto: um texto diferente do guardado nunca é publicado."""
    ata = _ata(db, cenario.reuniao)

    resposta = _aprovar(client, cenario.reuniao.id, cenario.token_admin, "Texto nunca revisto")

    assert resposta.status_code == 409
    assert resposta.json()["codigo"] == "ata_alterada"
    gravada = _lida(db, ata)
    assert gravada.texto_aprovado is None
    assert gravada.rascunho == RASCUNHO


def test_aprovar_falha_na_base_de_dados_devolve_503_e_preserva_tudo(
    client, db, cenario, media, monkeypatch
):
    ata = _ata(db, cenario.reuniao)
    _falhar_commit(db, monkeypatch)

    resposta = _aprovar(client, cenario.reuniao.id, cenario.token_admin)

    assert resposta.status_code == 503
    assert resposta.json()["codigo"] == "servico_indisponivel"
    monkeypatch.undo()
    gravada = _lida(db, ata)
    assert gravada.estado == models.EstadoAta.pendente_revisao
    assert gravada.rascunho == RASCUNHO
    assert gravada.transcricao == TRANSCRICAO
    assert gravada.texto_aprovado is None
    assert (media / "atas" / "assembleia.m4a").exists()


# ---------------------------------------------------------------------------
# Resposta tardia do Worker (critério 2)
# ---------------------------------------------------------------------------


class _IaTardia:
    """Provider da IA que responde depois de o administrador já ter tratado a ata."""

    def transcrever(self, _caminho):
        return "Transcrição tardia"

    def gerar_rascunho(self, _transcricao):
        return "Rascunho tardio"

    def close(self):
        pass


def _resposta_tardia(db, ata, media):
    """O job de transcrição da ata acaba agora, com a ata já noutro estado."""
    job = models.Job(
        tipo=atas_router.JOB_TRANSCRICAO,
        chave_idempotencia=atas_router.chave_job(ata.id),
        payload=json.dumps({"ata_id": ata.id}),
        estado=models.EstadoJob.em_curso,
        tentativas=1,
    )
    db.add(job)
    db.commit()
    processar_job(job.id, _IaTardia(), TestingSession, media)
    db.expire_all()
    return db.get(models.Job, job.id)


def test_resposta_tardia_da_ia_nao_substitui_ata_aprovada(client, db, cenario, media):
    ata = _ata(db, cenario.reuniao)
    _put(client, cenario.reuniao.id, cenario.token_admin)
    _aprovar(client, cenario.reuniao.id, cenario.token_admin, EDITADO)

    job = _resposta_tardia(db, ata, media)

    assert job.estado == models.EstadoJob.concluido
    gravada = _lida(db, ata)
    assert gravada.estado == models.EstadoAta.aprovada
    assert gravada.texto_aprovado == EDITADO
    assert gravada.rascunho is None
    assert gravada.transcricao is None
    resposta = _get(client, cenario.reuniao.id, cenario.token_residente)
    assert resposta.json()["texto_aprovado"] == EDITADO


def test_resposta_tardia_da_ia_nao_apaga_a_edicao_do_administrador(client, db, cenario, media):
    ata = _ata(db, cenario.reuniao)
    _put(client, cenario.reuniao.id, cenario.token_admin)

    _resposta_tardia(db, ata, media)

    gravada = _lida(db, ata)
    assert gravada.estado == models.EstadoAta.pendente_revisao
    assert gravada.rascunho == EDITADO
    assert gravada.transcricao == TRANSCRICAO


# ---------------------------------------------------------------------------
# Modelo de dados (migração 0009 da US-10)
# ---------------------------------------------------------------------------


def test_uma_reuniao_so_pode_ter_uma_ata(db, cenario):
    from sqlalchemy.exc import IntegrityError

    _ata(db, cenario.reuniao)
    db.add(models.Ata(reuniao_id=cenario.reuniao.id, estado=models.EstadoAta.a_transcrever))

    with pytest.raises(IntegrityError):
        db.commit()
    db.rollback()
