// US-24: rever, editar e aprovar a ata (administrador).
//
// A ata nasce na US-10 (envio do áudio e Worker, ver `us10_atas_test.dart`): o
// servidor falso abaixo começa com uma ata no estado em que o Worker a deixaria.
import 'dart:convert';

import 'package:domuscast/screens/ata_screen.dart';
import 'package:domuscast/services/api_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _transcricao = 'Ana: proponho reparar a entrada. Rui: concordo.';
const _rascunho = 'Decisão: reparar a entrada. Prazo: por confirmar.';
const _editado = 'Decisão: reparar a entrada até 31 de dezembro.';

http.Response _json(Object body, int status) => http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

Map<String, dynamic> _reuniao(int id, DateTime quando) => {
      'id': id,
      'data_hora': quando.toUtc().toIso8601String(),
      'local': 'Sala do condomínio',
      'estado_sync': 'sincronizada',
      'criado_em': DateTime.utc(2026, 11, 1).toIso8601String(),
    };

final _reuniaoPassada = _reuniao(7, DateTime(2026, 11, 20, 19));

Map<String, dynamic> _ata({
  String estado = 'pendente_revisao',
  String? transcricao = _transcricao,
  String? rascunho = _rascunho,
  String? textoAprovado,
  bool audioGuardado = false,
}) =>
    {
      'id': 1,
      'reuniao_id': 7,
      'estado': estado,
      'origem': 'ia',
      'audio_guardado': textoAprovado == null || audioGuardado,
      'transcricao': transcricao,
      'rascunho': rascunho,
      'texto_aprovado': textoAprovado,
      'aprovada_em': textoAprovado == null ? null : '2026-11-22T10:00:00Z',
      'aprovada_por': textoAprovado == null ? null : 3,
    };

http.Response _conflito(String codigo) =>
    _json({'codigo': codigo, 'mensagem': '', 'request_id': 'r'}, 409);

/// Servidor falso com o comportamento da API da US-24 para uma ata, incluindo a
/// comparação com o texto revisto (`ata_alterada`, dois administradores).
/// [falhar] devolve uma resposta (ou lança um erro) em vez do comportamento normal.
class _Servidor {
  Map<String, dynamic>? ata;
  final pedidos = <http.Request>[];
  Future<http.Response> Function(http.Request)? falhar;

  _Servidor([this.ata]);

  List<String> get rotas => [for (final p in pedidos) '${p.method} ${p.url.path}'];

  late final api = ApiService(client: MockClient((req) async {
    pedidos.add(req);
    expect(req.headers['authorization'], 'Bearer cred-admin');
    final falha = falhar;
    if (falha != null) return falha(req);
    final ata = this.ata;
    return switch ((req.method, req.url.path)) {
      ('GET', '/reunioes/7/ata') => ata == null
          ? _json({'codigo': 'nao_encontrado', 'mensagem': '', 'request_id': 'r'}, 404)
          : _json(ata, 200),
      ('PUT', '/reunioes/7/ata') => () {
          final corpo = jsonDecode(req.body) as Map;
          if (corpo['rascunho_anterior'] != (ata!['rascunho'] ?? '')) {
            return _conflito('ata_alterada');
          }
          ata['rascunho'] = corpo['rascunho'].toString().trim();
          return _json(ata, 200);
        }(),
      ('POST', '/reunioes/7/ata/aprovar') => () {
          if ((jsonDecode(req.body) as Map)['rascunho'] != ata!['rascunho']) {
            return _conflito('ata_alterada');
          }
          this.ata = _ata(
            estado: 'aprovada',
            transcricao: null,
            rascunho: null,
            textoAprovado: ata['rascunho'] as String,
          );
          return _json(this.ata!, 200);
        }(),
      _ => _json({'codigo': 'nao_encontrado'}, 404),
    };
  }));
}

