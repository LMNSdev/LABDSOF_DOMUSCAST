// US-19: convidar outro administrador para o mesmo condomínio.
import 'dart:convert';

import 'package:domuscast/local/lembretes.dart';
import 'package:domuscast/local/queue_db.dart';
import 'package:domuscast/screens/administradores_screen.dart';
import 'package:domuscast/screens/entrar_convite_screen.dart';
import 'package:domuscast/screens/home_screen.dart';
import 'package:domuscast/screens/landing_screen.dart';
import 'package:domuscast/screens/reportes_list_screen.dart';
import 'package:domuscast/services/api_service.dart';
import 'package:domuscast/services/sessao_admin.dart';
import 'package:domuscast/services/sessao_residente.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _sessao = SessaoAdmin(
  condominioId: 7,
  nomeCondominio: 'Rua das Flores, 12',
  credencial: 'cred-ana',
);

const _marta = SessaoResidente(credencial: 'cred-marta', nome: 'Marta', fracao: 'A');

http.Response _json(Object body, int status) => http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

http.Response _erro(int status, String codigo) =>
    _json({'codigo': codigo, 'mensagem': 'x', 'request_id': 'r'}, status);

/// API falsa: administradores do condomínio 7, convites e entrada.
class _Servidor {
  List<Map<String, dynamic>> admins = [
    {'id': 1, 'nome': 'Ana Ribeiro', 'criado_em': '2026-11-02T10:00:00Z', 'eu': true},
    {'id': 2, 'nome': 'Rui Matos', 'criado_em': '2026-12-01T10:00:00Z', 'eu': false},
  ];
  int estadoConvite = 201;
  int estadoEntrada = 201;
  Map<String, dynamic>? corpoEntrada;
  final pedidos = <String>[];

  ApiService get api => ApiService(client: MockClient((req) async {
        pedidos.add('${req.method} ${req.url.path}');
        final path = req.url.path;
        if (req.method == 'GET' && path == '/condominios/7/administradores') {
          expect(req.headers['Authorization'], 'Bearer cred-ana');
          return _json(admins, 200);
        }
        if (req.method == 'POST' && path == '/condominios/7/convites-admin') {
          if (estadoConvite == 409) return _erro(409, 'limite_administradores');
          return _json({'codigo': 'K7QM2XPA', 'expira_em': '2026-12-05T18:40:00Z'}, 201);
        }
        if (req.method == 'POST' && path == '/administradores') {
          corpoEntrada = jsonDecode(req.body) as Map<String, dynamic>;
          return switch (estadoEntrada) {
            404 => _erro(404, 'convite_invalido'),
            409 => _erro(409, 'limite_administradores'),
            429 => _json({'codigo': 'demasiados_pedidos', 'mensagem': 'x', 'request_id': 'r'}, 429),
            _ => _json({
                'id': 3,
                'nome': 'Paula',
                'condominio_id': 7,
                'condominio_nome': 'Rua das Flores, 12',
                'credencial': 'cred-paula',
              }, 201),
          };
        }
        return _json([], 200);
      }));
}

Widget _app(Widget home) => MaterialApp(home: home);

/// Armazenamento seguro que falha ao guardar (Keystore indisponível, por exemplo).
class _StoreQueFalha implements SessaoAdminStore {
  @override
  Future<SessaoAdmin?> ler() async => null;

  @override
  Future<void> guardar(SessaoAdmin sessao) => Future.error(Exception('keystore'));

  @override
  Future<void> apagar() async {}
}

