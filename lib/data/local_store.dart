import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:path_provider/path_provider.dart';

import '../hand/hand_doc.dart';
import '../models/models.dart';

// Everything lives on the device:
//   notebooks/<id>/notebook.json   full notebook (pages, ink, text)
//   notebooks/<id>/meta.json       small summary for the library
//   notebooks/<id>/assets/         imported PDF pages and pictures
//   folders.json                   the folder tree
//   handwriting.json               the letters of your handwriting font
//   desk.json                      where everything lies on the desk
//   *.bak                          the version before the last save, read when
//                                  the current file is missing or damaged
class LocalStore {
  /// Names of asset files still being written (a recording in progress).
  /// Drive sync waits for them, since it uploads each asset only once.
  static final Set<String> unfinishedAssets = {};

  LocalStore._(this.base) : root = Directory('${base.path}/notebooks');

  /// For tests: store everything under [base].
  LocalStore.at(this.base) : root = Directory('${base.path}/notebooks');

  final Directory base;
  final Directory root;

  static Future<LocalStore> open() async {
    final docs = await getApplicationDocumentsDirectory();
    final s = LocalStore._(docs);
    await s.root.create(recursive: true);
    await s.cleanUp(); // before anything is being saved
    return s;
  }

  Directory notebookDir(String id) => Directory('${root.path}/$id');
  Directory assetsDir(String id) => Directory('${root.path}/$id/assets');
  File notebookFile(String id) => File('${notebookDir(id).path}/notebook.json');

  /// The notebook as it was after its last sync: what both this device and
  /// Drive had, so the next sync can tell who changed what.
  File syncedFile(String id) => File('${notebookDir(id).path}/synced.json');
  File get syncedLibraryFile => File('${base.path}/library_synced.json');
  File assetFile(String notebookId, String name) => File('${assetsDir(notebookId).path}/$name');
  File get _handwritingFile => File('${base.path}/handwriting.json');
  File get _foldersFile => File('${base.path}/folders.json');

  // ---- folders -------------------------------------------------------------

  Future<List<Folder>> loadFolders() async => await _read(_foldersFile, (text) => _foldersFrom(text)) ?? [];

  static List<Folder> _foldersFrom(String json) =>
      [for (final j in jsonDecode(json) as List) Folder.fromJson(j as Map<String, dynamic>)];

  static Future<List<Folder>> decodeFolders(String json) async => _foldersFrom(json);

  /// App-wide page templates made from PDFs.
  Directory get templatesDir => Directory('${base.path}/templates');

  Future<void> saveFolders(List<Folder> folders) => _replace(
      _foldersFile,
      [
        jsonEncode([for (final f in folders) f.toJson()])
      ],
      keepOld: true);

  // ---- handwriting -------------------------------------------------------------

  Future<HandDoc?> loadHandwriting() =>
      _read(_handwritingFile, (text) => HandDoc.fromJson(jsonDecode(text) as Map<String, dynamic>));

  Future<void> saveHandwriting(HandDoc doc) => _replace(_handwritingFile, [jsonEncode(doc.toJson())], keepOld: true);

  // ---- the desk ----------------------------------------------------------------

  File get _deskFile => File('${base.path}/desk.json');

  /// Where the notebooks lie on the desk, or null when it was never opened.
  Future<Map<String, dynamic>?> loadDesk() async => _desk != null
      ? jsonDecode(_desk!) as Map<String, dynamic>
      : await _read(_deskFile, (text) => jsonDecode(text) as Map<String, dynamic>);

  /// The desk as last saved here: coming straight back to it must not find
  /// the version before, while the newest is still on its way to the disk.
  String? _desk;

  Future<void> saveDesk(Map<String, dynamic> desk) => _replace(_deskFile, [_desk = jsonEncode(desk)], keepOld: true);

  // ---- small UI preferences (toolbar position etc.) ----------------------------

  File get _prefsFile => File('${base.path}/prefs.json');

  /// The settings as they are now. Kept in memory, so changes made from
  /// different places at the same moment can't undo each other.
  Map<String, dynamic>? _prefs;

