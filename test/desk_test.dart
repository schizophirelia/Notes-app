import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:study_app/data/backup.dart';
import 'package:study_app/data/local_store.dart';
import 'package:study_app/desk/desk_controller.dart';
import 'package:study_app/desk/desk_layout.dart';
import 'package:study_app/desk/desk_painter.dart';
import 'package:study_app/desk/desk_screen.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/screens/library_screen.dart';
import 'package:study_app/screens/notebook_screen.dart';
import 'package:study_app/theme.dart';

LocalStore tempStore() => LocalStore.at(Directory.systemTemp.createTempSync('desk'));

NotebookMeta meta(String id, {String? folder}) =>
    NotebookMeta(id: id, title: id, folderId: folder, design: NotebookDesign(), updatedAt: DateTime(2026));

Future<void> real(WidgetTester tester, [int rounds = 12]) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<DeskController> openDesk(WidgetTester tester, LocalStore store, {void Function(NotebookMeta)? onOpen}) async {
  tester.view.physicalSize = const Size(2560, 1600);
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: DeskScreen(store: store, onOpen: (m) async => onOpen?.call(m), examBadge: (_) => null)));
  final c = tester.state<DeskScreenState>(find.byType(DeskScreen)).c;
  for (var i = 0; i < 8000 && !c.loaded; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1)));
    await tester.pump(const Duration(milliseconds: 1));
  }
  await real(tester, 4);
  return c;
}

void expectNoOverlaps(DeskLayout d) {
  for (final (i, a) in d.items.indexed) {
    for (final b in d.items.skip(i + 1)) {
      expect(a.fullRect.overlaps(b.fullRect), isFalse, reason: '${a.id} lies on ${b.id}');
    }
  }
  for (final (i, a) in d.mats.indexed) {
    for (final b in d.mats.skip(i + 1)) {
      expect(a.rect.overlaps(b.rect), isFalse, reason: '${a.folderId} lies on ${b.folderId}');
    }
  }
}

