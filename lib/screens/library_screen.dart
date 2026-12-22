import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../canvas/notebook_controller.dart' show NotebookController;
import '../data/local_store.dart';
import '../desk/desk_screen.dart';
import '../import/importer.dart';
import '../models/models.dart';
import '../search/handwriting.dart' show indexHandwriting;
import '../study/exams.dart';
import '../study/study_stats.dart';
import '../services/app_version.dart';
import '../services/language.dart' show addToGoogleCalendar;
import '../services/launch_actions.dart';
import '../study/answer_keys.dart';
import '../sync/drive_api.dart' show DriveFile;
import '../sync/drive_inbox.dart';
import '../sync/drive_sync.dart' show DriveSync;
import '../theme.dart';
import '../widgets/app_icons.dart';
import '../widgets/designs.dart';
import 'ai_sheets.dart';
import 'backup_sheet.dart';
import 'design_sheet.dart';
import 'hand_screen.dart';
import 'inbox_sheet.dart';
import 'lock.dart';
import 'notebook_screen.dart';
import 'stats_screen.dart';
import 'tool_panels.dart' show kAnswerKeyColor;
import 'sync_sheet.dart';
import '../errors.dart';

/// What the main area shows.
sealed class _View {
  const _View();
}

class _All extends _View {
  const _All();
}

class _Favorites extends _View {
  const _Favorites();
}

class _Recent extends _View {
  const _Recent();
}

class _InFolder extends _View {
  const _InFolder(this.id);
  final String id;
}

class _Trash extends _View {
  const _Trash();
}

class _Tagged extends _View {
  const _Tagged(this.tag);
  final String tag;
}

/// A steady colour for each tag name.
Color tagColor(String tag) {
  const colors = [0xFFE5484D, 0xFFF76B15, 0xFFFFB224, 0xFF30A46C, 0xFF12A594, 0xFF0090FF, 0xFF6E56CF, 0xFFD6409F];
  var h = 0;
  for (final c in tag.codeUnits) {
    h = (h * 31 + c) & 0x7fffffff;
  }
  return Color(colors[h % colors.length]);
}

/// Where a PDF from Claude goes. [path] is its Drive subfolder path under
/// "Notes Inbox" (["Anatomy", "Practicals"]): those folders are found or made.
/// With no path, a top-level folder whose name appears in the title wins
/// ("Anatomy practical sheet 1" goes into "Anatomy"); otherwise "Inbox".
Future<String> sortedFolderFor(LocalStore store, List<String> path, String title) async {
  final folders = await store.loadFolders();
  String? parent;
  if (path.isNotEmpty) {
    var made = false;
    for (final name in path) {
      final hit = folders.where((f) => f.parentId == parent && f.name.toLowerCase() == name.toLowerCase()).firstOrNull;
      if (hit != null) {
        parent = hit.id;
        continue;
      }
      final f = Folder(name: name, parentId: parent, color: _subjectColor(name));
      folders.add(f);
      parent = f.id;
      made = true;
    }
    if (made) await store.saveFolders(folders);
    return parent!;
  }
  final words = title.toLowerCase();
  Folder? best;
  for (final f in folders.where((f) => f.parentId == null && f.name != 'Inbox')) {
    final n = f.name.toLowerCase().trim();
    if (n.length < 3) continue;
    if (RegExp('(^|[^a-z0-9])${RegExp.escape(n)}([^a-z0-9]|\$)').hasMatch(words) &&
        (best == null || n.length > best.name.length)) {
      best = f;
    }
  }
  if (best != null) return best.id;
  final inbox = folders.where((f) => f.name == 'Inbox' && f.parentId == null).firstOrNull;
  if (inbox != null) return inbox.id;
  final made = Folder(name: 'Inbox', color: 0xFF0090FF);
  await store.saveFolders([...folders, made]);
  return made.id;
}

/// A steady colour per subject name, so new folders aren't all grey.
int _subjectColor(String name) {
  const colors = [0xFF5C6BC0, 0xFF26A69A, 0xFFEF5350, 0xFFFFA726, 0xFF8D6E63, 0xFFAB47BC, 0xFF42A5F5, 0xFF66BB6A];
  return colors[name.toLowerCase().codeUnits.fold(0, (a, b) => a + b) % colors.length];
}

/// "Exam in 12 days", "Exam tomorrow"…, or null when there is no upcoming exam.
String? examCountdown(DateTime? exam, {DateTime? now}) {
  if (exam == null) return null;
  final t = now ?? DateTime.now();
  final days = DateTime(exam.year, exam.month, exam.day).difference(DateTime(t.year, t.month, t.day)).inDays;
  if (days < 0) return null;
  return switch (days) { 0 => 'Exam today', 1 => 'Exam tomorrow', _ => 'Exam in $days days' };
}

const List<int> kFolderColors = [0xFF90A4AE, 0xFF64B5F6, 0xFF81C784, 0xFFFFB74D, 0xFFE57373, 0xFFBA68C8];

