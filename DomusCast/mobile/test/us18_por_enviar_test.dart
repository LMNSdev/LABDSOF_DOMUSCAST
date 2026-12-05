// US-18: faixa "Por enviar (n)" e ecrã "Por enviar" (ecrãs 2, 4 e 5 do wireframe).
import 'dart:io';
import 'dart:typed_data';

import 'package:domuscast/local/envio_fila.dart';
import 'package:domuscast/local/queue_db.dart';
import 'package:domuscast/screens/por_enviar_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _autor = 'residente:eu';

Future<void> _reporte(FilaLocal fila, String descricao, {String autor = _autor, Uint8List? foto}) =>
    fila.guardar(TipoFila.reporte,
        autor: autor,
        criadoEm: DateTime(2026, 11, 26, 18, 2),
        dados: {
          'descricao': descricao,
          'idempotency_key': descricao,
          'mostrar_nome': false,
          if (foto != null) ...{'foto': foto, 'foto_nome': 'f.jpg', 'foto_alt': 'alt'},
        });

Future<void> _reuniao(FilaLocal fila) => fila.guardar(TipoFila.reuniao,
    autor: _autor,
    criadoEm: DateTime(2026, 11, 20),
    dados: {
      'data_hora': DateTime(2026, 11, 24, 19).toUtc().toIso8601String(),
      'local': 'Garagem',
      'idempotency_key': 'r1',
    });

Widget _faixa(FilaLocal fila, {String autor = _autor}) => MaterialApp(
      home: Scaffold(body: FaixaPorEnviar(fila: fila, autor: autor)),
    );

void main() {
  group('Faixa "Por enviar"', () {
    testWidgets('sem itens não aparece', (tester) async {
      await tester.pumpWidget(_faixa(MemoriaFilaLocal()));
      await tester.pumpAndSettle();
      expect(find.textContaining('Por enviar'), findsNothing);
    });

    testWidgets('conta só os itens deste autor e atualiza quando a fila muda', (tester) async {
      final fila = MemoriaFilaLocal();
      await _reporte(fila, 'Lâmpada fundida');
      await _reporte(fila, 'De outra identidade', autor: 'residente:outro');
      await tester.pumpWidget(_faixa(fila));
      await tester.pumpAndSettle();
      expect(find.text('Por enviar (1)'), findsOneWidget);

      await _reporte(fila, 'Ruído no elevador');
      await tester.pumpAndSettle();
      expect(find.text('Por enviar (2)'), findsOneWidget);

      for (final i in await fila.itens()) {
        await fila.remover(i);
      }
      await tester.pumpAndSettle();
      expect(find.textContaining('Por enviar'), findsNothing);
    });

    testWidgets('é um botão para o leitor de ecrã e abre o ecrã "Por enviar"', (tester) async {
      final semantica = tester.ensureSemantics();
      final fila = MemoriaFilaLocal();
      await _reporte(fila, 'Lâmpada fundida');
      await tester.pumpWidget(_faixa(fila));
      await tester.pumpAndSettle();

      expect(
        tester.getSemantics(find.text('Por enviar (1)')),
        isSemantics(label: 'Por enviar (1)', isButton: true, hasTapAction: true),
      );
      await tester.tap(find.text('Por enviar (1)'));
      await tester.pumpAndSettle();
      expect(find.byType(PorEnviarScreen), findsOneWidget);
      semantica.dispose();
    });
  });

  group('Ecrã "Por enviar"', () {
    testWidgets('mostra os pendentes por tipo, pela ordem de criação, com a data', (tester) async {
      final fila = MemoriaFilaLocal();
      await _reporte(fila, 'Lâmpada fundida', foto: Uint8List.fromList([1]));
      await _reuniao(fila);
      await tester.pumpWidget(MaterialApp(home: PorEnviarScreen(fila: fila, autor: _autor)));
      await tester.pumpAndSettle();

      expect(find.text('Reportes'), findsOneWidget);
      expect(find.text('Lâmpada fundida'), findsOneWidget);
      expect(find.text('Com foto · 26/11 18:02'), findsOneWidget);
      expect(find.text('Reuniões'), findsOneWidget);
      expect(find.text('Reunião · 24/11 às 19:00 · Garagem'), findsOneWidget);
      expect(find.text('A aguardar ligação'), findsNWidgets(2));
      expect(find.text('Remover'), findsNothing);
    });

    testWidgets('um item recusado mostra o motivo e pode ser removido', (tester) async {
      final fila = MemoriaFilaLocal();
      await _reporte(fila, 'Lâmpada fundida');
      await fila.recusar((await fila.itens()).single, 'A descrição é obrigatória.');
      await tester.pumpWidget(MaterialApp(home: PorEnviarScreen(fila: fila, autor: _autor)));
      await tester.pumpAndSettle();

      expect(find.text('Não enviado: A descrição é obrigatória.'), findsOneWidget);
      await tester.tap(find.text('Remover'));
      await tester.pumpAndSettle();

      expect(await fila.itens(), isEmpty);
      expect(find.text('Nada por enviar.'), findsOneWidget);
    });

    testWidgets('remover um áudio recusado apaga também a cópia guardada', (tester) async {
      final ficheiro = File('${Directory.systemTemp.createTempSync('audio').path}/ata.mp3')
        ..writeAsBytesSync([1]);
      final fila = MemoriaFilaLocal();
      await fila.guardar(TipoFila.audio, autor: _autor, dados: {
        'reuniao_id': 3,
        'ficheiro': ficheiro.path,
        'nome': 'ata.mp3',
        'tamanho': 1,
      });
      await fila.recusar((await fila.itens()).single, 'Esta reunião já tem outro áudio.');
      await tester.pumpWidget(MaterialApp(home: PorEnviarScreen(fila: fila, autor: _autor)));
      await tester.pumpAndSettle();

      expect(find.text('Áudio da ata · ata.mp3'), findsOneWidget);
      await tester.runAsync(() async {
        await tester.tap(find.text('Remover'));
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();
      expect(ficheiro.existsSync(), isFalse);
    });

    testWidgets('uma reunião recusada pode ser agendada de novo com os mesmos dados', (tester) async {
      final fila = MemoriaFilaLocal();
      await _reuniao(fila);
      await fila.recusar((await fila.itens()).single, 'A reunião tem de ser no futuro.');
      ItemFila? escolhida;
      await tester.pumpWidget(MaterialApp(
        home: PorEnviarScreen(
          fila: fila,
          autor: _autor,
          agendarDeNovo: (context, item) async {
            escolhida = item;
            return true;
          },
        ),
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Agendar de novo'));
      await tester.pumpAndSettle();

      expect(escolhida?.dados['local'], 'Garagem');
      // Agendada de novo: a recusada sai da fila.
      expect(await fila.itens(), isEmpty);
    });

    testWidgets('o motivo da recusa é anunciado pelo leitor de ecrã', (tester) async {
      final semantica = tester.ensureSemantics();
      final fila = MemoriaFilaLocal();
      await _reporte(fila, 'Lâmpada fundida');
      await fila.recusar((await fila.itens()).single, kMotivoAcessoRemovido);
      await tester.pumpWidget(MaterialApp(home: PorEnviarScreen(fila: fila, autor: _autor)));
      await tester.pumpAndSettle();

      final nodo = tester.getSemantics(find.text('Não enviado: $kMotivoAcessoRemovido'));
      expect(nodo.getSemanticsData().flagsCollection.isLiveRegion, isTrue);
      semantica.dispose();
    });
  });
}
