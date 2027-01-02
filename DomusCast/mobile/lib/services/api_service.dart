import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';

/// Erro HTTP da API, com o código para a app escolher a mensagem certa.
/// [codigo] vem do corpo `{codigo, mensagem, request_id}` (8.4), quando existe.
class ApiException implements Exception {
  final int statusCode;
  final String? codigo;
  final String? mensagem;
  ApiException(this.statusCode, {this.codigo, this.mensagem});

  @override
  String toString() => mensagem ?? 'ApiException($statusCode, $codigo)';
}

/// Fonte do áudio selecionado. O stream evita carregar ficheiros grandes na memória.
class AudioAta {
  final String nome;
  final int tamanho;
  final Stream<List<int>> Function() abrirStream;

  const AudioAta(
      {required this.nome, required this.tamanho, required this.abrirStream});
}

/// Endereço da API. Definido no build com `--dart-define=API_BASE_URL=...`
/// (o APK da pipeline aponta para a VM em HTTPS); sem ele, usa o host da
/// máquina vista a partir do emulador Android.
const String kApiBaseUrl = String.fromEnvironment(
  'API_BASE_URL',
  defaultValue: 'http://10.0.2.2:8000',
);

/// Tempo máximo à espera do link do calendário (US-29).
const kTimeoutCalendario = Duration(seconds: 15);

class ApiService {
  static const _maxFotoBytes = 5 * 1024 * 1024;

  final String baseUrl;
  final http.Client _client;

  ApiService({
    this.baseUrl = kApiBaseUrl,
    http.Client? client,
  }) : _client = client ?? http.Client();

  /// US-09: o residente recebe `autor_nome` só se o autor o mostrou e nunca a
  /// `fracao`; `meu` indica os seus reportes. O administrador recebe nome e fração.
  Future<List<Map<String, dynamic>>> getReportes({
    String? credencial,
    String filtro = 'todos',
    String? estado,
  }) async {
    final query = <String, String>{
      if (filtro != 'todos') 'filtro': filtro,
      if (estado != null) 'estado': estado,
    };
    final r = await _client
        .get(
          Uri.parse('$baseUrl/reportes')
              .replace(queryParameters: query.isEmpty ? null : query),
          headers: credencial == null ? null : _auth(credencial),
        )
        // US-18: uma API que não responde mostra a lista guardada, como na US-28.
        .timeout(timeoutReportes);
    return (_corpo(r, 200) as List<dynamic>).cast<Map<String, dynamic>>();
  }

  /// Tempo máximo à espera de `getReportes`.
  static const timeoutReportes = Duration(seconds: 15);

