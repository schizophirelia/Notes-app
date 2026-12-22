import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:material_ui/material_ui.dart';

import '../export/page_renderer.dart';
import '../models/models.dart';
import '../sync/drive_api.dart';
import '../theme.dart';
import '../widgets/app_icons.dart';
import '../widgets/designs.dart';
import '../data/local_store.dart';
import '../errors.dart';
import '../screens/design_sheet.dart';
import '../screens/notebook_screen.dart';
import '../widgets/asset_image.dart';
import 'drafts.dart';
import 'shortcuts.dart';
import 'web_notes.dart';

String _pinHash(String id, String pin) => sha256.convert(utf8.encode('notes:$id:$pin')).toString();

String _when(DateTime t) {
  final l = t.toLocal();
  final d = DateTime.now().difference(l);
  if (d.inMinutes < 1) return 'just now';
  if (d.inHours < 1) return '${d.inMinutes} min ago';
  if (d.inDays < 1) return '${d.inHours} h ago';
  if (d.inDays < 7) return '${d.inDays} days ago';
  const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  return '${l.day} ${m[l.month - 1]} ${l.year}';
}

// ---- the site ---------------------------------------------------------------------

/// Sign-in hooks the page provides (the browser helper, or a fake in tests).
class WebSession {
  WebSession({
    required this.cached,
    required this.signIn,
    required this.signOut,
    Drafts? drafts,
    this.setUnsaved = _ignore,
  }) : drafts = drafts ?? MemoryDrafts();
  static void _ignore(bool _) {}
  final String? Function() cached;
  final Future<String> Function({bool chooseAccount}) signIn;
  final void Function() signOut;

  /// Where edits wait until Drive has them.
  final Drafts drafts;

  /// Told whether something isn't in Drive yet, so closing the tab can ask.
  final void Function(bool unsaved) setUnsaved;
}

class NotesWebApp extends StatefulWidget {
  const NotesWebApp({super.key, required this.session, this.apiFor, this.store});
  final WebSession session;

  /// Builds the Drive client for a token (tests pass a fake).
  final DriveApi Function(TokenProvider)? apiFor;

  /// Where notebooks are worked on; in memory unless a test gives one.
  final LocalStore? store;

  @override
  State<NotesWebApp> createState() => _NotesWebAppState();
}

