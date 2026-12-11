import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/services.dart' show rootBundle;

import '../models/models.dart';

/// Writes text as tidy ink strokes in a single-stroke script (Hershey
/// "scripts", public domain), so neatened handwriting stays ink: it can
/// still be erased, recoloured, lassoed and highlighted like your own.
class NeatInk {
  NeatInk._(this._glyphs, this._cap, this._base);
  final Map<String, ({double w, double l, List<List<Offset>> s})> _glyphs;
  final double _cap, _base;

  static NeatInk? _cached;

  static Future<NeatInk> load() async => _cached ??= parse(await rootBundle.loadString('assets/hershey/scripts.json'));

  static NeatInk parse(String json) {
    final j = jsonDecode(json) as Map<String, dynamic>;
    final g = <String, ({double w, double l, List<List<Offset>> s})>{};
    (j['glyphs'] as Map<String, dynamic>).forEach((ch, v) {
      final m = v as Map<String, dynamic>;
      g[ch] = (
        w: (m['w'] as num).toDouble(),
        l: (m['l'] as num).toDouble(),
        s: [
          for (final st in m['s'] as List)
            [for (final p in st as List) Offset(((p as List)[0] as num).toDouble(), (p[1] as num).toDouble())]
        ],
      );
    });
    return NeatInk._(g, (j['cap'] as num).toDouble(), (j['base'] as num).toDouble());
  }

  /// Ink for [text] with its first line's top-left at [origin]. Lines wrap
  /// at [maxWidth]. [height] is the capital-letter height in page units.
  List<Stroke> write(String text, Offset origin,
      {double height = 22, double maxWidth = 800, int color = 0xFF111111, double width = 2.4}) {
    final k = height / (_base - _cap);
    final lineGap = height * 1.9;
    final out = <Stroke>[];
    var y = origin.dy - _cap * k;
    for (final para in text.split('\n')) {
      final words = para.split(' ');
      var x = origin.dx;
      for (final word in words) {
        final ww = _measure(word) * k;
        if (x > origin.dx && x + ww > origin.dx + maxWidth) {
          x = origin.dx;
          y += lineGap;
        }
        for (final ch in word.split('')) {
          final g = _glyphs[ch] ?? _glyphs['?'];
          if (g == null) continue;
          for (final s in g.s) {
            if (s.length < 2) continue;
            out.add(Stroke(
              points: [
                for (final (i, p) in s.indexed)
                  InkPoint(x + (p.dx - g.l) * k, y + p.dy * k, 0.55 + 0.1 * math.sin(i * 0.7)),
              ],
              color: color,
              width: width,
            ));
          }
          x += g.w * k;
        }
        x += (_glyphs[' ']?.w ?? 16) * k;
      }
      y += lineGap;
    }
    return out;
  }

  double _measure(String word) => word.split('').fold(0.0, (a, ch) => a + (_glyphs[ch]?.w ?? 16));
}