/// The organization space: folders (nested), notebooks with covers,
/// favorites, recents, search, and PDF import.
class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key, required this.store});
  final LocalStore store;

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> with WidgetsBindingObserver {
  LocalStore get store => widget.store;
  List<Folder> _folders = [];
  List<NotebookMeta>? _notebooks;
  _View _view = const _All();
  String _query = '';
  final _search = TextEditingController();

  StreamSubscription<LaunchAction>? _launches;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _reload();
    AutoSync.kick(store, delay: const Duration(seconds: 5));
    AutoSync.watch(store);
    DriveSync.received.addListener(_reload);
    if (AutoSync.active) Future<void>.delayed(const Duration(seconds: 2), _checkInbox);
    if (AutoSync.active) Future<void>.delayed(const Duration(seconds: 8), _indexAllHandwriting);
    _launches = LaunchActions.instance.stream.listen(_onLaunch);
    LaunchActions.instance.takePending().then((a) {
      if (a != null) _onLaunch(a);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      AutoSync.unwatch();
      AutoSync.kick(store, delay: Duration.zero);
    }
    if (state == AppLifecycleState.resumed) {
      AutoSync.watch(store);
      AutoSync.kick(store, delay: const Duration(seconds: 1));
    }
    if (state == AppLifecycleState.resumed && AutoSync.active) _checkInbox();
  }

  // ---- Handwriting search ------------------------------------------------------

  bool _indexing = false;

  /// Notebooks known to be fully read, and as of when, so they aren't
  /// loaded again just to check.
  final _indexed = <String, DateTime>{};

  /// Reads the handwriting in every notebook that changed since it was last
  /// read (or was never read, like notes written before search existed), so
  /// searching finds handwritten words everywhere. Runs quietly in the
  /// background, one notebook at a time.
  Future<void> _indexAllHandwriting() async {
    if (_indexing || !mounted) return;
    _indexing = true;
    final rec = inkRecognizerFactory();
    if (rec == null) {
      _indexing = false;
      return;
    }
    var any = false;
    try {
      for (final m in await store.listNotebooks()) {
        if (!mounted) break;
        // An open notebook reads its own handwriting as you go.
        if (m.deletedAt != null || m.locked || NotebookController.openNotebooks.contains(m.id)) continue;
        if (_indexed[m.id] == m.updatedAt) continue;
        final nb = await store.loadNotebook(m.id);
        if (nb == null) continue;
        if (nb.pages.any((p) => p.strokes.isNotEmpty && p.inkKey != p.currentInkKey) &&
            await indexHandwriting(nb, rec)) {
          // Reading takes a while. If the notebook was opened or changed
          // meanwhile, this copy is out of date and must not be saved.
          final now = await store.loadNotebook(m.id);
          if (now == null || now.updatedAt != nb.updatedAt || NotebookController.openNotebooks.contains(m.id)) {
            continue;
          }
          if (m.updatedAt.isAfter(nb.updatedAt)) nb.updatedAt = m.updatedAt;
          await store.save(nb, touch: false);
          any = true;
        }
        _indexed[m.id] = m.updatedAt;
      }
    } catch (_) {
      // No reader model yet (offline): try again next time.
    } finally {
      await rec.dispose();
      _indexing = false;
    }
    if (any && mounted) await _reload();
  }

  // ---- PDFs from Claude (the Notes Inbox folder in Drive) -------------------

  DateTime _inboxCheckedAt = DateTime(0);
  bool _inboxBusy = false;

  /// Quietly looks for new PDFs from Claude. With auto-add on (the default)
  /// they go straight into the Inbox folder; otherwise a banner offers them.
  Future<void> _checkInbox({bool force = false}) async {
    if (_inboxBusy || !mounted || !inboxConfigured()) return;
    if (!force && DateTime.now().difference(_inboxCheckedAt) < const Duration(minutes: 1)) return;
    if (!await DriveInbox.connected(store)) return;
    _inboxBusy = true;
    _inboxCheckedAt = DateTime.now();
    try {
      final inbox = DriveInbox(store, inboxApi());
      final all = await inbox.list();
      await _syncAnswerKeys(inbox, all);
      final fresh = all.where((p) => p.isNew && !p.isAnswerKey).toList();
      if (fresh.isEmpty || !mounted || !await DriveInbox.autoImport(store)) return;
      String? last;
      for (final p in fresh.reversed) {
        last = await _inboxImport(inbox, p, open: false, quiet: true) ?? last;
      }
      if (!mounted || last == null) return;
      final lastMeta = (await store.listNotebooks()).where((m) => m.id == last).firstOrNull;
      final folder = lastMeta?.folderId ?? await _inboxFolder();
      final folderName = (await store.loadFolders()).where((f) => f.id == folder).firstOrNull?.name ?? 'Inbox';
      if (!mounted) return;
      final n = fresh.length;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(n == 1
            ? 'Added "${fresh.first.title}" from Claude to $folderName'
            : 'Added $n PDFs from Claude, sorted into folders'),
        action: SnackBarAction(
            label: n == 1 ? 'Open' : 'Show',
            onPressed: () async {
              if (n > 1) {
                setState(() => _view = _InFolder(folder));
                return;
              }
              final nb = await _load(last!);
              if (nb != null && mounted) await _openNotebook(nb);
            }),
      ));
    } catch (_) {
      // Offline or signed out: the sidebar still opens the list by hand.
    } finally {
      _inboxBusy = false;
    }
  }

  Future<void> _syncAnswerKeys(DriveInbox inbox, List<InboxPdf> all) async {
    final done = await syncAnswerKeys(store, inbox, all);
    if (done.isEmpty || !mounted) return;
    await _reload();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(done.length == 1
            ? 'Answer key for "${done.first}" is up to date'
            : 'Answer keys updated for ${done.length} worksheets')));
  }

  /// Opens a PDF from Claude: downloads it and imports it into the Inbox
  /// folder, or opens the notebook it was already imported into.
  Future<String?> _inboxImport(DriveInbox inbox, InboxPdf pdf, {bool open = true, bool quiet = false}) async {
    if (!pdf.isNew) {
      final nb = await _load(pdf.notebookId!);
      if (nb != null && open && mounted) await _openNotebook(nb);
      return pdf.notebookId;
    }
    final id = await _importPdfFrom(null, pdf.title,
        folderId: await sortedFolderFor(store, pdf.path, pdf.title),
        open: false,
        quiet: quiet,
        fetch: () => inbox.download(pdf),
        answerKey: pdf.answers,
        fetchAnswers: pdf.answers == null ? null : () => inbox.download(pdf, answers: true),
        principles: pdf.principles,
        fetchPrinciples: pdf.principles == null ? null : () => inbox.downloadFile(pdf.principles!));
    if (id != null) await inbox.markImported(pdf, id);
    await inbox.clearCache();
    final nb = id != null && open ? await _load(id) : null;
    if (nb != null && mounted) {
      await _openNotebook(nb);
    } else {
      await _reload();
    }
    return id;
  }

  void _showClaudePdfs() => showClaudePdfs(context, store, onImport: _inboxImport).then((_) => _reload());

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    DriveSync.received.removeListener(_reload);
    AutoSync.unwatch();
    _launches?.cancel();
    _search.dispose();
    super.dispose();
  }

  /// The Quick note widget, or a PDF shared/opened from another app.
  Future<void> _onLaunch(LaunchAction a) async {
    if (!mounted) return;
    switch (a) {
      case QuickNote():
        await _quickNote();
      case IncomingPdf(:final path):
        final name = path.split('/').last;
        await _importPdfFrom(path, name.toLowerCase().endsWith('.pdf') ? name.substring(0, name.length - 4) : name,
            folderId: await _inboxFolder());
    }
  }

  /// PDFs sent to the tablet land in an "Inbox" folder (unless they say, or
  /// their name shows, which subject they belong to).
  Future<String> _inboxFolder() async {
    final folders = await store.loadFolders();
    final existing = folders.where((f) => f.name == 'Inbox' && f.parentId == null).firstOrNull;
    if (existing != null) return existing.id;
    final inbox = Folder(name: 'Inbox', color: 0xFF0090FF);
    await store.saveFolders([...folders, inbox]);
    return inbox.id;
  }

  /// Opens a new page at the end of the "Quick notes" notebook (made the first time).
  Future<void> _quickNote() async {
    final all = await store.listNotebooks();
    final meta = all.where((m) => m.title == 'Quick notes' && m.deletedAt == null).firstOrNull;
    Notebook nb;
    if (meta == null) {
      nb = Notebook(title: 'Quick notes', design: NotebookDesign(coverColor: 0xFFFFB300, paper: PaperStyle.lined));
    } else {
      final found = await _load(meta.id);
      if (found == null) return;
      nb = found..pages.add(found.design.newPage());
    }
    await store.save(nb);
    if (!mounted) return;
    await _openNotebook(nb, pageId: nb.pages.last.id);
  }

  // Study streak and exams for the header strip and sidebar.
  List<Exam> _exams = [];
  StudyStats? _stats;

  Future<void> _openDesk() async {
    await Navigator.of(context).push(
        NotebookRoute<void>(builder: (_) => DeskScreen(store: store, onOpen: _openMeta, examBadge: examCountdown)));
    await _reload();
  }

  Future<void> _openStats() async {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => StatsScreen(store: store)));
    await _reload();
  }

  Future<void> _reload() async {
    final folders = await store.loadFolders();
    final list = await store.listNotebooks();
    await store.emptyOldTrash(list);
    final exams = await Exam.upcoming(store);
    if (!mounted) return;
    setState(() {
      _exams = exams;
      _stats = StudyStats(list, folders);
      _folders = folders;
      _notebooks = list;
      if (_view case _InFolder(:final id) when !folders.any((f) => f.id == id)) _view = const _All();
    });
  }

  String? get _currentFolderId => switch (_view) { _InFolder(:final id) => id, _ => null };
  Folder? _folder(String? id) => id == null ? null : _folders.where((f) => f.id == id).firstOrNull;
  List<Folder> _children(String? parentId) =>
      _folders.where((f) => f.parentId == parentId).toList()..sort((a, b) => a.name.compareTo(b.name));

  // ---- dialogs -------------------------------------------------------------

  Future<String?> _askText(String title, {String initial = '', String hint = ''}) {
    final ctl = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: ctl,
          autofocus: true,
          decoration: InputDecoration(hintText: hint),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctl.text), child: const Text('Save')),
        ],
      ),
    );
  }

  Future<bool> _confirm(String title, String body, {String yes = 'Delete'}) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(yes)),
          ],
        ),
      ) ==
      true;

  /// Folder chooser. Returns '' for "no folder", null if cancelled.
  Future<String?> _pickFolder({String? excluding}) {
    bool blocked(Folder f) {
      for (Folder? x = f; x != null; x = _folder(x.parentId)) {
        if (x.id == excluding) return true;
      }
      return false;
    }

    List<Widget> rows(String? parent, int depth) => [
          for (final f in _children(parent))
            if (!blocked(f)) ...[
              ListTile(
                contentPadding: EdgeInsets.only(left: 16.0 + depth * 20, right: 16),
                leading: Icon(AppIcons.folder, color: Color(f.color)),
                title: Text(f.name),
                onTap: () => Navigator.pop(context, f.id),
              ),
              ...rows(f.id, depth + 1),
            ],
        ];

    return showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(title: const Text('Move to'), children: [
        ListTile(
          leading: Icon(AppIcons.home),
          title: const Text('Library (no folder)'),
          onTap: () => Navigator.pop(ctx, ''),
        ),
        ...rows(null, 0),
      ]),
    );
  }

  // ---- folder actions --------------------------------------------------------

  Future<void> _newFolder() async {
    final name = (await _askText('New folder', hint: 'e.g. Semester 1, Biology'))?.trim();
    if (name == null || name.isEmpty) return;
    final f = Folder(
      name: name,
      parentId: _currentFolderId,
      color: kFolderColors[_folders.length % kFolderColors.length],
    );
    // On the folders as they are now: PDFs from Claude can add some too.
    await store.saveFolders([...await store.loadFolders(), f]);
    await _reload();
  }

  Future<void> _folderAction(Folder shown, String action) async {
    void Function(Folder f)? change;
    switch (action) {
      case 'rename':
        final name = (await _askText('Rename folder', initial: shown.name))?.trim();
        if (name == null || name.isEmpty) return;
        change = (f) => f.name = name;
      case 'color':
        final i = kFolderColors.indexOf(shown.color);
        change = (f) => f.color = kFolderColors[(i + 1) % kFolderColors.length];
      case 'move':
        final to = await _pickFolder(excluding: shown.id);
        if (to == null) return;
        change = (f) => f.parentId = to.isEmpty ? null : to;
      case 'delete':
        if (!await _confirm('Delete "${shown.name}"?',
            'The folder is removed. Notebooks and folders inside it move up one level; nothing is deleted.')) {
          return;
        }
        for (final nb in (await store.listNotebooks()).where((n) => n.folderId == shown.id)) {
          nb.folderId = shown.parentId;
          await store.saveMeta(nb);
        }
        if (_currentFolderId == shown.id) {
          _view = shown.parentId == null ? const _All() : _InFolder(shown.parentId!);
        }
    }
    final folders = await store.loadFolders();
    if (action == 'delete') {
      folders.removeWhere((f) => f.id == shown.id);
      for (final child in folders.where((f) => f.parentId == shown.id)) {
        child.parentId = shown.parentId;
      }
    }
    for (final f in folders.where((f) => f.id == shown.id)) {
      change?.call(f);
    }
    await store.saveFolders(folders);
    await _reload();
  }

  // ---- notebook actions --------------------------------------------------------

  Future<void> _newNotebook() async {
    final r = await DesignSheet.show(context);
    if (r == null) return;
    final nb = Notebook(title: r.title, design: r.design, folderId: _currentFolderId);
    await store.save(nb);
    await _openNotebook(nb);
  }

  /// A whiteboard: one big dotted page that grows as you write near its edges.
  Future<void> _newWhiteboard() async {
    final nb = Notebook(
      title: 'Whiteboard',
      folderId: _currentFolderId,
      whiteboard: true,
      design: NotebookDesign(paper: PaperStyle.dots, coverColor: 0xFF26A69A, coverPattern: 'grid'),
      pages: [NotePage(width: 2400, height: 1800, paper: PaperStyle.dots)],
    );
    await store.save(nb);
    await _openNotebook(nb);
  }

  Future<void> _importPdf() async {
    final picked = await Importer.pickPdfFile();
    if (picked == null || !mounted) return;
    await _importPdfFrom(picked.path, picked.title, folderId: _currentFolderId);
  }

  /// Turns a PDF into a notebook. [fetch] downloads it first (from Drive);
  /// [open] opens it when done; [quiet] skips the progress dialog.
  /// Returns the notebook id, or null when it failed.
  Future<String?> _importPdfFrom(String? path, String title,
      {String? folderId,
      bool open = true,
      bool quiet = false,
      Future<String> Function()? fetch,
      Future<String> Function()? fetchAnswers,
      DriveFile? answerKey,
      Future<String> Function()? fetchPrinciples,
      DriveFile? principles}) async {
    if (!mounted) return null;
    final nb = Notebook(
      title: title,
      folderId: folderId,
      design: NotebookDesign(paper: PaperStyle.blank, coverPattern: 'image', coverColor: 0xFF37474F),
    );
    final progress = ValueNotifier<(int, int)>((fetch == null ? 0 : -1, 0));
    if (!quiet) {
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _ProgressDialog(title: 'Importing "$title"', progress: progress),
      );
    }
    try {
      final file = path ?? await fetch!();
      progress.value = (0, 0);
      final pages = await Importer(store).renderPdf(nb.id, file, onProgress: (d, t) => progress.value = (d, t));
      if (pages.isEmpty) throw StateError('No pages found');
      nb.pages = pages;
      if (fetchAnswers != null) {
        try {
          await AnswerKeys(store).attachPdf(nb, await fetchAnswers(),
              name: answerKey == null ? 'Answer key' : DriveInbox.baseTitle(answerKey.name),
              driveId: answerKey?.id,
              sourceModified: answerKey?.modified);
        } catch (_) {
          // The worksheet still comes in without its answers.
        }
      }
      if (fetchPrinciples != null) {
        try {
          await AnswerKeys(store).attachPdf(nb, await fetchPrinciples(),
              name: principles == null ? 'Principles' : DriveInbox.baseTitle(principles.name),
              kind: AnswerKey.kPrinciples,
              driveId: principles?.id,
              sourceModified: principles?.modified);
        } catch (_) {
          // The worksheet still comes in without its principles.
        }
      }
      nb.design.coverImage = pages.first.images.first.file;
      await store.save(nb);
      if (!mounted) return nb.id;
      if (!quiet) Navigator.of(context).pop(); // progress
      if (open) await _openNotebook(nb);
      return nb.id;
    } catch (e) {
      await store.delete(nb.id);
      if (!mounted) return null;
      if (!quiet) Navigator.of(context).pop();
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(couldnt('import "$title"', e))));
      return null;
    }
  }

  /// Loads a notebook to open it. One that is still open somewhere is shared,
  /// and one that can't be read says so instead of doing nothing.
  Future<Notebook?> _load(String id) async {
    if (NotebookController.live[id] case final open?) return open.notebook;
    try {
      return await store.loadNotebook(id);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(couldnt('open that notebook', e))));
      }
      return null;
    }
  }

  Future<void> _openMeta(NotebookMeta m) async {
    if (m.deletedAt != null) return _notebookAction(m, 'restore');
    if (!await unlockNotebook(context, m)) return;
    final nb = await _load(m.id);
    if (nb == null || !mounted) return;
    await _openNotebook(nb);
  }

  Future<void> _openNotebook(Notebook nb, {String? pageId}) async {
    if (!mounted) return;
    await Navigator.of(context).push(NotebookRoute(
      builder: (_) => NotebookScreen(notebook: nb, store: store, initialPageId: pageId),
    ));
    await _reload();
    AutoSync.kick(store);
    if (AutoSync.active) _indexAllHandwriting();
  }

  Future<void> _openHit(NotebookMeta m, int page) async {
    if (!await unlockNotebook(context, m)) return;
    final nb = await _load(m.id);
    if (nb == null || !mounted) return;
    await _openNotebook(nb, pageId: nb.pages[page.clamp(0, nb.pages.length - 1)].id);
  }

  /// Matches in typed text, page titles and handwriting: (notebook, page, line).
  List<(NotebookMeta, int, String)> _contentHits(List<NotebookMeta> all) {
    final out = <(NotebookMeta, int, String)>[];
    for (final m in all) {
      if (m.locked) continue; // a locked notebook's words stay private
      final pages = m.searchText.split('\u0000');
      for (final (i, text) in pages.indexed) {
        for (final line in text.split('\n')) {
          if (line.toLowerCase().contains(_query)) {
            out.add((m, i, line.trim()));
            if (out.length > 60) return out;
          }
        }
      }
    }
    return out;
  }

  Future<void> _backupSheet() async {
    await showBackupSheet(context, store);
    await _reload();
  }

  Future<void> _notebookAction(NotebookMeta m, String action) async {
    switch (action) {
      case 'design':
        final r = await DesignSheet.show(context,
            title: m.title,
            design: m.design,
            isNew: false,
            coverImageFile: m.design.coverImage == null ? null : store.assetFile(m.id, m.design.coverImage!));
        if (r == null) return;
        m
          ..title = r.title
          ..design = r.design;
        await store.saveMeta(m);
      case 'rename':
        final t = (await _askText('Rename notebook', initial: m.title))?.trim();
        if (t == null || t.isEmpty) return;
        m.title = t;
        await store.saveMeta(m);
      case 'favorite':
        m.favorite = !m.favorite;
        await store.saveMeta(m);
      case 'move':
        final to = await _pickFolder();
        if (to == null) return;
        m.folderId = to.isEmpty ? null : to;
        await store.saveMeta(m);
      case 'duplicate':
        await store.duplicate(m.id);
      case 'delete':
        await store.trash(m);
        if (mounted) {
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(SnackBar(
              content: Text('"${m.title}" moved to the trash'),
              action: SnackBarAction(label: 'Undo', onPressed: () => _notebookAction(m, 'restore')),
            ));
        }
      case 'restore':
        await store.restore(m);
      case 'forever':
        if (!await _confirm('Delete "${m.title}" for good?', 'It can\'t be brought back.')) return;
        await store.delete(m.id);
      case 'tags':
        final all = {for (final n in _notebooks ?? <NotebookMeta>[]) ...n.tags}.toList()..sort();
        final t = await _editTags(m.tags, all);
        if (t == null) return;
        m.tags = t;
        await store.saveMeta(m);
      case 'lock':
        if (m.locked) {
          if (!await unlockNotebook(context, m)) return;
          m.lockHash = null;
        } else {
          final pin = await askNewPin(context);
          if (pin == null) return;
          m.lockHash = hashPin(m.id, pin);
        }
        await store.saveMeta(m);
      case 'exam':
        final now = DateTime.now();
        final d = await showDatePicker(
          context: context,
          initialDate: m.examDate ?? now.add(const Duration(days: 14)),
          firstDate: DateTime(now.year, now.month, now.day),
          lastDate: now.add(const Duration(days: 730)),
          helpText: 'Exam date for ${m.title}',
        );
        if (d == null || !mounted) return;
        m.examDate = d;
        await store.saveMeta(m);
        await _reload();
        if (!mounted) return;
        final add = await _confirm('Add it to Google Calendar?',
            'Opens Google Calendar with an all-day "${m.title} exam" event on ${d.day}/${d.month}/${d.year}, ready to save.',
            yes: 'Add to Google Calendar');
        if (add) await addToGoogleCalendar(title: '${m.title} exam', day: d, details: 'Added from Notes');
        return;
      case 'noexam':
        m.examDate = null;
        await store.saveMeta(m);
    }
    await _reload();
  }

  Future<List<String>?> _editTags(List<String> current, List<String> all) => showDialog<List<String>>(
        context: context,
        builder: (_) => _TagDialog(current: current, all: all),
      );

  // ---- build -------------------------------------------------------------------

  String get _heading => switch (_view) {
        _All() => 'All notebooks',
        _Favorites() => 'Favorites',
        _Recent() => 'Recent',
        _InFolder(:final id) => _folder(id)?.name ?? 'Folder',
        _Trash() => 'Trash',
        _Tagged(:final tag) => '# $tag',
      };

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 900;
    final sidebar = _Sidebar(
      view: _view,
      folders: _folders,
      childrenOf: _children,
      onSelect: (v) {
        setState(() => _view = v);
        if (!wide) Navigator.of(context).maybePop();
      },
      onNewFolder: _newFolder,
      onBackup: _backupSheet,
      onClaude: () => showClaudeSettings(context, store),
      onSync: () => showSyncSettings(context, store),
      onHandwriting: () => openHandScreen(context, store),
      onClaudePdfs: _showClaudePdfs,
      onDesk: _openDesk,
      onStats: _openStats,
      streak: _stats?.streak ?? 0,
      onThemeMode: _setThemeMode,
      tags: {
        for (final n in (_notebooks ?? <NotebookMeta>[]).where((n) => n.deletedAt == null))
          for (final t in n.tags) t: 0,
      }.keys.toList()
        ..sort(),
      trashCount: (_notebooks ?? <NotebookMeta>[]).where((n) => n.deletedAt != null).length,
    );
    return Scaffold(
      drawer: wide ? null : Drawer(backgroundColor: context.pal.panel, child: SafeArea(child: sidebar)),
      appBar: wide ? null : AppBar(title: Text(_heading)),
      body: Row(children: [
        if (wide)
          Container(
            width: 264,
            decoration: BoxDecoration(
              color: context.pal.panel,
              border: Border(right: BorderSide(color: context.pal.border)),
            ),
            child: SafeArea(child: sidebar),
          ),
        Expanded(
          // A soft wash of the brand colours behind the header.
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomCenter,
                stops: const [0, 0.22, 0.45],
                colors: [
                  Theme.of(context).colorScheme.primary.withValues(alpha: context.pal.isDark ? 0.14 : 0.08),
                  context.pal.accent2.withValues(alpha: context.pal.isDark ? 0.06 : 0.035),
                  Colors.transparent,
                ],
              ),
            ),
            child: SafeArea(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 260),
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                child: KeyedSubtree(
                  key: ValueKey(switch (_view) {
                    _InFolder(:final id) => 'f$id',
                    _Tagged(:final tag) => 't$tag',
                    final v => v.runtimeType.toString()
                  }),
                  child: _content(),
                ),
              ),
            ),
          ),
        ),
      ]),
    );
  }

  Future<void> _setThemeMode(ThemeMode m) async {
    themeMode.value = m;
    await store.updatePrefs((p) => p['themeMode'] = m.name);
  }

  String get _greeting {
    final h = DateTime.now().hour;
    return h < 5
        ? 'Up late'
        : h < 12
            ? 'Good morning'
            : h < 18
                ? 'Good afternoon'
                : 'Good evening';
  }

  String _ago(DateTime t) {
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 1) return 'just now';
    if (d.inHours < 1) return '${d.inMinutes} min ago';
    if (d.inDays < 1) return '${d.inHours} h ago';
    if (d.inDays < 7) return '${d.inDays} d ago';
    return '${t.day}/${t.month}/${t.year}';
  }

  Widget _header(int notebookCount) {
    final text = Theme.of(context).textTheme;
    final wide = MediaQuery.sizeOf(context).width >= 900;
    final subtitle = switch (_view) {
      _All() => '${_notebooks?.where((n) => n.deletedAt == null).length ?? 0} notebooks · ${_folders.length} folders',
      _Trash() => 'Notebooks here are deleted for good after ${LocalStore.trashDays} days. Tap one to restore it.',
      _ => '$notebookCount notebook${notebookCount == 1 ? '' : 's'}',
    };
    final search = SizedBox(
      width: wide ? 300 : double.infinity,
      child: TextField(
        controller: _search,
        decoration: InputDecoration(
          isDense: true,
          prefixIcon: Icon(AppIcons.search, size: 20),
          hintText: 'Search notebooks, typed notes and handwriting',
          fillColor: context.pal.panel,
          contentPadding: const EdgeInsets.symmetric(vertical: 14),
          border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(28), borderSide: BorderSide(color: context.pal.border)),
          enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(28), borderSide: BorderSide(color: context.pal.border)),
          focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(28),
              borderSide: BorderSide(color: Theme.of(context).colorScheme.primary, width: 2)),
          suffixIcon: _query.isEmpty
              ? null
              : IconButton(
                  icon: Icon(AppIcons.close, size: 18),
                  onPressed: () => setState(() {
                        _search.clear();
                        _query = '';
                      })),
        ),
        onChanged: (v) => setState(() => _query = v.trim().toLowerCase()),
      ),
    );
    final actions = Wrap(spacing: 10, runSpacing: 10, children: [
      OutlinedButton.icon(onPressed: _newFolder, icon: Icon(AppIcons.newFolder), label: const Text('Folder')),
      OutlinedButton.icon(onPressed: _newWhiteboard, icon: Icon(AppIcons.whiteboard), label: const Text('Whiteboard')),
      FilledButton.tonalIcon(onPressed: _importPdf, icon: Icon(AppIcons.pdf), label: const Text('Import PDF')),
      FilledButton.icon(onPressed: _newNotebook, icon: Icon(AppIcons.add), label: const Text('New notebook')),
    ]);
    return Padding(
      padding: const EdgeInsets.fromLTRB(32, 30, 32, 4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (wide && _view is _All && _query.isEmpty) ...[
                Text(_greeting.toUpperCase(),
                    style: text.labelSmall?.copyWith(color: Theme.of(context).colorScheme.primary, letterSpacing: 1.4)),
                const SizedBox(height: 6),
              ],
              if (wide) Text(_heading, style: text.headlineLarge?.copyWith(fontSize: 34, height: 1.1)),
              const SizedBox(height: 6),
              Text(subtitle, style: text.bodyMedium?.copyWith(color: context.pal.muted)),
            ]),
          ),
          if (wide) search,
        ]),
        const SizedBox(height: 20),
        if (!wide) ...[search, const SizedBox(height: 12)],
        actions,
        if (_view is _All && _query.isEmpty) _studyStrip(),
        ValueListenableBuilder<int>(
          valueListenable: DriveInbox.waiting,
          builder: (context, n, _) => AnimatedSize(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            child: n == 0 ? const SizedBox(width: double.infinity) : _inboxBanner(n),
          ),
        ),
      ]),
    );
  }

  /// Streak and the next exams, at the top of the library.
  Widget _studyStrip() {
    final s = _stats;
    if (s == null) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final pal = context.pal;
    Widget chip({required Widget icon, required String title, required String sub, Color? tint}) => Material(
          color: (tint ?? scheme.primary).withValues(alpha: pal.isDark ? 0.18 : 0.09),
          borderRadius: BorderRadius.circular(16),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: _openStats,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 16, 10),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                icon,
                const SizedBox(width: 10),
                Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                  Text(title, style: TextStyle(fontWeight: FontWeight.w800, color: pal.text)),
                  Text(sub, style: TextStyle(fontSize: 12, color: pal.muted)),
                ]),
              ]),
            ),
          ),
        );
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Wrap(spacing: 10, runSpacing: 10, children: [
        chip(
          icon: Icon(AppIcons.streak, color: s.streak > 0 ? const Color(0xFFFF8A3D) : pal.faint),
          title: s.streak == 0 ? 'Start a streak' : '${s.streak}-day streak',
          sub: s.todayMinutes > 0 ? '${formatMinutes(s.todayMinutes)} today' : 'Nothing yet today',
          tint: const Color(0xFFFF8A3D),
        ),
        for (final e in _exams.take(3))
          chip(
            icon: Icon(AppIcons.exam, color: e.daysLeft() <= 3 ? pal.danger : scheme.primary),
            title: '${e.subject} exam',
            sub: e.countdown(),
            tint: e.daysLeft() <= 3 ? pal.danger : null,
          ),
        if (_exams.isEmpty)
          chip(
              icon: Icon(AppIcons.exam, color: scheme.primary),
              title: 'Add an exam',
              sub: 'Countdown + Google Calendar'),
      ]),
    );
  }

  Widget _inboxBanner(int n) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Material(
        color: scheme.primaryContainer,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: _showClaudePdfs,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
            child: Row(children: [
              Icon(AppIcons.inboxNew, color: scheme.onPrimaryContainer),
              const SizedBox(width: 12),
              Expanded(
                child: Text(n == 1 ? '1 new PDF from Claude' : '$n new PDFs from Claude',
                    style: TextStyle(fontWeight: FontWeight.w700, color: scheme.onPrimaryContainer)),
              ),
              FilledButton(onPressed: _showClaudePdfs, child: const Text('Show')),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _recentRow(List<NotebookMeta> recent) {
    return SizedBox(
      height: 112,
      child: ListView.separated(
        clipBehavior: Clip.none,
        padding: const EdgeInsets.symmetric(horizontal: 32),
        scrollDirection: Axis.horizontal,
        itemCount: recent.length,
        separatorBuilder: (_, __) => const SizedBox(width: 14),
        itemBuilder: (_, i) {
          final m = recent[i];
          final img = m.design.coverImage;
          return FadeIn(
              delay: Duration(milliseconds: 40 * i),
              child: Pressable(
                  child: SizedBox(
                width: 290,
                child: Card(
                  margin: EdgeInsets.zero,
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () => _openMeta(m),
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Row(children: [
                        SizedBox(
                          width: 58,
                          child: NotebookCover(
                              design: m.design, title: '', imageFile: img == null ? null : store.assetFile(m.id, img)),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Text(m.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
                                const SizedBox(height: 4),
                                Text('Edited ${_ago(m.updatedAt)}',
                                    style: TextStyle(color: context.pal.muted, fontSize: 13)),
                                Text('${m.pageCount} page${m.pageCount == 1 ? '' : 's'}',
                                    style: TextStyle(color: context.pal.muted, fontSize: 13)),
                              ]),
                        ),
                        Icon(AppIcons.chevron, size: 16, color: context.pal.faint),
                      ]),
                    ),
                  ),
                ),
              )));
        },
      ),
    );
  }

  Widget _content() {
    final everything = _notebooks;
    if (everything == null) return const Center(child: CircularProgressIndicator());
    final all = everything.where((n) => n.deletedAt == null).toList();

    final searching = _query.isNotEmpty;
    List<NotebookMeta> books;
    List<Folder> folders = [];
    var hits = <(NotebookMeta, int, String)>[];
    if (searching) {
      books = all.where((n) => n.title.toLowerCase().contains(_query)).toList();
      folders = _folders.where((f) => f.name.toLowerCase().contains(_query)).toList();
      hits = _contentHits(all);
    } else {
      switch (_view) {
        case _All():
          books = all.where((n) => n.folderId == null || _folder(n.folderId) == null).toList();
          folders = _children(null);
        case _Favorites():
          books = all.where((n) => n.favorite).toList();
        case _Recent():
          books = all.take(12).toList();
        case _InFolder(:final id):
          books = all.where((n) => n.folderId == id).toList();
          folders = _children(id);
        case _Trash():
          books = everything.where((n) => n.deletedAt != null).toList();
        case _Tagged(:final tag):
          books = all.where((n) => n.tags.contains(tag)).toList();
      }
    }

    final crumbs = <Widget>[];
    if (!searching && _view is _InFolder) {
      final chain = <Folder>[];
      for (Folder? f = _folder(_currentFolderId); f != null; f = _folder(f.parentId)) {
        chain.insert(0, f);
      }
      crumbs.add(TextButton(onPressed: () => setState(() => _view = const _All()), child: const Text('Library')));
      for (final f in chain) {
        crumbs.add(Icon(AppIcons.chevron, size: 14));
        crumbs.add(TextButton(onPressed: () => setState(() => _view = _InFolder(f.id)), child: Text(f.name)));
      }
    }

    if (books.isEmpty && folders.isEmpty && hits.isEmpty) {
      return Column(children: [
        _header(0),
        if (crumbs.isNotEmpty) Padding(padding: const EdgeInsets.all(8), child: Row(children: crumbs)),
        Expanded(
          child: Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(AppIcons.emptyShelf, size: 64, color: Theme.of(context).colorScheme.outline),
              const SizedBox(height: 12),
              Text(searching ? 'Nothing matches "$_query".' : 'Nothing here yet.'),
              if (!searching) ...[
                const SizedBox(height: 16),
                Wrap(spacing: 12, children: [
                  FilledButton.icon(
                      onPressed: _newNotebook, icon: Icon(AppIcons.add), label: const Text('New notebook')),
                  OutlinedButton.icon(
                      onPressed: _importPdf, icon: Icon(AppIcons.pdf), label: const Text('Import a PDF')),
                ]),
              ],
            ]),
          ),
        ),
      ]);
    }

    final showRecent = !searching && _view is _All && all.length > 3;
    return CustomScrollView(slivers: [
      SliverToBoxAdapter(child: _header(books.length)),
      if (showRecent) ...[
        _label('Jump back in'),
        SliverToBoxAdapter(child: _recentRow(all.take(4).toList())),
      ],
      if (crumbs.isNotEmpty)
        SliverToBoxAdapter(
            child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                child: Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: crumbs))),
      if (folders.isNotEmpty) ...[
        _label('Folders'),
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          sliver: SliverGrid(
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 250, mainAxisExtent: 72, crossAxisSpacing: 14, mainAxisSpacing: 14),
            delegate: SliverChildBuilderDelegate(
              (_, i) => FadeIn(
                  delay: Duration(milliseconds: 30 * i.clamp(0, 8)),
                  child: _FolderTile(
                    folder: folders[i],
                    count: all.where((n) => n.folderId == folders[i].id).length,
                    subfolders: _folders.where((f) => f.parentId == folders[i].id).length,
                    onOpen: () => setState(() {
                      _view = _InFolder(folders[i].id);
                      _search.clear();
                      _query = '';
                    }),
                    onAction: (a) => _folderAction(folders[i], a),
                  )),
              childCount: folders.length,
            ),
          ),
        ),
      ],
      if (hits.isNotEmpty) ...[
        _label('In your notes'),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(32, 0, 32, 12),
          sliver: SliverList.list(children: [
            for (final (m, page, line) in hits)
              Card(
                margin: const EdgeInsets.symmetric(vertical: 4),
                child: ListTile(
                  leading: Icon(AppIcons.search),
                  title: Text(line, maxLines: 2, overflow: TextOverflow.ellipsis),
                  subtitle: Text('${m.title} · page ${page + 1}'),
                  trailing: Icon(AppIcons.chevron, size: 16),
                  onTap: () => _openHit(m, page),
                ),
              ),
          ]),
        ),
      ],
      if (books.isNotEmpty) ...[
        _label('Notebooks'),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(32, 0, 32, 60),
          sliver: SliverGrid(
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 184, childAspectRatio: 0.58, crossAxisSpacing: 28, mainAxisSpacing: 30),
            delegate: SliverChildBuilderDelegate(
              (_, i) => FadeIn(
                  delay: Duration(milliseconds: 35 * i.clamp(0, 12)),
                  child: _NotebookTile(
                    meta: books[i],
                    store: store,
                    folderName: searching || _view is! _InFolder ? _folder(books[i].folderId)?.name : null,
                    inTrash: books[i].deletedAt != null,
                    onOpen: () => _openMeta(books[i]),
                    onAction: (a) => _notebookAction(books[i], a),
                  )),
              childCount: books.length,
            ),
          ),
        ),
      ],
    ]);
  }

  Widget _label(String t) => SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(32, 28, 32, 14),
          child: Text(t.toUpperCase(),
              style: Theme.of(context)
                  .textTheme
                  .labelSmall
                  ?.copyWith(letterSpacing: 1.4, fontWeight: FontWeight.w800, color: context.pal.faint)),
        ),
      );
}

