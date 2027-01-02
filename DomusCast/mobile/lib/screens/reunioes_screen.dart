import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:http/http.dart' as http;

import '../local/envio_fila.dart';
import '../local/lembretes.dart';
import '../local/queue_db.dart';
import '../local/reunioes_cache.dart';
import '../services/api_service.dart';
import 'ata_screen.dart';
import 'atas_screen.dart';
import '../theme.dart';
import 'calendario_screen.dart';
import 'nova_reuniao_screen.dart';
import 'por_enviar_screen.dart';

/// Separador "Reuniões".
///
/// Administrador (com [credencial]): lista das reuniões de hoje em diante, com o
/// estado da publicação no calendário (US-28), e "Agendar reunião" (US-13). Se a
/// API não responder, mostra a última lista do seu condomínio ([condominioId])
/// guardada no telemóvel ([cache]).
/// Residente (com [credencialResidente]): a lista das reuniões, guardada no
/// telemóvel em [kListaResidente], com o lembrete local 24 horas antes de cada
/// uma ([lembretes], US-27), e "Subscrever no calendário" (US-29). Em "Atas", as
/// atas aprovadas (US-26). Um 401 chama [onAcessoRemovido] (US-23).
class ReunioesScreen extends StatelessWidget {
  final ApiService? api;
  final String? credencial;
  final String? credencialResidente;
  final int? condominioId;
  final CacheReunioes? cache;
  final Lembretes? lembretes;
  final VoidCallback? onAcessoRemovido;

  /// US-18: fila local das reuniões e do áudio por enviar (administrador).
  final FilaLocal? fila;

  /// Se o separador está visível; nulo fora do ecrã principal (sempre visível).
  final ValueListenable<bool>? ativo;

  const ReunioesScreen({
    super.key,
    this.api,
    this.credencial,
    this.credencialResidente,
    this.condominioId,
    this.cache,
    this.lembretes,
    this.onAcessoRemovido,
    this.fila,
    this.ativo,
  });

  @override
  Widget build(BuildContext context) {
    final api = this.api;
    final credencial = this.credencial;
    if (api != null && credencial != null) {
      return _ReunioesAdmin(
          api: api,
          credencial: credencial,
          condominioId: condominioId,
          cache: cache,
          fila: fila,
          ativo: ativo);
    }
    final credencialResidente = this.credencialResidente;
    if (api != null && credencialResidente != null) {
      return _ReunioesResidente(
        api: api,
        credencial: credencialResidente,
        cache: cache,
        lembretes: lembretes ?? PluginLembretes.instancia,
        onAcessoRemovido: onAcessoRemovido,
        ativo: ativo,
      );
    }
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return Scaffold(
      appBar: AppBar(title: const Text('Reuniões')),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.event_outlined, size: 56, color: muted),
              const SizedBox(height: 12),
              Text('As reuniões vão aparecer aqui.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: muted, fontSize: 16)),
            ],
          ),
        ),
      ),
    );
  }
}

/// "25/11/2026 às 19:00", na hora local.
String formatarReuniao(String iso) {
  final d = DateTime.parse(iso).toLocal();
  return '${formatarData(d)} às ${_dois(d.hour)}:${_dois(d.minute)}';
}

/// Estado da publicação no calendário externo (US-28), visível ao administrador.
String estadoPublicacao(String? estado) => switch (estado) {
      'sincronizada' => 'Sincronizada com o calendário',
      'alternativo' => 'Serviço externo indisponível. Disponível no feed iCal.',
      'degradado' =>
        'O serviço de calendário não publicou esta reunião. Disponível no feed iCal.',
      _ => 'Publicação pendente',
    };

/// Enquanto houver reuniões pendentes ou a API não responder, a lista volta a
/// ser pedida com este intervalo.
const intervaloAtualizacao = Duration(seconds: 30);

