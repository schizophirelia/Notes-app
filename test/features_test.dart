import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:study_app/audio/audio_controller.dart';
import 'package:study_app/audio/audio_service.dart';
import 'package:study_app/canvas/notebook_controller.dart';
import 'package:study_app/canvas/shapes.dart';
import 'package:study_app/data/backup.dart';
import 'package:study_app/data/local_store.dart';
import 'package:study_app/export/pdf_export.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/screens/notebook_screen.dart';
import 'package:study_app/screens/study_screen.dart';
import 'package:study_app/search/handwriting.dart';
import 'package:study_app/study/flashcards.dart';

class FakeAudio implements AudioService {
  final pos = StreamController<int>.broadcast();
  final playCtl = StreamController<bool>.broadcast();
  String? recordingTo;
  (String, int)? played;

  @override
  Future<bool> hasPermission() async => true;
  @override
  Future<void> startRecording(String path) async => recordingTo = path;
  @override
  Future<void> stopRecording() async {}
  @override
  Future<void> play(String path, {int fromMs = 0}) async => played = (path, fromMs);
  @override
  Future<void> pause() async {}
  @override
  Future<void> resume() async {}
  @override
  Future<void> seek(int ms) async {}
  @override
  Stream<int> get positionMs => pos.stream;
  @override
  Stream<bool> get playing => playCtl.stream;
  @override
  Future<void> dispose() async {}
}

class FakeRecognizer extends InkRecognizer {
  @override
  Future<String> recognize(List<Stroke> line) async => 'mitochondria ${line.length}';
}

Stroke line(Offset a, Offset b, {int n = 12}) => Stroke(
      points: [for (var i = 0; i <= n; i++) InkPoint(a.dx + (b.dx - a.dx) * i / n, a.dy + (b.dy - a.dy) * i / n, 0.5)],
      color: 0xFF111111,
      width: 3,
    );

