import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart' show setEquals;

import 'package:material_ui/material_ui.dart';

import '../models/models.dart';

const double kLineSpacing = 40;

/// Where a layout's tickable boxes are, in page units, numbered in order.
List<Rect> checkboxRects(PaperStyle paper, Size size) {
  if (paper != PaperStyle.todo) return const [];
  final out = <Rect>[];
  var y = 190.0;
  for (var i = 0; i < 3; i++, y += 70) {
    out.add(Rect.fromLTWH(80, y + 16, 24, 24));
  }
  for (y += 100; y < size.height - 60; y += 56) {
    out.add(Rect.fromLTWH(64, y - 30, 22, 22));
  }
  return out;
}

/// Ticks in the boxes the user has checked.
class CheckPainter extends CustomPainter {
  CheckPainter(this.page);
  final NotePage page;

  @override
  void paint(Canvas canvas, Size size) {
    final boxes = checkboxRects(page.paper, Size(page.width, page.height));
    final p = Paint()
      ..color = const Color(0xFF2E8B57)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.4
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    for (final i in page.checked) {
      if (i >= boxes.length) continue;
      final r = boxes[i].deflate(4);
      canvas.drawPath(
          Path()
            ..moveTo(r.left, r.top + r.height * 0.55)
            ..lineTo(r.left + r.width * 0.4, r.bottom)
            ..lineTo(r.right + 3, r.top - 3),
          p);
    }
  }

  @override
  bool shouldRepaint(CheckPainter old) => true;
}

class PaperPainter extends CustomPainter {
  PaperPainter(this.paper, {this.color = 0xFFFFFFFF, this.background = true, this.lineScale = 1});
  final PaperStyle paper;
  final int color;

  /// False when the page shows an imported PDF/photo: only the lines are drawn.
  final bool background;

  /// Thicker lines for small previews, where 1pt lines would vanish.
  final double lineScale;

  static const _ink = Color(0xFFCAD3E0); // ruled lines
  static const _frame = Color(0xFFA9B6C9); // boxes and dividers
  static const _labelColor = Color(0xFF8592A8);
  static const _tint = Color(0x0D3F51B5); // header bands

  late final _line = Paint()
    ..color = _ink
    ..strokeWidth = 1 * lineScale;
  late final _strong = Paint()
    ..color = _frame
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.6 * lineScale;
  late final _margin = Paint()
    ..color = const Color(0x66E57373)
    ..strokeWidth = 1.5 * lineScale;
  late final _dot = Paint()..color = const Color(0xFFB4BFCE);
  final _fill = Paint()..color = _tint;

