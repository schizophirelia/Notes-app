import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:study_app/data/local_store.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/screens/notebook_screen.dart';

void main() {
  testWidgets('stylus draws, lasso selects, text tool types, undo works', (tester) async {
    tester.view.physicalSize = const Size(1600, 2200);
    tester.view.devicePixelRatio = 1;
    final dir = Directory.systemTemp.createTempSync('nb');
    final store = LocalStore.at(dir);
    final nb = Notebook(title: 'Test');
    await tester.pumpWidget(MaterialApp(home: NotebookScreen(notebook: nb, store: store)));
    await tester.pumpAndSettle();

    final canvas = tester.getRect(find.byType(NotebookScreen));
    final start = canvas.topLeft + const Offset(300, 400);

    // Pen only by default: a finger scrolls and leaves no ink...
    final f0 = await tester.startGesture(start + const Offset(0, 200), kind: PointerDeviceKind.touch);
    await f0.moveBy(const Offset(100, 0));
    await f0.moveBy(const Offset(100, 0));
    await f0.up();
    await tester.pump();
    expect(nb.pages.first.strokes, isEmpty);
    await tester.pump(const Duration(milliseconds: 300));
    // ...and shows no "pen only" message.
    expect(find.byType(SnackBar), findsNothing);
    await tester.tap(find.byTooltip('Pen only: fingers scroll and zoom'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Fingers draw too'), findsOneWidget);
    final f = await tester.startGesture(start + const Offset(0, 200), kind: PointerDeviceKind.touch);
    await f.moveBy(const Offset(100, 0));
    await f.moveBy(const Offset(100, 0));
    await f.up();
    await tester.pump();
    expect(nb.pages.first.strokes.length, 1);

    // Stylus stroke
    final g = await tester.startGesture(start, kind: PointerDeviceKind.stylus);
    for (var i = 1; i <= 10; i++) {
      await g.moveTo(start + Offset(i * 20.0, i * 5.0));
    }
    await g.up();
    await tester.pump();
    expect(nb.pages.first.strokes.length, 2);

    // Lasso around the first stroke
    await tester.tap(find.byTooltip('Lasso select'));
    await tester.pump();
    final l = await tester.startGesture(start + const Offset(-30, -30), kind: PointerDeviceKind.stylus);
    for (final o in const [Offset(260, -30), Offset(260, 90), Offset(-30, 90), Offset(-30, -30)]) {
      await l.moveTo(start + o);
    }
    await l.up();
    await tester.pump();
    expect(find.text('1 selected'), findsOneWidget);
    await tester.tap(find.byTooltip('Delete selection'));
    await tester.pump();
    expect(nb.pages.first.strokes.length, 1);

    // Undo the delete
    await tester.tap(find.byTooltip('Undo'));
    await tester.pump();
    expect(nb.pages.first.strokes.length, 2);

    // Keyboard text
    await tester.tap(find.byTooltip('Type text'));
    await tester.pump();
    await tester.tapAt(start + const Offset(0, 500), kind: PointerDeviceKind.stylus);
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'Mitochondria');
    await tester.pump();
    expect(nb.pages.first.texts.single.text, 'Mitochondria');

    // Save to disk and reload
    await tester.binding.runAsync(() async {
      await store.save(nb);
      final again = await store.listNotebooks();
      expect(again.single.pageCount, 1);
      final loaded = await store.loadNotebook(nb.id);
      expect(loaded!.pages.first.strokes.length, 2);
    });
  });

  testWidgets('scrolling with a finger in stylus-only mode, then drawing lands on page 2', (tester) async {
    tester.view.physicalSize = const Size(1600, 2200);
    tester.view.devicePixelRatio = 1;
    final store = LocalStore.at(Directory.systemTemp.createTempSync('nb'));
    final nb = Notebook(title: 'Long');
    nb.pages.addAll([NotePage(), NotePage()]);
    await tester.pumpWidget(MaterialApp(home: NotebookScreen(notebook: nb, store: store)));
    await tester.pumpAndSettle();

    expect(find.byTooltip('Pen only: fingers scroll and zoom'), findsOneWidget);
    final centre = tester.getCenter(find.byType(NotebookScreen));

    // Finger drag up by ~one page: scrolls, does not draw.
    final f = await tester.startGesture(centre + const Offset(0, 600), kind: PointerDeviceKind.touch);
    for (var i = 0; i < 20; i++) {
      await f.moveBy(const Offset(0, -80));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await f.up();
    await tester.pumpAndSettle();
    expect(nb.pages.every((p) => p.strokes.isEmpty), isTrue);
    expect(find.textContaining('Page 2 of 3'), findsOneWidget);

    final g = await tester.startGesture(centre, kind: PointerDeviceKind.stylus);
    await g.moveBy(const Offset(60, 10));
    await g.moveBy(const Offset(60, 10));
    await g.up();
    await tester.pump();
    expect(nb.pages[1].strokes.length, 1);
  });

  testWidgets('toolbar collapses into a movable ball with pen, highlighter and eraser', (tester) async {
    tester.view.physicalSize = const Size(1600, 2200);
    tester.view.devicePixelRatio = 1;
    final store = LocalStore.at(Directory.systemTemp.createTempSync('nb'));
    final nb = Notebook(title: 'Ball');
    await tester.pumpWidget(MaterialApp(home: NotebookScreen(notebook: nb, store: store)));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Collapse toolbar'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Lasso select'), findsNothing);
    expect(find.byTooltip('Highlighter'), findsOneWidget);
    expect(find.byTooltip('Expand toolbar'), findsOneWidget);

    await tester.tap(find.byTooltip('Eraser'));
    await tester.pump();
    final before = tester.getTopLeft(find.byTooltip('Eraser'));
    await tester.drag(find.byTooltip('Expand toolbar'), const Offset(-700, 400));
    await tester.pumpAndSettle();
    final after = tester.getTopLeft(find.byTooltip('Eraser'));
    expect(after.dx, lessThan(before.dx - 500));
    expect(after.dy, greaterThan(before.dy + 300));

    // Drawing still works with the ball out of the way.
    await tester.tap(find.byTooltip('Pen'));
    await tester.pump();
    final start = tester.getTopLeft(find.byType(NotebookScreen)) + const Offset(400, 600);
    final g = await tester.startGesture(start, kind: PointerDeviceKind.stylus);
    await g.moveBy(const Offset(80, 10));
    await g.moveBy(const Offset(80, 10));
    await g.up();
    await tester.pump();
    expect(nb.pages.first.strokes.length, 1);

    await tester.tap(find.byTooltip('Expand toolbar'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Lasso select'), findsOneWidget);
  });
}
