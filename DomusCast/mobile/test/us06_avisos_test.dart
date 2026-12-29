// US-06: o administrador publica e arquiva avisos; todos os consultam no quadro.
import 'dart:async';
import 'dart:convert';

import 'package:domuscast/screens/avisos_screen.dart';
import 'package:domuscast/services/api_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

http.Response _erro(int status, [String codigo = 'erro']) =>
    _json({'codigo': codigo, 'mensagem': 'Mensagem da API', 'request_id': 'r'}, status);

Map<String, dynamic> _aviso(int id, String titulo, {String dia = '02', String? arquivado}) => {
  'id': id,
  'titulo': titulo,
  'texto': 'Texto de $titulo',
  'publicado_em': '2026-12-${dia}T12:00:00Z',
  'arquivado_em': arquivado,
};

/// API em memória, com os pedidos recebidos e falhas à escolha.
class _Api {
  List<Map<String, dynamic>> ativos;
  List<Map<String, dynamic>> historico;
  final pedidos = <http.Request>[];

  /// Responde em vez da API, se devolver uma resposta (ou lançar uma falha).
  FutureOr<http.Response?> Function(http.Request)? desvio;

  _Api({this.ativos = const [], this.historico = const []});

  late final servico = ApiService(
    baseUrl: 'http://api.test',
    client: MockClient((r) async {
      pedidos.add(r);
      final desviada = await desvio?.call(r);
      if (desviada != null) return desviada;
      if (r.method == 'GET') {
        return _json(r.url.queryParameters['arquivados'] == 'true' ? historico : ativos);
      }
      if (r.url.path == '/avisos') {
        final novo = {..._aviso(99, ''), ...jsonDecode(r.body) as Map<String, dynamic>};
        ativos = [novo, ...ativos];
        return _json(novo, 201);
      }
      final id = int.parse(r.url.pathSegments[1]);
      final aviso = {
        ...ativos.firstWhere((a) => a['id'] == id),
        'arquivado_em': '2026-12-20T12:00:00Z',
      };
      ativos = [for (final a in ativos) if (a['id'] != id) a];
      historico = [aviso, ...historico];
      return _json(aviso);
    }),
  );

  Iterable<http.Request> get posts => pedidos.where((r) => r.method == 'POST');
}

Future<void> _abrir(
  WidgetTester tester,
  _Api api, {
  bool admin = true,
  ValueNotifier<bool>? ativo,
  VoidCallback? aoRemover,
}) async {
  tester.view.physicalSize = const Size(900, 2000);
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: AvisosScreen(
      api: api.servico,
      credencial: 'cred',
      podeGerir: admin,
      ativo: ativo,
      onAcessoRemovido: aoRemover,
    ),
  ));
  await tester.pumpAndSettle();
}

/// O que foi anunciado ao leitor de ecrã desde a última chamada.
List<String> _anuncios(WidgetTester tester) => [
  for (final a in tester.takeAnnouncements()) a.message,
];

Finder _campo(int i) => find.byType(TextFormField).at(i);

Future<void> _preencher(WidgetTester tester, {String titulo = 'Corte de água', String texto = 'Quinta'}) async {
  await tester.tap(find.text('Publicar aviso'));
  await tester.pumpAndSettle();
  await tester.enterText(_campo(0), titulo);
  await tester.enterText(_campo(1), texto);
}