  @override
  void paint(Canvas canvas, Size size) {
    if (background) canvas.drawRect(Offset.zero & size, Paint()..color = Color(color));
    if (isDarkPaper(color)) {
      _line.color = const Color(0xFF3C424E);
      _strong.color = const Color(0xFF555C6B);
      _dot.color = const Color(0xFF4A505D);
      _fill.color = const Color(0x14FFFFFF);
    }
    final w = size.width, h = size.height;
    switch (paper) {
      case PaperStyle.blank:
        break;
      case PaperStyle.lined:
        _lines(canvas, Rect.fromLTRB(0, kLineSpacing * 2, w, h), kLineSpacing);
        canvas.drawLine(const Offset(90, 0), Offset(90, h), _margin);
      case PaperStyle.narrow:
        _lines(canvas, Rect.fromLTRB(0, 90, w, h), 30);
        canvas.drawLine(const Offset(80, 0), Offset(80, h), _margin);
      case PaperStyle.grid:
        _grid(canvas, Offset.zero & size, kLineSpacing, _line);
      case PaperStyle.dots:
        _dots(canvas, Offset.zero & size, kLineSpacing);
      case PaperStyle.graph:
        _grid(
            canvas,
            Offset.zero & size,
            20,
            Paint()
              ..color = const Color(0xFFE3E9F1)
              ..strokeWidth = 0.8 * lineScale);
        _grid(canvas, Offset.zero & size, 100, _line);
        final axis = Paint()
          ..color = const Color(0xFF7D8BA3)
          ..strokeWidth = 2 * lineScale;
        final cx = (w / 2 / 100).round() * 100.0, cy = (h / 2 / 100).round() * 100.0;
        canvas.drawLine(Offset(40, cy), Offset(w - 40, cy), axis);
        canvas.drawLine(Offset(cx, 40), Offset(cx, h - 40), axis);
        _arrow(canvas, Offset(w - 40, cy), 0, axis);
        _arrow(canvas, Offset(cx, 40), -math.pi / 2, axis);
        _label(canvas, 'x', Offset(w - 60, cy + 10), 22);
        _label(canvas, 'y', Offset(cx + 12, 40), 22);
      case PaperStyle.cornell:
        final summaryTop = h - 280;
        _band(canvas, Rect.fromLTRB(0, 0, w, 120), 'TOPIC', 'DATE');
        _lines(canvas, Rect.fromLTRB(280, 160, w, summaryTop), kLineSpacing);
        canvas.drawLine(Offset(280, 120), Offset(280, summaryTop), _strong);
        canvas.drawLine(Offset(0, summaryTop), Offset(w, summaryTop), _strong);
        _label(canvas, 'CUES', const Offset(40, 140), 18);
        _label(canvas, 'NOTES', const Offset(310, 140), 18);
        _label(canvas, 'SUMMARY', Offset(40, summaryTop + 20), 18);
      case PaperStyle.music:
        const gap = 12.0, staffGap = 100.0;
        final staff = Paint()
          ..color = const Color(0xFF9AA5B5)
          ..strokeWidth = 1.2 * lineScale;
        for (double y = 100; y + gap * 4 < h - 40; y += staffGap) {
          for (var i = 0; i < 5; i++) {
            canvas.drawLine(Offset(50, y + i * gap), Offset(w - 50, y + i * gap), staff);
          }
        }
      case PaperStyle.twoColumn:
        _band(canvas, Rect.fromLTRB(0, 0, w, 110), 'TITLE', 'DATE');
        _lines(canvas, Rect.fromLTRB(50, 150, w / 2 - 25, h - 50), kLineSpacing);
        _lines(canvas, Rect.fromLTRB(w / 2 + 25, 150, w - 50, h - 50), kLineSpacing);
        canvas.drawLine(Offset(w / 2, 130), Offset(w / 2, h - 50), _strong);
      case PaperStyle.todo:
        _band(canvas, Rect.fromLTRB(0, 0, w, 120), 'TO DO', 'DATE');
        _label(canvas, 'TOP PRIORITIES', const Offset(60, 150), 18);
        var y = 190.0;
        for (var i = 0; i < 3; i++, y += 70) {
          _box(canvas, Rect.fromLTWH(60, y, w - 120, 56), radius: 12);
        }
        _label(canvas, 'TASKS', Offset(60, y + 20), 18);
        // The first task line sits clear of the TASKS label.
        for (y += 100; y < h - 60; y += 56) {
          canvas.drawLine(Offset(104, y), Offset(w - 60, y), _line);
        }
        for (final r in checkboxRects(paper, size)) {
          _checkbox(canvas, r.topLeft, r.width);
        }
      case PaperStyle.daily:
        _band(canvas, Rect.fromLTRB(0, 0, w, 120), 'TODAY', 'DATE');
        final splitX = w * 0.58;
        const top = 150.0;
        final rowH = (h - top - 50) / 15;
        for (var i = 0; i < 15; i++) {
          final y = top + i * rowH;
          canvas.drawLine(Offset(50, y + rowH), Offset(splitX - 30, y + rowH), _line);
          _label(canvas, '${7 + i}:00', Offset(54, y + rowH / 2 - 9), 17);
        }
        canvas.drawLine(Offset(120, top), Offset(120, h - 50), _line);
        final right = Rect.fromLTRB(splitX, top, w - 50, h - 50);
        final third = right.height / 3;
        for (final (i, t) in [(0, 'TOP 3'), (1, 'TO DO'), (2, 'NOTES')]) {
          final r = Rect.fromLTWH(right.left, right.top + i * third, right.width, third - 20);
          _box(canvas, r, radius: 14);
          _label(canvas, t, r.topLeft + const Offset(18, 14), 17);
          _lines(canvas, Rect.fromLTRB(r.left + 18, r.top + 50, r.right - 18, r.bottom - 10), kLineSpacing);
        }
      case PaperStyle.weekly:
        _band(canvas, Rect.fromLTRB(0, 0, w, 110), 'WEEK OF', '');
        const days = ['MONDAY', 'TUESDAY', 'WEDNESDAY', 'THURSDAY', 'FRIDAY', 'SATURDAY', 'SUNDAY', 'NOTES'];
        final grid = Rect.fromLTRB(40, 140, w - 40, h - 40);
        const gap = 18.0;
        final cw = (grid.width - gap) / 2, ch = (grid.height - gap * 3) / 4;
        for (var i = 0; i < 8; i++) {
          final r = Rect.fromLTWH(grid.left + (i % 2) * (cw + gap), grid.top + (i ~/ 2) * (ch + gap), cw, ch);
          _box(canvas, r, radius: 14, filled: i == 7);
          _label(canvas, days[i], r.topLeft + const Offset(18, 14), 17);
          _lines(canvas, Rect.fromLTRB(r.left + 18, r.top + 52, r.right - 18, r.bottom - 8), 38);
        }
      case PaperStyle.study:
        _band(canvas, Rect.fromLTRB(0, 0, w, 120), 'TOPIC', 'SUBJECT');
        final col = Rect.fromLTRB(50, 150, w - 50, h - 50);
        final keyR = Rect.fromLTWH(col.left, col.top, col.width, col.height * 0.36);
        final defR = Rect.fromLTWH(col.left, keyR.bottom + 24, col.width * 0.5 - 12, col.height * 0.3);
        final qR = Rect.fromLTWH(defR.right + 24, defR.top, col.width * 0.5 - 12, defR.height);
        final sumR = Rect.fromLTRB(col.left, defR.bottom + 24, col.right, col.bottom);
        for (final (r, t) in [
          (keyR, 'KEY IDEAS'),
          (defR, 'DEFINITIONS & FORMULAS'),
          (qR, 'QUESTIONS TO REVIEW'),
          (sumR, 'SUMMARY IN MY OWN WORDS')
        ]) {
          _box(canvas, r, radius: 16);
          _label(canvas, t, r.topLeft + const Offset(20, 16), 17);
          _lines(canvas, Rect.fromLTRB(r.left + 20, r.top + 56, r.right - 20, r.bottom - 10), kLineSpacing);
        }
      case PaperStyle.flashcards:
        final cols = w > h ? 3 : 2, rows = w > h ? 2 : 4;
        const m = 40.0, gap = 24.0;
        final cw = (w - m * 2 - gap * (cols - 1)) / cols, ch = (h - m * 2 - gap * (rows - 1)) / rows;
        var n = 1;
        for (var r = 0; r < rows; r++) {
          for (var c = 0; c < cols; c++, n++) {
            final rect = Rect.fromLTWH(m + c * (cw + gap), m + r * (ch + gap), cw, ch);
            _box(canvas, rect, radius: 18);
            canvas.drawLine(
                Offset(rect.left + 20, rect.center.dy),
                Offset(rect.right - 20, rect.center.dy),
                Paint()
                  ..color = _ink
                  ..strokeWidth = 1 * lineScale);
            _label(canvas, 'Q$n', rect.topLeft + const Offset(18, 14), 16);
            _label(canvas, 'A', Offset(rect.left + 18, rect.center.dy + 12), 16);
          }
        }
      case PaperStyle.storyboard:
        _band(canvas, Rect.fromLTRB(0, 0, w, 100), 'STORYBOARD', 'SCENE');
        final cols = w > h ? 3 : 2, rows = w > h ? 2 : 3;
        const m = 44.0, gap = 30.0, top = 130.0;
        final cw = (w - m * 2 - gap * (cols - 1)) / cols;
        final cellH = (h - top - m - gap * (rows - 1)) / rows;
        final frameH = math.min(cw * 9 / 16, cellH - 110);
        for (var r = 0; r < rows; r++) {
          for (var c = 0; c < cols; c++) {
            final x = m + c * (cw + gap), y = top + r * (cellH + gap);
            _box(canvas, Rect.fromLTWH(x, y, cw, frameH), radius: 10);
            _label(canvas, '${r * cols + c + 1}', Offset(x + 12, y + 10), 16);
            for (var l = 0; l < 3; l++) {
              final ly = y + frameH + 36 + l * 34;
              if (ly < y + cellH) canvas.drawLine(Offset(x, ly), Offset(x + cw, ly), _line);
            }
          }
        }
      case PaperStyle.mindmap:
        _dots(canvas, Offset.zero & size, 50, radius: 1.4);
        final c = Offset(w / 2, h / 2);
        final oval = Rect.fromCenter(center: c, width: 300, height: 150);
        canvas.drawOval(oval, Paint()..color = const Color(0x143F51B5));
        _dashedOval(canvas, oval);
        _label(canvas, 'MAIN IDEA', c - const Offset(46, 10), 18);
        for (var i = 0; i < 6; i++) {
          final a = -math.pi / 2 + i * math.pi / 3;
          final o = c + Offset(math.cos(a) * 330, math.sin(a) * 400);
          _dashedOval(canvas, Rect.fromCenter(center: o, width: 190, height: 96));
        }
    }
  }

