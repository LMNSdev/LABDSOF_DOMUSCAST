import 'dart:convert';

import 'package:domuscast/local/envio_fila.dart';
import 'package:domuscast/local/estado_reportes.dart';
import 'package:domuscast/local/lembretes.dart';
import 'package:domuscast/local/queue_db.dart';
import 'package:domuscast/local/reportes_cache.dart';
import 'package:domuscast/local/reunioes_cache.dart';
import 'package:domuscast/screens/definicoes_screen.dart';
import 'package:domuscast/screens/home_screen.dart';
import 'package:domuscast/screens/reportes_list_screen.dart';
import 'package:domuscast/services/api_service.dart';
import 'package:domuscast/services/preferencias.dart';
import 'package:domuscast/services/sessao_residente.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// US-11: notificação local quando um reporte do residente muda de estado.

http.Response _json(Object body, [int status = 200]) => http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

const _marta = SessaoResidente(credencial: 'credencial-marta', nome: 'Marta Silva', fracao: 'A');
final _autorMarta = SessaoEnvio(credencial: _marta.credencial, administrador: false).autor;

Map<String, dynamic> _reporte(int id, String estado, String atualizadoEm) => {
      'id': id,
      'descricao': 'Avaria $id',
      'estado': estado,
      'criado_em': '2026-12-01T09:00:00Z',
      'atualizado_em': atualizadoEm,
      'meu': true,
    };

/// API falsa de `GET /reportes`; [pedidos] guarda os pedidos feitos.
class _ApiFalsa {
  final List<Uri> pedidos = [];
  List<Map<String, dynamic>> reportes;
  int estado = 200;
  bool semRede = false;

  _ApiFalsa(this.reportes);

  ApiService get api => ApiService(
        baseUrl: 'http://api.test',
        client: MockClient((request) async {
          pedidos.add(request.url);
          if (semRede) throw http.ClientException('sem rede');
          if (estado != 200) return _json({'codigo': 'credencial_invalida'}, estado);
          return _json(reportes);
        }),
      );
}

class _NotificadorQueFalha implements NotificadorEstados {
  @override
  Future<void> mostrar(NotificacaoEstado notificacao) async => throw Exception('sem autorização');
}

