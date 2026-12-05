// US-18: a fila nos ecrãs (envio pelo ecrã principal, áudio da ata, acesso removido).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:domuscast/local/envio_fila.dart';
import 'package:domuscast/local/queue_db.dart';
import 'package:domuscast/screens/ata_screen.dart';
import 'package:domuscast/screens/home_screen.dart';
import 'package:domuscast/screens/reportes_list_screen.dart';
import 'package:domuscast/services/api_service.dart';
import 'package:domuscast/services/sessao_admin.dart';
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

const _marta = SessaoResidente(credencial: 'cred-marta', nome: 'Marta', fracao: '2.º Esq.');
const _sessaoAdmin = SessaoAdmin(condominioId: 1, nomeCondominio: 'Edifício', credencial: 'cred-admin');
final _autorMarta = const SessaoEnvio(credencial: 'cred-marta', administrador: false).autor;
final _autorAdmin = const SessaoEnvio(credencial: 'cred-admin', administrador: true).autor;

Future<void> _reporte(FilaLocal fila, String chave, {String? autor}) =>
    fila.guardar(TipoFila.reporte, autor: autor ?? _autorMarta, dados: {
      'descricao': 'Reporte $chave',
      'idempotency_key': chave,
      'mostrar_nome': false,
    });

Widget _home(ApiService api, FilaLocal fila, {SessaoResidenteStore? store, bool admin = false}) =>
    MaterialApp(
      home: HomeScreen(
        api: api,
        sessao: admin ? _sessaoAdmin : null,
        sessaoResidente: admin ? null : _marta,
        storeResidente: store ?? MemoriaSessaoResidenteStore(_marta),
        fila: fila,
      ),
    );