void main() {
  group('shape snapping', () {
    test('a wobbly circle becomes a circle', () {
      final r = math.Random(1);
      final pts = [
        for (var i = 0; i <= 40; i++)
          Offset(200 + (100 + r.nextDouble() * 6) * math.cos(i / 40 * 2 * math.pi),
              200 + (100 + r.nextDouble() * 6) * math.sin(i / 40 * 2 * math.pi))
      ];
      final out = recognizeShape(pts)!;
      final c = out.reduce((a, b) => a + b) / out.length.toDouble();
      final radii = out.map((p) => (p - c).distance);
      expect(radii.reduce(math.max) - radii.reduce(math.min), lessThan(4));
    });

    test('a shaky line becomes straight, a box becomes a rectangle', () {
      final shaky = [for (var i = 0; i <= 20; i++) Offset(i * 15.0, (i.isEven ? 2.0 : -2.0))];
      final l = recognizeShape(shaky)!;
      expect(l.every((p) => p.dy.abs() < 0.01 || (p.dy - l.first.dy).abs() < 3), isTrue);
      expect(l.first, shaky.first);
      expect(l.last, shaky.last);

      final box = <Offset>[
        for (var i = 0; i < 10; i++) Offset(i * 30.0, 1),
        for (var i = 0; i < 6; i++) Offset(300, i * 30.0 - 1),
        for (var i = 0; i < 10; i++) Offset(300 - i * 30.0, 181),
        for (var i = 0; i < 7; i++) Offset(2, 180 - i * 30.0),
      ];
      final rect = recognizeShape(box)!;
      final xs = rect.map((p) => p.dx).toSet(), ys = rect.map((p) => p.dy).toSet();
      expect(xs.reduce(math.min), 0);
      expect(ys.reduce(math.max), 181);
    });

    test('a scribble is left alone', () {
      final r = math.Random(3);
      final pts = [for (var i = 0; i < 40; i++) Offset(r.nextDouble() * 300, r.nextDouble() * 300)];
      expect(recognizeShape(pts), isNull);
    });
  });

  group('controller', () {
    late NotebookController c;
    setUp(() {
      final dir = Directory.systemTemp.createTempSync('ctl');
      final nb = Notebook(title: 'T');
      nb.pages.add(NotePage());
      nb.pages.first.strokes.add(line(const Offset(100, 100), const Offset(200, 100)));
      c = NotebookController(nb, LocalStore.at(dir));
      c.tool = Tool.lasso;
      c.selection = {nb.pages.first.strokes.first.id};
    });

    test('copy, paste, duplicate, move to page and resize', () {
      c.copySelection();
      c.clearSelection();
      c.paste();
      expect(c.page.strokes.length, 2);
      expect(c.page.strokes.last.points.first.x, 130);

      c.duplicateSelection();
      expect(c.page.strokes.length, 3);

      c.moveSelectionToPage(1);
      expect(c.pageIndex, 1);
      expect(c.notebook.pages[0].strokes.length, 2);
      expect(c.notebook.pages[1].strokes.length, 1);

      final before = c.selectionBounds!;
      c.beginResize();
      c.resizeTo(before.topLeft + (before.bottomRight - before.topLeft) * 2);
      c.endResize();
      expect(c.selectionBounds!.width, closeTo(before.width * 2, 6));
      c.undo();
      expect(c.selectionBounds?.width ?? before.width, closeTo(before.width, 1));
    });

    test('tapes, bookmarks, titles and duplicate pages', () {
      c.dragTape(const Offset(50, 50), const Offset(300, 90));
      c.endTape();
      final t = c.page.tapes.single;
      expect(c.tapeAt(const Offset(100, 70))?.id, t.id);
      c.toggleTape(t.id);
      expect(c.revealedTapes, contains(t.id));
      c.setAllTapes(false);
      expect(c.revealedTapes, isEmpty);

      c.toggleBookmark(0);
      c.setPageTitle(0, '  Cells  ');
      expect(c.notebook.pages[0].bookmarked, isTrue);
      expect(c.notebook.pages[0].title, 'Cells');
      c.duplicatePageAt(0);
      expect(c.notebook.pages.length, 3);
      expect(c.notebook.pages[1].title, 'Cells');
      expect(c.notebook.pages[1].strokes.first.id, isNot(c.notebook.pages[0].strokes.first.id));
    });

    test('custom colours and saved pens', () {
      c.tool = Tool.pen;
      c.addCustomColor(0xFF00FF88);
      expect(c.penColor, 0xFF00FF88);
      expect(c.customColors.first, 0xFF00FF88);
      c.savePreset();
      c.penColor = 0xFF111111;
      c.usePreset(c.presets.single);
      expect(c.penColor, 0xFF00FF88);
    });

    test('ruler guide keeps the stroke on the edge', () {
      c.tool = Tool.pen;
      c.beginStroke(const Offset(10, 52), 0.5, guide: (const Offset(0, 50), const Offset(500, 50)));
      c.extendStroke(const Offset(100, 70), 0.5);
      c.extendStroke(const Offset(200, 30), 0.5);
      c.endStroke();
      expect(c.page.strokes.last.points.every((p) => p.y == 50), isTrue);
    });
  });

  test('flashcard deck and spaced repetition', () {
    final p = NotePage(paper: PaperStyle.flashcards);
    final cell = flashcardCells(p).first;
    p.strokes.add(line(cell.topLeft + const Offset(30, 40), cell.topLeft + const Offset(120, 40)));
    p.tapes.add(Tape(rect: const Rect.fromLTWH(100, 900, 200, 40)));
    final nb = Notebook(title: 'Cards', pages: [p]);
    final deck = buildDeck(nb);
    expect(deck.length, 2);
    final now = DateTime(2026, 1, 1);
    var s = schedule(null, Grade.good, now: now);
    expect(s.intervalDays, 1);
    s = schedule(s, Grade.good, now: now);
    expect(s.intervalDays, 3);
    s = schedule(s, Grade.easy, now: now);
    expect(s.intervalDays, greaterThan(7));
    expect(schedule(s, Grade.again, now: now).due, now.add(const Duration(minutes: 1)));
    nb.cards[deck.first.key] = s;
    expect(isDue(nb, deck.first, now: now), isFalse);
    expect(isDue(nb, deck.last, now: now), isTrue);
  });

  test('handwriting is read line by line and found by search', () async {
    final p = NotePage()
      ..strokes.addAll([
        line(const Offset(100, 100), const Offset(150, 100)),
        line(const Offset(170, 102), const Offset(220, 98)),
        line(const Offset(100, 300), const Offset(200, 300)),
      ]);
    final nb = Notebook(title: 'Bio', pages: [p]);
    expect(groupLines(p.strokes).length, 2);
    expect(await indexHandwriting(nb, FakeRecognizer()), isTrue);
    expect(p.inkLines.map((l) => l.text), ['mitochondria 2', 'mitochondria 1']);
    expect(await indexHandwriting(nb, FakeRecognizer()), isFalse); // unchanged ink
    final hits = searchNotebook(nb, 'MITO');
    expect(hits.length, 2);
    expect(hits.first.rect, isNotNull);
    expect(nb.meta.searchText, contains('mitochondria 2'));
  });

  testWidgets('PDF export and backup round trip', (tester) async {
    await tester.runAsync(() async {
      final dir = Directory.systemTemp.createTempSync('exp');
      final store = LocalStore.at(dir);
      await store.root.create(recursive: true);
      final nb = Notebook(title: 'Physics / unit 2');
      nb.pages.first.strokes.add(line(const Offset(100, 100), const Offset(400, 300)));
      nb.pages.first.texts.add(TextBlock(x: 100, y: 400, text: 'F = ma'));
      nb.pages.first.stickers.add(Sticker(kind: 'label', value: 'Exam!', x: 500, y: 100, size: 40));
      nb.pages.add(NotePage(paper: PaperStyle.grid));
      await store.save(nb);

      final pdf = await PdfExporter.build(nb, assetsDir: store.assetsDir(nb.id).path, scale: 0.5);
      expect(String.fromCharCodes(pdf.take(5)), '%PDF-');
      expect(PdfExporter.fileName(nb.title), 'Physics  unit 2.pdf');

      final zip = await Backup(store).create();
      final other = LocalStore.at(Directory.systemTemp.createTempSync('restore'));
      await other.root.create(recursive: true);
      expect(await Backup(other).restore(zip), 1);
      final back = await other.loadNotebook(nb.id);
      expect(back!.pages.length, 2);
      expect(back.pages.first.stickers.single.value, 'Exam!');
      await expectLater(Backup(other).restore(pdf), throwsA(anything));
    });
  });

  test('audio: strokes written while recording play from their moment', () async {
    final fake = FakeAudio();
    final dir = Directory.systemTemp.createTempSync('aud');
    final store = LocalStore.at(dir);
    final nb = Notebook(title: 'Lecture');
    final c = NotebookController(nb, store);
    final a = AudioController(c, fake, store.assetsDir(nb.id).path);
    await a.startRecording();
    expect(fake.recordingTo, endsWith('.m4a'));
    c.beginStroke(const Offset(10, 10), 0.5);
    c.extendStroke(const Offset(60, 10), 0.5);
    c.endStroke();
    await a.stopRecording();
    final s = nb.pages.first.strokes.single;
    expect(s.audioId, nb.recordings.single.id);
    await a.playMoment(c.inkMomentAt(s.points.first.offset)!);
    expect(fake.played!.$1, endsWith(nb.recordings.single.file));
    await a.delete(nb.recordings.single);
    expect(s.audioId, isNull);
    a.dispose();
    c.dispose();
  });

  testWidgets('tape tool, sidebar and study screen', (tester) async {
    tester.view.physicalSize = const Size(1600, 2200);
    tester.view.devicePixelRatio = 1;
    audioServiceFactory = FakeAudio.new;
    inkRecognizerFactory = () => null;
    final dir = Directory.systemTemp.createTempSync('ui');
    final store = LocalStore.at(dir);
    final nb = Notebook(title: 'Study');
    nb.pages.add(NotePage(title: 'Chapter 2'));
    await tester.pumpWidget(MaterialApp(home: NotebookScreen(notebook: nb, store: store)));
    await tester.pump();

    final origin = tester.getRect(find.byType(NotebookScreen)).topLeft;
    await tester.tap(find.byTooltip('Revision tape'));
    await tester.pump();
    final g = await tester.startGesture(origin + const Offset(300, 400), kind: PointerDeviceKind.stylus);
    await g.moveTo(origin + const Offset(500, 420));
    await g.moveTo(origin + const Offset(700, 440));
    await g.up();
    await tester.pump();
    final tape = nb.pages.first.tapes.single;
    await tester.tapAt(origin + const Offset(500, 425), kind: PointerDeviceKind.stylus);
    await tester.pump();
    // Tapping toggles: the controller isn't exposed, so check via study deck instead.
    expect(buildDeck(nb).single.tapeId, tape.id);

    await tester.tap(find.byTooltip('Pages'));
    await tester.pumpAndSettle();
    expect(find.text('2 pages'), findsOneWidget);
    await tester.tap(find.byTooltip('Outline'));
    await tester.pump();
    expect(find.text('Chapter 2'), findsWidgets);

    await tester.tap(find.byTooltip('Study: 1 due of 1'));
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
    expect(find.byType(StudyScreen), findsOneWidget);
    await tester.tap(find.text('Show answer'));
    await tester.pump();
    await tester.tap(find.text('Good'));
    await tester.pump();
    expect(find.text('All caught up!'), findsOneWidget);
    expect(nb.cards['tape:${tape.id}']!.intervalDays, 1);
  });
}
