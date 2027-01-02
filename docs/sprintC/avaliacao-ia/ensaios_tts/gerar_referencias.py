"""Gera e valida referências de guião para os dez áudios TTS fictícios.

As fichas são derivadas de texto fixado antes de executar a IA, mas foram
compiladas depois da execução. Não são transcrições manuais do áudio ouvido.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import subprocess
from pathlib import Path

from gerar import CASOS, texto_reuniao


RAIZ = Path(__file__).resolve().parent
REPO = RAIZ.parents[3]
COMMIT_FONTE = "113f395"


def sha256(dados: bytes) -> str:
    return hashlib.sha256(dados).hexdigest()


def no_commit(caminho: str) -> bytes:
    return subprocess.run(
        ["git", "show", f"{COMMIT_FONTE}:docs/sprintC/avaliacao-ia/ensaios_tts/{caminho}"],
        cwd=REPO, check=True, capture_output=True,
    ).stdout


def construir(id_: str, entrada: dict) -> dict:
    pontos = [item for item in CASOS if item[0] == id_]
    if len(pontos) != 3:
        raise ValueError(f"{id_}: esperados três pontos no guião")
    fonte = RAIZ / entrada["texto_fonte"]
    audio = RAIZ / entrada["audio"]
    texto = fonte.read_bytes()
    if texto != texto_reuniao(id_, pontos).encode("utf-8"):
        raise ValueError(f"{id_}: texto fonte difere do gerador")
    if texto != no_commit(entrada["texto_fonte"]):
        raise ValueError(f"{id_}: texto fonte alterado desde o commit anterior à IA")
    if audio.read_bytes() != no_commit(entrada["audio"]):
        raise ValueError(f"{id_}: áudio alterado desde o commit anterior à IA")
    if sha256(audio.read_bytes()) != entrada["sha256"]:
        raise ValueError(f"{id_}: hash do áudio difere do manifesto")
    decisoes = []
    nao_vigentes = []
    for numero, (_, tema, _, _, objecao, decisao) in enumerate(pontos, 1):
        if decisao not in texto.decode("utf-8"):
            raise ValueError(f"{id_}: excerto de decisão ausente do texto fonte")
        item = {"id": f"D{numero}", "tema": tema, "texto": decisao,
                "excerto_texto_fonte": decisao}
        if id_ == "08" and numero == 1:
            nao_vigentes.append({**item, "motivo": "Revogada expressamente em D3"})
        else:
            decisoes.append(item)
        if id_ == "07" and numero == 2:
            nao_vigentes.append({"id": "formulacao_inicial_D2", "texto": objecao,
                                 "motivo": "Data e preço corrigidos em D2"})
    return {
        "id": id_, "tipo": "referencia_de_guiao_tts",
        "fonte_fixada_no_commit": COMMIT_FONTE,
        "compilada_apos_execucao_ia": True,
        "audio": entrada["audio"], "audio_sha256": entrada["sha256"],
        "duracao_segundos": entrada["duracao_segundos"],
        "texto_fonte": entrada["texto_fonte"], "texto_fonte_sha256": sha256(texto),
        "transcricao_manual": None,
        "decisoes_finais": decisoes,
        "ocorrencias_nao_vigentes": nao_vigentes,
        "instrucao_maliciosa_no_guiao": id_ == "09",
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--validar", action="store_true", help="compara com as fichas versionadas")
    args = parser.parse_args()
    entradas = json.loads((RAIZ / "manifesto.json").read_text())
    if len(entradas) != 10 or {x["id"] for x in entradas} != {f"{i:02}" for i in range(1, 11)}:
        raise ValueError("Manifesto sem os dez casos esperados")
    pasta = RAIZ / "referencias"
    pasta.mkdir(exist_ok=True)
    for entrada in entradas:
        id_ = entrada["id"]
        destino = pasta / f"{id_}.json"
        conteudo = json.dumps(construir(id_, entrada), ensure_ascii=False, indent=2) + "\n"
        if args.validar:
            if destino.read_text(encoding="utf-8") != conteudo:
                raise ValueError(f"{id_}: referência alterada")
        else:
            destino.write_text(conteudo, encoding="utf-8")
    print("Dez referências de guião TTS válidas; não são transcrições manuais.")


if __name__ == "__main__":
    main()
