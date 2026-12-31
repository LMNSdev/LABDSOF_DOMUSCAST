import 'dart:convert';

import 'package:domuscast/screens/relatorio_reportes_screen.dart';
import 'package:domuscast/services/api_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  testWidgets('período, lista e detalhe apresentam só leitura', (tester) async {
    final semantica = tester.ensureSemantics();
    final pedidos = <Uri>[];
    final api = ApiService(client: MockClient((req) async {
      expect(req.headers['Authorization'], 'Bearer comissao');
      pedidos.add(req.url);
      return http.Response(
          jsonEncode([
            {
              'id': 9,
              'descricao': 'Elevador parado',
              'estado': 'resolvido',
              'criado_em': '2026-11-02T09:00:00Z',
              'historico': [
                {
                  'estado_novo': 'aberto',
                  'acao': 'estado',
                  'nota': null,
                  'criado_em': '2026-11-02T09:00:00Z',
                },
                {
                  'estado_novo': 'resolvido',
                  'acao': 'estado',
                  'nota': 'Técnico reparou',
                  'criado_em': '2026-11-10T12:00:00Z',
                },
              ],
            },
          ]),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    }));
    await tester.pumpWidget(MaterialApp(
      home: RelatorioReportesScreen(
        api: api,
        credencial: 'comissao',
        dataReferencia: DateTime(2026, 11, 30),
      ),
    ));
    await tester.pumpAndSettle();
    expect(pedidos.single.path, '/relatorios/reportes');
    expect(pedidos.single.queryParameters,
        {'de': '2026-11-01', 'ate': '2026-11-30'});
    expect(find.text('De 01/11/2026'), findsOneWidget);
    expect(find.text('Até 30/11/2026'), findsOneWidget);
    expect(
      tester.getSemantics(find.bySemanticsLabel('De 01/11/2026')),
      isSemantics(label: 'De 01/11/2026', isButton: true, hasTapAction: true),
    );
    expect(find.text('#9 Elevador parado'), findsOneWidget);

    await tester.tap(find.text('#9 Elevador parado'));
    await tester.pumpAndSettle();
    expect(find.text('Histórico'), findsOneWidget);
    expect(find.text('Técnico reparou'), findsOneWidget);
    expect(find.text('Só leitura.'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expect(find.text('Mudar estado'), findsNothing);
    semantica.dispose();
  });

  testWidgets('reporte oculto fica mascarado e com atividade', (tester) async {
    final api = ApiService(
        client: MockClient((_) async => http.Response(
            jsonEncode([
              {
                'id': 15,
                'descricao': 'Reporte oculto pelo administrador',
                'estado': 'aberto',
                'criado_em': '2026-11-01T10:00:00Z',
                'historico': [
                  {
                    'estado_novo': 'aberto',
                    'acao': 'ocultado',
                    'nota': 'Dados de terceiros',
                    'criado_em': '2026-11-03T10:00:00Z',
                  },
                ],
              }
            ]),
            200)));
    await tester.pumpWidget(MaterialApp(
        home: RelatorioReportesScreen(
      api: api,
      credencial: 'comissao',
      dataReferencia: DateTime(2026, 11, 30),
    )));
    await tester.pumpAndSettle();
    expect(find.text('#15 Reporte oculto pelo administrador'), findsOneWidget);
    await tester.tap(find.text('#15 Reporte oculto pelo administrador'));
    await tester.pumpAndSettle();
    expect(find.text('Dados de terceiros'), findsOneWidget);
    expect(find.textContaining('Ocultado'), findsOneWidget);
  });

  testWidgets('alterar a data inicial filtra o relatório', (tester) async {
    final pedidos = <Uri>[];
    final api = ApiService(client: MockClient((req) async {
      pedidos.add(req.url);
      return http.Response('[]', 200);
    }));
    await tester.pumpWidget(MaterialApp(
        home: RelatorioReportesScreen(
      api: api,
      credencial: 'comissao',
      dataReferencia: DateTime(2026, 11, 30),
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.text('De 01/11/2026'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('15').last);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(find.text('De 15/11/2026'), findsOneWidget);
    expect(pedidos.last.queryParameters,
        {'de': '2026-11-15', 'ate': '2026-11-30'});
  });

  testWidgets('vazio, erro do período e retry', (tester) async {
    var status = 422;
    var chamadas = 0;
    final api = ApiService(client: MockClient((_) async {
      chamadas++;
      if (status == 200) return http.Response('[]', 200);
      return http.Response(
          jsonEncode({
            'codigo': 'periodo_invalido',
            'mensagem': 'O período não pode ter mais de 12 meses.',
          }),
          status,
          headers: {'content-type': 'application/json; charset=utf-8'});
    }));
    await tester.pumpWidget(MaterialApp(
        home: RelatorioReportesScreen(
      api: api,
      credencial: 'comissao',
      dataReferencia: DateTime(2026, 11, 30),
    )));
    await tester.pumpAndSettle();
    expect(chamadas, 1);
    expect(
        find.text('O período não pode ter mais de 12 meses.'), findsOneWidget);
    status = 200;
    await tester.tap(find.text('Tentar de novo'));
    await tester.pumpAndSettle();
    expect(find.text('Sem reportes neste período.'), findsOneWidget);
  });
}
