import 'package:flutter/material.dart';

import '../local/lembretes.dart';
import '../local/queue_db.dart';
import '../services/api_service.dart';
import '../services/sessao_admin.dart';
import '../services/sessao_residente.dart';
import 'home_screen.dart';

/// Mensagem da API para código errado, expirado ou já usado: sempre a mesma (TM-01).
const kConviteInvalido = 'Código inválido ou expirado. Peça um novo ao administrador.';

/// US-19: entrar como administrador com o código de convite.
///
/// O telemóvel tem uma só sessão. Com uma sessão de residente, entrar como
/// administrador termina-a: a credencial de residente é apagada e os lembretes
/// das reuniões (US-27) são cancelados. A identidade continua na API e o
/// administrador pode removê-la (US-23).
///
/// Os reportes por enviar dessa sessão já não podem ser enviados: a fila só os
/// envia com a credencial de quem os criou. O ecrã diz quantos são, pede
/// confirmação e, depois de entrar, apaga-os.
class EntrarConviteScreen extends StatefulWidget {
  final ApiService api;
  final SessaoAdminStore store;
  final SessaoResidenteStore storeResidente;

  /// Para o aviso de que a sessão de residente vai terminar.
  final bool temSessaoResidente;
  final Lembretes? lembretes;

  /// A fila local e o autor da sessão de residente (`SessaoEnvio.autor`), para
  /// contar os reportes que se perdem ao entrar como administrador.
  final FilaLocal? fila;
  final String? autorResidente;

  const EntrarConviteScreen({
    super.key,
    required this.api,
    required this.store,
    required this.storeResidente,
    this.temSessaoResidente = false,
    this.lembretes,
    this.fila,
    this.autorResidente,
  });

  @override
  State<EntrarConviteScreen> createState() => _EntrarConviteScreenState();
}

class _EntrarConviteScreenState extends State<EntrarConviteScreen> {
  final _form = GlobalKey<FormState>();
  final _codigo = TextEditingController();
  final _nome = TextEditingController();
  bool _aEnviar = false;
  String? _erro;
  List<ItemFila> _porEnviar = const [];

  @override
  void initState() {
    super.initState();
    _contarPorEnviar();
  }

  Future<void> _contarPorEnviar() async {
    final fila = widget.fila;
    final autor = widget.autorResidente;
    if (fila == null || autor == null) return;
    try {
      final itens = (await fila.itens()).where((i) => i.autor == autor).toList();
      if (mounted) setState(() => _porEnviar = itens);
    } catch (_) {
      // Sem armazenamento local: não há fila a perder.
    }
  }

  String get _reportes => _porEnviar.length == 1 ? '1 reporte' : '${_porEnviar.length} reportes';

