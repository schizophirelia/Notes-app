import 'dart:math' as math;

import '../models/models.dart';

/// Evens out the small wobbles in a handwritten stroke. [level] 1 is light,
/// 2 is strong. The first and last points stay where they were, so letters
/// still join up.
List<InkPoint> smoothInk(List<InkPoint> pts, int level) {
  if (level <= 0 || pts.length < 5) return pts;
  // Drop points that are almost on top of each other first.
  final src = <InkPoint>[pts.first];
  for (final p in pts.skip(1)) {
    final l = src.last;
    if ((p.x - l.x).abs() + (p.y - l.y).abs() >= 1.2) src.add(p);
  }
  if (src.last != pts.last) src.add(pts.last);
  if (src.length < 5) return pts;

  // Sharp turns (the point of a "v", the corner of a "z") stay sharp: the
  // smoothing only evens out the gentle wobbles between them.
  final corner = List<bool>.filled(src.length, false);
  for (var i = 2; i < src.length - 2; i++) {
    final a = src[i - 2], b = src[i], c = src[i + 2];
    final ux = b.x - a.x, uy = b.y - a.y, vx = c.x - b.x, vy = c.y - b.y;
    final lu = math.sqrt(ux * ux + uy * uy), lv = math.sqrt(vx * vx + vy * vy);
    if (lu == 0 || lv == 0) continue;
    final cos = (ux * vx + uy * vy) / (lu * lv);
    if (cos < 0.25) corner[i] = true; // turned by more than ~75°
  }

  final radius = level == 1 ? 2 : 4;
  var out = src;
  for (var pass = 0; pass < level; pass++) {
    final n = out.length;
    final res = <InkPoint>[out.first];
    for (var i = 1; i < n - 1; i++) {
      if (corner[i]) {
        res.add(out[i]);
        continue;
      }
      final r = math.min(radius, math.min(i, n - 1 - i));
      var sx = 0.0, sy = 0.0, sp = 0.0, sw = 0.0;
      for (var k = -r; k <= r; k++) {
        final w = 1.0 / (1 + k.abs());
        final p = out[i + k];
        sx += p.x * w;
        sy += p.y * w;
        sp += p.pressure * w;
        sw += w;
      }
      res.add(InkPoint(sx / sw, sy / sw, sp / sw));
    }
    res.add(out.last);
    out = res;
  }
  return out;
}

/// The "One Euro" filter (Casiez et al.), run on each pen point as it
/// arrives: steady when the pen moves slowly (no digitiser jitter), quick
/// when it moves fast (little lag). Because it smooths while you write, the
/// line you see is the line that stays: nothing shifts when the pen lifts.
class OneEuro2D {
  OneEuro2D({required this.minCutoff, required this.beta, this.dCutoff = 1.0});

  /// [level] 1 is light, 2 is strong (the pen panel's smoothing setting).
  factory OneEuro2D.forLevel(int level) =>
      level >= 2 ? OneEuro2D(minCutoff: 4.0, beta: 0.06) : OneEuro2D(minCutoff: 10.0, beta: 0.2);

  /// Cutoff in Hz when the pen is still, and how fast it rises with speed
  /// (in page units per second).
  final double minCutoff, beta, dCutoff;

  double? _t;
  double _x = 0, _y = 0, _dx = 0, _dy = 0;

  static double _alpha(double cutoff, double dt) {
    final tau = 1.0 / (2 * math.pi * cutoff);
    return 1.0 / (1.0 + tau / dt);
  }

  void reset(double x, double y, double timeMs) {
    _x = x;
    _y = y;
    _dx = 0;
    _dy = 0;
    _t = timeMs;
  }

  /// Filters a point taken at [timeMs] and returns the smoothed (x, y).
  (double, double) filter(double x, double y, double timeMs) {
    final t0 = _t;
    if (t0 == null) {
      reset(x, y, timeMs);
      return (x, y);
    }
    // Samples with the same or a wrong time still count as a short step.
    final dt = math.max(timeMs - t0, 1.0) / 1000.0;
    _t = math.max(timeMs, t0);
    final ad = _alpha(dCutoff, dt);
    _dx += ad * ((x - _x) / dt - _dx);
    _dy += ad * ((y - _y) / dt - _dy);
    final speed = math.sqrt(_dx * _dx + _dy * _dy);
    final a = _alpha(minCutoff + beta * speed, dt);
    _x += a * (x - _x);
    _y += a * (y - _y);
    return (_x, _y);
  }
}