  /// US-16: totais do mês atual no prédio, `{periodo: "AAAA-MM", resolvidos, abertos}`.
  /// Erros: 401 credencial inválida, 503 base de dados.
  Future<Map<String, dynamic>> getProgresso({required String credencial}) async {
    final r = await _client
        .get(
          Uri.parse('$baseUrl/progresso').replace(queryParameters: {'periodo': 'mes'}),
          headers: _auth(credencial),
        )
        .timeout(timeoutReportes);
    return _corpo(r, 200) as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> getReporte(int id, {String? credencial}) async {
    final r = await _client.get(
      Uri.parse('$baseUrl/reportes/$id'),
      headers: credencial == null ? null : _auth(credencial),
    );
    return _corpo(r, 200) as Map<String, dynamic>;
  }

  /// US-05: o administrador avança o estado e regista uma nota (1 a 500 caracteres).
  /// Devolve o detalhe atualizado, com o histórico.
  /// Erros: 403 residente, 404 reporte de outro condomínio, 409 com `codigo`
  /// `transicao_invalida` ou `reporte_resolvido`, 422 nota inválida, 503 base de dados.
  Future<Map<String, dynamic>> mudarEstado({
    required String credencial,
    required int reporteId,
    required String estado,
    required String nota,
  }) async {
    final r = await _client
        .patch(
          Uri.parse('$baseUrl/reportes/$reporteId/estado'),
          headers: {..._auth(credencial), 'Content-Type': 'application/json'},
          body: jsonEncode({'estado': estado, 'nota': nota}),
        )
        // Numa rede que não responde, o pedido não fica pendurado: a app mostra
        // que a alteração não foi confirmada (TimeoutException).
        .timeout(timeoutMudarEstado);
    return _corpo(r, 200) as Map<String, dynamic>;
  }

  /// Tempo máximo à espera da confirmação de `mudarEstado`.
  static const timeoutMudarEstado = Duration(seconds: 15);

  /// US-22: o administrador fecha [reporteId] como duplicado de [originalId].
  /// Devolve o detalhe do reporte, já Resolvido e ligado ao original.
  /// Erros: 403 residente, 404 reporte ou original inexistente ou de outro
  /// condomínio, 409 com `codigo` `reporte_igual`, `reporte_ja_duplicado`,
  /// `original_ja_duplicado`, `original_oculto`, `reporte_resolvido` ou
  /// `original_resolvido`, 503.
  Future<Map<String, dynamic>> marcarDuplicado({
    required String credencial,
    required int reporteId,
    required int originalId,
  }) async {
    final r = await _client
        .post(
          Uri.parse('$baseUrl/reportes/$reporteId/duplicado'),
          headers: {..._auth(credencial), 'Content-Type': 'application/json'},
          body: jsonEncode({'original_id': originalId}),
        )
        .timeout(timeoutMudarEstado);
    return _corpo(r, 200) as Map<String, dynamic>;
  }

  /// US-32: o administrador oculta o reporte aos residentes, ou repõe-no, com um
  /// motivo (1 a 500 caracteres). Devolve o detalhe atualizado.
  /// Erros: 403 residente, 404 reporte de outro condomínio, 409 com `codigo`
  /// `ja_oculto` ou `nao_oculto`, 422 motivo inválido, 503 base de dados.
  Future<Map<String, dynamic>> ocultarReporte({
    required String credencial,
    required int reporteId,
    required bool oculto,
    required String motivo,
  }) async {
    final r = await _client
        .put(
          Uri.parse('$baseUrl/reportes/$reporteId/oculto'),
          headers: {..._auth(credencial), 'Content-Type': 'application/json'},
          body: jsonEncode({'oculto': oculto, 'motivo': motivo}),
        )
        .timeout(timeoutMudarEstado);
    return _corpo(r, 200) as Map<String, dynamic>;
  }

  Future<Uint8List> getReporteFoto(int id, {String? credencial}) async {
    final r = await _client.get(
      Uri.parse('$baseUrl/reportes/$id/foto'),
      headers: credencial == null ? null : _auth(credencial),
    );
    if (r.statusCode != 200) throw _apiException(r);
    return r.bodyBytes;
  }

  /// Erros: 401 sem credencial válida, 403 administrador, 422 dados inválidos.
  Future<Map<String, dynamic>> criarReporte({
    required String credencial,
    required String descricao,
    Uint8List? fotoBytes,
    String? fotoNome,
    String? fotoAlt,
    bool mostrarNome = false,
    required String idempotencyKey,
  }) async {
    MediaType? tipoFoto;
    if (fotoBytes != null) {
      if (fotoBytes.length > _maxFotoBytes) {
        throw ArgumentError('A foto não pode exceder 5 MB.');
      }
      if (fotoNome == null || fotoAlt?.trim().isEmpty != false) {
        throw ArgumentError(
          'Foto e texto alternativo são obrigatórios em conjunto.',
        );
      }
      final extensao = fotoNome.split('.').last.toLowerCase();
      tipoFoto = switch (extensao) {
        'jpg' || 'jpeg' => MediaType('image', 'jpeg'),
        'png' => MediaType('image', 'png'),
        _ => throw ArgumentError('A foto tem de ser JPEG ou PNG.'),
      };
    }

    final request = http.MultipartRequest(
      'POST',
      Uri.parse('$baseUrl/reportes'),
    )
      ..headers.addAll({
        ..._auth(credencial),
        'Idempotency-Key': idempotencyKey,
      })
      ..fields.addAll({
        'descricao': descricao,
        'mostrar_nome': mostrarNome.toString(),
        if (fotoAlt != null) 'foto_alt': fotoAlt,
      });

    if (fotoBytes != null) {
      request.files.add(
        http.MultipartFile.fromBytes(
          'foto',
          fotoBytes,
          filename: fotoNome,
          contentType: tipoFoto,
        ),
      );
    }

    final streamedResponse = await _client.send(request);
    final response = await http.Response.fromStream(streamedResponse);
    if (response.statusCode != 200 && response.statusCode != 201) {
      throw _apiException(response);
    }
    return jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
  }

  // --- US-01: condomínio, frações e QR codes -------------------------------

  Map<String, String> _auth(String credencial) =>
      {'Authorization': 'Bearer $credencial'};

  dynamic _corpo(http.Response r, int esperado) {
    if (r.statusCode != esperado) throw _apiException(r);
    return jsonDecode(utf8.decode(r.bodyBytes));
  }

  ApiException _apiException(http.Response response) {
    try {
      final body = jsonDecode(utf8.decode(response.bodyBytes));
      if (body is Map<String, dynamic>) {
        return ApiException(
          response.statusCode,
          codigo: body['codigo'] as String?,
          mensagem: body['mensagem'] as String?,
        );
      }
    } on FormatException {
      return ApiException(response.statusCode);
    }
    return ApiException(response.statusCode);
  }

  /// Devolve `{id, nome, n_fracoes, credencial_admin, fracoes}`.
  Future<Map<String, dynamic>> criarCondominio({
    required String nome,
    required String nomeAdmin,
    required int nFracoes,
  }) async {
    final r = await _client.post(
      Uri.parse('$baseUrl/condominios'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode(
          {'nome': nome, 'nome_admin': nomeAdmin, 'n_fracoes': nFracoes}),
    );
    return _corpo(r, 201) as Map<String, dynamic>;
  }

  // --- US-19: convidar outro administrador -----------------------------------

  /// Administradores ativos `{id, nome, criado_em, eu}`; `eu` marca este telemóvel.
  Future<List<Map<String, dynamic>>> getAdministradores(
      int condominioId, String credencial) async {
    final r = await _client.get(
      Uri.parse('$baseUrl/condominios/$condominioId/administradores'),
      headers: _auth(credencial),
    );
    return (_corpo(r, 200) as List<dynamic>).cast<Map<String, dynamic>>();
  }

  /// Gera um código de convite `{codigo, expira_em}`, mostrado uma única vez.
  /// Erro 409 `limite_administradores` com 5 administradores.
  Future<Map<String, dynamic>> criarConviteAdmin(
      int condominioId, String credencial) async {
    final r = await _client.post(
      Uri.parse('$baseUrl/condominios/$condominioId/convites-admin'),
      headers: _auth(credencial),
    );
    return _corpo(r, 201) as Map<String, dynamic>;
  }

  /// US-30: remove um administrador (também o próprio). 204; erros 404 já
  /// removido ou de outro condomínio, 409 `ultimo_administrador`.
  Future<void> removerAdministrador(int administradorId, String credencial) async {
    final r = await _client.delete(
      Uri.parse('$baseUrl/administradores/$administradorId'),
      headers: _auth(credencial),
    );
    if (r.statusCode != 204) throw _apiException(r);
  }

  /// Entra como administrador com o código de convite. Devolve
  /// `{id, nome, condominio_id, condominio_nome, credencial}`.
  /// Erros: 404 `convite_invalido`, 409 `limite_administradores`, 429.
  Future<Map<String, dynamic>> entrarComConvite(
      {required String codigo, required String nome}) async {
    final r = await _client.post(
      Uri.parse('$baseUrl/administradores'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'codigo': codigo, 'nome': nome}),
    );
    return _corpo(r, 201) as Map<String, dynamic>;
  }

  /// Lista `{id, designacao, n_residentes}` das frações do condomínio.
  Future<List<Map<String, dynamic>>> getFracoes(
      int condominioId, String credencial) async {
    final r = await _client.get(
      Uri.parse('$baseUrl/condominios/$condominioId/fracoes'),
      headers: _auth(credencial),
    );
    return (_corpo(r, 200) as List<dynamic>).cast<Map<String, dynamic>>();
  }

  /// Gera um novo QR para a fração; devolve `{token, link, fracao, criado_em}`.
  Future<Map<String, dynamic>> gerarQr(int fracaoId, String credencial) async {
    final r = await _client.post(
      Uri.parse('$baseUrl/fracoes/$fracaoId/qr'),
      headers: _auth(credencial),
    );
    return _corpo(r, 201) as Map<String, dynamic>;
  }

  // --- US-20: revogar QR codes ----------------------------------------------

  /// Lista `{id, criado_em, n_residentes}` dos QR codes ativos da fração, sem o token.
  Future<List<Map<String, dynamic>>> getQrAtivos(
      int fracaoId, String credencial) async {
    final r = await _client.get(
      Uri.parse('$baseUrl/fracoes/$fracaoId/qr'),
      headers: _auth(credencial),
    );
    return (_corpo(r, 200) as List<dynamic>).cast<Map<String, dynamic>>();
  }

  /// Revoga todos os QR codes ativos da fração; devolve quantos foram revogados.
  Future<int> revogarTodosQr(int fracaoId, String credencial) async {
    final r = await _client.post(
      Uri.parse('$baseUrl/fracoes/$fracaoId/qr/revogar'),
      headers: _auth(credencial),
    );
    return (_corpo(r, 200) as Map<String, dynamic>)['revogados'] as int;
  }

  /// Revoga um QR code. Erros: 404 se já foi revogado ou não existe.
  Future<int> revogarQr(int qrId, String credencial) async {
    final r = await _client.post(
      Uri.parse('$baseUrl/qr/$qrId/revogar'),
      headers: _auth(credencial),
    );
    return (_corpo(r, 200) as Map<String, dynamic>)['revogados'] as int;
  }

  // --- US-15: identidade do residente ---------------------------------------

  /// Cria a identidade com o token do QR code; devolve
  /// `{id, nome, fracao, credencial, condominio_id}` (`condominio_id` desde a US-29).
  /// Erros: 404 QR code inválido ou revogado, 409 `nome_duplicado` ou `fracao_cheia`,
  /// 422 nome vazio, 429 demasiadas tentativas.
  Future<Map<String, dynamic>> criarIdentidade({
    required String token,
    required String nome,
  }) async {
    final r = await _client.post(
      Uri.parse('$baseUrl/identidades'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'token': token, 'nome': nome}),
    );
    return _corpo(r, 201) as Map<String, dynamic>;
  }