class _Sidebar extends StatelessWidget {
  const _Sidebar({
    required this.view,
    required this.folders,
    required this.childrenOf,
    required this.onSelect,
    required this.onNewFolder,
    required this.onBackup,
    required this.onClaude,
    required this.onSync,
    required this.onHandwriting,
    required this.onClaudePdfs,
    required this.onDesk,
    required this.onStats,
    required this.onThemeMode,
    this.streak = 0,
    this.tags = const [],
    this.trashCount = 0,
  });
  final List<String> tags;
  final int trashCount;
  final VoidCallback onBackup;
  final VoidCallback onClaude;
  final VoidCallback onSync;
  final VoidCallback onHandwriting;
  final VoidCallback onClaudePdfs;
  final VoidCallback onDesk;
  final VoidCallback onStats;
  final int streak;
  final ValueChanged<ThemeMode> onThemeMode;
  final _View view;
  final List<Folder> folders;
  final List<Folder> Function(String?) childrenOf;
  final ValueChanged<_View> onSelect;
  final VoidCallback onNewFolder;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget item(IconData icon, String label, _View v, bool selected, {Color? color, double indent = 0}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 1),
          child: Material(
            color: selected ? scheme.primaryContainer : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () => onSelect(v),
              child: Padding(
                padding: EdgeInsets.fromLTRB(14 + indent, 10, 12, 10),
                child: Row(children: [
                  Icon(selected ? AppIcons.filled(icon) : icon,
                      size: 20, color: color ?? (selected ? scheme.primary : context.pal.body)),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                          color: selected ? scheme.onPrimaryContainer : context.pal.body,
                        )),
                  ),
                ]),
              ),
            ),
          ),
        );

    Widget section(String label) => Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 4, 6),
          child: Text(label,
              style: Theme.of(context)
                  .textTheme
                  .labelSmall
                  ?.copyWith(letterSpacing: 1.4, fontWeight: FontWeight.w800, color: context.pal.faint)),
        );

    Widget service(IconData icon, String label, VoidCallback? onTap, {Widget? trailing, Color? color}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 1),
          child: Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(12),
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 9, 12, 9),
                child: Row(children: [
                  Icon(icon, size: 20, color: color ?? context.pal.body),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontWeight: FontWeight.w600, color: context.pal.body)),
                  ),
                  if (trailing != null) trailing,
                ]),
              ),
            ),
          ),
        );

    List<Widget> tree(String? parent, double indent) => [
          for (final f in childrenOf(parent)) ...[
            item(AppIcons.folder, f.name, _InFolder(f.id), view is _InFolder && (view as _InFolder).id == f.id,
                color: Color(f.color), indent: indent),
            ...tree(f.id, indent + 18),
          ],
        ];

    return ListView(padding: const EdgeInsets.fromLTRB(12, 8, 12, 12), children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(10, 16, 10, 20),
        child: Row(children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                  begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [scheme.primary, context.pal.accent2]),
              borderRadius: BorderRadius.circular(11),
              boxShadow: [
                BoxShadow(color: scheme.primary.withValues(alpha: 0.35), blurRadius: 10, offset: const Offset(0, 4))
              ],
            ),
            child: Icon(AppIcons.logo, color: context.pal.isDark ? context.pal.desk : Colors.white, size: 20),
          ),
          const SizedBox(width: 12),
          Text('Notes',
              style:
                  Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800, letterSpacing: -0.3)),
        ]),
      ),
      item(AppIcons.allNotebooks, 'All notebooks', const _All(), view is _All),
      item(AppIcons.favorites, 'Favorites', const _Favorites(), view is _Favorites),
      item(AppIcons.recent, 'Recent', const _Recent(), view is _Recent),
      service(AppIcons.layout, 'Desk', onDesk),
      service(AppIcons.stats, 'Study stats & exams', onStats,
          trailing: streak == 0
              ? null
              : Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(AppIcons.streak, size: 16, color: const Color(0xFFFF8A3D)),
                  const SizedBox(width: 2),
                  Text('$streak', style: const TextStyle(fontWeight: FontWeight.w800, color: Color(0xFFE8711C))),
                ])),
      const SizedBox(height: 18),
      Padding(
        padding: const EdgeInsets.only(left: 14, right: 2, bottom: 4),
        child: Row(children: [
          Text('FOLDERS',
              style: Theme.of(context)
                  .textTheme
                  .labelSmall
                  ?.copyWith(letterSpacing: 1.2, fontWeight: FontWeight.w700, color: context.pal.muted)),
          const Spacer(),
          IconButton(
              tooltip: 'New folder',
              visualDensity: VisualDensity.compact,
              onPressed: onNewFolder,
              icon: Icon(AppIcons.add, size: 18)),
        ]),
      ),
      if (folders.isEmpty)
        Padding(
          padding: EdgeInsets.fromLTRB(14, 4, 14, 8),
          child: Text('Group notebooks by class or semester.', style: TextStyle(color: context.pal.faint)),
        ),
      ...tree(null, 0),
      if (tags.isNotEmpty) ...[
        const SizedBox(height: 18),
        Padding(
          padding: const EdgeInsets.only(left: 14, bottom: 6),
          child: Text('TAGS',
              style: Theme.of(context)
                  .textTheme
                  .labelSmall
                  ?.copyWith(letterSpacing: 1.4, fontWeight: FontWeight.w800, color: context.pal.faint)),
        ),
        for (final t in tags)
          item(AppIcons.tag, t, _Tagged(t), view is _Tagged && (view as _Tagged).tag == t, color: tagColor(t)),
      ],
      const SizedBox(height: 8),
      item(AppIcons.trash, trashCount == 0 ? 'Trash' : 'Trash ($trashCount)', const _Trash(), view is _Trash),
      const SizedBox(height: 18),
      section('SERVICES'),
      ValueListenableBuilder<int>(
        valueListenable: DriveInbox.waiting,
        builder: (context, n, _) => service(AppIcons.inboxNew, 'PDFs from Claude', onClaudePdfs,
            trailing: n == 0
                ? null
                : Badge(
                    label: Text('$n new'),
                    backgroundColor: scheme.primary,
                    textColor: scheme.onPrimary,
                  )),
      ),
      service(AppIcons.claude, 'Claude', onClaude, color: const Color(0xFF5B4FCF)),
      service(AppIcons.logo, 'My handwriting', onHandwriting),
      service(AppIcons.cloudSync, 'Website & Drive sync', onSync),
      service(AppIcons.backup, 'Backup & restore', onBackup),
      service(AppIcons.download, 'Updates', appRepo.isEmpty ? null : openUpdates,
          trailing:
              Text(appBuild == 0 ? 'dev' : 'v1.0.$appBuild', style: TextStyle(color: context.pal.faint, fontSize: 12))),
      const SizedBox(height: 18),
      section('APPEARANCE'),
      ValueListenableBuilder<ThemeMode>(
        valueListenable: themeMode,
        builder: (context, mode, _) => _ThemeSwitch(mode: mode, onChanged: onThemeMode),
      ),
    ]);
  }
}

