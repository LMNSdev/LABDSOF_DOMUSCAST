// US-18 (ecrã 3): a última lista de reportes fica guardada, por sessão e filtro.
import 'dart:async';
import 'dart:convert';

import 'package:domuscast/local/envio_fila.dart';
import 'package:domuscast/local/queue_db.dart';
import 'package:domuscast/local/reportes_cache.dart';
import 'package:domuscast/screens/home_screen.dart';
import 'package:domuscast/screens/reportes_list_screen.dart';
import 'package:domuscast/services/api_service.dart';
import 'package:domuscast/services/sessao_residente.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

http.Response _json(Object body, int status) => http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

Map<String, dynamic> _reporte(int id, String descricao) => {
      'id': id,
      'descricao': descricao,
      'estado': 'aberto',
      'criado_em': '2026-11-20T10:00:00Z',
      'atualizado_em': '2026-11-20T10:00:00Z',
      'meu': false,
      'mostrar_nome': false,
    };

final _marta = const SessaoEnvio(credencial: 'cred-marta', administrador: false).autor;
final _recebida = DateTime(2026, 11, 26, 18, 10);
const _aviso = 'Sem ligação. A mostrar a lista guardada de 26/11 às 18:10.';

Widget _lista(ApiService api, CacheReportes cache, {String credencial = 'cred-marta'}) => MaterialApp(
      home: ReportesListScreen(
        api: api,
        credencial: credencial,
        fila: MemoriaFilaLocal(),
        cache: cache,
      ),
    );

void main() {
  sqfliteFfiInit();

  group('Lista guardada', () {
    late MemoriaCacheReportes cache;
    setUp(() async {
      cache = MemoriaCacheReportes();
      await cache.guardar(_marta, 'todos', null, [_reporte(1, 'Portão da garagem não fecha')], _recebida);
    });

    for (final (nome, falha) in <(String, FutureOr<http.Response> Function())>[
      ('sem ligação', () => throw http.ClientException('sem rede')),
      ('503', () => _json({'codigo': 'x'}, 503)),
      ('timeout', () => throw TimeoutException('lento')),
      ('resposta que não é JSON', () => http.Response('<html>proxy</html>', 200)),
    ]) {
      testWidgets('$nome: mostra a lista guardada desta sessão com a data', (tester) async {
        await tester.pumpWidget(_lista(ApiService(client: MockClient((_) async => falha())), cache));
        await tester.pumpAndSettle();

        expect(find.text('Portão da garagem não fecha'), findsOneWidget);
        expect(find.text(_aviso), findsOneWidget);
      });
    }

    testWidgets('um 4xx não usa a lista guardada', (tester) async {
      await tester.pumpWidget(
          _lista(ApiService(client: MockClient((_) async => _json({'codigo': 'x'}, 403))), cache));
      await tester.pumpAndSettle();

      expect(find.text('Portão da garagem não fecha'), findsNothing);
      expect(find.text(_aviso), findsNothing);
    });

    testWidgets('a lista de outra sessão nunca aparece', (tester) async {
      await tester.pumpWidget(_lista(
        ApiService(client: MockClient((_) async => throw http.ClientException('sem rede'))),
        cache,
        credencial: 'cred-outra',
      ));
      await tester.pumpAndSettle();

      expect(find.text('Portão da garagem não fecha'), findsNothing);
      expect(find.text('Sem lista guardada para este filtro.'), findsOneWidget);
    });

    testWidgets('um filtro nunca carregado com ligação diz que não tem lista guardada', (tester) async {
      await tester.pumpWidget(_lista(
          ApiService(client: MockClient((_) async => throw http.ClientException('sem rede'))), cache));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Os meus'));
      await tester.pumpAndSettle();

      expect(find.text('Portão da garagem não fecha'), findsNothing);
      expect(find.text('Sem lista guardada para este filtro.'), findsOneWidget);
    });

    testWidgets('a lista recebida fica guardada e o aviso sai quando a ligação volta', (tester) async {
      var semRede = true;
      final api = ApiService(client: MockClient((_) async {
        if (semRede) throw http.ClientException('sem rede');
        return _json([_reporte(2, 'Infiltração na arrecadação')], 200);
      }));
      await tester.pumpWidget(_lista(api, cache));
      await tester.pumpAndSettle();
      expect(find.text(_aviso), findsOneWidget);

      semRede = false;
      await tester.pump(const Duration(seconds: 30));
      await tester.pumpAndSettle();

      expect(find.text(_aviso), findsNothing);
      expect(find.text('Infiltração na arrecadação'), findsOneWidget);
      final guardada = await cache.ler(_marta, 'todos', null);
      expect(guardada!.reportes.single['id'], 2);
    });

    testWidgets('o aviso é anunciado pelo leitor de ecrã', (tester) async {
      final semantica = tester.ensureSemantics();
      await tester.pumpWidget(_lista(
          ApiService(client: MockClient((_) async => throw http.ClientException('sem rede'))), cache));
      await tester.pumpAndSettle();

      final nodo = tester.getSemantics(find.text(_aviso));
      expect(nodo.getSemanticsData().flagsCollection.isLiveRegion, isTrue);
      semantica.dispose();
    });

    testWidgets('com a identidade removida (401), a lista guardada dessa sessão é apagada', (tester) async {
      await cache.guardar('residente:outra', 'todos', null, [_reporte(9, 'De outra sessão')], _recebida);
      const sessao = SessaoResidente(credencial: 'cred-marta', nome: 'Marta', fracao: 'A');
      final api = ApiService(client: MockClient((_) async =>
          _json({'codigo': 'nao_autenticado', 'mensagem': 'x', 'request_id': 'r'}, 401)));
      await tester.pumpWidget(MaterialApp(
        home: HomeScreen(
          api: api,
          sessaoResidente: sessao,
          storeResidente: MemoriaSessaoResidenteStore(sessao),
          fila: MemoriaFilaLocal(),
          cacheReportes: cache,
        ),
      ));
      await tester.pumpAndSettle();

      expect(find.text('O seu acesso foi removido'), findsOneWidget);
      expect(await cache.ler(_marta, 'todos', null), isNull);
      expect(await cache.ler('residente:outra', 'todos', null), isNotNull);
    });
  });

  test('o SQLite guarda uma lista por sessão e filtro e apaga as de uma sessão', () async {
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath,
        options: OpenDatabaseOptions(
          version: SqliteCacheReportes.versao,
          onCreate: SqliteCacheReportes.criar,
          singleInstance: false,
        ));
    final cache = SqliteCacheReportes.comBase(db);
    await cache.guardar('a', 'todos', null, [_reporte(1, 'Um')], _recebida);
    await cache.guardar('a', 'meus', 'aberto', [_reporte(2, 'Dois')], _recebida);
    await cache.guardar('a', 'todos', null, [_reporte(3, 'Três')], _recebida);
    await cache.guardar('b', 'todos', null, [_reporte(4, 'Quatro')], _recebida);

    final todos = await cache.ler('a', 'todos', null);
    expect(todos!.reportes.single['id'], 3);
    expect(todos.recebidaEm, _recebida);
    expect((await cache.ler('a', 'meus', 'aberto'))!.reportes.single['id'], 2);
    expect(await cache.ler('a', 'meus', null), isNull);

    await cache.apagarSessao('a');
    expect(await cache.ler('a', 'todos', null), isNull);
    expect(await cache.ler('b', 'todos', null), isNotNull);
    await db.close();
  });
}
