import 'dart:convert';

import 'package:domuscast/local/queue_db.dart';
import 'package:domuscast/local/reportes_cache.dart';
import 'package:domuscast/screens/definicoes_screen.dart';
import 'package:domuscast/screens/reportes_list_screen.dart';
import 'package:domuscast/services/api_service.dart';
import 'package:domuscast/services/preferencias.dart';
import 'package:domuscast/widgets/indicador_progresso.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

http.Response _json(Object body, [int status = 200]) => http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

const _dezembro = {'periodo': '2026-12', 'resolvidos': 5, 'abertos': 2};

/// API falsa com a lista de reportes e o progresso; [pedidos] guarda os caminhos pedidos.
/// Enquanto [comRede] devolver `false`, todos os pedidos falham como sem rede.
ApiService _api(
  List<String> pedidos, {
  Map<String, Object> progresso = _dezembro,
  int estadoProgresso = 200,
  bool Function()? comRede,
}) =>
    ApiService(
      baseUrl: 'http://api.test',
      client: MockClient((request) async {
        pedidos.add(request.url.path);
        if (comRede != null && !comRede()) throw http.ClientException('sem rede');
        if (request.url.path == '/progresso') {
          if (request.url.queryParameters['periodo'] != 'mes') return _json({}, 422);
          return estadoProgresso == 200
              ? _json(progresso)
              : _json({'codigo': 'servico_indisponivel'}, estadoProgresso);
        }
        return _json([
          {
            'id': 1,
            'descricao': 'Luz da escada',
            'estado': 'aberto',
            'criado_em': '2026-12-01T09:00:00Z',
            'atualizado_em': '2026-12-01T09:00:00Z',
            'meu': false,
          },
        ]);
      }),
    );