class _FolderTile extends StatelessWidget {
  const _FolderTile(
      {required this.folder, required this.count, required this.onOpen, required this.onAction, this.subfolders = 0});
  final Folder folder;
  final int count, subfolders;
  final VoidCallback onOpen;
  final ValueChanged<String> onAction;

  @override
  Widget build(BuildContext context) {
    final color = Color(folder.color);
    return Pressable(
        child: Material(
      color: Color.alphaBlend(color.withValues(alpha: context.pal.isDark ? 0.16 : 0.12), context.pal.panel),
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onOpen,
        child: Row(children: [
          const SizedBox(width: 14),
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(color: color.withValues(alpha: 0.25), borderRadius: BorderRadius.circular(12)),
            child: Icon(AppIcons.folder,
                size: 24,
                color: Color.lerp(
                    color, context.pal.isDark ? Colors.white : Colors.black, context.pal.isDark ? 0.15 : 0.35)),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(folder.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
                  const SizedBox(height: 2),
                  Text(
                      [
                        if (subfolders > 0) '$subfolders folder${subfolders == 1 ? '' : 's'}',
                        if (count > 0 || subfolders == 0) '$count notebook${count == 1 ? '' : 's'}',
                      ].join(' · '),
                      style: TextStyle(color: context.pal.muted, fontSize: 13)),
                ]),
          ),
          PopupMenuButton<String>(
            icon: Icon(AppIcons.more),
            onSelected: onAction,
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'rename', child: Text('Rename')),
              PopupMenuItem(value: 'color', child: Text('Change color')),
              PopupMenuItem(value: 'move', child: Text('Move to…')),
              PopupMenuItem(value: 'delete', child: Text('Delete folder')),
            ],
          ),
        ]),
      ),
    ));
  }
}

