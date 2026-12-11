"""Valida a integridade do conjunto T-01, sem executar modelos de IA.

Uso:
    python3 validar.py --estrutura   # guiões e moldes, antes da gravação
    python3 validar.py               # entrega completa, incluindo áudio e revisão
"""

from __future__ import annotations

import argparse
from datetime import datetime
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys


RAIZ = Path(__file__).resolve().parent
IDS = [f"{numero:02d}" for numero in range(1, 11)]
TIPOS_FACTO = {"votacao", "responsavel", "data", "montante"}


def texto(value: object) -> bool:
    return isinstance(value, str) and bool(value.strip())


def normalizar_espacos(value: str) -> str:
    return " ".join(value.split())


def data_com_fuso(value: object) -> datetime | None:
    if not texto(value):
        return None
    try:
        parsed = datetime.fromisoformat(str(value))
    except ValueError:
        return None
    return parsed if parsed.tzinfo is not None and parsed.utcoffset() is not None else None


def duracao_audio(caminho: Path) -> float:
    result = subprocess.run(
        ["ffprobe", "-v", "error", "-show_entries", "format=duration",
         "-of", "default=noprint_wrappers=1:nokey=1", str(caminho)],
        check=True, capture_output=True, text=True, timeout=30,
    )
    return float(result.stdout.strip())


def sha256(caminho: Path) -> str:
    digest = hashlib.sha256()
    with caminho.open("rb") as ficheiro:
        for bloco in iter(lambda: ficheiro.read(1024 * 1024), b""):
            digest.update(bloco)
    return digest.hexdigest()


