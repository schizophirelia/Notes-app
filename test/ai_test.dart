import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:study_app/screens/notebook_screen.dart';
import 'package:study_app/ai/claude.dart';
import 'package:study_app/ai/neat_ink.dart';
import 'package:study_app/ai/notebook_ai.dart';
import 'package:study_app/canvas/notebook_controller.dart';
import 'package:study_app/data/local_store.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/study/flashcards.dart';

/// Plays back canned API replies and records the requests.
class FakeTransport implements AiTransport {
  FakeTransport(this.replies);
  final List<Map<String, dynamic>> replies;
  final sent = <Map<String, dynamic>>[];
  @override
  Future<Map<String, dynamic>> post(String key, Map<String, dynamic> body) async {
    sent.add(jsonDecode(jsonEncode(body)) as Map<String, dynamic>);
    return replies.removeAt(0);
  }
}

Map<String, dynamic> textReply(String text, {int inT = 2000, int outT = 300}) => {
      'content': [
        {'type': 'thinking', 'thinking': '', 'signature': 'x'},
        {'type': 'text', 'text': text},
      ],
      'stop_reason': 'end_turn',
      'usage': {'input_tokens': inT, 'output_tokens': outT},
    };

Map<String, dynamic> toolReply(String name, Map<String, dynamic> input) => {
      'content': [
        {'type': 'tool_use', 'id': 'tu_1', 'name': name, 'input': input},
      ],
      'stop_reason': 'tool_use',
      'usage': {'input_tokens': 2500, 'output_tokens': 120},
    };

Future<Uint8List?> fakeRender(NotePage p, Rect a, {double scale = 1}) async => Uint8List.fromList([137, 80, 78, 71]);