  // ---- helpers -------------------------------------------------------------

  void _lines(Canvas canvas, Rect r, double spacing) {
    for (double y = r.top; y <= r.bottom; y += spacing) {
      canvas.drawLine(Offset(r.left, y), Offset(r.right, y), _line);
    }
  }

  void _grid(Canvas canvas, Rect r, double spacing, Paint p) {
    for (double y = r.top + spacing; y < r.bottom; y += spacing) {
      canvas.drawLine(Offset(r.left, y), Offset(r.right, y), p);
    }
    for (double x = r.left + spacing; x < r.right; x += spacing) {
      canvas.drawLine(Offset(x, r.top), Offset(x, r.bottom), p);
    }
  }

  void _dots(Canvas canvas, Rect r, double spacing, {double radius = 1.8}) {
    for (double y = r.top + spacing; y < r.bottom; y += spacing) {
      for (double x = r.left + spacing; x < r.right; x += spacing) {
        canvas.drawCircle(Offset(x, y), radius * lineScale, _dot);
      }
    }
  }

  void _box(Canvas canvas, Rect r, {double radius = 12, bool filled = false}) {
    final rr = RRect.fromRectAndRadius(r, Radius.circular(radius));
    if (filled) canvas.drawRRect(rr, _fill);
    canvas.drawRRect(rr, _strong);
  }

