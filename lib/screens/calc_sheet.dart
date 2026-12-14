import 'dart:math' as math;

import 'package:flutter_math_fork/flutter_math.dart';
import 'package:material_ui/material_ui.dart';
import '../widgets/keyboard.dart';

import '../canvas/notebook_controller.dart';
import '../math/calculator.dart';
import '../math/math_reader.dart';
import '../models/models.dart';
import '../theme.dart';
import '../widgets/app_icons.dart';
import '../errors.dart';

/// Colour of answers the calculator writes on the page.
const kCalcInk = 0xFF2E7D32;

/// Circle some maths with the lasso, tap Calculate: the tablet reads it and
/// works it out (no internet once the reader is downloaded, no Claude budget).
Future<void> runCalculator(BuildContext context, NotebookController c) async {
  final ink = c.page.strokes.where((s) => c.selection.contains(s.id) && s.tool.isInk).toList();
  final messenger = ScaffoldMessenger.of(context);
  if (ink.isEmpty) {
    messenger.showSnackBar(const SnackBar(content: Text('Circle some handwritten maths with the lasso first.')));
    return;
  }
  if (!await mathReader.hasModel()) {
    if (!context.mounted) return;
    final ok = await showDialog<bool>(context: context, builder: (_) => const _DownloadDialog());
    if (ok != true) return;
  }
  if (!context.mounted) return;
  await showDialog<void>(context: context, builder: (_) => CalcDialog(c: c, ink: ink));
  // Nothing keeps listening for typing once the calculator closes.
  dropTextFocusSoon();
}

class _DownloadDialog extends StatefulWidget {
  const _DownloadDialog();
  @override
  State<_DownloadDialog> createState() => _DownloadDialogState();
}

class _DownloadDialogState extends State<_DownloadDialog> {
  double? _progress;
  String? _error;

  Future<void> _go() async {
    setState(() {
      _progress = 0;
      _error = null;
    });
    try {
      await mathReader.download(onProgress: (p) {
        if (mounted) setState(() => _progress = p);
      });
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _progress = null;
          _error = 'The download didn\'t finish. Check the internet connection and try again.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final busy = _progress != null;
    return AlertDialog(
      icon: Icon(AppIcons.calculator),
      title: const Text('Set up the calculator'),
      content: SizedBox(
        width: 420,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('The calculator reads your handwriting with a maths reader that lives on the tablet. '
              'It downloads once (about $kMathModelMb MB), then works offline and never uses your Claude budget.'),
          if (busy) ...[
            const SizedBox(height: 16),
            LinearProgressIndicator(value: _progress),
            const SizedBox(height: 6),
            Text('${((_progress ?? 0) * 100).round()}%'),
          ],
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ],
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(onPressed: busy ? null : _go, child: Text(_error == null ? 'Download' : 'Try again')),
      ],
    );
  }
}

/// Reads the circled ink, shows what it read and the answer, and writes the
/// answer beside the maths.
class CalcDialog extends StatefulWidget {
  const CalcDialog({super.key, required this.c, required this.ink});
  final NotebookController c;
  final List<Stroke> ink;

  @override
  State<CalcDialog> createState() => _CalcDialogState();
}

class _CalcDialogState extends State<CalcDialog> {
  String _stage = 'Reading your maths…';
  Calculation? _calc;
  String? _error;
  bool _editing = false;
  final _edit = TextEditingController();

  /// Other ways the maths could be read, to pick from with one tap.
  List<String> _others = const [];

  /// The reading being worked out now.
  String _shown = '';

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void dispose() {
    _edit.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    try {
      final all = await readMaths(widget.ink);
      final latex = all.isEmpty ? '' : all.first;
      if (!mounted) return;
      _others = all.skip(1).toList();
      if (latex.trim().isEmpty) {
        setState(() => _error = 'No maths found there. Try circling it again, a little larger.');
        return;
      }
      await _work(latex);
    } catch (e) {
      if (mounted) setState(() => _error = couldnt('read that', e));
    }
  }

  Future<void> _work(String latex) async {
    _shown = latex;
    setState(() {
      _stage = 'Working it out…';
      _calc = null;
      _error = null;
    });
    try {
      final calc = await calculateLatex(latex);
      if (!mounted) return;
      setState(() {
        _calc = calc;
        _edit.text = latex;
      });
    } catch (e) {
      if (mounted) setState(() => _error = plainError(e));
    }
  }

