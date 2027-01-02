import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:workmanager/workmanager.dart';

import '../services/api_service.dart';
import '../services/preferencias.dart';
import '../services/sessao_residente.dart';
import '../widgets/estado_badge.dart';
import 'envio_fila.dart';
import 'lembretes.dart';

/// US-11: notificação local quando um reporte do residente (autor ou co-reporter,
/// US-22) muda de estado, sem fornecedor de push (ADR-009). De 15 em 15 minutos, o
/// mínimo do Android, uma tarefa em segundo plano pede
/// `GET /reportes?filtro=meus&atualizado_desde=` e compara cada estado com o último
/// que o telemóvel conhece. A primeira sincronização só guarda os estados.
const kTarefaEstadoReportes = 'estado_reportes';
const kIntervaloEstadoReportes = Duration(minutes: 15);

/// Os lembretes das reuniões (US-27) usam o id da reunião; as notificações de estado
/// ficam acima deste valor, para o reporte #3 não substituir o lembrete da reunião 3.
const kBaseIdNotificacaoReporte = 1 << 30;

@immutable
class NotificacaoEstado {
  final int reporteId;
  final String estado;

  const NotificacaoEstado({required this.reporteId, required this.estado});

  /// Texto mínimo, sem descrição nem nomes (TM-08): "Reporte #12: Em curso".
  String get texto => 'Reporte #$reporteId: ${EstadoBadge.estilo(estado).label}';

  /// Uma por reporte: uma mudança nova substitui a anterior ainda por ler.
  int get id => kBaseIdNotificacaoReporte + reporteId % kBaseIdNotificacaoReporte;

  String get payload => '$kPrefixoPayloadReporte$reporteId';

  @override
  bool operator ==(Object other) =>
      other is NotificacaoEstado && other.reporteId == reporteId && other.estado == estado;

  @override
  int get hashCode => Object.hash(reporteId, estado);

  @override
  String toString() => texto;
}

/// O que o telemóvel sabe dos reportes do residente, entre sincronizações.
@immutable
class EstadosConhecidos {
  /// [SessaoEnvio.autor] da identidade: outra identidade no telemóvel recomeça do zero.
  final String autor;

  /// O maior `atualizado_em` recebido, pelo relógio da API e não do telemóvel.
  final DateTime? desde;

  /// O último estado de cada reporte.
  final Map<int, String> estados;

  const EstadosConhecidos({required this.autor, this.desde, this.estados = const {}});

  Map<String, dynamic> toJson() => {
        'autor': autor,
        'desde': desde?.toUtc().toIso8601String(),
        'estados': {for (final e in estados.entries) '${e.key}': e.value},
      };

  factory EstadosConhecidos.fromJson(Map<String, dynamic> j) => EstadosConhecidos(
        autor: j['autor'] as String,
        desde: j['desde'] is String ? DateTime.parse(j['desde'] as String) : null,
        estados: {
          for (final e in (j['estados'] as Map<String, dynamic>).entries)
            int.parse(e.key): e.value as String,
        },
      );
}

/// O estado com que todos os reportes começam (US-02).
const kEstadoInicial = 'aberto';

typedef ResultadoAplicacao = ({EstadosConhecidos estados, List<NotificacaoEstado> notificacoes});