class _NotesWebAppState extends State<NotesWebApp> with WidgetsBindingObserver {
  String? _token;
  WebNotes? _notes;
  bool _loading = false, _empty = false;
  String? _error;
  final _shortcuts = WebShortcuts();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _shortcuts.start(save: () => _notes?.send());
    _token = widget.session.cached();
    if (_token != null) _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _shortcuts.stop();
    _notes?.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Leaving the tab sends what's waiting; coming back looks for news.
    if (state == AppLifecycleState.resumed) {
      _notes?.check();
    } else if (_notes?.unsaved ?? false) {
      _notes?.send();
    }
  }

  Future<String> _tokenFor({bool refresh = false}) async {
    if (refresh || _token == null) throw DriveError('Your Google sign-in ran out. Sign in again.', status: 401);
    return _token!;
  }

  Future<void> _signIn({bool choose = false}) async {
    setState(() => _error = null);
    try {
      _token = await widget.session.signIn(chooseAccount: choose);
      await _load();
    } catch (e) {
      if (mounted) setState(() => _error = '$e'.replaceFirst('Exception: ', ''));
    }
  }

  /// Google's sign-in lasts an hour. Signing in again carries on right where
  /// you were: the open notebook stays open.
  Future<void> _signInAgain() async {
    try {
      _token = await widget.session.signIn(chooseAccount: false);
      await _notes?.send();
      await _notes?.check();
    } catch (_) {}
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final notes = WebNotes(
        (widget.apiFor ?? DriveApi.new)(_tokenFor),
        widget.store ?? LocalStore.at(Directory('/notes')),
        widget.session.drafts,
      );
      final found = await notes.load();
      if (!mounted) return notes.dispose();
      setState(() {
        _empty = !found;
        if (!found) return notes.dispose();
        _notes?.dispose();
        fetchAsset = notes.asset;
        _notes = notes
          ..addListener(() => widget.session.setUnsaved(notes.unsaved))
          ..watch();
      });
    } on DriveError catch (e) {
      setState(() {
        if (e.unauthorized) _token = null;
        _error = e.message;
      });
    } catch (e) {
      setState(() => _error = couldnt('load your notes', e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _signOut() async {
    final notes = _notes;
    if (notes != null && notes.unsaved) await notes.send();
    widget.session.signOut();
    if (!mounted) return;
    setState(() {
      _notes?.dispose();
      _token = _notes = null;
      _empty = false;
    });
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Notes',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light(),
        darkTheme: AppTheme.dark(),
        builder: (context, child) => Stack(children: [
          child!,
          if (_notes case final n?)
            Positioned(
              left: 14,
              // On a phone the page bar takes the whole bottom edge.
              bottom: MediaQuery.sizeOf(context).width < 700 ? 74 : 16,
              child: SavePill(notes: n, onSignIn: _signInAgain),
            ),
        ]),
        home: _home(),
      );

  Widget _home() {
    if (_token == null && _notes == null) {
      return _SignInPage(onSignIn: () => _signIn(choose: true), error: _error);
    }
    if (_notes == null) {
      return Scaffold(
        body: Center(
          child: _loading
              ? const CircularProgressIndicator()
              : _Message(
                  icon: _empty ? AppIcons.cloudSync : AppIcons.syncNow,
                  title: _empty ? 'Nothing synced yet' : 'Something went wrong',
                  text: _empty
                      ? 'On the tablet, open the sidebar, tap "Website & Drive sync" and sign in with this same '
                          'Google account. Your notebooks appear here after the first sync.'
                      : (_error ?? ''),
                  actions: [
                    FilledButton.icon(
                        onPressed: _load, icon: Icon(AppIcons.syncNow, size: 18), label: const Text('Try again')),
                    TextButton(onPressed: _signOut, child: const Text('Use another account')),
                  ],
                ),
        ),
      );
    }
    return LibraryPage(notes: _notes!, onSignOut: _signOut);
  }
}

/// Says whether your writing is in Drive, in the corner of every page.
class SavePill extends StatelessWidget {
  const SavePill({super.key, required this.notes, required this.onSignIn});
  final WebNotes notes;
  final VoidCallback onSignIn;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: notes,
        builder: (context, _) {
          if (!notes.canEdit) return const SizedBox.shrink();
          final p = context.pal;
          final (icon, text, color) = switch (notes.state) {
            SaveState.saved => (AppIcons.check, 'Saved', p.muted),
            SaveState.saving => (AppIcons.syncNow, 'Saving…', p.muted),
            SaveState.waiting => (AppIcons.cloudSync, 'Not in Drive yet, trying again', p.danger),
            SaveState.signedOut => (AppIcons.cloudSync, 'Sign in again to save', p.danger),
          };
          // No tooltip: this sits above the page's own layer for those.
          return Semantics(
            label: notes.problem ?? 'Everything is in your Google Drive',
            child: Material(
              color: p.panel,
              shape: StadiumBorder(side: BorderSide(color: p.border)),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: switch (notes.state) {
                  SaveState.signedOut => onSignIn,
                  SaveState.waiting => () => notes.send(),
                  _ => null,
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(icon, size: 16, color: color),
                    const SizedBox(width: 6),
                    Text(text, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: color)),
                  ]),
                ),
              ),
            ),
          );
        },
      );
}

class _Message extends StatelessWidget {
  const _Message({required this.icon, required this.title, required this.text, this.actions = const []});
  final IconData icon;
  final String title, text;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 440),
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 44, color: Theme.of(context).colorScheme.primary),
          const SizedBox(height: 16),
          Text(title, style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          Text(text, textAlign: TextAlign.center, style: TextStyle(color: p.muted, height: 1.45)),
          const SizedBox(height: 20),
          Wrap(spacing: 8, runSpacing: 8, alignment: WrapAlignment.center, children: actions),
        ]),
      ),
    );
  }
}

