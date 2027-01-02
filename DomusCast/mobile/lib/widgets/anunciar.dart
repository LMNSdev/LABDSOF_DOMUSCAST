import 'package:flutter/semantics.dart';
import 'package:flutter/widgets.dart';

/// Faz o leitor de ecrã dizer [mensagem], mesmo que seja igual à anterior.
///
/// Uma `liveRegion` só é lida quando o texto muda: ao repetir uma ação que volta a
/// falhar pelo mesmo motivo, o TalkBack ficava em silêncio. Espera pelo fim do frame,
/// para a mensagem já estar no ecrã.
void anunciar(BuildContext context, String mensagem) {
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!context.mounted) return;
    SemanticsService.sendAnnouncement(
      View.of(context),
      mensagem,
      Directionality.of(context),
      assertiveness: Assertiveness.assertive,
    );
  });
}
