import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../theme.dart';

import '../models/models.dart';
import '../widgets/app_icons.dart';
import '../widgets/designs.dart';

class DesignResult {
  DesignResult(this.title, this.design);
  final String title;
  final NotebookDesign design;
}

/// Full-screen editor for a notebook's title, cover and paper.
/// Used to create a notebook and to restyle an existing one.
class DesignSheet extends StatefulWidget {
  const DesignSheet({
    super.key,
    required this.initialTitle,
    required this.initial,
    this.isNew = true,
    this.coverImageFile,
  });
  final String initialTitle;
  final NotebookDesign initial;
  final bool isNew;
  final File? coverImageFile;

  static Future<DesignResult?> show(BuildContext context,
          {String title = '', NotebookDesign? design, bool isNew = true, File? coverImageFile}) =>
      Navigator.of(context).push<DesignResult>(MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => DesignSheet(
          initialTitle: title,
          initial: design?.copy() ?? NotebookDesign(),
          isNew: isNew,
          coverImageFile: coverImageFile,
        ),
      ));

  @override
  State<DesignSheet> createState() => _DesignSheetState();
}

class _DesignSheetState extends State<DesignSheet> {
  late final TextEditingController _title = TextEditingController(text: widget.initialTitle);
  late final NotebookDesign d = widget.initial;

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  void _done() {
    final t = _title.text.trim();
    Navigator.pop(context, DesignResult(t.isEmpty ? 'Untitled' : t, d));
  }

  Widget _section(String label, Widget child) => Padding(
        padding: const EdgeInsets.only(top: 22),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 10),
          child,
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final patterns = [...kCoverPatterns, if (widget.coverImageFile != null || d.coverImage != null) 'image'];
    final scheme = Theme.of(context).colorScheme;
    final form = ListView(padding: const EdgeInsets.all(20), children: [
      TextField(
        controller: _title,
        autofocus: widget.isNew && widget.initialTitle.isEmpty,
        decoration: const InputDecoration(labelText: 'Notebook name', border: OutlineInputBorder()),
        onChanged: (_) => setState(() {}),
      ),
      _section(
        'Cover color',
        Wrap(spacing: 10, runSpacing: 10, children: [
          for (final col in kCoverColors)
            GestureDetector(
              onTap: () => setState(() {
                d.coverColor = col;
                if (d.coverPattern == 'image') d.coverPattern = 'plain';
              }),
              child: Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: Color(col),
                  shape: BoxShape.circle,
                  border: Border.all(
                      color: d.coverColor == col ? scheme.primary : Colors.transparent, width: 3),
                ),
              ),
            ),
        ]),
      ),
      _section(
        'Cover style',
        SizedBox(
          height: 96,
          child: ListView(scrollDirection: Axis.horizontal, children: [
            for (final p in patterns)
              GestureDetector(
                onTap: () => setState(() => d.coverPattern = p),
                child: Container(
                  width: 70,
                  margin: const EdgeInsets.only(right: 12),
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    border: Border.all(color: d.coverPattern == p ? scheme.primary : Colors.transparent, width: 3),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: NotebookCover(
                    design: NotebookDesign(coverColor: d.coverColor, coverPattern: p),
                    title: '',
                    imageFile: widget.coverImageFile,
                  ),
                ),
              ),
          ]),
        ),
      ),
      _section(
        'Page layout',
        LayoutGrid(
          selected: d.paper,
          paperColor: d.paperColor,
          landscape: d.landscape,
          tileWidth: 104,
          onSelect: (p) => setState(() => d.paper = p),
        ),
      ),
      _section(
        'Paper color and size',
        Wrap(crossAxisAlignment: WrapCrossAlignment.center, runSpacing: 12, children: [
          for (final col in kPaperColors)
            GestureDetector(
              onTap: () => setState(() => d.paperColor = col),
              child: Container(
                width: 34,
                height: 34,
                margin: const EdgeInsets.only(right: 10),
                decoration: BoxDecoration(
                  color: Color(col),
                  shape: BoxShape.circle,
                  border: Border.all(color: d.paperColor == col ? scheme.primary : context.pal.strongBorder,
                      width: d.paperColor == col ? 3 : 1),
                ),
              ),
            ),
          const SizedBox(width: 12),
          SegmentedButton<bool>(
            segments: [
              ButtonSegment(value: false, label: const Text('Portrait'), icon: Icon(AppIcons.portrait)),
              ButtonSegment(value: true, label: const Text('Landscape'), icon: Icon(AppIcons.landscape)),
            ],
            selected: {d.landscape},
            onSelectionChanged: (v) => setState(() => d.landscape = v.first),
          ),
        ]),
      ),
      if (!widget.isNew)
        Padding(
          padding: const EdgeInsets.only(top: 16),
          child: Text('Paper changes apply to pages you add from now on.',
              style: Theme.of(context).textTheme.bodySmall),
        ),
    ]);

    final preview = Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color.lerp(context.pal.desk, context.pal.panel, 0.4)!, context.pal.desk],
        ),
      ),
      padding: const EdgeInsets.all(32),
      child: Center(
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          SizedBox(
            width: 190,
            height: 260,
            child: NotebookCover(
                design: d,
                title: _title.text.isEmpty ? 'Untitled' : _title.text,
                imageFile: widget.coverImageFile),
          ),
          const SizedBox(width: 20),
          SizedBox(
            height: 260,
            child: PaperPreview(paper: d.paper, color: d.paperColor, landscape: d.landscape, lineScale: 3.5),
          ),
        ]),
      ),
    );

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.isNew ? 'New notebook' : 'Notebook design'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton(onPressed: _done, child: Text(widget.isNew ? 'Create' : 'Save')),
          ),
        ],
      ),
      body: LayoutBuilder(builder: (context, box) {
        if (box.maxWidth > 900) {
          return Row(children: [Expanded(flex: 5, child: form), Expanded(flex: 4, child: preview)]);
        }
        return Column(children: [SizedBox(height: 300, child: preview), Expanded(child: form)]);
      }),
    );
  }
}