  void _checkbox(Canvas canvas, Offset at, double size) {
    canvas.drawRRect(RRect.fromRectAndRadius(at & Size(size, size), const Radius.circular(5)), _strong);
  }

  /// Tinted title strip with field labels, e.g. TOPIC ............ DATE ......
  void _band(Canvas canvas, Rect r, String left, String right) {
    canvas.drawRect(r, _fill);
    canvas.drawLine(r.bottomLeft, r.bottomRight, _strong);
    _label(canvas, left, Offset(50, r.bottom - 42), 18);
    if (right.isNotEmpty) {
      final x = r.width * 0.68;
      _label(canvas, right, Offset(x, r.bottom - 42), 18);
      canvas.drawLine(Offset(x + 70, r.bottom - 22), Offset(r.right - 50, r.bottom - 22), _line);
    }
  }

  void _label(Canvas canvas, String text, Offset at, double size) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
            fontFamily: 'Roboto',
            color: _labelColor,
            fontSize: size,
            fontWeight: FontWeight.w600,
            letterSpacing: size * 0.08),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, at);
  }

  void _arrow(Canvas canvas, Offset tip, double angle, Paint p) {
    const len = 14.0;
    for (final d in [-0.45, 0.45]) {
      final a = angle + math.pi + d;
      canvas.drawLine(tip, tip + Offset(math.cos(a), math.sin(a)) * len, p);
    }
  }

  void _dashedOval(Canvas canvas, Rect r) {
    final path = Path()..addOval(r);
    final p = Paint()
      ..color = _frame
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6 * lineScale;
    for (final m in path.computeMetrics()) {
      for (double d = 0; d < m.length; d += 16) {
        canvas.drawPath(m.extractPath(d, d + 9), p);
      }
    }
  }

  @override
  bool shouldRepaint(PaperPainter old) =>
      old.paper != paper || old.color != color || old.background != background || old.lineScale != lineScale;
}

/// Pressure maps to width: light touch ~0.4x, full press ~1.3x.
double _pw(double base, double pressure) {
  final p = pressure <= 0 ? 0.5 : pressure.clamp(0.0, 1.0);
  return base * (0.4 + 0.9 * p);
}

