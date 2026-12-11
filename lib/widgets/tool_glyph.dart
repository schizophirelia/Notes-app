import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:material_ui/material_ui.dart' show Colors;

/// Which drawing tool a [ToolGlyph] shows.
enum GlyphKind { pen, highlighter, eraser, lasso, text, tape, laser }

/// Small illustrated tool icons for the pen toolbar. Unlike a font icon,
/// the pen nib and highlighter tip are drawn in the current ink colour, so
/// the toolbar shows at a glance what you will write with.
class ToolGlyph extends StatelessWidget {
  const ToolGlyph(this.kind, {super.key, this.ink, this.line = const Color(0xFF3A4152), this.size = 26});

  final GlyphKind kind;

  /// Ink colour for the pen nib or highlighter tip.
  final Color? ink;

  /// Colour for outlines and the line-drawn glyphs (lasso, text).
  final Color line;
  final double size;

  @override
  Widget build(BuildContext context) => CustomPaint(
        size: Size.square(size),
        painter: _GlyphPainter(kind, ink, line),
      );
}

class _GlyphPainter extends CustomPainter {
  _GlyphPainter(this.kind, this.ink, this.line);
  final GlyphKind kind;
  final Color? ink;
  final Color line;

  static const _metal = Color(0xFFD5DAE3);
  static const _body = Color(0xFF2F3647);

  @override
  void paint(Canvas canvas, Size size) {
    final u = size.width / 24; // design on a 24-unit grid
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.scale(u);
    switch (kind) {
      case GlyphKind.pen:
        _pen(canvas);
      case GlyphKind.highlighter:
        _highlighter(canvas);
      case GlyphKind.eraser:
        _eraser(canvas);
      case GlyphKind.lasso:
        _lasso(canvas);
      case GlyphKind.text:
        _text(canvas);
      case GlyphKind.tape:
        _tape(canvas);
      case GlyphKind.laser:
        _laser(canvas);
    }
    canvas.restore();
  }

  Paint _fill(Color c) => Paint()..color = c;
  Paint get _outline => Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.1
    ..strokeJoin = StrokeJoin.round
    ..color = line;

  // A slim pen lying at 45°: white barrel, cap, grip band and nib tip in
  // the ink colour, nib bottom-left.
  void _pen(Canvas canvas) {
    final color = ink ?? const Color(0xFF111111);
    canvas.rotate(math.pi / 4);
    final barrel = RRect.fromLTRBAndCorners(-2.8, -11.5, 2.8, 3.5,
        topLeft: const Radius.circular(2.8), topRight: const Radius.circular(2.8));
    final nib = Path()
      ..moveTo(-2.8, 3.5)
      ..lineTo(2.8, 3.5)
      ..lineTo(0.35, 11.6)
      ..lineTo(-0.35, 11.6)
      ..close();
    canvas.drawRRect(barrel, _fill(Colors.white));
    canvas.save();
    canvas.clipRRect(barrel);
    canvas.drawRect(const Rect.fromLTRB(-2.8, -11.5, 2.8, -6.5), _fill(color)); // cap
    canvas.drawRect(const Rect.fromLTRB(-2.8, 0.6, 2.8, 3.5), _fill(color)); // grip
    canvas.restore();
    canvas.drawRect(const Rect.fromLTRB(-1.6, -9.8, -0.7, -7.2), _fill(const Color(0x59FFFFFF)));
    canvas.drawPath(nib, _fill(_metal));
    final tip = Path()
      ..moveTo(-1.55, 7.6)
      ..lineTo(1.55, 7.6)
      ..lineTo(0.35, 11.6)
      ..lineTo(-0.35, 11.6)
      ..close();
    canvas.drawPath(tip, _fill(color));
    final all = Path()
      ..addRRect(barrel)
      ..addPath(nib, Offset.zero);
    canvas.drawPath(all, _outline);
    canvas.drawLine(const Offset(-2.8, -6.5), const Offset(2.8, -6.5), _outline);
  }

  // A chunky marker with a slanted chisel tip, body in the highlight colour.
  void _highlighter(Canvas canvas) {
    final color = Color((ink ?? const Color(0xFFFFEB3B)).toARGB32() | 0xFF000000);
    canvas.rotate(math.pi / 4);
    final body = RRect.fromLTRBAndCorners(-4.2, -11.5, 4.2, 2.5,
        topLeft: const Radius.circular(2.2), topRight: const Radius.circular(2.2));
    final collar = Path()
      ..moveTo(-4.2, 2.5)
      ..lineTo(4.2, 2.5)
      ..lineTo(2.6, 6)
      ..lineTo(-2.6, 6)
      ..close();
    final chisel = Path()
      ..moveTo(-2.6, 6)
      ..lineTo(2.6, 6)
      ..lineTo(2.6, 9)
      ..lineTo(-2.6, 11.5)
      ..close();
    canvas.drawRRect(body, _fill(color));
    canvas.drawRect(const Rect.fromLTRB(-4.2, -11.5, 4.2, -7), _fill(_body));
    canvas.drawRect(const Rect.fromLTRB(-2.8, -6, -1.6, 1.5), _fill(const Color(0x66FFFFFF)));
    canvas.drawPath(collar, _fill(_body));
    canvas.drawPath(chisel, _fill(color));
    final all = Path()
      ..addRRect(body)
      ..addPath(collar, Offset.zero)
      ..addPath(chisel, Offset.zero);
    canvas.drawPath(all, _outline);
  }

