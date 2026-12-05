// US-18: fila local sem internet (reportes, reuniões e áudio) e o seu envio.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:domuscast/local/envio_fila.dart';
import 'package:domuscast/local/queue_db.dart';
import 'package:domuscast/services/api_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

http.Response _json(Object body, int status) => http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

http.Response _erro(int status, String codigo, String mensagem) =>
    _json({'codigo': codigo, 'mensagem': mensagem, 'request_id': 'r'}, status);

const _residente = SessaoEnvio(credencial: 'cred-marta', administrador: false);
const _admin = SessaoEnvio(credencial: 'cred-admin', administrador: true);

Map<String, dynamic> _reporte(String chave, {Uint8List? foto}) => {
      'descricao': 'Reporte $chave',
      'idempotency_key': chave,
      'mostrar_nome': false,
      if (foto != null) ...{'foto': foto, 'foto_nome': 'foto.jpg', 'foto_alt': 'Poça no chão'},
    };

Map<String, dynamic> _reuniao(String chave) => {
      'data_hora': '2030-12-05T19:00:00.000Z',
      'local': 'Sala $chave',
      'idempotency_key': chave,
    };

/// Pedido recebido pela API simulada: método, caminho, chave e partes multipart.
class _Pedido {
  final http.BaseRequest request;
  final String corpo;
  _Pedido(this.request, this.corpo);
  String get caminho => request.url.path;
  String? get chave => request.headers['Idempotency-Key'];
  String? get credencial => request.headers['Authorization'];
}

/// API que regista os pedidos e responde com [responder].
class _Api {
  final pedidos = <_Pedido>[];
  final FutureOr<http.Response> Function(_Pedido) responder;
  _Api(this.responder);

  ApiService get service => ApiService(client: MockClient.streaming((req, corpo) async {
        final bytes = await corpo.toBytes();
        final pedido = _Pedido(req, utf8.decode(bytes, allowMalformed: true));
        pedidos.add(pedido);
        final r = await responder(pedido);
        return http.StreamedResponse(Stream.value(r.bodyBytes), r.statusCode, headers: r.headers);
      }));

  List<String?> get chaves => [for (final p in pedidos) p.chave];
}

http.Response _criado(_Pedido p) => switch (p.caminho) {
      '/reportes' => _json({'id': 1}, 201),
      '/reunioes' => _json({'id': 7}, 201),
      _ => _json({'estado': 'a_transcrever'}, 202),
    };