class _NotebookTile extends StatelessWidget {
  const _NotebookTile({
    required this.meta,
    required this.store,
    required this.onOpen,
    required this.onAction,
    this.folderName,
    this.inTrash = false,
  });
  final bool inTrash;
  final NotebookMeta meta;
  final LocalStore store;
  final VoidCallback onOpen;
  final ValueChanged<String> onAction;
  final String? folderName;

  @override
  Widget build(BuildContext context) {
    final img = meta.design.coverImage;
    const pageEdge = BorderRadius.horizontal(left: Radius.circular(4), right: Radius.circular(10));
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Expanded(
        child: GestureDetector(
          onTap: onOpen,
          onLongPress: () => onAction('design'),
          child: Pressable(
              scale: 0.96,
              child: Stack(children: [
                // page edges peeking out behind the cover give the book some depth
                for (final o in const [6.0, 3.0])
                  Positioned(
                    left: 4,
                    top: o,
                    right: 0,
                    bottom: o,
                    child: Transform.translate(
                      offset: Offset(o, 0),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: o == 6 ? const Color(0xFFE6E3DD) : const Color(0xFFF8F7F4),
                          borderRadius: pageEdge,
                          border: Border.all(color: context.pal.border),
                        ),
                      ),
                    ),
                  ),
                Positioned.fill(
                  right: 8,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: pageEdge,
                      boxShadow: [
                        BoxShadow(
                            color: Colors.black.withValues(alpha: context.pal.isDark ? 0.5 : 0.16),
                            blurRadius: 16,
                            offset: const Offset(0, 9)),
                        BoxShadow(
                            color: Colors.black.withValues(alpha: 0.1), blurRadius: 2, offset: const Offset(0, 1)),
                      ],
                    ),
                    child: NotebookCover(
                      design: meta.design,
                      title: meta.title,
                      imageFile: img == null ? null : store.assetFile(meta.id, img),
                    ),
                  ),
                ),
                if (meta.favorite)
                  const Positioned(
                    top: 0,
                    right: 22,
                    child: _Bookmark(),
                  ),
                if (meta.locked || inTrash)
                  Positioned.fill(
                    right: 8,
                    child: ClipRRect(
                      borderRadius: pageEdge,
                      child: ColoredBox(
                        color: Colors.black.withValues(alpha: inTrash ? 0.35 : 0.45),
                        child: Center(
                          child: Icon(inTrash ? AppIcons.trash : AppIcons.lock, color: Colors.white, size: 34),
                        ),
                      ),
                    ),
                  ),
                if (meta.answerKeys > 0 && !meta.locked && !inTrash)
                  Positioned(
                    right: 16,
                    bottom: 10,
                    child: Tooltip(
                      message: meta.answerKeys == 1 ? 'Has an answer key' : 'Has ${meta.answerKeys} answer keys',
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
                        decoration: BoxDecoration(
                          color: kAnswerKeyColor,
                          borderRadius: BorderRadius.circular(8),
                          boxShadow: const [BoxShadow(color: Color(0x33000000), blurRadius: 4, offset: Offset(0, 2))],
                        ),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          Icon(AppIcons.answerKey, size: 13, color: Colors.white),
                          const SizedBox(width: 3),
                          Text(meta.answerKeys == 1 ? 'Key' : '${meta.answerKeys} keys',
                              style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: Colors.white)),
                        ]),
                      ),
                    ),
                  ),
                if (examCountdown(meta.examDate) case final exam?)
                  Positioned(
                    left: 8,
                    bottom: 10,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(8),
                        boxShadow: const [BoxShadow(color: Color(0x33000000), blurRadius: 4, offset: Offset(0, 2))],
                      ),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Icon(AppIcons.calendar, size: 13, color: const Color(0xFFD93A3A)),
                        const SizedBox(width: 4),
                        Text(exam,
                            style:
                                const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: Color(0xFF22262F))),
                      ]),
                    ),
                  ),
              ])),
        ),
      ),
      const SizedBox(height: 10),
      Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(meta.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
            const SizedBox(height: 2),
            Row(children: [
              for (final t in meta.tags.take(4))
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: Tooltip(
                    message: t,
                    child: Container(
                        width: 8, height: 8, decoration: BoxDecoration(color: tagColor(t), shape: BoxShape.circle)),
                  ),
                ),
              Expanded(
                child: Text(
                  [
                    '${meta.pageCount} page${meta.pageCount == 1 ? '' : 's'}',
                    if (folderName != null) folderName!,
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: context.pal.muted, fontSize: 13),
                ),
              ),
            ]),
          ]),
        ),
        PopupMenuButton<String>(
          padding: EdgeInsets.zero,
          icon: Icon(AppIcons.more),
          onSelected: onAction,
          itemBuilder: (_) => inTrash
              ? const [
                  PopupMenuItem(value: 'restore', child: Text('Restore')),
                  PopupMenuItem(value: 'forever', child: Text('Delete for good')),
                ]
              : [
                  const PopupMenuItem(value: 'design', child: Text('Cover and paper…')),
                  const PopupMenuItem(value: 'rename', child: Text('Rename')),
                  PopupMenuItem(
                      value: 'favorite', child: Text(meta.favorite ? 'Remove from favorites' : 'Add to favorites')),
                  const PopupMenuItem(value: 'tags', child: Text('Tags…')),
                  PopupMenuItem(
                      value: 'exam', child: Text(meta.examDate == null ? 'Set exam date…' : 'Change exam date…')),
                  if (meta.examDate != null) const PopupMenuItem(value: 'noexam', child: Text('Remove exam date')),
                  PopupMenuItem(value: 'lock', child: Text(meta.locked ? 'Remove lock' : 'Lock with PIN…')),
                  const PopupMenuItem(value: 'move', child: Text('Move to folder…')),
                  const PopupMenuItem(value: 'duplicate', child: Text('Duplicate')),
                  const PopupMenuItem(value: 'delete', child: Text('Move to trash')),
                ],
        ),
      ]),
    ]);
  }
}

