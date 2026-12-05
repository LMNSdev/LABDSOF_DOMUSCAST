import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../services/api_service.dart';
import 'queue_db.dart';

/// Motivo dos itens de um residente cuja identidade foi removida (US-23).
const kMotivoAcessoRemovido = 'O seu acesso foi removido.';

/// Motivo de uma reunião recusada (422) cuja data passou enquanto estava na fila
/// (ecrã 5 do wireframe): a API só diz "Dados inválidos.".
const kMotivoReuniaoPassada = 'A data da reunião já passou.';

/// Motivo dos itens de um administrador cuja credencial deixou de ser aceite.
const kMotivoSessaoInvalida = 'A sessão de administrador já não é válida.';

/// Tempo máximo à espera de cada reporte ou reunião.
const kTimeoutEnvio = Duration(seconds: 30);

/// Tempo máximo de cada envio de áudio pela fila: 200 MB a 1 Mbit/s demoram
/// cerca de 27 minutos. Passado o limite, conta como falha transitória (uma
/// ligação pendurada, por exemplo ao mudar de Wi-Fi para dados móveis).
const kTimeoutAudio = Duration(minutes: 30);

/// A sessão que envia a fila. A fila guarda [autor] em vez da credencial, que
/// fica só no armazenamento seguro: o papel e o SHA-256 da credencial. Uma nova
/// identidade no mesmo telemóvel (outra credencial) é outro autor.
@immutable
class SessaoEnvio {
  final String credencial;
  final bool administrador;

  const SessaoEnvio({required this.credencial, required this.administrador});

  String get autor =>
      '${administrador ? 'administrador' : 'residente'}:'
      '${sha256.convert(utf8.encode(credencial)).toString().substring(0, 32)}';
}

@immutable
class ResultadoEnvio {
  /// A API recusou a credencial (401): os itens deste autor ficaram recusados.
  final bool acessoRemovido;

  /// Uma falha transitória (rede, 5xx, 408, 429) parou o envio de algum tipo.
  final bool falhaTransitoria;

  const ResultadoEnvio({this.acessoRemovido = false, this.falhaTransitoria = false});
}

/// Envia a fila de uma sessão: por tipo, cada um pela ordem de criação, só os
/// itens desta sessão e um só envio de cada vez (o áudio num ciclo à parte).
///
/// - Falha transitória (sem ligação, timeout, TLS, 5xx, 408, 429): para o envio
///   desse tipo; o item volta a ser tentado na vez seguinte, sem perder a vez.
/// - Recusa definitiva (outro 4xx): o item fica `recusado` com o motivo da API e
///   o envio continua com o seguinte.
/// - 401: todos os itens pendentes desta sessão ficam recusados e o envio para.
class EnvioFila {
  final FilaLocal fila;
  final ApiService api;
  final SessaoEnvio sessao;

  /// Limite de cada envio de áudio (ver [kTimeoutAudio]).
  final Duration timeoutAudio;

  EnvioFila({
    required this.fila,
    required this.api,
    required this.sessao,
    this.timeoutAudio = kTimeoutAudio,
  });

  /// Dois ciclos independentes: o áudio (que pode demorar minutos) nunca atrasa
  /// os reportes e as reuniões guardados depois dele.
  late final _principal = _Ciclo(() => _umaVolta(const [TipoFila.reporte, TipoFila.reuniao]));
  late final _audio = _Ciclo(() => _umaVolta(const [TipoFila.audio]));

  /// Com um envio a decorrer, não começa outro: o que está a decorrer dá mais
  /// uma volta no fim, para apanhar o que foi guardado entretanto. Termina
  /// quando os dois ciclos terminarem.
  Future<ResultadoEnvio> enviar() async {
    final [principal, audio] = await Future.wait([_principal.correr(), _audio.correr()]);
    return ResultadoEnvio(
      acessoRemovido: principal.acessoRemovido || audio.acessoRemovido,
      falhaTransitoria: principal.falhaTransitoria || audio.falhaTransitoria,
    );
  }

  Future<ResultadoEnvio> _umaVolta(List<TipoFila> tipos) async {
    if (!sessao.administrador) await fila.adotar(sessao.autor);
    var transitoria = false;
    for (final tipo in tipos) {
      final itens = [
        for (final i in await fila.itens(tipo: tipo))
          if (i.autor == sessao.autor && i.estado == EstadoItem.pendente) i,
      ];
      for (final item in itens) {
        final falha = await _enviarItem(item);
        if (falha == _Falha.acesso) {
          await _recusarTodos();
          return const ResultadoEnvio(acessoRemovido: true);
        }
        if (falha == _Falha.transitoria) {
          transitoria = true;
          break;
        }
      }
    }
    return ResultadoEnvio(falhaTransitoria: transitoria);
  }

  Future<void> _recusarTodos() => recusarDoAutor(fila, sessao);