/// US-31: aviso no topo enquanto houver reuniões futuras por publicar.
const kAvisoCalendarioIndisponivel =
    'Calendário externo indisponível. As reuniões continuam no feed iCal e a '
    'publicação volta a ser tentada automaticamente.';

/// US-31: lido pelo TalkBack quando o aviso desaparece, o que não se ouve.
const kAnuncioCalendarioDisponivel =
    'O calendário externo voltou a estar disponível. As reuniões estão sincronizadas.';

/// O mesmo anúncio, se o serviço responde mas não publicou alguma das reuniões futuras.
const kAnuncioCalendarioComFalhas =
    'O calendário externo voltou a estar disponível.';

bool _publicacaoPendente(Map<String, dynamic> r) =>
    !const {'sincronizada', 'alternativo', 'degradado'}.contains(r['estado_sync']);

class _ReunioesAdmin extends StatefulWidget {
  final ApiService api;
  final String credencial;

  /// Sem condomínio não se guarda nem se mostra nenhuma lista do telemóvel.
  final int? condominioId;
  final CacheReunioes? cache;
  final FilaLocal? fila;
  final ValueListenable<bool>? ativo;

  const _ReunioesAdmin(
      {required this.api,
      required this.credencial,
      this.condominioId,
      this.cache,
      this.fila,
      this.ativo});

  @override
  State<_ReunioesAdmin> createState() => _ReunioesAdminState();
}

