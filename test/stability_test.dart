import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show MaterialApp;
import 'package:study_app/canvas/notebook_controller.dart';
import 'package:study_app/data/local_store.dart';
import 'package:study_app/export/page_renderer.dart';
import 'package:study_app/export/pdf_export.dart';
import 'package:study_app/import/importer.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/screens/notebook_screen.dart';
import 'package:study_app/sync/drive_api.dart';
import 'package:study_app/sync/drive_sync.dart';

import 'fake_drive.dart';

Stroke line(double y, {int points = 20}) => Stroke(
    points: [for (var i = 0; i < points; i++) InkPoint(100 + i * 10.123456, y, 0.5)], color: 0xFF111111, width: 3);

/// Thick enough to be read and written off the UI thread.
Notebook thick() =>
    Notebook(title: 'Thick')..pages.first.strokes.addAll([for (var i = 0; i < 400; i++) line(i * 3.0, points: 40)]);

void main() {
  late LocalStore store;
  setUp(() => store = LocalStore.at(Directory.systemTemp.createTempSync('stable')));

  File file(Notebook nb) => File('${store.notebookDir(nb.id).path}/notebook.json');

  group('saving', () {
    test('a damaged notebook opens from the version before it', () async {
      final nb = Notebook(title: 'Bio')..pages.first.strokes.add(line(10));
      await store.save(nb);
      nb.pages.first.strokes.add(line(20));
      await store.save(nb);
      file(nb).writeAsStringSync('{"id": "cut off');
      expect((await store.loadNotebook(nb.id))!.pages.first.strokes.length, 1);
      file(nb).deleteSync();
      expect((await store.loadNotebook(nb.id))!.pages.first.strokes.length, 1);
    });

    test('a damaged summary is built again instead of hiding the notebook', () async {
      final nb = Notebook(title: 'Bio');
      await store.save(nb);
      File('${store.notebookDir(nb.id).path}/meta.json').writeAsStringSync('');
      expect((await store.listNotebooks()).single.title, 'Bio');
    });

    test('damaged folders and settings fall back to the version before', () async {
      await store.saveFolders([Folder(name: 'A')]);
      await store.saveFolders([Folder(name: 'A'), Folder(name: 'B')]);
      File('${store.base.path}/folders.json').writeAsStringSync('[{');
      expect((await store.loadFolders()).map((f) => f.name), ['A']);
    });

    test('when saves overlap, the newest one stays', () async {
      final nb = thick();
      final jobs = <Future<void>>[];
      for (var i = 0; i < 6; i++) {
        nb.title = 'v$i';
        if (i == 5) nb.pages.first.strokes.clear(); // small, so it finishes first
        jobs.add(store.save(nb));
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      await Future.wait(jobs);
      final back = (await store.loadNotebook(nb.id))!;
      expect((back.title, back.pages.first.strokes.length), ('v5', 0));
      expect(store.notebookDir(nb.id).listSync().where((f) => f.path.endsWith('.tmp')), isEmpty);
    });

    test('settings changed from two places at once are both kept', () async {
      await Future.wait([
        for (var i = 0; i < 10; i++) store.updatePrefs((p) => p['k$i'] = i),
      ]);
      final again = await LocalStore.at(store.base).loadPrefs();
      expect(again.length, 10);
    });

    test('a thick notebook comes back the same, ready to save', () async {
      final nb = thick();
      final before = nb.toJsonText();
      await store.save(nb, touch: false);
      expect(file(nb).lengthSync(), greaterThan(200 << 10));
      final back = (await store.loadNotebook(nb.id))!;
      expect(back.toJsonText(), before);
      expect(jsonDecode(before), back.toJson());
      final s = back.pages.first.strokes.first;
      expect(identical(s.toJsonText(), s.toJsonText()), isTrue);
      s.color = 0xFFD32F2F;
      expect(jsonDecode(s.toJsonText())['color'], 0xFFD32F2F);
    });

    test('a bad pen reading does not stop the notebook from saving', () async {
      final nb = Notebook(title: 'x')
        ..pages.first.strokes.add(
            Stroke(points: const [InkPoint(double.nan, 1, 0.5), InkPoint(2, double.infinity, 1)], color: 1, width: 1));
      await store.save(nb);
      expect((await store.loadNotebook(nb.id))!.pages.first.strokes.single.points.length, 2);
    });
  });

  group('an open notebook', () {
    test('closing without changes keeps the file and marks it as used', () async {
      final nb = Notebook(title: 'x');
      await store.save(nb);
      final text = file(nb).readAsStringSync();
      final was = (await store.listNotebooks()).single.updatedAt;
      await Future<void>.delayed(const Duration(milliseconds: 5));
      NotebookController((await store.loadNotebook(nb.id))!, store).dispose();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(file(nb).readAsStringSync(), text);
      expect((await store.listNotebooks()).single.updatedAt.isAfter(was), isTrue);
    });

    test('changes are saved on closing, and work that finishes later too', () async {
      final nb = Notebook(title: 'x');
      final c = NotebookController(nb, store);
      c.page.strokes.add(line(5));
      c.changed();
      c.dispose();
      expect((await store.loadNotebook(nb.id))!.pages.first.strokes.length, 1);
      c.insertPages([NotePage()]); // an import that was still running
      expect((await store.loadNotebook(nb.id))!.pages.length, 2);
    });

    test('opened twice, it stays marked as open until both are closed', () {
      final nb = Notebook(title: 'x');
      final a = NotebookController(nb, store), b = NotebookController(nb, store);
      b.dispose();
      expect(NotebookController.openNotebooks, contains(nb.id));
      expect(NotebookController.live[nb.id], a);
      a.dispose();
      expect(NotebookController.openNotebooks, isNot(contains(nb.id)));
    });

    test('a save that fails is reported once and works again later', () async {
      final c = NotebookController(Notebook(title: 'x'), store);
      final blocked = File(store.root.path)..writeAsStringSync('in the way');
      final errors = <Object>[];
      c.onSaveFailed = errors.add;
      c.changed();
      await c.saveIfChanged();
      await c.saveIfChanged();
      expect(errors.length, 1);
      blocked.deleteSync();
      await c.saveIfChanged();
      expect(await store.loadNotebook(c.notebook.id), isNotNull);
      c.dispose();
    });

    test('resizing a selection scales it and leaves other ink untouched', () {
      final c = NotebookController(Notebook(title: 'x'), store);
      final a = line(100), other = line(500);
      c.page.strokes.addAll([a, other]);
      final kept = other.points;
      c.selection = {a.id};
      final box = c.selectionBounds!;
      c.beginResize();
      for (final f in [1.3, 1.7, 2.0]) {
        c.resizeTo(box.topLeft + (box.bottomRight - box.topLeft) * f);
      }
      c.endResize();
      expect(a.width, closeTo(6, 1e-9));
      expect(a.points.last.x - a.points.first.x, closeTo(2 * 19 * 10.123456, 1e-6));
      expect(identical(c.page.strokes[1], other) && identical(other.points, kept), isTrue);
      c.undo();
      expect(c.page.strokes.first.width, 3);
      expect(c.page.strokes.first.points.first.x, 100);
      c.dispose();
    });

    test('handwriting read while you turned the page lands on its own page', () async {
      final c = NotebookController(Notebook(title: 'x', pages: [NotePage(), NotePage()]), store);
      final s = line(100);
      c.page.strokes.add(s);
      c.selection = {s.id};
      await c.convertSelectionToText((_) async {
        c.goToPage(1);
        return 'hello';
      });
      expect(c.notebook.pages[0].texts.single.text, 'hello');
      expect(c.notebook.pages[0].strokes, isEmpty);
      expect(c.notebook.pages[1].texts, isEmpty);
      c.dispose();
    });
  });

  testWidgets('touching the page right after pages disappear does not fail', (tester) async {
    tester.view.physicalSize = const Size(1600, 2200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final nb = Notebook(title: 'x', pages: [for (var i = 0; i < 4; i++) NotePage()]);
    await tester.pumpWidget(MaterialApp(home: NotebookScreen(notebook: nb, store: store)));
    await tester.pumpAndSettle();
    final c = NotebookController.live[nb.id]!;
    final at = tester.getCenter(find.byType(NotebookScreen));
    c.addPage();
    c.pageIndex = 4;
    final g = await tester.startGesture(at, kind: PointerDeviceKind.stylus); // no frame in between
    c.undo();
    await g.moveBy(const Offset(30, 0));
    await g.up();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    // Turning the tablet while another page is in view.
    c.goToPage(3);
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(2200, 1600);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  group('Drive', () {
    late FakeDrive drive;
    late DriveApi api;
    setUp(() {
      drive = FakeDrive();
      api = DriveApi(drive.token, client: drive.client);
    });

    test('syncing from a new, empty tablet keeps the backup', () async {
      final nb = Notebook(title: 'Only copy');
      await store.save(nb);
      await store.addAsset(nb.id, Uint8List.fromList([1, 2]), 'png');
      await DriveSync(store, api).run();
      final fresh = LocalStore.at(Directory.systemTemp.createTempSync('fresh'));
      final r = await DriveSync(fresh, api).run();
      expect(r.removed, 0);
      expect(drive.byKey('nb:${nb.id}'), isNotNull);
    });

    test('a notebook that can\'t be read here keeps its copy in Drive', () async {
      final nb = Notebook(title: 'Bio');
      await store.save(nb);
      await store.addAsset(nb.id, Uint8List.fromList([1, 2]), 'png');
      await DriveSync(store, api).run();
      file(nb).writeAsStringSync('x');
      File('${store.notebookDir(nb.id).path}/meta.json').writeAsStringSync('x');
      expect((await DriveSync(store, api).run()).removed, 0);
      await store.delete(nb.id);
      expect((await DriveSync(store, api).run()).removed, 2);
    });
  });

  testWidgets('a huge whiteboard and a long notebook can be exported', (tester) async {
    await tester.runAsync(() async {
      final board = NotePage(width: 30000, height: 20000);
      final img = await PageRenderer('').render(board);
      expect(img.width, 6000);
      img.dispose();
      final png = await PageRenderer('').renderArea(board, const Rect.fromLTWH(29000, 19000, 200, 100));
      final size = await Importer.imageSize(png!);
      expect(size, const Size(500, 250));
      final nb = Notebook(title: 'x', pages: [NotePage(), NotePage()])..pages.first.strokes.add(line(300));
      final pdf = await PdfExporter.build(nb, assetsDir: '');
      expect(latin1.decode(pdf.sublist(0, 5)), '%PDF-');
      File('/tmp/export_check.pdf').writeAsBytesSync(pdf);
    });
  });
}
