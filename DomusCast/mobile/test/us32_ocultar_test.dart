// US-32: o administrador oculta e repõe um reporte com dados de terceiros.
import 'dart:convert';

import 'package:domuscast/local/queue_db.dart';
import 'package:domuscast/local/reportes_cache.dart';
import 'package:domuscast/screens/marcar_duplicado_screen.dart';
import 'package:domuscast/screens/reporte_detalhe_screen.dart';
import 'package:domuscast/screens/reportes_list_screen.dart';
import 'package:domuscast/services/api_service.dart';
import 'package:domuscast/widgets/estado_badge.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _motivo = 'Fotografia identifica um vizinho.';

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

Map<String, dynamic> _entrada(String acao, String estado, String? nota) => {
  'acao': acao,
  'estado_anterior': nota == null ? null : estado,
  'estado_novo': estado,
  'nota': nota,
  'autor_tipo': nota == null ? 'sistema' : 'administrador',
  'criado_em': '2026-12-0${nota == null ? 1 : 3}T10:00:00Z',
};

Map<String, dynamic> _reporte({
  int id = 15,
  String estado = 'aberto',
  bool oculto = false,
  List<Map<String, dynamic>> extra = const [],
  String? fotoUrl,
}) => {
  'id': id,
  'descricao': 'Fotografia com a matrícula',
  'estado': estado,
  'criado_em': '2026-12-01T10:00:00Z',
  'atualizado_em': '2026-12-01T10:00:00Z',
  'meu': false,
  'autor_nome': 'Marta Silva',
  'fracao': 'A',
  'foto_url': fotoUrl,
  'foto_alt': fotoUrl == null ? null : 'Carro na garagem',
  'oculto': oculto,
  'historico': [_entrada('estado', 'aberto', null), ...extra],
};

final _ocultado = _reporte(oculto: true, extra: [_entrada('ocultado', 'aberto', _motivo)]);

ApiService _api(Future<http.Response> Function(http.Request) responder) =>
    ApiService(baseUrl: 'http://api.test', client: MockClient(responder));

Future<void> _abrir(WidgetTester tester, ApiService api, {bool admin = true}) async {
  // Um ecrã alto como o de um telemóvel, para o histórico ser construído.
  tester.view.physicalSize = const Size(900, 2400);
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(home: ReporteDetalheScreen(
    key: UniqueKey(),
    api: api,
    credencial: admin ? 'admin' : 'residente',
    reporteId: 15,
    podeMudarEstado: admin,
  )));
  await tester.pumpAndSettle();
}

/// Abre o formulário, escreve o motivo e confirma.
Future<void> _submeter(WidgetTester tester, {bool ocultar = true}) async {
  await tester.tap(find.text(ocultar ? 'Ocultar reporte' : 'Repor reporte'));
  await tester.pumpAndSettle();
  await tester.enterText(find.byType(TextFormField), '  $_motivo ');
  await tester.tap(find.widgetWithText(FilledButton, ocultar ? 'Ocultar' : 'Repor'));
  await tester.pumpAndSettle();
}

