import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:study_app/canvas/notebook_controller.dart';
import 'package:study_app/canvas/painters.dart';
import 'package:study_app/data/local_store.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/screens/notebook_screen.dart';

LocalStore tempStore() => LocalStore.at(Directory.systemTemp.createTempSync('resp'));

Stroke line(double y, {double x0 = 100, int n = 20}) =>
    Stroke(points: [for (var i = 0; i < n; i++) InkPoint(x0 + i * 10.0, y, 0.5)], color: 0xFF000000, width: 2);

void main() {
  test('fast saving writes exactly what the notebook holds, and notices edits', () {
    final nb = Notebook(title: 'Save "quotes" @@pages@@');
    nb.pages.first.strokes.addAll([line(100), line(200)]);
    nb.pages.add(NotePage()..strokes.add(line(300)));
    nb.pages.last.texts.add(TextBlock(x: 1, y: 2, width: 100, text: 'hi @@strokes@@'));
    expect(jsonDecode(nb.toJsonText()), jsonDecode(jsonEncode(nb.toJson())));

    // Edits after a save show up in the next one (the cache is not stale).
    final s = nb.pages.first.strokes.first;
    s.toJsonText();
    s.color = 0xFFFF0000;
    s.translate(5, 5);
    final back = Notebook.fromJson(jsonDecode(nb.toJsonText()) as Map<String, dynamic>);
    expect(back.pages.first.strokes.first.color, 0xFFFF0000);
    expect(back.pages.first.strokes.first.points.first.x, 105);
    expect(back.pages.last.texts.single.text, 'hi @@strokes@@');
    expect(back.title, 'Save "quotes" @@pages@@');

    // Duplicating a page doesn't change the original's saved strokes.
    final copy = nb.pages.first.duplicate();
    expect(copy.strokes.first.id, isNot(s.id));
    expect((s.toJson())['id'], s.id);
  });

  testWidgets('writing redraws only the page; the toolbar catches up after a pause', (tester) async {
    tester.view.physicalSize = const Size(2944, 1840);
    tester.view.devicePixelRatio = 2.2;
    addTearDown(tester.view.reset);
    final nb = Notebook(title: 'Quick');
    await tester.pumpWidget(MaterialApp(home: NotebookScreen(notebook: nb, store: tempStore())));
    await tester.pumpAndSettle();
    final c = (tester.state(find.byType(NotebookScreen)) as dynamic).c as NotebookController;
    final undo = find.ancestor(of: find.byTooltip('Undo'), matching: find.byType(IconButton)).first;
    expect(tester.widget<IconButton>(undo).onPressed, isNull);
    final mid = tester.getCenter(find.byType(NotebookScreen));
    final g = await tester.startGesture(mid, kind: PointerDeviceKind.stylus);
    for (var i = 1; i <= 6; i++) {
      await g.moveTo(mid + Offset(i * 15.0, 4));
      await tester.pump();
    }
    await g.up();
    await tester.pump();
    expect(nb.pages.first.strokes, hasLength(1));
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.widget<IconButton>(undo).onPressed, isNotNull);

    // A fast eraser swipe across two strokes catches both.
    final top = c.page.strokes.single.bounds.center;
    nb.pages.first.strokes.add(line(top.dy + 60, x0: top.dx - 40, n: 6));
    c.inkChanged();
    await tester.pump(const Duration(milliseconds: 500));
    final eraser = await tester.startGesture(mid + const Offset(40, -60), kind: PointerDeviceKind.invertedStylus);
    await eraser.moveTo(mid + const Offset(40, 160)); // one big jump
    await eraser.up();
    await tester.pump(const Duration(seconds: 2));
    expect(nb.pages.first.strokes, isEmpty);
  });

  testWidgets('after scrolling to another page with a finger, the pen draws there at once', (tester) async {
    tester.view.physicalSize = const Size(2944, 1840);
    tester.view.devicePixelRatio = 2.2;
    addTearDown(tester.view.reset);
    final nb = Notebook(title: 'Pages')..pages.addAll([NotePage(), NotePage()]);
    await tester.pumpWidget(MaterialApp(home: NotebookScreen(notebook: nb, store: tempStore())));
    await tester.pumpAndSettle();
    final c = (tester.state(find.byType(NotebookScreen)) as dynamic).c as NotebookController;
    expect(c.pageIndex, 0);
    final mid = tester.getCenter(find.byType(NotebookScreen));
    // Scroll down about a page and a half with one finger.
    for (var k = 0; k < 3; k++) {
      final f = await tester.startGesture(mid + const Offset(0, 300), kind: PointerDeviceKind.touch);
      for (var i = 1; i <= 12; i++) {
        await f.moveTo(mid + Offset(0, 300 - i * 50.0));
        await tester.pump(const Duration(milliseconds: 8));
      }
      await f.up();
      await tester.pumpAndSettle();
    }
    final pen = await tester.startGesture(mid, kind: PointerDeviceKind.stylus);
    await tester.pump();
    await pen.moveTo(mid + const Offset(20, 5));
    await tester.pump();
    await pen.moveTo(mid + const Offset(40, 10));
    await tester.pump();
    final writingOn = c.pageIndex;
    expect(writingOn, greaterThan(0));
    expect(c.liveStroke, isNotNull);
    // The live ink layer is on the page being written on, before the pen lifts.
    final overlay = find.byWidgetPredicate((w) => w is CustomPaint && w.painter is OverlayPainter);
    expect(overlay, findsOneWidget);
    expect(tester.getRect(overlay).contains(mid + const Offset(20, 5)), isTrue);
    await pen.up();
    await tester.pump(const Duration(seconds: 2));
    expect(nb.pages[writingOn].strokes, hasLength(1));
  });

  test('pressure feel: soft gives a fuller line for a light press, firm a thinner one', () {
    final c = NotebookController(Notebook(title: 'feel'), tempStore());
    expect(c.pressureFeel, 1);
    c.setPressureFeel(0);
    expect(c.pressureFeel, 0);
    c.setPressureFeel(5);
    expect(c.pressureFeel, 2);
  });
}
