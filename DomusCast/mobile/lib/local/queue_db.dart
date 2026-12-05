import 'package:flutter/foundation.dart';
import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';

/// US-18: o que se cria sem ligação, por tipo de pedido.
enum TipoFila { reporte, reuniao, audio }

/// Um item recusado pela API (4xx que não é 401, 408 nem 429, ou o 401 de uma
/// identidade removida) fica no telemóvel com o motivo, em vez de ser apagado.
enum EstadoItem { pendente, recusado }

/// Um pedido por enviar. [autor] identifica a sessão que o criou (ver
/// `SessaoEnvio.autor`): só é enviado com a credencial dessa mesma sessão.
///
/// [dados] tem os campos do pedido:
/// - reporte: `descricao`, `idempotency_key`, `mostrar_nome` (bool) e, com foto,
///   `foto` (bytes), `foto_nome` e `foto_alt`;
/// - reunião: `data_hora` (ISO 8601 em UTC), `local` e `idempotency_key`;
/// - áudio: `reuniao_id`, `ficheiro` (a cópia na pasta da app), `nome` e `tamanho`.
@immutable
class ItemFila {
  final TipoFila tipo;
  final int id;
  final String autor;
  final EstadoItem estado;
  final String? motivo;
  final DateTime criadoEm;
  final Map<String, dynamic> dados;

  const ItemFila({
    required this.tipo,
    required this.id,
    required this.autor,
    required this.estado,
    required this.motivo,
    required this.criadoEm,
    required this.dados,
  });
}

/// Fila local, uma por telemóvel. Os ecrãs recebem-na no construtor, para os
/// testes usarem a [MemoriaFilaLocal] em vez do SQLite do telemóvel.
///
/// Notifica os ouvintes a cada alteração (para a faixa "Por enviar") e
/// [guardados] a cada item novo (para o envio arrancar logo).
abstract class FilaLocal extends ChangeNotifier {
  final ValueNotifier<int> guardados = ValueNotifier(0);

  Future<void> guardar(
    TipoFila tipo, {
    required String autor,
    required Map<String, dynamic> dados,
    DateTime? criadoEm,
  });

  /// Todos os itens (ou só os de [tipo]), por tipo e pela ordem de criação.
  Future<List<ItemFila>> itens({TipoFila? tipo});

  Future<void> recusar(ItemFila item, String motivo);

  Future<void> remover(ItemFila item);

  /// Os reportes da fila da US-02 (versão 2 da base) não tinham autor: passam a
  /// ser do residente com sessão neste telemóvel, como a US-02 os enviava.
  Future<void> adotar(String autor);

  @protected
  void alterou({bool guardado = false}) {
    if (guardado) guardados.value++;
    notifyListeners();
  }
}

/// Tabelas e migrações da `queue.db`.
class QueueDb {
  static const versao = 3;

  static const _reportes = 'pending_reportes';
  static const _reunioes = 'pending_reunioes';
  static const _audios = 'pending_audios';

  static String tabela(TipoFila tipo) => switch (tipo) {
        TipoFila.reporte => _reportes,
        TipoFila.reuniao => _reunioes,
        TipoFila.audio => _audios,
      };

  static Future<void> criar(Database db, int _) async {
    await db.execute('''
      CREATE TABLE $_reportes (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        descricao TEXT NOT NULL,
        foto_url TEXT,
        idempotency_key TEXT NOT NULL,
        mostrar_nome INTEGER NOT NULL DEFAULT 0,
        criado_em INTEGER NOT NULL
      )
    ''');
    await _v3(db);
  }

  static Future<void> atualizar(Database db, int antiga, int _) async {
    if (antiga < 2) {
      await db.execute(
        'ALTER TABLE $_reportes ADD COLUMN mostrar_nome INTEGER NOT NULL DEFAULT 0',
      );
    }
    if (antiga < 3) await _v3(db);
  }

