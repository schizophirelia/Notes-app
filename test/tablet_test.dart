import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:study_app/canvas/notebook_controller.dart';
import 'package:study_app/canvas/painters.dart';
import 'package:study_app/data/local_store.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/screens/notebook_screen.dart';

LocalStore tempStore() => LocalStore.at(Directory.systemTemp.createTempSync('tab'));

Future<void> openNotebook(WidgetTester tester, Notebook nb) async {
  // Lenovo Tab P12 in landscape: 2944 x 1840 at 2.2x.
  tester.view.physicalSize = const Size(2944, 1840);
  tester.view.devicePixelRatio = 2.2;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(home: NotebookScreen(notebook: nb, store: tempStore())));
  await tester.pumpAndSettle();
}

Future<void> drag(WidgetTester tester, Offset from, PointerDeviceKind kind, {int buttons = kPrimaryButton}) async {
  final g = await tester.startGesture(from, kind: kind, buttons: buttons);
  for (var i = 1; i <= 6; i++) {
    await g.moveTo(from + Offset(i * 18.0, i * 3.0));
  }
  await g.up();
  await tester.pump();
}

void main() {
  testWidgets('palm rejection: after the pen is used, a resting hand does not draw', (tester) async {
    final nb = Notebook(title: 'Palm');
    await openNotebook(tester, nb);
    final mid = tester.getCenter(find.byType(NotebookScreen));

    await drag(tester, mid, PointerDeviceKind.stylus);
    expect(nb.pages.first.strokes.length, 1);

    // A palm right after writing: ignored completely.
    await drag(tester, mid + const Offset(0, 120), PointerDeviceKind.touch);
    expect(nb.pages.first.strokes.length, 1);

    // Later, a finger only scrolls (pen-only switched on by itself)...
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 500)));
    await drag(tester, mid + const Offset(0, 120), PointerDeviceKind.touch);
    expect(nb.pages.first.strokes.length, 1);

    // ...until the person turns finger drawing back on.
    await tester.tap(find.byTooltip('Stylus only: fingers pan'));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 500)));
    await drag(tester, mid + const Offset(0, 200), PointerDeviceKind.touch);
    expect(nb.pages.first.strokes.length, 2);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('holding the pen side button erases', (tester) async {
    final nb = Notebook(title: 'Button');
    await openNotebook(tester, nb);
    final mid = tester.getCenter(find.byType(NotebookScreen));
    await drag(tester, mid, PointerDeviceKind.stylus);
    expect(nb.pages.first.strokes.length, 1);
    await drag(tester, mid + const Offset(-10, 0), PointerDeviceKind.stylus,
        buttons: kPrimaryButton | kPrimaryStylusButton);
    expect(nb.pages.first.strokes, isEmpty);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('drawing a stroke does not rebuild the rest of the screen', (tester) async {
    final nb = Notebook(title: 'Smooth');
    await openNotebook(tester, nb);
    final mid = tester.getCenter(find.byType(NotebookScreen));
    final state = tester.state(find.byType(NotebookScreen));
    final c = (state as dynamic).c as NotebookController;
    var rebuilds = 0;
    c.addListener(() => rebuilds++);
    final g = await tester.startGesture(mid, kind: PointerDeviceKind.stylus);
    final before = rebuilds;
    for (var i = 1; i <= 30; i++) {
      await g.moveTo(mid + Offset(i * 6.0, i * 2.0));
      await tester.pump();
    }
    expect(rebuilds - before, 0, reason: 'pen points should only repaint the ink overlay');
    expect(c.liveStroke!.points.length, greaterThan(20));
    await g.up();
    await tester.pump(const Duration(seconds: 5));
  });

  test('finished ink only repaints when something changed', () {
    final strokes = [
      Stroke(points: [const InkPoint(0, 0, .5), const InkPoint(10, 10, .5), const InkPoint(20, 5, .5)], color: 0xFF111111, width: 3),
    ];
    final a = InkPainter(strokes: strokes, selection: const {}, version: 4);
    expect(a.shouldRepaint(InkPainter(strokes: strokes, selection: const {}, version: 4)), isFalse);
    expect(a.shouldRepaint(InkPainter(strokes: strokes, selection: const {}, version: 5)), isTrue);
    expect(a.shouldRepaint(InkPainter(strokes: strokes, selection: {strokes.first.id}, version: 4)), isTrue);
  });

  test('room to write pushes content down and splits a worksheet', () {
    final c = NotebookController(Notebook(title: 'x'), tempStore());
    c.page.images.add(ImageItem(file: 'w.jpg', x: 0, y: 0, width: 800, height: 1000));
    c.page.texts.add(TextBlock(x: 10, y: 700, text: 'below'));
    final h = c.page.height;
    c.insertSpaceAt(500);
    expect(c.page.images.length, 2);
    expect(c.page.texts.single.y, 1020);
    expect(c.page.height, h + 320);
    c.undo();
    expect(c.page.images.length, 1);
  });
}
