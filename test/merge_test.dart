import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/canvas/notebook_controller.dart';
import 'package:study_app/data/local_store.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/sync/drive_api.dart';
import 'package:study_app/sync/drive_sync.dart';
import 'package:study_app/sync/merge.dart';

import 'fake_drive.dart';

Stroke ink(String id, [double at = 0]) =>
    Stroke(id: id, points: [InkPoint(at, at, 0.5), InkPoint(at + 10, at + 5, 0.5)], color: 0xFF111111, width: 3);

/// One device with its own files, syncing through the shared [drive].
class Device {
  Device(FakeDrive drive) : api = DriveApi(drive.token, client: drive.client);
  final store = LocalStore.at(Directory.systemTemp.createTempSync('dev'));
  final DriveApi api;

  /// Open notebooks are looked up app-wide; here only those of this device
  /// count.
  Future<SyncResult> sync({bool quiet = false}) async {
    final all = {...NotebookController.live};
    NotebookController.live.removeWhere((_, c) => c.store != store);
    try {
      return await DriveSync(store, api).run(quiet: quiet);
    } finally {
      NotebookController.live.addAll(all);
    }
  }

  Future<Notebook> open(String id) async => (await store.loadNotebook(id))!;
  Future<void> edit(String id, void Function(Notebook nb) change) async {
    final nb = await open(id);
    change(nb);
    await store.save(nb);
  }
}

List<String> strokeIds(Notebook nb, [int page = 0]) => [for (final s in nb.pages[page].strokes) s.id];

