import 'dart:math' as math;
import 'dart:ui';

import '../models/models.dart';

/// Reads handwritten maths from the pen strokes themselves, the way they
/// were written, instead of from a picture of them.
///
/// The symbols are read by a handwriting recognizer that sees each stroke's
/// path and order (Google's ML Kit on the tablet), which is far more reliable
/// for digits and signs than reading a picture. This class adds the part a
/// text recognizer can't do: the layout. It finds fraction bars, square
/// roots and raised powers, reads each piece on its own, and puts the LaTeX
/// together, e.g. "\frac{3}{4} + 2^{5}".
class InkLayoutReader {
  InkLayoutReader(this.recognize);

  /// The recognizer's guesses for one line of strokes, best first.
  final Future<List<String>> Function(List<Stroke> line) recognize;

  Future<String> read(List<Stroke> ink) async {
    final strokes = [for (final (i, s) in ink.where((s) => s.points.isNotEmpty).indexed) _S(s, i)];
    if (strokes.isEmpty) return '';
    final charH = _charHeight(strokes);
    return (await _expr(strokes, charH)).trim();
  }

  // ---- layout -----------------------------------------------------------

  /// The usual height of a symbol: the median height of strokes that are
  /// neither dots nor flat lines.
  static double _charHeight(List<_S> ss) {
    final maxH = ss.map((s) => s.r.height).reduce(math.max);
    final hs = [
      for (final s in ss)
        if (s.r.height > 0.15 * maxH && !s.flat) s.r.height
    ]..sort();
    if (hs.isEmpty) return math.max(maxH, 1);
    return math.max(hs[hs.length ~/ 2], 1);
  }

