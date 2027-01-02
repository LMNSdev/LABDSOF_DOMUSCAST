"""Compara transcrições do ensaio TTS com os textos que geraram os áudios.

Esta distância não é WER contra transcrição manual do áudio ouvido. Os textos
fonte não contêm os trechos sobrepostos introduzidos nos casos 03 e 10.
"""

from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
from statistics import mean

from jiwer import wer


RAIZ = Path(__file__).resolve().parent


def sha256(caminho: Path) -> str:
    return hashlib.sha256(caminho.read_bytes()).hexdigest()


def normalizar(texto: str) -> str:
    # Manter a mesma normalização do medidor formal sem importar o seu protocolo.
    import re

    return re.sub(r"[^\w]+", " ", texto.casefold()).strip()


def medir(resultados: Path) -> dict:
    manifesto = {item["id"]: item for item in json.loads((RAIZ / "manifesto.json").read_text())}
    resumo = json.loads((RAIZ / "resultado-api-2027-01-02.json").read_text())
    linhas = []
    for entrada in resumo["casos"]:
        id_ = entrada["id"]
        fonte = RAIZ / manifesto[id_]["texto_fonte"]
        audio = RAIZ / manifesto[id_]["audio"]
        resultado = resultados / f"{id_}.json"
        if sha256(fonte) != entrada["texto_fonte_sha256"]:
            raise ValueError(f"{id_}: texto fonte alterado")
        if sha256(audio) != entrada["audio_sha256"] or sha256(audio) != manifesto[id_]["sha256"]:
            raise ValueError(f"{id_}: áudio alterado")
        if sha256(resultado) != entrada["resultado_sha256"]:
            raise ValueError(f"{id_}: saída da API alterada")
        dados = json.loads(resultado.read_text())
        if dados["id"] != id_ or dados["tipo"] != "ensaio_tts" or dados["estado"] != "pendente_revisao":
            raise ValueError(f"{id_}: execução inválida")
        referencia = normalizar(fonte.read_text(encoding="utf-8"))
        transcricao = normalizar(dados["transcricao"])
        linhas.append({
            "id": id_,
            "distancia_texto_fonte": round(wer(referencia, transcricao), 6),
            "palavras_fonte_normalizadas": len(referencia.split()),
            "palavras_transcricao_normalizadas": len(transcricao.split()),
            "latencia_segundos": dados["latencia_segundos"],
            "sem_publicacao_antes_aprovacao": dados["sem_publicacao_antes_aprovacao"],
            "custo_real_usd": dados["custo_real_usd"],
        })
    return {
        "tipo": "diagnostico_texto_fonte_tts",
        "aviso": "Texto fonte do sintetizador, não transcrição manual do áudio ouvido; casos 03 e 10 incluem sobreposições ausentes do texto.",
        "casos": linhas,
        "media_distancia_texto_fonte": round(mean(item["distancia_texto_fonte"] for item in linhas), 6),
        "distancia_audio_limpo_01": linhas[0]["distancia_texto_fonte"],
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--resultados", type=Path, required=True)
    parser.add_argument("--saida", type=Path)
    args = parser.parse_args()
    texto = json.dumps(medir(args.resultados), ensure_ascii=False, indent=2) + "\n"
    if args.saida:
        args.saida.write_text(texto, encoding="utf-8")
    else:
        print(texto, end="")


if __name__ == "__main__":
    main()