Future<void> _tocar(WidgetTester tester, String texto) async {
  await tester.tap(find.text(texto).last);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('o residente vê os ativos pela ordem da API, sem ações', (tester) async {
    final semantics = tester.ensureSemantics();
    final api = _Api(ativos: [_aviso(2, 'Corte de água'), _aviso(1, 'Limpeza', dia: '01')]);
    await _abrir(tester, api, admin: false);

    expect(api.pedidos.single.url.queryParameters, {'arquivados': 'false'});
    expect(api.pedidos.single.headers['authorization'], 'Bearer cred');
    expect(find.text('Publicado a 02/12/2026'), findsOneWidget);
    expect(find.text('Texto de Corte de água'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('Corte de água')).dy,
      lessThan(tester.getTopLeft(find.text('Limpeza')).dy),
    );
    expect(find.text('Publicar aviso'), findsNothing);
    expect(find.text('Arquivar'), findsNothing);
    // O TalkBack lê o aviso inteiro de uma só vez.
    expect(
      find.bySemanticsLabel('Corte de água\nPublicado a 02/12/2026\nTexto de Corte de água'),
      findsOneWidget,
    );
    semantics.dispose();
  });

  testWidgets('o histórico mostra os arquivados com as duas datas, sem ações', (tester) async {
    final api = _Api(historico: [_aviso(1, 'Assembleia', arquivado: '2026-12-20T12:00:00Z')]);
    await _abrir(tester, api);
    expect(find.text('Ainda não há avisos.'), findsOneWidget);

    await _tocar(tester, 'Histórico');

    expect(find.text('Publicado a 02/12/2026, arquivado a 20/12/2026'), findsOneWidget);
    expect(find.text('Arquivar'), findsNothing);
    expect(find.text('Publicar aviso'), findsNothing);
  });

  testWidgets('histórico vazio tem mensagem própria', (tester) async {
    await _abrir(tester, _Api(), admin: false);
    await _tocar(tester, 'Histórico');
    expect(find.text('Ainda não há avisos arquivados.'), findsOneWidget);
  });

  testWidgets('a resposta atrasada dos ativos não aparece no histórico', (tester) async {
    final lenta = Completer<http.Response>();
    final api = _Api(historico: [_aviso(1, 'Assembleia', arquivado: '2026-12-20T12:00:00Z')])
      ..desvio = (r) => r.url.queryParameters['arquivados'] == 'false' ? lenta.future : null;
    await tester.pumpWidget(MaterialApp(home: AvisosScreen(api: api.servico)));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    await _tocar(tester, 'Histórico');
    lenta.complete(_json([_aviso(2, 'Corte de água')]));
    await tester.pumpAndSettle();

    expect(find.text('Assembleia'), findsOneWidget);
    expect(find.text('Corte de água'), findsNothing);
  });

  testWidgets('erro ao carregar é anunciado e permite tentar novamente', (tester) async {
    final semantics = tester.ensureSemantics();
    final api = _Api(ativos: [_aviso(1, 'Limpeza')])
      ..desvio = (_) => throw http.ClientException('sem rede');
    await _abrir(tester, api, admin: false);

    final erro = find.textContaining('Não foi possível carregar os avisos.');
    expect(tester.getSemantics(erro), isSemantics(isLiveRegion: true));
    expect(find.text('Ainda não há avisos.'), findsNothing);

    // A mesma falha outra vez: é anunciada na mesma, uma só vez.
    await _tocar(tester, 'Tentar novamente');
    expect(_anuncios(tester), [contains('Não foi possível carregar os avisos.')]);
    expect(tester.getSemantics(erro), isSemantics(isLiveRegion: false));

    api.desvio = null;
    await _tocar(tester, 'Tentar novamente');
    expect(find.text('Limpeza'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('atualiza de 30 em 30 segundos e mantém a lista se a API falhar', (tester) async {
    final api = _Api(ativos: [_aviso(1, 'Limpeza')]);
    await _abrir(tester, api, admin: false);

    api.desvio = (_) => _erro(503);
    await tester.pump(kIntervaloAvisos);
    await tester.pumpAndSettle();
    expect(find.text('Limpeza'), findsOneWidget);
    expect(find.textContaining('A mostrar a última lista recebida.'), findsOneWidget);

    api
      ..desvio = null
      ..ativos = [_aviso(2, 'Corte de água'), ...api.ativos];
    await tester.pump(kIntervaloAvisos);
    await tester.pumpAndSettle();
    expect(find.text('Corte de água'), findsOneWidget);
    expect(find.textContaining('A mostrar a última lista recebida.'), findsNothing);
  });

  testWidgets('só pede os avisos com o separador visível', (tester) async {
    final ativo = ValueNotifier(false);
    addTearDown(ativo.dispose);
    final api = _Api(ativos: [_aviso(1, 'Limpeza')]);
    await tester.pumpWidget(MaterialApp(home: AvisosScreen(api: api.servico, ativo: ativo)));
    await tester.pump(kIntervaloAvisos);
    expect(api.pedidos, isEmpty);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    ativo.value = true;
    await tester.pumpAndSettle();
    expect(find.text('Limpeza'), findsOneWidget);

    ativo.value = false;
    await tester.pump(kIntervaloAvisos * 2);
    expect(api.pedidos, hasLength(1));
  });

  testWidgets('401: o residente perde o acesso e o administrador vê a sessão inválida',
      (tester) async {
    var removido = 0;
    final api = _Api()..desvio = (_) => _erro(401);
    await tester.pumpWidget(MaterialApp(
      home: AvisosScreen(api: api.servico, onAcessoRemovido: () => removido++),
    ));
    await tester.pump();
    expect(removido, 1);

    await tester.pumpWidget(const SizedBox());
    await _abrir(tester, api);
    expect(find.text('A sua sessão já não é válida.'), findsOneWidget);
  });

  testWidgets('o administrador publica e o aviso aparece no topo', (tester) async {
    final api = _Api(ativos: [_aviso(1, 'Limpeza', dia: '01')]);
    await _abrir(tester, api);
    await _preencher(tester, titulo: '  Corte de água ', texto: ' Quinta\nàs 9:00 ');
    expect(find.textContaining('Não inclua dados pessoais'), findsOneWidget);
    await _tocar(tester, 'Publicar');

    expect(jsonDecode(api.posts.single.body), {'titulo': 'Corte de água', 'texto': 'Quinta\nàs 9:00'});
    expect(find.text('Aviso publicado. Todos os residentes o podem ver.'), findsOneWidget);
    expect(find.text('Corte de água'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('Corte de água')).dy,
      lessThan(tester.getTopLeft(find.text('Limpeza')).dy),
    );

    // O formulário seguinte começa vazio.
    await _tocar(tester, 'Publicar aviso');
    expect(tester.widget<TextFormField>(_campo(0)).controller!.text, isEmpty);
  });

  testWidgets('sem título ou texto não sai nenhum pedido e o erro fica no campo', (tester) async {
    final semantics = tester.ensureSemantics();
    final api = _Api();
    await _abrir(tester, api);
    await _preencher(tester, titulo: '   ', texto: '');
    expect(tester.getSemantics(find.byType(EditableText).first).label, contains('Título'));
    expect(tester.getSemantics(find.byType(EditableText).last).label, contains('Texto'));
    await _tocar(tester, 'Publicar');

    expect(find.text('Indique um título.'), findsOneWidget);
    expect(find.text('Escreva o texto do aviso.'), findsOneWidget);
    expect(api.posts, isEmpty);
    // O TalkBack ouve os dois erros, e ouve-os outra vez ao repetir.
    const ambos = 'Indique um título. Escreva o texto do aviso.';
    expect(_anuncios(tester), contains(ambos));
    await _tocar(tester, 'Publicar');
    expect(_anuncios(tester), contains(ambos));

    await tester.enterText(_campo(0), 'Corte');
    await tester.pump();
    expect(find.text('Indique um título.'), findsNothing);
    await _tocar(tester, 'Publicar');
    expect(_anuncios(tester), contains('Escreva o texto do aviso.'));
    expect(api.posts, isEmpty);
    semantics.dispose();
  });

  testWidgets('os campos têm o limite do contrato, com contador', (tester) async {
    await _abrir(tester, _Api());
    await _preencher(tester, titulo: 't' * 130, texto: 'x' * 2010);
    await tester.pump();
    expect(find.text('120/120'), findsOneWidget);
    expect(find.text('2000/2000'), findsOneWidget);
  });

  testWidgets('sem ligação não diz que publicou, mantém o texto e tenta novamente', (tester) async {
    final semantics = tester.ensureSemantics();
    final api = _Api();
    await _abrir(tester, api);
    await _preencher(tester);
    api.desvio = (_) => throw http.ClientException('sem rede');
    await _tocar(tester, 'Publicar');

    final erro = find.textContaining('Não foi possível publicar o aviso. Verifique a ligação');
    final falha = [contains('Não foi possível publicar o aviso. Verifique a ligação')];
    expect(erro, findsOneWidget);
    expect(_anuncios(tester), falha);
    expect(find.textContaining('Aviso publicado'), findsNothing);
    expect(find.text('Corte de água'), findsOneWidget);
    expect(find.text('Quinta'), findsOneWidget);

    // A mesma falha outra vez: é anunciada na mesma.
    await _tocar(tester, 'Tentar novamente');
    expect(_anuncios(tester), falha);

    api.desvio = null;
    await _tocar(tester, 'Tentar novamente');
    expect(find.text('Aviso publicado. Todos os residentes o podem ver.'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('sem confirmação manda ver o quadro, e o texto espera no formulário', (tester) async {
    final api = _Api();
    await _abrir(tester, api);
    await _preencher(tester);
    api.desvio = (r) => r.method == 'POST' ? Completer<http.Response>().future : null;
    await tester.tap(find.text('Publicar'));
    await tester.pump(ApiService.timeoutAvisos);
    await tester.pumpAndSettle();
    expect(find.textContaining('Não foi possível confirmar a publicação.'), findsOneWidget);

    await tester.pageBack();
    await tester.pumpAndSettle();
    await _tocar(tester, 'Publicar aviso');
    expect(find.text('Corte de água'), findsOneWidget);
    expect(find.text('Quinta'), findsOneWidget);
  });

  for (final (status, texto) in [
    (401, 'sessão já não é válida'),
    (403, 'Só o administrador'),
    (422, 'Verifique o título'),
    (503, 'serviço está indisponível'),
  ]) {
    testWidgets('publicar com $status explica a falha e mantém o texto', (tester) async {
      final api = _Api();
      await _abrir(tester, api);
      await _preencher(tester);
      api.desvio = (_) => _erro(status);
      await _tocar(tester, 'Publicar');
      expect(find.textContaining(texto), findsOneWidget);
      expect(find.text('Corte de água'), findsOneWidget);
    });
  }

  testWidgets('arquivar pede confirmação e passa o aviso para o histórico', (tester) async {
    final semantics = tester.ensureSemantics();
    final api = _Api(ativos: [_aviso(2, 'Corte de água'), _aviso(1, 'Limpeza')]);
    await _abrir(tester, api);
    expect(find.bySemanticsLabel('Arquivar o aviso Corte de água'), findsOneWidget);

    await tester.tap(find.text('Arquivar').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('Não se pode desfazer.'), findsOneWidget);
    await _tocar(tester, 'Cancelar');
    expect(api.posts, isEmpty);

    await tester.tap(find.text('Arquivar').first);
    await tester.pumpAndSettle();
    await _tocar(tester, 'Arquivar');
    expect(api.posts.single.url.path, '/avisos/2/arquivar');
    expect(find.text('Aviso arquivado. Continua disponível no Histórico.'), findsOneWidget);
    expect(find.text('Corte de água'), findsNothing);
    expect(find.text('Limpeza'), findsOneWidget);

    await _tocar(tester, 'Histórico');
    expect(find.text('Corte de água'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('arquivado noutro dispositivo (409): avisa e tira-o do quadro', (tester) async {
    final api = _Api(ativos: [_aviso(1, 'Limpeza')]);
    await _abrir(tester, api);
    api.desvio = (r) {
      if (r.method != 'POST') return null;
      api.ativos = [];
      return _erro(409, 'aviso_ja_arquivado');
    };
    await _tocar(tester, 'Arquivar');
    await _tocar(tester, 'Arquivar');
    expect(find.text('Este aviso já tinha sido arquivado.'), findsOneWidget);
    expect(find.text('Limpeza'), findsNothing);
  });

  testWidgets('arquivar sem ligação não diz que arquivou e mantém o aviso', (tester) async {
    final api = _Api(ativos: [_aviso(1, 'Limpeza')]);
    await _abrir(tester, api);
    api.desvio = (_) => throw http.ClientException('sem rede');
    await _tocar(tester, 'Arquivar');
    await _tocar(tester, 'Arquivar');
    expect(find.textContaining('Não foi possível confirmar que o aviso ficou arquivado'), findsOneWidget);
    expect(find.text('Limpeza'), findsOneWidget);
    expect(tester.widget<OutlinedButton>(find.byType(OutlinedButton)).enabled, isTrue);
  });

  testWidgets('com letra a 200% o quadro e o formulário não transbordam', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await _abrir(tester, _Api(ativos: [_aviso(1, 'Corte de água na coluna do lado direito')]));
    await _tocar(tester, 'Publicar aviso');
    expect(tester.takeException(), isNull);
  });
}
