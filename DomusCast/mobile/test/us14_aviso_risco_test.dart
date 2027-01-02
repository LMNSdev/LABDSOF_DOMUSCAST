// US-14: o administrador liga um aviso de risco a um reporte por resolver.
import 'dart:async';
import 'dart:convert';

import 'package:domuscast/screens/avisos_screen.dart';
import 'package:domuscast/screens/marcar_duplicado_screen.dart';
import 'package:domuscast/screens/reporte_detalhe_screen.dart';
import 'package:domuscast/services/api_service.dart';
import 'package:domuscast/widgets/estado_badge.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _acao = 'Criar aviso de risco';
const _ativo = 'Há um aviso de risco ativo. É arquivado quando o reporte for resolvido.';

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

http.Response _erro(int status, [String codigo = 'erro']) =>
    _json({'codigo': codigo, 'mensagem': 'Mensagem da API', 'request_id': 'r'}, status);

Map<String, dynamic> _reporte({String estado = 'em_curso', bool oculto = false, int? aviso}) => {
  'id': 12,
  'descricao': 'Buraco junto à porta da garagem',
  'estado': estado,
  'criado_em': '2026-12-01T10:00:00Z',
  'atualizado_em': '2026-12-01T10:00:00Z',
  'meu': false,
  'autor_nome': 'Marta Silva',
  'fracao': 'A',
  'oculto': oculto,
  'aviso_ativo_id': aviso,
  'historico': [
    {
      'acao': 'estado',
      'estado_anterior': null,
      'estado_novo': 'aberto',
      'nota': null,
      'autor_tipo': 'sistema',
      'criado_em': '2026-12-01T10:00:00Z',
    },
  ],
};

Map<String, dynamic> _aviso({String? arquivado, bool resolvido = false, int? reporte = 12}) => {
  'id': 7,
  'titulo': 'Buraco no chão',
  'texto': 'Cuidado ao passar.',
  'local': 'Porta da garagem',
  'reporte_id': reporte,
  'reporte_resolvido': resolvido,
  'publicado_em': '2026-12-02T12:00:00Z',
  'arquivado_em': arquivado,
};

/// API com um só reporte. [publicar] responde ao `POST /avisos`.
class _Api {
  Map<String, dynamic> reporte;
  FutureOr<http.Response> Function() publicar;
  final posts = <http.Request>[];

  _Api({Map<String, dynamic>? reporte, FutureOr<http.Response> Function()? publicar})
    : reporte = reporte ?? _reporte(),
      publicar = publicar ?? (() => _json(_aviso(), 201));

  late final servico = ApiService(
    baseUrl: 'http://api.test',
    client: MockClient((r) async {
      if (r.method != 'POST') return _json(reporte);
      posts.add(r);
      return publicar();
    }),
  );
}

void _ecraAlto(WidgetTester tester) {
  tester.view.physicalSize = const Size(900, 2400);
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);
}

Future<void> _abrir(WidgetTester tester, _Api api, {bool admin = true}) async {
  _ecraAlto(tester);
  await tester.pumpWidget(MaterialApp(home: ReporteDetalheScreen(
    key: UniqueKey(),
    api: api.servico,
    credencial: 'cred',
    reporteId: 12,
    podeMudarEstado: admin,
  )));
  await tester.pumpAndSettle();
}

Future<void> _tocar(WidgetTester tester, String texto) async {
  await tester.tap(find.text(texto).last);
  await tester.pumpAndSettle();
}

Finder _campo(int i) => find.byType(TextFormField).at(i);

Future<void> _submeter(WidgetTester tester) async {
  await _tocar(tester, _acao);
  await tester.enterText(_campo(0), '  Buraco no chão ');
  await tester.enterText(_campo(1), ' Porta da garagem ');
  await tester.enterText(_campo(2), 'Cuidado ao passar.');
  await _tocar(tester, 'Publicar');
}

List<String> _anuncios(WidgetTester tester) => [
  for (final a in tester.takeAnnouncements()) a.message,
];

