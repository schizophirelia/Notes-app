import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../audio/transcript_files.dart';
import '../canvas/notebook_controller.dart';
import '../data/local_store.dart';
import '../hand/hand_doc.dart';
import '../hand/handwriting.dart';
import '../models/models.dart';
import 'drive_api.dart';
import 'merge.dart';
import 'two_way.dart';

/// What one sync did.
class SyncResult {
  SyncResult(this.uploaded, this.removed, this.notebooks, {this.received = 0});
  final int uploaded;
  final int removed;
  final int notebooks;

  /// Notebooks that got changes made elsewhere (on the website).
  final int received;
}

/// Sync settings and bookkeeping, kept in prefs under 'driveSync'.
class SyncState {
  SyncState(this.raw);
  final Map<String, dynamic> raw;

  bool get enabled => raw['enabled'] == true;
  set enabled(bool v) => raw['enabled'] = v;
  String? get email => raw['email'] as String?;
  set email(String? v) => raw['email'] = v;
  DateTime? get lastSync => DateTime.tryParse((raw['lastSync'] as String?) ?? '');
  set lastSync(DateTime? v) => raw['lastSync'] = v?.toIso8601String();
  int get notebooks => (raw['notebooks'] as int?) ?? 0;
  set notebooks(int v) => raw['notebooks'] = v;
  Map<String, dynamic> _map(String k) => (raw[k] as Map<String, dynamic>?) ?? (raw[k] = <String, dynamic>{});

  /// Fingerprint of each document here when it last synced.
  Map<String, dynamic> get hashes => _map('hashes');

  /// Fingerprint Drive's copy had then. Before two-way sync only [hashes] was
  /// kept, and both were the same.
  Map<String, dynamic> get remotes => _map('remotes');
  String? knownRemote(String key) => (remotes[key] ?? hashes[key]) as String?;

  /// Size and time of each notebook's file when it last synced, so unchanged
  /// notebooks aren't read at all.
  Map<String, dynamic> get stamps => _map('stamps');

  void forget(String key) {
    hashes.remove(key);
    remotes.remove(key);
    stamps.remove(key);
  }

  /// This tablet's name in the notebooks' save counters.
  String get device => (raw['device'] as String?) ?? (raw['device'] = 'tab-${newId().substring(0, 8)}');

  /// Day each notebook last had a version kept for good ('nb:ID' -> 2026-12-12).
  Map<String, dynamic> get kept => _map('kept');

  static Future<SyncState> load(LocalStore store) async {
    final p = await store.loadPrefs();
    return SyncState(Map<String, dynamic>.from((p['driveSync'] as Map?) ?? const {}));
  }

  Future<void> save(LocalStore store) => store.updatePrefs((p) => p['driveSync'] = raw);

  /// Saves what a sync did. The switch and the account are left as they are
  /// now, since they may have been changed while it ran.
  Future<void> saveProgress(LocalStore store) => store.updatePrefs((p) {
        final now = p['driveSync'] as Map? ?? const {};
        p['driveSync'] = {...raw, 'enabled': now['enabled'], 'email': now['email']};
      });
}

/// Keeps the library and the "Notes sync" folder in Google Drive the same, in
/// both directions, so notebooks can be edited here and on the website.
/// Layout, all flat in one folder:
///   `library.json`             folders + notebook summaries (key `library`)
///   `handwriting.json`         the handwriting font (key `handwriting`)
///   `ID.notebook.json`         one per notebook (key `nb:ID`)
///   `ID__NAME`                 images and PDF pages (key `asset:ID/NAME`)
///
/// Only changed files move. When a notebook changed on both sides the two are
/// merged (see merge.dart). A Drive file is moved to the trash only when its
/// notebook was synced here before, was deleted here, and nobody changed it
/// in Drive since; anything else in Drive that isn't here is downloaded.
class DriveSync {
  DriveSync(this.store, this.api);
  final LocalStore store;
  final DriveApi api;

  static bool _running = false;
  static bool get running => _running;

  /// Ticks when a sync changed notebooks or folders on this device, so the
  /// library can show them.
  static final ValueNotifier<int> received = ValueNotifier(0);

  /// With [quiet], notebooks open on screen are only looked at when they
  /// changed in Drive; what's being written goes up at the next full sync.
  Future<SyncResult> run({bool quiet = false}) async {
    if (_running) throw DriveError('A sync is already running.');
    _running = true;
    try {
      return await _run(quiet);
    } finally {
      _running = false;
    }
  }

