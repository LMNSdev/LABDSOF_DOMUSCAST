// US-27: o residente vê as reuniões e recebe um lembrete local 24 horas antes.
import 'dart:async';
import 'dart:convert';

import 'package:domuscast/local/lembretes.dart';
import 'package:domuscast/local/queue_db.dart';
import 'package:domuscast/local/reunioes_cache.dart';
import 'package:domuscast/screens/home_screen.dart';
import 'package:domuscast/screens/reunioes_screen.dart';
import 'package:domuscast/services/api_service.dart';
import 'package:domuscast/services/sessao_residente.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

http.Response _json(Object body, int status) => http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

/// Reunião às [hora] (hora local) do dia indicado.
Map<String, dynamic> _reuniao(int id, DateTime quando, {String local = 'Sala do condomínio'}) => {
      'id': id,
      'data_hora': quando.toUtc().toIso8601String(),
      'local': local,
      'estado_sync': 'alternativo',
      'criado_em': '2026-11-24T10:00:00Z',
      'atualizado_em': '2026-11-24T10:00:00Z',
    };

final _dia5 = DateTime(2030, 12, 5, 19);
final _dia18 = DateTime(2030, 12, 18, 18, 30);

const _avisoGuardadas = 'Não foi possível atualizar. A mostrar dados guardados no dispositivo.';
const _avisoDesligados = 'Lembretes desligados. Para receber um aviso 24 horas antes de cada '
    'assembleia, ative as notificações do DomusCast nas definições do telemóvel.';

ApiService _api(Future<http.Response> Function(http.Request) tratar) =>
    ApiService(client: MockClient(tratar));

ApiService _apiCom(List<Map<String, dynamic>> reunioes, {List<http.Request>? pedidos}) =>
    _api((r) async {
      pedidos?.add(r);
      return _json(reunioes, 200);
    });

Widget _residente(
  ApiService api, {
  Lembretes? lembretes,
  CacheReunioes? cache,
  VoidCallback? onAcessoRemovido,
}) =>
    MaterialApp(
      home: ReunioesScreen(
        api: api,
        credencialResidente: 'cred-residente',
        cache: cache ?? MemoriaCacheReunioes(),
        lembretes: lembretes ?? MemoriaLembretes(autorizado: true),
        onAcessoRemovido: onAcessoRemovido,
      ),
    );