void main() {
  sqfliteFfiInit();

  /// As mesmas regras para a fila em memória (testes dos ecrãs) e para o SQLite.
  final filas = <String, Future<FilaLocal> Function()>{
    'memória': () async => MemoriaFilaLocal(),
    'SQLite': () async => SqliteFilaLocal.comBase(
        await databaseFactoryFfi.openDatabase(inMemoryDatabasePath,
            options: OpenDatabaseOptions(
              version: QueueDb.versao,
              onCreate: QueueDb.criar,
              onUpgrade: QueueDb.atualizar,
              // Uma base nova em cada teste.
              singleInstance: false,
            ))),
  };

  for (final MapEntry(key: nome, value: criar) in filas.entries) {
    group('Fila local ($nome)', () {
      test('guarda cada tipo com o autor e devolve-os pela ordem de criação', () async {
        final fila = await criar();
        await fila.guardar(TipoFila.reporte, autor: 'a', dados: _reporte('k2'), criadoEm: DateTime(2030, 1, 2));
        await fila.guardar(TipoFila.reporte, autor: 'a', dados: _reporte('k1'), criadoEm: DateTime(2030, 1, 1));
        await fila.guardar(TipoFila.reuniao, autor: 'b', dados: _reuniao('r1'));

        final reportes = await fila.itens(tipo: TipoFila.reporte);
        expect([for (final i in reportes) i.dados['idempotency_key']], ['k1', 'k2']);
        expect(reportes.first.autor, 'a');
        expect(reportes.first.estado, EstadoItem.pendente);
        expect((await fila.itens(tipo: TipoFila.reuniao)).single.dados['local'], 'Sala r1');
        expect(await fila.itens(), hasLength(3));
      });

      test('a foto do reporte fica guardada na fila', () async {
        final fila = await criar();
        final foto = Uint8List.fromList([1, 2, 3]);
        await fila.guardar(TipoFila.reporte, autor: 'a', dados: _reporte('k1', foto: foto));

        final item = (await fila.itens()).single;
        expect(item.dados['foto'], foto);
        expect(item.dados['foto_nome'], 'foto.jpg');
        expect(item.dados['foto_alt'], 'Poça no chão');
        expect(item.dados['mostrar_nome'], isFalse);
      });

      test('recusar mantém o item com o motivo; remover apaga-o', () async {
        final fila = await criar();
        await fila.guardar(TipoFila.reuniao, autor: 'a', dados: _reuniao('r1'));
        await fila.guardar(TipoFila.reuniao, autor: 'a', dados: _reuniao('r2'));
        final [r1, r2] = await fila.itens();

        await fila.recusar(r1, 'A data já passou.');
        await fila.remover(r2);

        final item = (await fila.itens()).single;
        expect(item.estado, EstadoItem.recusado);
        expect(item.motivo, 'A data já passou.');
      });

      test('os reportes da versão anterior, sem autor, passam a ser do residente atual', () async {
        final fila = await criar();
        await fila.guardar(TipoFila.reporte, autor: '', dados: _reporte('antigo'));
        await fila.guardar(TipoFila.reuniao, autor: '', dados: _reuniao('r1'));

        await fila.adotar('residente:x');

        expect((await fila.itens(tipo: TipoFila.reporte)).single.autor, 'residente:x');
        expect((await fila.itens(tipo: TipoFila.reuniao)).single.autor, '');
      });

      test('avisa quando um item é guardado', () async {
        final fila = await criar();
        var guardados = 0;
        fila.guardados.addListener(() => guardados++);

        await fila.guardar(TipoFila.reporte, autor: 'a', dados: _reporte('k1'));

        expect(guardados, 1);
      });
    });
  }

  test('a migração da versão 2 mantém os reportes por enviar e cria as filas novas', () async {
    final caminho = '${Directory.systemTemp.createTempSync('fila').path}/queue.db';
    final v2 = await databaseFactoryFfi.openDatabase(caminho,
        options: OpenDatabaseOptions(
          version: 2,
          onCreate: (db, _) => db.execute('''
            CREATE TABLE pending_reportes (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              descricao TEXT NOT NULL,
              foto_url TEXT,
              idempotency_key TEXT NOT NULL,
              mostrar_nome INTEGER NOT NULL DEFAULT 0,
              criado_em INTEGER NOT NULL
            )'''),
        ));
    await v2.insert('pending_reportes', {
      'descricao': 'Fuga na garagem',
      'idempotency_key': 'k-antigo',
      'mostrar_nome': 1,
      'criado_em': 1,
    });
    await v2.close();

    final v3 = await databaseFactoryFfi.openDatabase(caminho,
        options: OpenDatabaseOptions(
          version: QueueDb.versao,
          onCreate: QueueDb.criar,
          onUpgrade: QueueDb.atualizar,
        ));
    final fila = SqliteFilaLocal.comBase(v3);

    final item = (await fila.itens()).single;
    expect(item.tipo, TipoFila.reporte);
    expect(item.autor, '');
    expect(item.estado, EstadoItem.pendente);
    expect(item.dados['descricao'], 'Fuga na garagem');
    expect(item.dados['mostrar_nome'], isTrue);
    await fila.guardar(TipoFila.audio, autor: 'a', dados: {
      'reuniao_id': 3,
      'ficheiro': '/x/a.mp3',
      'nome': 'a.mp3',
      'tamanho': 10,
    });
    expect(await fila.itens(tipo: TipoFila.audio), hasLength(1));
    await v3.close();
  });

  group('Envio da fila', () {
    late MemoriaFilaLocal fila;
    setUp(() => fila = MemoriaFilaLocal());

    Future<void> reportes(List<String> chaves, {String? autor}) async {
      for (final chave in chaves) {
        await fila.guardar(TipoFila.reporte, autor: autor ?? _residente.autor, dados: _reporte(chave));
      }
    }

    Future<List<String>> pendentes(TipoFila tipo) async => [
          for (final i in await fila.itens(tipo: tipo))
            if (i.estado == EstadoItem.pendente) i.dados['idempotency_key'] as String,
        ];

    test('envia por ordem com a credencial do autor e tira da fila o que foi enviado', () async {
      await reportes(['k1', 'k2', 'k3']);
      final api = _Api(_criado);

      await EnvioFila(fila: fila, api: api.service, sessao: _residente).enviar();

      expect(api.chaves, ['k1', 'k2', 'k3']);
      expect({for (final p in api.pedidos) p.credencial}, {'Bearer cred-marta'});
      expect(await fila.itens(), isEmpty);
    });

    for (final (nome, falha) in <(String, FutureOr<http.Response> Function())>[
      ('sem ligação', () => throw http.ClientException('sem rede')),
      ('503', () => _erro(503, 'servico_indisponivel', 'Indisponível.')),
      ('429', () => _erro(429, 'demasiados_pedidos', 'Espere.')),
      ('408', () => _erro(408, 'timeout', 'Timeout.')),
      ('timeout', () => throw TimeoutException('lento')),
    ]) {
      test('uma falha transitória ($nome) para o envio desse tipo, sem mudar a ordem', () async {
        await reportes(['k1', 'k2']);
        await fila.guardar(TipoFila.reuniao, autor: _admin.autor, dados: _reuniao('r1'));
        final api = _Api((p) => p.chave == 'k1' ? falha() : _criado(p));

        await EnvioFila(fila: fila, api: api.service, sessao: _residente).enviar();

        expect(api.chaves, ['k1']);
        expect(await pendentes(TipoFila.reporte), ['k1', 'k2']);
      });
    }

    test('uma recusa definitiva fica na fila com o motivo e o envio continua', () async {
      await reportes(['k1', 'k2']);
      final api = _Api((p) =>
          p.chave == 'k1' ? _erro(422, 'dados_invalidos', 'A descrição é obrigatória.') : _criado(p));

      await EnvioFila(fila: fila, api: api.service, sessao: _residente).enviar();

      expect(api.chaves, ['k1', 'k2']);
      final item = (await fila.itens()).single;
      expect(item.dados['idempotency_key'], 'k1');
      expect(item.estado, EstadoItem.recusado);
      expect(item.motivo, 'A descrição é obrigatória.');
    });

    test('uma reunião cuja data passou sem rede fica recusada com esse motivo', () async {
      await fila.guardar(TipoFila.reuniao, autor: _admin.autor, dados: {
        ..._reuniao('r1'),
        'data_hora': DateTime.now().subtract(const Duration(minutes: 5)).toUtc().toIso8601String(),
      });
      // A API responde aos 422 de validação com uma mensagem genérica.
      final api = _Api((_) => _erro(422, 'dados_invalidos', 'Dados inválidos.'));

      await EnvioFila(fila: fila, api: api.service, sessao: _admin).enviar();

      final item = (await fila.itens()).single;
      expect(item.estado, EstadoItem.recusado);
      expect(item.motivo, kMotivoReuniaoPassada);
    });

    test('um item recusado não volta a ser enviado', () async {
      await reportes(['k1']);
      await fila.recusar((await fila.itens()).single, 'Recusado.');
      final api = _Api(_criado);

      await EnvioFila(fila: fila, api: api.service, sessao: _residente).enviar();

      expect(api.pedidos, isEmpty);
    });

    test('401: os itens desse autor ficam recusados no telemóvel e o envio para', () async {
      await reportes(['k1', 'k2']);
      await reportes(['outro'], autor: 'residente:outro');
      final api = _Api((_) => _erro(401, 'nao_autenticado', 'Credencial inválida.'));

      final resultado = await EnvioFila(fila: fila, api: api.service, sessao: _residente).enviar();

      expect(resultado.acessoRemovido, isTrue);
      expect(api.chaves, ['k1']);
      final itens = await fila.itens();
      expect(itens, hasLength(3));
      final doAutor = itens.where((i) => i.autor == _residente.autor);
      expect(doAutor.map((i) => i.estado), everyElement(EstadoItem.recusado));
      expect(doAutor.map((i) => i.motivo), everyElement(kMotivoAcessoRemovido));
      expect(itens.singleWhere((i) => i.autor == 'residente:outro').estado, EstadoItem.pendente);
    });

    test('os itens de outra identidade não são enviados com esta credencial', () async {
      await reportes(['meu']);
      await reportes(['dela'], autor: const SessaoEnvio(credencial: 'cred-antiga', administrador: false).autor);
      await fila.guardar(TipoFila.reuniao, autor: _admin.autor, dados: _reuniao('r1'));
      final api = _Api(_criado);

      await EnvioFila(fila: fila, api: api.service, sessao: _residente).enviar();

      expect(api.chaves, ['meu']);
      expect(await fila.itens(), hasLength(2));
    });

    test('o autor não guarda a credencial', () {
      expect(_residente.autor, isNot(contains('cred-marta')));
      expect(_residente.autor, startsWith('residente:'));
      expect(_admin.autor, startsWith('administrador:'));
      expect(const SessaoEnvio(credencial: 'cred-marta', administrador: false).autor, _residente.autor);
    });

    test('os reportes da versão anterior, sem autor, são enviados pelo residente', () async {
      await reportes(['antigo'], autor: '');
      final api = _Api(_criado);

      await EnvioFila(fila: fila, api: api.service, sessao: _admin).enviar();
      expect(api.pedidos, isEmpty);

      await EnvioFila(fila: fila, api: api.service, sessao: _residente).enviar();
      expect(api.chaves, ['antigo']);
    });

    test('um só envio de cada vez: dois pedidos de envio seguidos não repetem itens', () async {
      await reportes(['k1', 'k2']);
      final resposta = Completer<void>();
      final api = _Api((p) async {
        await resposta.future;
        return _criado(p);
      });
      final envio = EnvioFila(fila: fila, api: api.service, sessao: _residente);

      final primeiro = envio.enviar();
      final segundo = envio.enviar();
      resposta.complete();
      await Future.wait([primeiro, segundo]);

      expect(api.chaves, ['k1', 'k2']);
    });

    test('o reporte com foto é enviado com a foto, o texto alternativo e a mesma chave', () async {
      await fila.guardar(TipoFila.reporte,
          autor: _residente.autor, dados: _reporte('k1', foto: Uint8List.fromList([7, 7, 7])));
      final api = _Api(_criado);

      await EnvioFila(fila: fila, api: api.service, sessao: _residente).enviar();

      final pedido = api.pedidos.single;
      expect(pedido.chave, 'k1');
      expect(pedido.corpo, contains('filename="foto.jpg"'));
      expect(pedido.corpo, contains('name="foto_alt"'));
      expect(pedido.corpo, contains('Poça no chão'));
      expect(await fila.itens(), isEmpty);
    });

    test('a reunião é enviada com a Idempotency-Key guardada', () async {
      await fila.guardar(TipoFila.reuniao, autor: _admin.autor, dados: _reuniao('r1'));
      final api = _Api(_criado);

      await EnvioFila(fila: fila, api: api.service, sessao: _admin).enviar();

      final pedido = api.pedidos.single;
      expect(pedido.caminho, '/reunioes');
      expect(pedido.chave, 'r1');
      expect(jsonDecode(pedido.corpo), {'data_hora': '2030-12-05T19:00:00.000Z', 'local': 'Sala r1'});
      expect(await fila.itens(), isEmpty);
    });

    test('o áudio é enviado a partir da cópia na fila, que é apagada depois', () async {
      final ficheiro = File('${Directory.systemTemp.createTempSync('audio').path}/ata.mp3')
        ..writeAsBytesSync([1, 2, 3, 4]);
      await fila.guardar(TipoFila.audio, autor: _admin.autor, dados: {
        'reuniao_id': 3,
        'ficheiro': ficheiro.path,
        'nome': 'ata.mp3',
        'tamanho': 4,
      });
      final api = _Api(_criado);

      await EnvioFila(fila: fila, api: api.service, sessao: _admin).enviar();

      expect(api.pedidos.single.caminho, '/reunioes/3/ata/audio');
      expect(api.pedidos.single.corpo, contains('filename="ata.mp3"'));
      expect(await fila.itens(), isEmpty);
      expect(ficheiro.existsSync(), isFalse);
    });

    Future<File> audio(int reuniaoId) async {
      final ficheiro = File('${Directory.systemTemp.createTempSync('audio').path}/ata.mp3')
        ..writeAsBytesSync([1, 2, 3, 4]);
      await fila.guardar(TipoFila.audio, autor: _admin.autor, dados: {
        'reuniao_id': reuniaoId,
        'ficheiro': ficheiro.path,
        'nome': 'ata.mp3',
        'tamanho': 4,
      });
      return ficheiro;
    }

    test('um upload de áudio pendurado não impede o envio das reuniões guardadas depois', () async {
      await audio(3);
      final pendurado = Completer<http.Response>();
      final api = _Api((p) => p.caminho.endsWith('/audio') ? pendurado.future : Future.value(_criado(p)));
      final envio = EnvioFila(fila: fila, api: api.service, sessao: _admin);

      unawaited(envio.enviar());
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await fila.guardar(TipoFila.reuniao, autor: _admin.autor, dados: _reuniao('r1'));
      unawaited(envio.enviar());
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(api.chaves, contains('r1'));
      expect((await fila.itens(tipo: TipoFila.reuniao)), isEmpty);
      pendurado.complete(_criado(api.pedidos.first));
    });

    test('um upload de áudio acima do limite de tempo fica para a vez seguinte', () async {
      await audio(3);
      final api = _Api((p) => Completer<http.Response>().future);
      final envio = EnvioFila(
        fila: fila,
        api: api.service,
        sessao: _admin,
        timeoutAudio: const Duration(milliseconds: 20),
      );

      final resultado = await envio.enviar();

      expect(resultado.falhaTransitoria, isTrue);
      expect((await fila.itens()).single.estado, EstadoItem.pendente);
    });

    test('áudio diferente já enviado (409) fica recusado com o motivo', () async {
      final ficheiro = File('${Directory.systemTemp.createTempSync('audio').path}/ata.mp3')
        ..writeAsBytesSync([1]);
      await fila.guardar(TipoFila.audio, autor: _admin.autor, dados: {
        'reuniao_id': 3,
        'ficheiro': ficheiro.path,
        'nome': 'ata.mp3',
        'tamanho': 1,
      });
      final api = _Api((_) => _erro(409, 'audio_diferente', 'Esta reunião já tem outro áudio.'));

      await EnvioFila(fila: fila, api: api.service, sessao: _admin).enviar();

      final item = (await fila.itens()).single;
      expect(item.estado, EstadoItem.recusado);
      expect(item.motivo, 'Esta reunião já tem outro áudio.');
      expect(ficheiro.existsSync(), isTrue);
    });

    test('um áudio cuja cópia desapareceu fica recusado, sem parar os outros', () async {
      await fila.guardar(TipoFila.audio, autor: _admin.autor, dados: {
        'reuniao_id': 3,
        'ficheiro': '/nao/existe.mp3',
        'nome': 'existe.mp3',
        'tamanho': 1,
      });
      await fila.guardar(TipoFila.reuniao, autor: _admin.autor, dados: _reuniao('r1'));
      final api = _Api(_criado);

      await EnvioFila(fila: fila, api: api.service, sessao: _admin).enviar();

      expect(api.chaves, ['r1']);
      expect((await fila.itens()).single.estado, EstadoItem.recusado);
    });
  });
}