  // --- US-23: remover identidade ---------------------------------------------

  /// Lista `{id, nome, criado_em, papel}` dos residentes ativos da fração.
  Future<List<Map<String, dynamic>>> getIdentidadesFracao(
      int fracaoId, String credencial) async {
    final r = await _client
        .get(
          Uri.parse('$baseUrl/fracoes/$fracaoId/identidades'),
          headers: _auth(credencial),
        )
        .timeout(timeoutIdentidades);
    return (_corpo(r, 200) as List<dynamic>).cast<Map<String, dynamic>>();
  }

  /// Remove a identidade. Erros: 404 se já foi removida ou não existe.
  Future<void> removerIdentidade(int identidadeId, String credencial) async {
    final r = await _client.delete(
      Uri.parse('$baseUrl/identidades/$identidadeId'),
      headers: _auth(credencial),
    );
    if (r.statusCode != 204) throw _apiException(r);
  }

  /// Tempo máximo à espera das rotas das identidades e do papel (US-33).
  static const timeoutIdentidades = Duration(seconds: 15);

  /// US-33: atribui ou retira o papel de comissão (administrador).
  /// Sem resposta, a alteração pode ter sido feita: quem chama volta a ler a lista.
  Future<Map<String, dynamic>> alterarPapelIdentidade(
      int identidadeId, String papel, String credencial) async {
    final r = await _client
        .put(
          Uri.parse('$baseUrl/identidades/$identidadeId/papel'),
          headers: {..._auth(credencial), 'Content-Type': 'application/json'},
          body: jsonEncode({'papel': papel}),
        )
        .timeout(timeoutIdentidades);
    return _corpo(r, 200) as Map<String, dynamic>;
  }