/// Compara os [reportes] recebidos com os estados [anteriores].
///
/// Sem [anteriores] da mesma identidade ([autor]), é a primeira sincronização: guarda
/// os estados e não notifica, para não avisar de tudo o que já existia. Um reporte
/// ainda desconhecido (um reporte novo do residente, ou o original de que passou a
/// ser co-reporter) compara-se com Aberto, o estado inicial de todos: um reporte
/// enviado e posto Em curso antes da sincronização seguinte também é notificado.
/// Duas mudanças no mesmo intervalo dão uma notificação, com o estado atual.
ResultadoAplicacao aplicarSincronizacao(
  EstadosConhecidos? anteriores,
  String autor,
  List<Map<String, dynamic>> reportes,
) {
  final primeira = anteriores == null || anteriores.autor != autor;
  final estados = primeira ? <int, String>{} : {...anteriores.estados};
  var desde = primeira ? null : anteriores.desde;
  final notificacoes = <NotificacaoEstado>[];
  for (final r in reportes) {
    final id = r['id'];
    final estado = r['estado'];
    if (id is! int || estado is! String) continue;
    final anterior = estados[id] ?? kEstadoInicial;
    if (!primeira && anterior != estado) {
      notificacoes.add(NotificacaoEstado(reporteId: id, estado: estado));
    }
    estados[id] = estado;
    final texto = r['atualizado_em'];
    final atualizado = texto is String ? DateTime.tryParse(texto)?.toUtc() : null;
    if (atualizado != null && (desde == null || atualizado.isAfter(desde))) desde = atualizado;
  }
  notificacoes.sort((a, b) => a.reporteId.compareTo(b.reporteId));
  return (
    estados: EstadosConhecidos(autor: autor, desde: desde, estados: estados),
    notificacoes: notificacoes,
  );
}

abstract class GuardaEstados {
  Future<EstadosConhecidos?> ler();
  Future<void> guardar(EstadosConhecidos estados);
  Future<void> apagar();
}

/// No armazenamento seguro, como a sessão: os números dos reportes são da identidade.
class SeguraGuardaEstados implements GuardaEstados {
  static const _chave = 'estados_reportes_conhecidos';
  final FlutterSecureStorage _storage;

  SeguraGuardaEstados([FlutterSecureStorage? storage])
      : _storage = storage ?? const FlutterSecureStorage();

  @override
  Future<EstadosConhecidos?> ler() async {
    try {
      final raw = await _storage.read(key: _chave);
      if (raw == null) return null;
      return EstadosConhecidos.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      // Dados corrompidos: recomeça como na primeira sincronização, sem notificar.
      return null;
    }
  }

  @override
  Future<void> guardar(EstadosConhecidos estados) =>
      _storage.write(key: _chave, value: jsonEncode(estados.toJson()));

  @override
  Future<void> apagar() => _storage.delete(key: _chave);
}

/// Usado nos testes.
class MemoriaGuardaEstados implements GuardaEstados {
  EstadosConhecidos? guardados;

  MemoriaGuardaEstados([this.guardados]);

  @override
  Future<EstadosConhecidos?> ler() async => guardados;

  @override
  Future<void> guardar(EstadosConhecidos estados) async => guardados = estados;

  @override
  Future<void> apagar() async => guardados = null;
}

abstract class NotificadorEstados {
  Future<void> mostrar(NotificacaoEstado notificacao);
}

class PluginNotificadorEstados implements NotificadorEstados {
  static const _detalhes = NotificationDetails(
    android: AndroidNotificationDetails(
      'estado_reportes',
      'Estado dos reportes',
      channelDescription: 'Aviso quando um reporte seu muda de estado.',
      importance: Importance.defaultImportance,
    ),
  );

  final _plugin = FlutterLocalNotificationsPlugin();
  bool _iniciado = false;

  @override
  Future<void> mostrar(NotificacaoEstado n) async {
    if (!_iniciado) {
      // Na tarefa em segundo plano não há ecrã: o toque é tratado pela app quando
      // abre (`PluginLembretes.iniciar`).
      await _plugin.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings('@mipmap/ic_launcher'),
        ),
      );
      _iniciado = true;
    }
    await _plugin.show(
      id: n.id,
      title: n.texto,
      notificationDetails: _detalhes,
      payload: n.payload,
    );
  }
}

/// Usado nos testes.
class MemoriaNotificadorEstados implements NotificadorEstados {
  final List<NotificacaoEstado> mostradas = [];

