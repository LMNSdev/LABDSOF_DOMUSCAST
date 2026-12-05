import 'package:flutter/material.dart';

import '../services/api_service.dart';
import '../services/sessao_residente.dart';
import 'ler_qr_screen.dart';

/// US-23: o administrador removeu a identidade deste telemóvel.
///
/// A app já apagou a credencial guardada. US-18: os itens por enviar desta
/// identidade ficam recusados na fila local ([itensGuardados]) e não são
/// enviados com outra identidade.
class AcessoRemovidoScreen extends StatelessWidget {
  final ApiService api;
  final SessaoResidenteStore store;
  final int itensGuardados;

  const AcessoRemovidoScreen({
    super.key,
    required this.api,
    required this.store,
    this.itensGuardados = 0,
  });

  String get _textoItens => itensGuardados == 1
      ? '1 item por enviar ficou guardado neste telemóvel. '
          'Não é enviado com outra identidade.'
      : '$itensGuardados itens por enviar ficaram guardados neste telemóvel. '
          'Não são enviados com outra identidade.';

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('DomusCast'), automaticallyImplyLeading: false),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                CircleAvatar(
                  radius: 44,
                  backgroundColor: scheme.errorContainer,
                  foregroundColor: scheme.error,
                  child: const Icon(Icons.error_outline, size: 44),
                ),
                const SizedBox(height: 20),
                Text(
                  'O seu acesso foi removido',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                ),
                const SizedBox(height: 16),
                Text(
                  'O administrador removeu o acesso deste telemóvel. '
                  'Se ainda vive no prédio, peça-lhe um novo QR code.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 16, height: 1.5, color: scheme.onSurfaceVariant),
                ),
                if (itensGuardados > 0) ...[
                  const SizedBox(height: 12),
                  Text(
                    _textoItens,
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 16, height: 1.5, color: scheme.onSurfaceVariant),
                  ),
                ],
                const SizedBox(height: 28),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => LerQrScreen(api: api, store: store),
                    )),
                    icon: const Icon(Icons.qr_code_scanner),
                    label: const Text('Ler QR code'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