  /// Only the transcripts, for when full sync is off.
  Future<int> transcriptsOnly() async {
    if (_running) return 0;
    _running = true;
    try {
      final state = await SyncState.load(store);
      final n = await _syncTranscripts(state.hashes);
      await state.saveProgress(store);
      return n;
    } finally {
      _running = false;
    }
  }

  late SyncState _state;
  late String _folder;
  late Map<String, DriveFile> _remote;
  late TwoWay _twoWay;
  int _uploaded = 0, _removed = 0, _received = 0;

  Future<SyncResult> _run(bool quiet) async {
    final state = _state = await SyncState.load(store);
    _folder = (await api.findFolder())?.id ?? await api.createFolder();
    _remote = {
      for (final f in await api.children(_folder))
        if (f.key != null) f.key!: f
    };
    _twoWay = TwoWay(api, _folder, state.device);
    _uploaded = _removed = _received = 0;
    for (final k in state.hashes.keys.toList()) {
      if (!k.startsWith('tr:') && !_remote.containsKey(k)) state.forget(k);
    }

    try {
      final here = <String>{};
      for (final m in await store.listNotebooks()) {
        here.add(m.id);
        try {
          await _syncNotebook(m, quiet);
        } on FormatException {
          // One side is damaged: leave both as they are, and sync the rest.
        }
      }
      // In Drive but not here: made on the website or another tablet, or
      // deleted here for good.
      for (final e in _remote.entries.toList()) {
        if (!e.key.startsWith('nb:')) continue;
        final id = e.key.substring(3);
        if (here.contains(id) || await store.hasNotebook(id)) continue;
        if (state.hashes.containsKey(e.key) && await _unchangedInDrive(e.key)) {
          await _trashNotebook(id);
        } else {
          await _receiveNew(id, e.value);
        }
      }
      await _tidyAssets();
      _uploaded += await _syncTranscripts(state.hashes);
      final n = await _syncLibrary();
      await _syncHandwriting();
      state
        ..lastSync = DateTime.now()
        ..notebooks = n;
      return SyncResult(_uploaded, _removed, n, received: _received);
    } finally {
      // Also after an error, so what did sync isn't done again.
      await state.saveProgress(store);
      if (_received > 0) received.value++;
    }
  }

  static String _md5(List<int> b) => md5.convert(b).toString();

  /// The same for whole notebooks and recordings, off the screen's thread so
  /// the pen never waits for it.
  static Future<String> _hash(Uint8List b) async => b.length < 100 << 10 ? _md5(b) : await compute(_md5, b);

  String _stamp(String id) {
    final s = store.notebookFile(id).statSync();
    return '${s.size}:${s.modified.millisecondsSinceEpoch}';
  }

  /// Checks right before trashing that Drive's copy is still the one this
  /// tablet knows.
  Future<bool> _unchangedInDrive(String key) async {
    final f = _remote[key];
    return f != null && (await api.file(f.id)).md5 == _state.knownRemote(key);
  }

  Future<void> _trash(String key) async {
    final f = _remote.remove(key);
    _state.forget(key);
    if (f == null) return;
    await api.trash(f.id);
    _removed++;
  }

  Future<void> _trashNotebook(String id) async {
    await _trash('nb:$id');
    for (final k in _remote.keys.where((k) => k.startsWith('asset:$id/')).toList()) {
      await _trash(k);
    }
  }