/// Abre o ecrã da ata por cima de outro, como na app, para o "voltar" funcionar.
Future<void> _abrirAta(WidgetTester tester, _Servidor servidor) async {
  final nav = GlobalKey<NavigatorState>();
  await tester.pumpWidget(MaterialApp(navigatorKey: nav, home: const Scaffold()));
  nav.currentState!.push(MaterialPageRoute<void>(
    builder: (_) => AtaScreen(api: servidor.api, credencial: 'cred-admin', reuniao: _reuniaoPassada),
  ));
  await tester.pumpAndSettle();
}

Future<void> _tocar(WidgetTester tester, String texto) async {
  await tester.tap(find.text(texto));
  await tester.pumpAndSettle();
}

String _textoNoEditor(WidgetTester tester) =>
    tester.widget<TextField>(find.byType(TextField)).controller!.text;

Future<void> _editarPara(WidgetTester tester, String texto) async {
  await _tocar(tester, 'Editar rascunho');
  await tester.enterText(find.byType(TextField), texto);
  await tester.pump();
}

void main() {
  group('ApiService', () {
    test('getAta, guardarRascunhoAta e aprovarAta usam as rotas e o corpo da API', () async {
      final pedidos = <http.Request>[];
      final api = ApiService(client: MockClient((req) async {
        pedidos.add(req);
        return _json(_ata(), 200);
      }));

      await api.getAta(7, 'c');
      await api.guardarRascunhoAta(7, 'c', _editado, anterior: _rascunho);
      await api.aprovarAta(7, 'c', revisto: _editado);

      expect([for (final p in pedidos) '${p.method} ${p.url.path}'], [
        'GET /reunioes/7/ata',
        'PUT /reunioes/7/ata',
        'POST /reunioes/7/ata/aprovar',
      ]);
      expect(pedidos[1].headers['content-type'], startsWith('application/json'));
      expect(jsonDecode(pedidos[1].body), {'rascunho': _editado, 'rascunho_anterior': _rascunho});
      // A aprovação publica o rascunho guardado; o corpo só diz qual foi revisto.
      expect(pedidos[2].headers['content-type'], startsWith('application/json'));
      expect(jsonDecode(pedidos[2].body), {'rascunho': _editado});
    });

    test('erro da API traz o código para a app escolher a mensagem', () async {
      final api = ApiService(client: MockClient(
          (_) async => _json({'codigo': 'ata_ja_aprovada', 'mensagem': 'm', 'request_id': 'r'}, 409)));

      expect(
        () => api.aprovarAta(7, 'c', revisto: _rascunho),
        throwsA(isA<ApiException>()
            .having((e) => e.statusCode, 'statusCode', 409)
            .having((e) => e.codigo, 'codigo', 'ata_ja_aprovada')),
      );
    });
  });

  group('Rever (critério 1)', () {
    testWidgets('mostra o rascunho como gerado por IA e pendente de revisão', (tester) async {
      await _abrirAta(tester, _Servidor(_ata()));

      expect(find.text('Rever ata'), findsOneWidget);
      expect(find.textContaining('Rascunho gerado por IA. Pendente de revisão humana.'),
          findsOneWidget);
      expect(find.text(_rascunho), findsOneWidget);
      expect(find.textContaining('20/11/2026 às 19:00'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Editar rascunho'), findsOneWidget);
    });

    testWidgets('a transcrição aparece com o rascunho, para o conferir', (tester) async {
      await _abrirAta(tester, _Servidor(_ata()));

      expect(find.text('Transcrição'), findsOneWidget);
      expect(find.text(_transcricao), findsOneWidget);
    });

    testWidgets('a transcrição também se consulta enquanto se edita', (tester) async {
      await _abrirAta(tester, _Servidor(_ata()));
      await _tocar(tester, 'Editar rascunho');

      await _tocar(tester, 'Transcrição');

      expect(find.text(_transcricao), findsOneWidget);
    });
  });

  group('Editar', () {
    testWidgets('o editor começa com o rascunho guardado', (tester) async {
      await _abrirAta(tester, _Servidor(_ata()));

      await _tocar(tester, 'Editar rascunho');

      expect(find.text('Editar ata'), findsOneWidget);
      expect(_textoNoEditor(tester), _rascunho);
      expect(find.text('A alteração fica como rascunho até aprovar.'), findsOneWidget);
    });

    testWidgets('guardar envia o texto e não publica', (tester) async {
      final servidor = _Servidor(_ata());
      await _abrirAta(tester, servidor);
      await _editarPara(tester, _editado);

      await _tocar(tester, 'Guardar rascunho');

      expect(servidor.rotas, ['GET /reunioes/7/ata', 'PUT /reunioes/7/ata']);
      expect(jsonDecode(servidor.pedidos.last.body),
          {'rascunho': _editado, 'rascunho_anterior': _rascunho});
      expect(find.text('Rascunho guardado. Ainda não foi publicado.'), findsOneWidget);
      expect(find.text('Editar ata'), findsOneWidget); // continua no editor
    });

    testWidgets('texto vazio não chama a API', (tester) async {
      final servidor = _Servidor(_ata());
      await _abrirAta(tester, servidor);
      await _editarPara(tester, '   ');

      await _tocar(tester, 'Guardar rascunho');
      await _tocar(tester, 'Aprovar ata');

      expect(find.text('Escreva o texto da ata antes de guardar.'), findsOneWidget);
      expect(servidor.rotas, ['GET /reunioes/7/ata']);
    });

    testWidgets('o contador mostra os caracteres como a API os conta', (tester) async {
      await _abrirAta(tester, _Servidor(_ata()));
      await _editarPara(tester, '  Ata  ');

      expect(find.text('3/$kMaxTextoAta'), findsOneWidget);
    });

    test('tamanhoTextoAta conta code points sem as pontas, como a API', () {
      expect(tamanhoTextoAta('  abc \n'), 3);
      expect(tamanhoTextoAta('e\u0301'), 2); // "é" decomposto: um grafema, dois code points
      expect(tamanhoTextoAta('👍🏽'), 2); // emoji com tom de pele
      expect(tamanhoTextoAta('á' * kMaxTextoAta), kMaxTextoAta);
    });

    testWidgets('rascunho da IA acima do limite não é cortado e não se pode guardar nem aprovar',
        (tester) async {
      final longo = 'a' * (kMaxTextoAta + 1);
      final servidor = _Servidor(_ata(rascunho: longo));
      await _abrirAta(tester, servidor);
      await _tocar(tester, 'Editar rascunho');
      // Uma tecla no fim não corta o texto (o Flutter cortaria com o maxLength).
      await tester.enterText(find.byType(TextField), '${longo}b');
      await tester.pump();

      expect(_textoNoEditor(tester), '${longo}b');
      expect(find.textContaining('O texto excede o limite de $kMaxTextoAta caracteres.'),
          findsOneWidget);
      expect(tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Guardar rascunho')).onPressed,
          isNull);
      expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Aprovar ata')).onPressed,
          isNull);

      // Encurtado até ao limite, volta a poder guardar.
      await tester.enterText(find.byType(TextField), 'a' * kMaxTextoAta);
      await tester.pump();
      expect(find.textContaining('O texto excede'), findsNothing);
      await _tocar(tester, 'Guardar rascunho');
      expect(servidor.rotas.last, 'PUT /reunioes/7/ata');
    });

    testWidgets('acentos decompostos contam como a API: acima do limite dá erro', (tester) async {
      await _abrirAta(tester, _Servidor(_ata()));
      // Metade do limite em grafemas, mas acima do limite em code points.
      await _editarPara(tester, 'e\u0301' * (kMaxTextoAta ~/ 2 + 1));

      expect(find.textContaining('O texto excede o limite'), findsOneWidget);
      expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Aprovar ata')).onPressed,
          isNull);
    });

    testWidgets('voltar sem alterações regressa à revisão', (tester) async {
      await _abrirAta(tester, _Servidor(_ata()));
      await _tocar(tester, 'Editar rascunho');

      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(find.text('Rever ata'), findsOneWidget);
      expect(find.text('Descartar alterações?'), findsNothing);
    });

    testWidgets('voltar com alterações pergunta antes de as descartar', (tester) async {
      await _abrirAta(tester, _Servidor(_ata()));
      await _editarPara(tester, _editado);

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Descartar alterações?'), findsOneWidget);

      await _tocar(tester, 'Continuar a editar');
      expect(_textoNoEditor(tester), _editado);

      await tester.pageBack();
      await tester.pumpAndSettle();
      await _tocar(tester, 'Descartar');
      expect(find.text('Rever ata'), findsOneWidget);
      expect(find.text(_rascunho), findsOneWidget);
    });
  });

  group('Aprovar (critério 2)', () {
    testWidgets('pede confirmação e "Voltar a rever" não publica nada', (tester) async {
      final servidor = _Servidor(_ata());
      await _abrirAta(tester, servidor);
      await _editarPara(tester, _editado);

      await _tocar(tester, 'Aprovar ata');
      expect(find.text('Publicar ata?'), findsOneWidget);
      expect(
        find.text('A ata ficará visível aos residentes. Confirme que reviu as decisões e os dados.'),
        findsOneWidget,
      );

      await _tocar(tester, 'Voltar a rever');

      expect(servidor.rotas, ['GET /reunioes/7/ata']);
      expect(_textoNoEditor(tester), _editado);
    });

    testWidgets('aprovar guarda primeiro as alterações e depois publica', (tester) async {
      final servidor = _Servidor(_ata());
      await _abrirAta(tester, servidor);
      await _editarPara(tester, _editado);

      await _tocar(tester, 'Aprovar ata');
      await _tocar(tester, 'Aprovar e publicar');

      expect(servidor.rotas, [
        'GET /reunioes/7/ata',
        'PUT /reunioes/7/ata',
        'POST /reunioes/7/ata/aprovar',
      ]);
      expect(find.text('Ata aprovada'), findsOneWidget);
      expect(find.text('Ata aprovada e publicada aos residentes.'), findsWidgets);
      expect(find.text(_editado), findsOneWidget);
      // Fica só o texto aprovado: sem transcrição nem botão de edição.
      expect(find.text('Transcrição'), findsNothing);
      expect(find.text('Editar rascunho'), findsNothing);
      expect(find.textContaining('Aprovada pelo administrador'), findsOneWidget);
    });

    testWidgets('sem alterações por guardar, aprovar só publica', (tester) async {
      final servidor = _Servidor(_ata());
      await _abrirAta(tester, servidor);
      await _tocar(tester, 'Editar rascunho');

      await _tocar(tester, 'Aprovar ata');
      await _tocar(tester, 'Aprovar e publicar');

      expect(servidor.rotas, ['GET /reunioes/7/ata', 'POST /reunioes/7/ata/aprovar']);
      expect(jsonDecode(servidor.pedidos.last.body), {'rascunho': _rascunho});
      expect(find.text(_rascunho), findsOneWidget);
    });

    testWidgets('rascunho da IA com quebras de linha no fim: envia-o tal como o recebeu',
        (tester) async {
      final servidor = _Servidor(_ata(rascunho: '$_rascunho\n\n'));
      await _abrirAta(tester, servidor);
      await _tocar(tester, 'Editar rascunho');

      await _tocar(tester, 'Aprovar ata');
      await _tocar(tester, 'Aprovar e publicar');

      // Só o fim mudaria com o trim: não é uma alteração, por isso não há PUT.
      expect(servidor.rotas, ['GET /reunioes/7/ata', 'POST /reunioes/7/ata/aprovar']);
      expect(jsonDecode(servidor.pedidos.last.body), {'rascunho': '$_rascunho\n\n'});
      expect(find.text('Ata aprovada'), findsOneWidget);
    });

    testWidgets('ata já aprovada por outro administrador mostra a publicada', (tester) async {
      final servidor = _Servidor(_ata());
      await _abrirAta(tester, servidor);
      await _editarPara(tester, _editado);
      // Entretanto, outro administrador aprovou a ata com o texto original.
      servidor.ata = _ata(estado: 'aprovada', transcricao: null, rascunho: null, textoAprovado: _rascunho);
      servidor.falhar = (req) async => req.method == 'GET'
          ? _json(servidor.ata!, 200)
          : _json({'codigo': 'ata_ja_aprovada', 'mensagem': '', 'request_id': 'r'}, 409);

      await _tocar(tester, 'Aprovar ata');
      await _tocar(tester, 'Aprovar e publicar');

      expect(
        find.text('Esta ata já tinha sido aprovada. As alterações não foram publicadas.'),
        findsOneWidget,
      );
      expect(find.text('Ata aprovada'), findsOneWidget);
      expect(find.text(_rascunho), findsOneWidget);
    });

    testWidgets('aprovada por outro administrador com a app em segundo plano: sai do editor e avisa',
        (tester) async {
      final servidor = _Servidor(_ata());
      await _abrirAta(tester, servidor);
      await _editarPara(tester, _editado);
      // Com a app em segundo plano, outro administrador aprova o texto original.
      for (final estado in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
        tester.binding.handleAppLifecycleStateChanged(estado);
      }
      servidor.ata = _ata(estado: 'aprovada', transcricao: null, rascunho: null, textoAprovado: _rascunho);

      // Fora do relógio falso: o pedido que o regresso à app faz termina de verdade.
      await tester.runAsync(() async {
        for (final estado in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
          tester.binding.handleAppLifecycleStateChanged(estado);
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();

      expect(
        find.text('Esta ata já tinha sido aprovada. As alterações não foram publicadas.'),
        findsOneWidget,
      );
      expect(find.text('Ata aprovada'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      expect(servidor.rotas.where((r) => r != 'GET /reunioes/7/ata'), isEmpty);
    });

    testWidgets('aprovação que chegou ao servidor sem resposta: a nova tentativa diz que publicou',
        (tester) async {
      final servidor = _Servidor(_ata());
      await _abrirAta(tester, servidor);
      await _tocar(tester, 'Editar rascunho');
      // O POST aprova, mas a resposta perde-se (ex.: timeout de 15 s).
      servidor.falhar = (req) async {
        servidor.ata = _ata(
            estado: 'aprovada', transcricao: null, rascunho: null, textoAprovado: _rascunho);
        throw http.ClientException('timeout');
      };
      await _tocar(tester, 'Aprovar ata');
      await _tocar(tester, 'Aprovar e publicar');
      expect(find.textContaining('Não foi possível guardar.'), findsOneWidget);
      servidor.falhar = (req) async => req.method == 'GET'
          ? _json(servidor.ata!, 200)
          : _conflito('ata_ja_aprovada');

      await _tocar(tester, 'Aprovar ata');
      await _tocar(tester, 'Aprovar e publicar');

      expect(find.text('Ata aprovada e publicada aos residentes.'), findsWidgets);
      expect(find.textContaining('As alterações não foram publicadas'), findsNothing);
      expect(find.text('Ata aprovada'), findsOneWidget);
    });
  });

  group('Dois administradores (ata_alterada)', () {
    testWidgets('aprovar sem alterações um texto que outro mudou: não publica e mostra o atual',
        (tester) async {
      final servidor = _Servidor(_ata());
      await _abrirAta(tester, servidor);
      await _tocar(tester, 'Editar rascunho');
      // Entretanto, outro administrador guardou outro texto.
      servidor.ata!['rascunho'] = _editado;

      await _tocar(tester, 'Aprovar ata');
      await _tocar(tester, 'Aprovar e publicar');

      expect(servidor.ata!['estado'], 'pendente_revisao');
      expect(find.text('Editar ata'), findsOneWidget);
      expect(_textoNoEditor(tester), _editado);
      expect(find.textContaining('Outro administrador alterou o rascunho.'), findsOneWidget);
      expect(find.textContaining('publicada'), findsNothing);

      // Depois de rever o texto atual, aprovar publica-o.
      await _tocar(tester, 'Aprovar ata');
      await _tocar(tester, 'Aprovar e publicar');
      expect(servidor.ata!['estado'], 'aprovada');
      expect(servidor.ata!['texto_aprovado'], _editado);
    });

    testWidgets('guardar sobre o texto de outro: o meu fica no editor e o dele não é apagado',
        (tester) async {
      final servidor = _Servidor(_ata());
      await _abrirAta(tester, servidor);
      await _editarPara(tester, 'Texto da Ana');
      servidor.ata!['rascunho'] = _editado; // a Rita guardou primeiro

      await _tocar(tester, 'Guardar rascunho');

      expect(servidor.ata!['rascunho'], _editado);
      expect(_textoNoEditor(tester), 'Texto da Ana');
      expect(find.textContaining('Outro administrador guardou entretanto outro texto.'),
          findsOneWidget);
      expect(find.text('Rascunho guardado. Ainda não foi publicado.'), findsNothing);

      // Avisado, guardar de novo substitui o texto (já com o dela como anterior).
      await _tocar(tester, 'Guardar rascunho');
      expect(servidor.ata!['rascunho'], 'Texto da Ana');
      expect(find.text('Rascunho guardado. Ainda não foi publicado.'), findsOneWidget);
    });

    testWidgets('guardar que chegou ao servidor sem resposta: a nova tentativa não dá erro',
        (tester) async {
      final servidor = _Servidor(_ata());
      await _abrirAta(tester, servidor);
      await _editarPara(tester, _editado);
      // O PUT grava, mas a resposta perde-se.
      servidor.falhar = (req) async {
        servidor.ata!['rascunho'] = _editado;
        throw http.ClientException('timeout');
      };
      await _tocar(tester, 'Guardar rascunho');
      servidor.falhar = null;

      await _tocar(tester, 'Guardar rascunho');

      expect(find.text('O rascunho já estava guardado com este texto.'), findsOneWidget);
      expect(_textoNoEditor(tester), _editado);
      await _tocar(tester, 'Aprovar ata');
      await _tocar(tester, 'Aprovar e publicar');
      expect(servidor.ata!['texto_aprovado'], _editado);
    });
  });

  group('Erros ao guardar ou aprovar', () {
    testWidgets('sem ligação: o texto fica no editor e "Guardar" volta a tentar', (tester) async {
      final servidor = _Servidor(_ata());
      await _abrirAta(tester, servidor);
      await _editarPara(tester, _editado);
      servidor.falhar = (_) async => throw http.ClientException('sem rede');

      await _tocar(tester, 'Guardar rascunho');

      expect(
        find.text('Não foi possível guardar. O texto continua no editor. '
            'Verifique a ligação e tente novamente.'),
        findsOneWidget,
      );
      expect(_textoNoEditor(tester), _editado);
      expect(find.textContaining('guardado'), findsNothing); // nunca diz que guardou

      servidor.falhar = null;
      await _tocar(tester, 'Guardar rascunho');
      expect(find.text('Rascunho guardado. Ainda não foi publicado.'), findsOneWidget);
      expect(servidor.ata!['rascunho'], _editado);
    });

    testWidgets('falha ao publicar depois de guardar: não diz que publicou', (tester) async {
      final servidor = _Servidor(_ata());
      await _abrirAta(tester, servidor);
      await _editarPara(tester, _editado);
      servidor.falhar = (req) async =>
          req.method == 'POST' ? _json({'codigo': 'servico_indisponivel'}, 503) : _json(
              servidor.ata!..['rascunho'] = _editado, 200);

      await _tocar(tester, 'Aprovar ata');
      await _tocar(tester, 'Aprovar e publicar');

      expect(
        find.text('O serviço está indisponível. O texto continua no editor. '
            'Tente novamente daqui a pouco.'),
        findsOneWidget,
      );
      expect(find.text('Editar ata'), findsOneWidget);
      expect(_textoNoEditor(tester), _editado);
      expect(find.textContaining('publicada'), findsNothing);

      // O rascunho já ficou guardado: tentar de novo só publica.
      servidor.falhar = null;
      await _tocar(tester, 'Aprovar ata');
      await _tocar(tester, 'Aprovar e publicar');
      expect(servidor.rotas.last, 'POST /reunioes/7/ata/aprovar');
      expect(servidor.rotas.where((r) => r.startsWith('PUT')), hasLength(1));
      expect(find.text('Ata aprovada'), findsOneWidget);
    });

    for (final (status, codigo, mensagem) in [
      (422, 'dados_invalidos', 'O texto da ata tem de ter entre 1 e 20000 caracteres.'),
      (409, 'ata_em_processamento', 'A transcrição ainda está em curso. Tente mais tarde.'),
      (409, 'ata_sem_rascunho', 'Esta ata já não pode ser editada.'),
      (401, 'nao_autenticado', 'A sessão expirou. Entre novamente na app.'),
      (403, 'sem_permissao', 'Só o administrador pode rever e aprovar a ata.'),
      (404, 'nao_encontrado', 'Esta ata já não existe.'),
    ]) {
      testWidgets('$status $codigo mostra a mensagem própria e mantém o texto', (tester) async {
        final servidor = _Servidor(_ata());
        await _abrirAta(tester, servidor);
        await _editarPara(tester, _editado);
        servidor.falhar = (_) async => _json({'codigo': codigo, 'mensagem': '', 'request_id': 'r'}, status);

        await _tocar(tester, 'Guardar rascunho');

        expect(find.text(mensagem), findsOneWidget);
        expect(_textoNoEditor(tester), _editado);
      });
    }

    testWidgets('a mensagem de erro desaparece quando se volta a escrever', (tester) async {
      final servidor = _Servidor(_ata());
      await _abrirAta(tester, servidor);
      await _editarPara(tester, '');
      await _tocar(tester, 'Guardar rascunho');
      expect(find.text('Escreva o texto da ata antes de guardar.'), findsOneWidget);

      await tester.enterText(find.byType(TextField), _editado);
      await tester.pump();

      expect(find.text('Escreva o texto da ata antes de guardar.'), findsNothing);
    });
  });

  group('Outros estados da ata', () {
    testWidgets('sem ata: mostra o envio do áudio (US-10) e não permite editar', (tester) async {
      await _abrirAta(tester, _Servidor());

      expect(find.text('Enviar áudio'), findsOneWidget);
      expect(find.text('Editar rascunho'), findsNothing);
    });

    testWidgets('a transcrever: informa e não permite editar', (tester) async {
      final servidor = _Servidor(_ata(estado: 'a_transcrever', transcricao: null, rascunho: null));
      await tester.pumpWidget(MaterialApp(
          home: AtaScreen(api: servidor.api, credencial: 'cred-admin', reuniao: _reuniaoPassada)));
      // Sem pumpAndSettle: o indicador de "A transcrever" nunca para.
      await tester.pump();
      await tester.pump();

      expect(find.textContaining('A transcrever.'), findsOneWidget);
      expect(find.text('Editar rascunho'), findsNothing);
      // Fecha o ecrã para cancelar a consulta agendada (US-10).
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('transcrição falhada: informa e não permite editar', (tester) async {
      await _abrirAta(
          tester, _Servidor(_ata(estado: 'falhou_transcricao', transcricao: null, rascunho: null)));

      expect(find.textContaining('O áudio continua guardado.'), findsOneWidget);
      expect(find.text('Editar rascunho'), findsNothing);
    });

    testWidgets('rascunho da IA acima do limite: diz porquê e permite tentar de novo',
        (tester) async {
      await _abrirAta(
          tester,
          _Servidor(_ata(estado: 'falhou_transcricao', rascunho: null)
            ..['erro_transcricao'] = 'rascunho_demasiado_longo'));

      expect(
          find.textContaining('O rascunho gerado pela IA excede o limite de $kMaxTextoAta caracteres.'),
          findsOneWidget);
      expect(find.text('Tentar transcrição novamente'), findsOneWidget);
      expect(find.text('Editar rascunho'), findsNothing);
    });

    testWidgets('já aprovada: só o texto aprovado, sem edição', (tester) async {
      await _abrirAta(tester, _Servidor(_ata(
          estado: 'aprovada', transcricao: null, rascunho: null, textoAprovado: _editado)));

      expect(find.text('Ata aprovada'), findsOneWidget);
      expect(find.text(_editado), findsOneWidget);
      // A hora mostrada depende do fuso do telemóvel; o dia é o mesmo em Portugal.
      expect(find.textContaining('Aprovada pelo administrador em 22/11/2026'), findsOneWidget);
      expect(find.textContaining('O áudio, a transcrição e o rascunho foram eliminados.'),
          findsOneWidget);
      expect(find.text('Editar rascunho'), findsNothing);
      expect(find.text('Enviar áudio'), findsNothing);
    });

    testWidgets('já aprovada, com o áudio ainda por apagar pelo Worker: diz que sai em breve',
        (tester) async {
      await _abrirAta(tester, _Servidor(_ata(
          estado: 'aprovada',
          transcricao: null,
          rascunho: null,
          textoAprovado: _editado,
          audioGuardado: true)));

      expect(find.textContaining('o áudio é eliminado em breve'), findsOneWidget);
    });

    testWidgets('erro ao carregar: "Atualizar estado" volta a pedir', (tester) async {
      final servidor = _Servidor(_ata());
      servidor.falhar = (_) async => _json({'codigo': 'servico_indisponivel'}, 503);
      await _abrirAta(tester, servidor);
      expect(find.text('Serviço temporariamente indisponível. Tente novamente.'), findsOneWidget);

      servidor.falhar = null;
      await _tocar(tester, 'Atualizar estado');

      expect(find.textContaining('Pendente de revisão humana'), findsOneWidget);
      expect(find.text('Editar rascunho'), findsOneWidget);
    });

    testWidgets('sem ligação ao carregar: mensagem própria', (tester) async {
      final servidor = _Servidor(_ata());
      servidor.falhar = (_) async => throw http.ClientException('sem rede');
      await _abrirAta(tester, servidor);

      expect(find.text('Sem ligação. Verifique a rede e tente novamente.'), findsOneWidget);
    });
  });

  group('Acessibilidade (TalkBack)', () {
    Future<void> verificar(WidgetTester tester) async {
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(textContrastGuideline));
    }

    testWidgets('revisão, editor e ata aprovada cumprem as regras de acessibilidade',
        (tester) async {
      final handle = tester.ensureSemantics();
      await _abrirAta(tester, _Servidor(_ata()));
      await verificar(tester);

      await _editarPara(tester, _editado);
      await verificar(tester);

      await _tocar(tester, 'Aprovar ata');
      await _tocar(tester, 'Aprovar e publicar');
      await verificar(tester);
      handle.dispose();
    });

    testWidgets('o estado da ata e os erros são anunciados (live region)', (tester) async {
      final handle = tester.ensureSemantics();
      final servidor = _Servidor(_ata());
      await _abrirAta(tester, servidor);

      expect(
        tester.getSemantics(find.textContaining('Pendente de revisão humana')),
        isSemantics(isLiveRegion: true),
      );

      await _editarPara(tester, _editado);
      servidor.falhar = (_) async => throw http.ClientException('sem rede');
      await _tocar(tester, 'Guardar rascunho');
      expect(
        tester.getSemantics(find.textContaining('Não foi possível guardar')),
        isSemantics(isLiveRegion: true),
      );
      handle.dispose();
    });

    testWidgets('o campo de texto tem rótulo para o leitor de ecrã', (tester) async {
      final handle = tester.ensureSemantics();
      await _abrirAta(tester, _Servidor(_ata()));
      await _tocar(tester, 'Editar rascunho');

      expect(find.bySemanticsLabel(RegExp('Texto da ata')), findsOneWidget);
      handle.dispose();
    });
  });
}
