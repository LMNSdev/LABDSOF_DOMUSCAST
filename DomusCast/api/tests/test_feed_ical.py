"""US-29: feed iCal do condomínio (link, regenerar e feed .ics)."""

import json
import logging
from datetime import datetime, timedelta, timezone
from urllib.parse import parse_qs, urlparse
from uuid import uuid4

import pytest
from icalendar import Calendar
from sqlalchemy.exc import OperationalError

from app import feed_ical, models, rate_limit
from app.routers.feed_ical import JANELA_S
from app.observabilidade import log as log_api
from app.security import hash_token

SEGREDO = "segredo-de-teste-com-mais-de-32-caracteres"


@pytest.fixture(autouse=True)
def configurar(monkeypatch):
    monkeypatch.setenv(feed_ical.VARIAVEL_SEGREDO, SEGREDO)
    rate_limit.reset()
    yield
    rate_limit.reset()


def _condominio(db, nome=None):
    condominio = models.Condominio(nome=nome or f"Condomínio {uuid4().hex}", n_fracoes=1)
    db.add(condominio)
    db.flush()
    return condominio


def _admin(db, condominio):
    credencial = uuid4().hex
    db.add(
        models.Administrador(
            condominio_id=condominio.id, nome="Ana", credencial_hash=hash_token(credencial)
        )
    )
    db.commit()
    return credencial


def _residente(db, condominio, nome="Rui"):
    fracao = models.Fracao(condominio_id=condominio.id, designacao="A")
    db.add(fracao)
    db.flush()
    credencial = uuid4().hex
    db.add(
        models.Identidade(
            fracao_id=fracao.id,
            nome=nome,
            nome_normalizado=nome.lower(),
            credencial_hash=hash_token(credencial),
        )
    )
    db.commit()
    return credencial


def _reuniao(db, condominio, data_hora, local="Sala do condomínio", estado="pendente"):
    reuniao = models.Reuniao(
        condominio_id=condominio.id,
        data_hora=data_hora,
        local=local,
        estado_sync=models.EstadoSyncReuniao(estado),
    )
    db.add(reuniao)
    db.commit()
    return reuniao


def _auth(credencial):
    return {"Authorization": f"Bearer {credencial}"}


def _link(client, credencial):
    r = client.get("/calendario", headers=_auth(credencial))
    assert r.status_code == 200, r.text
    return r.json()["url"]


def _caminho(url):
    """O TestClient pede pelo caminho e query, como uma app de calendário pediria pelo URL."""
    partes = urlparse(url)
    return f"{partes.path}?{partes.query}"


def _token(url):
    return parse_qs(urlparse(url).query)["token"][0]


def _eventos(resposta):
    cal = Calendar.from_ical(resposta.content)
    return [c for c in cal.walk("VEVENT")]


def _futuro(dias=7):
    return (datetime.now(timezone.utc) + timedelta(days=dias)).replace(microsecond=0)


# --- Link de subscrição --------------------------------------------------------


def test_admin_e_residente_veem_o_mesmo_link(client, db):
    condominio = _condominio(db)
    admin = _admin(db, condominio)
    residente = _residente(db, condominio)

    url_admin = _link(client, admin)
    url_residente = _link(client, residente)

    assert url_admin == url_residente
    partes = urlparse(url_admin)
    assert partes.path == f"/condominios/{condominio.id}/calendario.ics"
    assert len(_token(url_admin)) == 43


def test_link_e_o_mesmo_em_pedidos_seguidos(client, db):
    """O token é derivado da versão: o link pode ser mostrado sempre."""
    condominio = _condominio(db)
    admin = _admin(db, condominio)
    assert _link(client, admin) == _link(client, admin)


def test_resposta_do_link_so_tem_o_url(client, db):
    condominio = _condominio(db)
    admin = _admin(db, condominio)
    r = client.get("/calendario", headers=_auth(admin))
    assert set(r.json()) == {"url"}


def test_link_sem_credencial_devolve_401(client, db):
    r = client.get("/calendario")
    assert r.status_code == 401
    assert r.json()["codigo"] == "nao_autenticado"


@pytest.mark.parametrize("papel", ["admin", "residente"])
def test_o_condominio_vem_da_credencial(client, db, papel):
    """Cada um só recebe o link do seu condomínio; o pedido não diz qual é.

    Assim as sessões de residente criadas antes da US-29, que não guardam o
    condomínio, também obtêm o link.
    """
    meu = _condominio(db)
    outro = _condominio(db)
    _admin(db, outro)
    credencial = _admin(db, meu) if papel == "admin" else _residente(db, meu)

    url = _link(client, credencial)

    assert urlparse(url).path == f"/condominios/{meu.id}/calendario.ics"


