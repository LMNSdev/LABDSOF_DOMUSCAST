import 'package:flutter/material.dart';

/// Estado de um reporte com a mesma cor e ícone na lista e no detalhe.
class EstadoBadge extends StatelessWidget {
  final String? estado;
  final double tamanho;

  const EstadoBadge(this.estado, {super.key, this.tamanho = 12});

  static ({Color bg, Color fg, String label, IconData icon}) estilo(String? estado) =>
      switch (estado) {
        'resolvido' => (
          bg: const Color(0xFFE8F5E9),
          fg: const Color(0xFF2E7D32),
          label: 'Resolvido',
          icon: Icons.check_circle_outline,
        ),
        'em_curso' => (
          bg: const Color(0xFFFFF3E0),
          // US-08: 5,1:1 sobre o fundo (o laranja anterior tinha 3,5:1).
          fg: const Color(0xFFBF360C),
          label: 'Em curso',
          icon: Icons.autorenew,
        ),
        _ => (
          bg: const Color(0xFFFFEBEE),
          fg: const Color(0xFFC62828),
          label: 'Aberto',
          icon: Icons.error_outline,
        ),
      };

  @override
  Widget build(BuildContext context) {
    final s = estilo(estado);
    return _Etiqueta(bg: s.bg, fg: s.fg, label: s.label, icon: s.icon, tamanho: tamanho);
  }
}

/// US-32: o reporte está oculto aos residentes. Só o administrador a vê.
class OcultoBadge extends StatelessWidget {
  final double tamanho;

  const OcultoBadge({super.key, this.tamanho = 12});

  @override
  Widget build(BuildContext context) => _Etiqueta(
    bg: const Color(0xFFE6E6E6),
    fg: const Color(0xFF444444),
    label: 'Oculto',
    icon: Icons.visibility_off_outlined,
    tamanho: tamanho,
  );
}

/// US-14: um aviso ligado a um reporte. As cores são as do wireframe.
class RiscoBadge extends StatelessWidget {
  final String texto;
  final double tamanho;

  const RiscoBadge({super.key, this.texto = 'Risco', this.tamanho = 12});

  @override
  Widget build(BuildContext context) => _Etiqueta(
    bg: const Color(0xFFFDECEA),
    fg: const Color(0xFF8C1D18),
    label: texto,
    icon: Icons.warning_amber_rounded,
    tamanho: tamanho,
  );
}

class _Etiqueta extends StatelessWidget {
  final Color bg;
  final Color fg;
  final String label;
  final IconData icon;
  final double tamanho;

  const _Etiqueta({
    required this.bg,
    required this.fg,
    required this.label,
    required this.icon,
    required this.tamanho,
  });

  @override
  Widget build(BuildContext context) => Container(
    padding: EdgeInsets.symmetric(horizontal: tamanho - 2, vertical: tamanho / 3),
    decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(20)),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: tamanho + 1, color: fg),
        const SizedBox(width: 4),
        Text(
          label,
          style: TextStyle(fontSize: tamanho, fontWeight: FontWeight.w600, color: fg),
        ),
      ],
    ),
  );
}
