// US-21: o residente corrige o nome nas Definições, com as regras da US-15.
import 'dart:convert';

import 'package:domuscast/local/queue_db.dart';
import 'package:domuscast/local/reportes_cache.dart';
import 'package:domuscast/screens/definicoes_screen.dart';
import 'package:domuscast/screens/home_screen.dart';
import 'package:domuscast/screens/o_meu_nome_screen.dart';
import 'package:domuscast/screens/reportes_list_screen.dart';
import 'package:domuscast/services/api_service.dart';
import 'package:domuscast/services/preferencias.dart';
import 'package:domuscast/services/sessao_residente.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

http.Response _json(Object body, [int status = 200]) => http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

/// API falsa do residente. [nomes] guarda o corpo de cada `PATCH /identidades/me`;
/// [respostaPatch] decide a resposta (por omissão, aceita o nome).
class _Api {
  final nomes = <String>[];
  String nomeNoServidor;
  http.Response? Function(String nome)? respostaPatch;

  _Api({this.nomeNoServidor = 'Rui'});

  Map<String, Object> _identidade(String nome) =>
      {'id': 7, 'nome': nome, 'fracao': 'A', 'papel': 'residente'};

  ApiService get api => ApiService(
        baseUrl: 'http://api.test',
        client: MockClient((request) async {
          if (request.url.path == '/identidades/me') {
            if (request.method == 'GET') return _json(_identidade(nomeNoServidor));
            final nome = (jsonDecode(request.body) as Map)['nome'] as String;
            nomes.add(nome);
            final resposta = respostaPatch?.call(nome);
            if (resposta != null) return resposta;
            nomeNoServidor = nome;
            return _json(_identidade(nome));
          }
          return _json([]);
        }),
      );
}

const _repetido =
    'Já existe um residente com este nome na sua fração. Acrescente, por exemplo, um apelido.';

