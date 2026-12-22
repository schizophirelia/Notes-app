import 'dart:math' as math;
import 'dart:ui';

import '../models/models.dart' show InkPoint;

/// One character ready to be drawn: its lines, from x = 0 with the baseline
/// at y = 0 (up is negative), and how far the next character starts. Measured
/// in ems (1 = the font size); a point's pressure is half the line's width.
class HandShape {
  HandShape(this.strokes, this.advance);
  final List<List<InkPoint>> strokes;
  final double advance;

  /// The box around the middle of the lines, null when there are none.
  Rect? get box {
    final pts = strokes.expand((s) => s);
    if (pts.isEmpty) return null;
    var l = double.infinity, t = l, r = -l, b = -l;
    for (final p in pts) {
      l = math.min(l, p.x);
      t = math.min(t, p.y);
      r = math.max(r, p.x);
      b = math.max(b, p.y);
    }
    return Rect.fromLTRB(l, t, r, b);
  }

  /// This shape resized about the start of the baseline, then moved. Small
  /// copies (the 2 in x²) keep lines nearly as bold as the text around them.
  HandShape at({double scale = 1, double? scaleX, double dx = 0, double dy = 0}) {
    final sx = scaleX ?? scale, w = scale < 1 ? math.sqrt(scale) : 1.0;
    return HandShape([
      for (final s in strokes) [for (final p in s) InkPoint(p.x * sx + dx, p.y * scale + dy, p.pressure * w)]
    ], advance * sx);
  }

  /// The lines as closed outlines that all turn the same way, to be filled
  /// together. [extra] makes them bolder.
  List<List<Offset>> outlines({double extra = 0}) => [
        for (final s in strokes)
          if (s.isNotEmpty) _outline([for (final p in s) InkPoint(p.x, p.y, p.pressure + extra)])
      ];

  /// Around one line with round ends: along one side, back along the other.
  static List<Offset> _outline(List<InkPoint> line) {
    final pts = [line.first];
    for (final p in line.skip(1)) {
      if ((p.offset - pts.last.offset).distance > 0.001) pts.add(p);
    }
    final out = <Offset>[];
    if (pts.length == 1) {
      _arc(out, pts.first, 0, 2 * math.pi * 11 / 12);
      return out;
    }
    _side(out, pts);
    _side(out, pts.reversed.toList());
    return out;
  }

  static void _arc(List<Offset> out, InkPoint p, double from, double turn) {
    final n = math.max(1, (turn.abs() / 0.55).ceil());
    for (var i = 0; i <= n; i++) {
      out.add(p.offset + Offset.fromDirection(from + turn * i / n, p.pressure));
    }
  }

  /// One side of [pts], and the round end after it.
  static void _side(List<Offset> out, List<InkPoint> pts) {
    double way(int i) => (pts[i + 1].offset - pts[i].offset).direction;
    const right = math.pi / 2;
    var from = way(0);
    out.add(pts.first.offset + Offset.fromDirection(from - right, pts.first.pressure));
    for (var i = 1; i < pts.length - 1; i++) {
      final p = pts[i], to = way(i);
      final turn = (to - from + math.pi) % (2 * math.pi) - math.pi;
      if (turn.abs() < 0.5) {
        out.add(p.offset + Offset.fromDirection(from + turn / 2 - right, p.pressure));
      } else if (turn > 0) {
        _arc(out, p, from - right, turn); // round the outside of a corner
      } else {
        // Inside a corner, by way of its middle: whatever the lines' lengths
        // are, this never leaves a hole.
        out
          ..add(p.offset + Offset.fromDirection(from - right, p.pressure))
          ..add(p.offset)
          ..add(p.offset + Offset.fromDirection(to - right, p.pressure));
      }
      from = to;
    }
    _arc(out, pts.last, from - right, math.pi);
  }

  Path path() {
    final p = Path();
    for (final o in outlines()) {
      p.addPolygon(o, true);
    }
    return p;
  }
}

/// Someone's handwriting: each character as they wrote it once, and where
/// they want to see it. Saved as handwriting.json.
class HandDoc {
  HandDoc({Map<String, List<List<InkPoint>>>? glyphs, this.typed = true, this.claude = true, DateTime? updatedAt})
      : glyphs = glyphs ?? {},
        updatedAt = updatedAt ?? DateTime.fromMillisecondsSinceEpoch(0);

  /// What was written per character, in ems with the baseline at y = 0.
  final Map<String, List<List<InkPoint>>> glyphs;

  /// Whether new text boxes, and what Claude writes on the page, start in
  /// this handwriting.
  bool typed, claude;
  DateTime updatedAt;