def test_token_nao_fica_guardado_na_base_de_dados(client, db):
    condominio = _condominio(db)
    admin = _admin(db, condominio)
    token = _token(_link(client, admin))
    db.refresh(condominio)
    valores = [str(getattr(condominio, c.name)) for c in models.Condominio.__table__.columns]
    assert all(token not in v for v in valores)
    assert condominio.calendario_token_versao == 1


# --- Regenerar ----------------------------------------------------------------


def test_regenerar_devolve_novo_link_e_o_anterior_deixa_de_funcionar(client, db):
    condominio = _condominio(db)
    admin = _admin(db, condominio)
    antigo = _link(client, admin)

    r = client.post("/calendario/regenerar", headers=_auth(admin))

    assert r.status_code == 200
    novo = r.json()["url"]
    assert novo != antigo
    assert _link(client, admin) == novo
    assert client.get(_caminho(novo)).status_code == 200
    antigo_resposta = client.get(_caminho(antigo))
    assert antigo_resposta.status_code == 404
    assert antigo_resposta.json()["codigo"] == "nao_encontrado"


def test_regenerar_incrementa_a_versao(client, db):
    condominio = _condominio(db)
    admin = _admin(db, condominio)
    for _ in range(2):
        client.post("/calendario/regenerar", headers=_auth(admin))
    db.refresh(condominio)
    assert condominio.calendario_token_versao == 3


def test_residente_nao_regenera(client, db):
    condominio = _condominio(db)
    _admin(db, condominio)
    residente = _residente(db, condominio)
    antes = _link(client, residente)

    r = client.post("/calendario/regenerar", headers=_auth(residente))

    assert r.status_code == 403
    assert _link(client, residente) == antes


def test_regenerar_so_muda_o_condominio_do_admin(client, db):
    meu = _condominio(db)
    outro = _condominio(db)
    admin = _admin(db, meu)
    admin_outro = _admin(db, outro)
    link_outro = _link(client, admin_outro)

    assert client.post("/calendario/regenerar", headers=_auth(admin)).status_code == 200

    db.refresh(outro)
    assert outro.calendario_token_versao == 1
    assert client.get(_caminho(link_outro)).status_code == 200


def test_regenerar_sem_credencial_devolve_401(client, db):
    assert client.post("/calendario/regenerar").status_code == 401


# --- Residente removido (US-23) ---------------------------------------------------


def test_remover_um_residente_regenera_o_link(client, db):
    """O residente removido podia ter guardado o link: deixa de ver as reuniões."""
    condominio = _condominio(db)
    admin = _admin(db, condominio)
    residente = _residente(db, condominio)
    antigo = _link(client, residente)
    identidade = (
        db.query(models.Identidade).filter(models.Identidade.credencial_hash == hash_token(residente)).one()
    )

    r = client.delete(f"/identidades/{identidade.id}", headers=_auth(admin))

    assert r.status_code == 204
    assert client.get(_caminho(antigo)).status_code == 404
    novo = _link(client, admin)
    assert novo != antigo
    assert client.get(_caminho(novo)).status_code == 200


def test_remocao_recusada_nao_regenera_o_link(client, db):
    condominio = _condominio(db)
    admin = _admin(db, condominio)
    antes = _link(client, admin)

    assert client.delete("/identidades/999999", headers=_auth(admin)).status_code == 404

    assert _link(client, admin) == antes


# --- Feed .ics ----------------------------------------------------------------


def test_feed_e_um_icalendar_valido_com_as_reunioes(client, db):
    condominio = _condominio(db)
    admin = _admin(db, condominio)
    inicio = datetime(2030, 11, 25, 19, 0, tzinfo=timezone.utc)
    reuniao = _reuniao(db, condominio, inicio, "Garagem, piso -1")

    r = client.get(_caminho(_link(client, admin)))

    assert r.status_code == 200
    assert r.headers["content-type"].startswith("text/calendar")
    assert "private" in r.headers["cache-control"]
    cal = Calendar.from_ical(r.content)
    assert cal["VERSION"] == "2.0"
    assert cal["PRODID"]
    eventos = list(cal.walk("VEVENT"))
    assert len(eventos) == 1
    evento = eventos[0]
    assert str(evento["UID"]) == f"reuniao-{reuniao.id}@domuscast"
    assert str(evento["SUMMARY"]) == "Assembleia de condóminos"
    assert str(evento["LOCATION"]) == "Garagem, piso -1"
    assert evento.decoded("DTSTART") == inicio
    assert evento.decoded("DTEND") == inicio + timedelta(hours=2)
    assert evento["SEQUENCE"] == 0
    assert "LAST-MODIFIED" in evento and "DTSTAMP" in evento


