import 'dart:async';
import 'dart:convert';

import 'package:domuscast/local/queue_db.dart';
import 'package:domuscast/local/reportes_cache.dart';
import 'package:domuscast/services/api_service.dart';
import 'package:domuscast/services/preferencias.dart';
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
    expect(find.text('Ainda indisponível'), findsOneWidget);

    papel = 'residente';
    await tester.tap(find.byTooltip('Atualizar'));
    await tester.pumpAndSettle();
    expect(find.text('Relatório da comissão'), findsNothing);
  });

  testWidgets('sem ligação ao abrir, a entrada aparece quando a lista volta',
      (tester) async {
    var comRede = false;
    final api = ApiService(client: MockClient((req) async {
      if (!comRede) throw http.ClientException('sem rede');
      if (req.url.path == '/identidades/me') {
        return http.Response(
            jsonEncode({'id': 1, 'nome': 'Marta', 'fracao': 'A', 'papel': 'comissao'}), 200);
      }
      return http.Response('[]', 200);
    }));
    await tester.pumpWidget(MaterialApp(
      home: ReportesListScreen(
        api: api,
        credencial: 'residente',
        nomeResidente: 'Marta',
        fila: MemoriaFilaLocal(),
        cache: MemoriaCacheReportes(),
        preferencias: MemoriaPreferencias(),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Relatório da comissão'), findsNothing);

    comRede = true;
    await tester.pump(const Duration(seconds: 30));
    await tester.pumpAndSettle();
    expect(find.text('Relatório da comissão'), findsOneWidget);
  });

  testWidgets('voltar ao separador dos Reportes atualiza o papel', (tester) async {
    var papel = 'comissao';
    final ativo = ValueNotifier(true);
    addTearDown(ativo.dispose);
    final api = ApiService(client: MockClient((req) async {
      if (req.url.path == '/identidades/me') {
        return http.Response(
            jsonEncode({'id': 1, 'nome': 'Marta', 'fracao': 'A', 'papel': papel}), 200);
      }
      return http.Response('[]', 200);
    }));
    await tester.pumpWidget(MaterialApp(
      home: ReportesListScreen(
        api: api,
        credencial: 'residente',
        nomeResidente: 'Marta',
        fila: MemoriaFilaLocal(),
        cache: MemoriaCacheReportes(),
        preferencias: MemoriaPreferencias(),
        ativo: ativo,
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Relatório da comissão'), findsOneWidget);

    papel = 'residente';
    ativo.value = false;
    ativo.value = true;
    await tester.pumpAndSettle();
    expect(find.text('Relatório da comissão'), findsNothing);
  });

  for (final semResposta in [false, true]) {
    testWidgets(
        'papel gravado mas ${semResposta ? 'API sem resposta' : 'resposta perdida'}: '
        'não diz que nada mudou e mostra o papel real', (tester) async {
      var papel = 'residente';
      final api = ApiService(client: MockClient((req) async {
        if (req.method == 'PUT') {
          papel = 'comissao';
          if (semResposta) return Completer<http.Response>().future;
          throw http.ClientException('ligação perdida');
        }
        return http.Response(
            jsonEncode([
              {'id': 1, 'nome': 'Marta', 'criado_em': '2026-11-16T09:00:00Z', 'papel': papel}
            ]),
            200);
      }));
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ResidentesFracao(
            api: api,
            sessao: const SessaoAdmin(
                condominioId: 1, nomeCondominio: 'Prédio', credencial: 'admin'),
            fracaoId: 1,
          ),
        ),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Dar acesso de comissão'));
      await tester.pump();
      if (semResposta) await tester.pump(ApiService.timeoutIdentidades);
      await tester.pumpAndSettle();

      expect(find.text('Sem ligação. A alteração não foi confirmada: veja o papel na lista.'),
          findsOneWidget);
      expect(find.text('Comissão'), findsOneWidget);
      final botao = tester.widget<TextButton>(
          find.widgetWithText(TextButton, 'Retirar acesso de comissão'));
      expect(botao.onPressed, isNotNull);
    });
  }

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
