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

    // Later, a finger only scrolls (pen only is the default)...
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1600)));
    await drag(tester, mid + const Offset(0, 120), PointerDeviceKind.touch);
    expect(nb.pages.first.strokes.length, 1);

    // ...until the person turns finger drawing on.
    await tester.tap(find.byTooltip('Pen only: fingers scroll and zoom'));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1600)));
    await drag(tester, mid + const Offset(0, 200), PointerDeviceKind.touch);
    expect(nb.pages.first.strokes.length, 2);

    // Even then, the side of a hand (a big contact) never draws.
    final palm = await tester.createGesture(kind: PointerDeviceKind.touch, pointer: 99);
    await palm.downWithCustomEvent(
        mid + const Offset(0, 300),
        PointerDownEvent(
            position: mid + const Offset(0, 300), kind: PointerDeviceKind.touch, pointer: 99, radiusMajor: 160));
    await palm.moveBy(const Offset(80, 0));
    await palm.up();
    await tester.pump();
    expect(nb.pages.first.strokes.length, 2);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('a hand already on the glass stops moving the page when the pen comes down', (tester) async {
    final nb = Notebook(title: 'Hand first');
    await openNotebook(tester, nb);
    final mid = tester.getCenter(find.byType(NotebookScreen));
    final state = tester.state(find.byType(NotebookScreen));
    final c = (state as dynamic).c as NotebookController;
    expect(c.stylusOnly, isTrue);

    final page = find.byKey(ValueKey(nb.pages.first.id));
    final top = tester.getTopLeft(page);
    final hand = await tester.startGesture(mid + const Offset(100, 200), kind: PointerDeviceKind.touch, pointer: 7);
    await hand.moveBy(const Offset(0, -30));
    await tester.pump();
    expect(tester.getTopLeft(page), isNot(top), reason: 'before the pen, the hand scrolls');
    final pen = await tester.startGesture(mid, kind: PointerDeviceKind.stylus, pointer: 8);
    await tester.pump();
    // It was the hand holding the pen: the page goes back to where it was.
    expect(tester.getTopLeft(find.byKey(ValueKey(nb.pages.first.id))), top);
    for (var i = 1; i <= 6; i++) {
      await hand.moveBy(const Offset(0, -40));
      await pen.moveBy(const Offset(18, 3));
      await tester.pump();
    }
    expect(tester.getTopLeft(find.byKey(ValueKey(nb.pages.first.id))), top);
    await pen.up();
    await hand.up();
    await tester.pump();
    expect(nb.pages.first.strokes.length, 1);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('a hand that lands before the pen hovers is undone; the other hand still scrolls', (tester) async {
    final nb = Notebook(title: 'Hands');
    await openNotebook(tester, nb);
    final mid = tester.getCenter(find.byType(NotebookScreen));
    final page = find.byKey(ValueKey(nb.pages.first.id));
    await drag(tester, mid, PointerDeviceKind.stylus); // the app now knows there is a pen
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1600)));
    final top = tester.getTopLeft(page);

    // The writing hand (wider than a fingertip) lands by the pen's spot and
    // slides a little...
    var at = mid + const Offset(60, 160);
    await tester.sendEventToBinding(
        PointerDownEvent(position: at, kind: PointerDeviceKind.touch, pointer: 30, radiusMajor: 30));
    for (var i = 0; i < 2; i++) {
      at += const Offset(0, -20);
      await tester.sendEventToBinding(PointerMoveEvent(
          position: at, delta: const Offset(0, -20), kind: PointerDeviceKind.touch, pointer: 30, radiusMajor: 30));
    }
    await tester.pump();
    expect(tester.getTopLeft(page), isNot(top));
    // ...then the pen hovers just above the glass: that was a palm.
    final pen = TestPointer(31, PointerDeviceKind.stylus);
    await tester.sendEventToBinding(pen.hover(mid + const Offset(10, 10)));
    await tester.pump();
    expect(tester.getTopLeft(page), top);
    at += const Offset(0, -60);
    await tester.sendEventToBinding(PointerMoveEvent(
        position: at, delta: const Offset(0, -60), kind: PointerDeviceKind.touch, pointer: 30, radiusMajor: 30));
    await tester.pump();
    expect(tester.getTopLeft(page), top, reason: 'and it stays ignored');
    await tester.sendEventToBinding(PointerUpEvent(position: at, kind: PointerDeviceKind.touch, pointer: 30));

    // A fingertip right beside the hovering pen scrolls at once: no pause
    // between writing and scrolling.
    await tester.sendEventToBinding(pen.hover(mid + const Offset(12, 12)));
    final tip = await tester.startGesture(mid + const Offset(80, 120), kind: PointerDeviceKind.touch, pointer: 33);
    await tip.moveBy(const Offset(0, -30));
    await tip.moveBy(const Offset(0, -30));
    await tester.pump();
    expect(tester.getTopLeft(page).dy, lessThan(top.dy - 30));
    await tip.up();
    await tester.pumpAndSettle();
    final top2 = tester.getTopLeft(page);

    // Right after writing, a finger far from the pen (the other hand) scrolls.
    final other = await tester.startGesture(mid + const Offset(-600, 0), kind: PointerDeviceKind.touch, pointer: 32);
    for (var i = 0; i < 4; i++) {
      await other.moveBy(const Offset(0, -30));
    }
    await tester.pump();
    expect(tester.getTopLeft(page).dy, lessThan(top2.dy - 60));
    await other.up();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('a touch that flattens out into a palm stops and puts the page back', (tester) async {
    final nb = Notebook(title: 'Flatten');
    await openNotebook(tester, nb);
    final mid = tester.getCenter(find.byType(NotebookScreen));
    final page = find.byKey(ValueKey(nb.pages.first.id));
    final top = tester.getTopLeft(page);
    Future<void> send(PointerEvent e) => tester.sendEventToBinding(e);
    await send(PointerDownEvent(position: mid, kind: PointerDeviceKind.touch, pointer: 40, radiusMajor: 12));
    var at = mid;
    Future<void> move(double radius) async {
      at += const Offset(0, -25);
      await send(PointerMoveEvent(
          position: at, delta: const Offset(0, -25), kind: PointerDeviceKind.touch, pointer: 40, radiusMajor: radius));
    }

    for (var i = 0; i < 3; i++) {
      await move(12);
    }
    await tester.pump();
    expect(tester.getTopLeft(page), isNot(top));
    await move(90);
    await tester.pump();
    expect(tester.getTopLeft(page), top);
    await send(PointerUpEvent(position: at, kind: PointerDeviceKind.touch, pointer: 40));
    await tester.pumpAndSettle();
  });

  testWidgets('two-finger tap undoes, three-finger tap redoes (when turned on)', (tester) async {
    final nb = Notebook(title: 'Taps');
    await openNotebook(tester, nb);
    final mid = tester.getCenter(find.byType(NotebookScreen));
    final c = (tester.state(find.byType(NotebookScreen)) as dynamic).c as NotebookController;
    await drag(tester, mid, PointerDeviceKind.stylus);
    expect(nb.pages.first.strokes.length, 1);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1600)));
    await tester.pump(); // let saved pen settings finish loading
    if (!c.tapGestures) c.toggleTapGestures(); // off by default

    Future<void> tap(int fingers) async {
      final gs = [
        for (var i = 0; i < fingers; i++)
          await tester.startGesture(mid + Offset(i * 60.0, 200), kind: PointerDeviceKind.touch, pointer: 20 + i)
      ];
      for (final g in gs) {
        await g.up();
      }
      await tester.pump();
    }

    await tap(2);
    expect(nb.pages.first.strokes, isEmpty);
    expect(find.text('Undo'), findsOneWidget);
    await tap(3);
    expect(nb.pages.first.strokes.length, 1);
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
      Stroke(
          points: [const InkPoint(0, 0, .5), const InkPoint(10, 10, .5), const InkPoint(20, 5, .5)],
          color: 0xFF111111,
          width: 3),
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