void main() {
  late FakeDrive drive;
  late Device a, b;
  late String id;

  setUp(() async {
    drive = FakeDrive();
    a = Device(drive);
    b = Device(drive);
    final nb = Notebook(title: 'Biology');
    nb.pages.first.strokes.addAll([ink('s1'), ink('s2', 50)]);
    nb.pages.first.texts.add(TextBlock(id: 't1', x: 10, y: 20, text: 'cells'));
    nb.pages.add(NotePage(id: 'p2'));
    id = nb.id;
    await a.store.save(nb);
    await a.sync();
    await b.sync();
  });

  Future<void> settle() async {
    for (var i = 0; i < 3; i++) {
      await a.sync();
      await b.sync();
    }
  }

  test('a second device gets every notebook, folder and picture, and trashes nothing', () async {
    await a.store.saveFolders([Folder(id: 'f1', name: 'Science')]);
    final name = await a.store.addAsset(id, Uint8List.fromList([1, 2, 3]), 'png');
    await a.edit(id, (nb) => nb.pages.first.images.add(ImageItem(file: name, x: 0, y: 0, width: 10, height: 10)));
    await a.sync();

    final fresh = Device(drive);
    final r = await fresh.sync();
    expect(r.removed, 0);
    expect(strokeIds(await fresh.open(id)), ['s1', 's2']);
    expect(await fresh.store.assetFile(id, name).readAsBytes(), [1, 2, 3]);
    expect((await fresh.store.loadFolders()).single.name, 'Science');
    expect(drive.byKey('nb:$id'), isNotNull);
    expect(drive.byKey('asset:$id/$name'), isNotNull);
  });

  test('writing on the same page on both devices keeps both', () async {
    await a.edit(id, (nb) => nb.pages.first.strokes.add(ink('a')));
    await b.edit(id, (nb) => nb.pages.first.strokes.add(ink('b')));
    await settle();
    for (final d in [a, b]) {
      expect(strokeIds(await d.open(id)), unorderedEquals(['s1', 's2', 'a', 'b']));
    }
  });

  test('erasing here and writing there: the erased ink stays gone, the new ink stays', () async {
    await a.edit(id, (nb) => nb.pages.first.strokes.removeWhere((s) => s.id == 's1'));
    await b.edit(id, (nb) => nb.pages.first.strokes.add(ink('b')));
    await settle();
    for (final d in [a, b]) {
      expect(strokeIds(await d.open(id)), ['s2', 'b']);
    }
  });

  test('a page deleted here but written on there is kept', () async {
    await a.edit(id, (nb) => nb.pages.removeLast());
    await b.edit(id, (nb) => nb.pages.last.strokes.add(ink('b')));
    await settle();
    expect((await a.open(id)).pages.map((p) => p.id), contains('p2'));
    expect(strokeIds(await b.open(id), 1), ['b']);
  });

  test('a page deleted here and untouched there goes', () async {
    await a.edit(id, (nb) => nb.pages.removeLast());
    await b.edit(id, (nb) => nb.pages.first.strokes.add(ink('b')));
    await settle();
    expect((await a.open(id)).pages.length, 1);
    expect((await b.open(id)).pages.length, 1);
  });

  test('pages moved here and added there end up in one sensible order', () async {
    await a.edit(id, (nb) => nb.pages = nb.pages.reversed.toList());
    await b.edit(id, (nb) => nb.pages.add(NotePage(id: 'p3')));
    await settle();
    final pages = (await a.open(id)).pages.map((p) => p.id).toList();
    expect(pages.indexOf('p3'), pages.indexOf('p2') + 1);
    expect(pages.first, 'p2');
    expect((await b.open(id)).pages.map((p) => p.id), pages);
  });

  test('typing in the same text box on both keeps both texts, once', () async {
    await a.edit(id, (nb) => nb.pages.first.texts.single.text = 'cells divide');
    await b.edit(id, (nb) => nb.pages.first.texts.single.text = 'cells grow');
    await settle();
    for (final d in [a, b]) {
      expect((await d.open(id)).pages.first.texts.map((t) => t.text), unorderedEquals(['cells divide', 'cells grow']));
    }
  });

  test('a text box moved here and typed in there gets both', () async {
    await a.edit(id, (nb) => nb.pages.first.texts.single.x = 300);
    await b.edit(id, (nb) => nb.pages.first.texts.single.text = 'cells grow');
    await settle();
    final t = (await a.open(id)).pages.first.texts.single;
    expect((t.x, t.text), (300, 'cells grow'));
  });

  test('word timings stay with the text they belong to', () {
    Json doc(String text, List<dynamic> audio, int v, String at) => {
          'id': 'n',
          'updatedAt': at,
          'sync': {'tab': 1, 'web': v},
          'pages': [
            {
              'id': 'p',
              'texts': [
                {'id': 't', 'x': 0, 'y': 0, 'width': 400, 'fontSize': 20, 'text': text, 'audio': audio}
              ]
            }
          ],
        };
    final base = doc(
        'one',
        [
          [0, 3, 'r', 5]
        ],
        0,
        '2026-01-01T00:00:00Z');
    final l = doc(
        'one two',
        [
          [0, 3, 'r', 5],
          [4, 7, 'r', 9]
        ],
        0,
        '2026-01-02T00:00:00Z');
    final r = doc(
        'one six',
        [
          [0, 3, 'r', 5],
          [4, 7, 'q', 1]
        ],
        1,
        '2026-01-03T00:00:00Z');
    final texts = (mergeDocuments(base, l, r)['pages'] as List).single['texts'] as List;
    expect({for (final t in texts) t['text']: (t['audio'] as List).last[2]}, {'one six': 'q', 'one two': 'r'});
  });

  test('two saves landing at the same moment: neither is lost', () async {
    await a.edit(id, (nb) => nb.pages.first.strokes.add(ink('a')));
    await b.edit(id, (nb) => nb.pages.first.strokes.add(ink('b')));
    // While a uploads, b's save gets in first; a then replaces it.
    final other = Notebook.fromJson(jsonDecode(utf8.decode(drive.byKey('nb:$id')!['content'] as List<int>)) as Json);
    other.pages.first.strokes.add(ink('web'));
    other.sync['web-1'] = 1;
    drive.beforeUpload = (_) async {
      drive.beforeUpload = null;
      drive.replace('nb:$id', utf8.encode(other.toJsonText()));
    };
    await a.sync();
    expect(strokeIds(await a.open(id)), unorderedEquals(['s1', 's2', 'a', 'web']));
    await settle();
    expect(strokeIds(await b.open(id)), unorderedEquals(['s1', 's2', 'a', 'b', 'web']));
  });

  test('trashed here but worked on there: the work wins', () async {
    await a.store.trash((await a.open(id)).meta);
    await b.edit(id, (nb) => nb.pages.first.strokes.add(ink('b')));
    await b.sync();
    await settle();
    expect((await a.open(id)).deletedAt, isNull);
    expect(strokeIds(await a.open(id)), contains('b'));
    expect(drive.byKey('nb:$id'), isNotNull);
  });

  test('trashed here and untouched there: gone from Drive, still in the trash here', () async {
    await a.store.trash((await a.open(id)).meta);
    final r = await a.sync();
    expect(r.removed, 1);
    expect(drive.byKey('nb:$id'), isNull);
    expect((await a.open(id)).deletedAt, isNotNull);
  });

  test('marked as trashed on the website: moves to the trash here', () async {
    final web = Notebook.fromJson(jsonDecode(utf8.decode(drive.byKey('nb:$id')!['content'] as List<int>)) as Json)
      ..deletedAt = DateTime.now();
    web.sync['web-1'] = 1;
    drive.replace('nb:$id', utf8.encode(web.toJsonText()));
    await a.sync();
    expect((await a.open(id)).deletedAt, isNotNull);
    expect((await a.store.listNotebooks()).single.deletedAt, isNotNull);
  });

  test('an old copy saved over a synced notebook does not remove what came in', () async {
    final stale = await a.open(id); // opened before the sync below finishes
    await b.edit(id, (nb) => nb.pages.first.strokes.add(ink('b')));
    await b.sync();
    await a.sync();
    stale.pages.first.strokes.add(ink('a'));
    await a.store.save(stale);
    await settle();
    expect(strokeIds(await b.open(id)), unorderedEquals(['s1', 's2', 'a', 'b']));
  });

  test('updating from one-way sync: nothing is doubled or lost', () async {
    // What v1.0.18 left behind: only fingerprints, no synced copy, no counters.
    await a.edit(id, (nb) => nb.sync = {});
    await a.store.syncedFile(id).delete();
    final bytes = await a.store.notebookFile(id).readAsBytes();
    drive.replace('nb:$id', bytes);
    final s = await SyncState.load(a.store);
    s.raw
      ..remove('remotes')
      ..remove('stamps');
    s.hashes['nb:$id'] =
        (await a.api.children((await a.api.findFolder())!.id)).firstWhere((f) => f.key == 'nb:$id').md5;
    await s.save(a.store);
    await a.edit(id, (nb) => nb.pages.first.strokes.removeWhere((s) => s.id == 's1'));
    await a.sync();
    expect(strokeIds(await a.open(id)), ['s2']);
  });

  test('fields a newer app added are kept', () async {
    final j = jsonDecode(utf8.decode(drive.byKey('nb:$id')!['content'] as List<int>)) as Json;
    j['pages'][0]['weather'] = 'sunny';
    j['pages'][0]['strokes'][0]['mood'] = 3;
    j['sync']['web-1'] = 1;
    drive.replace('nb:$id', utf8.encode(jsonEncode(j)));
    await a.sync();
    await a.edit(id, (nb) => nb.pages.first.strokes.add(ink('a')));
    await a.sync();
    final out = jsonDecode(utf8.decode(drive.byKey('nb:$id')!['content'] as List<int>)) as Json;
    expect(out['pages'][0]['weather'], 'sunny');
    expect(out['pages'][0]['strokes'][0]['mood'], 3);
    expect(out['pages'][0]['strokes'].length, 3);
  });

  test('a notebook open on screen takes in changes, and undo never removes them', () async {
    final c = NotebookController(await a.open(id), a.store);
    c.checkpoint();
    c.page.strokes.add(ink('a'));
    c.changed();
    await b.edit(id, (nb) => nb.pages.first.strokes.add(ink('b')));
    await b.sync();
    await a.sync();
    expect(strokeIds(c.notebook), unorderedEquals(['s1', 's2', 'a', 'b']));
    c.undo();
    expect(strokeIds(c.notebook), unorderedEquals(['s1', 's2', 'b']));
    await c.flush();
    await a.sync();
    await b.sync();
    expect(strokeIds(await b.open(id)), unorderedEquals(['s1', 's2', 'b']));
    c.dispose();
  });

  test('syncing again after everything is in step sends nothing, open or closed', () async {
    await settle();
    expect((await a.sync()).uploaded, 0);
    final c = NotebookController(await a.open(id), a.store);
    await b.edit(id, (nb) => nb.pages.first.strokes.add(ink('b')));
    await b.sync();
    await a.sync();
    expect((await a.sync()).uploaded, 0);
    expect((await b.sync()).uploaded, 0);
    c.dispose();
    NotebookController.live.clear();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final copy = drive.byKey('nb:$id')!['content'];
    await a.sync();
    expect(drive.byKey('nb:$id')!['content'], copy, reason: 'only looking is not an edit');
    expect((await a.sync()).uploaded, 0);
  });

  test('folders made on both devices are all kept, and a deleted one goes', () async {
    await a.store.saveFolders([Folder(id: 'f1', name: 'Old')]);
    await settle();
    await a.store.saveFolders([Folder(id: 'fa', name: 'A')]);
    await b.store.saveFolders([Folder(id: 'f1', name: 'Old'), Folder(id: 'fb', name: 'B')]);
    await settle();
    for (final d in [a, b]) {
      expect((await d.store.loadFolders()).map((f) => f.id), unorderedEquals(['fa', 'fb']));
    }
  });

  test('random editing on two devices ends the same on both with nothing lost', () async {
    for (var seed = 0; seed < 12; seed++) {
      final rnd = Random(seed);
      final drive = FakeDrive();
      final devices = [Device(drive), Device(drive)];
      final nb = Notebook(title: 'Fuzz')..pages.add(NotePage());
      await devices[0].store.save(nb);
      await devices[0].sync();
      await devices[1].sync();
      final added = <String>{}, erased = <String>{};
      var n = 0;
      for (var step = 0; step < 40; step++) {
        final d = devices[rnd.nextInt(2)];
        if (rnd.nextInt(4) == 0) {
          await d.sync();
          continue;
        }
        await d.edit(nb.id, (nb) {
          final p = nb.pages[rnd.nextInt(nb.pages.length)];
          switch (rnd.nextInt(6)) {
            case 0 || 1 || 2:
              final s = 'x${n++}';
              p.strokes.add(ink(s, n.toDouble()));
              added.add(s);
            case 3 when p.strokes.isNotEmpty:
              final s = p.strokes.removeAt(rnd.nextInt(p.strokes.length));
              erased.add(s.id);
            case 4 when p.strokes.isNotEmpty:
              p.strokes[rnd.nextInt(p.strokes.length)].translate(3, 3);
            case 5:
              nb.pages.insert(rnd.nextInt(nb.pages.length + 1), NotePage());
          }
        });
      }
      for (var i = 0; i < 3; i++) {
        for (final d in devices) {
          await d.sync();
        }
      }
      final one = await devices[0].open(nb.id), two = await devices[1].open(nb.id);
      expect(sameDocument(one.toJson(), two.toJson()), isTrue, reason: 'seed $seed: both devices agree');
      final all = {for (final p in one.pages) ...p.strokes.map((s) => s.id)};
      expect(all, containsAll(added.difference(erased)), reason: 'seed $seed');
      expect([for (final p in one.pages) ...p.strokes].length, all.length, reason: 'seed $seed: nothing doubled');
    }
  });
}