Future<void> _abrirReportes(
  WidgetTester tester,
  ApiService api, {
  String nome = 'Rui',
  ValueChanged<String>? onNomeAlterado,
  VoidCallback? onAcessoRemovido,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: ReportesListScreen(
        api: api,
        credencial: 'residente',
        nomeResidente: nome,
        fila: MemoriaFilaLocal(),
        cache: MemoriaCacheReportes(),
        preferencias: MemoriaPreferencias(indicador: false),
        onNomeAlterado: onNomeAlterado,
        onAcessoRemovido: onAcessoRemovido,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// Da lista dos Reportes ao ecrã "O meu nome".
Future<void> _abrirONomeNasDefinicoes(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Definições'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('O meu nome'));
  await tester.pumpAndSettle();
}

Future<void> _guardar(WidgetTester tester, String nome) async {
  await tester.enterText(find.byType(TextField), nome);
  await tester.tap(find.text('Guardar'));
  await tester.pumpAndSettle();
}

String _campo(WidgetTester tester) => tester.widget<TextField>(find.byType(TextField)).controller!.text;

void main() {
  testWidgets('1. as Definições mostram "O meu nome" com o nome atual, já no campo',
      (tester) async {
    await _abrirReportes(tester, _Api().api);
    await tester.tap(find.byTooltip('Definições'));
    await tester.pumpAndSettle();
    expect(find.text('O meu nome'), findsOneWidget);
    expect(find.text('Rui'), findsOneWidget);

    await tester.tap(find.text('O meu nome'));
    await tester.pumpAndSettle();
    expect(find.byType(OMeuNomeScreen), findsOneWidget);
    expect(_campo(tester), 'Rui');
    expect(
      find.text('Visível ao administrador e, nos reportes em que escolheu mostrar o nome, a todos.'),
      findsOneWidget,
    );
  });

  testWidgets('2. guardar envia o nome sem espaços e volta com "Nome atualizado."', (tester) async {
    final servidor = _Api();
    final alterados = <String>[];
    await _abrirReportes(tester, servidor.api, onNomeAlterado: alterados.add);
    await _abrirONomeNasDefinicoes(tester);

    await _guardar(tester, '  Rui Matos ');

    expect(servidor.nomes, ['Rui Matos']);
    expect(find.byType(DefinicoesScreen), findsOneWidget);
    expect(find.text('Nome atualizado.'), findsOneWidget);
    expect(find.text('Rui Matos'), findsOneWidget);
    expect(alterados, ['Rui Matos']);

    // Ao voltar às Definições, o nome novo continua lá.
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Definições'));
    await tester.pumpAndSettle();
    expect(find.text('Rui Matos'), findsOneWidget);
    expect(find.text('Nome atualizado.'), findsNothing);
  });

  testWidgets('3. nome vazio: erro no campo e nenhum pedido', (tester) async {
    final servidor = _Api();
    await _abrirReportes(tester, servidor.api);
    await _abrirONomeNasDefinicoes(tester);

    await _guardar(tester, '   ');

    expect(find.text('Indique o seu nome.'), findsOneWidget);
    expect(servidor.nomes, isEmpty);
    expect(find.byType(OMeuNomeScreen), findsOneWidget);
  });

  testWidgets('4. nome de outro residente da fração: o erro fica no campo, com o texto',
      (tester) async {
    final servidor = _Api()
      ..respostaPatch = (_) => _json({'codigo': 'nome_duplicado', 'mensagem': 'Repetido.'}, 409);
    final alterados = <String>[];
    await _abrirReportes(tester, servidor.api, onNomeAlterado: alterados.add);
    await _abrirONomeNasDefinicoes(tester);

    await _guardar(tester, 'Marta Silva');

    expect(find.text(_repetido), findsOneWidget);
    expect(_campo(tester), 'Marta Silva');
    expect(alterados, isEmpty);
  });

  testWidgets('5. sem ligação: o aviso aparece, o texto fica e tentar de novo guarda',
      (tester) async {
    var semRede = true;
    final servidor = _Api()
      ..respostaPatch = (_) => semRede ? throw http.ClientException('sem rede') : null;
    await _abrirReportes(tester, servidor.api);
    await _abrirONomeNasDefinicoes(tester);

    await _guardar(tester, 'Rui Matos');
    expect(
      find.text('Não foi possível guardar o nome. Verifique a ligação e tente novamente. '
          'O que escreveu não se perdeu.'),
      findsOneWidget,
    );
    expect(_campo(tester), 'Rui Matos');

    semRede = false;
    await tester.tap(find.text('Guardar'));
    await tester.pumpAndSettle();
    expect(find.text('Nome atualizado.'), findsOneWidget);
    expect(servidor.nomes, ['Rui Matos', 'Rui Matos']);
  });

  testWidgets('6. o mesmo nome fecha sem pedido nem confirmação', (tester) async {
    final servidor = _Api();
    await _abrirReportes(tester, servidor.api);
    await _abrirONomeNasDefinicoes(tester);

    await _guardar(tester, ' Rui ');

    expect(servidor.nomes, isEmpty);
    expect(find.byType(DefinicoesScreen), findsOneWidget);
    expect(find.text('Nome atualizado.'), findsNothing);
  });

  testWidgets('7. identidade removida (401): avisa e chama o acesso removido', (tester) async {
    var removido = 0;
    final servidor = _Api()..respostaPatch = (_) => _json({'detail': 'Credencial inválida.'}, 401);
    await _abrirReportes(tester, servidor.api, onAcessoRemovido: () => removido++);
    await _abrirONomeNasDefinicoes(tester);

    await _guardar(tester, 'Rui Matos');

    expect(find.text('A sua identidade foi removida pelo administrador.'), findsOneWidget);
    expect(removido, 1);
  });

  testWidgets('8. o nome que a API devolve em GET /identidades/me substitui o guardado',
      (tester) async {
    final alterados = <String>[];
    await _abrirReportes(tester, _Api(nomeNoServidor: 'Rui Matos').api,
        onNomeAlterado: alterados.add);

    expect(alterados, ['Rui Matos']);
    await tester.tap(find.byTooltip('Definições'));
    await tester.pumpAndSettle();
    expect(find.text('Rui Matos'), findsOneWidget);
  });

  testWidgets('9. sem credencial de residente, as Definições não têm "O meu nome"',
      (tester) async {
    await tester.pumpWidget(MaterialApp(home: DefinicoesScreen(preferencias: MemoriaPreferencias())));
    await tester.pumpAndSettle();

    expect(find.text('Indicador do prédio'), findsOneWidget);
    expect(find.text('O meu nome'), findsNothing);
  });

  testWidgets('10. o nome corrigido fica guardado no telemóvel para a próxima vez', (tester) async {
    const sessao = SessaoResidente(credencial: 'residente', nome: 'Rui', fracao: 'A');
    final store = MemoriaSessaoResidenteStore(sessao);
    await tester.pumpWidget(MaterialApp(
      home: HomeScreen(
        api: _Api().api,
        sessaoResidente: sessao,
        storeResidente: store,
        fila: MemoriaFilaLocal(),
        // Sem isto, as Definições esperavam pela leitura do armazenamento seguro.
        preferencias: MemoriaPreferencias(indicador: false),
      ),
    ));
    await tester.pumpAndSettle();
    await _abrirONomeNasDefinicoes(tester);

    await _guardar(tester, 'Rui Matos');

    expect(find.text('Nome atualizado.'), findsOneWidget);
    final guardada = await store.ler();
    expect((guardada!.nome, guardada.credencial, guardada.fracao), ('Rui Matos', 'residente', 'A'));
  });
}
