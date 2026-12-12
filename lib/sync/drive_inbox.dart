import 'dart:io';

import 'package:flutter/foundation.dart';

import '../data/local_store.dart';
import 'drive_api.dart';

/// A PDF in the "Notes Inbox" Drive folder.
class InboxPdf {
  InboxPdf(this.file, {this.notebookId, this.path = const [], this.answers, this.principles, this.isAnswerKey = false});
  final DriveFile file;

  /// An answer key (or principle explainer) with no worksheet of the same
  /// name next to it: it isn't made into a notebook, you attach it to one.
  final bool isAnswerKey;

  /// AnswerKey.kAnswers or kPrinciples for a lone key.
  String get keyKind => DriveInbox.layerKind(file.name) ?? 'answers';

  /// The principle explainer that came with it ("<title> - principles.pdf").
  final DriveFile? principles;

  /// Where it belongs in the app: the Drive subfolders it sits in under
  /// "Notes Inbox" (or a "folder: A/B" line in its Drive description).
  final List<String> path;

  /// The answer key that came with it ("<title> - answers.pdf"), if any.
  final DriveFile? answers;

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
    final files = await api.pdfsUnder(await api.findInbox());
    final imported = Map<String, dynamic>.from((await _state(store))['imported'] as Map? ?? const {});
    final live = {
      for (final m in await store.listNotebooks())
        if (m.deletedAt == null) m.id
    };

    // Pair answer keys with their worksheet in the same folder.
    String folderOf(List<String> path) => path.join('/');
    final sheets = {
      for (final (f, path) in files)
        if (layerKind(f.name) == null) '${folderOf(path)}|${baseTitle(f.name).toLowerCase()}': f
    };
    final keys = <String, DriveFile>{}, principles = <String, DriveFile>{};
    final paired = <String>{};
    for (final (f, path) in files) {
      final kind = layerKind(f.name);
      if (kind == null) continue;
      final base = kind == 'principles' ? principlesFor(f.name)! : answerKeyFor(f.name)!;
      final sheet = sheets['${folderOf(path)}|${base.toLowerCase()}'];
      if (sheet == null) continue;
      (kind == 'principles' ? principles : keys)[sheet.id] = f;
      paired.add(f.id);
    }
    files.sort((a, b) => (b.$1.modified ?? DateTime(0)).compareTo(a.$1.modified ?? DateTime(0)));
    final out = [
      for (final (f, path) in files)
        if (!paired.contains(f.id))
          InboxPdf(f,
              notebookId: live.contains(imported[f.id]) ? imported[f.id] as String : null,
              path: folderFromDescription(f.description) ?? path,
              answers: keys[f.id],
              principles: principles[f.id],
              isAnswerKey: layerKind(f.name) != null),
    ];
    waiting.value = out.where((p) => p.isNew).length;
    return out;
  }

  static String baseTitle(String name) =>
      name.toLowerCase().endsWith('.pdf') ? name.substring(0, name.length - 4).trim() : name.trim();

  static final _answerRe = RegExp(
      r'^(.*?)[\s_]*(?:[-–—(\[]|\s|_)[\s_]*(answers?|answer key|mark scheme|solutions?|key)[\s_]*[)\]]?$',
      caseSensitive: false);

  static final _principlesRe = RegExp(
      r'^(.*?)[\s_]*(?:[-–—(\[]|_)[\s_]*(principles?|principle explainer|explainer)[\s_]*[)\]]?$',
      caseSensitive: false);

  /// "Sheet 1 - principles.pdf" -> "Sheet 1"; null when it isn't a principle explainer.
  static String? principlesFor(String name) {
    final m = _principlesRe.firstMatch(baseTitle(name));
    final base = m?.group(1)?.trim();
    return base == null || base.isEmpty ? null : base;
  }

  /// 'answers', 'principles', or null for a worksheet.
  static String? layerKind(String name) =>
      principlesFor(name) != null ? 'principles' : (answerKeyFor(name) != null ? 'answers' : null);

  /// "Sheet 1 - answers.pdf" -> "Sheet 1"; null when it isn't an answer key.
  static String? answerKeyFor(String name) {
    final m = _answerRe.firstMatch(baseTitle(name));
    final base = m?.group(1)?.trim();
    return base == null || base.isEmpty ? null : base;
  }

  /// "folder: Anatomy/Practicals" in a Drive description.
  static List<String>? folderFromDescription(String d) {
    for (final line in d.split('\n')) {
      final m = RegExp(r'^\s*(?:folder|subject)\s*:\s*(.+)$', caseSensitive: false).firstMatch(line);
      if (m == null) continue;
      final parts = [
        for (final p in m.group(1)!.split('/'))
          if (p.trim().isNotEmpty) p.trim()
      ];
      if (parts.isNotEmpty) return parts;
    }
    return null;
  }

  /// Every PDF in the Inbox and its subfolders, newest first (answer keys
  /// included), for attaching one to a notebook by hand.
  Future<List<DriveFile>> allPdfs() async {
    final files = [for (final (f, _) in await api.pdfsUnder(await api.findInbox())) f];
    files.sort((a, b) => (b.modified ?? DateTime(0)).compareTo(a.modified ?? DateTime(0)));
    return files;
  }

  /// Downloads any Drive PDF to a temporary file and returns its path.
  Future<String> downloadFile(DriveFile file) async {
    final bytes = await api.download(file.id);
    final dir = Directory('${store.base.path}/inbox_cache');
    await dir.create(recursive: true);
    final f = File('${dir.path}/${file.id}.pdf');
    await f.writeAsBytes(bytes, flush: true);
    return f.path;
  }

  /// Downloads [pdf] (or its answer key) to a temporary file and returns its path.
  Future<String> download(InboxPdf pdf, {bool answers = false}) async {
    final file = answers ? pdf.answers! : pdf.file;
    final bytes = await api.download(file.id);
    final dir = Directory('${store.base.path}/inbox_cache');
    await dir.create(recursive: true);
    final f = File('${dir.path}/${file.id}.pdf');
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

  /// Answer keys from Drive the person took off a notebook: they are not
  /// put back by themselves.
  static Future<Set<String>> removedKeys(LocalStore store) async =>
      {for (final id in (await _state(store))['keysRemoved'] as List? ?? const []) id as String};

  static Future<void> forgetKey(LocalStore store, String driveId) async {
    final s = await _state(store);
    s['keysRemoved'] = {...await removedKeys(store), driveId}.toList();
    await _save(store, s);
  }

  /// Deletes downloaded copies once they've been turned into pages.
  Future<void> clearCache() async {
    final dir = Directory('${store.base.path}/inbox_cache');
    if (await dir.exists()) await dir.delete(recursive: true);
  }
}
