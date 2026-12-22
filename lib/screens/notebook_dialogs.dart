import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../services/language.dart';

import '../theme.dart';
import 'package:share_plus/share_plus.dart';

import '../canvas/notebook_controller.dart';
import '../data/local_store.dart';
import '../data/templates.dart';
import '../export/pdf_export.dart';
import '../models/models.dart';
import '../widgets/app_icons.dart';
import '../errors.dart';
import '../widgets/asset_image.dart' show onWebsite;

// ---- export -------------------------------------------------------------------

enum ExportRange { all, current }

/// Asks what to export, builds the PDF and shares or saves it.
Future<void> showExportDialog(BuildContext context, NotebookController c) async {
  final assets = c.store.assetsDir(c.notebook.id).path;
  final hasTapes = c.notebook.pages.any((p) => p.tapes.isNotEmpty);
  var range = ExportRange.all;
  var withTapes = false;
  final action = await showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, set) => AlertDialog(
        title: const Text('Export as PDF'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          SegmentedButton<ExportRange>(
            segments: [
              ButtonSegment(value: ExportRange.all, label: Text('All ${c.notebook.pages.length} pages')),
              ButtonSegment(value: ExportRange.current, label: Text('Page ${c.pageIndex + 1} only')),
            ],
            selected: {range},
            onSelectionChanged: (s) => set(() => range = s.first),
          ),
          if (hasTapes)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: withTapes,
              onChanged: (v) => set(() => withTapes = v ?? false),
              title: const Text('Keep revision tape covering answers'),
            ),
          const SizedBox(height: 6),
          Text(
              onWebsite
                  ? 'It goes to your computer\'s downloads.'
                  : 'Save it to Google Drive or your files, or share it to any app.',
              style: TextStyle(color: context.pal.muted)),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          OutlinedButton.icon(
              onPressed: () => Navigator.pop(ctx, 'save'),
              icon: Icon(AppIcons.backup),
              label: Text(onWebsite ? 'Download' : 'Save to Drive or files')),
          if (!onWebsite)
            FilledButton.icon(
                onPressed: () => Navigator.pop(ctx, 'share'), icon: Icon(AppIcons.share), label: const Text('Share')),
        ],
      ),
    ),
  );
  if (action == null || !context.mounted) return;

  await c.flush();
  if (!context.mounted) return;
  final progress = ValueNotifier('Preparing…');
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => AlertDialog(
      content: Row(children: [
        const CircularProgressIndicator(),
        const SizedBox(width: 20),
        ValueListenableBuilder(valueListenable: progress, builder: (_, v, __) => Text(v)),
      ]),
    ),
  );
  Uint8List? bytes;
  Object? error;
  try {
    bytes = await PdfExporter.build(
      c.notebook,
      assetsDir: assets,
      pageIndexes: range == ExportRange.current ? [c.pageIndex] : null,
      withTapes: withTapes,
      onProgress: (d, t) => progress.value = 'Page $d of $t',
    );
  } catch (e) {
    error = e;
  } finally {
    if (context.mounted) Navigator.of(context).pop();
  }
  if (!context.mounted) return;
  if (bytes == null) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(couldnt('export', error ?? 'unknown'))));
    return;
  }
  final name = PdfExporter.fileName(c.notebook.title);
  if (action == 'save') {
    await saveBytes(context, bytes, name, 'application/pdf');
  } else {
    await shareBytes(bytes, name, 'application/pdf', title: c.notebook.title);
  }
}

/// System save dialog: on Android it lists Google Drive, Downloads, etc.
Future<void> saveBytes(BuildContext context, Uint8List bytes, String name, String mime) async {
  try {
    final uri = await FilePicker.saveFile(fileName: name, bytes: bytes, mimeType: mime, dialogTitle: 'Save $name');
    if (uri != null && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Saved $name')));
    }
  } catch (e) {
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(couldnt('save', e))));
  }
}

Future<void> shareBytes(Uint8List bytes, String name, String mime, {String? title}) async {
  final f = await PdfExporter.writeTemp(bytes, name);
  await SharePlus.instance.share(ShareParams(files: [XFile(f.path, mimeType: mime)], title: title ?? name));
}

// ---- pick a page (move selection, links) ----------------------------------------

String pageLabel(NotePage p, int i) => p.title == null ? 'Page ${i + 1}' : 'Page ${i + 1} · ${p.title}';

Future<int?> pickPage(BuildContext context, Notebook nb, {required String title, int? exclude}) {
  return showDialog<int>(
    context: context,
    builder: (ctx) => SimpleDialog(
      title: Text(title),
      children: [
        SizedBox(
          width: 360,
          height: 360,
          child: ListView(children: [
            for (final (i, p) in nb.pages.indexed)
              if (i != exclude)
                ListTile(
                  leading: Icon(p.bookmarked ? AppIcons.bookmarked : AppIcons.layout),
                  title: Text(pageLabel(p, i)),
                  onTap: () => Navigator.pop(ctx, i),
                ),
          ]),
        ),
      ],
    ),
  );
}

