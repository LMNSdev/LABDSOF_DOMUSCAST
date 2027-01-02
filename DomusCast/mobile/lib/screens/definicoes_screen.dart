import 'package:flutter/material.dart';

import '../local/estado_reportes.dart';
import '../services/api_service.dart';
import '../services/preferencias.dart';
import '../widgets/anunciar.dart';
import '../widgets/estado_badge.dart';
import 'o_meu_nome_screen.dart';

/// Definições deste telemóvel (engrenagem nos Reportes). A US-16 cria o ecrã com o
/// indicador do prédio; a US-21 acrescenta "O meu nome" e a US-11 as notificações
/// de estado.
class DefinicoesScreen extends StatefulWidget {
  final Preferencias preferencias;

  /// US-21: com os três, o residente vê "O meu nome" e pode corrigi-lo.
  final ApiService? api;
  final String? credencial;
  final String? nome;

  /// US-21: o nome foi corrigido e confirmado pela API.
  final ValueChanged<String>? onNomeAlterado;

  /// US-23: a identidade foi removida pelo administrador (401).
  final VoidCallback? onAcessoRemovido;

  /// US-11: com ele, o residente vê o interruptor "Notificações de estado".
  final NotificacoesEstado? notificacoesEstado;

  const DefinicoesScreen({
    super.key,
    required this.preferencias,
    this.api,
    this.credencial,
    this.nome,
    this.onNomeAlterado,
    this.onAcessoRemovido,
    this.notificacoesEstado,
  });

  @override
  State<DefinicoesScreen> createState() => _DefinicoesScreenState();
}

class _DefinicoesScreenState extends State<DefinicoesScreen> {
  bool? _indicador;
  bool? _notificacoes;
  late String? _nome = widget.nome;

  /// US-21, ecrã 4 do wireframe: a confirmação fica no topo até sair das Definições.
  bool _nomeAtualizado = false;

  static const _confirmacaoNome = 'Nome atualizado.';

  @override
  void initState() {
    super.initState();
    _ler();
  }

  Future<void> _ler() async {
    final ligado = await widget.preferencias.indicadorPredio();
    final notificacoes = await widget.notificacoesEstado?.ligadas();
    if (mounted) {
      setState(() {
        _indicador = ligado;
        _notificacoes = notificacoes;
      });
    }
  }

  /// US-11: desligar pára a tarefa; ligar agenda-a e, se o Android ainda não
  /// autoriza, pede a autorização.
  Future<void> _mudarNotificacoes(NotificacoesEstado notificacoes, bool ligadas) async {
    setState(() => _notificacoes = ligadas);
    try {
      await notificacoes.definir(ligadas);
    } catch (_) {
      if (!mounted) return;
      setState(() => _notificacoes = !ligadas);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Não foi possível guardar a definição.')),
      );
    }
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

  Future<void> _abrirNome(ApiService api, String credencial, String nome) async {
    final novo = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) => OMeuNomeScreen(
          api: api,
          credencial: credencial,
          nome: nome,
          onAcessoRemovido: widget.onAcessoRemovido,
        ),
      ),
    );
    if (novo == null || !mounted) return;
    setState(() {
      _nome = novo;
      _nomeAtualizado = true;
    });
    widget.onNomeAlterado?.call(novo);
    anunciar(context, _confirmacaoNome);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final indicador = _indicador;
    final notificacoes = widget.notificacoesEstado;
    final notificacoesLigadas = _notificacoes;
    final api = widget.api;
    final credencial = widget.credencial;
    final nome = _nome;
    final confirmacao = EstadoBadge.estilo('resolvido');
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
                if (_nomeAtualizado) ...[
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: confirmacao.bg,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(_confirmacaoNome, style: TextStyle(color: confirmacao.fg)),
                  ),
                  const SizedBox(height: 12),
                ],
                if (api != null && credencial != null && nome != null) ...[
                  Card(
                    margin: EdgeInsets.zero,
                    child: ListTile(
                      title: const Text('O meu nome'),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 140),
                            child: Text(
                              nome,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: Colors.grey.shade700),
                            ),
                          ),
                          const Icon(Icons.chevron_right),
                        ],
                      ),
                      onTap: () => _abrirNome(api, credencial, nome),
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                if (notificacoes != null && notificacoesLigadas != null) ...[
                  Card(
                    margin: EdgeInsets.zero,
                    child: SwitchListTile(
                      title: const Text('Notificações de estado'),
                      subtitle: const Text('Quando um reporte seu muda de estado.'),
                      value: notificacoesLigadas,
                      onChanged: (v) => _mudarNotificacoes(notificacoes, v),
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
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
