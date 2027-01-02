import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart' show getDatabasesPath;

import '../local/envio_fila.dart';
import '../local/queue_db.dart';
import '../services/api_service.dart';
import 'reunioes_screen.dart';

/// US-18: aviso depois de guardar o áudio na fila.
const kSemLigacaoAudioGuardado =
    'Sem ligação. O áudio fica guardado e é enviado quando a ligação voltar.';

/// Pasta privada da app onde fica a cópia do áudio por enviar (ao lado da `queue.db`).
Future<String> pastaFilaAudio() async => p.join(await getDatabasesPath(), 'fila_audio');

/// Limite do texto da ata, igual ao da API (`MAX_TEXTO_ATA`).
const kMaxTextoAta = 20000;

/// Tentativas automáticas da transcrição, igual ao Worker (`MAX_TENTATIVAS`).
const kMaxTentativasIa = 5;

/// Tamanho do texto como a API o conta: sem espaços nas pontas e em code points
/// (o `len` do Python), não em grafemas como o `maxLength` do Flutter. Um acento
/// decomposto ou um emoji composto conta mais de um.
int tamanhoTextoAta(String texto) => texto.trim().runes.length;

typedef EscolherAudioAta = Future<AudioAta?> Function();

Future<AudioAta?> escolherAudioAta() async {
  final ficheiros = await FilePicker.pickFiles(
    type: FileType.custom,
    allowedExtensions: ['mp3', 'm4a', 'wav'],
  );
  if (ficheiros.isEmpty) return null;
  final ficheiro = ficheiros.first;
  final tamanho = await ficheiro.length();
  if (tamanho == null) throw StateError('Não foi possível ler o ficheiro.');
  return AudioAta(
    nome: ficheiro.name,
    tamanho: tamanho,
    abrirStream: ficheiro.readAsByteStream,
  );
}

/// Área privada do administrador: o resultado fica pendente até revisão humana.
///
/// US-10: envio do áudio e acompanhamento da transcrição.
/// US-24 (wireframe `docs/sprintB/design/us-24.html`): rever o rascunho com a
/// transcrição, editá-lo ("Guardar rascunho" e "Aprovar ata" são ações distintas),
/// confirmar antes de publicar e, depois, ver só o texto aprovado.
/// US-25 (wireframe `docs/sprintB/design/us-25.html`): sem ata, ou com a
/// transcrição falhada, o administrador escreve uma ata manual, que segue a mesma
/// aprovação e fica identificada como manual.
/// US-31 (wireframe `docs/sprintB/design/us-31.html`): depois de uma tentativa
/// falhada da IA, mostra quando é a próxima e deixa escrever a ata manual sem esperar.
class AtaScreen extends StatefulWidget {
  final ApiService api;
  final String credencial;
  final Map<String, dynamic> reuniao;
  final EscolherAudioAta escolherAudio;

  /// US-18: sem ligação, o áudio é copiado para [pastaFila] e fica na [fila].
  final FilaLocal? fila;
  final Future<String> Function() pastaFila;

  const AtaScreen({
    super.key,
    required this.api,
    required this.credencial,
    required this.reuniao,
    this.escolherAudio = escolherAudioAta,
    this.fila,
    this.pastaFila = pastaFilaAudio,
  });

  @override
  State<AtaScreen> createState() => _AtaScreenState();
}

class _AtaScreenState extends State<AtaScreen> with WidgetsBindingObserver {
  Map<String, dynamic>? _ata;
  AudioAta? _audio;
  String? _erro;
  bool _aCarregar = true;
  bool _aEnviar = false;
  Timer? _polling;

  /// Em segundo plano não se consulta a ata; um pedido que termine nessa altura
  /// não agenda outro (ver [_agendarConsulta]).
  bool _pausada = false;

  // US-24: edição do rascunho.
  final _texto = TextEditingController();
  bool _editando = false;

  /// O rascunho tal como está guardado no servidor (sem `trim`): diz se há
  /// alterações e é o que se envia à API como texto revisto. Se outro
  /// administrador o tiver mudado entretanto, a API recusa (`ata_alterada`).
  String _guardado = '';
  bool _aGravar = false;
  String? _erroEdicao;

  /// US-31: a IA terminou com o editor aberto. Ao contrário de [_erroEdicao], não
  /// desaparece ao escrever: guardar pode substituir um rascunho que não foi lido.
  String? _avisoRascunhoIa;

  int get _reuniaoId => widget.reuniao['id'] as int;
  bool get _temAlteracoes => _texto.text.trim() != _guardado.trim();
  bool get _excedeLimite => tamanhoTextoAta(_texto.text) > kMaxTextoAta;

  /// US-31: a transcrição continua a ser tentada, mas já falhou pelo menos uma vez.
  static bool _iaEmBaixo(Map<String, dynamic>? ata) =>
      ata?['estado'] == 'a_transcrever' && ata?['erro_transcricao'] != null;