/// Links the lasso selection to a page in this or another notebook.
Future<void> showLinkDialog(BuildContext context, NotebookController c) async {
  final metas = (await c.store.listNotebooks()).where((m) => m.id != c.notebook.id).toList();
  if (!context.mounted) return;
  String? notebookId; // null: this one
  Notebook? other;
  final result = await showDialog<(String, String)>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, set) {
      final nb = notebookId == null ? c.notebook : other;
      return AlertDialog(
        title: const Text('Link to a page'),
        content: SizedBox(
          width: 380,
          height: 400,
          child: Column(children: [
            DropdownButtonFormField<String?>(
              initialValue: notebookId,
              decoration: const InputDecoration(labelText: 'Notebook'),
              items: [
                DropdownMenuItem(value: null, child: Text('${c.notebook.title} (this notebook)')),
                for (final m in metas) DropdownMenuItem(value: m.id, child: Text(m.title)),
              ],
              onChanged: (v) async {
                set(() {
                  notebookId = v;
                  other = null;
                });
                if (v != null) {
                  final loaded = await c.store.loadNotebook(v);
                  set(() => other = loaded);
                }
              },
            ),
            const SizedBox(height: 8),
            Expanded(
              child: nb == null
                  ? const Center(child: CircularProgressIndicator())
                  : ListView(children: [
                      for (final (i, p) in nb.pages.indexed)
                        ListTile(
                          title: Text(pageLabel(p, i)),
                          trailing: Icon(AppIcons.link),
                          onTap: () => Navigator.pop(
                              ctx, (p.id, notebookId == null ? pageLabel(p, i) : '${nb.title}, ${pageLabel(p, i)}')),
                        ),
                    ]),
            ),
          ]),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel'))],
      );
    }),
  );
  if (result == null) return;
  c.linkSelection(pageId: result.$1, notebookId: notebookId, label: result.$2);
}

Future<String?> askText(BuildContext context, {required String title, String? initial, String hint = ''}) {
  final ctl = TextEditingController(text: initial ?? '');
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

// ---- stickers -----------------------------------------------------------------

const kEmojiStickers = [
  '⭐', '✅', '❌', '❗', '❓', '💡', '📌', '📎', '🔥', '❤️', '👍', '🎯',
  '📚', '✏️', '🧪', '🧬', '🔬', '🧮', '📐', '🌍', '⏰', '🗓️', '🎉', '😊',
  // planner
  '☀️', '🌙', '☕', '🏃', '💧', '🍎', '🎵', '🛒', '📝', '📖', '💤', '🌸',
  '👉', '➡️', '⬅️', '⬆️', '⬇️', '🔁', '⚠️', '🚩', '🏆', '💯', '🙌', '✨',
];
const kLabelStickers = [
  ('Exam!', 0xFFE53950), ('Important', 0xFFEF6C00), ('Review', 0xFF1E88E5), ('Done', 0xFF2E7D32),
  ('Ask teacher', 0xFF7B1FA2), ('Formula', 0xFF00897B), ('Homework', 0xFF5E35B1), ('Key idea', 0xFFFFB300),
  // planner
  ('Today', 0xFF0090FF), ('Due', 0xFFD6409F), ('Quiz', 0xFFF76B15), ('Deadline', 0xFFC62828),
  ('Mon', 0xFF546E7A), ('Tue', 0xFF546E7A), ('Wed', 0xFF546E7A), ('Thu', 0xFF546E7A),
  ('Fri', 0xFF546E7A), ('Weekend', 0xFF12A594), ('Goal', 0xFF6E56CF), ('In progress', 0xFFFFB224),
];

Future<Sticker?> pickSticker(BuildContext context) {
  return showModalBottomSheet<Sticker>(
    context: context,
    showDragHandle: true,
    builder: (ctx) => Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Stickers', style: Theme.of(ctx).textTheme.titleLarge),
        const SizedBox(height: 12),
        Wrap(spacing: 10, runSpacing: 10, children: [
          for (final e in kEmojiStickers)
            InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () => Navigator.pop(ctx, Sticker(value: e, x: 0, y: 0)),
              child:
                  SizedBox(width: 52, height: 52, child: Center(child: Text(e, style: const TextStyle(fontSize: 32)))),
            ),
        ]),
        const SizedBox(height: 16),
        Wrap(spacing: 10, runSpacing: 10, children: [
          for (final (t, col) in kLabelStickers)
            ActionChip(
              label: Text(t, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
              backgroundColor: Color(col),
              side: BorderSide.none,
              onPressed: () => Navigator.pop(ctx, Sticker(kind: 'label', value: t, x: 0, y: 0, size: 40, color: col)),
            ),
        ]),
      ]),
    ),
  );
}

// ---- templates ----------------------------------------------------------------

