// US-29: link do feed iCal do condomínio (administrador e residente).
import 'dart:async';
import 'dart:convert';

import 'package:domuscast/local/queue_db.dart';
import 'package:domuscast/screens/acesso_removido_screen.dart';
import 'package:domuscast/screens/calendario_screen.dart';
import 'package:domuscast/screens/condominio_screen.dart';
import 'package:domuscast/screens/home_screen.dart';
import 'package:domuscast/screens/reunioes_screen.dart';
import 'package:domuscast/services/api_service.dart';
import 'package:domuscast/services/sessao_admin.dart';
import 'package:domuscast/services/sessao_residente.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _link1 = 'https://domuscast.example/condominios/7/calendario.ics?token=k3Jf';
const _link2 = 'https://domuscast.example/condominios/7/calendario.ics?token=Qw9a';

const _sessaoAdmin = SessaoAdmin(
  condominioId: 7,
  nomeCondominio: 'Rua das Flores, 12',
  credencial: 'cred-admin',
);

http.Response _json(Object body, int status) => http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

/// API simulada: GET devolve o link atual; POST .../regenerar troca-o.
class _ApiFalsa {
  final pedidos = <http.Request>[];
  String link = _link1;
  int estadoGet = 200;
  int estadoRegenerar = 200;

  late final api = ApiService(client: MockClient((req) async {
    pedidos.add(req);
    if (req.url.path.endsWith('/calendario/regenerar')) {
      if (estadoRegenerar != 200) return _json({'codigo': 'erro'}, estadoRegenerar);
      link = _link2;
      return _json({'url': link}, 200);
    }
    if (req.url.path.endsWith('/calendario')) {
      if (estadoGet != 200) return _json({'codigo': 'servico_indisponivel'}, estadoGet);
      return _json({'url': link}, 200);
    }
    return _json(<Object>[], 200);
  }));

  int get regeneracoes => pedidos.where((p) => p.url.path.endsWith('/regenerar')).length;
}

Future<void> _abrir(WidgetTester tester, _ApiFalsa falsa, {bool admin = true}) async {
  await tester.pumpWidget(MaterialApp(
    home: CalendarioScreen(
      api: falsa.api,
      credencial: admin ? 'cred-admin' : 'cred-residente',
      podeRegenerar: admin,
    ),
  ));
  await tester.pumpAndSettle();
}

Future<void> _regenerar(WidgetTester tester, {bool confirmar = true}) async {
  await tester.tap(find.text('Regenerar link'));
  await tester.pumpAndSettle();
  expect(find.text('Regenerar o link do calendário?'), findsOneWidget);
  await tester.tap(find.widgetWithText(TextButton, confirmar ? 'Regenerar' : 'Cancelar'));
  await tester.pumpAndSettle();
}

/// O texto está dentro de um `Semantics(liveRegion: true)`: o TalkBack lê-o quando aparece.
Finder _liveRegion(String texto) => find.ancestor(
      of: find.text(texto),
      matching: find.byWidgetPredicate((w) => w is Semantics && w.properties.liveRegion == true),
    );