void main() {
  group('1. Lista de administradores', () {
    testWidgets('mostra nome, data de entrada e marca este telemóvel', (tester) async {
      final s = _Servidor();
      await tester.pumpWidget(_app(AdministradoresScreen(api: s.api, sessao: _sessao)));
      await tester.pumpAndSettle();

      expect(find.text('Ana Ribeiro'), findsOneWidget);
      expect(find.text('Desde 02/11/2026 (você)'), findsOneWidget);
      expect(find.text('Rui Matos'), findsOneWidget);
      expect(find.text('Desde 01/12/2026'), findsOneWidget);
      expect(find.text('Máximo de 5 administradores.'), findsOneWidget);
    });

    testWidgets('com 5 administradores, Convidar fica desativado', (tester) async {
      final s = _Servidor()
        ..admins = [
          for (var i = 1; i <= 5; i++)
            {'id': i, 'nome': 'Admin $i', 'criado_em': '2026-11-02T10:00:00Z', 'eu': i == 1},
        ];
      await tester.pumpWidget(_app(AdministradoresScreen(api: s.api, sessao: _sessao)));
      await tester.pumpAndSettle();

      final botao = tester.widget<ButtonStyleButton>(
          find.ancestor(of: find.text('Convidar administrador'), matching: find.byWidgetPredicate((w) => w is ButtonStyleButton)));
      expect(botao.onPressed, isNull);
      expect(find.text('O condomínio já tem 5 administradores, o máximo.'), findsOneWidget);
    });
  });

  group('2. Código gerado', () {
    testWidgets('Convidar mostra o código em dois grupos, a validade e o aviso', (tester) async {
      final s = _Servidor();
      await tester.pumpWidget(_app(AdministradoresScreen(api: s.api, sessao: _sessao)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Convidar administrador'));
      await tester.pumpAndSettle();

      expect(s.pedidos, contains('POST /condominios/7/convites-admin'));
      expect(find.text('K7QM 2XPA'), findsOneWidget);
      expect(
        find.text('Válido até ${formatarValidade('2026-12-05T18:40:00Z')}. Só pode ser usado uma vez.'),
        findsOneWidget,
      );
      expect(find.text('Partilhar código'), findsOneWidget);
      expect(find.textContaining('Envie-o só a quem confia.'), findsOneWidget);
    });

    testWidgets('ao voltar do código, a lista é atualizada', (tester) async {
      final s = _Servidor();
      await tester.pumpWidget(_app(AdministradoresScreen(api: s.api, sessao: _sessao)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Convidar administrador'));
      await tester.pumpAndSettle();
      s.admins = [
        ...s.admins,
        {'id': 3, 'nome': 'Paula', 'criado_em': '2026-12-27T10:00:00Z', 'eu': false},
      ];
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Paula'), findsOneWidget);
      expect(s.pedidos.where((p) => p == 'GET /condominios/7/administradores'), hasLength(2));
    });

    testWidgets('409 do limite mostra a mensagem', (tester) async {
      final s = _Servidor()..estadoConvite = 409;
      await tester.pumpWidget(_app(AdministradoresScreen(api: s.api, sessao: _sessao)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Convidar administrador'));
      await tester.pumpAndSettle();
      expect(find.text('O condomínio já tem 5 administradores.'), findsOneWidget);
    });

    test('formatarCodigoConvite separa em dois grupos de 4', () {
      expect(formatarCodigoConvite('K7QM2XPA'), 'K7QM 2XPA');
    });
  });

  group('3. Entrada', () {
    testWidgets('o ecrã inicial tem "Tenho um código de convite"', (tester) async {
      await tester.pumpWidget(_app(LandingScreen(
        store: MemoriaSessaoAdminStore(),
        storeResidente: MemoriaSessaoResidenteStore(),
        api: _Servidor().api,
      )));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Tenho um código de convite'));
      await tester.tap(find.text('Tenho um código de convite'));
      await tester.pumpAndSettle();
      expect(find.byType(EntrarConviteScreen), findsOneWidget);
      // Sem sessão de residente, não há aviso.
      expect(find.textContaining('identidade de residente'), findsNothing);
    });

    testWidgets('o residente com sessão encontra o convite no menu dos Reportes', (tester) async {
      await tester.pumpWidget(_app(HomeScreen(
        api: _Servidor().api,
        sessaoResidente: _marta,
        storeResidente: MemoriaSessaoResidenteStore(_marta),
        storeAdmin: MemoriaSessaoAdminStore(),
        fila: MemoriaFilaLocal(),
        lembretes: MemoriaLembretes(autorizado: true),
      )));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Mais opções'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Tenho um código de convite'));
      await tester.pumpAndSettle();
      expect(find.byType(EntrarConviteScreen), findsOneWidget);
      expect(
        find.text('Este telemóvel deixa de estar ligado à sua identidade de residente.'),
        findsOneWidget,
      );
    });

    testWidgets('o administrador não tem o menu', (tester) async {
      await tester.pumpWidget(_app(ReportesListScreen(
        api: _Servidor().api,
        credencial: 'cred-ana',
        podeReportar: false,
        fila: MemoriaFilaLocal(),
      )));
      await tester.pump();
      expect(find.byTooltip('Mais opções'), findsNothing);
    });
  });

  group('4. Usar o convite', () {
    Future<void> preencher(WidgetTester tester, String codigo, String nome) async {
      await tester.enterText(find.byKey(const Key('codigo')), codigo);
      await tester.enterText(find.byKey(const Key('nome')), nome);
      await tester.tap(find.text('Entrar'));
      await tester.pumpAndSettle();
    }

    testWidgets('entra, guarda a sessão de administrador e termina a de residente',
        (tester) async {
      final s = _Servidor();
      final admin = MemoriaSessaoAdminStore();
      final residente = MemoriaSessaoResidenteStore(_marta);
      final lembretes = MemoriaLembretes(autorizado: true);
      await tester.pumpWidget(_app(EntrarConviteScreen(
        api: s.api,
        store: admin,
        storeResidente: residente,
        temSessaoResidente: true,
        lembretes: lembretes,
      )));
      await preencher(tester, 'k7qm 2xpa', ' Paula ');

      expect(s.corpoEntrada, {'codigo': 'k7qm 2xpa', 'nome': 'Paula'});
      expect(await admin.ler(),
          const SessaoAdmin(condominioId: 7, nomeCondominio: 'Rua das Flores, 12', credencial: 'cred-paula'));
      expect(await residente.ler(), isNull);
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(find.text('Administradores'), findsOneWidget);
    });

    testWidgets('com reportes por enviar, avisa quantos se perdem e pede confirmação',
        (tester) async {
      final s = _Servidor();
      final fila = MemoriaFilaLocal();
      const autor = 'residente:marta';
      for (final descricao in ['Fuga na garagem', 'Luz fundida']) {
        await fila.guardar(TipoFila.reporte, autor: autor, dados: {'descricao': descricao});
      }
      await fila.guardar(TipoFila.reporte, autor: 'residente:outro', dados: {'descricao': 'x'});
      final residente = MemoriaSessaoResidenteStore(_marta);
      await tester.pumpWidget(_app(EntrarConviteScreen(
        api: s.api,
        store: MemoriaSessaoAdminStore(),
        storeResidente: residente,
        temSessaoResidente: true,
        fila: fila,
        autorResidente: autor,
      )));
      await tester.pumpAndSettle();
      expect(find.textContaining('2 reportes por enviar'), findsOneWidget);

      // Cancelar não envia nada e mantém a sessão de residente.
      await preencher(tester, 'K7QM2XPA', 'Paula');
      expect(find.text('Perder 2 reportes por enviar?'), findsOneWidget);
      await tester.tap(find.text('Cancelar'));
      await tester.pumpAndSettle();
      expect(s.pedidos, isEmpty);
      expect(await residente.ler(), isNotNull);

      // Confirmar entra e apaga os itens que já não podiam ser enviados.
      await tester.tap(find.text('Entrar'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Entrar e perder'));
      await tester.pumpAndSettle();
      expect(s.pedidos.first, 'POST /administradores');
      expect(find.byType(HomeScreen), findsOneWidget);
      expect((await fila.itens()).map((i) => i.autor), ['residente:outro']);
    });

    testWidgets('se a sessão não ficar guardada, entra na mesma e não diz "Sem ligação"',
        (tester) async {
      final s = _Servidor();
      final residente = MemoriaSessaoResidenteStore(_marta);
      await tester.pumpWidget(_app(EntrarConviteScreen(
        api: s.api,
        store: _StoreQueFalha(),
        storeResidente: residente,
        temSessaoResidente: true,
      )));
      await preencher(tester, 'K7QM2XPA', 'Paula');

      // O convite já foi gasto: repetir daria "Código inválido". A sessão fica
      // em memória e a de residente continua guardada, para não ficar sem nenhuma.
      expect(find.textContaining('Sem ligação'), findsNothing);
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(await residente.ler(), isNotNull);
    });

    testWidgets('código com menos de 8 caracteres não é enviado', (tester) async {
      final s = _Servidor();
      await tester.pumpWidget(_app(EntrarConviteScreen(
        api: s.api,
        store: MemoriaSessaoAdminStore(),
        storeResidente: MemoriaSessaoResidenteStore(),
      )));
      await preencher(tester, 'K7QM', 'Paula');
      expect(find.text('O código tem 8 caracteres'), findsOneWidget);
      expect(s.pedidos, isEmpty);
    });
  });

  group('5. Erros', () {
    for (final (estado, mensagem) in [
      (404, kConviteInvalido),
      (409, 'O condomínio já tem 5 administradores.'),
      (429, 'Demasiadas tentativas. Tente daqui a uma hora.'),
    ]) {
      testWidgets('$estado mostra "$mensagem" e não guarda sessão', (tester) async {
        final s = _Servidor()..estadoEntrada = estado;
        final admin = MemoriaSessaoAdminStore();
        final residente = MemoriaSessaoResidenteStore(_marta);
        await tester.pumpWidget(_app(EntrarConviteScreen(
          api: s.api,
          store: admin,
          storeResidente: residente,
          temSessaoResidente: true,
        )));
        await tester.enterText(find.byKey(const Key('codigo')), 'K7QM2XPA');
        await tester.enterText(find.byKey(const Key('nome')), 'Paula');
        await tester.tap(find.text('Entrar'));
        await tester.pumpAndSettle();

        expect(find.text(mensagem), findsOneWidget);
        expect(await admin.ler(), isNull);
        expect(await residente.ler(), isNotNull);
      });
    }
  });

  group('Acessibilidade (TalkBack)', () {
    testWidgets('lista, código e entrada cumprem as regras de acessibilidade', (tester) async {
      final handle = tester.ensureSemantics();
      final s = _Servidor();
      await tester.pumpWidget(_app(AdministradoresScreen(api: s.api, sessao: _sessao)));
      await tester.pumpAndSettle();
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      await expectLater(tester, meetsGuideline(textContrastGuideline));

      await tester.tap(find.text('Convidar administrador'));
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel(RegExp('Código K 7 Q M 2 X P A')), findsOneWidget);
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      await expectLater(tester, meetsGuideline(textContrastGuideline));

      await tester.pumpWidget(_app(EntrarConviteScreen(
        api: s.api,
        store: MemoriaSessaoAdminStore(),
        storeResidente: MemoriaSessaoResidenteStore(),
      )));
      await tester.pumpAndSettle();
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      handle.dispose();
    });

    testWidgets('o erro do convite é anunciado (live region)', (tester) async {
      final handle = tester.ensureSemantics();
      final s = _Servidor()..estadoEntrada = 404;
      await tester.pumpWidget(_app(EntrarConviteScreen(
        api: s.api,
        store: MemoriaSessaoAdminStore(),
        storeResidente: MemoriaSessaoResidenteStore(),
      )));
      await tester.enterText(find.byKey(const Key('codigo')), 'K7QM2XPA');
      await tester.enterText(find.byKey(const Key('nome')), 'Paula');
      await tester.tap(find.text('Entrar'));
      await tester.pumpAndSettle();
      final semantica = tester.getSemantics(find.text(kConviteInvalido));
      expect(semantica.getSemanticsData().flagsCollection.isLiveRegion, isTrue);
      handle.dispose();
    });
  });
}
