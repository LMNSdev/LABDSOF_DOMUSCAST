// US-30: remover um administrador que saiu.
import 'dart:convert';

import 'package:domuscast/local/queue_db.dart';
import 'package:domuscast/screens/admin_removido_screen.dart';
import 'package:domuscast/screens/administradores_screen.dart';
import 'package:domuscast/screens/home_screen.dart';
import 'package:domuscast/screens/landing_screen.dart';
import 'package:domuscast/services/api_service.dart';
import 'package:domuscast/services/sessao_admin.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _sessao = SessaoAdmin(
  condominioId: 7,
  nomeCondominio: 'Rua das Flores, 12',
  credencial: 'cred-ana',
);

http.Response _json(Object body, int status) => http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

http.Response _erro(int status, String codigo) =>
    _json({'codigo': codigo, 'mensagem': 'x', 'request_id': 'r'}, status);

/// API falsa: administradores do condomínio 7 e remoção.
class _Servidor {
  List<Map<String, dynamic>> admins = [
    {'id': 1, 'nome': 'Ana Ribeiro', 'criado_em': '2026-11-02T10:00:00Z', 'eu': true},
    {'id': 2, 'nome': 'Rui Matos', 'criado_em': '2026-12-01T10:00:00Z', 'eu': false},
  ];
  int? estadoRemover;
  bool semLigacao = false;
  final removidos = <int>[];

  ApiService get api => ApiService(client: MockClient((req) async {
        final path = req.url.path;
        if (req.method == 'GET' && path == '/condominios/7/administradores') {
          return _json(admins, 200);
        }
        final um = RegExp(r'^/administradores/(\d+)$').firstMatch(path);
        if (req.method == 'DELETE' && um != null) {
          if (semLigacao) throw http.ClientException('sem rede');
          final id = int.parse(um.group(1)!);
          if (estadoRemover == 409) return _erro(409, 'ultimo_administrador');
          if (estadoRemover == 404) {
            admins = admins.where((a) => a['id'] != id).toList();
            return _erro(404, 'nao_encontrado');
          }
          removidos.add(id);
          admins = admins.where((a) => a['id'] != id).toList();
          return http.Response('', 204);
        }
        return _json([], 200);
      }));
}

Future<void> _abrir(WidgetTester tester, _Servidor s,
    {VoidCallback? onSaiu, VoidCallback? onAcessoRemovido}) async {
  await tester.pumpWidget(MaterialApp(
    home: AdministradoresScreen(
      api: s.api,
      sessao: _sessao,
      onSaiu: onSaiu,
      onAcessoRemovido: onAcessoRemovido,
    ),
  ));
  await tester.pumpAndSettle();
}