  /// Identidade e papel atuais, sempre obtidos do servidor.
  Future<Map<String, dynamic>> getIdentidadeMe(String credencial) async {
    final r = await _client
        .get(Uri.parse('$baseUrl/identidades/me'), headers: _auth(credencial))
        .timeout(timeoutIdentidades);
    return _corpo(r, 200) as Map<String, dynamic>;
  }

  /// US-21: o residente corrige o nome, com as regras da US-15. Devolve
  /// `{id, nome, fracao, papel}`, como [getIdentidadeMe].
  /// Erros: 401 (também com a identidade removida), 409 `nome_duplicado`, 422 nome
  /// vazio ou com mais de 200 caracteres, 503.
  Future<Map<String, dynamic>> corrigirNome({
    required String credencial,
    required String nome,
  }) async {
    final r = await _client
        .patch(
          Uri.parse('$baseUrl/identidades/me'),
          headers: {..._auth(credencial), 'Content-Type': 'application/json'},
          body: jsonEncode({'nome': nome}),
        )
        .timeout(timeoutIdentidades);
    return _corpo(r, 200) as Map<String, dynamic>;
  }

  // --- US-13: reuniões -------------------------------------------------------

  /// Reuniões por data, com `criado_em` e `atualizado_em`.
  /// O administrador pode pedir também as reuniões passadas para tratar a ata.
  Future<List<Map<String, dynamic>>> getReunioes(String credencial,
      {bool incluirPassadas = false}) async {
    final r = await _client
        .get(
          Uri.parse('$baseUrl/reunioes').replace(
            queryParameters:
                incluirPassadas ? {'incluir_passadas': 'true'} : null,
          ),
          headers: _auth(credencial),
        )
        // Uma API que não responde (em vez de recusar a ligação) não deixa o
        // ecrã a carregar: lança TimeoutException e a app mostra a lista guardada.
        .timeout(timeoutReunioes);
    return (_corpo(r, 200) as List<dynamic>).cast<Map<String, dynamic>>();
  }

