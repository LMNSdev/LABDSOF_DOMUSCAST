"""Percurso da API até ao Worker em base isolada, sem chamadas externas."""

import importlib
import wave

from executar import executar

processor = importlib.import_module("app.worker.processor")


def test_upload_worker_e_rascunho_privado(tmp_path, monkeypatch):
    class ProviderFalso:
        def transcrever(self, _caminho):
            return "Aprovamos reparar o portão por cem euros."

        def gerar_rascunho(self, _texto):
            return "Gerado por IA. Pendente de revisão.\n\nDecisões propostas:\n1. Reparar o portão\n   Excerto: «reparar o portão por cem euros»"

        def close(self):
            pass

    monkeypatch.setattr(processor, "OpenAIProvider", ProviderFalso)
    caminhos = []
    for id_ in range(1, 11):
        caminho = tmp_path / f"{id_:02d}.wav"
        with wave.open(str(caminho), "wb") as ficheiro:
            ficheiro.setnchannels(1)
            ficheiro.setsampwidth(2)
            ficheiro.setframerate(16000)
            ficheiro.writeframes(b"\0\0" * 16000)
        caminhos.append(caminho)
    saida = tmp_path / "resultados"
    saida.mkdir()
    executar(caminhos, saida, ensaio=True)
    import json

    resultados = [json.loads(caminho.read_text()) for caminho in sorted(saida.glob("*.json"))]
    assert len(resultados) == 10
    assert all(item["estado"] == "pendente_revisao" for item in resultados)
    assert all(item["sem_publicacao_antes_aprovacao"] for item in resultados)
    assert all(item["tipo"] == "ensaio_tts" for item in resultados)