Future<void> _abrirQuadro(WidgetTester tester, Map<String, dynamic> aviso, {bool admin = false}) async {
  _ecraAlto(tester);
  final arquivado = aviso['arquivado_em'] != null;
  await tester.pumpWidget(MaterialApp(home: AvisosScreen(
    key: UniqueKey(),
    api: ApiService(
      baseUrl: 'http://api.test',
      client: MockClient((r) async =>
          _json([if ('$arquivado' == r.url.queryParameters['arquivados']) aviso])),
    ),
    credencial: 'cred',
    podeGerir: admin,
  )));
  await tester.pumpAndSettle();
  if (arquivado) await _tocar(tester, 'Histórico');
}

void main() {
  testWidgets('o administrador publica e o detalhe passa a indicar o aviso ativo', (tester) async {
    final semantics = tester.ensureSemantics();
    final api = _Api();
    await _abrir(tester, api);
    await _tocar(tester, _acao);

    expect(find.text('Aviso de risco'), findsOneWidget);
    expect(find.text('Ligado ao reporte #12'), findsOneWidget);
    expect(find.textContaining('não identifica quem reportou'), findsOneWidget);
    for (final (i, rotulo) in ['Assunto', 'Local', 'Texto'].indexed) {
      expect(tester.getSemantics(find.byType(EditableText).at(i)).label, contains(rotulo));
    }
    // Nada é copiado do reporte, que pode ter dados pessoais.
    for (final campo in tester.widgetList<EditableText>(find.byType(EditableText))) {
      expect(campo.controller.text, isEmpty);
    }

    await tester.enterText(_campo(0), '  Buraco no chão ');
    await tester.enterText(_campo(1), ' Porta da garagem ');
    await tester.enterText(_campo(2), 'Cuidado ao passar.');
    await _tocar(tester, 'Publicar');

    expect(api.posts.single.url.path, '/avisos');
    expect(jsonDecode(api.posts.single.body), {
      'titulo': 'Buraco no chão',
      'texto': 'Cuidado ao passar.',
      'reporte_id': 12,
      'local': 'Porta da garagem',
    });
    // O ecrã continua a ser o do reporte, e não o aviso devolvido pela API.
    expect(find.text('Buraco junto à porta da garagem'), findsOneWidget);
    expect(find.textContaining('Marta Silva'), findsOneWidget);
    expect(find.text(_ativo), findsOneWidget);
    expect(find.widgetWithText(RiscoBadge, 'Com aviso de risco'), findsOneWidget);
    expect(find.text(_acao), findsNothing);
    expect(
      tester.getSemantics(find.text('Aviso publicado. Todos os residentes o podem ver em Avisos.')),
      isSemantics(isLiveRegion: true),
    );
    semantics.dispose();
  });

  for (final (nome, reporte, admin, visivel) in [
    ('aberto', _reporte(estado: 'aberto'), true, true),
    ('em curso', _reporte(), true, true),
    ('resolvido', _reporte(estado: 'resolvido'), true, false),
    ('oculto', _reporte(oculto: true), true, false),
    ('com aviso ativo', _reporte(aviso: 7), true, false),
    ('visto por um residente', _reporte(), false, false),
  ]) {
    testWidgets('reporte $nome: a ação ${visivel ? 'aparece' : 'não aparece'}', (tester) async {
      await _abrir(tester, _Api(reporte: reporte), admin: admin);
      expect(find.text(_acao), visivel ? findsOneWidget : findsNothing);
      expect(find.byType(RiscoBadge), reporte['aviso_ativo_id'] == null ? findsNothing : findsOneWidget);
    });
  }

  testWidgets('oculto com aviso ativo: diz o que os residentes continuam a ver', (tester) async {
    await _abrir(tester, _Api(reporte: _reporte(oculto: true, aviso: 7)));
    expect(find.textContaining('sem o número do reporte'), findsOneWidget);
  });

  testWidgets('com um histórico longo, a etiqueta do aviso continua visível no topo', (tester) async {
    final reporte = _reporte(aviso: 7);
    final entrada = (reporte['historico'] as List).single as Map<String, dynamic>;
    reporte['historico'] = [
      entrada,
      for (var i = 0; i < 20; i++) {...entrada, 'estado_anterior': 'em_curso', 'nota': 'Nota $i'},
    ];
    await _abrir(tester, _Api(reporte: reporte));
    expect(find.text(_ativo).hitTestable(), findsNothing);
    expect(find.text('Com aviso de risco').hitTestable(), findsOneWidget);
  });

  // O que cada ação faz ao aviso, dito antes de confirmar.
  for (final (nome, reporte, acao, texto, esperado) in [
    ('resolver', _reporte(aviso: 7), 'Mudar estado', 'passa para o Histórico', true),
    ('resolver sem aviso', _reporte(), 'Mudar estado', 'passa para o Histórico', false),
    ('passar a Em curso', _reporte(estado: 'aberto', aviso: 7), 'Mudar estado', 'passa para o Histórico', false),
    ('ocultar', _reporte(aviso: 7), 'Ocultar reporte', 'arquive-o em Avisos', true),
    ('ocultar sem aviso', _reporte(), 'Ocultar reporte', 'arquive-o em Avisos', false),
    ('repor', _reporte(oculto: true, aviso: 7), 'Repor reporte', 'arquive-o em Avisos', false),
  ]) {
    testWidgets('$nome: ${esperado ? 'diz' : 'não diz'} o que acontece ao aviso', (tester) async {
      await _abrir(tester, _Api(reporte: reporte));
      await _tocar(tester, acao);
      expect(find.byType(TextFormField), findsOneWidget);
      expect(find.textContaining(texto), esperado ? findsOneWidget : findsNothing);
    });
  }

  testWidgets('campos vazios: nada é enviado e os três erros são anunciados', (tester) async {
    final semantics = tester.ensureSemantics();
    final api = _Api();
    await _abrir(tester, api);
    await _tocar(tester, _acao);
    _anuncios(tester);
    await _tocar(tester, 'Publicar');

    expect(api.posts, isEmpty);
    expect(find.text('Indique o local.'), findsOneWidget);
    // O Flutter anuncia primeiro o erro do primeiro campo, como na US-06.
    expect(_anuncios(tester).last, 'Indique o assunto. Indique o local. Escreva o texto do aviso.');
    semantics.dispose();
  });

  testWidgets('o local não passa de 200 caracteres', (tester) async {
    await _abrir(tester, _Api());
    await _tocar(tester, _acao);
    await tester.enterText(_campo(1), 'x' * 250);
    expect(tester.widget<EditableText>(find.byType(EditableText).at(1)).controller.text.length, 200);
  });

  for (final (status, codigo, texto) in [
    (409, 'aviso_ja_existe', 'Este reporte já tem um aviso ativo.'),
    (409, 'reporte_resolvido', 'O reporte já está resolvido.'),
    (409, 'reporte_oculto', 'O reporte está oculto aos residentes. Reponha-o antes de criar um aviso.'),
    (404, 'nao_encontrado', 'O reporte já não existe.'),
  ]) {
    testWidgets('$status $codigo: só deixa voltar ao reporte, que é atualizado', (tester) async {
      final semantics = tester.ensureSemantics();
      final api = _Api(publicar: () => _erro(status, codigo));
      await _abrir(tester, api);
      _anuncios(tester);
      await _submeter(tester);

      expect(find.text(texto), findsOneWidget);
      expect(find.byType(TextFormField), findsNothing);
      expect(_anuncios(tester), contains(texto));

      api.reporte = _reporte(aviso: 9);
      await _tocar(tester, 'Voltar ao reporte');
      expect(find.text(_ativo), findsOneWidget);
      expect(find.textContaining('Aviso publicado'), findsNothing);
      semantics.dispose();
    });
  }

  for (final (nome, publicar, texto) in <(String, http.Response Function(), String)>[
    ('503', () => _erro(503), 'serviço está indisponível'),
    ('422', () => _erro(422, 'dados_invalidos'), 'o local (até 200)'),
    ('401', () => _erro(401), 'sessão já não é válida'),
    ('sem ligação', () => throw http.ClientException('sem rede'), 'Verifique a ligação'),
    ('sem confirmação', () => throw TimeoutException('15 s'), 'não se repete'),
  ]) {
    testWidgets('$nome: o texto fica no formulário, também depois de sair', (tester) async {
      final api = _Api(publicar: publicar);
      await _abrir(tester, api);
      await _submeter(tester);
      expect(find.textContaining(texto), findsOneWidget);
      expect(find.text('Tentar novamente'), findsOneWidget);

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.textContaining('Aviso publicado'), findsNothing);
      await _tocar(tester, _acao);
      expect(find.text(' Porta da garagem '), findsOneWidget);

      api.publicar = () => _json(_aviso(), 201);
      await _tocar(tester, 'Publicar');
      expect(find.text(_ativo), findsOneWidget);
    });
  }

  testWidgets('quadro do residente: etiqueta, local e número, lidos de uma só vez', (tester) async {
    final semantics = tester.ensureSemantics();
    await _abrirQuadro(tester, _aviso());
    expect(find.byType(RiscoBadge), findsOneWidget);
    expect(
      find.bySemanticsLabel(
        'Risco\nBuraco no chão\nLocal: Porta da garagem\nPublicado a 02/12/2026\n'
        'Cuidado ao passar.\nReporte #12',
      ),
      findsOneWidget,
    );
    semantics.dispose();
  });

  testWidgets('reporte oculto: o aviso continua no quadro, sem o número', (tester) async {
    await _abrirQuadro(tester, _aviso(reporte: null));
    expect(find.byType(RiscoBadge), findsOneWidget);
    expect(find.textContaining('Reporte #'), findsNothing);
  });

  testWidgets('um aviso geral não tem etiqueta nem local', (tester) async {
    await _abrirQuadro(tester, {..._aviso(reporte: null), 'local': null});
    expect(find.text('Buraco no chão'), findsOneWidget);
    expect(find.byType(RiscoBadge), findsNothing);
    expect(find.textContaining('Local:'), findsNothing);
  });

  testWidgets('o histórico só diz Resolvido se o reporte foi resolvido', (tester) async {
    const quando = '2026-12-05T12:00:00Z';
    await _abrirQuadro(tester, _aviso(arquivado: quando, resolvido: true));
    expect(find.widgetWithText(EstadoBadge, 'Resolvido'), findsOneWidget);
    expect(find.byType(RiscoBadge), findsNothing);
    expect(find.text('Publicado a 02/12/2026, arquivado a 05/12/2026'), findsOneWidget);

    // Arquivado à mão ou fechado como duplicado.
    await _abrirQuadro(tester, _aviso(arquivado: quando));
    expect(find.byType(RiscoBadge), findsOneWidget);
    expect(find.byType(EstadoBadge), findsNothing);
  });

  for (final (nome, reporte, texto) in [
    (
      'de risco',
      12,
      '«Buraco no chão» sai do quadro e passa para o Histórico, onde todos o podem consultar, '
          'exceto se o reporte #12 estiver oculto. Não se pode desfazer.',
    ),
    (
      'geral',
      null,
      '«Buraco no chão» sai do quadro e passa para o Histórico, onde todos o podem consultar. '
          'Não se pode desfazer.',
    ),
  ]) {
    testWidgets('arquivar um aviso $nome: diz quem o continua a ver', (tester) async {
      await _abrirQuadro(tester, _aviso(reporte: reporte), admin: true);
      await tester.tap(find.widgetWithText(OutlinedButton, 'Arquivar'));
      await tester.pumpAndSettle();
      expect(find.text(texto), findsOneWidget);
    });
  }

  testWidgets('num ecrã estreito com o texto a 200%, o aviso cabe no cartão', (tester) async {
    tester.view.physicalSize = const Size(320, 1600);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(MaterialApp(home: AvisosScreen(
      api: ApiService(
        baseUrl: 'http://api.test',
        client: MockClient((_) async => _json([{..._aviso(), 'titulo': 'Buraco no chão ' * 7}])),
      ),
      credencial: 'cred',
    )));
    await tester.pumpAndSettle();
    expect(find.byType(RiscoBadge), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('fechar como duplicado diz o que acontece ao aviso', (tester) async {
    final original = {..._reporte(), 'id': 15};
    const texto =
        'O aviso de risco do #12 passa para o #15. Se o #15 já tiver um aviso, o do #12 é arquivado.';
    for (final (aviso, esperado) in [(7, findsOneWidget), (null, findsNothing)]) {
      _ecraAlto(tester);
      await tester.pumpWidget(MaterialApp(home: EscolherOriginalScreen(
        key: UniqueKey(),
        api: ApiService(
          baseUrl: 'http://api.test',
          client: MockClient((_) async => _json([original])),
        ),
        credencial: 'cred',
        reporte: _reporte(aviso: aviso),
      )));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('#15'));
      await tester.pumpAndSettle();
      await _tocar(tester, 'Continuar');
      expect(find.text(texto), esperado);
      Navigator.of(tester.element(find.text('Confirmar duplicado'))).pop();
      await tester.pumpAndSettle();
    }
  });
}