void main() {
  group('1. Lista com ação', () {
    testWidgets('cada administrador tem Remover, com o nome para o TalkBack', (tester) async {
      await _abrir(tester, _Servidor());
      expect(find.text('Remover'), findsNWidgets(2));
      expect(find.bySemanticsLabel('Remover Rui Matos'), findsOneWidget);
      expect(find.bySemanticsLabel('Sair da gestão, remover-me'), findsOneWidget);
    });
  });

  group('2. Confirmação', () {
    testWidgets('Cancelar não chama a API', (tester) async {
      final s = _Servidor();
      await _abrir(tester, s);
      await tester.tap(find.bySemanticsLabel('Remover Rui Matos'));
      await tester.pumpAndSettle();
      expect(find.text('Remover Rui Matos?'), findsOneWidget);
      expect(find.text('Perde de imediato o acesso de gestão. Esta ação não se desfaz.'),
          findsOneWidget);
      await tester.tap(find.text('Cancelar'));
      await tester.pumpAndSettle();
      expect(s.removidos, isEmpty);
      expect(find.text('Rui Matos'), findsOneWidget);
    });

    testWidgets('confirmar remove, mostra a mensagem e a lista atualiza', (tester) async {
      final s = _Servidor();
      await _abrir(tester, s);
      await tester.tap(find.bySemanticsLabel('Remover Rui Matos'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Remover'));
      await tester.pumpAndSettle();
      expect(s.removidos, [2]);
      expect(find.text('Rui Matos já não tem acesso de gestão.'), findsOneWidget);
      expect(find.text('Rui Matos'), findsNothing);
    });

    testWidgets('remover-se a si próprio avisa que vai sair da gestão', (tester) async {
      final s = _Servidor();
      var saiu = false;
      await _abrir(tester, s, onSaiu: () => saiu = true);
      await tester.tap(find.bySemanticsLabel('Sair da gestão, remover-me'));
      await tester.pumpAndSettle();
      expect(find.text('Sair da gestão?'), findsOneWidget);
      expect(find.textContaining('Vai sair da gestão deste condomínio.'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Sair da gestão'));
      await tester.pumpAndSettle();
      expect(s.removidos, [1]);
      expect(saiu, isTrue);
    });
  });

  group('3. Último administrador e outros erros', () {
    testWidgets('409 mostra que não pode remover o último', (tester) async {
      final s = _Servidor()
        ..admins = [
          {'id': 1, 'nome': 'Ana Ribeiro', 'criado_em': '2026-11-02T10:00:00Z', 'eu': true},
        ]
        ..estadoRemover = 409;
      var saiu = false;
      await _abrir(tester, s, onSaiu: () => saiu = true);
      await tester.tap(find.text('Remover'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Sair da gestão'));
      await tester.pumpAndSettle();
      expect(find.text('Não pode remover o último administrador do condomínio.'), findsOneWidget);
      expect(saiu, isFalse);
      expect(find.text('Ana Ribeiro'), findsOneWidget);
    });

    testWidgets('404 diz que já tinha sido removido e recarrega a lista', (tester) async {
      final s = _Servidor()..estadoRemover = 404;
      await _abrir(tester, s);
      await tester.tap(find.bySemanticsLabel('Remover Rui Matos'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Remover'));
      await tester.pumpAndSettle();
      expect(find.text('Este administrador já tinha sido removido.'), findsOneWidget);
      expect(find.text('Rui Matos'), findsNothing);
    });

    testWidgets('sem ligação, ninguém é removido', (tester) async {
      final s = _Servidor()..semLigacao = true;
      await _abrir(tester, s);
      await tester.tap(find.bySemanticsLabel('Remover Rui Matos'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Remover'));
      await tester.pumpAndSettle();
      expect(find.text('Sem ligação. Ninguém foi removido.'), findsOneWidget);
      expect(find.text('Rui Matos'), findsOneWidget);
    });

    testWidgets('401 ao carregar a lista chama o acesso removido', (tester) async {
      var removido = false;
      await tester.pumpWidget(MaterialApp(
        home: AdministradoresScreen(
          api: ApiService(client: MockClient((_) async => _erro(401, 'nao_autenticado'))),
          sessao: _sessao,
          onAcessoRemovido: () => removido = true,
        ),
      ));
      // Na app, o ecrã é substituído pelo aviso; aqui fica o indicador de progresso.
      await tester.pump();
      await tester.pump();
      expect(removido, isTrue);
    });
  });

  group('4. Telemóvel removido', () {
    ApiService removida() =>
        ApiService(client: MockClient((_) async => _erro(401, 'nao_autenticado')));

    testWidgets('401 apaga a credencial e mostra o aviso com Voltar ao início', (tester) async {
      final store = MemoriaSessaoAdminStore(_sessao);
      await tester.pumpWidget(MaterialApp(
        home: HomeScreen(
          api: removida(),
          sessao: _sessao,
          storeAdmin: store,
          fila: MemoriaFilaLocal(),
        ),
      ));
      await tester.pumpAndSettle();

      expect(find.text('O seu acesso de administrador foi removido'), findsOneWidget);
      expect(find.byType(NavigationBar), findsNothing);
      expect(await store.ler(), isNull);

      await tester.tap(find.text('Voltar ao início'));
      await tester.pumpAndSettle();
      expect(find.byType(LandingScreen), findsOneWidget);
    });

    testWidgets('quem sai da gestão vê "Saiu da gestão deste condomínio"', (tester) async {
      await tester.pumpWidget(MaterialApp(home: AdminRemovidoScreen(api: removida(), saiu: true)));
      expect(find.text('Saiu da gestão deste condomínio'), findsOneWidget);
      expect(find.text('Voltar ao início'), findsOneWidget);
    });
  });

  group('Acessibilidade (TalkBack)', () {
    testWidgets('lista, confirmação e aviso cumprem as regras de acessibilidade', (tester) async {
      final handle = tester.ensureSemantics();
      await _abrir(tester, _Servidor());
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      await expectLater(tester, meetsGuideline(textContrastGuideline));

      await tester.tap(find.bySemanticsLabel('Remover Rui Matos'));
      await tester.pumpAndSettle();
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));

      await tester.pumpWidget(MaterialApp(
          home: AdminRemovidoScreen(
              api: ApiService(client: MockClient((_) async => _json([], 200))))));
      await tester.pumpAndSettle();
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      handle.dispose();
    });

    testWidgets('o erro do último administrador é anunciado (live region)', (tester) async {
      final handle = tester.ensureSemantics();
      final s = _Servidor()..estadoRemover = 409;
      await _abrir(tester, s);
      await tester.tap(find.bySemanticsLabel('Remover Rui Matos'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Remover'));
      await tester.pumpAndSettle();
      final semantica =
          tester.getSemantics(find.text('Não pode remover o último administrador do condomínio.'));
      expect(semantica.getSemanticsData().flagsCollection.isLiveRegion, isTrue);
      handle.dispose();
    });
  });
}
