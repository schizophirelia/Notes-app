import 'package:material_ui/material_ui.dart';

import '../data/local_store.dart';
import '../models/models.dart' show AnswerKey, NotebookMeta;
import '../study/answer_keys.dart';
import '../services/language.dart';
import '../sync/drive_api.dart';
import '../sync/drive_inbox.dart';
import '../sync/google_auth.dart';
import '../theme.dart';
import '../widgets/app_icons.dart';
import 'tool_panels.dart' show kAnswerKeyColor, kPrinciplesColor;
import '../errors.dart';

/// How the app reaches Drive for PDFs from Claude; tests swap in fakes.
DriveApi Function() inboxApi =
    () => DriveApi(({bool refresh = false}) => GoogleAuth.instance.inboxToken(refresh: refresh));
Future<void> Function() connectInboxDrive = () => GoogleAuth.instance.inboxToken(interactive: true);
bool Function() inboxConfigured = () => GoogleAuth.instance.configured;

/// Opens or imports one PDF. With [open] false it is only added to the
/// Inbox folder. Returns the notebook id, or null when it failed.
typedef InboxImporter = Future<String?> Function(DriveInbox inbox, InboxPdf pdf, {bool open});

/// The PDFs Claude put in the "Notes Inbox" Drive folder, inside the app:
/// tap one to open it, or bring them all in at once.
Future<void> showClaudePdfs(BuildContext context, LocalStore store, {required InboxImporter onImport}) =>
    showDialog(context: context, builder: (_) => _InboxDialog(store: store, onImport: onImport));

class _InboxDialog extends StatefulWidget {
  const _InboxDialog({required this.store, required this.onImport});
  final LocalStore store;
  final InboxImporter onImport;

  @override
  State<_InboxDialog> createState() => _InboxDialogState();
}

enum _Stage { loading, connect, list, error }