class _SignInPage extends StatelessWidget {
  const _SignInPage({required this.onSignIn, this.error});
  final VoidCallback onSignIn;
  final String? error;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      backgroundColor: p.bg,
      body: Center(
        child: Container(
          constraints: const BoxConstraints(maxWidth: 420),
          margin: const EdgeInsets.all(24),
          padding: const EdgeInsets.fromLTRB(32, 36, 32, 28),
          decoration: BoxDecoration(
            color: p.panel,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: p.border),
            boxShadow: [BoxShadow(color: p.shadow, blurRadius: 30, offset: const Offset(0, 12))],
          ),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(18),
                gradient: LinearGradient(colors: [cs.primary, p.accent2]),
              ),
              child: Icon(AppIcons.logo, color: Colors.white, size: 34),
            ),
            const SizedBox(height: 20),
            Text('Notes', style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
            const SizedBox(height: 8),
            Text(
                'Read and write your notebooks on any computer. Sign in with the Google account you use for '
                'Drive sync in the app.',
                textAlign: TextAlign.center,
                style: TextStyle(color: p.muted, height: 1.45)),
            const SizedBox(height: 24),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: onSignIn,
                style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 16)),
                icon: Icon(AppIcons.cloudSync, size: 20),
                label: const Text('Sign in with Google'),
              ),
            ),
            if (error != null) ...[
              const SizedBox(height: 14),
              Text(error!, textAlign: TextAlign.center, style: TextStyle(color: p.danger, fontSize: 13)),
            ],
            const SizedBox(height: 18),
            Text('The site only sees the files the Notes app made in your Drive.',
                textAlign: TextAlign.center, style: TextStyle(color: p.faint, fontSize: 12)),
          ]),
        ),
      ),
    );
  }
}

// ---- library ----------------------------------------------------------------------

class LibraryPage extends StatefulWidget {
  const LibraryPage({super.key, required this.notes, required this.onSignOut});
  final WebNotes notes;
  final VoidCallback onSignOut;
  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  String? _folder; // null = all, '*' = favourites
  String _query = '';
  final _unlocked = <String>{};
  bool _refreshing = false, _opening = false;
  WebNotes get lib => widget.notes;

  @override
  void initState() {
    super.initState();
    lib.addListener(_changed);
  }

  @override
  void didUpdateWidget(LibraryPage old) {
    super.didUpdateWidget(old);
    old.notes.removeListener(_changed);
    lib.addListener(_changed);
  }