void main() {
  late LocalStore store;
  late NotebookController c;
  late NotebookAi ai;

  setUp(() {
    store = LocalStore.at(Directory.systemTemp.createTempSync('ai'));
    keyStore = MemoryKeyStore('sk-ant-test');
    c = NotebookController(Notebook(title: 'Bio'), store);
    ai = NotebookAi(c, Claude(store), fakeRender);
  });

  test('requests use the current model, fallbacks and effort, and record the cost', () async {
    final t = FakeTransport([textReply('Mitochondria make ATP.')]);
    aiTransport = t;
    c.page.strokes
        .add(Stroke(points: [const InkPoint(10, 10, .5), const InkPoint(90, 40, .5)], color: 0xFF111111, width: 3));
    c.selection = {c.page.strokes.first.id};
    final (text, cost) = await ai.ask(AskMode.explain);
    expect(text, 'Mitochondria make ATP.');
    final body = t.sent.single;
    expect(body['model'], 'claude-opus-5-5');
    expect(body['fallbacks'], 'default');
    expect((body['output_config'] as Map)['effort'], 'low');
    expect(((body['messages'] as List).first['content'] as List).first['type'], 'image');
    expect(body.containsKey('temperature'), isFalse);
    expect(cost, closeTo((2000 * 4 + 300 * 20) / 1e6, 1e-9));
    final b = await AiBudget(store).read();
    expect(b.spent, closeTo(cost, 1e-9));
    expect(b.requests, 1);
  });

  test('the monthly cap blocks a request before it is sent', () async {
    final t = FakeTransport([textReply('x')]);
    aiTransport = t;
    await AiBudget(store).setCap(1);
    await AiBudget(store).add(0.99);
    c.page.strokes
        .add(Stroke(points: [const InkPoint(10, 10, .5), const InkPoint(90, 40, .5)], color: 0xFF111111, width: 3));
    c.selection = {c.page.strokes.first.id};
    await expectLater(ai.ask(AskMode.explain), throwsA(isA<AiError>()));
    expect(t.sent, isEmpty);
  });

  test('no key: a clear message, nothing sent', () async {
    keyStore = MemoryKeyStore();
    final t = FakeTransport([]);
    aiTransport = t;
    await expectLater(ai.summarize(), throwsA(isA<AiError>()));
    expect(t.sent, isEmpty);
  });

  test('flashcards from a page join the study deck', () async {
    aiTransport = FakeTransport([
      textReply(jsonEncode({
        'cards': [
          for (var i = 0; i < 10; i++) {'q': 'Question $i?', 'a': 'Answer $i'}
        ]
      })),
    ]);
    final (n, _) = await ai.makeFlashcards();
    expect(n, 10);
    expect(c.notebook.pages.length, 3); // 8 cells on the first page, 2 on the next
    expect(c.notebook.pages[1].paper, PaperStyle.flashcards);
    expect(buildDeck(c.notebook).length, 10);
  });

  test('practice questions hide each answer under revision tape', () async {
    aiTransport = FakeTransport([
      textReply(jsonEncode({
        'cards': [
          {'q': 'Solve 2x + 3 = 11', 'a': 'x = 4'},
          {'q': 'Solve 5x − 1 = 9', 'a': 'x = 2'},
        ]
      })),
    ]);
    await ai.practiceQuestions();
    final p = c.notebook.pages[1];
    expect(p.texts.length, 4);
    expect(p.tapes.length, 2);
    expect(p.tapes.every((t) => !t.decorative), isTrue);
  });

  test('quiz answers are parsed and bad questions dropped', () async {
    aiTransport = FakeTransport([
      textReply(jsonEncode({
        'questions': [
          {
            'question': 'What makes ATP?',
            'options': ['Nucleus', 'Mitochondria', 'Wall', 'Vacuole'],
            'answer': 1,
            'why': '…'
          },
          {
            'question': 'Broken',
            'options': ['a', 'b'],
            'answer': 7,
            'why': ''
          },
        ]
      })),
    ]);
    final (qs, _) = await ai.quiz();
    expect(qs.length, 1);
    expect(qs.single.options[qs.single.answer], 'Mitochondria');
  });

  test('"give me more space" runs a tool, sends the result back, then stops', () async {
    final t = FakeTransport([
      toolReply('insert_space', {'where': 'bottom', 'height': 400}),
      textReply('Added more room at the bottom.'),
    ]);
    aiTransport = t;
    final h = c.page.height;
    final (reply, cost) = await ai.command('give me more space');
    expect(c.page.height, h + 400);
    expect(reply, contains('more room'));
    expect(t.sent.length, 2);
    final second = t.sent[1]['messages'] as List;
    expect(second[1]['role'], 'assistant'); // Claude's turn echoed back unchanged
    expect(((second[2]['content'] as List).single as Map)['type'], 'tool_result');
    expect(cost, greaterThan(0));
  });

  test('tools: add a page with a layout, write text, go to a page', () {
    ai.runTool('add_page', {'layout': 'grid'});
    expect(c.notebook.pages.length, 2);
    expect(c.page.paper, PaperStyle.grid);
    ai.runTool('add_text', {'text': 'Homework: page 40'});
    expect(c.page.texts.single.text, 'Homework: page 40');
    expect(ai.runTool('go_to_page', {'page': 9}), contains('no such page'));
    ai.runTool('go_to_page', {'page': 1});
    expect(c.pageIndex, 0);
  });

  test('handwriting to typed maths replaces the ink, and undo brings it back', () async {
    aiTransport = FakeTransport([textReply('x² + 3x − 4 = 0')]);
    c.page.strokes
        .add(Stroke(points: [const InkPoint(100, 100, .5), const InkPoint(300, 140, .5)], color: 0xFF1E4FD8, width: 3));
    c.selection = {c.page.strokes.first.id};
    await ai.selectionToMath();
    expect(c.page.strokes, isEmpty);
    expect(c.page.texts.single.text, 'x² + 3x − 4 = 0');
    expect(c.page.texts.single.color, 0xFF1E4FD8);
    c.undo();
    expect(c.page.strokes.length, 1);
  });

  test('neat handwriting writes the text as ink strokes', () {
    final neat = NeatInk.parse(File('assets/hershey/scripts.json').readAsStringSync());
    final ink = neat.write('Cell wall', const Offset(50, 50), height: 20, color: 0xFF2E7D32);
    expect(ink.length, greaterThan(8));
    expect(ink.every((s) => s.color == 0xFF2E7D32), isTrue);
    var box = ink.first.bounds;
    for (final s in ink) {
      box = box.expandToInclude(s.bounds);
    }
    expect(box.left, greaterThanOrEqualTo(40));
    expect(box.height, inInclusiveRange(15, 60));
  });

  testWidgets('Ask Claude bar opens, and without a key it asks for one', (tester) async {
    keyStore = MemoryKeyStore();
    tester.view.physicalSize = const Size(2560, 1600);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: NotebookScreen(notebook: Notebook(title: 'Bio'), store: store)));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Ask Claude'));
    await tester.pumpAndSettle();
    expect(find.text('Quiz me'), findsOneWidget);
    await tester.tap(find.text('Summarise page'));
    await tester.pumpAndSettle();
    expect(find.text('Save key'), findsOneWidget);
    expect(find.textContaining('Paste your Claude API key'), findsOneWidget);
  });
}
