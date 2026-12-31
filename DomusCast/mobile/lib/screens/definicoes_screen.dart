import 'package:flutter/material.dart';

import '../services/preferencias.dart';

/// Definições deste telemóvel (engrenagem nos Reportes). A US-16 cria o ecrã com o
/// indicador do prédio; a US-11 e a US-21 acrescentam as suas linhas.
class DefinicoesScreen extends StatefulWidget {
  final Preferencias preferencias;

  const DefinicoesScreen({super.key, required this.preferencias});

  @override
  State<DefinicoesScreen> createState() => _DefinicoesScreenState();
}

class _DefinicoesScreenState extends State<DefinicoesScreen> {
  bool? _indicador;

  @override
  void initState() {
    super.initState();
    _ler();
  }

  Future<void> _ler() async {
    final ligado = await widget.preferencias.indicadorPredio();
    if (mounted) setState(() => _indicador = ligado);
  }

  Future<void> _mudarIndicador(bool ligado) async {
    setState(() => _indicador = ligado);
    try {
      await widget.preferencias.definirIndicadorPredio(ligado);
    } catch (_) {
      if (!mounted) return;
      setState(() => _indicador = !ligado);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Não foi possível guardar a definição.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final indicador = _indicador;
    return Scaffold(
      backgroundColor: const Color(0xFFF5F5F5),
      appBar: AppBar(
        backgroundColor: scheme.primary,
        foregroundColor: scheme.onPrimary,
        elevation: 0,
        title: const Text('Definições', style: TextStyle(fontWeight: FontWeight.bold)),
      ),
      body: indicador == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Card(
                  margin: EdgeInsets.zero,
                  child: SwitchListTile(
                    title: const Text('Indicador do prédio'),
                    subtitle: const Text('Só afeta este telemóvel.'),
                    value: indicador,
                    onChanged: _mudarIndicador,
                  ),
                ),
              ],
            ),
    );
  }
}
