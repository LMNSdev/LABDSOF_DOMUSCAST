// T-04: teste de carga de POST /reportes e GET /reportes (8.7, 8.10).
// Corre no contentor do k6, na rede interna do Compose (docker-compose.carga.yml):
//   docker compose --profile carga -f docker-compose.yml -f docker-compose.carga.yml run --rm k6
// Resultados e decisões: docs/sprintC/carga.md.
//
// Modelo de tráfego: a app de cada residente pede a lista de reportes de 30 em 30 s
// enquanto o ecrã está visível (US-03) e cria reportes muito menos vezes. Por isso 90%
// dos pedidos são GET /reportes e 10% são POST /reportes. Cada escalão mantém um ritmo
// fixo de pedidos por segundo durante 1 minuto; entre escalões há 15 s de pausa.
// No fim, o teardown mede quanto tempo a API demora a voltar a responder ao /health (#196).
import http from 'k6/http';
import { check, sleep } from 'k6';
import exec from 'k6/execution';
import { Trend } from 'k6/metrics';

const API = __ENV.API_URL || 'http://api:8000';
const ESCALOES = (__ENV.ESCALOES || '10,25,50,100,200').split(',').map(Number);
const DURACAO_S = 60;
const PAUSA_S = 15;
const PASSO_S = DURACAO_S + PAUSA_S;
// Um prédio de tamanho médio (1. Relatório de Problema: 8 a 60 frações), um residente por fração.
const RESIDENTES = 20;
// A lista lida tem sempre o mesmo tamanho: 150 reportes, um ano de um prédio grande. Os
// reportes criados durante o teste vão para outro condomínio, para o GET não crescer.
const REPORTES_INICIAIS = 150;
const PERCENTAGEM_ESCRITA = 0.1;
const FRONTEIRA = 'carga-domuscast';
// #196: antes da correção, a API não respondia ao /health nem duas horas depois do teste.
const RECUPERACAO_MAX_S = 60;
const recuperacao = new Trend('recuperacao_health_s');

const cenarios = {};
const limiares = {};
ESCALOES.forEach((ritmo, i) => {
  const nome = `escalao_${ritmo}`;
  cenarios[nome] = {
    executor: 'constant-arrival-rate',
    exec: 'pedido',
    rate: ritmo,
    timeUnit: '1s',
    duration: `${DURACAO_S}s`,
    startTime: `${i * PASSO_S}s`,
    preAllocatedVUs: Math.min(ritmo * 2, 300),
    maxVUs: 300,
    tags: { escalao: String(ritmo) },
  };
  // Os limiares são os alvos de 8.7. Também criam as submétricas do resumo por escalão.
  limiares[`http_req_duration{escalao:${ritmo},rota:post_reportes}`] = ['p(95)<1000'];
  limiares[`http_req_duration{escalao:${ritmo},rota:get_reportes}`] = ['p(95)<1000'];
  limiares[`http_req_failed{escalao:${ritmo}}`] = ['rate<0.01'];
  limiares[`http_reqs{escalao:${ritmo}}`] = ['count>=0'];
  limiares[`dropped_iterations{scenario:${nome}}`] = ['count>=0'];
});
limiares.recuperacao_health_s = [`max<${RECUPERACAO_MAX_S}`];

export const options = {
  scenarios: cenarios,
  thresholds: limiares,
  setupTimeout: '5m',
  teardownTimeout: '2m',
  // O k6 não guarda as respostas da carga; o setup pede-as quando precisa delas.
  discardResponseBodies: true,
  summaryTrendStats: ['avg', 'med', 'p(95)', 'p(99)', 'max'],
};

function json(r, esperado, descricao) {
  if (r.status !== esperado) {
    exec.test.abort(`${descricao}: esperava ${esperado} e veio ${r.status}`);
  }
  return JSON.parse(r.body);
}

function corpoReporte(descricao) {
  return `--${FRONTEIRA}\r\nContent-Disposition: form-data; name="descricao"\r\n\r\n${descricao}\r\n--${FRONTEIRA}--\r\n`;
}

function reportar(credencial, descricao, chave, tags) {
  return http.post(`${API}/reportes`, corpoReporte(descricao), {
    headers: {
      Authorization: `Bearer ${credencial}`,
      'Idempotency-Key': chave,
      'Content-Type': `multipart/form-data; boundary=${FRONTEIRA}`,
    },
    tags,
    timeout: '10s',
  });
}

function criarCondominio(nome) {
  const texto = { responseType: 'text', headers: { 'Content-Type': 'application/json' } };
  const condominio = json(
    http.post(`${API}/condominios`, JSON.stringify({ nome, nome_admin: 'Administrador Carga', n_fracoes: RESIDENTES }), texto),
    201, 'POST /condominios (limite de 5 por hora por IP: reiniciar a API se for preciso)',
  );
  const admin = { responseType: 'text', headers: { Authorization: `Bearer ${condominio.credencial_admin}` } };
  const fracoes = json(http.get(`${API}/condominios/${condominio.id}/fracoes`, admin), 200, 'GET /fracoes');
  return fracoes.map((fracao, i) => {
    const qr = json(http.post(`${API}/fracoes/${fracao.id}/qr`, null, admin), 201, 'POST /fracoes/{id}/qr');
    const identidade = json(
      http.post(`${API}/identidades`, JSON.stringify({ token: qr.token, nome: `Residente ${i + 1}` }), texto),
      201, 'POST /identidades',
    );
    return identidade.credencial;
  });
}

