import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../canvas/notebook_controller.dart' show NotebookController;
import '../data/local_store.dart';
import '../export/page_renderer.dart';
import '../hand/handwriting.dart';
import '../models/models.dart';
import '../screens/tool_panels.dart' show kAnswerKeyColor;
import '../theme.dart';
import '../widgets/app_icons.dart';
import '../widgets/designs.dart';
import 'desk_layout.dart';

/// How a notebook looks on the desk.
class DeskBook {
  DeskBook(this.meta, {required this.badge});
  final NotebookMeta meta;

  /// "Exam in 3 days", or null.
  final String? badge;

  /// Changes whenever the cover has to be drawn again.
  late final String coverLook = [
    meta.title,
    meta.design.coverColor,
    meta.design.coverPattern,
    meta.design.coverImage,
    meta.favorite,
    meta.locked,
    meta.answerKeys,
    meta.pageCount > 1,
    badge,
  ].join('\u0000');

  /// The same for the first page, which changes as you write.
  late final String pageLook = '$coverLook\u0000${meta.updatedAt.microsecondsSinceEpoch}';
}

/// The part of the desk a notebook's picture covers, from its top left
/// corner: the notebook, its shadow and its title.
final kSpriteRect = Rect.fromLTRB(-16, -12, kBookSize.width + 16, kBookSize.height + kBookLabel);

class _Sprite {
  _Sprite(this.image, this.look, this.born);
  final ui.Image image;
  final String look;
  final Duration born;
  int lastFrame = 0;
  int get bytes => image.width * image.height * 4;
}

/// Pictures of the notebooks in a few sizes, so moving around the desk only
/// ever copies ready-made pictures to the screen, however many there are.
///
/// Painting asks for the size it needs with [paint]. What isn't there yet is
/// made in the background, and until then a smaller one is shown. Up close,
/// the cover gives way to the notebook's first page.
class DeskSprites {
  DeskSprites(this.store, {required this.onReady, required this.isMoving, required this.now}) {
    handwriting.addListener(_fontChanged);
  }

  /// First pages with text in the old handwriting are drawn again.
  void _fontChanged() {
    _clear();
    onReady();
  }

  final LocalStore store;

  /// A new picture is there: paint again.
  final VoidCallback onReady;

  /// Whether the desk is moving under the fingers. The heavier pictures wait
  /// until it stops.
  final bool Function() isMoving;

  /// The clock the fades run on.
  final Duration Function() now;

  /// Widths of a notebook in pixels. Each is at most about twice the one
  /// before, so shrinking them stays crisp.
  static const levels = [96, 192, 384, 800, 1500];

  /// From this size on, the first page is shown instead of the cover.
  static const _pageFrom = 800;
  static bool _isPage(int level) => level >= _pageFrom;
  static const fade = Duration(milliseconds: 180);
  static const _maxBytes = 110 << 20;

  final _sprites = <String, Map<int, _Sprite>>{};
  final _failed = <String>{};
  final _busy = <(String, int)>{};
  List<(DeskBook, int)> _wanted = [];
  List<DeskBook> _all = [];
  int _frame = 0;
  bool _disposed = false;
  bool _pumpPlanned = false;
  late Palette _pal;

  void setPalette(Palette pal) {
    _pal = pal;
    if (_dark != null && _dark != pal.isDark) _clear(); // titles change colour
    _dark = pal.isDark;
  }

  bool? _dark;

  /// Everything on the desk. The smallest pictures are kept for all of them.
  void setBooks(List<DeskBook> all) {
    _all = all;
    final ids = {for (final b in all) b.meta.id};
    _sprites.removeWhere((id, sizes) {
      if (ids.contains(id)) return false;
      for (final s in sizes.values) {
        s.image.dispose();
      }
      return true;
    });
    _planPump();
  }

  void beginFrame() {
    _frame++;
    _wanted = [];
  }