  @override
  Future<void> mostrar(NotificacaoEstado notificacao) async => mostradas.add(notificacao);
}

enum ResultadoSincronizacao {
  /// Desligadas nas Definições: nem há pedido.
  desligada,

  /// Sem residente no telemóvel, ou 401 (identidade removida, US-23): a tarefa pára.
  parada,

  /// Só guardou os estados.
  primeira,
  feita,

  /// Sem ligação ou a API em baixo: tenta outra vez no intervalo seguinte.
  falhou,
}

/// Uma sincronização: o trabalho da tarefa em segundo plano, sem o plugin.
Future<ResultadoSincronizacao> sincronizarEstados({
  required ApiService api,
  required SessaoResidenteStore sessoes,
  required Preferencias preferencias,
  required GuardaEstados guarda,
  required NotificadorEstados notificador,
}) async {
  if (!await preferencias.notificacoesEstado()) return ResultadoSincronizacao.desligada;
  final sessao = await sessoes.ler();
  if (sessao == null) {
    await guarda.apagar();
    return ResultadoSincronizacao.parada;
  }
  final autor = SessaoEnvio(credencial: sessao.credencial, administrador: false).autor;
  final anteriores = await guarda.ler();
  final mesmaIdentidade = anteriores != null && anteriores.autor == autor;
  final List<Map<String, dynamic>> reportes;
  try {
    reportes = await api.getReportes(
      credencial: sessao.credencial,
      filtro: 'meus',
      atualizadoDesde: mesmaIdentidade ? anteriores.desde : null,
    );
  } on ApiException catch (e) {
    if (e.statusCode == 401) {
      await guarda.apagar();
      return ResultadoSincronizacao.parada;
    }
    return ResultadoSincronizacao.falhou;
  } catch (_) {
    return ResultadoSincronizacao.falhou;
  }
  final resultado = aplicarSincronizacao(anteriores, autor, reportes);
  // Guardado antes de notificar: uma tarefa interrompida a meio não volta a
  // notificar a mesma mudança.
  await guarda.guardar(resultado.estados);
  for (final n in resultado.notificacoes) {
    try {
      await notificador.mostrar(n);
    } catch (_) {
      // Sem autorização para notificações: o estado continua visível na lista (US-03).
    }
  }
  return mesmaIdentidade ? ResultadoSincronizacao.feita : ResultadoSincronizacao.primeira;
}

abstract class AgendadorEstados {
  /// Agenda a tarefa periódica; se já estiver agendada, fica como está.
  Future<void> ligar();
  Future<void> desligar();
}

class WorkmanagerAgendador implements AgendadorEstados {
  const WorkmanagerAgendador();

  static bool _iniciado = false;

  /// Chamado no `main`: liga o Workmanager à função que corre as tarefas.
  static Future<void> iniciar() async {
    if (_iniciado) return;
    await Workmanager().initialize(despacharTarefas);
    _iniciado = true;
  }

  @override
  Future<void> ligar() async {
    await iniciar();
    await Workmanager().registerPeriodicTask(
      kTarefaEstadoReportes,
      kTarefaEstadoReportes,
      frequency: kIntervaloEstadoReportes,
      constraints: Constraints(networkType: NetworkType.connected),
      // Cada arranque da app volta a ligar: `keep` não reinicia o intervalo.
      existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
    );
  }

  @override
  Future<void> desligar() async {
    await iniciar();
    await Workmanager().cancelByUniqueName(kTarefaEstadoReportes);
  }
}

/// Usado nos testes.
class MemoriaAgendador implements AgendadorEstados {
  bool ligado;
  int ligacoes = 0;

  MemoriaAgendador({this.ligado = false});

  @override
  Future<void> ligar() async {
    ligacoes++;
    ligado = true;
  }

  @override
  Future<void> desligar() async => ligado = false;
}