  Future<String> _expr(List<_S> ss, double charH) async {
    if (ss.isEmpty) return '';
    final items = <_Item>[];
    final left = [...ss];

    // Fraction bars, widest first, so a fraction inside a fraction is found
    // when its outer one is read.
    final bars = left.where((s) => s.flat && s.r.width >= 0.45 * charH).toList()
      ..sort((a, b) => b.r.width.compareTo(a.r.width));
    for (final bar in bars) {
      if (!left.contains(bar)) continue;
      final y = bar.r.center.dy;
      final slack = 0.15 * bar.r.width;
      bool over(_S s) => s.r.center.dx >= bar.r.left - slack && s.r.center.dx <= bar.r.right + slack;
      final above = [
        for (final s in left)
          if (s != bar && over(s) && s.r.center.dy < y && y - s.r.bottom < 1.6 * charH && s.r.bottom < y + 0.2 * charH)
            s
      ];
      final below = [
        for (final s in left)
          if (s != bar && over(s) && s.r.center.dy > y && s.r.top - y < 1.6 * charH && s.r.top > y - 0.2 * charH) s
      ];
      // ÷ is a short bar with a dot above and below.
      bool dot(_S s) => math.max(s.r.width, s.r.height) < 0.35 * charH;
      if (above.isNotEmpty && below.isNotEmpty && above.every(dot) && below.every(dot)) {
        left
          ..remove(bar)
          ..removeWhere(above.contains)
          ..removeWhere(below.contains);
        items.add(_Item.sym(r'\div', [bar, ...above, ...below]));
        continue;
      }
      // "=" is two flat lines: a real fraction has some writing on each side.
      if (!above.any((s) => !s.flat && !dot(s)) || !below.any((s) => !s.flat && !dot(s))) continue;
      // The bar must be about as wide as what it divides.
      final num = _bounds(above), den = _bounds(below);
      if (bar.r.width < 0.5 * math.min(num.width, den.width)) continue;
      left
        ..remove(bar)
        ..removeWhere(above.contains)
        ..removeWhere(below.contains);
      items.add(_Item.frac(bar, above, below));
    }

    // Square roots: a stroke with a bar on top that other writing sits under.
    for (final s in [...left]) {
      if (!left.contains(s) || s.flat || s.r.width < 0.6 * charH) continue;
      final inside = [
        for (final o in left)
          if (o != s && _inside(o.r, s.r)) o
      ];
      if (inside.isEmpty || !_hasTopBar(s)) continue;
      left
        ..remove(s)
        ..removeWhere(inside.contains);
      items.add(_Item.root(s, inside));
    }
    // Two-stroke roots: a tick, then a separate bar over the writing.
    for (final bar in [...left]) {
      if (!left.contains(bar) || !bar.flat || bar.r.width < 0.6 * charH) continue;
      final ticks = left
          .where((t) =>
              t != bar &&
              !t.flat &&
              (t.r.right - bar.r.left).abs() < 0.35 * charH &&
              (t.r.top - bar.r.top).abs() < 0.4 * charH &&
              t.r.bottom > bar.r.bottom + 0.5 * charH &&
              _isTick(t))
          .toList();
      if (ticks.isEmpty) continue;
      final tick = ticks.first;
      final under = [
        for (final o in left)
          if (o != bar &&
              o != tick &&
              o.r.center.dx > bar.r.left &&
              o.r.center.dx < bar.r.right &&
              o.r.top >= bar.r.top - 0.1 * charH)
            o
      ];
      if (!under.any((o) => !o.flat)) continue;
      left
        ..remove(bar)
        ..remove(tick)
        ..removeWhere(under.contains);
      items.add(_Item.root(tick, under, bar: bar));
    }

    for (final s in left) {
      items.add(_Item.plain(s));
    }
    items.sort((a, b) => a.r.left.compareTo(b.r.left));

    // Raised powers: smaller writing whose middle sits well above the line.
    final mid = _midline(items, charH);
    for (var i = 0; i < items.length; i++) {
      final it = items[i];
      final dot = it.r.height < 0.25 * charH && it.r.width < 0.3 * charH;
      final raised = it.axis < mid - 0.42 * charH && it.r.bottom < mid + 0.05 * charH && it.r.height < 1.0 * charH;
      it.raised = raised && !dot;
    }
    // A raised group must follow something on the line, and a lone flat dash
    // or dot doesn't make one.
    final out = StringBuffer();
    var run = <_S>[];
    Future<void> flush() async {
      if (run.isEmpty) return;
      run.sort((a, b) => a.order.compareTo(b.order));
      out.write(' ${await _text(run)} ');
      run = [];
    }

    var i = 0;
    while (i < items.length) {
      final it = items[i];
      if (it.raised && i > 0 && !items[i - 1].raised) {
        var j = i;
        while (j < items.length && items[j].raised) {
          j++;
        }
        final group = items.sublist(i, j);
        if (group.any((g) => g.kind != _Kind.plain || !g.s!.flat)) {
          await flush();
          final strokes = [for (final g in group) ...g.all];
          final sub = await _expr(strokes, math.max(charH * 0.6, _charHeight(strokes)));
          out.write('^{$sub} ');
          i = j;
          continue;
        }
        for (final g in group) {
          g.raised = false;
        }
      }
      switch (it.kind) {
        case _Kind.plain:
          run.add(it.s!);
        case _Kind.frac:
          await flush();
          final n = await _expr(it.top, _charHeight(it.top));
          final d = await _expr(it.bottom, _charHeight(it.bottom));
          out.write(' \\frac{$n}{$d} ');
        case _Kind.sym:
          await flush();
          out.write(' ${it.tex} ');
        case _Kind.root:
          await flush();
          out.write(' \\sqrt{${await _expr(it.top, _charHeight(it.top))}} ');
      }
      i++;
    }
    await flush();
    return out.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  /// Where the line's middle is: the median axis of its full-height items
  /// (powers are smaller, so they don't pull it up).
  static double _midline(List<_Item> items, double charH) {
    var ys = [
      for (final it in items)
        if (it.kind != _Kind.plain || (!it.s!.flat && it.r.height >= 0.75 * charH)) it.axis
    ];
    if (ys.isEmpty) ys = [for (final it in items) it.axis];
    ys.sort();
    return ys[ys.length ~/ 2];
  }

  static bool _inside(Rect o, Rect r) {
    final i = o.intersect(r);
    if (i.width <= 0 || i.height <= 0) return false;
    return i.width * i.height >= 0.6 * o.width * o.height && o.center.dx > r.left + 0.15 * r.width;
  }

  /// Whether the stroke's top edge runs flat for at least half its width
  /// (the bar of a √).
  static bool _hasTopBar(_S s) {
    final band = s.r.top + 0.18 * s.r.height;
    double? l, r;
    for (final p in s.s.points) {
      if (p.y > band) continue;
      l = l == null ? p.x : math.min(l, p.x);
      r = r == null ? p.x : math.max(r, p.x);
    }
    if (l == null || r == null) return false;
    // ...and its lowest point is on the left half (the tick).
    final low = s.s.points.reduce((a, b) => a.y > b.y ? a : b);
    // A Γ (the start of a π) bottoms out at its very left edge; a √ dips
    // a little way in, after its small tick.
    final w = s.r.width;
    return r - l >= 0.5 * w && low.x < s.r.left + 0.55 * w && low.x > s.r.left + 0.06 * w;
  }

  /// The first stroke of a two-stroke √: its top is at its right end, where
  /// the bar starts, and its lowest point is right of its start.
  static bool _isTick(_S t) {
    final top = t.s.points.reduce((a, b) => a.y < b.y ? a : b);
    final low = t.s.points.reduce((a, b) => a.y > b.y ? a : b);
    return top.x >= t.r.left + 0.65 * t.r.width && low.x > t.r.left + 0.1 * t.r.width;
  }

  static Rect _bounds(List<_S> ss) => ss.map((s) => s.r).reduce((a, b) => a.expandToInclude(b));

  // ---- symbols ----------------------------------------------------------

  Future<String> _text(List<_S> run) async {
    final guesses = await recognize([for (final s in run) s.s]);
    return toMathLatex(pickMathGuess(guesses));
  }
}

enum _Kind { plain, frac, root, sym }

class _S {
  _S(this.s, this.order) : r = _rectOf(s) {
    flat = r.width >= 2.2 * r.height && r.height <= 0.5 * r.width;
  }
  final Stroke s;
  final int order;
  final Rect r;
  late final bool flat;