  /// Draws [book] with its top left corner at [at] on the desk, for a screen
  /// with [density] pixels per desk unit. Returns whether it is still fading.
  bool paint(Canvas canvas, DeskBook book, Offset at, double density, {double opacity = 1}) {
    final target = density * kBookSize.width;
    // A little enlarging isn't visible, and saves a lot of memory.
    var level = levels.where((l) => l * 1.25 >= target).firstOrNull ?? levels.last;
    final sizes = _sprites[book.meta.id];
    if (_isPage(level) && _failed.contains(book.pageLook)) level = 384;
    final look = _isPage(level) ? book.pageLook : book.coverLook;
    if (sizes?[level]?.look != look) _wanted.add((book, level));

    _Sprite? best = sizes?[level], under;
    if (sizes != null) {
      // Otherwise the nearest smaller one, or a bigger one.
      for (final l in levels.reversed) {
        final s = sizes[l];
        if (s == null || identical(s, best)) continue;
        if (best == null) {
          if (l < level) best = s;
        } else if (under == null && l < level) {
          under = s;
        }
      }
      best ??= sizes.values.firstOrNull;
    }
    var fading = false;
    if (best == null) {
      _placeholder(canvas, book, at, opacity);
    } else {
      final age = now() - best.born;
      final t = (age.inMicroseconds / fade.inMicroseconds).clamp(0.0, 1.0);
      if (t < 1) {
        fading = true;
        under == null ? _placeholder(canvas, book, at, opacity) : _draw(canvas, under, at, opacity);
      }
      _draw(canvas, best, at, opacity * t);
    }
    return fading;
  }

  void endFrame() => _planPump();

  void _draw(Canvas canvas, _Sprite s, Offset at, double opacity) {
    s.lastFrame = _frame;
    canvas.drawImageRect(
        s.image,
        Rect.fromLTWH(0, 0, s.image.width.toDouble(), s.image.height.toDouble()),
        kSpriteRect.shift(at),
        Paint()
          ..filterQuality = FilterQuality.low
          ..color = Color.fromRGBO(0, 0, 0, opacity));
  }

  static final _corners = RRect.fromRectAndCorners(Offset.zero & kBookSize,
      topLeft: const Radius.circular(4),
      bottomLeft: const Radius.circular(4),
      topRight: const Radius.circular(9),
      bottomRight: const Radius.circular(9));

  void _placeholder(Canvas canvas, DeskBook book, Offset at, double opacity) {
    final d = book.meta.design;
    final color = d.coverPattern == 'image' ? Colors.white : Color(d.coverColor);
    canvas.drawRRect(_corners.shift(at), Paint()..color = color.withValues(alpha: opacity));
  }

  // ---- making pictures ---------------------------------------------------------

