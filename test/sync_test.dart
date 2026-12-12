import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/local_store.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/sync/drive_api.dart';
import 'package:study_app/sync/drive_sync.dart';

import 'fake_drive.dart';

void main() {
  late LocalStore store;
  late FakeDrive drive;
  late DriveApi api;

  setUp(() {
    store = LocalStore.at(Directory.systemTemp.createTempSync('sync'));
    drive = FakeDrive();
    api = DriveApi(drive.token, client: drive.client);
  });

  Future<Notebook> notebook(String title) async {
    final nb = Notebook(title: title);
    await store.save(nb);
    return nb;
  }

  test('first sync uploads notebooks, assets and the library; second uploads nothing', () async {
    final a = await notebook('Biology');
    await store.addAsset(a.id, Uint8List.fromList([1, 2, 3, 4]), 'png');
    await notebook('Maths');

    final r1 = await DriveSync(store, api).run();
    expect(r1.notebooks, 2);
    expect(r1.uploaded, 4); // 2 notebooks + 1 asset + library
    final folder = drive.files.values.where((f) => f['mimeType'] == 'application/vnd.google-apps.folder');
    expect(folder.length, 1);
    final lib = jsonDecode(utf8.decode(drive.byKey('library')!['content'] as List<int>)) as Map;
    expect((lib['notebooks'] as List).map((m) => m['title']), containsAll(['Biology', 'Maths']));
    final nbJson = jsonDecode(utf8.decode(drive.byKey('nb:${a.id}')!['content'] as List<int>)) as Map;
    expect(nbJson['title'], 'Biology');
    expect(drive.files.values.where((f) => (f['appProperties'] as Map?)?['kind'] == 'asset').single['content'],
        [1, 2, 3, 4]);

    final r2 = await DriveSync(store, api).run();
    expect(r2.uploaded, 0);
    expect(drive.files.values.where((f) => f['mimeType'] != 'application/vnd.google-apps.folder').length, 4);
  });

  test('an edited notebook is replaced in place, a trashed one is removed', () async {
    final a = await notebook('Biology');
    final b = await notebook('Maths');
    await DriveSync(store, api).run();
    final idBefore =
        drive.files.entries.firstWhere((e) => (e.value['appProperties'] as Map?)?['key'] == 'nb:${a.id}').key;

    a.title = 'Biology 2';
    await store.save(a);
    await store.trash(b.meta);
    final r = await DriveSync(store, api).run();
    expect(r.removed, 1);
    expect(drive.byKey('nb:${b.id}'), isNull);
    final after = drive.files.entries.firstWhere((e) => (e.value['appProperties'] as Map?)?['key'] == 'nb:${a.id}');
    expect(after.key, idBefore, reason: 'same Drive file, new content');
    expect(jsonDecode(utf8.decode(after.value['content'] as List<int>))['title'], 'Biology 2');
    final state = await SyncState.load(store);
    expect(state.notebooks, 1);
    expect(state.lastSync, isNotNull);
  });

  test('an expired token is refreshed once and the call retried', () async {
    drive.expireOnce = true;
    await notebook('Biology');
    await DriveSync(store, api).run();
    expect(drive.tokenRefreshes, 1);
    expect(drive.byKey('library'), isNotNull);
  });

  test('download returns the bytes', () async {
    final a = await notebook('Biology');
    await DriveSync(store, api).run();
    final id = drive.files.entries.firstWhere((e) => (e.value['appProperties'] as Map?)?['key'] == 'nb:${a.id}').key;
    final bytes = await api.download(id);
    expect(jsonDecode(utf8.decode(bytes))['id'], a.id);
  });
}
