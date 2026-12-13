import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:study_app/canvas/notebook_controller.dart';
import 'package:study_app/canvas/pen_history.dart';
import 'package:study_app/canvas/smoothing.dart';
import 'package:study_app/data/local_store.dart';
import 'package:study_app/import/importer.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/screens/inbox_sheet.dart';
import 'package:study_app/screens/library_screen.dart';
import 'package:study_app/screens/notebook_screen.dart';
import 'package:study_app/screens/tool_panels.dart';
import 'package:study_app/study/answer_keys.dart';
import 'package:study_app/sync/drive_api.dart';
import 'package:study_app/sync/drive_inbox.dart';

import 'fake_drive.dart';

final _png = Uint8List.fromList(const [
  137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, 0, 0, 0, 1, 0, 0, 0, 1, 8, 6, 0, 0, 0, 31, 21, 196, //
  137, 0, 0, 0, 13, 73, 68, 65, 84, 120, 156, 99, 248, 255, 255, 255, 127, 0, 9, 251, 3, 253, 5, 67, 69, 202, 0, 0, //
  0, 0, 73, 69, 78, 68, 174, 66, 96, 130,
]);

LocalStore tempStore() => LocalStore.at(Directory.systemTemp.createTempSync('keys'));

/// Renders "answer PDFs" as one picture per byte in the file.
void fakeRenderers() {
  Importer.testAnswerRenderer = (imp, id, path) async {
    final n = (await File(path).readAsBytes()).length;
    return [for (var i = 0; i < n; i++) await imp.store.addAsset(id, _png, 'png')];
  };
  Importer.testRenderer = (imp, id, path) async {
    final n = (await File(path).readAsBytes()).length;
    return [for (var i = 0; i < n; i++) imp.pageFor(await imp.store.addAsset(id, _png, 'png'), 600, 800)];
  };
}

class FakeSources extends AnswerKeySources {
  FakeSources(this.dir);
  final Directory dir;
  int pages = 2;
  String title = 'Answers v2';
  @override
  Future<({String path, String title})?> pickFile() async {
    final f = File('${dir.path}/$title.pdf')..writeAsBytesSync(List.filled(pages, 1));
    return (path: f.path, title: title);
  }

  @override
  Future<bool> driveReady(LocalStore store) async => false;
}

