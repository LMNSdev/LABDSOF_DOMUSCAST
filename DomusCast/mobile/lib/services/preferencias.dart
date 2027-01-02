import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// US-16: preferências que só afetam este telemóvel.
abstract class Preferencias {
  /// O indicador de progresso do prédio no topo dos Reportes. Ligado por omissão.
  Future<bool> indicadorPredio();
  Future<void> definirIndicadorPredio(bool ligado);

  /// US-11: notificações de mudança de estado dos reportes. Ligadas por omissão.
  Future<bool> notificacoesEstado();
  Future<void> definirNotificacoesEstado(bool ligado);

  /// US-11: se a app já perguntou, depois do primeiro reporte, se o residente quer
  /// ser avisado (só se pergunta uma vez).
  Future<bool> notificacoesEstadoExplicadas();
  Future<void> marcarNotificacoesEstadoExplicadas();
}

/// Guarda as preferências no armazenamento seguro que a app já usa para a sessão,
/// sem uma dependência nova só para um interruptor.
class SeguraPreferencias implements Preferencias {
  static const _chaveIndicador = 'preferencia_indicador_predio';
  static const _chaveNotificacoes = 'preferencia_notificacoes_estado';
  static const _chaveExplicadas = 'notificacoes_estado_explicadas';
  final FlutterSecureStorage _storage;

  SeguraPreferencias([FlutterSecureStorage? storage])
      : _storage = storage ?? const FlutterSecureStorage();

  @override
  Future<bool> indicadorPredio() async {
    try {
      return await _storage.read(key: _chaveIndicador) != 'desligado';
    } catch (_) {
      // Sem armazenamento seguro (ex.: testes): o indicador fica desligado e a app
      // não faz o pedido.
      return false;
    }
  }

  @override
  Future<void> definirIndicadorPredio(bool ligado) =>
      _storage.write(key: _chaveIndicador, value: ligado ? 'ligado' : 'desligado');

  @override
  Future<bool> notificacoesEstado() async {
    try {
      return await _storage.read(key: _chaveNotificacoes) != 'desligado';
    } catch (_) {
      // Sem armazenamento seguro, também não há onde guardar os estados conhecidos.
      return false;
    }
  }

  @override
  Future<void> definirNotificacoesEstado(bool ligado) =>
      _storage.write(key: _chaveNotificacoes, value: ligado ? 'ligado' : 'desligado');

  @override
  Future<bool> notificacoesEstadoExplicadas() async {
    try {
      return await _storage.read(key: _chaveExplicadas) != null;
    } catch (_) {
      return true;
    }
  }

  @override
  Future<void> marcarNotificacoesEstadoExplicadas() =>
      _storage.write(key: _chaveExplicadas, value: '1');
}

/// Usado nos testes.
class MemoriaPreferencias implements Preferencias {
  bool indicador;
  bool notificacoes;
  bool explicadas;

  MemoriaPreferencias({this.indicador = true, this.notificacoes = true, this.explicadas = false});

  @override
  Future<bool> indicadorPredio() async => indicador;

  @override
  Future<void> definirIndicadorPredio(bool ligado) async => indicador = ligado;

  @override
  Future<bool> notificacoesEstado() async => notificacoes;

  @override
  Future<void> definirNotificacoesEstado(bool ligado) async => notificacoes = ligado;

  @override
  Future<bool> notificacoesEstadoExplicadas() async => explicadas;

  @override
  Future<void> marcarNotificacoesEstadoExplicadas() async => explicadas = true;
}
