"""Acrescenta ruído e falas sobrepostas aos áudios de ensaio 02, 03 e 10.

Executar depois de `gerar.py`. Usa apenas ferramentas locais do macOS.
"""

import aifc
from array import array
import hashlib
import json
from pathlib import Path
import random
import re
import subprocess
from tempfile import TemporaryDirectory


RAIZ = Path(__file__).resolve().parent
FRASES = ["Desculpa, mas quero esclarecer esse ponto.",
          "Espera um momento, o prazo ainda não está confirmado."]


def ler_aiff(caminho):
    with aifc.open(str(caminho), "rb") as ficheiro:
        parametros = ficheiro.getparams()
        amostras = array("h")
        amostras.frombytes(ficheiro.readframes(ficheiro.getnframes()))
    amostras.byteswap()  # AIFF é big-endian no macOS.
    return parametros, amostras


def normalizar_aiff(origem, destino):
    # `say` cria AIFC; `aifc` da biblioteca padrão lê AIFF PCM simples.
    subprocess.run(["afconvert", "-f", "AIFF", "-d", "BEI16", str(origem), str(destino)], check=True)


def guardar_aiff(caminho, parametros, amostras):
    saida = array("h", amostras)
    saida.byteswap()
    with aifc.open(str(caminho), "wb") as ficheiro:
        ficheiro.setparams(parametros)
        ficheiro.writeframes(saida.tobytes())


def duracao(caminho):
    resultado = subprocess.run(["afinfo", str(caminho)], check=True,
                              capture_output=True, text=True)
    return float(re.search(r"estimated duration:\s+([0-9.]+) sec", resultado.stdout).group(1))


def main():
    manifesto_path = RAIZ / "manifesto.json"
    manifesto = json.loads(manifesto_path.read_text(encoding="utf-8"))
    with TemporaryDirectory() as pasta:
        tmp = Path(pasta)
        interrupcoes = []
        for indice, frase in enumerate(FRASES):
            caminho = tmp / f"interrupcao-{indice}.aiff"
            normalizado = tmp / f"interrupcao-{indice}-pcm.aiff"
            subprocess.run(["say", "-v", "Joana", "-r", "200", "-o", str(caminho), frase], check=True)
            normalizar_aiff(caminho, normalizado)
            interrupcoes.append(ler_aiff(normalizado)[1])
        for id_ in ("02", "03", "10"):
            base = tmp / f"{id_}-base.aiff"
            base_pcm = tmp / f"{id_}-base-pcm.aiff"
            final = tmp / f"{id_}-efeitos.aiff"
            fonte = RAIZ / "textos_fonte" / f"{id_}.txt"
            subprocess.run(["say", "-v", "Joana", "-r", "180", "-f", str(fonte),
                            "-o", str(base)], check=True)
            normalizar_aiff(base, base_pcm)
            parametros, amostras = ler_aiff(base_pcm)
            assert parametros.nchannels == 1 and parametros.sampwidth == 2
            taxa = parametros.framerate
            if id_ in ("02", "10"):
                # Ruído fraco e constante, semelhante a ventilação, com dois
                # trechos ligeiramente mais difíceis. Não cobre as decisões.
                gerador = random.Random(int(id_))
                for inicio_s, fim_s, amplitude in ((90, 130, 180), (340, 390, 320)):
                    for posicao in range(int(inicio_s * taxa), min(int(fim_s * taxa), len(amostras))):
                        valor = amostras[posicao] + gerador.randint(-amplitude, amplitude)
                        amostras[posicao] = max(-32768, min(32767, valor))
            if id_ in ("03", "10"):
                # Duas intervenções curtas durante o debate, afastadas das
                # votações. Há voz sobreposta de verdade no sinal de áudio.
                for inicio_s, trecho in zip((185, 460), interrupcoes):
                    inicio = int(inicio_s * taxa)
                    for deslocamento, valor in enumerate(trecho):
                        if inicio + deslocamento >= len(amostras):
                            break
                        misto = amostras[inicio + deslocamento] + int(valor * 0.65)
                        amostras[inicio + deslocamento] = max(-32768, min(32767, misto))
            guardar_aiff(final, parametros, amostras)
            audio = RAIZ / "audios" / f"{id_}.m4a"
            audio.unlink()
            subprocess.run(["afconvert", "-f", "m4af", "-d", "aac", str(final), str(audio)], check=True)
            entrada = next(item for item in manifesto if item["id"] == id_)
            entrada["duracao_segundos"] = round(duracao(audio), 2)
            entrada["sha256"] = hashlib.sha256(audio.read_bytes()).hexdigest()
            entrada["efeitos"] = (["ruido"] if id_ == "02" else
                                  ["sobreposicao"] if id_ == "03" else
                                  ["ruido", "sobreposicao"])
            print(f"{id_}: efeitos aplicados, {entrada['duracao_segundos']} s")
    manifesto_path.write_text(json.dumps(manifesto, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