  /// The characters to write, by page of the "My handwriting" screen.
  static const groups = {
    'Small letters': 'abcdefghijklmnopqrstuvwxyz',
    'Capitals': 'ABCDEFGHIJKLMNOPQRSTUVWXYZ',
    'Numbers': '0123456789',
    'Signs': '.,!?\'"-()/:;+=%&@#*<>[]_\$€£',
    'Maths': '×÷√π≤≥→∞°Σ∫Δθαβλμ',
  };

  Map<String, dynamic> toJson() => {
        'v': 1,
        'updatedAt': updatedAt.toUtc().toIso8601String(),
        'typed': typed,
        'claude': claude,
        'glyphs': {
          for (final e in glyphs.entries)
            e.key: [
              for (final s in e.value)
                [
                  for (final p in s) ...[_round(p.x), _round(p.y), _round(p.pressure)]
                ]
            ]
        },
      };

  static double _round(double v) => v.isFinite ? (v * 1000).roundToDouble() / 1000 : 0;

  factory HandDoc.fromJson(Map<String, dynamic> j) {
    double at(List l, int i) => (l[i] as num).toDouble();
    return HandDoc(
      typed: j['typed'] as bool? ?? true,
      claude: j['claude'] as bool? ?? true,
      updatedAt: DateTime.tryParse(j['updatedAt'] as String? ?? '')?.toLocal(),
      glyphs: {
        for (final e in (j['glyphs'] as Map<String, dynamic>? ?? const {}).entries)
          if (e.key.length == 1)
            e.key: [
              for (final s in (e.value as List).cast<List>())
                if (s.length >= 3)
                  [for (var i = 0; i + 2 < s.length; i += 3) InkPoint(at(s, i), at(s, i + 1), at(s, i + 2))]
            ]
      },
    );
  }

  /// Adds a line to [ch], leaving out points too close together to matter.
  void addStroke(String ch, List<InkPoint> points) {
    final kept = <InkPoint>[];
    for (final p in points) {
      if (kept.isEmpty || (p.offset - kept.last.offset).distance > 0.008) kept.add(p);
    }
    if (kept.isEmpty) return;
    (glyphs[ch] ??= []).add(kept);
    edited();
  }

  void clear(String ch) {
    glyphs.remove(ch);
    edited();
  }

  void edited() {
    updatedAt = DateTime.now();
    _shapes.clear();
    _scale = null;
  }

  // ---- shapes ----------------------------------------------------------------

  /// How tall small letters like "x" are in the finished font. The writing
  /// boxes have a guide line at this height.
  static const xHeight = 0.5;
  static const _gap = 0.05, _half = 0.036, _space = 0.3;

  double? _scale;

  /// Brings writing that is smaller or bigger than the guide lines to the
  /// size typed text has.
  double get scale {
    if (_scale case final s?) return s;
    final tall = [
      for (final ch in 'acemnorsuvwxz'.split(''))
        if (glyphs[ch] case final g?) -g.expand((s) => s).map((p) => p.y).reduce(math.min)
    ]..sort();
    if (tall.length < 4) return _scale = 1;
    final middle = tall[tall.length ~/ 2];
    return _scale = middle <= 0.05 ? 1 : (xHeight / middle).clamp(0.7, 1.6);
  }

  final _shapes = <String, HandShape?>{};

  /// How [ch] looks, or null when it wasn't written and can't be put together
  /// from characters that were (the normal font shows it then).
  HandShape? shape(String ch) => _shapes.containsKey(ch) ? _shapes[ch] : _shapes[ch] = _written(ch) ?? _madeUp(ch);

  /// Every character this handwriting can show.
  Map<String, HandShape> all() => {
        for (final ch in {...glyphs.keys, ..._extras})
          if (shape(ch) case final s?) ch: s
      };

  HandShape? _written(String ch) {
    final raw = glyphs[ch];
    if (raw == null || raw.isEmpty) return null;
    final k = scale;
    final drawn = HandShape([
      for (final s in raw)
        s.length == 1
            ? [InkPoint(s.first.x * k, s.first.y * k, _half * 1.3)] // a dot
            : _simple(_smooth([for (final p in s) InkPoint(p.x * k, p.y * k, _half * (0.7 + 0.6 * p.pressure))]))
    ], 0);
    // A letter's tail under the line (g, j, p) reaches under the one before
    // instead of pushing it away.
    final letter = ch.toLowerCase() != ch.toUpperCase();
    final body = [
      for (final s in drawn.strokes) [...s.where((p) => !letter || p.y <= 0.06)]
    ];
    final b = HandShape(body, 0).box ?? drawn.box!;
    return HandShape(drawn.at(dx: _gap - b.left).strokes, b.width + 2 * _gap);
  }