  Future<Map<String, dynamic>> _livePrefs() async {
    if (_prefs case final p?) return p;
    final read = await _read(_prefsFile, (text) => jsonDecode(text) as Map<String, dynamic>) ?? <String, dynamic>{};
    return _prefs ??= read;
  }

  /// A copy of the settings. To change them, use [updatePrefs].
  Future<Map<String, dynamic>> loadPrefs() async => jsonDecode(jsonEncode(await _livePrefs())) as Map<String, dynamic>;

  /// Changes some settings and saves them; everything else stays as it is.
  Future<void> updatePrefs(void Function(Map<String, dynamic> prefs) change) async {
    final p = await _livePrefs();
    change(p);
    await _replace(_prefsFile, [jsonEncode(p)], keepOld: true);
    onPrefs?.call(jsonEncode(p));
  }

  /// Reads the settings from disk again (after a backup was restored).
  void forgetPrefs() => _prefs = null;

  /// Called after the settings were saved (the website keeps them in the
  /// browser then).
  void Function(String json)? onPrefs;

  // ---- notebooks -------------------------------------------------------------

  Future<List<NotebookMeta>> listNotebooks() async {
    await root.create(recursive: true);
    await Future.wait(_saving.values.toList()); // summaries of what was just closed
    final out = <NotebookMeta>[];
    await for (final e in root.list()) {
      if (e is! Directory) continue;
      final id = e.uri.pathSegments.where((s) => s.isNotEmpty).last;
      try {
        final meta = await _read(
            File('${e.path}/meta.json'), (text) => NotebookMeta.fromJson(jsonDecode(text) as Map<String, dynamic>));
        if (meta != null && meta.current) {
          out.add(meta);
        } else if (await hasNotebook(id)) {
          // No summary, an older kind or a damaged one: build it again.
          final nb = await loadNotebook(id);
          if (nb != null) {
            await _writeMeta(nb.meta);
            out.add(nb.meta);
          }
        } else if (meta != null) {
          out.add(meta);
        }
      } catch (_) {
        // Skip a damaged notebook rather than break the library.
      }
    }
    out.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return out;
  }

  /// Whether the notebook's pages are on this device, readable or not.
  Future<bool> hasNotebook(String id) async {
    final f = notebookFile(id);
    return await f.exists() || await _backupOf(f).exists();
  }

  /// Files bigger than this are read and written off the UI thread, so a
  /// thick notebook never freezes the pen.
  static const _bigFile = 200 << 10;

  /// Browsers have no isolates; there everything runs in place.
  static Future<T> _aside<T>(FutureOr<T> Function() job) async => kIsWeb ? await job() : await Isolate.run(job);

  /// Null when there is no such notebook. Throws when it is there but
  /// neither the file nor the version before it can be read.
  Future<Notebook?> loadNotebook(String id) async {
    await _saving[id]; // just closed: wait for its last save
    if (!await hasNotebook(id)) await onMissing?.call(id);
    final f = notebookFile(id);
    Object? problem;
    for (final from in [f, _backupOf(f)]) {
      if (!await from.exists()) continue;
      try {
        final path = from.path;
        return await from.length() < _bigFile
            ? _decodeNotebook(await from.readAsString())
            : await _aside(() => _readNotebook(path));
      } catch (e) {
        problem ??= e;
      }
    }
    if (problem != null) throw problem;
    return null;
  }

  static Notebook _decodeNotebook(String text) => Notebook.fromJson(jsonDecode(text) as Map<String, dynamic>);

  static Notebook _readNotebook(String path) => _decodeNotebook(File(path).readAsStringSync());

  /// Saves on their way to disk, by notebook.
  final _saving = <String, Future<void>>{};

  Future<void> save(Notebook nb, {bool touch = true}) {
    if (touch) nb.updatedAt = DateTime.now();
    final job = _save(nb);
    final quiet = job.then<void>((_) {}, onError: (_) {});
    _saving[nb.id] = quiet;
    quiet.whenComplete(() {
      if (identical(_saving[nb.id], quiet)) _saving.remove(nb.id);
    });
    return job;
  }

