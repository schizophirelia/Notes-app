import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../data/local_store.dart';
import '../models/models.dart';
import '../sync/drive_api.dart';
import '../sync/drive_sync.dart';
import '../sync/google_auth.dart';
import '../theme.dart';
import '../widgets/app_icons.dart';
import '../errors.dart';

/// Makes the Drive client for version history; tests swap in a fake.
DriveApi Function() historyApi = () => DriveApi(GoogleAuth.instance.token);

/// Whether Drive backup is on (tests can say yes).
Future<bool> Function(LocalStore store) historyAvailable =
    (store) async => GoogleAuth.instance.configured && (await SyncState.load(store)).enabled;

/// Lists the versions of [nb] kept in Google Drive and restores one as a
/// copy (the notebook you have stays as it is). Returns the restored
/// notebook, if one was restored.
Future<Notebook?> showVersionHistory(BuildContext context, LocalStore store, Notebook nb) =>
    showDialog<Notebook>(context: context, builder: (_) => _History(store: store, nb: nb));

class _History extends StatefulWidget {
  const _History({required this.store, required this.nb});
  final LocalStore store;
  final Notebook nb;

  @override
  State<_History> createState() => _HistoryState();
}

class _HistoryState extends State<_History> {
  List<DriveRevision>? _versions;
  String? _fileId, _error;
  bool _off = false, _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      if (!await historyAvailable(widget.store)) {
        if (mounted) setState(() => _off = true);
        return;
      }
      final api = historyApi();
      final files = await api.list("appProperties has { key='key' and value='nb:${widget.nb.id}' } and trashed=false");
      if (files.isEmpty) {
        if (mounted) setState(() => _versions = const []);
        return;
      }
      _fileId = files.first.id;
      final v = await api.revisions(_fileId!);
      if (mounted) setState(() => _versions = v);
    } catch (e) {
      if (mounted) setState(() => _error = plainError(e));
    }
  }

  static String _when(DateTime t) {
    final l = t.toLocal();
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${l.day} ${months[l.month - 1]} ${l.year}, ${l.hour.toString().padLeft(2, '0')}:${l.minute.toString().padLeft(2, '0')}';
  }

  Future<void> _restore(DriveRevision r) async {
    setState(() => _busy = true);
    try {
      final bytes = await historyApi().downloadRevision(_fileId!, r.id);
      final j = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      final copy = Notebook.fromJson({...j, 'id': newId(), 'title': '${widget.nb.title} (${_when(r.modified)})'});
      copy.folderId = widget.nb.folderId;
      // Pictures and PDF pages never change once written, so today's copies serve the old version too.
      final src = widget.store.assetsDir(widget.nb.id);
      if (await src.exists()) {
        final dst = widget.store.assetsDir(copy.id);
        await dst.create(recursive: true);
        await for (final f in src.list()) {
          if (f is File) await f.copy('${dst.path}/${f.uri.pathSegments.last}');
        }
      }
      await widget.store.save(copy);
      if (mounted) Navigator.pop(context, copy);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = couldnt('restore it', e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final Widget body;
    if (_off) {
      body = Text(
          'Turn on "Website & Drive sync" in the library sidebar. From then on every notebook is backed up to your '
          'Google Drive by itself, and its earlier versions show up here.',
          style: TextStyle(color: pal.body));
    } else if (_error != null) {
      body = Text(_error!, style: TextStyle(color: pal.danger));
    } else if (_versions == null) {
      body = const SizedBox(height: 120, child: Center(child: CircularProgressIndicator()));
    } else if (_versions!.isEmpty) {
      body = Text('No versions in Drive yet. They appear after the next backup.', style: TextStyle(color: pal.body));
    } else {
      body = ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 420),
        child: ListView(shrinkWrap: true, children: [
          for (final (i, r) in _versions!.indexed)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(i == 0 ? AppIcons.cloudSync : AppIcons.history, color: pal.muted),
              title: Text(_when(r.modified), style: const TextStyle(fontWeight: FontWeight.w700)),
              subtitle: Text(i == 0 ? 'Latest backup' : (r.kept ? 'Kept for good' : 'Kept for 30 days')),
              trailing: i == 0
                  ? null
                  : OutlinedButton(onPressed: _busy ? null : () => _restore(r), child: const Text('Restore as copy')),
            ),
        ]),
      );
    }
    return AlertDialog(
      title: Row(children: [
        Icon(AppIcons.history),
        const SizedBox(width: 10),
        const Expanded(child: Text('Version history')),
      ]),
      content: SizedBox(width: 440, child: body),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
    );
  }
}
