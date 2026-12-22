// Runs the real app on an Android emulator (see .github/workflows/smoke.yml):
// opens a notebook, writes with the pen, uses the pop-ups, focus mode and
// zoom, then visits the stats screen. Any Flutter error fails the run.
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show FrameTiming;

import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:study_app/canvas/notebook_controller.dart';
import 'package:study_app/data/local_store.dart';
import 'package:study_app/desk/desk_screen.dart';
import 'package:study_app/hand/hand_doc.dart';
import 'package:study_app/hand/handwriting.dart';
import 'package:study_app/main.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/screens/hand_screen.dart';
import 'package:study_app/screens/notebook_screen.dart';
import 'package:study_app/screens/stats_screen.dart';
import 'package:study_app/screens/sync_sheet.dart' show AutoSync;
import 'package:study_app/screens/tool_panels.dart';
import 'package:study_app/theme.dart';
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

  testWidgets('letters written with the pen become a font', (t) async {
    AutoSync.active = false;
    final store = await LocalStore.open();
    await store.saveHandwriting(HandDoc());
    await handwriting.load(store);
    await t.pumpWidget(StudyApp(store: store));
    await settle(t, 20);
    if (find.text('My handwriting').evaluate().isEmpty) {
      await t.tap(find.byTooltip('Open navigation menu'));
      await settle(t, 8);
    }
    await t.ensureVisible(find.text('My handwriting'));
    await t.tap(find.text('My handwriting'));
    await settle(t, 10);
    expect(find.byType(HandScreen), findsOneWidget);
    for (final ch in ['a', 'b', 'c']) {
      final box = t.getRect(find.bySemanticsLabel('Write $ch here'));
      await scribble(t, box.center - const Offset(25, 20), dx: 5, dy: 4);
    }
    expect(find.text('Small letters  3/26'), findsOneWidget);
    await t.tap(find.text('Done'));
    await settle(t, 20);
    expect(handwriting.ready, isTrue);
    expect((await store.loadHandwriting())!.glyphs.keys, ['a', 'b', 'c']);

    // The tablet's own text engine uses it: the widths are the letters' own.
    final tp = TextPainter(
        text: TextSpan(text: 'abcabc', style: handwriting.style(const TextStyle(fontSize: 100))),
        textDirection: TextDirection.ltr)
      ..layout();
    final want = ['a', 'b', 'c'].fold(0.0, (w, ch) => w + handwriting.doc.shape(ch)!.advance * 200);
    // ignore: avoid_print
    print('HANDFONT: ${tp.width} wide, expected $want');
    expect(tp.width, closeTo(want, 3));
    await store.saveHandwriting(HandDoc());
    await handwriting.load(store);
    await t.pumpWidget(const SizedBox());
    await settle(t, 3);
  });

  testWidgets('the desk zooms, moves a notebook and opens it', (t) async {
    AutoSync.active = false;
    final store = await LocalStore.open();
    final made = <String>[];
    final folder = Folder(name: 'Desk test');
    await store.saveFolders([...await store.loadFolders(), folder]);
    for (var i = 0; i < 80; i++) {
      final nb = Notebook(
          title: 'Desk $i',
          folderId: i.isEven ? folder.id : null,
          design: NotebookDesign(coverColor: 0xFF1E88E5, coverPattern: ['linen', 'dots', 'stripe'][i % 3]));
      await store.save(nb);
      made.add(nb.id);
    }
    await t.pumpWidget(StudyApp(key: UniqueKey(), store: store));
    await settle(t, 30);
    if (find.text('Desk').evaluate().isEmpty) {
      await t.tap(find.byTooltip('Open navigation menu'));
      await settle(t, 8);
    }
    await t.tap(find.text('Desk'));
    await settle(t, 40);
    final c = t.state<DeskScreenState>(find.byType(DeskScreen)).c;
    expect(c.layout.items.length, greaterThanOrEqualTo(80));

    // Zoom in and out with two fingers, timing the frames.
    final frames = <FrameTiming>[];
    void collect(List<FrameTiming> f) => frames.addAll(f);
    t.binding.addTimingsCallback(collect);
    final mid = c.view.center(Offset.zero);
    for (final (from, to) in [(60.0, 300.0), (300.0, 60.0)]) {
      final a = await t.startGesture(mid - Offset(from, 0), pointer: 81);
      final b = await t.startGesture(mid + Offset(from, 0), pointer: 82);
      for (var i = 1; i <= 60; i++) {
        final x = from + (to - from) * i / 60;
        await a.moveTo(mid - Offset(x, 0));
        await b.moveTo(mid + Offset(x, 0));
        await t.pump(const Duration(milliseconds: 16));
      }
      await a.up();
      await b.up();
      await settle(t, 10);
    }
    await Future<void>.delayed(const Duration(seconds: 2)); // timings come in batches
    t.binding.removeTimingsCallback(collect);
    final build = [for (final f in frames) f.buildDuration.inMicroseconds]..sort();
    final raster = [for (final f in frames) f.rasterDuration.inMicroseconds]..sort();
    debugPrint('DESK FRAMES ${frames.length}: build median ${build[build.length ~/ 2]} us, '
        '95% ${build[build.length * 95 ~/ 100]} us; raster median ${raster[raster.length ~/ 2]} us');

    // Hold a notebook, move it, and it is still there after coming back.
    final item = c.layout.items.firstWhere((i) => i.id == made[1]);
    c.flyTo(item.rect.inflate(60));
    await settle(t, 15);
    final before = item.pos;
    final g = await t.startGesture(c.toScreen(item.rect.center), kind: PointerDeviceKind.touch);
    await t.pump(const Duration(milliseconds: 500));
    await g.moveBy(const Offset(40, 50));
    await t.pump(const Duration(milliseconds: 50));
    await g.up();
    await settle(t, 6);
    expect((item.pos - before).dx, closeTo(40 / c.scale, 1));

    await t.tapAt(c.toScreen(item.rect.center));
    await settle(t, 20);
    expect(find.byType(NotebookScreen), findsOneWidget);
    await t.pageBack();
    await settle(t, 20);
    expect(find.byType(DeskScreen), findsOneWidget);
    expect(c.layout.items.firstWhere((i) => i.id == made[1]).pos, item.pos);

    await t.tap(find.byTooltip('Back to the library'));
    await settle(t, 15);
    expect(find.byType(DeskScreen), findsNothing);
    for (final id in made) {
      await store.delete(id);
    }
    await store.saveFolders((await store.loadFolders()).where((f) => f.id != folder.id).toList());
  });

  testWidgets('a lecture is recorded, and tapping a word plays from when it was written', (t) async {
    AutoSync.active = false;
    final store = await LocalStore.open();
    final nb = Notebook(title: 'Recording test');
    await store.save(nb);
    await t.pumpWidget(MaterialApp(theme: AppTheme.light(), home: NotebookScreen(notebook: nb, store: store)));
    await settle(t, 20);
    final c = (t.state(find.byType(NotebookScreen)) as dynamic).c as NotebookController;
    final mid = t.getCenter(find.byType(NotebookScreen));

    // Record with the real microphone (smoke.yml grants the permission).
    await t.tap(find.byTooltip('More'));
    await settle(t, 6);
    await t.tap(find.text('Record audio'));
    await settle(t, 6);
    await t.tap(find.byTooltip('Record'));
    for (var i = 0; i < 100 && c.recordingId == null; i++) {
      await settle(t, 2);
    }
    expect(c.recordingId, isNotNull, reason: 'recording did not start');
    await settle(t, 40);
    await scribble(t, mid, dx: 8);
    await settle(t, 40);
    await t.tap(find.text('Stop'));
    for (var i = 0; i < 50 && LocalStore.unfinishedAssets.isNotEmpty; i++) {
      await settle(t, 2);
    }
    final r = nb.recordings.single;
    final file = store.assetFile(nb.id, r.file);
    final word = nb.pages.first.strokes.single;
    // ignore: avoid_print
    print('RECORDED: ${r.durationMs} ms, ${await file.length()} bytes, word at ${word.audioMs}');
    expect(await file.length(), greaterThan(1000));
    expect(word.audioId, r.id);
    expect(word.audioMs, greaterThan(3000));

    // The bar closes; a finger tap on the word offers to play it.
    await t.tap(find.byTooltip('Close audio'));
    await settle(t, 20); // a hand is ignored right after the pen
    await t.tapAt(mid + const Offset(40, 20), kind: PointerDeviceKind.touch);
    await settle(t, 3);
    await t.tap(find.textContaining('Play 00:'));
    for (var i = 0; i < 30 && c.playingWord == null; i++) {
      await settle(t, 1);
    }
    expect(c.playingWord, isNotNull, reason: 'nothing played');

    // Played to the end, it can be played again.
    for (var i = 0; i < 200 && find.byTooltip('Pause').evaluate().isNotEmpty; i++) {
      await settle(t, 1);
    }
    expect(find.byTooltip('Play'), findsOneWidget, reason: 'did not stop at the end');
    await t.tapAt(mid + const Offset(40, 20), kind: PointerDeviceKind.touch);
    for (var i = 0; i < 30 && c.playingWord == null; i++) {
      await settle(t, 1);
    }
    expect(c.playingWord, isNotNull, reason: 'did not play a second time');
    // ignore: avoid_print
    print('PLAYBACK: ok');
    await t.tap(find.byTooltip('Close audio'));
    await settle(t, 5);
    await t.pumpWidget(const SizedBox());
    await settle(t, 5);
  }, timeout: const Timeout(Duration(minutes: 5)));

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