void paintStroke(Canvas canvas, Stroke s,
    {bool selected = false, bool faded = false, int? ink, bool darkPaper = false}) {
  final pts = s.points;
  if (pts.isEmpty) return;
  var color = Color(ink ?? s.color);
  if (faded) color = color.withValues(alpha: color.a * 0.18);

  if (selected) {
    final halo = Paint()
      ..color = const Color(0x552979FF)
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = s.width + 8;
    canvas.drawPath(_smoothPath(pts), halo);
  }

  if (s.tool == StrokeTool.highlighter) {
    // Constant width, flat ends, multiplied so text underneath stays readable.
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.square
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = s.width
      ..blendMode = darkPaper ? BlendMode.srcOver : BlendMode.multiply;
    if (darkPaper) {
      // A see-through yellow goes muddy on charcoal or navy: use a brighter,
      // pastel version so it glows like a highlighter on a blackboard.
      final a = color.a;
      paint.color = Color.lerp(color.withValues(alpha: 1), const Color(0xFFFFFFFF), 0.2)!
          .withValues(alpha: (a * 0.5 + 0.4).clamp(0.0, 0.7));
    }
    canvas.drawPath(_smoothPath(pts), paint);
    return;
  }

  final paint = Paint()
    ..color = color
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;

  // Per-segment widths: pressure for every pen; the fountain pen also gets
  // thick and thin from the direction of travel, like a 45° flat nib.
  final n = pts.length - 1;
  final widths = List<double>.filled(n, 0);
  for (var i = 0; i < n; i++) {
    final a = pts[i], b = pts[i + 1];
    var w = _pw(s.width, (a.pressure + b.pressure) / 2);
    if (s.tool == StrokeTool.fountain) {
      final ang = math.atan2(b.y - a.y, b.x - a.x);
      w *= 0.32 + 1.25 * math.sin(ang - math.pi / 4).abs();
      if (i > 0) w = widths[i - 1] * 0.55 + w * 0.45; // ease width changes
    }
    widths[i] = w;
  }

  // Neighbouring segments whose widths round to the same quarter pixel share
  // one path, so a stroke is a handful of draw calls instead of one per point.
  void segments(Paint paint, {double scale = 1, Offset shift = Offset.zero}) {
    Path? run;
    var runW = -1.0;
    void flush() {
      if (run != null) canvas.drawPath(run!, paint..strokeWidth = runW);
      run = null;
    }

    for (var i = 0; i < n; i++) {
      final a = pts[i], b = pts[i + 1];
      final w = ((widths[i] * scale) * 4).round() / 4;
      if (w != runW) {
        flush();
        runW = w;
      }
      final Offset from;
      if (i == 0 || i == n - 1) {
        from = a.offset + shift;
        run ??= (Path()..moveTo(from.dx, from.dy));
        run!.lineTo(b.x + shift.dx, b.y + shift.dy);
      } else {
        // Quadratic through midpoints for smooth curves.
        final m1 = (pts[i - 1].offset + a.offset) / 2 + shift;
        final m2 = (a.offset + b.offset) / 2 + shift;
        run ??= (Path()..moveTo(m1.dx, m1.dy));
        run!.quadraticBezierTo(a.x + shift.dx, a.y + shift.dy, m2.dx, m2.dy);
        if (i == n - 2) run!.lineTo(pts.last.x + shift.dx, pts.last.y + shift.dy);
      }
    }
    flush();
  }

  if (s.tool == StrokeTool.pencil) {
    // Graphite: a soft core plus two grainy, slightly offset passes.
    final seed = s.id.hashCode;
    paint
      ..strokeCap = StrokeCap.butt
      ..color = color.withValues(alpha: color.a * 0.55);
    segments(paint, scale: 0.85);
    for (var k = 0; k < 2; k++) {
      final r = math.Random(seed + k);
      final off = Offset((r.nextDouble() - 0.5) * s.width * 0.5, (r.nextDouble() - 0.5) * s.width * 0.5);
      paint.color = color.withValues(alpha: color.a * (0.28 + r.nextDouble() * 0.12));
      segments(paint, scale: 0.4, shift: off);
    }
    return;
  }

  segments(paint);
}

Path _smoothPath(List<InkPoint> pts) {
  final path = Path()..moveTo(pts.first.x, pts.first.y);
  if (pts.length < 3) {
    for (final p in pts.skip(1)) {
      path.lineTo(p.x, p.y);
    }
    return path;
  }
  for (var i = 1; i < pts.length - 1; i++) {
    final m = (pts[i].offset + pts[i + 1].offset) / 2;
    path.quadraticBezierTo(pts[i].x, pts[i].y, m.dx, m.dy);
  }
  path.lineTo(pts.last.x, pts.last.y);
  return path;
}

/// Changes whenever a page's finished ink changes (a stroke added, removed,
/// moved, recoloured or resized), and only then, so the ink layer isn't
/// redrawn for unrelated changes like picking a tool.
int inkFingerprint(List<Stroke> strokes) {
  var h = Object.hash(identityHashCode(strokes), strokes.length);
  for (final s in strokes) {
    h = Object.hash(h, identityHashCode(s), identityHashCode(s.points), s.points.length, s.color, s.width, s.tool);
  }
  return h;
}

class InkPainter extends CustomPainter {
  InkPainter({required this.strokes, required this.selection, required this.version, this.replayId, this.replayMs = 0});
  final List<Stroke> strokes;
  final Set<String> selection;
  final int version;

  /// During audio replay, ink from this recording written after [replayMs]
  /// is drawn faint, so the notes appear as the lecture plays.
  final String? replayId;
  final int replayMs;

