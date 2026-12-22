import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/canvas/notebook_controller.dart';
import 'package:study_app/data/local_store.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/sync/drive_api.dart';
import 'package:study_app/sync/drive_sync.dart';
import 'package:study_app/web/drafts.dart';
import 'package:study_app/web/web_notes.dart';

import 'fake_drive.dart';

Stroke ink(String id) =>
    Stroke(id: id, points: const [InkPoint(1, 1, 0.5), InkPoint(9, 5, 0.5)], color: 0xFF111111, width: 3);

LocalStore tempStore() => LocalStore.at(Directory.systemTemp.createTempSync('web'));

List<String> ids(Notebook nb) => [for (final p in nb.pages) ...p.strokes.map((s) => s.id)];

void main() {
  late FakeDrive drive;
  late LocalStore tablet;
  late MemoryDrafts drafts;
  late String id;
  var offline = false;

  DriveApi api() => DriveApi(({bool refresh = false}) async {
        if (offline) throw const SocketException('Network is unreachable');
        return drive.token(refresh: refresh);
      }, client: drive.client);
  Future<SyncResult> tabletSync() async {
    // The tablet and the website never share a process outside this test.
    final open = {...NotebookController.live};
    NotebookController.live.removeWhere((_, c) => c.store != tablet);
    try {
      return await DriveSync(tablet, api()).run();
    } finally {
      NotebookController.live.addAll(open);
    }
  }

  Future<WebNotes> site({Drafts? keep}) async {
    final w = WebNotes(api(), tempStore(), keep ?? drafts);
    addTearDown(w.dispose);
    expect(await w.load(), isTrue);
    return w;
  }

  setUp(() async {
    offline = false;
    WebNotes.pause = const Duration(minutes: 5); // tests send by hand
    WebNotes.longest = const Duration(minutes: 5);
    drive = FakeDrive();
    tablet = tempStore();
    drafts = MemoryDrafts();
    final nb = Notebook(title: 'Physics')..pages.first.strokes.add(ink('s1'));
    id = nb.id;
    await tablet.save(nb);
    await tabletSync();
  });
  tearDown(() => NotebookController.live.clear());

  test('writing on the website reaches the tablet, and the other way round, while both are open', () async {
    final web = await site();
    expect(web.canEdit, isTrue);
    final w = NotebookController(await web.open(id), web.store);
    w.checkpoint();
    w.page.strokes.add(ink('web'));
    w.changed();
    await w.flush();
    expect(web.unsaved, isTrue);

    final t = (await tablet.loadNotebook(id))!..pages.first.strokes.add(ink('tab'));
    await tablet.save(t);
    await tabletSync();

    expect(await web.send(), isTrue);
    expect(web.state, SaveState.saved);
    expect(ids(w.notebook), unorderedEquals(['s1', 'tab', 'web']));
    await tabletSync();
    expect(ids((await tablet.loadNotebook(id))!), unorderedEquals(['s1', 'tab', 'web']));

    // The tablet writes more; the open page on the website shows it.
    final t2 = (await tablet.loadNotebook(id))!..pages.first.strokes.add(ink('tab2'));
    await tablet.save(t2);
    await tabletSync();
    await web.check();
    expect(ids(w.notebook), contains('tab2'));
    expect(web.unsaved, isFalse);
  });

  test('a notebook made on the website arrives on the tablet with its pictures and folder', () async {
    final web = await site();
    await web.saveFolders([Folder(id: 'f', name: 'New folder')]);
    final nb = await web.create(title: 'From the website', folderId: 'f');
    final pic = await web.store.addAsset(nb.id, Uint8List.fromList([7, 7]), 'png');
    nb.pages.first.images.add(ImageItem(file: pic, x: 0, y: 0, width: 5, height: 5));
    await web.store.save(nb);
    expect(await web.send(), isTrue);
    expect(web.notebooks.map((m) => m.title), containsAll(['Physics', 'From the website']));

    await tabletSync();
    expect((await tablet.loadNotebook(nb.id))!.title, 'From the website');
    expect(await tablet.assetFile(nb.id, pic).readAsBytes(), [7, 7]);
    expect((await tablet.loadFolders()).single.name, 'New folder');
    expect((await tabletSync()).uploaded, 0);
  });

  test('offline edits survive closing the tab and are merged next time', () async {
    final web = await site();
    final nb = await web.open(id);
    offline = true;
    nb.pages.first.strokes
      ..removeWhere((s) => s.id == 's1')
      ..add(ink('web'));
    await web.store.save(nb);
    expect(await web.send(), isFalse);
    expect(web.state, SaveState.waiting);
    expect(web.problem, contains('internet'));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    web.dispose(); // the tab closes
    expect(drafts.items.keys, containsAll(['nb:$id', 'base:$id']));

    offline = false;
    await tablet.save((await tablet.loadNotebook(id))!..pages.first.strokes.add(ink('tab')));
    await tabletSync();

    final again = WebNotes(api(), tempStore(), drafts);
    addTearDown(again.dispose);
    await again.load();
    expect(again.unsaved, isTrue);
    expect(await again.send(), isTrue);
    expect(drafts.items, isEmpty);
    await tabletSync();
    expect(ids((await tablet.loadNotebook(id))!), unorderedEquals(['tab', 'web']));
  });

  test('a sign-in that ran out keeps the edits and says so', () async {
    var expired = false;
    final web = WebNotes(
        DriveApi(({bool refresh = false}) async => expired ? throw DriveError('Sign in again.', status: 401) : 'ok',
            client: drive.client),
        tempStore(),
        drafts);
    addTearDown(web.dispose);
    await web.load();
    final nb = await web.open(id);
    nb.pages.first.strokes.add(ink('web'));
    expired = true;
    await web.store.save(nb);
    expect(await web.send(), isFalse);
    expect(web.state, SaveState.signedOut);
    expired = false;
    expect(await web.send(), isTrue);
    expect(web.state, SaveState.saved);
  });

  test('trash on the website goes to the tablet\'s trash, and Undo takes it back', () async {
    final web = await site();
    await web.change(id, (nb) => nb.deletedAt = DateTime.now());
    expect(web.notebooks, isEmpty);
    await web.change(id, (nb) => nb.deletedAt = null);
    expect(web.notebooks.single.id, id);
    await web.change(id, (nb) => nb.deletedAt = DateTime.now());
    await web.send();
    await tabletSync();
    expect((await tablet.loadNotebook(id))!.deletedAt, isNotNull);
    expect(ids((await tablet.loadNotebook(id))!), ['s1']);
  });

  test('trashed on the tablet while being written in on the website: comes back with the writing', () async {
    final web = await site();
    final nb = await web.open(id);
    await tablet.trash((await tablet.loadNotebook(id))!.meta);
    await tabletSync();
    nb.pages.first.strokes.add(ink('web'));
    await web.store.save(nb);
    expect(await web.send(), isTrue);
    await tabletSync();
    final t = (await tablet.loadNotebook(id))!;
    expect(t.deletedAt, isNull);
    expect(ids(t), ['s1', 'web']);
  });

  test('two tabs on the website do not undo each other', () async {
    final one = await site(), two = await site(keep: MemoryDrafts());
    final a = await one.open(id), b = await two.open(id);
    a.pages.first.strokes.add(ink('one'));
    b.pages.first.strokes.add(ink('two'));
    await one.store.save(a);
    await two.store.save(b);
    await one.send();
    await two.send();
    await tabletSync();
    expect(ids((await tablet.loadNotebook(id))!), unorderedEquals(['s1', 'one', 'two']));
  });

  test('only opening and closing a notebook sends nothing', () async {
    final web = await site();
    final c = NotebookController(await web.open(id), web.store);
    await c.flush();
    c.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final before = drive.calls.where((c) => c.contains('/upload/')).length;
    await web.send();
    expect(drive.calls.where((c) => c.contains('/upload/')).length, before);
  });

  test('pens and colours chosen on the website are there on the next visit', () async {
    final web = await site();
    await web.store.updatePrefs((p) => p['penOnly'] = false);
    await Future<void>.delayed(Duration.zero);
    expect((await (await site()).store.loadPrefs())['penOnly'], isFalse);
  });

  test('the tablet tells the library when something came in, and only then', () async {
    final web = await site();
    final before = DriveSync.received.value;
    await tabletSync();
    expect(DriveSync.received.value, before);
    final nb = await web.open(id);
    nb.pages.first.strokes.add(ink('web'));
    await web.store.save(nb);
    await web.send();
    expect((await tabletSync()).received, 1);
    expect(DriveSync.received.value, before + 1);
  });

  test('read-only while the tablet has an older app', () async {
    drive.replace('library', '{"version":1,"folders":[],"notebooks":[]}'.codeUnits);
    expect((await site()).canEdit, isFalse);
  });
}