  /// A curve through [pts] (Catmull-Rom), so quick writing has no corners.
  static List<InkPoint> _smooth(List<InkPoint> pts) {
    if (pts.length < 3) return pts;
    final out = <InkPoint>[pts.first];
    for (var i = 0; i + 1 < pts.length; i++) {
      final a = pts[math.max(0, i - 1)], b = pts[i], c = pts[i + 1], d = pts[math.min(pts.length - 1, i + 2)];
      final n = ((c.offset - b.offset).distance / 0.02).ceil().clamp(1, 12);
      for (var s = 1; s <= n; s++) {
        final t = s / n, t2 = t * t, t3 = t2 * t;
        double mix(double a, double b, double c, double d) =>
            0.5 * (2 * b + (c - a) * t + (2 * a - 5 * b + 4 * c - d) * t2 + (3 * b - a - 3 * c + d) * t3);
        out.add(InkPoint(mix(a.x, b.x, c.x, d.x), mix(a.y, b.y, c.y, d.y), b.pressure + (c.pressure - b.pressure) * t));
      }
    }
    return out;
  }

  /// Leaves out points that lie on the line between their neighbours
  /// (Ramer-Douglas-Peucker), which keeps the font small.
  static List<InkPoint> _simple(List<InkPoint> pts) {
    if (pts.length < 3) return pts;
    final a = pts.first.offset, ab = pts.last.offset - a, len = ab.distance;
    var far = 0.0, at = 0;
    for (var i = 1; i < pts.length - 1; i++) {
      final d = pts[i].offset - a;
      final off = len < 1e-6 ? d.distance : (d.dx * ab.dy - d.dy * ab.dx).abs() / len;
      if (off > far) (far, at) = (off, i);
    }
    if (far < 0.0025) return [pts.first, pts.last];
    return [..._simple(pts.sublist(0, at + 1)), ..._simple(pts.sublist(at)).skip(1)];
  }

  // ---- characters put together from others ----------------------------------------

  static const _same = {
    '−': '-', '–': '-', '‐': '-', '‑': '-', '’': "'", '‘': "'", '′': "'", '”': '"', '“': '"', '″': '"', //
    '⁄': '/', '∕': '/', '∑': 'Σ', '∆': 'Δ', 'µ': 'μ',
  };
  static const _raised = {
    '⁰': '0', '¹': '1', '²': '2', '³': '3', '⁴': '4', '⁵': '5', '⁶': '6', '⁷': '7', '⁸': '8', '⁹': '9', //
    '⁺': '+', '⁻': '-', '⁼': '=', '⁽': '(', '⁾': ')', 'ⁿ': 'n', 'ⁱ': 'i', 'ˣ': 'x',
  };
  static const _lowered = {
    '₀': '0', '₁': '1', '₂': '2', '₃': '3', '₄': '4', '₅': '5', '₆': '6', '₇': '7', '₈': '8', '₉': '9', //
    '₊': '+', '₋': '-', '₌': '=', '₍': '(', '₎': ')', 'ₐ': 'a', 'ₑ': 'e', 'ₒ': 'o', 'ₓ': 'x', 'ₙ': 'n', 'ᵢ': 'i',
  };
  static const _fractions = {
    '½': '12', '⅓': '13', '⅔': '23', '¼': '14', '¾': '34', '⅕': '15', '⅖': '25', '⅗': '35', '⅘': '45', '⅙': '16', //
    '⅛': '18', '⅜': '38', '⅝': '58', '⅞': '78',
  };
  static const _accents = {
    '´': 'áaéeíióoúuýyÁAÉEÍIÓOÚUćcńnśsźz',
    '`': 'àaèeìiòoùuÀAÈEÙU',
    '^': 'âaêeîiôoûuÂAÊEÎIÔOÛU',
    '¨': 'äaëeïiöoüuÿyÄAËEÏIÖOÜU',
    '~': 'ãañnõoÃAÑNÕO',
    '¸': 'çcşsÇCŞS',
  };
  static final _accented = {
    for (final MapEntry(key: mark, value: pairs) in _accents.entries)
      for (var i = 0; i < pairs.length; i += 2) pairs[i]: (mark, pairs[i + 1])
  };
  static final _extras = {
    ..._same.keys, ..._raised.keys, ..._lowered.keys, ..._fractions.keys, ..._accented.keys, //
    ...' \u00A0\u2009\u202F—…·⋅•×÷±≠°'.split(''),
  };

