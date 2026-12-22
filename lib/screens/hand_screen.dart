import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../canvas/smoothing.dart';
import '../data/local_store.dart';
import '../errors.dart';
import '../hand/hand_doc.dart';
import '../hand/handwriting.dart';
import '../models/models.dart' show InkPoint;
import '../theme.dart';
import '../widgets/app_icons.dart';

Future<void> openHandScreen(BuildContext context, LocalStore store) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => HandScreen(store: store)));

/// "My handwriting": write each character once, and it becomes a font.
class HandScreen extends StatefulWidget {
  const HandScreen({super.key, required this.store});
  final LocalStore store;

  @override
  State<HandScreen> createState() => _HandScreenState();
}

class _HandScreenState extends State<HandScreen> {
  // A copy, so what is on the pages changes once, when this screen closes.
  late HandDoc _doc = HandDoc.fromJson(handwriting.doc.toJson());
  String _group = HandDoc.groups.keys.first;

  /// Fingers write until a pen is used here (unless they always may);
  /// from then on they scroll.
  bool _penOnly = true, _penSeen = true;

  Timer? _saveTimer;
  bool _unsaved = false;

  @override
  void initState() {
    super.initState();
    widget.store.loadPrefs().then((p) {
      if (!mounted) return;
      setState(() {
        _penOnly = p['penOnly'] as bool? ?? true;
        _penSeen = p['penSeen'] as bool? ?? false;
      });
    });
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    if (_unsaved) unawaited(_save().catchError((_) {}));
    unawaited(handwriting.use(_doc));
    super.dispose();
  }

  Future<void> _save() async {
    _unsaved = false;
    try {
      await widget.store.saveHandwriting(_doc);
    } catch (e) {
      _unsaved = true;
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(couldnt('save your letters', e))));
    }
  }

  void _changed() {
    setState(() {});
    _unsaved = true;
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 600), _save);
  }

  Future<void> _startAgain() async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Start again?'),
        content: const Text('This removes every letter you wrote here. Text in your handwriting goes back to the '
            'normal font until you write new ones.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep my letters')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Remove them')),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    _doc = HandDoc(typed: _doc.typed, claude: _doc.claude)..edited();
    _changed();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final chars = HandDoc.groups[_group]!.split('');
    int written(String g) => HandDoc.groups[g]!.split('').where(_doc.glyphs.containsKey).length;
    return Scaffold(
      appBar: AppBar(
        title: const Text('My handwriting'),
        actions: [
          if (_doc.glyphs.isNotEmpty) TextButton(onPressed: _startAgain, child: const Text('Start again')),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: FilledButton(onPressed: () => Navigator.of(context).maybePop(), child: const Text('Done')),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(padding: const EdgeInsets.fromLTRB(20, 8, 20, 28), children: [
          Text(
              'Write each letter once, the way you normally would. Sit it on the line; small letters reach the dashed '
              'line. You can skip any you don\'t need: those use the normal font.',
              style: TextStyle(color: p.muted, height: 1.4)),
          const SizedBox(height: 14),
          Container(
            height: 84,
            padding: const EdgeInsets.symmetric(horizontal: 18),
            decoration: BoxDecoration(
                color: p.panel, borderRadius: BorderRadius.circular(16), border: Border.all(color: p.border)),
            child: Semantics(
              container: true,
              label: 'Preview of your handwriting',
              child: CustomPaint(
                  size: Size.infinite,
                  painter: _PreviewPainter(_doc, _doc.updatedAt, _samples[_group]!, ink: p.text, missing: p.faint)),
            ),
          ),
          const SizedBox(height: 14),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final g in HandDoc.groups.keys)
              ChoiceChip(
                label: Text('$g  ${written(g)}/${HandDoc.groups[g]!.length}'),
                selected: g == _group,
                onSelected: (_) => setState(() => _group = g),
              ),
          ]),
          const SizedBox(height: 14),
          LayoutBuilder(builder: (context, box) {
            const gap = 10.0;
            final across = math.max(3, (box.maxWidth / 138).floor());
            final w = (box.maxWidth - gap * (across - 1)) / across;
            return Wrap(spacing: gap, runSpacing: gap, children: [
              for (final ch in chars)
                _LetterBox(
                  key: ValueKey(ch),
                  char: ch,
                  width: w,
                  strokes: _doc.glyphs[ch] ?? const [],
                  fingersWrite: !_penOnly || !_penSeen,
                  onPen: () {
                    if (!_penSeen) setState(() => _penSeen = true);
                  },
                  onStroke: (s) {
                    _doc.addStroke(ch, s);
                    _changed();
                  },
                  onClear: () {
                    _doc.clear(ch);
                    _changed();
                  },
                ),
            ]);
          }),
          const SizedBox(height: 22),
          Text('Use it for', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16, color: p.text)),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('What I type'),
            subtitle: const Text('New text boxes start in your handwriting. Change any box with the button in the '
                'text toolbar.'),
            value: _doc.typed,
            onChanged: (v) {
              _doc
                ..typed = v
                ..edited();
              _changed();
            },
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Claude\'s answers'),
            subtitle: const Text('Explanations, summaries, flashcards and practice questions.'),
            value: _doc.claude,
            onChanged: (v) {
              _doc
                ..claude = v
                ..edited();
              _changed();
            },
          ),
        ]),
      ),
    );
  }

  static const _samples = {
    'Small letters': 'the quick brown fox jumps over a lazy dog',
    'Capitals': 'The Quick Brown Fox Jumps Over A Lazy Dog',
    'Numbers': '0 1 2 3 4 5 6 7 8 9   x² + 3x = 10',
    'Signs': 'Why? "Because (a + b) = 10%!"',
    'Maths': '√x ≤ 2π   θ = 30°   Δx → 0',
  };
}

