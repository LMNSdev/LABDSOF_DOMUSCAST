import 'package:flutter/material.dart';

import '../services/api_service.dart';

/// US-32: o administrador oculta um reporte aos residentes, ou repõe-no, e
/// escreve o motivo (ecrã 2 do wireframe).
///
/// Fecha com o detalhe atualizado. Se a API não confirmou, mostra a falha e só
/// oferece voltar ao detalhe, como na US-05. Não há fila offline.
class OcultarReporteScreen extends StatefulWidget {
  final ApiService api;
  final String credencial;
  final int reporteId;

  /// `true` para ocultar, `false` para repor.
  final bool ocultar;

  /// US-14: o reporte tem um aviso de risco ativo, que continua no quadro.
  final bool temAviso;

  const OcultarReporteScreen({
    super.key,
    required this.api,
    required this.credencial,
    required this.reporteId,
    required this.ocultar,
    this.temAviso = false,
  });

  @override
  State<OcultarReporteScreen> createState() => _OcultarReporteScreenState();
}

class _OcultarReporteScreenState extends State<OcultarReporteScreen> {
  static const _maxMotivo = 500;
  static const _borda = Color(0xFFC6CFDF);
  static const _secundario = TextStyle(fontSize: 13, color: Color(0xFF5F6B7A));
  static const _semLigacao = 'Sem ligação. A alteração pode não ter sido guardada; '
      'volte ao detalhe para confirmar antes de tentar novamente.';

  final _form = GlobalKey<FormState>();
  final _motivoCtrl = TextEditingController();
  bool _aEnviar = false;
  bool _validarAoEscrever = false;

  /// Erro corrigível no formulário (422).
  String? _erroFormulario;

  /// Falha sem confirmação da API: o formulário deixa de estar disponível.
  String? _falha;

  @override
  void dispose() {
    _motivoCtrl.dispose();
    super.dispose();
  }

  Future<void> _guardar() async {
    if (_aEnviar) return;
    if (!_form.currentState!.validate()) {
      // A partir daqui o aviso desaparece assim que se escreve.
      setState(() => _validarAoEscrever = true);
      return;
    }
    setState(() {
      _aEnviar = true;
      _erroFormulario = null;
    });
    try {
      final detalhe = await widget.api.ocultarReporte(
        credencial: widget.credencial,
        reporteId: widget.reporteId,
        oculto: widget.ocultar,
        motivo: _motivoCtrl.text.trim(),
      );
      if (mounted) Navigator.of(context).pop(detalhe);
    } on ApiException catch (e) {
      if (e.statusCode == 422) {
        _mostrar(formulario: 'Verifique o motivo: tem de ter entre 1 e $_maxMotivo caracteres.');
        return;
      }
      _mostrar(falha: switch (e.statusCode) {
        409 => widget.ocultar
            ? 'O reporte já foi ocultado noutro dispositivo.'
            : 'O reporte já foi reposto noutro dispositivo.',
        401 => 'A sua sessão já não é válida.',
        403 => 'Só o administrador pode ocultar ou repor um reporte.',
        404 => 'O reporte já não existe.',
        _ => 'O serviço está indisponível. Volte ao detalhe e tente daqui a pouco.',
      });
    } catch (_) {
      // Sem rede, timeout, TLS ou uma resposta que não é JSON: a alteração pode
      // ou não ter ficado guardada.
      _mostrar(falha: _semLigacao);
    }
  }

  void _mostrar({String? formulario, String? falha}) {
    if (!mounted) return;
    setState(() {
      _aEnviar = false;
      _erroFormulario = formulario;
      _falha = falha;
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text(widget.ocultar ? 'Ocultar reporte' : 'Repor reporte')),
      body: SafeArea(child: _falha != null ? _ecraFalha(scheme) : _formulario(scheme)),
    );
  }

  /// Um só nó com região ativa, para o TalkBack ler a mensagem inteira quando aparece.
  Widget _anunciar(Widget child) =>
      MergeSemantics(child: Semantics(liveRegion: true, child: child));

  Widget _caixa(ColorScheme scheme, String texto, {bool erro = false}) => Container(
    width: double.infinity,
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: erro ? scheme.errorContainer : Colors.white,
      border: Border.all(color: erro ? scheme.error : _borda),
      borderRadius: BorderRadius.circular(10),
    ),
    child: Text(
      texto,
      style: TextStyle(fontWeight: FontWeight.w600, color: erro ? scheme.onErrorContainer : null),
    ),
  );

  Widget _ecraFalha(ColorScheme scheme) => ListView(
    padding: const EdgeInsets.all(20),
    children: [
      _anunciar(Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _caixa(
            scheme,
            widget.ocultar
                ? 'Não foi possível ocultar o reporte.'
                : 'Não foi possível repor o reporte.',
          ),
          const SizedBox(height: 12),
          Text(_falha!, style: _secundario),
        ],
      )),
      const SizedBox(height: 20),
      FilledButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Voltar ao detalhe'),
      ),
    ],
  );

  OutlineInputBorder _contorno(Color cor, [double largura = 1]) => OutlineInputBorder(
    borderRadius: BorderRadius.circular(10),
    borderSide: BorderSide(color: cor, width: largura),
  );

  Widget _formulario(ColorScheme scheme) => Form(
    key: _form,
    autovalidateMode: _validarAoEscrever ? AutovalidateMode.always : AutovalidateMode.disabled,
    child: ListView(
      padding: const EdgeInsets.all(20),
      children: [
        if (_erroFormulario != null) ...[
          _anunciar(_caixa(scheme, _erroFormulario!, erro: true)),
          const SizedBox(height: 16),
        ],
        // Junto ao campo, o TalkBack anuncia o rótulo ao focá-lo.
        MergeSemantics(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Motivo (obrigatório)',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              TextFormField(
                controller: _motivoCtrl,
                maxLength: _maxMotivo,
                minLines: 3,
                maxLines: 6,
                textInputAction: TextInputAction.newline,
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
                validator: (v) => (v ?? '').trim().isEmpty ? 'Escreva o motivo' : null,
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        Text(
          widget.ocultar
              ? 'Os residentes deixam de ver este reporte, incluindo quem o fez. Pode repô-lo depois.'
              : 'Os residentes voltam a ver este reporte, com a fotografia e o histórico.',
          style: _secundario,
        ),
        const SizedBox(height: 6),
        const Text(
          'O motivo fica no histórico e só a administração o vê.',
          style: _secundario,
        ),
        const SizedBox(height: 16),
        if (widget.temAviso && widget.ocultar) ...[
          const Text(
            'O aviso de risco continua no quadro, sem o número do reporte. Se o texto do '
            'aviso identificar alguém, arquive-o em Avisos.',
            style: TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 16),
        ],
        FilledButton(
          onPressed: _aEnviar ? null : _guardar,
          style: widget.ocultar
              ? FilledButton.styleFrom(
                  backgroundColor: const Color(0xFFB3261E),
                  foregroundColor: Colors.white,
                )
              : null,
          child: _aEnviar
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    semanticsLabel: 'A guardar a alteração',
                  ),
                )
              : Text(widget.ocultar ? 'Ocultar' : 'Repor'),
        ),
      ],
    ),
  );
}