/// Ribbon bookmark shown on favorite notebooks.
class _Bookmark extends StatelessWidget {
  const _Bookmark();

  @override
  Widget build(BuildContext context) {
    return CustomPaint(size: const Size(20, 34), painter: _BookmarkPainter());
  }
}

class _BookmarkPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size s) {
    final path = Path()
      ..moveTo(0, 0)
      ..lineTo(s.width, 0)
      ..lineTo(s.width, s.height)
      ..lineTo(s.width / 2, s.height - 7)
      ..lineTo(0, s.height)
      ..close();
    canvas.drawShadow(path, Colors.black, 2, false);
    canvas.drawPath(path, Paint()..color = const Color(0xFFE53950));
  }

  @override
  bool shouldRepaint(_BookmarkPainter old) => false;
}

class _ProgressDialog extends StatelessWidget {
  const _ProgressDialog({required this.title, required this.progress});
  final String title;
  final ValueNotifier<(int, int)> progress;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(title),
      content: ValueListenableBuilder<(int, int)>(
        valueListenable: progress,
        builder: (_, v, __) {
          final (done, total) = v;
          return Column(mainAxisSize: MainAxisSize.min, children: [
            LinearProgressIndicator(value: total <= 0 ? null : done / total),
            const SizedBox(height: 12),
            Text(done < 0
                ? 'Downloading from Google Drive…'
                : total == 0
                    ? 'Opening…'
                    : 'Page $done of $total'),
          ]);
        },
      ),
    );
  }
}

