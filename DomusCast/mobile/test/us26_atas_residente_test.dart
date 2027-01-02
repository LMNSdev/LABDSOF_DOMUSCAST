// US-26: o residente lê as atas aprovadas no separador Reuniões ("Atas").
import 'dart:convert';

import 'package:domuscast/local/lembretes.dart';
import 'package:domuscast/local/reunioes_cache.dart';
import 'package:domuscast/screens/atas_screen.dart';
import 'package:domuscast/screens/reunioes_screen.dart';
import 'package:domuscast/services/api_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

http.Response _json(Object body, [int status = 200]) => http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

Map<String, dynamic> _reuniao(int id, String dataHora, {String? aprovadaEm}) => {
      'id': id,
      'data_hora': dataHora,
      'local': 'Sala do condomínio',
      'estado_sync': 'sincronizada',
      'criado_em': '2026-10-01T10:00:00Z',
      'atualizado_em': '2026-12-01T10:00:00Z',
      'ata_aprovada_em': aprovadaEm,
    };

const _texto = '1. Aprovado o orçamento para 2027.\n\n2. Pintura da fachada adiada para março.';

Map<String, dynamic> _ata(int reuniaoId, {String origem = 'ia', String texto = _texto}) => {
      'reuniao_id': reuniaoId,
      'origem': origem,
      'texto_aprovado': texto,
      'aprovada_em': '2026-11-30T12:00:00Z',
    };

/// API falsa: `GET /reunioes?desde=` devolve [reunioes]; `GET /reunioes/{id}/ata`
/// devolve a ata de [atas]. [desvio] substitui a resposta enquanto não for nulo.
class _Api {
  List<Map<String, dynamic>> reunioes;
  Map<int, Map<String, dynamic>> atas;
  final pedidos = <http.Request>[];
  Future<http.Response>? Function(http.Request)? desvio;

  _Api({this.reunioes = const [], this.atas = const {}});

  late final servico = ApiService(
    client: MockClient((r) async {
      pedidos.add(r);
      if (desvio?.call(r) case final resposta?) return resposta;
      final partes = r.url.pathSegments;
      if (partes.length == 3 && partes.last == 'ata') {
        final ata = atas[int.parse(partes[1])];
        return ata == null
            ? _json({'codigo': 'ata_nao_publicada', 'mensagem': 'Não publicada.'}, 404)
            : _json(ata);
      }
      // Sem `desde`, a lista "Próximas" (US-27), que aqui não interessa.
      return _json(r.url.queryParameters.containsKey('desde') ? reunioes : <Object>[]);
    }),
  );

  Iterable<http.Request> get pedidosDaLista =>
      pedidos.where((r) => r.url.queryParameters.containsKey('desde'));
}

Future<http.Response> _semRede(http.Request _) => throw http.ClientException('sem rede');

Future<void> _abrirAtas(WidgetTester tester, _Api api, {VoidCallback? onAcessoRemovido}) async {
  await tester.pumpWidget(MaterialApp(
    home: ReunioesScreen(
      api: api.servico,
      credencialResidente: 'cred-residente',
      cache: MemoriaCacheReunioes(),
      lembretes: MemoriaLembretes(autorizado: true),
      onAcessoRemovido: onAcessoRemovido,
    ),
  ));
  await tester.pumpAndSettle();
  await _tocar(tester, 'Atas');
}

Future<void> _tocar(WidgetTester tester, String texto) async {
  await tester.tap(find.text(texto).last);
  await tester.pumpAndSettle();
}

List<String> _anuncios(WidgetTester tester) => [
      for (final a in tester.takeAnnouncements()) a.message,
    ];

final _duasAprovadas = _Api(
  reunioes: [
    _reuniao(1, '2026-10-12T18:00:00Z', aprovadaEm: '2026-10-20T10:00:00Z'),
    _reuniao(2, '2026-11-05T18:00:00Z'), // ata por aprovar ou sem ata
    _reuniao(3, '2026-11-25T19:00:00Z', aprovadaEm: '2026-11-30T12:00:00Z'),
  ],
  atas: {3: _ata(3), 1: _ata(1, origem: 'manual', texto: 'Aprovadas as contas de 2025.')},
);