  @override
  void dispose() {
    lib.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _refresh() async {
    setState(() => _refreshing = true);
    await lib.check();
    if (mounted) setState(() => _refreshing = false);
  }

  void _toast(String text, {SnackBarAction? action}) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text), action: action));

  // ---- making and changing things ----

  String? get _here => _folder == '*' ? null : _folder;

  Future<void> _newNotebook() async {
    final r = await DesignSheet.show(context);
    if (r == null) return;
    final nb = await lib.create(title: r.title, design: r.design, folderId: _here);
    if (mounted) await _show(nb);
  }

  Future<String?> _askName(String title, {String initial = ''}) =>
      showDialog<String>(context: context, builder: (_) => _NameDialog(title: title, initial: initial));

  Future<void> _newFolder() async {
    final name = await _askName('New folder');
    if (name == null) return;
    await lib.saveFolders([...lib.folders, Folder(name: name, parentId: _here)]);
  }

  Future<void> _folderAction(Folder f, String what) async {
    switch (what) {
      case 'rename':
        final name = await _askName('Rename folder', initial: f.name);
        if (name == null) return;
        await lib.saveFolders([
          for (final x in lib.folders)
            x.id == f.id ? Folder(id: x.id, name: name, parentId: x.parentId, color: x.color) : x
        ]);
      case 'delete':
        if (lib.notebooks.any((m) => _within(f.id).contains(m.folderId)) ||
            lib.folders.any((x) => x.parentId == f.id)) {
          return _toast('Move or delete what\'s in "${f.name}" first.');
        }
        if (_folder == f.id) setState(() => _folder = null);
        await lib.saveFolders([...lib.folders.where((x) => x.id != f.id)]);
    }
  }

  Future<void> _action(NotebookMeta m, String what) async {
    if (!await _unlock(m) || !mounted) return;
    try {
      switch (what) {
        case 'design':
          final img = m.design.coverImage;
          final r = await DesignSheet.show(context,
              title: m.title,
              design: m.design,
              isNew: false,
              coverImageFile: img == null ? null : lib.store.assetFile(m.id, img));
          if (r == null) return;
          await lib.change(m.id, (nb) {
            nb
              ..title = r.title
              ..design = r.design;
          });
        case 'star':
          await lib.change(m.id, (nb) => nb.favorite = !m.favorite);
        case 'move':
          final to = await showDialog<(String?,)>(
            context: context,
            builder: (ctx) => SimpleDialog(title: Text('Move "${m.title}" to'), children: [
              SimpleDialogOption(onPressed: () => Navigator.pop(ctx, (null,)), child: const Text('No folder')),
              for (final (f, depth) in _tree)
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(ctx, (f.id,)),
                  child: Padding(padding: EdgeInsets.only(left: 18.0 * depth), child: Text(f.name)),
                ),
            ]),
          );
          if (to == null) return;
          await lib.change(m.id, (nb) => nb.folderId = to.$1);
        case 'trash':
          await lib.change(m.id, (nb) => nb.deletedAt = DateTime.now());
          if (!mounted) return;
          _toast('"${m.title}" moved to the trash. The tablet keeps it for 30 days.',
              action: SnackBarAction(label: 'Undo', onPressed: () => lib.change(m.id, (nb) => nb.deletedAt = null)));
      }
    } catch (e) {
      if (mounted) _toast(couldnt('do that', e));
    }
  }

  /// Folders in tree order with their depth.
  List<(Folder, int)> get _tree {
    final all = lib.folders;
    final ids = all.map((f) => f.id).toSet();
    final out = <(Folder, int)>[];
    void walk(String? parent, int depth) {
      for (final f in all.where((f) => f.parentId == parent || (parent == null && !ids.contains(f.parentId)))) {
        if (out.any((e) => e.$1.id == f.id)) continue;
        out.add((f, depth));
        walk(f.id, depth + 1);
      }
    }

    walk(null, 0);
    return out;
  }

  /// [id] and every folder inside it.
  Set<String> _within(String id) {
    final out = {id};
    var grew = true;
    while (grew) {
      grew = false;
      for (final f in lib.folders) {
        if (f.parentId != null && out.contains(f.parentId) && out.add(f.id)) grew = true;
      }
    }
    return out;
  }

  List<NotebookMeta> get _shown {
    final inFolder = _folder == null || _folder == '*' ? null : _within(_folder!);
    final q = _query.trim().toLowerCase();
    return lib.notebooks.where((m) {
      if (_folder == '*' && !m.favorite) return false;
      if (inFolder != null && !inFolder.contains(m.folderId)) return false;
      if (q.isEmpty) return true;
      return m.title.toLowerCase().contains(q) ||
          m.tags.any((t) => t.toLowerCase().contains(q)) ||
          (!m.locked && m.searchText.toLowerCase().contains(q));
    }).toList();
  }

  Future<bool> _unlock(NotebookMeta m) async {
    if (!m.locked || _unlocked.contains(m.id)) return true;
    final ok = await showDialog<bool>(context: context, builder: (_) => _PinDialog(meta: m));
    if (ok != true) return false;
    _unlocked.add(m.id);
    return true;
  }

  Future<void> _open(NotebookMeta m) async {
    if (_opening || !await _unlock(m) || !mounted) return;
    if (!lib.canEdit) {
      await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => NotebookPage(lib: lib, meta: m)));
      return;
    }
    setState(() => _opening = true);
    try {
      final nb = await lib.open(m.id);
      if (mounted) await _show(nb);
    } catch (e) {
      if (mounted) _toast(couldnt('open "${m.title}"', e));
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  Future<void> _show(Notebook nb) async {
    if (_opening) setState(() => _opening = false);
    await Navigator.of(context)
        .push(NotebookRoute<void>(builder: (_) => NotebookScreen(notebook: nb, store: lib.store)));
    unawaited(lib.send());
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final wide = MediaQuery.sizeOf(context).width >= 900;
    final shown = _shown;
    Widget side(String? id, IconData icon, String label, int count, {Color? color, int depth = 0, Folder? folder}) {
      final sel = _folder == id;
      return Padding(
        padding: EdgeInsets.only(top: 1, bottom: 1, left: 18.0 * depth),
        child: ListTile(
          dense: true,
          selected: sel,
          selectedTileColor: Theme.of(context).colorScheme.primaryContainer,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          leading: Icon(icon, size: 20, color: color),
          title: Text(label,
              maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            Text('$count', style: TextStyle(color: p.faint, fontSize: 12)),
            if (folder != null && lib.canEdit)
              PopupMenuButton<String>(
                tooltip: 'Folder options',
                icon: Icon(AppIcons.more, size: 16, color: p.faint),
                padding: EdgeInsets.zero,
                onSelected: (v) => _folderAction(folder, v),
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'rename', child: Text('Rename')),
                  PopupMenuItem(value: 'delete', child: Text('Delete')),
                ],
              ),
          ]),
          onTap: () => setState(() => _folder = id),
        ),
      );
    }

    final sidebar = [
      side(null, AppIcons.allNotebooks, 'All notebooks', lib.notebooks.length),
      side('*', AppIcons.favorites, 'Favourites', lib.notebooks.where((m) => m.favorite).length),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 4, 2),
        child: Row(children: [
          Expanded(
            child: Text('FOLDERS',
                style: TextStyle(color: p.faint, fontSize: 11, fontWeight: FontWeight.w700, letterSpacing: 1)),
          ),
          if (lib.canEdit)
            IconButton(tooltip: 'New folder', onPressed: _newFolder, icon: Icon(AppIcons.newFolder, size: 18)),
        ]),
      ),
      for (final (f, depth) in _tree)
        side(f.id, AppIcons.folder, f.name, lib.notebooks.where((m) => _within(f.id).contains(m.folderId)).length,
            color: Color(f.color), depth: depth, folder: f),
    ];

    final search = SizedBox(
      width: wide ? 320 : double.infinity,
      height: 42,
      child: TextField(
        onChanged: (v) => setState(() => _query = v),
        decoration: InputDecoration(
          hintText: 'Search notebooks and typed notes',
          prefixIcon: Icon(AppIcons.search, size: 18),
          isDense: true,
          filled: true,
          fillColor: p.panelAlt,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
        ),
      ),
    );

    return Scaffold(
      backgroundColor: p.bg,
      appBar: AppBar(
        backgroundColor: p.panel,
        surfaceTintColor: Colors.transparent,
        titleSpacing: 20,
        title: Row(children: [
          Icon(AppIcons.logo, color: Theme.of(context).colorScheme.primary),
          const SizedBox(width: 10),
          const Text('Notes', style: TextStyle(fontWeight: FontWeight.w800)),
          const SizedBox(width: 12),
          if (lib.updated != null)
            Flexible(
              child: Text('Synced ${_when(lib.updated!)}',
                  overflow: TextOverflow.ellipsis, style: TextStyle(color: p.muted, fontSize: 13)),
            ),
        ]),
        actions: [
          if (wide) search,
          const SizedBox(width: 8),
          IconButton(
            tooltip: 'Refresh',
            onPressed: _refreshing ? null : _refresh,
            icon: _refreshing
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : Icon(AppIcons.syncNow),
          ),
          PopupMenuButton<String>(
            tooltip: 'Account',
            icon: Icon(AppIcons.more),
            onSelected: (_) => widget.onSignOut(),
            itemBuilder: (_) => const [PopupMenuItem(value: 'out', child: Text('Sign out'))],
          ),
          const SizedBox(width: 8),
        ],
        bottom: wide
            ? null
            : PreferredSize(
                preferredSize: const Size.fromHeight(96),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                  child: Column(children: [
                    search,
                    const SizedBox(height: 8),
                    SizedBox(
                      height: 36,
                      child: ListView(scrollDirection: Axis.horizontal, children: [
                        for (final (id, label) in [
                          (null, 'All'),
                          ('*', 'Favourites'),
                          for (final f in lib.folders) (f.id, f.name),
                        ])
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: ChoiceChip(
                                label: Text(label),
                                selected: _folder == id,
                                onSelected: (_) => setState(() => _folder = id)),
                          ),
                      ]),
                    ),
                  ]),
                ),
              ),
      ),
      floatingActionButton: lib.canEdit
          ? FloatingActionButton.extended(
              onPressed: _newNotebook, icon: Icon(AppIcons.add), label: const Text('New notebook'))
          : null,
      body: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (wide)
          Container(
            width: 260,
            decoration: BoxDecoration(border: Border(right: BorderSide(color: p.border))),
            child: Material(
              color: p.panel,
              child: ListView(padding: const EdgeInsets.all(12), children: sidebar),
            ),
          ),
        Expanded(
          child: Column(children: [
            if (_opening) const LinearProgressIndicator(minHeight: 3),
            if (!lib.canEdit)
              const Padding(
                padding: EdgeInsets.fromLTRB(28, 20, 28, 0),
                child: Text('You can only read here for now. To write here too, update the Notes app on your tablet '
                    'and let it sync once.'),
              ),
            Expanded(
              child: shown.isEmpty
                  ? Center(
                      child: _Message(
                          icon: AppIcons.emptyShelf,
                          title: _query.isEmpty ? 'No notebooks here' : 'No matches',
                          text: _query.isEmpty
                              ? 'Notebooks in this folder show up after the next sync.'
                              : 'Try another word.'))
                  : GridView.builder(
                      padding: const EdgeInsets.fromLTRB(28, 24, 28, 96),
                      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: 190, mainAxisSpacing: 26, crossAxisSpacing: 26, childAspectRatio: 0.56),
                      itemCount: shown.length,
                      itemBuilder: (_, i) => _NotebookCard(
                          meta: shown[i],
                          lib: lib,
                          folder: lib.folders.where((f) => f.id == shown[i].folderId).firstOrNull,
                          onAction: lib.canEdit ? (v) => _action(shown[i], v) : null,
                          onTap: () => _open(shown[i])),
                    ),
            ),
          ]),
        ),
      ]),
    );
  }
}