void main() {
  sqfliteFfiInit();

  testWidgets('administrador oculta com motivo e vê a etiqueta e o histórico', (tester) async {
    final semantics = tester.ensureSemantics();
    final puts = <http.Request>[];
    await _abrir(tester, _api((request) async {
      if (request.method != 'PUT') return _json(_reporte());
      puts.add(request);
      return _json(_ocultado);
    }));
    expect(find.byType(OcultoBadge), findsNothing);
    expect(find.text('Mudar estado'), findsOneWidget);

    await tester.tap(find.text('Ocultar reporte'));
    await tester.pumpAndSettle();
    expect(find.textContaining('incluindo quem o fez'), findsOneWidget);
    expect(find.textContaining('só a administração o vê'), findsOneWidget);
    expect(
      tester.getSemantics(find.byType(EditableText)).label,
      contains('Motivo (obrigatório)'),
    );

    // Sem motivo, não sai nenhum pedido.
    await tester.tap(find.widgetWithText(FilledButton, 'Ocultar'));
    await tester.pumpAndSettle();
    expect(find.text('Escreva o motivo'), findsOneWidget);
    expect(puts, isEmpty);

    await tester.enterText(find.byType(TextFormField), '  $_motivo ');
    await tester.pumpAndSettle();
    expect(find.text('Escreva o motivo'), findsNothing);
    await tester.tap(find.widgetWithText(FilledButton, 'Ocultar'));
    await tester.pumpAndSettle();

    expect(puts.single.url.path, '/reportes/15/oculto');
    expect(puts.single.headers['Authorization'], 'Bearer admin');
    expect(jsonDecode(puts.single.body), {'oculto': true, 'motivo': _motivo});

    expect(find.widgetWithText(OcultoBadge, 'Oculto'), findsOneWidget);
    expect(find.widgetWithText(EstadoBadge, 'Aberto'), findsOneWidget);
    expect(
      tester.getSemantics(find.text(_motivo)).label,
      allOf(contains('Ocultado'), contains(_motivo)),
    );
    expect(
      tester.getSemantics(find.text('Reporte ocultado. Os residentes deixaram de o ver.')),
      isSemantics(isLiveRegion: true),
    );
    // Oculto, a única ação é repor (ecrã 3 do wireframe).
    expect(find.text('Repor reporte'), findsOneWidget);
    expect(find.text('Mudar estado'), findsNothing);
    expect(find.text('Marcar como duplicado'), findsNothing);
    semantics.dispose();
  });

  testWidgets('administrador repõe com motivo', (tester) async {
    Object? corpo;
    await _abrir(tester, _api((request) async {
      if (request.method != 'PUT') return _json(_ocultado);
      corpo = jsonDecode(request.body);
      return _json(_reporte(extra: [
        _entrada('ocultado', 'aberto', 'Primeiro motivo'),
        _entrada('reposto', 'aberto', _motivo),
      ]));
    }));

    await _submeter(tester, ocultar: false);

    expect(corpo, {'oculto': false, 'motivo': _motivo});
    expect(find.byType(OcultoBadge), findsNothing);
    expect(find.text('Reposto'), findsOneWidget);
    expect(find.text('Ocultado'), findsOneWidget);
    expect(find.text('Mudar estado'), findsOneWidget);
  });

  testWidgets('a confirmação fica no ecrã e é anunciada mesmo com uma foto grande', (tester) async {
    final semantics = tester.ensureSemantics();
    final png = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==');
    await _abrir(tester, _api((request) async {
      if (request.url.path.endsWith('/foto')) return http.Response.bytes(png, 200);
      return _json(_reporte(oculto: request.method != 'PUT', fotoUrl: '/reportes/15/foto'));
    }));
    // Um ecrã baixo: a foto ocupa-o todo e o fim da lista fica de fora.
    tester.view.physicalSize = const Size(900, 1200);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Repor reporte'), 200,
        scrollable: find.byType(Scrollable).first);
    await _submeter(tester, ocultar: false);

    final confirmacao = find.text('Reporte reposto. Os residentes voltam a vê-lo.');
    expect(confirmacao.hitTestable(), findsOneWidget);
    expect(tester.getSemantics(confirmacao), isSemantics(isLiveRegion: true));
    semantics.dispose();
  });

  testWidgets('um reporte resolvido também pode ser ocultado; o residente não vê a ação', (tester) async {
    await _abrir(tester, _api((_) async => _json(_reporte(estado: 'resolvido'))));
    expect(find.text('Ocultar reporte'), findsOneWidget);
    expect(find.text('Mudar estado'), findsNothing);

    await _abrir(tester, _api((_) async => _json(_reporte())), admin: false);
    expect(find.text('Ocultar reporte'), findsNothing);
  });

  testWidgets('o residente vê a ação no histórico sem o motivo', (tester) async {
    // A API não envia o motivo aos residentes.
    await _abrir(tester, _api((_) async => _json(_reporte(extra: [
      {..._entrada('ocultado', 'aberto', 'x'), 'nota': null},
      {..._entrada('reposto', 'aberto', 'x'), 'nota': null},
    ]))), admin: false);
    expect(find.text('Ocultado'), findsOneWidget);
    expect(find.text('Reposto'), findsOneWidget);
    expect(find.textContaining('estado inicial'), findsOneWidget);
  });

  for (final (nome, resposta, texto) in <(String, http.Response Function(), String)>[
    ('409', () => _json({'codigo': 'ja_oculto'}, 409), 'já foi ocultado noutro dispositivo'),
    ('401', () => _json({'codigo': 'x'}, 401), 'sessão já não é válida'),
    ('503', () => _json({'codigo': 'x'}, 503), 'serviço está indisponível'),
    ('sem ligação', () => throw http.ClientException('sem rede'), 'Sem ligação'),
    ('resposta que não é JSON', () => http.Response('<html>', 200), 'Sem ligação'),
  ]) {
    testWidgets('$nome: mostra a falha e não apresenta o reporte como oculto', (tester) async {
      final semantics = tester.ensureSemantics();
      var puts = 0;
      await _abrir(tester, _api((request) async {
        if (request.method != 'PUT') return _json(_reporte());
        puts++;
        return resposta();
      }));
      await _submeter(tester);

      final anuncio = tester.getSemantics(find.text('Não foi possível ocultar o reporte.'));
      expect(anuncio, isSemantics(isLiveRegion: true));
      expect(anuncio.label, contains(texto));

      await tester.tap(find.text('Voltar ao detalhe'));
      await tester.pumpAndSettle();
      expect(puts, 1);
      expect(find.byType(OcultoBadge), findsNothing);
      expect(find.textContaining('Reporte ocultado'), findsNothing);
      semantics.dispose();
    });
  }

  testWidgets('422 fica no formulário para corrigir', (tester) async {
    await _abrir(tester, _api((request) async =>
        request.method == 'PUT' ? _json({'codigo': 'dados_invalidos'}, 422) : _json(_reporte())));
    await _submeter(tester);
    expect(find.textContaining('entre 1 e 500 caracteres'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Ocultar'), findsOneWidget);
  });

  testWidgets('ocultado com o detalhe aberto: o texto e a foto saem do ecrã do residente', (tester) async {
    final semantics = tester.ensureSemantics();
    var oculto = false;
    final png = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==');
    await _abrir(tester, _api((request) async {
      if (oculto) return _json({'codigo': 'nao_encontrado'}, 404);
      if (request.url.path.endsWith('/foto')) return http.Response.bytes(png, 200);
      return _json(_reporte(fotoUrl: '/reportes/15/foto'));
    }), admin: false);
    expect(find.byType(Image), findsOneWidget);

    oculto = true;
    await tester.pump(const Duration(seconds: 30));
    await tester.pumpAndSettle();

    expect(find.text('Este reporte já não está disponível.'), findsOneWidget);
    expect(find.text('Fotografia com a matrícula'), findsNothing);
    expect(find.byType(Image), findsNothing);
    expect(
      tester.getSemantics(find.text('Este reporte já não está disponível.')),
      isSemantics(isLiveRegion: true),
    );
    semantics.dispose();
  });

  testWidgets('depois de ocultado, não reaparece sem ligação no detalhe nem na lista', (tester) async {
    final cache = MemoriaCacheReportes();
    var fase = 'visivel';
    await tester.pumpWidget(MaterialApp(home: ReportesListScreen(
      api: _api((request) async {
        if (fase == 'sem rede') throw http.ClientException('sem rede');
        if (request.url.path == '/reportes') return _json([_reporte(), {..._reporte(id: 16), 'descricao': 'Luz fundida'}]);
        return fase == 'oculto' ? _json({'detail': 'Reporte não encontrado.'}, 404) : _json(_reporte());
      }),
      credencial: 'residente',
      fila: MemoriaFilaLocal(),
      cache: cache,
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Fotografia com a matrícula'));
    await tester.pumpAndSettle();

    for (fase in ['oculto', 'sem rede']) {
      await tester.pump(const Duration(seconds: 31));
      await tester.pumpAndSettle();
      expect(find.text('Fotografia com a matrícula'), findsNothing, reason: fase);
    }

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Luz fundida'), findsOneWidget);
    expect(find.text('Fotografia com a matrícula'), findsNothing);
  });

  testWidgets('a lista do administrador mostra a etiqueta Oculto', (tester) async {
    await tester.pumpWidget(MaterialApp(home: ReportesListScreen(
      api: _api((_) async => _json([_ocultado, _reporte(id: 16)])),
      credencial: 'admin',
      podeReportar: false,
      podeMudarEstado: true,
      fila: MemoriaFilaLocal(),
      cache: MemoriaCacheReportes(),
    )));
    await tester.pumpAndSettle();
    expect(find.byType(Card), findsNWidgets(2));
    expect(find.byType(OcultoBadge), findsOneWidget);
  });

  testWidgets('um reporte oculto não pode ser escolhido como original', (tester) async {
    await tester.pumpWidget(MaterialApp(home: EscolherOriginalScreen(
      api: _api((_) async => _json([_ocultado, _reporte(id: 16)])),
      credencial: 'admin',
      reporte: _reporte(id: 17),
    )));
    await tester.pumpAndSettle();
    expect(find.textContaining('#16'), findsOneWidget);
    expect(find.textContaining('#15'), findsNothing);
  });

  group('Lista guardada no telemóvel', () {
    Future<void> verificar(CacheReportes cache) async {
      final agora = DateTime(2026, 12, 3);
      final a = _reporte(id: 15), b = _reporte(id: 16);
      await cache.guardar('marta', 'meus', null, [a, b], agora);
      await cache.guardar('marta', 'todos', 'aberto', [a, b], agora);
      await cache.guardar('rui', 'meus', null, [a], agora);

      // Uma lista filtrada não diz nada sobre as outras.
      await cache.guardar('marta', 'todos', 'resolvido', [], agora);
      expect((await cache.ler('marta', 'meus', null))!.reportes, hasLength(2));

      await cache.guardar('marta', 'todos', null, [b], agora);
      for (final (filtro, estado) in [('meus', null), ('todos', 'aberto'), ('todos', null)]) {
        final lista = (await cache.ler('marta', filtro, estado))!.reportes;
        expect(lista.map((r) => r['id']), [16], reason: '$filtro/$estado');
      }
      expect((await cache.ler('rui', 'meus', null))!.reportes, hasLength(1));

      // O detalhe recebeu um 404: sai de todas as listas dessa sessão.
      await cache.retirar('marta', 16);
      for (final (filtro, estado) in [('meus', null), ('todos', 'aberto'), ('todos', null)]) {
        expect((await cache.ler('marta', filtro, estado))!.reportes, isEmpty, reason: '$filtro/$estado');
      }
      expect((await cache.ler('rui', 'meus', null))!.reportes, hasLength(1));
    }

    test('em memória: o reporte ocultado sai de todos os filtros', () => verificar(MemoriaCacheReportes()));

    test('em SQLite: o reporte ocultado sai de todos os filtros', () async {
      final db = await databaseFactoryFfi.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(
          version: SqliteCacheReportes.versao,
          onCreate: SqliteCacheReportes.criar,
          singleInstance: false,
        ),
      );
      addTearDown(db.close);
      await verificar(SqliteCacheReportes.comBase(db));
    });
  });
}
