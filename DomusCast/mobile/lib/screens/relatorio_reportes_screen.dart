import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../services/api_service.dart';
import '../widgets/anunciar.dart';
import '../widgets/estado_badge.dart';

String _data(DateTime d) =>
    '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';

String _instante(String? iso) {
  if (iso == null) return '';
  final d = DateTime.tryParse(iso)?.toLocal();
  if (d == null) return '';
  return '${_data(d)} às ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
}

String _acao(Map<String, dynamic> h) => switch (h['acao']) {
      'ocultado' => 'Ocultado',
      'reposto' => 'Reposto',
      _ => EstadoBadge.estilo(h['estado_novo'] as String?).label,
    };

/// US-12: lista por atividade com período, acessível à comissão e ao administrador.
class RelatorioReportesScreen extends StatefulWidget {
  final ApiService api;
  final String credencial;
  final VoidCallback? onAcessoRemovido;
  final DateTime? dataReferencia;

  const RelatorioReportesScreen({
    super.key,
    required this.api,
    required this.credencial,
    this.onAcessoRemovido,
    this.dataReferencia,
  });

  @override
  State<RelatorioReportesScreen> createState() =>
      _RelatorioReportesScreenState();
}

class _RelatorioReportesScreenState extends State<RelatorioReportesScreen> {
  late DateTime _ate;
  late DateTime _de;
  bool _aCarregar = true;
  String? _erro;
  List<Map<String, dynamic>> _reportes = [];
  int _versao = 0;

  @override
  void initState() {
    super.initState();
    final hoje = widget.dataReferencia ?? DateTime.now();
    _ate = DateTime(hoje.year, hoje.month, hoje.day);
    _de = DateTime(_ate.year, _ate.month, _ate.day - 29);
    _carregar();
  }

  String? _validarPeriodo() {
    if (_de.isAfter(_ate)) return 'A data inicial é posterior à final.';
    final ultimoDia = DateTime(_de.year + 1, _de.month + 1, 0).day;
    final aniversario =
        DateTime(_de.year + 1, _de.month, math.min(_de.day, ultimoDia));
    if (_ate.isAfter(aniversario)) {
      return 'O período não pode ter mais de 12 meses.';
    }
    return null;
  }

  Future<void> _carregar() async {
    final versao = ++_versao;
    final validacao = _validarPeriodo();
    if (validacao != null) {
      setState(() {
        _erro = validacao;
        _reportes = [];
        _aCarregar = false;
      });
      anunciar(context, validacao);
      return;
    }
    setState(() {
      _aCarregar = true;
      _erro = null;
      _reportes = [];
    });
    try {
      final dados = await widget.api.getRelatorioReportes(
        credencial: widget.credencial,
        de: _de,
        ate: _ate,
      );
      if (!mounted || versao != _versao) return;
      setState(() {
        _reportes = dados;
        _aCarregar = false;
      });
    } on ApiException catch (e) {
      if (!mounted || versao != _versao) return;
      if (e.statusCode == 401) widget.onAcessoRemovido?.call();
      if (!mounted) return;
      _mostrarErro(switch (e.statusCode) {
        401 => 'A sua sessão já não é válida.',
        403 => 'Só a comissão e o administrador podem consultar o relatório.',
        422 when e.codigo == 'periodo_invalido' =>
          e.mensagem ?? 'O período indicado é inválido.',
        503 => 'O serviço está indisponível. Tente novamente.',
        _ => 'Não foi possível carregar o relatório. Tente novamente.',
      });
    } catch (_) {
      if (!mounted || versao != _versao) return;
      _mostrarErro('Sem ligação ao servidor. Tente novamente.');
    }
  }

  void _mostrarErro(String mensagem) {
    setState(() {
      _erro = mensagem;
      _aCarregar = false;
    });
    anunciar(context, mensagem);
  }

  Future<void> _escolherData({required bool inicial}) async {
    final data = await showDatePicker(
      context: context,
      initialDate: inicial ? _de : _ate,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
      helpText:
          inicial ? 'Data inicial do relatório' : 'Data final do relatório',
    );
    if (data == null || !mounted) return;
    setState(() {
      if (inicial) {
        _de = data;
      } else {
        _ate = data;
      }
    });
    _carregar();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Relatório da comissão')),
        body: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Row(children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => _escolherData(inicial: true),
                    child: Text('De ${_data(_de)}'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => _escolherData(inicial: false),
                    child: Text('Até ${_data(_ate)}'),
                  ),
                ),
              ]),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text('Reportes com atividade no período · só leitura'),
              ),
            ),
            Expanded(
              child: _aCarregar
                  ? const Center(child: CircularProgressIndicator())
                  : _erro != null
                      ? Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Padding(
                                padding: const EdgeInsets.all(16),
                                child:
                                    Text(_erro!, textAlign: TextAlign.center),
                              ),
                              TextButton(
                                  onPressed: _carregar,
                                  child: const Text('Tentar de novo')),
                            ],
                          ),
                        )
                      : _reportes.isEmpty
                          ? const Center(
                              child: Text('Sem reportes neste período.'))
                          : RefreshIndicator(
                              onRefresh: _carregar,
                              child: ListView.builder(
                                itemCount: _reportes.length,
                                itemBuilder: (context, index) {
                                  final r = _reportes[index];
                                  final historico =
                                      (r['historico'] as List<dynamic>);
                                  final ultimo = historico.isEmpty
                                      ? 'Criado: ${_instante(r['criado_em'] as String?)}'
                                      : '${_acao(historico.last as Map<String, dynamic>)}: '
                                          '${_instante((historico.last as Map<String, dynamic>)['criado_em'] as String?)}';
                                  return Card(
                                    margin: const EdgeInsets.symmetric(
                                        horizontal: 16, vertical: 5),
                                    child: ListTile(
                                      title:
                                          Text('#${r['id']} ${r['descricao']}'),
                                      subtitle: Text(ultimo),
                                      trailing:
                                          EstadoBadge(r['estado'] as String?),
                                      onTap: () => Navigator.of(context)
                                          .push(MaterialPageRoute<void>(
                                        builder: (_) =>
                                            _DetalheRelatorio(reporte: r),
                                      )),
                                    ),
                                  );
                                },
                              ),
                            ),
            ),
          ],
        ),
      );
}

class _DetalheRelatorio extends StatelessWidget {
  final Map<String, dynamic> reporte;

  const _DetalheRelatorio({required this.reporte});

  @override
  Widget build(BuildContext context) {
    final historico =
        (reporte['historico'] as List<dynamic>).cast<Map<String, dynamic>>();
    return Scaffold(
      appBar: AppBar(title: Text('Reporte #${reporte['id']}')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Align(
              alignment: Alignment.centerLeft,
              child: EstadoBadge(reporte['estado'] as String?)),
          const SizedBox(height: 12),
          Text(reporte['descricao'] as String,
              style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          Text('Criado: ${_instante(reporte['criado_em'] as String?)}'),
          const SizedBox(height: 20),
          Text('Histórico', style: Theme.of(context).textTheme.titleMedium),
          for (final h in historico)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.history),
              title:
                  Text('${_acao(h)} · ${_instante(h['criado_em'] as String?)}'),
              subtitle: h['nota'] == null ? null : Text(h['nota'] as String),
            ),
          const Text('Só leitura.'),
        ],
      ),
    );
  }
}
