import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../services/api_service.dart';
import '../widgets/anunciar.dart';
import 'nova_reuniao_screen.dart' show formatarData;

/// US-26: as atas aprovadas, para o residente, no separador Reuniões ("Atas").
///
/// Só as reuniões com `ata_aprovada_em`, da mais recente para a mais antiga
/// ([ApiService.getAtasAprovadas]). Não há cópia no telemóvel (refinamento de
/// 2026-11-26): sem ligação, a app mostra um erro e "Tentar novamente". Um 401
/// chama [onAcessoRemovido] (US-23).
class AtasAprovadas extends StatefulWidget {
  final ApiService api;
  final String credencial;
  final VoidCallback? onAcessoRemovido;

  /// Se o separador está visível; nulo fora do ecrã principal (sempre visível).
  final ValueListenable<bool>? ativo;

  const AtasAprovadas({
    super.key,
    required this.api,
    required this.credencial,
    this.onAcessoRemovido,
    this.ativo,
  });

  @override
  State<AtasAprovadas> createState() => _AtasAprovadasState();
}

const kErroListaAtas = 'Não foi possível carregar as atas. Verifique a ligação e tente novamente.';
const kSemAtas = 'Ainda não há atas aprovadas.';
const kErroAbrirAta = 'Não foi possível abrir a ata. Verifique a ligação.';
const kAtaNaoPublicada = 'A ata desta reunião não está publicada.';
const kSessaoInvalida = 'A sua sessão já não é válida.';

/// Origem da ata (US-25), dita ao residente: o conteúdo preparado com IA nunca é
/// apresentado como facto verificado (7.5).
String origemDaAta(String? origem) => origem == 'manual'
    ? 'Escrita pelo administrador.'
    : 'Preparada com IA e revista pelo administrador.';

/// "Assembleia de 25/11/2026", na data local da reunião.
String _assembleia(String dataHora) => 'Assembleia de ${formatarData(DateTime.parse(dataHora).toLocal())}';

/// "Aprovada a 30/11/2026", na data local.
String _aprovadaA(String iso) => 'Aprovada a ${formatarData(DateTime.parse(iso).toLocal())}';

class _AtasAprovadasState extends State<AtasAprovadas> {
  /// Nula enquanto a lista ainda não chegou da API.
  List<Map<String, dynamic>>? _atas;
  String? _erro;

  /// Depois de «Tentar novamente», o erro é anunciado à parte (ver [anunciar]).
  bool _repetido = false;

  /// Número do último pedido: uma resposta mais lenta de um pedido anterior é ignorada.
  int _pedido = 0;

  @override
  void initState() {
    super.initState();
    widget.ativo?.addListener(_mudouVisibilidade);
    _carregar();
  }

  @override
  void dispose() {
    widget.ativo?.removeListener(_mudouVisibilidade);
    super.dispose();
  }

  /// Voltar ao separador atualiza a lista: pode ter sido aprovada uma ata entretanto.
  void _mudouVisibilidade() {
    if (widget.ativo?.value ?? true) _carregar();
  }