  Future<void> _syncNotebook(NotebookMeta m, bool quiet) async {
    final id = m.id, key = 'nb:$id';
    final state = _state, remote = _remote[key];
    final sameInDrive = remote != null && remote.md5 != null && remote.md5 == state.knownRemote(key);
    final deleted = m.deletedAt != null;
    if (deleted) {
      if (remote == null) return;
      if (sameInDrive && await _unchangedInDrive(key)) return _trashNotebook(id);
    }

    final open = NotebookController.live[id];
    final Uint8List bytes;
    final String hash;
    Json? snapshot;
    if (open != null) {
      if (sameInDrive && quiet) return;
      if (!await open.settled()) return; // mid-stroke: next time
      snapshot = open.notebook.toJson();
      bytes = utf8.encode(open.notebook.toJsonText());
      hash = await _hash(bytes);
    } else {
      final f = store.notebookFile(id);
      if (!await f.exists()) return;
      final stamp = _stamp(id);
      if (sameInDrive && state.stamps[key] == stamp) return _sendAssets(id);
      (bytes, hash) = await compute(_readHashed, f.path);
      if (sameInDrive && state.hashes[key] == hash) {
        state.stamps[key] = stamp;
        return _sendAssets(id);
      }
    }

    // Pictures first, so the website never gets a notebook without them.
    if (!deleted) await _sendAssets(id);
    final baseFile = store.syncedFile(id);
    final done = await _twoWay.sync(
      key: key,
      name: '$id.notebook.json',
      props: {'kind': 'notebook', 'nb': id},
      remote: remote,
      knownMd5: state.knownRemote(key),
      base: await baseFile.exists() ? await baseFile.readAsBytes() : null,
      local: bytes,
      changed: state.hashes[key] != hash,
    );
    if (done == null) {
      state.hashes[key] = hash;
      if (open == null) state.stamps[key] = _stamp(id);
      return;
    }
    if (done.changedHere) {
      await _fetchAssets(id, (await compute(_digest, done.bytes)).assets);
      _received++;
    }
    await _adopt(id, bytes, hash, snapshot, done.bytes);
    state.remotes[key] = done.file.md5;
    _remote[key] = done.file;
    if (done.uploaded) {
      _uploaded++;
      await _keepDaily(key);
    }
  }

  /// Makes the local notebook what was just synced ([synced]), keeping
  /// anything written since the copy that was synced ([sent]) was taken.
  Future<void> _adopt(String id, Uint8List sent, String sentHash, Json? snapshot, Uint8List synced) async {
    final key = 'nb:$id';
    final f = store.notebookFile(id);
    var clean = true;
    // Written before the notebook: if the app dies in between, the next sync
    // sees an older notebook and merges with care.
    await store.writeSynced(id, synced);
    while (true) {
      if (NotebookController.live.containsKey(id)) {
        final Json from = snapshot ?? await compute(_decode, sent), to = await compute(_decode, synced);
        await NotebookController.live[id]?.settled(orElse: true);
        final open = NotebookController.live[id];
        if (open == null) continue; // closed just now
        clean = open.applySynced(from, to);
        await store.save(open.notebook, touch: false);
        break;
      }
      final stamp = _stamp(id);
      final (now, nowHash) = await f.exists() ? await compute(_readHashed, f.path) : (sent, sentHash);
      clean = nowHash == sentHash;
      final next = clean ? synced : await compute(_catchUp, (sent, now, synced));
      final meta = (await compute(_digest, next)).meta;
      // Opened or saved in the meantime: look again rather than overwrite it.
      if (await store.adopt(id, next, meta,
          onlyIf: () => !NotebookController.live.containsKey(id) && _stamp(id) == stamp)) {
        break;
      }
    }
    _state.hashes[key] = clean ? (await compute(_readHashed, f.path)).$2 : '';
    clean ? _state.stamps[key] = _stamp(id) : _state.stamps.remove(key);
  }

  Future<void> _receiveNew(String id, DriveFile file) async {
    final bytes = await api.download(file.id);
    final ({Set<String> assets, NotebookMeta meta}) d;
    try {
      d = await compute(_digest, bytes);
    } catch (_) {
      return; // not a notebook this version can read: leave it alone
    }
    await _fetchAssets(id, d.assets);
    await store.writeSynced(id, bytes);
    await store.adopt(id, bytes, d.meta);
    final key = 'nb:$id';
    _state.hashes[key] = _state.remotes[key] = await _hash(bytes);
    _state.stamps[key] = _stamp(id);
    _received++;
  }

  /// Uploads pictures and recordings Drive doesn't have. They never change
  /// once written, so each goes up only once.
  Future<void> _sendAssets(String id) async {
    final dir = store.assetsDir(id);
    if (!await dir.exists()) return;
    await for (final e in dir.list()) {
      if (e is! File) continue;
      final name = e.uri.pathSegments.last, key = 'asset:$id/$name';
      if (_remote.containsKey(key) || name.endsWith('.part')) continue;
      if (LocalStore.unfinishedAssets.contains(name)) continue; // still recording
      final bytes = await e.readAsBytes();
      _remote[key] = await api.put(
          name: '${id}__$name',
          parent: _folder,
          bytes: bytes,
          mime: mimeOf(name),
          props: {'key': key, 'kind': 'asset', 'nb': id});
      _state.hashes[key] = await _hash(bytes);
      _uploaded++;
    }
  }