void main() {
  test('os parágrafos da ata são as linhas com texto', () {
    expect(paragrafosDaAta('  Um.\r\n\r\nDois.\n   \nTrês.  '), ['Um.', 'Dois.', 'Três.']);
    expect(paragrafosDaAta(''), isEmpty);
  });

  testWidgets('1. "Atas" mostra só as reuniões com ata aprovada, da mais recente para a mais antiga',
      (tester) async {
    final api = _Api(reunioes: _duasAprovadas.reunioes);
    await _abrirAtas(tester, api);

    final pedido = api.pedidosDaLista.single;
    expect(pedido.url.path, '/reunioes');
    expect(pedido.url.queryParameters, {'desde': '1970-01-01T00:00:00Z'});
    expect(pedido.headers['authorization'], 'Bearer cred-residente');
    expect(find.text('Assembleia de 25/11/2026'), findsOneWidget);
    expect(find.text('Ata aprovada a 30/11/2026'), findsOneWidget);
    expect(find.text('Assembleia de 12/10/2026'), findsOneWidget);
    expect(find.text('Assembleia de 05/11/2026'), findsNothing);
    expect(
      tester.getTopLeft(find.text('Assembleia de 25/11/2026')).dy,
      lessThan(tester.getTopLeft(find.text('Assembleia de 12/10/2026')).dy),
    );
    // O botão do calendário é da lista "Próximas".
    expect(find.text('Subscrever no calendário'), findsNothing);

    await _tocar(tester, 'Próximas');
    expect(find.text('Subscrever no calendário'), findsOneWidget);
  });

  testWidgets('o TalkBack lê cada cartão de uma vez, como botão', (tester) async {
    final semantics = tester.ensureSemantics();
    await _abrirAtas(tester, _Api(reunioes: _duasAprovadas.reunioes));

    expect(
      tester.getSemantics(find.text('Assembleia de 25/11/2026')),
      isSemantics(
        label: 'Assembleia de 25/11/2026\nAta aprovada a 30/11/2026',
        isButton: true,
        hasTapAction: true,
      ),
    );
    semantics.dispose();
  });

  testWidgets('2. a ata mostra o texto aprovado, a data de aprovação e a origem', (tester) async {
    final semantics = tester.ensureSemantics();
    final api = _Api(reunioes: _duasAprovadas.reunioes, atas: _duasAprovadas.atas);
    await _abrirAtas(tester, api);

    await _tocar(tester, 'Assembleia de 25/11/2026');

    expect(api.pedidos.last.url.path, '/reunioes/3/ata');
    expect(api.pedidos.last.headers['authorization'], 'Bearer cred-residente');
    expect(find.text('Assembleia de condóminos, 25/11/2026'), findsOneWidget);
    expect(find.text('Aprovada a 30/11/2026.'), findsOneWidget);
    expect(find.text('Preparada com IA e revista pelo administrador.'), findsOneWidget);
    // Um parágrafo de cada vez para o TalkBack, sem as linhas em branco.
    expect(find.bySemanticsLabel('1. Aprovado o orçamento para 2027.'), findsOneWidget);
    expect(find.bySemanticsLabel('2. Pintura da fachada adiada para março.'), findsOneWidget);
    expect(
      tester.getSemantics(find.text('Assembleia de condóminos, 25/11/2026')),
      isSemantics(isHeader: true),
    );
    semantics.dispose();
  });

  testWidgets('a ata manual diz que foi escrita pelo administrador', (tester) async {
    await _abrirAtas(tester, _Api(reunioes: _duasAprovadas.reunioes, atas: _duasAprovadas.atas));

    await _tocar(tester, 'Assembleia de 12/10/2026');

    expect(find.text('Escrita pelo administrador.'), findsOneWidget);
    expect(find.text('Preparada com IA e revista pelo administrador.'), findsNothing);
    expect(find.text('Aprovadas as contas de 2025.'), findsOneWidget);
  });

  testWidgets('a ata só mostra o texto aprovado, nunca transcrição nem rascunho', (tester) async {
    // A API não os envia ao residente (test_us26.py); a app também não os mostraria.
    final api = _Api(reunioes: _duasAprovadas.reunioes, atas: {
      3: {..._ata(3), 'transcricao': 'Ana: proponho pintar.', 'rascunho': 'Rascunho por aprovar.'},
    });
    await _abrirAtas(tester, api);

    await _tocar(tester, 'Assembleia de 25/11/2026');

    expect(find.text('1. Aprovado o orçamento para 2027.'), findsOneWidget);
    expect(find.textContaining('Ana: proponho pintar.'), findsNothing);
    expect(find.textContaining('Rascunho por aprovar.'), findsNothing);
  });

  testWidgets('3. sem atas aprovadas, mensagem própria', (tester) async {
    await _abrirAtas(tester, _Api(reunioes: [_reuniao(2, '2026-11-05T18:00:00Z')]));

    expect(find.text(kSemAtas), findsOneWidget);
  });

  testWidgets('sem ligação, a lista mostra o erro, anunciado, e "Tentar novamente"', (tester) async {
    final semantics = tester.ensureSemantics();
    final api = _Api(reunioes: _duasAprovadas.reunioes)
      ..desvio = (r) => r.url.queryParameters.containsKey('desde') ? _semRede(r) : null;
    await _abrirAtas(tester, api);

    expect(tester.getSemantics(find.text(kErroListaAtas)), isSemantics(isLiveRegion: true));
    expect(find.text(kSemAtas), findsNothing);

    // A mesma falha outra vez: é anunciada na mesma, uma só vez.
    await _tocar(tester, 'Tentar novamente');
    expect(_anuncios(tester), [kErroListaAtas]);

    api.desvio = null;
    await _tocar(tester, 'Tentar novamente');
    expect(find.text('Assembleia de 25/11/2026'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('4. sem ligação, a ata mostra o erro e "Tentar novamente"', (tester) async {
    final api = _Api(reunioes: _duasAprovadas.reunioes, atas: _duasAprovadas.atas);
    await _abrirAtas(tester, api);
    api.desvio = (r) => r.url.path.endsWith('/ata') ? _semRede(r) : null;

    await _tocar(tester, 'Assembleia de 25/11/2026');
    expect(find.text(kErroAbrirAta), findsOneWidget);
    expect(find.text('1. Aprovado o orçamento para 2027.'), findsNothing);

    api.desvio = null;
    await _tocar(tester, 'Tentar novamente');
    expect(find.text('1. Aprovado o orçamento para 2027.'), findsOneWidget);
  });

  testWidgets('404 ata_nao_publicada: mensagem, sem "Tentar novamente"', (tester) async {
    await _abrirAtas(tester, _Api(reunioes: _duasAprovadas.reunioes));

    await _tocar(tester, 'Assembleia de 25/11/2026');

    expect(find.text(kAtaNaoPublicada), findsOneWidget);
    expect(find.text('Tentar novamente'), findsNothing);
  });

  testWidgets('um 401 na lista chama o acesso removido (US-23)', (tester) async {
    var removido = 0;
    final api = _Api(reunioes: _duasAprovadas.reunioes);
    await _abrirAtas(tester, api, onAcessoRemovido: () => removido++);
    api.desvio = (_) async => _json({'codigo': 'credencial_invalida'}, 401);

    await _tocar(tester, 'Próximas');
    removido = 0;
    // Sem pumpAndSettle: o ecrã principal é que troca o separador pelo aviso.
    await tester.tap(find.text('Atas'));
    await tester.pump();
    await tester.pump();

    expect(removido, 1);
  });
}