  /// US-18: autor, estado, motivo e foto nos reportes; filas de reuniões e áudio.
  /// A foto (até 5 MB) fica na base; o áudio (até 200 MB) fica num ficheiro.
  static Future<void> _v3(Database db) async {
    for (final coluna in [
      "autor TEXT NOT NULL DEFAULT ''",
      "estado TEXT NOT NULL DEFAULT 'pendente'",
      'motivo TEXT',
      'foto BLOB',
      'foto_nome TEXT',
      'foto_alt TEXT',
    ]) {
      await db.execute('ALTER TABLE $_reportes ADD COLUMN $coluna');
    }
    await db.execute('''
      CREATE TABLE $_reunioes (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        autor TEXT NOT NULL,
        data_hora TEXT NOT NULL,
        local TEXT NOT NULL,
        idempotency_key TEXT NOT NULL,
        estado TEXT NOT NULL DEFAULT 'pendente',
        motivo TEXT,
        criado_em INTEGER NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE $_audios (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        autor TEXT NOT NULL,
        reuniao_id INTEGER NOT NULL,
        ficheiro TEXT NOT NULL,
        nome TEXT NOT NULL,
        tamanho INTEGER NOT NULL,
        estado TEXT NOT NULL DEFAULT 'pendente',
        motivo TEXT,
        criado_em INTEGER NOT NULL
      )
    ''');
  }

  /// Linha da tabela a partir dos [dados] do item.
  static Map<String, Object?> linha(TipoFila tipo, Map<String, dynamic> dados) => switch (tipo) {
        TipoFila.reporte => {
            'descricao': dados['descricao'],
            'idempotency_key': dados['idempotency_key'],
            'mostrar_nome': dados['mostrar_nome'] == true ? 1 : 0,
            'foto': dados['foto'],
            'foto_nome': dados['foto_nome'],
            'foto_alt': dados['foto_alt'],
          },
        TipoFila.reuniao => {
            'data_hora': dados['data_hora'],
            'local': dados['local'],
            'idempotency_key': dados['idempotency_key'],
          },
        TipoFila.audio => {
            'reuniao_id': dados['reuniao_id'],
            'ficheiro': dados['ficheiro'],
            'nome': dados['nome'],
            'tamanho': dados['tamanho'],
          },
      };

  static ItemFila item(TipoFila tipo, Map<String, Object?> l) => ItemFila(
        tipo: tipo,
        id: l['id'] as int,
        autor: l['autor'] as String,
        estado: l['estado'] == 'recusado' ? EstadoItem.recusado : EstadoItem.pendente,
        motivo: l['motivo'] as String?,
        criadoEm: DateTime.fromMillisecondsSinceEpoch(l['criado_em'] as int),
        dados: switch (tipo) {
          TipoFila.reporte => {
              'descricao': l['descricao'],
              'idempotency_key': l['idempotency_key'],
              'mostrar_nome': l['mostrar_nome'] == 1,
              if (l['foto'] != null) ...{
                'foto': Uint8List.fromList(l['foto'] as List<int>),
                'foto_nome': l['foto_nome'],
                'foto_alt': l['foto_alt'],
              },
            },
          TipoFila.reuniao => {
              'data_hora': l['data_hora'],
              'local': l['local'],
              'idempotency_key': l['idempotency_key'],
            },
          TipoFila.audio => {
              'reuniao_id': l['reuniao_id'],
              'ficheiro': l['ficheiro'],
              'nome': l['nome'],
              'tamanho': l['tamanho'],
            },
        },
      );
}

/// A fila no SQLite do telemóvel (`queue.db`). Uma só instância, para a faixa
/// "Por enviar" e o envio verem as mesmas alterações.
class SqliteFilaLocal extends FilaLocal {
  static SqliteFilaLocal? _instancia;
  Future<Database>? _base;

  SqliteFilaLocal._();

  factory SqliteFilaLocal() => _instancia ??= SqliteFilaLocal._();

  /// Para os testes, com uma base aberta pelo `sqflite_common_ffi`.
  @visibleForTesting
  SqliteFilaLocal.comBase(Database db) : _base = Future.value(db);

  /// Aberta no primeiro uso; se a abertura falhar, volta a tentar no seguinte.
  Future<Database> get _db {
    final base = _base ??= _abrir();
    base.then<void>((_) {}, onError: (Object erro) {
      if (identical(_base, base)) _base = null;
    });
    return base;
  }

