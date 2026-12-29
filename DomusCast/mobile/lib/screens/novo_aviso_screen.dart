import 'dart:async';

import 'package:flutter/material.dart';

import '../services/api_service.dart';
import '../widgets/anunciar.dart';

/// O que está escrito no formulário e ainda não foi publicado.
class RascunhoAviso {
  String titulo = '';
  String texto = '';
}

/// US-06: o administrador publica um aviso (ecrãs 3 e 4 do wireframe).
///
/// Fecha com o aviso publicado. Não há fila offline: se a API não confirmar, a
/// app diz que não publicou e o texto fica no formulário, e no [rascunho] se o
/// administrador sair.
class NovoAvisoScreen extends StatefulWidget {
  final ApiService api;
  final String credencial;
  final RascunhoAviso rascunho;

  const NovoAvisoScreen({
    super.key,
    required this.api,
    required this.credencial,
    required this.rascunho,
  });

  @override
  State<NovoAvisoScreen> createState() => _NovoAvisoScreenState();
}

class _NovoAvisoScreenState extends State<NovoAvisoScreen> {
  static const _maxTitulo = 120;
  static const _maxTexto = 2000;
  static const _borda = Color(0xFFC6CFDF);

  final _form = GlobalKey<FormState>();
  late final _titulo = TextEditingController(text: widget.rascunho.titulo);
  late final _texto = TextEditingController(text: widget.rascunho.texto);
  bool _aEnviar = false;
  bool _validarAoEscrever = false;
  String? _erro;

  @override
  void initState() {
    super.initState();
    _titulo.addListener(() => widget.rascunho.titulo = _titulo.text);
    _texto.addListener(() => widget.rascunho.texto = _texto.text);
  }

  @override
  void dispose() {
    _titulo.dispose();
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
      );
      widget.rascunho
        ..titulo = ''
        ..texto = '';
      if (mounted) Navigator.of(context).pop(aviso);
      return;
    } on ApiException catch (e) {
      erro = switch (e.statusCode) {
        401 => 'Não foi possível publicar o aviso. A sua sessão já não é válida.',
        403 => 'Só o administrador pode publicar avisos.',
        422 => 'Não foi possível publicar o aviso. Verifique o título (até $_maxTitulo '
            'caracteres) e o texto (até $_maxTexto).',
        _ => 'Não foi possível publicar o aviso. O serviço está indisponível; tente '
            'novamente daqui a pouco. O texto não se perdeu.',
      };
    } on TimeoutException {
      erro = _semConfirmacao;
    } on FormatException {
      erro = _semConfirmacao;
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

  static const _faltaTitulo = 'Indique um título.';
  static const _faltaTexto = 'Escreva o texto do aviso.';

  /// O pedido saiu, mas a resposta não chegou: repetir às cegas podia duplicar o aviso.
  static const _semConfirmacao =
      'Não foi possível confirmar a publicação. Volte ao quadro e veja se o aviso já lá '
      'está antes de tentar novamente. O texto não se perdeu.';

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Novo aviso')),
      body: SafeArea(
        child: Form(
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
                _campo(
                  scheme,
                  rotulo: 'Título',
                  controlador: _titulo,
                  max: _maxTitulo,
                  vazio: _faltaTitulo,
                ),
                const SizedBox(height: 12),
                _campo(
                  scheme,
                  rotulo: 'Texto',
                  controlador: _texto,
                  max: _maxTexto,
                  vazio: _faltaTexto,
                  linhas: 5,
                ),
                const SizedBox(height: 8),
                const Text(
                  'Visível a todos os residentes. Não inclua dados pessoais de terceiros.',
                  style: TextStyle(fontSize: 13, color: Color(0xFF5F6B7A)),
                ),
                const SizedBox(height: 16),
                if (_erro case final erro?) ...[
                  // Junto ao botão, para se ver sem subir no formulário.
                  // Sem `liveRegion`: é anunciado em `_publicar`, também ao repetir.
                  Semantics(
                    container: true,
                    child: Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: scheme.errorContainer,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(erro, style: TextStyle(color: scheme.onErrorContainer)),
                    ),
                  ),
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
