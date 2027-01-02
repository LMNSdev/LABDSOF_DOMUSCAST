import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:timezone/timezone.dart' as tz;

/// US-27: lembrete local 24 horas antes de cada reunião, agendado no telemóvel
/// (ADR-009). Fica agendado no Android, por isso aparece sem internet e com a
/// app fechada. Os ecrãs recebem os [Lembretes] no construtor, para os testes
/// usarem os [MemoriaLembretes] em vez do plugin.
const antecedenciaLembrete = Duration(hours: 24);

/// Pedido para abrir o separador Reuniões, feito ao tocar num lembrete.
/// O ecrã principal muda de separador e volta a pô-lo a `false`.
final abrirReunioesPedido = ValueNotifier<bool>(false);

/// US-11: as notificações de estado têm o payload `reporte:<id>`; tocar numa pede
/// para abrir esse reporte. O ecrã principal abre-o e volta a pô-lo a `null`.
final abrirReportePedido = ValueNotifier<int?>(null);

const kPrefixoPayloadReporte = 'reporte:';

/// O reporte de uma notificação de estado (US-11), ou `null` num lembrete (US-27).
int? reporteDoPayload(String? payload) {
  if (payload == null || !payload.startsWith(kPrefixoPayloadReporte)) return null;
  return int.tryParse(payload.substring(kPrefixoPayloadReporte.length));
}

/// Um toque numa notificação: um reporte (US-11) ou, nos lembretes, as reuniões.
void tratarToqueNotificacao(String? payload) {
  final reporte = reporteDoPayload(payload);
  if (reporte != null) {
    abrirReportePedido.value = reporte;
  } else {
    abrirReunioesPedido.value = true;
  }
}

class LembreteReuniao {
  /// O id da reunião: agendar de novo substitui o lembrete, sem o duplicar.
  final int id;

  /// Em UTC, como `data_hora`: não depende do fuso do telemóvel nem da mudança de hora.
  final DateTime quando;
  final String titulo;
  final String corpo;

  const LembreteReuniao({
    required this.id,
    required this.quando,
    required this.titulo,
    required this.corpo,
  });
}

String _dois(int v) => v.toString().padLeft(2, '0');

/// Os lembretes das [reunioes] (como vêm de `GET /reunioes`). Sem lembrete para
/// uma reunião a menos de 24 horas de [agora]: a convocatória é enviada com 10
/// dias de antecedência, e um lembrete imediato seria confuso. Uma reunião sem
/// `id` ou com `data_hora` inválida fica sem lembrete, sem afetar as outras.
List<LembreteReuniao> lembretesDasReunioes(List<Map<String, dynamic>> reunioes,
    {required DateTime agora}) {
  final lembretes = <LembreteReuniao>[];
  for (final r in reunioes) {
    final id = r['id'];
    final texto = r['data_hora'];
    final dataHora = texto is String ? DateTime.tryParse(texto)?.toUtc() : null;
    if (id is! int || dataHora == null) continue;
    final quando = dataHora.subtract(antecedenciaLembrete);
    if (!quando.isAfter(agora)) continue;
    final local = dataHora.toLocal();
    lembretes.add(LembreteReuniao(
      id: id,
      quando: quando,
      // Só data, hora e local, como o feed iCal (TM-08).
      titulo: 'Assembleia de condóminos amanhã',
      corpo: 'Às ${_dois(local.hour)}:${_dois(local.minute)}, ${r['local']}.',
    ));
  }
  return lembretes;
}

abstract class Lembretes {
  /// Se o telemóvel deixa a app mostrar notificações.
  Future<bool> autorizados();

  /// Pede a autorização (`POST_NOTIFICATIONS`, Android 13 ou superior).
  Future<bool> pedirAutorizacao();

  /// Se a app já explicou para que servem os lembretes (só se explica uma vez).
  Future<bool> jaExplicado();
  Future<void> marcarExplicado();

  /// Passa a haver exatamente estes lembretes: os outros são cancelados.
  Future<void> sincronizar(List<LembreteReuniao> lembretes);
  Future<void> cancelarTodos();

  /// As definições de notificações da app, quando o Android já não pergunta.
  Future<void> abrirDefinicoes();
}

/// Lembretes agendados pelo `flutter_local_notifications`.
class PluginLembretes implements Lembretes {
  PluginLembretes._();

  static final instancia = PluginLembretes._();

  static final _plugin = FlutterLocalNotificationsPlugin();
  static const _storage = FlutterSecureStorage();
  static const _chaveExplicado = 'lembretes_explicados';

  static const _detalhes = NotificationDetails(
    android: AndroidNotificationDetails(
      'lembretes_reunioes',
      'Lembretes das assembleias',
      channelDescription: 'Aviso 24 horas antes de cada assembleia de condóminos.',
      importance: Importance.high,
      priority: Priority.high,
    ),
  );

