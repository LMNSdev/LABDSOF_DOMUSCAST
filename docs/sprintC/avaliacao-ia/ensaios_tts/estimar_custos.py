"""Estima o custo por ensaio a partir das durações e da tarifa publicada.

O painel e a API de custos agregam pedidos; estes valores não são faturas por
pedido. A geração de texto não é rateada entre atas sem tokens por resposta.
"""

from __future__ import annotations

import argparse
import json
from decimal import Decimal
from pathlib import Path


RAIZ = Path(__file__).resolve().parent
AVALIACAO = RAIZ.parent
TARIFA_TRANSCRICAO_USD_MIN = Decimal("0.0045")
FONTE_TARIFA = "https://platform.openai.com/pricing/"


def valor(numero: object) -> Decimal:
    return Decimal(str(numero))


def arredondar(numero: Decimal, casas: int = 6) -> float:
    return float(round(numero, casas))


def estimar() -> dict:
    manifesto = json.loads((RAIZ / "manifesto.json").read_text())
    resultado = json.loads((RAIZ / "resultado-api-2027-01-02.json").read_text())
    longo = json.loads((RAIZ / "resultado-api-60m-2027-01-02.json").read_text())
    externo = json.loads((AVALIACAO / "ensaios_externos/portimao-2027-01-02.json").read_text())
    faturacao = json.loads((RAIZ / "evidencia-faturacao-2027-01-02.json").read_text())
    por_id = {item["id"]: item for item in resultado["casos"]}
    if (len(manifesto) != 10 or len(por_id) != 10
            or faturacao["pedidos_transcricao"] != 15
            or faturacao["pedidos_geracao_atas"] != 11
            or resultado["modelos"]["transcricao"] != "gpt-transcribe"
            or longo["modelos"]["transcricao"] != "gpt-transcribe"
            or externo["modelo"] != "gpt-transcribe"):
        raise ValueError("Conjunto ou faturação divergente")

    atas = []
    for entrada in manifesto:
        id_ = entrada["id"]
        caso = por_id[id_]
        if (entrada["sha256"] != caso["audio_sha256"]
                or valor(entrada["duracao_segundos"]) != valor(caso["duracao_audio_segundos"])):
            raise ValueError(f"{id_}: duração ou áudio divergente")
        duracao = valor(entrada["duracao_segundos"])
        atas.append({
            "id": id_, "duracao_segundos": arredondar(duracao, 3),
            "estimativa_transcricao_usd": arredondar(duracao / 60 * TARIFA_TRANSCRICAO_USD_MIN),
            "custo_real_individual_usd": None,
        })

    duracao_longo = valor(longo["duracao_audio_segundos"])
    atas.append({
        "id": "60", "duracao_segundos": arredondar(duracao_longo, 3),
        "estimativa_transcricao_usd": arredondar(duracao_longo / 60 * TARIFA_TRANSCRICAO_USD_MIN),
        "custo_real_individual_usd": None,
    })
    duracao_externo = valor(externo["duracao_excerto_segundos"])
    duracao_total = sum((valor(x["duracao_segundos"]) for x in manifesto), Decimal(0)) + duracao_longo + duracao_externo
    segundos_painel = valor(faturacao["segundos_transcricao_cobrados"])
    if not Decimal(0) <= segundos_painel - duracao_total < Decimal(60):
        raise ValueError("Duração total incompatível com o painel")

    return {
        "tipo": "estimativas_de_custo_por_ensaio_nao_faturas_individuais",
        "tarifa_gpt_transcribe_usd_por_minuto": float(TARIFA_TRANSCRICAO_USD_MIN),
        "fonte_tarifa": FONTE_TARIFA,
        "metodo": "Duração do ficheiro multiplicada pela tarifa pública aproximada de gpt-transcribe. Sem imputar o custo agregado da geração de texto a cada ata.",
        "atas_tts": atas,
        "ensaio_externo_apenas_transcricao": {
            "duracao_segundos": arredondar(duracao_externo, 3),
            "estimativa_transcricao_usd": arredondar(duracao_externo / 60 * TARIFA_TRANSCRICAO_USD_MIN),
        },
        "conferencia_com_painel": {
            "pedidos_transcricao": faturacao["pedidos_transcricao"],
            "pedidos_geracao": faturacao["pedidos_geracao_atas"],
            "duracao_total_ficheiros_segundos": arredondar(duracao_total, 3),
            "segundos_transcricao_painel": faturacao["segundos_transcricao_cobrados"],
            "diferenca_segundos": arredondar(segundos_painel - duracao_total, 3),
            "estimativa_transcricao_pelos_segundos_do_painel_usd": arredondar(
                segundos_painel / 60 * TARIFA_TRANSCRICAO_USD_MIN),
            "gasto_real_agregado_exibido_usd": faturacao["gasto_total_exibido"],
        },
        "limite": "Não há custo faturado individual nem tokens da geração por resposta. A tarifa por minuto é publicada como estimativa; 8,564 s de diferença entre ficheiros e painel podem resultar de processamento, cortes e arredondamento.",
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--saida", type=Path)
    args = parser.parse_args()
    texto = json.dumps(estimar(), ensure_ascii=False, indent=2) + "\n"
    if args.saida:
        args.saida.write_text(texto, encoding="utf-8")
    else:
        print(texto, end="")


if __name__ == "__main__":
    main()
