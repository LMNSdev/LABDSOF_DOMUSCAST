"""Confere marcos factuais de uma transcrição com a ata pública da sessão.

A ata publicada é um resumo, não uma transcrição literal. Esta verificação de
nomes e números não mede WER nem demonstra a ausência de outros erros.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
from pathlib import Path


RAIZ = Path(__file__).resolve().parent
AVALIACAO = RAIZ.parent
ATA_URL = "https://www.jf-portimao.pt/pub/acta03-2026.pdf"

# Marcos do trecho correspondente às páginas 3–5 do PDF (páginas 2–4,
# indexadas a partir de zero). Seleção posterior à transcrição, sem amostragem
# aleatória ou revisão independente do áudio.
MARCOS = [
    ("secretario_suspenso", "Francisco Nobre", 3),
    ("secretaria_eleita", "Daniela Silvestre", 3),
    ("votos_favoraveis", "14 votos favoráveis", 3),
    ("votos_brancos", "7 votos em branco", 3),
    ("presidente_em_exercicio", "Rui Rosa", 3),
    ("primeira_sessao", "primeira sessão extraordinária de 2026", 3),
    ("coligacao_proponente", "Portimão 2025", 3),
    ("orador_nome_completo", "Fábio Costa Zacarias", 3),
    ("numero_associacoes", "240 associações", 4),
    ("ano_regulamento", "2010", 4),
    ("ano_alteracao_legal", "2013", 4),
    ("comparacao_lumiar", "Lumiar", 4),
    ("comparacao_oeiras", "Oeiras", 4),
    ("associacao_academica", "Associação Académica da Universidade do Algarve", 4),
    ("oradora_joana", "Joana Batista", 5),
    ("dia_mulher", "8 de março", 5),
]


def normalizar(texto: str) -> str:
    return re.sub(r"[^\w]+", " ", texto.casefold()).strip()


def medir(transcricao: Path) -> dict:
    manifesto = json.loads((RAIZ / "portimao-2027-01-02.json").read_text())
    audio = AVALIACAO / "resultados/ensaio-portimao-2027-01-02/excerto-05m-17m.mp3"
    if hashlib.sha256(audio.read_bytes()).hexdigest() != manifesto["audio_sha256"]:
        raise ValueError("Áudio diferente do ensaio registado")
    conteudo = transcricao.read_bytes()
    if hashlib.sha256(conteudo).hexdigest() != manifesto["transcricao_sha256"]:
        raise ValueError("Transcrição diferente do ensaio registado")
    texto = normalizar(conteudo.decode("utf-8"))
    linhas = [{"id": id_, "marco_ata": marco, "pagina_pdf": pagina,
               "presente_literalmente_na_transcricao": normalizar(marco) in texto}
              for id_, marco, pagina in MARCOS]
    encontrados = sum(item["presente_literalmente_na_transcricao"] for item in linhas)
    return {
        "tipo": "conferencia_pos_hoc_de_marcos_factuais",
        "audio": "excerto 05:00–17:00 da sessão de 17/03/2026",
        "ata_publicada_url": ATA_URL,
        "audio_sha256": manifesto["audio_sha256"],
        "transcricao_sha256": manifesto["transcricao_sha256"],
        "duracao_segundos": manifesto["duracao_excerto_segundos"],
        "tempo_transcricao_segundos": manifesto["tempo_transcricao_segundos"],
        "palavras_transcritas": manifesto["palavras_transcritas"],
        "velocidade_relativa_ao_audio": round(
            manifesto["duracao_excerto_segundos"] / manifesto["tempo_transcricao_segundos"], 2),
        "marcos_encontrados": encontrados,
        "marcos_total": len(linhas),
        "taxa_marcos": round(encontrados / len(linhas), 4),
        "marcos": linhas,
        "limite": "Ata oficial resumida, não transcrição literal; marcos selecionados depois de ver a saída. 15/16 não é WER nem precisão global.",
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--transcricao", type=Path, default=AVALIACAO /
                        "resultados/ensaio-portimao-2027-01-02/transcricao.txt")
    parser.add_argument("--saida", type=Path)
    args = parser.parse_args()
    texto = json.dumps(medir(args.transcricao), ensure_ascii=False, indent=2) + "\n"
    if args.saida:
        args.saida.write_text(texto, encoding="utf-8")
    else:
        print(texto, end="")


if __name__ == "__main__":
    main()
