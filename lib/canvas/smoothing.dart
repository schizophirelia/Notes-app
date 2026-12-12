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