  /// Tempo máximo à espera de `getReunioes` (US-28).
  static const timeoutReunioes = Duration(seconds: 15);

  /// Agenda uma reunião (administrador). [dataHora] é enviada em UTC, com fuso.
  /// US-18: [idempotencyKey] é a mesma em cada reenvio da mesma reunião; a API
  /// devolve 201 com a reunião nova ou 200 com a que já tinha criado.
  /// Erros: 403 residente, 422 data no passado ou local inválido, 503 base de dados.
  Future<Map<String, dynamic>> agendarReuniao({
    required String credencial,
    required DateTime dataHora,
    required String local,
    required String idempotencyKey,
  }) async {
    final r = await _client.post(
      Uri.parse('$baseUrl/reunioes'),
      headers: {
        ..._auth(credencial),
        'Content-Type': 'application/json',
        'Idempotency-Key': idempotencyKey,
      },
      body: jsonEncode(
          {'data_hora': dataHora.toUtc().toIso8601String(), 'local': local}),
    );
    return _corpo(r, r.statusCode == 200 ? 200 : 201) as Map<String, dynamic>;
  }

  // --- US-06: quadro de avisos -----------------------------------------------

  /// Tempo máximo à espera de cada pedido dos avisos.
  static const timeoutAvisos = Duration(seconds: 15);