  Future<void> _carregar() async {
    final pedido = ++_pedido;
    try {
      final atas = await widget.api.getAtasAprovadas(widget.credencial);
      if (!mounted || pedido != _pedido) return;
      setState(() {
        _atas = atas;
        _erro = null;
      });
    } catch (e) {
      if (!mounted || pedido != _pedido) return;
      if (e is ApiException && e.statusCode == 401) {
        final aoRemover = widget.onAcessoRemovido;
        if (aoRemover != null) return aoRemover();
        setState(() {
          _atas = null;
          _erro = kSessaoInvalida;
        });
        return;
      }
      // Sem cópia guardada: com uma lista já no ecrã, ela fica; sem lista, o erro.
      if (_atas == null) setState(() => _erro = kErroListaAtas);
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

  void _abrir(Map<String, dynamic> reuniao) {
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => AtaPublicadaScreen(
        api: widget.api,
        credencial: widget.credencial,
        reuniaoId: reuniao['id'] as int,
        dataHora: reuniao['data_hora'] as String,
        onAcessoRemovido: widget.onAcessoRemovido,
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    if (_erro case final erro?) {
      return _Centrado([
        Semantics(liveRegion: !_repetido, child: Text(erro, textAlign: TextAlign.center)),
        const SizedBox(height: 8),
        TextButton(onPressed: _tentarNovamente, child: const Text('Tentar novamente')),
      ]);
    }
    final atas = _atas;
    if (atas == null) {
      return const Center(child: CircularProgressIndicator(semanticsLabel: 'A carregar as atas'));
    }
    final cor = Theme.of(context).colorScheme.onSurfaceVariant;
    return RefreshIndicator(
      onRefresh: _carregar,
      child: atas.isEmpty
          ? _Centrado([
              Icon(Icons.description_outlined, size: 56, color: cor),
              const SizedBox(height: 12),
              Text(kSemAtas, textAlign: TextAlign.center, style: TextStyle(color: cor, fontSize: 16)),
            ])
          : ListView.builder(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              itemCount: atas.length,
              itemBuilder: (_, i) => _cartao(atas[i], cor),
            ),
    );
  }

  Widget _cartao(Map<String, dynamic> reuniao, Color cor) {
    final titulo = _assembleia(reuniao['data_hora'] as String);
    final aprovada = 'Ata ${_aprovadaA(reuniao['ata_aprovada_em'] as String).toLowerCase()}';
    return Card(
      // Sem chave, o TalkBack perde o foco do cartão quando a lista muda.
      key: ValueKey(reuniao['id']),
      color: Colors.white,
      margin: const EdgeInsets.only(bottom: 10),
      clipBehavior: Clip.antiAlias,
      // Um só nó para o TalkBack: o texto do cartão e o toque para abrir a ata.
      child: MergeSemantics(
        child: Semantics(
          button: true,
          onTapHint: 'abrir a ata',
          child: InkWell(
            onTap: () => _abrir(reuniao),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(titulo, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
                    const SizedBox(height: 4),
                    Text(aprovada, style: TextStyle(color: cor)),
                  ]),
                ),
                ExcludeSemantics(child: Icon(Icons.chevron_right, color: cor)),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// US-26: a ata aprovada de uma reunião, só de leitura (ecrãs 2 e 4 do wireframe).
///
/// Mostra o texto aprovado, a data de aprovação e a origem (`GET /reunioes/{id}/ata`);
/// a API nunca envia ao residente o áudio, a transcrição nem o rascunho. O texto é
/// mostrado por parágrafos, para o TalkBack o ler um de cada vez.
class AtaPublicadaScreen extends StatefulWidget {
  final ApiService api;
  final String credencial;
  final int reuniaoId;

  /// `data_hora` da reunião, em ISO 8601, para o título.
  final String dataHora;
  final VoidCallback? onAcessoRemovido;

  const AtaPublicadaScreen({
    super.key,
    required this.api,
    required this.credencial,
    required this.reuniaoId,
    required this.dataHora,
    this.onAcessoRemovido,
  });

  @override
  State<AtaPublicadaScreen> createState() => _AtaPublicadaScreenState();
}

/// Os parágrafos do texto: cada linha com texto, sem as linhas em branco.
List<String> paragrafosDaAta(String texto) =>
    texto.split(RegExp(r'\r?\n')).map((l) => l.trim()).where((l) => l.isNotEmpty).toList();

class _AtaPublicadaScreenState extends State<AtaPublicadaScreen> {
  Map<String, dynamic>? _ata;
  String? _erro;
  bool _repetido = false;

  /// Um erro que "Tentar novamente" não resolve (ata não publicada, sessão inválida).
  bool _definitivo = false;

  @override
  void initState() {
    super.initState();
    _carregar();
  }

  Future<void> _carregar() async {
    try {
      final ata = await widget.api.getAta(widget.reuniaoId, widget.credencial);
      if (!mounted) return;
      setState(() {
        _ata = ata;
        _erro = null;
      });
    } catch (e) {
      if (!mounted) return;
      if (e is ApiException && e.statusCode == 401) {
        final aoRemover = widget.onAcessoRemovido;
        if (aoRemover != null) {
          Navigator.of(context).pop();
          return aoRemover();
        }
      }
      final (erro, definitivo) = switch (e) {
        ApiException(statusCode: 401) => (kSessaoInvalida, true),
        ApiException(statusCode: 404) => (kAtaNaoPublicada, true),
        _ => (kErroAbrirAta, false),
      };
      setState(() {
        _erro = erro;
        _definitivo = definitivo;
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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Ata')),
      body: _corpo(context),
    );
  }

  Widget _corpo(BuildContext context) {
    if (_erro case final erro?) {
      return _Centrado([
        Semantics(liveRegion: !_repetido, child: Text(erro, textAlign: TextAlign.center)),
        if (!_definitivo) ...[
          const SizedBox(height: 8),
          TextButton(onPressed: _tentarNovamente, child: const Text('Tentar novamente')),
        ],
      ]);
    }
    final ata = _ata;
    if (ata == null) {
      return const Center(child: CircularProgressIndicator(semanticsLabel: 'A abrir a ata'));
    }
    final cor = Theme.of(context).colorScheme.onSurfaceVariant;
    final aprovadaEm = ata['aprovada_em'] as String?;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Semantics(
          header: true,
          child: Text(
            'Assembleia de condóminos, ${formatarData(DateTime.parse(widget.dataHora).toLocal())}',
            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 18),
          ),
        ),
        const SizedBox(height: 4),
        // Data e origem lidas de uma vez, antes do texto.
        MergeSemantics(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (aprovadaEm != null) Text('${_aprovadaA(aprovadaEm)}.', style: TextStyle(color: cor)),
            Text(origemDaAta(ata['origem'] as String?), style: TextStyle(color: cor)),
          ]),
        ),
        const SizedBox(height: 12),
        Card(
          color: Colors.white,
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Sem `container`, o Flutter junta os parágrafos num só nó e o
                // TalkBack lia a ata inteira de uma vez.
                for (final p in paragrafosDaAta((ata['texto_aprovado'] as String?) ?? ''))
                  Semantics(
                    container: true,
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(p, style: const TextStyle(height: 1.4)),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// Conteúdo ao centro que também aceita puxar para atualizar.
class _Centrado extends StatelessWidget {
  final List<Widget> filhos;

  const _Centrado(this.filhos);

  @override
  Widget build(BuildContext context) => LayoutBuilder(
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
}