void main() {
  setUp(fakeRenderers);
  tearDown(() {
    Importer.testAnswerRenderer = null;
    Importer.testRenderer = null;
    answerKeySources = const AnswerKeySources();
  });

  test('old one-picture-per-page answers become a key of their own', () {
    final nb = Notebook(title: 'Old', pages: [NotePage(), NotePage()]);
    final j = nb.toJson();
    (j['pages'] as List)[0]['answers'] = 'a.png';
    (j['pages'] as List)[1]['answers'] = 'b.png';
    final back = Notebook.fromJson(j);
    expect(back.answerKeys, hasLength(1));
    expect(back.currentKey!.pages.values, ['a.png', 'b.png']);
    expect(back.pages.every((p) => p.answers == null), isTrue);
    expect(back.toJson()['pages'][0].containsKey('answers'), isFalse);
    final again = Notebook.fromJson(back.toJson());
    expect(again.answerKeys.single.id, back.answerKeys.single.id);
    expect(back.meta.answerKeys, 1);
  });

  test('attach, replace with a newer version, and remove a key', () async {
    final store = tempStore();
    final nb = Notebook(title: 'Sheet', pages: [NotePage(), NotePage()]);
    final pdf = File('${store.base.path}/k.pdf')..writeAsBytesSync([1, 1]);
    final keys = AnswerKeys(store);
    final k = await keys.attachPdf(nb, pdf.path, name: 'Key', driveId: 'd1', sourceModified: DateTime(2026, 12, 1));
    expect(nb.answerKeys, [k]);
    expect(nb.activeKey, k.id);
    expect(k.pages.keys, [nb.pages[0].id, nb.pages[1].id]);
    final firstPics = k.pages.values.toList();

    expect(AnswerKeys.isOutdated(k, DateTime(2026, 12, 1)), isFalse);
    expect(AnswerKeys.isOutdated(k, DateTime(2026, 12, 2)), isTrue);
    final k2 = await keys.attachPdf(nb, pdf.path, name: 'ignored', replace: k, sourceModified: DateTime(2026, 12, 2));
    expect(identical(k2, k), isTrue);
    expect(nb.answerKeys, hasLength(1));
    expect(k.name, 'Key');
    expect(k.pages.values, isNot(firstPics));
    for (final f in firstPics) {
      expect(store.assetFile(nb.id, f).existsSync(), isFalse); // old pictures cleaned up
    }

    final other = await keys.attachPdf(nb, pdf.path, name: 'Second');
    expect(nb.currentKey, other);
    await keys.remove(nb, other);
    expect(nb.currentKey, k);
    expect(AnswerKeys.fromDriveFile(nb, 'd1'), k);
  });

  testWidgets('the answers button shows keys; the panel attaches, switches, renames and removes them', (tester) async {
    tester.view.physicalSize = const Size(2944, 1840);
    tester.view.devicePixelRatio = 2.2;
    addTearDown(tester.view.reset);
    final store = tempStore();
    final sources = FakeSources(store.base);
    answerKeySources = sources;
    final nb = Notebook(title: 'Sheet', pages: [NotePage(), NotePage()]);
    final pic = await tester.runAsync(() => store.addAsset(nb.id, _png, 'png'));
    nb.answerKeys.add(AnswerKey(name: 'First key', pages: {nb.pages.first.id: pic!}));
    await tester.pumpWidget(MaterialApp(home: NotebookScreen(notebook: nb, store: store)));
    await tester.pumpAndSettle();
    final c = (tester.state(find.byType(NotebookScreen)) as dynamic).c as NotebookController;

    expect(find.text('Answers'), findsOneWidget);
    await tester.tap(find.byTooltip('Show the answers'));
    await tester.pump();
    expect(c.showAnswers, isTrue);
    expect(find.text('Answers on'), findsOneWidget);

    await tester.tap(find.byTooltip('Answer keys & principles'));
    await tester.pumpAndSettle();
    expect(find.byType(AnswerKeysPanel), findsOneWidget);
    expect(find.text('First key'), findsOneWidget);
    expect(find.text('Showing'), findsWidgets);

    await tester.runAsync(() async {
      await tester.tap(find.text('Attach answers'));
      for (var i = 0; i < 20 && nb.answerKeys.length < 2; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    });
    await tester.pumpAndSettle();
    expect(nb.answerKeys.map((k) => k.name), ['First key', 'Answers v2']);
    expect(nb.currentKey!.name, 'Answers v2');

    // Tap the first key to show it instead.
    await tester.tap(find.text('First key'));
    await tester.pump();
    expect(nb.currentKey!.name, 'First key');

    // Rename it.
    await tester.tap(find.byTooltip('Options for First key'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Rename'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Mark scheme');
    await tester.tap(find.widgetWithText(FilledButton, 'Rename'));
    await tester.pumpAndSettle();
    expect(nb.answerKeys.first.name, 'Mark scheme');

    // Remove it.
    await tester.tap(find.byTooltip('Options for Mark scheme'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Remove'));
    for (var i = 0;
        i < 40 && (nb.answerKeys.length > 1 || find.byType(LinearProgressIndicator).evaluate().isNotEmpty);
        i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(nb.answerKeys.map((k) => k.name), ['Answers v2']);
  });

  test('keys sent later are attached, changed keys are updated, removed keys stay away', () async {
    final drive = FakeDrive();
    final folder = drive.addFolder(kInboxFolderName, id: kInboxFolderId);
    inboxApi = () => DriveApi(drive.token, client: drive.client);
    final store = tempStore();
    final inbox = DriveInbox(store, inboxApi());

    drive.addPdf(folder, 'Bones.pdf', [1, 1], modified: DateTime(2026, 12, 10));
    final lone = drive.addPdf(folder, 'Spare - mark scheme.pdf', [1], modified: DateTime(2026, 12, 10));
    var all = await inbox.list();
    final sheet = all.firstWhere((p) => p.title == 'Bones');
    expect(sheet.answers, isNull);
    final spare = all.firstWhere((p) => p.title == 'Spare - mark scheme');
    expect(spare.isAnswerKey, isTrue);
    expect(spare.isNew, isTrue);

    // The worksheet comes in without a key.
    final nb = Notebook(title: 'Bones', pages: [NotePage(), NotePage()]);
    await store.save(nb);
    await inbox.markImported(sheet, nb.id);

    // Claude sends the key afterwards: it is attached.
    final keyId = drive.addPdf(folder, 'Bones - answers.pdf', [1, 1], modified: DateTime(2026, 12, 11));
    all = await inbox.list();
    expect(await syncAnswerKeys(store, inbox, all), ['Bones']);
    var saved = (await store.loadNotebook(nb.id))!;
    expect(saved.answerKeys.single.driveId, keyId);
    final firstId = saved.answerKeys.single.id;
    // Nothing changed: nothing to do.
    expect(await syncAnswerKeys(store, inbox, await inbox.list()), isEmpty);

    // The key is changed on Drive: the same key gets the new version.
    drive.files[keyId]!['modifiedTime'] = DateTime(2026, 12, 12).toUtc().toIso8601String();
    expect(await syncAnswerKeys(store, inbox, await inbox.list()), ['Bones']);
    saved = (await store.loadNotebook(nb.id))!;
    expect(saved.answerKeys.single.id, firstId);
    expect(saved.answerKeys.single.sourceModified, DateTime(2026, 12, 12));

    // Removed by hand: not put back.
    await AnswerKeys(store).remove(saved, saved.answerKeys.single);
    await store.save(saved);
    await DriveInbox.forgetKey(store, keyId);
    drive.files[keyId]!['modifiedTime'] = DateTime(2026, 12, 13).toUtc().toIso8601String();
    expect(await syncAnswerKeys(store, inbox, await inbox.list()), isEmpty);

    // A lone key attached to a notebook by hand is no longer "new".
    await inbox.markImported(spare, nb.id);
    expect((await inbox.list()).firstWhere((p) => p.file.id == lone).isNew, isFalse);
  });

  test('a study package brings its answer key and principle explainer together', () async {
    expect(DriveInbox.principlesFor('Cells - principles.pdf'), 'Cells');
    expect(DriveInbox.principlesFor('Cells (principles).pdf'), 'Cells');
    expect(DriveInbox.principlesFor('Cells.pdf'), isNull);
    expect(DriveInbox.layerKind('Cells - principles.pdf'), 'principles');
    expect(DriveInbox.layerKind('Cells - answers.pdf'), 'answers');
    expect(DriveInbox.layerKind('Cells.pdf'), isNull);
    final k = AnswerKey.fromJson(AnswerKey(name: 'P', kind: AnswerKey.kPrinciples).toJson());
    expect(k.isPrinciples, isTrue);
    expect(AnswerKey.fromJson(AnswerKey(name: 'A').toJson()).isPrinciples, isFalse);

    final drive = FakeDrive();
    final folder = drive.addFolder(kInboxFolderName, id: kInboxFolderId);
    inboxApi = () => DriveApi(drive.token, client: drive.client);
    final store = tempStore();
    final inbox = DriveInbox(store, inboxApi());
    final sub = drive.addFolder('Biology', parent: folder);
    drive.addPdf(sub, 'Cells.pdf', [1, 1], modified: DateTime(2026, 12, 10));
    final ans = drive.addPdf(sub, 'Cells - answers.pdf', [1], modified: DateTime(2026, 12, 10));
    final pri = drive.addPdf(sub, 'Cells - principles.pdf', [1], modified: DateTime(2026, 12, 10));
    final all = await inbox.list();
    expect(all, hasLength(1)); // one package, not three notebooks
    expect(all.single.answers?.id, ans);
    expect(all.single.principles?.id, pri);

    final nb = Notebook(title: 'Cells', pages: [NotePage(), NotePage()]);
    await store.save(nb);
    await inbox.markImported(all.single, nb.id);
    expect(await syncAnswerKeys(store, inbox, await inbox.list()), ['Cells']);
    final saved = (await store.loadNotebook(nb.id))!;
    expect(saved.answerKeys.map((k) => (k.name, k.kind)),
        [('Cells - answers', AnswerKey.kAnswers), ('Cells - principles', AnswerKey.kPrinciples)]);
    expect(saved.currentKey!.kind, AnswerKey.kAnswers); // the answers stay the default
  });

  testWidgets('choose between the answer key and the principles', (tester) async {
    tester.view.physicalSize = const Size(2944, 1840);
    tester.view.devicePixelRatio = 2.2;
    addTearDown(tester.view.reset);
    final store = tempStore();
    final nb = Notebook(title: 'Sheet', pages: [NotePage()]);
    final pic = await tester.runAsync(() => store.addAsset(nb.id, _png, 'png'));
    final answers = AnswerKey(name: 'Answers', pages: {nb.pages.first.id: pic!});
    final principles = AnswerKey(name: 'Ideas', kind: AnswerKey.kPrinciples, pages: {nb.pages.first.id: pic});
    nb.answerKeys.addAll([answers, principles]);
    nb.activeKey = answers.id;
    await tester.pumpWidget(MaterialApp(home: NotebookScreen(notebook: nb, store: store)));
    await tester.pumpAndSettle();
    final c = (tester.state(find.byType(NotebookScreen)) as dynamic).c as NotebookController;
    expect(find.text('Answers'), findsOneWidget);

    await tester.tap(find.byTooltip('Answer keys & principles'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('layer-choice')), findsOneWidget);
    await tester
        .tap(find.descendant(of: find.byKey(const ValueKey('layer-choice')), matching: find.text('Principles')));
    await tester.pumpAndSettle();
    expect(c.notebook.currentKey, principles);
    expect(c.showAnswers, isTrue);
    expect(c.answerFor(nb.pages.first), pic);
    await tester.tapAt(const Offset(5, 900)); // close the panel
    await tester.pumpAndSettle();
    expect(find.text('Principles on'), findsOneWidget);
    expect(find.byTooltip('Hide the principles'), findsOneWidget);
  });

  test('pressure is eased, the first points are not left thin, and corners stay sharp', () {
    final c = NotebookController(Notebook(title: 'p'), tempStore())..smoothing = 0;
    c.beginStroke(const Offset(0, 0), 0.05);
    c.extendStroke(const Offset(5, 0), 0.8);
    c.extendStroke(const Offset(10, 0), 0.8);
    final s = c.liveStroke!;
    expect(s.points.first.pressure, greaterThan(0.3)); // not a thin hook at the start
    c.extendStroke(const Offset(15, 0), 0.0); // one bad reading
    expect(s.points.last.pressure, greaterThan(0.2));
    // Zoomed in, tiny moves still count.
    final n = s.points.length;
    c.extendStroke(const Offset(15.3, 0), 0.5, minStep: 0.1);
    expect(s.points.length, n + 1);
    c.extendStroke(const Offset(15.4, 0), 0.5);
    expect(s.points.length, n + 1);

    // A "V": the tip stays at the bottom after smoothing.
    final v = [
      for (var i = 0; i <= 20; i++) InkPoint(i * 2.0, i * 4.0, 0.5),
      for (var i = 1; i <= 20; i++) InkPoint(40 + i * 2.0, 80 - i * 4.0, 0.5),
    ];
    final out = smoothInk(v, 2);
    final lowest = out.map((p) => p.y).reduce((a, b) => a > b ? a : b);
    expect(lowest, closeTo(80, 0.5));
  });

  test('ink is smoothed as it is drawn and does not move when the pen lifts', () {
    final c = NotebookController(Notebook(title: 'live'), tempStore())..smoothing = 1;
    c.beginStroke(const Offset(0, 100), 0.5, timeMs: 0);
    final raw = <Offset>[];
    for (var i = 1; i <= 60; i++) {
      final p = Offset(i * 1.0, 100 + (i.isEven ? 0.8 : -0.8)); // slow, jittery line
      raw.add(p);
      c.extendStroke(p, 0.5, timeMs: i * 8.0);
    }
    final s = c.liveStroke!;
    double wobble(Iterable<double> ys) => ys.map((y) => (y - 100).abs()).reduce((a, b) => a + b) / ys.length;
    expect(wobble(s.points.skip(5).map((p) => p.y)), lessThan(wobble(raw.map((p) => p.dy)) * 0.6));
    final before = [for (final p in s.points) p.offset];
    c.endStroke();
    final saved = c.page.strokes.last.points.map((p) => p.offset).toList();
    expect(saved.take(before.length), before); // nothing shifted on lift
    expect(saved.last, raw.last); // and it ends where the pen lifted
  });

  test('pen ink reaches the tip without guessing past it, never saved', () {
    final c = NotebookController(Notebook(title: 'predict'), tempStore())..smoothing = 1;
    c.beginStroke(const Offset(0, 0), 0.5, timeMs: 0);
    for (var i = 1; i <= 10; i++) {
      c.extendStroke(Offset(i * 4.0, 0), 0.5, timeMs: i * 8.0);
      // The tail ends exactly at the pen, never beyond it.
      for (final p in c.predicted) {
        expect(p.x, lessThanOrEqualTo(i * 4.0 + 1e-9));
      }
    }
    expect(c.predicted, hasLength(1));
    expect(c.predicted.last.x, 40); // the smoothed ink lags; the tail fills the gap
    c.endStroke();
    expect(c.predicted, isEmpty);
    expect(c.page.strokes.last.points.last.x, 40);

    c.setTool(Tool.highlighter);
    c.beginStroke(const Offset(0, 50), 0.5, timeMs: 0);
    for (var i = 1; i <= 10; i++) {
      c.extendStroke(Offset(i * 4.0, 50), 0.5, timeMs: i * 8.0);
    }
    expect(c.predicted, isEmpty); // see-through ink would show the overlap
    c.endStroke();
  });

  testWidgets('a small letter held still never snaps into a shape; a big drawing does', (tester) async {
    final c = NotebookController(Notebook(title: 'snap'), tempStore())..smoothing = 0;
    var snaps = 0;
    c.onShapeSnapped = () => snaps++;
    List<Offset> circle(double r) => [
          for (var i = 0; i <= 40; i++)
            Offset(200 + r * math.cos(i / 40 * 2 * math.pi), 200 + r * math.sin(i / 40 * 2 * math.pi)),
        ];
    // A small "o", 20 units across, then the pen rests.
    c.beginStroke(circle(10).first, 0.5);
    for (final p in circle(10).skip(1)) {
      c.extendStroke(p, 0.5, minStep: 0.1);
    }
    await tester.pump(const Duration(milliseconds: 1500));
    expect(snaps, 0); // still handwriting
    c.endStroke();

    // A big circle with a short pause: not yet. A real rest: it snaps.
    c.beginStroke(circle(80).first, 0.5);
    for (final p in circle(80).skip(1)) {
      c.extendStroke(p, 0.5);
    }
    await tester.pump(const Duration(milliseconds: 600));
    expect(snaps, 0);
    await tester.pump(const Duration(milliseconds: 400));
    expect(snaps, 1);
    c.endStroke();
    await tester.pump(const Duration(seconds: 2)); // let the save run
  });

  test('switching away from the text tool closes the open text box', () {
    final c = NotebookController(Notebook(title: 'text'), tempStore());
    c.setTool(Tool.text);
    c.tapText(const Offset(100, 100));
    c.updateText(c.editingTextId!, 'hello');
    c.setTool(Tool.pen);
    expect(c.editingTextId, isNull);
    expect(c.page.texts.single.text, 'hello');
  });

  test('pen samples Android packs between move events are handed back in order', () {
    final h = PenHistory.instance..clear();
    // Event at 100 ms, at (300, 200) px; two samples before it.
    h.add(Float64List.fromList([100, 300, 200, 280, 190, 0.4, 92, 290, 195, 0.5, 96]));
    expect(h.takeFor(const Duration(milliseconds: 50), 2), isEmpty); // not this event's
    final got = h.takeFor(const Duration(milliseconds: 100), 2);
    expect(got.map((s) => s.delta), [const Offset(-10, -5), const Offset(-5, -2.5)]);
    expect(got.map((s) => s.timeMs), [92, 96]);
    expect(h.takeFor(const Duration(milliseconds: 100), 2), isEmpty); // used once
  });

  testWidgets('a hovering pen can show where it will write (off by default); pressure can be turned off',
      (tester) async {
    tester.view.physicalSize = const Size(2944, 1840);
    tester.view.devicePixelRatio = 2.2;
    addTearDown(tester.view.reset);
    final nb = Notebook(title: 'Hover');
    await tester.pumpWidget(MaterialApp(home: NotebookScreen(notebook: nb, store: tempStore())));
    await tester.pumpAndSettle();
    final c = (tester.state(find.byType(NotebookScreen)) as dynamic).c as NotebookController;
    final mid = tester.getCenter(find.byType(NotebookScreen));
    final pen = TestPointer(9, PointerDeviceKind.stylus);
    await tester.sendEventToBinding(pen.hover(mid));
    await tester.pump();
    expect(find.byKey(const ValueKey('pen-hover')), findsNothing); // off unless turned on
    c.toggleHoverDot();
    await tester.sendEventToBinding(pen.hover(mid + const Offset(2, 2)));
    await tester.pump();
    expect(find.byKey(const ValueKey('pen-hover')), findsOneWidget);
    await tester.sendEventToBinding(pen.down(mid));
    await tester.pump();
    expect(find.byKey(const ValueKey('pen-hover')), findsNothing);
    await tester.sendEventToBinding(pen.up());
    await tester.pump();

    c.setPressureOn(false);
    c.beginStroke(Offset.zero, 0.9);
    c.extendStroke(const Offset(10, 0), 0.1);
    expect(c.liveStroke!.points.every((p) => p.pressure == 0.5), isTrue);
    c.cancelStroke();
  });
}