  /// `null` se o item foi enviado ou recusado; senão, o tipo de falha.
  Future<_Falha?> _enviarItem(ItemFila item) async {
    try {
      await _pedido(item);
    } on ApiException catch (e) {
      if (e.statusCode == 401) return _Falha.acesso;
      if (e.statusCode >= 500 || e.statusCode == 408 || e.statusCode == 429) {
        return _Falha.transitoria;
      }
      await fila.recusar(item, _motivo(item, e));
      return null;
    } on ArgumentError catch (e) {
      // Validação da app (ex.: formato do áudio): reenviar dava o mesmo erro.
      await fila.recusar(item, '${e.message}');
      return null;
    } on FileSystemException {
      await fila.recusar(item, 'O ficheiro já não está no telemóvel.');
      return null;
    } catch (_) {
      // Sem ligação, timeout, TLS ou resposta que não é JSON: tenta mais tarde.
      return _Falha.transitoria;
    }
    await descartar(fila, item);
    return null;
  }

  /// A mensagem da API, exceto numa reunião cuja data já passou: o 422 de
  /// validação só diz "Dados inválidos." e quem lê não percebe porquê.
  String _motivo(ItemFila item, ApiException e) {
    if (item.tipo == TipoFila.reuniao && e.statusCode == 422) {
      final dataHora = DateTime.tryParse(item.dados['data_hora'] as String? ?? '');
      if (dataHora != null && !dataHora.isAfter(DateTime.now())) return kMotivoReuniaoPassada;
    }
    return e.mensagem ?? 'Recusado pelo servidor (${e.statusCode}).';
  }

  Future<void> _pedido(ItemFila item) async {
    final d = item.dados;
    switch (item.tipo) {
      case TipoFila.reporte:
        await api
            .criarReporte(
              credencial: sessao.credencial,
              descricao: d['descricao'] as String,
              fotoBytes: d['foto'] as Uint8List?,
              fotoNome: d['foto_nome'] as String?,
              fotoAlt: d['foto_alt'] as String?,
              mostrarNome: d['mostrar_nome'] == true,
              idempotencyKey: d['idempotency_key'] as String,
            )
            .timeout(kTimeoutEnvio);
      case TipoFila.reuniao:
        await api
            .agendarReuniao(
              credencial: sessao.credencial,
              dataHora: DateTime.parse(d['data_hora'] as String),
              local: d['local'] as String,
              idempotencyKey: d['idempotency_key'] as String,
            )
            .timeout(kTimeoutEnvio);
      case TipoFila.audio:
        final ficheiro = File(d['ficheiro'] as String);
        final tamanho = await ficheiro.length();
        // Reenviar o mesmo áudio é seguro: a US-10 compara o SHA-256 e devolve a mesma ata.
        await api
            .carregarAudioAta(
              reuniaoId: d['reuniao_id'] as int,
              credencial: sessao.credencial,
              audio: AudioAta(nome: d['nome'] as String, tamanho: tamanho, abrirStream: ficheiro.openRead),
            )
            .timeout(timeoutAudio);
    }
  }
}

enum _Falha { transitoria, acesso }

/// Um ciclo de envio com no máximo uma execução de cada vez.
class _Ciclo {
  final Future<ResultadoEnvio> Function() _volta;
  _Ciclo(this._volta);

  Future<ResultadoEnvio>? _emCurso;
  bool _repetir = false;

  Future<ResultadoEnvio> correr() {
    final emCurso = _emCurso;
    if (emCurso != null) {
      _repetir = true;
      return emCurso;
    }
    final ciclo = _executar();
    _emCurso = ciclo;
    ciclo.whenComplete(() {
      if (identical(_emCurso, ciclo)) _emCurso = null;
    }).ignore();
    return ciclo;
  }

  Future<ResultadoEnvio> _executar() async {
    try {
      ResultadoEnvio resultado;
      do {
        _repetir = false;
        resultado = await _volta();
      } while (_repetir && !resultado.acessoRemovido && !resultado.falhaTransitoria);
      return resultado;
    } catch (e) {
      // Ex.: o SQLite falhou. Nada sai da fila; tenta de novo na vez seguinte.
      debugPrint('US-18: envio da fila interrompido (${e.runtimeType})');
      return const ResultadoEnvio(falhaTransitoria: true);
    }
  }
}

/// A credencial de [sessao] deixou de ser aceite (401): os itens pendentes dela
/// ficam recusados e no telemóvel. Devolve quantos itens dela ficaram na fila.
Future<int> recusarDoAutor(FilaLocal fila, SessaoEnvio sessao) async {
  final motivo = sessao.administrador ? kMotivoSessaoInvalida : kMotivoAcessoRemovido;
  var n = 0;
  for (final i in await fila.itens()) {
    if (i.autor != sessao.autor) continue;
    n++;
    if (i.estado == EstadoItem.pendente) await fila.recusar(i, motivo);
  }
  return n;
}

/// Tira o item da fila e apaga a cópia do áudio (depois de enviado, ou quando
/// o utilizador o remove em "Por enviar").
Future<void> descartar(FilaLocal fila, ItemFila item) async {
  await fila.remover(item);
  final ficheiro = item.dados['ficheiro'];
  if (item.tipo == TipoFila.audio && ficheiro is String) {
    try {
      await File(ficheiro).delete();
    } on FileSystemException {
      // Já não existia.
    }
  }
}