void main() {
  group('layout', () {
    final sem = Folder(id: 'sem', name: 'Semester 1');
    final bio = Folder(id: 'bio', name: 'Biology', parentId: 'sem');
    final phy = Folder(id: 'phy', name: 'Physics');

    test('everything gets a place, folders as mats, nothing overlapping', () {
      final books = [
        for (var i = 0; i < 7; i++) meta('loose$i'),
        for (var i = 0; i < 23; i++) meta('bio$i', folder: 'bio'),
        for (var i = 0; i < 3; i++) meta('phy$i', folder: 'phy'),
        meta('lost', folder: 'a folder that is gone'),
      ];
      final d = DeskLayout();
      expect(d.update(books, [sem, bio, phy]), isTrue);
      expect(d.items.length, books.length);
      expect(d.mats.map((m) => m.folderId), unorderedEquals(['bio', 'phy'])); // no mat for an empty folder
      expectNoOverlaps(d);
      for (final m in d.mats) {
        expect(d.on(m).map((i) => i.folderId).toSet(), {m.folderId});
      }
      expect(d.update(books, [sem, bio, phy]), isFalse); // settled
    });

    test('new notebooks find a gap and nothing else moves unless a mat has to grow', () {
      final books = [for (var i = 0; i < 4; i++) meta('phy$i', folder: 'phy'), meta('a'), meta('b')];
      final d = DeskLayout()..update(books, [phy, sem, bio]);
      final a = d.items.firstWhere((i) => i.id == 'a')..pos = const Offset(5000, -900);
      for (var i = 0; i < 30; i++) {
        books.add(meta('new$i', folder: ['phy', 'bio', null][i % 3]));
        expect(d.update(books, [phy, sem, bio]), isTrue);
        expectNoOverlaps(d);
      }
      expect(a.pos, const Offset(5000, -900));
    });

    test('trashed notebooks go; one moved to another folder goes to its mat', () {
      final books = [meta('x', folder: 'phy'), meta('y', folder: 'phy'), meta('z', folder: 'bio')];
      final d = DeskLayout()..update(books, [phy, bio]);
      books
        ..removeAt(1)
        ..first.folderId = 'bio';
      expect(d.update(books, [phy, bio]), isTrue);
      expect(d.items.map((i) => i.id), unorderedEquals(['x', 'z']));
      expect(d.mats.single.folderId, 'bio');
      expect(d.on(d.mats.single).length, 2);
    });

    test('is the same after saving, and a damaged file starts afresh', () {
      final d = DeskLayout()..update([meta('x', folder: 'phy'), meta('y')], [phy]);
      d
        ..cameraCentre = const Offset(10, 20)
        ..cameraScale = 0.7;
      expect(DeskLayout.fromJson(d.toJson()).toJson(), d.toJson());
      expect(DeskLayout.fromJson({'items': 5}).items, isEmpty);
    });
  });

  testWidgets('drag moves the desk, holding moves a notebook, tapping opens it', (tester) async {
    final store = tempStore();
    await tester.runAsync(() async {
      for (final t in ['One', 'Two', 'Three']) {
        await store.save(Notebook(id: t, title: t));
      }
    });
    NotebookMeta? opened;
    final c = await openDesk(tester, store, onOpen: (m) => opened = m);
    expect(c.layout.items.length, 3);
    DeskItem item(String id) => c.layout.items.firstWhere((i) => i.id == id);
    Offset at(String id) => c.toScreen(item(id).rect.center);

    // A finger dragged across a notebook moves the desk, not the notebook.
    final before = item('One').pos, camera = c.centre;
    await tester.dragFrom(at('One'), const Offset(-120, 40));
    await tester.pumpAndSettle();
    expect(item('One').pos, before);
    expect(c.centre.dx, greaterThan(camera.dx));

    // Held, it comes along, and is saved where it is put down.
    final from = item('One').pos;
    final g = await tester.startGesture(at('One'));
    await tester.pump(const Duration(milliseconds: 350));
    await g.moveBy(const Offset(60, 90));
    await tester.pump();
    await g.up();
    await real(tester, 4);
    final moved = item('One').pos - from;
    expect(moved.dx, closeTo(60 / c.scale, 0.5));
    expect(moved.dy, closeTo(90 / c.scale, 0.5));
    // On the disk, that is: a slow one can take a moment.
    var off = double.infinity;
    for (var i = 0; i < 400 && off > 0.2; i++) {
      await real(tester, 1);
      final saved =
          DeskLayout.fromJson(await tester.runAsync<Map<String, dynamic>?>(LocalStore.at(store.base).loadDesk));
      off = ((saved.items.where((i) => i.id == 'One').firstOrNull?.pos ?? Offset.infinite) - item('One').pos).distance;
    }
    expect(off, lessThan(0.2));

    // The pen drags it straight away.
    final penFrom = item('Two').pos;
    final pen = await tester.startGesture(at('Two'), kind: PointerDeviceKind.stylus);
    for (var i = 0; i < 6; i++) {
      await pen.moveBy(const Offset(12, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await pen.up();
    await tester.pumpAndSettle();
    expect((item('Two').pos - penFrom).dx, closeTo(72 / c.scale, 0.5));

    // Pinching zooms around the fingers.
    final mid = at('Three'), under = c.toDesk(mid), scale = c.scale;
    final a = await tester.startGesture(mid - const Offset(40, 0), pointer: 7);
    final b = await tester.startGesture(mid + const Offset(40, 0), pointer: 8);
    for (var i = 0; i < 10; i++) {
      await a.moveBy(const Offset(-8, 0));
      await b.moveBy(const Offset(8, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await a.up();
    await b.up();
    await tester.pumpAndSettle();
    expect(c.scale, greaterThan(scale * 1.5));
    expect((c.toDesk(mid) - under).distance, lessThan(12));

    await tester.tapAt(at('Three'));
    await real(tester, 3);
    expect(opened?.title, 'Three');
    expect(tester.takeException(), isNull);
  });

  testWidgets('a mat moves with what lies on it; tidying can be undone', (tester) async {
    final store = tempStore();
    final f = Folder(name: 'Physics');
    await tester.runAsync(() async {
      await store.saveFolders([f]);
      for (final t in ['Slopes', 'Springs']) {
        await store.save(Notebook(id: t, title: t, folderId: f.id));
      }
    });
    final c = await openDesk(tester, store);
    final mat = c.layout.mats.single;
    final was = {for (final i in c.layout.items) i.id: i.pos};
    final g = await tester.startGesture(c.toScreen(mat.rect.topLeft + const Offset(100, 12)));
    await tester.pump(const Duration(milliseconds: 350));
    await g.moveBy(const Offset(50, 30));
    await tester.pump();
    await g.up();
    await real(tester, 3);
    for (final i in c.layout.items) {
      expect((i.pos - was[i.id]!).dx, closeTo(50 / c.scale, 0.5));
    }
    final arranged = {for (final i in c.layout.items) i.id: i.pos};

    await tester.tap(find.byTooltip('Tidy up the desk'));
    await real(tester, 24);
    expect(c.layout.items.first.pos, was[c.layout.items.first.id]);
    await tester.tap(find.text('Undo'));
    await real(tester, 24);
    for (final i in c.layout.items) {
      expect((i.pos - arranged[i.id]!).distance, lessThan(0.2));
    }
    // The library itself was never touched.
    final list = (await tester.runAsync(store.listNotebooks))!;
    expect(list.map((m) => m.folderId).toSet(), {f.id});
  });

  testWidgets('finding dims the rest; the desk and its camera are kept', (tester) async {
    final store = tempStore();
    await tester.runAsync(() async {
      for (var i = 0; i < 12; i++) {
        await store.save(Notebook(id: 'n$i', title: i == 5 ? 'Waves' : 'Note $i'));
      }
    });
    final c = await openDesk(tester, store);
    await tester.enterText(find.byType(TextField), 'wav');
    await real(tester, 14);
    expect(c.matches, {'n5'});
    expect(c.visible.contains(c.layout.items.firstWhere((i) => i.id == 'n5').rect.center), isTrue);
    final centre = c.centre, scale = c.scale;

    await tester.pumpWidget(const SizedBox());
    await real(tester, 4);
    final again = await openDesk(tester, store);
    expect((again.centre - centre).distance, lessThan(0.5));
    expect(again.scale, closeTo(scale, 0.001));
  });

  test('coming back to the desk before it is on the disk finds the newest', () async {
    final store = tempStore();
    await store.saveDesk({'v': 1});
    final saving = store.saveDesk({'v': 2});
    expect(await store.loadDesk(), {'v': 2});
    await saving;
    expect(await LocalStore.at(store.base).loadDesk(), {'v': 2});
  });

  testWidgets('up close a notebook shows its first page, unless it is locked', (tester) async {
    final store = tempStore();
    await tester.runAsync(() async {
      await store.save(Notebook(id: 'open', title: 'Open'));
      await store.save(Notebook(id: 'locked', title: 'Locked', lockHash: 'x'));
    });
    final c = await openDesk(tester, store);
    for (final id in ['open', 'locked']) {
      c.flyTo(c.layout.items.firstWhere((i) => i.id == id).rect, most: 5);
      await real(tester, 40);
      expect(c.sprites.ready(id), contains(greaterThanOrEqualTo(800)), reason: id);
    }
    // The page is white paper; the locked one still shows its dark cover.
    Future<Color> pixel(String id) async {
      final item = c.layout.items.firstWhere((i) => i.id == id);
      c.flyTo(item.rect, most: 5);
      await real(tester, 40);
      final rec = ui.PictureRecorder();
      DeskPainter(c, pal: Palette.light, pixelRatio: 2).paint(Canvas(rec), c.view);
      final img = rec.endRecording().toImageSync(c.view.width.round(), c.view.height.round());
      final bytes = (await tester.runAsync(() => img.toByteData()))!;
      final p = c.toScreen(item.pos + const Offset(40, 8));
      final o = (p.dy.round() * img.width + p.dx.round()) * 4;
      return Color.fromARGB(255, bytes.getUint8(o), bytes.getUint8(o + 1), bytes.getUint8(o + 2));
    }

    expect((await pixel('open')).computeLuminance(), greaterThan(0.8));
    expect((await pixel('locked')).computeLuminance(), lessThan(0.2));
  });

  testWidgets('opens from the library sidebar, and notebooks open from it', (tester) async {
    final store = tempStore();
    await tester.runAsync(() => store.save(Notebook(id: 'n', title: 'Waves')));
    tester.view.physicalSize = const Size(2560, 1600);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(theme: AppTheme.light(), home: LibraryScreen(store: store)));
    await real(tester);
    await tester.tap(find.text('Desk'));
    await real(tester);
    final c = tester.state<DeskScreenState>(find.byType(DeskScreen)).c;
    await tester.tapAt(c.toScreen(c.layout.items.single.rect.center));
    await real(tester);
    expect(find.byType(NotebookScreen), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await real(tester, 3);
  });

  testWidgets('300 notebooks: a frame takes a small part of its time while zooming', (tester) async {
    final store = tempStore();
    final folders = [for (var i = 0; i < 12; i++) Folder(id: 'f$i', name: 'Subject $i')];
    await tester.runAsync(() async {
      await store.saveFolders(folders);
      await Future.wait([
        for (var i = 0; i < 300; i++)
          store.save(Notebook(
              id: 'n$i',
              title: 'Notebook number $i',
              folderId: 'f${i % 12}',
              design: NotebookDesign(coverPattern: 'linen')))
      ]);
    });
    final c = await openDesk(tester, store);
    expect(c.layout.items.length, 300);
    c.showAll();
    await real(tester, 40);
    final painter = DeskPainter(c, pal: Palette.light, pixelRatio: 2);
    final times = <int>[], onScreen = <int>[];
    for (var i = 0; i < 240; i++) {
      c.zoomPan(const Offset(600, 400), const Offset(3, 1), i < 120 ? 1.03 : 1 / 1.03);
      if (i % 40 == 0) onScreen.add(c.layout.items.where((x) => x.rect.overlaps(c.visible)).length);
      final w = Stopwatch()..start();
      final rec = ui.PictureRecorder();
      painter.paint(Canvas(rec), const Size(1280, 800));
      rec.endRecording().dispose();
      times.add(w.elapsedMicroseconds);
    }
    times.sort();
    debugPrint(
        'desk frame: median ${times[120]} us, 95% ${times[228]} us, worst ${times.last} us; on screen $onScreen');
    expect(times[228], lessThan(8000));
  });

  test('the desk is part of a backup', () async {
    final a = tempStore(), b = tempStore();
    await a.save(Notebook(title: 'x'));
    await a.saveDesk({'v': 1, 'items': [], 'mats': []});
    await Backup(b).restore(await Backup(a).create());
    expect(await b.loadDesk(), isNotNull);
  });
}