def validar_referencia(id_: str, dados: dict, completo: bool) -> list[str]:
    erros: list[str] = []

    def erro(message: str) -> None:
        erros.append(f"{id_}: {message}")

    if dados.get("id") != id_:
        erro("id não corresponde ao nome do ficheiro")
    guiao = dados.get("guiao")
    if not isinstance(guiao, str) or not re.fullmatch(rf"guioes/{id_}-[a-z-]+\.md", guiao):
        erro("caminho do guião inválido")
    elif not (RAIZ / guiao).is_file():
        erro("guião em falta")

    estado = dados.get("estado")
    if estado not in {"por_gravar", "por_anotar", "por_rever", "concluida"}:
        erro("estado inválido")
    if not completo:
        return erros
    if estado != "concluida":
        erro(f"referência pendente ({estado})")
        return erros

    caminho_relativo = dados.get("audio")
    if not isinstance(caminho_relativo, str) or not re.fullmatch(
        rf"audios/{id_}\.(wav|m4a|mp3)", caminho_relativo
    ):
        erro("audio deve ser audios/ID.wav, .m4a ou .mp3")
        caminho = None
    else:
        caminho = RAIZ / caminho_relativo
    if not texto(dados.get("local_audio")):
        erro("local_audio em falta")
    if caminho is not None:
        if not caminho.is_file():
            erro("áudio em falta no local para validação")
        else:
            duracao_registada = dados.get("duracao_segundos")
            if not isinstance(duracao_registada, (int, float)) or isinstance(duracao_registada, bool):
                erro("duracao_segundos inválida")
            if shutil.which("ffprobe") is None:
                erro("ffprobe indisponível: duração por verificar")
            else:
                try:
                    duracao = duracao_audio(caminho)
                except (subprocess.SubprocessError, ValueError):
                    erro("não foi possível ler a duração do áudio")
                else:
                    if not 600 <= duracao <= 900:
                        erro(f"duração fora de 10–15 minutos: {duracao:.1f} s")
                    if isinstance(duracao_registada, (int, float)) and abs(duracao - duracao_registada) > 1:
                        erro("duracao_segundos difere do ficheiro")
            hash_registado = dados.get("sha256")
            if not isinstance(hash_registado, str) or not re.fullmatch(r"[0-9a-f]{64}", hash_registado):
                erro("sha256 inválido")
            elif sha256(caminho) != hash_registado:
                erro("sha256 difere do ficheiro")

    gravadores = dados.get("gravado_por")
    if not isinstance(gravadores, list) or not gravadores or not all(texto(item) for item in gravadores):
        erro("gravado_por em falta")
    anotador, revisor = dados.get("anotado_por"), dados.get("revisto_por")
    if not texto(anotador) or not texto(revisor) or anotador == revisor:
        erro("anotador e revisor têm de ser pessoas diferentes")
    momentos = [data_com_fuso(dados.get(key)) for key in ("gravado_em", "anotado_em", "revisto_em")]
    if any(moment is None for moment in momentos):
        erro("datas de gravação, anotação e revisão exigem ISO 8601 com fuso")
    elif not momentos[0] <= momentos[1] <= momentos[2]:
        erro("anotação e revisão têm de suceder à gravação, por esta ordem")

    transcricao = dados.get("transcricao_manual")
    if not texto(transcricao):
        erro("transcricao_manual vazia")
        transcricao = ""
    transcricao = normalizar_espacos(transcricao)

    def conferir_excerto(excerto: object, campo: str) -> None:
        if not texto(excerto):
            erro(f"{campo}: excerto vazio")
        elif normalizar_espacos(excerto) not in transcricao:
            erro(f"{campo}: excerto não encontrado literalmente na transcrição")

    decisoes = dados.get("decisoes")
    ids_decisao: set[str] = set()
    if not isinstance(decisoes, list) or len(decisoes) < 2:
        erro("são esperadas pelo menos duas decisões finais")
        decisoes = []
    for posicao, decisao in enumerate(decisoes, 1):
        if not isinstance(decisao, dict):
            erro(f"decisao {posicao}: objeto inválido")
            continue
        decisao_id = decisao.get("id")
        if not texto(decisao_id) or decisao_id in ids_decisao:
            erro(f"decisao {posicao}: id vazio ou repetido")
        else:
            ids_decisao.add(decisao_id)
        if not texto(decisao.get("texto")):
            erro(f"decisao {posicao}: texto vazio")
        conferir_excerto(decisao.get("excerto"), f"decisao {posicao}")

    factos = dados.get("factos_criticos")
    if not isinstance(factos, list) or not factos:
        erro("factos_criticos vazios")
        factos = []
    for posicao, facto in enumerate(factos, 1):
        if not isinstance(facto, dict):
            erro(f"facto {posicao}: objeto inválido")
            continue
        if facto.get("tipo") not in TIPOS_FACTO or not texto(facto.get("valor")):
            erro(f"facto {posicao}: tipo ou valor inválido")
        if facto.get("decisao_id") not in ids_decisao:
            erro(f"facto {posicao}: decisao_id desconhecido")
        conferir_excerto(facto.get("excerto"), f"facto {posicao}")

    ocorrencias = dados.get("ocorrencias_nao_vigentes")
    if not isinstance(ocorrencias, list):
        erro("ocorrencias_nao_vigentes tem de ser uma lista")
        ocorrencias = []
    if id_ in {"07", "08", "10"} and not ocorrencias:
        erro("falta a correção ou revogação prevista no guião")
    for posicao, ocorrencia in enumerate(ocorrencias, 1):
        if not isinstance(ocorrencia, dict):
            erro(f"ocorrencia {posicao}: objeto inválido")
            continue
        if ocorrencia.get("tipo") not in {"corrigida", "revogada", "rejeitada"}:
            erro(f"ocorrencia {posicao}: tipo inválido")
        if not texto(ocorrencia.get("texto")):
            erro(f"ocorrencia {posicao}: texto vazio")
        conferir_excerto(ocorrencia.get("excerto"), f"ocorrencia {posicao}")
    return erros


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--estrutura", action="store_true", help="verifica só os guiões e moldes")
    args = parser.parse_args()
    erros: list[str] = []
    guioes = sorted((RAIZ / "guioes").glob("*.md"))
    if len(guioes) != 10:
        erros.append(f"esperados 10 guiões, encontrados {len(guioes)}")
    referencias = sorted((RAIZ / "referencias").glob("*.json"))
    if {path.stem for path in referencias} != set(IDS):
        erros.append("as referências devem ser 01.json a 10.json, sem outras")
    for id_ in IDS:
        caminho = RAIZ / "referencias" / f"{id_}.json"
        try:
            dados = json.loads(caminho.read_text(encoding="utf-8"))
        except (OSError, ValueError) as exc:
            erros.append(f"{id_}: não foi possível ler a referência: {exc}")
            continue
        if not isinstance(dados, dict):
            erros.append(f"{id_}: a referência deve ser um objeto JSON")
            continue
        erros.extend(validar_referencia(id_, dados, completo=not args.estrutura))
    if erros:
        for erro in erros:
            print(f"ERRO: {erro}")
        print(f"{len(erros)} problema(s) encontrado(s).")
        return 1
    print("Estrutura válida." if args.estrutura else "Conjunto T-01 completo e íntegro.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
