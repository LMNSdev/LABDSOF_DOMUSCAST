// US-08: o percurso de reportar e acompanhar cumpre WCAG 2.1 AA (RNF-02).
//
// Os três ecrãs do reporte (formulário da US-02, lista e detalhe da US-03) são
// verificados com as regras de acessibilidade do Flutter: alvos de toque de
// pelo menos 48 dp, controlos com rótulo e contraste do texto de pelo menos
// 4,5:1. Com o texto a 200%, nenhum ecrã pode ter texto cortado (overflow).
import 'dart:convert';
import 'dart:typed_data';

import 'package:domuscast/local/queue_db.dart';
import 'package:domuscast/screens/novo_reporte_screen.dart';
import 'package:domuscast/screens/reporte_detalhe_screen.dart';
import 'package:domuscast/screens/reportes_list_screen.dart';
import 'package:domuscast/services/api_service.dart';
import 'package:domuscast/theme.dart';
import 'package:domuscast/widgets/estado_badge.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image_picker/image_picker.dart';

http.Response _json(Object body, [int status = 200]) => http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

final _lista = [
  {
    'id': 7,
    'descricao': 'Elevador parado no 3.º andar',
    'estado': 'em_curso',
    'criado_em': '2026-11-19T09:00:00Z',
    'atualizado_em': '2026-11-20T10:00:00Z',
    'meu': true,
    'autor_nome': 'Marta',
    'mostrar_nome': true,
  },
  {
    'id': 8,
    'descricao': 'Luz da garagem fundida',
    'estado': 'aberto',
    'criado_em': '2026-11-21T09:00:00Z',
    'atualizado_em': '2026-11-21T09:00:00Z',
    'meu': false,
  },
  {
    'id': 9,
    'descricao': 'Porta do prédio não fecha',
    'estado': 'resolvido',
    'criado_em': '2026-11-10T09:00:00Z',
    'atualizado_em': '2026-11-12T09:00:00Z',
    'meu': false,
  },
];

final _detalhe = {
  'id': 7,
  'descricao': 'Elevador parado no 3.º andar',
  'estado': 'em_curso',
  'criado_em': '2026-11-19T09:00:00Z',
  'atualizado_em': '2026-11-20T10:00:00Z',
  'meu': true,
  'autor_nome': 'Marta',
  'mostrar_nome': true,
  'foto_url': '/reportes/7/foto',
  'foto_alt': 'Painel do elevador apagado no 3.º andar',
  'historico': [
    {'estado_anterior': null, 'estado_novo': 'aberto', 'autor_tipo': 'sistema', 'criado_em': '2026-11-19T09:00:00Z'},
    {
      'estado_anterior': 'aberto',
      'estado_novo': 'em_curso',
      'autor_tipo': 'administrador',
      'criado_em': '2026-11-20T10:00:00Z',
      'nota': 'Técnico agendado para sexta-feira de manhã',
    },
  ],
};

/// PNG de 1x1 píxel, para a foto do reporte se poder desenhar nos testes.
final _png = Uint8List.fromList(base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=='));

ApiService _api() => ApiService(
      baseUrl: 'http://api.test',
      client: MockClient((req) async {
        if (req.url.path == '/reportes/7/foto') {
          return http.Response.bytes(_png, 200, headers: {'content-type': 'image/png'});
        }
        if (req.url.path == '/reportes/7') return _json(_detalhe);
        if (req.url.path == '/reportes') return _json(_lista);
        return _json({});
      }),
    );

/// A app com o tema real (as cores contam para o contraste) e o texto à escala dada.
Widget _app(Widget home, {double escala = 1}) => MaterialApp(
      theme: appTheme,
      home: home,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(escala)),
        child: child!,
      ),
    );

Widget _formulario() => NovoReporteScreen(
      api: _api(),
      credencial: 'cred',
      nome: 'Marta',
      fila: MemoriaFilaLocal(),
      escolherImagem: (_) async =>
          XFile.fromData(_png, name: 'foto.png', mimeType: 'image/png'),
    );

