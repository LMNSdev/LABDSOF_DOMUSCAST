// US-31: modo degradado visível ao administrador (docs/sprintB/design/us-31.html):
// calendário externo em baixo, IA a falhar e ata manual sem esperar por ela.
import 'dart:convert';

import 'package:domuscast/local/reunioes_cache.dart';
import 'package:domuscast/screens/ata_screen.dart';
import 'package:domuscast/screens/reunioes_screen.dart';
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

Map<String, dynamic> _reuniao(String estado, {int dias = 30, int id = 7}) => {
      'id': id,
      'data_hora': DateTime.now().add(Duration(days: dias)).toUtc().toIso8601String(),
      'local': 'Garagem',
      'estado_sync': estado,
      'criado_em': '2026-11-24T10:00:00Z',
      'atualizado_em': '2026-11-24T10:00:00Z',
    };

Map<String, dynamic> _ata({
  String estado = 'a_transcrever',
  String origem = 'ia',
  String? erro = 'falha_transcricao',
  int? tentativas = 1,
  DateTime? proxima,
  String? rascunho,
}) =>
    {
      'id': 1,
      'reuniao_id': 7,
      'estado': estado,
      'origem': origem,
      'audio_guardado': true,
      'erro_transcricao': erro,
      'tentativas': tentativas,
      'proxima_tentativa_em': proxima?.toUtc().toIso8601String(),
      'transcricao': null,
      'rascunho': rascunho,
      'texto_aprovado': null,
      'aprovada_em': null,
      'aprovada_por': null,
    };

final _rascunhoIa = {
  ..._ata(estado: 'pendente_revisao', erro: null, tentativas: null, rascunho: 'Texto da IA'),
  'transcricao': 'O que se disse',
};

/// API falsa com uma ata; guardar compara o rascunho anterior, como a real.
class _Servidor {
  Map<String, dynamic> ata;
  final guardados = <Map<String, dynamic>>[];

  _Servidor(this.ata);

  late final api = ApiService(client: MockClient((req) async {
    if (req.method == 'GET') return _json(ata);
    final corpo = jsonDecode(req.body) as Map<String, dynamic>;
    guardados.add(corpo);
    if (corpo['rascunho_anterior'] != (ata['rascunho'] ?? '')) {
      return _json({'codigo': 'ata_alterada', 'mensagem': '', 'request_id': 'r'}, 409);
    }
    return _json(ata = _ata(
        estado: 'pendente_revisao',
        origem: 'manual',
        erro: null,
        tentativas: null,
        rascunho: corpo['rascunho'] as String));
  }));
}

Future<void> _abrirAta(WidgetTester tester, _Servidor servidor) async {
  await tester.pumpWidget(MaterialApp(
    home: AtaScreen(
        api: servidor.api,
        credencial: 'cred-admin',
        reuniao: _reuniao('sincronizada', dias: -1)),
  ));
  await tester.pumpAndSettle();
}

Future<void> _abrirEditor(WidgetTester tester, String texto) async {
  await tester.tap(find.text('Escrever ata manual'));
  await tester.pumpAndSettle();
  if (texto.isNotEmpty) await tester.enterText(find.byType(TextField), texto);
}

String _noEditor(WidgetTester tester) =>
    tester.widget<TextField>(find.byType(TextField)).controller!.text;