class _ReunioesAdminState extends State<_ReunioesAdmin>
    with WidgetsBindingObserver {
  late final CacheReunioes _cache = widget.cache ?? SqliteCacheReunioes();
  late final FilaLocal _fila = widget.fila ?? SqliteFilaLocal();
  List<Map<String, dynamic>> _reunioes = [];
  bool _aCarregar = true;
  String? _erro;
  bool _incluirPassadas = false;

  /// A API não respondeu e a lista vem do telemóvel (ecrã 4 do wireframe).
  bool _guardadas = false;
  Timer? _atualizacao;

  /// O calendário recuperou, mas o anúncio espera que não haja reuniões pendentes.
  bool _recuperacaoPorAnunciar = false;

  /// Em segundo plano não se pede a lista; ao voltar, pede-se logo.
  bool _pausada = false;

  /// Número do último pedido: ao mudar "Mostrar reuniões passadas" depressa, uma
  /// resposta mais lenta de um pedido anterior é ignorada.
  int _pedido = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _carregar();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _atualizacao?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _pausada = true;
      _atualizacao?.cancel();
    } else if (state == AppLifecycleState.resumed && _pausada) {
      _pausada = false;
      _carregar(silencioso: true);
    }
  }

  Future<void> _carregar({bool silencioso = false}) async {
    _atualizacao?.cancel();
    final pedido = ++_pedido;
    final incluirPassadas = _incluirPassadas;
    bool atual() => mounted && pedido == _pedido;
    if (!silencioso) {
      setState(() {
        _aCarregar = true;
        _erro = null;
      });
    }
    try {
      final reunioes = await widget.api.getReunioes(
        widget.credencial,
        incluirPassadas: incluirPassadas,
      );
      if (!atual()) return;
      final porPublicar = _porPublicar.map((r) => r['id']).toSet();
      setState(() {
        _reunioes = reunioes;
        _guardadas = false;
        _erro = null;
        _aCarregar = false;
      });
      if (_calendarioIndisponivel) {
        _recuperacaoPorAnunciar = false;
      } else if (silencioso &&
          // O aviso também desaparece quando a hora da reunião passa sem ela ter
          // sido publicada, e isso não é uma recuperação.
          reunioes.any((r) =>
              porPublicar.contains(r['id']) && r['estado_sync'] != 'alternativo')) {
        _recuperacaoPorAnunciar = true;
      }
      if (_recuperacaoPorAnunciar) _anunciarRecuperacao();
      final condominio = widget.condominioId;
      // A cache é a lista das próximas reuniões que se mostra sem API; com as
      // passadas, as assembleias antigas apareceriam como se ainda fossem acontecer.
      if (condominio != null && !incluirPassadas) await _cache.guardar(condominio, reunioes);
    } on http.ClientException {
      if (atual()) await _semApi();
    } on SocketException {
      if (atual()) await _semApi();
    } on ApiException catch (e) {
      if (!atual()) return;
      if (e.statusCode >= 500) {
        await _semApi();
      } else {
        _mostrarErro();
      }
    } on TimeoutException {
      if (atual()) await _semApi();
    } on TlsException {
      // Ex.: HandshakeException num Wi-Fi com portal; o http não a converte.
      if (atual()) await _semApi();
    } on FormatException {
      // Resposta que não é JSON (ex.: página HTML de um proxy).
      if (atual()) await _semApi();
    }
    if (atual() &&
        !_pausada &&
        (_guardadas ||
            _calendarioIndisponivel ||
            _reunioes.any(_publicacaoPendente))) {
      _atualizacao =
          Timer(intervaloAtualizacao, () => _carregar(silencioso: true));
    }
  }

  /// Só com o separador à vista. Com uma reunião ainda pendente, espera pela
  /// atualização seguinte.
  void _anunciarRecuperacao() {
    final futuras = _reunioes.where((r) => !_jaAconteceu(r));
    if (futuras.any(_publicacaoPendente)) return;
    _recuperacaoPorAnunciar = false;
    if (!(widget.ativo?.value ?? true)) return;
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    unawaited(SemanticsService.sendAnnouncement(
        View.of(context),
        futuras.any((r) => r['estado_sync'] == 'degradado')
            ? kAnuncioCalendarioComFalhas
            : kAnuncioCalendarioDisponivel,
        TextDirection.ltr));
  }

  Future<void> _semApi() async {
    final condominio = widget.condominioId;
    final guardadas = condominio == null ? null : await _cache.ler(condominio);
    if (!mounted) return;
    if (guardadas == null || guardadas.isEmpty) {
      _mostrarErro();
      return;
    }
    setState(() {
      _reunioes = guardadas;
      _guardadas = true;
      _erro = null;
      _aCarregar = false;
    });
  }

  void _mostrarErro() {
    if (!mounted) return;
    setState(() {
      _erro = 'Não foi possível carregar as reuniões.';
      _guardadas = false;
      _aCarregar = false;
    });
  }

  Future<void> _agendar() async {
    final criada = await _abrirFormulario();
    // `false`: ficou na fila sem ligação e o formulário já avisou (US-18).
    if (criada != true || !mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('Reunião agendada.')));
    await _carregar();
  }

  Future<bool?> _abrirFormulario({DateTime? dataHora, String? local}) =>
      Navigator.of(context).push<bool>(MaterialPageRoute(
        builder: (_) => NovaReuniaoScreen(
          api: widget.api,
          credencial: widget.credencial,
          fila: _fila,
          dataHoraInicial: dataHora,
          localInicial: local,
        ),
      ));

  /// US-18 (ecrã 5): uma reunião recusada abre o formulário já preenchido.
  Future<bool> _agendarDeNovo(BuildContext context, ItemFila item) async {
    final resultado = await Navigator.of(context).push<bool>(MaterialPageRoute(
      builder: (_) => NovaReuniaoScreen(
        api: widget.api,
        credencial: widget.credencial,
        fila: _fila,
        dataHoraInicial: DateTime.parse(item.dados['data_hora'] as String),
        localInicial: item.dados['local'] as String,
      ),
    ));
    if (resultado == true && mounted) await _carregar();
    return resultado != null;
  }

  /// A ata só se trata depois da assembleia: a API recusa o áudio de uma reunião
  /// futura (`409 reuniao_futura`).
  bool _jaAconteceu(Map<String, dynamic> reuniao) =>
      DateTime.parse(reuniao['data_hora'] as String).isBefore(DateTime.now());

  /// US-31: só contam as reuniões futuras, as únicas que o Worker volta a tentar.
  /// Com a lista guardada no telemóvel, o estado pode já não ser o atual.
  Iterable<Map<String, dynamic>> get _porPublicar => _guardadas
      ? const []
      : _reunioes.where((r) => r['estado_sync'] == 'alternativo' && !_jaAconteceu(r));

  bool get _calendarioIndisponivel => _porPublicar.isNotEmpty;

  Future<void> _abrirAta(Map<String, dynamic> reuniao) async {
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => AtaScreen(
        api: widget.api,
        credencial: widget.credencial,
        reuniao: reuniao,
        fila: _fila,
      ),
    ));
  }

  Widget _caixa(IconData icone, String texto, Color fundo, Color cor) =>
      Container(
        width: double.infinity,
        margin: const EdgeInsets.only(top: 8),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration:
            BoxDecoration(color: fundo, borderRadius: BorderRadius.circular(8)),
        child: Row(children: [
          Icon(icone, size: 18, color: cor),
          const SizedBox(width: 8),
          Expanded(child: Text(texto, style: TextStyle(color: cor))),
        ]),
      );

  Widget _estado(String? estado) => switch (estado) {
        'sincronizada' => _caixa(Icons.event_available,
            estadoPublicacao(estado), sucessoFundo, sucessoTexto),
        'alternativo' || 'degradado' => _caixa(Icons.warning_amber_rounded,
            estadoPublicacao(estado), avisoFundo, avisoTexto),
        _ => _caixa(
            Icons.schedule, estadoPublicacao(estado), avisoFundo, avisoTexto),
      };

  Widget _nota(ColorScheme scheme, String texto) => Padding(
        padding: const EdgeInsets.only(top: 4, bottom: 8),
        child: Text(texto, style: TextStyle(color: scheme.onSurfaceVariant)),
      );

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final Widget lista;
    if (_aCarregar) {
      lista = const Center(child: CircularProgressIndicator());
    } else if (_erro != null) {
      lista = Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(_erro!, textAlign: TextAlign.center),
          TextButton(
              onPressed: _carregar, child: const Text('Tentar novamente')),
        ]),
      );
    } else if (_reunioes.isEmpty) {
      lista = Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.event_outlined,
                size: 56, color: scheme.onSurfaceVariant),
            const SizedBox(height: 12),
            Text(
                _incluirPassadas
                    ? 'Ainda não há reuniões.'
                    : 'Ainda não há reuniões agendadas.',
                textAlign: TextAlign.center,
                style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 16)),
          ]),
        ),
      );
    } else {
      lista = RefreshIndicator(
        onRefresh: _carregar,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (_guardadas)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: _caixa(
                  Icons.cloud_off,
                  'Não foi possível atualizar. A mostrar dados guardados no dispositivo.',
                  avisoFundo,
                  avisoTexto,
                ),
              ),
            if (_calendarioIndisponivel)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Semantics(
                  container: true,
                  liveRegion: true,
                  child: _caixa(Icons.warning_amber_rounded,
                      kAvisoCalendarioIndisponivel, avisoFundo, avisoTexto),
                ),
              ),
            for (final r in _reunioes)
              Card(
                // Sem chave, o TalkBack perde o foco do cartão quando o aviso
                // acima aparece ou desaparece.
                key: ValueKey(r['id']),
                margin: const EdgeInsets.only(bottom: 10),
                child: InkWell(
                  onTap: _jaAconteceu(r) ? () => _abrirAta(r) : null,
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('Assembleia de condóminos',
                              style: TextStyle(
                                  fontWeight: FontWeight.w600, fontSize: 16)),
                          const SizedBox(height: 4),
                          Text(
                              '${formatarReuniao(r['data_hora'] as String)}\n${r['local']}',
                              style: TextStyle(color: scheme.onSurfaceVariant)),
                          // Com a lista guardada, o estado pode já não ser o atual.
                          if (!_guardadas) _estado(r['estado_sync'] as String?),
                        ]),
                  ),
                ),
              ),
            if (_guardadas)
              _nota(
                  scheme, 'A sincronização será tentada quando houver ligação.')
            else ...[
              if (_reunioes.any(_publicacaoPendente))
                _nota(scheme, 'A sincronização é automática.'),
              if (_reunioes.any((r) => r['estado_sync'] == 'alternativo'))
                _nota(scheme, 'A API mantém os dados da reunião.'),
            ],
          ],
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Reuniões')),
      body: Column(children: [
        FaixaPorEnviar(
          fila: _fila,
          autor: SessaoEnvio(credencial: widget.credencial, administrador: true).autor,
          agendarDeNovo: _agendarDeNovo,
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Mostrar reuniões passadas'),
            value: _incluirPassadas,
            onChanged: (valor) {
              setState(() => _incluirPassadas = valor);
              _carregar();
            },
          ),
        ),
        Expanded(child: lista),
      ]),
      bottomNavigationBar: _aCarregar
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: FilledButton.icon(
                  onPressed: _agendar,
                  icon: const Icon(Icons.add),
                  label: const Text('Agendar reunião'),
                  style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 14)),
                ),
              ),
            ),
    );
  }
}