  /// Avisos do condomínio, do mais recente para o mais antigo: os ativos ou, com
  /// [arquivados], os do histórico. `{id, titulo, texto, local, reporte_id,
  /// reporte_resolvido, publicado_em, arquivado_em}`; `local` só vem preenchido num
  /// aviso de risco (US-14).
  Future<List<Map<String, dynamic>>> getAvisos(String credencial,
      {bool arquivados = false}) async {
    final r = await _client
        .get(
          Uri.parse('$baseUrl/avisos')
              .replace(queryParameters: {'arquivados': '$arquivados'}),
          headers: _auth(credencial),
        )
        .timeout(timeoutAvisos);
    return (_corpo(r, 200) as List<dynamic>).cast<Map<String, dynamic>>();
  }

  /// Publica um aviso (administrador) e devolve-o. Com [reporteId] e [local], é um
  /// aviso de risco ligado a esse reporte (US-14).
  /// Erros: 403 residente, 422 título (1 a 120), texto (1 a 2000) ou local (1 a 200)
  /// inválido, 503. Num aviso de risco, também 404 e 409 `aviso_ja_existe`,
  /// `reporte_resolvido` ou `reporte_oculto`.
  Future<Map<String, dynamic>> publicarAviso({
    required String credencial,
    required String titulo,
    required String texto,
    int? reporteId,
    String? local,
  }) async {
    final r = await _client
        .post(
          Uri.parse('$baseUrl/avisos'),
          headers: {..._auth(credencial), 'Content-Type': 'application/json'},
          body: jsonEncode({
            'titulo': titulo,
            'texto': texto,
            if (reporteId != null) 'reporte_id': reporteId,
            if (local != null) 'local': local,
          }),
        )
        .timeout(timeoutAvisos);
    return _corpo(r, 201) as Map<String, dynamic>;
  }

  /// Passa um aviso para o histórico (administrador) e devolve-o.
  /// Erros: 403 residente, 404 de outro condomínio, 409 `aviso_ja_arquivado`, 503.
  Future<Map<String, dynamic>> arquivarAviso(int id, String credencial) async {
    final r = await _client
        .post(Uri.parse('$baseUrl/avisos/$id/arquivar'), headers: _auth(credencial))
        .timeout(timeoutAvisos);
    return _corpo(r, 200) as Map<String, dynamic>;
  }

  // --- US-10: transcrição privada da ata -----------------------------------

  /// Tempo máximo à espera de `getAta` e `repetirTranscricaoAta` (US-10); o envio
  /// do áudio não tem, porque 200 MB numa rede lenta podem demorar minutos.
  static const timeoutAta = Duration(seconds: 15);