class _NotebookCard extends StatelessWidget {
  const _NotebookCard({required this.meta, required this.lib, required this.onTap, this.folder, this.onAction});
  final NotebookMeta meta;
  final WebNotes lib;
  final ValueChanged<String>? onAction;
  final Folder? folder;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final img = meta.design.coverPattern == 'image' ? meta.design.coverImage : null;
    Widget cover(Uint8List? bytes) => NotebookCover(design: meta.design, title: meta.title, imageBytes: bytes);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        AspectRatio(
          aspectRatio: 0.76,
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: const BorderRadius.horizontal(left: Radius.circular(4), right: Radius.circular(10)),
              boxShadow: [BoxShadow(color: p.shadow, blurRadius: 14, offset: const Offset(0, 6))],
            ),
            child: Stack(fit: StackFit.expand, children: [
              if (img == null)
                cover(null)
              else
                FutureBuilder<Uint8List?>(
                    future: assetBytes(lib.store.assetFile(meta.id, img).path), builder: (_, s) => cover(s.data)),
              if (meta.locked)
                Center(
                  child: Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.45), shape: BoxShape.circle),
                    child: Icon(AppIcons.lock, color: Colors.white, size: 22),
                  ),
                ),
              if (meta.favorite)
                Positioned(top: 8, right: 8, child: Icon(AppIcons.favorites, color: Colors.amber.shade300, size: 18)),
            ]),
          ),
        ),
        const SizedBox(height: 10),
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: Text(meta.title,
                maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700)),
          ),
          if (onAction != null)
            SizedBox(
              height: 24,
              child: PopupMenuButton<String>(
                tooltip: 'Notebook options',
                padding: EdgeInsets.zero,
                icon: Icon(AppIcons.more, size: 18, color: p.muted),
                onSelected: onAction,
                itemBuilder: (_) => [
                  const PopupMenuItem(value: 'design', child: Text('Rename, cover and paper…')),
                  PopupMenuItem(
                      value: 'star', child: Text(meta.favorite ? 'Remove from favourites' : 'Add to favourites')),
                  const PopupMenuItem(value: 'move', child: Text('Move to folder…')),
                  const PopupMenuItem(value: 'trash', child: Text('Move to trash')),
                ],
              ),
            ),
        ]),
        const SizedBox(height: 2),
        Text('${meta.pageCount} page${meta.pageCount == 1 ? '' : 's'} · ${_when(meta.updatedAt)}',
            maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: p.muted, fontSize: 12)),
        if (folder != null)
          Text(folder!.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: Color(folder!.color), fontSize: 12)),
      ]),
    );
  }
}

