import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

import '../models/models.dart';

// Everything lives on the device:
//   notebooks/<id>/notebook.json   full notebook (pages, ink, text)
//   notebooks/<id>/meta.json       small summary for the library
//   notebooks/<id>/assets/         imported PDF pages and pictures
//   folders.json                   the folder tree
class LocalStore {
  LocalStore._(this.base) : root = Directory('${base.path}/notebooks');

  /// For tests: store everything under [base].
  LocalStore.at(this.base) : root = Directory('${base.path}/notebooks');

  final Directory base;
  final Directory root;

  static Future<LocalStore> open() async {
    final docs = await getApplicationDocumentsDirectory();
    final s = LocalStore._(docs);
    await s.root.create(recursive: true);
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
  File get _foldersFile => File('${base.path}/folders.json');

  // ---- folders -------------------------------------------------------------

  Future<List<Folder>> loadFolders() async {
    final f = _foldersFile;
    if (!await f.exists()) return [];
    try {
      final list = jsonDecode(await f.readAsString()) as List;
      return [for (final j in list) Folder.fromJson(j as Map<String, dynamic>)];
    } catch (_) {
      return [];
    }
  }

  static Future<List<Folder>> decodeFolders(String json) async {
    final list = jsonDecode(json) as List;
    return [for (final j in list) Folder.fromJson(j as Map<String, dynamic>)];
  }

  /// App-wide page templates made from PDFs.
  Directory get templatesDir => Directory('${base.path}/templates');

  Future<void> saveFolders(List<Folder> folders) =>
      _atomicWrite(_foldersFile, jsonEncode([for (final f in folders) f.toJson()]));

  // ---- small UI preferences (toolbar position etc.) ----------------------------

  File get _prefsFile => File('${base.path}/prefs.json');

  Future<Map<String, dynamic>> loadPrefs() async {
    try {
      if (await _prefsFile.exists()) return jsonDecode(await _prefsFile.readAsString()) as Map<String, dynamic>;
    } catch (_) {}
    return {};
  }

  Future<void> savePrefs(Map<String, dynamic> prefs) async {
    final json = jsonEncode(prefs);
    await _atomicWrite(_prefsFile, json);
    onPrefs?.call(json);
  }

  /// Called after the preferences were saved (the website keeps them in the
  /// browser then).
  void Function(String json)? onPrefs;

  // ---- notebooks -------------------------------------------------------------

  Future<List<NotebookMeta>> listNotebooks() async {
    await root.create(recursive: true);
    final out = <NotebookMeta>[];
    await for (final e in root.list()) {
      if (e is! Directory) continue;
      final meta = File('${e.path}/meta.json');
      try {
        final j = await meta.exists() ? jsonDecode(await meta.readAsString()) as Map<String, dynamic> : null;
        if (j != null && j['v'] == NotebookMeta.version) {
          out.add(NotebookMeta.fromJson(j));
        } else if (await File('${e.path}/notebook.json').exists()) {
          // Older notebooks without a summary: build one.
          final nb = await loadNotebook(e.uri.pathSegments.where((s) => s.isNotEmpty).last);
          if (nb != null) {
            await _writeMeta(nb.meta);
            out.add(nb.meta);
          }
        } else if (j != null) {
          out.add(NotebookMeta.fromJson(j));
        }
      } catch (_) {
        // Skip a damaged notebook rather than break the library.
      }
    }
    out.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return out;
  }

  Future<Notebook?> loadNotebook(String id) async {
    final f = notebookFile(id);
    if (!await f.exists()) await onMissing?.call(id);
    if (!await f.exists()) return null;
    return Notebook.fromJson(jsonDecode(await f.readAsString()) as Map<String, dynamic>);
  }

  Future<void> save(Notebook nb, {bool touch = true}) async {
    if (touch) nb.updatedAt = DateTime.now();
    await notebookDir(nb.id).create(recursive: true);
    // Written in pieces straight to the file: no 10 MB string in memory.
    final f = File('${notebookDir(nb.id).path}/notebook.json');
    final tmp = File('${f.path}.${newId()}.tmp');
    final sink = tmp.openWrite();
    final out = _Chunked(sink);
    nb.writeJson(out);
    out.flush();
    await sink.close();
    await tmp.rename(f.path);
    await _writeMeta(nb.meta);
    onSaved?.call(nb.id);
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
    await _atomicWriteBytes(syncedFile(id), bytes);
  }

  /// Replaces a notebook with a synced copy.
  Future<void> adopt(String id, Uint8List bytes, NotebookMeta meta) async {
    await notebookDir(id).create(recursive: true);
    await _atomicWriteBytes(notebookFile(id), bytes);
    await _writeMeta(meta);
  }

  Future<void> _writeMeta(NotebookMeta meta) =>
      _atomicWrite(File('${notebookDir(meta.id).path}/meta.json'), jsonEncode(meta.toJson()));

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

  Future<void> _atomicWriteBytes(File f, Uint8List bytes) async {
    final tmp = File('${f.path}.${newId()}.tmp');
    await tmp.writeAsBytes(bytes);
    await tmp.rename(f.path);
  }

  Future<void> _atomicWrite(File f, String text) async {
    final tmp = File('${f.path}.${newId()}.tmp');
    await tmp.writeAsString(text);
    await tmp.rename(f.path);
  }
}

/// Gathers small pieces of text into big chunks before handing them to a
/// file: one write per 256 KB instead of one per stroke.
class _Chunked implements StringSink {
  _Chunked(this.sink);
  final IOSink sink;
  final _buf = StringBuffer();

  void flush() {
    if (_buf.isEmpty) return;
    sink.write(_buf.toString());
    _buf.clear();
  }

  void _check() {
    if (_buf.length > 1 << 18) flush();
  }

  @override
  void write(Object? object) {
    _buf.write(object);
    _check();
  }

  @override
  void writeAll(Iterable<dynamic> objects, [String separator = '']) {
    _buf.writeAll(objects, separator);
    _check();
  }

  @override
  void writeCharCode(int charCode) => _buf.writeCharCode(charCode);

  @override
  void writeln([Object? object = '']) {
    _buf.writeln(object);
    _check();
  }
}
