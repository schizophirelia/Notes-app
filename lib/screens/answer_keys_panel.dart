part of 'tool_panels.dart';

/// Where answer keys come from; tests swap in fakes.
class AnswerKeySources {
  const AnswerKeySources();

  /// A PDF chosen from the tablet's files.
  Future<({String path, String title})?> pickFile() => Importer.pickPdfFile();

  /// Whether Drive (the "Notes Inbox" folder) can be used.
  Future<bool> driveReady(LocalStore store) async => inboxConfigured() && await DriveInbox.connected(store);

  Future<List<DriveFile>> drivePdfs(LocalStore store) => DriveInbox(store, inboxApi()).allPdfs();

  Future<String> download(LocalStore store, DriveFile f) => DriveInbox(store, inboxApi()).downloadFile(f);

  Future<DriveFile> driveFile(String id) => inboxApi().file(id);
}

AnswerKeySources answerKeySources = const AnswerKeySources();

/// Answer keys on this worksheet: show one, attach another, swap one for a
/// newer version, rename or remove it.
class AnswerKeysPanel extends StatefulWidget {
  const AnswerKeysPanel({super.key, required this.c});
  final NotebookController c;

  @override
  State<AnswerKeysPanel> createState() => _AnswerKeysPanelState();
}

class _AnswerKeysPanelState extends State<AnswerKeysPanel> {
  NotebookController get c => widget.c;
  String? _busy;
  String? _error;
  bool _drive = false;

  /// Newer versions waiting on Drive, by key id.
  final _newer = <String, DriveFile>{};

  @override
  void initState() {
    super.initState();
    _checkDrive();
  }

  Future<void> _checkDrive() async {
    try {
      _drive = await answerKeySources.driveReady(c.store);
      if (mounted) setState(() {});
      if (!_drive) return;
      for (final k in [...c.notebook.answerKeys]) {
        if (k.driveId == null) continue;
        final f = await answerKeySources.driveFile(k.driveId!);
        if (AnswerKeys.isOutdated(k, f.modified)) _newer[k.id] = f;
      }
      if (mounted) setState(() {});
    } catch (_) {
      // Offline: keys still work, just no update check.
    }
  }

