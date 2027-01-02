import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// US-16: preferências que só afetam este telemóvel.
abstract class Preferencias {
  /// O indicador de progresso do prédio no topo dos Reportes. Ligado por omissão.
  Future<bool> indicadorPredio();
  Future<void> definirIndicadorPredio(bool ligado);
}

/// Guarda as preferências no armazenamento seguro que a app já usa para a sessão,
/// sem uma dependência nova só para um interruptor.
class SeguraPreferencias implements Preferencias {
  static const _chaveIndicador = 'preferencia_indicador_predio';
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
}

/// Usado nos testes.
class MemoriaPreferencias implements Preferencias {
  bool indicador;

  MemoriaPreferencias({this.indicador = true});

  @override
  Future<bool> indicadorPredio() async => indicador;

  @override
  Future<void> definirIndicadorPredio(bool ligado) async => indicador = ligado;
}