void main() {
  late _ApiFalsa api;
  late MemoriaGuardaEstados guarda;
  late MemoriaNotificadorEstados notificador;
  late MemoriaPreferencias preferencias;
  late MemoriaSessaoResidenteStore sessoes;

  setUp(() {
    api = _ApiFalsa([
      _reporte(12, 'aberto', '2026-12-01T09:00:00Z'),
      _reporte(9, 'em_curso', '2026-12-02T10:00:00Z'),
    ]);
    guarda = MemoriaGuardaEstados();
    notificador = MemoriaNotificadorEstados();
    preferencias = MemoriaPreferencias();
    sessoes = MemoriaSessaoResidenteStore(_marta);
  });

  Future<ResultadoSincronizacao> sincronizar({NotificadorEstados? outroNotificador}) => sincronizarEstados(
        api: api.api,
        sessoes: sessoes,
        preferencias: preferencias,
        guarda: guarda,
        notificador: outroNotificador ?? notificador,
      );

  group('Sincronização em segundo plano', () {
    test('a primeira sincronização só guarda os estados, sem notificar', () async {
      expect(await sincronizar(), ResultadoSincronizacao.primeira);

      expect(notificador.mostradas, isEmpty);
      expect(guarda.guardados!.estados, {12: 'aberto', 9: 'em_curso'});
      expect(guarda.guardados!.desde, DateTime.utc(2026, 12, 2, 10));
      // Os reportes do residente, autor ou co-reporter, sem data na primeira vez.
      expect(api.pedidos.single.path, '/reportes');
      expect(api.pedidos.single.queryParameters, {'filtro': 'meus'});
    });

    test('uma mudança de estado gera uma notificação, com texto mínimo', () async {
      await sincronizar();
      api.reportes = [_reporte(12, 'em_curso', '2026-12-03T14:05:00Z')];

      expect(await sincronizar(), ResultadoSincronizacao.feita);

      expect(notificador.mostradas, [const NotificacaoEstado(reporteId: 12, estado: 'em_curso')]);
      final n = notificador.mostradas.single;
      expect(n.texto, 'Reporte #12: Em curso');
      expect(n.payload, 'reporte:12');
      // Pede só o que mudou desde o maior `atualizado_em` recebido (relógio da API).
      expect(api.pedidos.last.queryParameters, {
        'filtro': 'meus',
        'atualizado_desde': '2026-12-02T10:00:00.000Z',
      });
      expect(guarda.guardados!.estados, {12: 'em_curso', 9: 'em_curso'});
      expect(guarda.guardados!.desde, DateTime.utc(2026, 12, 3, 14, 5));
    });

    test('sem mudança de estado não há notificação', () async {
      await sincronizar();
      // O reporte com o `atualizado_em` igual ao pedido volta, com o mesmo estado.
      api.reportes = [_reporte(9, 'em_curso', '2026-12-02T10:00:00Z')];

      expect(await sincronizar(), ResultadoSincronizacao.feita);

      expect(notificador.mostradas, isEmpty);
    });

    test('a mesma mudança não é notificada duas vezes', () async {
      await sincronizar();
      api.reportes = [_reporte(12, 'resolvido', '2026-12-03T14:05:00Z')];
      await sincronizar();
      await sincronizar();

      expect(notificador.mostradas, [const NotificacaoEstado(reporteId: 12, estado: 'resolvido')]);
    });

    test('uma notificação por reporte que mudou', () async {
      await sincronizar();
      api.reportes = [
        _reporte(12, 'resolvido', '2026-12-03T14:05:00Z'),
        _reporte(9, 'resolvido', '2026-12-03T14:00:00Z'),
      ];

      await sincronizar();

      expect(notificador.mostradas.map((n) => n.texto), ['Reporte #9: Resolvido', 'Reporte #12: Resolvido']);
      expect(notificador.mostradas.map((n) => n.id).toSet(), hasLength(2));
    });

    test('um reporte novo ainda Aberto só fica guardado', () async {
      await sincronizar();
      api.reportes = [_reporte(20, 'aberto', '2026-12-04T08:00:00Z')];

      await sincronizar();
      expect(notificador.mostradas, isEmpty);
      expect(guarda.guardados!.estados[20], 'aberto');

      api.reportes = [_reporte(20, 'em_curso', '2026-12-05T08:00:00Z')];
      await sincronizar();
      expect(notificador.mostradas.single.texto, 'Reporte #20: Em curso');
    });

    test('um reporte novo que já mudou antes da sincronização seguinte é notificado', () async {
      // Enviado e posto Em curso no mesmo intervalo: todos começam Abertos.
      api.reportes = [];
      await sincronizar();
      api.reportes = [_reporte(1, 'em_curso', '2026-12-04T08:10:00Z')];

      await sincronizar();

      expect(notificador.mostradas.single.texto, 'Reporte #1: Em curso');
    });

    test('a data pedida nunca recua', () async {
      await sincronizar();
      api.reportes = [_reporte(12, 'aberto', '2026-12-01T09:00:00Z')];

      await sincronizar();

      expect(guarda.guardados!.desde, DateTime.utc(2026, 12, 2, 10));
    });

    test('401 pára a tarefa e apaga os estados', () async {
      await sincronizar();
      api.estado = 401;

      expect(await sincronizar(), ResultadoSincronizacao.parada);

      expect(guarda.guardados, isNull);
      expect(notificador.mostradas, isEmpty);
    });

    test('sem residente no telemóvel, a tarefa pára sem pedir nada', () async {
      sessoes = MemoriaSessaoResidenteStore();

      expect(await sincronizar(), ResultadoSincronizacao.parada);

      expect(api.pedidos, isEmpty);
    });

    test('desligadas nas Definições, não há pedido', () async {
      preferencias.notificacoes = false;

      expect(await sincronizar(), ResultadoSincronizacao.desligada);

      expect(api.pedidos, isEmpty);
    });

    test('sem rede ou com a API em baixo, os estados ficam como estavam', () async {
      await sincronizar();
      final antes = guarda.guardados!.toJson();

      api.semRede = true;
      expect(await sincronizar(), ResultadoSincronizacao.falhou);
      api
        ..semRede = false
        ..estado = 503;
      expect(await sincronizar(), ResultadoSincronizacao.falhou);

      expect(guarda.guardados!.toJson(), antes);
      expect(notificador.mostradas, isEmpty);
    });

    test('outra identidade no telemóvel recomeça como na primeira vez', () async {
      await sincronizar();
      sessoes = MemoriaSessaoResidenteStore(
        const SessaoResidente(credencial: 'credencial-rui', nome: 'Rui Costa', fracao: 'B'),
      );
      api.reportes = [_reporte(12, 'resolvido', '2026-12-03T14:05:00Z')];

      expect(await sincronizar(), ResultadoSincronizacao.primeira);

      expect(notificador.mostradas, isEmpty);
      expect(api.pedidos.last.queryParameters, {'filtro': 'meus'});
      expect(guarda.guardados!.estados, {12: 'resolvido'});
    });

    test('sem autorização para notificar, os estados ficam guardados na mesma', () async {
      await sincronizar();
      api.reportes = [_reporte(12, 'em_curso', '2026-12-03T14:05:00Z')];

      expect(await sincronizar(outroNotificador: _NotificadorQueFalha()), ResultadoSincronizacao.feita);

      expect(guarda.guardados!.estados[12], 'em_curso');
    });

    test('os estados guardados sobrevivem ao JSON', () {
      final estados = EstadosConhecidos(
        autor: _autorMarta,
        desde: DateTime.utc(2026, 12, 3, 14, 5),
        estados: const {12: 'em_curso', 9: 'resolvido'},
      );

      final lidos = EstadosConhecidos.fromJson(
        jsonDecode(jsonEncode(estados.toJson())) as Map<String, dynamic>,
      );

      expect(lidos.toJson(), estados.toJson());
    });
  });

  group('Notificação', () {
    test('os ids não colidem com os lembretes das reuniões (US-27)', () {
      const n = NotificacaoEstado(reporteId: 3, estado: 'resolvido');

      expect(n.id, isNot(3));
      expect(n.id, greaterThanOrEqualTo(kBaseIdNotificacaoReporte));
    });

    test('tocar numa notificação de estado pede o reporte; num lembrete, as reuniões', () {
      addTearDown(() {
        abrirReportePedido.value = null;
        abrirReunioesPedido.value = false;
      });

      tratarToqueNotificacao('reporte:12');
      expect(abrirReportePedido.value, 12);
      expect(abrirReunioesPedido.value, isFalse);

      abrirReportePedido.value = null;
      tratarToqueNotificacao('2026-12-15T18:00:00.000Z');
      expect(abrirReportePedido.value, isNull);
      expect(abrirReunioesPedido.value, isTrue);
      expect(reporteDoPayload('reporte:abc'), isNull);
    });
  });

  group('Agendamento, Definições e autorização', () {
    late MemoriaAgendador agendador;
    late MemoriaLembretes autorizacao;

    NotificacoesEstado notificacoes() => NotificacoesEstado(
          preferencias: preferencias,
          agendador: agendador,
          guarda: guarda,
          autorizacao: autorizacao,
        );

    setUp(() {
      agendador = MemoriaAgendador();
      autorizacao = MemoriaLembretes(autorizado: false, concedeAoPedir: true);
    });

    test('ligadas, arrancar agenda a tarefa; desligadas, não', () async {
      await notificacoes().arrancar();
      expect(agendador.ligado, isTrue);

      agendador = MemoriaAgendador();
      preferencias.notificacoes = false;
      await notificacoes().arrancar();
      expect(agendador.ligado, isFalse);
    });

    test('desligar pára a tarefa e esquece os estados; ligar pede a autorização', () async {
      guarda.guardados = EstadosConhecidos(autor: _autorMarta, estados: const {12: 'aberto'});
      agendador.ligado = true;

      await notificacoes().definir(false);
      expect(preferencias.notificacoes, isFalse);
      expect(agendador.ligado, isFalse);
      expect(guarda.guardados, isNull);

      await notificacoes().definir(true);
      expect(preferencias.notificacoes, isTrue);
      expect(agendador.ligado, isTrue);
      expect(autorizacao.pedidos, 1);
    });

    test('só pergunta uma vez, e não se o Android já autoriza', () async {
      expect(await notificacoes().devePerguntar(), isTrue);

      await notificacoes().responder(permitir: false);
      expect(autorizacao.pedidos, 0);
      expect(await notificacoes().devePerguntar(), isFalse);

      preferencias.explicadas = false;
      autorizacao.autorizado = true;
      expect(await notificacoes().devePerguntar(), isFalse);

      autorizacao.autorizado = false;
      preferencias.notificacoes = false;
      expect(await notificacoes().devePerguntar(), isFalse);
    });

    test('a identidade removida (401) pára a tarefa', () async {
      agendador.ligado = true;
      guarda.guardados = EstadosConhecidos(autor: _autorMarta);

      await notificacoes().parar();

      expect(agendador.ligado, isFalse);
      expect(guarda.guardados, isNull);
    });

    Future<void> enviarReporte(WidgetTester tester) async {
      await tester.tap(find.text('Reportar avaria'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField).first, 'Luz da escada fundida');
      await tester.ensureVisible(find.text('Submeter reporte'));
      await tester.tap(find.text('Submeter reporte'));
      await tester.pumpAndSettle();
    }

    Future<void> abrirLista(WidgetTester tester) async {
      final api = ApiService(
        baseUrl: 'http://api.test',
        client: MockClient((request) async {
          if (request.method == 'POST') {
            return _json(_reporte(42, 'aberto', '2026-12-03T14:05:00Z'), 201);
          }
          if (request.url.path == '/progresso') {
            return _json({'periodo': '2026-12', 'resolvidos': 0, 'abertos': 1});
          }
          if (request.url.path == '/identidades/me') return _json({'nome': 'Marta Silva'});
          return _json(<Object>[]);
        }),
      );
      await tester.pumpWidget(MaterialApp(
        home: ReportesListScreen(
          api: api,
          credencial: _marta.credencial,
          nomeResidente: _marta.nome,
          fila: MemoriaFilaLocal(),
          cache: MemoriaCacheReportes(),
          preferencias: preferencias,
          notificacoesEstado: notificacoes(),
        ),
      ));
      await tester.pumpAndSettle();
    }

    testWidgets('depois do primeiro reporte enviado, pergunta; "Permitir" pede a autorização',
        (tester) async {
      await abrirLista(tester);

      await enviarReporte(tester);

      expect(find.text(kPerguntaNotificacoes), findsOneWidget);
      expect(find.text(kExplicacaoNotificacoes), findsOneWidget);
      await tester.tap(find.text('Permitir notificações'));
      await tester.pumpAndSettle();
      expect(autorizacao.pedidos, 1);
      expect(preferencias.explicadas, isTrue);

      // No reporte seguinte já não pergunta.
      await enviarReporte(tester);
      expect(find.text(kPerguntaNotificacoes), findsNothing);
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('"Agora não" não pede a autorização e a app continua', (tester) async {
      await abrirLista(tester);

      await enviarReporte(tester);
      await tester.tap(find.text('Agora não'));
      await tester.pumpAndSettle();

      expect(autorizacao.pedidos, 0);
      expect(preferencias.explicadas, isTrue);
      expect(find.text('Reportar avaria'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('já autorizadas (ex.: pela US-27), não pergunta', (tester) async {
      autorizacao.autorizado = true;
      await abrirLista(tester);

      await enviarReporte(tester);

      expect(find.text(kPerguntaNotificacoes), findsNothing);
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('interruptor "Notificações de estado" nas Definições', (tester) async {
      agendador.ligado = true;
      await tester.pumpWidget(MaterialApp(
        home: DefinicoesScreen(preferencias: preferencias, notificacoesEstado: notificacoes()),
      ));
      await tester.pumpAndSettle();

      final interruptor = find.widgetWithText(SwitchListTile, 'Notificações de estado');
      expect(interruptor, findsOneWidget);
      expect(tester.widget<SwitchListTile>(interruptor).value, isTrue);

      await tester.tap(interruptor);
      await tester.pumpAndSettle();

      expect(tester.widget<SwitchListTile>(interruptor).value, isFalse);
      expect(preferencias.notificacoes, isFalse);
      expect(agendador.ligado, isFalse);
      // O interruptor é lido como tal pelo TalkBack, com o estado.
      expect(
        tester.getSemantics(interruptor),
        isSemantics(
          label: 'Notificações de estado\nQuando um reporte seu muda de estado.',
          hasToggledState: true,
          isToggled: false,
          hasTapAction: true,
        ),
      );
    });

    testWidgets('sem notificações de estado (administrador), não há interruptor', (tester) async {
      await tester.pumpWidget(MaterialApp(home: DefinicoesScreen(preferencias: preferencias)));
      await tester.pumpAndSettle();

      expect(find.text('Notificações de estado'), findsNothing);
      expect(find.text('Indicador do prédio'), findsOneWidget);
    });
  });

  group('Ecrã principal', () {
    late MemoriaAgendador agendador;

    ApiService apiComDetalhe() => ApiService(
          baseUrl: 'http://api.test',
          client: MockClient((request) async {
            if (request.url.path == '/reportes/7') {
              return _json({
                ..._reporte(7, 'em_curso', '2026-12-03T14:05:00Z'),
                'historico': [
                  {'estado_novo': 'aberto', 'criado_em': '2026-12-01T09:00:00Z'},
                  {
                    'estado_anterior': 'aberto',
                    'estado_novo': 'em_curso',
                    'nota': 'Eletricista chamado',
                    'criado_em': '2026-12-03T14:05:00Z',
                  },
                ],
              });
            }
            if (request.url.path == '/progresso') {
              return _json({'periodo': '2026-12', 'resolvidos': 0, 'abertos': 1});
            }
            if (request.url.path == '/identidades/me') return _json({'nome': 'Marta Silva'});
            if (request.url.path == '/reportes') return _json([_reporte(7, 'em_curso', '2026-12-03T14:05:00Z')]);
            return _json(<Object>[]);
          }),
        );

    setUp(() => agendador = MemoriaAgendador());
    tearDown(() => abrirReportePedido.value = null);

    Future<void> abrirHome(WidgetTester tester, {int? pedido}) async {
      abrirReportePedido.value = pedido;
      await tester.pumpWidget(MaterialApp(
        home: HomeScreen(
          api: apiComDetalhe(),
          sessaoResidente: _marta,
          storeResidente: MemoriaSessaoResidenteStore(_marta),
          fila: MemoriaFilaLocal(),
          cacheReportes: MemoriaCacheReportes(),
          cacheReunioes: MemoriaCacheReunioes(),
          lembretes: MemoriaLembretes(autorizado: true, explicado: true),
          preferencias: preferencias,
          separadorInicial: Separador.reunioes,
          notificacoesEstado: NotificacoesEstado(
            preferencias: preferencias,
            agendador: agendador,
            guarda: guarda,
            autorizacao: MemoriaLembretes(autorizado: true),
          ),
        ),
      ));
      await tester.pumpAndSettle();
    }

    testWidgets('com um residente, a tarefa fica agendada ao abrir a app', (tester) async {
      await abrirHome(tester);

      expect(agendador.ligado, isTrue);
    });

    testWidgets('a notificação que abriu a app abre o reporte, no separador Reportes', (tester) async {
      await abrirHome(tester, pedido: 7);

      expect(find.text('Reporte #7'), findsOneWidget);
      expect(find.text('Eletricista chamado'), findsOneWidget);
      expect(abrirReportePedido.value, isNull);
      final barra = tester.widget<NavigationBar>(find.byType(NavigationBar));
      expect(barra.selectedIndex, 0);
    });

    testWidgets('com a app aberta, tocar na notificação abre o reporte', (tester) async {
      await abrirHome(tester);
      expect(find.text('Reporte #7'), findsNothing);

      abrirReportePedido.value = 7;
      await tester.pumpAndSettle();

      expect(find.text('Reporte #7'), findsOneWidget);
      // "Voltar" regressa à lista dos Reportes.
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Reporte #7'), findsNothing);
      expect(find.text('Reportar avaria'), findsOneWidget);
    });
  });
}