  Future<void> _save(Notebook nb) async {
    await notebookDir(nb.id).create(recursive: true);
    final out = _Pieces();
    nb.writeJson(out);
    final meta = nb.meta;
    await _replace(notebookFile(nb.id), out.done(), keepOld: true);
    await _writeMeta(meta);
    onSaved?.call(nb.id);
  }

  /// Marks the notebook as just used without writing its pages again.
  Future<void> touch(Notebook nb) async {
    if (!await notebookDir(nb.id).exists()) return;
    nb.updatedAt = DateTime.now();
    await _writeMeta(nb.meta);
  }

  /// Saves library-only changes (title, folder, cover, favorite).
  Future<void> saveMeta(NotebookMeta meta) async {
    final nb = await loadNotebook(meta.id);
    if (nb == null) return;
    nb
      ..title = meta.title
      ..folderId = meta.folderId
      ..favorite = meta.favorite
      ..design = meta.design
      ..tags = [...meta.tags]
      ..deletedAt = meta.deletedAt
      ..lockHash = meta.lockHash
      ..examDate = meta.examDate;
    if (meta.updatedAt.isAfter(nb.updatedAt)) nb.updatedAt = meta.updatedAt;
    await save(nb, touch: false);
  }

  /// Called with a notebook's id after it was saved (the website sends it to
  /// Drive then).
  void Function(String id)? onSaved;

  /// Called before loading a notebook that isn't here (the website gets it
  /// from Drive then).
  Future<void> Function(String id)? onMissing;

  Future<void> writeSynced(String id, Uint8List bytes) async {
    await notebookDir(id).create(recursive: true);
    await _swap(syncedFile(id), (tmp) => tmp.writeAsBytes(bytes, flush: true));
  }

  /// Replaces a notebook with a synced copy. [onlyIf] is asked at the last
  /// moment; when it says no, nothing changes and this returns false.
  Future<bool> adopt(String id, Uint8List bytes, NotebookMeta meta, {bool Function()? onlyIf}) async {
    await _saving[id];
    await notebookDir(id).create(recursive: true);
    final done =
        await _swap(notebookFile(id), (tmp) => tmp.writeAsBytes(bytes, flush: true), keepOld: true, onlyIf: onlyIf);
    if (done) await _writeMeta(meta);
    return done;
  }

  Future<void> _writeMeta(NotebookMeta meta) =>
      _replace(File('${notebookDir(meta.id).path}/meta.json'), [jsonEncode(meta.toJson())]);

  /// Moves a notebook to the trash. It can be restored for 30 days.
  Future<void> trash(NotebookMeta meta) async {
    meta.deletedAt = DateTime.now();
    await saveMeta(meta);
  }

  Future<void> restore(NotebookMeta meta) async {
    meta.deletedAt = null;
    await saveMeta(meta);
  }

  static const trashDays = 30;

  /// Deletes for good anything that has been in the trash for 30 days.
  Future<int> emptyOldTrash(List<NotebookMeta> all, {DateTime? now}) async {
    final cutoff = (now ?? DateTime.now()).subtract(const Duration(days: trashDays));
    var n = 0;
    for (final m in all.where((m) => m.deletedAt != null && m.deletedAt!.isBefore(cutoff)).toList()) {
      await delete(m.id);
      all.remove(m);
      n++;
    }
    return n;
  }

  /// Deletes for good, with all its pages and pictures.
  Future<void> delete(String id) async {
    await _saving[id];
    final dir = notebookDir(id);
    if (await dir.exists()) await dir.delete(recursive: true);
  }

  Future<Notebook?> duplicate(String id) async {
    final nb = await loadNotebook(id);
    if (nb == null) return null;
    final copy = Notebook.fromJson({...nb.toJson(), 'id': newId(), 'title': '${nb.title} copy'});
    final src = assetsDir(id);
    if (await src.exists()) {
      final dst = assetsDir(copy.id);
      await dst.create(recursive: true);
      await for (final f in src.list()) {
        if (f is File) await f.copy('${dst.path}/${f.uri.pathSegments.last}');
      }
    }
    await save(copy);
    return copy;
  }