// --- US-27: lista do residente e lembretes ------------------------------------

const kExplicacaoLembretes = 'A app avisa 24 horas antes de cada assembleia, mesmo sem internet. '
    'Para isso, precisa de autorização para mostrar notificações.';
const kAvisoLembretesDesligados = 'Lembretes desligados. Para receber um aviso 24 horas antes de '
    'cada assembleia, ative as notificações do DomusCast nas definições do telemóvel.';
const kAnuncioPedidoRecusado = 'Lembretes desligados. Para os ativar, use Abrir definições.';
const kAvisoListaGuardada ='Não foi possível atualizar. A mostrar dados guardados no dispositivo.';

/// A API não respondeu (sem ligação, timeout, TLS, 5xx ou resposta que não é
/// JSON): mostra-se a lista guardada, como no administrador (US-28).
bool _semRespostaDaApi(Object e) =>
    e is http.ClientException ||
    e is SocketException ||
    e is TimeoutException ||
    e is TlsException ||
    e is FormatException ||
    (e is ApiException && e.statusCode >= 500);

String _dois(int v) => v.toString().padLeft(2, '0');

/// "Lembrete a 04/12 às 19:00", na hora local.
String _textoLembrete(LembreteReuniao l) {
  final d = l.quando.toLocal();
  return 'Lembrete a ${_dois(d.day)}/${_dois(d.month)} às ${_dois(d.hour)}:${_dois(d.minute)}';
}