  void _planPump() {
    if (_pumpPlanned || _disposed) return;
    _pumpPlanned = true;
    // Outside of painting, so it never makes a frame late.
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _pumpPlanned = false;
      _pump();
    });
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  /// Starts on what is needed most. Called again when the desk stops moving.
  void _pump() {
    if (_disposed) return;
    final moving = isMoving();
    final most = moving ? 1 : 3;
    // On screen first, small ones first; then the smallest of all others.
    final queue = [..._wanted]..sort((a, b) => a.$2.compareTo(b.$2));
    for (final (book, level) in queue) {
      if (_busy.length >= most) return;
      if (_isPage(level) && (moving || _busy.any((b) => _isPage(b.$2)))) continue;
      _make(book, level);
    }
    if (moving) return;
    for (final b in _all) {
      if (_busy.length >= most) return;
      if (_sprites[b.meta.id]?[levels.first]?.look != b.coverLook) _make(b, levels.first);
    }
  }

  void settled() => _planPump();

  Future<void> _make(DeskBook book, int level) async {
    final key = (book.meta.id, level);
    final look = _isPage(level) ? book.pageLook : book.coverLook;
    if (_failed.contains(look) || !_busy.add(key)) return;
    ui.Image? content, image;
    final dark = _dark;
    try {
      if (_isPage(level) && !book.meta.locked) {
        content = await _firstPage(book.meta.id, level);
      } else if (book.meta.design.coverPattern == 'image' && book.meta.design.coverImage != null) {
        content = await _coverImage(book.meta, level);
      }
      if (_disposed) return;
      image = await _render(book, level, content, isPage: _isPage(level) && !book.meta.locked);
      if (_disposed || dark != _dark || !_all.any((b) => b.meta.id == book.meta.id)) return;
      final sizes = _sprites[book.meta.id] ??= {};
      final old = sizes[level];
      // A changed cover replaces the old one at once; only new detail fades in.
      sizes[level] = _Sprite(image, look, old == null ? now() : now() - fade)..lastFrame = _frame;
      old?.image.dispose();
      image = null;
      _trim();
      onReady();
    } catch (_) {
      _failed.add(look);
    } finally {
      content?.dispose();
      image?.dispose();
      _busy.remove(key);
      _planPump();
    }
  }

  Future<ui.Image?> _coverImage(NotebookMeta m, int width) async {
    try {
      final buffer = await ui.ImmutableBuffer.fromFilePath(store.assetFile(m.id, m.design.coverImage!).path);
      final codec = await ui.instantiateImageCodecWithSize(buffer,
          getTargetSize: (w, h) => ui.TargetImageSize(width: math.min(w, width)));
      final img = (await codec.getNextFrame()).image;
      codec.dispose();
      return img;
    } catch (_) {
      return null; // a plain cover instead
    }
  }

  Future<ui.Image?> _firstPage(String id, int width) async {
    final nb = NotebookController.live[id]?.notebook ?? await store.loadNotebook(id);
    if (nb == null || nb.pages.isEmpty || _disposed) return null;
    final page = nb.pages.first;
    final renderer = PageRenderer(store.assetsDir(id).path);
    try {
      return await renderer.render(page, scale: width / page.width, withTapes: true);
    } finally {
      renderer.dispose();
    }
  }

  Future<ui.Image> _render(DeskBook book, int level, ui.Image? content, {required bool isPage}) async {
    final scale = level / kBookSize.width;
    final rec = ui.PictureRecorder();
    final canvas = Canvas(rec)
      ..scale(scale)
      ..translate(-kSpriteRect.left, -kSpriteRect.top);
    paintBook(canvas, book, _pal, content: content, isPage: isPage && content != null);
    final pic = rec.endRecording();
    try {
      return await pic.toImage((kSpriteRect.width * scale).round(), (kSpriteRect.height * scale).round());
    } finally {
      pic.dispose();
    }
  }

  /// Draws a notebook: [content] is its cover picture or, up close, its page.
  static void paintBook(Canvas canvas, DeskBook book, Palette pal, {ui.Image? content, bool isPage = false}) {
    final m = book.meta;
    final area = Offset.zero & kBookSize;
    canvas.drawRRect(
        _corners.shift(const Offset(0, 5)),
        Paint()
          ..color = Colors.black.withValues(alpha: pal.isDark ? 0.5 : 0.2)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5));
    if (m.pageCount > 1) {
      // The pages under the cover, sticking out a little.
      for (final (o, c) in const [(5.0, Color(0xFFDEDBD4)), (2.5, Color(0xFFF4F2EE))]) {
        canvas.drawRRect(
            RRect.fromRectAndRadius(
                Rect.fromLTRB(4, o, kBookSize.width + o, kBookSize.height - o + 2.5), const Radius.circular(8)),
            Paint()..color = c);
      }
    }
    canvas
      ..save()
      ..clipRRect(_corners);
    if (content != null) {
      canvas.drawRect(area, Paint()..color = Colors.white);
      final h = content.height * area.width / content.width;
      canvas.drawImageRect(content, Rect.fromLTWH(0, 0, content.width.toDouble(), content.height.toDouble()),
          Rect.fromLTWH(0, 0, area.width, h), Paint()..filterQuality = FilterQuality.medium);
    } else {
      CoverPainter(Color(m.design.coverColor), m.design.coverPattern).paint(canvas, kBookSize);
    }
    if (!isPage) {
      const spine = Rect.fromLTWH(0, 0, 11, 212);
      canvas.drawRect(
          spine,
          Paint()
            ..shader =
                LinearGradient(colors: [Colors.black.withValues(alpha: 0.28), Colors.black.withValues(alpha: 0.04)])
                    .createShader(spine));
    }
    if (content == null) {
      canvas.drawRect(Rect.fromLTWH(area.width - 20, 0, 6, area.height),
          Paint()..color = Color.lerp(Color(m.design.coverColor), Colors.black, 0.45)!.withValues(alpha: 0.75));
      final title = _text(m.title, 12.5, const Color(0xFF263238), FontWeight.w700, width: 92, lines: 2);
      final label = Rect.fromCenter(center: const Offset(72, 72), width: 112, height: title.height + 16);
      canvas
        ..save()
        ..clipRRect(RRect.fromRectAndRadius(label, const Radius.circular(5)))
        ..drawRect(label, Paint()..color = const Color(0xFFFFFDF7))
        ..drawRect(Rect.fromLTRB(label.left, label.bottom - 3, label.right, label.bottom),
            Paint()..color = Color.lerp(Color(m.design.coverColor), Colors.black, 0.3)!)
        ..restore();
      title
        ..paint(canvas, Offset(label.center.dx - title.width / 2, label.top + 7))
        ..dispose();
    }
    if (m.locked) {
      canvas.drawRect(area, Paint()..color = Colors.black.withValues(alpha: 0.45));
      _icon(canvas, AppIcons.lock, area.center, 34, Colors.white);
    }
    canvas.restore();
    if (content != null) {
      canvas.drawRRect(
          _corners,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 0.6
            ..color = Colors.black.withValues(alpha: 0.18));
    }
    if (m.favorite) {
      final path = Path()
        ..moveTo(116, -2)
        ..lineTo(130, -2)
        ..lineTo(130, 24)
        ..lineTo(123, 18)
        ..lineTo(116, 24)
        ..close();
      canvas.drawPath(path, Paint()..color = const Color(0xFFE5484D));
    }
    var chipTop = area.bottom - 28;
    if (book.badge case final exam?) {
      _chip(canvas, AppIcons.calendar, exam, Offset(8, chipTop), Colors.white, const Color(0xFF22262F),
          const Color(0xFFD93A3A));
      chipTop -= 24;
    }
    if (m.answerKeys > 0 && !m.locked) {
      _chip(canvas, AppIcons.answerKey, m.answerKeys == 1 ? 'Key' : '${m.answerKeys} keys', Offset(8, chipTop),
          kAnswerKeyColor, Colors.white, Colors.white);
    }
    final name = _text(m.title, 13, pal.text, FontWeight.w600, width: kBookSize.width + 14, lines: 2);
    name
      ..paint(canvas, Offset(area.center.dx - name.width / 2, area.bottom + 9))
      ..dispose();
  }

  static TextPainter _text(String s, double size, Color color, FontWeight weight,
          {required double width, int lines = 1}) =>
      TextPainter(
        text: TextSpan(
            text: s,
            style: TextStyle(fontFamily: 'Jakarta', fontSize: size, height: 1.2, color: color, fontWeight: weight)),
        textAlign: TextAlign.center,
        textDirection: TextDirection.ltr,
        maxLines: lines,
        ellipsis: '…',
      )..layout(maxWidth: width);

  static void _icon(Canvas canvas, IconData icon, Offset centre, double size, Color color) {
    final p = TextPainter(
      text: TextSpan(
          text: String.fromCharCode(icon.codePoint),
          style: TextStyle(fontFamily: icon.fontFamily, fontSize: size, height: 1, color: color)),
      textDirection: TextDirection.ltr,
    )..layout();
    p
      ..paint(canvas, centre - Offset(p.width / 2, p.height / 2))
      ..dispose();
  }

  static void _chip(Canvas canvas, IconData icon, String label, Offset at, Color back, Color text, Color iconColor) {
    final p = _text(label, 10, text, FontWeight.w800, width: 100);
    final r = at & Size(p.width + 27, 19);
    canvas.drawRRect(RRect.fromRectAndRadius(r, const Radius.circular(6)), Paint()..color = back);
    _icon(canvas, icon, Offset(r.left + 12, r.center.dy), 11, iconColor);
    p
      ..paint(canvas, Offset(r.left + 20, r.center.dy - p.height / 2))
      ..dispose();
  }

  // ---- memory --------------------------------------------------------------------

  /// Lets go of the bigger pictures that haven't been on screen for longest.
  void _trim() {
    var total = 0;
    final old = <(String, int, _Sprite)>[];
    _sprites.forEach((id, sizes) => sizes.forEach((level, s) {
          if (level == levels.first) return;
          total += s.bytes;
          if (s.lastFrame < _frame - 1) old.add((id, level, s));
        }));
    if (total <= _maxBytes) return;
    old.sort((a, b) => a.$3.lastFrame.compareTo(b.$3.lastFrame));
    for (final (id, level, s) in old) {
      if (total <= _maxBytes) return;
      total -= s.bytes;
      s.image.dispose();
      _sprites[id]!.remove(level);
    }
  }

  /// For tests: which sizes of a notebook are ready.
  Iterable<int> ready(String id) => _sprites[id]?.keys ?? const [];

  void _clear() {
    for (final sizes in _sprites.values) {
      for (final s in sizes.values) {
        s.image.dispose();
      }
    }
    _sprites.clear();
  }

  void dispose() {
    handwriting.removeListener(_fontChanged);
    _disposed = true;
    _clear();
  }
}