  bool _faded(Stroke s) => replayId != null && s.audioId == replayId && (s.audioMs ?? 0) > replayMs;

  /// Paper colour: on dark paper, dark ink is drawn light.
  int paper = 0xFFFFFFFF;

  /// Finished strokes are recorded once into a picture and replayed on
  /// later frames. The key changes whenever the stroke is edited.
  static final _cache = Expando<(int, ui.Picture)>('ink');

  static int _key(Stroke s, int ink, bool faded) {
    final p = s.points;
    return Object.hash(p.length, ink, s.width, s.tool, faded, p.isEmpty ? 0 : p.first.x, p.isEmpty ? 0 : p.first.y,
        p.isEmpty ? 0 : p.last.x, p.isEmpty ? 0 : p.last.y);
  }

  void _draw(Canvas canvas, Stroke s) {
    final ink = s.tool.isInk ? inkOn(paper, s.color) : s.color;
    final faded = _faded(s);
    if (selection.contains(s.id)) {
      // Selected ink is drawn live (it is usually moving), halo included.
      paintStroke(canvas, s, selected: true, faded: faded, ink: ink, darkPaper: isDarkPaper(paper));
      return;
    }
    final dark = isDarkPaper(paper);
    final key = Object.hash(_key(s, ink, faded), dark);
    var hit = _cache[s];
    if (hit == null || hit.$1 != key) {
      hit?.$2.dispose();
      final rec = ui.PictureRecorder();
      paintStroke(Canvas(rec), s, faded: faded, ink: ink, darkPaper: dark);
      hit = (key, rec.endRecording());
      _cache[s] = hit;
    }
    canvas.drawPicture(hit.$2);
  }

  @override
  void paint(Canvas canvas, Size size) {
    // Highlighter goes under pen ink, like a real highlighter on paper. The
    // layer keeps its multiply blend from darkening the paper texture.
    final hasHighlight = strokes.any((s) => s.tool == StrokeTool.highlighter);
    if (hasHighlight) canvas.saveLayer(Offset.zero & size, Paint());
    for (final s in strokes) {
      if (s.tool == StrokeTool.highlighter) _draw(canvas, s);
    }
    for (final s in strokes) {
      if (s.tool.isInk) _draw(canvas, s);
    }
    if (hasHighlight) canvas.restore();
  }

  @override
  bool shouldRepaint(InkPainter old) =>
      old.version != version ||
      !identical(old.strokes, strokes) ||
      old.paper != paper ||
      old.replayId != replayId ||
      old.replayMs != replayMs ||
      !setEquals(old.selection, selection);
}

class OverlayPainter extends CustomPainter {
  OverlayPainter({
    super.repaint,
    this.live,
    this.liveOf,
    this.liveTapeOf,
    this.predicted = const [],
    this.lasso = const [],
    this.selectionBox,
    this.eraserAt,
    this.eraserRadius = 14,
    this.liveTape,
    this.laser = const [],
    this.zoomBox,
    this.highlight,
  });
  final Stroke? live;

  /// When given, the live stroke and tape are read at paint time instead of
  /// [live] and [liveTape], so a repaint tick is enough to show them.
  final Stroke? Function()? liveOf;
  final Rect? Function()? liveTapeOf;

  /// A guessed bit of line just ahead of the pen tip (not part of [live]).
  final List<InkPoint> predicted;
  final List<Offset> lasso;
  final Rect? selectionBox;
  final Offset? eraserAt;
  final double eraserRadius;
  final Rect? liveTape;
  final List<(Offset, DateTime)> laser;
  final Rect? zoomBox;
  final Rect? highlight;