class _ReunioesResidente extends StatefulWidget {
  final ApiService api;
  final String credencial;
  final CacheReunioes? cache;
  final Lembretes lembretes;
  final VoidCallback? onAcessoRemovido;
  final ValueListenable<bool>? ativo;

  const _ReunioesResidente({
    required this.api,
    required this.credencial,
    required this.lembretes,
    this.cache,
    this.onAcessoRemovido,
    this.ativo,
  });

  @override
  State<_ReunioesResidente> createState() => _ReunioesResidenteState();
}

class _ReunioesResidenteState extends State<_ReunioesResidente> with WidgetsBindingObserver {
  late final CacheReunioes _cache = widget.cache ?? SqliteCacheReunioes();
  List<Map<String, dynamic>> _reunioes = [];
  bool _aCarregar = true;
  String? _erro;

  /// A API não respondeu e a lista vem do telemóvel (ecrã 5 do wireframe).
  bool _guardadas = false;
  Timer? _atualizacao;
  bool _pausada = false;

  /// `null` se o telemóvel não tem notificações: sem pedido nem aviso.
  bool? _autorizados;

  /// "Ativar lembretes" já pediu e não ficou autorizado: o botão abre as definições.
  bool _pedidoRecusado = false;

  /// Os lembretes das reuniões da lista, por id da reunião.
  Map<int, LembreteReuniao> _lembretes = {};