Future<void> _abrir(
  WidgetTester tester,
  ApiService api,
  Preferencias preferencias, {
  bool residente = true,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: ReportesListScreen(
        api: api,
        credencial: residente ? 'residente' : 'admin',
        podeReportar: residente,
        fila: MemoriaFilaLocal(),
        cache: MemoriaCacheReportes(),
        preferencias: preferencias,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

int _pedidosProgresso(List<String> pedidos) => pedidos.where((p) => p == '/progresso').length;

/// O armazenamento falha ao guardar (ex.: o Keystore do Android indisponível).
class _PreferenciasQueNaoGuardam extends MemoriaPreferencias {
  @override
  Future<void> definirIndicadorPredio(bool ligado) async =>
      throw Exception('armazenamento indisponível');
}

void main() {
  testWidgets('1. mostra o mês e os dois totais, lidos pelo TalkBack como um só texto',
      (tester) async {
    final semantica = tester.ensureSemantics();
    final pedidos = <String>[];
    await _abrir(tester, _api(pedidos), MemoriaPreferencias());

    expect(_pedidosProgresso(pedidos), 1);
    expect(find.text('Dezembro'), findsOneWidget);
    expect(find.text('5'), findsOneWidget);
    expect(find.text('resolvidos'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('por resolver'), findsOneWidget);
    expect(find.text('Reportes do prédio'), findsOneWidget);
    // Com a letra normal, os dois totais ficam lado a lado.
    expect(find.byType(VerticalDivider), findsOneWidget);
    expect(find.bySemanticsLabel('Dezembro: 5 resolvidos, 2 por resolver'), findsOneWidget);
    // O resto da lista continua igual.
    expect(find.text('Luz da escada'), findsOneWidget);
    semantica.dispose();
  });

  testWidgets('um só resolvido fica no singular', (tester) async {
    final pedidos = <String>[];
    await _abrir(
      tester,
      _api(pedidos, progresso: {'periodo': '2026-12', 'resolvidos': 1, 'abertos': 0}),
      MemoriaPreferencias(),
    );

    expect(find.text('1'), findsOneWidget);
    expect(find.text('resolvido'), findsOneWidget);
    expect(find.text('0'), findsOneWidget);
    expect(find.text('por resolver'), findsOneWidget);
  });

  testWidgets('2. mês sem reportes mostra a mensagem em vez de zeros', (tester) async {
    final semantica = tester.ensureSemantics();
    final pedidos = <String>[];
    await _abrir(
      tester,
      _api(pedidos, progresso: {'periodo': '2027-01', 'resolvidos': 0, 'abertos': 0}),
      MemoriaPreferencias(),
    );

    expect(find.text('Janeiro'), findsOneWidget);
    expect(find.text('Nada a contar este mês.'), findsOneWidget);
    expect(find.text('Reportes do prédio'), findsOneWidget);
    expect(find.text('resolvidos'), findsNothing);
    expect(find.text('por resolver'), findsNothing);
    expect(find.bySemanticsLabel('Janeiro: nada a contar este mês.'), findsOneWidget);
    semantica.dispose();
  });

  testWidgets('4. desligado, a app não faz o pedido e o resto da lista não muda', (tester) async {
    final pedidos = <String>[];
    await _abrir(tester, _api(pedidos), MemoriaPreferencias(indicador: false));

    expect(_pedidosProgresso(pedidos), 0);
    expect(find.text('Dezembro'), findsNothing);
    expect(find.text('Luz da escada'), findsOneWidget);

    await tester.tap(find.byTooltip('Atualizar'));
    await tester.pumpAndSettle();
    expect(_pedidosProgresso(pedidos), 0);
  });

  testWidgets('3. desligar nas Definições esconde o indicador e deixa de o pedir', (tester) async {
    final pedidos = <String>[];
    final preferencias = MemoriaPreferencias();
    await _abrir(tester, _api(pedidos), preferencias);
    expect(find.text('Dezembro'), findsOneWidget);

    await tester.tap(find.byTooltip('Definições'));
    await tester.pumpAndSettle();
    expect(find.text('Indicador do prédio'), findsOneWidget);
    expect(find.text('Só afeta este telemóvel.'), findsOneWidget);
    expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value, isTrue);

    await tester.tap(find.byType(SwitchListTile));
    await tester.pumpAndSettle();
    expect(preferencias.indicador, isFalse);

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Dezembro'), findsNothing);
    expect(find.text('Luz da escada'), findsOneWidget);

    final antes = _pedidosProgresso(pedidos);
    await tester.tap(find.byTooltip('Atualizar'));
    await tester.pumpAndSettle();
    expect(_pedidosProgresso(pedidos), antes);
  });

  testWidgets('ligar outra vez nas Definições volta a mostrar o indicador', (tester) async {
    final pedidos = <String>[];
    final preferencias = MemoriaPreferencias(indicador: false);
    await _abrir(tester, _api(pedidos), preferencias);

    await tester.tap(find.byTooltip('Definições'));
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value, isFalse);
    await tester.tap(find.byType(SwitchListTile));
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();

    expect(preferencias.indicador, isTrue);
    expect(_pedidosProgresso(pedidos), 1);
    expect(find.text('Dezembro'), findsOneWidget);
  });

  testWidgets('atualizar volta a pedir os totais; a atualização automática não', (tester) async {
    final pedidos = <String>[];
    await _abrir(tester, _api(pedidos), MemoriaPreferencias());
    expect(_pedidosProgresso(pedidos), 1);

    // A lista atualiza-se de 30 em 30 s; os totais do mês não acompanham.
    await tester.pump(const Duration(seconds: 31));
    await tester.pumpAndSettle();
    expect(_pedidosProgresso(pedidos), 1);

    await tester.tap(find.byTooltip('Atualizar'));
    await tester.pumpAndSettle();
    expect(_pedidosProgresso(pedidos), 2);
  });

  testWidgets('sem ligação à API, o indicador sai e a lista continua', (tester) async {
    final pedidos = <String>[];
    await _abrir(tester, _api(pedidos, estadoProgresso: 503), MemoriaPreferencias());

    expect(_pedidosProgresso(pedidos), 1);
    expect(find.text('Dezembro'), findsNothing);
    expect(find.text('Luz da escada'), findsOneWidget);
  });

  testWidgets('depois de uma falha, o indicador volta com a lista na atualização automática',
      (tester) async {
    final pedidos = <String>[];
    var comRede = false;
    await _abrir(tester, _api(pedidos, comRede: () => comRede), MemoriaPreferencias());
    expect(find.text('Sem ligação ao servidor'), findsOneWidget);
    expect(find.text('Dezembro'), findsNothing);

    comRede = true;
    await tester.pump(const Duration(seconds: 31));
    await tester.pumpAndSettle();
    expect(find.text('Luz da escada'), findsOneWidget);
    expect(find.text('Dezembro'), findsOneWidget);
    expect(_pedidosProgresso(pedidos), 2);

    // Recuperados os totais, a atualização automática volta a não os pedir.
    await tester.pump(const Duration(seconds: 31));
    await tester.pumpAndSettle();
    expect(_pedidosProgresso(pedidos), 2);
  });

  testWidgets('"Tentar de novo" volta a pedir a lista e os totais', (tester) async {
    final pedidos = <String>[];
    var comRede = false;
    await _abrir(tester, _api(pedidos, comRede: () => comRede), MemoriaPreferencias());
    expect(find.text('Dezembro'), findsNothing);

    comRede = true;
    await tester.tap(find.text('Tentar de novo'));
    await tester.pumpAndSettle();
    expect(find.text('Luz da escada'), findsOneWidget);
    expect(find.text('Dezembro'), findsOneWidget);
  });

  testWidgets('com letra a 200% o cartão não transborda e os totais ficam um por baixo do outro',
      (tester) async {
    tester.view.physicalSize = const Size(720, 1600);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    Future<void> mostrar(Map<String, Object> progresso) => tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: Column(children: [IndicadorProgresso(progresso: progresso)])),
          ),
        );

    await mostrar({'periodo': '2026-09', 'resolvidos': 15, 'abertos': 12});
    expect(tester.takeException(), isNull);
    expect(find.text('Setembro'), findsOneWidget);
    expect(find.text('por resolver'), findsOneWidget);
    expect(find.byType(VerticalDivider), findsNothing);

    await mostrar({'periodo': '2026-02', 'resolvidos': 0, 'abertos': 0});
    expect(tester.takeException(), isNull);
    expect(find.text('Nada a contar este mês.'), findsOneWidget);
  });

  testWidgets('se não conseguir guardar, o interruptor volta atrás e avisa', (tester) async {
    final preferencias = _PreferenciasQueNaoGuardam();
    await tester.pumpWidget(MaterialApp(home: DefinicoesScreen(preferencias: preferencias)));
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value, isTrue);

    await tester.tap(find.byType(SwitchListTile));
    await tester.pumpAndSettle();
    expect(find.text('Não foi possível guardar a definição.'), findsOneWidget);
    expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value, isTrue);
    expect(preferencias.indicador, isTrue);
  });

  testWidgets('o administrador não vê o indicador nem as Definições', (tester) async {
    final pedidos = <String>[];
    await _abrir(tester, _api(pedidos), MemoriaPreferencias(), residente: false);

    expect(_pedidosProgresso(pedidos), 0);
    expect(find.byTooltip('Definições'), findsNothing);
    expect(find.text('Dezembro'), findsNothing);
  });

  test('nome do mês a partir do período', () {
    expect(nomeDoMes('2026-01'), 'Janeiro');
    expect(nomeDoMes('2026-03'), 'Março');
    expect(nomeDoMes('2026-12'), 'Dezembro');
    expect(nomeDoMes('inválido'), 'inválido');
  });
}
