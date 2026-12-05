import 'package:flutter/material.dart';

import '../local/envio_fila.dart';
import '../local/queue_db.dart';
import '../theme.dart';

String _dois(int v) => v.toString().padLeft(2, '0');

/// "26/11 18:02", na hora local.
String _dataHora(DateTime d) => '${_dois(d.day)}/${_dois(d.month)} ${_dois(d.hour)}:${_dois(d.minute)}';

/// Abre o formulário da US-13 com os dados da reunião recusada. Devolve `true`
/// se a reunião foi agendada (ou guardada na fila) de novo.
typedef AgendarDeNovo = Future<bool> Function(BuildContext context, ItemFila item);

/// US-18 (ecrã 2): "Por enviar (n)" no topo da lista de reportes (residente) e
/// da lista de reuniões (administrador), enquanto houver itens deste [autor] na
/// fila, pendentes ou recusados. Abre o ecrã "Por enviar".
class FaixaPorEnviar extends StatefulWidget {
  final FilaLocal fila;
  final String autor;
  final AgendarDeNovo? agendarDeNovo;

  const FaixaPorEnviar({super.key, required this.fila, required this.autor, this.agendarDeNovo});

  @override
  State<FaixaPorEnviar> createState() => _FaixaPorEnviarState();
}

class _FaixaPorEnviarState extends State<FaixaPorEnviar> {
  int _n = 0;

  @override
  void initState() {
    super.initState();
    widget.fila.addListener(_contar);
    _contar();
  }

  @override
  void dispose() {
    widget.fila.removeListener(_contar);
    super.dispose();
  }

  Future<void> _contar() async {
    int n;
    try {
      n = (await widget.fila.itens()).where((i) => i.autor == widget.autor).length;
    } catch (_) {
      // Sem armazenamento local, não há fila: a faixa não aparece.
      n = 0;
    }
    if (mounted && n != _n) setState(() => _n = n);
  }

  @override
  Widget build(BuildContext context) {
    if (_n == 0) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final texto = 'Por enviar ($_n)';
    void abrir() => Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => PorEnviarScreen(
            fila: widget.fila,
            autor: widget.autor,
            agendarDeNovo: widget.agendarDeNovo,
          ),
        ));
    // Um só nó para o TalkBack, com a ação de tocar (o InkWell fica excluído).
    return Semantics(
      button: true,
      label: texto,
      excludeSemantics: true,
      onTap: abrir,
      child: Material(
        color: avisoFundo,
        child: InkWell(
          onTap: abrir,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Row(children: [
              const Icon(Icons.cloud_upload_outlined, size: 20, color: avisoTexto),
              const SizedBox(width: 8),
              Expanded(
                child: Text(texto,
                    style: const TextStyle(color: avisoTexto, fontWeight: FontWeight.w600)),
              ),
              Icon(Icons.chevron_right, color: scheme.onSurfaceVariant),
            ]),
          ),
        ),
      ),
    );
  }
}

/// US-18 (ecrãs 4 e 5): o que falta enviar, por tipo e pela ordem de envio. Um
/// item recusado mostra o motivo e pode ser removido; uma reunião recusada pode
/// ser agendada de novo com os mesmos dados.
class PorEnviarScreen extends StatefulWidget {
  final FilaLocal fila;
  final String autor;
  final AgendarDeNovo? agendarDeNovo;

  const PorEnviarScreen({super.key, required this.fila, required this.autor, this.agendarDeNovo});

  @override
  State<PorEnviarScreen> createState() => _PorEnviarScreenState();
}

class _PorEnviarScreenState extends State<PorEnviarScreen> {
  List<ItemFila>? _itens;

  @override
  void initState() {
    super.initState();
    widget.fila.addListener(_ler);
    _ler();
  }

  @override
  void dispose() {
    widget.fila.removeListener(_ler);
    super.dispose();
  }

  Future<void> _ler() async {
    final itens = [for (final i in await widget.fila.itens()) if (i.autor == widget.autor) i];
    if (mounted) setState(() => _itens = itens);
  }

  Future<void> _agendarDeNovo(ItemFila item) async {
    final agendar = widget.agendarDeNovo;
    if (agendar == null) return;
    if (await agendar(context, item)) await descartar(widget.fila, item);
  }

  static const _titulos = {
    TipoFila.reporte: 'Reportes',
    TipoFila.reuniao: 'Reuniões',
    TipoFila.audio: 'Áudio das atas',
  };

  (String, String) _textos(ItemFila item) {
    final d = item.dados;
    final criado = _dataHora(item.criadoEm);
    return switch (item.tipo) {
      TipoFila.reporte => (
          d['descricao'] as String,
          d['foto'] != null ? 'Com foto · $criado' : criado,
        ),
      TipoFila.reuniao => (
          'Assembleia de condóminos',
          'Reunião · ${_reuniao(d['data_hora'] as String)} · ${d['local']}',
        ),
      TipoFila.audio => ('Áudio da ata · ${d['nome']}', criado),
    };
  }

  String _reuniao(String iso) {
    final d = DateTime.parse(iso).toLocal();
    return '${_dois(d.day)}/${_dois(d.month)} às ${_dois(d.hour)}:${_dois(d.minute)}';
  }

  Widget _cartao(ItemFila item) {
    final scheme = Theme.of(context).colorScheme;
    final (titulo, subtitulo) = _textos(item);
    final recusado = item.estado == EstadoItem.recusado;
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(titulo, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
          const SizedBox(height: 4),
          Text(subtitulo, style: TextStyle(color: scheme.onSurfaceVariant)),
          const SizedBox(height: 8),
          if (!recusado)
            Row(children: [
              Icon(Icons.schedule, size: 16, color: scheme.onSurfaceVariant),
              const SizedBox(width: 6),
              Text('A aguardar ligação', style: TextStyle(color: scheme.onSurfaceVariant)),
            ])
          else ...[
            Semantics(
              liveRegion: true,
              child: Text('Não enviado: ${item.motivo}', style: TextStyle(color: scheme.error)),
            ),
            const SizedBox(height: 8),
            Wrap(spacing: 8, children: [
              if (item.tipo == TipoFila.reuniao && widget.agendarDeNovo != null)
                FilledButton(onPressed: () => _agendarDeNovo(item), child: const Text('Agendar de novo')),
              OutlinedButton(
                onPressed: () => descartar(widget.fila, item),
                child: const Text('Remover'),
              ),
            ]),
          ],
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final itens = _itens;
    final Widget corpo;
    if (itens == null) {
      corpo = const Center(child: CircularProgressIndicator());
    } else if (itens.isEmpty) {
      corpo = const Center(child: Text('Nada por enviar.'));
    } else {
      corpo = ListView(padding: const EdgeInsets.all(16), children: [
        for (final tipo in TipoFila.values)
          if (itens.any((i) => i.tipo == tipo)) ...[
            Padding(
              padding: const EdgeInsets.only(bottom: 8, top: 4),
              child: Semantics(
                header: true,
                child: Text(_titulos[tipo]!, style: Theme.of(context).textTheme.titleMedium),
              ),
            ),
            for (final i in itens.where((i) => i.tipo == tipo)) _cartao(i),
          ],
        const SizedBox(height: 4),
        const Text('Cada tipo é enviado por esta ordem, quando a ligação voltar.'),
      ]);
    }
    return Scaffold(appBar: AppBar(title: const Text('Por enviar')), body: corpo);
  }
}
