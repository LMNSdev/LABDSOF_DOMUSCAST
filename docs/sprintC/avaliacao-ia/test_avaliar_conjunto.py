"""Confirma o agregado publicado e a proteção contra saídas alteradas."""

import json
import subprocess
import sys
from pathlib import Path


RAIZ = Path(__file__).parent / "ensaios_tts"
SCRIPT = RAIZ / "avaliar_conjunto.py"


def executar(saidas: Path, destino: Path) -> subprocess.CompletedProcess:
    return subprocess.run(
        [sys.executable, str(SCRIPT), "--saidas", str(saidas), "--saida", str(destino)],
        capture_output=True, text=True, check=False,
    )


def test_agregado_reproduz_o_publicado(tmp_path):
    destino = tmp_path / "metricas.json"
    processo = executar(RAIZ / "saidas", destino)
    assert processo.returncode == 0, processo.stderr
    assert json.loads(destino.read_text()) == json.loads(
        (RAIZ / "metricas-conjunto-2027-01-02.json").read_text()
    )


def test_recusa_saida_modificada(tmp_path):
    saidas = tmp_path / "saidas"
    saidas.mkdir()
    for fonte in (RAIZ / "saidas").glob("*.json"):
        if fonte.name == "01.json":
            (saidas / fonte.name).write_bytes(fonte.read_bytes() + b" ")
        else:
            (saidas / fonte.name).symlink_to(fonte)
    processo = executar(saidas, tmp_path / "metricas.json")
    assert processo.returncode != 0
    assert "saída da API alterada" in processo.stderr
