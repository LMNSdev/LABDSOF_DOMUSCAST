"""Compõe um ensaio TTS de 60 minutos a partir dos casos 01–05.

python gerar_60m.py --saida ../resultados/ensaio-tts-60m/60.mp3
"""

from __future__ import annotations

import argparse
import hashlib
import json
import subprocess
import sys
from pathlib import Path
from tempfile import TemporaryDirectory

RAIZ = Path(__file__).resolve().parent


def sha256(caminho: Path) -> str:
    return hashlib.sha256(caminho.read_bytes()).hexdigest()


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--saida", type=Path, required=True)
    args = parser.parse_args()
    if args.saida.exists():
        parser.error("a saída já existe; escolha um novo caminho")
    manifesto = {item["id"]: item for item in json.loads((RAIZ / "manifesto.json").read_text())}
    audios = []
    for numero in range(1, 6):
        entrada = manifesto[f"{numero:02d}"]
        caminho = (RAIZ / entrada["audio"]).resolve()
        if not caminho.is_file() or sha256(caminho) != entrada["sha256"]:
            parser.error(f"áudio {numero:02d} em falta ou alterado")
        audios.append(caminho)
    args.saida.parent.mkdir(parents=True, exist_ok=True)
    try:
        with TemporaryDirectory(prefix="domuscast-60m-") as temp:
            lista = Path(temp) / "lista.txt"
            lista.write_text("".join(f"file '{audio}'\n" for audio in audios))
            subprocess.run([
                "ffmpeg", "-nostdin", "-v", "error", "-f", "concat", "-safe", "0",
                "-i", str(lista), "-t", "3600", "-vn", "-ac", "1", "-ar", "16000",
                "-b:a", "48k", str(args.saida),
            ], check=True, timeout=300)
        resposta = subprocess.run([
            "ffprobe", "-v", "error", "-show_entries", "format=duration",
            "-of", "default=noprint_wrappers=1:nokey=1", str(args.saida),
        ], check=True, capture_output=True, text=True, timeout=30)
        duracao = float(resposta.stdout.strip())
        if not 3540 <= duracao <= 3660:
            raise ValueError(f"duração fora de 60 ±1 minuto: {duracao:.1f} s")
    except (OSError, subprocess.SubprocessError, ValueError) as exc:
        args.saida.unlink(missing_ok=True)
        print(f"Falha a compor áudio: {exc}", file=sys.stderr)
        return 1
    print(json.dumps({"duracao_segundos": duracao, "sha256": sha256(args.saida)}))
    return 0


if __name__ == "__main__":
    sys.exit(main())