  // A two-tone block eraser with a paper sleeve.
  void _eraser(Canvas canvas) {
    canvas.save();
    canvas.rotate(math.pi / 4);
    final block = RRect.fromLTRBR(-4.8, -10.5, 4.8, 8.5, const Radius.circular(2.4));
    canvas.drawRRect(block, _fill(const Color(0xFFFF8FA6)));
    canvas.drawRect(const Rect.fromLTRB(-4.8, -10.5, 4.8, 1.5), _fill(const Color(0xFF5B6CE0)));
    canvas.save();
    canvas.clipRRect(block);
    canvas.drawRect(const Rect.fromLTRB(-4.8, -10.5, 4.8, -8.4), _fill(const Color(0xFFFF8FA6)));
    canvas.restore();
    canvas.drawRect(const Rect.fromLTRB(-3.4, -6.5, -2.2, 0), _fill(const Color(0x55FFFFFF)));
    canvas.drawRRect(block, _outline);
    canvas.restore();
    // a few crumbs where it rubs
    final crumbs = Paint()..color = line.withValues(alpha: 0.55);
    canvas.drawCircle(const Offset(-9.6, 9.0), 0.85, crumbs);
    canvas.drawCircle(const Offset(-7.4, 10.6), 0.7, crumbs);
    canvas.drawCircle(const Offset(-10.6, 11.4), 0.55, crumbs);
  }

  // A dashed lasso loop with a trailing rope ending in a dot.
  void _lasso(Canvas canvas) {
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8
      ..strokeCap = StrokeCap.round
      ..color = line;
    final loop = Path()..addOval(Rect.fromCenter(center: const Offset(1, -3), width: 19, height: 13));
    for (final m in loop.computeMetrics()) {
      for (double d = 0; d < m.length; d += 4.6) {
        canvas.drawPath(m.extractPath(d, d + 2.6), p);
      }
    }
    final rope = Path()
      ..moveTo(-4.6, 2.6)
      ..cubicTo(-3.2, 5.6, -6.8, 6.6, -6.4, 9.4);
    canvas.drawPath(rope, p);
    canvas.drawCircle(const Offset(-6.4, 10.4), 1.7, Paint()..color = line);
  }

  // "Aa" with a text cursor.
  void _text(Canvas canvas) {
    final tp = TextPainter(
      text: TextSpan(
        children: [
          TextSpan(text: 'A', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: line)),
          TextSpan(text: 'a', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: line)),
        ],
        style: const TextStyle(fontFamily: 'Roboto', height: 1),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, Offset(-tp.width / 2 - 2, -tp.height / 2 + 0.5));
    final cursor = Paint()
      ..color = const Color(0xFF5B6CE0)
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round;
    final x = tp.width / 2 + 0.5;
    canvas.drawLine(Offset(x, -8), Offset(x, 8), cursor);
    tp.dispose();
  }

  // A strip of washi tape, laid at an angle, with a torn end.
  void _tape(Canvas canvas) {
    final color = Color((ink ?? const Color(0xFFFFC94D)).toARGB32() | 0xFF000000);
    canvas.save();
    canvas.rotate(-math.pi / 7);
    final strip = Path()
      ..moveTo(-11, -4.5)
      ..lineTo(9, -4.5);
    // zig-zag torn right end
    for (var i = 0; i < 4; i++) {
      strip.lineTo(i.isEven ? 11 : 9.5, -4.5 + (i + 1) * 2.25);
    }
    strip
      ..lineTo(-11, 4.5)
      ..close();
    canvas.drawPath(strip, _fill(color));
    canvas.save();
    canvas.clipPath(strip);
    final st = Paint()
      ..color = const Color(0x55FFFFFF)
      ..strokeWidth = 1.6;
    for (double x = -14; x < 12; x += 4.5) {
      canvas.drawLine(Offset(x, 4.5), Offset(x + 6, -4.5), st);
    }
    canvas.restore();
    canvas.drawPath(strip, _outline);
    canvas.restore();
    // an eye peeking: "tap to reveal"
    final eye = Paint()
      ..color = line
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.3;
    canvas.drawPath(
        Path()
          ..moveTo(1, 8.6)
          ..quadraticBezierTo(6, 4.6, 11, 8.6)
          ..quadraticBezierTo(6, 12.6, 1, 8.6),
        eye);
    canvas.drawCircle(const Offset(6, 8.6), 1.5, Paint()..color = line);
  }

  // A presenter's laser pointer with a glowing red dot.
  void _laser(Canvas canvas) {
    canvas.drawCircle(const Offset(-6.5, 6.5), 5.5, Paint()..color = const Color(0x40FF2A40));
    canvas.drawCircle(const Offset(-6.5, 6.5), 2.6, Paint()..color = const Color(0xFFFF2A40));
    canvas.save();
    canvas.rotate(math.pi / 4);
    final body = RRect.fromLTRBR(-2.6, -11.5, 2.6, 3, const Radius.circular(2.6));
    canvas.drawRRect(body, _fill(_body));
    canvas.drawRect(const Rect.fromLTRB(-1.2, -6, 1.2, -3.6), _fill(const Color(0xFFFF2A40)));
    canvas.drawRRect(body, _outline);
    canvas.restore();
    final beam = Paint()
      ..color = const Color(0x99FF2A40)
      ..strokeWidth = 1.4
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(const Offset(-2.2, 2.2), const Offset(-4.6, 4.6), beam);
  }

  @override
  bool shouldRepaint(_GlyphPainter old) => old.kind != kind || old.ink != ink || old.line != line;
}