/// O que os ecrãs fazem com as notificações de estado: arrancar a tarefa, o
/// interruptor das Definições, o pedido de autorização e o 401.
class NotificacoesEstado {
  final Preferencias preferencias;
  final AgendadorEstados agendador;
  final GuardaEstados guarda;

  /// A autorização de notificações é da app: a mesma dos lembretes (US-27).
  final Lembretes autorizacao;

  NotificacoesEstado({
    required this.preferencias,
    required this.agendador,
    required this.guarda,
    required this.autorizacao,
  });

  factory NotificacoesEstado.doTelemovel({Preferencias? preferencias, Lembretes? autorizacao}) =>
      NotificacoesEstado(
        preferencias: preferencias ?? SeguraPreferencias(),
        agendador: const WorkmanagerAgendador(),
        guarda: SeguraGuardaEstados(),
        autorizacao: autorizacao ?? PluginLembretes.instancia,
      );

  /// Ao abrir a app com um residente: agenda a tarefa, se estiverem ligadas.
  Future<void> arrancar() async {
    try {
      if (await preferencias.notificacoesEstado()) await agendador.ligar();
    } catch (_) {
      // Sem Workmanager (ex.: testes): o estado continua visível na lista.
    }
  }

  Future<bool> ligadas() => preferencias.notificacoesEstado();

  /// O interruptor das Definições. Ao desligar, os estados conhecidos são apagados:
  /// ao voltar a ligar, a primeira sincronização não avisa do que mudou entretanto.
  Future<void> definir(bool ligadas) async {
    await preferencias.definirNotificacoesEstado(ligadas);
    if (ligadas) {
      await agendador.ligar();
      if (!await autorizacao.autorizados()) await autorizacao.pedirAutorizacao();
    } else {
      await agendador.desligar();
      await guarda.apagar();
    }
  }

  /// Depois do primeiro reporte enviado: perguntar só se estão ligadas, se a app
  /// ainda não perguntou e se o Android ainda não autoriza (ex.: pela US-27).
  Future<bool> devePerguntar() async {
    try {
      return await preferencias.notificacoesEstado() &&
          !await preferencias.notificacoesEstadoExplicadas() &&
          !await autorizacao.autorizados();
    } catch (_) {
      return false;
    }
  }

  /// A resposta ao pedido: "Permitir notificações" pede a autorização do Android.
  Future<void> responder({required bool permitir}) async {
    await preferencias.marcarNotificacoesEstadoExplicadas();
    if (permitir) await autorizacao.pedirAutorizacao();
  }

  /// US-23: a identidade foi removida. A tarefa pára e os estados são apagados.
  Future<void> parar() async {
    try {
      await agendador.desligar();
    } catch (_) {
      // Sem Workmanager: não há tarefa a parar.
    }
    try {
      await guarda.apagar();
    } catch (_) {
      // Sem armazenamento seguro: não há estados guardados.
    }
  }
}

/// A tarefa em segundo plano corre noutro isolate, sem ecrãs: lê a sessão e as
/// preferências do armazenamento seguro e cria o seu próprio [ApiService].
@pragma('vm:entry-point')
void despacharTarefas() {
  Workmanager().executeTask((tarefa, _) async {
    if (tarefa != kTarefaEstadoReportes) return true;
    WidgetsFlutterBinding.ensureInitialized();
    final resultado = await sincronizarEstados(
      api: ApiService(),
      sessoes: SeguraSessaoResidenteStore(),
      preferencias: SeguraPreferencias(),
      guarda: SeguraGuardaEstados(),
      notificador: PluginNotificadorEstados(),
    );
    if (resultado == ResultadoSincronizacao.parada ||
        resultado == ResultadoSincronizacao.desligada) {
      await Workmanager().cancelByUniqueName(kTarefaEstadoReportes);
    }
    // Uma falha não pede nova tentativa: fica para o intervalo seguinte, sem gastar
    // mais bateria.
    return true;
  });
}