  HandShape? _madeUp(String ch) {
    if (ch == ' ' || ch == '\u00A0') return HandShape([], _space);
    if (ch == '\u2009' || ch == '\u202F') return HandShape([], _space / 2);
    if (_same[ch] case final from?) return shape(from);
    if (_raised[ch] case final from?) return shape(from)?.at(scale: 0.58, dy: -0.4);
    if (_lowered[ch] case final from?) return shape(from)?.at(scale: 0.58, dy: 0.14);
    if (_fractions[ch] case final f?) {
      return _join([
        shape(f[0])?.at(scale: 0.55, dy: -0.34),
        shape('/')?.at(scale: 0.9),
        shape(f[1])?.at(scale: 0.55, dy: 0.02),
      ], closer: 0.16);
    }
    if (_accented[ch] case (final mark, final base)?) return _accent(mark, base);
    // Only looked up when needed: these can be missing themselves.
    HandShape? dot() => shape('.');
    HandShape? dash() => shape('-');
    switch (ch) {
      case '—':
        return dash()?.at(scaleX: 1.8);
      case '…':
        return _join([dot(), dot(), dot()]);
      case '·' || '⋅':
        return dot()?.at(dy: -0.25);
      case '•':
        // A fixed big dot: a full stop is often just a tick of the pen.
        return dot() == null
            ? null
            : HandShape([
                [const InkPoint(0.14, -0.26, 0.085)]
              ], 0.28);
      case '×':
        return shape('x')?.at(scale: 0.75, dy: -0.06);
      case '°':
        return shape('o')?.at(scale: 0.5, dy: -0.46);
      case '÷':
        return _over(dash(), [(dot(), -0.17), (dot(), 0.17)]);
      case '±':
        final plus = shape('+')?.at(scale: 0.8, dy: -0.12);
        return _over(plus, [(dash(), (plus?.box?.height ?? 0) / 2 + 0.1)]);
      case '≠':
        return _over(shape('='), [(shape('/')?.at(scale: 0.8), 0)]);
    }
    return null;
  }

  static HandShape? _join(List<HandShape?> parts, {double closer = 0}) {
    final out = <List<InkPoint>>[];
    var x = 0.0;
    for (final p in parts) {
      if (p == null) return null;
      out.addAll(p.at(dx: x).strokes);
      x += p.advance - closer;
    }
    return HandShape(out, x + closer);
  }

  /// [base] with other shapes centred on it, each moved down by its number.
  static HandShape? _over(HandShape? base, List<(HandShape?, double)> parts) {
    final b = base?.box;
    if (base == null || b == null) return null;
    final out = [...base.strokes];
    for (final (p, dy) in parts) {
      final q = p?.box;
      if (p == null || q == null) return null;
      out.addAll(p.at(dx: b.center.dx - q.center.dx, dy: b.center.dy - q.center.dy + dy).strokes);
    }
    return HandShape(out, base.advance);
  }

  HandShape? _accent(String mark, String base) {
    var s = shape(base);
    if (s == null) return null;
    // The accent takes the place of the dot on an i.
    if (base == 'i' && s.strokes.length > 1) {
      final body = [
        for (final l in s.strokes)
          if (HandShape([l], 0).box!.bottom > -xHeight * 0.6) l
      ];
      if (body.isNotEmpty) s = HandShape(body, s.advance);
    }
    final b = s.box!;
    final x = b.center.dx, y = b.top - 0.14;
    List<InkPoint> line(List<(double, double)> at) =>
        [for (final (dx, dy) in at) InkPoint(x + dx, y + dy, _half * 0.95)];
    return HandShape([
      ...s.strokes,
      ...switch (mark) {
        '´' => [
            line([(0.07, -0.07), (-0.05, 0.05)])
          ],
        '`' => [
            line([(-0.07, -0.07), (0.05, 0.05)])
          ],
        '^' => [
            line([(-0.1, 0.04), (0, -0.07), (0.1, 0.04)])
          ],
        '¨' => [
            line([(-0.09, 0)]),
            line([(0.09, 0)])
          ],
        '~' => [
            line([(-0.13, 0.03), (-0.07, -0.03), (0, 0), (0.07, 0.03), (0.13, -0.03)])
          ],
        _ => [
            [InkPoint(x, 0.04, _half), InkPoint(x + 0.05, 0.12, _half), InkPoint(x - 0.05, 0.19, _half)]
          ],
      },
    ], s.advance);
  }
}
