import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:study_app/canvas/notebook_controller.dart';
import 'package:study_app/data/local_store.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/screens/notebook_screen.dart';
import 'package:study_app/screens/history_sheet.dart';
import 'package:study_app/screens/tool_panels.dart';
import 'package:study_app/services/language.dart';
import 'package:study_app/study/exams.dart';
import 'package:study_app/study/study_stats.dart';
import 'package:study_app/sync/drive_api.dart';
import 'package:study_app/sync/drive_sync.dart';

import 'fake_drive.dart';

LocalStore tempStore() => LocalStore.at(Directory.systemTemp.createTempSync('r4'));

Stroke line(Offset from, double length, {double y = 0}) => Stroke(points: [
      for (var i = 0; i <= 20; i++) InkPoint(from.dx + length * i / 20, from.dy + y, 0.5),
    ], color: 0xFF111111, width: 3);

Future<NotebookController> open(WidgetTester tester, Notebook nb, {Size size = const Size(2944, 1840)}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 2.2;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(home: NotebookScreen(notebook: nb, store: tempStore())));
  await tester.pumpAndSettle();
  await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
  await tester.pump();
  return (tester.state(find.byType(NotebookScreen)) as dynamic).c as NotebookController;
}

void main() {
  testWidgets('tapping the selected pen again pops up its settings; colours and size apply', (tester) async {
    final nb = Notebook(title: 'Panel');
    final c = await open(tester, nb);
    expect(find.byType(PenPanel), findsNothing);
    await tester.tap(find.byTooltip('Pen'));
    await tester.pumpAndSettle();
    expect(find.byType(PenPanel), findsOneWidget);
    expect(find.text('Fountain'), findsOneWidget);

    // 40 colours to pick from.
    final dots = find.descendant(of: find.byType(PenPanel), matching: find.byType(ColorGrid));
    expect(dots, findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Colour #e53935'));
    await tester.pump();
    expect(c.penColor, 0xFFE53935);
    expect(c.recentPenColors.first, 0xFFE53935);

    await tester.tap(find.text('Fountain'));
    await tester.pump();
    expect(c.penStyle, StrokeTool.fountain);
    await tester.tap(find.byTooltip('Size 8'));
    await tester.pump();
    expect(c.penWidth, 8);

    // Tapping outside closes it.
    await tester.tapAt(const Offset(30, 800));
    await tester.pumpAndSettle();
    expect(find.byType(PenPanel), findsNothing);

    // Holding the eraser opens its own settings.
    await tester.longPress(find.byTooltip('Eraser'));
    await tester.pumpAndSettle();
    expect(find.byType(EraserPanel), findsOneWidget);
    expect(c.tool, Tool.eraser);
    await tester.tap(find.text('Just what I rub'));
    await tester.pump();
    expect(c.eraseWhole, isFalse);
  });

  testWidgets('focus mode hides the top and bottom bars and comes back', (tester) async {
    final nb = Notebook(title: 'Focus');
    await open(tester, nb);
    expect(find.byType(AppBar), findsOneWidget);
    expect(find.text('New page'), findsOneWidget);

    await tester.tap(find.byTooltip('Focus: hide the top and bottom bars'));
    await tester.pumpAndSettle();
    expect(find.byType(AppBar), findsNothing);
    expect(find.text('New page'), findsNothing);
    // The pen bar is still there, now with undo.
    expect(find.byTooltip('Pen'), findsOneWidget);
    expect(find.byTooltip('Undo'), findsOneWidget);

    // Writing still works in focus mode.
    final mid = tester.getCenter(find.byType(NotebookScreen));
    final g = await tester.startGesture(mid, kind: PointerDeviceKind.stylus);
    for (var i = 1; i <= 6; i++) {
      await g.moveTo(mid + Offset(i * 18.0, i * 3.0));
    }
    await g.up();
    await tester.pump();
    expect(nb.pages.first.strokes.length, 1);

    await tester.tap(find.byTooltip('Show the top and bottom bars'));
    await tester.pumpAndSettle();
    expect(find.byType(AppBar), findsOneWidget);
    expect(find.text('New page'), findsOneWidget);
  });

  testWidgets('a finger scrolling down the page goes straight down, not side to side', (tester) async {
    final nb = Notebook(title: 'Scroll');
    await open(tester, nb);
    final page = find.byKey(ValueKey(nb.pages.first.id));
    final mid = tester.getCenter(find.byType(NotebookScreen));
    Future<void> pinch(double from, double to) async {
      final a = await tester.startGesture(mid - Offset(from, 0), kind: PointerDeviceKind.touch, pointer: 51);
      final b = await tester.startGesture(mid + Offset(from, 0), kind: PointerDeviceKind.touch, pointer: 52);
      for (var i = 1; i <= 8; i++) {
        final d = from + (to - from) * i / 8;
        await a.moveTo(mid - Offset(d, 0));
        await b.moveTo(mid + Offset(d, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await a.up();
      await b.up();
      await tester.pumpAndSettle();
    }

    await pinch(100, 250); // zoomed in, so the page could move sideways too
    final before = tester.getRect(page).topLeft;
    // A mostly-downward drag that wobbles left and right.
    final g = await tester.startGesture(mid, kind: PointerDeviceKind.touch, pointer: 53);
    for (var i = 1; i <= 12; i++) {
      await g.moveTo(mid + Offset(i.isEven ? 12 : -12, -i * 20.0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await g.up();
    await tester.pumpAndSettle();
    final after = tester.getRect(page).topLeft;
    expect(after.dy, lessThan(before.dy - 150)); // it scrolled
    expect((after.dx - before.dx).abs(), lessThan(14)); // without sliding sideways
  });

  testWidgets('you can zoom out past the page; too far springs back, and zoom in holds', (tester) async {
    final nb = Notebook(title: 'Zoom');
    await open(tester, nb);
    final page = find.byKey(ValueKey(nb.pages.first.id));
    final fitWidth = tester.getRect(page).width;
    final mid = tester.getCenter(find.byType(NotebookScreen));

    Future<void> pinch(double from, double to) async {
      final a = await tester.startGesture(mid - Offset(from, 0), kind: PointerDeviceKind.touch, pointer: 41);
      final b = await tester.startGesture(mid + Offset(from, 0), kind: PointerDeviceKind.touch, pointer: 42);
      for (var i = 1; i <= 8; i++) {
        final d = from + (to - from) * i / 8;
        await a.moveTo(mid - Offset(d, 0));
        await b.moveTo(mid + Offset(d, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await a.up();
      await b.up();
      await tester.pumpAndSettle();
    }

    await pinch(300, 150); // zoom out past the page: it stays small
    expect(tester.getRect(page).width, closeTo(fitWidth * 0.5, 4));
    // Zoomed out, the page can be dragged off-centre.
    final before = tester.getRect(page).center;
    final g = await tester.startGesture(mid, kind: PointerDeviceKind.touch, pointer: 43);
    for (var i = 1; i <= 6; i++) {
      await g.moveTo(mid + Offset(i * 20.0, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await g.up();
    await tester.pumpAndSettle();
    expect(tester.getRect(page).center.dx, greaterThan(before.dx + 60));

    await pinch(300, 30); // much too far: springs back to the limit
    expect(tester.getRect(page).width, closeTo(fitWidth * 0.3, 4));
    await pinch(60, 300); // zoom in
    await pinch(60, 300);
    expect(tester.getRect(page).width, greaterThan(fitWidth * 2));
  });

  test('the partial eraser cuts a stroke in two and undo brings it back', () {
    final c = NotebookController(Notebook(title: 'x'), tempStore());
    c.page.strokes.add(line(const Offset(100, 100), 200));
    c.setTool(Tool.eraser);
    c.setEraseWhole(false);
    c.setEraserRadius(6);
    c.eraseAt(const Offset(200, 100));
    c.endErase();
    expect(c.page.strokes.length, 2);
    final left = c.page.strokes.first.bounds, right = c.page.strokes.last.bounds;
    expect(left.right, lessThan(200));
    expect(right.left, greaterThan(200));
    c.undo();
    expect(c.page.strokes.length, 1);

    // The whole-stroke eraser still removes the lot.
    c.setEraseWhole(true);
    c.eraseAt(const Offset(200, 100));
    expect(c.page.strokes, isEmpty);
  });

  test('a whole page of handwriting becomes text boxes, one per line, where they were', () async {
    final c = NotebookController(Notebook(title: 'x'), tempStore());
    c.page.strokes.addAll([line(const Offset(50, 100), 300), line(const Offset(50, 300), 300)]);
    var n = 0;
    final lines = await c.convertPageToText((s) async => 'line ${++n}');
    expect(lines, 2);
    expect(c.page.strokes, isEmpty);
    expect(c.page.texts.map((t) => t.text), ['line 1', 'line 2']);
    expect(c.page.texts.first.y, lessThan(c.page.texts.last.y));
    c.undo();
    expect(c.page.strokes.length, 2);
    expect(c.page.texts, isEmpty);
  });

  test('streaks count days in a row, today not yet studied keeps the streak, subjects add up', () {
    final now = DateTime(2026, 12, 12, 15);
    final anatomy = Folder(name: 'Anatomy'), prac = Folder(name: 'Practicals');
    prac.parentId = anatomy.id;
    NotebookMeta nb(String? folder, Map<String, int> log) => NotebookMeta(
        id: newId(), title: 'x', folderId: folder, design: NotebookDesign(), updatedAt: now, studyLog: log);
    final s = StudyStats([
      nb(prac.id, {'2026-12-11': 30, '2026-12-10': 20, '2026-12-08': 10}),
      nb(null, {'2026-12-09': 5}),
    ], [
      anatomy,
      prac
    ], now: now);
    expect(s.todayMinutes, 0);
    expect(s.streak, 4); // 8, 9, 10, 11 (today not yet)
    expect(s.best, 4);
    expect(s.allTime['Anatomy'], 60);
    expect(s.week['Anatomy'], 60); // Monday 7 Dec onwards
    expect(s.lastDays(14).last.$2, 0);
    expect(formatMinutes(65), '1 h 05 min');
  });

  test('exam countdowns and a timed Google Calendar link', () async {
    final store = tempStore();
    final now = DateTime.now();
    await Exam.save(store, [
      Exam(subject: 'Anatomy', date: DateTime(now.year, now.month, now.day + 5), time: 9 * 60),
      Exam(subject: 'Old', date: DateTime(now.year, now.month, now.day - 3)),
    ]);
    final up = await Exam.upcoming(store);
    expect(up.map((e) => e.subject), ['Anatomy']);
    expect(up.single.countdown(), 'In 5 days');
    final link = googleCalendarLink(title: 'Anatomy exam', day: DateTime(2026, 12, 20), startMinute: 9 * 60);
    expect(link.host, 'calendar.google.com');
    expect(link.queryParameters['dates'], '20261220T090000/20261220T110000');
    expect(googleCalendarLink(title: 'x', day: DateTime(2026, 12, 20)).queryParameters['dates'], '20261220/20261221');
  });

  testWidgets('answer keys stay hidden until you show them', (tester) async {
    final nb = Notebook(title: 'Sheet');
    nb.answerKeys.add(AnswerKey(name: 'Key', pages: {nb.pages.first.id: 'key.png'}));
    final c = await open(tester, nb);
    expect(c.hasAnswers, isTrue);
    Finder overlay() => find.byWidgetPredicate(
        (w) => w is Image && w.image is FileImage && (w.image as FileImage).file.path.endsWith('key.png'));
    expect(overlay(), findsNothing);
    await tester.tap(find.byTooltip('Show the answers'));
    await tester.pump();
    expect(overlay(), findsOneWidget);
    await tester.tap(find.byTooltip('Hide the answers'));
    await tester.pump();
    expect(overlay(), findsNothing);
  });

  testWidgets('version history lists Drive versions and restores one as a copy', (tester) async {
    final drive = FakeDrive();
    final store = tempStore();
    final nb = Notebook(title: 'Bio');
    await tester.runAsync(() async {
      await store.save(nb);
      final api = DriveApi(drive.token, client: drive.client);
      await DriveSync(store, api).run();
      nb.title = 'Bio';
      nb.pages.add(NotePage());
      await store.save(nb);
      await DriveSync(store, api).run();
    });
    historyApi = () => DriveApi(drive.token, client: drive.client);
    historyAvailable = (_) async => true;
    tester.view.physicalSize = const Size(1600, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Notebook? restored;
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async => restored = await showVersionHistory(context, store, nb),
          child: const Text('go'),
        ),
      ),
    ));
    await tester.tap(find.text('go'));
    for (var i = 0; i < 20 && find.text('Restore as copy').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
    expect(find.text('Latest backup'), findsOneWidget);
    await tester.tap(find.text('Restore as copy'));
    for (var i = 0; i < 20 && restored == null; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
    expect(restored, isNotNull);
    expect(restored!.pages.length, 1); // the older version
    expect(restored!.id, isNot(nb.id));
    final all = await tester.runAsync(store.listNotebooks);
    expect(all!.length, 2);
  });
}