  static Rect _rectOf(Stroke s) {
    var l = s.points.first.x, t = s.points.first.y, r = l, b = t;
    for (final p in s.points) {
      l = math.min(l, p.x);
      r = math.max(r, p.x);
      t = math.min(t, p.y);
      b = math.max(b, p.y);
    }
    return Rect.fromLTRB(l, t, r, b);
  }
}

class _Item {
  _Item.plain(_S this.s)
      : kind = _Kind.plain,
        top = const [],
        bottom = const [],
        r = s.r,
        axis = s.r.center.dy;
  _Item.frac(_S bar, this.top, this.bottom)
      : kind = _Kind.frac,
        s = bar,
        r = [bar, ...top, ...bottom].map((s) => s.r).reduce((a, b) => a.expandToInclude(b)),
        axis = bar.r.center.dy;
  _Item.root(_S sign, this.top, {_S? bar})
      : kind = _Kind.root,
        s = sign,
        bottom = [if (bar != null) bar],
        r = [sign, if (bar != null) bar, ...top].map((s) => s.r).reduce((a, b) => a.expandToInclude(b)),
        axis = [sign, if (bar != null) bar, ...top].map((s) => s.r).reduce((a, b) => a.expandToInclude(b)).center.dy;

  /// A sign read from its layout, e.g. ÷.
  _Item.sym(this.tex, this.top)
      : kind = _Kind.sym,
        s = null,
        bottom = const [],
        r = top.map((s) => s.r).reduce((a, b) => a.expandToInclude(b)),
        axis = top.map((s) => s.r).reduce((a, b) => a.expandToInclude(b)).center.dy;

  final _Kind kind;
  String tex = '';
  final _S? s;
  final List<_S> top, bottom;
  final Rect r;

  /// The height the item sits at: a fraction sits on its bar.
  final double axis;
  bool raised = false;

  List<_S> get all => [if (s != null) s!, ...top, ...bottom];
}

/// Of the recognizer's guesses, the first that reads as maths (digits,
/// signs, x), else the best guess with look-alike letters turned into digits.
String pickMathGuess(List<String> guesses) {
  if (guesses.isEmpty) return '';
  final mathy = RegExp(r'^[0-9+\-−–=×x÷*/:().,·^²³√π\s]+$');
  for (final g in guesses.take(6)) {
    if (mathy.hasMatch(g.trim()) && RegExp(r'[0-9]').hasMatch(g)) return g;
  }
  for (final g in guesses.take(6)) {
    if (mathy.hasMatch(g.trim())) return g;
  }
  return guesses.first;
}

/// Turns recognized text like "12×3 ÷ 4" or "5²" into LaTeX.
String toMathLatex(String text) {
  var t = text.trim();
  // Letters that are really digits when they stand next to digits.
  const lookAlike = {
    'O': '0',
    'o': '0',
    'l': '1',
    'I': '1',
    '|': '1',
    'S': '5',
    'Z': '2',
    'B': '8',
    'g': '9',
    'q': '9'
  };
  final digits = RegExp(r'[0-9]');
  final chars = t.split('');
  for (var i = 0; i < chars.length; i++) {
    final rep = lookAlike[chars[i]];
    if (rep == null) continue;
    final prev = i > 0 ? chars[i - 1] : '';
    final next = i + 1 < chars.length ? chars[i + 1] : '';
    if (digits.hasMatch(prev) || digits.hasMatch(next) || chars.length == 1) chars[i] = rep;
  }
  t = chars.join();
  t = t
      .replaceAll(RegExp(r'[−–—]'), '-')
      .replaceAll(RegExp(r'[×✕*·]'), r' \times ')
      .replaceAll(RegExp(r'[÷:]'), r' \div ')
      .replaceAll('²', '^{2}')
      .replaceAll('³', '^{3}')
      .replaceAll('π', r' \pi ');
  // A decimal comma (as written in Germany): 2,5 is 2.5.
  t = t.replaceAllMapped(RegExp(r'(\d),(\d)'), (m) => '${m[1]}.${m[2]}');
  // "3x4" between numbers is a times sign.
  t = t.replaceAllMapped(RegExp(r'(\d)\s*[xX]\s*(?=\d)'), (m) => '${m[1]} \\times ');
  // √ followed by a number.
  t = t.replaceAllMapped(RegExp(r'√\s*([0-9.]+|[a-z])'), (m) => '\\sqrt{${m[1]}}');
  return t.replaceAll(RegExp(r'\s+'), ' ').trim();
}
