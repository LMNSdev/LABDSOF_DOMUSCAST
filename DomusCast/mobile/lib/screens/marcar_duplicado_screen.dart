import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../services/api_service.dart';
import '../widgets/estado_badge.dart';

/// Resultado de «Marcar como duplicado» quando a API não confirmou: o detalhe
/// volta a carregar o reporte para mostrar o estado real.
const voltarAoDetalhe = 'voltar';

const _borda = Color(0xFFC6CFDF);
const _secundario = TextStyle(fontSize: 13, color: Color(0xFF5F6B7A));

String _dataCurta(dynamic valor) {
  final data = valor is String ? DateTime.tryParse(valor)?.toLocal() : null;
  if (data == null) return '';
  String dois(int n) => n.toString().padLeft(2, '0');
  return '${dois(data.day)}/${dois(data.month)}';
}

String _titulo(Map<String, dynamic> r) => '#${r['id']} - ${r['descricao'] ?? ''}';

/// US-22, ecrã 2 do wireframe: o administrador escolhe o original.
///
/// Só mostra reportes do condomínio que estão Aberto ou Em curso, sem o próprio,
/// sem duplicados e sem ocultos (US-32), que o co-reporter não poderia ver. A
/// pesquisa pelo texto ou pelo `#id` é feita na app.
/// Fecha com o detalhe atualizado, com [voltarAoDetalhe] se a marcação falhou,
/// ou com `null` se o administrador desistiu.
class EscolherOriginalScreen extends StatefulWidget {
  final ApiService api;
  final String credencial;
  final Map<String, dynamic> reporte;

  const EscolherOriginalScreen({
    super.key,
    required this.api,
    required this.credencial,
    required this.reporte,
  });

  @override
  State<EscolherOriginalScreen> createState() => _EscolherOriginalScreenState();
}

class _EscolherOriginalScreenState extends State<EscolherOriginalScreen> {
  final _pesquisa = TextEditingController();
  List<Map<String, dynamic>> _candidatos = [];
  Map<String, dynamic>? _escolhido;
  bool _loading = true;
  String? _erro;

  @override
  void initState() {
    super.initState();
    _pesquisa.addListener(() => setState(() {}));
    _carregar();
  }

  @override
  void dispose() {
    _pesquisa.dispose();
    super.dispose();
  }

  Future<void> _carregar() async {
    setState(() {
      _loading = true;
      _erro = null;
    });
    try {
      final reportes = await widget.api.getReportes(credencial: widget.credencial);
      if (!mounted) return;
      setState(() {
        _candidatos = reportes
            .where((r) =>
                r['id'] != widget.reporte['id'] &&
                r['duplicado_de_id'] == null &&
                r['oculto'] != true &&
                r['estado'] != 'resolvido')
            .toList();
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _erro = 'Não foi possível carregar os reportes. Verifique a ligação.';
        _loading = false;
      });
    }
  }

  List<Map<String, dynamic>> get _visiveis {
    final termo = _pesquisa.text.trim().toLowerCase().replaceFirst('#', '');
    if (termo.isEmpty) return _candidatos;
    return _candidatos
        .where((r) =>
            '${r['id']}' == termo ||
            (r['descricao'] as String? ?? '').toLowerCase().contains(termo))
        .toList();
  }

  Future<void> _continuar() async {
    final original = _escolhido;
    if (original == null) return;
    final resultado = await Navigator.of(context).push<Object>(
      MaterialPageRoute(
        builder: (_) => ConfirmarDuplicadoScreen(
          api: widget.api,
          credencial: widget.credencial,
          reporte: widget.reporte,
          original: original,
        ),
      ),
    );
    // Cancelar no ecrã de confirmação volta à escolha; tudo o resto fecha.
    if (resultado != null && mounted) Navigator.of(context).pop(resultado);
  }

  @override
  Widget build(BuildContext context) {
    final visiveis = _visiveis;
    return Scaffold(
      appBar: AppBar(title: const Text('Escolher original')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _erro != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(_erro!, textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    OutlinedButton(onPressed: _carregar, child: const Text('Tentar novamente')),
                  ],
                ),
              ),
            )
          : ListView(
              padding: const EdgeInsets.all(20),
              children: [
                TextField(
                  controller: _pesquisa,
                  decoration: InputDecoration(
                    hintText: 'Pesquisar reportes',
                    prefixIcon: const Icon(Icons.search),
                    filled: true,
                    fillColor: Colors.white,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: const BorderSide(color: _borda),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: const BorderSide(color: _borda),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                if (_candidatos.isEmpty)
                  const Text(
                    'Não há outros reportes abertos ou em curso para escolher.',
                    style: _secundario,
                  )
                else if (visiveis.isEmpty)
                  const Text('Nenhum reporte corresponde à pesquisa.', style: _secundario),
                for (final r in visiveis) _cartao(r),
              ],
            ),
      bottomNavigationBar: _loading || _erro != null || _candidatos.isEmpty
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                child: FilledButton(
                  onPressed: _escolhido == null ? null : _continuar,
                  child: const Text('Continuar'),
                ),
              ),
            ),
    );
  }

  Widget _cartao(Map<String, dynamic> r) {
    final escolhido = _escolhido?['id'] == r['id'];
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Semantics(
        selected: escolhido,
        inMutuallyExclusiveGroup: true,
        child: Material(
          color: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: escolhido ? scheme.primary : Colors.transparent, width: 2),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => setState(() => _escolhido = r),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(_titulo(r), style: const TextStyle(fontWeight: FontWeight.w600)),
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            EstadoBadge(r['estado'] as String?),
                            const SizedBox(width: 8),
                            Text('criado ${_dataCurta(r['criado_em'])}', style: _secundario),
                          ],
                        ),
                      ],
                    ),
                  ),
                  if (escolhido) Icon(Icons.check_circle, color: scheme.primary),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// US-22, ecrãs 3 e 4 do wireframe: explica o efeito antes da ação, que não se
