import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../local/envio_fila.dart';
import '../local/lembretes.dart';
import '../local/queue_db.dart';
import '../local/reportes_cache.dart';
import '../local/reunioes_cache.dart';
import '../services/api_service.dart';
import '../services/preferencias.dart';
import '../services/sessao_admin.dart';
import '../services/sessao_residente.dart';
import 'acesso_removido_screen.dart';
import 'admin_removido_screen.dart';
import 'avisos_screen.dart';
import 'condominio_screen.dart';
import 'entrar_convite_screen.dart';
import 'reportes_list_screen.dart';
import 'reunioes_screen.dart';

enum Separador { reportes, reunioes, avisos, condominio }

/// Ecrã principal com uma barra de separadores; os separadores dependem do papel.
///
/// Administrador (com [sessao]): Reportes, Reuniões, Avisos, Condomínio.
/// Residente: Reportes, Reuniões, Avisos.
/// Cada separador tem a sua navegação, para o "voltar" fechar primeiro o ecrã
/// aberto dentro do separador e só depois sair da app.
///
/// US-18: envia a fila local desta sessão ao arrancar, ao voltar ao primeiro
/// plano, logo depois de guardar um item e, com itens pendentes e a app aberta,
/// de 30 em 30 segundos.
class HomeScreen extends StatefulWidget {
  final ApiService api;
  final SessaoAdmin? sessao;
  final SessaoResidente? sessaoResidente;

  /// Onde está guardada a credencial do residente; apagada se a identidade
  /// for removida pelo administrador (US-23).
  final SessaoResidenteStore? storeResidente;
  final FilaLocal? fila;
  final CacheReportes? cacheReportes;
  final Separador separadorInicial;

  /// Lembretes das reuniões do residente (US-27); o plugin, se nulo.
  final Lembretes? lembretes;

  /// Lista de reuniões guardada no telemóvel (US-28); o SQLite, se nula.
  final CacheReunioes? cacheReunioes;

  /// Onde fica a sessão de administrador: a de quem usar um convite (US-19) e a
  /// que é apagada quando o administrador é removido (US-30).
  final SessaoAdminStore? storeAdmin;

  /// Preferências deste telemóvel (US-16); o armazenamento seguro, se nulas.
  final Preferencias? preferencias;

  const HomeScreen({
    super.key,
    required this.api,
    this.sessao,
    this.sessaoResidente,
    this.storeResidente,
    this.fila,
    this.cacheReportes,
    this.separadorInicial = Separador.reportes,
    this.lembretes,
    this.cacheReunioes,
    this.storeAdmin,
    this.preferencias,
  });

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

/// Intervalo entre tentativas de envio da fila com itens pendentes (US-18).
const kIntervaloEnvioFila = Duration(seconds: 30);

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  late final FilaLocal _fila = widget.fila ?? SqliteFilaLocal();
  late final CacheReportes _cacheReportes = widget.cacheReportes ?? SqliteCacheReportes();
  late final SessaoEnvio? _sessaoEnvio = widget.sessao != null
      ? SessaoEnvio(credencial: widget.sessao!.credencial, administrador: true)
      : widget.sessaoResidente != null
          ? SessaoEnvio(credencial: widget.sessaoResidente!.credencial, administrador: false)
          : null;
  late final EnvioFila? _envio = _sessaoEnvio == null
      ? null
      : EnvioFila(fila: _fila, api: widget.api, sessao: _sessaoEnvio);
  Timer? _novaTentativa;
  bool _emSegundoPlano = false;

  /// O Reportes, o Reuniões e o envio da fila podem receber o 401 ao mesmo tempo.
  bool _removido = false;