/// Lets you pick one of your PDF templates (or add one). Returns a new page.
Future<NotePage?> pickTemplatePage(BuildContext context, LocalStore store, String notebookId,
    {Future<({String path, String title})?> Function()? pickPdf}) async {
  final templates = TemplateStore(store);
  return showModalBottomSheet<NotePage>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (ctx) => StatefulBuilder(builder: (ctx, set) {
      return FutureBuilder<List<PageTemplate>>(
        future: templates.list(),
        builder: (ctx, snap) {
          final list = snap.data ?? const [];
          return Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('My templates', style: Theme.of(ctx).textTheme.titleLarge),
              const SizedBox(height: 4),
              Text('Turn any PDF page (a planner, a lab sheet, a worksheet) into a page you can reuse.',
                  style: TextStyle(color: context.pal.muted)),
              const SizedBox(height: 16),
              Wrap(spacing: 16, runSpacing: 16, children: [
                for (final t in list)
                  GestureDetector(
                    onTap: () async {
                      final page = await templates.newPage(notebookId, t);
                      if (ctx.mounted) Navigator.pop(ctx, page);
                    },
                    onLongPress: () async {
                      await templates.remove(t);
                      set(() {});
                    },
                    child: Column(children: [
                      Container(
                        width: 120,
                        height: 120 * t.height / t.width,
                        decoration: BoxDecoration(
                            border: Border.all(color: context.pal.border), borderRadius: BorderRadius.circular(6)),
                        clipBehavior: Clip.antiAlias,
                        child: Image.file(File(templates.fileOf(t).path), fit: BoxFit.cover, cacheWidth: 300),
                      ),
                      const SizedBox(height: 6),
                      SizedBox(
                          width: 120,
                          child:
                              Text(t.name, maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center)),
                    ]),
                  ),
                InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () async {
                    final picked = await (pickPdf ?? (() async => null))();
                    if (picked == null) return;
                    await templates.addFromPdf(picked.path, picked.title);
                    set(() {});
                  },
                  child: Container(
                    width: 120,
                    height: 170,
                    decoration: BoxDecoration(
                      border: Border.all(color: context.pal.strongBorder),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                      Icon(AppIcons.pdf, size: 30),
                      const SizedBox(height: 8),
                      const Text('Add from PDF', textAlign: TextAlign.center),
                    ]),
                  ),
                ),
              ]),
              if (list.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text('Long-press a template to remove it.', style: TextStyle(color: context.pal.muted, fontSize: 12)),
              ],
            ]),
          );
        },
      );
    }),
  );
}

/// Lets tests swap the on-device translator.
Translator Function() translatorFactory = MlKitTranslator.new;

/// Shows the selected words with on-device translation and a dictionary link.
Future<void> showLookUpSheet(BuildContext context, String text) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => _LookUpSheet(initial: text),
  );
}

class _LookUpSheet extends StatefulWidget {
  const _LookUpSheet({required this.initial});
  final String initial;

  @override
  State<_LookUpSheet> createState() => _LookUpSheetState();
}

class _LookUpSheetState extends State<_LookUpSheet> {
  late final _text = TextEditingController(text: widget.initial);
  String _from = 'en', _to = 'ar';
  String? _result;
  bool _busy = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _translate() async {
    setState(() {
      _busy = true;
      _result = null;
    });
    try {
      final r = await translatorFactory().translate(_text.text, _from, _to);
      if (mounted) setState(() => _result = r);
    } catch (_) {
      if (mounted) setState(() => _result = 'Couldn\'t translate. The first time for each language needs internet.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    DropdownButton<String> lang(String v, ValueChanged<String> on) => DropdownButton<String>(
          value: v,
          underline: const SizedBox(),
          items: [for (final e in kLanguages.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
          onChanged: (x) => setState(() => on(x!)),
        );
    return Padding(
      padding: EdgeInsets.fromLTRB(24, 0, 24, 24 + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('Translate or look up', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 12),
        TextField(
          controller: _text,
          minLines: 1,
          maxLines: 4,
          decoration: const InputDecoration(labelText: 'Text', hintText: 'Write or type a word or sentence'),
        ),
        const SizedBox(height: 8),
        Row(children: [
          lang(_from, (v) => _from = v),
          const Padding(padding: EdgeInsets.symmetric(horizontal: 8), child: Text('→')),
          lang(_to, (v) => _to = v),
          const Spacer(),
          OutlinedButton(
            onPressed: _text.text.trim().isEmpty ? null : () => lookUpWord(_text.text.trim()),
            child: const Text('Define'),
          ),
          const SizedBox(width: 8),
          FilledButton(onPressed: _busy ? null : _translate, child: const Text('Translate')),
        ]),
        if (_busy) const Padding(padding: EdgeInsets.only(top: 16), child: LinearProgressIndicator()),
        if (_result != null)
          Container(
            margin: const EdgeInsets.only(top: 16),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.primaryContainer, borderRadius: BorderRadius.circular(14)),
            child: SelectableText(_result!, style: const TextStyle(fontSize: 18)),
          ),
        const SizedBox(height: 4),
        Text('Translation runs on the tablet. Each language downloads once, then works offline.',
            style: Theme.of(context).textTheme.bodySmall),
      ]),
    );
  }
}
