import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../canvas/notebook_controller.dart';
import '../data/local_store.dart';
import '../errors.dart';
import '../hand/hand_doc.dart';
import '../hand/handwriting.dart';
import '../models/models.dart';
import '../sync/drive_api.dart';
import '../sync/drive_sync.dart' show DriveSync, kLibraryVersion;
import '../sync/merge.dart';
import '../sync/two_way.dart';
import '../widgets/asset_image.dart' show assetTries;
import 'drafts.dart';

/// Whether what was written is safe in Drive.
enum SaveState { saved, saving, waiting, signedOut }

/// The notes as the website works with them: the library list, the notebooks
/// opened in this tab, and everything it takes to send edits to Drive and
/// bring in what the tablet changed.
class WebNotes extends ChangeNotifier {
  WebNotes(this.api, this.store, this.drafts, {String? device}) : _device = device ?? _newDevice() {
    store
      ..onSaved = _saved
      ..onPrefs = _keepPrefs
      ..onMissing = _bringIn;
  }

  final DriveApi api;
  final LocalStore store;
  final Drafts drafts;

  /// This page's name in the save counters: new each time the site is
  /// opened, so two tabs never count as one. Starts with the day.
  final String _device;
  static String _newDevice() {
    final d = DateTime.now().toUtc();
    String two(int n) => n.toString().padLeft(2, '0');
    return 'web-${d.year}${two(d.month)}${two(d.day)}-${newId().substring(0, 8)}';
  }

  /// How long after the last edit it goes to Drive, and the longest it waits
  /// while you keep writing.
  static Duration pause = const Duration(seconds: 3);
  static Duration longest = const Duration(seconds: 15);

  late String _folder;
  Map<String, DriveFile> files = {};
  List<Folder> folders = [];
  List<NotebookMeta> notebooks = [];
  DateTime? updated;

  /// False while the tablet still runs a version that would overwrite edits
  /// made here.
  bool canEdit = false;

  /// What each document was after its last sync in this tab.
  final _base = <String, Uint8List>{};
  final _known = <String, String?>{};
  final _dirty = <String>{};
  final _drafted = <String>{};
  final _sentHere = <String>{};
  Uint8List? _libraryAsSent;

  SaveState state = SaveState.saved;
  String? problem;
  bool _disposed = false;