void main() {
  group('Lembretes a partir da lista', () {
    final agora = DateTime(2030, 12, 1, 10);

    test('um lembrete por reunião, 24 horas antes, com o id da reunião', () {
      final lembretes = lembretesDasReunioes([_reuniao(3, _dia5), _reuniao(4, _dia18)], agora: agora);

      expect(lembretes.map((l) => l.id), [3, 4]);
      expect(lembretes.first.quando, _dia5.toUtc().subtract(const Duration(hours: 24)));
      expect(lembretes.first.quando.isUtc, isTrue);
    });

    test('só data, hora e local no texto', () {
      final lembrete = lembretesDasReunioes([_reuniao(3, _dia5)], agora: agora).single;

      expect(lembrete.titulo, 'Assembleia de condóminos amanhã');
      expect(lembrete.corpo, 'Às 19:00, Sala do condomínio.');
    });

    test('sem lembrete para uma reunião a menos de 24 horas', () {
      final daquiA10Horas = agora.add(const Duration(hours: 10));
      expect(lembretesDasReunioes([_reuniao(3, daquiA10Horas)], agora: agora), isEmpty);
    });

    test('uma reunião sem id ou com data inválida não impede as outras', () {
      final lembretes = lembretesDasReunioes([
        {..._reuniao(1, _dia5), 'data_hora': 'amanhã'},
        {..._reuniao(2, _dia5), 'id': null},
        _reuniao(3, _dia18),
      ], agora: agora);

      expect(lembretes.map((l) => l.id), [3]);
    });
  });

  group('Lista do residente', () {
    testWidgets('1. mostra data, hora e local, sem o estado da publicação', (tester) async {
      final pedidos = <http.Request>[];
      await tester.pumpWidget(_residente(_apiCom([_reuniao(3, _dia5)], pedidos: pedidos)));
      await tester.pumpAndSettle();

      expect(pedidos.single.url.path, '/reunioes');
      expect(pedidos.single.url.queryParameters, isEmpty);
      expect(pedidos.single.headers['authorization'], 'Bearer cred-residente');
      expect(find.text('Assembleia de condóminos'), findsOneWidget);
      expect(find.text('05/12/2030 às 19:00\nSala do condomínio'), findsOneWidget);
      expect(find.text('Serviço externo indisponível. Disponível no feed iCal.'), findsNothing);
      expect(find.text('Agendar reunião'), findsNothing);
      expect(find.text('Subscrever no calendário'), findsOneWidget);
    });

    testWidgets('cada cartão diz quando chega o lembrete', (tester) async {
      await tester.pumpWidget(_residente(_apiCom([_reuniao(3, _dia5), _reuniao(4, _dia18)])));
      await tester.pumpAndSettle();

      expect(find.text('Lembrete a 04/12 às 19:00'), findsOneWidget);
      expect(find.text('Lembrete a 17/12 às 18:30'), findsOneWidget);
    });

    testWidgets('agenda os lembretes da lista e cancela os de reuniões que saíram', (tester) async {
      final lembretes = MemoriaLembretes(autorizado: true);
      await lembretes.sincronizar(lembretesDasReunioes([_reuniao(99, _dia18)], agora: DateTime(2030)));

      await tester.pumpWidget(_residente(_apiCom([_reuniao(3, _dia5)]), lembretes: lembretes));
      await tester.pumpAndSettle();

      expect(lembretes.agendados.keys, [3]);
    });

    testWidgets('sem reuniões mostra o estado vazio', (tester) async {
      await tester.pumpWidget(_residente(_apiCom([])));
      await tester.pumpAndSettle();

      expect(find.text('Ainda não há reuniões agendadas.'), findsOneWidget);
    });

    testWidgets('a lista recebida fica guardada no telemóvel', (tester) async {
      final cache = MemoriaCacheReunioes();
      await tester.pumpWidget(_residente(_apiCom([_reuniao(3, _dia5)]), cache: cache));
      await tester.pumpAndSettle();

      expect(cache.listas, {
        kListaResidente: [_reuniao(3, _dia5)],
      });
    });

    testWidgets('5. sem ligação mostra a lista guardada sem as reuniões de dias anteriores',
        (tester) async {
      final cache = MemoriaCacheReunioes({
        kListaResidente: [_reuniao(1, DateTime(2020, 1, 10, 19), local: 'Garagem'), _reuniao(3, _dia5)],
      });
      await tester.pumpWidget(
          _residente(_api((_) async => throw http.ClientException('sem rede')), cache: cache));
      await tester.pumpAndSettle();

      expect(find.text(_avisoGuardadas), findsOneWidget);
      expect(find.text('05/12/2030 às 19:00\nSala do condomínio'), findsOneWidget);
      expect(find.textContaining('Garagem'), findsNothing);
    });

    for (final status in [500, 503]) {
      testWidgets('erro $status também mostra a lista guardada', (tester) async {
        final cache = MemoriaCacheReunioes({
          kListaResidente: [_reuniao(3, _dia5)],
        });
        await tester.pumpWidget(_residente(
            _api((_) async => _json({'detail': 'erro'}, status)),
            cache: cache));
        await tester.pumpAndSettle();

        expect(find.text(_avisoGuardadas), findsOneWidget);
      });
    }

    testWidgets('6. sem ligação e sem lista guardada: erro e Tentar novamente', (tester) async {
      var pedidos = 0;
      await tester.pumpWidget(_residente(_api((_) async {
        pedidos++;
        if (pedidos == 1) throw http.ClientException('sem rede');
        return _json([_reuniao(3, _dia5)], 200);
      })));
      await tester.pumpAndSettle();
      expect(find.text('Não foi possível carregar as reuniões.'), findsOneWidget);

      await tester.tap(find.text('Tentar novamente'));
      await tester.pumpAndSettle();
      expect(find.text('05/12/2030 às 19:00\nSala do condomínio'), findsOneWidget);
    });

    testWidgets('uma resposta antiga que chega depois não substitui a lista mais recente',
        (tester) async {
      final respostas = <Completer<http.Response>>[];
      final lembretes = MemoriaLembretes(autorizado: true);
      await tester.pumpWidget(_residente(
        _api((_) {
          final c = Completer<http.Response>();
          respostas.add(c);
          return c.future;
        }),
        lembretes: lembretes,
      ));
      await tester.pump();

      // Ao voltar à app, a lista é pedida de novo antes de chegar a primeira.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(respostas, hasLength(2));

      respostas[1].complete(_json([_reuniao(4, _dia18, local: 'Garagem')], 200));
      await tester.pumpAndSettle();
      respostas[0].complete(_json([_reuniao(3, _dia5)], 200));
      await tester.pumpAndSettle();

      expect(find.text('18/12/2030 às 18:30\nGaragem'), findsOneWidget);
      expect(find.textContaining('05/12/2030'), findsNothing);
      expect(lembretes.agendados.keys, [4]);
    });

    testWidgets('puxar para baixo mantém a lista enquanto atualiza', (tester) async {
      final respostas = <Completer<http.Response>>[];
      await tester.pumpWidget(_residente(_api((_) {
        if (respostas.isEmpty) {
          respostas.add(Completer()..complete(_json([_reuniao(3, _dia5)], 200)));
        } else {
          respostas.add(Completer());
        }
        return respostas.last.future;
      })));
      await tester.pumpAndSettle();

      await tester.fling(find.text('Assembleia de condóminos'), const Offset(0, 300), 1000);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(respostas, hasLength(2));
      // A lista continua visível durante o gesto, sem o indicador do ecrã inteiro.
      expect(find.text('Assembleia de condóminos'), findsOneWidget);

      respostas[1].complete(_json([_reuniao(3, _dia5), _reuniao(4, _dia18)], 200));
      await tester.pumpAndSettle();
      expect(find.text('Assembleia de condóminos'), findsNWidgets(2));
    });

    testWidgets('JSON inesperado: mostra a lista guardada em vez de ficar a carregar',
        (tester) async {
      final cache = MemoriaCacheReunioes({
        kListaResidente: [_reuniao(3, _dia5)],
      });
      await tester.pumpWidget(_residente(
          _api((_) async => _json({'erro': 'proxy'}, 200)),
          cache: cache));
      await tester.pumpAndSettle();

      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text(_avisoGuardadas), findsOneWidget);
    });

    testWidgets('JSON inesperado e sem lista guardada: erro e Tentar novamente', (tester) async {
      await tester.pumpWidget(_residente(_api((_) async => _json({'erro': 'proxy'}, 200))));
      await tester.pumpAndSettle();

      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text('Não foi possível carregar as reuniões.'), findsOneWidget);
      expect(find.text('Tentar novamente'), findsOneWidget);
    });

    testWidgets('acesso removido (401) avisa o ecrã principal', (tester) async {
      var removido = false;
      await tester.pumpWidget(_residente(
        _api((_) async => _json({'detail': 'Credencial inválida.'}, 401)),
        onAcessoRemovido: () => removido = true,
      ));
      await tester.pumpAndSettle();

      expect(removido, isTrue);
    });

    testWidgets('acesso removido (401) no calendário também avisa o ecrã principal',
        (tester) async {
      var removido = 0;
      final pedidos = <String>[];
      await tester.pumpWidget(_residente(
        _api((r) async {
          pedidos.add(r.url.path);
          return r.url.path == '/calendario'
              ? _json({'detail': 'Credencial inválida.'}, 401)
              : _json([_reuniao(3, _dia5)], 200);
        }),
        onAcessoRemovido: () => removido++,
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Subscrever no calendário'));
      // Sem pumpAndSettle: quem trata o aviso (HomeScreen) troca de ecrã.
      await tester.pump();
      await tester.pump();

      expect(pedidos, contains('/calendario'));
      expect(removido, 1);
    });
  });

  group('Autorização das notificações', () {
    testWidgets('2. na primeira vez explica antes de pedir; Continuar pede e agenda', (tester) async {
      final lembretes = MemoriaLembretes(autorizado: false, concedeAoPedir: true);
      await tester.pumpWidget(_residente(_apiCom([_reuniao(3, _dia5)]), lembretes: lembretes));
      await tester.pumpAndSettle();

      expect(find.text('Lembretes das assembleias'), findsOneWidget);
      expect(lembretes.pedidos, 0);

      await tester.tap(find.text('Continuar'));
      await tester.pumpAndSettle();

      expect(lembretes.pedidos, 1);
      expect(lembretes.agendados.keys, [3]);
      expect(find.text(_avisoDesligados), findsNothing);
      expect(find.text('Lembrete a 04/12 às 19:00'), findsOneWidget);
    });

    testWidgets('3. Agora não: sem lembretes e com o aviso; a explicação não volta', (tester) async {
      final lembretes = MemoriaLembretes(autorizado: false);
      await tester.pumpWidget(_residente(_apiCom([_reuniao(3, _dia5)]), lembretes: lembretes));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Agora não'));
      await tester.pumpAndSettle();

      expect(lembretes.pedidos, 0);
      expect(lembretes.agendados, isEmpty);
      expect(find.text(_avisoDesligados), findsOneWidget);
      expect(find.text('Ativar lembretes'), findsOneWidget);
      expect(find.textContaining('Lembrete a'), findsNothing);

      await tester.pumpWidget(_residente(_apiCom([_reuniao(3, _dia5)]), lembretes: lembretes));
      await tester.pumpAndSettle();
      expect(find.text('Lembretes das assembleias'), findsNothing);
    });

    testWidgets('sem reuniões futuras não pede a autorização', (tester) async {
      final lembretes = MemoriaLembretes(autorizado: false);
      await tester.pumpWidget(_residente(_apiCom([]), lembretes: lembretes));
      await tester.pumpAndSettle();

      expect(find.text('Lembretes das assembleias'), findsNothing);
      expect(find.text(_avisoDesligados), findsNothing);
    });

    testWidgets('Ativar lembretes volta a pedir e, se concedida, agenda', (tester) async {
      final lembretes = MemoriaLembretes(autorizado: false, explicado: true, concedeAoPedir: true);
      await tester.pumpWidget(_residente(_apiCom([_reuniao(3, _dia5)]), lembretes: lembretes));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Ativar lembretes'));
      await tester.pumpAndSettle();

      expect(lembretes.pedidos, 1);
      expect(lembretes.agendados.keys, [3]);
      expect(find.text(_avisoDesligados), findsNothing);
    });

    testWidgets('Ativar lembretes com a lista guardada também agenda', (tester) async {
      final lembretes = MemoriaLembretes(autorizado: false, explicado: true, concedeAoPedir: true);
      final cache = MemoriaCacheReunioes({
        kListaResidente: [_reuniao(3, _dia5)],
      });
      await tester.pumpWidget(_residente(
        _api((_) async => throw http.ClientException('sem rede')),
        lembretes: lembretes,
        cache: cache,
      ));
      await tester.pumpAndSettle();
      expect(find.text(_avisoGuardadas), findsOneWidget);

      await tester.tap(find.text('Ativar lembretes'));
      await tester.pumpAndSettle();

      // O cartão só diz "Lembrete a ..." se o lembrete ficou mesmo agendado.
      expect(lembretes.agendados.keys, [3]);
      expect(find.text('Lembrete a 04/12 às 19:00'), findsOneWidget);
    });

    testWidgets('Ativar lembretes recusado: não abre as definições; o botão passa a Abrir definições',
        (tester) async {
      // O plugin devolve false tanto numa recusa como quando o Android já não pergunta.
      final lembretes = MemoriaLembretes(autorizado: false, explicado: true);
      await tester.pumpWidget(_residente(_apiCom([_reuniao(3, _dia5)]), lembretes: lembretes));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Ativar lembretes'));
      await tester.pumpAndSettle();

      expect(lembretes.pedidos, 1);
      expect(lembretes.definicoesAbertas, 0);
      expect(find.text(_avisoDesligados), findsOneWidget);
      expect(find.text('Ativar lembretes'), findsNothing);

      await tester.tap(find.text('Abrir definições'));
      await tester.pumpAndSettle();

      expect(lembretes.pedidos, 1);
      expect(lembretes.definicoesAbertas, 1);
    });

    testWidgets('Ativar lembretes recusado: o leitor de ecrã anuncia o botão Abrir definições',
        (tester) async {
      // Depois do pedido do Android, o TalkBack devolve o foco ao separador e não lê o botão.
      final lembretes = MemoriaLembretes(autorizado: false, explicado: true);
      await tester.pumpWidget(_residente(_apiCom([_reuniao(3, _dia5)]), lembretes: lembretes));
      await tester.pumpAndSettle();
      tester.takeAnnouncements();

      await tester.tap(find.text('Ativar lembretes'));
      await tester.pumpAndSettle();

      expect(tester.takeAnnouncements().map((a) => a.message),
          ['Lembretes desligados. Para os ativar, use Abrir definições.']);
    });

    testWidgets('sem notificações no telemóvel, a lista funciona sem avisos', (tester) async {
      await tester.pumpWidget(
          _residente(_apiCom([_reuniao(3, _dia5)]), lembretes: _LembretesIndisponiveis()));
      await tester.pumpAndSettle();

      expect(find.text('05/12/2030 às 19:00\nSala do condomínio'), findsOneWidget);
      expect(find.text('Lembretes das assembleias'), findsNothing);
      expect(find.text(_avisoDesligados), findsNothing);
    });

    testWidgets('os avisos são anunciados pelo leitor de ecrã', (tester) async {
      final handle = tester.ensureSemantics();
      final lembretes = MemoriaLembretes(autorizado: false, explicado: true);
      await tester.pumpWidget(_residente(_apiCom([_reuniao(3, _dia5)]), lembretes: lembretes));
      await tester.pumpAndSettle();

      expect(
        tester.getSemantics(find.text(_avisoDesligados)),
        isSemantics(isLiveRegion: true),
      );
      handle.dispose();
    });
  });

  group('Ecrã principal do residente', () {
    const sessao = SessaoResidente(
      credencial: 'cred-residente',
      nome: 'Marta Silva',
      fracao: 'A',
    );

    Widget home(ApiService api, Lembretes lembretes, CacheReunioes cache) => MaterialApp(
          home: HomeScreen(
            api: api,
            sessaoResidente: sessao,
            storeResidente: MemoriaSessaoResidenteStore(sessao),
            fila: MemoriaFilaReportes(),
            lembretes: lembretes,
            cacheReunioes: cache,
          ),
        );

    testWidgets('ao arrancar agenda os lembretes sem abrir o separador Reuniões', (tester) async {
      final lembretes = MemoriaLembretes(autorizado: true);
      final api = _api((r) async =>
          r.url.path == '/reunioes' ? _json([_reuniao(3, _dia5)], 200) : _json([], 200));
      await tester.pumpWidget(home(api, lembretes, MemoriaCacheReunioes()));
      await tester.pumpAndSettle();

      expect(lembretes.agendados.keys, [3]);
    });

    testWidgets('a explicação dos lembretes só aparece ao abrir o separador Reuniões',
        (tester) async {
      final lembretes = MemoriaLembretes(autorizado: false);
      await tester.pumpWidget(home(_apiCom([_reuniao(3, _dia5)]), lembretes, MemoriaCacheReunioes()));
      await tester.pumpAndSettle();
      expect(find.text('Lembretes das assembleias'), findsNothing);

      await tester.tap(find.descendant(
          of: find.byType(NavigationBar), matching: find.text('Reuniões')));
      await tester.pumpAndSettle();

      expect(find.text('Lembretes das assembleias'), findsOneWidget);
    });

    testWidgets('abrir o separador Reuniões atualiza a lista', (tester) async {
      var pedidosReunioes = 0;
      final api = _api((r) async {
        if (r.url.path != '/reunioes') return _json([], 200);
        pedidosReunioes++;
        // Uma reunião agendada depois do arranque aparece ao abrir o separador.
        return _json([_reuniao(3, _dia5), if (pedidosReunioes > 1) _reuniao(4, _dia18)], 200);
      });
      final lembretes = MemoriaLembretes(autorizado: true);
      await tester.pumpWidget(home(api, lembretes, MemoriaCacheReunioes()));
      await tester.pumpAndSettle();
      expect(pedidosReunioes, 1);

      Future<void> abrir(String separador) async {
        await tester.tap(find.descendant(
            of: find.byType(NavigationBar), matching: find.text(separador)));
        await tester.pumpAndSettle();
      }

      await abrir('Reuniões');
      expect(pedidosReunioes, 2);
      expect(find.text('Assembleia de condóminos'), findsNWidgets(2));
      expect(lembretes.agendados.keys, unorderedEquals([3, 4]));

      await abrir('Reportes');
      await abrir('Reuniões');
      expect(pedidosReunioes, 3);
    });

    testWidgets('uma lista que chega com a explicação aberta não a abre outra vez', (tester) async {
      final lembretes = MemoriaLembretes(autorizado: false, concedeAoPedir: true);
      final pendentes = <Completer<http.Response>>[];
      var pedidosReunioes = 0;
      final api = _api((r) {
        if (r.url.path != '/reunioes') return Future.value(_json([], 200));
        pedidosReunioes++;
        // O primeiro pedido responde logo; o seguinte (ao abrir o separador) fica à espera.
        if (pedidosReunioes == 1) return Future.value(_json([_reuniao(3, _dia5)], 200));
        final c = Completer<http.Response>();
        pendentes.add(c);
        return c.future;
      });
      await tester.pumpWidget(home(api, lembretes, MemoriaCacheReunioes()));
      await tester.pumpAndSettle();

      await tester.tap(find.descendant(
          of: find.byType(NavigationBar), matching: find.text('Reuniões')));
      await tester.pumpAndSettle();
      expect(find.text('Lembretes das assembleias'), findsOneWidget);

      pendentes.single.complete(_json([_reuniao(3, _dia5), _reuniao(4, _dia18)], 200));
      await tester.pumpAndSettle();
      expect(find.text('Lembretes das assembleias'), findsOneWidget);

      await tester.tap(find.text('Continuar'));
      await tester.pumpAndSettle();

      expect(find.text('Lembretes das assembleias'), findsNothing);
      expect(lembretes.pedidos, 1);
      // Agenda a lista mais recente, que chegou com a explicação aberta.
      expect(lembretes.agendados.keys, unorderedEquals([3, 4]));
    });

    testWidgets('acesso removido cancela os lembretes e apaga a lista guardada', (tester) async {
      final lembretes = MemoriaLembretes(autorizado: true);
      await lembretes.sincronizar(lembretesDasReunioes([_reuniao(3, _dia5)], agora: DateTime(2030)));
      final cache = MemoriaCacheReunioes({
        kListaResidente: [_reuniao(3, _dia5)],
      });
      final api = _api((_) async => _json({'detail': 'Credencial inválida.'}, 401));
      await tester.pumpWidget(home(api, lembretes, cache));
      await tester.pumpAndSettle();

      expect(find.text('O seu acesso foi removido'), findsOneWidget);
      expect(lembretes.agendados, isEmpty);
      expect(cache.listas, isEmpty);
    });

    testWidgets('4. tocar no lembrete abre o separador Reuniões', (tester) async {
      final api = _apiCom([_reuniao(3, _dia5)]);
      await tester.pumpWidget(home(api, MemoriaLembretes(autorizado: true), MemoriaCacheReunioes()));
      await tester.pumpAndSettle();
      expect(find.text('Assembleia de condóminos'), findsNothing);

      abrirReunioesPedido.value = true;
      await tester.pumpAndSettle();

      expect(find.text('Assembleia de condóminos'), findsOneWidget);
      expect(abrirReunioesPedido.value, isFalse);
    });
  });
}

/// Telemóvel sem o plugin de notificações (ex.: testes, outra plataforma).
class _LembretesIndisponiveis implements Lembretes {
  @override
  Future<bool> autorizados() => throw UnsupportedError('sem notificações');
  @override
  Future<bool> pedirAutorizacao() => throw UnsupportedError('sem notificações');
  @override
  Future<bool> jaExplicado() => throw UnsupportedError('sem notificações');
  @override
  Future<void> marcarExplicado() => throw UnsupportedError('sem notificações');
  @override
  Future<void> sincronizar(List<LembreteReuniao> lembretes) =>
      throw UnsupportedError('sem notificações');
  @override
  Future<void> cancelarTodos() => throw UnsupportedError('sem notificações');
  @override
  Future<void> abrirDefinicoes() => throw UnsupportedError('sem notificações');
}