  static Future<Database> _abrir() async => openDatabase(
        join(await getDatabasesPath(), 'queue.db'),
        version: QueueDb.versao,
        onCreate: QueueDb.criar,
        onUpgrade: QueueDb.atualizar,
      );

  @override
  Future<void> guardar(
    TipoFila tipo, {
    required String autor,
    required Map<String, dynamic> dados,
    DateTime? criadoEm,
  }) async {
    await (await _db).insert(QueueDb.tabela(tipo), {
      ...QueueDb.linha(tipo, dados),
      'autor': autor,
      'estado': 'pendente',
      'criado_em': (criadoEm ?? DateTime.now()).millisecondsSinceEpoch,
    });
    alterou(guardado: true);
  }

  @override
  Future<List<ItemFila>> itens({TipoFila? tipo}) async {
    final db = await _db;
    return [
      for (final t in tipo == null ? TipoFila.values : [tipo])
        for (final l in await db.query(QueueDb.tabela(t), orderBy: 'criado_em ASC, id ASC'))
          QueueDb.item(t, l),
    ];
  }

  @override
  Future<void> recusar(ItemFila item, String motivo) async {
    await (await _db).update(
      QueueDb.tabela(item.tipo),
      {'estado': 'recusado', 'motivo': motivo},
      where: 'id = ?',
      whereArgs: [item.id],
    );
    alterou();
  }

  @override
  Future<void> remover(ItemFila item) async {
    await (await _db).delete(QueueDb.tabela(item.tipo), where: 'id = ?', whereArgs: [item.id]);
    alterou();
  }

  @override
  Future<void> adotar(String autor) async {
    final n = await (await _db).update(
      QueueDb.tabela(TipoFila.reporte),
      {'autor': autor},
      where: "autor = ''",
    );
    if (n > 0) alterou();
  }
}

/// Usada nos testes.
class MemoriaFilaLocal extends FilaLocal {
  final List<ItemFila> _itens = [];
  int _proximoId = 1;

  @override
  Future<void> guardar(
    TipoFila tipo, {
    required String autor,
    required Map<String, dynamic> dados,
    DateTime? criadoEm,
  }) async {
    _itens.add(ItemFila(
      tipo: tipo,
      id: _proximoId++,
      autor: autor,
      estado: EstadoItem.pendente,
      motivo: null,
      criadoEm: criadoEm ?? DateTime.now(),
      dados: Map.of(dados),
    ));
    alterou(guardado: true);
  }

  @override
  Future<List<ItemFila>> itens({TipoFila? tipo}) async => [
        for (final t in tipo == null ? TipoFila.values : [tipo])
          ...(_itens.where((i) => i.tipo == t).toList()
            ..sort((a, b) {
              final porData = a.criadoEm.compareTo(b.criadoEm);
              return porData != 0 ? porData : a.id.compareTo(b.id);
            })),
      ];

  void _trocar(ItemFila item, ItemFila Function(ItemFila) novo) {
    final i = _itens.indexWhere((x) => x.tipo == item.tipo && x.id == item.id);
    if (i >= 0) _itens[i] = novo(_itens[i]);
  }

  @override
  Future<void> recusar(ItemFila item, String motivo) async {
    _trocar(
      item,
      (x) => ItemFila(
        tipo: x.tipo,
        id: x.id,
        autor: x.autor,
        estado: EstadoItem.recusado,
        motivo: motivo,
        criadoEm: x.criadoEm,
        dados: x.dados,
      ),
    );
    alterou();
  }

  @override
  Future<void> remover(ItemFila item) async {
    _itens.removeWhere((x) => x.tipo == item.tipo && x.id == item.id);
    alterou();
  }

  @override
  Future<void> adotar(String autor) async {
    for (final x in List.of(_itens)) {
      if (x.tipo == TipoFila.reporte && x.autor.isEmpty) {
        _trocar(
          x,
          (x) => ItemFila(
            tipo: x.tipo,
            id: x.id,
            autor: autor,
            estado: x.estado,
            motivo: x.motivo,
            criadoEm: x.criadoEm,
            dados: x.dados,
          ),
        );
      }
    }
    alterou();
  }
}
