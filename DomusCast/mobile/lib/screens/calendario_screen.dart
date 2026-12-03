import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import '../services/api_service.dart';

/// US-29: link para subscrever o calendário do condomínio numa app de calendário.
///
/// O administrador abre-o no separador Condomínio e pode regenerar o link; o
/// residente abre-o no separador Reuniões, sem "Regenerar link". A app não abre
/// o `webcal://`, porque a app do Google Calendar para Android não subscreve
/// por URL: mostra o link, com Copiar e Partilhar, e como subscrever em cada app.
///
/// O condomínio vem da credencial (`GET /calendario`), por isso as sessões de
/// residente criadas antes da US-29 também obtêm o link.
class CalendarioScreen extends StatefulWidget {
  final ApiService api;
  final String credencial;
  final bool podeRegenerar;

  /// Residente removido pelo administrador (US-23): a API responde 401 e a app
  /// mostra o aviso de acesso removido, como nos Reportes.
  final VoidCallback? onAcessoRemovido;

  const CalendarioScreen({
    super.key,
    required this.api,
    required this.credencial,
    this.podeRegenerar = false,
    this.onAcessoRemovido,
  });

  @override
  State<CalendarioScreen> createState() => _CalendarioScreenState();
}

const kMensagemErroLink = 'Não foi possível obter o link do calendário. Verifique a ligação.';
const kMensagemErroRegenerar = 'Não foi possível regenerar o link. O link atual continua válido.';
const kMensagemRegenerado = 'Link regenerado. Partilhe o novo link com os residentes.';
const kMensagemSessaoInvalida = 'A sua sessão já não é válida. Volte a entrar na app.';

/// O texto partilhado é só o link: as apps que subscrevem calendários (ex.: ICSx⁵
/// no Android) rejeitam o que não for um endereço. A explicação vai no título da
/// folha de partilha e no assunto (para o e-mail).
ShareParams paramsPartilhaCalendario(String link) => ShareParams(
      text: link,
      title: 'Calendário das assembleias do condomínio',
      subject: 'DomusCast: calendário do condomínio',
    );

class _CalendarioScreenState extends State<CalendarioScreen> {
  String? _link;
  bool _aCarregar = true;
  bool _aRegenerar = false;
  String? _erro;
  bool _regenerado = false;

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
      final link = await widget.api.getLinkCalendario(widget.credencial);
      if (!mounted) return;
      setState(() {
        _link = link;
        _aCarregar = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      final aoRemover = widget.onAcessoRemovido;
      if (e.statusCode == 401 && aoRemover != null) {
        aoRemover();
        return;
      }
      setState(() {
        // Sem credencial válida, "Tentar novamente" não resolve.
        _erro = e.statusCode == 401 ? kMensagemSessaoInvalida : kMensagemErroLink;
        _aCarregar = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _erro = kMensagemErroLink;
        _aCarregar = false;
      });
    }
  }

  Future<void> _copiar() async {
    await Clipboard.setData(ClipboardData(text: _link!));
    _mensagem('Link copiado.');
  }

  Future<void> _partilhar() async {
    await SharePlus.instance.share(paramsPartilhaCalendario(_link!));
  }

  Future<void> _regenerar() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Regenerar o link do calendário?'),
        content: const Text(
          'O link atual deixa de funcionar. Quem já subscreveu deixa de receber as '
          'reuniões até subscrever o novo link.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: Theme.of(ctx).colorScheme.error),
            child: const Text('Regenerar'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _aRegenerar = true);
    try {
      final link = await widget.api.regenerarLinkCalendario(widget.credencial);
      if (!mounted) return;
      setState(() {
        _link = link;
        _regenerado = true;
      });
    } catch (_) {
      _mensagem(kMensagemErroRegenerar);
    } finally {
      if (mounted) setState(() => _aRegenerar = false);
    }
  }

  void _mensagem(String texto) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(texto)));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Calendário do condomínio')),
      body: SafeArea(child: _corpo(context)),
    );
  }

  Widget _corpo(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final muted = scheme.onSurfaceVariant;

    if (_aCarregar) return const Center(child: CircularProgressIndicator());

    if (_erro != null) {
      return ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Semantics(
            liveRegion: true,
            child: Card(
              margin: EdgeInsets.zero,
              color: scheme.errorContainer,
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Text(_erro!, style: TextStyle(color: scheme.onErrorContainer)),
              ),
            ),
          ),
          if (_erro != kMensagemSessaoInvalida) ...[
            const SizedBox(height: 16),
            FilledButton(onPressed: _carregar, child: const Text('Tentar novamente')),
          ],
        ],
      );
    }

    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              if (_regenerado) ...[
                Semantics(
                  liveRegion: true,
                  child: const Card(
                    margin: EdgeInsets.zero,
                    color: Color(0xFF1C6B2C),
                    child: Padding(
                      padding: EdgeInsets.all(14),
                      child: Text(kMensagemRegenerado, style: TextStyle(color: Colors.white)),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
              ],
              Text(
                'Subscreva este link na sua app de calendário para ver as assembleias '
                'do condomínio.',
                style: TextStyle(color: muted),
              ),
              const SizedBox(height: 12),
              Semantics(
                label: 'Link do calendário',
                child: Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: const Color(0xFFC6CFDF)),
                  ),
                  child: SelectableText(
                    _link!,
                    style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _copiar,
                      icon: const Icon(Icons.copy),
                      label: const Text('Copiar'),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: _partilhar,
                      icon: const Icon(Icons.share),
                      label: const Text('Partilhar'),
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 14),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              const _ComoSubscrever(),
              const SizedBox(height: 12),
              Text(
                'As apps de calendário só vão buscar as alterações de tempos a tempos: '
                'uma reunião nova pode demorar até um dia a aparecer (no Google Calendar, '
                'por exemplo).',
                style: TextStyle(color: muted, fontSize: 13),
              ),
            ],
          ),
        ),
        if (widget.podeRegenerar)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
            child: SizedBox(
              width: double.infinity,
              child: OutlinedButton(
                onPressed: _aRegenerar ? null : _regenerar,
                style: OutlinedButton.styleFrom(
                  foregroundColor: scheme.error,
                  side: BorderSide(color: scheme.error, width: 1.5),
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                child: _aRegenerar
                    ? const SizedBox(
                        height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Text('Regenerar link'),
              ),
            ),
          ),
      ],
    );
  }
}

class _ComoSubscrever extends StatelessWidget {
  const _ComoSubscrever();

  @override
  Widget build(BuildContext context) {
    const negrito = TextStyle(fontWeight: FontWeight.w600);
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    Widget passo(String app, String como) => Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text.rich(
            TextSpan(children: [TextSpan(text: '$app: ', style: negrito), TextSpan(text: como)]),
            style: TextStyle(color: muted),
          ),
        );
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              header: true,
              child: const Text('Como subscrever', style: TextStyle(fontWeight: FontWeight.w700)),
            ),
            passo('Google Calendar',
                'no computador, em calendar.google.com, Outros calendários > A partir do URL.'),
            passo('Apple', 'Definições > Calendário > Contas > Adicionar conta > Outra > '
                'Adicionar calendário subscrito.'),
            passo('Outlook', 'Adicionar calendário > Subscrever da Web.'),
          ],
        ),
      ),
    );
  }
}
