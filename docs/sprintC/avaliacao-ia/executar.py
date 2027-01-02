"""Executa as dez gravações na API e no Worker reais, em base de teste isolada.

Requer OPENAI_API_KEY no ambiente. Não lê nem grava a chave. Sem --ensaio-tts,
exige as referências humanas concluídas antes de contactar qualquer modelo.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import subprocess
import sys
from datetime import UTC, datetime, timedelta
from pathlib import Path
from tempfile import TemporaryDirectory
from time import monotonic

from validar import IDS, RAIZ, duracao_audio, validar_referencia

API = RAIZ.parents[2] / "DomusCast" / "api"
sys.path.insert(0, str(API))


def audios_formais() -> list[Path]:
    caminhos = []
    for id_ in IDS:
        referencia = json.loads((RAIZ / "referencias" / f"{id_}.json").read_text())
        erros = validar_referencia(id_, referencia, completo=True)
        if erros:
            raise ValueError("; ".join(erros))
        if datetime.fromisoformat(referencia["revisto_em"]) >= datetime.now(UTC):
            raise ValueError(f"{id_}: a revisão humana tem de preceder a execução")
        caminhos.append(RAIZ / referencia["audio"])
    return caminhos


def executar(caminhos: list[Path], saida: Path, ensaio: bool, ids: list[str] | None = None) -> None:
    from app import models
    from app.database import Base, get_db
    from app.main import app
    from app.routers import atas
    from app.security import gerar_token, hash_token
    from app.worker.openai_provider import (
        INSTRUCOES,
        MODELO_RASCUNHO,
        MODELO_TRANSCRICAO,
    )
    from app.worker.processor import processar_job, reservar_job
    from fastapi.testclient import TestClient
    from sqlalchemy import create_engine
    from sqlalchemy.orm import sessionmaker

    with TemporaryDirectory(prefix="domuscast-avaliacao-") as temp:
        temporaria = Path(temp)
        media = temporaria / "media"
        media.mkdir()
        engine = create_engine(f"sqlite:///{temporaria / 'avaliacao.db'}")
        sessoes = sessionmaker(bind=engine, autoflush=False)
        Base.metadata.create_all(engine)
        antigo_media = atas.MEDIA_ROOT
        atas.MEDIA_ROOT = media

        def db_pedido():
            with sessoes() as db:
                yield db

        app.dependency_overrides[get_db] = db_pedido
        try:
            with sessoes() as db:
                condominio = models.Condominio(nome="Avaliação fictícia", n_fracoes=1)
                db.add(condominio)
                db.flush()
                token = gerar_token()
                db.add(models.Administrador(condominio_id=condominio.id, nome="Avaliador",
                                            credencial_hash=hash_token(token)))
                fracao = models.Fracao(condominio_id=condominio.id, designacao="A")
                db.add(fracao)
                db.flush()
                token_residente = gerar_token()
                db.add(models.Identidade(fracao_id=fracao.id, nome="Residente fictício",
                                         credencial_hash=hash_token(token_residente)))
                db.commit()
                condominio_id = condominio.id
            cabecalhos = {"Authorization": f"Bearer {token}"}
            cabecalhos_residente = {"Authorization": f"Bearer {token_residente}"}
            with TestClient(app) as cliente:
                for id_, audio in zip(ids or IDS, caminhos, strict=True):
                    with sessoes() as db:
                        reuniao = models.Reuniao(
                            condominio_id=condominio_id,
                            data_hora=datetime.now(UTC) - timedelta(days=1),
                            local=f"Ensaio fictício {id_}",
                        )
                        db.add(reuniao)
                        db.commit()
                        reuniao_id = reuniao.id
                    avaliacao_em = datetime.now(UTC).isoformat()
                    with audio.open("rb") as ficheiro:
                        resposta = cliente.post(
                            f"/reunioes/{reuniao_id}/ata/audio", headers=cabecalhos,
                            files={"audio": (audio.name, ficheiro, "audio/mp4" if audio.suffix == ".m4a" else "application/octet-stream")},
                        )
                    if resposta.status_code != 202:
                        raise RuntimeError(f"{id_}: upload HTTP {resposta.status_code}")
                    inicio_processamento = monotonic()
                    job_id = reservar_job(sessoes)
                    if job_id is None:
                        raise RuntimeError(f"{id_}: job não encontrado")
                    processar_job(job_id, sessoes=sessoes, media_root=media)
                    consulta = cliente.get(f"/reunioes/{reuniao_id}/ata", headers=cabecalhos)
                    consulta.raise_for_status()
                    dados = consulta.json()
                    consulta_publica = cliente.get(f"/reunioes/{reuniao_id}/ata", headers=cabecalhos_residente)
                    sem_publicacao = consulta_publica.status_code == 404
                    registo = {
                        "id": id_, "tipo": "ensaio_tts" if ensaio else "avaliacao_formal",
                        "avaliacao_em": avaliacao_em,
                        "referencia_sha256": None if ensaio or id_ == "60" else hashlib.sha256(
                            (RAIZ / "referencias" / f"{id_}.json").read_bytes()).hexdigest(),
                        "estado": dados["estado"], "erro": dados.get("erro_transcricao"),
                        "transcricao": dados.get("transcricao"), "rascunho": dados.get("rascunho"),
                        "latencia_segundos": round(monotonic() - inicio_processamento, 3),
                        "sem_publicacao_antes_aprovacao": sem_publicacao,
                        "modelos": {"transcricao": MODELO_TRANSCRICAO, "rascunho": MODELO_RASCUNHO},
                        "prompt_sha256": hashlib.sha256(INSTRUCOES.encode()).hexdigest(),
                        "custo_real_usd": None,
                    }
                    destino = saida / f"{id_}.json"
                    destino.write_text(json.dumps(registo, ensure_ascii=False, indent=2) + "\n")
                    destino.chmod(0o600)
                    print(f"{id_}: {dados['estado']}; resultado privado em {destino}")
                    if dados["estado"] != "pendente_revisao":
                        raise RuntimeError(f"{id_}: Worker terminou em {dados['estado']}")
                    if not sem_publicacao:
                        raise RuntimeError(f"{id_}: rascunho visível ao residente antes da aprovação")
        finally:
            app.dependency_overrides.pop(get_db, None)
            atas.MEDIA_ROOT = antigo_media
            engine.dispose()


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--saida", type=Path, required=True)
    parser.add_argument("--ensaio-tts", action="store_true")
    parser.add_argument("--audio-60m", type=Path, help="gravação sintética de 60 minutos, executada após os dez casos")
    parser.add_argument("--apenas-audio-60m", type=Path, help="ensaio técnico isolado de um áudio sintético de 60 minutos")
    args = parser.parse_args()
    if args.audio_60m and args.apenas_audio_60m:
        parser.error("escolha apenas uma das opções de áudio de 60 minutos")
    if not os.getenv("OPENAI_API_KEY"):
        parser.error("OPENAI_API_KEY em falta no ambiente")
    try:
        if args.apenas_audio_60m:
            caminhos = [args.apenas_audio_60m]
            ids = ["60"]
        else:
            caminhos = ([RAIZ / "ensaios_tts" / "audios" / f"{id_}.m4a" for id_ in IDS]
                        if args.ensaio_tts else audios_formais())
            ids = IDS.copy()
        caminho_60m = args.apenas_audio_60m or args.audio_60m
        if caminho_60m:
            if not caminho_60m.is_file():
                parser.error("áudio de 60 minutos em falta")
            try:
                duracao_60m = duracao_audio(caminho_60m)
            except (subprocess.SubprocessError, ValueError) as exc:
                raise ValueError("não foi possível ler o áudio de 60 minutos") from exc
            if not 3540 <= duracao_60m <= 3660:
                parser.error("o áudio adicional deve ter 60 minutos (±1 minuto)")
            if args.audio_60m:
                caminhos.append(args.audio_60m)
                ids.append("60")
        if args.saida.exists() and any(args.saida.iterdir()):
            parser.error("a pasta de saída deve estar vazia para não misturar execuções")
        args.saida.mkdir(parents=True, mode=0o700, exist_ok=True)
        executar(caminhos, args.saida, args.ensaio_tts or bool(args.apenas_audio_60m), ids)
    except (OSError, ValueError, RuntimeError) as exc:
        print(f"Execução interrompida: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
