import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:study_app/canvas/notebook_controller.dart';
import 'package:study_app/canvas/painters.dart';
import 'package:study_app/canvas/smoothing.dart';
import 'package:study_app/data/local_store.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/screens/library_screen.dart';
import 'package:study_app/screens/lock.dart';
import 'package:study_app/services/launch_actions.dart';
import 'package:study_app/study/flashcards.dart';
import 'package:study_app/study/study_timer.dart';

Stroke wobbly(Offset a, double len, {int n = 40}) => Stroke(
      points: [
        for (var i = 0; i <= n; i++) InkPoint(a.dx + len * i / n, a.dy + (i.isEven ? 3 : -3), 0.5),
      ],
      color: 0xFF111111,
      width: 3,
    );

LocalStore tempStore() => LocalStore.at(Directory.systemTemp.createTempSync('r2'));

void main() {
  test('smoothing evens out wobbles and keeps the ends', () {
    final s = wobbly(const Offset(10, 100), 300);
    final out = smoothInk(s.points, 2);
    expect(out.first.offset, s.points.first.offset);
    expect(out.last.offset, s.points.last.offset);
    final mid = out.sublist(3, out.length - 3);
    expect(mid.every((p) => (p.y - 100).abs() < 1.5), isTrue);
    expect(smoothInk(s.points, 0), same(s.points));
  });

  test('pen style, thickness and colour change written ink', () {
    final c = NotebookController(Notebook(title: 'x'), tempStore());
    c.page.strokes.add(wobbly(const Offset(10, 10), 100));
    c.selection = {c.page.strokes.first.id};
    c.setPenStyle(StrokeTool.fountain);
    expect(c.page.strokes.first.tool, StrokeTool.fountain);
    c.scaleSelectionWidth(2);
    expect(c.page.strokes.first.width, 6);
    c.setWidth(8);
    expect(c.page.strokes.first.width, 8);
    c.undo();
    expect(c.page.strokes.first.width, 6);
    c.selection = {c.page.strokes.first.id};
    c.recolorSelection(0xFF1E4FD8);
    expect(c.page.strokes.first.color, 0xFF1E4FD8);
    // presets remember the pen type
    expect(PenPreset.fromJson(const PenPreset(false, 1, 2, StrokeTool.pencil).toJson()).style, StrokeTool.pencil);
  });

  test('text boxes: size, bold, bullet points, rotation survive saving', () {
    final c = NotebookController(Notebook(title: 'x'), tempStore());
    final t = TextBlock(x: 10, y: 10, text: 'one\ntwo');
    c.page.texts.add(t);
    c.selection = {t.id};
    c.formatText(sizeBy: 4, toggleBold: true, toggleBullets: true, rotateBy: 15);
    expect(t.fontSize, 26);
    expect(t.bold, isTrue);
    expect(t.text, '• one\n• two');
    expect(t.bullets, isTrue);
    final back = TextBlock.fromJson(t.toJson());
    expect((back.bold, back.rotation, back.fontSize), (true, 15.0, 26.0));
    c.formatText(toggleBullets: true);
    expect(t.text, 'one\ntwo');
  });

  test('handwriting turns into a text box; undo brings the ink back', () async {
    final c = NotebookController(Notebook(title: 'x'), tempStore());
    c.page.strokes.addAll([wobbly(const Offset(10, 100), 200), wobbly(const Offset(10, 200), 200)]);
    c.selection = {for (final s in c.page.strokes) s.id};
    final text = await c.convertSelectionToText((line) async => 'line');
    expect(text, 'line\nline');
    expect(c.page.strokes, isEmpty);
    expect(c.page.texts.single.text, 'line\nline');
    c.undo();
    expect(c.page.strokes.length, 2);
  });

  test('trash keeps notebooks 30 days, restore brings them back', () async {
    final store = tempStore();
    final nb = Notebook(title: 'Old');
    await store.save(nb);
    var list = await store.listNotebooks();
    await store.trash(list.single);
    list = await store.listNotebooks();
    expect(list.single.deletedAt, isNotNull);
    await store.restore(list.single);
    expect((await store.listNotebooks()).single.deletedAt, isNull);
    await store.trash((await store.listNotebooks()).single);
    list = await store.listNotebooks();
    expect(await store.emptyOldTrash(list, now: DateTime.now().add(const Duration(days: 10))), 0);
    expect(await store.emptyOldTrash(list, now: DateTime.now().add(const Duration(days: 31))), 1);
    expect(await store.listNotebooks(), isEmpty);
  });

  test('tags, PIN lock and exam date are saved with the notebook', () async {
    final store = tempStore();
    final nb = Notebook(title: 'Bio');
    await store.save(nb);
    final m = (await store.listNotebooks()).single
      ..tags = ['Exam']
      ..lockHash = hashPin(nb.id, '1234')
      ..examDate = DateTime(2027, 1, 20);
    await store.saveMeta(m);
    final again = (await store.listNotebooks()).single;
    expect(again.tags, ['Exam']);
    expect(again.locked, isTrue);
    expect(again.lockHash, hashPin(nb.id, '1234'));
    expect(again.lockHash == hashPin(nb.id, '0000'), isFalse);
    expect(again.examDate, DateTime(2027, 1, 20));
    expect(examCountdown(DateTime(2027, 1, 20), now: DateTime(2027, 1, 8, 15)), 'Exam in 12 days');
    expect(examCountdown(DateTime(2027, 1, 20), now: DateTime(2027, 1, 19)), 'Exam tomorrow');
    expect(examCountdown(DateTime(2027, 1, 20), now: DateTime(2027, 1, 21)), isNull);
  });

  test('study timer logs focus minutes and switches to a break', () {
    final nb = Notebook(title: 'x');
    var saves = 0;
    final t = StudyTimer(nb, onLogged: () => saves++, focusMinutes: 2, breakMinutes: 1);
    for (var i = 0; i < 120; i++) {
      t.tick();
    }
    expect(t.todayMinutes, 2);
    expect(saves, 2);
    expect(t.onBreak, isTrue);
    for (var i = 0; i < 60; i++) {
      t.tick();
    }
    expect(t.todayMinutes, 2); // breaks don't count
    expect(t.onBreak, isFalse);
    expect(t.sessionsDone, 1);
    expect(StudyTimer.hours(135), '2 h 15 min');
    t.dispose();
  });

  test('tapping a to-do box ticks it instead of drawing a dot', () {
    final nb = Notebook(title: 'x', design: NotebookDesign(paper: PaperStyle.todo));
    final c = NotebookController(nb, tempStore());
    final box = checkboxRects(PaperStyle.todo, Size(c.page.width, c.page.height)).first;
    c.beginStroke(box.center, 0.5);
    c.endStroke();
    expect(c.page.strokes, isEmpty);
    expect(c.page.checked, {0});
    expect(NotePage.fromJson(c.page.toJson()).checked, {0});
    c.beginStroke(box.center, 0.5);
    c.endStroke();
    expect(c.page.checked, isEmpty);
  });

  test('washi tape is decoration, not a flashcard', () {
    final nb = Notebook(title: 'x');
    nb.pages.first.tapes.addAll([
      Tape(rect: const Rect.fromLTWH(100, 100, 200, 40)),
      Tape(rect: const Rect.fromLTWH(100, 300, 200, 40), pattern: 'dots'),
    ]);
    expect(buildDeck(nb).length, 1);
    final c = NotebookController(nb, tempStore());
    c.toggleTape(nb.pages.first.tapes.last.id);
    expect(c.revealedTapes, isEmpty);
    expect(Tape.fromJson(nb.pages.first.tapes.last.toJson()).pattern, 'dots');
  });

  test('dark paper shows black ink light, coloured ink unchanged', () {
    expect(isDarkPaper(0xFF23262D), isTrue);
    expect(isDarkPaper(0xFFFFFFFF), isFalse);
    expect(inkOn(0xFF23262D, 0xFF111111), 0xFFEEF0F4);
    expect(inkOn(0xFF23262D, 0xFF1E88E5), 0xFF1E88E5);
    expect(inkOn(0xFFFFFFFF, 0xFF111111), 0xFF111111);
  });

  test('a whiteboard grows when you write near its edge', () {
    final nb = Notebook(title: 'Board', whiteboard: true, pages: [NotePage(width: 2400, height: 1800)]);
    final c = NotebookController(nb, tempStore());
    c.beginStroke(const Offset(2300, 900), 0.5);
    c.extendStroke(const Offset(2350, 950), 0.5);
    c.endStroke();
    expect(c.page.width, 3600);
    expect(c.page.height, 1800);
    expect(Notebook.fromJson(nb.toJson()).whiteboard, isTrue);
  });

  test('copy and paste work across notebooks, pictures included', () async {
    final store = tempStore();
    final a = Notebook(title: 'A'), b = Notebook(title: 'B');
    final file = await store.addAsset(a.id, Uint8List.fromList([1, 2, 3]), 'png');
    a.pages.first.images.add(ImageItem(file: file, x: 0, y: 0, width: 50, height: 50, locked: false));
    final ca = NotebookController(a, store), cb = NotebookController(b, store);
    ca.selection = {a.pages.first.images.first.id};
    ca.copySelection();
    cb.paste();
    expect(b.pages.first.images.length, 1);
    expect(store.assetFile(b.id, file).existsSync(), isTrue);
  });

  test('launch actions from Android are understood', () {
    expect(LaunchAction.parse('quickNote'), isA<QuickNote>());
    expect((LaunchAction.parse('pdf:/x/y.pdf') as IncomingPdf).path, '/x/y.pdf');
    expect(LaunchAction.parse(null), isNull);
  });

  test('view modes lay pages out differently', () {
    final c = NotebookController(Notebook(title: 'x'), tempStore());
    c.setViewMode(ViewMode.book);
    expect(c.viewMode, ViewMode.book);
  });
}
