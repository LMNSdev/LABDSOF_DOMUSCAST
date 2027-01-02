import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../services/api_service.dart';
import '../widgets/estado_badge.dart';
import 'marcar_duplicado_screen.dart';
import 'mudar_estado_screen.dart';
import 'novo_aviso_screen.dart';
import 'ocultar_reporte_screen.dart';

class ReporteDetalheScreen extends StatefulWidget {
  final ApiService api;
  final String? credencial;
  final int reporteId;
  final VoidCallback? onAcessoRemovido;

  /// US-05: só o administrador vê «Mudar estado» e as outras ações (US-22, US-32).
  final bool podeMudarEstado;

  /// US-18: o reporte tal como veio na lista (talvez a guardada). Sem ligação,
  /// o detalhe mostra estes dados, sem o histórico, que não é guardado.
  final Map<String, dynamic>? reporteGuardado;

  /// US-32: a API respondeu que o reporte já não está disponível; quem tiver
  /// uma cópia (a lista) retira-a.
  final void Function(int reporteId)? onIndisponivel;

  const ReporteDetalheScreen({
    super.key,
    required this.api,
    required this.reporteId,
    this.credencial,
    this.onAcessoRemovido,
    this.podeMudarEstado = false,
    this.reporteGuardado,
    this.onIndisponivel,
  });

  @override
  State<ReporteDetalheScreen> createState() => _ReporteDetalheScreenState();
}