void main() {
  Future<void> abrirLista(WidgetTester tester, Future<http.Response> Function() resposta,
      {CacheReunioes? cache, ValueNotifier<bool>? ativo}) async {
    await tester.pumpWidget(MaterialApp(
      home: ReunioesScreen(
        api: ApiService(client: MockClient((_) => resposta())),
        credencial: 'cred-admin',
        condominioId: 1,
        cache: cache ?? MemoriaCacheReunioes(),
        ativo: ativo,
      ),
    ));
    await tester.pumpAndSettle();
  }

  group('calendário', () {
    testWidgets('1 e 2. aviso no topo, que desaparece sozinho quando recupera', (tester) async {
      final handle = tester.ensureSemantics();
      var estado = 'alternativo';
      await abrirLista(tester, () async => _json([_reuniao(estado)]));

      final aviso = find.text(kAvisoCalendarioIndisponivel);
      expect(aviso, findsOneWidget);
      expect(tester.getTopLeft(aviso).dy,
          lessThan(tester.getTopLeft(find.text('Assembleia de condóminos')).dy));
      // O TalkBack anuncia o aviso quando ele aparece.
      expect(tester.getSemantics(aviso),
          matchesSemantics(label: kAvisoCalendarioIndisponivel, isLiveRegion: true));
      await expectLater(tester, meetsGuideline(textContrastGuideline));

      estado = 'sincronizada';
      await tester.pump(intervaloAtualizacao);
      await tester.pumpAndSettle();

      expect(aviso, findsNothing);
      expect(find.text('Sincronizada com o calendário'), findsOneWidget);
      handle.dispose();
    });

    testWidgets('TalkBack: a recuperação é anunciada e o cartão mantém o foco', (tester) async {
      final handle = tester.ensureSemantics();
      var estado = 'alternativo';
      await abrirLista(tester, () async => _json([_reuniao(estado)]));
      final cartao = find.text('Assembleia de condóminos');
      final antes = tester.getSemantics(cartao).id;
      expect(tester.takeAnnouncements(), isEmpty);

      estado = 'sincronizada';
      await tester.pump(intervaloAtualizacao);
      await tester.pumpAndSettle();

      expect(tester.takeAnnouncements().map((a) => a.message), [kAnuncioCalendarioDisponivel]);
      // O mesmo nó: é por ele que o TalkBack mantém o foco.
      expect(tester.getSemantics(cartao).id, antes);
      handle.dispose();
    });

    testWidgets('a recuperação não é anunciada noutro separador nem com a reunião por publicar',
        (tester) async {
      final ativo = ValueNotifier(false);
      addTearDown(ativo.dispose);
      var estado = 'alternativo';
      await abrirLista(tester, () async => _json([_reuniao(estado)]), ativo: ativo);
      estado = 'sincronizada';
      await tester.pump(intervaloAtualizacao);
      await tester.pumpAndSettle();
      expect(find.text(kAvisoCalendarioIndisponivel), findsNothing);
      expect(tester.takeAnnouncements(), isEmpty);

      await tester.pumpWidget(const SizedBox());
      var dias = 30;
      await abrirLista(tester, () async => _json([_reuniao('alternativo', dias: dias)]));
      dias = -1;
      await tester.pump(intervaloAtualizacao);
      await tester.pumpAndSettle();
      expect(find.text(kAvisoCalendarioIndisponivel), findsNothing);
      expect(tester.takeAnnouncements(), isEmpty);
    });

    testWidgets('com uma reunião ainda pendente, a recuperação é anunciada logo que ela publica',
        (tester) async {
      var estados = ['alternativo'];
      await abrirLista(
          tester,
          () async => _json([
                for (final (i, e) in estados.indexed) _reuniao(e, id: i + 1),
              ]));

      estados = ['sincronizada', 'pendente'];
      await tester.pump(intervaloAtualizacao);
      await tester.pumpAndSettle();
      expect(find.text(kAvisoCalendarioIndisponivel), findsNothing);
      expect(tester.takeAnnouncements(), isEmpty);

      estados = ['sincronizada', 'sincronizada'];
      await tester.pump(intervaloAtualizacao);
      await tester.pumpAndSettle();
      expect(tester.takeAnnouncements().map((a) => a.message), [kAnuncioCalendarioDisponivel]);

      // Só uma vez.
      await tester.pump(intervaloAtualizacao);
      await tester.pumpAndSettle();
      expect(tester.takeAnnouncements(), isEmpty);
    });

    testWidgets('se o calendário volta a falhar antes do anúncio, não se anuncia nada',
        (tester) async {
      var estados = ['alternativo'];
      await abrirLista(
          tester,
          () async => _json([
                for (final (i, e) in estados.indexed) _reuniao(e, id: i + 1),
              ]));
      for (final proximos in [
        ['sincronizada', 'pendente'],
        ['sincronizada', 'alternativo'],
      ]) {
        estados = proximos;
        await tester.pump(intervaloAtualizacao);
        await tester.pumpAndSettle();
      }

      expect(find.text(kAvisoCalendarioIndisponivel), findsOneWidget);
      expect(tester.takeAnnouncements(), isEmpty);
    });

    testWidgets('reunião degradado: mensagem própria, sem aviso geral nem novos pedidos',
        (tester) async {
      final handle = tester.ensureSemantics();
      var pedidos = 0;
      await abrirLista(tester, () async {
        pedidos++;
        return _json([_reuniao('degradado')]);
      });

      expect(find.text('O serviço de calendário não publicou esta reunião. '
          'Disponível no feed iCal.'), findsOneWidget);
      expect(find.text(kAvisoCalendarioIndisponivel), findsNothing);
      expect(find.text('Publicação pendente'), findsNothing);
      expect(find.text('A sincronização é automática.'), findsNothing);
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      await tester.pump(intervaloAtualizacao);
      await tester.pumpAndSettle();
      expect(pedidos, 1);
      handle.dispose();
    });

    testWidgets('com uma reunião degradado, o anúncio não diz que estão todas sincronizadas',
        (tester) async {
      var estados = ['alternativo', 'degradado'];
      await abrirLista(
          tester,
          () async => _json([
                for (final (i, e) in estados.indexed) _reuniao(e, id: i + 1),
              ]));

      estados = ['sincronizada', 'degradado'];
      await tester.pump(intervaloAtualizacao);
      await tester.pumpAndSettle();
      expect(tester.takeAnnouncements().map((a) => a.message),
          [kAnuncioCalendarioComFalhas]);
    });

    testWidgets('uma reunião que já passou não mostra o aviso', (tester) async {
      await abrirLista(tester, () async => _json([_reuniao('alternativo', dias: -1)]));

      expect(find.text('Serviço externo indisponível. Disponível no feed iCal.'), findsOneWidget);
      expect(find.text(kAvisoCalendarioIndisponivel), findsNothing);
    });

    testWidgets('com a lista guardada, só o aviso de falta de ligação', (tester) async {
      await abrirLista(tester, () async => throw http.ClientException('sem rede'),
          cache: MemoriaCacheReunioes({
            1: [_reuniao('alternativo')]
          }));

      expect(find.textContaining('dados guardados no dispositivo'), findsOneWidget);
      expect(find.text(kAvisoCalendarioIndisponivel), findsNothing);
    });
  });

  group('IA', () {
    testWidgets('na primeira tentativa não há aviso nem ata manual', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: AtaScreen(
            api: _Servidor(_ata(erro: null)).api,
            credencial: 'cred-admin',
            reuniao: _reuniao('sincronizada', dias: -1)),
      ));
      // Sem pumpAndSettle: a barra de progresso não pára.
      await tester.pump();
      await tester.pump();

      expect(find.textContaining('A transcrever.'), findsOneWidget);
      expect(find.textContaining('Nova tentativa'), findsNothing);
      expect(find.text('Escrever ata manual'), findsNothing);
    });

    testWidgets('3. depois de uma falha: hora da próxima tentativa e ata manual', (tester) async {
      final handle = tester.ensureSemantics();
      final proxima = DateTime.now().add(const Duration(minutes: 2));
      await _abrirAta(tester, _Servidor(_ata(proxima: proxima)));

      String dois(int v) => v.toString().padLeft(2, '0');
      final aviso = 'O serviço de IA não respondeu. Nova tentativa às '
          '${dois(proxima.hour)}:${dois(proxima.minute)} (tentativa 2 de 5).';
      expect(find.text(aviso), findsOneWidget);
      expect(tester.getSemantics(find.text(aviso)),
          matchesSemantics(label: aviso, isLiveRegion: true));
      expect(find.widgetWithText(OutlinedButton, 'Escrever ata manual'), findsOneWidget);
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      handle.dispose();
    });

    testWidgets('com a tentativa a correr, com a hora passada e com outra falha', (tester) async {
      await _abrirAta(tester, _Servidor(_ata(tentativas: 3)));
      expect(find.textContaining('Nova tentativa em curso (tentativa 3 de 5).'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      await _abrirAta(tester,
          _Servidor(_ata(proxima: DateTime.now().subtract(const Duration(minutes: 1)))));
      expect(find.textContaining('Nova tentativa em breve (tentativa 2 de 5).'), findsOneWidget);

      // Um crash na 5.ª tentativa: o Worker repete-a, mas nunca é a "6 de 5".
      await tester.pumpWidget(const SizedBox());
      await _abrirAta(
          tester,
          _Servidor(_ata(
              tentativas: 5, proxima: DateTime.now().subtract(const Duration(minutes: 1)))));
      expect(find.textContaining('Nova tentativa em breve (tentativa 5 de 5).'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      await _abrirAta(tester, _Servidor(_ata(erro: 'transcricao_vazia')));
      expect(find.textContaining('A transcrição por IA falhou.'), findsOneWidget);
    });

    testWidgets('5. escreve e guarda a ata manual sem esperar pela IA', (tester) async {
      final servidor = _Servidor(_ata());
      await _abrirAta(tester, servidor);
      await _abrirEditor(tester, 'Ata escrita à mão');
      expect(find.text('Ata manual'), findsOneWidget);

      // A IA volta a falhar enquanto escreve: o editor não fecha nem perde o texto.
      servidor.ata = _ata(tentativas: 2);
      await tester.pump(const Duration(seconds: 15));
      await tester.pumpAndSettle();
      expect(_noEditor(tester), 'Ata escrita à mão');

      await tester.tap(find.text('Guardar rascunho'));
      await tester.pumpAndSettle();

      expect(servidor.guardados, [
        {'rascunho': 'Ata escrita à mão', 'rascunho_anterior': ''}
      ]);
      expect(find.text('Rascunho guardado. Ainda não foi publicado.'), findsOneWidget);
    });

    testWidgets('a IA termina com texto no editor: avisa e não o apaga', (tester) async {
      final servidor = _Servidor(_ata());
      await _abrirAta(tester, servidor);
      await _abrirEditor(tester, 'O meu texto');

      servidor.ata = _rascunhoIa;
      await tester.pump(const Duration(seconds: 15));
      await tester.pumpAndSettle();

      expect(_noEditor(tester), 'O meu texto');
      expect(find.textContaining('há um rascunho da IA'), findsOneWidget);
      // O campo não é recriado: o teclado continua aberto e o TalkBack no campo.
      expect(tester.state<EditableTextState>(find.byType(EditableText)).widget.focusNode.hasFocus,
          isTrue);
      expect(find.text('Transcrição'), findsOneWidget);
    });

    testWidgets('o aviso de que a IA terminou fica até guardar, mesmo a escrever', (tester) async {
      final servidor = _Servidor(_ata());
      await _abrirAta(tester, servidor);
      await _abrirEditor(tester, 'O meu texto');
      servidor.ata = _rascunhoIa;
      await tester.pump(const Duration(seconds: 15));
      await tester.pumpAndSettle();

      final aviso = find.textContaining('há um rascunho da IA');
      await tester.enterText(find.byType(TextField), 'O meu texto, mais uma frase');
      await tester.pumpAndSettle();
      expect(aviso, findsOneWidget);
      // É um aviso e não um erro.
      final fundo = tester.widget<Container>(
          find.ancestor(of: aviso, matching: find.byType(Container)).first);
      expect((fundo.decoration as BoxDecoration?)?.color, const Color(0xFFFFF2D6));

      await tester.tap(find.text('Guardar rascunho'));
      await tester.pumpAndSettle();
      expect(servidor.guardados.last['rascunho'], 'O meu texto, mais uma frase');
      expect(aviso, findsNothing);
    });

    testWidgets('se a IA termina com o diálogo de aprovação aberto, não se publica nada',
        (tester) async {
      final servidor =
          _Servidor(_ata(proxima: DateTime.now().add(const Duration(minutes: 1))));
      await _abrirAta(tester, servidor);
      await _abrirEditor(tester, 'Texto manual');
      await tester.pump();
      await tester.tap(find.text('Aprovar ata'));
      await tester.pumpAndSettle();

      servidor.ata = _rascunhoIa;
      await tester.pump(const Duration(seconds: 15));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Aprovar e publicar'));
      await tester.pumpAndSettle();

      expect(servidor.guardados, isEmpty);
      expect(find.textContaining('A ata não foi publicada'), findsOneWidget);
      expect(find.textContaining('voltou a responder'), findsOneWidget);
      expect(_noEditor(tester), 'Texto manual');

      // Depois de ler o aviso, aprovar volta a funcionar.
      await tester.tap(find.text('Aprovar ata'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Aprovar e publicar'));
      await tester.pumpAndSettle();
      expect(servidor.guardados.first['rascunho_anterior'], 'Texto da IA');
    });

    testWidgets('ao descartar o texto, vê-se o rascunho da IA e o aviso não volta', (tester) async {
      final servidor = _Servidor(_ata());
      await _abrirAta(tester, servidor);
      await _abrirEditor(tester, 'O meu texto');
      servidor.ata = _rascunhoIa;
      await tester.pump(const Duration(seconds: 15));
      await tester.pumpAndSettle();

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Descartar'));
      await tester.pumpAndSettle();
      expect(find.text('Texto da IA'), findsOneWidget);

      await tester.tap(find.text('Editar rascunho'));
      await tester.pumpAndSettle();
      expect(_noEditor(tester), 'Texto da IA');
      expect(find.textContaining('há um rascunho da IA'), findsNothing);
    });

    testWidgets('a IA termina com o editor vazio: mostra o rascunho da IA', (tester) async {
      final servidor = _Servidor(_ata());
      await _abrirAta(tester, servidor);
      await _abrirEditor(tester, '');

      servidor.ata = _rascunhoIa;
      await tester.pump(const Duration(seconds: 15));
      await tester.pumpAndSettle();

      expect(_noEditor(tester), 'Texto da IA');
      expect(find.textContaining('O editor mostra agora o rascunho da IA'), findsOneWidget);
    });

    testWidgets('a IA termina mesmo antes de guardar: 409 e o texto fica no editor', (tester) async {
      final servidor = _Servidor(_ata());
      await _abrirAta(tester, servidor);
      await _abrirEditor(tester, 'O meu texto');

      servidor.ata = _rascunhoIa;
      await tester.tap(find.text('Guardar rascunho'));
      await tester.pumpAndSettle();

      expect(_noEditor(tester), 'O meu texto');
      expect(find.textContaining('há um rascunho da IA'), findsOneWidget);
      expect(find.textContaining('Outro administrador'), findsNothing);
      expect(servidor.ata['rascunho'], 'Texto da IA');
    });
  });
}
