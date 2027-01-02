import 'dart:async';

import 'package:flutter/material.dart';

import '../services/api_service.dart';
import '../widgets/anunciar.dart';

/// O que está escrito no formulário e ainda não foi publicado.
class RascunhoAviso {
  String titulo = '';
  String local = '';
  String texto = '';
}

/// US-06: o administrador publica um aviso (ecrãs 3 e 4 do wireframe). Com
/// [reporteId], é um aviso de risco ligado a esse reporte e tem um local (US-14).
///
/// Fecha com o aviso publicado. Não há fila offline: se a API não confirmar, a
/// app diz que não publicou e o texto fica no formulário, e no [rascunho] se o
/// administrador sair.
class NovoAvisoScreen extends StatefulWidget {
  final ApiService api;
  final String credencial;
  final RascunhoAviso rascunho;
  final int? reporteId;

  const NovoAvisoScreen({
    super.key,
    required this.api,
    required this.credencial,
    required this.rascunho,
    this.reporteId,
  });

  @override
  State<NovoAvisoScreen> createState() => _NovoAvisoScreenState();
}

class _NovoAvisoScreenState extends State<NovoAvisoScreen> {
  static const _maxTitulo = 120;
  static const _maxLocal = 200;
  static const _maxTexto = 2000;
  static const _borda = Color(0xFFC6CFDF);

  final _form = GlobalKey<FormState>();
  late final _titulo = TextEditingController(text: widget.rascunho.titulo);
  late final _local = TextEditingController(text: widget.rascunho.local);
  late final _texto = TextEditingController(text: widget.rascunho.texto);
  bool _aEnviar = false;
  bool _validarAoEscrever = false;
  String? _erro;

  /// US-14: o reporte já não aceita um aviso. Repetir não resolve, e o ecrã só
  /// oferece voltar ao reporte.
  String? _conflito;

  bool get _risco => widget.reporteId != null;
  String get _faltaTitulo => _risco ? 'Indique o assunto.' : 'Indique um título.';

  @override
  void initState() {
    super.initState();
    _titulo.addListener(() => widget.rascunho.titulo = _titulo.text);
    _local.addListener(() => widget.rascunho.local = _local.text);
    _texto.addListener(() => widget.rascunho.texto = _texto.text);
  }

  @override
  void dispose() {
    _titulo.dispose();
    _local.dispose();
    _texto.dispose();
    super.dispose();
  }

  Future<void> _publicar() async {
    if (_aEnviar) return;
    if (!_form.currentState!.validate()) {
      // A partir daqui o aviso desaparece assim que se escreve.
      setState(() => _validarAoEscrever = true);
      anunciar(context, [
        // Com os dois campos vazios, o TalkBack só lia o erro do último.
        if (_titulo.text.trim().isEmpty) _faltaTitulo,
        if (_risco && _local.text.trim().isEmpty) _faltaLocal,
        if (_texto.text.trim().isEmpty) _faltaTexto,
      ].join(' '));
      return;
    }
    setState(() {
      _aEnviar = true;
      _erro = null;
    });
    String erro;
    try {
      final aviso = await widget.api.publicarAviso(
        credencial: widget.credencial,
        titulo: _titulo.text.trim(),
        texto: _texto.text.trim(),
        reporteId: widget.reporteId,
        local: _risco ? _local.text.trim() : null,
      );
      widget.rascunho
        ..titulo = ''
        ..local = ''
        ..texto = '';
      if (mounted) Navigator.of(context).pop(aviso);
      return;
    } on ApiException catch (e) {
      final conflito = !_risco ? null : switch ((e.statusCode, e.codigo)) {
        (409, 'aviso_ja_existe') => 'Este reporte já tem um aviso ativo.',
        (409, 'reporte_resolvido') => 'O reporte já está resolvido.',
        (409, 'reporte_oculto') => 'O reporte está oculto aos residentes. Reponha-o antes de '
            'criar um aviso.',
        (409, _) => 'O reporte foi alterado noutro dispositivo.',
        (404, _) => 'O reporte já não existe.',
        _ => null,
      };
      if (conflito != null) {
        if (!mounted) return;
        setState(() {
          _aEnviar = false;
          _conflito = conflito;
        });
        anunciar(context, conflito);
        return;
      }
      erro = switch (e.statusCode) {
        401 => 'Não foi possível publicar o aviso. A sua sessão já não é válida.',
        403 => 'Só o administrador pode publicar avisos.',
        422 when _risco => 'Não foi possível publicar o aviso. Verifique o assunto (até '
            '$_maxTitulo caracteres), o local (até $_maxLocal) e o texto (até $_maxTexto).',
        422 => 'Não foi possível publicar o aviso. Verifique o título (até $_maxTitulo '
            'caracteres) e o texto (até $_maxTexto).',
        _ => 'Não foi possível publicar o aviso. O serviço está indisponível; tente '
            'novamente daqui a pouco. O texto não se perdeu.',
      };
    } on TimeoutException {
      erro = _risco ? _semConfirmacaoRisco : _semConfirmacao;
    } on FormatException {
      erro = _risco ? _semConfirmacaoRisco : _semConfirmacao;
    } catch (_) {
      erro = 'Não foi possível publicar o aviso. Verifique a ligação e tente novamente. '
          'O texto não se perdeu.';
    }
    if (!mounted) return;
    setState(() {
      _aEnviar = false;
      _erro = erro;
    });
    anunciar(context, erro);
  }