  Future<void> _run(String what, Future<void> Function() job) async {
    setState(() {
      _busy = what;
      _error = null;
    });
    try {
      await job();
    } catch (e) {
      _error = 'That didn\'t work ($e).';
    } finally {
      await DriveInbox(c.store, inboxApi()).clearCache().catchError((_) {});
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _attachFile({AnswerKey? replace, String kind = AnswerKey.kAnswers}) async {
    final f = await answerKeySources.pickFile();
    if (f == null) return;
    await _run(replace == null ? 'Adding "${f.title}"…' : 'Swapping in "${f.title}"…', () async {
      await AnswerKeys(c.store)
          .attachPdf(c.notebook, f.path, name: f.title, replace: replace, kind: kind, activate: true);
      if (replace != null) {
        replace
          ..driveId = null
          ..sourceModified = null;
        _newer.remove(replace.id);
      }
      c.answerKeysChanged(show: true);
    });
  }

  Future<void> _attachDrive({AnswerKey? replace}) async {
    final f = await _pickDrive();
    if (f == null) return;
    await _useDriveFile(f, replace: replace);
  }

  Future<void> _useDriveFile(DriveFile f, {AnswerKey? replace}) async {
    final title = DriveInbox.baseTitle(f.name);
    await _run(replace == null ? 'Adding "$title"…' : 'Updating "${replace.name}"…', () async {
      final path = await answerKeySources.download(c.store, f);
      await AnswerKeys(c.store).attachPdf(c.notebook, path,
          name: title,
          driveId: f.id,
          sourceModified: f.modified,
          replace: replace,
          kind: DriveInbox.layerKind(f.name) ?? AnswerKey.kAnswers,
          activate: true);
      if (replace != null) _newer.remove(replace.id);
      c.answerKeysChanged(show: true);
    });
  }

  Future<DriveFile?> _pickDrive() async {
    List<DriveFile> files;
    try {
      files = await answerKeySources.drivePdfs(c.store);
    } catch (e) {
      setState(() => _error = 'Couldn\'t reach Drive ($e).');
      return null;
    }
    // Files that look like answer keys come first.
    files.sort((a, b) =>
        (DriveInbox.layerKind(a.name) == null ? 1 : 0).compareTo(DriveInbox.layerKind(b.name) == null ? 1 : 0));
    if (!mounted) return null;
    return showDialog<DriveFile>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Answer key or principles from Drive'),
        contentPadding: const EdgeInsets.fromLTRB(12, 16, 12, 0),
        content: SizedBox(
          width: 420,
          height: 380,
          child: files.isEmpty
              ? const Center(child: Text('No PDFs in "Notes Inbox" yet.'))
              : ListView(children: [
                  for (final f in files)
                    ListTile(
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      leading: switch (DriveInbox.layerKind(f.name)) {
                        'principles' => Icon(AppIcons.explain, color: kPrinciplesColor),
                        'answers' => Icon(AppIcons.answerKey, color: kAnswerKeyColor),
                        _ => Icon(AppIcons.pdf),
                      },
                      title: Text(DriveInbox.baseTitle(f.name), maxLines: 2, overflow: TextOverflow.ellipsis),
                      subtitle: DriveInbox.answerKeyFor(f.name) != null ? const Text('Answer key') : null,
                      onTap: () => Navigator.pop(ctx, f),
                    ),
                ]),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel'))],
      ),
    );
  }

  Future<void> _rename(AnswerKey k) async {
    final ctl = TextEditingController(text: k.name);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Rename answer key'),
        content: TextField(controller: ctl, autofocus: true, onSubmitted: (v) => Navigator.pop(ctx, v)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctl.text), child: const Text('Rename')),
        ],
      ),
    );
    // The dialog is still fading out: let it finish before the field goes.
    Future<void>.delayed(const Duration(seconds: 1), ctl.dispose);
    if (name == null || name.trim().isEmpty) return;
    k.name = name.trim();
    c.answerKeysChanged();
  }

  void _flipKind(AnswerKey k) {
    k.kind = k.isPrinciples ? AnswerKey.kAnswers : AnswerKey.kPrinciples;
    c.answerKeysChanged();
  }

  Future<void> _remove(AnswerKey k) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Remove "${k.name}"?'),
        content: const Text('Your writing stays. You can attach this answer key again any time.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Remove')),
        ],
      ),
    );
    if (ok != true) return;
    await _run('Removing…', () async {
      await AnswerKeys(c.store).remove(c.notebook, k);
      if (k.driveId != null) await DriveInbox.forgetKey(c.store, k.driveId!);
      _newer.remove(k.id);
      c.answerKeysChanged();
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final keys = c.notebook.answerKeys;
        final current = c.notebook.currentKey;
        return _Card(children: [
          _Title('Answers & principles',
              trailing: keys.isEmpty
                  ? null
                  : Row(mainAxisSize: MainAxisSize.min, children: [
                      Text(c.showAnswers ? 'Showing' : 'Hidden', style: TextStyle(color: context.pal.muted)),
                      const SizedBox(width: 6),
                      Switch(
                          value: c.showAnswers,
                          onChanged: (_) => c.toggleAnswers(),
                          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap),
                    ])),
          if (keys.isEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                'Attach a PDF of the answers, or a principle explainer (the ideas behind the questions). '
                'It lies over this worksheet, hidden until you show it.',
                style: TextStyle(color: context.pal.muted, height: 1.35),
              ),
            ),
          if (keys.any((k) => k.isPrinciples) && keys.any((k) => !k.isPrinciples))
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: SegmentedButton<String>(
                key: const ValueKey('layer-choice'),
                showSelectedIcon: false,
                segments: [
                  ButtonSegment(
                      value: AnswerKey.kAnswers,
                      label: const Text('Answer key'),
                      icon: Icon(AppIcons.answerKey, size: 18)),
                  ButtonSegment(
                      value: AnswerKey.kPrinciples,
                      label: const Text('Principles'),
                      icon: Icon(AppIcons.explain, size: 18)),
                ],
                selected: {current?.kind ?? AnswerKey.kAnswers},
                onSelectionChanged: (v) {
                  final pick = keys.lastWhere((k) => k.kind == v.first);
                  c.showKey(pick.id);
                },
              ),
            ),
          for (final k in keys)
            _KeyTile(
              k: k,
              index: keys.indexOf(k),
              active: k == current,
              showing: c.showAnswers && k == current,
              newer: _newer[k.id],
              busy: _busy != null,
              onShow: () => c.showKey(k.id),
              onUpdate: () => _useDriveFile(_newer[k.id]!, replace: k),
              onAction: (a) => switch (a) {
                'rename' => _rename(k),
                'file' => _attachFile(replace: k),
                'drive' => _attachDrive(replace: k),
                'kind' => _flipKind(k),
                _ => _remove(k),
              },
              drive: _drive,
            ),
          if (keys.isNotEmpty && c.showAnswers) ...[
            const _Label('How strongly it shows'),
            Slider(
              value: c.answersOpacity,
              min: 0.2,
              max: 1,
              onChanged: c.setAnswersOpacity,
            ),
          ],
          if (_busy != null) ...[
            const SizedBox(height: 10),
            const LinearProgressIndicator(),
            const SizedBox(height: 6),
            Text(_busy!, style: TextStyle(color: context.pal.muted)),
          ],
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(_error!, style: TextStyle(color: context.pal.danger)),
            ),
          const SizedBox(height: 12),
          Wrap(spacing: 8, runSpacing: 8, children: [
            FilledButton.tonalIcon(
              onPressed: _busy == null ? () => _attachFile() : null,
              icon: Icon(AppIcons.answerKey, size: 18),
              label: const Text('Attach answers'),
            ),
            FilledButton.tonalIcon(
              key: const ValueKey('attach-principles'),
              onPressed: _busy == null ? () => _attachFile(kind: AnswerKey.kPrinciples) : null,
              icon: Icon(AppIcons.explain, size: 18),
              label: const Text('Attach principles'),
            ),
            if (_drive)
              OutlinedButton.icon(
                onPressed: _busy == null ? () => _attachDrive() : null,
                icon: Icon(AppIcons.cloudSync, size: 18),
                label: const Text('From Drive'),
              ),
          ]),
        ]);
      },
    );
  }
}

