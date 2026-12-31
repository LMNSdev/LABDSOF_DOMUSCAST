import 'dart:convert';

import 'package:domuscast/services/api_service.dart';
import 'package:domuscast/services/sessao_admin.dart';
import 'package:domuscast/widgets/residentes_fracao.dart';
import 'package:domuscast/screens/reportes_list_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  testWidgets('entrada do relatório só aparece para comissão', (tester) async {
    var papel = 'residente';
    final api = ApiService(client: MockClient((req) async {
      if (req.url.path == '/identidades/me') {
        return http.Response(
            jsonEncode({
              'id': 1,
              'nome': 'Marta',
              'fracao': 'A',
              'papel': papel,
            }),
            200);
      }
      if (req.url.path == '/reportes') return http.Response('[]', 200);
      if (req.url.path == '/relatorios/reportes') return http.Response('[]', 200);
      return http.Response('{}', 500);
    }));
    Widget ecra() => MaterialApp(
            home: ReportesListScreen(
          api: api,
          credencial: 'residente',
          nomeResidente: 'Marta',
        ));

    await tester.pumpWidget(ecra());
    await tester.pumpAndSettle();
    expect(find.text('Relatório da comissão'), findsNothing);

    papel = 'comissao';
    await tester.tap(find.byTooltip('Atualizar'));
    await tester.pumpAndSettle();
    expect(find.text('Relatório da comissão'), findsOneWidget);
    expect(find.text('Histórico de reportes · só leitura'), findsOneWidget);
    await tester.tap(find.text('Relatório da comissão'));
    await tester.pumpAndSettle();
    expect(find.text('Sem reportes neste período.'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();

    papel = 'residente';
    await tester.tap(find.byTooltip('Atualizar'));
    await tester.pumpAndSettle();
    expect(find.text('Relatório da comissão'), findsNothing);
  });

  testWidgets('administrador abre o relatório pela lista de reportes', (tester) async {
    final api = ApiService(client: MockClient((req) async {
      expect(req.headers['Authorization'], 'Bearer admin');
      if (req.url.path == '/reportes' || req.url.path == '/relatorios/reportes') {
        return http.Response('[]', 200);
      }
      return http.Response('{}', 500);
    }));
    await tester.pumpWidget(MaterialApp(
      home: ReportesListScreen(api: api, credencial: 'admin', podeReportar: false),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Relatório da comissão'), findsOneWidget);
    await tester.tap(find.text('Relatório da comissão'));
    await tester.pumpAndSettle();
    expect(find.text('Sem reportes neste período.'), findsOneWidget);
  });

  testWidgets('administrador dá e retira comissão; etiqueta e ação acessíveis',
      (tester) async {
    final semantica = tester.ensureSemantics();
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var papel = 'residente';
    final api = ApiService(client: MockClient((req) async {
      expect(req.headers['Authorization'], 'Bearer admin');
      if (req.method == 'GET' && req.url.path == '/fracoes/1/identidades') {
        return http.Response(
            jsonEncode([
              {
                'id': 1,
                'nome': 'Marta',
                'criado_em': '2026-11-16T09:00:00Z',
                'papel': papel
              }
            ]),
            200);
      }
      if (req.method == 'PUT' && req.url.path == '/identidades/1/papel') {
        papel =
            (jsonDecode(req.body) as Map<String, dynamic>)['papel'] as String;
        return http.Response(
            jsonEncode({'id': 1, 'nome': 'Marta', 'papel': papel}), 200);
      }
      return http.Response('{}', 500);
    }));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ResidentesFracao(
          api: api,
          sessao: const SessaoAdmin(
            condominioId: 1,
            nomeCondominio: 'Prédio',
            credencial: 'admin',
          ),
          fracaoId: 1,
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Dar acesso de comissão'), findsOneWidget);
    expect(find.text('A comissão só consulta o relatório de reportes.'), findsOneWidget);
    expect(
      tester.getSemantics(find.bySemanticsLabel('Dar acesso de comissão a Marta')),
      isSemantics(label: 'Dar acesso de comissão a Marta', isButton: true, hasTapAction: true),
    );

    await tester.tap(find.bySemanticsLabel('Dar acesso de comissão a Marta'));
    await tester.pumpAndSettle();
    expect(papel, 'comissao');
    expect(find.textContaining('Comissão'), findsOneWidget);
    expect(find.text('Retirar acesso de comissão'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.bySemanticsLabel('Retirar acesso de comissão a Marta'));
    await tester.pumpAndSettle();
    expect(papel, 'residente');
    expect(tester.takeException(), isNull);
    semantica.dispose();
  });
}
