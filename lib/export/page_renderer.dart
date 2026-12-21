import 'dart:math' as math;
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../canvas/painters.dart';
import '../models/models.dart';

/// Draws a page to an image without putting it on screen (for PDF export).
class PageRenderer {
  PageRenderer(this.assetsDir) : loader = null;

  /// Renders with images fetched by [loader] (the website reads them from Drive).
  PageRenderer.withLoader(Future<Uint8List?> Function(String file) this.loader) : assetsDir = '';
  final String assetsDir;
  final Future<Uint8List?> Function(String file)? loader;
  final Map<String, ui.Image> _images = {};

  Future<ui.Image?> _image(String file) async {
    if (_images.containsKey(file)) return _images[file];
    final Uint8List? bytes;
    if (loader != null) {
      bytes = await loader!(file);
    } else {
      final f = File('$assetsDir/$file');
      bytes = await f.exists() ? await f.readAsBytes() : null;
    }
    if (bytes == null) return null;
    final codec = await ui.instantiateImageCodec(bytes);
    final img = (await codec.getNextFrame()).image;
    codec.dispose();
    _images[file] = img;
    return img;
  }

  /// The longest side of a picture, in pixels. A whiteboard that has grown
  /// would otherwise need more memory than the tablet has.
  static const _maxSide = 6000.0;

  /// Renders [page], or just [area] of it, at [scale] pixels per page point
  /// (less when that would be huge). With [withTapes] the revision tapes are
  /// drawn (covered); otherwise the answers show.
  Future<ui.Image> render(NotePage page, {double scale = 1.6, bool withTapes = false, Rect? area}) async {
    final w = page.width, h = page.height;
    final part = area ?? Offset.zero & Size(w, h);
    scale = math.min(scale, _maxSide / math.max(part.width, part.height));
    final rec = ui.PictureRecorder();
    final canvas = Canvas(rec);
    canvas
      ..scale(scale)
      ..translate(-part.left, -part.top);
    final size = Size(w, h);
    canvas.drawRect(Offset.zero & size, Paint()..color = Color(page.paperColor));
    PaperPainter(page.paper, color: page.paperColor, background: page.images.isEmpty).paint(canvas, size);
    for (final item in page.images) {
      final img = await _image(item.file);
      if (img == null) continue;
      final src = Rect.fromLTRB(0, img.height * item.cropTop, img.width.toDouble(), img.height * item.cropBottom);
      canvas.drawImageRect(img, src, item.bounds, Paint()..filterQuality = FilterQuality.high);
    }
    for (final s in page.stickers) {
      _paintSticker(canvas, s);
    }
    for (final t in page.texts) {
      final tp = TextPainter(
        text: TextSpan(
            text: t.text,
            style: TextStyle(
                fontSize: t.fontSize,
                color: Color(inkOn(page.paperColor, t.color)),
                height: 1.35,
                fontFamily: 'Roboto',
                fontWeight: t.bold ? FontWeight.w700 : FontWeight.w400)),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: t.width - 8);
      canvas.save();
      if (t.rotation != 0) {
        final c = Offset(t.x + t.width / 2, t.y + tp.height / 2 + 4);
        canvas
          ..translate(c.dx, c.dy)
          ..rotate(t.rotation * math.pi / 180)
          ..translate(-c.dx, -c.dy);
      }
      tp.paint(canvas, Offset(t.x + 4, t.y + 4));
      canvas.restore();
      tp.dispose();
    }
    (InkPainter(strokes: page.strokes, selection: const {}, version: 0)..paper = page.paperColor).paint(canvas, size);
    if (page.checked.isNotEmpty) CheckPainter(page).paint(canvas, size);
    if (withTapes) TapePainter(page.tapes, const {}).paint(canvas, size);
    final pic = rec.endRecording();
    final img =
        await pic.toImage(math.max(1, (part.width * scale).round()), math.max(1, (part.height * scale).round()));
    pic.dispose();
    return img;
  }

  void _paintSticker(Canvas canvas, Sticker s) {
    final b = s.bounds;
    if (s.kind == 'label') {
      final rr = RRect.fromRectAndRadius(b, Radius.circular(b.height / 2));
      canvas.drawRRect(rr, Paint()..color = Color(s.color));
      final tp = TextPainter(
        text: TextSpan(
            text: s.value,
            style: TextStyle(
                fontSize: s.size * 0.62,
                fontWeight: FontWeight.w800,
                color: Colors.white,
                height: 1,
                fontFamily: 'Roboto')),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, b.center - Offset(tp.width / 2, tp.height / 2));
      tp.dispose();
      return;
    }
    final tp = TextPainter(
      text: TextSpan(text: s.value, style: TextStyle(fontSize: s.size * 0.86, height: 1.1)),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, b.center - Offset(tp.width / 2, tp.height / 2));
    tp.dispose();
  }

  /// RGBA bytes of [img].
  static Future<Uint8List> rgba(ui.Image img) async =>
      (await img.toByteData(format: ui.ImageByteFormat.rawRgba))!.buffer.asUint8List();

  /// Lets go of the pictures loaded so far.
  void clear() {
    for (final i in _images.values) {
      i.dispose();
    }
    _images.clear();
  }

  void dispose() => clear();

  /// PNG of one area of a page, for snipping.
  Future<Uint8List?> renderArea(NotePage page, Rect area, {double scale = 2.5}) async {
    final img = await render(page, scale: scale, withTapes: true, area: area);
    final data = await img.toByteData(format: ui.ImageByteFormat.png);
    img.dispose();
    return data?.buffer.asUint8List();
  }
}