/// The colour answer keys are marked with across the app.
const kAnswerKeyColor = Color(0xFF2E9E6A);

/// The colour principle explainers are marked with.
const kPrinciplesColor = Color(0xFF6C4FD8);

/// Colour and icon for a key's kind.
Color keyColor(AnswerKey? k) => k != null && k.isPrinciples ? kPrinciplesColor : kAnswerKeyColor;
IconData keyIcon(AnswerKey? k) => k != null && k.isPrinciples ? AppIcons.explain : AppIcons.answerKey;

class _KeyTile extends StatelessWidget {
  const _KeyTile({
    required this.k,
    required this.index,
    required this.active,
    required this.showing,
    required this.newer,
    required this.busy,
    required this.onShow,
    required this.onUpdate,
    required this.onAction,
    required this.drive,
  });
  final AnswerKey k;
  final int index;
  final bool active, showing, busy, drive;
  final DriveFile? newer;
  final VoidCallback onShow, onUpdate;
  final ValueChanged<String> onAction;

  static String _when(DateTime t) {
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    final l = t.toLocal();
    return '${l.day} ${months[l.month - 1]}, ${l.hour.toString().padLeft(2, '0')}:${l.minute.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final p = context.pal;
    final color = keyColor(k);
    final source = '${k.isPrinciples ? 'Principles' : 'Answer key'} · ${k.fromDrive ? 'from Drive' : 'from a file'}';
    final changed =
        k.updatedAt.difference(k.addedAt).inSeconds > 1 ? 'updated ${_when(k.updatedAt)}' : 'added ${_when(k.addedAt)}';
    final pages = '${k.pages.length} page${k.pages.length == 1 ? '' : 's'}';
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: active ? color.withValues(alpha: 0.10) : p.desk.withValues(alpha: 0.5),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: active ? color.withValues(alpha: 0.55) : p.border),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: busy ? null : onShow,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 10, 4, 10),
            child: Row(children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: active ? color : color.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(12),
                ),
                alignment: Alignment.center,
                child: Icon(keyIcon(k), size: 20, color: active ? Colors.white : color),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Flexible(
                      child: Text(k.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontWeight: FontWeight.w700, color: p.text)),
                    ),
                    if (showing) ...[
                      const SizedBox(width: 6),
                      _Pill('Showing', color),
                    ],
                  ]),
                  const SizedBox(height: 2),
                  Text('$source · $changed · $pages', style: TextStyle(fontSize: 12, color: p.muted)),
                  if (newer != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Row(children: [
                        _Pill('New version on Drive', scheme.primary),
                        const SizedBox(width: 6),
                        TextButton(
                          onPressed: busy ? null : onUpdate,
                          style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                          child: const Text('Update'),
                        ),
                      ]),
                    ),
                ]),
              ),
              PopupMenuButton<String>(
                tooltip: 'Options for ${k.name}',
                enabled: !busy,
                icon: Icon(AppIcons.more, size: 20),
                onSelected: onAction,
                itemBuilder: (_) => [
                  _menuItem('rename', AppIcons.rename, 'Rename'),
                  _menuItem('file', AppIcons.pdf, 'Replace with a PDF…'),
                  if (drive) _menuItem('drive', AppIcons.cloudSync, 'Replace from Drive…'),
                  _menuItem('kind', k.isPrinciples ? AppIcons.answerKey : AppIcons.explain,
                      k.isPrinciples ? 'This is an answer key' : 'This is a principle explainer'),
                  _menuItem('remove', AppIcons.delete, 'Remove'),
                ],
              ),
            ]),
          ),
        ),
      ),
    );
  }

  PopupMenuItem<String> _menuItem(String v, IconData icon, String label) => PopupMenuItem(
      value: v,
      child: Row(children: [
        Icon(icon, size: 20),
        const SizedBox(width: 12),
        Flexible(child: Text(label, overflow: TextOverflow.ellipsis)),
      ]));
}

class _Pill extends StatelessWidget {
  const _Pill(this.text, this.color);
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: BoxDecoration(color: color.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(20)),
        child: Text(text, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: color)),
      );
}
