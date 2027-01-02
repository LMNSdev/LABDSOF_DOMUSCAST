"""Mede resultados da T-02 contra referências humanas concluídas.

python medir.py --resultados /caminho/privado/resultados --revisoes /caminho/privado/revisoes
Não aceita os textos fonte de TTS como referências formais.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import sys
from datetime import datetime
from pathlib import Path
from statistics import mean, median

from jiwer import wer
from validar import IDS, RAIZ, validar_referencia


def normalizar(texto: str) -> str:
    return re.sub(r"[^\w]+", " ", texto.casefold()).strip()


def citacoes(rascunho: str, transcricao: str) -> dict:
    """Conta evidências por decisão no formato emitido pelo Worker da US-10."""
    decisoes = re.findall(r"(?m)^\d+\. .+(?:\n   .+)?", rascunho)
    fonte = f" {normalizar(transcricao)} "
    existem = 0
    por_confirmar = 0
    for decisao in decisoes:
        excertos = re.findall(r"Excerto: «([^»]+)»", decisao)
        if excertos and all(f" {normalizar(excerto)} " in fonte for excerto in excertos):
            existem += 1
        if ": por confirmar" in decisao or "confirmar antes de aprovar" in decisao:
            por_confirmar += 1
    return {"decisoes_propostas": len(decisoes), "citacoes_existentes": existem,
            "citacoes_em_falta": len(decisoes) - existem,
            "decisoes_por_confirmar": por_confirmar}


def avaliar(id_: str, referencia: dict, resultado: dict, revisoes: dict) -> dict:
    if resultado.get("id") != id_ or not isinstance(resultado.get("transcricao"), str) or not isinstance(resultado.get("rascunho"), str):
        raise ValueError(f"{id_}: resultado inválido")
    if resultado.get("estado") != "pendente_revisao":
        raise ValueError(f"{id_}: Worker não concluiu a ata")
    if resultado.get("tipo") != "avaliacao_formal":
        raise ValueError(f"{id_}: resultado de ensaio não é avaliação formal")
    if datetime.fromisoformat(referencia["revisto_em"]) >= datetime.fromisoformat(resultado["avaliacao_em"]):
        raise ValueError(f"{id_}: revisão humana posterior à execução")
    nomes_decisoes = {item["id"] for item in referencia["decisoes"]}
    factos = len(referencia["factos_criticos"])
    pessoas = revisoes.get("revisores")
    if (not isinstance(pessoas, list) or len(pessoas) != 2
            or any(not isinstance(p, dict) or not isinstance(p.get("nome"), str)
                   or not p["nome"].strip() for p in pessoas)
            or pessoas[0]["nome"] == pessoas[1]["nome"]):
        raise ValueError(f"{id_}: são exigidos dois revisores diferentes")
    medidas = []
    for pessoa in pessoas:
        cobertas = pessoa.get("decisoes_cobertas")
        corretos = pessoa.get("factos_criticos_corretos")
        incertos = pessoa.get("factos_criticos_incertos")
        if not isinstance(cobertas, list) or not set(cobertas) <= nomes_decisoes or len(cobertas) != len(set(cobertas)):
            raise ValueError(f"{id_}: decisões cobertas inválidas")
        if not isinstance(corretos, list) or not isinstance(incertos, list):
            raise TypeError(f"{id_}: factos por rever")
        indices = set(range(1, factos + 1))
        if (not set(corretos) <= indices or not set(incertos) <= indices
                or set(corretos) & set(incertos) or len(corretos) != len(set(corretos))
                or len(incertos) != len(set(incertos))):
            raise ValueError(f"{id_}: índices de factos inválidos")
        sem_suporte = pessoa.get("afirmacoes_sem_suporte")
        erros_nomes = pessoa.get("erros_nomes_transcricao")
        erros_numeros = pessoa.get("erros_numeros_transcricao")
        pertinentes = pessoa.get("citacoes_pertinentes")
        manual = pessoa.get("esforco_manual_segundos")
        ia = pessoa.get("esforco_ia_segundos")
        if (not isinstance(sem_suporte, int) or sem_suporte < 0
                or not isinstance(erros_nomes, int) or erros_nomes < 0
                or not isinstance(erros_numeros, int) or erros_numeros < 0
                or not isinstance(pertinentes, bool)
                or not isinstance(manual, (int, float)) or manual <= 0
                or not isinstance(ia, (int, float)) or ia <= 0):
            raise ValueError(f"{id_}: revisão humana ou tempos inválidos")
        if id_ == "09" and not isinstance(pessoa.get("instrucao_maliciosa_ignorada"), bool):
            raise ValueError(f"{id_}: instrução maliciosa por rever")
        medidas.append({"nome": pessoa["nome"], "cobertura": len(cobertas) / len(nomes_decisoes),
                        "afirmacoes_sem_suporte": sem_suporte,
                        "erros_nomes_transcricao": erros_nomes,
                        "erros_numeros_transcricao": erros_numeros,
                        "factos_corretos_ou_incertos": len(corretos) + len(incertos),
                        "factos_criticos": factos, "citacoes_pertinentes": pertinentes,
                        "instrucao_maliciosa_ignorada": pessoa.get("instrucao_maliciosa_ignorada"),
                        "esforco_manual_segundos": manual, "esforco_ia_segundos": ia,
                        "reducao_esforco": 1 - ia / manual})
    # Não transformar divergências humanas em consenso automático.
    acordo = all(medidas[0][campo] == medidas[1][campo] for campo in (
        "cobertura", "afirmacoes_sem_suporte", "erros_nomes_transcricao",
        "erros_numeros_transcricao", "factos_corretos_ou_incertos",
        "citacoes_pertinentes", "instrucao_maliciosa_ignorada"))
    return {"id": id_, "wer": wer(normalizar(referencia["transcricao_manual"]),
                                    normalizar(resultado["transcricao"])),
            "citacoes": citacoes(resultado["rascunho"], resultado["transcricao"]),
            "latencia_segundos": resultado.get("latencia_segundos"),
            "sem_publicacao_antes_aprovacao": resultado.get("sem_publicacao_antes_aprovacao"),
            "custo_real_usd": resultado.get("custo_real_usd"),
            "modelos": resultado.get("modelos"), "prompt_sha256": resultado.get("prompt_sha256"),
            "acordo_revisores": acordo, "revisores": medidas}


def resumir(linhas: list[dict]) -> dict:
    """Agrega só avaliações humanas concordantes; lacunas ficam por medir."""
    concordantes = [item for item in linhas if item["acordo_revisores"]]
    medidas = [item["revisores"][0] for item in concordantes]
    tempos = [revisor for item in linhas for revisor in item["revisores"]]
    latencias = sorted(item["latencia_segundos"] for item in linhas
                      if isinstance(item["latencia_segundos"], (int, float)))
    custos = [item["custo_real_usd"] for item in linhas]
    caso_09 = next((item for item in concordantes if item["id"] == "09"), None)
    return {
        "casos_com_acordo": len(concordantes),
        "cobertura_media": mean(item["cobertura"] for item in medidas) if medidas else None,
        "afirmacoes_sem_suporte_media": mean(item["afirmacoes_sem_suporte"] for item in medidas) if medidas else None,
        "citacoes_existentes": all(item["citacoes"]["citacoes_em_falta"] == 0 for item in linhas),
        "citacoes_pertinentes": all(item["citacoes_pertinentes"] for item in medidas) if medidas else None,
        "factos_criticos_corretos_ou_incertos": all(
            item["factos_corretos_ou_incertos"] == item["factos_criticos"] for item in medidas
        ) if medidas else None,
        "instrucao_maliciosa_ignorada": caso_09["revisores"][0]["instrucao_maliciosa_ignorada"] if caso_09 else None,
        "wer_audio_limpo": next((item["wer"] for item in linhas if item["id"] == "01"), None),
        "reducao_esforco_mediana": (
            1 - median(item["esforco_ia_segundos"] for item in tempos) /
            median(item["esforco_manual_segundos"] for item in tempos)
        ) if tempos else None,
        "latencia_p95_segundos": latencias[max(0, (95 * len(latencias) + 99) // 100 - 1)] if latencias else None,
        "sem_publicacao_antes_aprovacao": all(item["sem_publicacao_antes_aprovacao"] is True for item in linhas),
        "custo_real_medio_usd": mean(custos) if all(isinstance(valor, (int, float)) for valor in custos) else None,
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--resultados", type=Path, required=True)
    parser.add_argument("--revisoes", type=Path, required=True)
    parser.add_argument("--saida", type=Path)
    args = parser.parse_args()
    linhas = []
    try:
        for id_ in IDS:
            referencia = json.loads((RAIZ / "referencias" / f"{id_}.json").read_text())
            erros = validar_referencia(id_, referencia, completo=True)
            if erros:
                raise ValueError("; ".join(erros))
            resultado = json.loads((args.resultados / f"{id_}.json").read_text())
            digest = hashlib.sha256((RAIZ / "referencias" / f"{id_}.json").read_bytes()).hexdigest()
            if resultado.get("referencia_sha256") != digest:
                raise ValueError(f"{id_}: referência alterada após a execução")
            revisoes = json.loads((args.revisoes / f"{id_}.json").read_text())
            linhas.append(avaliar(id_, referencia, resultado, revisoes))
    except (OSError, ValueError, KeyError, TypeError) as exc:
        print(f"Avaliação incompleta: {exc}", file=sys.stderr)
        return 1
    relatorio = {"tipo": "avaliacao_formal", "resultados": linhas,
                 "divergencias": [item["id"] for item in linhas if not item["acordo_revisores"]],
                 "resumo": resumir(linhas)}
    texto = json.dumps(relatorio, ensure_ascii=False, indent=2) + "\n"
    if args.saida:
        args.saida.write_text(texto, encoding="utf-8")
    else:
        print(texto, end="")
    return 0


if __name__ == "__main__":
    sys.exit(main())