  static const _faltaLocal = 'Indique o local.';
  static const _faltaTexto = 'Escreva o texto do aviso.';

  /// O pedido saiu, mas a resposta não chegou: repetir às cegas podia duplicar o aviso.
  static const _semConfirmacao =
      'Não foi possível confirmar a publicação. Volte ao quadro e veja se o aviso já lá '
      'está antes de tentar novamente. O texto não se perdeu.';

  /// US-14: repetir é seguro, porque a API só aceita um aviso ativo por reporte.
  static const _semConfirmacaoRisco =
      'Não foi possível confirmar a publicação. Pode tentar novamente: se o aviso já tiver '
      'ficado publicado, não se repete. O texto não se perdeu.';

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text(_risco ? 'Aviso de risco' : 'Novo aviso')),
      body: SafeArea(
        child: _conflito != null ? _ecraConflito(scheme, _conflito!) : Form(
          key: _form,
          autovalidateMode:
              _validarAoEscrever ? AutovalidateMode.always : AutovalidateMode.disabled,
          // Não é uma ListView: com o texto longo, os campos fora do ecrã deixavam
          // de existir e não eram validados.
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_risco) ...[
                  Text('Ligado ao reporte #${widget.reporteId}', style: _secundario),
                  const SizedBox(height: 12),
                ],
                _campo(
                  scheme,
                  rotulo: _risco ? 'Assunto' : 'Título',
                  controlador: _titulo,
                  max: _maxTitulo,
                  vazio: _faltaTitulo,
                ),
                const SizedBox(height: 12),
                if (_risco) ...[
                  _campo(
                    scheme,
                    rotulo: 'Local',
                    controlador: _local,
                    max: _maxLocal,
                    vazio: _faltaLocal,
                  ),
                  const SizedBox(height: 12),
                ],
                _campo(
                  scheme,
                  rotulo: 'Texto',
                  controlador: _texto,
                  max: _maxTexto,
                  vazio: _faltaTexto,
                  linhas: 5,
                ),
                const SizedBox(height: 8),
                Text(
                  _risco
                      ? 'Visível a todos os residentes, com o número do reporte. O aviso não '
                            'identifica quem reportou; não o faça no texto.'
                      : 'Visível a todos os residentes. Não inclua dados pessoais de terceiros.',
                  style: _secundario,
                ),
                const SizedBox(height: 16),
                if (_erro case final erro?) ...[
                  // Junto ao botão, para se ver sem subir no formulário.
                  _caixaErro(scheme, erro),
                  const SizedBox(height: 16),
                ],
                FilledButton(
                  onPressed: _aEnviar ? null : _publicar,
                  child: _aEnviar
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            semanticsLabel: 'A publicar o aviso',
                          ),
                        )
                      : Text(_erro == null ? 'Publicar' : 'Tentar novamente'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  static const _secundario = TextStyle(fontSize: 13, color: Color(0xFF5F6B7A));

  /// Sem `liveRegion`: é anunciado em `_publicar`, também ao repetir.
  Widget _caixaErro(ColorScheme scheme, String erro) => Semantics(
    container: true,
    child: Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: scheme.errorContainer,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(erro, style: TextStyle(color: scheme.onErrorContainer)),
    ),
  );

  /// US-14, ecrã 5 do wireframe.
  Widget _ecraConflito(ColorScheme scheme, String conflito) => ListView(
    padding: const EdgeInsets.all(20),
    children: [
      _caixaErro(scheme, conflito),
      const SizedBox(height: 20),
      FilledButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Voltar ao reporte'),
      ),
    ],
  );

  OutlineInputBorder _contorno(Color cor, [double largura = 1]) => OutlineInputBorder(
    borderRadius: BorderRadius.circular(10),
    borderSide: BorderSide(color: cor, width: largura),
  );

  /// O rótulo junta-se ao campo, para o TalkBack o anunciar ao focá-lo.
  Widget _campo(
    ColorScheme scheme, {
    required String rotulo,
    required TextEditingController controlador,
    required int max,
    required String vazio,
    int linhas = 1,
  }) => MergeSemantics(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(rotulo, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
        const SizedBox(height: 8),
        TextFormField(
          controller: controlador,
          enabled: !_aEnviar,
          maxLength: max,
          minLines: linhas,
          maxLines: linhas == 1 ? 1 : 12,
          textCapitalization: TextCapitalization.sentences,
          textInputAction: linhas == 1 ? TextInputAction.next : TextInputAction.newline,
          decoration: InputDecoration(
            filled: true,
            fillColor: Colors.white,
            contentPadding: const EdgeInsets.all(14),
            border: _contorno(_borda),
            enabledBorder: _contorno(_borda),
            focusedBorder: _contorno(scheme.primary, 2),
            errorBorder: _contorno(scheme.error),
            focusedErrorBorder: _contorno(scheme.error, 2),
          ),
          validator: (v) => (v ?? '').trim().isEmpty ? vazio : null,
        ),
      ],
    ),
  );
}