  @override
  void paint(Canvas canvas, Size size) {
    if (highlight != null) {
      canvas.drawRRect(RRect.fromRectAndRadius(highlight!.inflate(10), const Radius.circular(8)),
          Paint()..color = const Color(0x40FFC107));
    }
    if (zoomBox != null) {
      canvas.drawRect(zoomBox!, Paint()..color = const Color(0x0F4C5FD5));
      canvas.drawRect(
          zoomBox!,
          Paint()
            ..color = const Color(0xFF4C5FD5)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.5);
    }
    final tape = liveTapeOf != null ? liveTapeOf!() : liveTape;
    if (tape != null) {
      canvas.drawRRect(
          RRect.fromRectAndRadius(tape, const Radius.circular(6)), Paint()..color = const Color(0xAAFFC94D));
    }
    final l = liveOf != null ? liveOf!() : live;
    if (l != null) {
      paintStroke(canvas, l);
      if (predicted.isNotEmpty && l.points.isNotEmpty) {
        paintStroke(
            canvas,
            Stroke(
                id: 'predicted', points: [l.points.last, ...predicted], color: l.color, width: l.width, tool: l.tool));
      }
    }
    if (laser.length > 1) {
      final now = DateTime.now();
      for (var i = 1; i < laser.length; i++) {
        final age = now.difference(laser[i].$2).inMilliseconds / 900;
        final a = (1 - age).clamp(0.0, 1.0);
        canvas.drawLine(
            laser[i - 1].$1,
            laser[i].$1,
            Paint()
              ..color = Color.fromRGBO(255, 40, 60, a * 0.9)
              ..strokeWidth = 7
              ..strokeCap = StrokeCap.round
              ..maskFilter = const MaskFilter.blur(BlurStyle.solid, 3));
      }
      canvas.drawCircle(laser.last.$1, 7, Paint()..color = const Color(0xFFFF2A40));
    }
    if (lasso.length > 1) {
      final path = Path()..addPolygon(lasso, false);
      _dashed(canvas, path, const Color(0xFF2979FF));
    }
    if (selectionBox != null) {
      final r = selectionBox!.inflate(8);
      canvas.drawRRect(RRect.fromRectAndRadius(r, const Radius.circular(6)), Paint()..color = const Color(0x142979FF));
      _dashed(canvas, Path()..addRRect(RRect.fromRectAndRadius(r, const Radius.circular(6))), const Color(0xFF2979FF));
      // Resize handle: a blue dot with a diagonal double arrow.
      final h = r.bottomRight;
      canvas.drawCircle(h + const Offset(0, 2), 15, Paint()..color = const Color(0x33000000));
      canvas.drawCircle(h, 15, Paint()..color = const Color(0xFF2979FF));
      final hp = Paint()
        ..color = Colors.white
        ..strokeWidth = 2.4
        ..strokeCap = StrokeCap.round
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round;
      canvas.drawLine(h + const Offset(-6, -6), h + const Offset(6, 6), hp);
      canvas.drawPath(
          Path()
            ..moveTo(h.dx - 6, h.dy - 1)
            ..lineTo(h.dx - 6, h.dy - 6)
            ..lineTo(h.dx - 1, h.dy - 6),
          hp);
      canvas.drawPath(
          Path()
            ..moveTo(h.dx + 6, h.dy + 1)
            ..lineTo(h.dx + 6, h.dy + 6)
            ..lineTo(h.dx + 1, h.dy + 6),
          hp);
    }
    if (eraserAt != null) {
      canvas.drawCircle(
          eraserAt!,
          eraserRadius,
          Paint()
            ..color = const Color(0x88000000)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5);
    }
  }

  void _dashed(Canvas canvas, Path path, Color color) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    for (final ui.PathMetric m in path.computeMetrics()) {
      for (double d = 0; d < m.length; d += 12) {
        canvas.drawPath(m.extractPath(d, d + 6), paint);
      }
    }
  }

  @override
  bool shouldRepaint(OverlayPainter old) => true;
}

/// Revision tapes: solid strips while hidden, a faint outline once revealed.
class TapePainter extends CustomPainter {
  TapePainter(this.tapes, this.revealed);
  final List<Tape> tapes;
  final Set<String> revealed;

