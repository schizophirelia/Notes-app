import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:material_ui/material_ui.dart' show Colors;

import '../models/models.dart' show StrokeTool;

/// Which drawing tool a [ToolGlyph] shows.
enum GlyphKind { pen, fountain, pencil, highlighter, eraser, lasso, text, tape, laser }

/// The glyph for a pen style.
GlyphKind glyphForPen(StrokeTool style) => switch (style) {
      StrokeTool.fountain => GlyphKind.fountain,
      StrokeTool.pencil => GlyphKind.pencil,
      StrokeTool.highlighter => GlyphKind.highlighter,
      _ => GlyphKind.pen,
    };

/// Small illustrated tool icons for the pen toolbar, drawn upright like
/// pens standing in a tray. Unlike a font icon, the tip (and the body of
/// coloured tools) is drawn in the current ink colour, so the toolbar shows
/// at a glance what you will write with.
class ToolGlyph extends StatelessWidget {
  const ToolGlyph(this.kind, {super.key, this.ink, this.line = const Color(0xFF3A4152), this.size = 26});

  final GlyphKind kind;

  /// Ink colour for the pen tip, highlighter or tape.
  final Color? ink;

  /// Colour for the line-drawn glyphs (lasso, text).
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

  static const _shell = Color(0xFFF4F6FA);
  static const _dark = Color(0xFF2B3140);
  static const _gold = Color(0xFFE2B95A);

