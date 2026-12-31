import 'dart:async';
import 'dart:convert';

import 'package:domuscast/local/queue_db.dart';
import 'package:domuscast/screens/reporte_detalhe_screen.dart';
import 'package:domuscast/screens/reportes_list_screen.dart';
import 'package:domuscast/services/api_service.dart';
import 'package:domuscast/widgets/estado_badge.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

http.Response jsonResponse(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

Map<String, dynamic> reporte(
  int id,
  String descricao, {
  String estado = 'aberto',
  int? duplicadoDe,
  List<Map<String, dynamic>>? coReporters,
}) => {
  'id': id,
  'descricao': descricao,
  'estado': estado,
  'criado_em': '2026-11-19T09:20:00Z',
  'atualizado_em': '2026-11-19T09:20:00Z',
  'meu': false,
  'autor_nome': 'Rui Costa',
  'fracao': 'A',
  'foto_url': null,
  'duplicado_de_id': duplicadoDe,
  'co_reporters': coReporters,
  'historico': [
    {'estado_novo': 'aberto', 'autor_tipo': 'sistema', 'criado_em': '2026-11-19T09:20:00Z'},
  ],
};

/// Lista do administrador: o próprio (#118), um candidato aberto (#104), um em
/// curso (#112), um resolvido (#90) e um duplicado (#95).
final lista = [
  reporte(118, 'Luz fundida na entrada'),
  reporte(104, 'Luz da entrada fundida'),
  reporte(112, 'Luz da garagem', estado: 'em_curso'),
  reporte(90, 'Porta da garagem', estado: 'resolvido'),
  reporte(95, 'Luz apagada', estado: 'resolvido', duplicadoDe: 104),
];

Future<void> abrirDetalhe(WidgetTester tester, ApiService api, {int id = 118, bool admin = true}) async {
  await tester.pumpWidget(MaterialApp(home: ReporteDetalheScreen(
    key: UniqueKey(),
    api: api,
    credencial: admin ? 'admin' : 'residente',
    reporteId: id,
    podeMudarEstado: admin,
  )));
  await tester.pumpAndSettle();
}

Future<void> escolherOriginal(WidgetTester tester, String titulo) async {
  await tester.tap(find.widgetWithText(OutlinedButton, 'Marcar como duplicado'));
  await tester.pumpAndSettle();
  await tester.tap(find.text(titulo));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Continuar'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('administrador escolhe o original, confirma e vê a ligação', (tester) async {
    final semantics = tester.ensureSemantics();
    final pedidos = <http.Request>[];
    final api = ApiService(
      baseUrl: 'http://api.test',
      client: MockClient((request) async {
        pedidos.add(request);
        if (request.method == 'POST') {
          return jsonResponse(reporte(118, 'Luz fundida na entrada', estado: 'resolvido', duplicadoDe: 104));
        }
        if (request.url.path == '/reportes') return jsonResponse(lista);
        return jsonResponse(reporte(118, 'Luz fundida na entrada'));
      }),
    );
    await abrirDetalhe(tester, api);
    await tester.tap(find.widgetWithText(OutlinedButton, 'Marcar como duplicado'));
    await tester.pumpAndSettle();

    // Só os candidatos válidos: sem o próprio, os resolvidos e os duplicados.
    expect(find.text('Escolher original'), findsOneWidget);
    expect(find.text('#104 - Luz da entrada fundida'), findsOneWidget);
    expect(find.text('#112 - Luz da garagem'), findsOneWidget);
    expect(find.textContaining('#118'), findsNothing);
    expect(find.textContaining('#90'), findsNothing);
    expect(find.textContaining('#95'), findsNothing);
    // Sem escolha, não se pode continuar.
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Continuar')).onPressed, isNull);

    await tester.tap(find.text('#104 - Luz da entrada fundida'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Continuar'));
    await tester.pumpAndSettle();

    // Ecrã 3: explica o efeito antes da ação irreversível.
    expect(find.text('Será fechado como duplicado de:'), findsOneWidget);
    expect(find.text('O autor de #118 passa a co-reporter de #104.'), findsOneWidget);
    expect(pedidos.where((p) => p.method == 'POST'), isEmpty);

    await tester.tap(find.text('Confirmar'));
    await tester.pumpAndSettle();

    final post = pedidos.singleWhere((p) => p.method == 'POST');
    expect(post.url.path, '/reportes/118/duplicado');
    expect(post.headers['Authorization'], 'Bearer admin');
    expect(jsonDecode(post.body), {'original_id': 104});

    // Ecrã 4: de volta ao detalhe, resolvido e ligado ao original.
    expect(find.text('Reporte #118'), findsOneWidget);
    expect(find.widgetWithText(EstadoBadge, 'Resolvido'), findsOneWidget);
    expect(find.text('Reporte duplicado do #104'), findsOneWidget);
    expect(find.textContaining('Reporte marcado como duplicado'), findsOneWidget);
    expect(find.text('Marcar como duplicado'), findsNothing);

    // Num ecrã baixo, a confirmação continua visível e é anunciada.
    tester.view.physicalSize = const Size(2400, 1200);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pump();
    final confirmacao = find.textContaining('Reporte marcado como duplicado');
    expect(confirmacao.hitTestable(), findsOneWidget);
    expect(tester.getSemantics(confirmacao), isSemantics(isLiveRegion: true));
    semantics.dispose();
  });

  testWidgets('pesquisa por texto e por número', (tester) async {
    final api = ApiService(client: MockClient((request) async {
      if (request.url.path == '/reportes') return jsonResponse(lista);
      return jsonResponse(reporte(118, 'Luz fundida na entrada'));
    }));
    await abrirDetalhe(tester, api);
    await tester.tap(find.widgetWithText(OutlinedButton, 'Marcar como duplicado'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'garagem');
    await tester.pump();
    expect(find.text('#112 - Luz da garagem'), findsOneWidget);
    expect(find.text('#104 - Luz da entrada fundida'), findsNothing);

    await tester.enterText(find.byType(TextField), '#104');
    await tester.pump();
    expect(find.text('#104 - Luz da entrada fundida'), findsOneWidget);
    expect(find.text('#112 - Luz da garagem'), findsNothing);

    await tester.enterText(find.byType(TextField), 'elevador');
    await tester.pump();
    expect(find.text('Nenhum reporte corresponde à pesquisa.'), findsOneWidget);
  });

  testWidgets('cancelar volta à escolha sem enviar nada', (tester) async {
    var posts = 0;
    final api = ApiService(client: MockClient((request) async {
      if (request.method == 'POST') posts++;
      if (request.url.path == '/reportes') return jsonResponse(lista);
      return jsonResponse(reporte(118, 'Luz fundida na entrada'));
    }));
    await abrirDetalhe(tester, api);
    await escolherOriginal(tester, '#104 - Luz da entrada fundida');

    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();

    expect(find.text('Escolher original'), findsOneWidget);
    expect(posts, 0);
  });

  testWidgets('sem candidatos, explica e não mostra Continuar', (tester) async {
    final api = ApiService(client: MockClient((request) async {
      if (request.url.path == '/reportes') return jsonResponse([lista[0], lista[3]]);
      return jsonResponse(reporte(118, 'Luz fundida na entrada'));
    }));
    await abrirDetalhe(tester, api);
    await tester.tap(find.widgetWithText(OutlinedButton, 'Marcar como duplicado'));
    await tester.pumpAndSettle();

    expect(find.text('Não há outros reportes abertos ou em curso para escolher.'), findsOneWidget);
    expect(find.text('Continuar'), findsNothing);
  });

  for (final (codigo, mensagem) in [
    ('original_oculto', 'O reporte escolhido está oculto aos residentes.'),
    ('original_resolvido', 'O reporte escolhido já está resolvido.'),
    ('original_ja_duplicado', 'O reporte escolhido é um duplicado.'),
    ('reporte_ja_duplicado', 'Este reporte já foi marcado como duplicado.'),
  ]) {
    testWidgets('409 $codigo mostra a causa e volta ao detalhe sem repetir', (tester) async {
      var posts = 0;
      var gets = 0;
      final api = ApiService(client: MockClient((request) async {
        if (request.method == 'POST') {
          posts++;
          return jsonResponse({'codigo': codigo, 'mensagem': 'x', 'request_id': 'r'}, 409);
        }
        if (request.url.path == '/reportes') return jsonResponse(lista);
        gets++;
        return jsonResponse(reporte(118, 'Luz fundida na entrada'));
      }));
      await abrirDetalhe(tester, api);
      await escolherOriginal(tester, '#104 - Luz da entrada fundida');
      await tester.tap(find.text('Confirmar'));
      await tester.pumpAndSettle();

      expect(find.text('Não foi possível marcar o reporte como duplicado.'), findsOneWidget);
      expect(find.textContaining(mensagem), findsOneWidget);
      await tester.tap(find.text('Voltar ao detalhe'));
      await tester.pumpAndSettle();

      expect(find.text('Reporte #118'), findsOneWidget);
      expect(posts, 1);
      expect(gets, 2, reason: 'o detalhe volta a carregar o reporte');
      expect(find.textContaining('Reporte marcado como duplicado'), findsNothing);
    });
  }

  testWidgets('sem resposta da API acaba em timeout e não diz que marcou', (tester) async {
    final semResposta = Completer<http.Response>();
    final api = ApiService(client: MockClient((request) async {
      if (request.method == 'POST') return semResposta.future;
      if (request.url.path == '/reportes') return jsonResponse(lista);
      return jsonResponse(reporte(118, 'Luz fundida na entrada'));
    }));
    await abrirDetalhe(tester, api);
    await escolherOriginal(tester, '#104 - Luz da entrada fundida');
    await tester.tap(find.text('Confirmar'));
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    await tester.pump(ApiService.timeoutMudarEstado);
    await tester.pump();
    expect(find.textContaining('Sem ligação'), findsOneWidget);
    // A falha é anunciada pelo leitor de ecrã, com a causa.
    final semantics = tester.ensureSemantics();
    final anuncio = tester.getSemantics(find.text('Não foi possível marcar o reporte como duplicado.'));
    expect(anuncio, isSemantics(isLiveRegion: true));
    expect(anuncio.label, contains('Sem ligação'));
    semantics.dispose();
  });

  testWidgets('ligação abre o original e o administrador vê os co-reporters', (tester) async {
    final api = ApiService(client: MockClient((request) async {
      if (request.url.path == '/reportes/104') {
        return jsonResponse(reporte(104, 'Luz da entrada fundida', coReporters: [
          {'nome': 'Marta Silva', 'fracao': 'B', 'removido': false},
          {'nome': null, 'fracao': 'C', 'removido': true},
        ]));
      }
      return jsonResponse(reporte(118, 'Luz fundida na entrada', estado: 'resolvido', duplicadoDe: 104));
    }));
    final semantics = tester.ensureSemantics();
    await abrirDetalhe(tester, api);
    expect(find.text('Marcar como duplicado'), findsNothing);
    expect(
      tester.getSemantics(find.text('Reporte duplicado do #104')),
      isSemantics(isLink: true),
    );

    await tester.tap(find.text('Reporte duplicado do #104'));
    await tester.pumpAndSettle();

    expect(find.text('Reporte #104'), findsOneWidget);
    expect(find.text('Também reportado por'), findsOneWidget);
    expect(find.text('Marta Silva, fração B'), findsOneWidget);
    expect(find.text('Residente removido, fração C'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('lista mostra a ligação ao original no cartão do duplicado', (tester) async {
    final api = ApiService(client: MockClient((_) async => jsonResponse([
      reporte(118, 'Luz fundida na entrada', estado: 'resolvido', duplicadoDe: 104),
      reporte(104, 'Luz da entrada fundida'),
    ])));
    await tester.pumpWidget(MaterialApp(home: ReportesListScreen(
      api: api,
      credencial: 'residente',
      fila: MemoriaFilaLocal(),
    )));
    await tester.pumpAndSettle();

    expect(find.text('Duplicado do #104'), findsOneWidget);
    final cartao = find.ancestor(of: find.text('Duplicado do #104'), matching: find.byType(Card));
    expect(find.descendant(of: cartao, matching: find.byIcon(Icons.link)), findsOneWidget);
    expect(find.descendant(of: cartao, matching: find.text('Luz fundida na entrada')), findsOneWidget);
  });

  testWidgets('residente vê a ligação mas não a ação nem os co-reporters', (tester) async {
    final api = ApiService(client: MockClient((request) async {
      return jsonResponse(reporte(118, 'Luz fundida na entrada', estado: 'resolvido', duplicadoDe: 104));
    }));
    await abrirDetalhe(tester, api, admin: false);

    expect(find.text('Reporte duplicado do #104'), findsOneWidget);
    expect(find.text('Marcar como duplicado'), findsNothing);
    expect(find.text('Também reportado por'), findsNothing);

    final aberto = ApiService(client: MockClient((_) async => jsonResponse(reporte(104, 'Luz'))));
    await abrirDetalhe(tester, aberto, id: 104, admin: false);
    expect(find.text('Marcar como duplicado'), findsNothing);
  });
}
