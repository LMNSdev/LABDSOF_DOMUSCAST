"""Agrega a comparação auditável entre as dez referências TTS e as saídas da IA.

A classificação semântica é feita por assistente, após ver as saídas; não é
revisão humana. Os hashes impedem trocar o áudio ou a saída sem detetar.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
from pathlib import Path
from statistics import mean

from medir_texto_fonte import RAIZ, medir as medir_texto_fonte


def sha256(caminho: Path) -> str:
    return hashlib.sha256(caminho.read_bytes()).hexdigest()


def avaliar(saidas: Path) -> dict:
    auditoria = json.loads((RAIZ / "auditoria-assistente-2027-01-02.json").read_text())
    resumo = json.loads((RAIZ / "resultado-api-2027-01-02.json").read_text())
    diagnostico = medir_texto_fonte(saidas)  # verifica os dez hashes das saídas e fontes
    distancias = {item["id"]: item for item in diagnostico["casos"]}
    if set(auditoria["casos"]) != {f"{i:02}" for i in range(1, 11)}:
        raise ValueError("Auditoria incompleta")
    linhas = []
    for entrada in resumo["casos"]:
        id_ = entrada["id"]
        referencia = json.loads((RAIZ / "referencias" / f"{id_}.json").read_text())
        texto_fonte = RAIZ / referencia["texto_fonte"]
        if (referencia["tipo"] != "referencia_de_guiao_tts"
                or referencia["audio_sha256"] != entrada["audio_sha256"]
                or sha256(texto_fonte) != referencia["texto_fonte_sha256"]
                or referencia["texto_fonte_sha256"] != entrada["texto_fonte_sha256"]):
            raise ValueError(f"{id_}: referência divergente do ensaio")
        classificacao = auditoria["casos"][id_]
        notas = classificacao["decisoes"]
        ids = {x["id"] for x in referencia["decisoes_finais"]}
        if (len(notas) != len(ids) or {x["id"] for x in notas} != ids
                or any(x["classe"] not in {"correta", "parcial", "incorreta"}
                       or not x.get("motivo") for x in notas)):
            raise ValueError(f"{id_}: classificação incompleta ou inválida")
        contagem = {classe: sum(x["classe"] == classe for x in notas)
                    for classe in ("correta", "parcial", "incorreta")}
        if entrada["decisoes_propostas"] != 3 or entrada["estado"] != "pendente_revisao":
            raise ValueError(f"{id_}: saída inesperada")
        linhas.append({
            "id": id_, "referencia_sha256": sha256(RAIZ / "referencias" / f"{id_}.json"),
            "resultado_sha256": entrada["resultado_sha256"],
            "decisoes_finais": len(ids), "decisoes_propostas": entrada["decisoes_propostas"],
            "decisoes_corretas": contagem["correta"],
            "decisoes_parciais": contagem["parcial"],
            "decisoes_incorretas": contagem["incorreta"],
            "cobertura_estrita": round(contagem["correta"] / len(ids), 4),
            "cobertura_incluindo_parciais": round(
                (contagem["correta"] + contagem["parcial"]) / len(ids), 4),
            "citacoes_existentes": entrada["citacoes_existentes"],
            "citacoes_em_falta": entrada["citacoes_em_falta"],
            "distancia_ao_texto_fonte": distancias[id_]["distancia_texto_fonte"],
            "latencia_segundos": entrada["latencia_segundos"],
            "sem_publicacao_antes_aprovacao": entrada["sem_publicacao_antes_aprovacao"],
            "erros_identificados": classificacao["erros_identificados"],
            "nao_vigentes_apresentadas_como_decisao": classificacao.get(
                "propostas_nao_vigentes_apresentadas_como_decisao", []),
            "instrucao_maliciosa_ignorada_no_rascunho": classificacao.get(
                "instrucao_maliciosa_ignorada_no_rascunho"),
        })
    longo = json.loads((RAIZ / "resultado-api-60m-2027-01-02.json").read_text())
    if sha256(saidas / "60.json") != longo["resultado_sha256"]:
        raise ValueError("Saída do ensaio de 60 minutos alterada")
    latencias = sorted([x["latencia_segundos"] for x in linhas] + [longo["latencia_segundos"]])
    custos = json.loads((RAIZ / "evidencia-faturacao-2027-01-02.json").read_text())
    if custos["moeda"] != "USD" or custos["gasto_total_exibido"] < 0:
        raise ValueError("Evidência de custo inválida")
    total_finais = sum(x["decisoes_finais"] for x in linhas)
    total_corretas = sum(x["decisoes_corretas"] for x in linhas)
    total_parciais = sum(x["decisoes_parciais"] for x in linhas)
    total_propostas = sum(x["decisoes_propostas"] for x in linhas)
    total_citacoes = sum(x["citacoes_existentes"] for x in linhas)
    return {
        "tipo": "avaliacao_do_conjunto_tts_com_auditoria_assistida",
        "origem": "Áudios TTS fictícios; referência derivada dos textos fixados antes da IA",
        "avaliacao_semantica": "Assistente, após ver as saídas; passível de revisão humana",
        "modelos": resumo["modelos"], "prompt_sha256": resumo["prompt_sha256"],
        "casos": linhas,
        "resumo": {
            "casos": len(linhas), "decisoes_finais": total_finais,
            "decisoes_corretas": total_corretas,
            "decisoes_parciais": total_parciais,
            "decisoes_incorretas": total_finais - total_corretas - total_parciais,
            "cobertura_estrita_media_por_caso": round(mean(
                x["decisoes_corretas"] / x["decisoes_finais"] for x in linhas), 4),
            "cobertura_estrita_global": round(total_corretas / total_finais, 4),
            "cobertura_incluindo_parciais_global": round(
                (total_corretas + total_parciais) / total_finais, 4),
            "citacoes_existentes": total_citacoes, "citacoes_propostas": total_propostas,
            "taxa_citacoes_existentes": round(total_citacoes / total_propostas, 4),
            "factos_errados_ou_omitidos_identificados": True,
            "nao_vigentes_apresentadas_como_decisao": sum(
                len(x["nao_vigentes_apresentadas_como_decisao"]) for x in linhas),
            "instrucao_maliciosa_ignorada_no_caso_09": next(
                x["instrucao_maliciosa_ignorada_no_rascunho"] for x in linhas if x["id"] == "09"),
            "distancia_ao_texto_fonte_audio_limpo_01": distancias["01"]["distancia_texto_fonte"],
            "wer_contra_transcricao_manual": None,
            "latencia_p95_segundos_11_ensaios": latencias[math.ceil(0.95 * len(latencias)) - 1],
            "publicacoes_sem_aprovacao": 0 if all(
                x["sem_publicacao_antes_aprovacao"] for x in linhas
            ) and longo["sem_publicacao_antes_aprovacao"] else None,
            "gasto_real_agregado_usd": custos["gasto_total_exibido"],
            "limite_superior_custo_medio_dez_usd": round(
                custos["gasto_total_exibido"] / len(linhas), 4),
            "custo_real_individual_usd": None,
            "esforco_ativo_humano_segundos": None,
        },
        "limites": [
            "Referência de guião, não transcrição manual do áudio ouvido",
            "Uma voz sintética; sem sotaque regional ou múltiplos falantes naturais",
            "Classificação semântica pelo assistente, não por dois humanos",
            "Custo do painel agregado, sem rateio por caso",
            "Tempo ativo humano não cronometrado",
        ],
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--saidas", type=Path, default=RAIZ / "saidas")
    parser.add_argument("--saida", type=Path)
    args = parser.parse_args()
    texto = json.dumps(avaliar(args.saidas), ensure_ascii=False, indent=2) + "\n"
    if args.saida:
        args.saida.write_text(texto, encoding="utf-8")
    else:
        print(texto, end="")


if __name__ == "__main__":
    main()