  /// Decorative washi tape: see-through, patterned, zig-zag torn ends.
  void _washi(Canvas canvas, Tape t, Color color) {
    final r = t.rect;
    const z = 5.0;
    final path = Path()..moveTo(r.left, r.top);
    path.lineTo(r.right, r.top);
    for (var y = r.top, k = 0; y < r.bottom; y += z, k++) {
      path.lineTo(r.right - (k.isEven ? z * 0.8 : 0), math.min(y + z, r.bottom));
    }
    path.lineTo(r.left, r.bottom);
    for (var y = r.bottom, k = 0; y > r.top; y -= z, k++) {
      path.lineTo(r.left + (k.isEven ? z * 0.8 : 0), math.max(y - z, r.top));
    }
    path.close();
    canvas.drawPath(path, Paint()..color = color.withValues(alpha: 0.78));
    canvas.save();
    canvas.clipPath(path);
    final ink = Paint()..color = Colors.white.withValues(alpha: 0.5);
    switch (t.pattern) {
      case 'stripes':
        ink.strokeWidth = 6;
        for (double x = r.left - r.height; x < r.right; x += 18) {
          canvas.drawLine(Offset(x, r.bottom), Offset(x + r.height, r.top), ink);
        }
      case 'dots':
        for (double y = r.top + 8, row = 0; y < r.bottom; y += 12, row++) {
          for (double x = r.left + 8 + (row.toInt().isOdd ? 6 : 0); x < r.right; x += 12) {
            canvas.drawCircle(Offset(x, y), 2.4, ink);
          }
        }
      case 'grid':
        ink.strokeWidth = 1.4;
        for (double x = r.left + 10; x < r.right; x += 12) {
          canvas.drawLine(Offset(x, r.top), Offset(x, r.bottom), ink);
        }
        for (double y = r.top + 10; y < r.bottom; y += 12) {
          canvas.drawLine(Offset(r.left, y), Offset(r.right, y), ink);
        }
      case 'hearts':
        for (double x = r.left + 14; x < r.right - 6; x += 28) {
          final c = Offset(x, r.center.dy);
          const s = 5.0;
          final h = Path()
            ..moveTo(c.dx, c.dy + s)
            ..cubicTo(c.dx - s * 2, c.dy - s * 0.2, c.dx - s * 0.8, c.dy - s * 1.6, c.dx, c.dy - s * 0.5)
            ..cubicTo(c.dx + s * 0.8, c.dy - s * 1.6, c.dx + s * 2, c.dy - s * 0.2, c.dx, c.dy + s);
          canvas.drawPath(h, ink);
        }
    }
    canvas.restore();
  }

  @override
  void paint(Canvas canvas, Size size) {
    for (final t in tapes) {
      final rr = RRect.fromRectAndRadius(t.rect, const Radius.circular(6));
      final color = Color(t.color);
      if (t.decorative) {
        _washi(canvas, t, color);
        continue;
      }
      if (revealed.contains(t.id)) {
        canvas.drawRRect(rr, Paint()..color = color.withValues(alpha: 0.12));
        canvas.drawRRect(
            rr,
            Paint()
              ..color = color.withValues(alpha: 0.8)
              ..style = PaintingStyle.stroke
              ..strokeWidth = 2);
        continue;
      }
      canvas.drawRRect(rr.shift(const Offset(0, 2)), Paint()..color = const Color(0x22000000));
      canvas.drawRRect(rr, Paint()..color = color);
      // Washi-tape texture: soft diagonal stripes and torn-looking ends.
      canvas.save();
      canvas.clipRRect(rr);
      final stripe = Paint()
        ..color = Colors.white.withValues(alpha: 0.18)
        ..strokeWidth = 8;
      for (double x = t.rect.left - t.rect.height; x < t.rect.right; x += 22) {
        canvas.drawLine(Offset(x, t.rect.bottom), Offset(x + t.rect.height, t.rect.top), stripe);
      }
      canvas.restore();
      final edge = Paint()..color = Colors.white.withValues(alpha: 0.55);
      for (final x in [t.rect.left + 3, t.rect.right - 3]) {
        for (double y = t.rect.top + 4; y < t.rect.bottom - 2; y += 8) {
          canvas.drawCircle(Offset(x, y), 1.6, edge);
        }
      }
    }
  }

  @override
  bool shouldRepaint(TapePainter old) => true;
}

/// Page links: a soft underline box and a round "go" chip.
class LinkPainter extends CustomPainter {
  LinkPainter(this.links);
  final List<PageLink> links;

  @override
  void paint(Canvas canvas, Size size) {
    for (final l in links) {
      final rr = RRect.fromRectAndRadius(l.rect, const Radius.circular(8));
      canvas.drawRRect(rr, Paint()..color = const Color(0x104C5FD5));
      canvas.drawLine(
          l.rect.bottomLeft + const Offset(6, 0),
          l.rect.bottomRight - const Offset(6, 0),
          Paint()
            ..color = const Color(0xFF4C5FD5)
            ..strokeWidth = 2.5
            ..strokeCap = StrokeCap.round);
      final chip = Offset(l.rect.right + 2, l.rect.top);
      canvas.drawCircle(chip, 17, Paint()..color = const Color(0xFF4C5FD5));
      final arrow = Paint()
        ..color = Colors.white
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round
        ..style = PaintingStyle.stroke;
      canvas.drawLine(chip + const Offset(-6, 6), chip + const Offset(6, -6), arrow);
      canvas.drawPath(
          Path()
            ..moveTo(chip.dx - 2, chip.dy - 6)
            ..lineTo(chip.dx + 6, chip.dy - 6)
            ..lineTo(chip.dx + 6, chip.dy + 2),
          arrow);
    }
  }

  @override
  bool shouldRepaint(LinkPainter old) => true;
}