/// Formulário com foto e com os erros de validação à vista (descrição vazia).
Future<void> _formularioComFotoEErros(WidgetTester tester) async {
  await tester.tap(find.text('Adicionar foto (opcional)'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Escolher da galeria'));
  await tester.pumpAndSettle();
  await tester.ensureVisible(find.text('Submeter reporte'));
  await tester.tap(find.text('Submeter reporte'));
  await tester.pumpAndSettle();
}

Widget _listaEcra() => ReportesListScreen(
      api: _api(),
      credencial: 'cred',
      nomeResidente: 'Marta',
      fila: MemoriaFilaLocal(),
    );

/// Lista do administrador: recebe a fração e, com o nome visível, a etiqueta.
Widget _listaAdminEcra() => ReportesListScreen(
      api: ApiService(
        baseUrl: 'http://api.test',
        client: MockClient((req) async {
          if (req.url.path == '/reportes') {
            return _json([
              {
                'id': 7,
                'descricao': 'Elevador parado no 3.º andar',
                'estado': 'em_curso',
                'criado_em': '2026-11-19T09:00:00Z',
                'atualizado_em': '2026-11-20T10:00:00Z',
                'meu': false,
                'autor_nome': 'Marta',
                'fracao': 'A',
                'mostrar_nome': true,
              },
            ]);
          }
          return _json({});
        }),
      ),
      credencial: 'cred-admin',
      podeReportar: false,
      fila: MemoriaFilaLocal(),
    );

Widget _detalheEcra() => ReporteDetalheScreen(api: _api(), reporteId: 7, credencial: 'cred');

Future<void> _regras(WidgetTester tester) async {
  await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
  await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
  await expectLater(tester, meetsGuideline(textContrastGuideline));
}

/// Telemóvel médio (o do emulador usado nas evidências), em dp.
Future<void> _telemovel(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 2.625;
  addTearDown(tester.view.reset);
}

void main() {
  group('WCAG 2.1 AA: alvos de 48 dp, rótulos e contraste', () {
    testWidgets('formulário do reporte', (tester) async {
      final handle = tester.ensureSemantics();
      await _telemovel(tester);
      await tester.pumpWidget(_app(_formulario()));
      await tester.pumpAndSettle();
      await _regras(tester);
      handle.dispose();
    });

    testWidgets('formulário com foto e erros de validação', (tester) async {
      final handle = tester.ensureSemantics();
      await _telemovel(tester);
      await tester.pumpWidget(_app(_formulario()));
      await tester.pumpAndSettle();
      await _formularioComFotoEErros(tester);
      expect(find.text('Descreva o problema.'), findsOneWidget);
      expect(find.text('Descreva a foto ou remova-a.'), findsOneWidget);
      await _regras(tester);
      handle.dispose();
    });

    testWidgets('lista de reportes', (tester) async {
      final handle = tester.ensureSemantics();
      await _telemovel(tester);
      await tester.pumpWidget(_app(_listaEcra()));
      await tester.pumpAndSettle();
      await _regras(tester);
      handle.dispose();
    });

    testWidgets('detalhe do reporte', (tester) async {
      final handle = tester.ensureSemantics();
      await _telemovel(tester);
      await tester.pumpWidget(_app(_detalheEcra()));
      await tester.pumpAndSettle();
      await _regras(tester);
      handle.dispose();
    });
  });

  group('Texto a 200% sem perda de informação', () {
    for (final (nome, ecra) in [
      ('formulário', _formulario),
      ('lista', _listaEcra),
      ('detalhe', _detalheEcra),
    ]) {
      testWidgets('$nome sem overflow', (tester) async {
        await _telemovel(tester);
        await tester.pumpWidget(_app(ecra(), escala: 2));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('na lista, quem reportou nunca fica cortado com reticências', (tester) async {
      await _telemovel(tester);
      await tester.pumpWidget(_app(_listaEcra(), escala: 2));
      await tester.pumpAndSettle();
      final autor = tester.widget<Text>(find.textContaining('O meu reporte'));
      expect(autor.maxLines, isNull);
      expect(autor.overflow, isNot(TextOverflow.ellipsis));
    });

    // Na lista do administrador, com o nome visível, o autor partilhava a linha
    // com as etiquetas "nome visível" e do estado, que não encolhem.
    for (final largura in [360.0, 320.0]) {
      testWidgets('lista do administrador a ${largura.toInt()} dp: o autor fica com a largura do cartão',
          (tester) async {
        tester.view.physicalSize = Size(largura * 3, 800 * 3);
        tester.view.devicePixelRatio = 3;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(_app(_listaAdminEcra(), escala: 2));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        final autor = find.textContaining('Marta, fração A');
        expect(autor, findsOneWidget);
        expect(tester.getSize(autor).width, greaterThan(largura * 0.7));
        expect(find.text('nome visível'), findsOneWidget);
        expect(
          find.descendant(of: find.byType(EstadoBadge), matching: find.text('Em curso')),
          findsOneWidget,
        );
      });
    }

    testWidgets('formulário com foto e erros sem overflow', (tester) async {
      await _telemovel(tester);
      await tester.pumpWidget(_app(_formulario(), escala: 2));
      await tester.pumpAndSettle();
      await _formularioComFotoEErros(tester);
      expect(tester.takeException(), isNull);
      expect(find.text('Descreva a foto ou remova-a.'), findsOneWidget);
    });
  });

  group('O estado nunca depende só da cor', () {
    test('cada estado tem texto e ícone próprios', () {
      final estilos = ['aberto', 'em_curso', 'resolvido'].map(EstadoBadge.estilo).toList();
      expect(estilos.map((e) => e.label).toSet(), {'Aberto', 'Em curso', 'Resolvido'});
      expect(estilos.map((e) => e.icon).toSet(), hasLength(3));
    });
  });
}

