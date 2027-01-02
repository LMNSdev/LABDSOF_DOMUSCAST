import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../services/api_service.dart';
import '../theme.dart';
import '../widgets/anunciar.dart';
import '../widgets/estado_badge.dart';
import 'novo_aviso_screen.dart';

/// Separador "Avisos" (US-06): o quadro com os avisos ativos e o histórico com os
/// arquivados, os dois do mais recente para o mais antigo. Um aviso ligado a um
/// reporte (US-14) tem a etiqueta «Risco», o local e o número do reporte.
///
/// O administrador ([podeGerir]) também publica e arquiva. Um 401 ao residente
/// chama [onAcessoRemovido] (US-23).
class AvisosScreen extends StatefulWidget {
  final ApiService api;
  final String? credencial;
  final bool podeGerir;
  final VoidCallback? onAcessoRemovido;

  /// Se o separador está visível; nulo fora do ecrã principal (sempre visível).
  final ValueListenable<bool>? ativo;

  const AvisosScreen({
    super.key,
    required this.api,
    this.credencial,
    this.podeGerir = false,
    this.onAcessoRemovido,
    this.ativo,
  });

  @override
  State<AvisosScreen> createState() => _AvisosScreenState();
}

/// Com o separador visível, o quadro volta a ser pedido com este intervalo.
const kIntervaloAvisos = Duration(seconds: 30);

class _AvisosScreenState extends State<AvisosScreen> with WidgetsBindingObserver {
  /// Nulo enquanto a lista escolhida ainda não chegou da API.
  List<Map<String, dynamic>>? _avisos;
  bool _historico = false;
  String? _erro;

  /// Depois de «Tentar novamente», o erro é anunciado à parte (ver [anunciar]).
  bool _repetido = false;

  /// A última atualização falhou e a lista no ecrã pode já não ser a atual.
  bool _desatualizada = false;

  /// Número do último pedido: a resposta de um pedido anterior (outra lista, ou
  /// feito antes de publicar ou arquivar) é ignorada.
  int _pedido = 0;

  /// Avisos com o pedido de arquivar em curso.
  final _aArquivar = <int>{};

  /// O que ficou por publicar no formulário, para não se perder ao sair dele.
  final _rascunho = RascunhoAviso();
  Timer? _timer;
  bool _emPrimeiroPlano = true;

