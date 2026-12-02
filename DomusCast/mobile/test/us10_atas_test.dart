import 'dart:convert';

import 'dart:async';

import 'package:domuscast/local/reunioes_cache.dart';
import 'package:domuscast/screens/ata_screen.dart';
import 'package:domuscast/screens/reunioes_screen.dart';
import 'package:domuscast/services/api_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

http.Response _json(Object body, int status) => http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

final _reuniao = <String, dynamic>{
  'id': 8,
  'data_hora': DateTime(2030, 1, 2, 19).toUtc().toIso8601String(),
  'local': 'Sala comum',
  'estado_sync': 'pendente',
};

Map<String, dynamic> _ata(String estado) => {
      'id': 4,
      'reuniao_id': 8,
      'estado': estado,
      'origem': 'ia',
      'audio_guardado': true,
      'transcricao': estado == 'pendente_revisao'
          ? 'Ponto um, decisão por confirmar.'
          : null,
      'rascunho': estado == 'pendente_revisao'
          ? 'Rascunho com decisão por confirmar.'
          : null,
      'texto_aprovado': null,
    };

final _reuniaoPassada = <String, dynamic>{
  ..._reuniao,
  'id': 9,
  'data_hora': DateTime(2020, 1, 2, 19).toUtc().toIso8601String(),
};

final _audio = AudioAta(
  nome: 'assembleia.wav',
  tamanho: 4,
  abrirStream: () => Stream.value([82, 73, 70, 70]),
);

Widget _ecra(ApiService api, {Future<AudioAta?> Function()? escolherAudio}) =>
    MaterialApp(
        home: AtaScreen(
      api: api,
      credencial: 'admin',
      reuniao: _reuniao,
      escolherAudio: escolherAudio ?? () async => _audio,
    ));