void main() {
  group('Administrador', () {
    testWidgets('1. mostra o link com Copiar, Partilhar e as instruções', (tester) async {
      final falsa = _ApiFalsa();
      await _abrir(tester, falsa);

      final pedido = falsa.pedidos.single;
      expect(pedido.method, 'GET');
      expect(pedido.url.path, '/calendario');
      expect(pedido.headers['authorization'], 'Bearer cred-admin');
      expect(find.text(_link1), findsOneWidget);
      expect(find.text('Copiar'), findsOneWidget);
      expect(find.text('Partilhar'), findsOneWidget);
      expect(find.text('Como subscrever'), findsOneWidget);
      expect(find.textContaining('Google Calendar: '), findsOneWidget);
      expect(find.textContaining('Apple: '), findsOneWidget);
      expect(find.textContaining('Outlook: '), findsOneWidget);
      expect(find.textContaining('até um dia'), findsOneWidget);
      expect(find.text('Regenerar link'), findsOneWidget);
    });

    test('Partilhar envia só o link, com a explicação no título', () {
      final params = paramsPartilhaCalendario(_link1);
      expect(params.text, _link1);
      expect(params.title, 'Calendário das assembleias do condomínio');
      expect(params.subject, 'DomusCast: calendário do condomínio');
    });

    testWidgets('Copiar põe o link na área de transferência', (tester) async {
      String? copiado;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform,
          (call) async {
        if (call.method == 'Clipboard.setData') {
          copiado = (call.arguments as Map)['text'] as String;
        }
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null));
      final falsa = _ApiFalsa();
      await _abrir(tester, falsa);

      await tester.tap(find.text('Copiar'));
      await tester.pumpAndSettle();

      expect(copiado, _link1);
      expect(find.text('Link copiado.'), findsOneWidget);
    });

    testWidgets('2-3. regenerar pede confirmação e mostra o novo link', (tester) async {
      final falsa = _ApiFalsa();
      await _abrir(tester, falsa);

      await _regenerar(tester);

      expect(falsa.regeneracoes, 1);
      final post = falsa.pedidos.last;
      expect(post.method, 'POST');
      expect(post.url.path, '/calendario/regenerar');
      expect(post.headers['authorization'], 'Bearer cred-admin');
      expect(find.text(_link2), findsOneWidget);
      expect(find.text(_link1), findsNothing);
      expect(find.text(kMensagemRegenerado), findsOneWidget);
    });

    testWidgets('cancelar a confirmação não regenera', (tester) async {
      final falsa = _ApiFalsa();
      await _abrir(tester, falsa);

      await _regenerar(tester, confirmar: false);

      expect(falsa.regeneracoes, 0);
      expect(find.text(_link1), findsOneWidget);
    });

    testWidgets('erro ao regenerar mantém o link atual e avisa', (tester) async {
      final falsa = _ApiFalsa()..estadoRegenerar = 503;
      await _abrir(tester, falsa);

      await _regenerar(tester);

      expect(find.text(_link1), findsOneWidget);
      expect(find.text(kMensagemErroRegenerar), findsOneWidget);
      expect(find.text(kMensagemRegenerado), findsNothing);
    });

    testWidgets('o cartão do separador Condomínio abre o ecrã com Regenerar', (tester) async {
      final falsa = _ApiFalsa();
      await tester.pumpWidget(MaterialApp(
        home: CondominioScreen(api: falsa.api, sessao: _sessaoAdmin),
      ));
      expect(find.textContaining('Em breve: link'), findsNothing);

      await tester.tap(find.text('Calendário do condomínio'));
      await tester.pumpAndSettle();

      expect(find.text(_link1), findsOneWidget);
      expect(find.text('Regenerar link'), findsOneWidget);
    });

    testWidgets('a lista de reuniões do administrador não mostra Subscrever', (tester) async {
      final falsa = _ApiFalsa();
      await tester.pumpWidget(MaterialApp(
        home: ReunioesScreen(api: falsa.api, credencial: 'cred-admin'),
      ));
      await tester.pumpAndSettle();
      expect(find.text('Subscrever no calendário'), findsNothing);
    });
  });

  group('Residente', () {
    testWidgets('4. o separador Reuniões abre o ecrã sem Regenerar', (tester) async {
      final falsa = _ApiFalsa();
      await tester.pumpWidget(MaterialApp(
        home: HomeScreen(
          api: falsa.api,
          fila: MemoriaFilaReportes(),
          sessaoResidente: const SessaoResidente(
            credencial: 'cred-residente',
            nome: 'Marta Silva',
            fracao: 'A',
          ),
        ),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.descendant(
          of: find.byType(NavigationBar), matching: find.text('Reuniões')));
      await tester.pumpAndSettle();
      // A lista de reuniões do residente é a US-27.
      expect(find.text('Ainda não há reuniões agendadas.'), findsOneWidget);

      await tester.tap(find.text('Subscrever no calendário'));
      await tester.pumpAndSettle();

      final pedido = falsa.pedidos.last;
      expect(pedido.url.path, '/calendario');
      expect(pedido.headers['authorization'], 'Bearer cred-residente');
      expect(find.text(_link1), findsOneWidget);
      expect(find.text('Copiar'), findsOneWidget);
      expect(find.text('Regenerar link'), findsNothing);
    });

    testWidgets('sessão anterior à US-29 também obtém o link (o condomínio vem da credencial)',
        (tester) async {
      final falsa = _ApiFalsa();
      final antiga = SessaoResidente.fromJson({'credencial': 'c', 'nome': 'Rui', 'fracao': 'B'});
      await tester.pumpWidget(MaterialApp(
        home: CalendarioScreen(api: falsa.api, credencial: antiga.credencial),
      ));
      await tester.pumpAndSettle();

      expect(falsa.pedidos.single.url.path, '/calendario');
      expect(find.text(_link1), findsOneWidget);
    });

    testWidgets('residente removido (401) vai para o aviso de acesso removido', (tester) async {
      final falsa = _ApiFalsa()..estadoGet = 401;
      var removido = 0;
      // Sem pumpAndSettle: quem trata o aviso (HomeScreen) troca de ecrã; aqui o
      // ecrã fica a carregar, como fica até a navegação acontecer.
      await tester.pumpWidget(MaterialApp(
        home: CalendarioScreen(
          api: falsa.api,
          credencial: 'cred-residente',
          onAcessoRemovido: () => removido++,
        ),
      ));
      await tester.pump();
      await tester.pump();

      expect(removido, 1);
      expect(find.text(kMensagemErroLink), findsNothing);
      expect(find.text('Tentar novamente'), findsNothing);
    });

    testWidgets('401 sem aviso de acesso removido diz que a sessão já não é válida',
        (tester) async {
      final falsa = _ApiFalsa()..estadoGet = 401;
      await _abrir(tester, falsa);

      expect(find.text(kMensagemSessaoInvalida), findsOneWidget);
      expect(find.text('Tentar novamente'), findsNothing);
    });

    testWidgets('no separador Reuniões, o 401 leva ao ecrã de acesso removido', (tester) async {
      final falsa = _ApiFalsa()..estadoGet = 401;
      await tester.pumpWidget(MaterialApp(
        home: HomeScreen(
          api: falsa.api,
          fila: MemoriaFilaReportes(),
          storeResidente: MemoriaSessaoResidenteStore(),
          sessaoResidente: const SessaoResidente(
            credencial: 'cred-residente',
            nome: 'Marta Silva',
            fracao: 'A',
          ),
        ),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.descendant(
          of: find.byType(NavigationBar), matching: find.text('Reuniões')));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Subscrever no calendário'));
      await tester.pumpAndSettle();

      expect(find.byType(AcessoRemovidoScreen), findsOneWidget);
      expect(find.text(kMensagemErroLink), findsNothing);
    });
  });

  group('Erros', () {
    for (final estado in [503, 500, 404]) {
      testWidgets('5. erro $estado mostra a mensagem e Tentar novamente volta a pedir',
          (tester) async {
        final falsa = _ApiFalsa()..estadoGet = estado;
        await _abrir(tester, falsa);

        expect(find.text(kMensagemErroLink), findsOneWidget);
        expect(find.text(_link1), findsNothing);

        falsa.estadoGet = 200;
        await tester.tap(find.text('Tentar novamente'));
        await tester.pumpAndSettle();

        expect(falsa.pedidos.length, 2);
        expect(find.text(_link1), findsOneWidget);
      });
    }

    testWidgets('API sem resposta mostra o erro ao fim do timeout', (tester) async {
      final api = ApiService(client: MockClient((_) => Completer<http.Response>().future));
      await tester.pumpWidget(MaterialApp(
        home: CalendarioScreen(api: api, credencial: 'c'),
      ));
      await tester.pump(kTimeoutCalendario - const Duration(seconds: 1));
      expect(find.text(kMensagemErroLink), findsNothing);
      await tester.pump(const Duration(seconds: 2));
      expect(find.text(kMensagemErroLink), findsOneWidget);
      expect(find.text('Tentar novamente'), findsOneWidget);
    });

    testWidgets('sem ligação mostra o erro', (tester) async {
      final api = ApiService(client: MockClient((_) async => throw http.ClientException('offline')));
      await tester.pumpWidget(MaterialApp(
        home: CalendarioScreen(api: api, credencial: 'c'),
      ));
      await tester.pumpAndSettle();
      expect(find.text(kMensagemErroLink), findsOneWidget);
    });
  });

  group('Acessibilidade (TalkBack)', () {
    testWidgets('botões com etiqueta e ação; erro e confirmação anunciados', (tester) async {
      final handle = tester.ensureSemantics();
      final falsa = _ApiFalsa();
      await _abrir(tester, falsa);

      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      for (final rotulo in ['Copiar', 'Partilhar', 'Regenerar link']) {
        final no = tester.getSemantics(find.bySemanticsLabel(RegExp('^${RegExp.escape(rotulo)}')).first);
        expect(no.getSemanticsData().hasAction(SemanticsAction.tap), isTrue, reason: rotulo);
      }
      expect(find.bySemanticsLabel(RegExp('^Link do calendário')), findsOneWidget);

      await _regenerar(tester);
      expect(_liveRegion(kMensagemRegenerado), findsOneWidget);
      handle.dispose();
    });

    testWidgets('o erro ao carregar é uma live region', (tester) async {
      final handle = tester.ensureSemantics();
      final falsa = _ApiFalsa()..estadoGet = 503;
      await _abrir(tester, falsa);
      expect(_liveRegion(kMensagemErroLink), findsOneWidget);
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      handle.dispose();
    });
  });
}