class _NameDialog extends StatefulWidget {
  const _NameDialog({required this.title, required this.initial});
  final String title, initial;
  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _name = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _done() {
    final t = _name.text.trim();
    if (t.isNotEmpty) Navigator.pop(context, t);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(widget.title),
        content: TextField(
            controller: _name,
            autofocus: true,
            onSubmitted: (_) => _done(),
            decoration: const InputDecoration(labelText: 'Name')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: _done, child: const Text('Save')),
        ],
      );
}

class _PinDialog extends StatefulWidget {
  const _PinDialog({required this.meta});
  final NotebookMeta meta;
  @override
  State<_PinDialog> createState() => _PinDialogState();
}

class _PinDialogState extends State<_PinDialog> {
  final _pin = TextEditingController();
  bool _wrong = false;

  void _check() {
    if (_pinHash(widget.meta.id, _pin.text) == widget.meta.lockHash) {
      Navigator.pop(context, true);
    } else {
      setState(() => _wrong = true);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        icon: Icon(AppIcons.lock),
        title: Text('${widget.meta.title} is locked'),
        content: TextField(
          controller: _pin,
          autofocus: true,
          obscureText: true,
          keyboardType: TextInputType.number,
          onSubmitted: (_) => _check(),
          decoration: InputDecoration(labelText: 'PIN', errorText: _wrong ? 'Wrong PIN' : null),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: _check, child: const Text('Open')),
        ],
      );
}