void main() {
  group('Envio pelo ecrã principal', () {
    testWidgets('ao arrancar envia a fila do residente', (tester) async {
      final fila = MemoriaFilaLocal();
      await _reporte(fila, 'k1');
      final enviados = <String?>[];
      final api = ApiService(client: MockClient((req) async {
        if (req.method == 'POST') {
          enviados.add(req.headers['Idempotency-Key']);
          return _json({'id': 1}, 201);
        }
        return _json([], 200);
      }));

      await tester.pumpWidget(_home(api, fila));
      await tester.pumpAndSettle();

      expect(enviados, ['k1']);
      expect(await fila.itens(), isEmpty);
    });

    testWidgets('um item guardado é enviado logo, sem esperar', (tester) async {
      final fila = MemoriaFilaLocal();
      final enviados = <String?>[];
      final api = ApiService(client: MockClient((req) async {
        if (req.method == 'POST') {
          enviados.add(req.headers['Idempotency-Key']);
          return _json({'id': 1}, 201);
        }
        return _json([], 200);
      }));
      await tester.pumpWidget(_home(api, fila));
      await tester.pumpAndSettle();

      await _reporte(fila, 'novo');
      await tester.pumpAndSettle();

      expect(enviados, ['novo']);
    });

    testWidgets('com itens pendentes, volta a tentar de 30 em 30 segundos', (tester) async {
      final fila = MemoriaFilaLocal();
      await _reporte(fila, 'k1');
      var semRede = true;
      var tentativas = 0;
      final api = ApiService(client: MockClient((req) async {
        if (req.method != 'POST') return _json([], 200);
        tentativas++;
        if (semRede) throw http.ClientException('sem rede');
        return _json({'id': 1}, 201);
      }));
      await tester.pumpWidget(_home(api, fila));
      await tester.pumpAndSettle();
      expect(tentativas, 1);

      semRede = false;
      await tester.pump(const Duration(seconds: 30));
      await tester.pumpAndSettle();

      expect(tentativas, 2);
      expect(await fila.itens(), isEmpty);
    });

    testWidgets('ao voltar à app envia o que ficou por enviar', (tester) async {
      final fila = MemoriaFilaLocal();
      await _reporte(fila, 'k1');
      var semRede = true;
      final enviados = <String?>[];
      final api = ApiService(client: MockClient((req) async {
        if (req.method != 'POST') return _json([], 200);
        if (semRede) throw http.ClientException('sem rede');
        enviados.add(req.headers['Idempotency-Key']);
        return _json({'id': 1}, 201);
      }));
      await tester.pumpWidget(_home(api, fila));
      await tester.pumpAndSettle();

      semRede = false;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(enviados, ['k1']);
    });

    testWidgets('o administrador envia as reuniões da sua fila', (tester) async {
      final fila = MemoriaFilaLocal();
      await fila.guardar(TipoFila.reuniao, autor: _autorAdmin, dados: {
        'data_hora': '2030-12-05T19:00:00.000Z',
        'local': 'Garagem',
        'idempotency_key': 'r1',
      });
      await _reporte(fila, 'da-marta');
      final enviados = <String>[];
      final api = ApiService(client: MockClient((req) async {
        if (req.method == 'POST') {
          enviados.add('${req.url.path} ${req.headers['Idempotency-Key']}');
          return _json({'id': 7}, 201);
        }
        return _json([], 200);
      }));

      await tester.pumpWidget(_home(api, fila, admin: true));
      await tester.pumpAndSettle();

      expect(enviados, ['/reunioes r1']);
      expect((await fila.itens()).single.dados['idempotency_key'], 'da-marta');
    });

    testWidgets('401 no envio: itens recusados e guardados, e o aviso diz quantos', (tester) async {
      final fila = MemoriaFilaLocal();
      await _reporte(fila, 'k1');
      await _reporte(fila, 'k2');
      final store = MemoriaSessaoResidenteStore(_marta);
      final api = ApiService(client: MockClient((req) async => _json(
          {'codigo': 'nao_autenticado', 'mensagem': 'Credencial inválida.', 'request_id': 'r'}, 401)));

      await tester.pumpWidget(_home(api, fila, store: store));
      await tester.pumpAndSettle();

      expect(find.text('O seu acesso foi removido'), findsOneWidget);
      expect(
        find.text('2 itens por enviar ficaram guardados neste telemóvel. '
            'Não são enviados com outra identidade.'),
        findsOneWidget,
      );
      expect(await store.ler(), isNull);
      final itens = await fila.itens();
      expect(itens.map((i) => i.estado), everyElement(EstadoItem.recusado));
    });

    testWidgets('401 na lista também recusa os itens pendentes desse autor', (tester) async {
      final fila = MemoriaFilaLocal();
      await _reporte(fila, 'k1');
      // O envio falha por falta de rede; só a lista chega à API e recebe 401.
      final api = ApiService(client: MockClient((req) async {
        if (req.method == 'POST') throw http.ClientException('sem rede');
        return _json({'codigo': 'nao_autenticado', 'mensagem': 'x', 'request_id': 'r'}, 401);
      }));

      await tester.pumpWidget(_home(api, fila));
      await tester.pumpAndSettle();

      expect(find.textContaining('1 item por enviar ficou guardado'), findsOneWidget);
      expect((await fila.itens()).single.estado, EstadoItem.recusado);
      expect((await fila.itens()).single.motivo, kMotivoAcessoRemovido);
    });
  });

  group('Faixa nos reportes', () {
    testWidgets('o residente vê "Por enviar" com os seus itens; o administrador não', (tester) async {
      final fila = MemoriaFilaLocal();
      await _reporte(fila, 'k1');
      // Sem rede: o item fica na fila.
      final api = ApiService(client: MockClient((req) async {
        if (req.method == 'POST') throw http.ClientException('sem rede');
        return _json([], 200);
      }));
      await tester.pumpWidget(MaterialApp(
        home: ReportesListScreen(api: api, credencial: 'cred-marta', fila: fila),
      ));
      await tester.pumpAndSettle();
      expect(find.text('Por enviar (1)'), findsOneWidget);

      await tester.pumpWidget(MaterialApp(
        key: UniqueKey(),
        home: ReportesListScreen(api: api, credencial: 'cred-admin', podeReportar: false, fila: fila),
      ));
      await tester.pumpAndSettle();
      expect(find.textContaining('Por enviar'), findsNothing);
    });
  });

  group('Áudio da ata', () {
    final audio = AudioAta(
      nome: 'assembleia.wav',
      tamanho: 4,
      abrirStream: () => Stream.value([82, 73, 70, 70]),
    );
    final reuniao = <String, dynamic>{
      'id': 8,
      'data_hora': DateTime(2020, 1, 2, 19).toUtc().toIso8601String(),
      'local': 'Sala comum',
      'estado_sync': 'pendente',
    };

    testWidgets('sem ligação, o áudio é copiado para a fila e a app avisa', (tester) async {
      final pasta = Directory.systemTemp.createTempSync('fila_audio');
      final fila = MemoriaFilaLocal();
      final api = ApiService(client: MockClient((req) async {
        if (req.method == 'GET') return _json({'codigo': 'nao_encontrada'}, 404);
        throw http.ClientException('sem rede');
      }));
      await tester.pumpWidget(MaterialApp(
        home: AtaScreen(
          api: api,
          credencial: 'cred-admin',
          reuniao: reuniao,
          escolherAudio: () async => audio,
          fila: fila,
          pastaFila: () async => pasta.path,
        ),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Escolher áudio MP3, M4A ou WAV'));
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(find.text('Enviar áudio'));
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pumpAndSettle();

      expect(find.text(kSemLigacaoAudioGuardado), findsOneWidget);
      final item = (await fila.itens()).single;
      expect(item.tipo, TipoFila.audio);
      expect(item.autor, _autorAdmin);
      expect(item.dados['reuniao_id'], 8);
      expect(item.dados['nome'], 'assembleia.wav');
      final copia = File(item.dados['ficheiro'] as String);
      expect(copia.parent.path, pasta.path);
      expect(copia.readAsBytesSync(), [82, 73, 70, 70]);
    });
  });
}