  bool get unsaved => _dirty.isNotEmpty;

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _timer?.cancel();
    _poll?.cancel();
    super.dispose();
  }

  void _show(SaveState s, [String? why]) {
    if (_disposed || (s == state && why == problem)) return;
    state = s;
    problem = why;
    notifyListeners();
  }

  // ---- the library -----------------------------------------------------------

  /// Reads the library from Drive. False when nothing has synced yet.
  Future<bool> load() async {
    await store.root.create(recursive: true);
    final folder = await api.findFolder();
    if (folder == null) return false;
    _folder = folder.id;
    files = _byKey(await api.children(_folder));
    final lib = files['library'];
    if (lib == null) return false;
    await _takeLibrary(await api.download(lib.id), lib);
    await _restoreDrafts();
    unawaited(_takeHandwriting());
    // Made on the website, but the list never got sent.
    for (final e in files.entries.toList()) {
      if (!e.key.startsWith('nb:') || notebooks.any((m) => 'nb:${m.id}' == e.key)) continue;
      final nb = await _read(e.key.substring(3));
      if (nb != null && nb.deletedAt == null) _setMeta(nb.meta);
    }
    notifyListeners();
    return true;
  }

  /// The handwriting font made on the tablet. Text shows in the normal font
  /// until it is here, and if it can't be read.
  Future<void> _takeHandwriting() async {
    const key = 'handwriting';
    final f = files[key];
    if (f == null || f.md5 == _known[key]) return;
    try {
      final j = jsonDecode(utf8.decode(await api.download(f.id))) as Json;
      if (_disposed) return;
      await handwriting.use(HandDoc.fromJson(j));
      _known[key] = f.md5;
    } catch (_) {
      // The next check tries again.
    }
  }

  static Map<String, DriveFile> _byKey(List<DriveFile> list) => {
        for (final f in list)
          if (f.key != null) f.key!: f
      };

  Future<void> _takeLibrary(Uint8List bytes, DriveFile file) async {
    final j = jsonDecode(utf8.decode(bytes)) as Json;
    canEdit = ((j['version'] as num?) ?? 1) >= kLibraryVersion;
    _base['library'] = bytes;
    _known['library'] = file.md5;
    updated = file.modified ?? updated;
    folders = [for (final f in (j['folders'] as List?) ?? const []) Folder.fromJson(f as Json)];
    notebooks = [
      for (final m in (j['notebooks'] as List?) ?? const [])
        if (files.containsKey('nb:${(m as Json)['id']}') || _dirty.contains('nb:${m['id']}')) NotebookMeta.fromJson(m)
    ];
    _libraryAsSent = _libraryBytes();
    _sort();
    await store.saveFolders(folders);
    for (final m in notebooks) {
      await _writeMeta(m);
    }
  }

  void _sort() => notebooks.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));

  /// The store lists notebooks by these, for links and split screen.
  Future<void> _writeMeta(NotebookMeta m) async {
    final f = File('${store.notebookDir(m.id).path}/meta.json');
    await f.parent.create(recursive: true);
    await f.writeAsString(jsonEncode({...m.toJson(), 'v': NotebookMeta.version}));
  }

  void _setMeta(NotebookMeta m) {
    notebooks.removeWhere((x) => x.id == m.id);
    if (m.deletedAt == null) notebooks.add(m);
    _sort();
  }

  void _listed(NotebookMeta m) {
    if (_disposed) return;
    _setMeta(m);
    notifyListeners();
  }

  Uint8List _libraryBytes() => utf8.encode(jsonEncode({
        'version': kLibraryVersion,
        'folders': [for (final f in folders) f.toJson()],
        'notebooks': [
          for (final m in [...notebooks]..sort((a, b) => a.id.compareTo(b.id))) m.toJson()
        ],
      }));

  Future<Notebook> create({required String title, NotebookDesign? design, String? folderId}) async {
    final nb = Notebook(title: title, design: design, folderId: folderId);
    await store.save(nb);
    _listed(nb.meta);
    return nb;
  }

  /// Changes a notebook's title, cover, folder, star or tags, or trashes it.
  Future<void> change(String id, void Function(Notebook nb) edit) async {
    final open = NotebookController.live[id];
    final nb = open?.notebook ?? await this.open(id);
    edit(nb);
    open != null ? open.changed() : await store.save(nb);
    _listed(nb.meta);
  }

  Future<void> saveFolders(List<Folder> next) async {
    folders = next;
    await store.saveFolders(next);
    notifyListeners();
    _schedule();
  }

  // ---- opening ---------------------------------------------------------------

  /// The newest version of a notebook, ready to edit.
  Future<Notebook> open(String id) async {
    final key = 'nb:$id';
    await _oneAtATime(() async {
      if (_dirty.contains(key)) {
        try {
          await _sendNotebook(id);
        } catch (e) {
          _failed(e); // still opens, with what is here
        }
        return;
      }
      final known = files[key];
      if (known == null) return;
      try {
        final now = await api.file(known.id);
        files[key] = now;
        if (!_base.containsKey(key) || now.md5 != _known[key]) await _download(id, now);
      } catch (e) {
        if (e is DriveError && e.unauthorized) _failed(e);
        if (!_base.containsKey(key)) rethrow; // offline: the copy from before will do
      }
    });
    final nb = await _read(id);
    if (nb == null) throw DriveError('This notebook isn\'t in Drive any more.');
    return nb;
  }

  Future<Notebook?> _read(String id) => store.loadNotebook(id);

  /// For the store: gets a notebook it doesn't have.
  Future<void> _bringIn(String id) async {
    final f = files['nb:$id'];
    if (f != null) await _download(id, f);
  }

  Future<void> _download(String id, DriveFile f) async {
    final bytes = await api.download(f.id);
    await _take(id, bytes);
    _known['nb:$id'] = f.md5;
  }

  Future<void> _take(String id, Uint8List bytes) async {
    _base['nb:$id'] = bytes;
    final nb = Notebook.fromJson(jsonDecode(utf8.decode(bytes)) as Json);
    await store.adopt(id, bytes, nb.meta);
    _setMeta(nb.meta);
  }

  /// A picture or recording, by the path the store gives it.
  Future<Uint8List?> asset(String path) => _assets[path] ??= _asset(path).then((b) {
        _assets.remove(path); // it's a file now, or can be tried again
        return b;
      }, onError: (Object e) {
        _assets.remove(path);
        _missedAsset = true;
        if (e is DriveError && e.unauthorized) _failed(e);
        return null;
      });
  final _assets = <String, Future<Uint8List?>>{};
  bool _missedAsset = false;

  /// Drive answers again: pictures that failed to load get another try.
  void _retryAssets() {
    if (!_missedAsset) return;
    _missedAsset = false;
    assetTries++;
    for (final c in NotebookController.live.values) {
      c.changed(save: false);
    }
    notifyListeners();
  }

  Future<Uint8List?> _asset(String path) async {
    final parts = path.split('/');
    final key = 'asset:${parts[parts.length - 3]}/${parts.last}';
    final f = files[key] ?? (files = _byKey(await api.children(_folder)))[key];
    if (f == null) return null;
    final bytes = await api.download(f.id);
    final out = File(path);
    await out.parent.create(recursive: true);
    await out.writeAsBytes(bytes);
    return bytes;
  }

  // ---- saving ----------------------------------------------------------------

  Timer? _timer, _poll;
  DateTime? _since; // the first edit that isn't sent yet
  final _adopting = <String>{};

  /// The notebook screen saved [id] to the store.
  void _saved(String id) {
    if (_adopting.contains(id)) return; // that was a sync, not an edit
    _dirty.add('nb:$id');
    _show(SaveState.saving);
    unawaited(_draft(id));
    unawaited(_read(id).then((nb) {
      if (nb != null) _listed(nb.meta);
    }));
    _schedule();
  }

  void _schedule() {
    _since ??= DateTime.now();
    final left = longest - DateTime.now().difference(_since!);
    _timer?.cancel();
    _timer = Timer(left < pause ? (left.isNegative ? Duration.zero : left) : pause, send);
  }

  /// Keeps an unsent notebook in the browser until Drive has it.
  Future<void> _draft(String id) async {
    final key = 'nb:$id';
    try {
      final base = _base[key];
      if (base != null && _drafted.add(key)) await drafts.put('base:$id', base);
      final dir = store.assetsDir(id);
      if (await dir.exists()) {
        await for (final e in dir.list()) {
          final asset = 'asset:$id/${e.uri.pathSegments.last}';
          if (e is File && !files.containsKey(asset) && _drafted.add(asset)) {
            await drafts.put(asset, await e.readAsBytes());
          }
        }
      }
      if (_dirty.contains(key)) await drafts.put(key, await store.notebookFile(id).readAsBytes());
      if (!_dirty.contains(key)) await _clearDraft(id); // it got there meanwhile
    } catch (_) {
      // The browser won't store it (private window, full disk). It still
      // goes to Drive, and leaving the page asks first.
    }
  }

  Future<void> _clearDraft(String id) async {
    try {
      // The notebook first: a base on its own means nothing.
      await drafts.remove('nb:$id');
      _drafted.remove('nb:$id');
      await drafts.remove('base:$id');
      for (final a in _drafted.where((k) => k.startsWith('asset:$id/')).toList()) {
        await drafts.remove(a);
        _drafted.remove(a);
      }
    } catch (_) {}
  }

  void _keepPrefs(String json) => drafts.put('prefs', utf8.encode(json)).ignore();

  /// Pens, colours and the like from an earlier visit in this browser.
  Future<void> _restorePrefs(Uint8List bytes) async {
    try {
      final kept = jsonDecode(utf8.decode(bytes)) as Json;
      await store.updatePrefs((p) => p.addAll(kept));
    } catch (_) {}
  }

  /// Picks up what an earlier visit left in the browser: preferences, and
  /// edits it couldn't send.
  Future<void> _restoreDrafts() async {
    final Map<String, Uint8List> all;
    try {
      all = await drafts.all();
    } catch (_) {
      return;
    }
    if (all['prefs'] case final Uint8List p) await _restorePrefs(p);
    for (final e in all.entries.where((e) => e.key.startsWith('asset:'))) {
      final (id, name) = (e.key.substring(6, e.key.indexOf('/')), e.key.substring(e.key.indexOf('/') + 1));
      if (!all.containsKey('nb:$id') || files.containsKey(e.key)) continue;
      final f = store.assetFile(id, name);
      await f.parent.create(recursive: true);
      await f.writeAsBytes(e.value);
      _drafted.add(e.key);
    }
    for (final e in all.entries.where((e) => e.key.startsWith('nb:'))) {
      final id = e.key.substring(3);
      if (_dirty.contains(e.key) || NotebookController.live.containsKey(id)) continue;
      try {
        final nb = Notebook.fromJson(jsonDecode(utf8.decode(e.value)) as Json);
        await store.adopt(id, e.value, nb.meta);
        _setMeta(nb.meta);
      } catch (_) {
        continue; // unreadable: leave it where it is
      }
      if (all['base:$id'] case final Uint8List b) _base[e.key] = b;
      _known.remove(e.key); // Drive may have moved on: always compare
      _dirty.add(e.key);
      _drafted.add(e.key);
    }
    if (_dirty.isNotEmpty) {
      _show(SaveState.saving);
      _schedule();
    }
  }

  Future<void>? _busy;

  /// Runs [job] after whatever sync work is under way.
  Future<T> _oneAtATime<T>(Future<T> Function() job) {
    final before = _busy ?? Future<void>.value();
    final done = Completer<void>();
    _busy = done.future;
    return before.then((_) => job()).whenComplete(done.complete);
  }

  void _failed(Object e) {
    if (e is DriveError && e.unauthorized) {
      _show(SaveState.signedOut, e.message);
    } else {
      _show(SaveState.waiting, plainError(e));
      // Tries again by itself, so a dropped connection sorts itself out.
      _timer?.cancel();
      _timer = Timer(const Duration(seconds: 15), send);
    }
  }

  /// Sends everything that isn't in Drive yet. True when all of it is.
  Future<bool> send() => _oneAtATime(() async {
        _timer?.cancel();
        _since = null;
        if (_disposed || !canEdit) return false;
        try {
          for (final key in _dirty.toList()) {
            _show(SaveState.saving);
            await _sendNotebook(key.substring(3));
          }
          await _sendLibrary();
        } catch (e) {
          _failed(e);
          return false;
        }
        if (_dirty.isNotEmpty) {
          _schedule();
          return false;
        }
        _show(SaveState.saved);
        return true;
      });

  Future<void> _sendNotebook(String id) async {
    final key = 'nb:$id';
    final open = NotebookController.live[id];
    if (open != null && !await open.settled()) return _schedule();
    final sent = open?.notebook.toJson();
    final Uint8List bytes =
        open != null ? utf8.encode(open.notebook.toJsonText()) : await store.notebookFile(id).readAsBytes();

    var remote = files[key];
    if (remote != null) {
      try {
        remote = await api.file(remote.id);
      } on DriveError catch (e) {
        if (e.status != 404) rethrow;
        remote = null;
      }
      if (remote?.trashed ?? false) remote = null; // sent as a new file, with its edits
      if (remote == null) _known.remove(key);
    }
    await _sendAssets(id);
    final done = await TwoWay(api, _folder, _device).sync(
      key: key,
      name: '$id.notebook.json',
      props: {'kind': 'notebook', 'nb': id},
      remote: remote,
      knownMd5: _known[key],
      base: _base[key],
      local: bytes,
      changed: true,
    );
    if (done == null) {
      if (remote != null) files[key] = remote;
      _dirty.remove(key);
      return _clearDraft(id);
    }
    _base[key] = done.bytes;
    _known[key] = done.file.md5;
    files[key] = done.file;
    updated = DateTime.now();

    // Anything written while that was on its way counts as a new edit.
    var clean = true;
    _adopting.add(id);
    try {
      final now = NotebookController.live[id];
      if (now != null) {
        await now.settled(orElse: true);
        clean = now.applySynced(
            sent ?? jsonDecode(utf8.decode(bytes)) as Json, jsonDecode(utf8.decode(done.bytes)) as Json);
        await store.save(now.notebook, touch: false);
        _setMeta(now.notebook.meta);
      } else {
        final here = await store.notebookFile(id).readAsBytes();
        if (listEquals(here, bytes)) {
          await _take(id, done.bytes);
        } else {
          clean = false;
          final synced = jsonDecode(utf8.decode(done.bytes)) as Json;
          final merged =
              applyEdits(jsonDecode(utf8.decode(bytes)) as Json, jsonDecode(utf8.decode(here)) as Json, synced)
                ..[kSyncField] = synced[kSyncField];
          final nb = Notebook.fromJson(merged);
          await store.adopt(id, utf8.encode(jsonEncode(merged)), nb.meta);
          _setMeta(nb.meta);
        }
      }
    } finally {
      _adopting.remove(id);
    }
    if (clean) {
      _dirty.remove(key);
      await _clearDraft(id);
    } else {
      _dirty.add(key);
      _drafted.remove(key); // its base changed
      await _draft(id);
      _schedule();
    }
    if (!_disposed) notifyListeners();
  }

  Future<void> _sendAssets(String id) async {
    final dir = store.assetsDir(id);
    if (!await dir.exists()) return;
    await for (final e in dir.list()) {
      if (e is! File) continue;
      final name = e.uri.pathSegments.last, key = 'asset:$id/$name';
      if (files.containsKey(key)) continue;
      files[key] = await api.put(
          name: '${id}__$name',
          parent: _folder,
          bytes: await e.readAsBytes(),
          mime: DriveSync.mimeOf(name),
          props: {'key': key, 'kind': 'asset', 'nb': id});
      _sentHere.add(key);
    }
  }

  Future<void> _sendLibrary() async {
    final mine = _libraryBytes();
    if (listEquals(mine, _libraryAsSent)) return;
    var remote = files['library'];
    if (remote != null) remote = await api.file(remote.id);
    final base = _base['library'];
    final doc = jsonDecode(utf8.decode(mine)) as Json;
    if (base != null) doc[kSyncField] = versionOf(jsonDecode(utf8.decode(base)) as Json);
    final done = await TwoWay(api, _folder, _device).sync(
      key: 'library',
      name: 'library.json',
      props: {'kind': 'library'},
      remote: remote,
      knownMd5: _known['library'],
      base: base,
      local: utf8.encode(jsonEncode(doc)),
      changed: true,
      kind: DocKind.library,
    );
    if (done == null) {
      _libraryAsSent = mine;
      return;
    }
    files['library'] = done.file;
    if (listEquals(_libraryBytes(), mine)) {
      await _takeLibrary(done.bytes, done.file);
    } else {
      // Something changed in the meantime: it goes with the next one.
      _base['library'] = done.bytes;
      _known['library'] = done.file.md5;
      _schedule();
    }
    if (!_disposed) notifyListeners();
  }

  // ---- changes from the tablet -------------------------------------------------

  /// Looks every [every] for changes made on the tablet.
  void watch({Duration every = const Duration(seconds: 20)}) {
    _poll?.cancel();
    _poll = Timer.periodic(every, (_) => check());
  }

  /// Brings in what changed in Drive, into open notebooks too.
  Future<void> check() async {
    if (_disposed || state == SaveState.signedOut) return;
    try {
      await _oneAtATime(() async {
        final now = _byKey(await api.children(_folder));
        final before = files;
        // Drive's list can lag a moment behind: keep what this page sent.
        for (final e in before.entries) {
          if (_base.containsKey(e.key) || _sentHere.contains(e.key)) now.putIfAbsent(e.key, () => e.value);
        }
        files = now;
        for (final id in {...NotebookController.live.keys}) {
          final f = now['nb:$id'];
          if (f != null && f.md5 != _known['nb:$id'] && canEdit) await _sendNotebook(id);
        }
        await _takeHandwriting();
        final lib = now['library'];
        if (lib != null && lib.md5 != _known['library']) {
          if (listEquals(_libraryBytes(), _libraryAsSent)) {
            await _takeLibrary(await api.download(lib.id), lib);
          } else {
            await _sendLibrary();
          }
          if (!_disposed) notifyListeners();
        } else if (!setEquals(now.keys.toSet(), before.keys.toSet()) && !_disposed) {
          notifyListeners();
        }
      });
      if (_disposed) return;
      _retryAssets();
      if (_dirty.isEmpty) _show(SaveState.saved);
    } catch (e) {
      if (_dirty.isNotEmpty || (e is DriveError && e.unauthorized)) _failed(e);
    }
  }
}