  /// A ata é (ou vai ser) manual: já é manual, ainda não existe, ou a transcrição
  /// falhou (de vez, ou pelo menos uma tentativa: US-31). Fora do primeiro caso,
  /// guardar cria ou converte a ata em manual (US-25).
  bool get _manual =>
      _ata == null ||
      _ata!['origem'] == 'manual' ||
      _iaEmBaixo(_ata) ||
      _ata!['estado'] == 'falhou_transcricao';

  /// A ata só existe depois da assembleia (a API responde `409 reuniao_futura`).
  bool get _reuniaoFutura =>
      DateTime.parse(widget.reuniao['data_hora'] as String).isAfter(DateTime.now());

  String _motivoFalha(String? codigo) => switch (codigo) {
        'duracao_audio_invalida' =>
          'O áudio excede o limite de 3 horas. Escolha uma gravação mais curta.',
        'audio_invalido' =>
          'O áudio não pôde ser lido. Escolha outro ficheiro.',
        'audio_em_falta' =>
          'O áudio original não está disponível. Selecione novamente a gravação para a substituir.',
        'chave_ia_ausente' ||
        'chave_ia_invalida' =>
          'A transcrição por IA não está configurada. Contacte o administrador do sistema.',
        'pedido_ia_recusado' =>
          'O serviço de IA recusou o pedido. Contacte o administrador do sistema.',
        'credito_ia_esgotado' =>
          'A transcrição por IA está sem créditos. Tente novamente depois de repor o saldo.',
        'ferramenta_audio_indisponivel' =>
          'O processamento de áudio está indisponível. Contacte o administrador do sistema.',
        'rascunho_demasiado_longo' =>
          'O rascunho gerado pela IA excede o limite de $kMaxTextoAta caracteres.',
        _ => 'A transcrição falhou após várias tentativas.',
      };

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _consultar();
  }

  @override
  void dispose() {
    _polling?.cancel();
    _texto.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _pausada = false;
      _consultar();
    } else {
      _pausada = true;
      _polling?.cancel();
    }
  }

  void _agendarConsulta() {
    _polling?.cancel();
    if (_ata?['estado'] == 'a_transcrever' && mounted && !_pausada) {
      _polling = Timer(const Duration(seconds: 15), _consultar);
    }
  }

  Future<void> _consultar() async {
    if (!mounted) return;
    try {
      final ata = await widget.api.getAta(_reuniaoId, widget.credencial);
      if (!mounted) return;
      // Aprovada entretanto (ex.: por outro administrador, enquanto a app estava em
      // segundo plano), ou com a transcrição a correr (outro administrador enviou o
      // áudio enquanto este escrevia a ata manual): sai do editor e avisa, para o
      // texto não se perder em silêncio. Uma ata manual por criar (sem ata ou com a
      // transcrição falhada) continua no editor (US-25).
      final saiuDoEditor = _editando &&
          (ata['estado'] == 'aprovada' ||
              (ata['estado'] == 'a_transcrever' && !_iaEmBaixo(ata)));
      final textoDoEditor = _texto.text;
      final iaTerminou = _editando &&
          _iaEmBaixo(_ata) &&
          ata['estado'] == 'pendente_revisao' &&
          ata['origem'] == 'ia';
      setState(() {
        _ata = ata;
        _erro = null;
        _aCarregar = false;
        if (saiuDoEditor) {
          _editando = false;
          _aGravar = false;
          _erroEdicao = null;
          _avisoRascunhoIa = null;
        }
        if (iaTerminou) _receberRascunhoDaIa();
      });
      if (saiuDoEditor && ata['estado'] == 'aprovada') {
        _avisarAprovadaEntretanto(textoDoEditor);
      } else if (saiuDoEditor) {
        _avisar('Entretanto foi enviado o áudio da reunião. '
            'O texto da ata manual não foi guardado.');
      }
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        if (e.statusCode == 404) {
          _ata = null;
          _erro = null;
        } else {
          _erro = _mensagemErro(e);
        }
        _aCarregar = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _erro = 'Sem ligação. Verifique a rede e tente novamente.';
        _aCarregar = false;
      });
    }
    _agendarConsulta();
  }

  /// US-31: a IA voltou e acabou o rascunho com a ata manual ainda no editor. O texto
  /// do administrador nunca é trocado; só um editor vazio recebe o da IA.
  void _receberRascunhoDaIa() {
    _guardado = (_ata?['rascunho'] as String?) ?? '';
    if (_texto.text.trim().isEmpty) {
      _texto.text = _guardado;
      _avisoRascunhoIa = 'O serviço de IA voltou a responder. O editor mostra agora o '
          'rascunho da IA: reveja-o antes de aprovar.';
    } else {
      _avisoRascunhoIa = 'O serviço de IA voltou a responder e há um rascunho da IA. '
          'O seu texto continua no editor e, se o guardar, substitui o da IA. '
          'Para ver o da IA, volte e descarte as alterações.';
    }
  }

  Future<void> _selecionar() async {
    try {
      final audio = await widget.escolherAudio();
      if (!mounted || audio == null) return;
      setState(() {
        _audio = audio;
        _erro = null;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() =>
          _erro = 'Não foi possível ler o ficheiro. Escolha outro áudio.');
    }
  }

  Future<void> _enviar() async {
    final audio = _audio;
    if (audio == null || _aEnviar) return;
    setState(() {
      _aEnviar = true;
      _erro = null;
    });
    try {
      final ata = await widget.api.carregarAudioAta(
        reuniaoId: _reuniaoId,
        credencial: widget.credencial,
        audio: audio,
      );
      if (!mounted) return;
      setState(() {
        _ata = ata;
        _audio = null;
        _aEnviar = false;
      });
      _agendarConsulta();
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _erro = _mensagemErro(e);
        _aEnviar = false;
      });
    } on ArgumentError catch (e) {
      if (!mounted) return;
      setState(() {
        _erro = e.message.toString();
        _aEnviar = false;
      });
    } on http.ClientException {
      await _guardarNaFila(audio);
    } on SocketException {
      await _guardarNaFila(audio);
    } on HandshakeException {
      await _guardarNaFila(audio);
    } on TimeoutException {
      await _guardarNaFila(audio);
    } catch (_) {
      _erroDeEnvio();
    }
  }

  void _erroDeEnvio() {
    if (!mounted) return;
    setState(() {
      _erro =
          'Não foi possível enviar o áudio. Verifique a rede e tente novamente.';
      _aEnviar = false;
    });
  }

  /// US-18: sem ligação, copia o áudio para a pasta da app (o ficheiro escolhido
  /// pode desaparecer) e guarda-o na fila. O reenvio é seguro: a API compara o
  /// SHA-256 e devolve a mesma ata.
  Future<void> _guardarNaFila(AudioAta audio) async {
    final fila = widget.fila ?? SqliteFilaLocal();
    File? copia;
    try {
      final pasta = await Directory(await widget.pastaFila()).create(recursive: true);
      copia = File(p.join(pasta.path, '${DateTime.now().microsecondsSinceEpoch}_${p.basename(audio.nome)}'));
      final destino = copia.openWrite();
      await destino.addStream(audio.abrirStream());
      await destino.close();
      await fila.guardar(
        TipoFila.audio,
        autor: SessaoEnvio(credencial: widget.credencial, administrador: true).autor,
        dados: {
          'reuniao_id': _reuniaoId,
          'ficheiro': copia.path,
          'nome': audio.nome,
          'tamanho': audio.tamanho,
        },
      );
    } catch (_) {
      // Sem espaço ou sem armazenamento local: o áudio fica escolhido no ecrã.
      if (copia != null && copia.existsSync()) copia.deleteSync();
      _erroDeEnvio();
      return;
    }
    if (!mounted) return;
    setState(() {
      _audio = null;
      _aEnviar = false;
      _erro = null;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text(kSemLigacaoAudioGuardado)),
    );
  }

  Future<void> _repetir() async {
    if (_aEnviar) return;
    setState(() {
      _aEnviar = true;
      _erro = null;
    });
    try {
      final ata =
          await widget.api.repetirTranscricaoAta(_reuniaoId, widget.credencial);
      if (!mounted) return;
      setState(() {
        _ata = ata;
        _aEnviar = false;
      });
      _agendarConsulta();
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _erro = _mensagemErro(e);
        _aEnviar = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _erro =
            'Não foi possível repetir a transcrição. Verifique a rede e tente novamente.';
        _aEnviar = false;
      });
    }
  }

  // --- US-24 e US-25: escrever, rever, editar e aprovar ----------------------

  /// Edita o rascunho guardado; sem ata, ou com a transcrição falhada, começa uma
  /// ata manual com o editor vazio (US-25).
  void _editar() {
    _guardado = (_ata?['rascunho'] as String?) ?? '';
    _texto.text = _guardado;
    setState(() {
      _editando = true;
      _erroEdicao = null;
      _avisoRascunhoIa = null;
    });
  }

  /// "Voltar" no editor: regressa à revisão; com alterações por guardar, pergunta antes.
  Future<void> _sairDoEditor() async {
    if (_aGravar) return;
    if (_temAlteracoes) {
      final descartar = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Descartar alterações?'),
          content: const Text(
              'As alterações ao rascunho ainda não foram guardadas.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Continuar a editar'),
            ),
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Descartar'),
            ),
          ],
        ),
      );
      if (descartar != true || !mounted) return;
    }
    setState(() {
      _editando = false;
      _erroEdicao = null;
    });
  }

  /// Validação local, antes de chamar a API. A API valida o mesmo (422).
  bool _textoValido() {
    if (_texto.text.trim().isEmpty) {
      setState(() => _erroEdicao = 'Escreva o texto da ata antes de guardar.');
      return false;
    }
    // Os botões já ficam desativados; isto só protege outra forma de os chamar.
    if (_excedeLimite) return false;
    return true;
  }

  void _aposGuardar(Map<String, dynamic> ata) {
    _ata = ata;
    _guardado = (ata['rascunho'] as String?) ?? '';
    _avisoRascunhoIa = null;
  }

  Future<void> _guardar() async {
    if (_aGravar || !_textoValido()) return;
    setState(() {
      _aGravar = true;
      _erroEdicao = null;
    });
    try {
      final ata = await widget.api.guardarRascunhoAta(
          _reuniaoId, widget.credencial, _texto.text,
          anterior: _guardado);
      if (!mounted) return;
      _aposGuardar(ata);
      setState(() => _aGravar = false);
      _avisar('Rascunho guardado. Ainda não foi publicado.');
    } catch (e) {
      await _tratarErroEdicao(e);
    }
  }

  Future<void> _aprovar() async {
    if (_aGravar || !_textoValido()) return;
    final revisto = _guardado;
    final confirmado = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Publicar ata?'),
        content: const Text(
          'A ata ficará visível aos residentes. Confirme que reviu as decisões e os dados.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Voltar a rever'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Aprovar e publicar'),
          ),
        ],
      ),
    );
    if (confirmado != true || !mounted) return;
    if (_guardado != revisto) {
      // US-31: a IA terminou com o diálogo aberto. O aviso ficou por trás dele, e
      // publicar agora substituía um rascunho que o administrador não viu.
      _avisar('A ata não foi publicada: há um rascunho da IA. '
          'Leia o aviso no editor antes de aprovar.');
      return;
    }
    setState(() {
      _aGravar = true;
      _erroEdicao = null;
    });
    try {
      // A API publica o rascunho guardado: as alterações por guardar vão primeiro.
      if (_temAlteracoes) {
        _aposGuardar(await widget.api.guardarRascunhoAta(
            _reuniaoId, widget.credencial, _texto.text,
            anterior: _guardado));
      }
      // Envia o texto revisto: se outro administrador o tiver mudado, não se publica.
      final ata = await widget.api
          .aprovarAta(_reuniaoId, widget.credencial, revisto: _guardado);
      if (!mounted) return;
      setState(() {
        _ata = ata;
        _aGravar = false;
        _editando = false;
      });
      _avisar('Ata aprovada e publicada aos residentes.');
    } catch (e) {
      await _tratarErroEdicao(e);
    }
  }

  /// Erros ao guardar ou aprovar. O texto fica sempre no editor, exceto se a ata
  /// já tiver sido aprovada (por outro administrador): aí mostra-se a publicada.
  Future<void> _tratarErroEdicao(Object e) async {
    if (!mounted) return;
    if (e is ApiException &&
        e.statusCode == 409 &&
        e.codigo == 'ata_ja_aprovada') {
      final texto = _texto.text;
      setState(() {
        _aGravar = false;
        _editando = false;
      });
      await _consultar();
      _avisarAprovadaEntretanto(texto);
      return;
    }
    if (e is ApiException && e.statusCode == 409 && e.codigo == 'ata_alterada') {
      await _rascunhoAlterado();
      return;
    }
    final mensagem = switch (e) {
      ApiException(statusCode: 409, codigo: 'ata_em_processamento') =>
        'A transcrição ainda está em curso. Tente mais tarde.',
      ApiException(statusCode: 409, codigo: 'reuniao_futura') =>
        'A reunião ainda não aconteceu. Escreva a ata depois da assembleia.',
      ApiException(statusCode: 409) => 'Esta ata já não pode ser editada.',
      ApiException(statusCode: 422) =>
        'O texto da ata tem de ter entre 1 e $kMaxTextoAta caracteres.',
      ApiException(statusCode: 401) =>
        'A sessão expirou. Entre novamente na app.',
      ApiException(statusCode: 403) =>
        'Só o administrador pode rever e aprovar a ata.',
      ApiException(statusCode: 404) =>
        _ata == null ? 'Esta reunião já não existe.' : 'Esta ata já não existe.',
      http.ClientException() ||
      SocketException() ||
      TimeoutException() =>
        'Não foi possível guardar. O texto continua no editor. '
            'Verifique a ligação e tente novamente.',
      _ => 'O serviço está indisponível. O texto continua no editor. '
          'Tente novamente daqui a pouco.',
    };
    setState(() {
      _aGravar = false;
      _erroEdicao = mensagem;
    });
  }

  /// `409 ata_alterada`: o rascunho guardado já não é o que este administrador leu
  /// (outro administrador guardou entretanto). Nada foi gravado nem publicado.
  Future<void> _rascunhoAlterado() async {
    final meuTexto = _texto.text;
    final tinhaAlteracoes = _temAlteracoes;
    final iaEstavaEmBaixo = _iaEmBaixo(_ata);
    await _consultar();
    if (!mounted) return;
    final ata = _ata;
    if (iaEstavaEmBaixo &&
        _erro == null &&
        ata?['estado'] == 'pendente_revisao' &&
        ata?['origem'] == 'ia') {
      // US-31: não foi outro administrador, foi a IA; `_consultar` já avisou.
      setState(() => _aGravar = false);
      return;
    }
    // Uma ata falhada continua editável: guardar passa-a a manual (US-25).
    if (_erro != null ||
        ata == null ||
        !{'pendente_revisao', 'falhou_transcricao'}.contains(ata['estado'])) {
      // Sem ligação, ou a ata mudou de estado (ex.: aprovada): o ecrã mostra o estado atual.
      setState(() {
        _aGravar = false;
        _erroEdicao = _erro ??
            'O rascunho foi alterado por outro administrador. Atualize o estado.';
        if (ata == null) _editando = false;
      });
      return;
    }
    final atual = (ata['rascunho'] as String?) ?? '';
    setState(() {
      _aGravar = false;
      // O rascunho já não é o da IA: vale o aviso sobre o outro administrador.
      _avisoRascunhoIa = null;
      _guardado = atual;
      if (atual.trim() == meuTexto.trim()) {
        // O texto guardado já é o deste editor (ex.: um pedido anterior que chegou
        // ao servidor sem a resposta chegar à app).
        _erroEdicao = null;
      } else if (tinhaAlteracoes) {
        _erroEdicao = 'Outro administrador guardou entretanto outro texto. '
            'O seu continua no editor e, se o guardar, substitui o dele. '
            'Para ver o texto dele, volte e descarte as alterações.';
      } else {
        _texto.text = atual;
        _erroEdicao = 'Outro administrador alterou o rascunho. '
            'O editor mostra agora o texto atual: reveja-o antes de aprovar.';
      }
    });
    if (_erroEdicao == null) {
      _avisar('O rascunho já estava guardado com este texto.');
    }
  }

  /// A ata ficou aprovada enquanto este administrador tinha [texto] no editor.
  /// Uma aprovação dele pode ter chegado ao servidor sem a resposta chegar à app
  /// (ex.: timeout): se o texto publicado for o do editor, a aprovação foi a dele.
  void _avisarAprovadaEntretanto(String texto) {
    final publicada = (_ata?['texto_aprovado'] as String?)?.trim();
    _avisar(publicada == texto.trim()
        ? 'Ata aprovada e publicada aos residentes.'
        : 'Esta ata já tinha sido aprovada. As alterações não foram publicadas.');
  }

  void _avisar(String mensagem) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(mensagem)));
  }

  String _mensagemErro(ApiException erro) => switch (erro.statusCode) {
        401 => 'A sessão expirou. Entre novamente na app.',
        403 => 'Só um administrador pode consultar esta ata.',
        404 => 'A reunião não foi encontrada.',
        409 => erro.codigo == 'ata_ja_aprovada'
            ? 'A ata já foi aprovada.'
            : erro.codigo == 'audio_em_falta'
                ? 'O áudio original não está disponível. Selecione novamente a gravação.'
                : erro.codigo == 'ata_nao_falhou'
                    ? 'A ata já não está em falha. Atualize o estado.'
                    : erro.codigo == 'reuniao_futura'
                        ? 'A reunião ainda não aconteceu. Envie a gravação depois da assembleia.'
                        : 'Esta reunião já tem outro áudio. Consulte a ata existente.',
        413 => 'O áudio excede o limite de 200 MB.',
        415 => 'Formato não aceite. Use MP3, M4A ou WAV.',
        422 => 'O áudio é inválido. Escolha outro ficheiro.',
        503 => 'Serviço temporariamente indisponível. Tente novamente.',
        _ => 'Não foi possível concluir o pedido. Tente novamente.',
      };

  @override
  Widget build(BuildContext context) {
    final estado = _ata?['estado'] as String?;
    final motivo = _ata?['erro_transcricao'] as String?;
    final podeSubstituir = estado == 'falhou_transcricao' &&
        {'duracao_audio_invalida', 'audio_invalido', 'audio_em_falta'}
            .contains(motivo);
    final podeEnviar = estado == null || podeSubstituir;
    final titulo = _editando
        ? (_manual ? 'Ata manual' : 'Editar ata')
        : switch (estado) {
            'pendente_revisao' when _manual => 'Rever ata manual',
            'pendente_revisao' => 'Rever ata',
            'aprovada' => 'Ata aprovada',
            _ => 'Ata da reunião',
          };
    return PopScope(
      canPop: !_editando,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _sairDoEditor();
      },
      child: Scaffold(
        appBar: AppBar(title: Text(titulo)),
        bottomNavigationBar: _botoes(estado),
        body: _editando
            ? _editor()
            : RefreshIndicator(
                onRefresh: _consultar,
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    Text('Assembleia de condóminos',
                        style: Theme.of(context).textTheme.titleLarge),
                    const SizedBox(height: 4),
                    Text(
                        '${formatarReuniao(widget.reuniao['data_hora'] as String)} · ${widget.reuniao['local']}'),
                    const SizedBox(height: 20),
                    if (_aCarregar)
                      const Center(child: CircularProgressIndicator()),
                    if (_erro != null) ...[
                      Semantics(
                          liveRegion: true,
                          child: Text(_erro!,
                              style: TextStyle(
                                  color: Theme.of(context).colorScheme.error))),
                      TextButton(
                          onPressed: _consultar,
                          child: const Text('Atualizar estado')),
                    ],
                    if (_iaEmBaixo(_ata)) ...[
                      _Estado(texto: _avisoIa()),
                      const SizedBox(height: 12),
                      const Text('Pode escrever a ata manualmente. Ao guardá-la, a '
                          'transcrição em curso é cancelada.'),
                    ] else if (estado == 'a_transcrever') ...[
                      Semantics(
                          liveRegion: true,
                          child: const Text(
                              'A transcrever. Pode sair deste ecrã; o processamento continua em segundo plano.')),
                      const SizedBox(height: 8),
                      const LinearProgressIndicator(),
                    ],
                    if (estado == 'falhou_transcricao')
                      Semantics(
                          liveRegion: true,
                          child: Text(motivo == 'audio_em_falta'
                              ? _motivoFalha(motivo)
                              : '${_motivoFalha(motivo)} O áudio continua guardado. ${podeSubstituir ? 'Selecione um ficheiro para o substituir.' : 'Pode tentar novamente sem selecionar o ficheiro.'}')),
                    if (estado == 'falhou_transcricao' && !podeSubstituir) ...[
                      const SizedBox(height: 16),
                      const Text(
                          'Uma nova tentativa enviará o áudio e a transcrição à OpenAI.'),
                      const SizedBox(height: 12),
                      FilledButton.icon(
                        onPressed: _aEnviar ? null : _repetir,
                        icon: const Icon(Icons.refresh),
                        label: const Text('Tentar transcrição novamente'),
                      ),
                      if (_aEnviar)
                        const Center(child: CircularProgressIndicator()),
                    ],
                    if (estado == 'falhou_transcricao') ...[
                      const SizedBox(height: 16),
                      const Text(
                          'Sem esperar pela IA, pode escrever a ata manualmente.'),
                    ],
                    if (estado == 'pendente_revisao' && _manual) ...[
                      const _Estado(
                        texto: 'Ata manual. Ainda não publicada.',
                        detalhe: 'Só os administradores a veem até ser aprovada.',
                      ),
                      const SizedBox(height: 12),
                      _Texto(
                          titulo: 'Texto da ata',
                          texto: (_ata?['rascunho'] as String?) ?? ''),
                    ] else if (estado == 'pendente_revisao') ...[
                      Semantics(
                          liveRegion: true,
                          child: const Text(
                              'Rascunho gerado por IA. Pendente de revisão humana. Ainda não está publicado.')),
                      const SizedBox(height: 16),
                      // Cartões de texto simples, como no wireframe da US-24: um
                      // SelectableText tem uma ação de toque longo com alvo
                      // abaixo dos 48 px que o TalkBack exige.
                      _Texto(
                          titulo: 'Rascunho',
                          texto: (_ata?['rascunho'] as String?) ?? ''),
                      const SizedBox(height: 12),
                      _Texto(
                          titulo: 'Transcrição',
                          texto: (_ata?['transcricao'] as String?) ?? ''),
                    ],
                    if (estado == 'aprovada') ..._aprovada(),
                    if (podeEnviar && !_aCarregar) ...[
                      const SizedBox(height: 20),
                      const Text(
                          'Antes de enviar: o áudio e a transcrição serão enviados à OpenAI para gerar um rascunho. Avise os presentes antes de gravar. Apenas administradores podem aceder ao áudio e ao rascunho. A ata só é publicada após revisão e aprovação.'),
                      const SizedBox(height: 16),
                      OutlinedButton.icon(
                        onPressed: _aEnviar ? null : _selecionar,
                        icon: const Icon(Icons.audio_file_outlined),
                        label: const Text('Escolher áudio MP3, M4A ou WAV'),
                      ),
                      if (_audio != null)
                        Text(
                            '${_audio!.nome} · ${(_audio!.tamanho / 1000000).toStringAsFixed(1)} MB'),
                      const SizedBox(height: 8),
                      FilledButton.icon(
                        onPressed: _audio == null || _aEnviar ? null : _enviar,
                        icon: const Icon(Icons.upload_file),
                        label: Text(podeSubstituir
                            ? 'Substituir áudio'
                            : 'Enviar áudio'),
                      ),
                      if (_aEnviar)
                        const Center(child: CircularProgressIndicator()),
                    ],
                    if (_podeEscreverManual(estado) && estado == null) ...[
                      const SizedBox(height: 20),
                      const Text(
                          'Sem usar a IA, pode escrever a ata manualmente.'),
                    ],
                  ],
                ),
              ),
      ),
    );
  }

  /// US-31: o que falhou e quando é a próxima tentativa.
  String _avisoIa() {
    final feitas = (_ata?['tentativas'] as int?) ?? 1;
    final proxima = _ata?['proxima_tentativa_em'] as String?;
    // Os outros códigos são respostas que chegaram mas não servem.
    final falha = {'falha_transcricao', 'falha_rascunho'}
            .contains(_ata?['erro_transcricao'])
        ? 'O serviço de IA não respondeu.'
        : 'A transcrição por IA falhou.';
    // Sem hora, a tentativa já está a correr e já conta em `tentativas`.
    if (proxima == null) {
      return '$falha Nova tentativa em curso (tentativa $feitas de $kMaxTentativasIa).';
    }
    final hora = DateTime.parse(proxima).toLocal();
    final quando = hora.isAfter(DateTime.now())
        ? 'às ${hora.hour.toString().padLeft(2, '0')}:'
            '${hora.minute.toString().padLeft(2, '0')}'
        : 'em breve';
    // Um crash na última tentativa também conta, e o Worker repete-a.
    return '$falha Nova tentativa $quando '
        '(tentativa ${min(feitas + 1, kMaxTentativasIa)} de $kMaxTentativasIa).';
  }

  /// US-24: depois da aprovação fica só o texto aprovado.
  List<Widget> _aprovada() {
    final aprovadaEm = _ata?['aprovada_em'] as String?;
    final aprovadaPor = _ata?['aprovada_por_nome'] as String?;
    // O Worker apaga o áudio na volta seguinte à aprovação (US-10).
    final audioPorApagar = _ata?['audio_guardado'] == true;
    final manual = _ata?['origem'] == 'manual';
    return [
      _Estado(
        texto: manual
            ? 'Ata manual aprovada e publicada aos residentes.'
            : 'Ata aprovada e publicada aos residentes.',
        detalhe: [
          if (aprovadaEm != null)
            // US-19: com vários administradores, diz qual aprovou.
            aprovadaPor != null
                ? 'Aprovada por $aprovadaPor em ${formatarReuniao(aprovadaEm)}.'
                : 'Aprovada pelo administrador em ${formatarReuniao(aprovadaEm)}.',
          // Uma ata manual não tem transcrição; só tem áudio se a transcrição
          // tiver falhado antes (US-25).
          if (manual && audioPorApagar)
            'O áudio da gravação é eliminado em breve.'
          else if (!manual)
            audioPorApagar
                ? 'A transcrição e o rascunho foram eliminados; o áudio é eliminado em breve.'
                : 'O áudio, a transcrição e o rascunho foram eliminados.',
        ].join(' '),
        aprovada: true,
      ),
      const SizedBox(height: 12),
      _Texto(
          titulo: 'Texto aprovado',
          texto: (_ata?['texto_aprovado'] as String?) ?? ''),
    ];
  }

  Widget _editor() {
    final transcricao = _ata?['transcricao'] as String?;
    final scheme = Theme.of(context).colorScheme;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (_erroEdicao != null) ...[
          Card(
            margin: EdgeInsets.zero,
            color: scheme.errorContainer,
            child: Padding(
              padding: const EdgeInsets.all(14),
              // Dentro do Card: o Card cria o seu próprio nó de acessibilidade, e o
              // TalkBack só anuncia a live region se for o nó que tem o texto.
              child: Semantics(
                liveRegion: true,
                child: Text(_erroEdicao!,
                    style: TextStyle(color: scheme.onErrorContainer)),
              ),
            ),
          ),
          const SizedBox(height: 12),
        ],
        if (_avisoRascunhoIa != null) ...[
          _Estado(texto: _avisoRascunhoIa!),
          const SizedBox(height: 12),
        ],
        if (_manual) ...[
          const _Estado(
              texto: 'Sem rascunho de IA. A ata será identificada como manual.'),
          const SizedBox(height: 12),
        ],
        // Na ata manual não se mostra conteúdo da IA (wireframe da US-25).
        if (transcricao != null && !_manual) ...[
          _Transcricao(texto: transcricao),
          const SizedBox(height: 12),
        ],
        // Sem `maxLength`: o Flutter cortaria sem aviso um rascunho acima do limite
        // na primeira tecla, e conta grafemas em vez dos code points da API.
        TextField(
          // Sem chave, o campo é recriado quando a transcrição aparece por cima (US-31):
          // o teclado fechava-se a meio da escrita.
          key: const ValueKey('texto-da-ata'),
          controller: _texto,
          enabled: !_aGravar,
          minLines: 8,
          maxLines: null,
          keyboardType: TextInputType.multiline,
          decoration: InputDecoration(
            labelText: 'Texto da ata',
            hintText:
                _manual ? 'Escreva as decisões confirmadas na assembleia.' : null,
            alignLabelWithHint: true,
            border: const OutlineInputBorder(),
            filled: true,
            fillColor: Colors.white,
            counterText: '${tamanhoTextoAta(_texto.text)}/$kMaxTextoAta',
            errorText: _excedeLimite
                ? 'O texto excede o limite de $kMaxTextoAta caracteres. '
                    'Encurte-o para o poder guardar ou aprovar.'
                : null,
            errorMaxLines: 3,
          ),
          // Reconstrói sempre: o contador e o erro do limite mudam a cada tecla.
          onChanged: (_) => setState(() => _erroEdicao = null),
        ),
        const SizedBox(height: 4),
        Text(
          'A alteração fica como rascunho até aprovar.',
          style: TextStyle(color: scheme.onSurfaceVariant),
        ),
      ],
    );
  }

  /// US-25: sem ata (numa reunião que já aconteceu) ou com a transcrição falhada.
  /// US-31: também entre tentativas da IA, depois da primeira falha.
  bool _podeEscreverManual(String? estado) =>
      !_aCarregar &&
      ((estado == null && _erro == null && !_reuniaoFutura) ||
          estado == 'falhou_transcricao' ||
          _iaEmBaixo(_ata));

  Widget? _botoes(String? estado) {
    final Widget conteudo;
    if (_editando) {
      conteudo = Row(children: [
        Expanded(
          child: OutlinedButton(
            onPressed: _aGravar || _excedeLimite ? null : _guardar,
            style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 14)),
            child: const Text('Guardar rascunho'),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: FilledButton(
            onPressed: _aGravar || _excedeLimite ? null : _aprovar,
            style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 14)),
            child: _aGravar
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, semanticsLabel: 'A enviar'),
                  )
                : const Text('Aprovar ata'),
          ),
        ),
      ]);
    } else if (estado == 'pendente_revisao' && !_aCarregar) {
      conteudo = FilledButton.icon(
        onPressed: _editar,
        icon: const Icon(Icons.edit_outlined),
        label: Text(_manual ? 'Editar ata' : 'Editar rascunho'),
        style: FilledButton.styleFrom(
            padding: const EdgeInsets.symmetric(vertical: 14)),
      );
    } else if (_podeEscreverManual(estado)) {
      // US-25: a alternativa à IA. Contornado, para não competir com o envio do
      // áudio nem com "Tentar transcrição novamente" (US-10).
      conteudo = OutlinedButton.icon(
        onPressed: _aEnviar ? null : _editar,
        icon: const Icon(Icons.edit_note_outlined),
        label: const Text('Escrever ata manual'),
        style: OutlinedButton.styleFrom(
            padding: const EdgeInsets.symmetric(vertical: 14)),
      );
    } else {
      return null;
    }
    return SafeArea(
      child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12), child: conteudo),
    );
  }
}

