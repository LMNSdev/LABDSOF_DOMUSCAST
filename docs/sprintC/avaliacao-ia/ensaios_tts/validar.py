"""Confere os dez ficheiros TTS, as durações e os hashes do manifesto."""

import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys


RAIZ = Path(__file__).resolve().parent


def duracao(caminho):
    info = subprocess.run(["afinfo", str(caminho)], check=True,
                          capture_output=True, text=True).stdout
    return float(re.search(r"estimated duration:\s+([0-9.]+) sec", info).group(1))


def main():
    manifesto = json.loads((RAIZ / "manifesto.json").read_text(encoding="utf-8"))
    assert [item["id"] for item in manifesto] == [f"{n:02d}" for n in range(1, 11)]
    for entrada in manifesto:
        id_ = entrada["id"]
        audio = RAIZ / "audios" / f"{id_}.m4a"
        texto = RAIZ / "textos_fonte" / f"{id_}.txt"
        assert audio.is_file() and texto.is_file(), id_
        segundos = duracao(audio)
        assert 600 <= segundos <= 900, (id_, segundos)
        assert abs(segundos - entrada["duracao_segundos"]) < 1, id_
        assert hashlib.sha256(audio.read_bytes()).hexdigest() == entrada["sha256"], id_
        print(f"{id_}: {segundos:.1f} s, SHA-256 confirmado")
    print("Dez áudios de ensaio íntegros. Isto não valida os critérios de voz e revisão da T-01.")


if __name__ == "__main__":
    try:
        main()
    except (AssertionError, OSError, ValueError, subprocess.SubprocessError) as exc:
        print(f"Falha na validação: {exc}", file=sys.stderr)
        sys.exit(1)
