import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../audio/transcript_files.dart';
import '../data/local_store.dart';
import 'drive_api.dart';

/// What one sync did.
class SyncResult {
  SyncResult(this.uploaded, this.removed, this.notebooks);
  final int uploaded;
  final int removed;
  final int notebooks;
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
  Map<String, dynamic> get hashes => (raw['hashes'] as Map<String, dynamic>?) ?? (raw['hashes'] = <String, dynamic>{});

  /// Day each notebook last had a version kept for good ('nb:ID' -> 2026-12-12).
  Map<String, dynamic> get kept => (raw['kept'] as Map<String, dynamic>?) ?? (raw['kept'] = <String, dynamic>{});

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

/// Copies the library to the "Notes sync" folder in Google Drive so the
/// website can show it. Layout, all flat in one folder:
///   `library.json`             folders + notebook summaries (key `library`)
///   `ID.notebook.json`         one per notebook (key `nb:ID`)
///   `ID__NAME`                 images and PDF pages (key `asset:ID/NAME`)
/// Only changed files are uploaded; notebooks deleted on the tablet are moved
/// to the Drive trash.
class DriveSync {
  DriveSync(this.store, this.api);
  final LocalStore store;
  final DriveApi api;

  static bool _running = false;
  static bool get running => _running;

  Future<SyncResult> run() async {
    if (_running) throw DriveError('A sync is already running.');
    _running = true;
    try {
      return await _run();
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

  Future<SyncResult> _run() async {
    final state = await SyncState.load(store);
    final folder = (await api.findFolder())?.id ?? await api.createFolder();
    final remote = {
      for (final f in await api.children(folder))
        if (f.key != null) f.key!: f
    };
    final hashes = state.hashes;
    hashes.removeWhere((k, _) => !k.startsWith('tr:') && !remote.containsKey(k));
    var uploaded = 0, removed = 0;

    Future<void> put(String key, String name, List<int> bytes, String mime, Map<String, String> props) async {
      final h = md5.convert(bytes).toString();
      if (remote.containsKey(key) && hashes[key] == h) return;
      final id = await api.upload(
          id: remote[key]?.id, name: name, parent: folder, bytes: bytes, mime: mime, props: {'key': key, ...props});
      remote[key] = DriveFile(id, name, {'key': key}, DateTime.now());
      hashes[key] = h;
      uploaded++;
    }

    final all = await store.listNotebooks();
    final metas = all.where((m) => m.deletedAt == null).toList();
    final binned = {for (final m in all.where((m) => m.deletedAt != null)) m.id};
    final live = <String>{'library'};
    for (final m in metas) {
      final nbFile = File('${store.notebookDir(m.id).path}/notebook.json');
      if (!await nbFile.exists()) continue;
      final key = 'nb:${m.id}';
      live.add(key);
      final before = uploaded;
      await put(key, '${m.id}.notebook.json', await nbFile.readAsBytes(), 'application/json',
          {'kind': 'notebook', 'nb': m.id});
      // Version history: one version a day is kept for good; Drive keeps the
      // rest for 30 days.
      final today = DateTime.now().toIso8601String().substring(0, 10);
      if (uploaded > before && state.kept[key] != today) {
        try {
          await api.keepLatest(remote[key]!.id);
          state.kept[key] = today;
        } catch (_) {}
      }
      final dir = store.assetsDir(m.id);
      if (!await dir.exists()) continue;
      await for (final e in dir.list()) {
        if (e is! File) continue;
        final name = e.uri.pathSegments.last;
        final akey = 'asset:${m.id}/$name';
        live.add(akey);
        // Assets never change once written, so upload each one only once.
        if (remote.containsKey(akey)) continue;
        await put(akey, '${m.id}__$name', await e.readAsBytes(), _mime(name), {'kind': 'asset', 'nb': m.id});
      }
    }

    uploaded += await _syncTranscripts(hashes);

    final library = jsonEncode({
      'version': 1,
      'folders': [for (final f in await store.loadFolders()) f.toJson()],
      'notebooks': [for (final m in metas) m.toJson()],
    });
    await put('library', 'library.json', utf8.encode(library), 'application/json', {'kind': 'library'});

    for (final e in remote.entries.toList()) {
      if (live.contains(e.key)) continue;
      // Only tidy up what this device put there. On a new or reinstalled
      // tablet the library starts empty, and Drive holds the only copy.
      if (!hashes.containsKey(e.key)) continue;
      // A notebook that is here but can't be read needs its copy in Drive.
      final id = e.key.split(':').last.split('/').first;
      if (!live.contains('nb:$id') && !binned.contains(id) && await store.hasNotebook(id)) continue;
      await api.trash(e.value.id);
      hashes.remove(e.key);
      removed++;
    }

    state
      ..lastSync = DateTime.now()
      ..notebooks = metas.length;
    await state.saveProgress(store);
    return SyncResult(uploaded, removed, metas.length);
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

  static String _mime(String name) {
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