  /// Só se guarda o sucesso: um Future guardado e esperado mais tarde noutra
  /// zona (ex.: noutro teste) nunca terminaria, e uma falha volta a ser tentada.
  static bool _iniciado = false;

  /// O toque que abriu a app só se trata uma vez. Marcado antes de esperar: o
  /// `main` e um ecrã podem chamar [iniciar] ao mesmo tempo, e a segunda chamada
  /// voltava a pedir o separador Reuniões depois de o residente ter saído dele.
  static bool _arranqueTratado = false;

  /// Prepara o plugin; tocar num lembrete pede para abrir o separador Reuniões e
  /// numa notificação de estado (US-11) o reporte, também quando o toque abriu a app.
  static Future<void> iniciar() async {
    if (_iniciado) return;
    await _plugin.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      ),
      onDidReceiveNotificationResponse: (r) => tratarToqueNotificacao(r.payload),
    );
    if (!_arranqueTratado) {
      _arranqueTratado = true;
      final arranque = await _plugin.getNotificationAppLaunchDetails();
      if (arranque?.didNotificationLaunchApp ?? false) {
        tratarToqueNotificacao(arranque?.notificationResponse?.payload);
      }
    }
    _iniciado = true;
  }

  AndroidFlutterLocalNotificationsPlugin? get _android =>
      _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();

  @override
  Future<bool> autorizados() async {
    await iniciar();
    return await _android?.areNotificationsEnabled() ?? false;
  }

  @override
  Future<bool> pedirAutorizacao() async {
    await iniciar();
    return await _android?.requestNotificationsPermission() ?? false;
  }

  @override
  Future<bool> jaExplicado() async => await _storage.read(key: _chaveExplicado) != null;

  @override
  Future<void> marcarExplicado() => _storage.write(key: _chaveExplicado, value: '1');

  @override
  Future<void> sincronizar(List<LembreteReuniao> lembretes) async {
    await iniciar();
    // O `zonedSchedule` recusa uma data no passado, e a exceção deixava as
    // reuniões seguintes sem lembrete (ex.: a explicação ficou aberta até depois
    // da hora de um lembrete).
    final agora = DateTime.now();
    final futuros = [for (final l in lembretes) if (l.quando.isAfter(agora)) l];
    final porId = {for (final l in futuros) l.id: l};
    // Um lembrete já agendado com o mesmo texto e a mesma hora (no payload) fica
    // como está: a sincronização corre a cada regresso à app.
    final iguais = <int>{};
    for (final pendente in await _plugin.pendingNotificationRequests()) {
      final l = porId[pendente.id];
      if (l == null) {
        // US-11: as notificações de estado são mostradas logo, nunca ficam pendentes.
        await _plugin.cancel(id: pendente.id);
      } else if (pendente.title == l.titulo &&
          pendente.body == l.corpo &&
          pendente.payload == _payload(l)) {
        iguais.add(l.id);
      }
    }
    for (final l in futuros) {
      if (iguais.contains(l.id)) continue;
      await _plugin.zonedSchedule(
        id: l.id,
        scheduledDate: tz.TZDateTime.from(l.quando, tz.UTC),
        notificationDetails: _detalhes,
        // Inexato: o Android pode atrasá-lo alguns minutos, o que não importa
        // 24 horas antes, e não é precisa a autorização de alarmes exatos.
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        title: l.titulo,
        body: l.corpo,
        payload: _payload(l),
      );
    }
  }

  /// A hora do lembrete, para comparar com o que já está agendado.
  static String _payload(LembreteReuniao l) => l.quando.toUtc().toIso8601String();

  @override
  Future<void> cancelarTodos() async {
    await iniciar();
    await _plugin.cancelAll();
  }

  @override
  Future<void> abrirDefinicoes() async {
    await iniciar();
    await _plugin.openAppNotificationSettings();
  }
}

/// Usados nos testes.
class MemoriaLembretes implements Lembretes {
  bool autorizado;

  /// O que o residente responde quando a app pede a autorização.
  final bool concedeAoPedir;
  bool explicado;
  final Map<int, LembreteReuniao> agendados = {};
  int pedidos = 0;
  int definicoesAbertas = 0;

  MemoriaLembretes({required this.autorizado, this.concedeAoPedir = false, this.explicado = false});

  @override
  Future<bool> autorizados() async => autorizado;

  @override
  Future<bool> pedirAutorizacao() async {
    pedidos++;
    if (concedeAoPedir) autorizado = true;
    return autorizado;
  }

  @override
  Future<bool> jaExplicado() async => explicado;

  @override
  Future<void> marcarExplicado() async => explicado = true;

  @override
  Future<void> sincronizar(List<LembreteReuniao> lembretes) async {
    agendados
      ..clear()
      ..addAll({for (final l in lembretes) l.id: l});
  }

  @override
  Future<void> cancelarTodos() async => agendados.clear();

  @override
  Future<void> abrirDefinicoes() async => definicoesAbertas++;
}
