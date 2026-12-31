import 'package:flutter/material.dart';

import 'estado_badge.dart';

const _meses = [
  'Janeiro', 'Fevereiro', 'Março', 'Abril', 'Maio', 'Junho',
  'Julho', 'Agosto', 'Setembro', 'Outubro', 'Novembro', 'Dezembro',
];

/// `2026-12` dá `Dezembro`.
String nomeDoMes(String periodo) {
  final mes = int.tryParse(periodo.split('-').last) ?? 0;
  return mes >= 1 && mes <= 12 ? _meses[mes - 1] : periodo;
}

String _resolvidos(int n) => n == 1 ? 'resolvido' : 'resolvidos';

/// US-16: os dois totais do mês no prédio, sem nomes, frações nem comparações (5.5).
///
/// Ocupa a largura da lista, como os cartões dos reportes. Os totais usam as cores
/// dos estados Resolvido e Em curso. Um só nó para o TalkBack, com os valores em
/// texto: «Dezembro: 5 resolvidos, 2 por resolver».
class IndicadorProgresso extends StatelessWidget {
  /// A resposta de `GET /progresso`: `{periodo, resolvidos, abertos}`.
  final Map<String, dynamic> progresso;

  const IndicadorProgresso({super.key, required this.progresso});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final mes = nomeDoMes(progresso['periodo'] as String? ?? '');
    final resolvidos = (progresso['resolvidos'] as num?)?.toInt() ?? 0;
    final abertos = (progresso['abertos'] as num?)?.toInt() ?? 0;
    final vazio = resolvidos == 0 && abertos == 0;
    final cinzento = Colors.grey.shade700;
    final resolvido = EstadoBadge.estilo('resolvido');
    final emCurso = EstadoBadge.estilo('em_curso');
    return Semantics(
      container: true,
      label: vazio
          ? '$mes: ainda não há reportes este mês.'
          : '$mes: $resolvidos ${_resolvidos(resolvidos)}, $abertos por resolver',
      excludeSemantics: true,
      child: Card(
        margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
        elevation: 1,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Icon(Icons.apartment_outlined, size: 20, color: scheme.primary),
                  const SizedBox(width: 8),
                  Text(mes, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                  const Spacer(),
                  Text('Reportes do prédio', style: TextStyle(fontSize: 12, color: cinzento)),
                ],
              ),
              const SizedBox(height: 12),
              if (vazio)
                Text('Ainda não há reportes este mês.', style: TextStyle(color: cinzento))
              else
                IntrinsicHeight(
                  child: Row(
                    children: [
                      Expanded(
                        child: _Total(
                          total: resolvidos,
                          rotulo: _resolvidos(resolvidos),
                          icone: Icons.check_circle_outline,
                          fundo: resolvido.bg,
                          cor: resolvido.fg,
                        ),
                      ),
                      VerticalDivider(width: 24, thickness: 1, color: Colors.grey.shade300),
                      Expanded(
                        child: _Total(
                          total: abertos,
                          rotulo: 'por resolver',
                          icone: Icons.schedule,
                          fundo: emCurso.bg,
                          cor: emCurso.fg,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Um total: o ícone do estado num círculo, o número e o rótulo por baixo.
class _Total extends StatelessWidget {
  final int total;
  final String rotulo;
  final IconData icone;
  final Color fundo;
  final Color cor;

  const _Total({
    required this.total,
    required this.rotulo,
    required this.icone,
    required this.fundo,
    required this.cor,
  });

  @override
  Widget build(BuildContext context) => Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(color: fundo, shape: BoxShape.circle),
            child: Icon(icone, size: 20, color: cor),
          ),
          const SizedBox(width: 10),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '$total',
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                    height: 1.1,
                    color: Colors.grey.shade900,
                  ),
                ),
                Text(
                  rotulo,
                  style: TextStyle(fontSize: 13, color: Colors.grey.shade700),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ],
      );
}