def test_dtstamp_e_last_modified_sao_a_ultima_alteracao_da_reuniao(client, db):
    """Sem METHOD, o DTSTAMP é a última revisão (RFC 5545, 3.8.7.2): `atualizado_em` (US-28).

    Com o DTSTAMP fixo na criação, o Apple Calendar e o Outlook podiam ignorar
    uma alteração do mesmo UID.
    """
    condominio = _condominio(db)
    admin = _admin(db, condominio)
    reuniao = _reuniao(db, condominio, _futuro())
    criado = datetime(2026, 11, 20, 10, 0, tzinfo=timezone.utc)
    alterado = datetime(2026, 11, 21, 9, 30, tzinfo=timezone.utc)
    reuniao.criado_em = criado
    reuniao.atualizado_em = alterado
    db.commit()

    evento = _eventos(client.get(_caminho(_link(client, admin))))[0]

    assert evento.decoded("LAST-MODIFIED") == alterado
    assert evento.decoded("DTSTAMP") == alterado
    assert evento.decoded("DTSTAMP") != criado


def test_horas_vao_em_utc_com_sufixo_z(client, db):
    """Sem fuso, a app de calendário leria a hora como hora local de quem subscreve."""
    condominio = _condominio(db)
    admin = _admin(db, condominio)
    # 19:00 em Lisboa no verão (UTC+1) são 18:00 UTC; agendada pela API, como na app.
    lisboa_verao = timezone(timedelta(hours=1))
    r = client.post(
        "/reunioes",
        headers={**_auth(admin), "Idempotency-Key": "feed-verao"},
        json={"data_hora": datetime(2030, 7, 1, 19, 0, tzinfo=lisboa_verao).isoformat(), "local": "Sala"},
    )
    assert r.status_code == 201

    texto = client.get(_caminho(_link(client, admin))).text

    assert "DTSTART:20300701T180000Z" in texto
    assert "DTEND:20300701T200000Z" in texto
    assert "\r\n" in texto
    assert "REFRESH-INTERVAL;VALUE=DURATION:PT1H" in texto
    assert "X-PUBLISHED-TTL:PT1H" in texto


def test_evento_so_tem_data_hora_local_e_titulo(client, db):
    """TM-08: sem nomes, frações, estado da publicação nem texto da ata."""
    condominio = _condominio(db, nome="Prédio das Flores")
    admin = _admin(db, condominio)
    _residente(db, condominio, nome="Marta Silva")
    _reuniao(db, condominio, _futuro())

    r = client.get(_caminho(_link(client, admin)))

    evento = _eventos(r)[0]
    campos = set(evento.keys())
    permitidos = {"UID", "DTSTAMP", "LAST-MODIFIED", "SEQUENCE", "DTSTART", "DTEND", "SUMMARY"}
    assert campos <= permitidos | {"LOCATION"}
    for proibido in ("Marta", "Ana", "Prédio das Flores", "pendente", "Fração"):
        assert proibido not in r.text


def test_reunioes_pendentes_sincronizadas_e_alternativas_aparecem(client, db):
    """O feed é o fallback da US-28: qualquer estado_sync entra."""
    condominio = _condominio(db)
    admin = _admin(db, condominio)
    for i, estado in enumerate(["pendente", "sincronizada", "alternativo"]):
        _reuniao(db, condominio, _futuro(i + 1), estado=estado)

    eventos = _eventos(client.get(_caminho(_link(client, admin))))

    assert len(eventos) == 3


def test_uid_e_estavel_entre_pedidos(client, db):
    condominio = _condominio(db)
    admin = _admin(db, condominio)
    _reuniao(db, condominio, _futuro(3))
    _reuniao(db, condominio, _futuro(10))
    caminho = _caminho(_link(client, admin))

    primeiro = [str(e["UID"]) for e in _eventos(client.get(caminho))]
    segundo = [str(e["UID"]) for e in _eventos(client.get(caminho))]

    assert primeiro == segundo
    assert len(set(primeiro)) == 2


def test_inclui_ultimos_12_meses_e_exclui_mais_antigas(client, db):
    condominio = _condominio(db)
    admin = _admin(db, condominio)
    agora = datetime.now(timezone.utc).replace(microsecond=0)
    recente = _reuniao(db, condominio, agora - timedelta(days=300))
    _reuniao(db, condominio, agora - timedelta(days=400))
    futura = _reuniao(db, condominio, agora + timedelta(days=30))

    eventos = _eventos(client.get(_caminho(_link(client, admin))))

    assert [str(e["UID"]) for e in eventos] == [
        f"reuniao-{recente.id}@domuscast",
        f"reuniao-{futura.id}@domuscast",
    ]