// ---- one box to write in ------------------------------------------------------------

/// Where the lines of a writing box are, in ems.
const _above = 0.98, _below = 0.5;

class _LetterBox extends StatefulWidget {
  const _LetterBox({
    super.key,
    required this.char,
    required this.width,
    required this.strokes,
    required this.fingersWrite,
    required this.onPen,
    required this.onStroke,
    required this.onClear,
  });
  final String char;
  final double width;
  final List<List<InkPoint>> strokes;
  final bool fingersWrite;
  final VoidCallback onPen, onClear;
  final ValueChanged<List<InkPoint>> onStroke;

  @override
  State<_LetterBox> createState() => _LetterBoxState();
}

class _LetterBoxState extends State<_LetterBox> {
  final _live = ValueNotifier<List<InkPoint>>(const []);
  int? _pointer;
  OneEuro2D? _steady;

  double get _em => widget.width / 1.2;

  @override
  void dispose() {
    _live.dispose();
    super.dispose();
  }

  static bool _isPen(PointerEvent e) =>
      e.kind == PointerDeviceKind.stylus || e.kind == PointerDeviceKind.invertedStylus;

  void _add(PointerEvent e) {
    final q = e.localPosition;
    final (x, y) = _steady!.filter(q.dx, q.dy, e.timeStamp.inMicroseconds / 1000);
    final span = e.pressureMax - e.pressureMin;
    final force = _isPen(e) && span > 0 ? ((e.pressure - e.pressureMin) / span).clamp(0.0, 1.0) : 0.5;
    _live.value = [..._live.value, InkPoint(x / _em, y / _em - _above, force)];
  }

  void _down(PointerDownEvent e) {
    if (_isPen(e)) widget.onPen();
    if (_pointer != null || (e.kind == PointerDeviceKind.touch && !widget.fingersWrite)) return;
    _pointer = e.pointer;
    _steady = OneEuro2D.forLevel(1);
    _add(e);
  }

  void _move(PointerMoveEvent e) {
    if (e.pointer == _pointer) _add(e);
  }

