import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';

/// Uma lista de reportes guardada e quando foi recebida da API.
typedef ListaGuardada = ({List<Map<String, dynamic>> reportes, DateTime recebidaEm});

/// US-18 (ecrã 3): a última lista de `GET /reportes` recebida, para a mostrar
/// quando a API não responde, como a US-28 faz para as reuniões.
///
/// A chave é a sessão (`SessaoEnvio.autor`) e os filtros, que a API aplica: o
/// administrador vê o nome e a fração de cada autor e o residente não (US-09), por
/// isso a lista de uma sessão nunca aparece a outra no mesmo telemóvel. Só texto:
/// as fotos e o histórico não são guardados.
///
/// A cache é só uma alternativa: nunca lança erros. Se o armazenamento local
/// falhar, [guardar] e [apagarSessao] não fazem nada e [ler] devolve `null`.
///
/// US-32: a lista sem filtros traz todos os reportes que a sessão pode ver. Ao
/// guardá-la, os que já não estão nela (ocultados) saem também das listas dos
/// outros filtros, para não continuarem no telemóvel.
abstract class CacheReportes {
  Future<void> guardar(String sessao, String filtro, String? estado,
      List<Map<String, dynamic>> reportes, DateTime recebidaEm);

  /// `null` se esta sessão nunca recebeu a lista com estes filtros.
  Future<ListaGuardada?> ler(String sessao, String filtro, String? estado);

  /// A identidade foi removida (401): deixa de ter acesso aos reportes.
  Future<void> apagarSessao(String sessao);

  /// US-32: tira um reporte que deixou de estar disponível de todas as listas da sessão.
  Future<void> retirar(String sessao, int reporteId);
}

class SqliteCacheReportes implements CacheReportes {
  static const versao = 1;
  static Future<Database>? _partilhada;
  final Future<Database>? _base;

  SqliteCacheReportes() : _base = null;

  @visibleForTesting
  SqliteCacheReportes.comBase(Database db) : _base = Future.value(db);

  static Future<void> criar(Database db, int _) => db.execute('''
        CREATE TABLE ultima_lista (
          sessao TEXT NOT NULL,
          filtro TEXT NOT NULL,
          estado TEXT NOT NULL,
          json TEXT NOT NULL,
          recebida_em INTEGER NOT NULL,
          PRIMARY KEY (sessao, filtro, estado)
        )
      ''');

  Future<Database> get _db => _base ?? (_partilhada ??= _abrir());

  static Future<Database> _abrir() async {
    try {
      return await openDatabase(
        join(await getDatabasesPath(), 'reportes.db'),
        version: versao,
        onCreate: criar,
      );
    } catch (_) {
      _partilhada = null;
      rethrow;
    }
  }

  @override
  Future<void> guardar(String sessao, String filtro, String? estado,
      List<Map<String, dynamic>> reportes, DateTime recebidaEm) async {
    try {
      await (await _db).transaction((txn) async {
        await txn.insert(
          'ultima_lista',
          {
            'sessao': sessao,
            'filtro': filtro,
            'estado': estado ?? '',
            'json': jsonEncode(reportes),
            'recebida_em': recebidaEm.millisecondsSinceEpoch,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        if (filtro != 'todos' || estado != null) return;
        final ids = {for (final r in reportes) r['id']};
        await _filtrar(txn, sessao, (r) => ids.contains(r['id']));
      });
    } catch (_) {
      return;
    }
  }

  @override
  Future<void> retirar(String sessao, int reporteId) async {
    try {
      await (await _db).transaction((txn) => _filtrar(txn, sessao, (r) => r['id'] != reporteId));
    } catch (_) {
      return;
    }
  }

  /// Deixa nas listas da sessão só os reportes que passam em [manter].
  Future<void> _filtrar(
      Transaction txn, String sessao, bool Function(Map<String, dynamic>) manter) async {
    final linhas = await txn.query('ultima_lista', where: 'sessao = ?', whereArgs: [sessao]);
    for (final l in linhas) {
      final lista = (jsonDecode(l['json'] as String) as List<dynamic>).cast<Map<String, dynamic>>();
      final filtrada = lista.where(manter).toList();
      if (filtrada.length == lista.length) continue;
      await txn.update(
        'ultima_lista',
        {'json': jsonEncode(filtrada)},
        where: 'sessao = ? AND filtro = ? AND estado = ?',
        whereArgs: [sessao, l['filtro'], l['estado']],
      );
    }
  }

  @override
  Future<ListaGuardada?> ler(String sessao, String filtro, String? estado) async {
    try {
      final linhas = await (await _db).query(
        'ultima_lista',
        where: 'sessao = ? AND filtro = ? AND estado = ?',
        whereArgs: [sessao, filtro, estado ?? ''],
      );
      if (linhas.isEmpty) return null;
      final l = linhas.single;
      return (
        reportes: (jsonDecode(l['json'] as String) as List<dynamic>).cast<Map<String, dynamic>>(),
        recebidaEm: DateTime.fromMillisecondsSinceEpoch(l['recebida_em'] as int),
      );
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> apagarSessao(String sessao) async {
    try {
      await (await _db).delete('ultima_lista', where: 'sessao = ?', whereArgs: [sessao]);
    } catch (_) {
      return;
    }
  }
}

/// Usada nos testes.
class MemoriaCacheReportes implements CacheReportes {
  final Map<String, ListaGuardada> _listas = {};

  String _chave(String sessao, String filtro, String? estado) => '$sessao|$filtro|${estado ?? ''}';

  @override
  Future<void> guardar(String sessao, String filtro, String? estado,
          List<Map<String, dynamic>> reportes, DateTime recebidaEm) async {
    _listas[_chave(sessao, filtro, estado)] =
        (reportes: List.of(reportes), recebidaEm: recebidaEm);
    if (filtro != 'todos' || estado != null) return;
    final ids = {for (final r in reportes) r['id']};
    _filtrar(sessao, (r) => ids.contains(r['id']));
  }

  @override
  Future<void> retirar(String sessao, int reporteId) async =>
      _filtrar(sessao, (r) => r['id'] != reporteId);

  void _filtrar(String sessao, bool Function(Map<String, dynamic>) manter) =>
      _listas.updateAll((chave, l) => chave.startsWith('$sessao|')
          ? (reportes: l.reportes.where(manter).toList(), recebidaEm: l.recebidaEm)
          : l);

  @override
  Future<ListaGuardada?> ler(String sessao, String filtro, String? estado) async =>
      _listas[_chave(sessao, filtro, estado)];

  @override
  Future<void> apagarSessao(String sessao) async =>
      _listas.removeWhere((chave, _) => chave.startsWith('$sessao|'));
}