def test_feed_vazio_e_valido(client, db):
    condominio = _condominio(db)
    admin = _admin(db, condominio)
    r = client.get(_caminho(_link(client, admin)))
    assert r.status_code == 200
    assert _eventos(r) == []


def test_feed_nao_mostra_reunioes_de_outro_condominio(client, db):
    meu = _condominio(db)
    outro = _condominio(db)
    admin = _admin(db, meu)
    _reuniao(db, outro, _futuro())
    assert _eventos(client.get(_caminho(_link(client, admin)))) == []


def test_feed_nao_precisa_de_credencial(client, db):
    condominio = _condominio(db)
    admin = _admin(db, condominio)
    caminho = _caminho(_link(client, admin))
    assert client.get(caminho, headers={}).status_code == 200


@pytest.mark.parametrize(
    "query",
    ["", "?token=", "?token=invalido", "?outro=1"],
    ids=["sem-query", "token-vazio", "token-invalido", "sem-token"],
)
def test_token_em_falta_ou_invalido_devolve_404(client, db, query):
    condominio = _condominio(db)
    r = client.get(f"/condominios/{condominio.id}/calendario.ics{query}")
    assert r.status_code == 404
    assert r.json()["codigo"] == "nao_encontrado"


def test_token_de_outro_condominio_devolve_404(client, db):
    meu = _condominio(db)
    outro = _condominio(db)
    admin = _admin(db, meu)
    token = _token(_link(client, admin))
    r = client.get(f"/condominios/{outro.id}/calendario.ics?token={token}")
    assert r.status_code == 404


@pytest.mark.parametrize(
    "condominio_id",
    ["999999", "abc", "%C2%B2", "%D9%A3", "1" * 20],
    ids=["inexistente", "texto", "expoente", "digito-arabe", "demasiado-grande"],
)
def test_condominio_inexistente_tem_o_mesmo_404(client, db, condominio_id):
    """Não revela se o condomínio existe (TM-01): mesma resposta que um token inválido.

    "²" e "٣" passam no `str.isdigit()`, mas o `int()` recusa o primeiro (era um 500)
    e converte o segundo; um número com 20 dígitos não cabe num INTEGER.
    """
    r = client.get(f"/condominios/{condominio_id}/calendario.ics?token=qualquer")
    assert r.status_code == 404
    assert r.json()["mensagem"] == "Calendário não encontrado."


def test_limite_de_tokens_invalidos_por_ip_devolve_429(client, db):
    condominio = _condominio(db)
    for _ in range(20):
        r = client.get(f"/condominios/{condominio.id}/calendario.ics?token=errado")
        assert r.status_code == 404
    r = client.get(f"/condominios/{condominio.id}/calendario.ics?token=errado")
    assert r.status_code == 429
    assert r.json()["codigo"] == "limite_pedidos"


def test_token_valido_nunca_recebe_429(client, db):
    """Google e Outlook pedem os feeds de poucos IPs: links antigos não bloqueiam os válidos."""
    condominio = _condominio(db)
    admin = _admin(db, condominio)
    caminho = _caminho(_link(client, admin))
    for _ in range(25):
        client.get(f"/condominios/{condominio.id}/calendario.ics?token=antigo")

    assert client.get(f"/condominios/{condominio.id}/calendario.ics?token=antigo").status_code == 429
    for _ in range(30):
        assert client.get(caminho).status_code == 200


def test_pedidos_validos_nao_contam_para_o_limite(client, db):
    condominio = _condominio(db)
    admin = _admin(db, condominio)
    caminho = _caminho(_link(client, admin))
    for _ in range(30):
        client.get(caminho)
    assert client.get(f"/condominios/{condominio.id}/calendario.ics?token=x").status_code == 404


# --- Segredo e base de dados ----------------------------------------------------


@pytest.mark.parametrize("valor", [None, "", "curto"])
def test_sem_segredo_as_rotas_devolvem_503(client, db, monkeypatch, valor):
    condominio = _condominio(db)
    admin = _admin(db, condominio)
    if valor is None:
        monkeypatch.delenv(feed_ical.VARIAVEL_SEGREDO, raising=False)
    else:
        monkeypatch.setenv(feed_ical.VARIAVEL_SEGREDO, valor)

    assert client.get("/calendario", headers=_auth(admin)).status_code == 503
    assert client.post("/calendario/regenerar", headers=_auth(admin)).status_code == 503
    r = client.get(f"/condominios/{condominio.id}/calendario.ics?token=x")
    assert r.status_code == 503
    assert r.json()["codigo"] == "servico_indisponivel"