// ---- one notebook, to read only (while the tablet still has an older app) -------------------------------------------------------------------

class NotebookPage extends StatefulWidget {
  const NotebookPage({super.key, required this.lib, required this.meta});
  final WebNotes lib;
  final NotebookMeta meta;
  @override
  State<NotebookPage> createState() => _NotebookPageState();
}

class _NotebookPageState extends State<NotebookPage> {
  late final Future<Notebook> _nb = widget.lib.open(widget.meta.id);
  late final PageRenderer _renderer = PageRenderer(widget.lib.store.assetsDir(widget.meta.id).path);
  final _images = <String, Future<ui.Image>>{};
  double _zoom = 1;

  @override
  void dispose() {
    for (final f in _images.values) {
      f.then((i) => i.dispose(), onError: (_) {});
    }
    _renderer.dispose();
    super.dispose();
  }

  Future<ui.Image> _image(NotePage page, double scale) {
    // Bucket the scale so resizing the window doesn't re-render every pixel.
    final s = (scale * 4).ceil() / 4;
    return _images['${page.id}@$s'] ??= _renderer.render(page, scale: s);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Scaffold(
      backgroundColor: p.desk,
      appBar: AppBar(
        backgroundColor: p.panel,
        surfaceTintColor: Colors.transparent,
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(widget.meta.title, style: const TextStyle(fontWeight: FontWeight.w700)),
          Text('${widget.meta.pageCount} pages · edited ${_when(widget.meta.updatedAt)}',
              style: TextStyle(color: p.muted, fontSize: 12)),
        ]),
        actions: [
          IconButton(
              tooltip: 'Smaller',
              onPressed: _zoom > 0.6 ? () => setState(() => _zoom -= 0.2) : null,
              icon: Icon(AppIcons.minus)),
          Text('${(_zoom * 100).round()}%', style: TextStyle(color: p.muted)),
          IconButton(
              tooltip: 'Bigger',
              onPressed: _zoom < 2.4 ? () => setState(() => _zoom += 0.2) : null,
              icon: Icon(AppIcons.add)),
          const SizedBox(width: 8),
        ],
      ),
      body: FutureBuilder<Notebook>(
        future: _nb,
        builder: (context, snap) {
          if (snap.hasError) {
            return Center(
                child: _Message(icon: AppIcons.syncNow, title: 'Could not open this notebook', text: '${snap.error}'));
          }
          if (!snap.hasData) return const Center(child: CircularProgressIndicator());
          final pages = snap.data!.pages;
          return LayoutBuilder(builder: (context, box) {
            final dpr = MediaQuery.devicePixelRatioOf(context);
            return ListView.builder(
              padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 16),
              itemCount: pages.length,
              itemBuilder: (_, i) {
                final page = pages[i];
                final width = ((box.maxWidth - 32).clamp(200.0, 860.0) * _zoom).toDouble();
                final scale = (width * dpr / page.width).clamp(0.5, 4.0).toDouble();
                return Center(
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 22),
                    child: Column(children: [
                      SizedBox(
                        width: width,
                        child: AspectRatio(
                          aspectRatio: page.width / page.height,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: Color(page.paperColor),
                              boxShadow: [BoxShadow(color: p.shadow, blurRadius: 18, offset: const Offset(0, 6))],
                            ),
                            child: FutureBuilder<ui.Image>(
                              future: _image(page, scale),
                              builder: (_, s) => s.hasData
                                  ? RawImage(image: s.data, fit: BoxFit.fill, filterQuality: FilterQuality.medium)
                                  : const Center(
                                      child: SizedBox(
                                          width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                          [if (page.title?.isNotEmpty ?? false) page.title!, 'Page ${i + 1} of ${pages.length}']
                              .join(' · '),
                          style: TextStyle(color: p.muted, fontSize: 12)),
                    ]),
                  ),
                );
              },
            );
          });
        },
      ),
    );
  }
}