  void _write() {
    final calc = _calc!;
    final c = widget.c;
    var box = widget.ink.first.bounds;
    for (final s in widget.ink) {
      box = box.expandToInclude(s.bounds);
    }
    final size = (box.height * 0.45).clamp(16.0, 40.0);
    final text = calc.answerText;
    final room = c.page.width - box.right - 30;
    final w = math.min(560.0, text.length * size * 0.62 + 40);
    final t = room > math.min(w, 220)
        ? TextBlock(
            x: box.right + 14, y: box.center.dy - size * 0.8, width: math.min(w, room), text: text, fontSize: size)
        : TextBlock(
            x: box.left,
            y: box.bottom + 8,
            width: math.min(w, c.page.width - box.left - 30),
            text: text,
            fontSize: size);
    t.color = kCalcInk;
    c.checkpoint();
    c.page.texts.add(t);
    if (t.y + t.estHeight > c.page.height - 20) c.page.height = t.y + t.estHeight + 80;
    c.changed();
    Navigator.pop(context);
  }

  Widget _tex(String tex, double size, {Color? color}) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Math.tex(tex,
            textStyle: TextStyle(fontSize: size, color: color),
            onErrorFallback: (_) => Text(tex, style: TextStyle(fontSize: size * 0.8, color: color))),
      );

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final calc = _calc;
    final error = _error ?? calc?.error;
    final others = <Widget>[
      if (!_editing && _others.isNotEmpty) ...[
        const SizedBox(height: 8),
        Text('Or did you write', style: TextStyle(color: pal.muted, fontSize: 13)),
        const SizedBox(height: 4),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final o in _others)
            OutlinedButton(
              key: const ValueKey('calc-other'),
              onPressed: () {
                final was = _shown;
                setState(() => _others = [for (final x in _others) x == o ? was : x]);
                _work(o);
              },
              child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Math.tex(o,
                      textStyle: const TextStyle(fontSize: 18),
                      onErrorFallback: (_) => Text(o, style: const TextStyle(fontSize: 14)))),
            ),
        ]),
      ],
    ];
    final Widget body;
    if (calc == null && error == null) {
      body = Row(children: [
        const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5)),
        const SizedBox(width: 14),
        Text(_stage),
      ]);
    } else {
      body = Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (calc != null) ...[
          Text('I read', style: TextStyle(color: pal.muted, fontSize: 13)),
          const SizedBox(height: 6),
          if (_editing)
            TextField(
              key: const ValueKey('calc-edit'),
              controller: _edit,
              autofocus: true,
              stylusHandwritingEnabled: false,
              maxLines: 3,
              minLines: 1,
              style: const TextStyle(fontFamily: 'monospace'),
              decoration: InputDecoration(
                helperText: 'LaTeX, e.g. \\int_0^3 x^2 dx or \\frac{d}{dx} \\sin x',
                suffixIcon: IconButton(
                  tooltip: 'Work it out',
                  icon: Icon(AppIcons.calculator),
                  onPressed: () {
                    setState(() => _editing = false);
                    _work(_edit.text);
                  },
                ),
              ),
              onSubmitted: (v) {
                setState(() => _editing = false);
                _work(v);
              },
            )
          else
            Row(children: [
              Expanded(child: _tex(calc.latex, 22)),
              TextButton(onPressed: () => setState(() => _editing = true), child: const Text('Fix')),
            ]),
          ...others,
          const Divider(height: 28),
        ],
        if (error != null) ...[
          Text(error, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          if (calc == null) ...others,
        ] else if (calc != null) ...[
          Text('Answer', style: TextStyle(color: pal.muted, fontSize: 13)),
          const SizedBox(height: 6),
          _tex(calc.answerTex, 26, color: const Color(kCalcInk)),
          const SizedBox(height: 8),
          SelectableText(calc.answerText, key: const ValueKey('calc-answer'), style: TextStyle(color: pal.muted)),
        ],
      ]);
    }
    return AlertDialog(
      icon: Icon(AppIcons.calculator),
      title: const Text('Calculator'),
      content: SizedBox(width: 460, child: body),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
        if (calc != null && calc.ok)
          FilledButton.icon(
            onPressed: _write,
            icon: Icon(AppIcons.typed, size: 18),
            label: const Text('Write on page'),
          ),
      ],
    );
  }
}
