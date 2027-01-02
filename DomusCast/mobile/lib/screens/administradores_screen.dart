import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import '../local/envio_fila.dart';
import '../local/queue_db.dart';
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
///
/// US-30: cada administrador tem "Remover", com confirmação; o último não pode
/// ser removido.
class AdministradoresScreen extends StatefulWidget {
  final ApiService api;
  final SessaoAdmin sessao;

  /// A credencial deste telemóvel deixou de ser aceite (401).
  final VoidCallback? onAcessoRemovido;

  /// Este administrador removeu-se a si próprio.
  final VoidCallback? onSaiu;

  /// A fila local, para "Sair da gestão" avisar quantos itens por enviar se perdem.
  final FilaLocal? fila;

  const AdministradoresScreen({
    super.key,
    required this.api,
    required this.sessao,
    this.onAcessoRemovido,
    this.onSaiu,
    this.fila,
  });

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

  Future<void> _carregar({bool manterErro = false}) async {
    setState(() {
      _aCarregar = true;
      if (!manterErro) _erro = null;
    });
    try {
      final admins = await widget.api
          .getAdministradores(widget.sessao.condominioId, widget.sessao.credencial);
      if (!mounted) return;
      setState(() {
        _admins = admins;
        _aCarregar = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.statusCode == 401 && widget.onAcessoRemovido != null) {
        widget.onAcessoRemovido!();
        return;
      }
      setState(() {
        _aCarregar = false;
        _erro = 'Não foi possível carregar os administradores. Verifique a ligação.';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _aCarregar = false;
        _erro = 'Não foi possível carregar os administradores. Verifique a ligação.';
      });
    }
  }

  /// US-30: confirmação em baixo do ecrã, como no wireframe.
  Future<bool> _confirmar(Map<String, dynamic> admin) async {
    final eu = admin['eu'] == true;
    final nome = admin['nome'] as String;
    final porEnviar = eu ? await _porEnviar() : 0;
    if (!mounted) return false;
    final ok = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      builder: (ctx) {
        final scheme = Theme.of(ctx).colorScheme;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    eu ? 'Sair da gestão?' : 'Remover $nome?',
                    style: Theme.of(ctx).textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  eu
                      ? 'Vai sair da gestão deste condomínio. Este telemóvel perde '
                          'de imediato o acesso de gestão. Esta ação não se desfaz.'
                      : 'Perde de imediato o acesso de gestão. Esta ação não se desfaz.',
                  style: TextStyle(color: scheme.onSurfaceVariant, height: 1.4),
                ),
                if (porEnviar > 0) ...[
                  const SizedBox(height: 8),
                  Text(
                    porEnviar == 1
                        ? 'Tem 1 item por enviar (reunião ou gravação). Se sair, perde-se.'
                        : 'Tem $porEnviar itens por enviar (reuniões ou gravações). '
                            'Se sair, perdem-se.',
                    style: TextStyle(color: scheme.error, height: 1.4),
                  ),
                ],
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  style: FilledButton.styleFrom(
                    backgroundColor: scheme.error,
                    foregroundColor: scheme.onError,
                  ),
                  child: Text(eu ? 'Sair da gestão' : 'Remover'),
                ),
                const SizedBox(height: 8),
                OutlinedButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('Cancelar'),
                ),
              ],
            ),
          ),
        );
      },
    );
    return ok == true;
  }

  /// Itens na fila desta sessão: depois de sair, já não podem ser enviados.
  Future<int> _porEnviar() async {
    final fila = widget.fila;
    if (fila == null) return 0;
    final autor = SessaoEnvio(credencial: widget.sessao.credencial, administrador: true).autor;
    try {
      return (await fila.itens()).where((i) => i.autor == autor).length;
    } catch (_) {
      return 0;
    }
  }

  Future<void> _remover(Map<String, dynamic> admin) async {
    if (!await _confirmar(admin) || !mounted) return;
    final eu = admin['eu'] == true;
    setState(() => _erro = null);
    try {
      await widget.api.removerAdministrador(admin['id'] as int, widget.sessao.credencial);
      if (!mounted) return;
      if (eu) {
        widget.onSaiu?.call();
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${admin['nome']} já não tem acesso de gestão.')),
      );
      await _carregar();
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.statusCode == 401 && widget.onAcessoRemovido != null) {
        widget.onAcessoRemovido!();
        return;
      }
      setState(() => _erro = switch (e.statusCode) {
            409 => 'Não pode remover o último administrador do condomínio.',
            404 => 'Este administrador já tinha sido removido.',
            _ => 'Não foi possível remover. Tente novamente.',
          });
      if (e.statusCode == 404) await _carregar(manterErro: true);
    } catch (_) {
      if (!mounted) return;
      // A API pode ter removido antes de a ligação cair: a lista mostra o que ficou.
      setState(() => _erro = 'Sem ligação. Não foi possível confirmar a remoção.');
      await _carregar(manterErro: true);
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
                    trailing: TextButton(
                      onPressed: () => _remover(a),
                      style: TextButton.styleFrom(foregroundColor: scheme.error),
                      child: Text(
                        'Remover',
                        semanticsLabel: a['eu'] == true
                            ? 'Sair da gestão, remover-me'
                            : 'Remover ${a['nome']}',
                      ),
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
