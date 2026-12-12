import 'dart:async';
import 'dart:convert';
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

// ---- data: what the tablet put in Drive ---------------------------------------

/// The synced library, read from the "Notes sync" folder in Drive.
class WebLibrary {
  WebLibrary._(this.api, this.files, this.folders, this.notebooks, this.updated);
  final DriveApi api;
  final Map<String, DriveFile> files;
  final List<Folder> folders;
  final List<NotebookMeta> notebooks;
  final DateTime? updated;
  final _notebooks = <String, Future<Notebook>>{};
  final _assets = <String, Future<Uint8List?>>{};

  /// Null when the tablet hasn't synced anything yet.
  static Future<WebLibrary?> load(DriveApi api) async {
    final folder = await api.findFolder();
    if (folder == null) return null;
    final files = {
      for (final f in await api.children(folder.id))
        if (f.key != null) f.key!: f
    };
    final lib = files['library'];
    if (lib == null) return null;
    final j = jsonDecode(utf8.decode(await api.download(lib.id))) as Map<String, dynamic>;
    final metas = [
      for (final m in (j['notebooks'] as List? ?? const [])) NotebookMeta.fromJson(m as Map<String, dynamic>)
    ]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return WebLibrary._(
      api,
      files,
      [for (final f in (j['folders'] as List? ?? const [])) Folder.fromJson(f as Map<String, dynamic>)],
      metas,
      lib.modified,
    );
  }

  Future<Notebook> notebook(String id) => _notebooks[id] ??= () async {
        final f = files['nb:$id'];
        if (f == null) throw DriveError('This notebook has not synced yet.');
        return Notebook.fromJson(jsonDecode(utf8.decode(await api.download(f.id))) as Map<String, dynamic>);
      }();

  Future<Uint8List?> asset(String notebookId, String name) => _assets['$notebookId/$name'] ??= () async {
        final f = files['asset:$notebookId/$name'];
        if (f == null) return null;
        try {
          return await api.download(f.id);
        } catch (_) {
          return null;
        }
      }();
}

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
  WebSession({required this.cached, required this.signIn, required this.signOut});
  final String? Function() cached;
  final Future<String> Function({bool chooseAccount}) signIn;
  final void Function() signOut;
}

class NotesWebApp extends StatelessWidget {
  const NotesWebApp({super.key, required this.session, this.apiFor});
  final WebSession session;

  /// Builds the Drive client for a token (tests pass a fake).
  final DriveApi Function(TokenProvider)? apiFor;

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Notes',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light(),
        darkTheme: AppTheme.dark(),
        home: WebHome(session: session, apiFor: apiFor),
      );
}

class WebHome extends StatefulWidget {
  const WebHome({super.key, required this.session, this.apiFor});
  final WebSession session;
  final DriveApi Function(TokenProvider)? apiFor;
  @override
  State<WebHome> createState() => _WebHomeState();
}

class _WebHomeState extends State<WebHome> {
  String? _token;
  WebLibrary? _lib;
  bool _loading = false, _empty = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _token = widget.session.cached();
    if (_token != null) _load();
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
      setState(() => _error = '$e'.replaceFirst('Exception: ', ''));
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final api = (widget.apiFor ?? DriveApi.new)(_tokenFor);
      final lib = await WebLibrary.load(api);
      setState(() {
        _lib = lib;
        _empty = lib == null;
      });
    } on DriveError catch (e) {
      setState(() {
        if (e.unauthorized) _token = null;
        _error = e.message;
      });
    } catch (e) {
      setState(() => _error = 'Could not load your notes: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _signOut() {
    widget.session.signOut();
    setState(() {
      _token = null;
      _lib = null;
      _empty = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_token == null) return _SignInPage(onSignIn: () => _signIn(choose: true), error: _error);
    if (_lib == null) {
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
    return LibraryPage(lib: _lib!, onRefresh: _load, onSignOut: _signOut, refreshing: _loading, error: _error);
  }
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
                'Your notebooks from the tablet, on any computer. Sign in with the Google account you use for '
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
            Text('Read-only. The site only sees the files the Notes app made in your Drive.',
                textAlign: TextAlign.center, style: TextStyle(color: p.faint, fontSize: 12)),
          ]),
        ),
      ),
    );
  }
}

// ---- library ----------------------------------------------------------------------