  @override
  void paint(Canvas canvas, Size size) {
    final u = size.width / 24; // design on a 24-unit grid
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.scale(u);
    // Upright tools are drawn a little wider than their 24-unit sketch so
    // they read well at toolbar size.
    final widen = switch (kind) {
      GlyphKind.pen || GlyphKind.fountain || GlyphKind.pencil || GlyphKind.laser => 1.4,
      GlyphKind.highlighter || GlyphKind.eraser => 1.2,
      _ => 1.0,
    };
    canvas.scale(widen, 1);
    switch (kind) {
      case GlyphKind.pen:
        _ballpoint(canvas);
      case GlyphKind.fountain:
        _fountain(canvas);
      case GlyphKind.pencil:
        _pencil(canvas);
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

  /// A rounded, lit-from-the-left body: lighter edge, base, shaded edge.
  Paint _cyl(Color c, double left, double right) => Paint()
    ..shader = LinearGradient(colors: [
      Color.lerp(c, Colors.white, 0.38)!,
      c,
      c,
      Color.lerp(c, Colors.black, 0.24)!,
    ], stops: const [
      0,
      0.38,
      0.62,
      1
    ]).createShader(Rect.fromLTRB(left, -12, right, 12));

  /// A soft edge so light parts still read on a light toolbar.
  Paint get _edge => Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 0.55
    ..strokeJoin = StrokeJoin.round
    ..color = const Color(0x2E10131A);

  Color get _ink => ink ?? const Color(0xFF1B1F2A);

  Path _cone(double halfBase, double baseY, double halfTop, double topY) => Path()
    ..moveTo(-halfBase, baseY)
    ..lineTo(-halfTop, topY)
    ..lineTo(halfTop, topY)
    ..lineTo(halfBase, baseY)
    ..close();

  // Ballpoint: white barrel, ink-coloured grip, tapered cone and tip.
  void _ballpoint(Canvas canvas) {
    final body = RRect.fromLTRBAndCorners(-3.1, -2.4, 3.1, 12.5,
        bottomLeft: const Radius.circular(1.4), bottomRight: const Radius.circular(1.4));
    final cone = _cone(3.1, -2.4, 0.85, -9.4);
    final tip = Path()
      ..moveTo(-0.85, -9.4)
      ..lineTo(0, -11.8)
      ..lineTo(0.85, -9.4)
      ..close();
    canvas.drawRRect(body, _cyl(_shell, -3.1, 3.1));
    canvas.drawPath(cone, _cyl(_shell, -3.1, 3.1));
    canvas.drawRect(const Rect.fromLTRB(-3.1, -2.4, 3.1, 1.6), _cyl(_ink, -3.1, 3.1)); // grip
    canvas.drawPath(tip, _fill(_ink));
    canvas.drawRRect(RRect.fromLTRBR(1.1, 3.4, 2.0, 11.2, const Radius.circular(0.45)), _fill(const Color(0xFFC3C9D6)));
    canvas.drawRect(const Rect.fromLTRB(-2.2, 2.6, -1.5, 12), _fill(const Color(0x99FFFFFF)));
    canvas.drawPath(
        Path()
          ..addRRect(body)
          ..addPath(cone, Offset.zero),
        _edge);
  }

  // Fountain pen: body in the ink colour, dark section and a gold nib.
  void _fountain(Canvas canvas) {
    final body = RRect.fromLTRBAndCorners(-3.3, 0.4, 3.3, 12.5,
        bottomLeft: const Radius.circular(1.6), bottomRight: const Radius.circular(1.6));
    canvas.drawRRect(body, _cyl(_ink, -3.3, 3.3));
    canvas.drawRect(const Rect.fromLTRB(-3.3, 0.4, 3.3, 1.5), _cyl(_gold, -3.3, 3.3)); // ring
    canvas.drawPath(_cone(2.9, 0.4, 2.4, -3.2), _cyl(_dark, -2.9, 2.9)); // section
    final nib = Path()
      ..moveTo(-2.4, -3.2)
      ..cubicTo(-2.4, -6.2, -0.9, -8.6, 0, -11.8)
      ..cubicTo(0.9, -8.6, 2.4, -6.2, 2.4, -3.2)
      ..close();
    canvas.drawPath(nib, _cyl(_gold, -2.4, 2.4));
    final slit = Paint()
      ..color = const Color(0xFF6B4E14)
      ..strokeWidth = 0.45
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(const Offset(0, -11), const Offset(0, -6.6), slit);
    canvas.drawCircle(const Offset(0, -6.1), 0.6, _fill(const Color(0xFF6B4E14)));
    canvas.drawRect(const Rect.fromLTRB(-2.3, 3, -1.6, 12), _fill(const Color(0x40FFFFFF)));
    canvas.drawPath(
        Path()
          ..addRRect(body)
          ..addPath(nib, Offset.zero),
        _edge);
  }

  // Pencil: hexagonal body in the ink colour, sharpened wood and lead.
  void _pencil(Canvas canvas) {
    final c = _ink;
    final body = Rect.fromLTRB(-3.1, -2.2, 3.1, 12.5);
    canvas.drawRect(
        body,
        Paint()
          ..shader = LinearGradient(colors: [
            Color.lerp(c, Colors.white, 0.35)!,
            Color.lerp(c, Colors.white, 0.35)!,
            c,
            c,
            Color.lerp(c, Colors.black, 0.25)!,
            Color.lerp(c, Colors.black, 0.25)!,
          ], stops: const [
            0,
            0.33,
            0.33,
            0.67,
            0.67,
            1
          ]).createShader(body));
    final wood = Path()
      ..moveTo(-3.1, -2.2)
      ..lineTo(-1.05, -8.6)
      ..lineTo(1.05, -8.6)
      ..lineTo(3.1, -2.2)
      ..quadraticBezierTo(2.1, -3.2, 1.05, -2.2)
      ..quadraticBezierTo(0, -3.2, -1.05, -2.2)
      ..quadraticBezierTo(-2.1, -3.2, -3.1, -2.2)
      ..close();
    canvas.drawPath(wood, _cyl(const Color(0xFFF0CF98), -3.1, 3.1));
    final lead = Path()
      ..moveTo(-1.05, -8.6)
      ..lineTo(0, -11.8)
      ..lineTo(1.05, -8.6)
      ..close();
    canvas.drawPath(lead, _fill(Color.lerp(c, const Color(0xFF2B2B2B), 0.35)!));
    canvas.drawPath(
        Path()
          ..addRect(body)
          ..addPath(wood, Offset.zero),
        _edge);
  }

  // Highlighter: wide body in the highlight colour, dark collar, chisel tip.
  void _highlighter(Canvas canvas) {
    final color = Color(_hl.toARGB32() | 0xFF000000);
    final body = RRect.fromLTRBAndCorners(-4.5, -0.8, 4.5, 12.5,
        topLeft: const Radius.circular(1.2), topRight: const Radius.circular(1.2));
    canvas.drawRRect(body, _cyl(color, -4.5, 4.5));
    canvas.drawPath(_cone(4.0, -0.8, 2.9, -4.6), _cyl(_dark, -4, 4));
    final chisel = Path()
      ..moveTo(-2.9, -4.6)
      ..lineTo(-2.9, -8.2)
      ..lineTo(2.9, -11.6)
      ..lineTo(2.9, -4.6)
      ..close();
    canvas.drawPath(chisel, _cyl(Color.lerp(color, Colors.white, 0.15)!, -2.9, 2.9));
    canvas.drawRRect(
        RRect.fromLTRBR(-3.0, 2.6, -1.7, 10.8, const Radius.circular(0.6)), _fill(const Color(0x59FFFFFF)));
    canvas.drawPath(
        Path()
          ..addRRect(body)
          ..addPath(chisel, Offset.zero),
        _edge);
  }

  Color get _hl => ink ?? const Color(0xFFFFE34D);

  // Eraser: soft pink rubber with a blue sleeve.
  void _eraser(Canvas canvas) {
    final block = RRect.fromLTRBAndCorners(-4.6, -11, 4.6, 12.5,
        topLeft: const Radius.circular(2.6), topRight: const Radius.circular(2.6));
    canvas.save();
    canvas.clipRRect(block);
    canvas.drawRect(const Rect.fromLTRB(-4.6, -11, 4.6, -2), _cyl(const Color(0xFFFF9DB2), -4.6, 4.6));
    canvas.drawRect(const Rect.fromLTRB(-4.6, -2, 4.6, 12.5), _cyl(const Color(0xFF5E6EEB), -4.6, 4.6));
    canvas.drawRect(const Rect.fromLTRB(-4.6, 3.2, 4.6, 4.4), _fill(const Color(0xCCFFFFFF)));
    canvas.drawRect(const Rect.fromLTRB(-3.2, -9, -2.3, -3.4), _fill(const Color(0x66FFFFFF)));
    canvas.restore();
    canvas.drawRRect(block, _edge);
  }

  // Laser pointer: slim dark body, glowing red dot above the tip.
  void _laser(Canvas canvas) {
    canvas.drawCircle(const Offset(0, -9), 3.4, _fill(const Color(0x33FF2A40)));
    canvas.drawCircle(const Offset(0, -9), 1.6, _fill(const Color(0xFFFF2A40)));
    final body = RRect.fromLTRBAndCorners(-2.8, -4.8, 2.8, 12.5,
        topLeft: const Radius.circular(2.8), topRight: const Radius.circular(2.8));
    canvas.drawRRect(body, _cyl(_dark, -2.8, 2.8));
    canvas.drawRRect(RRect.fromLTRBR(-1.1, 0.4, 1.1, 3.2, const Radius.circular(1.1)), _fill(const Color(0xFFFF2A40)));
    canvas.drawRRect(body, _edge);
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
    canvas.drawPath(strip, _edge);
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

  @override
  bool shouldRepaint(_GlyphPainter old) => old.kind != kind || old.ink != ink || old.line != line;
}