  Future<Map<String, dynamic>> getAta(int reuniaoId, String credencial) async {
    final r = await _client
        .get(
          Uri.parse('$baseUrl/reunioes/$reuniaoId/ata'),
          headers: _auth(credencial),
        )
        .timeout(timeoutAta);
    return _corpo(r, 200) as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> carregarAudioAta({
    required int reuniaoId,
    required String credencial,
    required AudioAta audio,
  }) async {
    final extensao = audio.nome.split('.').last.toLowerCase();
    final subtipo = switch (extensao) {
      'mp3' => 'mpeg',
      'm4a' => 'mp4',
      'wav' => 'wav',
      _ => throw ArgumentError('Use um ficheiro MP3, M4A ou WAV.'),
    };
    if (audio.tamanho == 0 || audio.tamanho > 200000000) {
      throw ArgumentError('O áudio deve ter entre 1 byte e 200 MB.');
    }
    final request = http.MultipartRequest(
      'POST',
      Uri.parse('$baseUrl/reunioes/$reuniaoId/ata/audio'),
    )..headers.addAll(_auth(credencial));
    request.files.add(http.MultipartFile(
      'audio',
      audio.abrirStream(),
      audio.tamanho,
      filename: audio.nome,
      contentType: MediaType('audio', subtipo),
    ));
    final streamed = await _client.send(request);
    final response = await http.Response.fromStream(streamed);
    return _corpo(response, 202) as Map<String, dynamic>;
  }

  /// Recomeça a transcrição com o áudio original guardado no servidor.
  Future<Map<String, dynamic>> repetirTranscricaoAta(
      int reuniaoId, String credencial) async {
    final r = await _client
        .post(
          Uri.parse('$baseUrl/reunioes/$reuniaoId/ata/repetir'),
          headers: _auth(credencial),
        )
        .timeout(timeoutAta);
    return _corpo(r, 202) as Map<String, dynamic>;
  }

  // --- US-24 e US-25: escrever, rever e aprovar a ata ------------------------

  /// Guarda o rascunho, sem o publicar. Devolve a ata atualizada.
  /// Sem ata, ou com a transcrição falhada, cria ou converte a ata em manual
  /// (`origem: manual`, US-25).
  /// [anterior] é o rascunho tal como a API o devolveu antes desta edição (vazio
  /// se não havia ata): se outro administrador tiver guardado entretanto, a API
  /// recusa (`ata_alterada`, US-24).
  /// Erros: 404 reunião inexistente, 409 `ata_alterada`, `ata_ja_aprovada`,
  /// `ata_em_processamento` ou `reuniao_futura`, 422 texto vazio ou acima do
  /// limite, 503 base de dados.
  Future<Map<String, dynamic>> guardarRascunhoAta(
      int reuniaoId, String credencial, String rascunho,
      {required String anterior}) async {
    final r = await _client
        .put(
          Uri.parse('$baseUrl/reunioes/$reuniaoId/ata'),
          headers: {..._auth(credencial), 'Content-Type': 'application/json'},
          body: jsonEncode({'rascunho': rascunho, 'rascunho_anterior': anterior}),
        )
        .timeout(timeoutAta);
    return _corpo(r, 200) as Map<String, dynamic>;
  }

  /// Aprova e publica o rascunho guardado. Devolve a ata aprovada.
  /// [revisto] é o rascunho que o administrador reviu, tal como a API o devolveu:
  /// a API só publica se ainda for o guardado (senão, `ata_alterada`).
  /// Erros: 404 sem ata, 409 `ata_alterada`, `ata_ja_aprovada`, `ata_em_processamento`
  /// ou `ata_sem_rascunho`, 503 base de dados.
  Future<Map<String, dynamic>> aprovarAta(int reuniaoId, String credencial,
      {required String revisto}) async {
    final r = await _client
        .post(
          Uri.parse('$baseUrl/reunioes/$reuniaoId/ata/aprovar'),
          headers: {..._auth(credencial), 'Content-Type': 'application/json'},
          body: jsonEncode({'rascunho': revisto}),
        )
        .timeout(timeoutAta);
    return _corpo(r, 200) as Map<String, dynamic>;
  }

  // --- US-29: feed iCal do condomínio ----------------------------------------
  // Com a API a aceitar a ligação mas sem responder, o pedido ficava pendurado e o
  // ecrã nunca mostrava o erro; com o timeout, passa a "Tentar novamente".

  /// Link de subscrição do calendário do condomínio de quem pede (administrador
  /// ou residente); a API sabe o condomínio pela credencial.
  /// Erros: 401 sem credencial válida (ex.: residente removido, US-23), 503 indisponível.
  Future<String> getLinkCalendario(String credencial) async {
    final r = await _client
        .get(Uri.parse('$baseUrl/calendario'), headers: _auth(credencial))
        .timeout(kTimeoutCalendario);
    return (_corpo(r, 200) as Map<String, dynamic>)['url'] as String;
  }

  /// Gera um novo link para o condomínio do administrador; o anterior deixa de funcionar.
  /// Erros: 401 sem credencial válida, 403 residente, 503 indisponível.
  Future<String> regenerarLinkCalendario(String credencial) async {
    final r = await _client
        .post(Uri.parse('$baseUrl/calendario/regenerar'), headers: _auth(credencial))
        .timeout(kTimeoutCalendario);
    return (_corpo(r, 200) as Map<String, dynamic>)['url'] as String;
  }
}
