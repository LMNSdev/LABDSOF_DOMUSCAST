import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../local/envio_fila.dart';
import '../local/queue_db.dart';
import '../local/reunioes_cache.dart';
import '../services/api_service.dart';
import 'ata_screen.dart';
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
/// Residente: o aviso (ver as reuniões é a US-27) e "Subscrever no calendário"
/// (US-29), com a [credencialResidente] da sua sessão; se o administrador o
/// removeu (US-23), [onAcessoRemovido].
class ReunioesScreen extends StatelessWidget {
  final ApiService? api;
  final String? credencial;
  final String? credencialResidente;
  final int? condominioId;
  final CacheReunioes? cache;
  final VoidCallback? onAcessoRemovido;

  /// US-18: fila local das reuniões e do áudio por enviar (administrador).
  final FilaLocal? fila;

  const ReunioesScreen({
    super.key,
    this.api,
    this.credencial,
    this.credencialResidente,
    this.condominioId,
    this.cache,
    this.onAcessoRemovido,
    this.fila,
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
          fila: fila);
    }
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    final credencialResidente = this.credencialResidente;
    return Scaffold(
      appBar: AppBar(title: const Text('Reuniões')),
      bottomNavigationBar: api == null || credencialResidente == null
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: OutlinedButton.icon(
                  onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => CalendarioScreen(
                      api: api,
                      credencial: credencialResidente,
                      onAcessoRemovido: onAcessoRemovido,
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
  String dois(int v) => v.toString().padLeft(2, '0');
  return '${formatarData(d)} às ${dois(d.hour)}:${dois(d.minute)}';
}

/// Estado da publicação no calendário externo (US-28), visível ao administrador.
String estadoPublicacao(String? estado) => switch (estado) {
      'sincronizada' => 'Sincronizada com o calendário',
      'alternativo' => 'Serviço externo indisponível. Disponível no feed iCal.',
      _ => 'Publicação pendente',
    };

/// Enquanto houver reuniões pendentes ou a API não responder, a lista volta a
/// ser pedida com este intervalo.
const intervaloAtualizacao = Duration(seconds: 30);

bool _publicacaoPendente(Map<String, dynamic> r) =>
    !const {'sincronizada', 'alternativo'}.contains(r['estado_sync']);

class _ReunioesAdmin extends StatefulWidget {
  final ApiService api;
  final String credencial;

  /// Sem condomínio não se guarda nem se mostra nenhuma lista do telemóvel.
  final int? condominioId;
  final CacheReunioes? cache;
  final FilaLocal? fila;

  const _ReunioesAdmin(
      {required this.api,
      required this.credencial,
      this.condominioId,
      this.cache,
      this.fila});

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
      setState(() {
        _reunioes = reunioes;
        _guardadas = false;
        _erro = null;
        _aCarregar = false;
      });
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
        (_guardadas || _reunioes.any(_publicacaoPendente))) {
      _atualizacao =
          Timer(intervaloAtualizacao, () => _carregar(silencioso: true));
    }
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
        'alternativo' => _caixa(Icons.warning_amber_rounded,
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
            for (final r in _reunioes)
              Card(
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