  Future<bool> _confirmarPerda() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Perder $_reportes por enviar?'),
        content: const Text(
          'Como administrador, este telemóvel já não os pode enviar. '
          'Para não os perder, espere que sejam enviados e use o código depois.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancelar')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Entrar e perder')),
        ],
      ),
    );
    return ok ?? false;
  }

  Future<void> _apagarPorEnviar() async {
    final fila = widget.fila;
    if (fila == null) return;
    for (final item in _porEnviar) {
      try {
        await fila.remover(item);
      } catch (_) {
        // Fica na fila, sem ser enviado nem mostrado: o mesmo que antes.
      }
    }
  }

  @override
  void dispose() {
    _codigo.dispose();
    _nome.dispose();
    super.dispose();
  }

  Future<void> _entrar() async {
    if (_aEnviar || !_form.currentState!.validate()) return;
    if (_porEnviar.isNotEmpty && !await _confirmarPerda()) return;
    if (!mounted) return;
    setState(() {
      _aEnviar = true;
      _erro = null;
    });
    try {
      final r = await widget.api.entrarComConvite(
        codigo: _codigo.text.trim(),
        nome: _nome.text.trim(),
      );
      final sessao = SessaoAdmin(
        condominioId: r['condominio_id'] as int,
        nomeCondominio: r['condominio_nome'] as String,
        credencial: r['credencial'] as String,
      );
      // O convite já foi gasto. Se a sessão não ficar guardada, entra-se na mesma
      // com ela em memória, em vez de dizer "Sem ligação" (repetir daria "Código
      // inválido"). A sessão de residente fica, para a app não ficar sem nenhuma
      // depois de reiniciar.
      var guardada = true;
      try {
        await widget.store.guardar(sessao);
      } catch (_) {
        guardada = false;
      }
      if (widget.temSessaoResidente && guardada) {
        await _apagarPorEnviar();
        await widget.storeResidente.apagar();
        try {
          await (widget.lembretes ?? PluginLembretes.instancia).cancelarTodos();
        } catch (_) {
          // Sem notificações neste telemóvel: não há lembretes a cancelar.
        }
      }
      if (!mounted) return;
      Navigator.of(context, rootNavigator: true).pushAndRemoveUntil(
        MaterialPageRoute(
          builder: (_) => HomeScreen(
            api: widget.api,
            sessao: sessao,
            separadorInicial: Separador.condominio,
          ),
        ),
        (_) => false,
      );
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _erro = switch (e.statusCode) {
            404 => kConviteInvalido,
            409 => 'O condomínio já tem 5 administradores.',
            429 => 'Demasiadas tentativas. Tente daqui a uma hora.',
            _ => 'Não foi possível entrar. Tente novamente.',
          });
    } catch (_) {
      if (!mounted) return;
      setState(() => _erro = 'Sem ligação ao servidor. Tente novamente.');
    } finally {
      if (mounted) setState(() => _aEnviar = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Entrar com convite')),
      body: SafeArea(
        child: Form(
          key: _form,
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              if (_erro != null) ...[
                Semantics(
                  liveRegion: true,
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: scheme.errorContainer,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(_erro!, style: TextStyle(color: scheme.onErrorContainer)),
                  ),
                ),
                const SizedBox(height: 16),
              ],
              TextFormField(
                key: const Key('codigo'),
                controller: _codigo,
                textCapitalization: TextCapitalization.characters,
                autocorrect: false,
                enableSuggestions: false,
                maxLength: 12,
                decoration: const InputDecoration(
                  labelText: 'Código',
                  hintText: 'Ex.: K7QM 2XPA',
                  border: OutlineInputBorder(),
                  counterText: '',
                ),
                validator: (v) {
                  final limpo = (v ?? '').replaceAll(RegExp(r'[^A-Za-z0-9]'), '');
                  return limpo.length == 8 ? null : 'O código tem 8 caracteres';
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                key: const Key('nome'),
                controller: _nome,
                textCapitalization: TextCapitalization.words,
                maxLength: 200,
                decoration: const InputDecoration(
                  labelText: 'O seu nome',
                  border: OutlineInputBorder(),
                  counterText: '',
                ),
                validator: (v) => (v == null || v.trim().isEmpty) ? 'Indique o seu nome' : null,
              ),
              if (widget.temSessaoResidente) ...[
                const SizedBox(height: 8),
                Text(
                  'Este telemóvel deixa de estar ligado à sua identidade de residente.',
                  style: TextStyle(color: scheme.onSurfaceVariant, height: 1.4),
                ),
              ],
              if (_porEnviar.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  'Tem $_reportes por enviar neste telemóvel. '
                  'Se entrar como administrador, perdem-se.',
                  style: TextStyle(color: scheme.error, height: 1.4),
                ),
              ],
              const SizedBox(height: 24),
              FilledButton(
                onPressed: _aEnviar ? null : _entrar,
                child: _aEnviar
                    ? const SizedBox(
                        height: 20,
                        width: 20,
                        child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                      )
                    : const Text('Entrar'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
