import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../local/envio_fila.dart';
import '../local/estado_reportes.dart';
import '../local/queue_db.dart';
import '../local/reportes_cache.dart';
import '../services/api_service.dart';
import '../services/preferencias.dart';
import '../theme.dart';
import '../widgets/aviso_popup.dart';
import '../widgets/estado_badge.dart';
import '../widgets/indicador_progresso.dart';
import 'definicoes_screen.dart';
import 'novo_reporte_screen.dart';
import 'por_enviar_screen.dart';
import 'reporte_detalhe_screen.dart';

/// US-11: textos do pedido de autorização, como no wireframe.
const kPerguntaNotificacoes = 'Quer ser avisado quando o estado mudar?';
const kExplicacaoNotificacoes = 'A app verifica de 15 em 15 minutos. Pode desligar nas Definições.';

class ReportesListScreen extends StatefulWidget {
  final ApiService? api;
  final String? credencial;

  /// Nome do residente, passado ao formulário (US-09). Nulo para o administrador.
  final String? nomeResidente;

  /// O administrador não cria reportes (10.2), por isso não vê "Reportar avaria"
  /// nem a faixa "Por enviar" dos reportes. A fila é enviada pelo ecrã principal (US-18).
  final bool podeReportar;
  final FilaLocal? fila;

  /// US-18: a última lista recebida, por sessão e filtros, para quando a API não responde.
  final CacheReportes? cache;

  /// US-23: chamado quando a credencial do residente deixou de ser aceite (401).
  final VoidCallback? onAcessoRemovido;
  final ValueListenable<bool>? ativo;

  /// US-05: o administrador pode mudar o estado a partir do detalhe.
  final bool podeMudarEstado;

  /// US-16: onde fica a preferência do indicador do prédio (só deste telemóvel).
  final Preferencias? preferencias;

  /// US-21: o nome do residente mudou, corrigido nas Definições ou lido da API
  /// (se não ficou guardado no telemóvel da vez anterior).
  final ValueChanged<String>? onNomeAlterado;

  /// US-11: só com um residente. Depois do primeiro reporte enviado, a app pergunta
  /// se quer ser avisado; o interruptor fica nas Definições.
  final NotificacoesEstado? notificacoesEstado;

  const ReportesListScreen({
    super.key,
    this.api,
    this.credencial,
    this.nomeResidente,
    this.podeReportar = true,
    this.fila,
    this.cache,
    this.onAcessoRemovido,
    this.ativo,
    this.podeMudarEstado = false,
    this.preferencias,
    this.onNomeAlterado,
    this.notificacoesEstado,
  });

  @override
  State<ReportesListScreen> createState() => _ReportesListScreenState();
}