def test_mudar_o_segredo_invalida_os_links(client, db, monkeypatch):
    condominio = _condominio(db)
    admin = _admin(db, condominio)
    caminho = _caminho(_link(client, admin))
    monkeypatch.setenv(feed_ical.VARIAVEL_SEGREDO, "outro-segredo-tambem-com-mais-de-32-carac")
    assert client.get(caminho).status_code == 404


def test_base_de_dados_indisponivel_no_feed_devolve_503(client, db, monkeypatch):
    condominio = _condominio(db)
    admin = _admin(db, condominio)
    caminho = _caminho(_link(client, admin))

    def falhar(*_args, **_kwargs):
        raise OperationalError("SELECT", {}, Exception("ligação perdida"))

    monkeypatch.setattr(db, "get", falhar)
    r = client.get(caminho)
    assert r.status_code == 503
    assert r.headers["retry-after"] == "5"


def test_base_de_dados_indisponivel_ao_regenerar_devolve_503(client, db, monkeypatch):
    condominio = _condominio(db)
    admin = _admin(db, condominio)

    def falhar(*_args, **_kwargs):
        raise OperationalError("UPDATE", {}, Exception("ligação perdida"))

    monkeypatch.setattr(db, "commit", falhar)
    r = client.post("/calendario/regenerar", headers=_auth(admin))
    assert r.status_code == 503


# --- Token fora dos logs (TM-08) --------------------------------------------------


@pytest.fixture
def linhas_de_log():
    """Linhas JSON que a API escreve no log durante o teste (T-07)."""

    class Recolha(logging.Handler):
        def __init__(self):
            super().__init__()
            self.linhas = []

        def emit(self, registo):
            self.linhas.append(json.loads(self.format(registo)))

    recolha = Recolha()
    recolha.setFormatter(log_api.handlers[0].formatter)
    log_api.addHandler(recolha)
    yield recolha.linhas
    log_api.removeHandler(recolha)


@pytest.mark.parametrize("valido", [True, False])
def test_token_nao_aparece_no_log_do_pedido_ao_feed(client, db, linhas_de_log, valido):
    """O access log do uvicorn está desligado e a linha do T-07 só tem o modelo da rota."""
    condominio = _condominio(db)
    admin = _admin(db, condominio)
    url = _link(client, admin)
    token = _token(url) if valido else "token-errado-que-nao-pode-aparecer"

    r = client.get(f"/condominios/{condominio.id}/calendario.ics?token={token}")

    assert r.status_code == (200 if valido else 404)
    linha = linhas_de_log[-1]
    assert linha["rota"] == "/condominios/{condominio_id}/calendario.ics"
    assert linha["status"] == r.status_code
    assert token not in json.dumps(linha)


# --- Limite por IP: memória limitada ----------------------------------------------


class _PedidoFalso:
    def __init__(self, ip):
        self.client = type("Cliente", (), {"host": ip})()


def test_chaves_do_limite_sao_apagadas_depois_da_janela(client, db, monkeypatch):
    """Cada IP com um token inválido cria uma chave; não podem ficar para sempre."""
    agora = [1000.0]
    monkeypatch.setattr(rate_limit.time, "monotonic", lambda: agora[0])
    condominio = _condominio(db)

    client.get(f"/condominios/{condominio.id}/calendario.ics?token=errado")
    assert any(c.startswith("calendario_token_invalido:") for c in rate_limit._pedidos)

    agora[0] += JANELA_S + rate_limit.INTERVALO_LIMPEZA_S + 1
    rate_limit.verificar(_PedidoFalso("10.0.0.2"), "outra", 5, 60)

    assert not any(c.startswith("calendario_token_invalido:") for c in rate_limit._pedidos)


def test_limpeza_mantem_as_chaves_dentro_da_janela(client, db, monkeypatch):
    agora = [1000.0]
    monkeypatch.setattr(rate_limit.time, "monotonic", lambda: agora[0])
    condominio = _condominio(db)
    for _ in range(20):
        client.get(f"/condominios/{condominio.id}/calendario.ics?token=errado")

    agora[0] += rate_limit.INTERVALO_LIMPEZA_S + 1
    rate_limit.verificar(_PedidoFalso("10.0.0.2"), "outra", 5, 60)

    assert client.get(f"/condominios/{condominio.id}/calendario.ics?token=errado").status_code == 429
