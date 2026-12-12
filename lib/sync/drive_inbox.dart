import 'dart:io';

import 'package:flutter/foundation.dart';

import '../data/local_store.dart';
import 'drive_api.dart';

/// A PDF in the "Notes Inbox" Drive folder.
class InboxPdf {
  InboxPdf(this.file, {this.notebookId});
  final DriveFile file;

  /// The notebook it was imported into, if it was.
  final String? notebookId;
  bool get isNew => notebookId == null;

  String get title {
    final n = file.name;
    return n.toLowerCase().endsWith('.pdf') ? n.substring(0, n.length - 4) : n;
  }
}

/// The PDFs Claude sends to the tablet, read straight from Drive. What was
/// imported (and into which notebook) is remembered in prefs 'driveInbox'.
class DriveInbox {
  DriveInbox(this.store, this.api);
  final LocalStore store;
  final DriveApi api;

  /// How many PDFs are waiting, for the sidebar badge and library banner.
  static final waiting = ValueNotifier<int>(0);

  static Future<Map<String, dynamic>> _state(LocalStore store) async =>
      Map<String, dynamic>.from((await store.loadPrefs())['driveInbox'] as Map? ?? const {});

  static Future<void> _save(LocalStore store, Map<String, dynamic> state) async {
    final p = await store.loadPrefs();
    p['driveInbox'] = state;
    await store.savePrefs(p);
  }

  /// True once the person has connected Drive for PDFs from Claude.
  static Future<bool> connected(LocalStore store) async => (await _state(store))['connected'] == true;

  static Future<void> setConnected(LocalStore store, bool on) async {
    final s = await _state(store);
    s['connected'] = on;
    if (!on) waiting.value = 0;
    await _save(store, s);
  }

  /// Whether new PDFs are added to the Inbox folder by themselves.
  static Future<bool> autoImport(LocalStore store) async => (await _state(store))['auto'] as bool? ?? true;

  static Future<void> setAutoImport(LocalStore store, bool on) async {
    final s = await _state(store);
    s['auto'] = on;
    await _save(store, s);
  }

  /// The PDFs in the Inbox, newest first. Imports whose notebook was deleted
  /// count as new again.
  Future<List<InboxPdf>> list() async {
    final files = await api.pdfsIn(await api.findInbox());
    final imported = Map<String, dynamic>.from((await _state(store))['imported'] as Map? ?? const {});
    final live = {for (final m in await store.listNotebooks()) if (m.deletedAt == null) m.id};
    final out = [
      for (final f in files)
        InboxPdf(f, notebookId: live.contains(imported[f.id]) ? imported[f.id] as String : null),
    ];
    waiting.value = out.where((p) => p.isNew).length;
    return out;
  }

  /// Downloads [pdf] to a temporary file and returns its path.
  Future<String> download(InboxPdf pdf) async {
    final bytes = await api.download(pdf.file.id);
    final dir = Directory('${store.base.path}/inbox_cache');
    await dir.create(recursive: true);
    final f = File('${dir.path}/${pdf.file.id}.pdf');
    await f.writeAsBytes(bytes, flush: true);
    return f.path;
  }

  /// Remembers that [pdf] now lives in notebook [notebookId].
  Future<void> markImported(InboxPdf pdf, String notebookId) async {
    final s = await _state(store);
    final imported = Map<String, dynamic>.from(s['imported'] as Map? ?? const {});
    imported[pdf.file.id] = notebookId;
    s['imported'] = imported;
    await _save(store, s);
    if (waiting.value > 0) waiting.value--;
  }

  /// Deletes downloaded copies once they've been turned into pages.
  Future<void> clearCache() async {
    final dir = Directory('${store.base.path}/inbox_cache');
    if (await dir.exists()) await dir.delete(recursive: true);
  }
}