  /// US-21: a sessão do residente, com o nome corrigido.
  late SessaoResidente? _sessaoResidente = widget.sessaoResidente;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _fila.guardados.addListener(_enviarFila);
    _enviarFila();
    // US-27: tocar num lembrete (também quando abriu a app) mostra as reuniões.
    abrirReunioesPedido.addListener(_abrirReunioes);
    WidgetsBinding.instance.addPostFrameCallback((_) => _abrirReunioes());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _emSegundoPlano = true;
      _novaTentativa?.cancel();
    } else if (state == AppLifecycleState.resumed && _emSegundoPlano) {
      _emSegundoPlano = false;
      _enviarFila();
    }
  }

  Future<void> _enviarFila() async {
    final envio = _envio;
    if (envio == null || _removido) return;
    _novaTentativa?.cancel();
    final resultado = await envio.enviar();
    if (!mounted) return;
    if (resultado.acessoRemovido) {
      if (widget.sessao == null) {
        await _acessoRemovido();
      } else {
        await _adminRemovido();
      }
      return;
    }
    bool pendentes;
    try {
      pendentes = (await _fila.itens())
          .any((i) => i.autor == envio.sessao.autor && i.estado == EstadoItem.pendente);
    } catch (_) {
      // Sem armazenamento local, não há fila para enviar.
      pendentes = false;
    }
    if (!mounted || !pendentes || _emSegundoPlano) return;
    _novaTentativa?.cancel();
    _novaTentativa = Timer(kIntervaloEnvioFila, _enviarFila);
  }

  late final List<Separador> _separadores = [
    Separador.reportes,
    Separador.reunioes,
    Separador.avisos,
    if (widget.sessao != null) Separador.condominio,
  ];
  late final Map<Separador, GlobalKey<NavigatorState>> _navs = {
    for (final s in _separadores) s: GlobalKey<NavigatorState>(),
  };
  late int _atual = _separadores.indexOf(widget.separadorInicial).clamp(0, _separadores.length - 1);

  late final ValueNotifier<bool> _reportesAtivos =
      ValueNotifier(_separadores[_atual] == Separador.reportes);

  /// O separador Reuniões só pede a autorização dos lembretes quando está visível.
  late final ValueNotifier<bool> _reunioesAtivas =
      ValueNotifier(_separadores[_atual] == Separador.reunioes);

  /// O separador Avisos só pede o quadro quando está visível (US-06).
  late final ValueNotifier<bool> _avisosAtivos =
      ValueNotifier(_separadores[_atual] == Separador.avisos);

  late final Lembretes _lembretes = widget.lembretes ?? PluginLembretes.instancia;
  late final CacheReunioes _cacheReunioes = widget.cacheReunioes ?? SqliteCacheReunioes();

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _fila.guardados.removeListener(_enviarFila);
    _novaTentativa?.cancel();
    abrirReunioesPedido.removeListener(_abrirReunioes);
    _reportesAtivos.dispose();
    _reunioesAtivas.dispose();
    _avisosAtivos.dispose();
    super.dispose();
  }

  void _abrirReunioes() {
    if (!abrirReunioesPedido.value || !mounted) return;
    abrirReunioesPedido.value = false;
    final i = _separadores.indexOf(Separador.reunioes);
    if (i != _atual) _escolher(i);
  }

  Widget _raiz(Separador s) => switch (s) {
        Separador.reportes => ReportesListScreen(
            api: widget.api,
            credencial: widget.sessao?.credencial ?? widget.sessaoResidente?.credencial,
            nomeResidente: widget.sessaoResidente?.nome,
            podeReportar: widget.sessao == null,
            podeMudarEstado: widget.sessao != null,
            fila: _fila,
            cache: _cacheReportes,
            onAcessoRemovido: widget.sessao == null ? _acessoRemovido : _adminRemovido,
            onNomeAlterado: widget.sessaoResidente == null ? null : _nomeAlterado,
            preferencias: widget.preferencias,
            ativo: _reportesAtivos,
            onCodigoConvite: widget.sessao == null ? _codigoConvite : null,
          ),
        Separador.reunioes => ReunioesScreen(
            api: widget.api,
            credencial: widget.sessao?.credencial,
            credencialResidente: widget.sessaoResidente?.credencial,
            condominioId: widget.sessao?.condominioId,
            fila: _fila,
            cache: _cacheReunioes,
            lembretes: _lembretes,
            onAcessoRemovido: widget.sessao == null ? _acessoRemovido : _adminRemovido,
            ativo: _reunioesAtivas,
          ),
        Separador.avisos => AvisosScreen(
            api: widget.api,
            credencial: widget.sessao?.credencial ?? widget.sessaoResidente?.credencial,
            podeGerir: widget.sessao != null,
            onAcessoRemovido: widget.sessao == null ? _acessoRemovido : _adminRemovido,
            ativo: _avisosAtivos,
          ),
        Separador.condominio => CondominioScreen(
            api: widget.api,
            sessao: widget.sessao!,
            onAcessoRemovido: _adminRemovido,
            onSaiu: () => _adminRemovido(saiu: true),
            fila: _fila,
          ),
      };

  NavigationDestination _destino(Separador s) => switch (s) {
        Separador.reportes => const NavigationDestination(
            icon: Icon(Icons.report_problem_outlined),
            selectedIcon: Icon(Icons.report_problem),
            label: 'Reportes',
          ),
        Separador.reunioes => const NavigationDestination(
            icon: Icon(Icons.event_outlined),
            selectedIcon: Icon(Icons.event),
            label: 'Reuniões',
          ),
        Separador.avisos => const NavigationDestination(
            icon: Icon(Icons.campaign_outlined),
            selectedIcon: Icon(Icons.campaign),
            label: 'Avisos',
          ),
        Separador.condominio => const NavigationDestination(
            icon: Icon(Icons.apartment_outlined),
            selectedIcon: Icon(Icons.apartment),
            label: 'Condomínio',
          ),
      };

  /// US-23: a API deixou de aceitar a credencial do residente. Apaga-a e mostra
  /// o aviso em vez da app. Quem saiu do prédio deixa de ser avisado das
  /// assembleias (US-27): os lembretes são cancelados e a lista de reuniões
  /// guardada é apagada. US-18: os itens por enviar desta identidade ficam
  /// recusados no telemóvel, o aviso diz quantos, e a lista de reportes guardada
  /// desta sessão é apagada.
  /// US-21: o nome corrigido fica também guardado no telemóvel, para a próxima vez
  /// que a app abrir sem rede.
  Future<void> _nomeAlterado(String nome) async {
    final atual = _sessaoResidente;
    if (atual == null || atual.nome == nome) return;
    final nova = SessaoResidente(credencial: atual.credencial, nome: nome, fracao: atual.fracao);
    _sessaoResidente = nova;
    try {
      await (widget.storeResidente ?? SeguraSessaoResidenteStore()).guardar(nova);
    } catch (_) {
      // Fica o nome antigo no telemóvel; os Reportes voltam a lê-lo da API ao abrir.
    }
  }

  Future<void> _acessoRemovido() async {
    if (_removido) return;
    _removido = true;
    _novaTentativa?.cancel();
    final store = widget.storeResidente ?? SeguraSessaoResidenteStore();
    await store.apagar();
    try {
      await _lembretes.cancelarTodos();
    } catch (_) {
      // Sem notificações neste telemóvel: não há lembretes a cancelar.
    }
    await _cacheReunioes.apagar(kListaResidente);
    final sessao = _sessaoEnvio;
    var itens = 0;
    if (sessao != null) unawaited(_cacheReportes.apagarSessao(sessao.autor));
    try {
      if (sessao != null) itens = await recusarDoAutor(_fila, sessao);
    } catch (_) {
      // Sem armazenamento local: o aviso aparece sem a contagem.
    }
    if (!mounted) return;
    Navigator.of(context, rootNavigator: true).pushAndRemoveUntil(
      MaterialPageRoute(
        builder: (_) => AcessoRemovidoScreen(api: widget.api, store: store, itensGuardados: itens),
      ),
      (_) => false,
    );
  }

  /// US-30: outro administrador removeu este (401), ou foi ele que saiu da gestão
  /// ([saiu]). Apaga a credencial e mostra o aviso em vez da app. A lista guardada
  /// é apagada e os itens por enviar desta sessão também, com as cópias dos
  /// áudios (até 200 MB): nenhuma outra sessão os pode enviar. O aviso diz quantos.
  Future<void> _adminRemovido({bool saiu = false}) async {
    if (_removido) return;
    _removido = true;
    _novaTentativa?.cancel();
    await (widget.storeAdmin ?? SeguraSessaoAdminStore()).apagar();
    final sessao = _sessaoEnvio;
    var itens = 0;
    if (sessao != null) {
      unawaited(_cacheReportes.apagarSessao(sessao.autor));
      try {
        for (final item in await _fila.itens()) {
          if (item.autor != sessao.autor) continue;
          itens++;
          await descartar(_fila, item);
        }
      } catch (_) {
        // Sem armazenamento local: não há fila a apagar.
      }
    }
    if (!mounted) return;
    Navigator.of(context, rootNavigator: true).pushAndRemoveUntil(
      MaterialPageRoute(
        builder: (_) => AdminRemovidoScreen(api: widget.api, saiu: saiu, itensApagados: itens),
      ),
      (_) => false,
    );
  }

  /// US-19: o residente usa um código de convite e passa a administrador.
  void _codigoConvite() {
    Navigator.of(context, rootNavigator: true).push(MaterialPageRoute<void>(
      builder: (_) => EntrarConviteScreen(
        api: widget.api,
        store: widget.storeAdmin ?? SeguraSessaoAdminStore(),
        storeResidente: widget.storeResidente ?? SeguraSessaoResidenteStore(),
        temSessaoResidente: widget.sessaoResidente != null,
        lembretes: _lembretes,
        fila: _fila,
        autorResidente: widget.sessaoResidente != null ? _sessaoEnvio?.autor : null,
      ),
    ));
  }

  void _escolher(int i) {
    if (i == _atual) {
      // Tocar no separador já aberto volta ao início desse separador.
      _navs[_separadores[i]]!.currentState?.popUntil((r) => r.isFirst);
      return;
    }
    setState(() => _atual = i);
    _reportesAtivos.value = _separadores[i] == Separador.reportes;
    _reunioesAtivas.value = _separadores[i] == Separador.reunioes;
    _avisosAtivos.value = _separadores[i] == Separador.avisos;
  }

  /// "Voltar" do Android: fecha o ecrã aberto no separador; no início de outro
  /// separador regressa aos Reportes; nos Reportes sai da app.
  void _voltar() {
    final nav = _navs[_separadores[_atual]]!.currentState;
    if (nav != null && nav.canPop()) {
      nav.pop();
    } else if (_atual != 0) {
      setState(() => _atual = 0);
      _reportesAtivos.value = true;
      _reunioesAtivas.value = false;
      _avisosAtivos.value = false;
    } else {
      SystemNavigator.pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _voltar();
      },
      child: Scaffold(
        body: IndexedStack(
          index: _atual,
          children: [
            for (final s in _separadores)
              Navigator(
                key: _navs[s],
                onGenerateRoute: (_) => MaterialPageRoute(builder: (_) => _raiz(s)),
              ),
          ],
        ),
        bottomNavigationBar: NavigationBar(
          selectedIndex: _atual,
          onDestinationSelected: _escolher,
          destinations: [for (final s in _separadores) _destino(s)],
        ),
      ),
    );
  }
}
