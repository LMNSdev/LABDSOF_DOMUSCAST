import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../local/reunioes_cache.dart';
import '../services/api_service.dart';
import '../theme.dart';
import 'ata_screen.dart';
import 'nova_reuniao_screen.dart';

/// Separador "Reuniões".
///
/// Administrador (com [credencial]): lista das reuniões de hoje em diante, com o
/// estado da publicação no calendário (US-28), e "Agendar reunião" (US-13). Por
/// baixo, as reuniões anteriores; tocar numa reunião abre a ata (US-24). Se a API
/// não responder, mostra a última lista do seu condomínio ([condominioId]) guardada
/// no telemóvel ([cache]).
/// Residente: por agora só o aviso; ver as reuniões é a US-27.
class ReunioesScreen extends StatelessWidget {
  final ApiService? api;
  final String? credencial;
  final int? condominioId;
  final CacheReunioes? cache;

  const ReunioesScreen({super.key, this.api, this.credencial, this.condominioId, this.cache});

  @override
  Widget build(BuildContext context) {
    final api = this.api;
    final credencial = this.credencial;
    if (api != null && credencial != null) {
      return _ReunioesAdmin(
          api: api, credencial: credencial, condominioId: condominioId, cache: cache);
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
                  textAlign: TextAlign.center, style: TextStyle(color: muted, fontSize: 16)),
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

/// Qualquer data anterior à app: com `desde`, a API devolve as reuniões criadas ou
/// alteradas desde essa data, ou seja, todas, incluindo as que já passaram (US-24).
final _desdeSempre = DateTime.utc(2000);

class _ReunioesAdmin extends StatefulWidget {
  final ApiService api;
  final String credencial;

  /// Sem condomínio não se guarda nem se mostra nenhuma lista do telemóvel.
  final int? condominioId;
  final CacheReunioes? cache;

  const _ReunioesAdmin(
      {required this.api, required this.credencial, this.condominioId, this.cache});

  @override
  State<_ReunioesAdmin> createState() => _ReunioesAdminState();
}

class _ReunioesAdminState extends State<_ReunioesAdmin> with WidgetsBindingObserver {
  late final CacheReunioes _cache = widget.cache ?? SqliteCacheReunioes();
  List<Map<String, dynamic>> _reunioes = [];
  bool _aCarregar = true;
  String? _erro;

  /// A API não respondeu e a lista vem do telemóvel (ecrã 4 do wireframe).
  bool _guardadas = false;
  Timer? _atualizacao;

  /// Em segundo plano não se pede a lista; ao voltar, pede-se logo.
  bool _pausada = false;

  /// Hoje conta como "próxima", como na lista da US-13 sem `desde`.
  bool _passou(Map<String, dynamic> r) {
    final agora = DateTime.now();
    final hoje = DateTime(agora.year, agora.month, agora.day);
    return DateTime.parse(r['data_hora'] as String).toLocal().isBefore(hoje);
  }

  List<Map<String, dynamic>> get _proximas => _reunioes.where((r) => !_passou(r)).toList();

  /// A API ordena por data; as anteriores ficam da mais recente para a mais antiga.
  List<Map<String, dynamic>> get _anteriores =>
      _reunioes.where(_passou).toList().reversed.toList();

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
    if (!silencioso) {
      setState(() {
        _aCarregar = true;
        _erro = null;
      });
    }
    try {
      final reunioes = await widget.api.getReunioes(widget.credencial, desde: _desdeSempre);
      if (!mounted) return;
      setState(() {
        _reunioes = reunioes;
        _guardadas = false;
        _erro = null;
        _aCarregar = false;
      });
      final condominio = widget.condominioId;
      if (condominio != null) await _cache.guardar(condominio, reunioes);
    } on http.ClientException {
      await _semApi();
    } on SocketException {
      await _semApi();
    } on ApiException catch (e) {
      if (e.statusCode >= 500) {
        await _semApi();
      } else {
        _mostrarErro();
      }
    } on TimeoutException {
      await _semApi();
    } on TlsException {
      // Ex.: HandshakeException num Wi-Fi com portal; o http não a converte.
      await _semApi();
    } on FormatException {
      // Resposta que não é JSON (ex.: página HTML de um proxy).
      await _semApi();
    }
    // Só as próximas esperam pela publicação no calendário.
    if (mounted && !_pausada && (_guardadas || _proximas.any(_publicacaoPendente))) {
      _atualizacao = Timer(intervaloAtualizacao, () => _carregar(silencioso: true));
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
    final criada = await Navigator.of(context).push<bool>(MaterialPageRoute(
      builder: (_) => NovaReuniaoScreen(api: widget.api, credencial: widget.credencial),
    ));
    if (criada != true || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Reunião agendada.')));
    await _carregar();
  }

  void _abrirAta(Map<String, dynamic> reuniao) {
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => AtaScreen(api: widget.api, credencial: widget.credencial, reuniao: reuniao),
    ));
  }

  Widget _caixa(IconData icone, String texto, Color fundo, Color cor) => Container(
        width: double.infinity,
        margin: const EdgeInsets.only(top: 8),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(color: fundo, borderRadius: BorderRadius.circular(8)),
        child: Row(children: [
          Icon(icone, size: 18, color: cor),
          const SizedBox(width: 8),
          Expanded(child: Text(texto, style: TextStyle(color: cor))),
        ]),
      );

  Widget _estado(String? estado) => switch (estado) {
        'sincronizada' =>
          _caixa(Icons.event_available, estadoPublicacao(estado), sucessoFundo, sucessoTexto),
        'alternativo' =>
          _caixa(Icons.warning_amber_rounded, estadoPublicacao(estado), avisoFundo, avisoTexto),
        _ => _caixa(Icons.schedule, estadoPublicacao(estado), avisoFundo, avisoTexto),
      };

  Widget _nota(ColorScheme scheme, String texto) => Padding(
        padding: const EdgeInsets.only(top: 4, bottom: 8),
        child: Text(texto, style: TextStyle(color: scheme.onSurfaceVariant)),
      );

  Widget _cartao(ColorScheme scheme, Map<String, dynamic> r, {required bool anterior}) => Card(
        margin: const EdgeInsets.only(bottom: 10),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _abrirAta(r),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Text('Assembleia de condóminos',
                      style: TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
                  const SizedBox(height: 4),
                  Text('${formatarReuniao(r['data_hora'] as String)}\n${r['local']}',
                      style: TextStyle(color: scheme.onSurfaceVariant)),
                  // Numa reunião que já passou, a publicação no calendário já não
                  // interessa; com a lista guardada, o estado pode já não ser o atual.
                  if (anterior)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text('Ver ata', style: TextStyle(color: scheme.primary)),
                    )
                  else if (!_guardadas)
                    _estado(r['estado_sync'] as String?),
                ]),
              ),
              Icon(Icons.chevron_right, color: scheme.onSurfaceVariant),
            ]),
          ),
        ),
      );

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
      corpo = RefreshIndicator(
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
            if (_proximas.isEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: Text('Ainda não há reuniões agendadas.',
                    style: TextStyle(color: scheme.onSurfaceVariant)),
              ),
            for (final r in _proximas) _cartao(scheme, r, anterior: false),
            if (_guardadas)
              _nota(scheme, 'A sincronização será tentada quando houver ligação.')
            else ...[
              if (_proximas.any(_publicacaoPendente)) _nota(scheme, 'A sincronização é automática.'),
              if (_proximas.any((r) => r['estado_sync'] == 'alternativo'))
                _nota(scheme, 'A API mantém os dados da reunião.'),
            ],
            if (_anteriores.isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 12, 4, 8),
                child: Semantics(
                  header: true,
                  child: Text('Reuniões anteriores',
                      style: TextStyle(
                          fontWeight: FontWeight.w700, color: scheme.onSurfaceVariant)),
                ),
              ),
              for (final r in _anteriores) _cartao(scheme, r, anterior: true),
            ],
          ],
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Reuniões')),
      body: corpo,
      bottomNavigationBar: _aCarregar
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: FilledButton.icon(
                  onPressed: _agendar,
                  icon: const Icon(Icons.add),
                  label: const Text('Agendar reunião'),
                  style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 14)),
                ),
              ),
            ),
    );
  }
}