/// Light / dark / system switch at the bottom of the sidebar.
class _ThemeSwitch extends StatelessWidget {
  const _ThemeSwitch({required this.mode, required this.onChanged});
  final ThemeMode mode;
  final ValueChanged<ThemeMode> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final scheme = Theme.of(context).colorScheme;
    Widget seg(ThemeMode m, IconData icon, String label) {
      final on = m == mode;
      return Expanded(
        child: Tooltip(
          message: '$label mode',
          child: GestureDetector(
            onTap: () => onChanged(m),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
              padding: const EdgeInsets.symmetric(vertical: 8),
              decoration: BoxDecoration(
                color: on ? p.panel : Colors.transparent,
                borderRadius: BorderRadius.circular(10),
                boxShadow: on ? p.shadowFor(0) : null,
              ),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Icon(icon, size: 18, color: on ? scheme.primary : p.muted),
                const SizedBox(height: 2),
                Text(label,
                    style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: on ? FontWeight.w700 : FontWeight.w600,
                        color: on ? p.text : p.muted)),
              ]),
            ),
          ),
        ),
      );
    }

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 4),
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(color: p.panelAlt, borderRadius: BorderRadius.circular(13)),
      child: Row(children: [
        seg(ThemeMode.light, AppIcons.lightMode, 'Light'),
        seg(ThemeMode.dark, AppIcons.darkMode, 'Dark'),
        seg(ThemeMode.system, AppIcons.systemMode, 'Auto'),
      ]),
    );
  }
}

