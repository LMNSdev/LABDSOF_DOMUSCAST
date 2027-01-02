import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import '../services/api_service.dart';
import '../services/sessao_admin.dart';

/// Máximo de administradores por condomínio (US-19), o mesmo da API.
const kMaxAdministradores = 5;

String _data(String iso) {
  final d = DateTime.parse(iso).toLocal();
  String dois(int v) => v.toString().padLeft(2, '0');
  return '${dois(d.day)}/${dois(d.month)}/${d.year}';
}

/// "K7QM2XPA" -> "K7QM 2XPA": em dois grupos de 4, para ditar ou escrever à mão.
String formatarCodigoConvite(String codigo) =>
    codigo.length == 8 ? '${codigo.substring(0, 4)} ${codigo.substring(4)}' : codigo;

/// "às 18:40 de 05/12/2026", na hora do telemóvel.
String formatarValidade(String iso) {
  final d = DateTime.parse(iso).toLocal();
  String dois(int v) => v.toString().padLeft(2, '0');
  return '${dois(d.day)}/${dois(d.month)}/${d.year} às ${dois(d.hour)}:${dois(d.minute)}';
}

/// US-19: Condomínio > Administradores. Lista quem gere o condomínio e gera
/// o código de convite para outro administrador.
class AdministradoresScreen extends StatefulWidget {
  final ApiService api;
  final SessaoAdmin sessao;

  const AdministradoresScreen({super.key, required this.api, required this.sessao});

  @override
  State<AdministradoresScreen> createState() => _AdministradoresScreenState();
}

class _AdministradoresScreenState extends State<AdministradoresScreen> {
  List<Map<String, dynamic>> _admins = [];
  bool _aCarregar = true;
  bool _aConvidar = false;
  String? _erro;

  @override
  void initState() {
    super.initState();
    _carregar();
  }

  Future<void> _carregar() async {
    setState(() {
      _aCarregar = true;
      _erro = null;
    });
    try {
      final admins = await widget.api
          .getAdministradores(widget.sessao.condominioId, widget.sessao.credencial);
      if (!mounted) return;
      setState(() {
        _admins = admins;
        _aCarregar = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _aCarregar = false;
        _erro = 'Não foi possível carregar os administradores. Verifique a ligação.';
      });
    }
  }

  Future<void> _convidar() async {
    setState(() {
      _aConvidar = true;
      _erro = null;
    });
    try {
      final convite = await widget.api
          .criarConviteAdmin(widget.sessao.condominioId, widget.sessao.credencial);
      if (!mounted) return;
      await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => ConviteAdminScreen(
          codigo: convite['codigo'] as String,
          expiraEm: convite['expira_em'] as String,
          nomeCondominio: widget.sessao.nomeCondominio,
        ),
      ));
      // Quem recebeu o código pode já ter entrado enquanto o ecrã estava aberto.
      if (mounted) await _carregar();
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _erro = e.codigo == 'limite_administradores'
          ? 'O condomínio já tem $kMaxAdministradores administradores.'
          : 'Não foi possível gerar o convite. Tente novamente.');
    } catch (_) {
      if (!mounted) return;
      setState(() => _erro = 'Sem ligação. O convite não foi gerado.');
    } finally {
      if (mounted) setState(() => _aConvidar = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final cheio = _admins.length >= kMaxAdministradores;
    return Scaffold(
      appBar: AppBar(title: const Text('Administradores')),
      body: RefreshIndicator(
        onRefresh: _carregar,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (_erro != null) ...[
              Semantics(
                liveRegion: true,
                child: Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: scheme.errorContainer,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(_erro!, style: TextStyle(color: scheme.onErrorContainer)),
                ),
              ),
              const SizedBox(height: 12),
            ],
            if (_aCarregar)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator()),
              )
            else
              for (final a in _admins)
                Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  child: ListTile(
                    title: Text(
                      a['nome'] as String,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    subtitle: Text(
                      'Desde ${_data(a['criado_em'] as String)}'
                      '${a['eu'] == true ? ' (você)' : ''}',
                    ),
                  ),
                ),
            const SizedBox(height: 8),
            FilledButton.icon(
              onPressed: _aCarregar || _aConvidar || cheio ? null : _convidar,
              icon: _aConvidar
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : const Icon(Icons.person_add_alt_1),
              label: const Text('Convidar administrador'),
            ),
            const SizedBox(height: 8),
            Text(
              cheio
                  ? 'O condomínio já tem $kMaxAdministradores administradores, o máximo.'
                  : 'Máximo de $kMaxAdministradores administradores.',
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}

/// US-19: o código acabado de gerar. Só aparece aqui: a API guarda o hash.
class ConviteAdminScreen extends StatelessWidget {
  final String codigo;
  final String expiraEm;
  final String nomeCondominio;

  const ConviteAdminScreen({
    super.key,
    required this.codigo,
    required this.expiraEm,
    required this.nomeCondominio,
  });

  Future<void> _partilhar() => SharePlus.instance.share(ShareParams(
        text: 'Convite para administrar o condomínio $nomeCondominio na app DomusCast. '
            'Na app, escolha "Tenho um código de convite" e use o código '
            '${formatarCodigoConvite(codigo)}. Válido até ${formatarValidade(expiraEm)}, '
            'só pode ser usado uma vez.',
        subject: 'DomusCast: convite de administrador',
      ));

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final formatado = formatarCodigoConvite(codigo);
    return Scaffold(
      appBar: AppBar(title: const Text('Convite')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Card(
              margin: EdgeInsets.zero,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 16),
                child: Column(
                  children: [
                    Text('Código de convite', style: TextStyle(color: scheme.onSurfaceVariant)),
                    const SizedBox(height: 4),
                    // O leitor de ecrã soletra o código, carácter a carácter.
                    Semantics(
                      label: 'Código ${codigo.split('').join(' ')}',
                      excludeSemantics: true,
                      child: SelectableText(
                        formatado,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 34,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 2,
                          color: scheme.primary,
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Válido até ${formatarValidade(expiraEm)}. '
                      'Só pode ser usado uma vez.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: _partilhar,
              icon: const Icon(Icons.share),
              label: const Text('Partilhar código'),
            ),
            const SizedBox(height: 16),
            Text(
              'Quem usar este código passa a poder gerir o condomínio. '
              'Envie-o só a quem confia. Depois de sair deste ecrã, o código '
              'não volta a aparecer.',
              style: TextStyle(color: scheme.onSurfaceVariant, height: 1.4),
            ),
          ],
        ),
      ),
    );
  }
}
