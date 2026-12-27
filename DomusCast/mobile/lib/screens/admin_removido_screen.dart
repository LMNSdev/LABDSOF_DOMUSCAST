import 'package:flutter/material.dart';

import '../services/api_service.dart';
import 'landing_screen.dart';

/// US-30: a API deixou de aceitar a credencial de administrador deste telemóvel.
///
/// A app já apagou a credencial guardada. Com [saiu], foi o próprio administrador
/// que deixou a gestão; sem ele, outro administrador removeu-o.
class AdminRemovidoScreen extends StatelessWidget {
  final ApiService api;
  final bool saiu;

  const AdminRemovidoScreen({super.key, required this.api, this.saiu = false});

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
                  backgroundColor: saiu ? scheme.primaryContainer : scheme.errorContainer,
                  foregroundColor: saiu ? scheme.primary : scheme.error,
                  child: Icon(saiu ? Icons.logout : Icons.error_outline, size: 44),
                ),
                const SizedBox(height: 20),
                Semantics(
                  liveRegion: true,
                  child: Text(
                    saiu
                        ? 'Saiu da gestão deste condomínio'
                        : 'O seu acesso de administrador foi removido',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  saiu
                      ? 'Este telemóvel deixou de ter acesso de gestão.'
                      : 'Outro administrador removeu o acesso de gestão deste telemóvel.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 16, height: 1.5, color: scheme.onSurfaceVariant),
                ),
                const SizedBox(height: 28),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: () => Navigator.of(context).pushAndRemoveUntil(
                      MaterialPageRoute<void>(builder: (_) => LandingScreen(api: api)),
                      (_) => false,
                    ),
                    child: const Text('Voltar ao início'),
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