/// Pick tags for a notebook: tap existing ones, or type a new one.
class _TagDialog extends StatefulWidget {
  const _TagDialog({required this.current, required this.all});
  final List<String> current, all;

  @override
  State<_TagDialog> createState() => _TagDialogState();
}

class _TagDialogState extends State<_TagDialog> {
  late final Set<String> _on = {...widget.current};
  late final List<String> _all = {...widget.all, ...widget.current, 'Exam', 'Homework', 'Revision'}.toList()..sort();
  final _new = TextEditingController();

  @override
  void dispose() {
    _new.dispose();
    super.dispose();
  }

  void _add() {
    final t = _new.text.trim();
    if (t.isEmpty) return;
    setState(() {
      if (!_all.contains(t)) _all.add(t);
      _on.add(t);
      _new.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Tags'),
      content: SizedBox(
        width: 380,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final t in _all)
              FilterChip(
                avatar: CircleAvatar(backgroundColor: tagColor(t), radius: 5),
                label: Text(t),
                selected: _on.contains(t),
                onSelected: (v) => setState(() => v ? _on.add(t) : _on.remove(t)),
              ),
          ]),
          const SizedBox(height: 14),
          TextField(
            controller: _new,
            decoration:
                InputDecoration(hintText: 'New tag', suffixIcon: IconButton(onPressed: _add, icon: Icon(AppIcons.add))),
            onSubmitted: (_) => _add(),
          ),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
            onPressed: () => Navigator.pop(context, _all.where(_on.contains).toList()), child: const Text('Save')),
      ],
    );
  }
}

/// Keeps answer keys from Drive up to date: a key Claude sends later for a
/// worksheet you already have is attached, and a key that was changed on
/// Drive replaces the old version. Open notebooks, and keys you removed,
/// are left alone. Returns the titles of the notebooks that changed.
Future<List<String>> syncAnswerKeys(LocalStore store, DriveInbox inbox, List<InboxPdf> all) async {
  final removed = await DriveInbox.removedKeys(store);
  final done = <String>[];
  for (final pdf in all) {
    final id = pdf.notebookId;
    final layers = <(DriveFile, String)>[
      if (pdf.isAnswerKey) (pdf.file, pdf.keyKind),
      if (pdf.answers != null) (pdf.answers!, AnswerKey.kAnswers),
      if (pdf.principles != null) (pdf.principles!, AnswerKey.kPrinciples),
    ];
    if (id == null || NotebookController.openNotebooks.contains(id)) continue;
    Notebook? nb;
    var changed = false;
    for (final (keyFile, kind) in layers) {
      if (removed.contains(keyFile.id)) continue;
      nb ??= await store.loadNotebook(id);
      if (nb == null) break;
      final have = AnswerKeys.fromDriveFile(nb, keyFile.id);
      if (have != null && !AnswerKeys.isOutdated(have, keyFile.modified)) continue;
      try {
        final file = await inbox.downloadFile(keyFile);
        // Opened while that downloaded: leave it for the next check.
        if (NotebookController.openNotebooks.contains(id)) break;
        await AnswerKeys(store).attachPdf(nb, file,
            name: DriveInbox.baseTitle(keyFile.name),
            kind: kind,
            driveId: keyFile.id,
            sourceModified: keyFile.modified,
            replace: have);
        changed = true;
      } catch (_) {
        // Try again on the next check.
      }
    }
    if (nb != null && changed) {
      await store.save(nb);
      done.add(nb.title);
    }
  }
  await inbox.clearCache();
  return done;
}