class _InboxDialogState extends State<_InboxDialog> {
  late final DriveInbox _inbox = DriveInbox(widget.store, inboxApi());
  _Stage _stage = _Stage.loading;
  List<InboxPdf> _pdfs = const [];
  String? _error;
  bool _auto = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    _auto = await DriveInbox.autoImport(widget.store);
    if (!inboxConfigured() || !await DriveInbox.connected(widget.store)) {
      if (mounted) setState(() => _stage = _Stage.connect);
      return;
    }
    await _load();
  }

  Future<void> _load() async {
    setState(() => _stage = _Stage.loading);
    try {
      final pdfs = await _inbox.list();
      if (mounted) {
        setState(() {
          _pdfs = pdfs;
          _stage = _Stage.list;
        });
      }
    } on DriveError catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _stage = e.unauthorized ? _Stage.connect : _Stage.error;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = plainError(e);
          _stage = _Stage.error;
        });
      }
    }
  }

  Future<void> _connect() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await connectInboxDrive();
      await DriveInbox.setConnected(widget.store, true);
      if (mounted) await _load();
    } catch (e) {
      if (mounted) setState(() => _error = plainError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _open(InboxPdf pdf) async {
    Navigator.of(context).pop();
    await widget.onImport(_inbox, pdf, open: true);
  }

  /// Puts an answer key on a notebook you pick (or opens that notebook if
  /// it is already attached).
  Future<void> _attachKey(InboxPdf pdf) async {
    if (!pdf.isNew) {
      Navigator.of(context).pop();
      await widget.onImport(_inbox, pdf, open: true);
      return;
    }
    final metas = [
      for (final m in await widget.store.listNotebooks())
        if (m.deletedAt == null && !m.locked) m
    ];
    // Notebooks whose name matches the key come first.
    final base = (DriveInbox.answerKeyFor(pdf.file.name) ?? '').toLowerCase();
    int score(NotebookMeta m) => base.isNotEmpty && m.title.toLowerCase().contains(base) ? 0 : 1;
    metas.sort((a, b) => score(a).compareTo(score(b)));
    if (!mounted) return;
    final target = await showDialog<NotebookMeta>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Attach "${pdf.title}" to…'),
        contentPadding: const EdgeInsets.fromLTRB(12, 16, 12, 0),
        content: SizedBox(
          width: 420,
          height: 380,
          child: ListView(children: [
            for (final m in metas)
              ListTile(
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                leading: Icon(AppIcons.allNotebooks, color: Color(m.design.coverColor)),
                title: Text(m.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text('${m.pageCount} page${m.pageCount == 1 ? '' : 's'}'
                    '${m.answerKeys > 0 ? ' · ${m.answerKeys} answer key${m.answerKeys == 1 ? '' : 's'}' : ''}'),
                onTap: () => Navigator.pop(ctx, m),
              ),
          ]),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel'))],
      ),
    );
    if (target == null || !mounted) return;
    setState(() => _busy = true);
    try {
      final nb = await widget.store.loadNotebook(target.id);
      if (nb == null) return;
      await AnswerKeys(widget.store).attachPdf(nb, await _inbox.downloadFile(pdf.file),
          name: pdf.title, kind: pdf.keyKind, driveId: pdf.file.id, sourceModified: pdf.file.modified);
      await widget.store.save(nb);
      await _inbox.markImported(pdf, nb.id);
      await _inbox.clearCache();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Attached "${pdf.title}" to "${nb.title}"')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(couldnt('attach it', e))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (mounted) await _load();
  }

  Future<void> _importAll() async {
    setState(() => _busy = true);
    for (final p in _pdfs.where((p) => p.isNew && !p.isAnswerKey).toList().reversed) {
      if (!mounted) return;
      await widget.onImport(_inbox, p, open: false);
    }
    if (!mounted) return;
    setState(() => _busy = false);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final waiting = _pdfs.where((p) => p.isNew && !p.isAnswerKey).length;
    return Dialog(
      insetPadding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560, maxHeight: 640),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 20, 12, 8),
            child: Row(children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.primaryContainer, borderRadius: BorderRadius.circular(12)),
                child: Icon(AppIcons.inboxNew, color: Theme.of(context).colorScheme.onPrimaryContainer),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('PDFs from Claude', style: text.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
                  Text('The $kInboxFolderName folder in your Google Drive',
                      style: text.bodySmall?.copyWith(color: context.pal.muted)),
                ]),
              ),
              if (_stage == _Stage.list)
                IconButton(tooltip: 'Check again', onPressed: _busy ? null : _load, icon: Icon(AppIcons.syncNow)),
              IconButton(tooltip: 'Close', onPressed: () => Navigator.of(context).pop(), icon: Icon(AppIcons.close)),
            ]),
          ),
          Flexible(
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 200),
              child: KeyedSubtree(key: ValueKey(_stage), child: _body(context)),
            ),
          ),
          if (_stage == _Stage.list) ...[
            const Divider(),
            SwitchListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 24),
              title: const Text('Add new PDFs by themselves'),
              subtitle: const Text('Sorted into subject folders whenever the app opens'),
              value: _auto,
              onChanged: (v) {
                setState(() => _auto = v);
                DriveInbox.setAutoImport(widget.store, v);
              },
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Row(children: [
                TextButton.icon(
                    onPressed: openDriveInbox,
                    icon: Icon(AppIcons.openOut, size: 18),
                    label: const Text('Open in Drive')),
                const Spacer(),
                if (waiting > 1)
                  FilledButton.icon(
                    onPressed: _busy ? null : _importAll,
                    icon: Icon(AppIcons.download, size: 18),
                    label: Text('Add all $waiting'),
                  ),
              ]),
            ),
          ],
        ]),
      ),
    );
  }

  Widget _body(BuildContext context) {
    switch (_stage) {
      case _Stage.loading:
        return const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator()));
      case _Stage.error:
        return Padding(
          padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(_error ?? 'Something went wrong.', textAlign: TextAlign.center),
            const SizedBox(height: 12),
            FilledButton.tonal(onPressed: _load, child: const Text('Try again')),
          ]),
        );
      case _Stage.connect:
        return Padding(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('When Claude sends you a PDF it goes into the Notes Inbox folder in Drive. '
                'Connect Drive once and those PDFs show up here, ready to open with one tap.'),
            const SizedBox(height: 10),
            Text(
              'Google will ask to let Notes see your Drive files (read only). Notes only looks in the '
              'Notes Inbox folder. Your account is in test mode, so Google may first say the app isn\'t '
              'verified: tap Continue.',
              style: TextStyle(color: context.pal.muted, fontSize: 13),
            ),
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(_error!, style: TextStyle(color: context.pal.danger)),
            ],
            const SizedBox(height: 16),
            Row(children: [
              FilledButton.icon(
                onPressed: _busy || !inboxConfigured() ? null : _connect,
                icon: Icon(AppIcons.cloudSync, size: 18),
                label: Text(_busy ? 'Connecting…' : 'Connect Google Drive'),
              ),
              const SizedBox(width: 8),
              TextButton(onPressed: openDriveInbox, child: const Text('Open in Drive instead')),
            ]),
          ]),
        );
      case _Stage.list:
        if (_pdfs.isEmpty) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(24, 24, 24, 32),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(AppIcons.inbox, size: 40, color: context.pal.faint),
              const SizedBox(height: 10),
              Text('Nothing here yet. Ask Claude to send you a PDF and it will show up here.',
                  textAlign: TextAlign.center, style: TextStyle(color: context.pal.muted)),
            ]),
          );
        }
        return ListView.separated(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
          itemCount: _pdfs.length,
          separatorBuilder: (_, __) => const SizedBox(height: 2),
          itemBuilder: (context, i) => _pdfs[i].isAnswerKey
              ? _KeyRow(pdf: _pdfs[i], busy: _busy, onAttach: () => _attachKey(_pdfs[i]))
              : _PdfRow(pdf: _pdfs[i], busy: _busy, onOpen: () => _open(_pdfs[i])),
        );
    }
  }
}