  bool get _visivel => _emPrimeiroPlano && (widget.ativo?.value ?? true);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.ativo?.addListener(_aoMudarVisibilidade);
    _aoMudarVisibilidade();
  }

  @override
  void dispose() {
    _timer?.cancel();
    widget.ativo?.removeListener(_aoMudarVisibilidade);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final antes = _emPrimeiroPlano;
    if (state == AppLifecycleState.paused) _emPrimeiroPlano = false;
    if (state == AppLifecycleState.resumed) _emPrimeiroPlano = true;
    if (antes != _emPrimeiroPlano) _aoMudarVisibilidade();
  }

  void _aoMudarVisibilidade() {
    _timer?.cancel();
    setState(() {});
    if (!_visivel) return;
    _timer = Timer.periodic(kIntervaloAvisos, (_) => _carregar());
    _carregar();
  }

  Future<void> _carregar() async {
    final pedido = ++_pedido;
    try {
      final avisos = await widget.api.getAvisos(widget.credencial ?? '', arquivados: _historico);
      if (!mounted || pedido != _pedido) return;
      setState(() {
        _avisos = avisos;
        _erro = null;
        _repetido = false;
        _desatualizada = false;
      });
    } catch (e) {
      if (!mounted || pedido != _pedido) return;
      if (e is ApiException && e.statusCode == 401) {
        final aoRemover = widget.onAcessoRemovido;
        if (aoRemover != null) return aoRemover();
        setState(() {
          _avisos = null;
          _erro = 'A sua sessão já não é válida.';
        });
        return;
      }
      // Sem lista, o erro ocupa o ecrã; com lista, ela fica com um aviso no topo.
      setState(() {
        _desatualizada = _avisos != null;
        _erro = _avisos != null
            ? null
            : 'Não foi possível carregar os avisos. Verifique a ligação e tente novamente.';
      });
    }
  }

  Future<void> _tentarNovamente() async {
    setState(() {
      _erro = null;
      _repetido = true;
    });
    await _carregar();
    if (!mounted) return;
    if (_erro case final erro?) anunciar(context, erro);
  }

  void _escolherLista(bool historico) {
    if (historico == _historico) return;
    setState(() {
      _historico = historico;
      _repetido = false;
      _avisos = null;
      _erro = null;
      _desatualizada = false;
    });
    _carregar();
  }

  void _mensagem(String texto) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(texto), duration: const Duration(seconds: 6)));
  }

  Future<void> _publicar() async {
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    final publicado = await Navigator.of(context).push<Map<String, dynamic>>(
      MaterialPageRoute(
        builder: (_) => NovoAvisoScreen(
          api: widget.api,
          credencial: widget.credencial ?? '',
          rascunho: _rascunho,
        ),
      ),
    );
    if (!mounted) return;
    if (publicado != null) {
      setState(() => _avisos = [publicado, ...?_avisos]);
      _mensagem('Aviso publicado. Todos os residentes o podem ver.');
    }
    // Mesmo sem confirmação, o aviso pode ter ficado publicado.
    await _carregar();
  }

  Future<void> _arquivar(Map<String, dynamic> aviso) async {
    final id = aviso['id'] as int;
    // US-14: o quadro não sabe se o reporte está oculto (US-32), por isso diz a regra.
    final reporteId = aviso['reporte_id'] as int?;
    final excecao = reporteId == null ? '' : ', exceto se o reporte #$reporteId estiver oculto';
    final confirmado = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Arquivar este aviso?'),
        content: Text(
          '«${aviso['titulo']}» sai do quadro e passa para o Histórico, onde todos '
          'o podem consultar$excecao. Não se pode desfazer.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Arquivar')),
        ],
      ),
    );
    if (confirmado != true || !mounted) return;
    setState(() => _aArquivar.add(id));
    var arquivado = false;
    String mensagem;
    try {
      await widget.api.arquivarAviso(id, widget.credencial ?? '');
      arquivado = true;
      mensagem = 'Aviso arquivado. Continua disponível no Histórico.';
    } on ApiException catch (e) {
      arquivado = e.statusCode == 409;
      mensagem = switch (e.statusCode) {
        409 => 'Este aviso já tinha sido arquivado.',
        401 => 'A sua sessão já não é válida.',
        404 => 'Este aviso já não existe.',
        _ => 'Não foi possível arquivar o aviso. Tente novamente daqui a pouco.',
      };
    } catch (_) {
      // O pedido pode ter chegado à API: a lista diz se ficou arquivado.
      mensagem = 'Sem ligação. Não foi possível confirmar que o aviso ficou arquivado.';
    }
    if (!mounted) return;
    setState(() {
      _aArquivar.remove(id);
      if (arquivado && !_historico) {
        _avisos = _avisos?.where((a) => a['id'] != id).toList();
      }
    });
    _mensagem(mensagem);
    await _carregar();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Avisos')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: SizedBox(
              width: double.infinity,
              child: SegmentedButton<bool>(
                showSelectedIcon: false,
                style: SegmentedButton.styleFrom(
                  backgroundColor: Colors.white,
                  selectedBackgroundColor: Theme.of(context).colorScheme.primary,
                  selectedForegroundColor: Theme.of(context).colorScheme.onPrimary,
                ),
                segments: const [
                  ButtonSegment(value: false, label: Text('Ativos')),
                  ButtonSegment(value: true, label: Text('Histórico')),
                ],
                selected: {_historico},
                onSelectionChanged: (s) => _escolherLista(s.single),
              ),
            ),
          ),
          if (_desatualizada) _faixaDesatualizada(),
          Expanded(child: _conteudo()),
        ],
      ),
      bottomNavigationBar: widget.podeGerir && !_historico
          ? SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                child: FilledButton.icon(
                  onPressed: _publicar,
                  icon: const Icon(Icons.add),
                  label: const Text('Publicar aviso'),
                ),
              ),
            )
          : null,
    );
  }

  Widget _faixaDesatualizada() => Semantics(
    container: true,
    liveRegion: true,
    child: Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(16, 4, 16, 4),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(color: avisoFundo, borderRadius: BorderRadius.circular(8)),
      child: const Row(
        children: [
          Icon(Icons.cloud_off, size: 18, color: avisoTexto),
          SizedBox(width: 8),
          Expanded(
            child: Text(
              'Não foi possível atualizar. A mostrar a última lista recebida.',
              style: TextStyle(color: avisoTexto),
            ),
          ),
        ],
      ),
    ),
  );

  Widget _conteudo() {
    if (_erro case final erro?) {
      return _centrado([
        Semantics(liveRegion: !_repetido, child: Text(erro, textAlign: TextAlign.center)),
        const SizedBox(height: 8),
        TextButton(onPressed: _tentarNovamente, child: const Text('Tentar novamente')),
      ]);
    }
    final avisos = _avisos;
    if (avisos == null) {
      // Num separador escondido, a animação continuaria a gastar bateria.
      if (!_visivel) return const SizedBox.shrink();
      return const Center(child: CircularProgressIndicator(semanticsLabel: 'A carregar os avisos'));
    }
    final cor = Theme.of(context).colorScheme.onSurfaceVariant;
    return RefreshIndicator(
      onRefresh: _carregar,
      child: avisos.isEmpty
          ? _centrado([
              Icon(Icons.campaign_outlined, size: 56, color: cor),
              const SizedBox(height: 12),
              Text(
                _historico ? 'Ainda não há avisos arquivados.' : 'Ainda não há avisos.',
                textAlign: TextAlign.center,
                style: TextStyle(color: cor, fontSize: 16),
              ),
            ])
          : ListView.builder(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              itemCount: avisos.length,
              itemBuilder: (_, i) => _cartao(avisos[i]),
            ),
    );
  }

  /// Conteúdo ao centro que também aceita puxar para atualizar.
  Widget _centrado(List<Widget> filhos) => LayoutBuilder(
    builder: (_, espaco) => SingleChildScrollView(
      physics: const AlwaysScrollableScrollPhysics(),
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: espaco.maxHeight, minWidth: espaco.maxWidth),
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: filhos),
        ),
      ),
    ),
  );

  Widget _cartao(Map<String, dynamic> aviso) {
    final id = aviso['id'] as int;
    final titulo = aviso['titulo'] as String;
    final arquivadoEm = aviso['arquivado_em'] as String?;
    // US-14: só um aviso de risco tem local. O número do reporte pode faltar, se o
    // reporte estiver oculto aos residentes.
    final local = aviso['local'] as String?;
    final reporteId = aviso['reporte_id'] as int?;
    final secundario = TextStyle(
      fontSize: 13,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    final datas = 'Publicado a ${_data(aviso['publicado_em'] as String)}'
        '${arquivadoEm == null ? '' : ', arquivado a ${_data(arquivadoEm)}'}';
    return Card(
      // Sem chave, o TalkBack perde o foco do cartão quando a lista muda.
      key: ValueKey(id),
      color: Colors.white,
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // O TalkBack lê o aviso de uma só vez, à parte do botão.
            MergeSemantics(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (local != null)
                        arquivadoEm != null && aviso['reporte_resolvido'] == true
                            ? const EstadoBadge('resolvido')
                            : const RiscoBadge(),
                      Text(
                        titulo,
                        style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  if (local != null) Text('Local: $local'),
                  Text(datas, style: secundario),
                  const SizedBox(height: 8),
                  Text(aviso['texto'] as String),
                  if (reporteId != null) ...[
                    const SizedBox(height: 8),
                    Text('Reporte #$reporteId', style: secundario),
                  ],
                ],
              ),
            ),
            if (widget.podeGerir && arquivadoEm == null) ...[
              const SizedBox(height: 12),
              OutlinedButton(
                onPressed: _aArquivar.contains(id) ? null : () => _arquivar(aviso),
                child: Text('Arquivar', semanticsLabel: 'Arquivar o aviso $titulo'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// "02/12/2026", na hora local.
String _data(String iso) {
  final d = DateTime.parse(iso).toLocal();
  String dois(int v) => v.toString().padLeft(2, '0');
  return '${dois(d.day)}/${dois(d.month)}/${d.year}';
}