  void _up(PointerEvent e, {bool keep = true}) {
    if (e.pointer != _pointer) return;
    _pointer = null;
    final s = _live.value;
    _live.value = const [];
    if (keep) widget.onStroke(s);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final primary = Theme.of(context).colorScheme.primary;
    final done = widget.strokes.isNotEmpty;
    return Container(
      width: widget.width,
      clipBehavior: Clip.antiAlias,
      foregroundDecoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: done ? primary.withValues(alpha: 0.55) : p.border)),
      decoration: BoxDecoration(color: p.panel, borderRadius: BorderRadius.circular(14)),
      child: Column(children: [
        SizedBox(
          height: 36,
          child: Row(children: [
            const SizedBox(width: 12),
            Text(widget.char,
                style: TextStyle(fontWeight: FontWeight.w700, color: done ? primary : p.muted, fontSize: 16)),
            const Spacer(),
            if (done)
              IconButton(
                tooltip: 'Write ${widget.char} again',
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                onPressed: widget.onClear,
                icon: Icon(AppIcons.close, size: 16, color: p.muted),
              ),
          ]),
        ),
        // The pen writes at once instead of scrolling the page.
        RawGestureDetector(
          gestures: {
            EagerGestureRecognizer: GestureRecognizerFactoryWithHandlers<EagerGestureRecognizer>(
                EagerGestureRecognizer.new,
                (r) => r.supportedDevices = {
                      PointerDeviceKind.stylus,
                      PointerDeviceKind.invertedStylus,
                      PointerDeviceKind.mouse,
                      if (widget.fingersWrite) PointerDeviceKind.touch,
                    }),
          },
          child: Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: _down,
            onPointerMove: _move,
            onPointerUp: _up,
            onPointerCancel: (e) => _up(e, keep: false),
            child: Semantics(
              container: true,
              label: 'Write ${widget.char} here',
              child: RepaintBoundary(
                child: CustomPaint(
                  size: Size(widget.width, _em * (_above + _below)),
                  painter: _LetterPainter(widget.strokes, widget.strokes.length, _live, _em,
                      ink: p.text, line: primary.withValues(alpha: 0.45), faint: p.border),
                ),
              ),
            ),
          ),
        ),
      ]),
    );
  }
}

class _LetterPainter extends CustomPainter {
  _LetterPainter(this.strokes, this.count, this.live, this.em,
      {required this.ink, required this.line, required this.faint})
      : super(repaint: live);
  final List<List<InkPoint>> strokes;
  final int count;
  final ValueNotifier<List<InkPoint>> live;
  final double em;
  final Color ink, line, faint;

  @override
  void paint(Canvas canvas, Size size) {
    final base = _above * em, small = base - HandDoc.xHeight * em;
    canvas.drawLine(
        Offset(8, base),
        Offset(size.width - 8, base),
        Paint()
          ..color = line
          ..strokeWidth = 1.5);
    final dash = Paint()
      ..color = faint
      ..strokeWidth = 1.5;
    for (var x = 8.0; x < size.width - 8; x += 9) {
      canvas.drawLine(Offset(x, small), Offset(math.min(x + 5, size.width - 8), small), dash);
    }
    canvas
      ..translate(0, base)
      ..scale(em);
    final pen = Paint()..color = ink;
    for (final s in strokes.followedBy([if (live.value.isNotEmpty) live.value])) {
      final wide = [for (final q in s) InkPoint(q.x, q.y, 0.036 * (0.7 + 0.6 * q.pressure))];
      canvas.drawPath(HandShape([wide], 0).path(), pen);
    }
  }

  @override
  bool shouldRepaint(_LetterPainter old) =>
      !identical(old.strokes, strokes) || old.count != count || old.em != em || old.ink != ink || old.line != line;
}

/// A line of text in the letters written so far; missing ones are faint.
class _PreviewPainter extends CustomPainter {
  _PreviewPainter(this.doc, this.version, this.text, {required this.ink, required this.missing});
  final HandDoc doc;
  final DateTime version;
  final String text;
  final Color ink, missing;

  @override
  void paint(Canvas canvas, Size size) {
    // Laid out at one em per unit first, then made to fit.
    final parts = <(HandShape?, TextPainter?, double)>[];
    var width = 0.0;
    for (final ch in text.split('')) {
      final s = doc.shape(ch);
      final tp = s != null
          ? null
          : (TextPainter(
              text: TextSpan(text: ch, style: TextStyle(fontSize: 100, color: missing, fontFamily: 'Jakarta')),
              textDirection: TextDirection.ltr)
            ..layout());
      final w = s?.advance ?? tp!.width / 100;
      parts.add((s, tp, w));
      width += w;
    }
    final em = math.min(size.width / width, 38.0);
    canvas
      ..translate(0, size.height / 2 + em * 0.28)
      ..scale(em);
    for (final (s, tp, w) in parts) {
      if (s != null) {
        canvas.drawPath(s.path(), Paint()..color = ink);
      } else if (tp != null) {
        canvas
          ..save()
          ..scale(0.01);
        tp.paint(canvas, Offset(0, -tp.computeDistanceToActualBaseline(TextBaseline.alphabetic)));
        canvas.restore();
        tp.dispose();
      }
      canvas.translate(w, 0);
    }
  }

  @override
  bool shouldRepaint(_PreviewPainter old) =>
      !identical(old.doc, doc) || old.version != version || old.text != text || old.ink != ink;
}
