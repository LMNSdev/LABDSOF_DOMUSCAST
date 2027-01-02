import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'local/lembretes.dart';
import 'theme.dart';
import 'screens/landing_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // US-27: se a app abriu por um lembrete, o ecrã principal mostra as reuniões.
  // Sem notificações no telemóvel, a app funciona na mesma.
  unawaited(PluginLembretes.iniciar().catchError((Object _) {}));
  // Broadcast: o ecrã inicial pode voltar a ser criado e a ouvir os links (US-30).
  linksDaApp = AppLinks().uriLinkStream.asBroadcastStream();
  runApp(DomusCastApp(links: linksDaApp));
}

class DomusCastApp extends StatelessWidget {
  final Stream<Uri>? links;

  const DomusCastApp({super.key, this.links});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'DomusCast',
      theme: appTheme,
      debugShowCheckedModeBanner: false,
      // Textos do sistema (ex.: "Voltar") e anúncios do leitor de ecrã em PT-PT.
      locale: const Locale('pt', 'PT'),
      supportedLocales: const [Locale('pt', 'PT')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: LandingScreen(links: links),
    );
  }
}