  Future<void> _fetchAssets(String id, Set<String> names) async {
    for (final name in names) {
      final remote = _remote['asset:$id/$name'];
      final f = store.assetFile(id, name);
      if (remote == null || await f.exists()) continue;
      await f.parent.create(recursive: true);
      final part = File('${f.path}.part');
      await part.writeAsBytes(await api.download(remote.id));
      await part.rename(f.path);
      _state.hashes['asset:$id/$name'] = remote.md5 ?? '';
    }
  }

  /// Pictures in Drive that aren't here: fetched if their notebook uses them,
  /// otherwise trashed once they are a day old (the website sends pictures
  /// just before the notebook that uses them).
  Future<void> _tidyAssets() async {
    final missing = <String, List<String>>{};
    for (final k in _remote.keys) {
      final m = RegExp(r'^asset:([^/]+)/(.+)$').firstMatch(k);
      if (m == null) continue;
      final id = m.group(1)!, name = m.group(2)!;
      if (!await store.assetFile(id, name).exists()) (missing[id] ??= []).add(name);
    }
    for (final MapEntry(key: id, value: names) in missing.entries) {
      final f = store.notebookFile(id);
      if (!await f.exists()) continue;
      final used = (await compute(_digest, await f.readAsBytes())).assets;
      await _fetchAssets(id, used);
      for (final name in names.where((n) => !used.contains(n))) {
        final at = _remote['asset:$id/$name']!.modified;
        if (at != null && DateTime.now().difference(at) > const Duration(days: 1)) await _trash('asset:$id/$name');
      }
    }
  }

  /// Version history: one version a day is kept for good; Drive keeps the
  /// rest for 30 days.
  Future<void> _keepDaily(String key) async {
    final today = DateTime.now().toIso8601String().substring(0, 10);
    if (_state.kept[key] == today) return;
    try {
      await api.keepLatest(_remote[key]!.id);
      _state.kept[key] = today;
    } catch (_) {}
  }

  /// The folder tree and the notebook summaries. Returns how many notebooks
  /// there are.
  Future<int> _syncLibrary() async {
    const key = 'library';
    final baseFile = store.syncedLibraryFile;
    final base = await baseFile.exists() ? await baseFile.readAsBytes() : null;
    final metas = (await store.listNotebooks()).where((m) => m.deletedAt == null).toList();
    Json doc(List<Folder> folders) => {
          'version': kLibraryVersion,
          'folders': [for (final f in folders) f.toJson()],
          'notebooks': [for (final m in metas) m.toJson()],
        };
    final folders = await store.loadFolders();
    final mine = doc(folders);
    final hash = _md5(utf8.encode(jsonEncode(mine)));
    final remote = _remote[key];
    final changed = _state.hashes[key] != hash;
    if (!changed && remote != null && remote.md5 != null && remote.md5 == _state.knownRemote(key)) return metas.length;
    if (base != null) mine[kSyncField] = versionOf(jsonDecode(utf8.decode(base)) as Json);
    final done = await _twoWay.sync(
      key: key,
      name: 'library.json',
      props: {'kind': 'library'},
      remote: remote,
      knownMd5: _state.knownRemote(key),
      base: base,
      local: utf8.encode(jsonEncode(mine)),
      changed: changed,
      kind: DocKind.library,
    );
    if (done == null) {
      _state.hashes[key] = hash;
      return metas.length;
    }
    if (done.uploaded) _uploaded++;
    final merged = [
      for (final f in (jsonDecode(utf8.decode(done.bytes)) as Json)['folders'] as List) Folder.fromJson(f as Json)
    ];
    // Folders made here while this was syncing stay.
    final before = {for (final f in folders) f.id};
    merged.addAll((await store.loadFolders()).where((f) => !before.contains(f.id) && !merged.any((m) => m.id == f.id)));
    if (!same([for (final f in merged) f.toJson()], [for (final f in folders) f.toJson()])) {
      await store.saveFolders(merged);
      _received++;
    }
    await baseFile.writeAsBytes(done.bytes);
    _state.remotes[key] = done.file.md5;
    _state.hashes[key] = _md5(utf8.encode(jsonEncode(doc(merged))));
    return metas.length;
  }