  Future<String> addAsset(String notebookId, Uint8List bytes, String ext) async {
    final dir = assetsDir(notebookId);
    await dir.create(recursive: true);
    final name = '${newId()}.$ext';
    await File('${dir.path}/$name').writeAsBytes(bytes);
    return name;
  }

  // ---- files -----------------------------------------------------------------

  static File _backupOf(File f) => File('${f.path}.bak');

  /// Reads [f], or the version before it when it is missing or damaged.
  /// Null when neither can be read.
  Future<T?> _read<T>(File f, T Function(String text) decode) async {
    for (final from in [f, _backupOf(f)]) {
      try {
        if (from.existsSync()) return decode(await from.readAsString());
      } catch (_) {}
    }
    return null;
  }

  /// Writes started per file, and the newest one that reached the disk.
  final _started = <String, int>{}, _landed = <String, int>{};

  Future<void> _replace(File f, List<String> pieces, {bool keepOld = false}) => _swap(f, (tmp) async {
        var size = 0;
        for (final p in pieces) {
          size += p.length;
        }
        if (size < _bigFile) {
          await tmp.writeAsString(pieces.join(), flush: true);
        } else {
          await _writeInBackground(tmp.path, pieces);
        }
      }, keepOld: keepOld);

  /// Swaps [f] for what [write] makes in one go: the new file is written and
  /// flushed next to it first, so a crash or a flat battery leaves the old
  /// version or the new one, never half of each. When two writes overlap, the
  /// one that started last wins. False when [onlyIf] said no at the end.
  Future<bool> _swap(File f, Future<void> Function(File tmp) write,
      {bool keepOld = false, bool Function()? onlyIf}) async {
    final path = f.path;
    final turn = _started[path] = (_started[path] ?? 0) + 1;
    final tmp = File('$path.${newId()}.tmp');
    try {
      await write(tmp);
      if (onlyIf != null && !onlyIf()) {
        await tmp.delete();
        return false;
      }
      if ((_landed[path] ?? 0) > turn) {
        await tmp.delete();
        return true;
      }
      _landed[path] = turn;
      if (keepOld && f.existsSync()) f.renameSync(_backupOf(f).path);
      tmp.renameSync(path);
      return true;
    } catch (_) {
      try {
        if (tmp.existsSync()) tmp.deleteSync();
      } catch (_) {}
      rethrow;
    }
  }

  static Future<void> _writeInBackground(String path, List<String> pieces) => _aside(() {
        final f = File(path).openSync(mode: FileMode.write);
        try {
          for (final p in pieces) {
            f.writeFromSync(utf8.encode(p));
          }
          f.flushSync();
        } finally {
          f.closeSync();
        }
      });

  /// Removes half-written files left behind if the app was stopped mid-save.
  Future<void> cleanUp() async {
    try {
      await for (final e in base.list()) {
        if (e is File && e.path.endsWith('.tmp')) await e.delete();
      }
      await for (final d in root.list()) {
        if (d is! Directory) continue;
        await for (final e in d.list()) {
          if (e is File && e.path.endsWith('.tmp')) await e.delete();
        }
      }
    } catch (_) {}
  }
}

/// Gathers small pieces of text into 256 KB ones, ready to be written.
class _Pieces implements StringSink {
  final _out = <String>[];
  var _buf = StringBuffer();

  List<String> done() {
    if (_buf.isNotEmpty) _cut();
    return _out;
  }

  void _cut() {
    _out.add(_buf.toString());
    _buf = StringBuffer();
  }

  @override
  void write(Object? object) {
    _buf.write(object);
    if (_buf.length > 1 << 18) _cut();
  }

  @override
  void writeAll(Iterable<dynamic> objects, [String separator = '']) => write(objects.join(separator));

  @override
  void writeCharCode(int charCode) => _buf.writeCharCode(charCode);

  @override
  void writeln([Object? object = '']) => write('$object\n');
}
