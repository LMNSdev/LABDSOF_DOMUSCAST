"""T-05: o Prometheus e o Grafana da stack a correr (docker compose up), só por HTTP.

Como os testes da jornada, não importam nada de `app`. Variáveis de ambiente (sem
`E2E_PROMETHEUS_URL`, os testes são ignorados):
- `E2E_PROMETHEUS_URL`: ex. http://localhost:9090
- `E2E_GRAFANA_URL`: ex. http://localhost:3000. Usa o acesso anónimo só de leitura do
  docker-compose.yml; na VM o Grafana pede login e não se testa assim.
"""

import os
import time

import httpx
import pytest

PROMETHEUS_URL = os.getenv("E2E_PROMETHEUS_URL")
GRAFANA_URL = os.getenv("E2E_GRAFANA_URL")

pytestmark = pytest.mark.skipif(
    not PROMETHEUS_URL, reason="E2E_PROMETHEUS_URL não definida: a stack não está a correr"
)

# Os jobs de deploy/observabilidade/prometheus.yml.
ALVOS = {"api", "worker", "worker-calendario"}
DASHBOARD_UID = "domuscast-operacional"
# O Prometheus lê os alvos de 15 em 15 s e os Workers podem arrancar depois da API.
ESPERA_MAXIMA_S = 90


def _esperar(condicao, descricao: str, limite_s: float = ESPERA_MAXIMA_S):
    """Repete `condicao()` até devolver um valor verdadeiro ou passar o limite."""
    fim = time.monotonic() + limite_s
    while time.monotonic() < fim:
        try:
            valor = condicao()
        except httpx.HTTPError:
            valor = None
        if valor:
            return valor
        time.sleep(2)
    pytest.fail(f"Passaram {limite_s} s sem {descricao}.")


@pytest.fixture(scope="module")
def prometheus():
    with httpx.Client(base_url=PROMETHEUS_URL, timeout=15) as cliente:
        yield cliente


@pytest.fixture(scope="module")
def grafana():
    if not GRAFANA_URL:
        pytest.skip("E2E_GRAFANA_URL não definida")
    with httpx.Client(base_url=GRAFANA_URL, timeout=15) as cliente:
        _esperar(lambda: cliente.get("/api/health").status_code == 200, "o Grafana pronto")
        yield cliente


def test_prometheus_le_a_api_e_os_dois_workers(prometheus):
    def estado_dos_alvos():
        r = prometheus.get("/api/v1/targets", params={"state": "active"})
        r.raise_for_status()
        estado = {a["labels"]["job"]: a["health"] for a in r.json()["data"]["activeTargets"]}
        return estado if all(estado.get(job) == "up" for job in ALVOS) else None

    estado = _esperar(estado_dos_alvos, "os três alvos a responder no Prometheus")
    assert set(estado) == ALVOS


def test_metricas_da_api_chegam_ao_prometheus(prometheus):
    """O healthcheck do Docker chama o /health de 10 em 10 s, por isso há sempre pedidos."""

    def serie():
        r = prometheus.get("/api/v1/query", params={"query": 'pedidos_total{rota="/health"}'})
        r.raise_for_status()
        return r.json()["data"]["result"]

    resultado = _esperar(serie, "pedidos ao /health da API no Prometheus")
    assert resultado[0]["metric"]["job"] == "api"


def test_grafana_traz_o_dashboard_provisionado(grafana):
    r = grafana.get(f"/api/dashboards/uid/{DASHBOARD_UID}")
    assert r.status_code == 200, r.text
    dashboard = r.json()["dashboard"]
    titulos = {p["title"] for p in dashboard["panels"]}
    assert dashboard["title"] == "DomusCast: operação"
    assert {"Disponibilidade de POST /reportes", "Latência p95 de POST /reportes", "Alvos"} <= titulos


def test_grafana_consulta_o_prometheus_pela_fonte_de_dados(grafana):
    """A fonte de dados provisionada responde, como nos painéis (POST /api/ds/query)."""

    def frames():
        r = grafana.post(
            "/api/ds/query",
            json={
                "from": "now-5m",
                "to": "now",
                "queries": [
                    {
                        "refId": "A",
                        "datasource": {"type": "prometheus", "uid": "prometheus"},
                        "expr": "up",
                        "instant": True,
                        "range": False,
                    }
                ],
            },
        )
        r.raise_for_status()
        return r.json()["results"]["A"].get("frames")

    assert _esperar(frames, "resultados do Prometheus através do Grafana")