/// pode desfazer, e só mostra sucesso quando a API o confirma.
class ConfirmarDuplicadoScreen extends StatefulWidget {
  final ApiService api;
  final String credencial;
  final Map<String, dynamic> reporte;
  final Map<String, dynamic> original;

  const ConfirmarDuplicadoScreen({
    super.key,
    required this.api,
    required this.credencial,
    required this.reporte,
    required this.original,
  });

  @override
  State<ConfirmarDuplicadoScreen> createState() => _ConfirmarDuplicadoScreenState();
}

class _ConfirmarDuplicadoScreenState extends State<ConfirmarDuplicadoScreen> {
  bool _aEnviar = false;
  String? _falha;

  static const _semLigacao = 'Sem ligação. A marcação pode não ter sido guardada; '
      'volte ao detalhe para confirmar o estado antes de tentar novamente.';

  Future<void> _confirmar() async {
    if (_aEnviar) return;
    setState(() => _aEnviar = true);
    try {
      final detalhe = await widget.api.marcarDuplicado(
        credencial: widget.credencial,
        reporteId: widget.reporte['id'] as int,
        originalId: widget.original['id'] as int,
      );
      if (!mounted) return;
      Navigator.of(context).pop(detalhe);
      return;
    } on ApiException catch (e) {
      _mostrar(switch ((e.statusCode, e.codigo)) {
        (409, 'reporte_ja_duplicado') => 'Este reporte já foi marcado como duplicado.',
        (409, 'original_ja_duplicado') =>
          'O reporte escolhido é um duplicado. Escolha o reporte original dele.',
        (409, 'original_oculto') =>
          'O reporte escolhido está oculto aos residentes. Escolha outro original.',
        (409, 'reporte_resolvido') => 'Este reporte já está resolvido.',
        (409, 'original_resolvido') =>
          'O reporte escolhido já está resolvido. Escolha um reporte aberto ou em curso.',
        (409, _) => 'Um dos reportes foi alterado noutro dispositivo.',
        (401, _) => 'A sua sessão já não é válida.',
        (403, _) => 'Só o administrador pode marcar reportes como duplicados.',
        (404, _) => 'Um dos reportes já não existe.',
        _ => 'O serviço está indisponível. Volte ao detalhe e tente daqui a pouco.',
      });
    } on http.ClientException {
      _mostrar(_semLigacao);
    } on SocketException {
      _mostrar(_semLigacao);
    } on TimeoutException {
      _mostrar(_semLigacao);
    } catch (_) {
      // Qualquer outra falha sem confirmação da API, como na US-05.
      _mostrar(_semLigacao);
    }
  }

  void _mostrar(String falha) {
    if (!mounted) return;
    setState(() {
      _aEnviar = false;
      _falha = falha;
    });
  }

  /// Junta tudo num só nó com região ativa, para o TalkBack ler a mensagem inteira.
  Widget _anunciar(Widget child) =>
      MergeSemantics(child: Semantics(liveRegion: true, child: child));

  Widget _caixa(String texto) => Container(
    width: double.infinity,
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: Colors.white,
      border: Border.all(color: _borda),
      borderRadius: BorderRadius.circular(10),
    ),
    child: Text(texto, style: const TextStyle(fontWeight: FontWeight.w600)),
  );

  @override
  Widget build(BuildContext context) {
    final id = widget.reporte['id'];
    final originalId = widget.original['id'];
    return Scaffold(
      appBar: AppBar(title: const Text('Confirmar duplicado')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: _falha != null
              ? [
                  _anunciar(Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _caixa('Não foi possível marcar o reporte como duplicado.'),
                      const SizedBox(height: 12),
                      Text(_falha!, style: _secundario),
                    ],
                  )),
                  const SizedBox(height: 20),
                  FilledButton(
                    onPressed: () => Navigator.of(context).pop(voltarAoDetalhe),
                    child: const Text('Voltar ao detalhe'),
                  ),
                ]
              : [
                  Text('Reporte #$id', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 6),
                  const Text('Será fechado como duplicado de:', style: _secundario),
                  const SizedBox(height: 10),
                  MergeSemantics(
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(_titulo(widget.original),
                              style: const TextStyle(fontWeight: FontWeight.w600)),
                          const SizedBox(height: 4),
                          Text(
                            'O autor de #$id passa a co-reporter de #$originalId.',
                            style: _secundario,
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  // US-14: o risco continua no original, mas o aviso sai do quadro.
                  if (widget.reporte['aviso_ativo_id'] != null) ...[
                    Text(
                      'O aviso de risco do #$id sai do quadro. Se o risco se mantiver, '
                      'confirme que o #$originalId tem um aviso.',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 8),
                  ],
                  const Text('Esta ação não pode ser desfeita.', style: _secundario),
                  const SizedBox(height: 20),
                  FilledButton(
                    onPressed: _aEnviar ? null : _confirmar,
                    child: _aEnviar
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              semanticsLabel: 'A marcar como duplicado',
                            ),
                          )
                        : const Text('Confirmar'),
                  ),
                  const SizedBox(height: 10),
                  OutlinedButton(
                    onPressed: _aEnviar ? null : () => Navigator.of(context).pop(),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                    child: const Text('Cancelar'),
                  ),
                ],
        ),
      ),
    );
  }
}