class _PdfRow extends StatelessWidget {
  const _PdfRow({required this.pdf, required this.busy, required this.onOpen});
  final InboxPdf pdf;
  final bool busy;
  final VoidCallback onOpen;

  static String _ago(DateTime? t) {
    if (t == null) return '';
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 1) return 'just now';
    if (d.inHours < 1) return '${d.inMinutes} min ago';
    if (d.inDays < 1) return '${d.inHours} h ago';
    if (d.inDays < 7) return '${d.inDays} d ago';
    return '${t.day}/${t.month}/${t.year}';
  }

  static String _size(int? b) => b == null
      ? ''
      : b < 1024 * 1024
          ? '${(b / 1024).ceil()} KB'
          : '${(b / 1024 / 1024).toStringAsFixed(1)} MB';

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final where = pdf.path.isEmpty ? null : pdf.path.join(' / ');
    final details = [
      _ago(pdf.file.modified),
      _size(pdf.file.size),
      if (where != null) '→ $where',
    ].where((s) => s.isNotEmpty).join(' · ');
    return Material(
      color: pdf.isNew ? scheme.primaryContainer.withValues(alpha: 0.35) : Colors.transparent,
      borderRadius: BorderRadius.circular(14),
      child: ListTile(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        leading: Icon(AppIcons.pdf, color: pdf.isNew ? scheme.primary : context.pal.muted),
        title: Text(pdf.title,
            maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700)),
        subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Text(pdf.isNew ? (details.isEmpty ? 'New' : 'New · $details') : 'Already in your notes'),
          if (pdf.answers != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: _KeyChip('+ answer key: ${DriveInbox.baseTitle(pdf.answers!.name)}'),
            ),
          if (pdf.principles != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: _KeyChip('+ principles: ${DriveInbox.baseTitle(pdf.principles!.name)}', principles: true),
            ),
        ]),
        trailing: pdf.isNew
            ? FilledButton.tonal(onPressed: busy ? null : onOpen, child: const Text('Open'))
            : TextButton.icon(
                onPressed: busy ? null : onOpen,
                icon: Icon(AppIcons.check, size: 16),
                label: const Text('Open notebook')),
        onTap: busy ? null : onOpen,
      ),
    );
  }
}

class _KeyChip extends StatelessWidget {
  const _KeyChip(this.text, {this.principles = false});
  final String text;
  final bool principles;

  @override
  Widget build(BuildContext context) {
    final color = principles ? kPrinciplesColor : kAnswerKeyColor;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(color: color.withValues(alpha: 0.13), borderRadius: BorderRadius.circular(20)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(principles ? AppIcons.explain : AppIcons.answerKey, size: 13, color: color),
        const SizedBox(width: 4),
        Flexible(
          child: Text(text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: color)),
        ),
      ]),
    );
  }
}

/// An answer key on Drive with no worksheet of the same name: attach it to
/// any notebook.
class _KeyRow extends StatelessWidget {
  const _KeyRow({required this.pdf, required this.busy, required this.onAttach});
  final InboxPdf pdf;
  final bool busy;
  final VoidCallback onAttach;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: pdf.isNew ? kAnswerKeyColor.withValues(alpha: 0.08) : Colors.transparent,
      borderRadius: BorderRadius.circular(14),
      child: ListTile(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        leading: pdf.keyKind == AnswerKey.kPrinciples
            ? Icon(AppIcons.explain, color: kPrinciplesColor)
            : Icon(AppIcons.answerKey, color: kAnswerKeyColor),
        title: Text(pdf.title,
            maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700)),
        subtitle: Text(
            '${pdf.keyKind == AnswerKey.kPrinciples ? 'Principles' : 'Answer key'} · ${pdf.isNew ? 'not attached to a worksheet yet' : 'attached'}'),
        trailing: pdf.isNew
            ? FilledButton.tonal(onPressed: busy ? null : onAttach, child: const Text('Attach to…'))
            : TextButton(onPressed: busy ? null : onAttach, child: const Text('Open notebook')),
        onTap: busy ? null : onAttach,
      ),
    );
  }
}
