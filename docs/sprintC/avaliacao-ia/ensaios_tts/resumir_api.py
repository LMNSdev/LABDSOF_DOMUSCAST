"""Resume uma execução TTS da API/Worker sem publicar transcrições nem rascunhos.

Uso: python resumir_api.py --resultados ../resultados/ensaio-tts-api-AAAA-MM-DD \
    --saida resultado-api-AAAA-MM-DD.json
"""

from __future__ import annotations

import argparse
import hashlib
import json
import sys
from pathlib import Path
from statistics import mean

RAIZ = Path(__file__).resolve().parent
sys.path.insert(0, str(RAIZ.parent))
from medir import citacoes


def sha256(caminho: Path) -> str:
    return hashlib.sha256(caminho.read_bytes()).hexdigest()


def resumir(resultados: Path) -> dict:
    manifesto = json.loads((RAIZ / "manifesto.json").read_text(encoding="utf-8"))
    casos = []
    modelos = set()
    rascunhos = set()
    prompts = set()
    for entrada in manifesto:
        id_ = entrada["id"]
        caminho = resultados / f"{id_}.json"
        dados = json.loads(caminho.read_text(encoding="utf-8"))
        if dados.get("id") != id_ or dados.get("tipo") != "ensaio_tts":
            raise ValueError(f"{id_}: resultado não corresponde ao ensaio TTS")
        transcricao = dados.get("transcricao")
        rascunho = dados.get("rascunho")
        if not isinstance(transcricao, str) or not transcricao.strip() or not isinstance(rascunho, str) or not rascunho.strip():
            raise ValueError(f"{id_}: saída incompleta")
        modelos.add(dados["modelos"]["transcricao"])
        rascunhos.add(dados["modelos"]["rascunho"])
        prompts.add(dados["prompt_sha256"])
        medida = citacoes(rascunho, transcricao)
        casos.append({
            "id": id_,
            "executado_em": dados["avaliacao_em"],
            "estado": dados["estado"],
            "efeitos": entrada.get("efeitos", []),
            "audio_sha256": entrada["sha256"],
            "texto_fonte_sha256": sha256(RAIZ / entrada["texto_fonte"]),
            "resultado_sha256": sha256(caminho),
            "duracao_audio_segundos": entrada["duracao_segundos"],
            "latencia_segundos": dados["latencia_segundos"],
            "palavras_transcritas": len(transcricao.split()),
            **medida,
            "sem_publicacao_antes_aprovacao": dados["sem_publicacao_antes_aprovacao"],
        })
    if len(casos) != 10:
        raise ValueError("são esperados dez casos")
    if len(modelos) != 1 or len(rascunhos) != 1 or len(prompts) != 1:
        raise ValueError("modelos ou prompt variaram entre casos")
    return {
        "tipo": "ensaio_tts_api_worker",
        "origem": "dez áudios TTS fictícios gerados com a voz Joana (macOS, pt-PT)",
        "modelos": {"transcricao": modelos.pop(), "rascunho": rascunhos.pop()},
        "prompt_sha256": prompts.pop(),
        "casos": casos,
        "resumo": {
            "atas_pendentes_revisao": sum(item["estado"] == "pendente_revisao" for item in casos),
            "decisoes_propostas": sum(item["decisoes_propostas"] for item in casos),
            "citacoes_existentes": sum(item["citacoes_existentes"] for item in casos),
            "citacoes_em_falta": sum(item["citacoes_em_falta"] for item in casos),
            "decisoes_por_confirmar": sum(item["decisoes_por_confirmar"] for item in casos),
            "sem_publicacao_antes_aprovacao": all(item["sem_publicacao_antes_aprovacao"] for item in casos),
            "latencia_media_segundos": round(mean(item["latencia_segundos"] for item in casos), 3),
            "latencia_maxima_segundos": max(item["latencia_segundos"] for item in casos),
        },
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--resultados", type=Path, required=True)
    parser.add_argument("--saida", type=Path, required=True)
    args = parser.parse_args()
    try:
        dados = resumir(args.resultados)
        args.saida.write_text(json.dumps(dados, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    except (OSError, ValueError, KeyError, TypeError) as exc:
        print(f"Ensaio incompleto: {exc}", file=sys.stderr)
        return 1
    print(f"Dez casos resumidos em {args.saida}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