  /// A explicação espera que o separador fique visível: o ecrã principal
  /// constrói todos os separadores ao arrancar.
  bool _explicacaoPendente = false;

  /// A explicação está aberta: outra lista que chegue entretanto não a repete.
  bool _aExplicar = false;

  /// US-26: "Atas" escolhido em vez de "Próximas".
  bool _atas = false;

  /// Número do último pedido: ao voltar à app e puxar para atualizar, uma
  /// resposta mais lenta de um pedido anterior é ignorada (como no administrador).
  int _pedido = 0;

  bool get _visivel => widget.ativo?.value ?? true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.ativo?.addListener(_mudouVisibilidade);
    _carregar();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.ativo?.removeListener(_mudouVisibilidade);
    _atualizacao?.cancel();
    super.dispose();
  }

  /// Abrir o separador atualiza a lista: o ecrã principal constrói-o ao
  /// arrancar, e uma reunião agendada entretanto não aparecia nem tinha lembrete.
  void _mudouVisibilidade() {
    if (!_visivel) return;
    if (_explicacaoPendente) {
      _explicacaoPendente = false;
      _tratarLembretes(_reunioes, agendar: !_guardadas);
    }
    _carregar(silencioso: true);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _pausada = true;
      _atualizacao?.cancel();
    } else if (state == AppLifecycleState.resumed && _pausada) {
      // Também ao voltar das definições, depois de "Ativar lembretes".
      _pausada = false;
      _carregar(silencioso: true);
    }
  }

  Future<void> _carregar({bool silencioso = false}) async {
    _atualizacao?.cancel();
    final pedido = ++_pedido;
    bool atual() => mounted && pedido == _pedido;
    if (!silencioso) {
      setState(() {
        _aCarregar = true;
        _erro = null;
      });
    }
    try {
      final reunioes = await widget.api.getReunioes(widget.credencial);
      if (!atual()) return;
      setState(() {
        _reunioes = reunioes;
        _guardadas = false;
        _erro = null;
        _aCarregar = false;
      });
      await _cache.guardar(kListaResidente, reunioes);
      if (!atual()) return;
      await _tratarLembretes(reunioes, agendar: true);
    } on ApiException catch (e) {
      final aoRemover = widget.onAcessoRemovido;
      if (e.statusCode == 401 && aoRemover != null) {
        // O ecrã principal mostra "O seu acesso foi removido".
        _mostrarErro();
        aoRemover();
        return;
      }
      if (!atual()) return;
      if (_semRespostaDaApi(e)) {
        await _semApi(atual);
      } else {
        _mostrarErro();
      }
    } catch (e) {
      if (!atual()) return;
      if (!_semRespostaDaApi(e)) {
        // Ex.: um proxy responde 200 com JSON que não é a lista. Sem isto, o
        // erro escapava e o separador ficava a carregar para sempre.
        debugPrint('US-27: resposta inesperada de GET /reunioes (${e.runtimeType})');
      }
      await _semApi(atual);
    }
    if (atual() && !_pausada && _guardadas) {
      _atualizacao = Timer(intervaloAtualizacao, () => _carregar(silencioso: true));
    }
  }

  Future<void> _semApi(bool Function() atual) async {
    final guardadas = await _cache.ler(kListaResidente);
    // A lista guardada pode ter dias: só as reuniões de hoje em diante.
    final agora = DateTime.now();
    final hoje = DateTime(agora.year, agora.month, agora.day);
    final futuras = (guardadas ?? [])
        .where((r) => !DateTime.parse(r['data_hora'] as String).toLocal().isBefore(hoje))
        .toList();
    if (!atual()) return;
    if (futuras.isEmpty) {
      _mostrarErro();
      return;
    }
    setState(() {
      _reunioes = futuras;
      _guardadas = true;
      _erro = null;
      _aCarregar = false;
    });
    await _tratarLembretes(futuras, agendar: false);
  }

  void _mostrarErro() {
    if (!mounted) return;
    setState(() {
      _erro = 'Não foi possível carregar as reuniões.';
      _guardadas = false;
      _aCarregar = false;
    });
  }

  /// Com a lista da API ([agendar]), os lembretes passam a ser os desta lista.
  /// Na primeira vez sem autorização, explica antes de a pedir.
  Future<void> _tratarLembretes(List<Map<String, dynamic>> reunioes, {required bool agendar}) async {
    // Calculados de novo depois de cada espera: a explicação pode ficar aberta
    // até depois da hora de um lembrete.
    var lista = reunioes;
    List<LembreteReuniao> lembretes() => lembretesDasReunioes(lista, agora: DateTime.now());
    bool? autorizados;
    try {
      autorizados = await widget.lembretes.autorizados();
      if (!autorizados && agendar && lembretes().isNotEmpty && !await widget.lembretes.jaExplicado()) {
        // A explicação já está aberta (ex.: ao abrir o separador): quem a abriu
        // trata da resposta.
        if (_aExplicar) return;
        if (!_visivel) {
          _explicacaoPendente = true;
          return;
        }
        autorizados = await _explicarEPedir();
        // Uma lista da API recebida com a explicação aberta substitui esta.
        if (mounted && !_guardadas) lista = _reunioes;
      }
      if (autorizados && agendar) await widget.lembretes.sincronizar(lembretes());
    } catch (_) {
      // Sem notificações neste telemóvel: a lista funciona na mesma.
      autorizados = null;
    }
    if (!mounted) return;
    setState(() {
      _autorizados = autorizados;
      _lembretes = {for (final l in lembretes()) l.id: l};
    });
  }

  Future<bool> _explicarEPedir() async {
    if (!mounted) return false;
    _aExplicar = true;
    try {
      final continuar = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Lembretes das assembleias'),
          content: const Text(kExplicacaoLembretes),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Agora não')),
            TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Continuar')),
          ],
        ),
      );
      await widget.lembretes.marcarExplicado();
      if (continuar != true) return false;
      return await widget.lembretes.pedirAutorizacao();
    } finally {
      _aExplicar = false;
    }
  }

  /// "Ativar lembretes": volta a pedir. O plugin devolve false tanto numa recusa
  /// como quando o Android já não pergunta, por isso a app não abre as
  /// definições logo a seguir: o botão passa a "Abrir definições". Ao regressar,
  /// a lista volta a verificar a autorização.
  Future<void> _ativar() async {
    try {
      if (_pedidoRecusado) {
        await widget.lembretes.abrirDefinicoes();
        return;
      }
      if (!await widget.lembretes.pedirAutorizacao()) {
        if (!mounted) return;
        setState(() => _pedidoRecusado = true);
        // Depois do pedido do Android, o TalkBack devolve o foco ao separador e
        // não lê o botão: a mudança é anunciada.
        unawaited(SemanticsService.sendAnnouncement(
            View.of(context), kAnuncioPedidoRecusado, TextDirection.ltr));
        return;
      }
      // Também com a lista guardada, que é a última que a API enviou: sem isto,
      // os cartões diziam "Lembrete a ..." sem nada agendado no telemóvel.
      final lembretes = lembretesDasReunioes(_reunioes, agora: DateTime.now());
      await widget.lembretes.sincronizar(lembretes);
      if (mounted) {
        setState(() {
          _autorizados = true;
          _lembretes = {for (final l in lembretes) l.id: l};
        });
      }
    } catch (_) {
      return;
    }
  }

  Widget _caixa(IconData icone, String texto) => Semantics(
        container: true,
        liveRegion: true,
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(color: avisoFundo, borderRadius: BorderRadius.circular(8)),
          child: Row(children: [
            Icon(icone, size: 18, color: avisoTexto),
            const SizedBox(width: 8),
            Expanded(child: Text(texto, style: const TextStyle(color: avisoTexto))),
          ]),
        ),
      );

  Widget _cartao(ColorScheme scheme, Map<String, dynamic> r) {
    final lembrete = _autorizados == true ? _lembretes[r['id']] : null;
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Assembleia de condóminos',
              style: TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
          const SizedBox(height: 4),
          Text('${formatarReuniao(r['data_hora'] as String)}\n${r['local']}',
              style: TextStyle(color: scheme.onSurfaceVariant)),
          if (lembrete != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Row(children: [
                Icon(Icons.notifications_outlined, size: 18, color: scheme.primary),
                const SizedBox(width: 6),
                Text(_textoLembrete(lembrete), style: TextStyle(color: scheme.primary)),
              ]),
            ),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final Widget corpo;
    if (_aCarregar) {
      corpo = const Center(child: CircularProgressIndicator());
    } else if (_erro != null) {
      corpo = Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(_erro!, textAlign: TextAlign.center),
          TextButton(onPressed: _carregar, child: const Text('Tentar novamente')),
        ]),
      );
    } else if (_reunioes.isEmpty) {
      corpo = Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.event_outlined, size: 56, color: scheme.onSurfaceVariant),
            const SizedBox(height: 12),
            Text('Ainda não há reuniões agendadas.',
                textAlign: TextAlign.center,
                style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 16)),
          ]),
        ),
      );
    } else {
      final desligados = _autorizados == false && _lembretes.isNotEmpty;
      corpo = RefreshIndicator(
        // Silencioso: a lista fica visível com o indicador do gesto.
        onRefresh: () => _carregar(silencioso: true),
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (_guardadas) ...[
              _caixa(Icons.cloud_off, kAvisoListaGuardada),
              const SizedBox(height: 10),
            ],
            if (desligados) ...[
              _caixa(Icons.notifications_off_outlined, kAvisoLembretesDesligados),
              const SizedBox(height: 8),
              OutlinedButton(
                onPressed: _ativar,
                child: Text(_pedidoRecusado ? 'Abrir definições' : 'Ativar lembretes'),
              ),
              const SizedBox(height: 10),
            ],
            for (final r in _reunioes) _cartao(scheme, r),
          ],
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Reuniões')),
      body: Column(children: [
        // US-26: o residente já procura a assembleia neste separador (refinamento).
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: SizedBox(
            width: double.infinity,
            child: SegmentedButton<bool>(
              showSelectedIcon: false,
              style: SegmentedButton.styleFrom(
                backgroundColor: Colors.white,
                selectedBackgroundColor: scheme.primary,
                selectedForegroundColor: scheme.onPrimary,
              ),
              segments: const [
                ButtonSegment(value: false, label: Text('Próximas')),
                ButtonSegment(value: true, label: Text('Atas')),
              ],
              selected: {_atas},
              onSelectionChanged: (s) => setState(() => _atas = s.single),
            ),
          ),
        ),
        Expanded(
          // Sem cópia offline: a lista de atas é pedida sempre que se abre.
          child: _atas
              ? AtasAprovadas(
                  api: widget.api,
                  credencial: widget.credencial,
                  onAcessoRemovido: widget.onAcessoRemovido,
                  ativo: widget.ativo,
                )
              : corpo,
        ),
      ]),
      bottomNavigationBar: _atas ? null : SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: OutlinedButton.icon(
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => CalendarioScreen(
                api: widget.api,
                credencial: widget.credencial,
                onAcessoRemovido: widget.onAcessoRemovido,
              ),
            )),
            icon: const Icon(Icons.calendar_month_outlined),
            label: const Text('Subscrever no calendário'),
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 14),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
          ),
        ),
      ),
    );
  }
}