export function setup() {
  const sufixo = Date.now();
  const leitura = criarCondominio(`Carga leitura ${sufixo}`);
  const escrita = criarCondominio(`Carga escrita ${sufixo}`);
  for (let i = 0; i < REPORTES_INICIAIS; i++) {
    const r = reportar(leitura[i % leitura.length], `Reporte inicial ${i + 1}: luz fundida no patamar`, `inicial-${i}`, { rota: 'setup' });
    if (r.status !== 201) exec.test.abort(`POST /reportes inicial: veio ${r.status}`);
  }
  // Início do primeiro escalão, para ler a CPU e a memória de cada um no Prometheus.
  return { leitura, escrita, inicio: Date.now() };
}

export function pedido(dados) {
  const vu = exec.vu.idInTest;
  if (Math.random() < PERCENTAGEM_ESCRITA) {
    const r = reportar(
      dados.escrita[vu % dados.escrita.length],
      `Lâmpada fundida no patamar (${exec.scenario.name}, ${exec.scenario.iterationInTest})`,
      `${exec.scenario.name}-${exec.scenario.iterationInTest}`,
      { rota: 'post_reportes' },
    );
    check(r, { 'POST /reportes 201': (x) => x.status === 201 });
  } else {
    const r = http.get(`${API}/reportes`, {
      headers: { Authorization: `Bearer ${dados.leitura[vu % dados.leitura.length]}` },
      tags: { rota: 'get_reportes' },
      timeout: '10s',
    });
    check(r, { 'GET /reportes 200': (x) => x.status === 200 });
  }
}

// Corre depois do último escalão, quando o k6 já não tem pedidos em curso.
export function teardown() {
  const inicio = Date.now();
  while ((Date.now() - inicio) / 1000 < RECUPERACAO_MAX_S) {
    const r = http.get(`${API}/health`, { timeout: '5s', tags: { rota: 'health' } });
    if (r.status === 200) {
      recuperacao.add((Date.now() - inicio) / 1000);
      return;
    }
    sleep(1);
  }
  recuperacao.add(RECUPERACAO_MAX_S);
}

function valor(data, metrica, campo) {
  const m = data.metrics[metrica];
  return m && m.values[campo] !== undefined ? m.values[campo] : null;
}

function ms(x) {
  return x === null ? null : Math.round(x * 10) / 10;
}

export function handleSummary(data) {
  const inicio = data.setup_data ? data.setup_data.inicio : null;
  const escaloes = ESCALOES.map((ritmo, i) => {
    const pedidos = valor(data, `http_reqs{escalao:${ritmo}}`, 'count') || 0;
    const taxaErro = valor(data, `http_req_failed{escalao:${ritmo}}`, 'rate');
    const p95Post = valor(data, `http_req_duration{escalao:${ritmo},rota:post_reportes}`, 'p(95)');
    const p95Get = valor(data, `http_req_duration{escalao:${ritmo},rota:get_reportes}`, 'p(95)');
    return {
      ritmo_pedido_por_s: ritmo,
      inicio: inicio ? new Date(inicio + i * PASSO_S * 1000).toISOString() : null,
      fim: inicio ? new Date(inicio + (i * PASSO_S + DURACAO_S) * 1000).toISOString() : null,
      pedidos,
      ritmo_obtido_por_s: Math.round((pedidos / DURACAO_S) * 10) / 10,
      p95_post_ms: ms(p95Post),
      p95_get_ms: ms(p95Get),
      p99_get_ms: ms(valor(data, `http_req_duration{escalao:${ritmo},rota:get_reportes}`, 'p(99)')),
      taxa_erro: taxaErro,
      iteracoes_perdidas: valor(data, `dropped_iterations{scenario:escalao_${ritmo}}`, 'count') || 0,
      cumpre_p95: p95Post !== null && p95Get !== null && p95Post < 1000 && p95Get < 1000,
      cumpre_disponibilidade: taxaErro !== null && taxaErro < 0.01,
    };
  });
  const resumo = {
    data: new Date().toISOString(),
    api: API,
    residentes_por_condominio: RESIDENTES,
    reportes_na_lista: REPORTES_INICIAIS,
    percentagem_escrita: PERCENTAGEM_ESCRITA,
    duracao_escalao_s: DURACAO_S,
    escaloes,
    recuperacao_health_s: valor(data, 'recuperacao_health_s', 'max'),
  };
  const cabecalho = 'ritmo/s  obtido/s  p95 POST ms  p95 GET ms  erros   perdidas  p95<1s  disp>=99%';
  const ou = (x) => (x === null ? '-' : String(x));
  const linhas = escaloes.map((e) => [
    String(e.ritmo_pedido_por_s).padStart(7),
    String(e.ritmo_obtido_por_s).padStart(9),
    ou(e.p95_post_ms).padStart(12),
    ou(e.p95_get_ms).padStart(11),
    (e.taxa_erro === null ? '-' : `${(e.taxa_erro * 100).toFixed(2)}%`).padStart(7),
    String(e.iteracoes_perdidas).padStart(9),
    (e.cumpre_p95 ? 'sim' : 'NÃO').padStart(7),
    (e.cumpre_disponibilidade ? 'sim' : 'NÃO').padStart(10),
  ].join(' '));
  const r = resumo.recuperacao_health_s;
  const recuperou = r === null ? 'Recuperação: sem medida (o teardown não correu).'
    : r < RECUPERACAO_MAX_S ? `Recuperação: o /health respondeu ${r.toFixed(1)} s depois do fim da carga.`
      : `Recuperação: o /health não respondeu em ${RECUPERACAO_MAX_S} s depois do fim da carga.`;
  const texto = ['', 'T-04: resultados por escalão', cabecalho, ...linhas, '', recuperou, '',
    'Um escalão que não cumpre faz o k6 terminar com o código 99: é o limite que o teste procura.', ''].join('\n');
  return {
    stdout: texto,
    '/resultados/resumo.json': JSON.stringify(resumo, null, 2),
    '/resultados/resumo.txt': texto,
  };
}