  /// The handwriting font. It is one thing rather than many, so when two
  /// tablets both changed it the newest one wins.
  Future<void> _syncHandwriting() async {
    const key = 'handwriting';
    final mine = await store.loadHandwriting(), remote = _remote[key];
    if (mine == null && remote == null) return;
    final bytes = mine == null ? null : utf8.encode(jsonEncode(mine.toJson()));
    final hash = bytes == null ? null : _md5(bytes);
    final newHere = hash != null && _state.hashes[key] != hash;
    if (remote != null && (hash == null || remote.md5 != _state.knownRemote(key))) {
      HandDoc? theirs;
      try {
        theirs = HandDoc.fromJson(jsonDecode(utf8.decode(await api.download(remote.id))) as Json);
      } catch (e) {
        if (e is DriveError) rethrow;
        // Damaged, or from a newer version: keep what is here.
      }
      if (theirs != null && (mine == null || !newHere || theirs.updatedAt.isAfter(mine.updatedAt))) {
        await store.saveHandwriting(theirs);
        await handwriting.load(store);
        _state.hashes[key] = _md5(utf8.encode(jsonEncode(theirs.toJson())));
        _state.remotes[key] = remote.md5;
        _received++;
        return;
      }
    }
    if (bytes == null || (remote != null && !newHere && remote.md5 == _state.knownRemote(key))) return;
    final sent = _remote[key] = await api.put(
        id: remote?.id,
        name: 'handwriting.json',
        parent: _folder,
        bytes: bytes,
        mime: 'application/json',
        props: {'key': key});
    _state.hashes[key] = hash;
    _state.remotes[key] = sent.md5;
    _uploaded++;
  }

  /// Copies each recording's transcript into the "Notes transcripts" folder
  /// as a Google Doc (named after the notebook and recording), and trashes
  /// the Docs of recordings that were deleted.
  Future<int> _syncTranscripts(Map<String, dynamic> hashes) async {
    final files = await TranscriptFiles(store).all();
    final folder = (await api.findTranscripts())?.id ?? (files.isEmpty ? null : await api.createTranscripts());
    if (folder == null) return 0;
    final remote = {
      for (final f in await api.children(folder))
        if (f.key != null) f.key!: f
    };
    hashes.removeWhere((k, _) => k.startsWith('tr:') && !remote.containsKey(k));
    var n = 0;
    final live = <String>{};
    for (final f in files) {
      final id = f.uri.pathSegments.last.replaceAll('.txt', '');
      final key = 'tr:$id';
      live.add(key);
      final text = await f.readAsString();
      final bytes = utf8.encode(text);
      final h = md5.convert(bytes).toString();
      if (remote.containsKey(key) && hashes[key] == h) continue;
      final title = text.split('\n').first.trim();
      final fid = await api.upload(
          id: remote[key]?.id,
          name: title.isEmpty ? 'Transcript' : title,
          parent: folder,
          bytes: bytes,
          mime: 'text/plain',
          driveMime: 'application/vnd.google-apps.document',
          props: {'key': key, 'kind': 'transcript'});
      remote[key] = DriveFile(fid, title, {'key': key}, DateTime.now());
      hashes[key] = h;
      n++;
    }
    for (final e in remote.entries.toList()) {
      if (live.contains(e.key) || !hashes.containsKey(e.key)) continue;
      await api.trash(e.value.id);
      hashes.remove(e.key);
    }
    return n;
  }

  static String mimeOf(String name) {
    final ext = name.split('.').last.toLowerCase();
    return switch (ext) {
      'png' => 'image/png',
      'jpg' || 'jpeg' => 'image/jpeg',
      'webp' => 'image/webp',
      'pdf' => 'application/pdf',
      'm4a' || 'aac' => 'audio/mp4',
      'json' => 'application/json',
      _ => 'application/octet-stream',
    };
  }
}

/// Written into library.json. From 2 on, the tablet merges what the website
/// changed; an older app would overwrite it, so the website only edits when
/// it sees this.
const kLibraryVersion = 2;

/// What the sync needs to know about a saved notebook, worked out off the
/// screen's thread.
({Set<String> assets, NotebookMeta meta}) _digest(Uint8List bytes) {
  final j = jsonDecode(utf8.decode(bytes)) as Json;
  return (assets: assetsIn(j), meta: Notebook.fromJson(j).meta);
}

Json _decode(Uint8List bytes) => jsonDecode(utf8.decode(bytes)) as Json;

(Uint8List, String) _readHashed(String path) {
  final bytes = File(path).readAsBytesSync();
  return (bytes, md5.convert(bytes).toString());
}

/// The synced copy plus what was written here while it was syncing.
Uint8List _catchUp((Uint8List, Uint8List, Uint8List) v) {
  final synced = _decode(v.$3);
  return utf8.encode(jsonEncode(applyEdits(_decode(v.$1), _decode(v.$2), synced)..[kSyncField] = synced[kSyncField]));
}