class LibraryPage extends StatefulWidget {
  const LibraryPage(
      {super.key,
      required this.lib,
      required this.onRefresh,
      required this.onSignOut,
      this.refreshing = false,
      this.error});
  final WebLibrary lib;
  final VoidCallback onRefresh;
  final VoidCallback onSignOut;
  final bool refreshing;
  final String? error;
  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  String? _folder; // null = all, '*' = favourites
  String _query = '';
  final _unlocked = <String>{};

  /// Folders in tree order with their depth.
  List<(Folder, int)> get _tree {
    final all = widget.lib.folders;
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
      for (final f in widget.lib.folders) {
        if (f.parentId != null && out.contains(f.parentId) && out.add(f.id)) grew = true;
      }
    }
    return out;
  }

  List<NotebookMeta> get _shown {
    final inFolder = _folder == null || _folder == '*' ? null : _within(_folder!);
    final q = _query.trim().toLowerCase();
    return widget.lib.notebooks.where((m) {
      if (_folder == '*' && !m.favorite) return false;
      if (inFolder != null && !inFolder.contains(m.folderId)) return false;
      if (q.isEmpty) return true;
      return m.title.toLowerCase().contains(q) ||
          m.tags.any((t) => t.toLowerCase().contains(q)) ||
          (!m.locked && m.searchText.toLowerCase().contains(q));
    }).toList();
  }

  Future<void> _open(NotebookMeta m) async {
    if (m.locked && !_unlocked.contains(m.id)) {
      final ok = await showDialog<bool>(context: context, builder: (_) => _PinDialog(meta: m));
      if (ok != true) return;
      _unlocked.add(m.id);
    }
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => NotebookPage(lib: widget.lib, meta: m)));
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final wide = MediaQuery.sizeOf(context).width >= 900;
    final lib = widget.lib;
    final shown = _shown;
    Widget side(String? id, IconData icon, String label, int count, {Color? color, int depth = 0}) {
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
          trailing: Text('$count', style: TextStyle(color: p.faint, fontSize: 12)),
          onTap: () => setState(() => _folder = id),
        ),
      );
    }

    final sidebar = [
      side(null, AppIcons.allNotebooks, 'All notebooks', lib.notebooks.length),
      side('*', AppIcons.favorites, 'Favourites', lib.notebooks.where((m) => m.favorite).length),
      if (lib.folders.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 6),
          child: Text('FOLDERS',
              style: TextStyle(color: p.faint, fontSize: 11, fontWeight: FontWeight.w700, letterSpacing: 1)),
        ),
      for (final (f, depth) in _tree)
        side(f.id, AppIcons.folder, f.name, lib.notebooks.where((m) => _within(f.id).contains(m.folderId)).length,
            color: Color(f.color), depth: depth),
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
            onPressed: widget.refreshing ? null : widget.onRefresh,
            icon: widget.refreshing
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
            if (widget.error != null)
              MaterialBanner(
                content: Text(widget.error!),
                actions: [TextButton(onPressed: widget.onSignOut, child: const Text('Sign in again'))],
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
                      padding: const EdgeInsets.fromLTRB(28, 24, 28, 40),
                      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: 190, mainAxisSpacing: 26, crossAxisSpacing: 26, childAspectRatio: 0.56),
                      itemCount: shown.length,
                      itemBuilder: (_, i) => _NotebookCard(
                          meta: shown[i],
                          lib: lib,
                          folder: lib.folders.where((f) => f.id == shown[i].folderId).firstOrNull,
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
  const _NotebookCard({required this.meta, required this.lib, required this.onTap, this.folder});
  final NotebookMeta meta;
  final WebLibrary lib;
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
                FutureBuilder<Uint8List?>(future: lib.asset(meta.id, img), builder: (_, s) => cover(s.data)),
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
        Text(meta.title,
            maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700)),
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

// ---- one notebook -------------------------------------------------------------------

class NotebookPage extends StatefulWidget {
  const NotebookPage({super.key, required this.lib, required this.meta});
  final WebLibrary lib;
  final NotebookMeta meta;
  @override
  State<NotebookPage> createState() => _NotebookPageState();
}

class _NotebookPageState extends State<NotebookPage> {
  late final Future<Notebook> _nb = widget.lib.notebook(widget.meta.id);
  late final PageRenderer _renderer = PageRenderer.withLoader((f) => widget.lib.asset(widget.meta.id, f));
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