class _ReportesListScreenState extends State<ReportesListScreen>
    with WidgetsBindingObserver {
  late final ApiService _api = widget.api ?? ApiService();
  late final FilaLocal _fila = widget.fila ?? SqliteFilaLocal();
  late final CacheReportes _cache = widget.cache ?? SqliteCacheReportes();
  late final Preferencias _preferencias = widget.preferencias ?? SeguraPreferencias();

  /// US-16: o indicador do prédio, só para o residente e com a preferência ligada.
  bool _indicadorLigado = false;
  Map<String, dynamic>? _progresso;

  /// O último pedido dos totais falhou: volta a ser feito quando a lista voltar.
  bool _progressoFalhou = false;
  bool _pedindoProgresso = false;

  bool get _residente => widget.podeReportar && (widget.credencial?.isNotEmpty ?? false);

  /// A lista vem do telemóvel, recebida nesta data (ecrã 3 do wireframe da US-18).
  DateTime? _guardadaEm;

  /// Quando a lista no ecrã chegou da API.
  DateTime? _recebidaEm;

  /// Sem ligação e sem lista guardada para estes filtros.
  bool _semGuardada = false;

  /// A sessão da lista guardada: a credencial nunca fica na cache.
  String? get _sessao {
    final credencial = widget.credencial;
    if (credencial == null || credencial.isEmpty) return null;
    return SessaoEnvio(credencial: credencial, administrador: !widget.podeReportar).autor;
  }
  final _avisoPopup = AvisoPopupController();
  List<Map<String, dynamic>> _reportes = [];
  bool _loading = true;
  bool _avisoVisivel = false;
  String? _error;
  String _filtro = 'todos';
  String? _estado;
  Timer? _timer;
  bool _refreshing = false;
  bool _reloadRequested = false;
  bool _detailOpen = false;
  bool _foreground = true;
  int _filterVersion = 0;

  /// US-33: o residente tem o papel de comissão, confirmado pela API.
  bool _comissao = false;

  /// US-21: o nome atual do residente, no formulário do reporte e nas Definições.
  late String? _nome = widget.nomeResidente;

  /// O último pedido do papel falhou: volta a ser feito quando a lista voltar.
  bool _papelFalhou = false;

  /// Ao abrir, ao voltar aos Reportes ou à app e ao atualizar; não de 30 em 30 s.
  Future<void> _carregarPapel() async {
    final credencial = widget.credencial;
    if (!widget.podeReportar || credencial == null || credencial.isEmpty) return;
    try {
      final identidade = await _api.getIdentidadeMe(credencial);
      _papelFalhou = false;
      if (!mounted) return;
      setState(() => _comissao = identidade['papel'] == 'comissao');
      // US-21: o nome da API prevalece, se o telemóvel não guardou a última correção.
      if (identidade['nome'] case final String nome) _nomeAlterado(nome);
    } on ApiException catch (e) {
      _papelFalhou = true;
      if (e.statusCode == 401) widget.onAcessoRemovido?.call();
    } catch (_) {
      // Sem ligação: a entrada só aparece depois de confirmar o papel com a API.
      _papelFalhou = true;
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _carregarPapel();
    widget.ativo?.addListener(_onAtivo);
    _updateTimer();
    if (widget.ativo?.value ?? true) {
      _load();
    } else {
      _loading = false;
    }
    if (_residente) _lerPreferencia();
  }

  void _onAtivo() {
    _updateTimer();
    if (_foreground && widget.ativo?.value == true) {
      _carregarPapel();
      _load();
      _carregarProgresso();
    }
  }

  /// US-16: lê a preferência e, com o indicador ligado, os totais do mês.
  Future<void> _lerPreferencia() async {
    final ligado = await _preferencias.indicadorPredio();
    if (!mounted) return;
    setState(() {
      _indicadorLigado = ligado;
      if (!ligado) {
        _progresso = null;
        _progressoFalhou = false;
      }
    });
    if (ligado && (widget.ativo?.value ?? true)) await _carregarProgresso();
  }

  /// Com o indicador desligado, a app não faz o pedido. Não acompanha a atualização de
  /// 30 em 30 s da lista: os totais do mês mudam pouco, e o pedido somava-se ao da lista.
  /// Só depois de uma falha a lista que volta traz os totais com ela (ver [_load]).
  Future<void> _carregarProgresso() async {
    final credencial = widget.credencial;
    if (!_residente || !_indicadorLigado || credencial == null || _pedindoProgresso) return;
    _pedindoProgresso = true;
    try {
      final progresso = await _api.getProgresso(credencial: credencial);
      if (!mounted) return;
      _progressoFalhou = false;
      if (_indicadorLigado) setState(() => _progresso = progresso);
    } catch (_) {
      // Sem rede ou API em baixo: o indicador sai e a lista mostra o seu aviso.
      if (!mounted) return;
      _progressoFalhou = true;
      setState(() => _progresso = null);
    } finally {
      _pedindoProgresso = false;
    }
  }

  Future<void> _atualizar() async {
    await Future.wait([_load(), _carregarProgresso(), _carregarPapel()]);
  }

  Future<void> _abrirDefinicoes() async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => DefinicoesScreen(
          preferencias: _preferencias,
          api: _api,
          credencial: widget.credencial,
          nome: _nome,
          onNomeAlterado: _nomeAlterado,
          onAcessoRemovido: widget.onAcessoRemovido,
          notificacoesEstado: widget.notificacoesEstado,
        ),
      ),
    );
    if (mounted) await _lerPreferencia();
  }

  /// US-11, ecrã 1 do wireframe: depois do primeiro reporte enviado, quando o
  /// residente percebe para que serve. A seguir aparece o pedido do Android 13+.
  Future<void> _perguntarNotificacoes() async {
    final notificacoes = widget.notificacoesEstado;
    if (notificacoes == null || !await notificacoes.devePerguntar() || !mounted) return;
    final permitir = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text(kPerguntaNotificacoes),
        content: const Text(kExplicacaoNotificacoes),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Agora não'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Permitir notificações'),
          ),
        ],
      ),
    );
    try {
      await notificacoes.responder(permitir: permitir ?? false);
    } catch (_) {
      // Sem armazenamento seguro: a pergunta volta no reporte seguinte.
    }
  }

  /// US-21: guarda o nome novo para o formulário do reporte e avisa o ecrã principal.
  void _nomeAlterado(String nome) {
    if (nome == _nome) return;
    setState(() => _nome = nome);
    widget.onNomeAlterado?.call(nome);
  }

  void _updateTimer() {
    _timer?.cancel();
    _timer = null;
    if (_foreground && (widget.ativo?.value ?? true) && !_detailOpen) {
      _timer = Timer.periodic(const Duration(seconds: 30), (_) => _load());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _updateTimer();
    if (_foreground && (widget.ativo?.value ?? true) && !_detailOpen) {
      _carregarPapel();
      _load();
      _carregarProgresso();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    widget.ativo?.removeListener(_onAtivo);
    WidgetsBinding.instance.removeObserver(this);
    _avisoPopup.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (_refreshing) {
      _reloadRequested = true;
      return;
    }
    _refreshing = true;
    final version = _filterVersion;
    // US-16: os totais já tinham falhado quando este pedido da lista começou.
    final progressoFalhou = _progressoFalhou;
    final papelFalhou = _papelFalhou;
    setState(() {
      _loading = _reportes.isEmpty;
      _error = null;
    });
    try {
      final reportes = await _api.getReportes(
        credencial: widget.credencial,
        filtro: _filtro,
        estado: _estado,
      );
      if (!mounted || version != _filterVersion) return;
      final agora = DateTime.now();
      setState(() {
        _reportes = reportes;
        _recebidaEm = agora;
        _loading = false;
        _guardadaEm = null;
        _semGuardada = false;
      });
      final sessao = _sessao;
      // Guardar não atrasa a lista: a cache nunca lança erros.
      if (sessao != null) unawaited(_cache.guardar(sessao, _filtro, _estado, reportes, agora));
      // US-16: a lista voltou depois de os totais falharem; o indicador volta com ela.
      // Num "Atualizar", os totais já foram pedidos ao mesmo tempo e não se repetem.
      if (progressoFalhou && _progressoFalhou) unawaited(_carregarProgresso());
      // US-33: o mesmo para o papel de comissão.
      if (papelFalhou && _papelFalhou) unawaited(_carregarPapel());
    } on ApiException catch (e) {
      if (!mounted || version != _filterVersion) return;
      final aoRemover = widget.onAcessoRemovido;
      if (e.statusCode == 401 && widget.podeReportar && aoRemover != null) {
        aoRemover();
        return;
      }
      if (e.statusCode >= 500) {
        // API em baixo: as mesmas falhas da US-28 mostram a lista guardada.
        await _semLigacao(version);
        return;
      }
      if (e.statusCode != 401 && _reportes.isNotEmpty) {
        // Um 4xx não usa a lista guardada: a do ecrã fica, com o aviso.
        _avisoFalhaRefresh();
        return;
      }
      setState(() {
        _error = e.statusCode == 401
            ? (widget.podeReportar
                  ? 'A sua identidade já não é válida.'
                  : 'A sua sessão já não é válida.')
            : 'Não foi possível carregar os reportes.';
        _loading = false;
        _semGuardada = false;
      });
    } catch (_) {
      // Sem rede, timeout, TLS ou resposta que não é a lista (ex.: um proxy).
      await _semLigacao(version);
    } finally {
      _refreshing = false;
      if (_reloadRequested && mounted) {
        _reloadRequested = false;
        _load();
      }
    }
  }

  void _setFiltro(String filtro) {
    if (_filtro == filtro) return;
    setState(() {
      _filtro = filtro;
      _filterVersion++;
      _reportes = [];
      _recebidaEm = null;
      _guardadaEm = null;
    });
    _load();
  }

  void _setEstado(String? estado) {
    if (_estado == estado) return;
    setState(() {
      _estado = estado;
      _filterVersion++;
      _reportes = [];
      _recebidaEm = null;
      _guardadaEm = null;
    });
    _load();
  }

  Future<void> _abrir(Map<String, dynamic> reporte) async {
    _detailOpen = true;
    _updateTimer();
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ReporteDetalheScreen(
          api: _api,
          credencial: widget.credencial,
          reporteId: reporte['id'] as int,
          onAcessoRemovido: widget.onAcessoRemovido,
          podeMudarEstado: widget.podeMudarEstado,
          reporteGuardado: reporte,
          onIndisponivel: _retirar,
        ),
      ),
    );
    if (!mounted) return;
    _detailOpen = false;
    _updateTimer();
    _load();
  }

  /// US-32: um reporte que a API já não mostra sai da lista no ecrã e das guardadas,
  /// para não reaparecer sem ligação.
  void _retirar(int reporteId) {
    if (!mounted) return;
    setState(() => _reportes = [for (final r in _reportes) if (r['id'] != reporteId) r]);
    final sessao = _sessao;
    if (sessao != null) unawaited(_cache.retirar(sessao, reporteId));
  }

  Future<void> _semLigacao(int version) async {
    // A lista no ecrã é a última recebida para estes filtros: fica, com a data.
    final recebidaEm = _recebidaEm;
    if (_reportes.isNotEmpty && recebidaEm != null) {
      setState(() {
        _guardadaEm ??= recebidaEm;
        _loading = false;
      });
      return;
    }
    final sessao = _sessao;
    final guardada = sessao == null ? null : await _cache.ler(sessao, _filtro, _estado);
    if (!mounted || version != _filterVersion) return;
    if (guardada != null) {
      setState(() {
        _reportes = guardada.reportes;
        _recebidaEm = guardada.recebidaEm;
        _guardadaEm = guardada.recebidaEm;
        _loading = false;
        _error = null;
        _semGuardada = false;
      });
      return;
    }
    if (_reportes.isNotEmpty) {
      _avisoFalhaRefresh();
      return;
    }
    setState(() {
      _error = 'Sem ligação ao servidor';
      _semGuardada = true;
      _loading = false;
    });
  }

  String _avisoGuardada(DateTime d) {
    String dois(int v) => v.toString().padLeft(2, '0');
    final l = d.toLocal();
    return 'Sem ligação. A mostrar a lista guardada de '
        '${dois(l.day)}/${dois(l.month)} às ${dois(l.hour)}:${dois(l.minute)}.';
  }

  void _avisoFalhaRefresh() {
    setState(() => _loading = false);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Sem ligação. A mostrar a última lista.')),
    );
  }

  String _formatDate(String? iso) {
    if (iso == null) return '';
    try {
      final dt = DateTime.parse(iso).toLocal();
      return '${dt.day.toString().padLeft(2, '0')}/${dt.month.toString().padLeft(2, '0')} ${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
    } catch (_) {
      return '';
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final content = _loading
        ? const Center(child: CircularProgressIndicator())
        : _error != null
        ? _buildError()
        : _reportes.isEmpty
        ? LayoutBuilder(
            builder: (context, constraints) => RefreshIndicator(
              onRefresh: _atualizar,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                children: [
                  SizedBox(height: constraints.maxHeight, child: _buildEmpty()),
                ],
              ),
            ),
          )
        : RefreshIndicator(
            onRefresh: _atualizar,
            child: ListView.builder(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
              itemCount: _reportes.length,
              itemBuilder: (context, i) => _buildCard(_reportes[i]),
            ),
          );

    final credencial = widget.credencial;
    final body = Column(
      children: [
        if (_comissao)
          const ListTile(
            leading: Icon(Icons.article_outlined),
            title: Text('Relatório da comissão'),
            subtitle: Text('Ainda indisponível'),
            enabled: false,
          ),
        if (widget.podeReportar && credencial != null && credencial.isNotEmpty)
          FaixaPorEnviar(
            fila: _fila,
            autor: SessaoEnvio(credencial: credencial, administrador: false).autor,
          ),
        if (_progresso case final progresso? when _indicadorLigado)
          IndicadorProgresso(progresso: progresso),
        if (widget.podeReportar)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Row(
              children: [
                ChoiceChip(
                  label: const Text('Todos'),
                  selected: _filtro == 'todos',
                  onSelected: (_) => _setFiltro('todos'),
                ),
                const SizedBox(width: 8),
                ChoiceChip(
                  label: const Text('Os meus'),
                  selected: _filtro == 'meus',
                  onSelected: (_) => _setFiltro('meus'),
                ),
              ],
            ),
          ),
        SizedBox(
          height: 56,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            children: [
              for (final (value, label) in [
                (null, 'Qualquer estado'),
                ('aberto', 'Aberto'),
                ('em_curso', 'Em curso'),
                ('resolvido', 'Resolvido'),
              ]) ...[
                ChoiceChip(
                  label: Text(label),
                  selected: _estado == value,
                  onSelected: (_) => _setEstado(value),
                ),
                const SizedBox(width: 8),
              ],
            ],
          ),
        ),
        if (_guardadaEm case final guardadaEm?)
          Semantics(
            liveRegion: true,
            child: Container(
              width: double.infinity,
              margin: const EdgeInsets.fromLTRB(16, 0, 16, 4),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(color: avisoFundo, borderRadius: BorderRadius.circular(8)),
              child: Row(children: [
                const Icon(Icons.cloud_off, size: 18, color: avisoTexto),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(_avisoGuardada(guardadaEm), style: const TextStyle(color: avisoTexto)),
                ),
              ]),
            ),
          ),
        Expanded(child: content),
      ],
    );

    return Scaffold(
      backgroundColor: const Color(0xFFF5F5F5),
      appBar: AppBar(
        backgroundColor: scheme.primary,
        foregroundColor: scheme.onPrimary,
        elevation: 0,
        title: const Text(
          'Reportes',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        actions: [
          if (_residente)
            IconButton(
              icon: const Icon(Icons.settings_outlined),
              onPressed: _abrirDefinicoes,
              tooltip: 'Definições',
            ),
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _atualizar,
            tooltip: 'Atualizar',
          ),
        ],
      ),
      body: AnimatedPadding(
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
        padding: EdgeInsets.only(top: _avisoVisivel ? 64 : 0),
        child: body,
      ),
      floatingActionButton: widget.podeReportar
          ? FloatingActionButton.extended(
              onPressed: () async {
                final criado = await Navigator.push<bool>(
                  context,
                  MaterialPageRoute(
                    builder: (_) => NovoReporteScreen(
                      api: _api,
                      credencial: widget.credencial,
                      nome: _nome,
                      fila: _fila,
                      onAcessoRemovido: widget.onAcessoRemovido,
                    ),
                  ),
                );
                if (criado == true) {
                  if (!context.mounted) return;
                  unawaited(_carregarProgresso());
                  await _load();
                  if (!context.mounted) return;
                  setState(() => _avisoVisivel = true);
                  _avisoPopup.show(
                    context,
                    'Reporte enviado. Estado: Aberto.',
                    cor: const Color(0xFF1C6B2C),
                    onDismiss: () {
                      if (mounted) setState(() => _avisoVisivel = false);
                    },
                  );
                  await _perguntarNotificacoes();
                }
              },
              backgroundColor: scheme.primary,
              foregroundColor: scheme.onPrimary,
              icon: const Icon(Icons.add),
              label: const Text('Reportar avaria'),
            )
          : null,
    );
  }

  /// US-09: o texto do autor depende do papel de quem vê (a API já filtra os dados).
  String _autorTexto(Map<String, dynamic> r, String data) {
    final mostrarNome = r['mostrar_nome'] as bool? ?? false;
    if (r['meu'] == true) {
      return mostrarNome
          ? 'O meu reporte - nome visível aos vizinhos'
          : 'O meu reporte - nome oculto aos vizinhos';
    }
    final autorNome = r['autor_nome'] as String?;
    final fracao = r['fracao'] as String?;
    final autor = r['autor_removido'] == true
        // US-23: só o administrador recebe a fração de um autor removido.
        ? (fracao != null
              ? 'Residente removido, fração $fracao'
              : 'Residente removido')
        : autorNome != null && fracao != null
        ? '$autorNome, fração $fracao'
        : (autorNome ?? 'Residente');
    return data.isEmpty ? autor : '$autor - $data';
  }

  Widget _buildCard(Map<String, dynamic> r) {
    final estado = r['estado'] as String? ?? 'aberto';
    final data = _formatDate(r['criado_em'] as String?);
    final atualizacao = _formatDate(r['atualizado_em'] as String?);
    final nomeVisivelAoAdmin =
        r['fracao'] != null &&
        r['mostrar_nome'] == true &&
        r['autor_removido'] != true;

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      elevation: 1,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: InkWell(
        onTap: () => _abrir(r),
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      r['descricao'] as String? ?? '',
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w500,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      _autorTexto(r, data),
                      style: const TextStyle(fontSize: 12, color: Colors.grey),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (nomeVisivelAoAdmin) ...[
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.primary,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        'nome visível',
                        style: TextStyle(
                          fontSize: 11,
                          color: Theme.of(context).colorScheme.onPrimary,
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(width: 8),
                  EstadoBadge(estado),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                'Criado: $data · Atualizado: $atualizacao',
                style: const TextStyle(fontSize: 12, color: Colors.grey),
              ),
              if (r['oculto'] == true) ...[
                // US-32: só o administrador recebe reportes ocultos.
                const SizedBox(height: 8),
                const OcultoBadge(),
              ],
              if (r['duplicado_de_id'] != null) ...[
                // US-22: a ligação ao original, no mesmo estilo do detalhe, mas
                // discreta; o original abre-se a partir do detalhe deste reporte.
                const SizedBox(height: 8),
                Row(
                  children: [
                    Icon(
                      Icons.link,
                      size: 14,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      'Duplicado do #${r['duplicado_de_id']}',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildError() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.wifi_off_rounded, size: 64, color: Colors.grey.shade400),
            const SizedBox(height: 16),
            Text(
              _error!,
              style: TextStyle(color: Colors.grey.shade600, fontSize: 16),
              textAlign: TextAlign.center,
            ),
            if (_semGuardada) ...[
              const SizedBox(height: 8),
              Text(
                'Sem lista guardada para este filtro.',
                style: TextStyle(color: Colors.grey.shade600, fontSize: 14),
                textAlign: TextAlign.center,
              ),
            ],
            const SizedBox(height: 24),
            OutlinedButton.icon(
              onPressed: _atualizar,
              icon: const Icon(Icons.refresh),
              label: const Text('Tentar de novo'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmpty() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.check_circle_outline,
              size: 64,
              color: Colors.grey.shade400,
            ),
            const SizedBox(height: 16),
            Text(
              _filtro == 'meus'
                  ? 'Ainda não reportou nenhum problema.'
                  : _estado != null
                  ? 'Nenhum reporte neste estado.'
                  : 'Nenhum reporte ainda',
              style: TextStyle(
                color: Colors.grey.shade600,
                fontSize: 18,
                fontWeight: FontWeight.w500,
              ),
            ),
            const SizedBox(height: 8),
            if (widget.podeReportar)
              Text(
                'Toque em "Reportar avaria" para submeter o primeiro.',
                style: TextStyle(color: Colors.grey.shade500, fontSize: 14),
                textAlign: TextAlign.center,
              ),
          ],
        ),
      ),
    );
  }
}
