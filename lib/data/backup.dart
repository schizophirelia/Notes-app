import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import '../hand/handwriting.dart';
import 'local_store.dart';

/// Backups: everything (notebooks, pictures, folders, settings, templates)
/// in one .zip that you can save to Google Drive, Files or anywhere else
/// from the system save dialog, and restore later on any device.
class Backup {
  Backup(this.store);
  final LocalStore store;

  static const _marker = 'notes-backup.json';
  static const _hand = 'handwriting.json';

  /// Zips the whole library.
  Future<Uint8List> create() async {
    final archive = Archive();
    final base = store.base;
    archive.addFile(ArchiveFile.string(
        _marker, jsonEncode({'app': 'Notes', 'version': 1, 'createdAt': DateTime.now().toUtc().toIso8601String()})));
    await for (final e in base.list(recursive: true)) {
      if (e is! File) continue;
      final rel = e.path.substring(base.path.length + 1).replaceAll('\\', '/');
      if (!_included(rel)) continue;
      archive.addFile(ArchiveFile(rel, await e.length(), await e.readAsBytes()));
    }
    return Uint8List.fromList(ZipEncoder().encode(archive));
  }

  static bool _included(String rel) =>
      !rel.endsWith('.tmp') &&
      !rel.endsWith('.bak') &&
      (rel.startsWith('notebooks/') ||
          rel.startsWith('templates/') ||
          rel == 'folders.json' ||
          rel == 'desk.json' ||
          rel == 'prefs.json' ||
          rel == _hand);

  /// Restores a backup. Notebooks in the backup replace the same notebook on
  /// this device; everything else here is kept. Returns how many notebooks
  /// were restored.
  Future<int> restore(Uint8List zip) async {
    final archive = ZipDecoder().decodeBytes(zip);
    if (archive.findFile(_marker) == null) {
      throw const FormatException('That file is not a Notes backup.');
    }
    final notebooks = <String>{};
    for (final f in archive.files) {
      if (!f.isFile || f.name == _marker) continue;
      final rel = f.name;
      if (rel.contains('..') || rel.startsWith('/') || !_included(rel)) continue;
      final parts = rel.split('/');
      if (parts.first == 'notebooks' && parts.length > 2) notebooks.add(parts[1]);
      final out = File('${store.base.path}/$rel');
      await out.parent.create(recursive: true);
      if (rel == 'folders.json') {
        await _mergeFolders(f.content);
        continue;
      }
      // Keep this device's settings and desk.
      if ((rel == 'prefs.json' || rel == 'desk.json') && await out.exists()) continue;
      if (rel == _hand && (await store.loadHandwriting())?.glyphs.isNotEmpty == true) continue; // likewise
      await out.writeAsBytes(f.content);
    }
    store.forgetPrefs();
    await handwriting.load(store);
    return notebooks.length;
  }

  Future<void> _mergeFolders(List<int> bytes) async {
    final incoming = await LocalStore.decodeFolders(utf8.decode(bytes));
    final current = await store.loadFolders();
    final ids = {for (final f in current) f.id};
    await store.saveFolders([...current, ...incoming.where((f) => !ids.contains(f.id))]);
  }

  static String fileName() {
    final d = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    return 'Notes backup ${d.year}-${two(d.month)}-${two(d.day)}.zip';
  }
}
