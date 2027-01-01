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
/// dos estados Resolvido e Em curso e ficam lado a lado; com letra grande, quando não
/// cabem, passam um por baixo do outro. Um só nó para o TalkBack, com os valores em
/// texto: «Dezembro: 5 resolvidos, 2 por resolver».
///
/// Com os dois totais a zero diz «Nada a contar este mês.» e não «não há reportes»:
/// os duplicados e os ocultos não contam, mas aparecem na lista com a data deste mês.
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
          ? '$mes: nada a contar este mês.'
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
              // Com letra grande, "Reportes do prédio" passa para a linha de baixo.
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 4,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.apartment_outlined, size: 20, color: scheme.primary),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          mes,
                          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
                  Text('Reportes do prédio', style: TextStyle(fontSize: 12, color: cinzento)),
                ],
              ),
              const SizedBox(height: 12),
              if (vazio)
                Text('Nada a contar este mês.', style: TextStyle(color: cinzento))
              else
                _Totais(
                  resolvidos: _Total(
                    total: resolvidos,
                    rotulo: _resolvidos(resolvidos),
                    icone: Icons.check_circle_outline,
                    fundo: resolvido.bg,
                    cor: resolvido.fg,
                  ),
                  abertos: _Total(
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
      ),
    );
  }
}

/// Os dois totais lado a lado, separados por um traço; um por baixo do outro quando,
/// com a letra do telemóvel, os rótulos não cabem em metade do cartão.
class _Totais extends StatelessWidget {
  final _Total resolvidos;
  final _Total abertos;

  const _Totais({required this.resolvidos, required this.abertos});

  static const _separador = 24.0;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, limites) {
          final metade = (limites.maxWidth - _separador) / 2;
          if (resolvidos.largura(context) <= metade && abertos.largura(context) <= metade) {
            return IntrinsicHeight(
              child: Row(
                children: [
                  Expanded(child: resolvidos),
                  VerticalDivider(
                    width: _separador,
                    thickness: 1,
                    color: Colors.grey.shade300,
                  ),
                  Expanded(child: abertos),
                ],
              ),
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [resolvidos, const SizedBox(height: 12), abertos],
          );
        },
      );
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

  static const _circulo = 36.0;
  static const _espaco = 10.0;
  static const _estiloRotulo = TextStyle(fontSize: 13);

  TextStyle get _estiloNumero => TextStyle(
        fontSize: 22,
        fontWeight: FontWeight.w700,
        height: 1.1,
        color: Colors.grey.shade900,
      );

  /// Largura de que precisa numa só linha, com a letra do telemóvel.
  double largura(BuildContext context) {
    final base = DefaultTextStyle.of(context).style;
    final escala = MediaQuery.textScalerOf(context);
    double medir(String texto, TextStyle estilo) {
      final pintor = TextPainter(
        text: TextSpan(text: texto, style: base.merge(estilo)),
        textDirection: TextDirection.ltr,
        textScaler: escala,
        maxLines: 1,
      )..layout();
      final largura = pintor.width;
      pintor.dispose();
      return largura;
    }

    final texto = [medir('$total', _estiloNumero), medir(rotulo, _estiloRotulo)]
        .reduce((a, b) => a > b ? a : b);
    return _circulo + _espaco + texto;
  }

  @override
  Widget build(BuildContext context) => Row(
        children: [
          Container(
            width: _circulo,
            height: _circulo,
            decoration: BoxDecoration(color: fundo, shape: BoxShape.circle),
            child: Icon(icone, size: 20, color: cor),
          ),
          const SizedBox(width: _espaco),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('$total', style: _estiloNumero),
                Text(rotulo, style: _estiloRotulo.copyWith(color: Colors.grey.shade700)),
              ],
            ),
          ),
        ],
      );
}
