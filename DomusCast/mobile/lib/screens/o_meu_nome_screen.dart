import 'dart:async';

import 'package:flutter/material.dart';

import '../services/api_service.dart';
import '../widgets/anunciar.dart';

/// US-21: o residente corrige o nome (ecrãs 2 e 3 do wireframe), com as regras da
/// US-15: obrigatório e único na fração, ignorando maiúsculas, acentos e espaços.
///
/// Fecha com o nome guardado pela API. Se a API não confirmar, o que foi escrito
/// continua no campo e pode tentar de novo: repetir o mesmo nome é aceite.
class OMeuNomeScreen extends StatefulWidget {
  final ApiService api;
  final String credencial;

  /// O nome atual, no campo ao abrir.
  final String nome;

  /// US-23: a identidade foi removida pelo administrador (401).
  final VoidCallback? onAcessoRemovido;

  const OMeuNomeScreen({
    super.key,
    required this.api,
    required this.credencial,
    required this.nome,
    this.onAcessoRemovido,
  });

  @override
  State<OMeuNomeScreen> createState() => _OMeuNomeScreenState();
}

class _OMeuNomeScreenState extends State<OMeuNomeScreen> {
  /// O máximo da API (`NomeObrigatorio`).
  static const _max = 200;

  late final _nome = TextEditingController(text: widget.nome);

  /// Erro do próprio nome, no campo (vazio ou repetido na fração).
  String? _erroNome;

  /// Erro do envio, junto ao botão (sem ligação ou serviço indisponível).
  String? _erro;
  bool _aEnviar = false;

  static const _faltaNome = 'Indique o seu nome.';
  static const _repetido =
      'Já existe um residente com este nome na sua fração. Acrescente, por exemplo, um apelido.';
  static const _semLigacao =
      'Não foi possível guardar o nome. Verifique a ligação e tente novamente. '
      'O que escreveu não se perdeu.';
  static const _semConfirmacao =
      'Não foi possível confirmar se o nome foi guardado. Pode tentar novamente. '
      'O que escreveu não se perdeu.';
  static const _indisponivel =
      'Não foi possível guardar o nome. O serviço está indisponível; tente novamente '
      'daqui a pouco. O que escreveu não se perdeu.';
  static const _removido = 'A sua identidade foi removida pelo administrador.';

  @override
  void dispose() {
    _nome.dispose();
    super.dispose();
  }

  Future<void> _guardar() async {
    final nome = _nome.text.trim();
    if (nome.isEmpty) {
      setState(() {
        _erroNome = _faltaNome;
        _erro = null;
      });
      anunciar(context, _faltaNome);
      return;
    }
    if (nome == widget.nome) {
      // Nada mudou: não há pedido nem "Nome atualizado.".
      Navigator.of(context).pop();
      return;
    }
    setState(() {
      _erroNome = null;
      _erro = null;
      _aEnviar = true;
    });
    String? erroNome;
    String? erro;
    try {
      final identidade = await widget.api.corrigirNome(credencial: widget.credencial, nome: nome);
      if (mounted) Navigator.of(context).pop(identidade['nome'] as String);
      return;
    } on ApiException catch (e) {
      switch ((e.statusCode, e.codigo)) {
        case (409, 'nome_duplicado'):
          erroNome = _repetido;
        case (422, _):
          erroNome = _faltaNome;
        case (401, _):
          erro = _removido;
          widget.onAcessoRemovido?.call();
        default:
          erro = _indisponivel;
      }
    } on TimeoutException {
      erro = _semConfirmacao;
    } on FormatException {
      erro = _semConfirmacao;
    } catch (_) {
      erro = _semLigacao;
    }
    if (!mounted) return;
    setState(() {
      _aEnviar = false;
      _erroNome = erroNome;
      _erro = erro;
    });
    anunciar(context, erroNome ?? erro!);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final erro = _erro;
    return Scaffold(
      backgroundColor: const Color(0xFFF5F5F5),
      appBar: AppBar(
        backgroundColor: scheme.primary,
        foregroundColor: scheme.onPrimary,
        elevation: 0,
        title: const Text('O meu nome', style: TextStyle(fontWeight: FontWeight.bold)),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            TextField(
              controller: _nome,
              enabled: !_aEnviar,
              maxLength: _max,
              textCapitalization: TextCapitalization.words,
              autofillHints: const [AutofillHints.name],
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _guardar(),
              decoration: InputDecoration(
                labelText: 'Nome',
                filled: true,
                fillColor: Colors.white,
                border: const OutlineInputBorder(),
                errorText: _erroNome,
                errorMaxLines: 3,
                counterText: '',
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Visível ao administrador e, nos reportes em que escolheu mostrar o nome, a todos.',
              style: TextStyle(fontSize: 13, color: Colors.grey.shade700),
            ),
            const SizedBox(height: 16),
            if (erro != null) ...[
              // Sem `liveRegion`: é anunciado em `_guardar`, também ao repetir.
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
              onPressed: _aEnviar ? null : _guardar,
              child: _aEnviar
                  ? const SizedBox(
                      height: 20,
                      width: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Guardar'),
            ),
          ],
        ),
      ),
    );
  }
}
