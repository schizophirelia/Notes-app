// Runs the real app on an Android emulator (see .github/workflows/smoke.yml):
// opens a notebook, writes with the pen, uses the pop-ups, focus mode and
// zoom, then visits the stats screen. Any Flutter error fails the run.
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'dart:convert';
import 'dart:io';

import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:study_app/canvas/notebook_controller.dart';
import 'package:study_app/data/local_store.dart';
import 'package:study_app/main.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/screens/notebook_screen.dart';
import 'package:study_app/screens/stats_screen.dart';
import 'package:study_app/screens/sync_sheet.dart' show AutoSync;
import 'package:study_app/screens/tool_panels.dart';
import 'package:study_app/ai/neat_ink.dart';
import 'package:study_app/audio/transcriber.dart';
import 'package:study_app/math/calculator.dart';
import 'package:study_app/math/math_engine.dart';
import 'package:study_app/math/math_reader.dart';
import 'package:whisper_kit/whisper_kit.dart' show WhisperModel;

import 'speech_sample.g.dart';

Future<void> settle(WidgetTester t, [int frames = 12]) async {
  for (var i = 0; i < frames; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

Future<void> scribble(WidgetTester t, Offset at, {double dx = 22, double dy = 4}) async {
  final g = await t.startGesture(at, kind: PointerDeviceKind.stylus);
  for (var i = 1; i <= 10; i++) {
    await g.moveTo(at + Offset(i * dx, i * dy));
    await t.pump(const Duration(milliseconds: 16));
  }
  await g.up();
  await t.pump();
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('the app opens a notebook, writes, and every main screen works', (t) async {
    // Keep the run offline: no Drive sign-in or model downloads on the emulator.
    AutoSync.active = false;
    final store = await LocalStore.open();
    final nb = Notebook(title: 'Emulator test');
    await store.save(nb);

    await t.pumpWidget(StudyApp(store: store));
    await settle(t, 30);
    expect(find.text('Emulator test'), findsWidgets);

    await t.tap(find.text('Emulator test').first);
    await settle(t, 20);
    expect(find.byType(NotebookScreen), findsOneWidget);
    final c = (t.state(find.byType(NotebookScreen)) as dynamic).c as NotebookController;
    final mid = t.getCenter(find.byType(NotebookScreen));
    // An empty spot near the bottom of the page, away from the pop-ups.
    final away = t.getBottomLeft(find.byType(NotebookScreen)) + Offset(mid.dx, -140);

    // Write two strokes with the pen.
    await scribble(t, mid - const Offset(150, 60));
    await scribble(t, mid - const Offset(150, 0));
    await settle(t, 3);
    expect(c.notebook.pages.first.strokes.length, 2);

    // A finger touch must not draw or erase anything.
    final finger = await t.startGesture(mid + const Offset(0, 80), kind: PointerDeviceKind.touch);
    await finger.moveBy(const Offset(40, 10));
    await finger.up();
    await settle(t, 3);
    expect(c.notebook.pages.first.strokes.length, 2);

    // Tap the selected pen again: its settings pop up; pick a colour.
    await t.tap(find.byTooltip('Pen'));
    await settle(t, 5);
    expect(find.byType(PenPanel), findsOneWidget);
    await t.tap(find.bySemanticsLabel('Colour #e53935'));
    await settle(t, 2);
    expect(c.penColor, 0xFFE53935);
    await t.tapAt(away);
    await settle(t, 5);
    expect(find.byType(PenPanel), findsNothing);

    // Hold the eraser for its pop-up.
    await t.longPress(find.byTooltip('Eraser'));
    await settle(t, 5);
    expect(find.byType(EraserPanel), findsOneWidget);
    await t.tapAt(away);
    await settle(t, 5);
    await t.tap(find.byTooltip('Pen'));
    await settle(t, 3);

    // Focus mode hides the bars and brings them back.
    await t.tap(find.byTooltip('Focus: hide the top and bottom bars'));
    await settle(t, 8);
    expect(find.byType(AppBar), findsNothing);
    await scribble(t, mid + const Offset(-100, 120));
    await settle(t, 3);
    expect(c.notebook.pages.first.strokes.length, 3);
    await t.tap(find.byTooltip('Show the top and bottom bars'));
    await settle(t, 8);
    expect(find.byType(AppBar), findsOneWidget);

    // Pinch to zoom in with two fingers, then let it settle.
    final a = await t.startGesture(mid - const Offset(60, 0), kind: PointerDeviceKind.touch, pointer: 71);
    final b = await t.startGesture(mid + const Offset(60, 0), kind: PointerDeviceKind.touch, pointer: 72);
    for (var i = 1; i <= 10; i++) {
      await a.moveTo(mid - Offset(60.0 + i * 14, 0));
      await b.moveTo(mid + Offset(60.0 + i * 14, 0));
      await t.pump(const Duration(milliseconds: 16));
    }
    await a.up();
    await b.up();
    await settle(t, 10);
    expect(c.notebook.pages.first.strokes.length, 3);

    // Undo the last stroke.
    await t.tap(find.byTooltip('Undo').first);
    await settle(t, 3);
    expect(c.notebook.pages.first.strokes.length, 2);

    // Back to the library, then the stats screen.
    await t.pageBack();
    await settle(t, 20);
    expect(find.byType(NotebookScreen), findsNothing);
    if (find.text('Study stats & exams').evaluate().isEmpty) {
      await t.tap(find.byTooltip('Open navigation menu'));
      await settle(t, 8);
    }
    await t.tap(find.text('Study stats & exams'));
    await settle(t, 20);
    expect(find.byType(StatsScreen), findsOneWidget);
    await t.pageBack();
    await settle(t, 10);

    final saved = await store.loadNotebook(nb.id);
    expect(saved?.pages.first.strokes.length, 2);
  });

  testWidgets('a recording is transcribed on the device', (t) async {
    if (speechSampleM4a.isEmpty) {
      markTestSkipped('No speech sample in this build');
      return;
    }
    final dir = await Directory.systemTemp.createTemp('speech');
    final file = File('${dir.path}/sample.m4a')..writeAsBytesSync(base64Decode(speechSampleM4a));
    final stages = <String>[];
    final lines = await DeviceTranscriber(modelOverride: WhisperModel.tiny)
        .transcribe(file.path, language: 'en', onProgress: (s, _) => stages.add(s));
    final text = lines.map((l) => l.text).join(' ').toLowerCase();
    // ignore: avoid_print
    print('TRANSCRIPT: $text');
    expect(text, anyOf(contains('cell'), contains('mitochondria'), contains('chloroplast'), contains('power')));
  }, timeout: const Timeout(Duration(minutes: 15)));

  testWidgets('the calculator works out maths on the device', (t) async {
    final engine = mathEngine; // the one the app uses
    final r = await engine.run('defint(x^2,0,3,x)');
    // ignore: avoid_print
    print('MATHENGINE: ${r.exact} ${r.error ?? ''}');
    expect(r.exact, '9');
    final calc = await calculateLatex(r'\frac { d } { d x } x ^ { 3 }', engine: engine);
    // ignore: avoid_print
    print('MATHCALC: ${calc.answerText} ${calc.error ?? ''}');
    expect(calc.answerText, '= 3x²');
  }, timeout: const Timeout(Duration(minutes: 5)));

  testWidgets('the calculator reads handwriting on the device', (t) async {
    final reader = DeviceMathReader();
    if (!await reader.hasModel()) await reader.download();
    final neat = await NeatInk.load();
    final ink = neat.write('2+3', const Offset(40, 40), height: 40);
    final latex = await reader.read(ink);
    // ignore: avoid_print
    print('MATHREAD: $latex');
    expect(latex.trim(), isNotEmpty);
    final calc = await calculateLatex(latex);
    // ignore: avoid_print
    print('MATHREADCALC: ${calc.answerText} ${calc.error ?? ''}');
    expect(calc.answerText, '= 5');

    // The app's reader (strokes + picture) on a sum with precedence.
    final ink2 = neat.write('2+3x4', const Offset(40, 40), height: 40);
    final all = await readMaths(ink2);
    // ignore: avoid_print
    print('MATHHYBRID: $all');
    final calc2 = await calculateLatex(all.first);
    // ignore: avoid_print
    print('MATHHYBRIDCALC: ${calc2.answerText} ${calc2.error ?? ''}');
    expect(calc2.answerText, '= 14');
  }, timeout: const Timeout(Duration(minutes: 10)));
}