class _ReporteDetalheScreenState extends State<ReporteDetalheScreen>
    with WidgetsBindingObserver {
  Map<String, dynamic>? _reporte;
  Uint8List? _foto;
  String? _fotoCarregadaUrl;
  String? _fotoAltCarregado;
  String? _erro;
  bool _loading = true;
  bool _refreshing = false;

  /// US-32: depois de um 404, a cópia da lista não volta ao ecrã sem ligação.
  bool _indisponivel = false;
  Timer? _timer;

  /// «Atualizar reporte» está aberto por cima deste ecrã.
  bool _formularioAberto = false;

  /// Os dados vêm da lista (US-18): sem histórico nem ações até a API responder.
  bool _daLista = false;

  /// US-14: o que ficou por publicar no aviso de risco, para não se perder ao sair.
  final _rascunhoAviso = RascunhoAviso();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _iniciarTimer();
    _load();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _timer?.cancel();
    _timer = null;
    // Com «Atualizar reporte» aberto por cima, o detalhe não atualiza: o timer
    // volta a ser criado quando o formulário fecha.
    if (state == AppLifecycleState.resumed && !_formularioAberto) {
      _iniciarTimer();
      _load();
    }
  }

  void _iniciarTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 30), (_) => _load());
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _load() async {
    if (_refreshing) return;
    _refreshing = true;
    setState(() {
      _loading = _reporte == null;
      _erro = null;
    });
    try {
      final reporte = await widget.api.getReporte(
        widget.reporteId,
        credencial: widget.credencial,
      );
      final fotoUrl = reporte['foto_url'] as String?;
      Uint8List? novaFoto;
      if (fotoUrl != null && (_foto == null || _fotoCarregadaUrl != fotoUrl)) {
        try {
          novaFoto = await widget.api.getReporteFoto(
            widget.reporteId,
            credencial: widget.credencial,
          );
        } on Exception {
          // O reporte continua legível se a foto estiver temporariamente indisponível.
        }
      }
      if (!mounted) return;
      setState(() {
        _reporte = reporte;
        if (fotoUrl == null) {
          _foto = null;
          _fotoCarregadaUrl = null;
          _fotoAltCarregado = null;
        } else if (novaFoto != null) {
          _foto = novaFoto;
          _fotoCarregadaUrl = fotoUrl;
          _fotoAltCarregado = reporte['foto_alt'] as String?;
        }
        _loading = false;
        _daLista = false;
        _indisponivel = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.statusCode == 401 && widget.onAcessoRemovido != null) {
        widget.onAcessoRemovido!();
        return;
      }
      if (e.statusCode == 404) {
        // US-32: o administrador pode ocultar o reporte com o detalhe aberto. Os
        // dados e a foto saem do ecrã, em vez de ficarem como «sem ligação».
        widget.onIndisponivel?.call(widget.reporteId);
        setState(() {
          _indisponivel = true;
          _reporte = null;
          _foto = null;
          _fotoCarregadaUrl = null;
          _fotoAltCarregado = null;
          _erro = 'Este reporte já não está disponível.';
          _loading = false;
        });
        return;
      }
      if (_reporte != null && e.statusCode != 401) {
        _avisarFalha();
        return;
      }
      if (e.statusCode >= 500 && _usarDaLista()) return;
      setState(() {
        _erro = e.statusCode == 401
            ? 'A sua sessão já não é válida.'
            : 'Não foi possível carregar o reporte. Verifique a ligação.';
        _loading = false;
      });
    } on Exception {
      if (!mounted) return;
      if (_reporte != null) {
        if (!_daLista) _avisarFalha();
        setState(() => _loading = false);
        return;
      }
      if (_usarDaLista()) return;
      setState(() {
        _erro = 'Não foi possível carregar o reporte. Verifique a ligação.';
        _loading = false;
      });
    } finally {
      _refreshing = false;
    }
  }

  /// Abre um ecrã de ação do administrador (US-05, US-14, US-22 ou US-32) e, se a
  /// API confirmou, mostra logo o reporte devolvido e a [confirmacao]. Sem
  /// confirmação, volta a carregar o detalhe. Se o ecrã não devolve um reporte,
  /// [aplicar] diz como fica o reporte com o que foi devolvido.
  ///
  /// A confirmação aparece numa barra no fundo do ecrã: por baixo do histórico,
  /// uma foto podia deixá-la fora do ecrã e o TalkBack não a anunciava.
  Future<void> _abrirAcao(
    Widget ecra,
    String confirmacao, {
    Map<String, dynamic> Function(Map<String, dynamic> devolvido)? aplicar,
  }) async {
    _timer?.cancel();
    _timer = null;
    _formularioAberto = true;
    // A confirmação anterior deixa de valer: só volta a aparecer se a API
    // confirmar esta nova ação.
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    final resultado = await Navigator.of(context).push<Object>(
      MaterialPageRoute(builder: (_) => ecra),
    );
    _formularioAberto = false;
    if (!mounted) return;
    _iniciarTimer();
    if (resultado is! Map<String, dynamic>) {
      await _load();
      return;
    }
    setState(() => _reporte = aplicar == null ? resultado : aplicar(resultado));
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(confirmacao), duration: const Duration(seconds: 6)));
  }

  /// US-05: «Atualizar reporte».
  Future<void> _mudarEstado(Map<String, dynamic> reporte) => _abrirAcao(
    MudarEstadoScreen(
      api: widget.api,
      credencial: widget.credencial!,
      reporteId: widget.reporteId,
      estadoAtual: reporte['estado'] as String,
      temAviso: reporte['aviso_ativo_id'] != null,
    ),
    'Alteração guardada. O histórico não pode ser editado.',
  );

  /// US-22: escolher o original e confirmar.
  Future<void> _marcarDuplicado(Map<String, dynamic> reporte) => _abrirAcao(
    EscolherOriginalScreen(
      api: widget.api,
      credencial: widget.credencial!,
      reporte: reporte,
    ),
    'Reporte marcado como duplicado. O autor passou a co-reporter do original.',
  );

  /// US-14: publicar um aviso de risco ligado a este reporte.
  Future<void> _criarAviso() => _abrirAcao(
    NovoAvisoScreen(
      api: widget.api,
      credencial: widget.credencial!,
      rascunho: _rascunhoAviso,
      reporteId: widget.reporteId,
    ),
    'Aviso publicado. Todos os residentes o podem ver em Avisos.',
    aplicar: (aviso) => {...?_reporte, 'aviso_ativo_id': aviso['id']},
  );

  /// US-32: ocultar ou repor, com o motivo.
  Future<void> _ocultar(bool ocultar) => _abrirAcao(
    OcultarReporteScreen(
      api: widget.api,
      credencial: widget.credencial!,
      reporteId: widget.reporteId,
      ocultar: ocultar,
      temAviso: _reporte?['aviso_ativo_id'] != null,
    ),
    ocultar
        ? 'Reporte ocultado. Os residentes deixaram de o ver.'
        : 'Reporte reposto. Os residentes voltam a vê-lo.',
  );

  /// US-22: abre o original de um duplicado.
  void _abrirOriginal(int id) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ReporteDetalheScreen(
          api: widget.api,
          credencial: widget.credencial,
          reporteId: id,
          onAcessoRemovido: widget.onAcessoRemovido,
          podeMudarEstado: widget.podeMudarEstado,
          onIndisponivel: widget.onIndisponivel,
        ),
      ),
    );
  }

  String _coReporter(Map<String, dynamic> c) => c['removido'] == true
      ? 'Residente removido, fração ${c['fracao']}'
      : '${c['nome']}, fração ${c['fracao']}';

  /// Sem ligação (ou com a API em baixo) e sem o reporte carregado: mostra o
  /// da lista, se houver. Um 4xx não o usa.
  bool _usarDaLista() {
    final guardado = widget.reporteGuardado;
    if (guardado == null || _indisponivel) return false;
    setState(() {
      _reporte = guardado;
      _daLista = true;
      _loading = false;
    });
    return true;
  }

  void _avisarFalha() {
    setState(() => _loading = false);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Sem ligação. A mostrar o último reporte.')),
    );
  }

  String _data(dynamic value) {
    if (value is! String) return '';
    final date = DateTime.tryParse(value)?.toLocal();
    if (date == null) return '';
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(date.day)}/${two(date.month)}/${date.year} às ${two(date.hour)}:${two(date.minute)}';
  }

  String _estado(dynamic value) => switch (value) {
    'em_curso' => 'Em curso',
    'resolvido' => 'Resolvido',
    _ => 'Aberto',
  };

  /// US-32: ocultar e repor não mudam o estado; a entrada mostra a ação.
  String _tituloHistorico(Map<String, dynamic> item) => switch (item['acao']) {
    'ocultado' => 'Ocultado',
    'reposto' => 'Reposto',
    _ => _estado(item['estado_novo']),
  };

  String _autor(Map<String, dynamic> r) {
    if (r['meu'] == true) return 'O meu reporte';
    if (r['autor_removido'] == true) {
      return r['fracao'] == null
          ? 'Residente removido'
          : 'Residente removido, fração ${r['fracao']}';
    }
    final nome = r['autor_nome'] as String? ?? 'Residente';
    final fracao = r['fracao'] as String?;
    return fracao == null ? nome : '$nome, fração $fracao';
  }

  @override
  Widget build(BuildContext context) {
    final r = _reporte;
    final oculto = r?['oculto'] == true;
    final acoesAdmin = !_daLista && widget.podeMudarEstado && widget.credencial != null;
    return Scaffold(
      appBar: AppBar(title: Text('Reporte #${widget.reporteId}')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _erro != null
          ? Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // US-32: o reporte pode desaparecer com o detalhe aberto; o TalkBack anuncia-o.
                  Semantics(liveRegion: true, child: Text(_erro!)),
                  const SizedBox(height: 12),
                  OutlinedButton(
                    onPressed: _load,
                    child: const Text('Tentar novamente'),
                  ),
                ],
              ),
            )
          : r == null
          ? const SizedBox.shrink()
          : ListView(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
              children: [
                Text(
                  r['descricao'] as String? ?? '',
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      EstadoBadge(r['estado'] as String?, tamanho: 14),
                      if (oculto) const OcultoBadge(tamanho: 14),
                      // US-14: no topo, porque o histórico pode empurrar o resto para
                      // fora do ecrã. A API só o indica ao administrador.
                      if (r['aviso_ativo_id'] != null)
                        const RiscoBadge(texto: 'Com aviso de risco', tamanho: 14),
                    ],
                  ),
                ),
                if (r['duplicado_de_id'] != null) ...[
                  const SizedBox(height: 8),
                  // US-22, ecrã 4: a ligação ao original, para todos os papéis.
                  Semantics(
                    link: true,
                    child: InkWell(
                      onTap: () => _abrirOriginal(r['duplicado_de_id'] as int),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Row(
                          children: [
                            Icon(Icons.link, size: 20, color: Theme.of(context).colorScheme.primary),
                            const SizedBox(width: 6),
                            Text(
                              'Reporte duplicado do #${r['duplicado_de_id']}',
                              style: TextStyle(
                                fontWeight: FontWeight.w600,
                                color: Theme.of(context).colorScheme.primary,
                                decoration: TextDecoration.underline,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
                if (_foto != null) ...[
                  const SizedBox(height: 12),
                  Semantics(
                    label: _fotoAltCarregado ?? 'Foto do reporte',
                    image: true,
                    child: Image.memory(_foto!, fit: BoxFit.contain),
                  ),
                ] else if (r['foto_url'] != null) ...[
                  Text(_daLista ? 'Foto disponível com ligação.' : 'Foto indisponível.'),
                ],
                const SizedBox(height: 16),
                Card(
                  margin: EdgeInsets.zero,
                  elevation: 0,
                  color: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _autor(r),
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Criado: ${_data(r['criado_em'])}',
                          style: _secundario,
                        ),
                        Text(
                          'Atualizado: ${_data(r['atualizado_em'])}',
                          style: _secundario,
                        ),
                        // US-22: só o administrador recebe a lista.
                        if ((r['co_reporters'] as List<dynamic>?)?.isNotEmpty == true) ...[
                          const SizedBox(height: 10),
                          MergeSemantics(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  'Também reportado por',
                                  style: TextStyle(fontWeight: FontWeight.w600),
                                ),
                                for (final c in r['co_reporters'] as List<dynamic>)
                                  Text(_coReporter(c as Map<String, dynamic>), style: _secundario),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 24),
                Semantics(
                  header: true,
                  child: Text(
                    'Histórico',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                if (_daLista)
                  Semantics(
                    liveRegion: true,
                    child: const Text('O histórico precisa de ligação.', style: _secundario),
                  ),
                for (final item
                    in (r['historico'] as List<dynamic>? ?? []).reversed)
                  _EntradaHistorico(
                    titulo: _tituloHistorico(item as Map<String, dynamic>),
                    quando: item['estado_anterior'] == null &&
                            item['autor_tipo'] == 'sistema'
                        ? '${_data(item['criado_em'])}, estado inicial'
                        // US-19: só o administrador recebe `autor_nome`.
                        : item['autor_nome'] != null
                            ? '${_data(item['criado_em'])}, por ${item['autor_nome']}'
                            : _data(item['criado_em']),
                    nota: item['nota'] as String?,
                  ),
                if (acoesAdmin) ...[
                  const SizedBox(height: 16),
                  // US-14: um aviso ativo por reporte, e só por resolver e visível.
                  if (r['aviso_ativo_id'] != null) ...[
                    Text(
                      oculto
                          ? 'Há um aviso de risco ativo. Os residentes continuam a vê-lo em '
                                'Avisos, sem o número do reporte.'
                          : 'Há um aviso de risco ativo. É arquivado quando o reporte for '
                                'resolvido.',
                    ),
                    const SizedBox(height: 12),
                  ] else if (!oculto && proximoEstado(r['estado'] as String?) != null) ...[
                    OutlinedButton(
                      onPressed: _criarAviso,
                      style: _estiloSecundario,
                      child: const Text('Criar aviso de risco'),
                    ),
                    const SizedBox(height: 10),
                  ],
                  // US-32: em qualquer estado, também num reporte Resolvido.
                  OutlinedButton(
                    onPressed: () => _ocultar(!oculto),
                    style: _estiloSecundario,
                    child: Text(oculto ? 'Repor reporte' : 'Ocultar reporte'),
                  ),
                ],
              ],
            ),
      bottomNavigationBar: r != null &&
              _erro == null &&
              acoesAdmin &&
              // Enquanto está oculto, a única ação é «Repor reporte» (US-32, ecrã 3).
              !oculto &&
              proximoEstado(r['estado'] as String?) != null
          ? SafeArea(
              // Ações do administrador, fixas no fundo, enquanto o reporte não
              // está Resolvido (um duplicado fica sempre Resolvido).
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    FilledButton(
                      onPressed: () => _mudarEstado(r),
                      child: const Text('Mudar estado'),
                    ),
                    const SizedBox(height: 10),
                    OutlinedButton(
                      onPressed: () => _marcarDuplicado(r),
                      style: _estiloSecundario,
                      child: const Text('Marcar como duplicado'),
                    ),
                  ],
                ),
              ),
            )
          : null,
    );
  }
}

const _secundario = TextStyle(fontSize: 13, color: Color(0xFF5F6B7A));

final _estiloSecundario = OutlinedButton.styleFrom(
  padding: const EdgeInsets.symmetric(vertical: 16),
  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
);

/// Uma entrada do histórico com a linha à esquerda do wireframe (ecrãs 1 e 3).
/// O TalkBack lê o título (o estado, ou a ação da US-32), a data e a nota de uma só vez.
class _EntradaHistorico extends StatelessWidget {
  final String titulo;
  final String quando;
  final String? nota;

  const _EntradaHistorico({
    required this.titulo,
    required this.quando,
    this.nota,
  });

  @override
  Widget build(BuildContext context) => MergeSemantics(
    child: Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.only(left: 12, top: 2, bottom: 2),
      decoration: const BoxDecoration(
        border: Border(left: BorderSide(color: Color(0xFF9AA7BF), width: 2)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            titulo,
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 2),
          Text(quando, style: _secundario),
          if (nota?.isNotEmpty == true) ...[
            const SizedBox(height: 4),
            Text(nota!),
          ],
        ],
      ),
    ),
  );
}