/// Faixa de estado da ata aprovada (verde, como no wireframe). `liveRegion` faz o
/// TalkBack anunciar a mudança de "Pendente de revisão" para "Ata aprovada".
class _Estado extends StatelessWidget {
  final String texto;
  final String? detalhe;
  final bool aprovada;

  const _Estado({required this.texto, this.detalhe, this.aprovada = false});

  @override
  Widget build(BuildContext context) {
    final fundo = aprovada ? const Color(0xFFDDF3E4) : const Color(0xFFFFF2D6);
    const cor = Color(0xFF1B1B1B);
    return Semantics(
      liveRegion: true,
      container: true,
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
            color: fundo, borderRadius: BorderRadius.circular(10)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(texto,
              style: const TextStyle(color: cor, fontWeight: FontWeight.w600)),
          if (detalhe != null) ...[
            const SizedBox(height: 4),
            Text(detalhe!, style: const TextStyle(color: cor)),
          ],
        ]),
      ),
    );
  }
}

/// No editor, a transcrição fica fechada (pode ser longa) e abre-se para conferir.
class _Transcricao extends StatelessWidget {
  final String texto;

  const _Transcricao({required this.texto});

  @override
  Widget build(BuildContext context) => Card(
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        child: ExpansionTile(
          title: const Text('Transcrição',
              style: TextStyle(fontWeight: FontWeight.w600)),
          childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          expandedCrossAxisAlignment: CrossAxisAlignment.start,
          children: [Text(texto)],
        ),
      );
}

class _Texto extends StatelessWidget {
  final String titulo;
  final String texto;

  const _Texto({required this.titulo, required this.texto});

  @override
  Widget build(BuildContext context) => Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(titulo, style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            Text(texto),
          ]),
        ),
      );
}