void main() {
  testWidgets(
      'avisa da OpenAI antes do envio, usa multipart e mostra processamento',
      (tester) async {
    var pedidos = 0;
    final api = ApiService(client: MockClient((req) async {
      expect(req.headers['authorization'], 'Bearer admin');
      if (req.method == 'GET') {
        return pedidos == 0
            ? _json({'codigo': 'nao_encontrada'}, 404)
            : _json(_ata('a_transcrever'), 200);
      }
      expect(req.url.path, '/reunioes/8/ata/audio');
      expect(req.headers['content-type'], contains('multipart/form-data'));
      expect(req.body, contains('name="audio"; filename="assembleia.wav"'));
      pedidos++;
      return _json(_ata('a_transcrever'), 202);
    }));
    await tester.pumpWidget(_ecra(api));
    await tester.pumpAndSettle();

    expect(find.textContaining('enviados à OpenAI'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Enviar áudio'), findsOneWidget);
    await tester.tap(find.text('Escolher áudio MP3, M4A ou WAV'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Enviar áudio'));
    await tester.tap(find.text('Enviar áudio'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(pedidos, 1);
    expect(find.textContaining('A transcrever.'), findsOneWidget);
    expect(find.text('Enviar áudio'), findsNothing);
  });

  testWidgets('mostra rascunho IA privado e transcrição pendentes de revisão',
      (tester) async {
    final api = ApiService(
        client: MockClient((_) async => _json(_ata('pendente_revisao'), 200)));
    await tester.pumpWidget(_ecra(api));
    await tester.pumpAndSettle();

    expect(find.textContaining('Pendente de revisão humana'), findsOneWidget);
    expect(find.text('Rascunho com decisão por confirmar.'), findsOneWidget);
    expect(find.text('Ponto um, decisão por confirmar.'), findsOneWidget);
    expect(find.text('Enviar áudio'), findsNothing);
  });

  testWidgets('falha preserva áudio e permite repetir sem escolher ficheiro',
      (tester) async {
    var envios = 0;
    var escolhas = 0;
    final api = ApiService(client: MockClient((req) async {
      if (req.method == 'GET') return _json(_ata('falhou_transcricao'), 200);
      expect(req.url.path, '/reunioes/8/ata/repetir');
      envios++;
      return _json(_ata('a_transcrever'), 202);
    }));
    await tester.pumpWidget(_ecra(api, escolherAudio: () async {
      escolhas++;
      return _audio;
    }));
    await tester.pumpAndSettle();

    expect(find.textContaining('O áudio continua guardado'), findsOneWidget);
    expect(find.textContaining('enviará o áudio'), findsOneWidget);
    expect(find.text('Escolher áudio MP3, M4A ou WAV'), findsNothing);
    await tester.ensureVisible(find.text('Tentar transcrição novamente'));
    await tester.tap(find.text('Tentar transcrição novamente'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(envios, 1);
    expect(escolhas, 0);
    expect(find.textContaining('A transcrever.'), findsOneWidget);
  });

  testWidgets('falha de duração mostra motivo específico', (tester) async {
    final ata = _ata('falhou_transcricao')
      ..['erro_transcricao'] = 'duracao_audio_invalida';
    final api = ApiService(client: MockClient((_) async => _json(ata, 200)));
    await tester.pumpWidget(_ecra(api));
    await tester.pumpAndSettle();
    expect(find.textContaining('excede o limite de 3 horas'), findsOneWidget);
    expect(find.text('Substituir áudio'), findsOneWidget);
    expect(find.text('Tentar transcrição novamente'), findsNothing);
  });

  testWidgets('áudio em falta pede reenvio sem afirmar que está guardado',
      (tester) async {
    final ata = _ata('falhou_transcricao')
      ..['erro_transcricao'] = 'audio_em_falta';
    final api = ApiService(client: MockClient((_) async => _json(ata, 200)));
    await tester.pumpWidget(_ecra(api));
    await tester.pumpAndSettle();

    expect(find.textContaining('não está disponível'), findsOneWidget);
    expect(
        find.textContaining('Selecione novamente a gravação'), findsOneWidget);
    expect(find.textContaining('O áudio continua guardado'), findsNothing);
    expect(find.text('Substituir áudio'), findsOneWidget);
  });

  testWidgets('reuniões passadas ficam acessíveis ao administrador',
      (tester) async {
    final urls = <Uri>[];
    final api = ApiService(client: MockClient((req) async {
      urls.add(req.url);
      if (req.url.path.endsWith('/ata')) {
        return _json({'codigo': 'nao_encontrada'}, 404);
      }
      return _json([_reuniaoPassada], 200);
    }));
    await tester.pumpWidget(
        MaterialApp(home: ReunioesScreen(api: api, credencial: 'admin')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Mostrar reuniões passadas'));
    await tester.pumpAndSettle();
    expect(urls.last.queryParameters['incluir_passadas'], 'true');
    await tester.tap(find.text('Assembleia de condóminos'));
    await tester.pumpAndSettle();
    expect(find.byType(AtaScreen), findsOneWidget);
  });

  testWidgets('erro de formato é explicado sem fingir que o áudio foi enviado',
      (tester) async {
    final api = ApiService(client: MockClient((req) async {
      if (req.method == 'GET') return _json({'codigo': 'nao_encontrada'}, 404);
      return _json({'codigo': 'formato_audio_nao_suportado'}, 415);
    }));
    await tester.pumpWidget(_ecra(api));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Escolher áudio MP3, M4A ou WAV'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Enviar áudio'));
    await tester.tap(find.text('Enviar áudio'));
    await tester.pumpAndSettle();
    expect(
        find.text('Formato não aceite. Use MP3, M4A ou WAV.'), findsOneWidget);
    expect(find.text('Enviar áudio'), findsOneWidget);
  });

  testWidgets('seleção e envio têm ações acessíveis; estado é anunciado',
      (tester) async {
    final handle = tester.ensureSemantics();
    final api = ApiService(
        client: MockClient((_) async => _json(_ata('a_transcrever'), 200)));
    await tester.pumpWidget(_ecra(api));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    final no = tester.getSemantics(find.textContaining('A transcrever.'));
    expect(no.getSemanticsData().flagsCollection.isLiveRegion, isTrue);

    final apiSemAta =
        ApiService(client: MockClient((_) async => _json({}, 404)));
    await tester.pumpWidget(_ecra(apiSemAta));
    await tester.pumpAndSettle();
    final escolher = tester.getSemantics(
        find.bySemanticsLabel(RegExp('Escolher áudio MP3, M4A ou WAV')).first);
    expect(escolher.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    handle.dispose();
  });

  testWidgets('reunião futura não abre a ata (a gravação só existe depois)',
      (tester) async {
    final api = ApiService(client: MockClient((req) async => _json([_reuniao], 200)));
    await tester.pumpWidget(
        MaterialApp(home: ReunioesScreen(api: api, credencial: 'admin')));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Assembleia de condóminos'));
    await tester.pumpAndSettle();

    expect(find.byType(AtaScreen), findsNothing);
  });

  testWidgets('409 reuniao_futura explica que a reunião ainda não aconteceu',
      (tester) async {
    final api = ApiService(client: MockClient((req) async {
      if (req.method == 'GET') return _json({'codigo': 'nao_encontrado'}, 404);
      return _json({'codigo': 'reuniao_futura', 'mensagem': 'A reunião ainda não aconteceu.'}, 409);
    }));
    await tester.pumpWidget(_ecra(api));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Escolher áudio MP3, M4A ou WAV'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Enviar áudio'));
    await tester.tap(find.text('Enviar áudio'));
    await tester.pumpAndSettle();

    expect(
        find.text('A reunião ainda não aconteceu. Envie a gravação depois da assembleia.'),
        findsOneWidget);
  });

  testWidgets('chave da IA inválida mostra o motivo sem sugerir repetir já', (tester) async {
    final api = ApiService(client: MockClient((req) async =>
        _json({..._ata('falhou_transcricao'), 'erro_transcricao': 'chave_ia_invalida'}, 200)));
    await tester.pumpWidget(_ecra(api));
    await tester.pumpAndSettle();
    expect(find.textContaining('A transcrição por IA não está configurada.'), findsOneWidget);
  });

  testWidgets('em segundo plano, um pedido que termina não agenda outra consulta',
      (tester) async {
    var pedidos = 0;
    final resposta = Completer<http.Response>();
    final api = ApiService(client: MockClient((req) async {
      pedidos++;
      if (pedidos == 1) return _json(_ata('a_transcrever'), 200);
      return resposta.future;
    }));
    await tester.pumpWidget(_ecra(api));
    // Sem pumpAndSettle: o indicador de "A transcrever" nunca para.
    await tester.pump();
    await tester.pump();
    expect(pedidos, 1);

    // A consulta das 15 s começa e, a meio, a app vai para segundo plano.
    await tester.pump(const Duration(seconds: 15));
    expect(pedidos, 2);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    resposta.complete(_json(_ata('a_transcrever'), 200));
    await tester.pump();

    await tester.pump(const Duration(seconds: 60));
    expect(pedidos, 2);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(pedidos, 3);
    // Fecha o ecrã para cancelar a consulta agendada depois de voltar.
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('consulta da ata sem resposta mostra o erro ao fim do timeout', (tester) async {
    final api = ApiService(client: MockClient((_) => Completer<http.Response>().future));
    await tester.pumpWidget(_ecra(api));
    await tester.pump(ApiService.timeoutAta + const Duration(seconds: 1));
    expect(find.text('Sem ligação. Verifique a rede e tente novamente.'), findsOneWidget);
  });

  testWidgets('com as reuniões passadas, a lista não vai para a cache', (tester) async {
    final cache = MemoriaCacheReunioes();
    final api = ApiService(client: MockClient((req) async => _json(
        req.url.queryParameters['incluir_passadas'] == 'true'
            ? [_reuniaoPassada, _reuniao]
            : [_reuniao],
        200)));
    await tester.pumpWidget(MaterialApp(
        home: ReunioesScreen(api: api, credencial: 'admin', condominioId: 7, cache: cache)));
    await tester.pumpAndSettle();
    expect(cache.listas[7]!.map((r) => r['id']), [8]);

    await tester.tap(find.text('Mostrar reuniões passadas'));
    await tester.pumpAndSettle();

    expect(find.text('Assembleia de condóminos'), findsNWidgets(2));
    expect(cache.listas[7]!.map((r) => r['id']), [8]);
  });

  testWidgets('a resposta de um pedido anterior mais lento é ignorada', (tester) async {
    final lenta = Completer<http.Response>();
    final api = ApiService(client: MockClient((req) async {
      final passadas = req.url.queryParameters['incluir_passadas'] == 'true';
      if (passadas) return lenta.future;
      return _json([_reuniao], 200);
    }));
    final cache = MemoriaCacheReunioes();
    await tester.pumpWidget(MaterialApp(
        home: ReunioesScreen(api: api, credencial: 'admin', condominioId: 7, cache: cache)));
    await tester.pumpAndSettle();

    // Liga (pedido lento com as passadas) e desliga logo (pedido rápido sem elas).
    await tester.tap(find.text('Mostrar reuniões passadas'));
    await tester.pump();
    await tester.tap(find.text('Mostrar reuniões passadas'));
    await tester.pumpAndSettle();
    lenta.complete(_json([_reuniaoPassada, _reuniao], 200));
    await tester.pumpAndSettle();

    expect(find.text('Assembleia de condóminos'), findsOneWidget);
    expect(cache.listas[7]!.map((r) => r['id']), [8]);
  });
}
