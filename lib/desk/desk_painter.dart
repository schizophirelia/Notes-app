import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../theme.dart';
import 'desk_controller.dart';
import 'desk_layout.dart';

/// Draws the desk: its dots, the folder mats, and the notebooks from their
/// ready-made pictures.
class DeskPainter extends CustomPainter {
  DeskPainter(this.c, {required this.pal, required this.pixelRatio}) : super(repaint: c);
  final DeskController c;
  final Palette pal;
  final double pixelRatio;
  final _labels = <String, _Label>{};

  @override
  void paint(Canvas canvas, Size size) {
    c.setView(size);
    canvas
      ..save()
      ..clipRect(Offset.zero & size);
    _dots(canvas, size);

    final seen = c.visible;
    final held = c.grabbed;
    canvas
      ..save()
      ..translate(size.width / 2, size.height / 2)
      ..scale(c.scale)
      ..translate(-c.centre.dx, -c.centre.dy);
    for (final m in c.layout.mats) {
      final r = c.rectOf(m);
      if (r.overlaps(seen)) _mat(canvas, m, r, held: held is GrabbedMat && held.mat == m);
    }
    c.sprites.beginFrame();
    var fading = false;
    final density = c.scale * pixelRatio;
    for (final i in c.layout.items) {
      final book = c.books[i.id];
      if (book == null) continue;
      final at = c.posOf(i);
      if (!kSpriteBounds.shift(at).overlaps(seen)) continue;
      final dim = c.matches != null && !c.matches!.contains(i.id);
      if (held is GrabbedItem && held.item == i) {
        // Lifted off the desk: a little bigger, with a deeper shadow.
        final mid = at + kBookSize.center(Offset.zero);
        canvas
          ..save()
          ..translate(mid.dx, mid.dy)
          ..scale(1.05)
          ..translate(-mid.dx, -mid.dy)
          ..drawRRect(
              RRect.fromRectAndRadius((at + const Offset(2, 12)) & kBookSize, const Radius.circular(8)),
              Paint()
                ..color = Colors.black.withValues(alpha: pal.isDark ? 0.55 : 0.28)
                ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 14));
        fading |= c.sprites.paint(canvas, book, at, density);
        canvas.restore();
      } else {
        fading |= c.sprites.paint(canvas, book, at, density, opacity: dim ? 0.16 : 1);
      }
    }
    c.sprites.endFrame();
    canvas.restore();

    for (final m in c.layout.mats) {
      final r = c.rectOf(m);
      if (r.overlaps(seen)) _name(canvas, m, Rect.fromPoints(c.toScreen(r.topLeft), c.toScreen(r.bottomRight)));
    }
    canvas.restore();
    c.keepFading(fading);
  }

  /// A dot grid that moves with the desk, so it feels like a surface. Its
  /// spacing doubles as you zoom out; the dots in between fade away.
  void _dots(Canvas canvas, Size size) {
    var step = 40.0 * c.scale;
    while (step < 26) {
      step *= 2;
    }
    while (step >= 52) {
      step /= 2;
    }
    final origin = c.toScreen(Offset.zero);
    void grid(double step, double alpha) {
      final x0 = origin.dx % step, y0 = origin.dy % step;
      final nx = ((size.width - x0) / step).floor() + 1, ny = ((size.height - y0) / step).floor() + 1;
      if (nx <= 0 || ny <= 0) return;
      final points = Float32List(nx * ny * 2);
      var k = 0;
      for (var j = 0; j < ny; j++) {
        for (var i = 0; i < nx; i++) {
          points[k++] = x0 + i * step;
          points[k++] = y0 + j * step;
        }
      }
      canvas.drawRawPoints(
          ui.PointMode.points,
          points,
          Paint()
            ..strokeWidth = 2.2
            ..strokeCap = StrokeCap.round
            ..color = pal.strongBorder.withValues(alpha: alpha));
    }

    const strength = 0.75;
    grid(step * 2, strength);
    final fine = ((step - 26) / 26).clamp(0.0, 1.0);
    if (fine > 0.05) grid(step, strength * fine);
  }

  Color _folderColor(DeskMat m) => Color(c.folders[m.folderId]?.color ?? 0xFF90A4AE);

  void _mat(Canvas canvas, DeskMat m, Rect r, {required bool held}) {
    final color = _folderColor(m);
    final rr = RRect.fromRectAndRadius(r, const Radius.circular(24));
    canvas
      ..drawRRect(
          rr,
          Paint()
            ..color = Color.alphaBlend(color.withValues(alpha: pal.isDark ? 0.2 : 0.26), pal.desk)
                .withValues(alpha: held ? 0.8 : 1))
      ..drawRRect(
          rr.deflate(1),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = held ? 5 : 2
            ..color = color.withValues(alpha: held ? 0.9 : 0.45));
  }

  /// Folder names keep their size on screen, like names on a map, so they
  /// can be read however far out you are.
  void _name(Canvas canvas, DeskMat m, Rect r) {
    final folder = c.folders[m.folderId];
    if (folder == null) return;
    final header = kMatHeader * c.scale;
    final inHeader = header >= 30;
    final room = math.max(40.0, inHeader ? r.width - 40 : r.width - 24);
    final parent = c.folders[folder.parentId]?.name;
    final label = (_labels[m.folderId] ??= _Label())
        .laidOut(inHeader && parent != null ? '$parent  ›  ${folder.name}' : folder.name, room, pal, onChip: !inHeader);
    if (inHeader) {
      label.paint(canvas, Offset(r.left + 26 * math.min(c.scale, 1.4), r.top + (header - label.height) / 2 + 2));
      return;
    }
    final chip = Rect.fromCenter(center: r.center, width: label.width + 20, height: label.height + 10);
    canvas.drawRRect(RRect.fromRectAndRadius(chip, Radius.circular(chip.height / 2)),
        Paint()..color = Color.alphaBlend(_folderColor(m).withValues(alpha: 0.28), pal.panel).withValues(alpha: 0.94));
    label.paint(canvas, chip.topLeft + const Offset(10, 5));
  }

  @override
  bool shouldRepaint(DeskPainter old) => old.c != c || old.pal != pal || old.pixelRatio != pixelRatio;
}

/// Where a notebook's picture lands, a little wider for one that is lifted.
final kSpriteBounds = Offset.zero & Size(kBookSize.width, kBookSize.height + kBookLabel);

/// A folder name, laid out again only when its room really changes.
class _Label {
  TextPainter? _painter;
  (String, int, bool)? _for;

  TextPainter laidOut(String text, double room, Palette pal, {required bool onChip}) {
    final fits = (text, (room / 16).floor(), onChip);
    if (_painter case final p? when _for == fits) return p;
    final before = _for;
    if (_painter case final p? when before != null && before.$1 == text && before.$3 == onChip) {
      // Still not cut short in the new room: keep it.
      if (!p.didExceedMaxLines && p.width <= fits.$2 * 16) return p;
    }
    _for = fits;
    _painter?.dispose();
    return _painter = TextPainter(
      text: TextSpan(
          text: text,
          style: TextStyle(
              fontFamily: AppTheme.font, fontSize: onChip ? 13 : 16, fontWeight: FontWeight.w800, color: pal.text)),
      maxLines: 1,
      ellipsis: '…',
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: math.max(32, fits.$2 * 16));
  }
}
