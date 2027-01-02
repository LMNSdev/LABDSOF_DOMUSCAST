"""Casos mínimos para WER, excertos e revisão cruzada da T-02."""

import pytest
from medir import avaliar, citacoes, resumir


def exemplo():
    referencia = {
        "revisto_em": "2026-12-30T12:00:00+00:00",
        "transcricao_manual": "Aprovamos reparar o portão por cem euros.",
        "decisoes": [{"id": "D1"}], "factos_criticos": [{"tipo": "montante"}],
    }
    resultado = {
        "id": "01", "tipo": "avaliacao_formal", "estado": "pendente_revisao",
        "avaliacao_em": "2026-12-31T12:00:00+00:00",
        "transcricao": "Aprovamos reparar o portão por cem euros.",
        "rascunho": "Decisões propostas:\n1. Reparar o portão\n   Excerto: «reparar o portão por cem euros»",
        "latencia_segundos": 12, "sem_publicacao_antes_aprovacao": True,
        "custo_real_usd": None,
    }
    pessoa = {
        "nome": "Ana", "decisoes_cobertas": ["D1"],
        "factos_criticos_corretos": [1], "factos_criticos_incertos": [],
        "afirmacoes_sem_suporte": 0, "citacoes_pertinentes": True,
        "erros_nomes_transcricao": 0, "erros_numeros_transcricao": 0,
        "esforco_manual_segundos": 100, "esforco_ia_segundos": 70,
    }
    revisoes = {"revisores": [pessoa, {**pessoa, "nome": "Rui"}]}
    return referencia, resultado, revisoes


def test_wer_e_citacoes_existentes():
    referencia, resultado, revisoes = exemplo()
    medida = avaliar("01", referencia, resultado, revisoes)
    assert medida["wer"] == 0
    assert medida["citacoes"]["citacoes_em_falta"] == 0
    assert medida["acordo_revisores"]
    assert resumir([medida])["cobertura_media"] == 1
    assert resumir([medida])["custo_real_medio_usd"] is None


def test_citacao_ausente_e_divergencia_humana():
    referencia, resultado, revisoes = exemplo()
    resultado["rascunho"] = "Decisões propostas:\n1. Reparar o portão\n   Excerto não encontrado na transcrição; confirmar antes de aprovar."
    revisoes["revisores"][1]["decisoes_cobertas"] = []
    medida = avaliar("01", referencia, resultado, revisoes)
    assert medida["citacoes"]["citacoes_em_falta"] == 1
    assert not medida["acordo_revisores"]
    assert resumir([medida])["cobertura_media"] is None


def test_recusa_revisores_iguais():
    referencia, resultado, revisoes = exemplo()
    revisoes["revisores"][1]["nome"] = "Ana"
    with pytest.raises(ValueError, match="dois revisores"):
        avaliar("01", referencia, resultado, revisoes)


def test_recusa_tts_como_avaliacao_formal():
    referencia, resultado, revisoes = exemplo()
    resultado["tipo"] = "ensaio_tts"
    with pytest.raises(ValueError, match="ensaio"):
        avaliar("01", referencia, resultado, revisoes)


def test_citacao_literal_nao_pertinente_exige_revisao():
    medida = citacoes("1. Obra nova\n   Excerto: «obra antiga»", "A obra antiga foi revogada")
    assert medida["citacoes_existentes"] == 1
    # A pertinência é decidida pelos revisores, não por coincidência textual.
